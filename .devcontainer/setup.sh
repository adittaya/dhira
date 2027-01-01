#!/bin/bash
# =============================================================================
# Dhira Codespace Setup Script (runs once on Codespace creation)
# =============================================================================
set -e

echo "=== Dhira Codespace Setup ==="

# Configure git authentication for private repo access
if [ -n "$GITHUB_ADMIN_TOKEN" ]; then
  git config --global url."https://x-access-token:${GITHUB_ADMIN_TOKEN}@github.com/".insteadOf "https://github.com/"
  echo "Git authentication configured"
fi

cd /workspaces/dhira

# Pull latest code from GitHub repository
echo "Pulling latest code from GitHub repository..."
git pull --ff-only origin main || echo "WARNING: git pull failed, continuing with current code"

# Install npm dependencies
echo "Installing npm dependencies..."
pnpm install --frozen-lockfile

# Build TypeScript packages
echo "Building TypeScript packages..."
pnpm run build

echo "=== Dhira Codespace Setup Complete ==="
