"""Chat-scope MCP tool gating: schemas dominate every model request, so chat
runs advertise MCP categories only when the user's message hints at them."""
from __future__ import annotations

from app.config import Settings
from app.models import ManagedMcpServer, ManagedMcpTool
from app.services.tools import build_registry

from .conftest import USER_A


def _seed(db):
    db.add(ManagedMcpServer(id="srv-colab", provider="google_colab", session_key="s1",
                            display_name="Colab", endpoint="http://x", status="active"))
    db.add(ManagedMcpServer(id="srv-drive", provider="google_drive", session_key="s2",
                            display_name="Drive", endpoint="http://y", status="active"))
    db.add(ManagedMcpTool(id="t-run", server_id="srv-colab", name="run_code", description="run",
                          enabled=True, requires_approval=False))
    db.add(ManagedMcpTool(id="t-read", server_id="srv-drive", name="read_file", description="read",
                          enabled=True, requires_approval=False))
    db.commit()


def test_chat_without_hints_gets_no_mcp_tools(client, db):
    _seed(db)
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    # With native MCP disabled, chat-scope gating applies to all managed tools.
    specs = build_registry(db, Settings(antigravity_native_mcp=False), ws["id"], "user-a",
                           user_message="Write a haiku about clouds")
    assert not [s for s in specs if s.ref.startswith("managed:")]
    # Built-ins still present.
    assert any(s.ref.startswith("builtin:") for s in specs)


def test_chat_with_code_hint_gets_colab_only(client, db):
    _seed(db)
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    specs = build_registry(db, Settings(antigravity_native_mcp=False), ws["id"], "user-a",
                           user_message="Run this python in colab and plot the chart")
    managed = {s.ref for s in specs if s.ref.startswith("managed:")}
    assert any("srv-colab" in ref for ref in managed)
    assert not any("srv-drive" in ref for ref in managed)


def test_chat_with_file_hint_gets_drive_only(client, db):
    _seed(db)
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    specs = build_registry(db, Settings(antigravity_native_mcp=False), ws["id"], "user-a",
                           user_message="Upload the file to my drive folder")
    managed = {s.ref for s in specs if s.ref.startswith("managed:")}
    assert any("srv-drive" in ref for ref in managed)
    assert not any("srv-colab" in ref for ref in managed)


def test_agent_scope_keeps_full_set(client, db):
    _seed(db)
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    specs = build_registry(db, Settings(), ws["id"], "user-a")
    managed = {s.ref for s in specs if s.ref.startswith("managed:")}
    assert any("srv-colab" in ref for ref in managed)
    assert any("srv-drive" in ref for ref in managed)


def test_disabled_tools_stay_excluded_even_when_hinted(client, db):
    _seed(db)
    db.get(ManagedMcpTool, "t-run").enabled = False
    db.commit()
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    specs = build_registry(db, Settings(antigravity_native_mcp=False), ws["id"], "user-a",
                           user_message="run colab code")
    assert not [s for s in specs if s.ref.startswith("managed:google_colab:")]


def test_native_sandbox_tools_respect_chat_scoped_hints(client, db):
    _seed(db)
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    settings = Settings(antigravity_native_mcp=True)
    plain = build_registry(db, settings, ws["id"], "user-a",
                           user_message="Write a friendly launch note for my team")
    assert not [s for s in plain if s.ref.startswith("managed:")]
    assert any(s.ref == "builtin:list_sandboxes" for s in plain)
    hinted = build_registry(db, settings, ws["id"], "user-a",
                            user_message="Check my sandbox data in colab and save to drive")
    managed = {s.ref for s in hinted if s.ref.startswith("managed:")}
    assert any("srv-colab" in ref for ref in managed)
    assert any("srv-drive" in ref for ref in managed)
