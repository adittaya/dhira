"""Tests for chat metadata actions, workspace rename and custom connectors."""
from __future__ import annotations

from .conftest import USER_A, USER_B


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _chat(client, title="Project"):
    ws = _workspace(client)
    return client.post(
        f"/api/v1/workspaces/{ws['id']}/chats",
        headers=USER_A,
        json={"title": title},
    ).json()


def test_chat_metadata_patch_duplicate_and_delete(client):
    chat = _chat(client)
    assert chat["pinned"] is False
    assert chat["unread"] is False
    assert chat["icon"] == ""

    updated = client.patch(
        f"/api/v1/chats/{chat['id']}",
        headers=USER_A,
        json={"title": "Renamed", "pinned": True, "unread": True, "icon": "rocket"},
    )
    assert updated.status_code == 200, updated.text
    row = updated.json()
    assert row["title"] == "Renamed"
    assert row["pinned"] is True
    assert row["unread"] is True
    assert row["icon"] == "rocket"

    duplicate = client.post(f"/api/v1/chats/{chat['id']}/duplicate", headers=USER_A)
    assert duplicate.status_code == 201, duplicate.text
    assert duplicate.json()["title"] == "Copy of Renamed"
    assert duplicate.json()["id"] != chat["id"]

    assert client.delete(f"/api/v1/chats/{chat['id']}", headers=USER_A).status_code == 204
    assert client.get(f"/api/v1/chats/{chat['id']}", headers=USER_A).status_code == 404


def test_chat_actions_are_tenant_scoped(client):
    chat = _chat(client, "Private")
    assert client.patch(
        f"/api/v1/chats/{chat['id']}", headers=USER_B, json={"title": "hijack"}
    ).status_code == 404
    assert client.post(f"/api/v1/chats/{chat['id']}/duplicate", headers=USER_B).status_code == 404
    assert client.delete(f"/api/v1/chats/{chat['id']}", headers=USER_B).status_code == 404


def test_workspace_rename_requires_owner_and_persists(client):
    ws = _workspace(client)
    renamed = client.patch(
        f"/api/v1/workspaces/{ws['id']}", headers=USER_A, json={"name": "Studio"}
    )
    assert renamed.status_code == 200, renamed.text
    assert renamed.json()["name"] == "Studio"
    assert client.get("/api/v1/workspaces", headers=USER_A).json()[0]["name"] == "Studio"
    assert client.patch(
        f"/api/v1/workspaces/{ws['id']}", headers=USER_B, json={"name": "hijack"}
    ).status_code == 403


def test_custom_connector_crud_has_no_credentials_and_is_tenant_scoped(client):
    ws = _workspace(client)
    payload = {
        "name": "Acme",
        "short_description": "Boards",
        "description": "Project management boards",
        "category": "Productivity",
        "base_url": "https://api.example.com",
        "auth_method": "Bearer token",
        "credential_label": "API Key",
        "test_method": "GET",
        "test_path": "/v1/me",
        "knowledge": [{"name": "usage", "description": "Use for boards", "content": "GET /boards"}],
        "enabled": True,
    }
    created = client.post(
        f"/api/v1/workspaces/{ws['id']}/custom-connectors", headers=USER_A, json=payload
    )
    assert created.status_code == 201, created.text
    connector = created.json()
    assert connector["name"] == "Acme"
    assert connector["base_url"] == "https://api.example.com"
    assert connector["knowledge"][0]["name"] == "usage"
    assert not {"api_key", "token", "secret", "password"} & set(connector)

    listed = client.get(
        f"/api/v1/workspaces/{ws['id']}/custom-connectors", headers=USER_A
    )
    assert [row["id"] for row in listed.json()] == [connector["id"]]

    assert client.get(
        f"/api/v1/workspaces/{ws['id']}/custom-connectors", headers=USER_B
    ).status_code == 403
    assert client.get(f"/api/v1/custom-connectors/{connector['id']}", headers=USER_B).status_code == 404

    edited = client.patch(
        f"/api/v1/custom-connectors/{connector['id']}",
        headers=USER_A,
        json={"short_description": "Boards and tasks", "enabled": False},
    )
    assert edited.status_code == 200, edited.text
    assert edited.json()["short_description"] == "Boards and tasks"
    assert edited.json()["enabled"] is False

    assert client.delete(
        f"/api/v1/custom-connectors/{connector['id']}", headers=USER_A
    ).status_code == 204
    assert client.get(f"/api/v1/custom-connectors/{connector['id']}", headers=USER_A).status_code == 404


def test_execute_run_timeout_marks_run_failed(client, db):
    import asyncio

    from sqlalchemy.orm import sessionmaker

    from app.config import Settings
    from app.models import AgentRun
    from app.routers import chat as chat_router

    ws = _workspace(client)
    run = AgentRun(
        id="run-timeout", workspace_id=ws["id"], actor_id="user-a",
        status="queued", provider="antigravity", model="default",
    )
    db.add(run)
    db.commit()

    class SlowHarness:
        async def run(self, *args, **kwargs):
            await asyncio.sleep(5)

    factory = sessionmaker(bind=db.get_bind(), autoflush=False, expire_on_commit=False)
    asyncio.run(chat_router._execute_run(
        run.id, object(), SlowHarness(), Settings(antigravity_run_timeout_s=1), factory
    ))
    db.expire_all()
    failed = db.get(AgentRun, run.id)
    assert failed.status == "failed"
    assert "timed out" in failed.error


def test_stale_running_run_is_failed_on_status_poll(client, db):
    from datetime import timedelta

    from app.models import AgentRun, utcnow

    ws = _workspace(client)
    run = AgentRun(
        id="run-stale", workspace_id=ws["id"], actor_id="user-a",
        status="running", provider="antigravity", model="default",
        created_at=utcnow() - timedelta(seconds=2000),
    )
    db.add(run)
    db.commit()

    res = client.get("/api/v1/agent-runs/run-stale", headers=USER_A)
    assert res.status_code == 200, res.text
    assert res.json()["status"] == "failed"
    assert "timed out" in res.json()["error"]


def test_list_chats_orders_pinned_and_recent_activity_first(client):
    ws = _workspace(client)
    older = _chat(client, "Older chat")
    newer = _chat(client, "Newer chat")
    pinned = _chat(client, "Pinned chat")
    client.patch(f"/api/v1/chats/{pinned['id']}", headers=USER_A, json={"pinned": True})
    client.post(f"/api/v1/chats/{older['id']}/messages", headers=USER_A, json={"content": "bump"})

    listed = client.get(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A)
    assert listed.status_code == 200, listed.text
    ids = [row["id"] for row in listed.json()]
    assert ids[:3] == [pinned["id"], older["id"], newer["id"]]
