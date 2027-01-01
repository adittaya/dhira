"""Admin-managed LLM provider registry, catalog and runtime model resolution."""
from __future__ import annotations

import asyncio
import logging
import re
import time
from datetime import UTC, datetime, timedelta
from typing import Any
from urllib.parse import urlparse

from sqlalchemy import select
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter, ModelAdapterError, build_adapter, fetch_remote_models
from ..adapters.mcp import SsrfBlocked, validate_endpoint
from ..audit import audit
from ..config import Settings
from ..errors import ApiError
from ..models import ModelEntry, ModelProvider, new_id
from ..schemas import (
    ModelAlert,
    ModelDefaultSet,
    ModelEntryCreate,
    ModelEntryOut,
    ModelEntryUpdate,
    ModelManagementOut,
    ModelProviderConfigure,
    ModelProviderOut,
    ModelTestResult,
)
from ..security import encrypt_secret
from .model_catalog import LOCAL_PROVIDERS, PRESETS, ProviderPreset, preset_for
from .platform_settings import get_json

_PROVIDER_SLUG = re.compile(r"^[a-z0-9][a-z0-9_-]{0,47}$")
_ALLOWED_CONFIG_KEYS = frozenset({"api_version", "extra_headers"})
log = logging.getLogger(__name__)


def _clean_config(raw: Any, preset: ProviderPreset | None) -> dict:
    result = dict((preset.default_config if preset else {}) or {})
    if isinstance(raw, dict):
        for key in _ALLOWED_CONFIG_KEYS:
            if key in raw:
                result[key] = raw[key]
    headers = result.get("extra_headers")
    if isinstance(headers, dict):
        result["extra_headers"] = {
            str(k): str(v) for k, v in headers.items()
            if isinstance(v, (str, int, float)) and len(str(v)) < 1000
        }
    else:
        result.pop("extra_headers", None)
    return result


def _row_dict(row: Any) -> dict:
    if isinstance(row, dict):
        return dict(row)
    return {
        "provider": row.provider, "display_name": row.display_name,
        "description": row.description, "protocol": row.protocol,
        "base_url": row.base_url, "encrypted_api_key": row.encrypted_api_key,
        "config": row.config, "enabled": row.enabled, "builtin": row.builtin,
        "health": row.health, "last_discovery_at": row.last_discovery_at,
        "last_discovery_error": row.last_discovery_error,
    }


def _credential_state(row: Any, settings: Settings) -> tuple[bool, str]:
    provider = str(_row_dict(row).get("provider", ""))
    stored = bool(_row_dict(row).get("encrypted_api_key"))
    if stored:
        return True, "stored"
    if provider == "nvidia" and settings.secret("NVIDIA_API_KEY"):
        return True, "environment"
    if provider in LOCAL_PROVIDERS and _row_dict(row).get("base_url"):
        return True, "not_required"
    return False, "none"


def _entry_out(row: ModelEntry) -> ModelEntryOut:
    return ModelEntryOut(
        id=row.id, provider=row.provider, model_id=row.model_id,
        display_name=row.display_name or row.model_id,
        context_window=row.context_window or 0,
        capabilities=row.capabilities or {}, pricing=row.pricing or {},
        enabled=row.enabled, is_default=row.is_default,
        available=row.available, last_seen_at=row.last_seen_at,
        unavailable_since=row.unavailable_since, source=row.source,
    )


def _entries(db: Session, provider: str) -> list[ModelEntry]:
    return list(db.scalars(
        select(ModelEntry).where(ModelEntry.provider == provider).order_by(ModelEntry.model_id)
    ).all())


def _provider_out(db: Session, row: ModelProvider, settings: Settings) -> ModelProviderOut:
    entries = _entries(db, row.provider)
    enabled = [entry for entry in entries if entry.enabled]
    available = [entry for entry in enabled if entry.available]
    default = (
        next((entry for entry in available if entry.is_default), None)
        or next((entry for entry in enabled if entry.is_default), None)
        or (available[0] if available else (enabled[0] if enabled else None))
    )
    credential, source = _credential_state(row, settings)
    config = _clean_config(row.config, preset_for(row.provider))
    return ModelProviderOut(
        provider=row.provider, display_name=row.display_name,
        description=row.description, protocol=row.protocol, base_url=row.base_url,
        default_model=default.model_id if default else "",
        credential_configured=credential, credential_source=source,
        enabled=row.enabled, builtin=row.builtin,
        model_count=len(entries), enabled_model_count=len(enabled),
        health=row.health, last_checked_at=row.last_checked_at,
        last_discovery_at=row.last_discovery_at,
        last_discovery_error=row.last_discovery_error, config=config,
        models=[_entry_out(entry) for entry in entries],
    )


def seed_model_providers(db: Session, settings: Settings) -> None:
    """Seed public provider descriptors only; no credential value is ever written.

    Uses bulk reads instead of per-provider/per-model queries: this is called at
    startup and on admin model views, and the old loop issued ~80 sequential
    round-trips (far too slow on hosted Postgres).
    """
    has_nvidia_key = bool(settings.secret("NVIDIA_API_KEY"))
    providers = {
        row.provider: row for row in db.scalars(select(ModelProvider)).all()
    }
    changed = False
    added_provider = False
    for preset in PRESETS:
        if preset.provider in providers:
            continue
        row = ModelProvider(
            provider=preset.provider, display_name=preset.display_name,
            description=preset.description, protocol=preset.protocol,
            base_url=preset.base_url, config=_clean_config(None, preset),
            enabled=preset.provider == "nvidia" and has_nvidia_key,
            builtin=True,
        )
        db.add(row)
        providers[preset.provider] = row
        changed = True
        added_provider = True
    if added_provider:
        # Flush parents before children so SQLite/Postgres FK checks pass.
        db.flush()

    existing_models = {
        (row[0], row[1])
        for row in db.execute(select(ModelEntry.provider, ModelEntry.model_id)).all()
    }
    for preset in PRESETS:
        for model_id in preset.models:
            if (preset.provider, model_id) in existing_models:
                continue
            is_default = (
                preset.provider == "nvidia" and has_nvidia_key
                and model_id == settings.nvidia_model
            )
            db.add(ModelEntry(
                id=new_id(), provider=preset.provider, model_id=model_id,
                display_name=model_id, source="preset", is_default=is_default,
                enabled=is_default,
            ))
            existing_models.add((preset.provider, model_id))
            changed = True
    if changed:
        db.commit()
    policy = get_json(db, "model_policy")
    if not policy:
        from ..models import PlatformSetting
        default_policy = {"provider": "nvidia", "model": settings.nvidia_model}
        db.add(PlatformSetting(key="model_policy", value=default_policy))
        db.commit()
        policy = default_policy
    if policy.get("provider") and policy.get("model"):
        active = db.scalar(
            select(ModelEntry).where(
                ModelEntry.provider == policy["provider"],
                ModelEntry.model_id == policy["model"],
            )
        )
        if active and not active.enabled:
            active.enabled = True
            active.is_default = True
            db.commit()

def _alerts(db: Session, policy: dict) -> list[ModelAlert]:
    alerts: list[ModelAlert] = []
    provider = str(policy.get("provider") or "")
    model = str(policy.get("model") or "")
    if not provider or not model:
        return alerts
    row = db.get(ModelProvider, provider)
    if not row:
        alerts.append(ModelAlert(
            level="error", provider=provider, model=model,
            message="The selected provider is no longer registered.",
        ))
        return alerts
    if not row.enabled:
        alerts.append(ModelAlert(
            level="error", provider=provider, model=model,
            message="The selected provider is disabled; agent runs will fail until it is enabled.",
        ))
    entry = db.scalar(
        select(ModelEntry).where(ModelEntry.provider == provider, ModelEntry.model_id == model)
    )
    if not entry:
        alerts.append(ModelAlert(
            level="error", provider=provider, model=model,
            message="The selected model is no longer in the catalog.",
        ))
    elif not entry.available:
        alerts.append(ModelAlert(
            level="warning", provider=provider, model=model,
            message="The selected model is not in the provider's latest model list.",
        ))
    elif row.last_discovery_error:
        alerts.append(ModelAlert(
            level="warning", provider=provider, model=model,
            message=f"The last automatic model scan failed: {row.last_discovery_error[:160]}",
        ))
    return alerts


def model_overview(db: Session, settings: Settings) -> ModelManagementOut:
    seed_model_providers(db, settings)
    rows = list(db.scalars(select(ModelProvider).order_by(ModelProvider.provider)).all())
    order = {preset.provider: index for index, preset in enumerate(PRESETS)}
    rows.sort(key=lambda row: (order.get(row.provider, 10_000), row.provider))
    policy = get_json(db, "model_policy")
    return ModelManagementOut(
        providers=[_provider_out(db, row, settings) for row in rows],
        default_provider=policy.get("provider"),
        default_model=policy.get("model"),
        alerts=_alerts(db, policy),
    )


def _require_provider(db: Session, provider: str) -> ModelProvider:
    row = db.get(ModelProvider, provider)
    if not row:
        raise ApiError(404, "provider_not_found", "Model provider is not registered")
    return row


def provider_out(db: Session, settings: Settings, provider: str) -> ModelProviderOut:
    return _provider_out(db, _require_provider(db, provider), settings)


def _validate_base_url(url: str, settings: Settings, provider: str) -> str:
    if not url:
        raise ApiError(400, "base_url_required", "This provider needs a base URL")
    parsed = urlparse(url)
    if parsed.username or parsed.password:
        raise ApiError(
            400, "invalid_model_endpoint", "Do not put credentials in the model base URL"
        )
    # A self-hosted/local model server can use HTTP only when its host is
    # explicitly allowlisted. Everything else keeps the strict MCP SSRF rules.
    allowlisted = (parsed.hostname or "").lower() in set(settings.mcp_egress_allowlist)
    if parsed.scheme == "http" and allowlisted:
        return url
    try:
        return validate_endpoint(url, settings)
    except SsrfBlocked as exc:
        message = str(exc).replace("MCP endpoint", "model endpoint")
        raise ApiError(400, "invalid_model_endpoint", message) from exc


def configure_provider(
    db: Session, settings: Settings, actor_id: str, provider: str, payload: ModelProviderConfigure,
) -> ModelProviderOut:
    preset = preset_for(provider)
    is_custom = preset is None
    if is_custom and not _PROVIDER_SLUG.match(provider):
        raise ApiError(400, "invalid_provider", "Provider key must be a lowercase slug")
    row = db.get(ModelProvider, provider)
    if row is None:
        row = ModelProvider(
            provider=provider, display_name=provider, description="Custom model provider",
            protocol="openai", builtin=False,
        )
        db.add(row)

    protocol = payload.protocol or (preset.protocol if preset else row.protocol)
    if protocol not in {"openai", "anthropic", "gemini"}:
        raise ApiError(400, "invalid_protocol", "Use openai, anthropic, gemini")
    if preset and payload.protocol and payload.protocol != preset.protocol:
        raise ApiError(400, "protocol_locked", f"{preset.display_name} uses the {preset.protocol} protocol")

    base_url = payload.base_url.strip() if payload.base_url is not None else row.base_url
    if payload.base_url is not None or not base_url:
        base_url = _validate_base_url(base_url, settings, provider)

    credential_changed = bool(payload.clear_api_key or payload.api_key)
    if payload.clear_api_key:
        row.encrypted_api_key = ""
    elif payload.api_key:
        row.encrypted_api_key = encrypt_secret(payload.api_key)
    if credential_changed or row.base_url != base_url or row.protocol != protocol:
        row.last_discovery_at = None
        row.last_discovery_error = ""

    row.protocol = protocol
    row.base_url = base_url
    row.config = _clean_config(payload.config if payload.config is not None else row.config, preset)
    if preset:
        row.display_name = preset.display_name
        row.description = preset.description
        row.builtin = True
    else:
        custom_name = payload.display_name.strip() if payload.display_name is not None else ""
        if custom_name:
            row.display_name = custom_name
        elif not row.display_name:
            row.display_name = provider
        row.description = row.description or "Custom model provider"
        row.builtin = False
    if payload.enabled is not None:
        row.enabled = payload.enabled

    requires_key = preset.requires_key if preset else False
    credential, _ = _credential_state(row, settings)
    if row.enabled and requires_key and not credential:
        raise ApiError(
            400, "api_key_required",
            "Add an API key before enabling this provider; the value is write-only.",
        )
    audit(
        db, action="model.provider_configured", actor_id=actor_id,
        resource_type="model_provider", resource_id=provider,
        metadata={"provider": provider, "enabled": row.enabled, "protocol": protocol}, commit=False,
    )
    db.commit()
    return _provider_out(db, row, settings)


def _as_utc(value: Any) -> datetime | None:
    if value is None:
        return None
    return value.replace(tzinfo=UTC) if value.tzinfo is None else value


async def _remote_model_names(row: Any, settings: Settings, provider: str) -> list[str]:
    preset = preset_for(provider)
    requires_key = preset.requires_key if preset else False
    fetch_row = {**_row_dict(row), "requires_key": requires_key}
    names = await fetch_remote_models(fetch_row, settings)
    if not names:
        raise ModelAdapterError("The provider returned no models")
    return names


def _discovery_error_message(exc: BaseException, timeout: float) -> str:
    if isinstance(exc, TimeoutError):
        return f"Model discovery timed out after {timeout:g}s"
    return str(exc)[:500]


def _mark_discovery_failure(
    db: Session, row: ModelProvider, provider: str, message: str, *, auto: bool,
) -> None:
    row.health = "unhealthy"
    row.last_discovery_at = datetime.now(UTC)
    row.last_discovery_error = message
    db.commit()
    if auto:
        log.warning("Automatic model scan failed for %s: %s", provider, message[:120])


def _apply_discovered_models(
    db: Session,
    actor_id: str,
    row: ModelProvider,
    provider: str,
    names: list[str],
    now: datetime,
    *,
    auto: bool,
) -> list[ModelEntryOut]:
    listed = set(names)
    existing = {entry.model_id: entry for entry in _entries(db, provider)}
    for entry in existing.values():
        if entry.model_id in listed:
            entry.available = True
            entry.last_seen_at = now
            entry.unavailable_since = None
        else:
            entry.available = False
            entry.unavailable_since = entry.unavailable_since or now

    for name in names:
        entry = existing.get(name)
        if not entry:
            entry = ModelEntry(
                id=new_id(), provider=provider, model_id=name, display_name=name,
                source="discovered", available=True, last_seen_at=now,
                enabled=False, is_default=False,
            )
            db.add(entry)
            existing[name] = entry
        elif entry.display_name in {"", entry.model_id}:
            entry.display_name = name

    row.health = "healthy"
    row.last_checked_at = now
    row.last_discovery_at = now
    row.last_discovery_error = ""
    audit(
        db, action="model.models_discovered", actor_id=actor_id,
        resource_type="model_provider", resource_id=provider,
        metadata={"provider": provider, "count": len(names), "automatic": auto}, commit=False,
    )
    db.commit()
    return [_entry_out(entry) for entry in _entries(db, provider)]


async def discover_provider_models(
    db: Session, settings: Settings, actor_id: str, provider: str, *, auto: bool = False,
) -> list[ModelEntryOut]:
    """Scan the provider's live /models list; stale entries are kept but flagged."""
    row = _require_provider(db, provider)
    now = datetime.now(UTC)
    timeout = settings.model_discovery_timeout_seconds
    try:
        names = await asyncio.wait_for(
            _remote_model_names(row, settings, provider), timeout=timeout,
        )
    except (ModelAdapterError, TimeoutError) as exc:
        message = _discovery_error_message(exc, timeout)
        _mark_discovery_failure(db, row, provider, message, auto=auto)
        if auto:
            return []
        raise ApiError(502, "model_discovery_failed", message) from exc

    return _apply_discovered_models(
        db, actor_id, row, provider, names, now, auto=auto,
    )


async def refresh_stale_providers(db: Session, settings: Settings) -> None:
    """Automatic catalog refresh, throttled per enabled provider."""
    now = datetime.now(UTC)
    interval = timedelta(seconds=settings.model_discovery_interval_seconds)
    rows = list(db.scalars(select(ModelProvider).where(ModelProvider.enabled.is_(True))).all())
    for row in rows:
        credential, _ = _credential_state(row, settings)
        if not credential:
            continue
        last = _as_utc(row.last_discovery_at)
        if last and now - last < interval:
            continue
        try:
            await discover_provider_models(db, settings, "system", row.provider, auto=True)
        except ApiError as exc:
            log.warning("Automatic model scan skipped for %s: %s", row.provider, exc.code)


async def rescan_all_providers(
    db: Session, settings: Settings, actor_id: str,
) -> tuple[int, list[dict[str, str]]]:
    """Rescan every enabled provider now; slow providers fail independently."""
    scanned = 0
    errors: list[dict[str, str]] = []
    rows = [
        row for row in db.scalars(
            select(ModelProvider).where(ModelProvider.enabled.is_(True))
        ).all()
        if _credential_state(row, settings)[0]
    ]
    timeout = settings.model_discovery_timeout_seconds

    async def fetch(row: ModelProvider) -> tuple[str, list[str], str]:
        try:
            names = await asyncio.wait_for(
                _remote_model_names(row, settings, row.provider), timeout=timeout,
            )
            return row.provider, names, ""
        except (ModelAdapterError, TimeoutError, ValueError, TypeError, AttributeError) as exc:
            return row.provider, [], _discovery_error_message(exc, timeout)

    fetched = await asyncio.gather(*(fetch(row) for row in rows))
    for row, (provider, names, error) in zip(rows, fetched):
        if error:
            _mark_discovery_failure(db, row, provider, error, auto=True)
            errors.append({"provider": provider, "message": error[:160]})
            continue
        try:
            _apply_discovered_models(
                db, actor_id, row, provider, names, datetime.now(UTC), auto=True,
            )
            scanned += 1
        except SQLAlchemyError as exc:
            db.rollback()
            message = f"{exc.__class__.__name__}: {exc}"[:500]
            _mark_discovery_failure(db, row, provider, message, auto=True)
            errors.append({"provider": provider, "message": message[:160]})
    return scanned, errors


def add_model_entry(
    db: Session, settings: Settings, actor_id: str, provider: str, payload: ModelEntryCreate,
) -> ModelEntryOut:
    _require_provider(db, provider)
    model_id = payload.model_id.strip()
    if not model_id:
        raise ApiError(400, "model_id_required", "A model ID is required")
    existing = db.scalar(
        select(ModelEntry).where(ModelEntry.provider == provider, ModelEntry.model_id == model_id)
    )
    if existing:
        return _entry_out(existing)
    entry = ModelEntry(
        id=new_id(), provider=provider, model_id=model_id,
        display_name=payload.display_name or model_id,
        context_window=payload.context_window or 0, source="manual",
        enabled=False, is_default=False,
    )
    db.add(entry)
    audit(
        db, action="model.entry_added", actor_id=actor_id, resource_type="model",
        resource_id=entry.id, metadata={"provider": provider, "model": model_id}, commit=False,
    )
    db.commit()
    return _entry_out(entry)


def update_model_entry(
    db: Session, settings: Settings, actor_id: str, model_id: str, payload: ModelEntryUpdate,
) -> ModelEntryOut:
    entry = db.get(ModelEntry, model_id)
    if not entry:
        raise ApiError(404, "model_not_found", "Model is not in the catalog")
    if payload.display_name is not None:
        entry.display_name = payload.display_name.strip()[:200]
    if payload.enabled is not None:
        if not payload.enabled and entry.enabled:
            policy = get_json(db, "model_policy")
            if policy.get("provider") == entry.provider and policy.get("model") == entry.model_id:
                raise ApiError(
                    409, "default_model_in_use",
                    "Choose another default before deactivating this model",
                )
        entry.enabled = payload.enabled
        if payload.enabled and not any(item.is_default for item in _entries(db, entry.provider)):
            entry.is_default = True
    if payload.is_default:
        for other in _entries(db, entry.provider):
            other.is_default = other.id == entry.id
        entry.enabled = True
    elif payload.is_default is False and entry.is_default:
        entry.is_default = False
    audit(
        db, action="model.entry_updated", actor_id=actor_id, resource_type="model",
        resource_id=entry.id,
        metadata={"provider": entry.provider, "model": entry.model_id, "enabled": entry.enabled},
        commit=False,
    )
    db.commit()
    return _entry_out(entry)


def delete_model_entry(db: Session, settings: Settings, actor_id: str, model_id: str) -> None:
    entry = db.get(ModelEntry, model_id)
    if not entry:
        raise ApiError(404, "model_not_found", "Model is not in the catalog")
    policy = get_json(db, "model_policy")
    if policy.get("provider") == entry.provider and policy.get("model") == entry.model_id:
        raise ApiError(409, "default_model_in_use", "Choose another default before deleting this model")
    audit(
        db, action="model.entry_deleted", actor_id=actor_id, resource_type="model",
        resource_id=entry.id, metadata={"provider": entry.provider}, commit=False,
    )
    db.delete(entry)
    db.commit()


def set_default_model(
    db: Session, settings: Settings, actor_id: str, payload: ModelDefaultSet,
) -> ModelManagementOut:
    provider = _require_provider(db, payload.provider)
    if not provider.enabled:
        raise ApiError(409, "provider_disabled", "Enable this provider before selecting it as default")
    entry = db.scalar(
        select(ModelEntry).where(
            ModelEntry.provider == payload.provider, ModelEntry.model_id == payload.model
        )
    )
    if not entry:
        raise ApiError(404, "model_not_found", "Model is not in the catalog")
    if provider.last_discovery_at and not entry.available:
        raise ApiError(
            409, "model_unavailable",
            "This model was not in the provider's latest model list; refresh or choose another.",
        )
    for other in _entries(db, entry.provider):
        other.is_default = other.id == entry.id
    entry.enabled = True
    from ..models import PlatformSetting
    row = db.get(PlatformSetting, "model_policy")
    if not row:
        row = PlatformSetting(key="model_policy")
        db.add(row)
    row.value = {"provider": provider.provider, "model": entry.model_id}
    audit(
        db, action="model.default_changed", actor_id=actor_id, resource_type="platform_setting",
        resource_id="model_policy",
        metadata={"provider": provider.provider, "model": entry.model_id}, commit=False,
    )
    db.commit()
    return model_overview(db, settings)


async def test_provider_model(
    db: Session, settings: Settings, actor_id: str, provider: str, model: str,
) -> ModelTestResult:
    row = _require_provider(db, provider)
    preset = preset_for(provider)
    requires_key = preset.requires_key if preset else False
    adapter = build_adapter(row, model, settings, requires_key)
    started = time.monotonic()
    try:
        completion = await adapter.complete([
            {"role": "user", "content": "Reply with the single word: ready"}
        ])
        result = ModelTestResult(
            provider=provider, model=model, ok=True,
            latency_ms=int((time.monotonic() - started) * 1000),
            content_preview=completion.content[:160],
        )
    except ModelAdapterError as exc:
        audit(
            db, action="model.test_failed", actor_id=actor_id, resource_type="model_provider",
            resource_id=provider, metadata={"provider": provider, "model": model}, commit=False,
        )
        db.commit()
        result = ModelTestResult(
            provider=provider, model=model, ok=False,
            latency_ms=int((time.monotonic() - started) * 1000),
            error=str(exc)[:500],
        )
    if result.ok:
        row.health = "healthy"
        row.last_checked_at = datetime.now(UTC)
        audit(
            db, action="model.test_passed", actor_id=actor_id, resource_type="model_provider",
            resource_id=provider, metadata={"provider": provider, "model": model}, commit=False,
        )
        db.commit()
    return result


def delete_provider(db: Session, settings: Settings, actor_id: str, provider: str) -> None:
    row = _require_provider(db, provider)
    if row.builtin:
        raise ApiError(400, "builtin_provider", "Built-in providers can be disabled but not deleted")
    policy = get_json(db, "model_policy")
    if policy.get("provider") == provider:
        from ..models import PlatformSetting
        setting = db.get(PlatformSetting, "model_policy")
        if setting:
            setting.value = {"provider": "nvidia", "model": settings.nvidia_model}
    audit(
        db, action="model.provider_deleted", actor_id=actor_id,
        resource_type="model_provider", resource_id=provider,
        metadata={"provider": provider}, commit=False,
    )
    db.delete(row)
    db.commit()


def activated_models(db: Session) -> list[dict[str, str]]:
    """Whitelisted provider/model choices activated by an admin for the chat composer."""
    order = {preset.provider: index for index, preset in enumerate(PRESETS)}
    rows = db.execute(
        select(ModelProvider, ModelEntry).where(
            ModelProvider.provider == ModelEntry.provider,
            ModelProvider.enabled.is_(True),
            ModelEntry.enabled.is_(True),
            ModelEntry.available.is_(True),
        )
    ).all()
    ordered = sorted(
        rows,
        key=lambda pair: (
            order.get(pair[0].provider, len(order)),
            pair[0].display_name or pair[0].provider,
            pair[1].model_id,
        ),
    )
    return [
        {
            "id": entry.id,
            "provider": provider.provider,
            "provider_display_name": provider.display_name or provider.provider,
            "model_id": entry.model_id,
            "display_name": entry.display_name or entry.model_id,
        }
        for provider, entry in ordered
    ]


def require_activated_model(db: Session, provider: str, model: str) -> dict[str, str]:
    for item in activated_models(db):
        if item["provider"] == provider and item["model_id"] == model:
            return item
    raise ApiError(
        400, "model_not_activated",
        f"Model '{model}' for provider '{provider}' is not activated",
    )


def runtime_model(
    db: Session, settings: Settings,
    provider: str | None = None, model: str | None = None,
) -> tuple[Any, str]:
    """Resolve an activated provider/model or the admin default for an agent run."""
    selection = bool(provider and model)
    if selection:
        require_activated_model(db, str(provider), str(model))
        provider, model = str(provider), str(model)
    else:
        policy = get_json(db, "model_policy")
        configured = bool(policy.get("provider") and policy.get("model"))
        provider = str(policy.get("provider") or "nvidia")
        model = str(policy.get("model") or settings.nvidia_model)
        if not configured:
            # Legacy env-only setup before the first admin selection.
            return {
                "provider": "nvidia", "display_name": "NVIDIA NIM", "protocol": "openai",
                "base_url": settings.nvidia_base_url, "encrypted_api_key": "", "config": {},
                "requires_key": True, "builtin": True,
            }, model

    row = db.get(ModelProvider, provider)
    if not row or not row.enabled:
        raise ApiError(409, "model_provider_disabled", f"Model provider '{provider}' is disabled")
    entry = db.scalar(
        select(ModelEntry).where(ModelEntry.provider == provider, ModelEntry.model_id == model)
    )
    if not entry or not entry.enabled:
        raise ApiError(409, "model_disabled", f"Model '{model}' is not enabled for {provider}")
    fetch_row = {**_row_dict(row), "requires_key": preset_for(provider).requires_key if preset_for(provider) else False}
    return fetch_row, model


def build_runtime_adapter(
    db: Session, settings: Settings,
    provider: str | None = None, model: str | None = None,
) -> ModelAdapter:
    row, model = runtime_model(db, settings, provider=provider, model=model)
    return build_adapter(row, model, settings, bool(_value(row, "requires_key", True)))


def _value(row: Any, name: str, default: Any = None) -> Any:
    if isinstance(row, dict):
        return row.get(name, default)
    return getattr(row, name, default)
