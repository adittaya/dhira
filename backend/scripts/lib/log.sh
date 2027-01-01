#!/usr/bin/env bash
# Structured logging + telemetry helpers shared by setup/startup scripts.
# Every stage/command emits sanitized JSONL events consumed by the control
# plane/backend and grouped into per-operation execution logs.
# shellcheck shell=bash

DHIRA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DHIRA_EVENT_FILE="${DHIRA_EVENT_FILE:-/tmp/dhira-infra-events.jsonl}"
DHIRA_RUN_ID="${DHIRA_RUN_ID:-$(date -u +%s)-$$}"
DHIRA_PYTHON_BIN="${DHIRA_PYTHON_BIN:-python3}"
DHIRA_LOG_PREFIX="${DHIRA_LOG_PREFIX:-dhira}"
export DHIRA_EVENT_FILE DHIRA_RUN_ID
export DHIRA_HEARTBEAT_SECONDS="${DHIRA_HEARTBEAT_SECONDS:-15}"
DHIRA_STAGE_ACTIVE=0
DHIRA_CURRENT_STAGE=""
DHIRA_CURRENT_ACTION=""
DHIRA_STAGE_STARTED_MS=0
DHIRA_HEARTBEAT_PID=""
DHIRA_HEARTBEAT_STOP=""
DHIRA_ECHO_EVENTS=1

dhira_ts() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

dhira_now_ms() {
  local value
  value="$(date +%s%3N 2>/dev/null || true)"
  if [[ "$value" =~ ^[0-9]+$ ]]; then
    printf '%s' "$value"
  else
    printf '%s000' "$(date +%s)"
  fi
}

dhira_log() {
  printf '%s [%s] %s\n' "$(dhira_ts)" "${DHIRA_LOG_PREFIX:-dhira}" "$*"
}

dhira_sanitize_file() {
  local source="$1"
  if [[ ! -s "$source" ]]; then
    return 0
  fi
  if ! "$DHIRA_PYTHON_BIN" "$DHIRA_LIB_DIR/event_emit.py" --redact-stdin <"$source" 2>/dev/null; then
    # Never fail a build because sanitization helper had an issue; still avoid
    # spewing uncontrolled content.
    printf '[sanitization unavailable]\n'
  fi
}

dhira_emit_event() {
  local event_type="$1"
  local status="$2"
  local action="$3"
  shift 3
  local message="${1:-}"
  if [[ $# -gt 0 ]]; then shift; fi
  local args=(
    --event-file "$DHIRA_EVENT_FILE"
    --event-type "$event_type"
    --stage "$DHIRA_CURRENT_STAGE"
    --action "$action"
    --status "$status"
    --message "$message"
    --run-id "$DHIRA_RUN_ID"
  )
  if [[ "${DHIRA_ECHO_EVENTS}" != "1" ]]; then
    args+=(--quiet)
  fi
  "$DHIRA_PYTHON_BIN" "$DHIRA_LIB_DIR/event_emit.py" "${args[@]}" "$@" >/dev/null 2>&1 || true
}

dhira_start_heartbeat() {
  local interval="${DHIRA_HEARTBEAT_SECONDS:-15}"
  [[ "$interval" =~ ^[0-9]+$ ]] || interval=15
  if [[ "$interval" -le 0 ]]; then return 0; fi
  DHIRA_HEARTBEAT_STOP="$(mktemp "${TMPDIR:-/tmp}/dhira-hb-XXXXXX")"
  (
    while [[ -f "$DHIRA_HEARTBEAT_STOP" ]]; do
      sleep "$interval"
      [[ -f "$DHIRA_HEARTBEAT_STOP" ]] || exit 0
      "$DHIRA_PYTHON_BIN" "$DHIRA_LIB_DIR/event_emit.py" \
        --event-file "$DHIRA_EVENT_FILE" \
        --event-type "stage.heartbeat" \
        --stage "$DHIRA_CURRENT_STAGE" \
        --action "${DHIRA_CURRENT_ACTION:-heartbeat}" \
        --status "running" \
        --message "still running" \
        --run-id "$DHIRA_RUN_ID" \
        --quiet >/dev/null 2>&1 || true
    done
  ) &
  DHIRA_HEARTBEAT_PID=$!
}

dhira_stop_heartbeat() {
  if [[ -n "$DHIRA_HEARTBEAT_STOP" ]]; then
    rm -f "$DHIRA_HEARTBEAT_STOP" 2>/dev/null || true
    DHIRA_HEARTBEAT_STOP=""
  fi
  if [[ -n "$DHIRA_HEARTBEAT_PID" ]]; then
    kill "$DHIRA_HEARTBEAT_PID" 2>/dev/null || true
    wait "$DHIRA_HEARTBEAT_PID" 2>/dev/null || true
    DHIRA_HEARTBEAT_PID=""
  fi
}

dhira_heartbeat_cleanup() {
  dhira_stop_heartbeat
}

dhira_stage_begin() {
  DHIRA_CURRENT_STAGE="$1"
  DHIRA_CURRENT_ACTION="${2:-$1}"
  DHIRA_STAGE_STARTED_MS="$(dhira_now_ms)"
  DHIRA_STAGE_ACTIVE=1
  dhira_stop_heartbeat
  dhira_start_heartbeat
  printf '%s [%s] STAGE START: %s\n' "$(dhira_ts)" "${DHIRA_LOG_PREFIX:-dhira}" "$DHIRA_CURRENT_STAGE"
  dhira_emit_event "stage.started" "running" "$DHIRA_CURRENT_ACTION" "started ${DHIRA_CURRENT_STAGE}"
}

dhira_stage_ok() {
  local message="${1:-}"
  local now elapsed
  now="$(dhira_now_ms)"
  elapsed=$(( now - ${DHIRA_STAGE_STARTED_MS:-$now} ))
  if [[ "$elapsed" -lt 0 ]]; then elapsed=0; fi
  dhira_stop_heartbeat
  printf '%s [%s] STAGE OK: %s (%sms)\n' "$(dhira_ts)" "${DHIRA_LOG_PREFIX:-dhira}" "${DHIRA_CURRENT_STAGE:-unknown}" "$elapsed"
  dhira_emit_event "stage.completed" "success" "${DHIRA_CURRENT_ACTION:-$DHIRA_CURRENT_STAGE}" \
    "${message:-completed ${DHIRA_CURRENT_STAGE}}" --duration-ms "$elapsed"
  DHIRA_STAGE_ACTIVE=0
}

dhira_stage_fail() {
  local message="${1:-stage failed}"
  local exit_code="${2:-1}"
  local now elapsed
  now="$(dhira_now_ms)"
  elapsed=$(( now - ${DHIRA_STAGE_STARTED_MS:-$now} ))
  if [[ "$elapsed" -lt 0 ]]; then elapsed=0; fi
  dhira_stop_heartbeat
  printf '%s [%s] STAGE FAIL: %s (%sms): %s\n' "$(dhira_ts)" "${DHIRA_LOG_PREFIX:-dhira}" "${DHIRA_CURRENT_STAGE:-unknown}" "$elapsed" "$message" >&2
  dhira_emit_event "stage.failed" "failed" "${DHIRA_CURRENT_ACTION:-$DHIRA_CURRENT_STAGE}" \
    "$message" --duration-ms "$elapsed" --exit-code "$exit_code"
  DHIRA_STAGE_ACTIVE=0
}

dhira_run() {
  # Usage: dhira_run "action description" command [args...]
  # Captures and sanitizes stdout/stderr, emits real start/completion events
  # with exit code and duration, and preserves command failure status.
  local action="$1"
  shift
  local out_file err_file start_ms end_ms status cmd_display
  out_file="$(mktemp "${TMPDIR:-/tmp}/dhira-stdout-XXXXXX")"
  err_file="$(mktemp "${TMPDIR:-/tmp}/dhira-stderr-XXXXXX")"
  start_ms="$(dhira_now_ms)"
  cmd_display="$(printf '%q ' "$@")"
  cmd_display="${cmd_display% }"
  DHIRA_CURRENT_ACTION="$action"
  dhira_emit_event "command.started" "running" "$action" "Running: $action" \
    --command "$cmd_display"
  set +e
  "$@" >"$out_file" 2>"$err_file"
  status=$?
  set -e
  end_ms="$(dhira_now_ms)"
  local duration=$(( end_ms - start_ms ))
  if [[ "$duration" -lt 0 ]]; then duration=0; fi
  if [[ -s "$out_file" ]]; then
    dhira_sanitize_file "$out_file"
  fi
  if [[ -s "$err_file" ]]; then
    dhira_sanitize_file "$err_file" >&2
  fi
  if [[ "$status" -eq 0 ]]; then
    dhira_emit_event "command.completed" "success" "$action" "Completed: $action" \
      --duration-ms "$duration" --exit-code 0 \
      --stdout-file "$out_file" --stderr-file "$err_file"
  else
    local err_excerpt
    err_excerpt="$(head -c 280 "$err_file" | tr '\n' ' ' | "$DHIRA_PYTHON_BIN" "$DHIRA_LIB_DIR/event_emit.py" --redact-stdin 2>/dev/null || true)"
    dhira_emit_event "command.failed" "failed" "$action" \
      "Command failed (exit ${status}): $action" \
      --duration-ms "$duration" --exit-code "$status" \
      --stdout-file "$out_file" --stderr-file "$err_file"
    dhira_error "stage '${DHIRA_CURRENT_STAGE:-initialization}' command failed (exit ${status}): $action ${err_excerpt}"
  fi
  rm -f "$out_file" "$err_file"
  return "$status"
}

dhira_error() {
  printf '%s [%s] ERROR: %s\n' "$(dhira_ts)" "${DHIRA_LOG_PREFIX:-dhira}" "$*" >&2
}

dhira_install_error_trap() {
  trap 'dhira_on_error $? $LINENO' ERR
  trap 'dhira_heartbeat_cleanup' EXIT
}

dhira_on_error() {
  local exit_code="$1" line="$2"
  trap - ERR
  if [[ "${DHIRA_STAGE_ACTIVE:-0}" == "1" ]]; then
    dhira_stage_fail "stage '${DHIRA_CURRENT_STAGE:-initialization}' failed (exit ${exit_code}, line ${line})" "$exit_code"
  else
    dhira_error "stage '${DHIRA_CURRENT_STAGE:-initialization}' failed (exit ${exit_code}, line ${line})"
  fi
  dhira_heartbeat_cleanup
  exit "$exit_code"
}
