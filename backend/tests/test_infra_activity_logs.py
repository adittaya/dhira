"""Infrastructure activity timeline, SSE replay, logs, retention, and shutdown.

Covers requirement A (live ordered/deduplicated structured events, replay,
setup-script import) and requirement B (persistent downloadable execution
logs, redaction, signed URLs, partial upload recovery, retention).
"""
from __future__ import annotations

import copy
import json
from datetime import UTC, datetime, timedelta
from pathlib import Path

import pytest
from sqlalchemy import select

from app.config import Settings, get_settings
from app.models import (
    InfraExecutionEvent,
    InfraOperation,
    Organisation,
    OrganisationMember,
    Workspace,
    WorkspaceMember,
    new_id,
)
from app.routers import infra_admin
from app.services import infra_events, infra_logs
from app.services.activity import activity_state
from app.auth import UserContext

from .conftest import USER_A, USER_B

ADMIN_EMAIL = "dev@example.local"
ADMIN_TOKEN = "test-admin-token"


@pytest.fixture(autouse=True)
def isolated_infra_state(monkeypatch):
    """Reset global app/activity state so tests do not leak into each other."""
    from app.main import app

    saved_activity = copy.deepcopy({k: v for k, v in activity_state.__dict__.items() if k != "_lock"})
    app.state.active_backend_token = None
    app.state.token_expires_at = None
    app.state.token_revoked = False
    app.state.admin_token = None
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    yield
    with activity_state._lock:
        for key, value in saved_activity.items():
            setattr(activity_state, key, value)
    app.state.active_backend_token = None
    app.state.token_expires_at = None
    app.state.token_revoked = False
    app.state.admin_token = None


def _admin_settings(client, **overrides) -> Settings:
    values = {"admin_allowed_emails": frozenset({ADMIN_EMAIL}), **overrides}
    settings = Settings(**values)
    client.app.dependency_overrides[get_settings] = lambda: settings
    return settings


def _admin_token(monkeypatch) -> dict[str, str]:
    monkeypatch.setenv("ADMIN_TOKEN", ADMIN_TOKEN)
    return {"Authorization": f"Bearer {ADMIN_TOKEN}"}


class MemoryStorage:
    """In-memory storage adapter supporting partial failures and signed URLs."""

    def __init__(self, backend: str = "local") -> None:
        self._backend = backend
        self.objects: dict[str, bytes] = {}
        self.content_types: dict[str, str] = {}
        self.deleted: list[str] = []
        self.fail_on_call: int | None = None
        self.calls = 0

    @property
    def backend(self) -> str:
        return self._backend

    def put(self, bucket: str, key: str, data: bytes, content_type: str = "") -> str:
        self.calls += 1
        if self.fail_on_call is not None and self.calls == self.fail_on_call:
            raise RuntimeError("simulated interrupted upload")
        storage_key = f"{bucket}/{key}"
        self.objects[storage_key] = bytes(data)
        self.content_types[storage_key] = content_type
        return storage_key

    def get(self, storage_key: str) -> bytes:
        return self.objects[storage_key]

    def delete(self, storage_key: str) -> None:
        self.deleted.append(storage_key)
        self.objects.pop(storage_key, None)

    def signed_url(self, storage_key: str, expires_in: int = 300) -> str:
        return f"https://storage.example/{storage_key}?expires={expires_in}&sig=test"


def _make_workspace(db, user_id: str = "user-a") -> Workspace:
    org = Organisation(id=f"org-{new_id()[:8]}", name="Org", owner_id=user_id)
    ws = Workspace(id=f"ws-{new_id()[:8]}", organisation_id=org.id, name="WS", slug=f"ws-{new_id()[:6]}", created_by=user_id)
    db.add_all([
        org,
        WorkspaceMember(id=new_id(), workspace_id=ws.id, user_id=user_id, role="owner", status="active"),
        ws,
    ])
    db.commit()
    return ws


# ---------------------------------------------------------------------------
# Authorization
# ---------------------------------------------------------------------------
def test_admin_infra_routes_enforce_allowlist(client):
    _admin_settings(client, admin_allowed_emails=frozenset())
    try:
        resp = client.get("/api/v1/admin/infra/operations", headers=USER_A)
        assert resp.status_code == 503
        assert resp.json()["error"]["code"] == "admin_not_configured"
    finally:
        client.app.dependency_overrides.pop(get_settings, None)

    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"someone-else@example.com"})
    )
    try:
        resp = client.get("/api/v1/admin/infra/operations", headers=USER_A)
        assert resp.status_code == 403
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_admin_gate_rejects_unverified_and_non_admin_identity(client, db):
    from app.auth import get_current_user

    _admin_settings(client)
    client.app.dependency_overrides[get_current_user] = lambda: UserContext(
        id="u-unverified", email=ADMIN_EMAIL, provider="email", email_verified=False
    )
    try:
        resp = client.get("/api/v1/admin/infra/operations", headers=USER_A)
        assert resp.status_code == 403
        assert resp.json()["error"]["code"] == "google_required"
    finally:
        client.app.dependency_overrides.pop(get_current_user, None)

    client.app.dependency_overrides[get_current_user] = lambda: UserContext(
        id="u-other", email="other@example.com", provider="google", email_verified=True
    )
    try:
        resp = client.get("/api/v1/admin/infra/operations", headers=USER_A)
        assert resp.status_code == 403
        assert resp.json()["error"]["code"] == "admin_forbidden"
    finally:
        client.app.dependency_overrides.pop(get_current_user, None)


def test_workspace_authorization_filters_operations(client, db):
    _admin_settings(client)
    ws = _make_workspace(db, "user-a")
    scoped = infra_events.register_operation(
        db, "op-scoped", "runner-1", workspace_id=ws.id, operation_type="deploy"
    )
    unscoped = infra_events.register_operation(db, "op-global", "runner-1", operation_type="provision")
    infra_events.ingest_events(db, scoped.id, [{"event_id": "e1", "status": "running"}])
    infra_events.ingest_events(db, unscoped.id, [{"event_id": "e2", "status": "running"}])

    listed = client.get("/api/v1/admin/infra/operations", headers=USER_A).json()
    assert {op["operation_id"] for op in listed["operations"]} == {"op-scoped", "op-global"}
    detail = client.get(f"/api/v1/admin/infra/operations/{scoped.id}", headers=USER_A)
    assert detail.status_code == 200
    assert detail.json()["operation"]["workspace_id"] == ws.id
    assert detail.json()["operation"]["downloads"]["log"].endswith("/logs/log/download")
    assert detail.json()["operation"]["events_stream_endpoint"].endswith("/events/stream")

    # A different admin identity is not a member of user-a's workspace.
    other = client.get("/api/v1/admin/infra/operations", headers=USER_B).json()
    assert {op["operation_id"] for op in other["operations"]} == {"op-global"}
    for path in (
        f"/api/v1/admin/infra/operations/{scoped.id}",
        f"/api/v1/admin/infra/operations/{scoped.id}/events",
        f"/api/v1/admin/infra/operations/{scoped.id}/logs/log",
        f"/api/v1/admin/infra/operations/{scoped.id}/logs/log/download",
    ):
        resp = client.get(path, headers=USER_B)
        assert resp.status_code == 404, path
    assert client.get(f"/api/v1/admin/infra/operations?workspace_id={ws.id}", headers=USER_B).status_code == 404
    # Unknown workspace ids are never silently treated as unscoped.
    unknown = infra_events.register_operation(db, "op-unknown", "r", workspace_id="ws-missing")
    assert client.get(f"/api/v1/admin/infra/operations/{unknown.id}", headers=USER_A).status_code == 404


# ---------------------------------------------------------------------------
# Control-plane auth, token lifecycle, operation ingestion
# ---------------------------------------------------------------------------
def test_control_plane_admin_token_and_token_activation(client, monkeypatch):
    headers = _admin_token(monkeypatch)
    _admin_settings(client)
    assert client.post("/api/v1/infra/operations", json={}).status_code == 401
    assert client.post(
        "/api/v1/infra/operations", json={}, headers={"Authorization": "Bearer wrong"}
    ).status_code == 401

    ok = client.post(
        "/api/v1/infra/operations",
        headers=headers,
        json={"operation_id": "op-token", "runner_id": "runner-token", "status": "requested"},
    )
    assert ok.status_code == 200
    assert ok.json()["operation"]["status"] == "requested"

    assert client.post("/api/v1/infra/operations", headers=headers, json={"runner_id": "r"}).status_code == 400
    bad_status = client.post(
        "/api/v1/infra/operations",
        headers=headers,
        json={"operation_id": "op-bad", "runner_id": "r", "status": "bogus"},
    )
    assert bad_status.status_code == 400

    # Token activate validation.
    assert client.post("/api/v1/infra/token/activate", headers=headers, json={}).status_code == 400
    assert client.post(
        "/api/v1/infra/token/activate", headers=headers, json={"token": "tok", "ttl_seconds": 0}
    ).status_code == 400
    assert client.post(
        "/api/v1/infra/token/activate", headers=headers, json={"token": "tok", "ttl_seconds": "nope"}
    ).status_code == 400

    activated = client.post(
        "/api/v1/infra/token/activate", headers=headers, json={"token": "temporary-secret", "ttl_seconds": 120}
    )
    assert activated.status_code == 200
    body = activated.json()
    assert body["ok"] is True
    assert "token_expires_at" in body
    assert "temporary-secret" not in json.dumps(body)

    status_body = client.get("/api/v1/infra/token/status", headers=headers)
    assert status_body.status_code == 200
    assert status_body.json()["token_active"] is True
    assert "temporary-secret" not in status_body.text

    # Once activated, normal API routes require X-Backend-Auth-Token.
    assert client.get("/api/v1/admin/infra/operations", headers=USER_A).status_code == 401
    assert client.get(
        "/api/v1/admin/infra/operations", headers={**USER_A, "X-Backend-Auth-Token": "wrong"}
    ).status_code == 401
    authorized = client.get(
        "/api/v1/admin/infra/operations",
        headers={**USER_A, "X-Backend-Auth-Token": "temporary-secret"},
    )
    assert authorized.status_code == 200

    revoked = client.post("/api/v1/infra/token/revoke", headers=headers)
    assert revoked.status_code == 200
    assert client.get("/api/v1/infra/token/status", headers=headers).json()["token_active"] is False
    # Revoked token must keep normal routes closed rather than falling back to dev-open mode.
    denied = client.get(
        "/api/v1/admin/infra/operations",
        headers={**USER_A, "X-Backend-Auth-Token": "temporary-secret"},
    )
    assert denied.status_code == 401
    assert denied.json()["error"]["message"] == "Backend auth token revoked"


def test_scheduler_token_accepts_flat_or_tick_secret():
    from app.routers.automations import _verify_scheduler_token

    flat = Settings(scheduler_tick_token="", secrets={"SCHEDULER_TOKEN": "sched-secret"})
    assert _verify_scheduler_token(x_scheduler_token="sched-secret", settings=flat) is None
    tick = Settings(scheduler_tick_token="tick-secret", secrets={})
    assert _verify_scheduler_token(x_scheduler_token="tick-secret", settings=tick) is None
    with pytest.raises(Exception):
        _verify_scheduler_token(x_scheduler_token="wrong", settings=flat)
    with pytest.raises(Exception):
        _verify_scheduler_token(x_scheduler_token=None, settings=flat)


def test_operation_events_ingest_order_dedup_and_redaction(client, db, monkeypatch):
    headers = _admin_token(monkeypatch)
    gh_token = "ghp_" + "A" * 36
    jwt = "eyJ" + "a" * 20 + "." + "b" * 20 + "." + "c" * 20
    event_batch = [
        {
            "event_id": "evt-2",
            "sequence_number": 2,
            "event_type": "command.completed",
            "stage": "setup.dependencies",
            "action": "pip install",
            "status": "success",
            "message": f"installed using token {gh_token} and Bearer abcdefghijklmnop",
            "duration_ms": 120,
            "exit_code": 0,
            "details": {
                "password": "hunter2",
                "nested": {"api_key": "nvapi-secretsecret1234"},
                "stdout": f"DATABASE_URL=postgres://user:pass@db.example/app?token=abc123 email me@example.com {jwt}",
            },
        },
        {
            "event_id": "evt-1",
            "sequence_number": 1,
            "event_type": "operation.requested",
            "stage": "request",
            "action": "create operation",
            "status": "pending",
            "message": "requested",
        },
        {
            "event_id": "evt-2",
            "sequence_number": 99,
            "event_type": "duplicate.in.batch",
            "status": "success",
        },
    ]
    batch = [
        {"event_id": "evt-3", "event_type": "recovery.started", "status": "retrying", "retry_attempt": 2},
        {"event_id": "evt-4", "event_type": "readiness.check", "status": "warn", "message": "warn"},
    ]

    first = client.post(
        "/api/v1/infra/events",
        headers=headers,
        json={
            "operation_id": "op-events",
            "runner_id": "runner-events",
            "operation_type": "provision",
            "events": event_batch,
        },
    )
    assert first.status_code == 200
    assert first.json()["accepted"] == 2
    assert first.json()["duplicates"] == 1
    assert [e["sequence_number"] for e in first.json()["events"]] == [1, 2]

    replay = client.post(
        "/api/v1/infra/events",
        headers=headers,
        json={"operation_id": "op-events", "events": event_batch[:2] + batch},
    )
    assert replay.status_code == 200
    assert replay.json()["accepted"] == 2
    assert replay.json()["duplicates"] == 2
    assert [e["sequence_number"] for e in replay.json()["events"]] == [3, 4]
    assert replay.json()["next_sequence"] == 5

    # A reconnect with the same event_id again must be a no-op.
    again = client.post(
        "/api/v1/infra/events",
        headers=headers,
        json={"operation_id": "op-events", "events": [{"event_id": "evt-3", "status": "success"}]},
    )
    assert again.json()["accepted"] == 0
    assert again.json()["duplicates"] == 1

    # Status normalization and credential redaction persisted in DB.
    rows = infra_events.list_events(db, "op-events")
    assert [row.sequence_number for row in rows] == [1, 2, 3, 4]
    by_id = {row.id: row for row in rows}
    assert by_id["evt-2"].status == "success"
    raw_db = by_id["evt-2"].message + json.dumps(by_id["evt-2"].details)
    for secret in (gh_token, "abcdefghijklmnop", "hunter2", "nvapi-secretsecret1234", "me@example.com", jwt):
        assert secret not in raw_db
    assert "[REDACTED" in by_id["evt-2"].message
    assert by_id["evt-2"].details["password"] == "[REDACTED]"
    assert by_id["evt-2"].details["nested"]["api_key"] == "[REDACTED]"
    assert "postgres://user:pass" not in by_id["evt-2"].details["stdout"]
    assert "DATABASE_URL=[REDACTED]" in by_id["evt-2"].details["stdout"]
    assert by_id["evt-3"].retry_attempt == 2

    listed = client.get("/api/v1/infra/operations/op-events", headers=headers)
    assert listed.status_code == 200
    assert listed.json()["operation"]["events_count"] == 4
    assert listed.json()["operation"]["retry_count"] == 2
    assert len(listed.json()["events"]) == 4


def test_failure_preserved_through_retry_and_recovery():
    assert infra_events.sanitize_text(
        "Authorization: Bearer abcdefghijklmnop password=topsecret https://user:pass@host/x"
    ).find("topsecret") == -1
    from sqlalchemy import create_engine
    from sqlalchemy.orm import sessionmaker

    from app.models import Base

    engine = create_engine("sqlite://")
    Base.metadata.create_all(engine)
    db = sessionmaker(bind=engine)()
    try:
        infra_events.register_operation(
            db, "op-retry", "runner-r", operation_type="start", status="accepted",
            started_at=datetime.now(UTC) - timedelta(seconds=10),
        )
        infra_events.ingest_events(
            db,
            "op-retry",
            [
                {
                    "event_id": "fail-1",
                    "event_type": "stage.failed",
                    "stage": "readiness.health",
                    "action": "GET /health",
                    "status": "failed",
                    "message": "HTTP 503 from /health",
                    "exit_code": 1,
                    "retry_attempt": 1,
                    "timestamp": (datetime.now(UTC) - timedelta(seconds=5)).isoformat(),
                    "details": {"stderr": "connection refused"},
                }
            ],
        )
        row = db.get(InfraOperation, "op-retry")
        assert row.error == "HTTP 503 from /health"
        assert row.error_stage == "readiness.health"
        assert row.metadata_json["last_failure"]["exit_code"] == 1

        infra_events.ingest_events(
            db,
            "op-retry",
            [
                {
                    "event_id": "retry-2",
                    "event_type": "readiness.health",
                    "stage": "readiness.health",
                    "action": "retry GET /health",
                    "status": "retrying",
                    "retry_attempt": 2,
                    "message": "retrying health check",
                },
                {
                    "event_id": "recover-3",
                    "event_type": "recovery.completed",
                    "stage": "recovery",
                    "action": "restart Codespace",
                    "status": "success",
                    "message": "restarted unhealthy Codespace",
                },
                {
                    "event_id": "ready-4",
                    "event_type": "operation.completed",
                    "stage": "readiness.ready",
                    "action": "mark READY",
                    "status": "success",
                    "message": "operation finished",
                    "duration_ms": 10000,
                    "timestamp": datetime.now(UTC).isoformat(),
                },
            ],
        )
        db.refresh(row)
        assert row.status == "completed"
        assert row.error == "HTTP 503 from /health"  # original failure preserved
        assert row.error_stage == "readiness.health"
        assert row.recovery_succeeded is True
        assert row.recovery_action == "restarted unhealthy Codespace"
        assert row.retry_count == 2
        assert row.duration_ms == 10000
        assert len(infra_events.list_events(db, "op-retry")) == 4
    finally:
        db.close()
        engine.dispose()


# ---------------------------------------------------------------------------
# SSE replay, filters, events stream
# ---------------------------------------------------------------------------
def test_sse_replay_after_last_event_id_and_filters(client, db):
    _admin_settings(client)
    db.add(InfraOperation(
        id="op-stream", runner_id="runner-a", operation_type="deploy", status="completed",
        started_at=datetime(2026, 1, 2, 3, 4, 5, tzinfo=UTC),
        finished_at=datetime(2026, 1, 2, 3, 5, 5, tzinfo=UTC),
    ))
    db.commit()
    infra_events.ingest_events(
        db,
        "op-stream",
        [
            {"event_id": "s1", "event_type": "stage.started", "stage": "setup", "status": "running", "message": "one"},
            {"event_id": "s2", "event_type": "stage.completed", "stage": "setup", "status": "success", "message": "two"},
            {"event_id": "s3", "event_type": "operation.completed", "stage": "ready", "status": "success", "message": "three"},
        ],
    )
    op = db.get(InfraOperation, "op-stream")
    op.status = "completed"
    db.commit()

    resp = client.get(
        "/api/v1/admin/infra/operations/op-stream/events/stream",
        headers={**USER_A, "Last-Event-ID": "1"},
    )
    assert resp.status_code == 200
    assert resp.headers["content-type"].startswith("text/event-stream")
    body = resp.text
    assert "id: 1\n" not in body
    assert "id: 2\n" in body and "id: 3\n" in body
    assert "event: stage.completed" in body
    assert "event: stream.end" in body
    assert body.count("event: stream.end") == 1

    # Query parameter `after` also resumes; max(after, Last-Event-ID) wins.
    resumed = client.get(
        "/api/v1/admin/infra/operations/op-stream/events/stream?after=2",
        headers=USER_A,
    )
    assert "id: 2\n" not in resumed.text
    assert "id: 3\n" in resumed.text
    assert client.get(
        "/api/v1/admin/infra/operations/op-stream/events?after=2", headers=USER_A
    ).json()["events"][0]["sequence_number"] == 3

    # Filters: runner, status, operation_type, date range and operation_id.
    def ids(query: str = ""):
        rows = client.get(f"/api/v1/admin/infra/operations{query}", headers=USER_A).json()["operations"]
        return [row["operation_id"] for row in rows]

    assert ids("?runner_id=runner-a") == ["op-stream"]
    assert ids("?runner_id=runner-missing") == []
    assert ids("?status=completed") == ["op-stream"]
    assert ids("?status=failed") == []
    assert ids("?operation_type=deploy") == ["op-stream"]
    assert ids("?date_from=2026-01-01T00:00:00Z&date_to=2026-01-03T00:00:00Z") == ["op-stream"]
    assert ids("?date_from=2026-02-01T00:00:00Z") == []
    assert ids("?operation_id=op-stream") == ["op-stream"]
    assert ids("?operation_id=other") == []


def test_admin_history_reads_and_sse_are_idle_neutral(client, db):
    _admin_settings(client)
    infra_events.register_operation(db, "op-idle", "runner-i")
    with activity_state._lock:
        before = activity_state.active_http_requests
        activity_state.last_meaningful_activity = "marker"
    assert client.get("/api/v1/admin/infra/operations", headers=USER_A).status_code == 200
    assert client.get("/api/v1/admin/infra/operations/op-idle", headers=USER_A).status_code == 200
    assert activity_state.active_http_requests == before
    assert activity_state.last_meaningful_activity == "marker"


# ---------------------------------------------------------------------------
# Log exports, signed URLs, partial upload recovery, script import
# ---------------------------------------------------------------------------
def test_log_exports_redaction_formats_signed_urls_and_downloads(client, db, monkeypatch):
    store = MemoryStorage("local")
    settings = _admin_settings(client, infra_log_signed_url_ttl_seconds=180)
    monkeypatch.setattr(infra_logs, "get_storage", lambda: store)
    monkeypatch.setattr(infra_logs, "get_settings", lambda: settings)
    headers = _admin_token(monkeypatch)

    secret = "ghp_" + "Z" * 36
    infra_events.register_operation(db, "op-log", "runner-log", workspace_id=None, operation_type="deploy")
    client.post(
        "/api/v1/infra/events",
        headers=headers,
        json={
            "operation_id": "op-log",
            "runner_id": "runner-log",
            "events": [
                {
                    "event_id": "l1",
                    "event_type": "operation.accepted",
                    "stage": "request",
                    "action": "accept operation",
                    "status": "running",
                    "message": "accepted",
                    "timestamp": "2026-01-01T00:00:01+00:00",
                },
                {
                    "event_id": "l2",
                    "event_type": "command.started",
                    "stage": "setup.install",
                    "action": "pip install",
                    "status": "running",
                    "message": f"installing with {secret}",
                    "details": {"stdout": f"token {secret}", "authorization": "Bearer topsecret"},
                    "timestamp": "2026-01-01T00:00:02+00:00",
                },
                {
                    "event_id": "l3",
                    "event_type": "command.completed",
                    "stage": "setup.install",
                    "action": "pip install",
                    "status": "retrying",
                    "message": "retrying dependency install",
                    "duration_ms": 800,
                    "exit_code": 1,
                    "retry_attempt": 1,
                    "timestamp": "2026-01-01T00:00:03+00:00",
                },
                {
                    "event_id": "l4",
                    "event_type": "command.completed",
                    "stage": "setup.install",
                    "action": "pip install",
                    "status": "success",
                    "message": "dependencies installed",
                    "duration_ms": 1200,
                    "exit_code": 0,
                    "timestamp": "2026-01-01T00:00:04+00:00",
                },
                {
                    "event_id": "l5",
                    "event_type": "readiness.check",
                    "stage": "readiness.health",
                    "action": "GET /health",
                    "status": "failed",
                    "message": "HTTP 503",
                    "exit_code": 1,
                    "timestamp": "2026-01-01T00:00:05+00:00",
                },
                {
                    "event_id": "l6",
                    "event_type": "readiness.check",
                    "stage": "readiness.health",
                    "action": "GET /health",
                    "status": "warn",
                    "message": "slow response",
                    "timestamp": "2026-01-01T00:00:06+00:00",
                },
            ],
        },
    )
    completed = client.post(
        "/api/v1/infra/operations/op-log/complete",
        headers=headers,
        json={
            "status": "completed",
            "error": "initial health failure",
            "error_stage": "readiness.health",
            "exit_code": 1,
            "duration_ms": 6500,
            "recovery_action": "retry health check",
            "recovery_succeeded": True,
        },
    )
    assert completed.status_code == 200
    body = completed.json()
    assert body["ok"] is True
    assert body["log"]["ok"] is True
    assert set(store.objects) == {
        "infra-logs/runner-log/op-log/execution.log",
        "infra-logs/runner-log/op-log/execution.txt",
        "infra-logs/runner-log/op-log/execution.json",
    }
    op = infra_events.get_operation(db, "op-log")
    db.refresh(op)
    assert op.log_error is None
    assert op.log_line_count == 6
    assert op.log_bytes > 0
    assert op.log_flushed_at is not None
    assert op.error == "initial health failure"

    # Inline formats (local adapter has no signed URLs).
    for fmt, media in (("log", "text/plain"), ("txt", "text/plain"), ("json", "application/json")):
        resp = client.get(f"/api/v1/admin/infra/operations/op-log/logs/{fmt}", headers=USER_A)
        assert resp.status_code == 200
        assert resp.headers["content-type"].startswith(media)
        assert secret not in resp.text
        assert "topsecret" not in resp.text
    log_text = client.get("/api/v1/admin/infra/operations/op-log/logs/log", headers=USER_A).text
    for label in ("[PASS]", "[FAIL]", "[RETRY]", "[WARN]", "[INFO]"):
        assert label in log_text
    for text in (
        "operation_id: op-log",
        "runner_id: runner-log",
        "exit_code: 1",
        "duration_ms=1200",
        "retry_attempt=1",
        "error_stage: readiness.health",
        "error: initial health failure",
        "recovery: retry health check (succeeded=True)",
        "details=",
        "[REDACTED]",
    ):
        assert text in log_text, text
    json_body = client.get("/api/v1/admin/infra/operations/op-log/logs/json", headers=USER_A).json()
    assert json_body["operation"]["operation_id"] == "op-log"
    assert [e["sequence_number"] for e in json_body["events"]] == [1, 2, 3, 4, 5, 6]
    assert json_body["events"][1]["details"]["authorization"] == "[REDACTED]"

    # Live inline log endpoint.
    live = client.get("/api/v1/admin/infra/operations/op-log/logs/live?format=txt", headers=USER_A)
    assert live.status_code == 200
    assert "DHIRA infrastructure execution log" in live.text

    # Attachment downloads.
    download = client.get("/api/v1/admin/infra/operations/op-log/logs/json/download", headers=USER_A)
    assert download.status_code == 200
    assert download.headers["content-disposition"] == 'attachment; filename="op-log.json"'
    assert json.loads(download.content)["log_format"] == "json"
    assert client.get("/api/v1/admin/infra/operations/op-log/logs/xml/download", headers=USER_A).status_code == 400

    # Signed URL mode with a remote-capable storage backend, plus redirect and forced inline.
    store._backend = "tigris"
    link = client.get("/api/v1/admin/infra/operations/op-log/logs/log", headers=USER_A)
    assert link.status_code == 200
    link_json = link.json()
    assert link_json["mode"] == "signed_url"
    assert link_json["format"] == "log"
    assert link_json["url"].startswith("https://storage.example/")
    assert "expires=180" in link_json["url"]
    assert link_json["expires_at"] is not None
    assert link_json["filename"] == "op-log.log"
    redirect = client.get(
        "/api/v1/admin/infra/operations/op-log/logs/txt?redirect=true",
        headers=USER_A,
        follow_redirects=False,
    )
    assert redirect.status_code == 302
    assert redirect.headers["location"].startswith("https://storage.example/")
    inline = client.get(
        "/api/v1/admin/infra/operations/op-log/logs/txt?prefer_signed_url=false", headers=USER_A
    )
    assert inline.status_code == 200
    assert inline.headers["content-type"].startswith("text/plain")


def test_partial_upload_failure_is_preserved_and_retried(client, db, monkeypatch):
    store = MemoryStorage("local")
    store.fail_on_call = 2  # first format (.log) succeeds, second (.txt) fails
    settings = _admin_settings(client)
    monkeypatch.setattr(infra_logs, "get_storage", lambda: store)
    monkeypatch.setattr(infra_logs, "get_settings", lambda: settings)
    headers = _admin_token(monkeypatch)

    client.post(
        "/api/v1/infra/operations",
        headers=headers,
        json={"operation_id": "op-partial", "runner_id": "runner-p", "operation_type": "start"},
    )
    client.post(
        "/api/v1/infra/events",
        headers=headers,
        json={
            "operation_id": "op-partial",
            "runner_id": "runner-p",
            "events": [{"event_id": "p1", "status": "success", "message": "step ok"}],
        },
    )
    failed = client.post(
        "/api/v1/infra/operations/op-partial/complete",
        headers=headers,
        json={"status": "failed", "error": "upload interrupted"},
    )
    assert failed.status_code == 200
    result = failed.json()["log"]
    assert result["ok"] is False
    assert "simulated interrupted upload" in result["error"]

    row = infra_events.get_operation(db, "op-partial")
    db.refresh(row)
    assert row.log_error and "simulated interrupted upload" in row.log_error
    assert row.metadata_json.get("log_partial") is True
    assert "log" in row.metadata_json.get("log_keys", {})
    assert row.log_storage_key and row.log_storage_key.endswith("execution.log")
    # The first format survived as partial upload, and events remain queryable.
    stored_keys = set(row.metadata_json["log_keys"])
    assert stored_keys == {"log"}
    assert client.get("/api/v1/admin/infra/operations/op-partial", headers=USER_A).json()["operation"]["events_count"] == 1
    # Inline export still works while storage is broken/partial.
    inline = client.get(
        "/api/v1/admin/infra/operations/op-partial/logs/log?prefer_signed_url=false", headers=USER_A
    )
    assert inline.status_code == 200

    # Retry succeeds; partial marker clears and all three formats are complete.
    store.fail_on_call = None
    retry = client.post("/api/v1/admin/infra/operations/op-partial/flush", headers=USER_A)
    assert retry.status_code == 200
    row = infra_events.get_operation(db, "op-partial")
    db.refresh(row)
    assert row.log_error is None
    assert "log_partial" not in (row.metadata_json or {})
    assert set(row.metadata_json["log_keys"]) == {"log", "txt", "json"}
    assert row.log_line_count == 1


def test_setup_script_event_import_and_journald_like_lines(client, db, monkeypatch, tmp_path):
    settings = _admin_settings(client)
    store = MemoryStorage("local")
    monkeypatch.setattr(infra_logs, "get_storage", lambda: store)
    monkeypatch.setattr(infra_logs, "get_settings", lambda: settings)
    headers = _admin_token(monkeypatch)

    event_file = tmp_path / "infra-events.jsonl"
    lines = [
        "not json noise",
        '{"event_id":"script-1","event_type":"stage.started","stage":"setup","action":"setup","status":"running","message":"started"}',
        'DHIRA_EVENT {"event_type":"command.completed","stage":"setup","action":"pip install","status":"pass","exit_code":0,"message":"installed with ghp_'
        + "B" * 36
        + '","details":{"stdout":"ok","env":{"SUPABASE_SERVICE_ROLE_KEY":"leak"}}}',
        '[1,2,3]',
    ]
    event_file.write_text("\n".join(lines) + "\n", encoding="utf-8")

    imported = client.post(
        "/api/v1/infra/events/import",
        headers=headers,
        json={
            "runner_id": "runner-script",
            "operation_id": "op-script",
            "event_file": str(event_file),
            "operation_type": "deploy",
            "clear_file": True,
        },
    )
    assert imported.status_code == 200
    data = imported.json()
    assert data["accepted"] == 2
    assert event_file.read_text(encoding="utf-8") == ""
    rows = infra_events.list_events(db, "op-script")
    assert len(rows) == 2
    assert rows[0].runner_id == "runner-script"
    assert rows[0].operation_id == "op-script"
    assert rows[1].status == "success"  # script PASS normalized
    assert "ghp_" not in rows[1].message
    assert rows[1].details["env"]["SUPABASE_SERVICE_ROLE_KEY"] == "[REDACTED]"
    op = infra_events.get_operation(db, "op-script")
    assert op.trigger == "codespace-script"
    assert op.metadata_json["source"] == "setup-script"

    # Re-importing the identical payload must not duplicate events.
    event_file.write_text(lines[1] + "\n" + lines[2] + "\n", encoding="utf-8")
    reimported = client.post(
        "/api/v1/infra/events/import",
        headers=headers,
        json={"runner_id": "runner-script", "operation_id": "op-script", "event_file": str(event_file)},
    )
    assert reimported.json()["accepted"] == 0
    assert reimported.json()["duplicates"] == 2
    assert len(infra_events.list_events(db, "op-script")) == 2
    assert client.post(
        "/api/v1/infra/events/import", headers=headers, json={"runner_id": "r"}
    ).status_code == 400


# ---------------------------------------------------------------------------
# Shutdown safety and retention cleanup
# ---------------------------------------------------------------------------
def test_shutdown_refuses_active_work_then_succeeds_when_idle(client, db, monkeypatch):
    headers = _admin_token(monkeypatch)
    settings = _admin_settings(client)
    store = MemoryStorage("local")
    monkeypatch.setattr(infra_logs, "get_storage", lambda: store)
    monkeypatch.setattr(infra_logs, "get_settings", lambda: settings)
    infra_events.register_operation(db, "op-shutdown", "runner-s", status="running")
    with activity_state._lock:
        activity_state.active_agent_tasks = 1
        activity_state.idle_since = None
        activity_state.shutdown_requested = False
    refused = client.post("/api/v1/internal/shutdown", headers={**headers, "X-Operation-Id": "op-shutdown"})
    assert refused.status_code == 409
    assert activity_state.shutdown_requested is False
    rows = infra_events.list_events(db, "op-shutdown")
    assert rows[-1].event_type == "shutdown.backend"
    assert rows[-1].status == "failed"

    with activity_state._lock:
        activity_state.active_agent_tasks = 0
        activity_state.task_leases = []
        activity_state.active_http_requests = 0
        activity_state.running_executions = 0
        activity_state.background_operations = 0
        activity_state.pending_operations = 0
        activity_state.active_streams = 0
        activity_state.idle_since = (datetime.now(UTC) - timedelta(minutes=20)).isoformat()
    accepted = client.post("/api/v1/internal/shutdown", headers={**headers, "X-Operation-Id": "op-shutdown"})
    assert accepted.status_code == 200
    assert accepted.json()["ok"] is True
    assert activity_state.shutdown_requested is True
    rows = infra_events.list_events(db, "op-shutdown")
    assert rows[-1].status == "success"


def test_retention_prunes_old_terminal_ops_events_and_objects(client, db, monkeypatch):
    settings = _admin_settings(client, infra_event_retention_days=5, infra_log_retention_days=10)
    store = MemoryStorage("local")
    monkeypatch.setattr(infra_logs, "get_storage", lambda: store)
    monkeypatch.setattr(infra_logs, "get_settings", lambda: settings)
    now = datetime.now(UTC)
    old_completed = InfraOperation(
        id="op-old", runner_id="r-old", status="completed",
        started_at=now - timedelta(days=40), updated_at=now - timedelta(days=20),
        finished_at=now - timedelta(days=40),
    )
    older_events = InfraOperation(
        id="op-old-events", runner_id="r-older", status="completed",
        started_at=now - timedelta(days=40), updated_at=now - timedelta(days=1),
        finished_at=now - timedelta(days=40),
    )
    old_open = InfraOperation(
        id="op-old-open", runner_id="r-open", status="running",
        started_at=now - timedelta(days=40), updated_at=now - timedelta(days=40),
    )
    recent = InfraOperation(
        id="op-recent", runner_id="r-recent", status="completed",
        started_at=now - timedelta(days=1), updated_at=now - timedelta(days=1),
        finished_at=now - timedelta(days=1),
    )
    db.add_all([old_completed, older_events, old_open, recent])
    db.commit()
    infra_events.ingest_events(
        db, "op-old",
        [{"event_id": "old-1", "status": "success", "timestamp": (now - timedelta(days=40)).isoformat()}],
        commit=True,
    )
    infra_events.ingest_events(
        db, "op-old-events",
        [{"event_id": "old-2", "status": "success", "timestamp": (now - timedelta(days=40)).isoformat()}],
    )
    infra_events.ingest_events(
        db, "op-old-open",
        [{"event_id": "old-3", "status": "running", "timestamp": (now - timedelta(days=40)).isoformat()}],
    )
    infra_events.ingest_events(
        db, "op-recent",
        [{"event_id": "recent-1", "status": "success", "timestamp": now.isoformat()}],
    )
    for op_id in ("op-old", "op-old-events"):
        row = db.get(InfraOperation, op_id)
        infra_logs.flush_operation_log(db, row, storage=store, settings=settings)
    # Flushing updates updated_at; backdate it to represent old completed work.
    db.get(InfraOperation, "op-old").updated_at = now - timedelta(days=20)
    db.get(InfraOperation, "op-old-events").updated_at = now - timedelta(days=1)
    db.commit()

    result = infra_logs.prune_infra_history(db, settings=settings, storage=store, now=now)
    assert result["deleted_operations"] == 1
    assert result["deleted_objects"] == 3
    assert result["deleted_events"] == 2
    assert db.get(InfraOperation, "op-old") is None
    # Recent terminal operation keeps its row while stale events are pruned.
    assert db.get(InfraOperation, "op-old-events") is not None
    assert db.get(InfraOperation, "op-old-open") is not None
    assert db.get(InfraOperation, "op-recent") is not None
    # Old events of the old open operation are retained (live timeline preserved).
    remaining_ids = set(db.scalars(select(InfraExecutionEvent.id)).all())
    for pruned in ("old-1", "old-2"):
        assert pruned not in remaining_ids
    assert "old-3" in remaining_ids
    assert "recent-1" in remaining_ids


def test_migration_0016_defines_tables_indexes_and_rls():
    sql = (Path(__file__).resolve().parents[1] / "migrations" / "0016_infra_activity_logs.sql").read_text()
    for fragment in (
        "CREATE TABLE IF NOT EXISTS infra_operations",
        "CREATE TABLE IF NOT EXISTS infra_execution_events",
        "uq_infra_events_op_seq",
        "ix_infra_operations_runner_started",
        "ix_infra_events_operation_seq",
        "ENABLE ROW LEVEL SECURITY",
        "infra_operations_workspace_isolation",
        "infra_events_workspace_isolation",
        "ON DELETE CASCADE",
    ):
        assert fragment in sql
    # Model metadata matches the migration's key tables and columns.
    assert {"infra_operations", "infra_execution_events"} <= set(InfraOperation.metadata.tables)
    assert "log_storage_key" in InfraOperation.__table__.columns
    assert "sequence_number" in InfraExecutionEvent.__table__.columns
