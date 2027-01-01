#!/usr/bin/env python3
"""Poll local backend /health and /ready until both report ready."""
from __future__ import annotations

import json
import sys
import time
import urllib.error
import urllib.request

port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 120.0
host = sys.argv[3] if len(sys.argv) > 3 else "127.0.0.1"
base = f"http://{host}:{port}"
deadline = time.monotonic() + timeout
last_error = "not started"
attempt = 0
while time.monotonic() < deadline:
    attempt += 1
    health_ok = False
    ready_ok = False
    try:
        with urllib.request.urlopen(f"{base}/health", timeout=3) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
            health_ok = resp.status == 200 and payload.get("status") == "ok"
            if not health_ok:
                last_error = f"/health returned {payload.get('status')}"
    except Exception as exc:  # noqa: BLE001
        last_error = f"/health {exc.__class__.__name__}: {exc}"
    if health_ok:
        try:
            with urllib.request.urlopen(f"{base}/ready", timeout=3) as resp:
                payload = json.loads(resp.read().decode("utf-8"))
                ready_ok = resp.status == 200 and payload.get("status") == "ready"
                if not ready_ok:
                    last_error = f"/ready returned {payload.get('status')}"
        except Exception as exc:  # noqa: BLE001
            last_error = f"/ready {exc.__class__.__name__}: {exc}"
    if health_ok and ready_ok:
        print(f"health and readiness verified after {attempt} attempt(s) at {base}")
        sys.exit(0)
    time.sleep(1.0)
print(f"timed out after {timeout:.0f}s waiting for {base} (last: {last_error})", file=sys.stderr)
sys.exit(1)
