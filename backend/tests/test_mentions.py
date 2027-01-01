from app.config import Settings
from app.models import (
    Agent,
    ConnectorAccount,
    CustomConnector,
    ManagedMcpServer,
    ManagedMcpTool,
    Message,
    Skill,
)
from app.services.mentions import mention_gate, mentioned_skill_ids, resolve_mentions
from app.services.runtime import model_messages
from app.services.tools import build_registry

from .conftest import USER_A, USER_B, wait_for_run


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _chat(client, title="New chat"):
    ws = _workspace(client)
    return client.post(
        f"/api/v1/workspaces/{ws['id']}/chats",
        headers=USER_A,
        json={"title": title},
    ).json()


def _seed_registry(db, workspace_id, owner_id="user-a"):
    db.add_all([
        Skill(
            id="skill-quant", workspace_id=workspace_id, owner_id=owner_id,
            name="Quantitative Analysis", description="Build revenue models",
            category="Analysis", source="prebuilt", status="active",
            content="Use tables for numeric breakdowns.",
        ),
        Skill(
            id="skill-archived", workspace_id=workspace_id, owner_id=owner_id,
            name="Retired Notes", description="Old skill", status="archived",
        ),
        Agent(
            id="agent-planner", workspace_id=workspace_id, owner_id=owner_id,
            name="Launch Planner", description="Plans launches", status="active",
        ),
        ConnectorAccount(
            id="acct-drive", workspace_id=workspace_id, owner_id=owner_id,
            provider="google_drive", provider_subject="sub-1",
            display_name="Team Drive", status="connected",
        ),
        CustomConnector(
            id="custom-tracker", workspace_id=workspace_id, created_by=owner_id,
            name="Issue Tracker", short_description="Track issues", enabled=True,
        ),
        ManagedMcpServer(
            id="managed-colab", provider="google_colab", session_key="default",
            session_label="Lab Session", display_name="Colab Sandbox",
            description="Run Python", endpoint="https://mcp.example.test/colab",
            status="active",
        ),
        ManagedMcpTool(
            id="managed-tool-1", server_id="managed-colab",
            name="execute_code", description="Execute Python", enabled=True,
        ),
    ])
    db.commit()


def test_mentions_endpoint_searches_real_registries_and_hides_secrets(client, db):
    ws = _workspace(client)
    _seed_registry(db, ws["id"])
    response = client.get(
        f"/api/v1/workspaces/{ws['id']}/mentions", headers=USER_A
    )
    assert response.status_code == 200, response.text
    items = response.json()["items"]
    by_key = {(item["source"], item["id"]): item for item in items}
    assert ("skill", "skill-quant") in by_key
    assert ("agent", "agent-planner") in by_key
    assert ("connector_account", "acct-drive") in by_key
    assert ("custom_connector", "custom-tracker") in by_key
    assert ("managed_mcp", "managed-colab") in by_key
    assert ("skill", "skill-archived") not in by_key
    assert {item["type"] for item in items} >= {"skill", "agent", "connector"}
    assert "https://mcp.example.test/colab" not in response.text
    assert "sub-1" not in response.text

    filtered = client.get(
        f"/api/v1/workspaces/{ws['id']}/mentions",
        params={"q": "launch"}, headers=USER_A,
    ).json()["items"]
    assert [item["label"] for item in filtered] == ["Launch Planner"]

    typed = client.get(
        f"/api/v1/workspaces/{ws['id']}/mentions",
        params={"types": "skill,agent"}, headers=USER_A,
    ).json()["items"]
    assert {item["type"] for item in typed} == {"skill", "agent"}

    assert client.get(
        f"/api/v1/workspaces/{ws['id']}/mentions", headers=USER_B
    ).status_code == 403


def test_resolve_mentions_validates_tenant_and_status(db):
    ws = "workspace-mentions-test"
    _seed_registry(db, ws)
    raw = [
        {"source": "skill", "id": "skill-quant"},
        {"source": "skill", "id": "skill-archived"},
        {"source": "agent", "id": "agent-planner"},
        {"source": "managed_mcp", "id": "managed-colab"},
        {"source": "skill", "id": "skill-quant"},
        {"source": "connector_account", "id": "acct-drive"},
        {"source": "agent", "id": "foreign-agent"},
        {"source": "unknown", "id": "whatever"},
    ]
    resolved = resolve_mentions(db, ws, raw)
    assert [item["id"] for item in resolved] == [
        "skill-quant", "agent-planner", "managed-colab", "acct-drive",
    ]
    assert all(item["insert_text"].startswith("@") for item in resolved)
    assert all("endpoint" not in item and "encrypted_auth_ref" not in item for item in resolved)


def test_post_message_normalizes_mentions_and_binds_agent(client, db):
    chat = _chat(client)
    ws_id = chat["workspace_id"]
    _seed_registry(db, ws_id)
    response = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={
            "content": "@Launch Planner use @Quantitative Analysis",
            "context": {
                "mentions": [
                    {"type": "agent", "id": "agent-planner"},
                    {"type": "skill", "id": "skill-quant"},
                    {"type": "skill", "id": "skill-archived"},
                ],
                "labels": ["Notes"],
            },
        },
    )
    assert response.status_code == 200, response.text
    run = wait_for_run(client, response.json()["id"])
    assert run["status"] == "completed"
    assert run["agent_id"] == "agent-planner"
    message = db.query(Message).filter(
        Message.chat_id == chat["id"], Message.role == "user"
    ).first()
    assert message.context["labels"] == ["Notes"]
    assert [item["id"] for item in message.context["mentions"]] == [
        "agent-planner", "skill-quant",
    ]
    rendered = model_messages(db, type("R", (), {
        "chat_id": chat["id"], "workspace_id": ws_id, "agent_id": "agent-planner",
    })(), "policy")
    user_content = next(msg["content"] for msg in rendered if msg["role"] == "user")
    assert "<mentioned_context>" in user_content
    assert "Quantitative Analysis" in user_content
    assert mentioned_skill_ids(db, chat["id"]) == ["skill-quant"]


def test_mention_gate_loads_explicit_managed_server_without_hints(client, db):
    chat = _chat(client)
    ws_id = chat["workspace_id"]
    _seed_registry(db, ws_id)
    user_msg = "@Colab Sandbox run calculations"
    server_ids, tool_refs, categories = mention_gate(db, None)
    assert server_ids == set() and tool_refs == set() and categories == set()

    db.add(Message(
        chat_id=chat["id"], workspace_id=ws_id, role="user", content=user_msg,
        context={"mentions": [{"source": "managed_mcp", "id": "managed-colab",
                              "ref": "managed:google_colab:managed-colab"}]},
    ))
    db.commit()
    server_ids, tool_refs, categories = mention_gate(db, chat["id"])
    assert server_ids == {"managed-colab"}

    specs = build_registry(
        db, Settings(), ws_id, "user-a",
        chat_id=chat["id"], user_message=user_msg,
        mentioned_server_ids=server_ids,
        mentioned_tool_refs=tool_refs,
        mentioned_categories=categories,
    )
    assert "managed:google_colab:managed-colab:execute_code" in [s.ref for s in specs]

    gated = build_registry(db, Settings(), ws_id, "user-a", chat_id=chat["id"],
                           user_message="Say hello")
    assert "managed:google_colab:managed-colab:execute_code" not in [s.ref for s in gated]
