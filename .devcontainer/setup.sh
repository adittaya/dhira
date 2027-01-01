#!/bin/bash
# =============================================================================
# Dhira Codespace Setup Script (runs once on Codespace creation)
# =============================================================================
set -Eeuo pipefail

echo "=== Dhira Codespace Setup ==="

# Configure git authentication for private repo access
if [ -n "${GITHUB_ADMIN_TOKEN:-}" ]; then
  git config --global url."https://x-access-token:${GITHUB_ADMIN_TOKEN}@github.com/".insteadOf "https://github.com/"
  echo "Git authentication configured"
fi

cd /workspaces/dhira

echo "Pulling latest code from GitHub repository..."
git pull --ff-only origin main || echo "WARNING: git pull failed, continuing with current code"

echo "Installing ngrok agent..."
if ! command -v ngrok >/dev/null 2>&1; then
  curl -fsSL https://ngrok-agent.s3.amazonaws.com/ngrok.asc \
    | sudo tee /etc/apt/trusted.gpg.d/ngrok.asc >/dev/null
  echo "deb https://ngrok-agent.s3.amazonaws.com bookworm main" \
    | sudo tee /etc/apt/sources.list.d/ngrok.list >/dev/null
  sudo apt-get update
  sudo apt-get install -y ngrok
fi
ngrok version

echo "Installing pnpm dependencies..."
pnpm install --frozen-lockfile

echo "Building TypeScript packages..."
pnpm run build

echo "=== Dhira Codespace Setup Complete ==="
