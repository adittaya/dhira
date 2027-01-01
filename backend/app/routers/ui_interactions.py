"""Dynamic UI interactions: respond to and restore AI-requested components.

Secrets are never exposed: UIInteractionOut has no `secrets` field and the
stored/emitted response only carries "[STORED]" placeholders (§6).
"""
from __future__ import annotations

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
from ..models import AgentRun, UIInteraction, Workspace
from ..providers import get_model_adapter
from ..schemas import UIInteractionOut, UIInteractionResponse
from ..services.tools import build_registry
from ..services.ui_interactions import dismiss, respond, resume_ui_response

router = APIRouter(prefix="/api/v1", tags=["ui-interactions"])


def _interaction(db: Session, user: UserContext, interaction_id: str) -> UIInteraction:
    interaction = db.get(UIInteraction, interaction_id)
    if not interaction:
        raise ApiError(404, "not_found", "UI interaction not found")
    assert_workspace_access(db, user.id, interaction.workspace_id)
    return interaction


@router.post("/ui-interactions/{interaction_id}/response")
async def post_response(
    interaction_id: str,
    payload: UIInteractionResponse,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    adapter: ModelAdapter = Depends(get_model_adapter),
    settings: Settings = Depends(get_settings),
):
    interaction = _interaction(db, user, interaction_id)
    if interaction.status != "pending":
        raise ApiError(409, "already_resolved", "This UI interaction has already been resolved")
    respond(db, interaction, actor_id=user.id, response=payload.response)

    run_status: str | None = None
    if interaction.blocking and interaction.agent_run_id:
        run = db.get(AgentRun, interaction.agent_run_id)
        if run and run.status == "awaiting_ui":
            specs = build_registry(
                db, settings, run.workspace_id, user.id, run.agent_id,
                chat_id=run.chat_id, run_id=run.id,
            )
            outcome = await resume_ui_response(db, run, interaction, specs, adapter, settings)
            run_status = outcome.status

    audit(
        db,
        action="ui_interaction.responded",
        actor_id=user.id,
        workspace_id=interaction.workspace_id,
        resource_type="ui_interaction",
        resource_id=interaction.id,
        metadata={"component_type": interaction.component_type, "run_status": run_status},
    )
    return {
        "status": interaction.status,
        "interaction": UIInteractionOut.model_validate(interaction),
        "run_status": run_status,
    }


@router.post("/ui-interactions/{interaction_id}/dismiss")
def post_dismiss(
    interaction_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    interaction = _interaction(db, user, interaction_id)
    if interaction.status != "pending":
        raise ApiError(409, "already_resolved", "This UI interaction has already been resolved")
    dismiss(db, interaction, actor_id=user.id)
    audit(
        db,
        action="ui_interaction.dismissed",
        actor_id=user.id,
        workspace_id=interaction.workspace_id,
        resource_type="ui_interaction",
        resource_id=interaction.id,
        metadata={"component_type": interaction.component_type},
    )
    return {"status": interaction.status, "interaction": UIInteractionOut.model_validate(interaction)}


@router.get("/ui-interactions/{interaction_id}", response_model=UIInteractionOut)
def get_interaction(
    interaction_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return _interaction(db, user, interaction_id)


@router.get("/workspaces/{workspace_id}/ui-interactions", response_model=list[UIInteractionOut])
def list_interactions(
    workspace_id: str,
    status: str | None = None,
    chat_id: str | None = None,
    run_id: str | None = None,
    limit: int = 100,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
):
    query = select(UIInteraction).where(UIInteraction.workspace_id == workspace_id)
    if status:
        query = query.where(UIInteraction.status == status)
    if chat_id:
        query = query.where(UIInteraction.chat_id == chat_id)
    if run_id:
        query = query.where(UIInteraction.agent_run_id == run_id)
    return db.scalars(
        query.order_by(UIInteraction.created_at.desc(), UIInteraction.id).limit(min(limit, 200))
    ).all()
