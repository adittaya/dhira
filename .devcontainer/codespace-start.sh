#!/bin/bash
# =============================================================================
# Dhira Codespace Start Script (runs on every Codespace start)
# Starts the backend and publishes it through a dedicated ngrok HTTPS tunnel.
# =============================================================================
set -Eeuo pipefail

STATUS_FILE="/tmp/dhira-deploy-status.json"
BACKEND_PORT="${PORT:-8001}"

write_status() {
  local step="$1"
  local status="$2"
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

write_status "start" "in_progress" "Codespace startup initiated"
echo "=== Dhira Codespace Start ==="

# Step 1: Configure git authentication
mark_step_in_progress "git_auth" "Configuring git authentication"
if [ -n "${GITHUB_ADMIN_TOKEN:-}" ]; then
  git config --global url."https://x-access-token:${GITHUB_ADMIN_TOKEN}@github.com/".insteadOf "https://github.com/"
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
if git pull --ff-only origin main; then
  NEW_SHA=$(git rev-parse HEAD)
  echo "New commit: $NEW_SHA"
  mark_step_done "git_pull" "Pulled latest code from GitHub"
else
  echo "WARNING: git pull failed, continuing with current code"
  NEW_SHA=$(git rev-parse HEAD)
  echo "New commit: $NEW_SHA (unchanged)"
  mark_step_failed "git_pull" "git pull failed"
fi

# Step 3: Install dependencies
mark_step_in_progress "npm_install" "Installing pnpm dependencies"
pnpm install --frozen-lockfile
mark_step_done "npm_install" "Dependencies installed"

# Step 4: Build TypeScript packages
mark_step_in_progress "ts_build" "Building TypeScript packages"
pnpm run build
mark_step_done "ts_build" "TypeScript packages built"

# Stop previous processes before starting replacements.
for pid_file in /tmp/dhira-backend.pid /tmp/dhira-ngrok.pid; do
  if [ -f "$pid_file" ]; then
    OLD_PID=$(cat "$pid_file")
    if kill -0 "$OLD_PID" 2>/dev/null; then
      kill "$OLD_PID" 2>/dev/null || true
      sleep 1
    fi
    rm -f "$pid_file"
  fi
done

# Step 5: Start the dedicated ngrok endpoint.
PUBLIC_URL=""
if [ "${NGROK_ENABLED:-true}" = "true" ]; then
  mark_step_in_progress "ngrok_tunnel" "Starting ngrok HTTPS tunnel"
  if [ -z "${NGROK_AUTHTOKEN:-}" ]; then
    echo "ERROR: NGROK_AUTHTOKEN is missing."
    echo "Add NGROK_AUTHTOKEN as a GitHub Codespaces secret, then restart this Codespace."
    mark_step_failed "ngrok_tunnel" "NGROK_AUTHTOKEN is missing"
    exit 1
  fi
  if ! command -v ngrok >/dev/null 2>&1; then
    echo "ERROR: ngrok is not installed. Rebuild the Codespace container."
    mark_step_failed "ngrok_tunnel" "ngrok executable is missing"
    exit 1
  fi

  ngrok config add-authtoken "$NGROK_AUTHTOKEN" >/dev/null
  if [ -n "${NGROK_DOMAIN:-}" ]; then
    if [[ "$NGROK_DOMAIN" == https://* ]]; then
      NGROK_URL="$NGROK_DOMAIN"
    else
      NGROK_URL="https://$NGROK_DOMAIN"
    fi
  else
    # ngrok assigns the account's stable dev domain automatically.
    NGROK_URL="https://"
  fi

  nohup ngrok http "$BACKEND_PORT" --url "$NGROK_URL" \
    >> /tmp/dhira-ngrok.log 2>&1 </dev/null &
  NGROK_PID=$!
  echo "$NGROK_PID" > /tmp/dhira-ngrok.pid

  echo "Waiting for ngrok to establish its HTTPS endpoint..."
  for i in $(seq 1 30); do
    if ! kill -0 "$NGROK_PID" 2>/dev/null; then
      echo "ngrok exited unexpectedly:"
      tail -40 /tmp/dhira-ngrok.log || true
      mark_step_failed "ngrok_tunnel" "ngrok process exited"
      exit 1
    fi
    TUNNELS_JSON=$(curl -fsS http://127.0.0.1:4040/api/tunnels 2>/dev/null || true)
    if [ -n "$TUNNELS_JSON" ]; then
      PUBLIC_URL=$(node -e 'const d=JSON.parse(process.argv[1]); const t=(d.tunnels||[]).find(x=>x.proto==="https"); if(t) process.stdout.write(t.public_url)' "$TUNNELS_JSON" 2>/dev/null || true)
      if [[ "$PUBLIC_URL" == https://* ]]; then
        break
      fi
    fi
    sleep 2
  done

  if [[ "$PUBLIC_URL" != https://* ]]; then
    echo "ERROR: ngrok did not publish an HTTPS endpoint."
    tail -40 /tmp/dhira-ngrok.log || true
    mark_step_failed "ngrok_tunnel" "Timed out waiting for ngrok HTTPS endpoint"
    exit 1
  fi
  mark_step_done "ngrok_tunnel" "ngrok HTTPS endpoint ready: $PUBLIC_URL"
  echo "Dhira public worker URL: $PUBLIC_URL"
else
  echo "NGROK_ENABLED=false; using the configured Codespaces URL fallback."
fi

# Step 6: Start backend only after the public URL is known.
mark_step_in_progress "backend_start" "Starting Dhira backend on port $BACKEND_PORT"
echo "Starting Dhira backend on port $BACKEND_PORT..."
CURRENT_URL="$PUBLIC_URL" PORT="$BACKEND_PORT" HOST=0.0.0.0 \
  nohup node apps/dhira-backend/dist/index.js \
  >> /tmp/dhira-backend.log 2>&1 </dev/null &
BACKEND_PID=$!
echo "$BACKEND_PID" > /tmp/dhira-backend.pid
disown "$BACKEND_PID" 2>/dev/null || true
mark_step_done "backend_start" "Dhira backend started (PID: $BACKEND_PID)"

# Step 7: Wait for process liveness, not dependency readiness.
# External Supabase/Tigris outages must not be mistaken for a failed Node process.
mark_step_in_progress "health_check" "Waiting for backend process to become live"
echo "Waiting for backend process to become live..."
for i in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:$BACKEND_PORT/health/live" >/dev/null 2>&1; then
    echo "Backend process is LIVE."
    curl -fsS "http://127.0.0.1:$BACKEND_PORT/health/live"
    echo ""
    if [ -n "$PUBLIC_URL" ]; then
      echo "Public HTTPS endpoint: $PUBLIC_URL"
    fi
    mark_step_done "health_check" "Backend liveness check passed"
    exit 0
  fi
  sleep 2
done

echo "Backend failed to become live."
mark_step_failed "health_check" "Backend liveness check failed"
tail -40 /tmp/dhira-backend.log || true
tail -40 /tmp/dhira-ngrok.log || true
exit 1
