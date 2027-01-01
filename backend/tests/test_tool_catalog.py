"""Admin tool catalog: capability categories + unified built-in/managed tool inventory."""
from __future__ import annotations

from app.config import Settings, get_settings
from app.models import ManagedMcpServer, ManagedMcpTool

from .conftest import USER_A


def _admin(client) -> None:
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"})
    )


def test_tools_catalog_requires_admin(client):
    client.app.dependency_overrides[get_settings] = lambda: Settings(admin_allowed_emails=frozenset())
    try:
        resp = client.get("/api/v1/admin/tools", headers=USER_A)
        assert resp.status_code == 503
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_tools_catalog_lists_builtins_and_categories(client, db):
    _admin(client)
    try:
        body = client.get("/api/v1/admin/tools", headers=USER_A).json()
        cats = {c["id"] for c in body["categories"]}
        assert "file_management" in cats and "other" in cats
        builtins = [t for t in body["tools"] if t["source"] == "builtin"]
        assert len(builtins) == 13
        output = next(t for t in builtins if t["name"] == "create_output_file")
        assert any(t["name"] == "start_output_upload" for t in builtins)
        assert any(t["name"] == "complete_output_upload" for t in builtins)
        sandbox_dir = next(t for t in builtins if t["name"] == "list_sandboxes")
        assert sandbox_dir["tool_ref"] == "builtin:list_sandboxes"
        assert sandbox_dir["category"] == "utility"
        assert output["tool_ref"] == "builtin:create_output_file"
        assert output["category"] == "file_management"
        art = next(t for t in builtins if t["name"] == "create_artifact")
        assert art["tool_ref"] == "builtin:create_artifact"
        assert art["category"] == "document_processing"
        assert art["enabled"] is True and art["toggleable"] is False
        for tool in body["tools"]:
            assert tool["category"] in cats
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_tools_catalog_categorizes_managed_mcp(client, db):
    _admin(client)
    try:
        db.add(ManagedMcpServer(id="srv-1", provider="google_drive", session_key="default",
                                display_name="Google Drive", endpoint="http://x", status="active"))
        db.add(ManagedMcpTool(id="t1", server_id="srv-1", name="read_file", description="read",
                              enabled=True, requires_approval=False))
        db.add(ManagedMcpTool(id="t2", server_id="srv-1", name="write_file", description="write",
                              enabled=False, requires_approval=True))
        db.commit()

        body = client.get("/api/v1/admin/tools", headers=USER_A).json()
        managed = {t["name"]: t for t in body["tools"] if t["source"] == "managed_mcp"}
        assert managed["read_file"]["category"] == "file_management"
        assert managed["read_file"]["provider"] == "google_drive"
        assert managed["read_file"]["source_label"] == "Google Drive"
        assert managed["read_file"]["enabled"] is True and managed["read_file"]["toggleable"] is True
        assert managed["read_file"]["tool_ref"] == "managed:google_drive:srv-1:read_file"
        assert managed["write_file"]["enabled"] is False and managed["write_file"]["requires_approval"] is True
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_unknown_provider_falls_to_other(client, db):
    _admin(client)
    try:
        db.add(ManagedMcpServer(id="srv-2", provider="mystery", session_key="default",
                                display_name="Mystery", endpoint="http://x", status="active"))
        db.add(ManagedMcpTool(id="t3", server_id="srv-2", name="do_thing", enabled=True))
        db.commit()
        body = client.get("/api/v1/admin/tools", headers=USER_A).json()
        thing = next(t for t in body["tools"] if t["name"] == "do_thing")
        assert thing["category"] == "other"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)