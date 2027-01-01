#!/usr/bin/env bash
#
# DHIRA backend dependency setup script.
#
# Shared by GitHub Codespaces (.devcontainer postCreateCommand) and the CI
# setup/startup workflow so both exercise the same installation path.
# Emits sanitized structured JSONL progress/heartbeats consumed by the
# control plane and admin execution log viewer.
#
# Usage: bash backend/scripts/setup.sh [--with-dev]
#
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DHIRA_LOG_PREFIX="setup"
# shellcheck source=lib/log.sh
source "$SCRIPT_DIR/lib/log.sh"
dhira_install_error_trap

INSTALL_DEV="${DHIRA_INSTALL_DEV:-0}"
for arg in "$@"; do
  case "$arg" in
    --with-dev|--dev)
      INSTALL_DEV=1
      ;;
    --help|-h)
      cat <<'EOF'
Usage: bash backend/scripts/setup.sh [--with-dev]

Creates/reuses backend/.venv and installs dependencies from
backend/pyproject.toml. Pass --with-dev to include pytest/ruff.
EOF
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

PYTHON_BIN="${PYTHON_BIN:-python3}"
VENV_DIR="${DHIRA_VENV_DIR:-$BACKEND_DIR/.venv}"
TOTAL_START="$(dhira_now_ms)"

dhira_stage_begin "python.check" "verify Python >= 3.11 and virtualenv"
if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
  dhira_stage_fail "Python interpreter not found: $PYTHON_BIN" 127
  exit 127
fi
dhira_run "check Python version" "$PYTHON_BIN" - "$PYTHON_BIN" <<'PY'
import subprocess
import sys
raw = subprocess.check_output([sys.argv[1], "--version"], text=True, stderr=subprocess.STDOUT).strip()
print(f"Base interpreter: {raw}")
check = subprocess.run([
    sys.argv[1], "-c",
    "import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)",
])
if check.returncode != 0:
    print("Python >= 3.11 is required by backend/pyproject.toml", file=sys.stderr)
    raise SystemExit(1)
PY
if [[ ! -x "$VENV_DIR/bin/python" ]]; then
  dhira_log "Creating virtualenv at $VENV_DIR"
  dhira_run "create Python virtualenv" "$PYTHON_BIN" -m venv "$VENV_DIR"
else
  dhira_log "Reusing existing virtualenv at $VENV_DIR"
  dhira_emit_event "environment.reused" "skipped" "reuse existing virtualenv" \
    "Reusing existing virtualenv at $VENV_DIR"
fi
VENV_PY="$VENV_DIR/bin/python"
export DHIRA_PYTHON_BIN="$VENV_PY"
dhira_run "verify virtualenv interpreter" "$VENV_PY" --version
dhira_stage_ok "Python and virtualenv ready"

export PIP_DISABLE_PIP_VERSION_CHECK="${PIP_DISABLE_PIP_VERSION_CHECK:-1}"
export PYTHONUNBUFFERED="${PYTHONUNBUFFERED:-1}"

dhira_stage_begin "config.validate" "validate project configuration and paths"
if [[ ! -f "$BACKEND_DIR/pyproject.toml" ]]; then
  dhira_stage_fail "backend/pyproject.toml not found in $BACKEND_DIR" 2
  exit 2
fi
dhira_run "verify backend project files" test -f "$BACKEND_DIR/pyproject.toml"
dhira_log "Install mode: $([[ "$INSTALL_DEV" == "1" ]] && echo 'runtime+dev' || echo 'runtime')"
dhira_stage_ok "Project configuration validated"

dhira_stage_begin "dependencies.install" "install Python dependencies from pyproject.toml"
dhira_run "upgrade pip, setuptools and wheel" \
  "$VENV_PY" -m pip install --upgrade pip setuptools wheel
if [[ "$INSTALL_DEV" == "1" ]]; then
  PACKAGE_TARGET=".[dev]"
else
  PACKAGE_TARGET="."
fi
cd "$BACKEND_DIR"
dhira_run "install backend dependencies ($PACKAGE_TARGET)" \
  "$VENV_PY" -m pip install --no-build-isolation "$PACKAGE_TARGET"
dhira_stage_ok "Backend dependencies installed"

dhira_stage_begin "dependencies.verify" "verify installed dependency consistency"
dhira_run "verify pip dependency consistency" "$VENV_PY" -m pip check
dhira_stage_ok "Installed dependencies verified"

TOTAL_ELAPSED=$(( $(dhira_now_ms) - TOTAL_START ))
dhira_emit_event "setup.completed" "success" "complete backend dependency setup" \
  "Setup complete in ${TOTAL_ELAPSED}ms (venv: $VENV_DIR)" --duration-ms "$TOTAL_ELAPSED"
dhira_log "Setup complete in ${TOTAL_ELAPSED}ms (venv: $VENV_DIR)"
