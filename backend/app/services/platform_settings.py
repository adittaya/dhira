"""Admin-editable platform values. Environment values are only the defaults."""
from __future__ import annotations

from sqlalchemy.orm import Session

from ..audit import audit
from ..config import Settings
from ..errors import ApiError
from ..models import PlatformSetting


def get_json(db: Session, key: str, default: dict | None = None) -> dict:
    row = db.get(PlatformSetting, key)
    return dict(row.value) if row and isinstance(row.value, dict) else dict(default or {})


def set_json(db: Session, key: str, value: dict) -> dict:
    row = db.get(PlatformSetting, key)
    if not row:
        row = PlatformSetting(key=key)
        db.add(row)
    row.value = dict(value)
    db.commit()
    return dict(row.value)


def effective_retention_days(db: Session, settings: Settings) -> int:
    """Return the retention window in days; 0 means keep uploads forever."""
    return int(get_json(db, "storage_policy").get("retention_days", settings.upload_retention_days))


def effective_quota_bytes(db: Session, settings: Settings) -> int:
    return int(get_json(db, "storage_policy").get("quota_bytes", settings.storage_quota_bytes))


def update_storage_policy(
    db: Session,
    settings: Settings,
    actor_id: str,
    retention_days: int | None,
    quota_bytes: int | None,
) -> dict:
    policy = get_json(db, "storage_policy")
    if retention_days is not None:
        if not 0 <= retention_days <= 3650:
            raise ApiError(400, "invalid_retention", "Retention must be 0 (never) or 1-3650 days")
        policy["retention_days"] = retention_days
    if quota_bytes is not None:
        if not 1024 * 1024 <= quota_bytes <= 10 * 1024**4:
            raise ApiError(400, "invalid_quota", "Quota must be between 1 MB and 10 TB")
        policy["quota_bytes"] = quota_bytes
    row = db.get(PlatformSetting, "storage_policy")
    if not row:
        row = PlatformSetting(key="storage_policy")
        db.add(row)
    row.value = policy
    audit(
        db, action="platform.storage_policy_updated", actor_id=actor_id,
        resource_type="platform_setting", resource_id="storage_policy",
        metadata={"retention_days": policy.get("retention_days", settings.upload_retention_days)},
        commit=False,
    )
    db.commit()
    return {
        "retention_days": effective_retention_days(db, settings),
        "quota_bytes": effective_quota_bytes(db, settings),
    }
