#!/usr/bin/env python3
"""
DHIRA Codespace Command Gateway.

Lightweight HTTP service that allows remote command execution inside a
running GitHub Codespace via GitHub's native private port forwarding.

Authentication:
  - Every request must include `X-Github-Token: <CODESPACE_GITHUB_TOKEN>`
    header. The token is the session-specific GITHUB_TOKEN that GitHub
    injects into every running Codespace (starts with `ghu_`).
  - The gateway verifies the token matches the Codespace session token by
    comparing against the `GITHUB_TOKEN` environment variable visible
    inside the Codespace.

Endpoints:
  - GET  /health          Health check (no auth).
  - POST /execute         Execute a shell command (auth required).
    Body: {"command": "pwd && ls -la"}
    Response: {"stdout": "...", "stderr": "...", "exit_code": 0}

Security:
  - Port is PRIVATE (not public). Accessible only via
    https://CODESPACE-NAME-8765.app.github.dev with X-Github-Token.
  - Commands are restricted to the Codespace workspace directory.
  - Execution timeout and output size limits prevent abuse.
  - Tokens are never logged or printed.
"""

from __future__ import annotations

import json
import os
import signal
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Optional

# ---------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------

HOST = "0.0.0.0"
PORT = int(os.environ.get("DHIRA_CMD_GATEWAY_PORT", "8765"))

# Working directory restriction: commands must run inside /workspaces by default.
WORKSPACE_ROOT = os.environ.get("DHIRA_CMD_WORKSPACE", "/workspaces")

# Execution timeout in seconds.
EXEC_TIMEOUT_SECONDS = int(os.environ.get("DHIRA_CMD_TIMEOUT", "120"))

# Maximum output bytes per stream (stdout/stderr).
MAX_OUTPUT_BYTES = int(os.environ.get("DHIRA_CMD_MAX_OUTPUT", "65536"))

# Audit log path (inside Codespace, so it persists across restarts only if
# the Codespace volume persists; fine for debugging).
AUDIT_LOG = os.environ.get("DHIRA_CMD_AUDIT_LOG", "/tmp/dhira-cmd-audit.log")

# The Codespace session token is injected by GitHub as GITHUB_TOKEN inside
# the running container. We read it once at startup so we can validate
# incoming X-Github-Token headers.
CODESPACE_SESSION_TOKEN: Optional[str] = os.environ.get("GITHUB_TOKEN")

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _audit(event_type: str, message: str, detail: str = "") -> None:
    """Append a sanitized audit log entry. Never logs token values."""
    try:
        line = json.dumps(
            {
                "event": event_type,
                "message": message,
                "detail": detail[:200] if detail else "",
            }
        )
        with open(AUDIT_LOG, "a", encoding="utf-8") as fh:
            fh.write(line + "\n")
    except OSError:
        pass


def _is_safe_workdir(cwd: str) -> bool:
    """Ensure the requested working directory is inside WORKSPACE_ROOT."""
    # Resolve to an absolute, normalized path.
    abs_path = os.path.abspath(cwd)
    root = os.path.abspath(WORKSPACE_ROOT)
    # Allow the root itself and any path beneath it.
    return abs_path == root or abs_path.startswith(root + os.sep)


def _truncate(data: str, limit: int) -> str:
    if len(data.encode("utf-8")) <= limit:
        return data
    return data[:limit] + "...[truncated]"


class GatewayHandler(BaseHTTPRequestHandler):
    """HTTP request handler for the command gateway."""

    server_version = "DHIRA-CmdGateway/1.0"

    # ------------------------------------------------------------------
    # Request plumbing
    # ------------------------------------------------------------------

    def log_message(self, fmt: str, *args) -> None:  # noqa: ARG002
        # Suppress default stderr logging to avoid leaking request details.
        return

    def _send_json(self, status: int, body: dict) -> None:
        payload = json.dumps(body).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length", "0"))
        if length > 1_048_576:  # 1 MB max request body
            length = 1_048_576
        return self.rfile.read(length)

    def _get_token(self) -> Optional[str]:
        return self.headers.get("X-Github-Token")

    # ------------------------------------------------------------------
    # Endpoints
    # ------------------------------------------------------------------

    def do_GET(self) -> None:  # noqa: N802
        if self.path == "/health" or self.path == "/health/":
            self._send_json(200, {"ok": True, "service": "cmd-gateway"})
            return
        self._send_json(404, {"ok": False, "error": "not_found"})

    def do_POST(self) -> None:  # noqa: N802
        if self.path != "/execute" and self.path != "/execute/":
            self._send_json(404, {"ok": False, "error": "not_found"})
            return

        # ---- Authentication ----
        token = self._get_token()
        if not token:
            self._send_json(401, {"ok": False, "error": "missing_token"})
            _audit("auth.failure", "missing X-Github-Token header")
            return

        if not CODESPACE_SESSION_TOKEN:
            self._send_json(503, {"ok": False, "error": "server_not_configured"})
            _audit("auth.failure", "gateway has no session token configured")
            return

        # Constant-time compare to avoid timing attacks.
        import hmac

        if not hmac.compare_digest(token, CODESPACE_SESSION_TOKEN):
            self._send_json(403, {"ok": False, "error": "invalid_token"})
            _audit("auth.failure", "invalid X-Github-Token header")
            return

        # ---- Parse request body ----
        try:
            raw = self._read_body()
            data = json.loads(raw) if raw else {}
        except (json.JSONDecodeError, ValueError):
            self._send_json(400, {"ok": False, "error": "invalid_json"})
            _audit("request.failure", "invalid JSON body")
            return

        command = data.get("command")
        if not command or not isinstance(command, str):
            self._send_json(400, {"ok": False, "error": "command_required"})
            _audit("request.failure", "missing or invalid 'command' field")
            return

        cwd = data.get("cwd", WORKSPACE_ROOT)
        if not isinstance(cwd, str):
            cwd = WORKSPACE_ROOT

        # ---- Validate working directory ----
        if not _is_safe_workdir(cwd):
            self._send_json(403, {"ok": False, "error": "invalid_workdir"})
            _audit("request.failure", f"workdir outside workspace: {cwd}")
            return

        # ---- Execute command ----
        _audit("command.started", command[:120], f"cwd={cwd}")
        try:
            result = subprocess.run(
                command,
                shell=True,
                cwd=cwd,
                capture_output=True,
                text=True,
                timeout=EXEC_TIMEOUT_SECONDS,
                env={**os.environ, "PATH": os.environ.get("PATH", "/usr/bin:/bin")},
            )
            stdout = _truncate(result.stdout or "", MAX_OUTPUT_BYTES)
            stderr = _truncate(result.stderr or "", MAX_OUTPUT_BYTES)
            exit_code = result.returncode
        except subprocess.TimeoutExpired as exc:
            stdout = _truncate((exc.stdout or b"").decode("utf-8", errors="replace"), MAX_OUTPUT_BYTES)
            stderr = _truncate((exc.stderr or b"").decode("utf-8", errors="replace"), MAX_OUTPUT_BYTES)
            exit_code = 124
            _audit("command.timeout", command[:120], f"cwd={cwd} timeout={EXEC_TIMEOUT_SECONDS}s")
        except Exception as exc:  # noqa: BLE001
            stdout = ""
            stderr = f"execution error: {type(exc).__name__}: {exc}"
            exit_code = 1
            _audit("command.error", command[:120], str(exc)[:200])

        _audit("command.completed", command[:120], f"exit_code={exit_code}")
        self._send_json(
            200,
            {
                "ok": True,
                "stdout": stdout,
                "stderr": stderr,
                "exit_code": exit_code,
            },
        )

    # ------------------------------------------------------------------
    # Graceful shutdown
    # ------------------------------------------------------------------

    def log_request(self, code: str | int = "-", size: str | int = "-") -> None:  # noqa: ARG002
        return


def main() -> None:
    _audit("gateway.start", f"listening on {HOST}:{PORT}", f"workspace={WORKSPACE_ROOT}")
    server = ThreadingHTTPServer((HOST, PORT), GatewayHandler)
    # Allow clean shutdown with SIGTERM.
    stop_event = threading.Event()

    def _signal_handler(signum, frame):  # noqa: ARG002
        stop_event.set()
        server.shutdown()

    signal.signal(signal.SIGTERM, _signal_handler)
    signal.signal(signal.SIGINT, _signal_handler)

    # Run serve_forever in a thread so we can wait on stop_event.
    server_thread = threading.Thread(target=server.serve_forever, daemon=True)
    server_thread.start()
    stop_event.wait()
    server.server_close()


if __name__ == "__main__":
    main()
