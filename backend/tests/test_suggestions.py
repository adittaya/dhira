from app.models import Agent, AgentRun, Message
from app.services.suggestions import session_suggestions

from .conftest import USER_A, USER_B


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _chat(client, title="New chat"):
    ws = _workspace(client)
    return client.post(
        f"/api/v1/workspaces/{ws['id']}/chats",
        headers=USER_A,
        json={"title": title},
    ).json()


def test_new_chat_suggestions_reflect_workspace(client, db):
    ws = _workspace(client)
    db.add(Agent(
        id="agent-1", workspace_id=ws["id"], owner_id="user-a",
        name="Launch Planner", status="active",
    ))
    db.commit()
    suggestions = session_suggestions(db, ws["id"], limit=3)
    assert len(suggestions) == 3
    assert all(isinstance(item, str) and item for item in suggestions)
    assert any("agents" in item.lower() for item in suggestions)


def test_suggestions_follow_chat_history(client, db):
    chat = _chat(client, "Webinar launch plan")
    db.add_all([
        Message(
            chat_id=chat["id"], workspace_id=chat["workspace_id"],
            role="user", content="120 registrations, 20% buy a $250 course, cost $50 each.",
        ),
        Message(
            chat_id=chat["id"], workspace_id=chat["workspace_id"],
            role="assistant", content="Revenue $6000 and break-even is 14 buyers.",
        ),
    ])
    db.commit()
    suggestions = session_suggestions(db, chat["workspace_id"], chat["id"], limit=3)
    assert len(suggestions) == 3
    assert len(set(suggestions)) == 3
    assert any("table" in item.lower() or "calculator" in item.lower() for item in suggestions)
    assert any("checklist" in item.lower() for item in suggestions)


def test_suggestions_avoid_repeating_last_prompt_and_offer_retry_after_failure(client, db):
    chat = _chat(client, "Sandbox check")
    db.add_all([
        Message(
            chat_id=chat["id"], workspace_id=chat["workspace_id"],
            role="user", content="Check what the sandbox can run",
        ),
        AgentRun(
            id="run-fail", chat_id=chat["id"], workspace_id=chat["workspace_id"],
            actor_id="user-a", status="failed", error="provider timed out",
        ),
    ])
    db.commit()
    suggestions = session_suggestions(db, chat["workspace_id"], chat["id"], limit=3)
    assert "Check what the sandbox can run" not in suggestions
    assert "Retry the previous request" in suggestions
    assert "Break this into a smaller step" in suggestions


def test_suggestions_endpoint_is_session_scoped(client, db):
    chat = _chat(client, "Distribution blockers")
    db.add(Message(
        chat_id=chat["id"], workspace_id=chat["workspace_id"],
        role="user", content="We need inbound links and distribution blockers fixed.",
    ))
    db.commit()
    response = client.get("/api/v1/suggestions", params={"chat_id": chat["id"]}, headers=USER_A)
    assert response.status_code == 200, response.text
    items = response.json()["suggestions"]
    assert 1 <= len(items) <= 4
    assert any("distribution" in item.lower() or "inbound" in item.lower() or "checklist" in item.lower()
               for item in items)
    assert client.get(
        "/api/v1/suggestions", params={"chat_id": chat["id"]}, headers=USER_B
    ).status_code == 404
    workspace_response = client.get(
        "/api/v1/suggestions", params={"workspace_id": chat["workspace_id"]}, headers=USER_A
    )
    assert workspace_response.status_code == 200
    assert workspace_response.json()["chat_id"] is None
