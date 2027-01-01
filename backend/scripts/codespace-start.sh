#!/usr/bin/env bash
#
# Codespaces postStartCommand launcher.
# Ensures the backend environment exists and starts FastAPI in the background
# so existing Codespaces restart automatically without reinstalling
# dependencies on every start.
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DHIRA_LOG_PREFIX="codespace-start"
# shellcheck source=lib/log.sh
source "$SCRIPT_DIR/lib/log.sh"
dhira_install_error_trap

cd "$BACKEND_DIR"
LOG_FILE="${DHIRA_BACKEND_LOG:-/tmp/dhira-backend.log}"
PID_FILE="${DHIRA_BACKEND_PID_FILE:-/tmp/dhira-backend.pid}"
PORT="${API_PORT:-8000}"
START_TIMEOUT="${DHIRA_START_TIMEOUT:-180}"
VENV_PY="$BACKEND_DIR/.venv/bin/python"
REPO_UPDATED=0

# ---- Configure git authentication for private repository access ----
# If GITHUB_ADMIN_TOKEN is set (Codespace secret), use it to authenticate
# git pull from the private repository. No token values are printed or logged.
if [[ -n "${GITHUB_ADMIN_TOKEN:-}" ]]; then
  git config --local http.https://github.com.extraheader "Authorization: Basic $(printf '%s' "${GITHUB_ADMIN_TOKEN}" | base64 | tr -d '\n')"
  dhira_log "Git authentication configured for private repository access"
fi

# ---- Always pull latest code from the repository ----
# Ensures the Codespace backend runs the most recent committed code.
# Runs on every Codespace start so the fleet stays in sync with the repo.
dhira_stage_begin "repo.sync" "pull latest code from GitHub repository"
if git -C "$BACKEND_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  CURRENT_SHA="$(git -C "$BACKEND_DIR" rev-parse HEAD 2>/dev/null || echo "")"
  # git pull --ff-only fails safely if there are local changes or non-fast-forward;
  # we treat that as "no update" rather than failing the whole startup.
  if git -C "$BACKEND_DIR" pull --ff-only >/dev/null 2>&1; then
    NEW_SHA="$(git -C "$BACKEND_DIR" rev-parse HEAD 2>/dev/null || echo "")"
    if [[ -n "$CURRENT_SHA" && -n "$NEW_SHA" && "$CURRENT_SHA" != "$NEW_SHA" ]]; then
      dhira_log "Repository updated: ${CURRENT_SHA:0:8} -> ${NEW_SHA:0:8}"
      REPO_UPDATED=1
    else
      dhira_log "Repository already at ${NEW_SHA:0:8}"
    fi
  else
    dhira_log "git pull --ff-only not possible (local changes or non-fast-forward); keeping current code"
  fi
else
  dhira_log "Not a git repository; skipping pull"
fi
dhira_stage_ok "Repository sync complete"

# ---- Re-install dependencies if pyproject.toml changed ----
if [[ "${REPO_UPDATED}" -eq 1 ]]; then
  if git -C "$BACKEND_DIR" diff --name-only "$CURRENT_SHA" "$NEW_SHA" -- pyproject.toml >/dev/null 2>&1; then
    dhira_log "pyproject.toml changed; re-running dependency setup"
    DHIRA_PYTHON_BIN="$VENV_PY" dhira_run "run backend setup" bash "$SCRIPT_DIR/setup.sh"
  else
    dhira_log "pyproject.toml unchanged; skipping dependency setup"
  fi
fi

dhira_stage_begin "launch.preflight" "check existing backend and environment"
if "$DHIRA_PYTHON_BIN" "$SCRIPT_DIR/lib/wait_local_backend.py" "$PORT" >/dev/null 2>&1; then
  # If repo updated, restart the existing backend to pick up new code.
  if [[ "${REPO_UPDATED}" -eq 1 ]]; then
    OLD_PID="$(cat "$PID_FILE" 2>/dev/null || echo "")"
    if [[ -n "$OLD_PID" ]] && kill -0 "$OLD_PID" 2>/dev/null; then
      dhira_log "Restarting backend to pick up updated code (old pid=$OLD_PID)"
      kill "$OLD_PID" 2>/dev/null || true
      sleep 2
    fi
  else
    dhira_emit_event "codespace.start" "skipped" "detect running backend" \
      "Backend already healthy on port ${PORT}; skipping start"
    dhira_log "Backend is already healthy on port ${PORT}; skipping start"
    dhira_stage_ok "Existing backend healthy"
    exit 0
  fi
fi

VENV_PY="$BACKEND_DIR/.venv/bin/python"
if [[ ! -x "$VENV_PY" ]] || \
   ! "$VENV_PY" -c "import fastapi, uvicorn, sqlalchemy" >/dev/null 2>&1; then
  dhira_log "Backend environment missing or incomplete; running setup script"
  DHIRA_PYTHON_BIN="$DHIRA_PYTHON_BIN" dhira_run "run backend setup" bash "$SCRIPT_DIR/setup.sh"
fi
export DHIRA_PYTHON_BIN="$VENV_PY"
dhira_run "verify backend runtime imports" "$VENV_PY" -c \
  "import fastapi, uvicorn, sqlalchemy; print('runtime imports available')"
dhira_stage_ok "Environment ready"

dhira_log "Runtime enrollment skipped (no Cloudflare broker; credentials read from environment only)"

# ---- Start the Codespace command gateway (private port 8765) ----
# Provides authenticated remote command execution via GitHub's native
# private port forwarding (X-Github-Token). Starts once and restarts on crash.
GATEWAY_LOG="${DHIRA_CMD_GATEWAY_LOG:-/tmp/dhira-cmd-gateway.log}"
GATEWAY_PID_FILE="${DHIRA_CMD_GATEWAY_PID_FILE:-/tmp/dhira-cmd-gateway.pid}"
GATEWAY_PY="$BACKEND_DIR/.venv/bin/python"

if [[ -f "$GATEWAY_PID_FILE" ]] && kill -0 "$(cat "$GATEWAY_PID_FILE")" 2>/dev/null; then
  dhira_log "Command gateway already running (pid $(cat "$GATEWAY_PID_FILE")); skipping start"
else
  : > "$GATEWAY_LOG"
  nohup "$GATEWAY_PY" "$SCRIPT_DIR/lib/cmd_gateway.py" >>"$GATEWAY_LOG" 2>&1 </dev/null &
  gw_pid=$!
  echo "$gw_pid" > "$GATEWAY_PID_FILE"
  dhira_log "Command gateway launched (pid $gw_pid) on port 8765"
fi

# Restart loop: if the gateway process dies, respawn it.
nohup bash -c '
  while true; do
    gw_pid_file="'"$GATEWAY_PID_FILE"'"
    gw_log="'"$GATEWAY_LOG"'"
    gw_py="'"$GATEWAY_PY"'"
    gw_script="'"$SCRIPT_DIR/lib/cmd_gateway.py"'"
    if [[ -f "$gw_pid_file" ]] && kill -0 "$(cat "$gw_pid_file")" 2>/dev/null; then
      sleep 5
      continue
    fi
    : > "$gw_log"
    nohup "$gw_py" "$gw_script" >>"$gw_log" 2>&1 </dev/null &
    new_pid=$!
    echo "$new_pid" > "$gw_pid_file"
    echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) [cmd-gateway] respawned pid=$new_pid" >> "$gw_log"
    sleep 2
  done' >>"$GATEWAY_LOG" 2>&1 </dev/null &

dhira_stage_begin "server.launch" "start backend process and wait for readiness"
: > "$LOG_FILE"
nohup bash "$BACKEND_DIR/start.sh" >>"$LOG_FILE" 2>&1 </dev/null &
pid=$!
echo "$pid" > "$PID_FILE"
dhira_emit_event "server.launched" "running" "launch backend start.sh" \
  "Backend launch requested pid=$pid pid_file=$PID_FILE"
dhira_run "wait for backend health and readiness" \
  "$DHIRA_PYTHON_BIN" "$SCRIPT_DIR/lib/wait_ready.py" "$PORT" "$START_TIMEOUT"
if ! kill -0 "$pid" 2>/dev/null; then
  dhira_stage_fail "Backend launch process exited before becoming ready (see $LOG_FILE)" 1
  exit 1
fi
dhira_emit_event "codespace.start" "success" "start backend in Codespace" \
  "Backend healthy and ready on port ${PORT} (pid ${pid})"
dhira_stage_ok "Backend launched and verified"
