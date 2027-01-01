"""Admin sandboxes: named Colab + Drive pair, paste-link scan, confirm."""
from __future__ import annotations

from sqlalchemy import select

from app.adapters.mcp import McpAuthRequired, McpToolSpec
from app.config import Settings, get_settings
from app.models import ManagedMcpTool
from app.services.tools import build_registry

from .conftest import USER_A


class OpenMcpClient:
    """Open sandbox link: probe returns every published tool immediately."""

    def __init__(self, settings, endpoint, auth_token=""):
        self.endpoint = endpoint
        self.auth_token = auth_token

    def probe(self):
        return [
            McpToolSpec("read_file", "Read a Drive file", {"type": "object"}),
            McpToolSpec("run_code", "Run code in Colab", {"type": "object"}),
        ], None

    def close(self):
        pass


class ProtectedMcpClient(OpenMcpClient):
    def probe(self):
        return [], McpAuthRequired(self.endpoint)


class ExpandingMcpClient(OpenMcpClient):
    def probe(self):
        return [
            McpToolSpec("read_file", "Read a Drive file", {"type": "object"}),
            McpToolSpec("run_code", "Run code in Colab", {"type": "object"}),
            McpToolSpec("search_drive", "Search Drive files", {"type": "object"}),
        ], None


def _admin(client):
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"}),
        upload_retention_days=7,
    )


def _create(client, name="Sandbox 1", email="Ritam@Example.com"):
    return client.post(
        "/api/v1/admin/sandboxes",
        headers=USER_A,
        json={"name": name, "email": email},
    )


def _scan(client, key, provider, endpoint="https://agentmesh-aoq.pages.dev/ritam-gaming/Collab/MCP"):
    return client.post(
        f"/api/v1/admin/sandboxes/{key}/mcp/{provider}",
        headers=USER_A,
        json={"endpoint": endpoint},
    )


def test_sandbox_create_list_duplicate_and_delete(client) -> None:
    _admin(client)
    try:
        created = _create(client)
        assert created.status_code == 201
        body = created.json()
        assert body["id"] == "ritam@example.com"
        assert body["name"] == "Sandbox 1"
        assert body["email"] == "ritam@example.com"
        assert body["status"] == "draft"
        assert body["colab"]["configured"] is False
        assert body["drive"]["configured"] is False
        # Endpoints and tokens are write-only in every admin response.
        assert "endpoint" not in str(body)
        assert "auth_token" not in str(body)

        listed = client.get("/api/v1/admin/sandboxes", headers=USER_A).json()
        assert [row["name"] for row in listed] == ["Sandbox 1"]

        duplicate = _create(client, name="Sandbox 2")
        assert duplicate.status_code == 409
        assert duplicate.json()["error"]["code"] == "session_exists"

        deleted = client.delete(
            "/api/v1/admin/sandboxes/ritam@example.com", headers=USER_A
        )
        assert deleted.status_code == 200
        assert deleted.json()["deleted"] == 2
        assert client.get("/api/v1/admin/sandboxes", headers=USER_A).json() == []
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_sandbox_paste_link_scans_tools_then_confirm_enables_agent_tools(
    client, db, monkeypatch
) -> None:
    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    monkeypatch.setattr("app.routers.admin.McpClient", OpenMcpClient)
    try:
        assert _create(client).status_code == 201

        colab = _scan(client, "ritam@example.com", "google_colab")
        assert colab.status_code == 200
        result = colab.json()
        assert result["provider"] == "google_colab"
        assert result["auth_required"] is False
        assert [tool["name"] for tool in result["tools"]] == ["read_file", "run_code"]
        assert all(tool["enabled"] for tool in result["tools"])
        assert all(tool["session_key"] == "ritam@example.com" for tool in result["tools"])

        drive = _scan(
            client, "ritam@example.com", "google_drive",
            "https://agentmesh-aoq.pages.dev/ritam-gaming/Drive/MCP",
        )
        assert drive.status_code == 200
        assert [tool["name"] for tool in drive.json()["tools"]] == ["read_file", "run_code"]

        pending = client.get("/api/v1/admin/sandboxes", headers=USER_A).json()[0]
        assert pending["status"] == "connecting"
        assert pending["colab"]["tool_count"] == 2
        assert pending["drive"]["tool_count"] == 2

        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        before = build_registry(db, Settings(), ws["id"], "user-a")
        assert not [spec for spec in before if spec.ref.startswith("managed:google_colab:")]

        confirmed = client.post(
            "/api/v1/admin/sandboxes/ritam@example.com/confirm", headers=USER_A
        )
        assert confirmed.status_code == 200
        assert confirmed.json()["status"] == "ready"

        after = build_registry(db, Settings(), ws["id"], "user-a")
        managed = [spec for spec in after if spec.ref.startswith("managed:google_colab:")]
        assert len(managed) == 2
        assert {spec.name for spec in managed}
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_sandbox_scan_reports_auth_required_and_blocks_confirm(client, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    monkeypatch.setattr("app.routers.admin.McpClient", ProtectedMcpClient)
    try:
        assert _create(client, name="Sandbox 3", email="locked@example.com").status_code == 201
        scanned = _scan(client, "locked@example.com", "google_colab")
        assert scanned.status_code == 200
        body = scanned.json()
        assert body["auth_required"] is True
        assert body["tools"] == []
        assert body["error"]

        row = client.get("/api/v1/admin/sandboxes", headers=USER_A).json()[0]
        assert row["colab"]["status"] == "awaiting_auth"
        assert row["status"] == "connecting"

        confirm = client.post(
            "/api/v1/admin/sandboxes/locked@example.com/confirm", headers=USER_A
        )
        assert confirm.status_code == 400
        assert confirm.json()["error"]["code"] == "sandbox_not_configured"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_sandbox_rejects_unknown_provider(client) -> None:
    _admin(client)
    try:
        assert _create(client).status_code == 201
        response = _scan(client, "ritam@example.com", "github")
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "invalid_sandbox_provider"
        assert client.get("/api/v1/admin/sandboxes", headers=USER_A).json()[0]["status"] == "draft"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_sandbox_rescan_finds_new_tools_without_recreating(client, db, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    monkeypatch.setattr("app.routers.admin.McpClient", OpenMcpClient)
    try:
        assert _create(client).status_code == 201
        assert _scan(client, "ritam@example.com", "google_colab").status_code == 200
        assert _scan(
            client, "ritam@example.com", "google_drive",
            "https://agentmesh-aoq.pages.dev/ritam-gaming/Drive/MCP",
        ).status_code == 200
        assert client.post(
            "/api/v1/admin/sandboxes/ritam@example.com/confirm", headers=USER_A
        ).status_code == 200

        monkeypatch.setattr("app.routers.admin.McpClient", ExpandingMcpClient)
        rescanned = client.post(
            "/api/v1/admin/sandboxes/ritam@example.com/rescan",
            headers=USER_A, json={},
        )
        assert rescanned.status_code == 200, rescanned.text
        row = rescanned.json()
        assert row["id"] == "ritam@example.com"
        assert row["status"] == "ready"
        assert row["colab"]["tool_count"] == 3
        assert row["drive"]["tool_count"] == 3
        assert "endpoint" not in rescanned.text
        assert "auth_token" not in rescanned.text

        stored_names = set(db.scalars(select(ManagedMcpTool.name)).all())
        assert "search_drive" in stored_names

        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        after = build_registry(db, Settings(), ws["id"], "user-a")
        managed = [spec for spec in after if spec.ref.startswith("managed:google_colab:")]
        assert len(managed) == 3
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_sandbox_rescan_requires_a_configured_link(client) -> None:
    _admin(client)
    try:
        assert _create(client).status_code == 201
        response = client.post(
            "/api/v1/admin/sandboxes/ritam@example.com/rescan",
            headers=USER_A, json={},
        )
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "sandbox_not_configured"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_native_mcp_servers_created_for_active_sandbox_pair(client, db, monkeypatch) -> None:
    """When native MCP is enabled, active sandbox pairs get native MCP server configs."""
    from app.services.harness import AntigravityHarness

    _admin(client)
    try:
        assert _create(client).status_code == 201
        monkeypatch.setattr("app.routers.admin.McpClient", OpenMcpClient)
        scanned = _scan(client, "ritam@example.com", "google_colab")
        assert scanned.status_code == 200
        scanned = _scan(client, "ritam@example.com", "google_drive")
        assert scanned.status_code == 200
        confirmed = client.post(
            "/api/v1/admin/sandboxes/ritam@example.com/confirm",
            headers=USER_A, json={},
        )
        assert confirmed.status_code == 200

        settings = Settings(antigravity_native_mcp=True, mcp_egress_allowlist=("agentmesh-aoq.pages.dev",))
        harness = AntigravityHarness()
        sdk = harness._sdk()
        configs = harness._native_mcp_servers(sdk, settings, db)
        assert len(configs) == 2
        names = {c.name for c in configs}
        assert any("colab" in n for n in names)
        assert any("drive" in n for n in names)
        for config in configs:
            assert config.url.startswith("https://")
            assert config.enabled_tools is not None
            assert len(config.enabled_tools) > 0
        assert harness._native_mcp_servers(sdk, settings, db, "Write a friendly launch note") == []
        hinted = harness._native_mcp_servers(sdk, settings, db, "Check my sandbox data in colab")
        assert len(hinted) == 2
        compacted = harness._native_mcp_servers(
            sdk, settings, db, "Check my sandbox data in colab", compact=True
        )
        assert len(compacted) == 2
        assert all(len(c.enabled_tools) <= 8 and c.force_all_tools_eager is False for c in compacted)
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_multiple_sandboxes_are_exposed_to_agent_with_native_server_mapping(
    client, db, monkeypatch
) -> None:
    """Several admin sandboxes stay distinct and list_sandboxes maps their MCP servers."""
    from app.services.harness import AntigravityHarness
    from app.services.tools import build_registry

    _admin(client)
    monkeypatch.setattr("app.routers.admin.validate_endpoint", lambda url, settings: url)
    monkeypatch.setattr("app.routers.admin.McpClient", OpenMcpClient)
    try:
        for name, email in (
            ("Research Lab", "research@example.com"),
            ("Build Lab", "build@example.com"),
        ):
            assert _create(client, name=name, email=email).status_code == 201
            for provider, path in (
                ("google_colab", "Collab"),
                ("google_drive", "Drive"),
            ):
                endpoint = f"https://agentmesh-aoq.pages.dev/{email}/{path}/MCP"
                assert _scan(client, email, provider, endpoint).status_code == 200
            confirm = client.post(
                f"/api/v1/admin/sandboxes/{email}/confirm", headers=USER_A, json={}
            )
            assert confirm.status_code == 200, confirm.text
            assert confirm.json()["status"] == "ready"

        settings = Settings(
            antigravity_native_mcp=True,
            mcp_egress_allowlist=("agentmesh-aoq.pages.dev",),
        )
        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        specs = build_registry(db, settings, ws["id"], "user-a")
        list_spec = next(s for s in specs if s.ref == "builtin:list_sandboxes")
        directory = list_spec.handler({})
        assert directory["count"] == 2
        by_name = {row["name"]: row for row in directory["sandboxes"]}
        assert set(by_name) == {"Research Lab", "Build Lab"}
        for row in by_name.values():
            assert row["usable"] is True
            assert row["status"] == "ready"
            assert row["colab"]["server_name"].startswith("sandbox_colab_")
            assert row["drive"]["server_name"].startswith("sandbox_drive_")
            assert "run_code" in row["colab"]["tools"]
            assert "read_file" in row["drive"]["tools"]
        rendered = str(directory)
        assert "research@example.com" not in rendered
        assert "build@example.com" not in rendered
        assert "agentmesh-aoq.pages.dev" not in rendered
        assert "auth_token" not in rendered

        harness = AntigravityHarness()
        configs = harness._native_mcp_servers(harness._sdk(), settings, db)
        assert len(configs) == 4
        assert len({config.name for config in configs}) == 4
        expected_names = {
            row[provider]["server_name"]
            for row in by_name.values()
            for provider in ("colab", "drive")
        }
        assert {config.name for config in configs} == expected_names
    finally:
        client.app.dependency_overrides.pop(get_settings, None)
