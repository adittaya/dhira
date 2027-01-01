"""Short-window upload cleanup and live Supabase Storage usage."""
from __future__ import annotations

import logging
import re
from datetime import UTC, datetime, timedelta

import httpx
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..adapters.storage import StorageError, get_storage
from ..audit import audit
from ..config import Settings
from ..models import SkillFile, UploadedFile, utcnow
from .platform_settings import effective_quota_bytes, effective_retention_days

log = logging.getLogger(__name__)

TRACKED_BUCKETS = ("skill-bundles",)
GB = 1024**3

# Supabase publishes these plan quotas; the live plan is detected through the
# Management API, not injected from a local default.
PLAN_QUOTA_BYTES = {"free": GB, "pro": 100 * GB, "team": 100 * GB}
FREE_FILE_SIZE_LIMIT = 50 * 1024 * 1024


def expires_at(row: UploadedFile, settings: Settings, retention_days: int | None = None) -> datetime | None:
    """Return the expiry moment, or None when retention is set to never (0)."""
    days = settings.upload_retention_days if retention_days is None else retention_days
    if days == 0:
        return None
    created = row.created_at
    if created.tzinfo is None:
        created = created.replace(tzinfo=UTC)
    return created + timedelta(days=days)


def prune_expired_uploads(db: Session, settings: Settings, now: datetime | None = None) -> dict:
    """Delete storage objects past the retention window and mark their rows purged.

    One failed object never aborts the sweep; it stays active and is retried on the
    next scheduler tick. Called from the existing scheduler (one runner only).
    """
    retention_days = effective_retention_days(db, settings)
    if retention_days == 0:
        audit(
            db, action="upload.retention_skipped", resource_type="uploaded_file",
            resource_id="retention", metadata={"retention_days": 0}, commit=False,
        )
        db.commit()
        return {"deleted": 0, "failed": 0, "retention_days": 0}
    moment = now or datetime.now(UTC)
    cutoff = moment - timedelta(days=retention_days)
    rows = db.scalars(
        select(UploadedFile).where(
            UploadedFile.status == "active",
            UploadedFile.created_at < cutoff.replace(tzinfo=None),
        )
    ).all()
    deleted = 0
    failed = 0
    storage = get_storage()
    for row in rows:
        try:
            storage.delete(row.storage_key)
        except StorageError as exc:
            failed += 1
            log.warning("Upload retention deletion failed for %s: %s", row.id, exc)
            continue
        row.status = "purged"
        deleted += 1
    audit(
        db, action="upload.retention_pruned", resource_type="uploaded_file",
        resource_id="retention", metadata={"deleted": deleted, "failed": failed},
    )
    db.commit()
    return {"deleted": deleted, "failed": failed, "retention_days": retention_days}


def _supabase_usage(settings: Settings) -> dict:
    """Sum object sizes through the Storage list API. No values are logged."""
    key = settings.secret("SUPABASE_SERVICE_ROLE_KEY")
    if not key:
        return {"available": False, "bytes": 0, "objects": 0}
    total = 0
    objects = 0
    headers = {"Authorization": f"Bearer {key}", "apikey": key}
    try:
        with httpx.Client(
            base_url=settings.supabase_url.rstrip("/") + "/storage/v1",
            headers=headers, timeout=10,
        ) as client:
            for bucket in (settings.upload_bucket, *TRACKED_BUCKETS):
                offset = 0
                while offset < 20_000:
                    response = client.post(
                        f"/object/list/{bucket}",
                        json={"prefix": "", "limit": 1000, "offset": offset},
                    )
                    if response.status_code >= 400:
                        break
                    rows = response.json()
                    if not isinstance(rows, list) or not rows:
                        break
                    for item in rows:
                        meta = item.get("metadata") or {}
                        size = meta.get("size", item.get("size", 0))
                        if isinstance(size, (int, float)):
                            total += int(size)
                        objects += 1
                    if len(rows) < 1000:
                        break
                    offset += 1000
    except (httpx.HTTPError, ValueError) as exc:
        log.warning("Supabase Storage usage unavailable: %s", type(exc).__name__)
        return {"available": False, "bytes": 0, "objects": 0}
    return {"available": True, "bytes": total, "objects": objects}


def detect_plan_quota(settings: Settings) -> dict:
    """Read the live Supabase plan's included file-storage quota.

    The Management API does not expose a total storage-quota field. It does
    expose the organization plan and the project's live `fileSizeLimit`; the
    documented Supabase plan limits are then used to resolve the included GB.
    Nothing is read from a hardcoded admin default when the API is reachable.
    """
    unavailable = {
        "available": False, "quota_bytes": 0, "plan": None, "source": "unavailable",
    }
    token = settings.secret("SUPABASE_ACCESS_TOKEN")
    match = re.search(r"https://([a-z0-9]+)\.supabase\.co", settings.supabase_url)
    if not token or not match:
        return unavailable
    project_ref = match.group(1)
    headers = {"Authorization": f"Bearer {token}", "Accept": "application/json"}
    try:
        with httpx.Client(
            base_url="https://api.supabase.com/v1", headers=headers, timeout=8,
        ) as client:
            plan: str | None = None
            source = "supabase_organization"
            project = client.get(f"/projects/{project_ref}")
            if project.status_code == 200:
                data = project.json()
                slug = data.get("organization_slug") or data.get("organization_id")
                if slug:
                    org = client.get(f"/organizations/{slug}")
                    if org.status_code == 200:
                        plan = (org.json().get("plan") or "").lower() or None
            if plan not in PLAN_QUOTA_BYTES:
                config = client.get(f"/projects/{project_ref}/config/storage")
                if config.status_code == 200:
                    limit = config.json().get("fileSizeLimit")
                    if isinstance(limit, (int, float)):
                        if limit <= FREE_FILE_SIZE_LIMIT:
                            plan = "free"
                        elif limit >= 100 * GB:
                            plan = "pro"
                    source = "supabase_storage_config"
            if plan in PLAN_QUOTA_BYTES:
                return {
                    "available": True,
                    "quota_bytes": PLAN_QUOTA_BYTES[plan],
                    "plan": plan,
                    "source": source,
                }
    except (httpx.HTTPError, ValueError) as exc:
        log.warning("Supabase plan quota unavailable: %s", type(exc).__name__)
    return unavailable


def storage_status(db: Session, settings: Settings) -> dict:
    retention_days = effective_retention_days(db, settings)
    detected = detect_plan_quota(settings)
    quota_bytes = detected["quota_bytes"] if detected["available"] else effective_quota_bytes(db, settings)
    active = db.scalars(
        select(UploadedFile).where(UploadedFile.status == "active")
    ).all()
    moment = utcnow()
    tracked_bytes = sum(row.size for row in active) + int(
        db.scalar(select(func.coalesce(func.sum(SkillFile.size), 0))) or 0
    )
    remote = _supabase_usage(settings)
    used_bytes = remote["bytes"] if remote["available"] else tracked_bytes
    expired = 0 if retention_days == 0 else sum(
        1 for row in active
        if (expires_at(row, settings, retention_days) or moment) <= moment
    )
    return {
        "bucket": settings.upload_bucket,
        "retention_days": retention_days,
        "quota_bytes": quota_bytes,
        "plan": detected["plan"],
        "quota_source": detected["source"],
        "quota_detected": detected["available"],
        "used_bytes": used_bytes,
        "free_bytes": max(quota_bytes - used_bytes, 0),
        "used_percent": round(used_bytes / quota_bytes * 100, 2),
        "usage_source": "supabase" if remote["available"] else "tracked",
        "active_files": len(active),
        "expired_files": expired,
        "purged_files": int(db.scalar(
            select(func.count()).select_from(UploadedFile).where(UploadedFile.status == "purged")
        ) or 0),
    }
