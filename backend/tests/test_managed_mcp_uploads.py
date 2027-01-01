"""Admin-managed MCP sessions, tool discovery and short-window upload retention."""
from __future__ import annotations

from datetime import UTC, datetime, timedelta

from app.adapters.mcp import McpToolSpec
from app.config import Settings, get_settings
from app.models import UploadedFile
from app.services.retention import prune_expired_uploads
from app.services.tools import build_registry

from .conftest import USER_A


class FakeMcpClient:
    def __init__(self, settings, endpoint, auth_token=""):
        self.endpoint = endpoint

    def initialize(self) -> dict:
        return {}

    def list_tools(self) -> list[McpToolSpec]:
        return [
            McpToolSpec("read_file", "Read a Drive file", {"type": "object", "properties": {}}),
            McpToolSpec("run_code", "Run code in Colab", {"type": "object", "properties": {}}),
        ]

    def call_tool(self, name, arguments) -> dict:
        return {"content": [], "isError": False}

    def close(self) -> None:
        pass


class FakeStorage:
    def __init__(self):
        self.deleted: list[str] = []

    def put(self, bucket, key, data, content_type="application/octet-stream") -> str:
        return f"{bucket}/{key}"

    def delete(self, storage_key: str) -> None:
        self.deleted.append(storage_key)

    def signed_url(self, storage_key: str, expires_in: int = 300) -> str:
        return f"https://storage.test/{storage_key}?expires={expires_in}"


def _admin(client):
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"}),
        upload_retention_days=7,
    )


def _configure(client, provider: str, account_email: str, session_key: str | None = None):
    body = {
        "endpoint": f"https://mcp.example.test/{provider}",
        "account_email": account_email,
    }
    params = {"session_key": session_key} if session_key else None
    return client.put(
        f"/api/v1/admin/managed-mcp/{provider}",
        headers=USER_A,
        params=params,
        json=body,
    )


def _discover(client, provider: str, session_key: str):
    return client.post(
        f"/api/v1/admin/managed-mcp/{provider}/discover-tools",
        headers=USER_A,
        params={"session_key": session_key},
        json={},
    )


def test_admin_access_route_uses_google_allowlist(client) -> None:
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset(),
        upload_retention_days=7,
    )
    try:
        response = client.get("/api/v1/admin/access", headers=USER_A)
        assert response.status_code == 503
        assert response.json()["error"]["code"] == "admin_not_configured"

        _admin(client)
        response = client.get("/api/v1/admin/access", headers=USER_A)
        assert response.status_code == 200
        assert response.json()["email"] == "dev@example.local"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_managed_mcp_multiple_sessions_and_tool_discovery(client, db, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    monkeypatch.setattr("app.routers.admin.McpClient", FakeMcpClient)
    try:
        options = client.get("/api/v1/admin/managed-mcp", headers=USER_A).json()
        assert [row["provider"] for row in options] == ["github", "google_drive", "google_colab"]
        assert all("endpoint" not in row for row in options)
        assert all("auth_token" not in row for row in options)

        drive = _configure(client, "google_drive", "Owner@Example.com")
        assert drive.status_code == 200
        assert "endpoint" not in drive.json()
        assert drive.json()["session_key"] == "owner@example.com"
        assert drive.json()["account_email"] == "owner@example.com"

        account = client.get("/api/v1/admin/managed-mcp/account", headers=USER_A).json()
        assert account["email"] == "owner@example.com"

        sessions = client.get("/api/v1/admin/managed-mcp/accounts", headers=USER_A).json()
        assert len(sessions) == 1
        assert sessions[0]["colab"]["configured"] is False
        assert sessions[0]["drive"]["configured"] is True

        mismatch = _configure(
            client, "google_colab", "other@example.com", session_key="owner@example.com"
        )
        assert mismatch.status_code == 409
        assert mismatch.json()["error"]["code"] == "account_mismatch"

        colab = _configure(client, "google_colab", "owner@example.com")
        assert colab.status_code == 200

        other_colab = _configure(client, "google_colab", "other@example.com")
        assert other_colab.status_code == 200
        other_drive = _configure(client, "google_drive", "other@example.com")
        assert other_drive.status_code == 200

        sessions = client.get("/api/v1/admin/managed-mcp/accounts", headers=USER_A).json()
        assert [session["session_key"] for session in sessions] == [
            "other@example.com", "owner@example.com"
        ]
        assert all(
            session["colab"]["configured"] and session["drive"]["configured"]
            for session in sessions
        )

        ambiguous = client.get(
            "/api/v1/admin/managed-mcp/google_colab/tools", headers=USER_A
        )
        assert ambiguous.status_code == 409
        assert ambiguous.json()["error"]["code"] == "ambiguous_session"

        owner_tools = _discover(client, "google_drive", "owner@example.com")
        assert owner_tools.status_code == 200
        assert len(owner_tools.json()) == 2
        assert all(tool["enabled"] for tool in owner_tools.json())
        assert all(tool["session_key"] == "owner@example.com" for tool in owner_tools.json())

        other_tools = _discover(client, "google_drive", "other@example.com")
        assert other_tools.status_code == 200
        assert len(other_tools.json()) == 2

        options = client.get("/api/v1/admin/managed-mcp", headers=USER_A).json()
        drive_servers = {
            row["session_key"]: row["server_id"]
            for row in options if row["provider"] == "google_drive"
        }
        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        specs = build_registry(db, Settings(), ws["id"], "user-a")
        drive_specs = [spec for spec in specs if spec.ref.startswith("managed:google_drive:")]
        assert len(drive_specs) == 4
        assert {spec.ref for spec in drive_specs} == {
            f"managed:google_drive:{drive_servers['owner@example.com']}:read_file",
            f"managed:google_drive:{drive_servers['owner@example.com']}:run_code",
            f"managed:google_drive:{drive_servers['other@example.com']}:read_file",
            f"managed:google_drive:{drive_servers['other@example.com']}:run_code",
        }
        assert len({spec.name for spec in drive_specs}) == 4

        agent = client.post(
            f"/api/v1/workspaces/{ws['id']}/agents",
            headers=USER_A,
            json={"name": "Managed tool policy"},
        ).json()
        permission_rows = client.get(
            f"/api/v1/agents/{agent['id']}/tool-permissions", headers=USER_A
        )
        assert permission_rows.status_code == 200
        managed_perms = [
            row for row in permission_rows.json() if row["source"] == "managed"
        ]
        assert any(
            row["tool_ref"] == f"managed:google_drive:{drive_servers['owner@example.com']}:read_file"
            for row in managed_perms
        )
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_google_session_create_and_delete(client, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    try:
        created = client.post(
            "/api/v1/admin/managed-mcp/google-sessions",
            headers=USER_A,
            json={"account_email": "New.Owner@Example.com", "session_label": "Colab research"},
        )
        assert created.status_code == 200
        body = created.json()
        assert body["session_key"] == "new.owner@example.com"
        assert body["colab"]["session_label"] == "Colab research"
        assert body["colab"]["configured"] is False
        assert body["drive"]["configured"] is False

        duplicate = client.post(
            "/api/v1/admin/managed-mcp/google-sessions",
            headers=USER_A,
            json={"account_email": "new.owner@example.com"},
        )
        assert duplicate.status_code == 409
        assert duplicate.json()["error"]["code"] == "session_exists"

        deleted = client.delete(
            "/api/v1/admin/managed-mcp/google-sessions/new.owner@example.com",
            headers=USER_A,
        )
        assert deleted.status_code == 200
        assert deleted.json()["deleted"] == 2
        assert client.get(
            "/api/v1/admin/managed-mcp/accounts", headers=USER_A
        ).json() == []
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_admin_can_change_storage_policy(client, db) -> None:
    _admin(client)
    try:
        response = client.patch(
            "/api/v1/admin/storage",
            headers=USER_A,
            json={"retention_days": 3, "quota_bytes": 2 * 1024**3},
        )
        assert response.status_code == 200
        body = response.json()
        assert body["retention_days"] == 3
        assert body["quota_bytes"] == 2 * 1024**3
        assert body["retention_days"] == client.get(
            "/api/v1/admin/storage", headers=USER_A
        ).json()["retention_days"]
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_retention_prune_and_upload_expiry(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr("app.services.retention.get_storage", lambda: storage)
    monkeypatch.setattr("app.routers.uploads.get_storage", lambda: storage)

    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    upload = client.post(
        f"/api/v1/workspaces/{ws['id']}/uploads",
        headers=USER_A,
        files={"file": ("report.txt", b"hello", "text/plain")},
    )
    assert upload.status_code == 201
    body = upload.json()
    created = datetime.fromisoformat(body["created_at"])
    expires = datetime.fromisoformat(body["expires_at"])
    assert (expires - created).days == 7

    row = db.get(UploadedFile, body["id"])
    row.created_at = datetime.now(UTC).replace(tzinfo=None) - timedelta(days=9)
    db.commit()

    result = prune_expired_uploads(db, Settings(upload_retention_days=7))
    assert result["deleted"] == 1
    assert db.get(UploadedFile, body["id"]).status == "purged"
    assert storage.deleted == [body["storage_key"]]
