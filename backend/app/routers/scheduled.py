"""Scheduled tasks and the durable worker trigger."""
from __future__ import annotations

import hmac
import logging

from fastapi import APIRouter, Depends, Header
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import Agent, ScheduledTask, ScheduledTaskRun, Workspace, new_id
from ..providers import get_model_adapter
from ..schemas import (
    ScheduledTaskCreate,
    ScheduledTaskOut,
    ScheduledTaskRunOut,
    ScheduledTaskUpdate,
)
from ..services.scheduler import compute_next_run, tick

router = APIRouter(prefix="/api/v1", tags=["scheduled-tasks"])


def _task(db: Session, user: UserContext, task_id: str) -> ScheduledTask:
    task = db.get(ScheduledTask, task_id)
    if not task:
        raise ApiError(404, "not_found", "Scheduled task not found")
    assert_workspace_access(db, user.id, task.workspace_id)
    return task


@router.get("/workspaces/{workspace_id}/scheduled-tasks", response_model=list[ScheduledTaskOut])
def list_tasks(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
               ws: Workspace = Depends(get_workspace)):
    return db.scalars(
        select(ScheduledTask).where(ScheduledTask.workspace_id == workspace_id)
    ).all()


@router.post("/workspaces/{workspace_id}/scheduled-tasks", response_model=ScheduledTaskOut, status_code=201)
def create_task(workspace_id: str, payload: ScheduledTaskCreate, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    agent = db.get(Agent, payload.agent_id)
    if not agent or agent.workspace_id != workspace_id:
        raise ApiError(404, "not_found", "Agent not found in this workspace")
    recurrence = payload.recurrence.model_dump()
    next_run = compute_next_run(recurrence, payload.timezone) if payload.enabled else None
    task = ScheduledTask(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id, agent_id=payload.agent_id,
        pinned_version_id=payload.pinned_version_id, name=payload.name,
        description=payload.description, prompt=payload.prompt, recurrence=recurrence,
        timezone=payload.timezone, enabled=payload.enabled, next_run_at=next_run,
        notification_preferences=payload.notification_preferences,
    )
    db.add(task)
    audit(db, action="scheduled_task.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="scheduled_task", resource_id=task.id,
          metadata={"frequency": recurrence["frequency"], "timezone": payload.timezone}, commit=False)
    db.commit()
    return task


@router.patch("/scheduled-tasks/{task_id}", response_model=ScheduledTaskOut)
def update_task(task_id: str, payload: ScheduledTaskUpdate, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db)):
    task = _task(db, user, task_id)
    for field in ("name", "description", "prompt", "timezone", "enabled"):
        value = getattr(payload, field)
        if value is not None:
            setattr(task, field, value)
    if payload.recurrence:
        task.recurrence = payload.recurrence.model_dump()
        task.next_run_at = compute_next_run(task.recurrence, task.timezone) if task.enabled else None
    elif payload.timezone is not None and task.enabled:
        task.next_run_at = compute_next_run(task.recurrence, task.timezone)
    audit(db, action="scheduled_task.updated", actor_id=user.id, workspace_id=task.workspace_id,
          resource_type="scheduled_task", resource_id=task.id, commit=False)
    db.commit()
    return task


@router.post("/scheduled-tasks/{task_id}/pause", response_model=ScheduledTaskOut)
def pause_task(task_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    task = _task(db, user, task_id)
    task.enabled = False
    task.next_run_at = None
    audit(db, action="scheduled_task.paused", actor_id=user.id, workspace_id=task.workspace_id,
          resource_type="scheduled_task", resource_id=task.id)
    return task


@router.post("/scheduled-tasks/{task_id}/resume", response_model=ScheduledTaskOut)
def resume_task(task_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    task = _task(db, user, task_id)
    task.enabled = True
    task.next_run_at = compute_next_run(task.recurrence, task.timezone)
    audit(db, action="scheduled_task.resumed", actor_id=user.id, workspace_id=task.workspace_id,
          resource_type="scheduled_task", resource_id=task.id)
    return task


@router.get("/scheduled-tasks/{task_id}/runs", response_model=list[ScheduledTaskRunOut])
def runs(task_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    _task(db, user, task_id)
    return db.scalars(
        select(ScheduledTaskRun).where(ScheduledTaskRun.task_id == task_id).order_by(
            ScheduledTaskRun.scheduled_at.desc()
        )
    ).all()


@router.delete("/scheduled-tasks/{task_id}", status_code=204)
def delete_task(task_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    task = _task(db, user, task_id)
    task.enabled = False
    audit(db, action="scheduled_task.removed", actor_id=user.id, workspace_id=task.workspace_id,
          resource_type="scheduled_task", resource_id=task.id)
    return None


@router.post("/internal/scheduler/tick", summary="External cron / platform trigger for due schedules")
async def scheduler_tick(db: Session = Depends(get_db), adapter: ModelAdapter = Depends(get_model_adapter),
                         settings: Settings = Depends(get_settings),
                         x_scheduler_token: str | None = Header(default=None)):
    # Scheduler auth is centralized (SCHEDULER_TOKEN / SCHEDULER_TICK_TOKEN). No Render dependency.
    expected = settings.scheduler_tick_token or settings.secret("SCHEDULER_TOKEN") or ""
    if not expected or not x_scheduler_token or not hmac.compare_digest(x_scheduler_token, expected):
        raise ApiError(401, "unauthorized", "Invalid scheduler token")
    # Keep model catalogs and unavailable-model alerts fresh without an admin visit.
    from ..services.model_management import refresh_stale_providers
    try:
        await refresh_stale_providers(db, settings)
    except Exception:  # pragma: no cover - catalog refresh must never block due tasks
        logging.getLogger(__name__).exception("Automatic model catalog refresh failed")
    return await tick(db, adapter, settings)
