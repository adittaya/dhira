"""Infrastructure management endpoints for the Codespace backend.

These endpoints are used by the Cloudflare control plane to:

1. Register the dynamic BACKEND_BASE_URL after a Codespace starts.
2. Bootstrap and manage the short-lived BACKEND_AUTH_TOKEN.
3. Report structured activity for idle monitoring (15-minute shutdown policy).
4. Trigger graceful shutdown on idle or explicit stop.

Security:
- All routes require control-plane authentication: either the legacy
  ``Authorization: Bearer <ADMIN_TOKEN>`` (local/admin deployments) or an
  Ed25519-signed control assertion (``X-Control-Assertion``) issued by the
  Cloudflare control plane, enforced by the middleware in main.py and the
  ``verify_admin_token`` dependency below.
- These endpoints never touch Supabase, Tigris, AI provider, or MCP
  credentials. Only the temporary BACKEND_AUTH_TOKEN is managed here.
"""
from __future__ import annotations

from datetime import UTC, datetime
import time
from typing import Any

from fastapi import APIRouter, Depends, Query, Request
from sqlalchemy.orm import Session

from ..config import Settings, get_settings
from ..control_auth import require_control_auth
from ..db import get_db
from ..errors import ApiError
from ..services import infra_events, infra_logs
from ..services.activity import activity_state

router = APIRouter(prefix="/api/v1/infra", tags=["infra"])
internal_router = APIRouter(tags=["infra"])


async def verify_admin_token(request: Request) -> None:
    """Require control-plane authentication for this request.

    Delegates to ``control_auth.require_control_auth``: accepts a valid
    Ed25519 control assertion or the legacy ``Authorization: Bearer
    <ADMIN_TOKEN>``. Raises fastapi.HTTPException(401) otherwise.
    """
    await require_control_auth(request)


@router.post("/register")
def register_backend(
    request: Request,
    _: None = Depends(verify_admin_token),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Register the dynamic BACKEND_BASE_URL with the control plane.

    Called by the control plane after a Codespace becomes READY.
    The control plane stores this URL in KV and issues BACKEND_AUTH_TOKEN.

    Existing credentials (Supabase, Tigris, AI providers, MCP) are NOT
    touched by this endpoint.
    """
    backend_base_url = request.headers.get("x-backend-base-url")
    if not backend_base_url:
        raise ApiError(400, "missing_backend_url", "x-backend-base-url header required")

    # Store in activity state for reference (non-persistent, lost on restart)
    activity_state.registered_backend_url = backend_base_url
    activity_state.registered_at = datetime.now(UTC).isoformat()

    return {
        "ok": True,
        "backend_url": backend_base_url,
        "message": "Backend URL registered with control plane",
    }


@router.post("/token/activate")
def activate_backend_token(
    request: Request,
    body: dict[str, Any],
    _: None = Depends(verify_admin_token),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Activate (issue) the short-lived backend auth token.

    Admin token auth required. The token is stored in app state with an
    expiry of now + ttl_seconds (default from settings) and any prior
    revocation is cleared.

    Body: { "token": str, "ttl_seconds": int|null }
    """
    token = body.get("token") if isinstance(body, dict) else None
    if not token or not isinstance(token, str):
        raise ApiError(400, "missing_token", "token required in request body")

    ttl_raw = body.get("ttl_seconds") if isinstance(body, dict) else None
    ttl_seconds = settings.backend_auth_token_ttl_seconds
    if ttl_raw is not None:
        try:
            ttl_seconds = int(ttl_raw)
        except (TypeError, ValueError):
            raise ApiError(400, "invalid_ttl", "ttl_seconds must be an integer")
        if ttl_seconds <= 0:
            raise ApiError(400, "invalid_ttl", "ttl_seconds must be positive")

    now = time.time()
    request.app.state.active_backend_token = token
    request.app.state.token_expires_at = now + ttl_seconds
    request.app.state.token_revoked = False

    return {
        "ok": True,
        "token_expires_at": datetime.fromtimestamp(now + ttl_seconds, UTC).isoformat(),
    }


@router.post("/token/revoke")
def revoke_backend_token(
    request: Request,
    _: None = Depends(verify_admin_token),
) -> dict[str, Any]:
    """Revoke the active backend auth token."""
    request.app.state.token_revoked = True
    request.app.state.active_backend_token = None
    return {"ok": True}


@router.get("/token/status")
def backend_token_status(
    request: Request,
    _: None = Depends(verify_admin_token),
) -> dict[str, Any]:
    """Return the current backend auth token status."""
    expires_at = request.app.state.token_expires_at
    active = (
        bool(request.app.state.active_backend_token)
        and not request.app.state.token_revoked
        and (expires_at is None or time.time() <= expires_at)
    )
    return {
        "ok": True,
        "token_active": active,
        "token_expires_at": (
            datetime.fromtimestamp(expires_at, UTC).isoformat() if expires_at else None
        ),
        "token_revoked": bool(request.app.state.token_revoked),
    }


@router.get("/activity")
def get_activity(
    _: None = Depends(verify_admin_token),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Report structured activity for idle monitoring.

    The Cloudflare control plane polls this endpoint (5-minute interval) to
    determine if the Codespace is genuinely idle (>15 minutes) and should be
    shut down.

    A lack of logs does NOT mean idle — long-running agent tasks may work
    silently without producing logs. This endpoint reports actual activity.
    """
    state = activity_state.to_dict()
    is_idle, idle_minutes = activity_state.is_genuinely_idle()

    return {
        "ok": True,
        "backend_id": state.get("registered_backend_url", "unknown"),
        "started_at": state["started_at"],
        "active_http_requests": state["active_http_requests"],
        "active_agent_tasks": state["active_agent_tasks"],
        "background_operations": state["background_operations"],
        "running_executions": state["running_executions"],
        "task_leases": state["task_leases"],
        "heartbeats": state["heartbeats"],
        "last_meaningful_activity": state["last_meaningful_activity"],
        "pending_operations": state["pending_operations"],
        "active_streams": state["active_streams"],
        "recent_execution_status": state["recent_execution_status"],
        "idle_since": state["idle_since"],
        "idle_minutes": idle_minutes,
        "is_genuinely_idle": is_idle,
    }


@router.post("/activity/heartbeat")
def record_heartbeat(
    activity: dict[str, Any] | None = None,
    _: None = Depends(verify_admin_token),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Record a heartbeat from the backend to indicate liveness.

    Called by the backend or control plane to update activity state.
    A heartbeat timestamp is always recorded; any counters in the body
    are applied via the activity state tracker.
    """
    payload = dict(activity or {})
    beats = list(payload.get("heartbeats") or [])
    beats.append(datetime.now(UTC).isoformat())
    if len(beats) > 50:
        beats = beats[-50:]
    payload["heartbeats"] = beats

    activity_state.record_activity(payload)
    return {"ok": True}


# ---------------------------------------------------------------------------
# Persistent infrastructure activity + downloadable execution logs
# ---------------------------------------------------------------------------
@router.post("/operations")
def register_infra_operation(
    body: dict[str, Any],
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    """Create/update operation metadata from the control plane."""
    operation_id = str(body.get("operation_id") or body.get("id") or "").strip()
    runner_id = str(body.get("runner_id") or "").strip()
    if not operation_id or not runner_id:
        raise ApiError(400, "invalid_operation", "operation_id and runner_id are required")
    status = str(body.get("status") or "requested").strip().lower()
    allowed = {
        "requested", "accepted", "running", "retrying", "completed", "failed",
        "cancelled", "stopping", "stopped",
    }
    if status not in allowed:
        raise ApiError(400, "invalid_status", f"Unsupported operation status: {status}")
    row = infra_events.register_operation(
        db,
        operation_id=operation_id,
        runner_id=runner_id,
        operation_type=str(body.get("operation_type") or "provision"),
        workspace_id=body.get("workspace_id"),
        actor_id=body.get("actor_id"),
        trigger=str(body.get("trigger") or "api"),
        status=status,
        started_at=body.get("started_at"),
        metadata=body.get("metadata") if isinstance(body.get("metadata"), dict) else None,
    )
    db.commit()
    db.refresh(row)
    return {"ok": True, "operation": infra_events.serialize_operation(row)}


@router.post("/events")
def ingest_infra_events(
    body: dict[str, Any],
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    """Persist a batch of control-plane activity events (idempotent)."""
    raw_events = body.get("events")
    if not isinstance(raw_events, list):
        raise ApiError(400, "invalid_events", "events must be a list")
    operation_id = str(
        body.get("operation_id")
        or next(
            (item.get("operation_id") for item in raw_events if isinstance(item, dict) and item.get("operation_id")),
            "",
        )
    ).strip()
    if not operation_id:
        raise ApiError(400, "invalid_operation", "operation_id is required")

    def _flush(db_session: Session, row: infra_events.InfraOperation) -> None:
        infra_logs.flush_operation_log(db_session, row)

    result = infra_events.ingest_events(
        db,
        operation_id,
        raw_events,
        runner_id=body.get("runner_id"),
        workspace_id=body.get("workspace_id"),
        operation_type=body.get("operation_type"),
        trigger=body.get("trigger"),
        metadata=body.get("metadata") if isinstance(body.get("metadata"), dict) else None,
        flush_log_fn=_flush,
    )
    if body.get("flush_log"):
        row = infra_events.get_operation(db, operation_id)
        if row is not None:
            infra_logs.flush_operation_log(db, row)
            db.commit()
    return result


@router.post("/events/import")
def import_setup_script_events(
    body: dict[str, Any],
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Import structured progress events from real setup/start scripts."""
    runner_id = str(body.get("runner_id") or "").strip()
    operation_id = str(body.get("operation_id") or "").strip()
    if not runner_id or not operation_id:
        raise ApiError(400, "invalid_import", "runner_id and operation_id are required")
    return infra_logs.import_setup_events(
        db,
        runner_id=runner_id,
        operation_id=operation_id,
        event_file=body.get("event_file"),
        workspace_id=body.get("workspace_id"),
        operation_type=str(body.get("operation_type") or "deploy"),
        settings=settings,
        clear_file=bool(body.get("clear_file", False)),
    )


@router.post("/operations/{operation_id}/complete")
def complete_infra_operation(
    operation_id: str,
    body: dict[str, Any] | None = None,
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    payload = body or {}
    result = infra_logs.complete_operation(
        db,
        operation_id,
        status=str(payload.get("status") or "completed"),
        error=payload.get("error"),
        error_stage=payload.get("error_stage"),
        exit_code=payload.get("exit_code"),
        duration_ms=payload.get("duration_ms"),
        recovery_action=payload.get("recovery_action"),
        recovery_succeeded=payload.get("recovery_succeeded"),
        metadata=payload.get("metadata") if isinstance(payload.get("metadata"), dict) else None,
        settings=settings,
    )
    if not result.get("ok"):
        raise ApiError(404, "not_found", "Operation not found")
    return result


@router.post("/operations/{operation_id}/flush")
def flush_infra_operation_log(
    operation_id: str,
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    row = infra_events.get_operation(db, operation_id)
    if row is None:
        raise ApiError(404, "not_found", "Operation not found")
    result = infra_logs.flush_operation_log(db, row)
    db.commit()
    return result


@router.post("/logs/flush")
def flush_all_infra_logs(
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, int]:
    return infra_logs.flush_open_operations(db)


@router.get("/operations")
def list_infra_operations_control(
    runner_id: str | None = None,
    status: str | None = None,
    limit: int = Query(default=50, ge=1, le=200),
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    rows = infra_events.list_operations(db, runner_id=runner_id, status=status, limit=limit)
    return {"operations": [infra_events.serialize_operation(row) for row in rows]}


@router.get("/operations/{operation_id}")
def get_infra_operation_control(
    operation_id: str,
    after: int = 0,
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
) -> dict[str, Any]:
    row = infra_events.get_operation(db, operation_id)
    if row is None:
        raise ApiError(404, "not_found", "Operation not found")
    events = infra_events.list_events(db, operation_id, after=after)
    return {
        "operation": infra_events.serialize_operation(row),
        "events": [infra_events.serialize_event(event) for event in events],
    }


def _record_shutdown_event(
    request: Request,
    db: Session,
    *,
    status: str,
    message: str,
) -> None:
    """Append a shutdown lifecycle event to the control-plane operation, if provided."""
    operation_id = (request.headers.get("x-operation-id") or "").strip()
    if not operation_id:
        return
    row = infra_events.get_operation(db, operation_id)
    if row is None:
        return
    event = {
        "event_id": f"backend-shutdown-{datetime.now(UTC).strftime('%Y%m%d%H%M%S%f')}",
        "event_type": "shutdown.backend",
        "stage": "shutdown",
        "action": "flush logs and request graceful backend shutdown",
        "status": status,
        "message": message,
        "timestamp": datetime.now(UTC).isoformat(),
    }
    infra_events.ingest_events(
        db,
        operation_id,
        [event],
        runner_id=row.runner_id,
        workspace_id=row.workspace_id,
        flush_log_fn=lambda session, op: infra_logs.flush_operation_log(session, op),
    )


def _handle_shutdown_request(
    request: Request,
    db: Session,
    settings: Settings,
) -> dict[str, Any]:
    # Preserve logs durably before any stop/shutdown, even if shutdown is refused.
    flush_result = infra_logs.flush_open_operations(db, settings=settings)
    is_idle, _idle_minutes = activity_state.is_genuinely_idle()
    if not is_idle:
        _record_shutdown_event(
            request,
            db,
            status="failed",
            message="Shutdown refused: active agent tasks/streams/leases remain",
        )
        raise ApiError(
            409,
            "cannot_shutdown",
            "Cannot shutdown: active agent tasks/streams/leases remain",
        )
    _record_shutdown_event(
        request,
        db,
        status="success",
        message="Logs flushed; graceful backend shutdown requested",
    )
    activity_state.request_shutdown()
    return {
        "ok": True,
        "message": "Graceful shutdown initiated",
        "logs": flush_result,
        "note": "Control plane should revoke BACKEND_AUTH_TOKEN after this call",
    }


@router.post("/internal/shutdown")
def shutdown_backend(
    request: Request,
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Request graceful shutdown of the Codespace backend (alias path)."""
    return _handle_shutdown_request(request, db, settings)


@internal_router.post("/api/v1/internal/shutdown")
def shutdown_backend_public_path(
    request: Request,
    _: None = Depends(verify_admin_token),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict[str, Any]:
    """Documented shutdown path called by the Cloudflare control plane."""
    return _handle_shutdown_request(request, db, settings)
