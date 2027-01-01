from __future__ import annotations

from datetime import timedelta

from app.models import AgentRun, AgentRunEvent, utcnow
from app.services.run_events import ALLOWED_EVENT_TYPES, emit_run_event, list_run_events, prune_run_events


def _run(db) -> AgentRun:
    run = AgentRun(
        id="run-1",
        workspace_id="ws-1",
        actor_id="user-1",
        status="running",
        provider="test",
        model="test-model",
    )
    db.add(run)
    db.commit()
    return run


def test_emit_run_event_sanitizes_and_sequences(db):
    run = _run(db)

    first = emit_run_event(
        db,
        run,
        "tool.started",
        tool="mcp:test",
        authorization="secret-token",
        nested={"api_key": "abc", "ok": "value"},
        items=[{"password": "x"}, "hello"],
    )
    second = emit_run_event(db, run, "run.status", status="running")
    db.commit()

    rows = list_run_events(db, run.id)
    assert [row.seq for row in rows] == [1, 2]
    assert "authorization" not in first.payload
    assert first.payload["nested"] == {"ok": "value"}
    assert first.payload["items"] == [{}, "hello"]
    assert second.payload == {"status": "running"}


def test_list_run_events_replays_after_cursor(db):
    run = _run(db)
    emit_run_event(db, run, "run.status", status="queued")
    emit_run_event(db, run, "run.status", status="running")
    emit_run_event(db, run, "run.finished", status="completed")
    db.commit()

    rows = list_run_events(db, run.id, after=1, limit=10)
    assert [row.seq for row in rows] == [2, 3]
    assert rows[-1].type == "run.finished"


def test_progress_event_types_are_durable(db):
    run = _run(db)
    progress_types = (
        "artifact.created",
        "artifact.version",
        "artifact.comment",
        "artifact.resolved",
        "step.started",
        "step.progress",
        "step.finished",
        "step.failed",
        "subagent.started",
        "subagent.progress",
        "subagent.finished",
        "subagent.failed",
        "workflow.started",
        "workflow.progress",
        "workflow.finished",
        "workflow.failed",
        "link.created",
        "link.removed",
        "background_task.started",
        "background_task.progress",
        "background_task.finished",
        "background_task.failed",
    )
    assert set(progress_types) <= ALLOWED_EVENT_TYPES

    for event_type in progress_types:
        emit_run_event(db, run, event_type, status="recorded")
    db.commit()

    rows = list_run_events(db, run.id, after=0, limit=100)
    assert [row.type for row in rows] == list(progress_types)


def test_prune_run_events_removes_only_old_rows(db):
    run = _run(db)
    old = AgentRunEvent(
        id="evt-old",
        run_id=run.id,
        workspace_id=run.workspace_id,
        seq=1,
        type="run.status",
        payload={"status": "queued"},
        created_at=utcnow() - timedelta(days=10),
    )
    new = AgentRunEvent(
        id="evt-new",
        run_id=run.id,
        workspace_id=run.workspace_id,
        seq=2,
        type="run.finished",
        payload={"status": "completed"},
        created_at=utcnow(),
    )
    db.add_all([old, new])
    db.commit()

    deleted = prune_run_events(db, days=7)

    remaining = list_run_events(db, run.id, after=0, limit=10)
    assert deleted == 1
    assert [row.id for row in remaining] == ["evt-new"]
