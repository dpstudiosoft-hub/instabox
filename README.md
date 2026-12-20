# Instabox VPS model setup

This repository bootstraps a CPU `llama.cpp` GGUF server on Ubuntu or Debian.
The server binds only to the VPS's Tailscale IPv4 address and runs as a
systemd service.

## Configure

Edit `.env` and replace `HF_REPO_ID` and `HF_MODEL_FILE` with the exact
Hugging Face repository and GGUF filename. Check the model card for runtime
compatibility and any required sidecar files. The current model name alone
does not identify a verifiable Hugging Face repository.

Do not put Hugging Face tokens or Tailscale auth keys in `.env`. For a gated
Hugging Face model, authenticate as the same Linux user with the Hugging Face
CLI after the bootstrap has created its virtual environment:

```bash
./.runtime/venv/bin/hf auth login
```

## Install and start

Clone this private repository onto an Ubuntu or Debian VPS, edit `.env`, then
run:

```bash
cd instabox
bash setup_vps.sh
```

The script installs build dependencies, builds `llama.cpp`, downloads and
smoke-tests the GGUF, installs Tailscale, then enables and starts
`instabox-llm.service`. On first Tailscale enrollment, finish the login step
shown by Tailscale and rerun the script.

The service starts on boot. Check status and logs with:

```bash
sudo systemctl status instabox-llm
sudo journalctl -u instabox-llm -f
```

Use the VPS's Tailscale DNS name, not the laptop's name. Restrict access to
port 8080 to your laptop in your tailnet access policy. To stream a response
from the laptop:

```bash
curl -N http://<VPS-Tailscale-hostname>:8080/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "local-llm",
    "messages": [{"role": "user", "content": "Say hello."}],
    "max_tokens": 128,
    "stream": true
  }'
```
