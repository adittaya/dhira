"""Skills safety and MCP SSRF / enablement tests."""
from __future__ import annotations

from .conftest import USER_A


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def test_skill_validate_requires_skill_md(client):
    ws = _workspace(client)
    skill = client.post(
        f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
        json={"name": "My playbook", "description": "A test skill"},
    ).json()
    result = client.post(f"/api/v1/skills/{skill['id']}/validate", headers=USER_A).json()
    assert result["valid"] is False
    assert any("SKILL.md" in issue for issue in result["issues"])


def test_skill_file_write_validation_and_activation(client):
    ws = _workspace(client)
    skill = client.post(
        f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A, json={"name": "Reporter"}
    ).json()
    bad = client.post(
        f"/api/v1/skills/{skill['id']}/files", headers=USER_A,
        json={"path": "../escape.md", "content": "nope"},
    )
    assert bad.status_code == 400
    written = client.post(
        f"/api/v1/skills/{skill['id']}/files", headers=USER_A,
        json={"path": "SKILL.md", "content": "# Reporter\n\n1. Gather facts.\n2. Produce a short report."},
    )
    assert written.status_code == 201, written.text
    result = client.post(f"/api/v1/skills/{skill['id']}/validate", headers=USER_A).json()
    assert result["valid"] is True
    assert client.get(f"/api/v1/skills/{skill['id']}", headers=USER_A).json()["status"] == "active"


def test_mcp_server_rejects_loopback_and_private_targets(client):
    ws = _workspace(client)
    for endpoint in ("http://127.0.0.1:9000/mcp", "http://169.254.169.254/latest/meta-data"):
        response = client.post(
            f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A,
            json={"name": "Evil", "transport": "streamable_http", "endpoint": endpoint},
        )
        assert response.status_code == 400
        assert response.json()["error"]["code"] == "ssrf_blocked"


def test_mcp_server_rejects_stdio_transport(client):
    ws = _workspace(client)
    response = client.post(
        f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A,
        json={"name": "Local", "transport": "stdio"},
    )
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "unsupported_transport"


def test_mcp_tool_is_disabled_until_explicitly_enabled(client, db):
    from app.models import McpServer, McpTool, new_id
    ws = _workspace(client)
    server = McpServer(
        id=new_id(), workspace_id=ws["id"], owner_id="user-a", name="Test server",
        endpoint="https://example.com/mcp", status="draft", health="healthy",
    )
    tool = McpTool(
        id=new_id(), server_id=server.id, name="safe_tool",
        description="A tool", input_schema={"type": "object", "properties": {}},
        enabled=False, requires_approval=True,
    )
    db.add_all([server, tool])
    db.commit()
    listed = client.get(f"/api/v1/mcp-servers/{server.id}/tools", headers=USER_A).json()
    assert listed[0]["enabled"] is False
    patched = client.patch(
        f"/api/v1/mcp-tools/{tool.id}", headers=USER_A, json={"enabled": True}
    )
    assert patched.status_code == 200
    servers = client.get(f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A).json()
    assert servers[0]["status"] == "active"
