#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "Missing configuration file: $ENV_FILE" >&2
    exit 1
fi

env_value() {
    awk -F= -v key="$1" '
        $1 == key {
            sub(/^[^=]*=/, "")
            sub(/\r$/, "")
            print
            exit
        }
    ' "$ENV_FILE"
}

HF_REPO_ID="$(env_value HF_REPO_ID)"
HF_MODEL_FILE="$(env_value HF_MODEL_FILE)"
TAILSCALE_HOSTNAME="$(env_value TAILSCALE_HOSTNAME)"
LLM_PORT="$(env_value LLM_PORT)"
LLM_ALIAS="$(env_value LLM_ALIAS)"
LLM_CTX_SIZE="$(env_value LLM_CTX_SIZE)"
LLAMA_CPP_DIR="$(env_value LLAMA_CPP_DIR)"
MODEL_DIR="$(env_value MODEL_DIR)"
VENV_DIR="$(env_value VENV_DIR)"

if [[ "$HF_REPO_ID" == "OWNER/REPO" || -z "$HF_REPO_ID" ]]; then
    echo "Set HF_REPO_ID in .env to the exact Hugging Face OWNER/REPO." >&2
    exit 1
fi
if [[ "$HF_MODEL_FILE" == "your-quantized-model.gguf" || -z "$HF_MODEL_FILE" ]]; then
    echo "Set HF_MODEL_FILE in .env to the exact GGUF filename." >&2
    exit 1
fi
if [[ ! "$HF_REPO_ID" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    echo "HF_REPO_ID must have the form OWNER/REPO." >&2
    exit 1
fi
if [[ ! "$HF_MODEL_FILE" =~ ^[A-Za-z0-9._/-]+\.gguf$ || "$HF_MODEL_FILE" == /* || "$HF_MODEL_FILE" == *".."* ]]; then
    echo "HF_MODEL_FILE must be a GGUF filename or relative path without '..'." >&2
    exit 1
fi
if [[ ! "$TAILSCALE_HOSTNAME" =~ ^[A-Za-z0-9-]+$ ]]; then
    echo "TAILSCALE_HOSTNAME may contain only letters, digits, and hyphens." >&2
    exit 1
fi
if [[ ! "$LLM_PORT" =~ ^[0-9]+$ ]] || (( LLM_PORT < 1 || LLM_PORT > 65535 )); then
    echo "LLM_PORT must be an integer from 1 to 65535." >&2
    exit 1
fi
if [[ ! "$LLM_CTX_SIZE" =~ ^[0-9]+$ ]] || (( LLM_CTX_SIZE < 1 )); then
    echo "LLM_CTX_SIZE must be a positive integer." >&2
    exit 1
fi
if [[ ! "$LLM_ALIAS" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "LLM_ALIAS may contain only letters, digits, dots, underscores, and hyphens." >&2
    exit 1
fi
for install_path in "$LLAMA_CPP_DIR" "$MODEL_DIR" "$VENV_DIR"; do
    if [[ ! "$install_path" =~ ^[A-Za-z0-9._/-]+$ || "$install_path" == /* || "$install_path" == *".."* ]]; then
        echo "Install paths in .env must be safe relative paths without '..'." >&2
        exit 1
    fi
done

if [[ "$EUID" -eq 0 ]]; then
    echo "Run this script as your regular sudo-enabled user, not as root." >&2
    exit 1
fi
if ! command -v sudo >/dev/null 2>&1; then
    echo "sudo is required to install system packages and the service." >&2
    exit 1
fi

if [[ ! -r /etc/os-release ]]; then
    echo "Cannot identify this Linux distribution." >&2
    exit 1
fi
# shellcheck disable=SC1091
. /etc/os-release
if [[ "${ID:-}" != "ubuntu" && "${ID:-}" != "debian" ]]; then
    echo "This bootstrap supports Ubuntu and Debian only." >&2
    exit 1
fi

cd "$SCRIPT_DIR"
LLAMA_CPP_DIR="$SCRIPT_DIR/$LLAMA_CPP_DIR"
MODEL_DIR="$SCRIPT_DIR/$MODEL_DIR"
VENV_DIR="$SCRIPT_DIR/$VENV_DIR"

RUN_USER="$(id -un)"
RUN_GROUP="$(id -gn)"
REPO_SAFE="${HF_REPO_ID//\//--}"
MODEL_REPO_DIR="$MODEL_DIR/$REPO_SAFE"
MODEL_PATH="$MODEL_REPO_DIR/$HF_MODEL_FILE"

echo "Installing operating-system build dependencies..."
sudo apt-get update
sudo apt-get install -y \
    build-essential \
    cmake \
    curl \
    git \
    libcurl4-openssl-dev \
    pkg-config \
    python3 \
    python3-venv

echo "Preparing llama.cpp at $LLAMA_CPP_DIR..."
mkdir -p "$(dirname "$LLAMA_CPP_DIR")"
if [[ -d "$LLAMA_CPP_DIR/.git" ]]; then
    echo "Using existing llama.cpp checkout."
elif [[ -e "$LLAMA_CPP_DIR" ]]; then
    echo "$LLAMA_CPP_DIR exists but is not a Git checkout; inspect it before continuing." >&2
    exit 1
else
    git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "$LLAMA_CPP_DIR"
fi
cmake -S "$LLAMA_CPP_DIR" -B "$LLAMA_CPP_DIR/build" -DCMAKE_BUILD_TYPE=Release
cmake --build "$LLAMA_CPP_DIR/build" --target llama-cli llama-server -j "$(nproc)"

echo "Preparing Python environment and model storage..."
mkdir -p "$(dirname "$VENV_DIR")" "$MODEL_REPO_DIR"
python3 -m venv "$VENV_DIR"
"$VENV_DIR/bin/python" -m pip install --upgrade pip huggingface_hub

echo "Downloading $HF_REPO_ID/$HF_MODEL_FILE..."
"$VENV_DIR/bin/python" - "$HF_REPO_ID" "$HF_MODEL_FILE" "$MODEL_REPO_DIR" <<'PY'
import sys
from huggingface_hub import hf_hub_download

path = hf_hub_download(
    repo_id=sys.argv[1],
    filename=sys.argv[2],
    local_dir=sys.argv[3],
)
print(f"Downloaded model to {path}")
PY

if [[ ! -f "$MODEL_PATH" ]]; then
    echo "Expected model file was not created: $MODEL_PATH" >&2
    exit 1
fi

echo "Testing that llama.cpp can load the GGUF..."
"$LLAMA_CPP_DIR/build/bin/llama-cli" \
    -m "$MODEL_PATH" \
    -p "Reply with the word ready." \
    -n 16

echo "Installing Tailscale after the model/runtime setup..."
if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | sudo sh
fi
sudo systemctl enable --now tailscaled

if ! sudo tailscale up \
    "--hostname=$TAILSCALE_HOSTNAME" \
    --accept-dns=true
then
    echo "Tailscale setup needs attention. Complete the login shown above, then rerun this script." >&2
    exit 1
fi

if ! tailscale_ip="$(tailscale ip -4)" || [[ -z "$tailscale_ip" ]]; then
    echo "Tailscale has no assigned IPv4 address yet; finish device authorization and rerun." >&2
    exit 1
fi

if [[ ! -f "$SCRIPT_DIR/run_server.sh" ]]; then
    echo "Missing server launcher: $SCRIPT_DIR/run_server.sh" >&2
    exit 1
fi
chmod 755 "$SCRIPT_DIR/run_server.sh"

SERVICE_FILE="/etc/systemd/system/instabox-llm.service"
sudo tee "$SERVICE_FILE" >/dev/null <<UNIT
[Unit]
Description=Instabox local GGUF API over Tailscale
After=network-online.target tailscaled.service
Wants=network-online.target
Requires=tailscaled.service

[Service]
Type=simple
User=$RUN_USER
Group=$RUN_GROUP
WorkingDirectory=$SCRIPT_DIR
EnvironmentFile=$ENV_FILE
ExecStart=$SCRIPT_DIR/run_server.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable --now instabox-llm.service
sleep 2
if ! sudo systemctl is-active --quiet instabox-llm.service; then
    sudo journalctl -u instabox-llm.service -n 40 --no-pager
    echo "The service did not become active; inspect its logs above." >&2
    exit 1
fi

vps_dns="$(tailscale status --json | "$VENV_DIR/bin/python" -c \
    'import json,sys; print(json.load(sys.stdin)["Self"].get("DNSName", "").rstrip("."))')"
if [[ -z "$vps_dns" ]]; then
    echo "The service is installed, but Tailscale did not report a DNS name." >&2
    exit 1
fi

echo
echo "Service enabled and started."
echo "Streaming API: http://$vps_dns:$LLM_PORT"
echo "Check logs: sudo journalctl -u instabox-llm -f"
echo "Restrict port $LLM_PORT to your laptop in your Tailscale access policy."
