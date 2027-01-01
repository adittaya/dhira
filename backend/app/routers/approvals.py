"""Approvals, usage and audit views."""
from __future__ import annotations

from datetime import UTC, datetime

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import AgentRun, Approval, Workspace
from ..providers import get_agent_harness, get_model_adapter
from ..schemas import ApprovalDecision, ApprovalOut, ToolCallOut
from ..services.harness import AgentHarness
from ..services.tools import build_registry

router = APIRouter(prefix="/api/v1", tags=["approvals"])


@router.get("/approvals/pending", response_model=list[ApprovalOut])
def pending(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
            ws: Workspace = Depends(get_workspace)):
    return db.scalars(
        select(Approval).where(Approval.workspace_id == workspace_id, Approval.status == "pending")
    ).all()


@router.post("/approvals/{approval_id}/decision")
async def decide(approval_id: str, payload: ApprovalDecision, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db), adapter: ModelAdapter = Depends(get_model_adapter),
                 harness: AgentHarness = Depends(get_agent_harness),
                 settings: Settings = Depends(get_settings)):
    approval = db.get(Approval, approval_id)
    if not approval:
        raise ApiError(404, "not_found", "Approval not found")
    assert_workspace_access(db, user.id, approval.workspace_id)
    if approval.status != "pending":
        raise ApiError(409, "already_decided", "This approval has already been decided")
    approval.status = "approved" if payload.approve else "denied"
    approval.decided_by = user.id
    approval.decided_at = datetime.now(UTC)
    from ..services.activity import activity_state
    activity_state.decrement("pending_operations")
    run = db.get(AgentRun, approval.agent_run_id) if approval.agent_run_id else None
    if not run:
        db.commit()
        return {"status": approval.status}
    specs = build_registry(db, settings, run.workspace_id, user.id, run.agent_id,
                           chat_id=run.chat_id, run_id=run.id)
    outcome = await harness.resume(db, run, payload.approve, approval, specs, adapter, settings)
    audit(db, action="approval.decided", actor_id=user.id, workspace_id=approval.workspace_id,
          resource_type="approval", resource_id=approval.id,
          metadata={"approved": payload.approve, "run_status": outcome.status})
    return {"status": approval.status, "run_status": outcome.status, "content": outcome.content}


@router.get("/approvals/{approval_id}/tool-calls", response_model=list[ToolCallOut])
def tool_calls(approval_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    approval = db.get(Approval, approval_id)
    if not approval:
        raise ApiError(404, "not_found", "Approval not found")
    assert_workspace_access(db, user.id, approval.workspace_id)
    if not approval.tool_call_id:
        return []
    from ..models import ToolCall
    call = db.get(ToolCall, approval.tool_call_id)
    return [call] if call else []


@router.get("/workspaces/{workspace_id}/usage")
def usage(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
          ws: Workspace = Depends(get_workspace)):
    from ..models import UsageEvent
    rows = db.scalars(
        select(UsageEvent).where(UsageEvent.workspace_id == workspace_id).order_by(
            UsageEvent.created_at.desc()
        ).limit(500)
    ).all()
    return {
        "provider": rows[0].provider if rows else "nvidia",
        "events": len(rows),
        "units": sum(r.units for r in rows),
        "estimated_cost_usd": sum(r.cost_estimate_usd for r in rows),
        "items": [
            {"provider": r.provider, "model": r.model, "kind": r.kind, "units": r.units,
             "created_at": r.created_at.isoformat()}
            for r in rows
        ],
    }


@router.get("/workspaces/{workspace_id}/audit-events")
def audit_events(workspace_id: str, limit: int = 100, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    from ..models import AuditEvent
    rows = db.scalars(
        select(AuditEvent).where(AuditEvent.workspace_id == workspace_id).order_by(
            AuditEvent.created_at.desc()
        ).limit(min(limit, 500))
    ).all()
    return [
        {"action": r.action, "actor_id": r.actor_id, "resource_type": r.resource_type,
         "resource_id": r.resource_id, "metadata": r.meta, "created_at": r.created_at.isoformat()}
        for r in rows
    ]
