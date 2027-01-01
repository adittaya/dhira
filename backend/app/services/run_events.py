from __future__ import annotations

import re
from datetime import timedelta
from typing import Any

from sqlalchemy import delete, func, select, text
from sqlalchemy.orm import Session

from ..models import AgentRun, AgentRunEvent, new_id, utcnow

ALLOWED_EVENT_TYPES = frozenset({
    "run.status",
    "run.finished",
    "assistant.delta",
    "assistant.thinking",
    "tool.started",
    "tool.finished",
    "approval.required",
    "ui.request",
    "ui.response",
    "ui.update",
    "artifact.created",
    "artifact.version",
    "artifact.comment",
    "artifact.resolved",
    "step.started",
    "step.progress",
    "step.finished",
    "step.failed",
    "subagent.started",
    "subagent.progress",
    "subagent.finished",
    "subagent.failed",
    "workflow.started",
    "workflow.progress",
    "workflow.finished",
    "workflow.failed",
    "link.created",
    "link.removed",
    "background_task.started",
    "background_task.progress",
    "background_task.finished",
    "background_task.failed",
})

_SENSITIVE_KEYS = re.compile(
    r"(token|secret|password|api_key|authorization|credential|private|execution_arguments|headers)",
    re.IGNORECASE,
)


def _sanitize(value: Any, depth: int = 0) -> Any:
    if depth > 4:
        return None
    if isinstance(value, dict):
        return {
            str(key): _sanitize(item, depth + 1)
            for key, item in value.items()
            if not _SENSITIVE_KEYS.search(str(key))
        }
    if isinstance(value, (list, tuple)):
        return [_sanitize(item, depth + 1) for item in value][:50]
    if isinstance(value, str):
        return value[:20000]
    if value is None or isinstance(value, (bool, int, float)):
        return value
    return str(value)[:500]


def _lock_run_events(db: Session, run_id: str) -> None:
    bind = db.get_bind()
    if bind is None or bind.dialect.name != "postgresql":
        return
    db.execute(
        text("SELECT pg_advisory_xact_lock(hashtext(:lock_name), hashtext(:run_id))"),
        {"lock_name": "dhira_run_events", "run_id": run_id},
    )


def emit_run_event(
    db: Session, run: AgentRun, event_type: str, **payload: Any
) -> AgentRunEvent:
    if event_type not in ALLOWED_EVENT_TYPES:
        raise ValueError(f"Unsupported run event type: {event_type}")
    _lock_run_events(db, run.id)
    current = int(
        db.scalar(
            select(func.coalesce(func.max(AgentRunEvent.seq), 0)).where(AgentRunEvent.run_id == run.id)
        ) or 0
    )
    row = AgentRunEvent(
        id=new_id(),
        run_id=run.id,
        workspace_id=run.workspace_id,
        seq=current + 1,
        type=event_type,
        payload=_sanitize(payload),
    )
    db.add(row)
    db.flush()
    return row


def emit_committed_run_event(
    db: Session, run: AgentRun, event_type: str, **payload: Any
) -> AgentRunEvent:
    row = emit_run_event(db, run, event_type, **payload)
    db.commit()
    return row


def list_run_events(db: Session, run_id: str, after: int = 0, limit: int = 200) -> list[AgentRunEvent]:
    return list(
        db.scalars(
            select(AgentRunEvent)
            .where(AgentRunEvent.run_id == run_id, AgentRunEvent.seq > after)
            .order_by(AgentRunEvent.seq)
            .limit(min(max(limit, 1), 500))
        ).all()
    )


def prune_run_events(db: Session, days: int = 7) -> int:
    cutoff = utcnow() - timedelta(days=max(days, 1))
    result = db.execute(delete(AgentRunEvent).where(AgentRunEvent.created_at < cutoff))
    db.commit()
    return int(result.rowcount or 0)
