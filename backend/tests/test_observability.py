"""Admin observability endpoint: runtime status, 7-day usage aggregation, recent runs."""
from __future__ import annotations

from app.config import Settings, get_settings
from app.models import AgentRun, UsageEvent

from .conftest import USER_A


def _admin(client) -> None:
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"})
    )


def test_observability_requires_admin_allowlist(client):
    client.app.dependency_overrides[get_settings] = lambda: Settings(admin_allowed_emails=frozenset())
    try:
        resp = client.get("/api/v1/admin/observability", headers=USER_A)
        assert resp.status_code == 503
        assert resp.json()["error"]["code"] == "admin_not_configured"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_observability_aggregates_usage_and_runs(client, db):
    _admin(client)
    try:
        db.add(UsageEvent(id="u1", workspace_id="ws-1", actor_id="user-a",
                          provider="nvidia", model="m1", units=100))
        db.add(UsageEvent(id="u2", workspace_id="ws-1", actor_id="user-a",
                          provider="nvidia", model="m1", units=50))
        db.add(UsageEvent(id="u3", workspace_id="ws-1", actor_id="user-a",
                          provider="other", model="m2", units=25))
        db.add(AgentRun(id="r1", workspace_id="ws-1", actor_id="user-a", status="completed",
                        provider="nvidia", model="m1", usage={"prompt_tokens": 100}))
        db.commit()

        body = client.get("/api/v1/admin/observability", headers=USER_A).json()
        assert body["runtime"]["harness"] == "antigravity"
        assert "native_events" in body["runtime"]
        assert body["active_runs"] == 0
        usage = {(u["provider"], u["model"]): u for u in body["usage"]}
        assert usage[("nvidia", "m1")]["tokens"] == 150
        assert usage[("nvidia", "m1")]["calls"] == 2
        assert usage[("other", "m2")]["tokens"] == 25
        assert any(r["id"] == "r1" and r["status"] == "completed" for r in body["recent_runs"])
    finally:
        client.app.dependency_overrides.pop(get_settings, None)