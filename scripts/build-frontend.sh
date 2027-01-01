#!/usr/bin/env bash
# Build the Dhira frontend using Vite
set -euo pipefail

echo "Building Dhira frontend (Vite)..."
pnpm --filter @dhira/dsh-web-frontend build

echo "Frontend built successfully"
