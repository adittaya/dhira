"""Private persistent execution logs for infrastructure operations.

Canonical metadata and redacted events live in Supabase PostgreSQL. Rendered
``.log``, ``.txt`` and structured ``.json`` exports are flushed in batches to
private object storage (Tigris when configured, local adapter in development)
and exposed through admin-only endpoints or short-lived signed URLs.
"""
from __future__ import annotations

import hashlib
import json
import logging
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

from sqlalchemy import delete, select
from sqlalchemy.orm import Session

from ..adapters.storage import StorageError, get_storage
from ..config import Settings, get_settings
from ..models import InfraExecutionEvent, InfraOperation, utcnow
from .infra_events import (
    get_operation,
    ingest_events,
    iso,
    list_events,
    sanitize_text,
    sanitize_value,
    serialize_event,
    serialize_operation,
)

log = logging.getLogger(__name__)

STATUS_LABEL = {
    "success": "PASS",
    "failed": "FAIL",
    "retrying": "RETRY",
    "running": "INFO",
    "pending": "INFO",
    "skipped": "INFO",
    "info": "INFO",
    "warn": "WARN",
}
TERMINAL_OPERATION_STATUSES = {"completed", "failed", "cancelled"}


def _settings(settings: Settings | None = None) -> Settings:
    return settings or get_settings()


def _bucket(settings: Settings) -> str:
    return settings.infra_log_bucket or "infra-logs"


def _log_keys(operation: InfraOperation, settings: Settings) -> dict[str, str]:
    meta = operation.metadata_json or {}
    keys = meta.get("log_keys") if isinstance(meta, dict) else None
    if isinstance(keys, dict) and all(fmt in keys for fmt in ("log", "txt", "json")):
        return {fmt: str(keys[fmt]) for fmt in ("log", "txt", "json")}
    bucket = _bucket(settings)
    safe_runner = sanitize_text(operation.runner_id, 80).replace("/", "_") or "runner"
    safe_op = sanitize_text(operation.id, 80).replace("/", "_") or "operation"
    prefix = f"{bucket}/{safe_runner}/{safe_op}"
    return {
        "log": f"{prefix}/execution.log",
        "txt": f"{prefix}/execution.txt",
        "json": f"{prefix}/execution.json",
    }


def _format_details(details: Any) -> str:
    if not details:
        return ""
    try:
        return json.dumps(details, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    except (TypeError, ValueError):
        return json.dumps(sanitize_value(details), ensure_ascii=False, sort_keys=True)


def _line_for_event(event: InfraExecutionEvent, *, detailed: bool) -> str:
    label = STATUS_LABEL.get(event.status, event.status.upper())
    timestamp = event.timestamp.isoformat() if event.timestamp else iso(utcnow())
    stage = event.stage or event.event_type or "operation"
    action = event.action or event.event_type or "event"
    parts = [f"{timestamp} [{label}] [{stage}] {action}"]
    if event.message:
        parts.append(f"- {sanitize_text(event.message, 8000)}")
    extras: list[str] = []
    if event.exit_code is not None:
        extras.append(f"exit_code={event.exit_code}")
    if event.duration_ms is not None:
        extras.append(f"duration_ms={event.duration_ms}")
    if event.retry_attempt is not None:
        extras.append(f"retry_attempt={event.retry_attempt}")
    if extras:
        parts.append("(" + " ".join(extras) + ")")
    line = " ".join(parts)
    if detailed and event.details:
        line += f" details={_format_details(event.details)}"
    return line


def render_log(
    operation: InfraOperation,
    events: list[InfraExecutionEvent],
    fmt: str = "log",
    settings: Settings | None = None,
) -> tuple[bytes, str, str]:
    """Render an operation log. Returns ``(bytes, media_type, filename)``."""
    fmt = (fmt or "log").lower()
    if fmt == "json":
        payload = {
            "operation": serialize_operation(operation),
            "events": [serialize_event(event) for event in events],
            "exported_at": iso(utcnow()),
            "log_format": "json",
        }
        data = json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")
        return data, "application/json", f"{operation.id}.json"

    detailed = fmt == "log"
    header_lines = [
        f"DHIRA infrastructure execution log",
        f"operation_id: {operation.id}",
        f"runner_id: {operation.runner_id}",
        f"operation_type: {operation.operation_type}",
        f"status: {operation.status}",
        f"workspace_id: {operation.workspace_id or '-'}",
        f"started_at: {iso(operation.started_at)}",
        f"finished_at: {iso(operation.finished_at) or '-'}",
        f"total_duration_ms: {operation.duration_ms if operation.duration_ms is not None else '-'}",
        f"exit_code: {operation.exit_code if operation.exit_code is not None else '-'}",
        f"retry_count: {operation.retry_count}",
    ]
    if operation.error:
        header_lines.append(f"error_stage: {operation.error_stage or '-'}")
        header_lines.append(f"error: {sanitize_text(operation.error, 4000)}")
    if operation.recovery_action:
        header_lines.append(
            f"recovery: {sanitize_text(operation.recovery_action, 2000)} "
            f"(succeeded={operation.recovery_succeeded})"
        )
    body = [_line_for_event(event, detailed=detailed) for event in events]
    if fmt == "txt":
        text = "\n".join(header_lines + ["", *body]) + "\n"
        return (
            text.encode("utf-8"),
            "text/plain; charset=utf-8",
            f"{operation.id}.txt",
        )
    text = "\n".join(header_lines + ["", *body]) + "\n"
    return (
        text.encode("utf-8"),
        "text/plain; charset=utf-8",
        f"{operation.id}.log",
    )


def _all_events(db: Session, operation_id: str, max_events: int = 20000) -> list[InfraExecutionEvent]:
    """Fetch all events for an operation by paging through sequence numbers."""
    collected: list[InfraExecutionEvent] = []
    cursor = 0
    while len(collected) < max_events:
        page = list_events(db, operation_id, after=cursor, limit=1000)
        if not page:
            break
        collected.extend(page)
        cursor = max(cursor, page[-1].sequence_number)
        if len(page) < 1000:
            break
    return collected


def operation_events(db: Session, operation_id: str) -> list[InfraExecutionEvent]:
    """Return all persisted events for an operation in sequence order."""
    return _all_events(db, operation_id)


def flush_operation_log(
    db: Session,
    operation: InfraOperation,
    storage: Any | None = None,
    settings: Settings | None = None,
    force: bool = False,
) -> dict[str, Any]:
    """Render and persist all three log formats to private storage.

    Failures are recorded on the operation (``log_error``) and never discard
    event metadata; the DB events remain downloadable until a retry succeeds.
    Partial uploads are tracked in metadata and retried transparently.
    """
    cfg = _settings(settings)
    try:
        store = storage if storage is not None else get_storage()
    except Exception as exc:  # noqa: BLE001
        operation.log_error = f"storage_unavailable:{exc.__class__.__name__}"
        db.flush()
        return {"ok": False, "error": operation.log_error}
    events = _all_events(db, operation.id)
    keys = _log_keys(operation, cfg)
    meta = dict(operation.metadata_json or {})
    existing_keys = meta.get("log_keys") if isinstance(meta.get("log_keys"), dict) else {}
    stored_keys: dict[str, str] = {str(k): str(v) for k, v in existing_keys.items()}
    sizes: dict[str, int] = {
        str(k): int(v) for k, v in (meta.get("log_sizes") or {}).items()
        if isinstance(v, (int, float))
    } if isinstance(meta.get("log_sizes"), dict) else {}
    try:
        for fmt in ("log", "txt", "json"):
            data, media_type, _filename = render_log(operation, events, fmt, cfg)
            stored_keys[fmt] = store.put(
                _bucket(cfg),
                keys[fmt].split(f"{_bucket(cfg)}/", 1)[-1],
                data,
                content_type=media_type,
            )
            sizes[fmt] = len(data)
    except Exception as exc:  # noqa: BLE001
        operation.log_error = sanitize_text(str(exc) or exc.__class__.__name__, 500)
        meta["log_keys"] = stored_keys
        meta["log_sizes"] = sizes
        meta["log_partial"] = True
        operation.metadata_json = meta
        if "log" in stored_keys:
            operation.log_storage_key = stored_keys["log"]
            operation.log_bytes = sizes.get("log", operation.log_bytes or 0)
        operation.updated_at = utcnow()
        db.flush()
        return {"ok": False, "error": operation.log_error, "keys": stored_keys}
    meta["log_keys"] = stored_keys
    meta["log_sizes"] = sizes
    meta.pop("log_partial", None)
    meta["log_formats"] = sorted(stored_keys)
    operation.metadata_json = meta
    operation.log_storage_key = stored_keys["log"]
    operation.log_bytes = sizes.get("log", 0)
    operation.log_line_count = len(events)
    operation.log_flushed_at = utcnow()
    operation.log_error = None
    operation.updated_at = utcnow()
    db.flush()
    return {"ok": True, "keys": stored_keys, "bytes": sizes}


def complete_operation(
    db: Session,
    operation: InfraOperation | str,
    *,
    status: str = "completed",
    error: str | None = None,
    error_stage: str | None = None,
    exit_code: int | None = None,
    duration_ms: int | None = None,
    recovery_action: str | None = None,
    recovery_succeeded: bool | None = None,
    metadata: dict[str, Any] | None = None,
    storage: Any | None = None,
    settings: Settings | None = None,
) -> dict[str, Any]:
    row = get_operation(db, operation) if isinstance(operation, str) else operation
    if row is None:
        return {"ok": False, "error": "operation_not_found"}
    now = utcnow()
    row.status = status
    if status in TERMINAL_OPERATION_STATUSES:
        row.finished_at = row.finished_at or now
        if duration_ms is not None:
            row.duration_ms = duration_ms
        elif row.duration_ms is None and row.started_at:
            started = row.started_at
            if started.tzinfo is None:
                started = started.replace(tzinfo=UTC)
            finished = row.finished_at
            if finished.tzinfo is None:
                finished = finished.replace(tzinfo=UTC)
            row.duration_ms = max(0, int((finished - started).total_seconds() * 1000))
    if error is not None:
        row.error = sanitize_text(error, 4000)
    if error_stage is not None:
        row.error_stage = error_stage
    if exit_code is not None:
        row.exit_code = exit_code
    if recovery_action is not None:
        row.recovery_action = sanitize_text(recovery_action, 2000)
    if recovery_succeeded is not None:
        row.recovery_succeeded = recovery_succeeded
    if metadata:
        merged = dict(row.metadata_json or {})
        merged.update(sanitize_value(metadata))
        row.metadata_json = merged
    row.updated_at = now
    flush_result = flush_operation_log(db, row, storage=storage, settings=settings)
    db.commit()
    db.refresh(row)
    return {
        "ok": True,
        "operation": serialize_operation(row),
        "log": flush_result,
    }


def export_operation_log(
    db: Session,
    operation: InfraOperation,
    fmt: str = "log",
    *,
    storage: Any | None = None,
    settings: Settings | None = None,
    prefer_signed_url: bool = True,
) -> dict[str, Any]:
    """Return an expiring signed URL (remote storage) or log bytes."""
    fmt = (fmt or "log").lower()
    if fmt not in {"log", "txt", "json"}:
        fmt = "log"
    cfg = _settings(settings)
    keys = _log_keys(operation, cfg)
    key = keys.get(fmt)
    stale = (
        not operation.log_flushed_at
        or bool(operation.log_error)
        or int(operation.log_line_count or 0) < int(operation.events_count or 0)
        or int(operation.events_count or 0) == 0
    )
    if stale:
        flush_operation_log(db, operation, storage=storage, settings=cfg)
        db.commit()
        db.refresh(operation)
        keys = _log_keys(operation, cfg)
        key = keys.get(fmt)
    if prefer_signed_url:
        try:
            store = storage if storage is not None else get_storage()
            if key and getattr(store, "backend", "local") in {"tigris", "supabase"}:
                url = store.signed_url(
                    key, expires_in=cfg.infra_log_signed_url_ttl_seconds
                )
                return {
                    "mode": "signed_url",
                    "url": url,
                    "expires_at": iso(
                        utcnow()
                        + timedelta(seconds=cfg.infra_log_signed_url_ttl_seconds)
                    ),
                    "fmt": fmt,
                    "filename": f"{operation.id}.{fmt}",
                }
        except StorageError:
            pass
    events = _all_events(db, operation.id)
    data, media_type, filename = render_log(operation, events, fmt, cfg)
    return {
        "mode": "inline",
        "content": data,
        "media_type": media_type,
        "filename": filename,
        "fmt": fmt,
    }


def _read_setup_event_file(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    rows: list[dict[str, Any]] = []
    try:
        raw_lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []
    for line in raw_lines[-4000:]:
        line = line.strip()
        if not line:
            continue
        if line.startswith("DHIRA_EVENT "):
            line = line[len("DHIRA_EVENT ") :]
        if not line.startswith("{"):
            continue
        try:
            item = json.loads(line)
        except (ValueError, TypeError):
            continue
        if isinstance(item, dict):
            rows.append(item)
    return rows


def import_setup_events(
    db: Session,
    *,
    runner_id: str,
    operation_id: str,
    event_file: str | Path | None = None,
    workspace_id: str | None = None,
    operation_type: str = "deploy",
    storage: Any | None = None,
    settings: Settings | None = None,
    clear_file: bool = False,
) -> dict[str, Any]:
    """Import structured JSONL progress emitted by real setup/startup scripts.

    Local files are transport only; imported events become durable DB rows and
    logs are flushed to private object storage.
    """
    cfg = _settings(settings)
    path = Path(event_file or cfg.infra_setup_event_file)
    raw_events = _read_setup_event_file(path)
    rewritten: list[dict[str, Any]] = []
    for index, raw in enumerate(raw_events):
        event = dict(raw)
        event["runner_id"] = runner_id
        event["operation_id"] = operation_id
        if workspace_id is not None:
            event["workspace_id"] = workspace_id
        if not event.get("event_id"):
            digest = hashlib.sha256(
                f"{operation_id}:{index}:{json.dumps(raw, sort_keys=True)}".encode()
            ).hexdigest()[:32]
            event["event_id"] = f"setup-{digest}"
        event.setdefault("event_type", "setup.event")
        rewritten.append(event)
    if not rewritten:
        return {
            "ok": True,
            "operation_id": operation_id,
            "accepted": 0,
            "duplicates": 0,
            "message": "No setup events found",
        }

    def _flush(db_session: Session, row: InfraOperation) -> None:
        flush_operation_log(db_session, row, storage=storage, settings=cfg)

    result = ingest_events(
        db,
        operation_id,
        rewritten,
        runner_id=runner_id,
        workspace_id=workspace_id,
        operation_type=operation_type,
        trigger="codespace-script",
        metadata={"source": "setup-script", "event_file_imported": True},
        flush_log_fn=_flush,
    )
    if clear_file:
        try:
            path.write_text("", encoding="utf-8")
        except OSError:
            pass
    return result


def flush_open_operations(
    db: Session,
    *,
    storage: Any | None = None,
    settings: Settings | None = None,
    limit: int = 50,
) -> dict[str, int]:
    """Flush logs for open or not-yet-flushed operations (e.g. before shutdown)."""
    cfg = _settings(settings)
    rows = list(
        db.scalars(
            select(InfraOperation)
            .where(
                (InfraOperation.log_flushed_at.is_(None))
                | (InfraOperation.log_error.is_not(None))
                | (InfraOperation.log_line_count < InfraOperation.events_count)
                | (InfraOperation.status.notin_(list(TERMINAL_OPERATION_STATUSES)))
            )
            .order_by(InfraOperation.updated_at.desc())
            .limit(limit)
        ).all()
    )
    flushed = 0
    failed = 0
    for row in rows:
        result = flush_operation_log(db, row, storage=storage, settings=cfg)
        if result.get("ok"):
            flushed += 1
        else:
            failed += 1
    db.commit()
    return {"flushed": flushed, "failed": failed}


def prune_infra_history(
    db: Session,
    settings: Settings | None = None,
    storage: Any | None = None,
    now: datetime | None = None,
) -> dict[str, int]:
    """Retention cleanup: prune old events and old operation rows/log files."""
    cfg = _settings(settings)
    moment = now or utcnow()
    event_cutoff = moment - timedelta(days=cfg.infra_event_retention_days)
    log_cutoff = moment - timedelta(days=cfg.infra_log_retention_days)
    deleted_events = 0
    deleted_operations = 0
    deleted_objects = 0

    # Delete events older than the shorter retention window, but never strip
    # the live timeline of an operation that has not reached terminal state.
    open_ops = select(InfraOperation.id).where(
        InfraOperation.status.notin_(list(TERMINAL_OPERATION_STATUSES))
    )
    result = db.execute(
        delete(InfraExecutionEvent).where(
            InfraExecutionEvent.timestamp < event_cutoff,
            InfraExecutionEvent.operation_id.notin_(open_ops),
        )
    )
    deleted_events += int(result.rowcount or 0)

    old_ops = list(
        db.scalars(
            select(InfraOperation).where(
                InfraOperation.updated_at < log_cutoff,
                InfraOperation.status.in_(list(TERMINAL_OPERATION_STATUSES)),
            )
        ).all()
    )
    old_op_ids = [op.id for op in old_ops]
    for op in old_ops:
        keys = _log_keys(op, cfg)
        metadata_keys = (op.metadata_json or {}).get("log_keys")
        candidates = set(keys.values())
        if isinstance(metadata_keys, dict):
            candidates.update(str(value) for value in metadata_keys.values())
        if op.log_storage_key:
            candidates.add(op.log_storage_key)
        try:
            store = storage if storage is not None else get_storage()
            for key in candidates:
                try:
                    store.delete(key)
                    deleted_objects += 1
                except Exception:  # noqa: BLE001 - missing objects are fine
                    continue
        except Exception:  # noqa: BLE001
            log.warning("Log retention cleanup storage unavailable for %s", op.id)
        db.delete(op)
        deleted_operations += 1
    if old_op_ids:
        # Remove any events not already pruned above. PostgreSQL also cascades,
        # but SQLite test databases do not enable foreign keys by default.
        db.flush()
        db.execute(
            delete(InfraExecutionEvent).where(
                InfraExecutionEvent.operation_id.in_(old_op_ids)
            )
        )
    db.commit()
    return {
        "deleted_events": deleted_events,
        "deleted_operations": deleted_operations,
        "deleted_objects": deleted_objects,
    }
