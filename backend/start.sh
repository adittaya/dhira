#!/usr/bin/env bash
#
# DHIRA backend startup script (GitHub Codespaces + CI).
#
# Dependencies are installed once by backend/scripts/setup.sh (Codespaces
# postCreateCommand / CI setup stage). This script validates the runtime
# configuration, checks DB connectivity, applies migrations/schema, seeds
# initial data, starts uvicorn, and verifies /health and /ready.
#
# Environment variables (set in Codespaces or passed by control plane):
#   BACKEND_BASE_URL     - Discovered dynamically (not hardcoded)
#   BACKEND_AUTH_TOKEN   - Temporary auth token for client access
#   DATABASE_URL_OVERRIDE - Explicit database URL override
#   DATABASE_URL         - Optional database URL (never printed)
#   SUPABASE_DATABASE_PASSWORD - Supabase PostgreSQL credential
#   STORAGE_BACKEND      - tigris (default) | supabase | local
#   ADMIN_ALLOWED_EMAILS - Admin allowlist
#   AGENT_HARNESS        - inprocess (recommended for Codespaces)
#   ANTIGRAVITY_*        - Locked systematic defaults
#   API_PORT             - 8000 (default)
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$SCRIPT_DIR"
if [[ -x "$BACKEND_DIR/.venv/bin/python" ]]; then
  PY="$BACKEND_DIR/.venv/bin/python"
else
  PY="${PYTHON_BIN:-python3}"
fi
export DHIRA_PYTHON_BIN="$PY"
DHIRA_LOG_PREFIX="start"
# shellcheck source=lib/log.sh
source "$SCRIPT_DIR/scripts/lib/log.sh"
dhira_install_error_trap

cd "$BACKEND_DIR"

# --- Defaults for optional env vars ---
export API_PORT="${API_PORT:-8000}"
export APP_ENVIRONMENT="${APP_ENVIRONMENT:-production}"
export LOG_LEVEL="${LOG_LEVEL:-INFO}"
export STORAGE_BACKEND="${STORAGE_BACKEND:-tigris}"
export AGENT_HARNESS="${AGENT_HARNESS:-inprocess}"

# Antigravity systematic defaults (locked for Codespaces)
export ANTIGRAVITY_NATIVE_STORAGE="${ANTIGRAVITY_NATIVE_STORAGE:-false}"
export ANTIGRAVITY_NATIVE_MCP="${ANTIGRAVITY_NATIVE_MCP:-true}"
export ANTIGRAVITY_NATIVE_EVENTS="${ANTIGRAVITY_NATIVE_EVENTS:-true}"
export ANTIGRAVITY_NATIVE_CANCEL="${ANTIGRAVITY_NATIVE_CANCEL:-true}"
export ANTIGRAVITY_NATIVE_SESSIONS="${ANTIGRAVITY_NATIVE_SESSIONS:-false}"
export ANTIGRAVITY_NATIVE_SKILLS="${ANTIGRAVITY_NATIVE_SKILLS:-true}"
export ANTIGRAVITY_NATIVE_POLICIES="${ANTIGRAVITY_NATIVE_POLICIES:-false}"
export ANTIGRAVITY_STORAGE_BUCKET="${ANTIGRAVITY_STORAGE_BUCKET:-workspaces}"
export ANTIGRAVITY_RUN_TIMEOUT_S="${ANTIGRAVITY_RUN_TIMEOUT_S:-1800}"

UVICORN_LOG="${DHIRA_UVICORN_LOG:-/tmp/dhira-uvicorn.log}"
UVICORN_TIMEOUT="${DHIRA_UVICORN_TIMEOUT:-120}"
UVICORN_PID=""
TAIL_PID=""

cleanup_children() {
  if [[ -n "$TAIL_PID" ]]; then
    kill "$TAIL_PID" 2>/dev/null || true
    wait "$TAIL_PID" 2>/dev/null || true
    TAIL_PID=""
  fi
  if [[ -n "$UVICORN_PID" ]]; then
    kill "$UVICORN_PID" 2>/dev/null || true
    wait "$UVICORN_PID" 2>/dev/null || true
    UVICORN_PID=""
  fi
}

dhira_heartbeat_cleanup() {
  dhira_stop_heartbeat
  cleanup_children
}

handle_term() {
  dhira_emit_event "server.stopping" "running" "graceful backend stop signal" \
    "Signal received; stopping uvicorn"
  if [[ -n "$UVICORN_PID" ]]; then
    kill -TERM "$UVICORN_PID" 2>/dev/null || true
  fi
  cleanup_children
  exit 0
}
trap handle_term TERM INT

dhira_stage_begin "python.check" "validate Python interpreter and runtime dependencies"
if ! command -v "$PY" >/dev/null 2>&1; then
  dhira_stage_fail "Python interpreter not found: $PY" 127
  exit 127
fi
dhira_log "Backend directory: $BACKEND_DIR"
dhira_run "check Python runtime" "$PY" --version
if ! dhira_run "verify backend dependencies" "$PY" - <<'PY'
import importlib

required = (
    "fastapi",
    "uvicorn",
    "sqlalchemy",
    "pydantic",
    "pydantic_settings",
    "httpx",
    "jwt",
    "cryptography",
    "structlog",
    "psycopg",
)
missing = []
for name in required:
    try:
        importlib.import_module(name)
    except Exception as exc:  # noqa: BLE001
        missing.append(f"{name} ({exc})")
if missing:
    print("Missing Python dependencies:")
    for item in missing:
        print(f"  - {item}")
    raise SystemExit(1)
print("all required backend dependencies import successfully")
PY
then
  dhira_stage_fail "Backend dependencies are missing in $PY. Run: bash backend/scripts/setup.sh" 1
  exit 1
fi
dhira_stage_ok "Python runtime and dependencies valid"

dhira_stage_begin "config.validate" "validate non-secret runtime configuration"
if [[ -z "${DATABASE_URL_OVERRIDE:-}" && -z "${DATABASE_URL:-}" && -z "${SUPABASE_DATABASE_PASSWORD:-}" ]]; then
  dhira_log "WARNING: no DATABASE_URL_OVERRIDE / DATABASE_URL / SUPABASE_DATABASE_PASSWORD set; using local SQLite fallback"
fi
if [[ -z "${BACKEND_AUTH_TOKEN:-}" ]]; then
  dhira_log "WARNING: BACKEND_AUTH_TOKEN is not set (control plane registers a token via bootstrap)"
fi
dhira_run "print runtime config summary" "$PY" "$SCRIPT_DIR/scripts/lib/config_summary.py"
dhira_log "Runtime config summary (no secret values printed)"
dhira_stage_ok "Runtime configuration validated"

dhira_stage_begin "database.connectivity" "verify database connection"
dhira_run "check database connectivity" "$PY" "$SCRIPT_DIR/scripts/lib/check_db.py"
dhira_stage_ok "Database connectivity verified"

dhira_stage_begin "database.migrations" "apply migrations and ensure schema"
dhira_run "apply database migrations" "$PY" -m app.migrations
dhira_run "ensure database schema" "$PY" "$SCRIPT_DIR/scripts/lib/ensure_schema.py"
dhira_stage_ok "Database migrations applied"

dhira_stage_begin "database.seed" "seed baseline data idempotently"
dhira_run "seed baseline connector/model data" "$PY" "$SCRIPT_DIR/scripts/lib/seed_data.py"
dhira_stage_ok "Baseline data seeded"

dhira_stage_begin "server.start" "launch uvicorn backend process"
: > "$UVICORN_LOG"
dhira_log "Starting uvicorn on ${API_HOST:-0.0.0.0}:${API_PORT} (environment=${APP_ENVIRONMENT})"
dhira_log "Backend URL: ${BACKEND_BASE_URL:-<not set>}"
if [[ -n "${BACKEND_AUTH_TOKEN:-}" ]]; then
  dhira_log "Auth token: <set>"
else
  dhira_log "Auth token: <not set>"
fi
"$PY" -m uvicorn app.main:app --host "${API_HOST:-0.0.0.0}" --port "$API_PORT" --proxy-headers \
  >>"$UVICORN_LOG" 2>&1 &
UVICORN_PID=$!
# Mirror uvicorn output into the Codespaces log while retaining a local capture
# for failure diagnostics.
if command -v tail >/dev/null 2>&1; then
  ( tail -n +1 -f "$UVICORN_LOG" 2>/dev/null ) &
  TAIL_PID=$!
fi
dhira_emit_event "server.launched" "running" "launch uvicorn" \
  "uvicorn pid=${UVICORN_PID} port=${API_PORT}"
dhira_stage_ok "uvicorn process launched"

dhira_stage_begin "server.verify" "verify /health and /ready"
if ! dhira_run "verify /health and /ready" \
  "$PY" "$SCRIPT_DIR/scripts/lib/wait_ready.py" "$API_PORT" "$UVICORN_TIMEOUT"; then
  if [[ -s "$UVICORN_LOG" ]]; then
    tail -n 80 "$UVICORN_LOG" >&2 || true
  fi
  dhira_stage_fail "Backend failed /health or /ready verification" 1
  cleanup_children
  exit 1
fi
dhira_emit_event "server.ready" "success" "backend ready for client traffic" \
  "uvicorn verified on port ${API_PORT}"
dhira_stage_ok "Health and readiness verified"

# Wait for the server process; signals are forwarded by handle_term above.
set +e
wait "$UVICORN_PID"
status=$?
set -e
UVICORN_PID=""
cleanup_children
if [[ "$status" -eq 0 ]]; then
  dhira_emit_event "server.stopped" "success" "uvicorn exited" "uvicorn exited normally"
else
  dhira_emit_event "server.stopped" "failed" "uvicorn exited" \
    "uvicorn exited with status ${status}" --exit-code "$status"
fi
exit "$status"
