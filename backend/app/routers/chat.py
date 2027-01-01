"""Chat, messages and agent runs."""
from __future__ import annotations

import asyncio
import json
from datetime import UTC, timedelta

from fastapi import APIRouter, BackgroundTasks, Depends, Request
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from sqlalchemy.orm import Session, sessionmaker

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db, get_session_factory
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import Agent, AgentRun, AgentRunEvent, Chat, Message, Workspace, new_id, utcnow
from ..providers import get_agent_harness, get_model_adapter
from ..schemas import AgentRunOut, ChatCreate, ChatOut, ChatUpdate, MessageCreate, MessageOutFull
from ..security import redact
from ..services import active_runs
from ..services.activity import activity_state
from ..services.harness import AgentHarness
from ..services.mentions import mention_gate, resolve_mentions
from ..services.model_management import build_runtime_adapter, require_activated_model
from ..services.run_events import emit_committed_run_event, emit_run_event, list_run_events
from ..services.suggestions import session_suggestions
from ..services.thinking import thinking_level_from_context
from ..services.tools import build_registry

router = APIRouter(prefix="/api/v1", tags=["chat"])


def _chat(db: Session, user: UserContext, chat_id: str) -> Chat:
    chat = db.get(Chat, chat_id)
    if not chat:
        raise ApiError(404, "not_found", "Chat not found")
    assert_workspace_access(db, user.id, chat.workspace_id)
    return chat


def _enforce_run_timeout(db: Session, run: AgentRun, settings: Settings) -> AgentRun:
    if run.status != "running" or run.created_at is None:
        return run
    created = run.created_at if run.created_at.tzinfo else run.created_at.replace(tzinfo=UTC)
    if utcnow() - created < timedelta(seconds=settings.antigravity_run_timeout_s):
        return run
    last_error = db.scalar(
        select(AgentRunEvent.payload).where(
            AgentRunEvent.run_id == run.id, AgentRunEvent.type == "step.failed"
        ).order_by(AgentRunEvent.seq.desc()).limit(1)
    )
    detail = str((last_error or {}).get("error") or "")[:200]
    run.status = "failed"
    run.error = f"Agent run timed out after {settings.antigravity_run_timeout_s}s"
    if detail:
        run.error += f": {detail}"
    run.finished_at = utcnow()
    db.commit()
    emit_committed_run_event(db, run, "run.finished", status="failed", error=run.error)
    return run


async def _execute_run(
    run_id: str,
    adapter: ModelAdapter,
    harness: AgentHarness,
    settings: Settings,
    session_factory: sessionmaker,
    user_message: str | None = None,
) -> None:
    activity_state.increment("background_operations")
    activity_state.increment("active_agent_tasks")
    activity_state.mark_meaningful()
    try:
        with session_factory() as db:
            run = db.get(AgentRun, run_id)
            if run is None or run.status != "queued":
                return
            try:
                # Chat-scope tool gating: the run's triggering message decides which
                # MCP tool categories are advertised to the model (schemas dominate
                # every request; see tools._CHAT_CATEGORY_HINTS).
                server_ids, tool_refs, categories = mention_gate(db, run.chat_id)
                specs = build_registry(db, settings, run.workspace_id, run.actor_id, run.agent_id,
                                       chat_id=run.chat_id, run_id=run.id, user_message=user_message,
                                       mentioned_server_ids=server_ids,
                                       mentioned_tool_refs=tool_refs,
                                       mentioned_categories=categories)
                await asyncio.wait_for(
                    harness.run(db, run, specs, adapter, settings),
                    timeout=settings.antigravity_run_timeout_s,
                )
            except Exception as exc:  # noqa: BLE001
                db.rollback()
                run = db.get(AgentRun, run_id)
                if run is None:
                    return
                run.status = "failed"
                if isinstance(exc, asyncio.TimeoutError):
                    run.error = f"Agent run timed out after {settings.antigravity_run_timeout_s}s"
                else:
                    run.error = str(redact(str(exc)) or type(exc).__name__)[:500]
                run.finished_at = utcnow()
                db.commit()
                emit_committed_run_event(
                    db, run, "run.status", status="failed", error=run.error
                )
                emit_committed_run_event(
                    db, run, "run.finished", status="failed", error=run.error
                )
    finally:
        activity_state.decrement("active_agent_tasks")
        activity_state.decrement("background_operations")


@router.get("/suggestions")
def chat_suggestions(
    workspace_id: str | None = None,
    chat_id: str | None = None,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> dict:
    if chat_id:
        ws_id = _chat(db, user, chat_id).workspace_id
    elif workspace_id:
        assert_workspace_access(db, user.id, workspace_id)
        ws_id = workspace_id
    else:
        raise ApiError(400, "invalid_request", "workspace_id or chat_id is required")
    return {"suggestions": session_suggestions(db, ws_id, chat_id), "chat_id": chat_id}


@router.post("/workspaces/{workspace_id}/chats", response_model=ChatOut, status_code=201)
def create_chat(workspace_id: str, payload: ChatCreate, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    if payload.agent_id:
        agent = db.get(Agent, payload.agent_id)
        if not agent or agent.workspace_id != workspace_id:
            raise ApiError(404, "not_found", "Agent not found in this workspace")
    chat = Chat(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id,
        agent_id=payload.agent_id, title=payload.title or "New chat",
    )
    db.add(chat)
    audit(db, action="chat.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="chat", resource_id=chat.id, commit=False)
    db.commit()
    return chat


@router.get("/workspaces/{workspace_id}/chats", response_model=list[ChatOut])
def list_chats(workspace_id: str, limit: int = 50, cursor: str | None = None,
               user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
               ws: Workspace = Depends(get_workspace)):
    query = select(Chat).where(Chat.workspace_id == workspace_id)
    if cursor:
        anchor = db.get(Chat, cursor)
        if anchor and anchor.workspace_id == workspace_id:
            query = query.where(
                (Chat.updated_at < anchor.updated_at)
                | ((Chat.updated_at == anchor.updated_at) & (Chat.id < anchor.id))
            )
    return db.scalars(
        query.order_by(Chat.pinned.desc(), Chat.updated_at.desc(), Chat.id.desc()).limit(min(limit, 100))
    ).all()


@router.get("/chats/{chat_id}", response_model=ChatOut)
def get_chat(chat_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    chat = _chat(db, user, chat_id)
    if chat.unread:
        chat.unread = False
        db.commit()
    return chat


@router.patch("/chats/{chat_id}", response_model=ChatOut)
def update_chat(chat_id: str, payload: ChatUpdate, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db)):
    chat = _chat(db, user, chat_id)
    for field in ("title", "pinned", "archived", "unread", "icon"):
        value = getattr(payload, field)
        if value is not None:
            setattr(chat, field, value.strip() if isinstance(value, str) else value)
    db.commit()
    audit(db, action="chat.updated", actor_id=user.id, workspace_id=chat.workspace_id,
          resource_type="chat", resource_id=chat.id,
          metadata={"fields": [f for f in ("title", "pinned", "archived", "unread", "icon")
                               if getattr(payload, f) is not None]})
    return chat


@router.post("/chats/{chat_id}/duplicate", response_model=ChatOut, status_code=201)
def duplicate_chat(chat_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    source = _chat(db, user, chat_id)
    copy = Chat(
        id=new_id(), workspace_id=source.workspace_id, owner_id=user.id,
        agent_id=source.agent_id, title="Copy of " + source.title, icon=source.icon,
    )
    db.add(copy)
    db.commit()
    audit(db, action="chat.duplicated", actor_id=user.id, workspace_id=copy.workspace_id,
          resource_type="chat", resource_id=copy.id, metadata={"source_id": source.id})
    return copy


@router.delete("/chats/{chat_id}", status_code=204)
def delete_chat(chat_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    chat = _chat(db, user, chat_id)
    workspace_id = chat.workspace_id
    db.delete(chat)
    db.commit()
    audit(db, action="chat.deleted", actor_id=user.id, workspace_id=workspace_id,
          resource_type="chat", resource_id=chat_id)
    return None


@router.get("/chats/{chat_id}/messages", response_model=list[MessageOutFull])
def list_messages(chat_id: str, limit: int = 100, user: UserContext = Depends(get_current_user),
                  db: Session = Depends(get_db)):
    chat = _chat(db, user, chat_id)
    if chat.unread:
        chat.unread = False
        db.commit()
    return db.scalars(
        select(Message).where(Message.chat_id == chat_id).order_by(Message.created_at, Message.id).limit(min(limit, 200))
    ).all()


@router.post("/chats/{chat_id}/messages", response_model=AgentRunOut)
async def post_message(chat_id: str, payload: MessageCreate, background_tasks: BackgroundTasks,
                       user: UserContext = Depends(get_current_user),
                       db: Session = Depends(get_db), adapter: ModelAdapter = Depends(get_model_adapter),
                       harness: AgentHarness = Depends(get_agent_harness),
                       settings: Settings = Depends(get_settings),
                       session_factory: sessionmaker = Depends(get_session_factory)):
    chat = _chat(db, user, chat_id)
    context = dict(payload.context or {})
    try:
        thinking_level = thinking_level_from_context(context)
        if payload.thinking_level is not None:
            thinking_level = thinking_level_from_context({"thinking_level": payload.thinking_level})
    except ValueError as exc:
        raise ApiError(400, "invalid_thinking_level", str(exc)) from exc
    if thinking_level:
        context["thinking_level"] = thinking_level
    else:
        for key in ("thinking_level", "thinking_variant", "thinking", "reasoning_effort"):
            context.pop(key, None)
    if bool(payload.provider) != bool(payload.model):
        raise ApiError(400, "invalid_model_selection", "Provider and model must be chosen together")
    if payload.provider and payload.model:
        require_activated_model(db, payload.provider, payload.model)
        context["provider"] = payload.provider
        context["model"] = payload.model
    else:
        context.pop("provider", None)
        context.pop("model", None)
    mentions = resolve_mentions(db, chat.workspace_id, context.get("mentions"))
    if mentions:
        context["mentions"] = mentions
    else:
        context.pop("mentions", None)
    from ..models import utcnow

    db.add(Message(
        id=new_id(), chat_id=chat.id, workspace_id=chat.workspace_id, role="user",
        content=payload.content, status="completed", context=context,
    ))
    chat.updated_at = utcnow()
    agent = db.get(Agent, chat.agent_id) if chat.agent_id else None
    if agent and agent.workspace_id != chat.workspace_id:
        raise ApiError(403, "forbidden", "Agent belongs to another workspace")
    for mention in mentions:
        if mention["source"] == "agent":
            candidate = db.get(Agent, mention["id"])
            if candidate and candidate.workspace_id == chat.workspace_id and candidate.status != "archived":
                agent = candidate
            break
    run = AgentRun(
        id=new_id(), workspace_id=chat.workspace_id, actor_id=user.id,
        agent_id=agent.id if agent else None,
        version_id=agent.current_version_id if agent else None,
        chat_id=chat.id, status="queued",
    )
    db.add(run)
    emit_run_event(db, run, "run.status", status="queued")
    db.commit()
    run_adapter = (
        build_runtime_adapter(db, settings, provider=payload.provider, model=payload.model)
        if payload.provider and payload.model else adapter
    )
    background_tasks.add_task(_execute_run, run.id, run_adapter, harness, settings, session_factory,
                              payload.content)
    return run


@router.get("/agent-runs/{run_id}", response_model=AgentRunOut)
def get_run(run_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
            settings: Settings = Depends(get_settings)):
    run = db.get(AgentRun, run_id)
    if not run:
        raise ApiError(404, "not_found", "Run not found")
    assert_workspace_access(db, user.id, run.workspace_id)
    return _enforce_run_timeout(db, run, settings)


@router.get("/agent-runs/{run_id}/events", summary="Durable SSE run events (no credentials in payload)")
async def run_events(request: Request, run_id: str, after: int = 0,
                     user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                     settings: Settings = Depends(get_settings)):
    run = db.get(AgentRun, run_id)
    if not run:
        raise ApiError(404, "not_found", "Run not found")
    assert_workspace_access(db, user.id, run.workspace_id)
    _enforce_run_timeout(db, run, settings)
    try:
        last_event_id = int(request.headers.get("Last-Event-ID") or 0)
    except ValueError:
        last_event_id = 0
    cursor = max(after, last_event_id)
    terminal = {"completed", "failed", "cancelled"}

    async def events():
        nonlocal cursor
        activity_state.increment("active_streams")
        activity_state.mark_meaningful()
        try:
            for _ in range(300):
                db.expire_all()
                current = db.get(AgentRun, run_id)
                if current is None:
                    return
                current = _enforce_run_timeout(db, current, settings)
                rows = list_run_events(db, run_id, after=cursor, limit=100)
                for row in rows:
                    cursor = max(cursor, int(row.seq))
                    payload = {
                        "seq": row.seq,
                        "run_id": run_id,
                        "type": row.type,
                        **row.payload,
                    }
                    yield f"id: {row.seq}\nevent: {row.type}\ndata: {json.dumps(payload)}\n\n"
                    if row.type == "run.finished":
                        return
                if current.status in terminal:
                    fallback = {
                        "run_id": current.id,
                        "status": current.status,
                        "usage": current.usage,
                        "error": current.error,
                        "finished_at": current.finished_at.isoformat() if current.finished_at else None,
                    }
                    yield f"event: status\ndata: {json.dumps(fallback)}\n\n"
                    return
                await asyncio.sleep(0.4)
        finally:
            activity_state.decrement("active_streams")

    return StreamingResponse(
        events(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@router.post("/agent-runs/{run_id}/cancel", response_model=AgentRunOut)
async def cancel_run(
    run_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    run = db.get(AgentRun, run_id)
    if not run:
        raise ApiError(404, "not_found", "Run not found")
    assert_workspace_access(db, user.id, run.workspace_id)
    if run.status in {"completed", "failed", "cancelled"}:
        raise ApiError(409, "run_finished", "Run has already finished")
    run.status = "cancelled"
    run.finished_at = utcnow()
    emit_run_event(db, run, "run.status", status="cancelled")
    emit_run_event(db, run, "run.finished", status="cancelled")
    db.commit()
    # Best-effort immediate interrupt of the in-flight turn; the committed
    # cancelled status above is the durable fallback if the run is on another worker.
    if settings.antigravity_native_cancel:
        await active_runs.cancel(run_id)
    return run
