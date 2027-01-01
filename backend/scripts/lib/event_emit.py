#!/usr/bin/env python3
"""Emit one sanitized structured infrastructure event as JSONL.

Used by setup/startup shell scripts so stage transitions, commands, captured
stdout/stderr, exit codes, retries and heartbeats are real observations rather
than inferred progress. Secrets are redacted before writing or printing.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import uuid
from datetime import UTC, datetime
from pathlib import Path

_SENSITIVE_NAME = (
    r"[A-Z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|APIKEY|ACCESS_KEY|"
    r"CREDENTIAL|PRIVATE_KEY|SERVICE_ROLE|DATABASE_URL|CONNECTION_STRING|DSN|"
    r"JWT|CLIENT_SECRET)[A-Z0-9_]*"
)
_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----", re.DOTALL), "[REDACTED_PRIVATE_KEY]"),
    (re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"), "[REDACTED]"),
    (re.compile(r"github_pat_[A-Za-z0-9_]{20,}"), "[REDACTED]"),
    (re.compile(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"), "[REDACTED_JWT]"),
    (re.compile(r"\b(?:sk-|nvapi-|cfat_|v365_)[A-Za-z0-9_-]{12,}\b"), "[REDACTED]"),
    (re.compile(r"(?i)(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)(authorization\s*[:=]\s*)(?:bearer\s+)?[^\s,;]+"), r"\1[REDACTED]"),
    (re.compile(rf"(?i)((?:{_SENSITIVE_NAME})\s*[:=]\s*)(\"[^\"]*\"|'[^']*'|\S+)"), r"\1[REDACTED]"),
    (re.compile(r"(?i)(https?://)([^/\s:@]+):([^/\s@]+)@"), r"\1[REDACTED]@"),
    (re.compile(r"(?i)([?&](?:token|access_token|api_key|key|secret|password|sig|signature)=)[^&\s#]+"), r"\1[REDACTED]"),
    (re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"), "[REDACTED_EMAIL]"),
]
_SENSITIVE_KEY = re.compile(
    r"(token|secret|password|passwd|api_key|apikey|authorization|credential|private_key|"
    r"service_role|access_key|database_url|connection_string|dsn|jwt|cookie|session)",
    re.IGNORECASE,
)


def sanitize_text(value: object, limit: int = 12000) -> str:
    if value is None:
        return ""
    text = str(value)
    for pattern, replacement in _PATTERNS:
        text = pattern.sub(replacement, text)
    return text[:limit]


def sanitize_value(value: object, depth: int = 0) -> object:
    if depth > 5:
        return "[TRUNCATED]"
    if isinstance(value, dict):
        out: dict[str, object] = {}
        for key, item in list(value.items())[:80]:
            key_str = str(key)[:120]
            if _SENSITIVE_KEY.search(key_str):
                out[key_str] = "[REDACTED]"
            else:
                out[key_str] = sanitize_value(item, depth + 1)
        return out
    if isinstance(value, (list, tuple)):
        return [sanitize_value(item, depth + 1) for item in list(value)[:100]]
    if isinstance(value, str):
        return sanitize_text(value, limit=6000)
    if value is None or isinstance(value, (bool, int, float)):
        return value
    return sanitize_text(value, limit=500)


def read_capture(path: str | None, limit: int = 4000) -> str:
    if not path:
        return ""
    try:
        raw = Path(path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    cleaned = sanitize_text(raw, limit=limit)
    return cleaned.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--event-file", default=os.getenv("DHIRA_EVENT_FILE", "/tmp/dhira-infra-events.jsonl"))
    parser.add_argument("--event-type", default="stage.event")
    parser.add_argument("--stage", default="")
    parser.add_argument("--action", default="")
    parser.add_argument("--status", default="info")
    parser.add_argument("--message", default="")
    parser.add_argument("--duration-ms", type=int, default=None)
    parser.add_argument("--exit-code", type=int, default=None)
    parser.add_argument("--retry-attempt", type=int, default=None)
    parser.add_argument("--details", default="{}")
    parser.add_argument("--command", default="")
    parser.add_argument("--stdout-file", default="")
    parser.add_argument("--stderr-file", default="")
    parser.add_argument("--run-id", default=os.getenv("DHIRA_RUN_ID", ""))
    parser.add_argument("--source", default="setup-script")
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument("--redact-stdin", action="store_true")
    args = parser.parse_args()

    if args.redact_stdin:
        sys.stdout.write(sanitize_text(sys.stdin.read(), limit=10_000_000))
        return 0

    try:
        details = json.loads(args.details) if args.details else {}
        if not isinstance(details, dict):
            details = {"value": details}
    except (ValueError, TypeError):
        details = {"raw": args.details[:2000]}
    if args.command:
        details["command"] = args.command
    stdout = read_capture(args.stdout_file)
    stderr = read_capture(args.stderr_file)
    if stdout:
        details["stdout"] = stdout
    if stderr:
        details["stderr"] = stderr
    if args.run_id:
        details.setdefault("script_run_id", args.run_id)
    details.setdefault("source", args.source)

    now = datetime.now(UTC)
    event = {
        "event_id": f"script-{uuid.uuid4().hex}",
        "event_type": args.event_type[:64],
        "stage": sanitize_text(args.stage, 80),
        "action": sanitize_text(args.action, 160),
        "status": args.status.strip().lower(),
        "message": sanitize_text(args.message, 6000),
        "timestamp": now.isoformat(),
        "duration_ms": args.duration_ms,
        "exit_code": args.exit_code,
        "retry_attempt": args.retry_attempt,
        "details": sanitize_value(details),
    }
    event = {key: value for key, value in event.items() if value is not None}
    line = json.dumps(event, ensure_ascii=False, separators=(",", ":"))
    event_file = Path(args.event_file)
    event_file.parent.mkdir(parents=True, exist_ok=True)
    with event_file.open("a", encoding="utf-8") as handle:
        handle.write(line + "\n")
    if not args.quiet and args.message:
        print(f"[{args.status.upper()}] {args.stage or 'operation'}: {sanitize_text(args.message, 2000)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
