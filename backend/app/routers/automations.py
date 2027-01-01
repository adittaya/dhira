"""Automation management API.

Endpoints for creating, reading, updating, pausing/resuming, deleting
automations, plus execution history and the internal scheduler dispatch
endpoint used by the Cloudflare control plane.
"""
from __future__ import annotations

from datetime import UTC, datetime
from typing import Any
import hmac

from fastapi import APIRouter, Depends, Header, Request
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import (
    Agent,
    AgentRun,
    Automation,
    AutomationEvent,
    AutomationRun,
    Chat,
    Message,
    Workspace,
    new_id,
    utcnow,
)
from ..providers import get_model_adapter
from ..schemas import (
    AutomationCreate,
    AutomationEventOut,
    AutomationOut,
    AutomationRunOut,
    AutomationUpdate,
    SchedulerDispatchIn,
    SchedulerDispatchOut,
)
from ..services.runtime import run_turn
from ..services.scheduler import compute_next_run
from ..services.tools import build_registry

router = APIRouter(prefix="/api/v1/automations", tags=["automations"])


def _automation(db: Session, user: UserContext, automation_id: str) -> Automation:
    row = db.get(Automation, automation_id)
    if not row:
        raise ApiError(404, "not_found", "Automation not found")
    assert_workspace_access(db, user.id, row.workspace_id)
    return row


@router.get("", response_model=list[AutomationOut])
def list_automations(
    workspace_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    _ws: Workspace = Depends(get_workspace),
) -> list[Automation]:
    return db.scalars(
        select(Automation).where(Automation.workspace_id == workspace_id)
    ).all()


@router.post("", response_model=AutomationOut, status_code=201)
def create_automation(
    workspace_id: str,
    payload: AutomationCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    _ws: Workspace = Depends(get_workspace),
) -> Automation:
    agent = db.get(Agent, payload.agent_id)
    if not agent or agent.workspace_id != workspace_id:
        raise ApiError(404, "not_found", "Agent not found in this workspace")

    next_run = None
    if payload.enabled:
        next_run = compute_next_run(payload.recurrence.model_dump(), payload.timezone)

    automation = Automation(
        id=new_id(),
        workspace_id=workspace_id,
        owner_id=user.id,
        agent_id=payload.agent_id,
        pinned_version_id=payload.pinned_version_id,
        name=payload.name,
        description=payload.description,
        prompt=payload.prompt,
        recurrence=payload.recurrence.model_dump(),
        timezone=payload.timezone,
        enabled=payload.enabled,
        next_run_at=next_run,
        notification_preferences=payload.notification_preferences,
        missed_run_policy=payload.missed_run_policy,
        max_retries=payload.max_retries,
        retry_delay_seconds=payload.retry_delay_seconds,
    )
    db.add(automation)
    audit(
        db,
        action="automation.created",
        actor_id=user.id,
        workspace_id=workspace_id,
        resource_type="automation",
        resource_id=automation.id,
        metadata={"frequency": payload.recurrence.frequency, "timezone": payload.timezone},
        commit=False,
    )
    db.commit()
    return automation


@router.patch("/{automation_id}", response_model=AutomationOut)
def update_automation(
    automation_id: str,
    payload: AutomationUpdate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Automation:
    automation = _automation(db, user, automation_id)
    for field in ("name", "description", "prompt", "timezone", "enabled"):
        value = getattr(payload, field)
        if value is not None:
            setattr(automation, field, value)
    if payload.recurrence is not None:
        automation.recurrence = payload.recurrence.model_dump()
        if automation.enabled:
            automation.next_run_at = compute_next_run(
                automation.recurrence, automation.timezone
            )
    elif payload.timezone is not None and automation.enabled:
        automation.next_run_at = compute_next_run(
            automation.recurrence, automation.timezone
        )
    if payload.notification_preferences is not None:
        automation.notification_preferences = payload.notification_preferences
    if payload.missed_run_policy is not None:
        automation.missed_run_policy = payload.missed_run_policy
    if payload.max_retries is not None:
        automation.max_retries = payload.max_retries
    if payload.retry_delay_seconds is not None:
        automation.retry_delay_seconds = payload.retry_delay_seconds
    audit(
        db,
        action="automation.updated",
        actor_id=user.id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
        commit=False,
    )
    db.commit()
    return automation


@router.post("/{automation_id}/pause", response_model=AutomationOut)
def pause_automation(
    automation_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Automation:
    automation = _automation(db, user, automation_id)
    automation.enabled = False
    automation.next_run_at = None
    audit(
        db,
        action="automation.paused",
        actor_id=user.id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
    )
    return automation


@router.post("/{automation_id}/resume", response_model=AutomationOut)
def resume_automation(
    automation_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Automation:
    automation = _automation(db, user, automation_id)
    automation.enabled = True
    automation.next_run_at = compute_next_run(automation.recurrence, automation.timezone)
    audit(
        db,
        action="automation.resumed",
        actor_id=user.id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
    )
    return automation


@router.post("/{automation_id}/run-now", response_model=AutomationRunOut)
def run_automation_now(
    automation_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> AutomationRun:
    """Immediately queue a one-time execution of the automation."""
    automation = _automation(db, user, automation_id)
    scheduled_at = utcnow()
    key = f"{automation.id}:{scheduled_at.isoformat()}:run-now"

    existing = db.scalar(
        select(AutomationRun.id).where(AutomationRun.idempotency_key == key)
    )
    if existing:
        raise ApiError(409, "duplicate", "A run-now execution is already queued")

    run = AutomationRun(
        id=new_id(),
        automation_id=automation.id,
        workspace_id=automation.workspace_id,
        scheduled_at=scheduled_at,
        status="queued",
        idempotency_key=key,
        lease_until=None,
    )
    db.add(run)
    db.commit()
    audit(
        db,
        action="automation.run_now",
        actor_id=user.id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
        metadata={"run_id": run.id},
    )
    return run


@router.delete("/{automation_id}", status_code=204)
def delete_automation(
    automation_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> None:
    automation = _automation(db, user, automation_id)
    automation.enabled = False
    audit(
        db,
        action="automation.removed",
        actor_id=user.id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
    )
    return None


@router.get("/{automation_id}/runs", response_model=list[AutomationRunOut])
def automation_runs(
    automation_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> list[AutomationRun]:
    _automation(db, user, automation_id)
    return db.scalars(
        select(AutomationRun)
        .where(AutomationRun.automation_id == automation_id)
        .order_by(AutomationRun.scheduled_at.desc())
    ).all()


@router.get("/{automation_id}/runs/{run_id}/events", response_model=list[AutomationEventOut])
def automation_events(
    automation_id: str,
    run_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> list[AutomationEvent]:
    _automation(db, user, automation_id)
    run = db.get(AutomationRun, run_id)
    if not run or run.automation_id != automation_id:
        raise ApiError(404, "not_found", "Automation run not found")
    return db.scalars(
        select(AutomationEvent)
        .where(AutomationEvent.automation_run_id == run_id)
        .order_by(AutomationEvent.seq)
    ).all()


# ---------------------------------------------------------------------------
# Internal: Scheduler token verification
# ---------------------------------------------------------------------------
def _verify_scheduler_token(
    x_scheduler_token: str | None = Header(default=None),
    settings: Settings = Depends(get_settings),
) -> None:
    expected = (
        settings.scheduler_tick_token
        or settings.secret("SCHEDULER_TOKEN")
        or settings.secret("SCHEDULER_TICK_TOKEN")
        or ""
    )
    if not expected or not x_scheduler_token or not hmac.compare_digest(x_scheduler_token, expected):
        raise ApiError(401, "unauthorized", "Invalid scheduler token")


# ---------------------------------------------------------------------------
# Internal: Due automation listing (called by Cloudflare control plane)
# ---------------------------------------------------------------------------
@router.get("/internal/scheduler/due")
def scheduler_due_automations(
    _: None = Depends(_verify_scheduler_token),
    db: Session = Depends(get_db),
) -> list[dict[str, Any]]:
    """List enabled automations whose next run is due.

    Protected by the scheduler shared secret; returns only scheduling metadata
    (never prompts? prompt is returned because the control plane only dispatches
    ids and the backend executes from its own DB; prompts are not included).
    """
    now = utcnow().replace(tzinfo=None)
    rows = db.scalars(
        select(Automation)
        .where(
            Automation.enabled.is_(True),
            Automation.next_run_at.is_not(None),
            Automation.next_run_at <= now,
        )
        .order_by(Automation.next_run_at.asc())
        .limit(50)
    ).all()
    return [
        {
            "id": row.id,
            "workspace_id": row.workspace_id,
            "name": row.name,
            "next_run_at": row.next_run_at.isoformat() if row.next_run_at else None,
            "enabled": row.enabled,
            "recurrence": row.recurrence,
            "timezone": row.timezone,
            "missed_run_policy": row.missed_run_policy,
            "max_retries": row.max_retries,
            "retry_delay_seconds": row.retry_delay_seconds,
        }
        for row in rows
    ]


# ---------------------------------------------------------------------------
# Internal: Scheduler dispatch (called by Cloudflare control plane)
# ---------------------------------------------------------------------------
@router.post("/internal/scheduler/dispatch", response_model=SchedulerDispatchOut)
async def scheduler_dispatch(
    payload: SchedulerDispatchIn,
    _: None = Depends(_verify_scheduler_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> SchedulerDispatchOut:
    """Dispatch a due automation for execution.

    Called by the Cloudflare control plane after it has:
      1. Identified a due automation
      2. Started/reused a Codespace
      3. Bootstrapped a fresh BACKEND_AUTH_TOKEN
      4. Waited for backend readiness

    Creates the AutomationRun record (idempotent) and returns so the
    control plane can proceed to trigger execution via the backend's
    normal agent run flow.
    """
    automation = db.get(Automation, payload.automation_id)
    if not automation:
        return SchedulerDispatchOut(ok=False, error="Automation not found")

    # Idempotency: skip if a run already exists for this exact scheduled instant
    existing = db.scalar(
        select(AutomationRun.id).where(AutomationRun.idempotency_key == payload.idempotency_key)
    )
    if existing:
        return SchedulerDispatchOut(
            ok=True,
            automation_run_id=existing,
            status="duplicate",
        )

    run = AutomationRun(
        id=new_id(),
        automation_id=automation.id,
        workspace_id=automation.workspace_id,
        scheduled_at=payload.scheduled_at,
        status="queued",
        idempotency_key=payload.idempotency_key,
        lease_until=None,
    )
    db.add(run)
    db.commit()
    audit(
        db,
        action="automation.dispatch",
        actor_id=automation.owner_id,
        workspace_id=automation.workspace_id,
        resource_type="automation",
        resource_id=automation.id,
        metadata={"run_id": run.id, "scheduled_at": payload.scheduled_at.isoformat()},
    )
    return SchedulerDispatchOut(ok=True, automation_run_id=run.id, status="queued")


@router.post("/internal/scheduler/execute", response_model=SchedulerDispatchOut)
async def scheduler_execute(
    payload: SchedulerDispatchIn,
    _: None = Depends(_verify_scheduler_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> SchedulerDispatchOut:
    """Execute a due automation immediately.

    This is the synchronous execution path used by the control plane when
    it has a ready Codespace backend. Creates the run record, runs the
    agent turn via the existing Antigravity harness, and persists results.

    Never marks a run completed until actual work and result persistence
    succeed.
    """
    automation = db.get(Automation, payload.automation_id)
    if not automation:
        return SchedulerDispatchOut(ok=False, error="Automation not found")

    agent = db.get(Agent, automation.agent_id)
    if not agent or agent.workspace_id != automation.workspace_id:
        return SchedulerDispatchOut(ok=False, error="Agent not found in workspace")

    # Idempotency check
    existing = db.scalar(
        select(AutomationRun.id).where(AutomationRun.idempotency_key == payload.idempotency_key)
    )
    if existing:
        run = db.get(AutomationRun, existing)
        return SchedulerDispatchOut(ok=True, automation_run_id=run.id, status=run.status)

    # Validate that the owner's workspace membership and agent are still active
    # before doing autonomous work on their behalf.
    from ..models import WorkspaceMember

    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == automation.workspace_id,
            WorkspaceMember.user_id == automation.owner_id,
            WorkspaceMember.status == "active",
        )
    )
    if not member or agent.status != "active":
        return SchedulerDispatchOut(ok=False, error="Automation owner membership or agent is not active")

    # Create run record
    run = AutomationRun(
        id=new_id(),
        automation_id=automation.id,
        workspace_id=automation.workspace_id,
        scheduled_at=payload.scheduled_at,
        status="running",
        started_at=utcnow(),
        idempotency_key=payload.idempotency_key,
        lease_until=None,
    )
    db.add(run)
    db.flush()
    # Advance the automation schedule atomically with claiming this instant so
    # subsequent scans do not repeatedly pick up the same due occurrence.
    try:
        if automation.recurrence.get("frequency") == "one_time":
            automation.next_run_at = None
            automation.enabled = False
        else:
            automation.next_run_at = compute_next_run(
                automation.recurrence,
                automation.timezone,
                payload.scheduled_at.replace(tzinfo=None) if payload.scheduled_at.tzinfo else payload.scheduled_at,
            )
    except ApiError:
        pass

    # Create a chat for this automation run
    chat = Chat(
        id=new_id(),
        workspace_id=automation.workspace_id,
        owner_id=automation.owner_id,
        agent_id=agent.id,
        title=f"Scheduled: {automation.name}",
    )
    db.add(chat)
    db.flush()
    db.add(Message(
        id=new_id(), chat_id=chat.id, workspace_id=automation.workspace_id,
        role="user", content=automation.prompt, status="completed",
    ))

    agent_run = AgentRun(
        id=new_id(),
        workspace_id=automation.workspace_id,
        actor_id=automation.owner_id,
        agent_id=agent.id,
        version_id=automation.pinned_version_id or agent.current_version_id,
        chat_id=chat.id,
        scheduled_task_run_id=None,
        status="queued",
    )
    db.add(agent_run)
    db.flush()
    run.agent_run_id = agent_run.id

    # Build tool registry and execute
    adapter = get_model_adapter()
    specs = build_registry(db, settings, automation.workspace_id, automation.owner_id, agent.id,
                           chat_id=chat.id, run_id=agent_run.id)
    outcome = await run_turn(db, agent_run, specs, adapter, settings)

    # Persist results - never mark completed until work and persistence succeed
    run.status = "completed" if outcome.status == "completed" else "failed"
    run.summary = (outcome.content or "")[:1000]
    run.error = outcome.error
    run.finished_at = utcnow()
    automation.last_run_at = utcnow()

    # Emit automation-level events
    from ..services.run_events import emit_committed_run_event
    emit_committed_run_event(
        db, run, "automation.run.status",
        status=run.status, error=run.error, summary=run.summary,
    )

    db.commit()
    return SchedulerDispatchOut(ok=True, automation_run_id=run.id, status=run.status)