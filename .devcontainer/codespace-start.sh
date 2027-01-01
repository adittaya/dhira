#!/bin/bash
# =============================================================================
# Dhira Codespace Start Script (runs on every Codespace start)
# =============================================================================
set -e

echo "=== Dhira Codespace Start ==="

# Configure git authentication for private repo access
if [ -n "$GITHUB_ADMIN_TOKEN" ]; then
  git config --global url."https://x-access-token:${GITHUB_ADMIN_TOKEN}@github.com/".insteadOf "https://github.com/"
  echo "Git authentication configured"
fi

cd /workspaces/dhira

# Get current commit SHA before pull
CURRENT_SHA=$(git rev-parse HEAD)
echo "Current commit: $CURRENT_SHA"

# Pull latest changes from main
echo "Pulling latest changes from GitHub repository..."
git pull --ff-only origin main || {
  echo "WARNING: git pull failed, continuing with current code"
}

# Get new commit SHA after pull
NEW_SHA=$(git rev-parse HEAD)
echo "New commit: $NEW_SHA"

# Check if code changed
if [ "$CURRENT_SHA" != "$NEW_SHA" ]; then
  echo "Code changed. Re-installing dependencies..."
  pnpm install --frozen-lockfile || pnpm install
  echo "Dependencies updated"
  echo "Rebuilding TypeScript packages..."
  pnpm run build
fi

# Kill any existing backend process
if [ -f /tmp/dhira-backend.pid ]; then
  OLD_PID=$(cat /tmp/dhira-backend.pid)
  if kill -0 "$OLD_PID" 2>/dev/null; then
    kill "$OLD_PID" 2>/dev/null || true
    sleep 2
    echo "Old backend process killed"
  fi
fi

# Start the backend
echo "Starting Dhira backend..."
nohup node apps/dhira-backend/dist/index.js >> /tmp/dhira-backend.log 2>&1 </dev/null &
PID=$!
echo $PID > /tmp/dhira-backend.pid
disown $PID 2>/dev/null || true

# Wait for backend to be ready
echo "Waiting for backend to be ready..."
for i in $(seq 1 30); do
  if curl -s http://127.0.0.1:3000/health > /dev/null 2>&1; then
    echo "Backend is READY!"
    curl -s http://127.0.0.1:3000/health
    echo ""
    exit 0
  fi
  sleep 2
done
echo "Backend failed to start"
tail -20 /tmp/dhira-backend.log
exit 1
