"""Coverage for profile, tool policy, SSE status and secret-minimising endpoints."""
from __future__ import annotations

from app.models import ConnectorAccount

from .conftest import USER_A, USER_B


def test_error_envelope_uses_request_correlation_id(client):
    response = client.get(
        "/api/v1/workspaces/missing-workspace/chats",
        headers={**USER_A, "X-Correlation-ID": "cid-123"},
    )
    assert response.status_code == 404
    assert response.headers["X-Correlation-ID"] == "cid-123"
    assert response.json()["error"]["correlation_id"] == "cid-123"
    assert response.json()["error"]["code"] == "not_found"


def test_http_exception_uses_uniform_envelope(client):
    response = client.get("/does-not-exist", headers={"X-Correlation-ID": "cid-456"})
    assert response.status_code == 404
    body = response.json()["error"]
    assert body["code"] == "not_found"
    assert body["correlation_id"] == "cid-456"
    assert response.headers["X-Correlation-ID"] == "cid-456"


def test_profile_get_and_patch(client):
    profile = client.get("/api/v1/me", headers=USER_A)
    assert profile.status_code == 200
    assert profile.json()["id"] == "user-a"

    updated = client.patch(
        "/api/v1/me",
        headers=USER_A,
        json={"display_name": "Ada", "preferences": {"appearance": "light"}},
    )
    assert updated.status_code == 200
    assert updated.json()["display_name"] == "Ada"
    assert updated.json()["preferences"]["appearance"] == "light"


def test_agent_tool_permissions_can_be_restricted(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    agent = client.post(
        f"/api/v1/workspaces/{ws['id']}/agents",
        headers=USER_A,
        json={"name": "Policy test"},
    ).json()
    tools = client.get(f"/api/v1/agents/{agent['id']}/tool-permissions", headers=USER_A)
    assert tools.status_code == 200
    assert any(tool["tool_ref"] == "builtin:current_time" for tool in tools.json())

    changed = client.put(
        f"/api/v1/agents/{agent['id']}/tool-permissions/builtin:current_time",
        headers=USER_A,
        json={"allowed": False, "approval_mode": "default"},
    )
    assert changed.status_code == 200, changed.text
    assert changed.json()["allowed"] is False

    assert client.put(
        f"/api/v1/agents/{agent['id']}/tool-permissions/builtin:current_time",
        headers=USER_B,
        json={"allowed": True},
    ).status_code == 404


def test_run_events_sse_reports_completed_status(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "SSE"}
    ).json()
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_A, json={"content": "hello"}
    ).json()
    response = client.get(f"/api/v1/agent-runs/{run['id']}/events", headers=USER_A)
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/event-stream")
    assert '"status": "completed"' in response.text
    assert "api_key" not in response.text.lower()


def test_run_events_replay_from_cursor(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={"title": "SSE replay"}
    ).json()
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_A, json={"content": "hello again"}
    ).json()
    response = client.get(f"/api/v1/agent-runs/{run['id']}/events?after=2", headers=USER_A)
    assert response.status_code == 200
    assert "event: run.finished" in response.text
    assert '"seq": 1' not in response.text


def test_github_mcp_info_has_no_credential(client):
    response = client.get("/api/v1/github-mcp", headers=USER_A)
    assert response.status_code == 200
    body = response.json()
    assert body["auth_required"] is False
    assert body["configured"] is True
    assert "endpoint" not in body
    assert not any("key" in key.lower() or "token" in key.lower() for key in body)


def test_drive_authorize_never_returns_api_key(client, db):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    db.add(ConnectorAccount(
        id="drive-account",
        workspace_id=ws["id"],
        owner_id="user-a",
        provider="google_drive",
        provider_subject="subject-1",
        display_name="Drive",
        encrypted_token_ref="ciphertext",
        scopes=["https://www.googleapis.com/auth/drive.file"],
        status="connected",
    ))
    db.commit()
    response = client.post(
        "/api/v1/knowledge-sources/google-drive/authorize",
        headers=USER_A,
        params={"workspace_id": ws["id"]},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["connected"] is True
    assert isinstance(body["picker_configured"], bool)
    assert "picker_api_key" not in body
    assert body["scope"] == "https://www.googleapis.com/auth/drive.file"
