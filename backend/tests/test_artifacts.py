import asyncio
import json

from sqlalchemy import select

from app.adapters.llm import Completion
from app.config import Settings
from app.models import AgentRun, Artifact
from app.services.run_events import list_run_events
from app.services.runtime import run_turn
from app.services.tools import build_registry, execute_tool

from .conftest import USER_A, USER_B


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _create_artifact(client, workspace_id, **overrides):
    payload = {
        "title": "Launch brief",
        "kind": "document",
        "format": "markdown",
        "content": "# Launch brief\n\nFirst draft.",
        "status": "draft",
    }
    payload.update(overrides)
    response = client.post(
        f"/api/v1/workspaces/{workspace_id}/artifacts", headers=USER_A, json=payload
    )
    assert response.status_code == 201, response.text
    return response.json()


def test_artifact_crud_versions_and_tenant_scope(client):
    ws = _workspace(client)
    artifact = _create_artifact(client, ws["id"])
    assert artifact["current_version"] == 1
    assert artifact["content"].startswith("# Launch brief")

    listed = client.get(f"/api/v1/workspaces/{ws['id']}/artifacts", headers=USER_A)
    assert [row["id"] for row in listed.json()] == [artifact["id"]]
    fetched = client.get(f"/api/v1/artifacts/{artifact['id']}", headers=USER_A).json()
    assert {key: fetched[key] for key in ("id", "title", "content", "current_version")} == {
        key: artifact[key] for key in ("id", "title", "content", "current_version")
    }

    updated = client.patch(
        f"/api/v1/artifacts/{artifact['id']}",
        headers=USER_A,
        json={"content": "# Launch brief\n\nApproved draft.", "title": "Launch brief v2"},
    )
    assert updated.status_code == 200, updated.text
    assert updated.json()["current_version"] == 2

    versions = client.get(f"/api/v1/artifacts/{artifact['id']}/versions", headers=USER_A)
    assert [row["version"] for row in versions.json()] == [2, 1]
    restored = client.post(
        f"/api/v1/artifacts/{artifact['id']}/versions/1/restore", headers=USER_A
    )
    assert restored.status_code == 201, restored.text
    assert restored.json()["content"] == artifact["content"]
    assert client.get(f"/api/v1/artifacts/{artifact['id']}", headers=USER_A).json()["current_version"] == 3

    assert client.get(f"/api/v1/artifacts/{artifact['id']}", headers=USER_B).status_code == 404
    assert client.patch(f"/api/v1/artifacts/{artifact['id']}", headers=USER_B, json={"title": "x"}).status_code == 404
    assert client.get(f"/api/v1/workspaces/{ws['id']}/artifacts", headers=USER_B).status_code == 403
    assert client.post(
        f"/api/v1/workspaces/{ws['id']}/artifacts", headers=USER_B, json={"title": "Intruder"}
    ).status_code == 403


def test_artifact_comments_and_durable_events(client, db):
    ws = _workspace(client)
    run = AgentRun(
        id="artifact-run",
        workspace_id=ws["id"],
        actor_id="user-a",
        status="running",
        provider="test",
        model="test-model",
    )
    db.add(run)
    db.commit()

    artifact = _create_artifact(client, ws["id"], agent_run_id=run.id)
    version = client.post(
        f"/api/v1/artifacts/{artifact['id']}/versions",
        headers=USER_A,
        json={"content": "# Launch brief\n\nFinal.", "note": "final copy"},
    )
    assert version.status_code == 201, version.text

    comment = client.post(
        f"/api/v1/artifacts/{artifact['id']}/comments",
        headers=USER_A,
        json={"body": "Please confirm the date.", "quote": "Final.", "version": 2},
    )
    assert comment.status_code == 201, comment.text
    comment_id = comment.json()["id"]

    resolved = client.patch(
        f"/api/v1/artifact-comments/{comment_id}", headers=USER_A, json={"status": "resolved"}
    )
    assert resolved.status_code == 200, resolved.text
    assert resolved.json()["status"] == "resolved"
    assert resolved.json()["resolved_by"] is not None

    comments = client.get(f"/api/v1/artifacts/{artifact['id']}/comments", headers=USER_A)
    assert [row["id"] for row in comments.json()] == [comment_id]
    assert client.patch(
        f"/api/v1/artifact-comments/{comment_id}", headers=USER_B, json={"body": "tamper"}
    ).status_code == 404

    events = list_run_events(db, run.id, after=0, limit=20)
    assert [row.type for row in events] == [
        "artifact.created",
        "artifact.version",
        "artifact.comment",
        "artifact.resolved",
    ]


def test_artifact_export_and_archive(client):
    ws = _workspace(client)
    artifact = _create_artifact(client, ws["id"])

    export = client.get(f"/api/v1/artifacts/{artifact['id']}/export", headers=USER_A)
    assert export.status_code == 200
    assert "Launch brief" in export.text
    assert "attachment" in export.headers["content-disposition"]

    assert client.delete(f"/api/v1/artifacts/{artifact['id']}", headers=USER_A).status_code == 204
    listed = client.get(f"/api/v1/workspaces/{ws['id']}/artifacts", headers=USER_A)
    assert listed.json()[0]["status"] == "archived"


def _tool_run(client, db, run_id):
    ws = _workspace(client)
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "Tool chat"}
    ).json()
    run = AgentRun(
        id=run_id, workspace_id=ws["id"], actor_id="user-a", chat_id=chat["id"],
        status="queued", provider="test", model="test-model",
    )
    db.add(run)
    db.commit()
    return ws, chat, run


def test_create_artifact_tool_creates_linked_artifact_and_event(client, db):
    ws, chat, run = _tool_run(client, db, "tool-direct-run")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    spec = next(s for s in specs if s.ref == "builtin:create_artifact")
    assert not spec.requires_approval

    result = asyncio.run(execute_tool(spec, {
        "title": "Weekly report",
        "content": "# Weekly report\n\nAll green.",
        "kind": "report",
        "format": "markdown",
    }, Settings()))

    assert result.get("isError") is not True, result
    assert result["title"] == "Weekly report"
    assert result["kind"] == "report"
    assert result["version"] == 1

    artifact = db.get(Artifact, result["artifact_id"])
    assert artifact.workspace_id == ws["id"]
    assert artifact.chat_id == chat["id"]
    assert artifact.agent_run_id == run.id
    assert artifact.current_version == 1

    events = list_run_events(db, run.id, after=0, limit=20)
    assert [row.type for row in events] == ["artifact.created"]
    assert events[0].payload["artifact_id"] == artifact.id


def test_create_artifact_tool_runs_inside_turn(client, db, fake_adapter):
    ws, chat, run = _tool_run(client, db, "tool-turn-run")
    specs = build_registry(db, Settings(), ws["id"], "user-a", chat_id=chat["id"], run_id=run.id)
    fake_adapter.queue = [
        Completion(
            content="",
            tool_calls=[{
                "id": "call_1", "type": "function",
                "function": {"name": "create_artifact", "arguments": json.dumps({
                    "title": "Weekly report",
                    "content": "# Weekly report\n\nAll green.",
                    "kind": "report",
                })},
            }],
        ),
        Completion(content="Saved the report.", usage={"prompt_tokens": 1, "completion_tokens": 1}),
    ]
    outcome = asyncio.run(run_turn(db, run, specs, fake_adapter, Settings()))
    assert outcome.status == "completed", outcome

    artifact = db.scalar(select(Artifact).where(Artifact.agent_run_id == run.id))
    assert artifact is not None
    assert artifact.title == "Weekly report"
    assert artifact.kind == "report"
    assert artifact.chat_id == chat["id"]

    types = [row.type for row in list_run_events(db, run.id, after=0, limit=50)]
    assert "tool.started" in types
    assert "artifact.created" in types
    assert "tool.finished" in types
