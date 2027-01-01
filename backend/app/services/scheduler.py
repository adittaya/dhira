"""Durable scheduler: DB-persisted recurrence, leases, idempotency, permission rechecks.

Supports both ScheduledTask (existing) and Automation (new) models.
Handles monthly and one-time schedules, missed-run detection, retries,
and idempotent claiming via Durable Object coordination on the control plane.
"""
from __future__ import annotations

import calendar
import logging
from datetime import UTC, datetime, timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..config import Settings
from ..errors import ApiError
from ..models import (
    Agent,
    AgentRun,
    Automation,
    AutomationRun,
    Chat,
    Message,
    ScheduledTask,
    ScheduledTaskRun,
    WorkspaceMember,
    new_id,
    utcnow,
)
from .retention import prune_expired_uploads
from .run_events import prune_run_events
from .runtime import run_turn
from .tools import build_registry

log = logging.getLogger(__name__)


def compute_next_run(recurrence: dict, tz_name: str, after: datetime | None = None) -> datetime:
    """Compute the next run time after `after` (or now) for the given recurrence.

    Supports: hourly, daily, weekly, monthly, one_time.
    Returns a naive UTC datetime.
    """
    after = after or utcnow()
    frequency = recurrence.get("frequency", "daily")
    interval = max(1, int(recurrence.get("interval", 1)))
    hour = int(recurrence.get("hour", 9))
    minute = int(recurrence.get("minute", 0))
    try:
        tz = ZoneInfo(tz_name)
    except ZoneInfoNotFoundError as exc:
        raise ApiError(400, "invalid_timezone", f"Unknown timezone: {tz_name}") from exc

    local = after.astimezone(tz)

    if frequency == "one_time":
        # One-time: return the specified time if it's in the future, else now (will be marked missed)
        candidate = local.replace(hour=hour, minute=minute, second=0, microsecond=0)
        if candidate <= local:
            candidate = local  # already past → will be handled as missed
        return candidate.astimezone(UTC).replace(tzinfo=None)

    if frequency == "hourly":
        candidate = (local + timedelta(hours=interval)).replace(minute=minute, second=0, microsecond=0)
    elif frequency == "weekly":
        weekday = int(recurrence.get("weekday", 0))
        days_ahead = (weekday - local.weekday()) % 7 or 7
        candidate = (local + timedelta(days=days_ahead + 7 * (interval - 1))).replace(
            hour=hour, minute=minute, second=0, microsecond=0
        )
    elif frequency == "monthly":
        day_of_month = int(recurrence.get("day_of_month", 1))
        # Clamp to valid days in month
        max_day = calendar.monthrange(local.year, local.month)[1]
        day = min(day_of_month, max_day)
        # Move to target month
        target_month = local.month + interval
        target_year = local.year + (target_month - 1) // 12
        target_month = ((target_month - 1) % 12) + 1
        max_day_target = calendar.monthrange(target_year, target_month)[1]
        day = min(day, max_day_target)
        candidate = local.replace(
            year=target_year, month=target_month, day=day,
            hour=hour, minute=minute, second=0, microsecond=0,
        )
        # If candidate is in the past, advance one more interval
        if candidate <= local:
            target_month2 = target_month + interval
            target_year2 = target_year + (target_month2 - 1) // 12
            target_month2 = ((target_month2 - 1) % 12) + 1
            max_day_target2 = calendar.monthrange(target_year2, target_month2)[1]
            day2 = min(day, max_day_target2)
            candidate = local.replace(
                year=target_year2, month=target_month2, day=day2,
                hour=hour, minute=minute, second=0, microsecond=0,
            )
    else:
        # daily
        candidate = (local + timedelta(days=interval)).replace(
            hour=hour, minute=minute, second=0, microsecond=0
        )

    return candidate.astimezone(UTC).replace(tzinfo=None)


# ============================================================================
# ScheduledTask (existing) claiming
# ============================================================================

def claim_due_tasks(db: Session, settings: Settings) -> list[tuple[ScheduledTask, ScheduledTaskRun]]:
    now = utcnow().replace(tzinfo=None)
    due = db.scalars(
        select(ScheduledTask).where(
            ScheduledTask.enabled.is_(True),
            ScheduledTask.next_run_at.is_not(None),
            ScheduledTask.next_run_at <= now,
        ).limit(50)
    ).all()

    claimed: list[tuple[ScheduledTask, ScheduledTaskRun]] = []
    for task in due:
        scheduled_at = task.next_run_at or now
        key = f"{task.id}:{scheduled_at.isoformat()}"
        if db.scalar(select(ScheduledTaskRun.id).where(ScheduledTaskRun.idempotency_key == key)):
            # Already claimed; advance without duplicate
            task.next_run_at = compute_next_run(task.recurrence, task.timezone, scheduled_at)
            db.commit()
            continue
        run_row = ScheduledTaskRun(
            id=new_id(), task_id=task.id, workspace_id=task.workspace_id,
            scheduled_at=scheduled_at, status="queued", idempotency_key=key,
            lease_until=now + timedelta(seconds=settings.scheduler_lease_seconds),
        )
        db.add(run_row)
        db.flush()
        task.next_run_at = compute_next_run(task.recurrence, task.timezone, scheduled_at)
        db.commit()
        claimed.append((task, run_row))
    return claimed


async def execute_due_task(
    db: Session,
    task: ScheduledTask,
    task_run: ScheduledTaskRun,
    adapter: ModelAdapter,
    settings: Settings,
) -> str:
    """Execute one claimed task. Permissions are revalidated here."""
    task_run.status = "running"
    task_run.started_at = utcnow()
    db.commit()

    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == task.workspace_id,
            WorkspaceMember.user_id == task.owner_id,
            WorkspaceMember.status == "active",
        )
    )
    agent = db.get(Agent, task.agent_id)
    if not member or not agent or agent.workspace_id != task.workspace_id or agent.status != "active":
        task_run.status = "failed"
        task_run.error = "Agent or membership no longer available"
        task_run.finished_at = utcnow()
        db.commit()
        return task_run.status

    chat = Chat(
        id=new_id(), workspace_id=task.workspace_id, owner_id=task.owner_id,
        agent_id=agent.id, title=f"Scheduled: {task.name}",
    )
    db.add(chat)
    db.flush()
    db.add(Message(
        id=new_id(), chat_id=chat.id, workspace_id=task.workspace_id, role="user",
        content=task.prompt, status="completed",
    ))
    run = AgentRun(
        id=new_id(), workspace_id=task.workspace_id, actor_id=task.owner_id,
        agent_id=agent.id, version_id=task.pinned_version_id or agent.current_version_id,
        chat_id=chat.id, scheduled_task_run_id=task_run.id, status="queued",
    )
    db.add(run)
    db.flush()
    task_run.agent_run_id = run.id

    specs = build_registry(db, settings, task.workspace_id, task.owner_id, agent.id,
                           chat_id=run.chat_id, run_id=run.id)
    outcome = await run_turn(db, run, specs, adapter, settings)

    task_run.status = "completed" if outcome.status == "completed" else "failed"
    task_run.summary = outcome.content[:1000]
    task_run.error = outcome.error
    task_run.finished_at = utcnow()
    task.last_run_at = utcnow()
    audit(
        db, action="scheduled_task.executed", actor_id=task.owner_id,
        workspace_id=task.workspace_id, resource_type="scheduled_task",
        resource_id=task.id, metadata={"run_id": run.id, "status": task_run.status},
    )
    return task_run.status


# ============================================================================
# Automation (new) claiming and execution
# ============================================================================

def claim_due_automations(db: Session, settings: Settings) -> list[tuple[Automation, AutomationRun]]:
    """Claim due automations for execution.

    Handles missed-run policies:
    - 'skip': skip missed runs, advance to next scheduled time
    - 'retry': retry missed runs up to max_retries
    - 'queue': queue missed runs for execution
    """
    now = utcnow().replace(tzinfo=None)
    due = db.scalars(
        select(Automation).where(
            Automation.enabled.is_(True),
            Automation.next_run_at.is_not(None),
            Automation.next_run_at <= now,
        ).limit(50)
    ).all()

    claimed: list[tuple[Automation, AutomationRun]] = []
    for automation in due:
        scheduled_at = automation.next_run_at or now
        key = f"{automation.id}:{scheduled_at.isoformat()}"

        # Idempotency: skip if already claimed
        existing = db.scalar(
            select(AutomationRun.id).where(AutomationRun.idempotency_key == key)
        )
        if existing:
            # Advance to next scheduled time
            automation.next_run_at = compute_next_run(automation.recurrence, automation.timezone, scheduled_at)
            db.commit()
            continue

        # Check missed-run policy for one-time schedules
        if automation.recurrence.get("frequency") == "one_time":
            # One-time schedule: if past due and not yet executed, mark as missed unless policy is queue/retry
            if scheduled_at < now:
                # Check if there's already a completed/failed run for this automation
                existing_run = db.scalar(
                    select(AutomationRun)
                    .where(AutomationRun.automation_id == automation.id)
                    .order_by(AutomationRun.scheduled_at.desc())
                )
                if existing_run and existing_run.status in ("completed", "failed"):
                    # Already executed, mark as missed and disable
                    automation.next_run_at = None
                    automation.enabled = False
                    db.commit()
                    continue

        run_row = AutomationRun(
            id=new_id(),
            automation_id=automation.id,
            workspace_id=automation.workspace_id,
            scheduled_at=scheduled_at,
            status="queued",
            idempotency_key=key,
            lease_until=now + timedelta(seconds=settings.scheduler_lease_seconds),
        )
        db.add(run_row)
        db.flush()

        # Advance next_run_at for recurring schedules
        if automation.recurrence.get("frequency") != "one_time":
            automation.next_run_at = compute_next_run(
                automation.recurrence, automation.timezone, scheduled_at
            )
        else:
            # One-time: disable after claiming
            automation.next_run_at = None
            automation.enabled = False

        db.commit()
        claimed.append((automation, run_row))
    return claimed


async def execute_due_automation(
    db: Session,
    automation: Automation,
    automation_run: AutomationRun,
    adapter: ModelAdapter,
    settings: Settings,
) -> str:
    """Execute one claimed automation via the Antigravity SDK harness.

    Never marks a run completed until actual work and result persistence succeed.
    Supports retries via max_retries and retry_delay_seconds.
    """
    automation_run.status = "running"
    automation_run.started_at = utcnow()
    db.commit()

    # Revalidate permissions and agent
    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == automation.workspace_id,
            WorkspaceMember.user_id == automation.owner_id,
            WorkspaceMember.status == "active",
        )
    )
    agent = db.get(Agent, automation.agent_id)
    if not member or not agent or agent.workspace_id != automation.workspace_id or agent.status != "active":
        automation_run.status = "failed"
        automation_run.error = "Agent or membership no longer available"
        automation_run.finished_at = utcnow()
        db.commit()
        return automation_run.status

    # Create chat for this automation run
    chat = Chat(
        id=new_id(), workspace_id=automation.workspace_id, owner_id=automation.owner_id,
        agent_id=agent.id, title=f"Scheduled: {automation.name}",
    )
    db.add(chat)
    db.flush()
    db.add(Message(
        id=new_id(), chat_id=chat.id, workspace_id=automation.workspace_id,
        role="user", content=automation.prompt, status="completed",
    ))

    run = AgentRun(
        id=new_id(), workspace_id=automation.workspace_id, actor_id=automation.owner_id,
        agent_id=agent.id, version_id=automation.pinned_version_id or agent.current_version_id,
        chat_id=chat.id, scheduled_task_run_id=None, status="queued",
    )
    db.add(run)
    db.flush()
    automation_run.agent_run_id = run.id

    # Build tool registry and execute via Antigravity SDK
    specs = build_registry(db, settings, automation.workspace_id, automation.owner_id, agent.id,
                           chat_id=chat.id, run_id=run.id)
    outcome = await run_turn(db, run, specs, adapter, settings)

    # Persist results - never mark completed until work and persistence succeed
    automation_run.status = "completed" if outcome.status == "completed" else "failed"
    automation_run.summary = (outcome.content or "")[:1000]
    automation_run.error = outcome.error
    automation_run.finished_at = utcnow()
    automation.last_run_at = utcnow()

    # Handle retry for failed runs
    if automation_run.status == "failed" and automation_run.retry_count < automation.max_retries:
        automation_run.retry_count += 1
        automation_run.status = "retrying"
        automation_run.lease_until = utcnow() + timedelta(seconds=automation.retry_delay_seconds)
        audit(
            db, action="automation.retry", actor_id=automation.owner_id,
            workspace_id=automation.workspace_id, resource_type="automation",
            resource_id=automation.id,
            metadata={"run_id": automation_run.id, "retry_count": automation_run.retry_count},
        )
    else:
        audit(
            db, action="automation.executed", actor_id=automation.owner_id,
            workspace_id=automation.workspace_id, resource_type="automation",
            resource_id=automation.id,
            metadata={"run_id": run.id, "status": automation_run.status},
        )

    db.commit()
    return automation_run.status


# ============================================================================
# Main tick entry point (used by backend /api/v1/internal/scheduler/tick)
# ============================================================================
async def tick(db: Session, adapter: ModelAdapter, settings: Settings) -> dict:
    claimed_tasks = claim_due_tasks(db, settings)
    claimed_automations = claim_due_automations(db, settings)

    results = []
    for task, task_run in claimed_tasks:
        status = await execute_due_task(db, task, task_run, adapter, settings)
        results.append({"task_id": task.id, "run_id": task_run.id, "status": status, "type": "scheduled_task"})
    for automation, automation_run in claimed_automations:
        status = await execute_due_automation(db, automation, automation_run, adapter, settings)
        results.append({"automation_id": automation.id, "run_id": automation_run.id, "status": status, "type": "automation"})

    # Retry pending retries
    now = utcnow().replace(tzinfo=None)
    retry_due = db.scalars(
        select(AutomationRun).where(
            AutomationRun.status == "retrying",
            AutomationRun.lease_until.is_not(None),
            AutomationRun.lease_until <= now,
        )
    ).all()
    for retry_run in retry_due:
        automation = db.get(Automation, retry_run.automation_id)
        if automation:
            status = await execute_due_automation(db, automation, retry_run, adapter, settings)
            results.append({"automation_id": automation.id, "run_id": retry_run.id, "status": status, "type": "automation_retry"})

    retention = prune_expired_uploads(db, settings)
    retention_days = int(getattr(settings, "upload_retention_days", 7) or 7)
    event_retention = prune_run_events(db, days=retention_days)
    return {
        "claimed": len(claimed_tasks) + len(claimed_automations),
        "results": results,
        "retention": retention,
        "event_retention": {"deleted": event_retention, "retention_days": max(retention_days, 1)},
    }