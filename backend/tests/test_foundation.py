"""Foundation tests: health, tenancy, agents, chat."""
from __future__ import annotations

from app.models import WorkspaceMember

from .conftest import USER_A, USER_B, wait_for_run


def test_health_and_ready(client):
    assert client.get("/health").json()["status"] == "ok"
    assert client.get("/ready").json()["status"] == "ready"


def test_dev_tenant_bootstrapping(client):
    response = client.get("/api/v1/workspaces", headers=USER_A)
    assert response.status_code == 200
    assert len(response.json()) == 1
    assert response.json()[0]["slug"] == "default"


def test_create_agent_with_version_and_read_detail(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    created = client.post(
        f"/api/v1/workspaces/{ws['id']}/agents",
        headers=USER_A,
        json={
            "name": "Support Bot",
            "description": "Handles support",
            "instructions": "Be concise and never promise refunds.",
        },
    )
    assert created.status_code == 201, created.text
    agent = created.json()
    assert agent["version"]["version"] == 1
    detail = client.get(f"/api/v1/agents/{agent['id']}", headers=USER_A)
    assert detail.status_code == 200
    assert detail.json()["version"]["instructions"].startswith("Be concise")

    second = client.post(
        f"/api/v1/agents/{agent['id']}/versions",
        headers=USER_A,
        json={"instructions": "v2 instructions", "config": {}},
    )
    assert second.status_code == 201
    assert second.json()["version"] == 2


def test_templates_and_publishing_status(client):
    templates = client.get("/api/v1/agent-templates", headers=USER_A).json()
    assert {t["key"] for t in templates} >= {"customer_support", "daily_briefing"}
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    agent = client.post(
        f"/api/v1/workspaces/{ws['id']}/agents",
        headers=USER_A,
        json={"name": "Briefing", "template": "daily_briefing"},
    ).json()
    published = client.post(f"/api/v1/agents/{agent['id']}/publish", headers=USER_A)
    assert published.json()["published"] is True
    assert "destination" not in published.json()


def test_chat_round_trip_persists_both_messages(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "Hello"}
    ).json()
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={"content": "Hi there", "context": {"skills": []}},
    )
    assert run.status_code == 200, run.text
    assert wait_for_run(client, run.json()["id"])["status"] == "completed"
    messages = client.get(f"/api/v1/chats/{chat['id']}/messages", headers=USER_A).json()
    assert [m["role"] for m in messages] == ["user", "assistant"]
    assert messages[1]["content"] == "Hello from the fake model."


def test_cross_tenant_idor_is_blocked(client):
    ws_a = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws_a['id']}/chats", headers=USER_A, json={"title": "Private"}
    ).json()
    agent = client.post(
        f"/api/v1/workspaces/{ws_a['id']}/agents", headers=USER_A, json={"name": "Private agent"}
    ).json()

    assert client.get(f"/api/v1/chats/{chat['id']}", headers=USER_B).status_code == 404
    assert client.get(f"/api/v1/agents/{agent['id']}", headers=USER_B).status_code == 404
    assert client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_B, json={"content": "intruder"}
    ).status_code == 404
    assert client.post(
        f"/api/v1/workspaces/{ws_a['id']}/agents", headers=USER_B, json={"name": "intruder"}
    ).status_code == 403


def test_workspace_member_role_still_grants_access(client, db):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    db.add(WorkspaceMember(workspace_id=ws["id"], user_id="user-c", role="member"))
    db.commit()
    response = client.get(f"/api/v1/workspaces/{ws['id']}/chats", headers={"X-Dev-User-Id": "user-c"})
    assert response.status_code == 200
