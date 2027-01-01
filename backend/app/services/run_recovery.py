"""Run recovery: fail agent runs orphaned by process restarts or lost tasks.

Single-worker deployments (Render free tier) kill background tasks on restart.
Without recovery those runs stay "running" forever — zombies that block the UI
and pollute observability.
"""
from __future__ import annotations

import logging
from datetime import UTC, datetime, timedelta

from sqlalchemy import select, update
from sqlalchemy.orm import Session

from ..models import AgentRun

log = logging.getLogger(__name__)

# A run older than this is considered lost even without a restart (the worker
# task died without writing a terminal status).
MAX_RUN_MINUTES = 30


def recover_interrupted_runs(db: Session, *, startup: bool = False) -> int:
    """Mark orphaned runs as failed. Returns the number of recovered runs."""
    now = datetime.now(UTC)
    terminal = ("completed", "failed", "cancelled", "awaiting_approval")
    cutoff = now - timedelta(minutes=MAX_RUN_MINUTES)

    stmt = select(AgentRun).where(AgentRun.status.not_in(terminal))
    if not startup:
        # Sweeper path: only reclaim clearly stale runs. At startup nothing can
        # be alive (single worker), so every non-terminal run is a zombie.
        stmt = stmt.where(AgentRun.created_at < cutoff)
    zombies = db.scalars(stmt).all()
    if not zombies:
        return 0

    reason = "interrupted: service restarted" if startup else "interrupted: run timed out"
    ids = [z.id for z in zombies]
    db.execute(
        update(AgentRun)
        .where(AgentRun.id.in_(ids))
        .values(status="failed", error=reason, finished_at=now)
    )
    db.commit()
    log.warning("Recovered %d orphaned run(s): %s", len(ids), reason)
    return len(ids)
