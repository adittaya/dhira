#!/usr/bin/env python3
"""Probe local backend /health once and exit 0 when healthy."""
from __future__ import annotations

import json
import sys
import urllib.request

port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
host = sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
try:
    with urllib.request.urlopen(f"http://{host}:{port}/health", timeout=2) as resp:
        payload = json.loads(resp.read().decode("utf-8"))
    print(json.dumps(payload))
    raise SystemExit(0 if resp.status == 200 and payload.get("status") == "ok" else 1)
except Exception:
    raise SystemExit(1)
