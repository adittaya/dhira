"""Admin GitHub repository-account configuration proxy tests.

The backend proxies the Cloudflare control plane so the Flutter admin panel can
configure a private GitHub repository and a dedicated repository-admin account.
Tokens are write-only, never persisted/logged/returned, and the admin account is
flagged as non-deployable by the control plane.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest
from sqlalchemy import select

from app import config
from app.config import Settings, get_settings
from app.models import AuditEvent

from .conftest import USER_A

ADMIN_EMAIL = "dev@example.local"
CONTROL_PLANE = "https://control.example.test"
ADMIN_TOKEN = "cp-admin-token-test-value"
GITHUB_TOKEN = "ghp_writeOnlyTestToken1234567890"


class FakeResponse:
    def __init__(self, status_code: int = 200, body: object = None) -> None:
        self.status_code = status_code
        self._body = body

    def json(self) -> object:
        if isinstance(self._body, Exception):
            raise self._body
        return self._body


class FakeClient:
    calls: list[dict] = []
    response: FakeResponse = FakeResponse(200, {})

    def __init__(self, *args, **kwargs) -> None:
        pass

    def __enter__(self):
        return self

    def __exit__(self, *args) -> bool:
        return False

    def request(self, method, url, headers=None, json=None):
        FakeClient.calls.append(
            {
                "method": method,
                "url": url,
                "headers": dict(headers or {}),
                "json": json,
            }
        )
        return FakeClient.response


@pytest.fixture(autouse=True)
def isolated_state(client, monkeypatch):
    from app.main import app

    app.state.active_backend_token = None
    app.state.token_expires_at = None
    app.state.token_revoked = False
    app.state.admin_token = None
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    FakeClient.calls = []
    FakeClient.response = FakeResponse(200, {})
    yield
    app.state.active_backend_token = None
    app.state.token_expires_at = None
    app.state.token_revoked = False
    app.state.admin_token = None


def _admin_settings(client, **overrides) -> Settings:
    values = {
        "admin_allowed_emails": frozenset({ADMIN_EMAIL}),
        "admin_token": ADMIN_TOKEN,
        "control_plane_url": CONTROL_PLANE,
        **overrides,
    }
    settings = Settings(**values)
    client.app.dependency_overrides[get_settings] = lambda: settings
    return settings


def _public_config(**overrides) -> dict:
    return {
        "configured": True,
        "source": "admin",
        "admin_login": "repo-admin",
        "email": "owner@example.com",
        "repository": "octo/private-repo",
        "repository_private": True,
        "repository_default_branch": "main",
        "repository_html_url": "https://github.com/octo/private-repo",
        "repository_permissions": {"admin": True, "push": True},
        "token_configured": True,
        "token_write_only": True,
        "validated_at": "2026-01-01T00:00:00Z",
        "created_at": "2026-01-01T00:00:00Z",
        "updated_at": "2026-01-01T00:00:00Z",
        "deploy_accounts_configured": 2,
        "admin_account_cannot_deploy": True,
        **overrides,
    }


def test_admin_github_config_requires_control_plane_settings(client):
    _admin_settings(client, admin_token="", control_plane_url="")
    resp = client.get("/api/v1/admin/infra/github/config", headers=USER_A)
    assert resp.status_code == 503
    assert resp.json()["error"]["code"] == "control_plane_not_configured"


def test_admin_github_config_requires_admin_identity(client):
    _admin_settings(client)
    from app.auth import UserContext, get_current_user

    client.app.dependency_overrides[get_current_user] = lambda: UserContext(
        id="u-other", email="other@example.com", provider="google", email_verified=True
    )
    try:
        resp = client.get("/api/v1/admin/infra/github/config", headers=USER_A)
        assert resp.status_code == 403
        assert resp.json()["error"]["code"] == "admin_forbidden"
    finally:
        client.app.dependency_overrides.pop(get_current_user, None)


def test_get_github_config_proxies_and_filters_redacted_fields(client, monkeypatch):
    _admin_settings(client)
    upstream_config = _public_config()
    # Simulate a buggy upstream that includes secret material; backend must filter it.
    upstream_config["token"] = GITHUB_TOKEN
    upstream_config["token_encrypted"] = {"ciphertext": "secret-ciphertext"}
    FakeClient.response = FakeResponse(200, {"ok": True, "config": upstream_config})
    monkeypatch.setattr("app.routers.infra_admin.httpx.Client", FakeClient)

    resp = client.get("/api/v1/admin/infra/github/config", headers=USER_A)

    assert resp.status_code == 200
    body = resp.json()
    assert body["ok"] is True
    assert body["config"]["configured"] is True
    assert body["config"]["repository"] == "octo/private-repo"
    assert body["config"]["token_write_only"] is True
    assert "token" not in body["config"]
    assert "token_encrypted" not in body["config"]
    assert GITHUB_TOKEN not in resp.text
    assert "secret-ciphertext" not in resp.text
    assert FakeClient.calls[0]["method"] == "GET"
    assert FakeClient.calls[0]["url"] == f"{CONTROL_PLANE}/api/v1/infra/github/config"
    assert FakeClient.calls[0]["headers"]["Authorization"] == f"Bearer {ADMIN_TOKEN}"


def test_put_github_config_forwards_write_only_token_and_audits_without_secret(
    client, db, monkeypatch
):
    _admin_settings(client)
    FakeClient.response = FakeResponse(
        200,
        {
            "ok": True,
            "config": _public_config(),
            "repository_access_verified": True,
            "token_write_only": True,
        },
    )
    monkeypatch.setattr("app.routers.infra_admin.httpx.Client", FakeClient)

    resp = client.put(
        "/api/v1/admin/infra/github/config",
        headers=USER_A,
        json={
            "admin_login": "repo-admin",
            "repository": "https://github.com/octo/private-repo",
            "email": "owner@example.com",
            "token": GITHUB_TOKEN,
        },
    )

    assert resp.status_code == 200
    body = resp.json()
    assert body["config"]["configured"] is True
    assert body["token_write_only"] is True
    assert GITHUB_TOKEN not in resp.text
    call = FakeClient.calls[0]
    assert call["method"] == "PUT"
    assert call["json"]["admin_login"] == "repo-admin"
    assert call["json"]["repository"] == "https://github.com/octo/private-repo"
    assert call["json"]["email"] == "owner@example.com"
    assert call["json"]["token"] == GITHUB_TOKEN
    assert call["headers"]["Authorization"] == f"Bearer {ADMIN_TOKEN}"

    db.expire_all()
    events = db.scalars(
        select(AuditEvent).where(AuditEvent.action == "admin.github_config_saved")
    ).all()
    assert len(events) == 1
    event = events[0]
    assert event.resource_id == "octo/private-repo"
    assert event.meta["admin_access_updated"] is True
    assert GITHUB_TOKEN not in json.dumps(event.meta)
    assert "token" not in event.meta


def test_put_github_config_without_token_omits_token_field(client, monkeypatch):
    _admin_settings(client)
    FakeClient.response = FakeResponse(
        200,
        {"ok": True, "config": _public_config(), "repository_access_verified": True},
    )
    monkeypatch.setattr("app.routers.infra_admin.httpx.Client", FakeClient)

    resp = client.put(
        "/api/v1/admin/infra/github/config",
        headers=USER_A,
        json={
            "admin_login": "repo-admin",
            "repository": "octo/private-repo",
            "email": "owner@example.com",
            "token": "   ",
        },
    )

    assert resp.status_code == 200
    assert "token" not in FakeClient.calls[0]["json"]


def test_put_github_config_surfaces_upstream_validation_error(client, monkeypatch):
    _admin_settings(client)
    FakeClient.response = FakeResponse(
        422,
        {
            "error": {
                "code": "repository_not_private",
                "message": "The configured repository must be private",
            }
        },
    )
    monkeypatch.setattr("app.routers.infra_admin.httpx.Client", FakeClient)

    resp = client.put(
        "/api/v1/admin/infra/github/config",
        headers=USER_A,
        json={
            "admin_login": "repo-admin",
            "repository": "octo/public-repo",
            "email": "owner@example.com",
            "token": GITHUB_TOKEN,
        },
    )

    assert resp.status_code == 422
    assert resp.json()["error"]["code"] == "repository_not_private"
    assert "must be private" in resp.json()["error"]["message"]
    assert GITHUB_TOKEN not in resp.text


def test_delete_github_config_proxies_and_audits(client, db, monkeypatch):
    _admin_settings(client)
    FakeClient.response = FakeResponse(
        200,
        {"ok": True, "deleted": True, "config": _public_config(configured=False, source="env")},
    )
    monkeypatch.setattr("app.routers.infra_admin.httpx.Client", FakeClient)

    resp = client.delete("/api/v1/admin/infra/github/config", headers=USER_A)

    assert resp.status_code == 200
    body = resp.json()
    assert body["deleted"] is True
    assert body["config"]["source"] == "env"
    assert FakeClient.calls[0]["method"] == "DELETE"

    db.expire_all()
    events = db.scalars(
        select(AuditEvent).where(AuditEvent.action == "admin.github_config_cleared")
    ).all()
    assert len(events) == 1
    assert events[0].meta["repository"] == "octo/private-repo"


def test_admin_github_config_settings_load_from_flat_files(monkeypatch, tmp_path: Path):
    monkeypatch.setattr(config, "REPO_ROOT", tmp_path)
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    monkeypatch.delenv("CONTROL_PLANE_URL", raising=False)
    (tmp_path / "credential.json").write_text(
        json.dumps(
            {
                "ADMIN_TOKEN": ADMIN_TOKEN,
                "CONTROL_PLANE_URL": f"{CONTROL_PLANE}/",
            }
        ),
        encoding="utf-8",
    )

    settings = config.Settings.load()

    assert settings.admin_token == ADMIN_TOKEN
    assert settings.control_plane_url == CONTROL_PLANE
    assert "ADMIN_TOKEN" in config.SECRET_KEYS
    assert "CONTROL_PLANE_URL" in config.PUBLIC_FLAT_KEYS


def test_admin_github_config_templates_include_new_keys():
    root = Path(__file__).resolve().parents[2]
    env_keys = config._read_env_file(root / ".env.example").keys()
    json_data = json.loads((root / "credential.example.json").read_text(encoding="utf-8"))
    assert "ADMIN_TOKEN" in env_keys
    assert "CONTROL_PLANE_URL" in env_keys
    assert "ADMIN_TOKEN" in json_data
    assert "CONTROL_PLANE_URL" in json_data
