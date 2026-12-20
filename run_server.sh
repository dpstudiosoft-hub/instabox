#!/usr/bin/env bash
set -Eeuo pipefail

: "${HF_REPO_ID:?Missing HF_REPO_ID in .env}"
: "${HF_MODEL_FILE:?Missing HF_MODEL_FILE in .env}"
: "${LLAMA_CPP_DIR:?Missing LLAMA_CPP_DIR in .env}"
: "${MODEL_DIR:?Missing MODEL_DIR in .env}"
: "${LLM_PORT:?Missing LLM_PORT in .env}"
: "${LLM_ALIAS:?Missing LLM_ALIAS in .env}"
: "${LLM_CTX_SIZE:?Missing LLM_CTX_SIZE in .env}"

repo_safe="${HF_REPO_ID//\//--}"
model_path="$MODEL_DIR/$repo_safe/$HF_MODEL_FILE"
if [[ ! -f "$model_path" ]]; then
    echo "Model file is missing: $model_path" >&2
    exit 1
fi

tailscale_ip=""
for _ in $(seq 1 30); do
    tailscale_ip="$(tailscale ip -4 2>/dev/null || true)"
    [[ -n "$tailscale_ip" ]] && break
    sleep 2
done
if [[ -z "$tailscale_ip" ]]; then
    echo "Tailscale IPv4 address is not available." >&2
    exit 1
fi

exec "$LLAMA_CPP_DIR/build/bin/llama-server" \
    -m "$model_path" \
    --host "$tailscale_ip" \
    --port "$LLM_PORT" \
    --alias "$LLM_ALIAS" \
    --ctx-size "$LLM_CTX_SIZE"
