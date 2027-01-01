"""Run recovery: zombie runs (process restart / lost task) must be reclaimed."""
from __future__ import annotations

from datetime import UTC, datetime, timedelta

from app.models import AgentRun, new_id
from app.services.run_recovery import recover_interrupted_runs

from .conftest import USER_A


def _make_zombie(client, db, status: str = "running", age_hours: float = 0.0) -> str:
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    run_id = new_id()
    db.add(AgentRun(
        id=run_id,
        workspace_id=ws["id"],
        actor_id="user-a",
        status=status,
        provider="antigravity",
        created_at=datetime.now(UTC) - timedelta(hours=age_hours),
    ))
    db.commit()
    return run_id


def test_startup_recovery_fails_all_non_terminal_runs(client, db):
    run_id = _make_zombie(client, db, status="running")
    assert recover_interrupted_runs(db, startup=True) >= 1
    run = client.get(f"/api/v1/agent-runs/{run_id}", headers=USER_A).json()
    assert run["status"] == "failed"
    assert "interrupted" in (run.get("error") or "").lower()
    assert run["finished_at"]


def test_sweeper_only_reclaims_stale_runs(client, db):
    fresh_id = _make_zombie(client, db, status="running")
    stale_id = _make_zombie(client, db, status="running", age_hours=1)
    # Sweeper reclaims only runs older than the cutoff.
    assert recover_interrupted_runs(db) >= 1
    assert db.get(AgentRun, fresh_id).status == "running"
    assert db.get(AgentRun, stale_id).status == "failed"


def test_terminal_runs_are_never_touched(client, db):
    run_id = _make_zombie(client, db, status="completed", age_hours=5)
    recover_interrupted_runs(db, startup=True)
    assert db.get(AgentRun, run_id).status == "completed"
