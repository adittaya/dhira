"""Audit trail helper. All metadata is redacted before persistence."""
from __future__ import annotations

from sqlalchemy.orm import Session

from .models import AuditEvent, UsageEvent
from .security import redact


def audit(
    db: Session,
    *,
    action: str,
    actor_id: str | None = None,
    workspace_id: str | None = None,
    resource_type: str = "",
    resource_id: str = "",
    metadata: dict | None = None,
    commit: bool = True,
) -> AuditEvent:
    event = AuditEvent(
        action=action,
        actor_id=actor_id,
        workspace_id=workspace_id,
        resource_type=resource_type,
        resource_id=resource_id,
        meta=redact(metadata or {}),
    )
    db.add(event)
    if commit:
        db.commit()
    return event


def usage(
    db: Session,
    *,
    workspace_id: str,
    actor_id: str,
    provider: str = "nvidia",
    model: str = "",
    kind: str = "model",
    units: int = 0,
    metadata: dict | None = None,
) -> UsageEvent:
    event = UsageEvent(
        workspace_id=workspace_id,
        actor_id=actor_id,
        provider=provider,
        model=model,
        kind=kind,
        units=units,
        meta=redact(metadata or {}),
    )
    db.add(event)
    return event
