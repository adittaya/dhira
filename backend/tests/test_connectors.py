"""Connector OAuth callback contract: frontend-consumable status without tokens."""
from __future__ import annotations

import time
from urllib.parse import parse_qs, urlparse

from sqlalchemy import select

from app.config import Settings, get_settings
from app.models import ConnectorAccount
from app.routers import connectors

from .conftest import USER_A

PROVIDER = "google_drive"


class FakeGoogleAdapter:
    def exchange_code(self, code: str, redirect_uri: str) -> dict:
        assert code == "valid-code"
        assert redirect_uri.endswith(f"/connectors/{PROVIDER}/callback")
        return {"access_token": "secret-access-token"}

    def profile_subject(self, token: str) -> str:
        assert token == "secret-access-token"
        return "google-subject"


def _settings() -> Settings:
    return Settings(
        frontend_url="https://app.example.test/",
        oauth_callback_base_url="https://api.example.test/api/v1",
        dev_auth_enabled=True,
        secrets={"MCP_SECRET_ENCRYPTION_KEY": "connector-state-key"},
    )


def _state(settings: Settings, workspace_id: str) -> str:
    return connectors._sign({
        "provider": PROVIDER,
        "workspace_id": workspace_id,
        "user_id": "user-a",
        "exp": time.time() + 600,
        "nonce": "test-nonce",
    }, settings)


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _fragment(location: str) -> dict[str, list[str]]:
    parsed = urlparse(location)
    assert parsed.path == "/app/"
    return parse_qs(parsed.fragment)


def test_success_redirect_uses_connector_status_fragment_without_tokens(client, db, monkeypatch) -> None:
    settings = _settings()
    client.app.dependency_overrides[get_settings] = lambda: settings
    monkeypatch.setattr(connectors, "GoogleAdapter", lambda _settings: FakeGoogleAdapter())
    try:
        ws = _workspace(client)
        state = _state(settings, ws["id"])
        response = client.get(
            f"/api/v1/connectors/{PROVIDER}/callback",
            params={"code": "valid-code", "state": state},
            follow_redirects=False,
        )
        assert response.status_code in (302, 307)
        location = response.headers["location"]
        assert location.startswith("https://app.example.test/app/#")
        assert _fragment(location) == {"connector": [PROVIDER], "status": ["connected"]}
        assert "secret-access-token" not in location
        assert "access_token" not in location

        account = db.scalar(
            select(ConnectorAccount).where(ConnectorAccount.provider == PROVIDER)
        )
        assert account is not None
        assert account.status == "connected"
        assert account.encrypted_token_ref
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_invalid_state_redirects_error_without_connecting(client, db) -> None:
    settings = _settings()
    client.app.dependency_overrides[get_settings] = lambda: settings
    try:
        _workspace(client)
        response = client.get(
            f"/api/v1/connectors/{PROVIDER}/callback",
            params={"code": "valid-code", "state": "bad-state"},
            follow_redirects=False,
        )
        assert response.status_code in (302, 307)
        assert _fragment(response.headers["location"]) == {
            "connector": [PROVIDER], "status": ["error"]
        }
        assert db.scalars(select(ConnectorAccount)).all() == []
    finally:
        client.app.dependency_overrides.pop(get_settings, None)
