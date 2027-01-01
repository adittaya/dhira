"""Admin-only infrastructure activity timeline and downloadable execution logs.

Every route requires an allowlisted Google/verified-email administrator via
``require_google_admin`` and the workspace access check applies when an
operation is workspace-scoped. No credential values are ever returned.
"""
from __future__ import annotations

import asyncio
import json
from datetime import datetime

from fastapi import APIRouter, Depends, Query, Request
from fastapi.responses import RedirectResponse, Response, StreamingResponse
from sqlalchemy.orm import Session

from ..auth import UserContext
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, require_google_admin
from ..errors import ApiError
from ..models import InfraOperation
from ..services import infra_events, infra_logs

router = APIRouter(prefix="/api/v1/admin/infra", tags=["admin-infra"])


def _operation_or_404(db: Session, operation_id: str) -> InfraOperation:
    row = infra_events.get_operation(db, operation_id)
    if row is None:
        raise ApiError(404, "not_found", "Infrastructure operation not found")
    return row


def _authorize_operation(
    db: Session, user: UserContext, operation: InfraOperation
) -> None:
    if operation.workspace_id:
        assert_workspace_access(db, user.id, operation.workspace_id)


def _parse_optional_datetime(value: str | None) -> datetime | None:
    if not value or not value.strip():
        return None
    return infra_events.parse_timestamp(value)


def _operation_payload(operation: InfraOperation) -> dict:
    data = infra_events.serialize_operation(operation)
    base = f"/api/v1/admin/infra/operations/{operation.id}"
    data["downloads"] = {
        fmt: f"{base}/logs/{fmt}/download" for fmt in ("log", "txt", "json")
    }
    data["signed_url_endpoint"] = f"{base}/logs/log"
    data["live_log_endpoint"] = f"{base}/logs/live"
    data["events_endpoint"] = f"{base}/events"
    data["events_stream_endpoint"] = f"{base}/events/stream"
    return data


@router.get("/operations")
def list_operations(
    runner_id: str | None = None,
    operation_id: str | None = None,
    status: str | None = None,
    operation_type: str | None = None,
    workspace_id: str | None = None,
    date_from: str | None = None,
    date_to: str | None = None,
    limit: int = Query(default=50, ge=1, le=200),
    offset: int = Query(default=0, ge=0),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> dict:
    if workspace_id:
        assert_workspace_access(db, user.id, workspace_id)
    rows = infra_events.list_operations(
        db,
        runner_id=runner_id,
        workspace_id=workspace_id,
        status=status,
        operation_type=operation_type,
        date_from=_parse_optional_datetime(date_from),
        date_to=_parse_optional_datetime(date_to),
        limit=limit,
        offset=offset,
    )
    if operation_id:
        rows = [row for row in rows if row.id == operation_id]
    visible: list[InfraOperation] = []
    for row in rows:
        try:
            _authorize_operation(db, user, row)
        except ApiError:
            continue
        visible.append(row)
    return {
        "ok": True,
        "operations": [_operation_payload(row) for row in visible],
        "filters": {
            "runner_id": runner_id,
            "operation_id": operation_id,
            "status": status,
            "operation_type": operation_type,
            "workspace_id": workspace_id,
            "date_from": date_from,
            "date_to": date_to,
        },
    }


@router.get("/operations/{operation_id}")
def get_operation(
    operation_id: str,
    after: int = Query(default=0, ge=0),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> dict:
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    events = infra_events.list_events(db, operation_id, after=after, limit=1000)
    return {
        "ok": True,
        "operation": _operation_payload(row),
        "events": [infra_events.serialize_event(event) for event in events],
        "next_after": events[-1].sequence_number if events else after,
    }


@router.post("/operations/{operation_id}/flush")
def flush_operation_log(
    operation_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> dict:
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    result = infra_logs.flush_operation_log(db, row)
    db.commit()
    return result


@router.get("/operations/{operation_id}/events")
def get_operation_events(
    operation_id: str,
    after: int = Query(default=0, ge=0),
    limit: int = Query(default=500, ge=1, le=1000),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> dict:
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    events = infra_events.list_events(db, operation_id, after=after, limit=limit)
    return {
        "ok": True,
        "operation_id": operation_id,
        "events": [infra_events.serialize_event(event) for event in events],
        "next_after": events[-1].sequence_number if events else after,
    }


@router.get("/operations/{operation_id}/events/stream")
async def stream_operation_events(
    operation_id: str,
    request: Request,
    after: int = Query(default=0, ge=0),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> StreamingResponse:
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    try:
        last_event_id = int(request.headers.get("Last-Event-ID") or 0)
    except ValueError:
        last_event_id = 0
    start_after = max(after, last_event_id)

    async def generator():
        cursor = start_after
        idle_polls = 0
        for index in range(1200):
            db.expire_all()
            if await request.is_disconnected():
                return
            rows = infra_events.list_events(db, operation_id, after=cursor, limit=200)
            for event in rows:
                cursor = max(cursor, event.sequence_number)
                yield infra_events.event_sse_chunk(infra_events.serialize_event(event))
                idle_polls = 0
            current = infra_events.get_operation(db, operation_id)
            if current is None:
                yield "event: stream.end\ndata: {}\n\n"
                return
            if current.status in {"completed", "failed", "cancelled"} and not rows:
                # All events are drained; let the client observe stream.end.
                yield "event: stream.end\ndata: {}\n\n"
                return
            if index and index % 20 == 0:
                yield ": keepalive\n\n"
            idle_polls += 1
            await asyncio.sleep(0.5)

    return StreamingResponse(
        generator(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


@router.get("/operations/{operation_id}/logs/live")
def live_operation_log(
    operation_id: str,
    format: str = Query(default="log", pattern="^(log|txt|json)$"),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> Response:
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    events = infra_logs.operation_events(db, operation_id)
    data, media_type, filename = infra_logs.render_log(row, events, format)
    return Response(
        content=data,
        media_type=media_type,
        headers={"Content-Disposition": f'inline; filename="{filename}"'},
    )


@router.get("/operations/{operation_id}/logs/{fmt}")
def get_operation_log_link(
    operation_id: str,
    fmt: str,
    redirect: bool = False,
    prefer_signed_url: bool = True,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> Response:
    if fmt not in {"log", "txt", "json"}:
        raise ApiError(400, "invalid_format", "format must be log, txt or json")
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    result = infra_logs.export_operation_log(
        db,
        row,
        fmt,
        settings=settings,
        prefer_signed_url=prefer_signed_url,
    )
    if result.get("mode") == "signed_url":
        if redirect:
            return RedirectResponse(result["url"], status_code=302)
        return Response(
            content=json.dumps(
                {
                    "ok": True,
                    "mode": "signed_url",
                    "format": fmt,
                    "url": result["url"],
                    "expires_at": result.get("expires_at"),
                    "filename": result.get("filename"),
                }
            ),
            media_type="application/json",
        )
    data = result.get("content") or b""
    return Response(
        content=data,
        media_type=result.get("media_type") or "text/plain",
        headers={
            "Content-Disposition": f'attachment; filename="{result.get("filename") or operation_id + "." + fmt}"'
        },
    )


@router.get("/operations/{operation_id}/logs/{fmt}/download")
def download_operation_log(
    operation_id: str,
    fmt: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> Response:
    if fmt not in {"log", "txt", "json"}:
        raise ApiError(400, "invalid_format", "format must be log, txt or json")
    row = _operation_or_404(db, operation_id)
    _authorize_operation(db, user, row)
    result = infra_logs.export_operation_log(
        db,
        row,
        fmt,
        settings=settings,
        prefer_signed_url=False,
    )
    return Response(
        content=result.get("content") or b"",
        media_type=result.get("media_type") or "text/plain",
        headers={
            "Content-Disposition": f'attachment; filename="{result.get("filename") or operation_id + "." + fmt}"'
        },
    )
