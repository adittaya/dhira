"""Dynamic UI interaction tests: request_ui tool, pause/resume, secrets, validation."""
from __future__ import annotations

import asyncio
import json

import pytest
from sqlalchemy import select

from app.adapters.llm import Completion
from app.config import Settings
from app.errors import ApiError
from app.models import AgentRun, Artifact, Message, ToolCall, UIInteraction
from app.schemas import UIInteractionOut
from app.security import decrypt_secret
from app.services.run_events import list_run_events
from app.services.runtime import run_turn
from app.services.tools import build_registry, execute_tool
from app.services.ui_components import (
    COMPONENT_TYPES,
    ComponentSpec,
    is_known,
    secret_fields,
    validate_data,
    validate_response,
)
from app.services.ui_interactions import create_interaction, dismiss, respond, resume_ui_response

from .conftest import USER_A, USER_B


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _tool_run(client, db, run_id):
    ws = _workspace(client)
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "UI chat"}
    ).json()
    run = AgentRun(
        id=run_id, workspace_id=ws["id"], actor_id="user-a", chat_id=chat["id"],
        status="queued", provider="test", model="test-model",
    )
    db.add(run)
    db.commit()
    return ws, chat, run


class _RecordingAdapter:
    """Captures the messages sent to the model so tests can audit context."""

    name = "recording"

    def __init__(self):
        self.seen: list[list[dict]] = []

    async def complete(self, messages, tools=None, model=None) -> Completion:
        self.seen.append(messages)
        return Completion(content="done", usage={"prompt_tokens": 1, "completion_tokens": 1})


def test_request_ui_nonblocking_tool_creates_interaction_message_and_event(client, db):
    ws, chat, run = _tool_run(client, db, "ui-nonblocking-direct")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    spec = next(s for s in specs if s.ref == "builtin:request_ui")
    assert not spec.requires_approval

    direct = asyncio.run(execute_tool(spec, {
        "component_type": "card",
        "data": {"title": "Hi", "body": "There"},
        "prompt": "Look at this",
        "blocking": False,
    }, Settings()))

    assert direct.get("isError") is not True, direct
    assert direct["status"] == "requested"
    assert "__ui_request__" not in direct

    interaction = db.get(UIInteraction, direct["interaction_id"])
    assert interaction is not None
    assert interaction.component_type == "card"
    assert interaction.blocking is False
    assert interaction.status == "pending"
    assert interaction.workspace_id == ws["id"]
    assert interaction.chat_id == chat["id"]
    assert interaction.agent_run_id == run.id

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert message is not None
    assert message.context["interaction_id"] == interaction.id
    assert message.context["component_type"] == "card"
    assert message.context["status"] == "pending"
    assert message.context["response"] is None

    events = [row for row in list_run_events(db, run.id, after=0, limit=20) if row.type == "ui.request"]
    assert events
    assert events[0].payload["interaction_id"] == interaction.id
    assert events[0].payload["component_type"] == "card"
    assert events[0].payload["blocking"] is False


def test_request_ui_nonblocking_inside_turn_continues_run(client, db, fake_adapter):
    ws, chat, run = _tool_run(client, db, "ui-nonblocking-turn")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    fake_adapter.queue = [
        Completion(
            content="",
            tool_calls=[{
                "id": "call_nb", "type": "function",
                "function": {"name": "request_ui", "arguments": json.dumps({
                    "component_type": "card",
                    "data": {"title": "Hi", "body": "There"},
                    "prompt": "Look at this",
                    "blocking": False,
                })},
            }],
        ),
        Completion(content="Shown the card.", usage={"prompt_tokens": 1, "completion_tokens": 1}),
    ]
    outcome = asyncio.run(run_turn(db, run, specs, fake_adapter, Settings()))

    # Non-blocking → the run continues to a terminal state (does NOT pause).
    assert outcome.status == "completed", outcome
    db.refresh(run)
    assert run.status == "completed"

    interaction = db.scalar(select(UIInteraction).where(UIInteraction.agent_run_id == run.id))
    assert interaction is not None
    assert interaction.component_type == "card"
    assert interaction.blocking is False

    tool_call = db.scalar(select(ToolCall).where(ToolCall.agent_run_id == run.id))
    assert tool_call is not None
    assert tool_call.result.get("status") == "requested"
    assert "__ui_request__" not in tool_call.result

    events = [row for row in list_run_events(db, run.id, after=0, limit=50) if row.type == "ui.request"]
    assert events
    assert events[0].payload["interaction_id"] == interaction.id


def test_request_ui_blocking_pauses_run(client, db, fake_adapter):
    ws, chat, run = _tool_run(client, db, "ui-blocking")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    fake_adapter.queue = [
        Completion(
            content="",
            tool_calls=[{
                "id": "call_ui", "type": "function",
                "function": {"name": "request_ui", "arguments": json.dumps({
                    "component_type": "confirmation",
                    "data": {"title": "Delete?", "message": "Are you sure?"},
                    "blocking": True,
                })},
            }],
        ),
    ]
    outcome = asyncio.run(run_turn(db, run, specs, fake_adapter, Settings()))

    assert outcome.status == "awaiting_ui"
    assert outcome.interaction_id
    db.refresh(run)
    assert run.status == "awaiting_ui"

    interaction = db.get(UIInteraction, outcome.interaction_id)
    assert interaction is not None
    assert interaction.blocking is True
    assert interaction.status == "pending"

    types = [row.type for row in list_run_events(db, run.id, after=0, limit=50)]
    assert "ui.request" in types
    status_events = [
        row for row in list_run_events(db, run.id, after=0, limit=50) if row.type == "run.status"
    ]
    assert any(row.payload.get("status") == "awaiting_ui" for row in status_events)

    tool_call = db.scalar(select(ToolCall).where(ToolCall.agent_run_id == run.id))
    assert tool_call is not None
    assert tool_call.status == "completed"
    assert tool_call.result.get("interaction_id") == interaction.id


def test_ui_response_endpoint_answers_and_emits(client, db):
    ws = _workspace(client)
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    run = AgentRun(
        id="ui-resp-run", workspace_id=ws["id"], actor_id="user-a", chat_id=chat["id"],
        status="running", provider="test", model="test-model",
    )
    db.add(run)
    db.commit()
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=run.id,
        component_type="confirmation", data={"title": "Approve?", "message": "Yes?"},
        prompt="Please approve", blocking=False,
    )
    db.commit()

    response = client.post(
        f"/api/v1/ui-interactions/{interaction.id}/response", headers=USER_A,
        json={"response": {"approved": True, "note": "go"}},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["status"] == "answered"
    assert body["interaction"]["status"] == "answered"
    assert body["interaction"]["response"] == {"approved": True, "note": "go"}
    assert "secrets" not in body["interaction"]

    # Already resolved → 409.
    assert client.post(
        f"/api/v1/ui-interactions/{interaction.id}/response", headers=USER_A,
        json={"response": {"approved": False}},
    ).status_code == 409

    events = [
        row for row in list_run_events(db, run.id, after=0, limit=50) if row.type == "ui.response"
    ]
    assert len(events) == 1
    assert events[0].payload["interaction_id"] == interaction.id
    assert events[0].payload["response"] == {"approved": True, "note": "go"}

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert message.context["status"] == "answered"
    assert message.context["response"] == {"approved": True, "note": "go"}

    # Cross-tenant: another user cannot read, answer, or list.
    assert client.get(f"/api/v1/ui-interactions/{interaction.id}", headers=USER_B).status_code == 404
    assert client.post(
        f"/api/v1/ui-interactions/{interaction.id}/response", headers=USER_B,
        json={"response": {"approved": False}},
    ).status_code == 404
    assert client.get(
        f"/api/v1/workspaces/{ws['id']}/ui-interactions", headers=USER_B
    ).status_code == 403


def test_secret_form_stores_encrypted_and_never_exposes_plaintext(client, db):
    ws = _workspace(client)
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    run = AgentRun(
        id="ui-secret-run", workspace_id=ws["id"], actor_id="user-a", chat_id=chat["id"],
        status="running", provider="test", model="test-model",
    )
    db.add(run)
    db.commit()
    secret_value = "sk-super-secret-value-12345"
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=run.id,
        component_type="form",
        data={"fields": [
            {"name": "username", "label": "Username", "type": "text"},
            {"name": "api_key", "label": "API key", "type": "secret"},
        ]},
        prompt="Enter credentials", blocking=False,
    )
    db.commit()

    response = client.post(
        f"/api/v1/ui-interactions/{interaction.id}/response", headers=USER_A,
        json={"response": {"values": {"username": "ada", "api_key": secret_value}}},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert "secrets" not in body["interaction"]
    assert body["interaction"]["response"]["values"]["api_key"] == "[STORED]"
    assert body["interaction"]["response"]["values"]["username"] == "ada"
    assert secret_value not in json.dumps(body)

    db.refresh(interaction)
    assert interaction.secrets is not None
    assert interaction.secrets["api_key"] != secret_value
    assert decrypt_secret(interaction.secrets["api_key"]) == secret_value
    assert secret_value not in json.dumps(interaction.response)

    events = [
        row for row in list_run_events(db, run.id, after=0, limit=50) if row.type == "ui.response"
    ]
    assert events
    assert secret_value not in json.dumps(events[0].payload)

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert secret_value not in json.dumps(message.context)


def test_secret_form_resume_context_has_no_plaintext(client, db):
    ws, chat, run = _tool_run(client, db, "ui-secret-resume")
    secret_value = "sk-live-abcdefghijklmnopqrstuvwxyz123456"
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=run.id,
        component_type="form",
        data={"fields": [{"name": "api_key", "label": "API key", "type": "secret"}]},
        prompt="Enter key", blocking=True,
    )
    db.commit()
    respond(db, interaction, actor_id="user-a", response={"values": {"api_key": secret_value}})
    db.refresh(interaction)
    assert interaction.response["values"]["api_key"] == "[STORED]"

    out = UIInteractionOut.model_validate(interaction).model_dump(mode="json")
    assert "secrets" not in out
    assert secret_value not in json.dumps(out)

    adapter = _RecordingAdapter()
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    outcome = asyncio.run(resume_ui_response(db, run, interaction, specs, adapter, Settings()))
    assert outcome.status == "completed"

    prompt_blob = json.dumps(adapter.seen[0])
    assert secret_value not in prompt_blob
    assert "[STORED]" in prompt_blob

    tool_msg = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "tool")
    )
    assert tool_msg is not None
    assert secret_value not in tool_msg.content
    assert secret_value not in json.dumps(tool_msg.context)


def test_blocking_resume_continues_run_with_response(client, db, fake_adapter):
    ws, chat, run = _tool_run(client, db, "ui-resume-run")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    fake_adapter.queue = [
        Completion(
            content="",
            tool_calls=[{
                "id": "call_ui2", "type": "function",
                "function": {"name": "request_ui", "arguments": json.dumps({
                    "component_type": "form",
                    "data": {"fields": [{"name": "city", "label": "City", "type": "text"}]},
                    "blocking": True,
                })},
            }],
        ),
    ]
    outcome = asyncio.run(run_turn(db, run, specs, fake_adapter, Settings()))
    assert outcome.status == "awaiting_ui"
    interaction_id = outcome.interaction_id

    fake_adapter.queue = [
        Completion(content="Thanks! City noted.", usage={"prompt_tokens": 2, "completion_tokens": 2}),
    ]
    response = client.post(
        f"/api/v1/ui-interactions/{interaction_id}/response", headers=USER_A,
        json={"response": {"values": {"city": "Paris"}}},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["status"] == "answered"
    assert body["run_status"] == "completed"

    db.refresh(run)
    assert run.status == "completed"

    tool_call = db.scalar(
        select(ToolCall).where(
            ToolCall.agent_run_id == run.id, ToolCall.tool_name == "builtin:request_ui"
        )
    )
    assert tool_call is not None
    assert tool_call.status == "completed"
    assert tool_call.result["response"]["values"]["city"] == "Paris"

    types = [row.type for row in list_run_events(db, run.id, after=0, limit=100)]
    assert "ui.request" in types
    assert "ui.response" in types
    assert "run.finished" in types


def test_validate_data_rejects_bad_shapes():
    with pytest.raises(ApiError) as exc:
        validate_data("card", {"body": "no title"})
    assert exc.value.status == 400 and exc.value.code == "invalid_component"

    with pytest.raises(ApiError):
        validate_data("card", {"title": 5, "body": "x"})
    with pytest.raises(ApiError):
        validate_data("chart", {
            "chartType": "donut", "labels": ["a"], "series": [{"name": "s", "values": [1]}],
        })
    with pytest.raises(ApiError):
        validate_data("form", {"fields": [
            {"name": "choice", "label": "Pick", "type": "select"},
        ]})
    with pytest.raises(ApiError):
        validate_data("form", {"fields": [
            {"name": "bad name!", "label": "X", "type": "text"},
        ]})
    with pytest.raises(ApiError) as exc:
        validate_data("mystery", {})
    assert exc.value.code == "unknown_component"

    assert validate_data("card", {"title": "t", "body": "b"}) is None
    assert validate_data("form", {"fields": [
        {"name": "city", "label": "City", "type": "text"},
    ]}) is None


def test_validate_response_rejects_bad_shapes():
    with pytest.raises(ApiError) as exc:
        validate_response("confirmation", {"note": "missing approved"})
    assert exc.value.status == 400 and exc.value.code == "invalid_response"

    with pytest.raises(ApiError):
        validate_response("error", {"action": "explode"})
    with pytest.raises(ApiError):
        validate_response("form", {"values": {"city": 5}}, {"fields": [
            {"name": "city", "label": "City", "type": "text"},
        ]})
    with pytest.raises(ApiError):
        validate_response("form", {"values": {}}, {"fields": [
            {"name": "city", "label": "City", "type": "text", "required": True},
        ]})
    with pytest.raises(ApiError):
        validate_response("plan", {"anything": True})

    assert validate_response("confirmation", {"approved": True}) is None
    assert validate_response("plan", None) is None
    assert validate_response("card", None) is None


def test_component_registry_has_all_types():
    expected = {
        "form", "card", "confirmation", "plan", "activity", "table", "chart",
        "preview", "file_input", "error", "summary", "workflow",
        "calculator", "checklist",
    }
    assert set(COMPONENT_TYPES) == expected
    for name in expected:
        spec = COMPONENT_TYPES[name]
        assert isinstance(spec, ComponentSpec)
        assert spec.data_schema
        assert spec.description
        assert isinstance(spec.blocking_default, bool)
    assert COMPONENT_TYPES["form"].blocking_default is True
    assert COMPONENT_TYPES["confirmation"].blocking_default is True
    assert COMPONENT_TYPES["file_input"].blocking_default is True
    assert COMPONENT_TYPES["card"].blocking_default is False
    assert is_known("form")
    assert not is_known("nope")
    assert secret_fields("form", {"fields": [
        {"name": "k", "label": "K", "type": "secret"},
        {"name": "n", "label": "N", "type": "text"},
    ]}) == ["k"]
    assert secret_fields("card", {}) == []


def test_ui_interaction_get_and_list(client, db):
    ws = _workspace(client)
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    run = AgentRun(
        id="ui-list-run", workspace_id=ws["id"], actor_id="user-a", chat_id=chat["id"],
        status="running", provider="test", model="test-model",
    )
    db.add(run)
    db.commit()
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=run.id,
        component_type="card", data={"title": "t", "body": "b"}, prompt="p", blocking=False,
    )
    db.commit()

    fetched = client.get(f"/api/v1/ui-interactions/{interaction.id}", headers=USER_A)
    assert fetched.status_code == 200
    assert fetched.json()["id"] == interaction.id
    assert "secrets" not in fetched.json()

    listed = client.get(f"/api/v1/workspaces/{ws['id']}/ui-interactions", headers=USER_A)
    assert listed.status_code == 200
    assert any(row["id"] == interaction.id for row in listed.json())

    pending = client.get(
        f"/api/v1/workspaces/{ws['id']}/ui-interactions?status=pending", headers=USER_A
    )
    assert all(row["status"] == "pending" for row in pending.json())

    by_chat = client.get(
        f"/api/v1/workspaces/{ws['id']}/ui-interactions?chat_id={chat['id']}", headers=USER_A
    )
    assert [row["id"] for row in by_chat.json()] == [interaction.id]


def test_dismiss_marks_interaction_skipped(client, db):
    ws = _workspace(client)
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=None,
        component_type="card", data={"title": "t", "body": "b"}, prompt="p", blocking=False,
    )
    db.commit()

    dismissed = dismiss(db, interaction, actor_id="user-a")
    assert dismissed.status == "dismissed"
    assert dismissed.answered_at is not None

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert message.context["status"] == "dismissed"

    # Already resolved → cannot answer or dismiss again.
    with pytest.raises(ApiError) as exc:
        respond(db, interaction, actor_id="user-a", response={"action": "ok"})
    assert exc.value.status == 409
    with pytest.raises(ApiError):
        dismiss(db, interaction, actor_id="user-a")


def test_update_ui_tool_updates_data_and_emits(client, db):
    ws, chat, run = _tool_run(client, db, "ui-update-run")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    request_spec = next(s for s in specs if s.ref == "builtin:request_ui")
    update_spec = next(s for s in specs if s.ref == "builtin:update_ui")

    created = asyncio.run(execute_tool(request_spec, {
        "component_type": "plan",
        "data": {"title": "Plan", "steps": [{"id": "s1", "label": "Step 1", "status": "pending"}]},
        "blocking": False,
    }, Settings()))
    assert created.get("isError") is not True, created
    interaction_id = created["interaction_id"]

    updated = asyncio.run(execute_tool(update_spec, {
        "interaction_id": interaction_id,
        "data": {"title": "Plan", "steps": [
            {"id": "s1", "label": "Step 1", "status": "done"},
            {"id": "s2", "label": "Step 2", "status": "active"},
        ]},
    }, Settings()))
    assert updated.get("isError") is not True, updated
    assert updated["status"] == "updated"

    db.expire_all()
    interaction = db.get(UIInteraction, interaction_id)
    assert [s["status"] for s in interaction.data["steps"]] == ["done", "active"]

    events = [row for row in list_run_events(db, run.id, after=0, limit=50) if row.type == "ui.update"]
    assert events
    assert events[0].payload["interaction_id"] == interaction_id
    assert [s["status"] for s in events[0].payload["data"]["steps"]] == ["done", "active"]

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert [s["status"] for s in message.context["data"]["steps"]] == ["done", "active"]

    # Invalid data shape is rejected without mutating the interaction.
    bad = asyncio.run(execute_tool(update_spec, {
        "interaction_id": interaction_id, "data": {"title": "Plan"},
    }, Settings()))
    assert bad.get("isError") is True


def test_update_ui_tool_rejects_other_workspace(client, db):
    ws, chat, run = _tool_run(client, db, "ui-update-scope")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    update_spec = next(s for s in specs if s.ref == "builtin:update_ui")
    # An interaction id that does not exist in this workspace → graceful error.
    result = asyncio.run(execute_tool(update_spec, {
        "interaction_id": "missing", "data": {"title": "t", "body": "b"},
    }, Settings()))
    assert result.get("isError") is True


def test_dismiss_endpoint_marks_skipped(client, db):
    ws = _workspace(client)
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    interaction = create_interaction(
        db, workspace_id=ws["id"], owner_id="user-a", chat_id=chat["id"], agent_run_id=None,
        component_type="card", data={"title": "t", "body": "b"}, prompt="p", blocking=False,
    )
    db.commit()

    dismissed = client.post(f"/api/v1/ui-interactions/{interaction.id}/dismiss", headers=USER_A)
    assert dismissed.status_code == 200, dismissed.text
    assert dismissed.json()["status"] == "dismissed"
    assert "secrets" not in dismissed.json()["interaction"]

    message = db.scalar(
        select(Message).where(Message.chat_id == chat["id"], Message.role == "ui")
    )
    assert message.context["status"] == "dismissed"

    # Cross-tenant → 404; already dismissed → 409.
    assert client.post(
        f"/api/v1/ui-interactions/{interaction.id}/dismiss", headers=USER_B
    ).status_code == 404
    assert client.post(
        f"/api/v1/ui-interactions/{interaction.id}/dismiss", headers=USER_A
    ).status_code == 409


def test_chat_dynamic_ui_end_to_end_form_then_artifact(client, db, fake_adapter):
    """Full experience: ask for input (blocking form) → answer → resume → save an artifact → finish."""
    ws, chat, run = _tool_run(client, db, "ui-e2e-run")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    fake_adapter.queue = [
        # Phase 1 — the agent requests structured input and pauses.
        Completion(content="", tool_calls=[{
            "id": "c1", "type": "function",
            "function": {"name": "request_ui", "arguments": json.dumps({
                "component_type": "form",
                "data": {"fields": [{"name": "topic", "label": "Topic", "type": "text"}]},
                "prompt": "What should the report cover?",
                "blocking": True,
            })},
        }]),
        # Phase 2 (after the answer) — the agent saves a report, then finishes.
        Completion(content="", tool_calls=[{
            "id": "c2", "type": "function",
            "function": {"name": "create_artifact", "arguments": json.dumps({
                "title": "Topic report", "content": "# Report\n\nSaved after the form.",
                "kind": "report", "format": "markdown",
            })},
        }]),
        Completion(content="Report saved.", usage={"prompt_tokens": 1, "completion_tokens": 1}),
    ]

    outcome = asyncio.run(run_turn(db, run, specs, fake_adapter, Settings()))
    assert outcome.status == "awaiting_ui", outcome
    interaction_id = outcome.interaction_id

    resp = client.post(
        f"/api/v1/ui-interactions/{interaction_id}/response", headers=USER_A,
        json={"response": {"values": {"topic": "Q4 launch"}}},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["status"] == "answered"
    assert body["run_status"] == "completed", body

    db.refresh(run)
    assert run.status == "completed"

    interaction = db.get(UIInteraction, interaction_id)
    assert interaction.status == "answered"
    assert interaction.response["values"]["topic"] == "Q4 launch"

    artifact = db.scalar(select(Artifact).where(Artifact.agent_run_id == run.id))
    assert artifact is not None
    assert artifact.title == "Topic report"
    assert artifact.chat_id == chat["id"]

    types = [row.type for row in list_run_events(db, run.id, after=0, limit=100)]
    assert "ui.request" in types
    assert "ui.response" in types
    assert "artifact.created" in types
    assert "run.finished" in types


def test_chat_http_session_with_dynamic_ui(client, fake_adapter):
    """Full HTTP chat session (the path the Flutter app uses): message → form → answer → artifact."""
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "HTTP UI"}
    ).json()
    fake_adapter.queue = [
        Completion(content="", tool_calls=[{
            "id": "c1", "type": "function",
            "function": {"name": "request_ui", "arguments": json.dumps({
                "component_type": "form",
                "data": {"fields": [{"name": "city", "label": "City", "type": "text"}]},
                "prompt": "Where to?", "blocking": True,
            })},
        }]),
        Completion(content="", tool_calls=[{
            "id": "c2", "type": "function",
            "function": {"name": "create_artifact", "arguments": json.dumps({
                "title": "City brief", "content": "# Brief", "kind": "document",
            })},
        }]),
        Completion(content="Done.", usage={"prompt_tokens": 1, "completion_tokens": 1}),
    ]

    # 1. User sends a message; the agent asks for a form and the run pauses.
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_A, json={"content": "plan a trip"}
    ).json()
    run_id = run["id"]
    state = client.get(f"/api/v1/agent-runs/{run_id}", headers=USER_A).json()
    assert state["status"] == "awaiting_ui", state

    # 2. The pending form is listed for the run (and never exposes secrets).
    pending = client.get(
        f"/api/v1/workspaces/{ws['id']}/ui-interactions?run_id={run_id}&status=pending",
        headers=USER_A,
    ).json()
    assert len(pending) == 1
    interaction_id = pending[0]["id"]
    assert pending[0]["component_type"] == "form"
    assert "secrets" not in pending[0]

    # 3. Answering the form resumes the run; the agent saves an artifact and finishes.
    resp = client.post(
        f"/api/v1/ui-interactions/{interaction_id}/response", headers=USER_A,
        json={"response": {"values": {"city": "Paris"}}},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["run_status"] == "completed"

    state = client.get(f"/api/v1/agent-runs/{run_id}", headers=USER_A).json()
    assert state["status"] == "completed"

    # 4. The durable SSE stream carries the whole interaction.
    events = client.get(f"/api/v1/agent-runs/{run_id}/events", headers=USER_A).text
    assert "ui.request" in events
    assert "ui.response" in events
    assert "artifact.created" in events
    assert "run.finished" in events

    # 5. Persisted messages: user, the answered role="ui" component, and the assistant reply.
    messages = client.get(f"/api/v1/chats/{chat['id']}/messages", headers=USER_A).json()
    roles = [m["role"] for m in messages]
    assert {"user", "ui", "assistant"} <= set(roles)
    ui_msg = next(m for m in messages if m["role"] == "ui")
    assert ui_msg["context"]["status"] == "answered"
    assert ui_msg["context"]["response"]["values"]["city"] == "Paris"
    artifact = client.get(
        f"/api/v1/workspaces/{ws['id']}/artifacts", headers=USER_A
    ).json()
    assert any(row["title"] == "City brief" for row in artifact)
