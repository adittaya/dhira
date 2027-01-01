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

# Install npm dependencies
echo "Installing npm dependencies..."
cd /workspaces/dhira
pnpm install --frozen-lockfile

# Build TypeScript packages
echo "Building TypeScript packages..."
pnpm run build

echo "=== Dhira Codespace Setup Complete ==="
