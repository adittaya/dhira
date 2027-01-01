"""Dynamic UI interaction lifecycle: create, respond, dismiss and resume.

Mirrors the artifacts service pattern (persist + emit a committed run event).
Security contract (§6): secret field values are encrypted into ``secrets``
(backend-only, Fernet) and replaced with a "[STORED]" placeholder everywhere
else — the stored response, run events, the linked Message context and the
model-visible resume prompt never contain plaintext credentials.
"""
from __future__ import annotations

import json
from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..config import Settings
from ..errors import ApiError
from ..models import AgentRun, Message, ToolCall, UIInteraction, new_id, utcnow
from ..security import encrypt_secret, redact
from .run_events import emit_committed_run_event, emit_run_event
from .runtime import RunOutcome, _tool_loop, system_prompt
from .tools import ToolSpec
from .ui_components import is_known, secret_fields, validate_data, validate_response


def _linked_run(db: Session, interaction: UIInteraction) -> AgentRun | None:
    if not interaction.agent_run_id:
        return None
    run = db.get(AgentRun, interaction.agent_run_id)
    if not run or run.workspace_id != interaction.workspace_id:
        return None
    return run


def _sync_message(db: Session, interaction: UIInteraction) -> None:
    """Keep the linked role="ui" Message context in sync with the interaction."""
    if not interaction.chat_id:
        return
    rows = db.scalars(
        select(Message).where(Message.chat_id == interaction.chat_id, Message.role == "ui")
    ).all()
    for message in rows:
        context = message.context if isinstance(message.context, dict) else {}
        if context.get("interaction_id") == interaction.id:
            message.context = {
                **context,
                "data": interaction.data,
                "status": interaction.status,
                "response": interaction.response,
            }
            db.flush()
            break


def create_interaction(
    db: Session,
    *,
    workspace_id: str,
    owner_id: str,
    chat_id: str | None,
    agent_run_id: str | None,
    component_type: str,
    data: dict[str, Any],
    prompt: str | None,
    blocking: bool,
) -> UIInteraction:
    """Validate, persist and announce a new UI interaction (committed ui.request)."""
    if not is_known(component_type):
        raise ApiError(400, "unknown_component", f"Unknown component type: {component_type}")
    validate_data(component_type, data)
    interaction = UIInteraction(
        id=new_id(),
        workspace_id=workspace_id,
        chat_id=chat_id,
        agent_run_id=agent_run_id,
        owner_id=owner_id,
        component_type=component_type,
        data=data,
        prompt=prompt,
        status="pending",
        response=None,
        secrets=None,
        blocking=blocking,
    )
    db.add(interaction)
    db.flush()
    if chat_id:
        db.add(Message(
            id=new_id(), chat_id=chat_id, workspace_id=workspace_id, role="ui",
            content=prompt or component_type, status="completed",
            context={
                "interaction_id": interaction.id,
                "component_type": component_type,
                "data": data,
                "prompt": prompt,
                "status": "pending",
                "response": None,
            },
            agent_run_id=agent_run_id,
        ))
    run = _linked_run(db, interaction)
    if run:
        emit_committed_run_event(
            db, run, "ui.request",
            interaction_id=interaction.id,
            component_type=component_type,
            data=data,
            prompt=prompt,
            blocking=blocking,
        )
    return interaction


def respond(db: Session, interaction: UIInteraction, *, actor_id: str, response: Any) -> UIInteraction:
    """Validate + answer a pending interaction, encrypting secret field values.

    Secret handling (§6): each ``type == "secret"`` form field value is encrypted
    into ``interaction.secrets`` and replaced with "[STORED]" in the response
    that is stored, emitted and later shown to the model. The ``secrets`` column
    is backend-only and never leaves the server.
    """
    if interaction.status != "pending":
        raise ApiError(409, "already_resolved", "This UI interaction has already been resolved")
    validate_response(interaction.component_type, response, interaction.data)

    secret_names = secret_fields(interaction.component_type, interaction.data)
    secrets = dict(interaction.secrets or {})
    if isinstance(response, dict) and isinstance(response.get("values"), dict):
        for name in secret_names:
            if name in response["values"]:
                secrets[name] = encrypt_secret(str(response["values"][name]))

    redacted = redact(response)
    # redact() masks secret-looking keys with "[REDACTED]"; restore the explicit
    # "[STORED]" placeholder so the UI shows a consistent, non-secret marker.
    if isinstance(redacted, dict) and isinstance(redacted.get("values"), dict):
        for name in secret_names:
            if name in redacted["values"]:
                redacted["values"][name] = "[STORED]"

    interaction.secrets = secrets or None
    interaction.response = redacted
    interaction.status = "answered"
    interaction.answered_at = utcnow()
    _sync_message(db, interaction)

    run = _linked_run(db, interaction)
    if run:
        emit_committed_run_event(
            db, run, "ui.response",
            interaction_id=interaction.id,
            component_type=interaction.component_type,
            response=redacted,
        )
    return interaction


def dismiss(db: Session, interaction: UIInteraction, *, actor_id: str) -> UIInteraction:
    """Mark a pending (typically non-blocking) interaction as skipped by the user."""
    if interaction.status != "pending":
        raise ApiError(409, "already_resolved", "This UI interaction has already been resolved")
    interaction.status = "dismissed"
    interaction.answered_at = utcnow()
    _sync_message(db, interaction)
    db.commit()
    return interaction


def update_data(db: Session, interaction: UIInteraction, *, data: dict[str, Any]) -> UIInteraction:
    """Live-update an interaction's component data and emit a committed ``ui.update``.

    Used by the ``update_ui`` tool so an already-rendered plan/activity/etc. can
    progress in real time. Data is validated against the component schema and
    synced to the linked role="ui" Message context so reloads reflect the latest
    state. The interaction must still be pending.
    """
    if interaction.status != "pending":
        raise ApiError(409, "already_resolved", "This UI interaction is no longer active")
    if not is_known(interaction.component_type):
        raise ApiError(400, "unknown_component", f"Unknown component type: {interaction.component_type}")
    validate_data(interaction.component_type, data)
    interaction.data = data
    _sync_message(db, interaction)
    run = _linked_run(db, interaction)
    if run:
        emit_committed_run_event(db, run, "ui.update", interaction_id=interaction.id, data=data)
    return interaction


def _pending_tool_call(db: Session, run: AgentRun, interaction: UIInteraction) -> ToolCall | None:
    rows = db.scalars(
        select(ToolCall).where(ToolCall.agent_run_id == run.id).order_by(ToolCall.created_at, ToolCall.id)
    ).all()
    for row in reversed(rows):
        result = row.result if isinstance(row.result, dict) else {}
        if result.get("interaction_id") == interaction.id:
            return row
    return rows[-1] if rows else None


async def resume_ui_response(
    db: Session,
    run: AgentRun,
    interaction: UIInteraction,
    specs: list[ToolSpec],
    adapter: ModelAdapter,
    settings: Settings,
) -> RunOutcome:
    """Continue a run paused on a blocking UI request after the user answered.

    Injects the REDACTED response as the pending tool_call result, persists the
    tool Message, flips the run back to "running" and continues the bounded tool
    loop so the model can keep working (call further tools or finish). Secrets
    are never part of the resumed context.
    """
    result: dict[str, Any] = {"interaction_id": interaction.id, "response": interaction.response}
    tool_call = _pending_tool_call(db, run, interaction)
    if tool_call is not None:
        tool_call.result = result
        tool_call.status = "completed"
    if run.chat_id:
        db.add(Message(
            id=new_id(), chat_id=run.chat_id, workspace_id=run.workspace_id,
            role="tool", content=json.dumps(result)[:50_000], status="completed",
            agent_run_id=run.id,
            context={
                "tool_call_id": tool_call.id if tool_call else new_id(),
                "tool_name": tool_call.tool_name if tool_call else "builtin:request_ui",
                "interaction_id": interaction.id,
            },
        ))
    run.status = "running"
    if tool_call is not None:
        emit_run_event(
            db, run, "tool.finished", tool_call_id=tool_call.id,
            tool=tool_call.tool_name, status="completed",
        )
    emit_run_event(db, run, "run.status", status="running")
    db.commit()

    prompt = (
        "The user responded to your UI request (" + interaction.component_type + ") with: "
        + json.dumps(interaction.response)[:8000]
        + "\nContinue the task. Do not re-ask for data you already have."
    )
    messages: list[dict[str, Any]] = [
        {"role": "system", "content": system_prompt(db, run)},
        {"role": "user", "content": prompt},
    ]
    return await _tool_loop(db, run, specs, adapter, settings, messages)
