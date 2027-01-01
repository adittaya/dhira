#!/bin/bash
# =============================================================================
# Dhira Codespace Start Script (runs on every Codespace start)
# =============================================================================
set -e

STATUS_FILE="/tmp/dhira-deploy-status.json"

# Initialize deployment status
write_status() {
  local step="$1"
  local status="$2"  # "pending", "in_progress", "completed", "failed"
  local message="$3"
  cat > "$STATUS_FILE" << EOF
{
  "step": "$step",
  "status": "$status",
  "message": "$message",
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "steps": {
    "git_auth": "$([ -f /tmp/dhira-step-git-auth.done ] && echo "completed" || echo "pending")",
    "git_pull": "$([ -f /tmp/dhira-step-git-pull.done ] && echo "completed" || echo "pending")",
    "npm_install": "$([ -f /tmp/dhira-step-npm-install.done ] && echo "completed" || echo "pending")",
    "ts_build": "$([ -f /tmp/dhira-step-ts-build.done ] && echo "completed" || echo "pending")",
    "backend_start": "$([ -f /tmp/dhira-step-backend-start.done ] && echo "completed" || echo "pending")",
    "health_check": "$([ -f /tmp/dhira-step-health-check.done ] && echo "completed" || echo "pending")"
  }
}
EOF
}

mark_step_done() {
  touch "/tmp/dhira-step-$1.done"
  write_status "$1" "completed" "$2"
}

mark_step_in_progress() {
  write_status "$1" "in_progress" "$2"
}

mark_step_failed() {
  write_status "$1" "failed" "$2"
}

# Initialize all steps as pending
write_status "start" "in_progress" "Codespace startup initiated"

echo "=== Dhira Codespace Start ==="

# Step 1: Configure git authentication
mark_step_in_progress "git_auth" "Configuring git authentication"
if [ -n "$ADMIN_TOKEN" ]; then
  git config --global url."https://x-access-token:${ADMIN_TOKEN}@github.com/".insteadOf "https://github.com/"
  echo "Git authentication configured"
else
  echo "Repository is public, no git authentication needed"
fi
mark_step_done "git_auth" "Git authentication configured"

# Step 2: Pull latest code
cd /workspaces/dhira
mark_step_in_progress "git_pull" "Pulling latest changes from GitHub repository"
CURRENT_SHA=$(git rev-parse HEAD)
echo "Current commit: $CURRENT_SHA"
git pull --ff-only origin main || {
  echo "WARNING: git pull failed, continuing with current code"
  mark_step_failed "git_pull" "git pull failed"
}
NEW_SHA=$(git rev-parse HEAD)
echo "New commit: $NEW_SHA"
mark_step_done "git_pull" "Pulled latest code from GitHub"

# Step 3: Install dependencies if code changed
if [ "$CURRENT_SHA" != "$NEW_SHA" ]; then
  echo "Code changed. Re-installing dependencies..."
  mark_step_in_progress "npm_install" "Installing npm dependencies"
  pnpm install --frozen-lockfile || pnpm install
  echo "Dependencies updated"
  mark_step_done "npm_install" "Dependencies installed"
else
  echo "No code changes detected, skipping npm install"
  mark_step_done "npm_install" "Dependencies up to date"
fi

# Step 3b: Build TypeScript if dist doesn't exist
mark_step_in_progress "ts_build" "Building TypeScript packages"
if [ ! -f "apps/dhira-backend/dist/index.js" ]; then
  echo "Building TypeScript packages (dist not found)..."
  pnpm run build
  echo "TypeScript packages built"
else
  echo "TypeScript dist already exists, skipping build"
fi
mark_step_done "ts_build" "TypeScript packages built"

# Step 4: Kill any existing backend process
if [ -f /tmp/dhira-backend.pid ]; then
  OLD_PID=$(cat /tmp/dhira-backend.pid)
  if kill -0 "$OLD_PID" 2>/dev/null; then
    kill "$OLD_PID" 2>/dev/null || true
    sleep 2
    echo "Old backend process killed"
  fi
fi

# Step 5: Start the backend
mark_step_in_progress "backend_start" "Starting Dhira backend"
echo "Starting Dhira backend..."
nohup PORT=8001 node apps/dhira-backend/dist/index.js >> /tmp/dhira-backend.log 2>&1 </dev/null &
PID=$!
echo $PID > /tmp/dhira-backend.pid
disown $PID 2>/dev/null || true
mark_step_done "backend_start" "Dhira backend started (PID: $PID)"

# Step 6: Wait for backend to be ready
mark_step_in_progress "health_check" "Waiting for backend to be ready"
echo "Waiting for backend to be ready..."
for i in $(seq 1 30); do
  if curl -s http://127.0.0.1:8001/health > /dev/null 2>&1; then
    echo "Backend is READY!"
    curl -s http://127.0.0.1:8001/health
    echo ""
    mark_step_done "health_check" "Backend health check passed"
    exit 0
  fi
  sleep 2
done
echo "Backend failed to start"
mark_step_failed "health_check" "Backend health check failed"
tail -20 /tmp/dhira-backend.log
exit 1