"""Persistent infrastructure activity events and execution timeline.

Events are ordered per operation with an idempotent ``event_id`` and monotonic
``sequence_number``. Sensitive values (GitHub tokens, temporary backend auth
tokens, admin tokens, API keys, credentials and private environment values) are
redacted before persistence or rendering. The control plane sends batches, so a
single transaction persists a burst of events rather than one query per line.
"""
from __future__ import annotations

import json
import re
from datetime import UTC, datetime
from typing import Any

from sqlalchemy import func, select, text
from sqlalchemy.orm import Session

from ..models import InfraExecutionEvent, InfraOperation, new_id, utcnow

VALID_EVENT_STATUSES = frozenset(
    {"pending", "running", "success", "failed", "retrying", "skipped", "info", "warn"}
)

_SENSITIVE_NAME = (
    r"[A-Z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|APIKEY|ACCESS_KEY|"
    r"CREDENTIAL|PRIVATE_KEY|SERVICE_ROLE|DATABASE_URL|CONNECTION_STRING|DSN|"
    r"JWT|CLIENT_SECRET)[A-Z0-9_]*"
)
_TOKEN_PATTERNS: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----", re.DOTALL), "[REDACTED_PRIVATE_KEY]"),
    (re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}"), "[REDACTED]"),
    (re.compile(r"github_pat_[A-Za-z0-9_]{20,}"), "[REDACTED]"),
    (re.compile(r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"), "[REDACTED_JWT]"),
    (re.compile(r"\b(?:sk-|nvapi-|cfat_|v365_)[A-Za-z0-9_-]{12,}\b"), "[REDACTED]"),
    (re.compile(r"(?i)(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}"), r"\1[REDACTED]"),
    (re.compile(r"(?i)(authorization\s*[:=]\s*)(?:bearer\s+)?[^\s,;]+"), r"\1[REDACTED]"),
    (
        re.compile(rf"(?i)((?:{_SENSITIVE_NAME})\s*[:=]\s*)(\"[^\"]*\"|'[^']*'|\S+)"),
        r"\1[REDACTED]",
    ),
    (re.compile(r"(?i)(https?://)([^/\s:@]+):([^/\s@]+)@"), r"\1[REDACTED]@"),
    (
        re.compile(r"(?i)([?&](?:token|access_token|api_key|key|secret|password|sig|signature)=)[^&\s#]+"),
        r"\1[REDACTED]",
    ),
    (re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"), "[REDACTED_EMAIL]"),
]
_SENSITIVE_KEY = re.compile(
    r"(token|secret|password|passwd|api_key|apikey|authorization|credential|private_key|"
    r"service_role|access_key|database_url|connection_string|dsn|jwt|cookie|session)",
    re.IGNORECASE,
)


def sanitize_text(value: Any, limit: int = 12000) -> str:
    """Scrub credentials/tokens from free-form log or diagnostic text."""
    if value is None:
        return ""
    text_value = str(value)
    for pattern, replacement in _TOKEN_PATTERNS:
        text_value = pattern.sub(replacement, text_value)
    return text_value[:limit]


def sanitize_value(value: Any, depth: int = 0) -> Any:
    """Recursively redact secret-looking keys and sanitize string values."""
    if depth > 5:
        return "[TRUNCATED]"
    if isinstance(value, dict):
        out: dict[str, Any] = {}
        for key, item in list(value.items())[:80]:
            key_str = str(key)[:120]
            out[key_str] = (
                "[REDACTED]" if _SENSITIVE_KEY.search(key_str) else sanitize_value(item, depth + 1)
            )
        return out
    if isinstance(value, (list, tuple)):
        return [sanitize_value(item, depth + 1) for item in list(value)[:100]]
    if isinstance(value, str):
        return sanitize_text(value, limit=4000)
    if value is None or isinstance(value, (bool, int, float)):
        return value
    return sanitize_text(value, limit=500)


def parse_timestamp(value: Any) -> datetime:
    if isinstance(value, datetime):
        return value if value.tzinfo else value.replace(tzinfo=UTC)
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(float(value), UTC)
    if isinstance(value, str) and value.strip():
        raw = value.strip().replace("Z", "+00:00")
        try:
            parsed = datetime.fromisoformat(raw)
            return parsed if parsed.tzinfo else parsed.replace(tzinfo=UTC)
        except ValueError:
            pass
    return utcnow()


def iso(value: datetime | None) -> str | None:
    if value is None:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=UTC)
    return value.isoformat()


def _lock_operation(db: Session, operation_id: str) -> None:
    bind = db.get_bind()
    if bind is not None and bind.dialect.name == "postgresql":
        db.execute(
            text("SELECT pg_advisory_xact_lock(hashtext('dhira_infra_events'), hashtext(:op))"),
            {"op": operation_id},
        )


def serialize_event(row: InfraExecutionEvent) -> dict[str, Any]:
    return {
        "event_id": row.id,
        "runner_id": row.runner_id,
        "operation_id": row.operation_id,
        "sequence_number": row.sequence_number,
        "event_type": row.event_type,
        "stage": row.stage,
        "action": row.action,
        "status": row.status,
        "message": row.message,
        "timestamp": iso(row.timestamp),
        "duration_ms": row.duration_ms,
        "exit_code": row.exit_code,
        "retry_attempt": row.retry_attempt,
        "details": row.details or {},
    }


def serialize_operation(row: InfraOperation) -> dict[str, Any]:
    return {
        "operation_id": row.id,
        "runner_id": row.runner_id,
        "workspace_id": row.workspace_id,
        "actor_id": row.actor_id,
        "operation_type": row.operation_type,
        "trigger": row.trigger,
        "status": row.status,
        "current_stage": row.current_stage,
        "current_action": row.current_action,
        "started_at": iso(row.started_at),
        "finished_at": iso(row.finished_at),
        "duration_ms": row.duration_ms,
        "exit_code": row.exit_code,
        "error": row.error,
        "error_stage": row.error_stage,
        "retry_count": row.retry_count,
        "recovery_action": row.recovery_action,
        "recovery_succeeded": row.recovery_succeeded,
        "events_count": row.events_count,
        "metadata": row.metadata_json or {},
        "log_storage_key": row.log_storage_key,
        "log_bytes": row.log_bytes,
        "log_line_count": row.log_line_count,
        "log_flushed_at": iso(row.log_flushed_at),
        "log_error": row.log_error,
        "created_at": iso(row.created_at),
        "updated_at": iso(row.updated_at),
    }


def get_operation(db: Session, operation_id: str) -> InfraOperation | None:
    return db.get(InfraOperation, operation_id)


def register_operation(
    db: Session,
    operation_id: str,
    runner_id: str,
    *,
    operation_type: str = "provision",
    workspace_id: str | None = None,
    actor_id: str | None = None,
    trigger: str = "api",
    status: str = "requested",
    started_at: Any = None,
    metadata: dict[str, Any] | None = None,
) -> InfraOperation:
    """Create or update operation metadata idempotently."""
    row = db.get(InfraOperation, operation_id)
    if row is None:
        row = InfraOperation(
            id=operation_id,
            runner_id=runner_id,
            workspace_id=workspace_id,
            actor_id=actor_id,
            operation_type=operation_type,
            trigger=trigger,
            status=status,
            started_at=parse_timestamp(started_at) if started_at else utcnow(),
            metadata_json=sanitize_value(metadata or {}),
        )
        db.add(row)
        db.flush()
        return row
    if workspace_id is not None:
        row.workspace_id = workspace_id
    if actor_id is not None:
        row.actor_id = actor_id
    if metadata:
        merged = dict(row.metadata_json or {})
        merged.update(sanitize_value(metadata))
        row.metadata_json = merged
    row.updated_at = utcnow()
    return row


def ingest_events(
    db: Session,
    operation_id: str,
    events: list[dict[str, Any]],
    *,
    runner_id: str | None = None,
    workspace_id: str | None = None,
    operation_type: str | None = None,
    trigger: str | None = None,
    metadata: dict[str, Any] | None = None,
    flush_log_fn: Any | None = None,
    commit: bool = True,
) -> dict[str, Any]:
    """Persist a batch of events with duplicate protection and monotonic order.

    Returns counts plus the normalized events that were accepted. Duplicate
    ``event_id`` values (reconnects/replays) are skipped, never duplicated.
    """
    accepted: list[InfraExecutionEvent] = []
    duplicate_event_ids: list[str] = []
    normalized_input: list[tuple[dict[str, Any], str]] = []
    for raw in events or []:
        if not isinstance(raw, dict):
            continue
        event_id = str(raw.get("event_id") or raw.get("id") or new_id())[:64]
        normalized_input.append((raw, event_id))

    if not normalized_input:
        now = utcnow()
        row = db.get(InfraOperation, operation_id)
        return {
            "ok": True,
            "operation_id": operation_id,
            "accepted": 0,
            "duplicates": 0,
            "event_ids": [],
            "next_sequence": int(row.events_count if row else 0) + 1,
            "timestamp": now.isoformat(),
        }

    first = normalized_input[0][0]
    op_runner = runner_id or str(first.get("runner_id") or "unknown")
    op_workspace = workspace_id if workspace_id is not None else first.get("workspace_id")
    op_type = operation_type or str(first.get("operation_type") or "provision")
    op_trigger = trigger or str(first.get("trigger") or "control-plane")
    _lock_operation(db, operation_id)
    row = db.get(InfraOperation, operation_id)
    if row is None:
        row = register_operation(
            db,
            operation_id,
            op_runner,
            operation_type=op_type,
            trigger=op_trigger,
            workspace_id=op_workspace,
            metadata=metadata or {"source": first.get("source", "control-plane")},
            status="accepted",
        )

    existing_ids = set(
        db.scalars(
            select(InfraExecutionEvent.id).where(
                InfraExecutionEvent.operation_id == operation_id
            )
        ).all()
    )
    max_seq = int(
        db.scalar(
            select(func.coalesce(func.max(InfraExecutionEvent.sequence_number), 0)).where(
                InfraExecutionEvent.operation_id == operation_id
            )
        )
        or 0
    )
    used_sequences = set(
        db.scalars(
            select(InfraExecutionEvent.sequence_number).where(
                InfraExecutionEvent.operation_id == operation_id
            )
        ).all()
    )

    # Preserve caller ordering unless explicit sequence numbers are supplied.
    ordered = sorted(
        enumerated := list(enumerate(normalized_input)),
        key=lambda item: (
            int(item[1][0].get("sequence_number"))
            if isinstance(item[1][0].get("sequence_number"), (int, float))
            else item[0]
        ),
    )
    del enumerated

    for _, (raw, event_id) in ordered:
        if event_id in existing_ids:
            duplicate_event_ids.append(event_id)
            continue
        raw_seq = raw.get("sequence_number")
        try:
            seq = int(raw_seq) if raw_seq is not None else max_seq + 1
        except (TypeError, ValueError):
            seq = max_seq + 1
        if seq <= 0 or seq <= max_seq or seq in used_sequences:
            seq = max_seq + 1
        max_seq = max(max_seq, seq)
        used_sequences.add(seq)
        event_status = str(raw.get("status") or "info").strip().lower()
        if event_status == "pass":
            event_status = "success"
        elif event_status not in VALID_EVENT_STATUSES:
            event_status = "info"
        timestamp = parse_timestamp(raw.get("timestamp"))
        duration = raw.get("duration_ms")
        try:
            duration_int = int(duration) if duration is not None else None
        except (TypeError, ValueError):
            duration_int = None
        exit_code = raw.get("exit_code")
        try:
            exit_code_int = int(exit_code) if exit_code is not None else None
        except (TypeError, ValueError):
            exit_code_int = None
        retry_attempt = raw.get("retry_attempt")
        if retry_attempt is None and raw.get("attempt") is not None:
            retry_attempt = raw.get("attempt")
        try:
            retry_int = int(retry_attempt) if retry_attempt is not None else None
        except (TypeError, ValueError):
            retry_int = None
        event = InfraExecutionEvent(
            id=event_id,
            operation_id=operation_id,
            runner_id=str(raw.get("runner_id") or row.runner_id),
            workspace_id=raw.get("workspace_id") or row.workspace_id,
            sequence_number=seq,
            event_type=sanitize_text(raw.get("event_type") or "operation.event", 64) or "operation.event",
            stage=sanitize_text(raw.get("stage") or "", 80),
            action=sanitize_text(raw.get("action") or "", 120),
            status=event_status,
            message=sanitize_text(raw.get("message") or "", 6000),
            timestamp=timestamp,
            duration_ms=duration_int,
            exit_code=exit_code_int,
            retry_attempt=retry_int,
            details=sanitize_value(raw.get("details") or {}),
        )
        db.add(event)
        existing_ids.add(event_id)
        accepted.append(event)

        _apply_event_to_operation(row, event)

    # Flush first so count includes newly added rows in the same transaction.
    db.flush()
    row.events_count = int(
        db.scalar(
            select(func.count()).select_from(InfraExecutionEvent).where(
                InfraExecutionEvent.operation_id == operation_id
            )
        )
        or 0
    )
    row.updated_at = utcnow()
    if commit:
        db.commit()

    serialized_events = [serialize_event(event) for event in accepted]
    if flush_log_fn is not None:
        try:
            final_event = any(
                ev.event_type in {"operation.completed", "operation.failed", "operation.cancelled"}
                or (ev.status == "failed" and ev.event_type.endswith(".final"))
                for ev in accepted
            )
            if final_event or row.events_count % 25 == 0:
                flush_log_fn(db, row)
                if commit:
                    db.commit()
        except Exception:  # noqa: BLE001 - log flush must never lose persisted events
            if commit:
                db.rollback()
            else:
                db.flush()

    return {
        "ok": True,
        "operation_id": operation_id,
        "accepted": len(accepted),
        "duplicates": len(duplicate_event_ids),
        "duplicate_event_ids": duplicate_event_ids[:100],
        "event_ids": [event.id for event in accepted],
        "next_sequence": max_seq + 1,
        "events": serialized_events,
        "operation": serialize_operation(row),
    }


def _apply_event_to_operation(row: InfraOperation, event: InfraExecutionEvent) -> None:
    if event.stage:
        row.current_stage = event.stage
    if event.action:
        row.current_action = event.action
    row.updated_at = utcnow()
    if event.retry_attempt is not None:
        row.retry_count = max(int(row.retry_count or 0), int(event.retry_attempt))
    if event.duration_ms is not None and event.event_type in {
        "operation.completed", "operation.failed", "operation.cancelled"
    }:
        row.duration_ms = event.duration_ms
    if event.exit_code is not None:
        row.exit_code = event.exit_code
    if event.status == "failed" or event.event_type.endswith(".failed"):
        # Preserve the original failure even if a later retry succeeds.
        if not row.error_stage:
            row.error_stage = event.stage or None
        if not row.error:
            row.error = event.message or event.action or "Operation failed"
        row.metadata_json = {
            **(row.metadata_json or {}),
            "last_failure": {
                "stage": event.stage,
                "action": event.action,
                "message": event.message,
                "timestamp": iso(event.timestamp),
                "exit_code": event.exit_code,
                "retry_attempt": event.retry_attempt,
            },
        }
    if event.event_type.endswith(".recovered") or event.event_type == "recovery.completed" or (
        event.stage == "recovery" and event.status == "success"
    ):
        row.recovery_action = row.recovery_action or event.message or event.action or None
        row.recovery_succeeded = event.status == "success"
    elif event.event_type == "recovery.failed":
        row.recovery_action = row.recovery_action or event.message or event.action or None
        row.recovery_succeeded = False
    if event.event_type == "operation.requested":
        if row.status == "requested":
            row.status = "requested"
    elif event.event_type == "operation.accepted":
        if row.status in {"requested", "accepted"}:
            row.status = "accepted"
    elif event.event_type in {"operation.completed", "infrastructure.ready"}:
        if row.status != "cancelled":
            row.status = "completed"
        row.finished_at = row.finished_at or event.timestamp or utcnow()
        if row.duration_ms is None and row.started_at:
            started = row.started_at
            if started.tzinfo is None:
                started = started.replace(tzinfo=UTC)
            finished = row.finished_at if row.finished_at.tzinfo else row.finished_at.replace(tzinfo=UTC)
            row.duration_ms = max(0, int((finished - started).total_seconds() * 1000))
    elif event.event_type == "operation.failed":
        row.status = "failed"
        row.finished_at = row.finished_at or event.timestamp or utcnow()
        row.error = row.error or event.message or "Operation failed"
        row.error_stage = row.error_stage or event.stage or None
        if row.duration_ms is None and row.started_at:
            started = row.started_at
            if started.tzinfo is None:
                started = started.replace(tzinfo=UTC)
            finished = row.finished_at if row.finished_at.tzinfo else row.finished_at.replace(tzinfo=UTC)
            row.duration_ms = max(0, int((finished - started).total_seconds() * 1000))
    elif event.event_type == "operation.cancelled":
        row.status = "cancelled"
        row.finished_at = row.finished_at or event.timestamp or utcnow()
    elif row.status in {"requested", "accepted"} and event.status in {"running", "retrying", "success"}:
        row.status = "running"


def list_operations(
    db: Session,
    *,
    runner_id: str | None = None,
    workspace_id: str | None = None,
    status: str | None = None,
    operation_type: str | None = None,
    date_from: datetime | None = None,
    date_to: datetime | None = None,
    limit: int = 50,
    offset: int = 0,
) -> list[InfraOperation]:
    query = select(InfraOperation)
    if runner_id:
        query = query.where(InfraOperation.runner_id == runner_id)
    if workspace_id:
        query = query.where(InfraOperation.workspace_id == workspace_id)
    if status:
        query = query.where(InfraOperation.status == status)
    if operation_type:
        query = query.where(InfraOperation.operation_type == operation_type)
    if date_from:
        query = query.where(InfraOperation.started_at >= date_from)
    if date_to:
        query = query.where(InfraOperation.started_at <= date_to)
    return list(
        db.scalars(
            query.order_by(InfraOperation.started_at.desc(), InfraOperation.id.desc())
            .offset(max(offset, 0))
            .limit(min(max(limit, 1), 200))
        ).all()
    )


def list_events(
    db: Session,
    operation_id: str,
    *,
    after: int = 0,
    limit: int = 500,
) -> list[InfraExecutionEvent]:
    return list(
        db.scalars(
            select(InfraExecutionEvent)
            .where(
                InfraExecutionEvent.operation_id == operation_id,
                InfraExecutionEvent.sequence_number > after,
            )
            .order_by(InfraExecutionEvent.sequence_number)
            .limit(min(max(limit, 1), 1000))
        ).all()
    )


def event_sse_chunk(event: dict[str, Any]) -> str:
    payload = json.dumps(event, ensure_ascii=False)
    return (
        f"id: {event['sequence_number']}\n"
        f"event: {event.get('event_type') or 'infra.event'}\n"
        f"data: {payload}\n\n"
    )


def next_sequence(db: Session, operation_id: str) -> int:
    value = db.scalar(
        select(func.coalesce(func.max(InfraExecutionEvent.sequence_number), 0)).where(
            InfraExecutionEvent.operation_id == operation_id
        )
    )
    return int(value or 0) + 1
