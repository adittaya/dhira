"""Approval gate, scheduler recurrence and audit/usage tests."""
from __future__ import annotations

from datetime import UTC, datetime

from app.adapters.llm import Completion
from app.models import McpServer, McpTool, new_id
from app.services.scheduler import compute_next_run

from .conftest import USER_A, wait_for_run


def test_compute_next_run_is_utc_and_timezone_aware():
    after = datetime(2026, 11, 23, 4, 0, tzinfo=UTC)  # 09:30 in Asia/Kolkata
    nxt = compute_next_run({"frequency": "daily", "interval": 1, "hour": 9, "minute": 30},
                           "Asia/Kolkata", after)
    assert nxt > after.replace(tzinfo=None)
    assert nxt.hour == 4 and nxt.minute == 0  # 09:30 IST == 04:00 UTC
    weekly = compute_next_run({"frequency": "weekly", "interval": 1, "weekday": 0, "hour": 9, "minute": 0},
                              "UTC", after)
    assert weekly.weekday() == 0


def test_approval_gate_blocks_tool_until_decided(client, db, fake_adapter):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    server = McpServer(
        id=new_id(), workspace_id=ws["id"], owner_id="user-a", name="Mailer",
        endpoint="https://example.com/mcp", status="active", health="healthy",
    )
    tool = McpTool(
        id=new_id(), server_id=server.id, name="send_email", description="Sends email",
        input_schema={"type": "object", "properties": {"to": {"type": "string"}}, "required": ["to"]},
        enabled=True, requires_approval=True,
    )
    db.add_all([server, tool])
    db.commit()
    exposed = f"mcp_send_email_{server.id[:8]}"
    fake_adapter.queue = [Completion(
        content="",
        tool_calls=[{
            "id": "call-1",
            "type": "function",
            "function": {"name": exposed, "arguments": '{"to":"someone@example.com"}'},
        }],
        usage={"prompt_tokens": 2, "completion_tokens": 2},
    )]
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_A, json={"content": "Email someone"}
    ).json()
    assert wait_for_run(client, run["id"])["status"] == "awaiting_approval"
    pending = client.get(f"/api/v1/approvals/pending?workspace_id={ws['id']}", headers=USER_A).json()
    assert len(pending) == 1
    assert pending[0]["status"] == "pending"

    approved = client.post(
        f"/api/v1/approvals/{pending[0]['id']}/decision", headers=USER_A, json={"approve": True}
    )
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"
    assert client.get(f"/api/v1/approvals/pending?workspace_id={ws['id']}", headers=USER_A).json() == []


def test_usage_and_audit_are_recorded(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(f"/api/v1/workspaces/{ws['id']}/chats", headers=USER_A, json={}).json()
    run = client.post(
        f"/api/v1/chats/{chat['id']}/messages", headers=USER_A, json={"content": "Hello"}
    ).json()
    wait_for_run(client, run["id"])
    usage = client.get(f"/api/v1/workspaces/{ws['id']}/usage", headers=USER_A).json()
    assert usage["events"] >= 1
    audit = client.get(f"/api/v1/workspaces/{ws['id']}/audit-events", headers=USER_A).json()
    assert any(event["action"] == "chat.created" for event in audit)


def test_scheduled_task_crud_and_runs(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    agent = client.post(
        f"/api/v1/workspaces/{ws['id']}/agents", headers=USER_A,
        json={"name": "Briefing agent", "instructions": "Summarise the day."},
    ).json()
    created = client.post(
        f"/api/v1/workspaces/{ws['id']}/scheduled-tasks", headers=USER_A,
        json={
            "agent_id": agent["id"], "name": "Daily brief", "prompt": "Give me a briefing",
            "recurrence": {"frequency": "daily", "interval": 1, "hour": 9, "minute": 0},
            "timezone": "UTC",
        },
    )
    assert created.status_code == 201, created.text
    task = created.json()
    assert task["next_run_at"] is not None
    paused = client.post(f"/api/v1/scheduled-tasks/{task['id']}/pause", headers=USER_A)
    assert paused.json()["enabled"] is False
    resumed = client.post(f"/api/v1/scheduled-tasks/{task['id']}/resume", headers=USER_A)
    assert resumed.json()["enabled"] is True
    assert client.get(f"/api/v1/scheduled-tasks/{task['id']}/runs", headers=USER_A).json() == []
