"""Admin model registry: automatic scans, write-only keys and stale-model alerts."""
from __future__ import annotations

import asyncio

from sqlalchemy import select

from app.config import Settings, get_settings
from app.models import ModelEntry, ModelProvider
from app.providers import get_model_adapter

from .conftest import USER_A

TEST_SECRET = "local-test-only-secret-value"


def _admin(client) -> Settings:
    settings = Settings(
        admin_allowed_emails=frozenset({"dev@example.local"}),
        nvidia_model="meta/llama-3.3-70b-instruct",
    )
    client.app.dependency_overrides[get_settings] = lambda: settings
    return settings


def _clear(client) -> None:
    client.app.dependency_overrides.pop(get_settings, None)


async def _fake_models(row, settings):
    names = getattr(_fake_models, "names", ["gpt-4.1", "gpt-4.1-mini"])
    return list(names)


def test_overview_lists_popular_providers_and_custom(client, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    _admin(client)
    try:
        body = client.get("/api/v1/admin/models", headers=USER_A).json()
        providers = {row["provider"]: row for row in body["providers"]}
        assert {
            "nvidia", "openai", "anthropic", "google", "groq", "mistral",
            "deepseek", "xai", "openrouter", "azure_openai", "ollama", "custom",
        }.issubset(providers)
        assert body["default_provider"] == "nvidia"
        assert body["default_model"] == "meta/llama-3.3-70b-instruct"
        assert any(row["model_id"] == "meta/llama-3.3-70b-instruct"
                   for row in providers["nvidia"]["models"])
    finally:
        _clear(client)


def test_overview_does_not_run_provider_scans(client, monkeypatch) -> None:
    called: list[bool] = []

    async def _forbidden_refresh(db, settings):
        called.append(True)

    monkeypatch.setattr(
        "app.services.model_management.refresh_stale_providers", _forbidden_refresh,
    )
    _admin(client)
    try:
        body = client.get("/api/v1/admin/models", headers=USER_A).json()
        assert called == []
        assert body["providers"]
    finally:
        _clear(client)


def test_configure_auto_scans_and_never_returns_key(client, db, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    _admin(client)
    try:
        response = client.put(
            "/api/v1/admin/models/providers/openai", headers=USER_A,
            json={"api_key": TEST_SECRET, "enabled": True},
        )
        assert response.status_code == 200
        body = response.json()
        assert body["credential_configured"] is True
        assert body["last_discovery_at"] is not None
        assert body["model_count"] >= 2
        assert body["enabled_model_count"] == 0
        assert TEST_SECRET not in response.text

        row = db.get(ModelProvider, "openai")
        assert row.encrypted_api_key
        assert row.encrypted_api_key != TEST_SECRET
        names = set(db.scalars(
            select(ModelEntry.model_id).where(ModelEntry.provider == "openai")
        ).all())
        assert {"gpt-4.1", "gpt-4.1-mini"}.issubset(names)

        overview = client.get("/api/v1/admin/models", headers=USER_A)
        assert TEST_SECRET not in overview.text
    finally:
        _clear(client)


def test_unavailable_preselected_model_is_flagged(client, db, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    _fake_models.names = ["gpt-4.1"]
    _admin(client)
    try:
        configured = client.put(
            "/api/v1/admin/models/providers/openai", headers=USER_A,
            json={"api_key": TEST_SECRET, "enabled": True},
        )
        assert configured.status_code == 200
        chosen = client.post(
            "/api/v1/admin/models/default", headers=USER_A,
            json={"provider": "openai", "model": "gpt-4.1"},
        )
        assert chosen.status_code == 200, chosen.text

        # Provider later removes the model from its live list.
        _fake_models.names = ["gpt-4.1-mini"]
        db.get(ModelProvider, "openai").last_discovery_at = None
        db.commit()
        body = client.get(
            "/api/v1/admin/models?refresh=true", headers=USER_A,
        ).json()

        provider = next(
            row for row in body["providers"] if row["provider"] == "openai"
        )
        assert provider["last_discovery_at"] is not None
        model_rows = db.scalars(
            select(ModelEntry).where(ModelEntry.provider == "openai")
        ).all()
        removed = next(row for row in model_rows if row.model_id == "gpt-4.1")
        assert removed.available is False
        assert removed.unavailable_since is not None
        assert body["default_model"] == "gpt-4.1"
        assert any(
            alert["level"] == "warning" and alert["model"] == "gpt-4.1"
            and "latest model list" in alert["message"]
            for alert in body["alerts"]
        )
    finally:
        _fake_models.names = ["gpt-4.1", "gpt-4.1-mini"]
        _clear(client)


def test_local_http_endpoints_require_explicit_allowlist(client, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    settings = _admin(client)
    settings.environment = "production"
    settings.mcp_egress_allowlist = ("127.0.0.1",)
    try:
        allowed = client.put(
            "/api/v1/admin/models/providers/local-allowed", headers=USER_A,
            json={"base_url": "http://127.0.0.1:11434/v1", "enabled": True},
        )
        assert allowed.status_code == 200, allowed.text

        blocked = client.put(
            "/api/v1/admin/models/providers/local-blocked", headers=USER_A,
            json={"base_url": "http://192.168.1.50:11434/v1", "enabled": True},
        )
        assert blocked.status_code == 400
        assert blocked.json()["error"]["code"] == "invalid_model_endpoint"
    finally:
        _clear(client)


def test_rescan_endpoint_forces_catalog_refresh_before_selection(client, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    _fake_models.names = ["gpt-4.1"]
    _admin(client)
    try:
        configured = client.put(
            "/api/v1/admin/models/providers/openai", headers=USER_A,
            json={"api_key": TEST_SECRET, "enabled": True},
        )
        assert configured.status_code == 200

        _fake_models.names = ["gpt-4.1", "gpt-4.1-mini", "gpt-5"]
        rescanned = client.post(
            "/api/v1/admin/models/rescan", headers=USER_A, json={}
        )
        assert rescanned.status_code == 200, rescanned.text
        body = rescanned.json()
        assert body["rescanned"] >= 1
        assert body["rescan_errors"] == []
        openai = next(
            row for row in body["providers"] if row["provider"] == "openai"
        )
        assert "gpt-5" in [model["model_id"] for model in openai["models"]]
        assert TEST_SECRET not in rescanned.text
    finally:
        _fake_models.names = ["gpt-4.1", "gpt-4.1-mini"]
        _clear(client)


def test_rescan_is_bounded_when_a_provider_hangs(client, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    settings = _admin(client)
    settings.model_discovery_timeout_seconds = 0.05
    try:
        for provider in ("openai", "google"):
            configured = client.put(
                f"/api/v1/admin/models/providers/{provider}", headers=USER_A,
                json={"api_key": TEST_SECRET, "enabled": True},
            )
            assert configured.status_code == 200, configured.text

        async def _slow_google(row, settings):
            if row.get("provider") == "google":
                await asyncio.sleep(0.5)
            return ["scan-model"]

        monkeypatch.setattr(
            "app.services.model_management.fetch_remote_models", _slow_google,
        )
        rescanned = client.post(
            "/api/v1/admin/models/rescan", headers=USER_A, json={}
        )
        assert rescanned.status_code == 200, rescanned.text
        body = rescanned.json()
        assert body["rescanned"] >= 1
        assert any(
            error["provider"] == "google" and "timed out" in error["message"]
            for error in body["rescan_errors"]
        )
    finally:
        _clear(client)


def test_runtime_resolves_custom_provider_and_model(client, db, monkeypatch) -> None:
    monkeypatch.setattr(
        "app.services.model_management.fetch_remote_models",
        lambda row, settings: _fake_models(row, settings),
    )
    _fake_models.names = ["custom-model"]
    settings = _admin(client)
    try:
        configured = client.put(
            "/api/v1/admin/models/providers/custom", headers=USER_A,
            json={"base_url": "https://api.openai.com/v1", "enabled": True},
        )
        assert configured.status_code == 200, configured.text
        chosen = client.post(
            "/api/v1/admin/models/default", headers=USER_A,
            json={"provider": "custom", "model": "custom-model"},
        )
        assert chosen.status_code == 200, chosen.text

        adapter = get_model_adapter(db, settings)
        assert adapter.provider == "custom"
        assert adapter.model == "custom-model"
        assert adapter.protocol == "openai"
    finally:
        _fake_models.names = ["gpt-4.1", "gpt-4.1-mini"]
        _clear(client)


def test_custom_provider_supports_display_name(client, monkeypatch) -> None:
    monkeypatch.setattr("app.services.model_management.fetch_remote_models", _fake_models)
    _admin(client)
    try:
        created = client.put(
            "/api/v1/admin/models/providers/agentmesh",
            headers=USER_A,
            json={
                "display_name": "AgentMesh",
                "base_url": "https://api.openai.com/v1",
                "protocol": "openai",
                "enabled": True,
            },
        )
        assert created.status_code == 200, created.text
        assert created.json()["provider"] == "agentmesh"
        assert created.json()["display_name"] == "AgentMesh"

        # Updating enabled without resending display_name preserves the custom display name.
        toggled = client.put(
            "/api/v1/admin/models/providers/agentmesh",
            headers=USER_A,
            json={"enabled": False},
        )
        assert toggled.status_code == 200, toggled.text
        assert toggled.json()["display_name"] == "AgentMesh"
    finally:
        _clear(client)
