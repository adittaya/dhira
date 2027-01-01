"""Paste-a-link MCP flow: open-server discovery and backend-owned OAuth."""
from __future__ import annotations

from datetime import UTC, datetime, timedelta
from typing import ClassVar
from urllib.parse import parse_qs, quote, urlparse

import pytest

from app.adapters.mcp import McpAuthRequired, McpClient, McpToolSpec, SsrfBlocked
from app.config import get_settings
from app.models import McpOAuthFlow, McpServer, utcnow
from app.security import decrypt_secret, encrypt_secret
from app.services import mcp_oauth

from .conftest import USER_A

ENDPOINT = "https://mcp.example.com/mcp"
PRM_URL = "https://mcp.example.com/.well-known/oauth-protected-resource"
AS_URL = "https://auth.example.com"

PRM = {
    "resource": ENDPOINT,
    "authorization_servers": [AS_URL],
    "scopes_supported": ["mcp:tools"],
}
AS_METADATA = {
    "issuer": AS_URL,
    "authorization_endpoint": f"{AS_URL}/authorize",
    "token_endpoint": f"{AS_URL}/token",
    "code_challenge_methods_supported": ["S256"],
    "client_id_metadata_document_supported": True,
    "scopes_supported": ["mcp:tools"],
}


class TokenResponse:
    """Only the token endpoint is stubbed; discovery metadata is patched separately."""

    token: ClassVar[dict] = {
        "access_token": "oauth-access", "refresh_token": "oauth-refresh",
        "expires_in": 3600, "scope": "mcp:tools",
    }


def _patch_network(monkeypatch, probes):
    monkeypatch.setattr("app.routers.mcp.validate_endpoint", lambda url, settings: url, raising=True)
    monkeypatch.setattr("app.adapters.mcp.validate_endpoint", lambda url, settings: url, raising=True)
    monkeypatch.setattr(mcp_oauth, "validate_endpoint", lambda url, settings: url, raising=True)

    def fake_fetch(url, settings, label):
        if "oauth-protected-resource" in url:
            return PRM
        if "oauth-authorization-server" in url or "openid-configuration" in url:
            return AS_METADATA
        raise AssertionError(f"unexpected metadata URL {url}")

    def fake_post(url, settings, label, *, data=None, json_body=None, headers=None):
        assert label == "token endpoint"
        assert url == f"{AS_URL}/token"
        return dict(TokenResponse.token)

    monkeypatch.setattr(mcp_oauth, "_fetch_json", fake_fetch)
    monkeypatch.setattr(mcp_oauth, "_http_post", fake_post)
    monkeypatch.setattr(McpClient, "probe", lambda self: probes.pop(0))


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def test_open_link_discovers_all_tools_immediately(client, monkeypatch):
    ws = _workspace(client)
    specs = [McpToolSpec("colab_execute_code", "Run code", {"type": "object"}),
             McpToolSpec("drive_search_files", "Search files", {"type": "object"})]
    _patch_network(monkeypatch, [(specs, None)])

    response = client.post(
        f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A,
        json={"name": "Open MCP", "transport": "streamable_http", "endpoint": ENDPOINT},
    )
    assert response.status_code == 201, response.text
    body = response.json()
    assert body["auth_required"] is False
    assert {tool["name"] for tool in body["tools"]} == {
        "colab_execute_code", "drive_search_files"
    }
    server_id = body["server"]["id"]
    tools = client.get(f"/api/v1/mcp-servers/{server_id}/tools", headers=USER_A).json()
    assert len(tools) == 2
    assert all(tool["enabled"] is False for tool in tools)  # explicit enable still required


def test_protected_link_authorizes_then_discovers(client, db, monkeypatch):
    ws = _workspace(client)
    challenge = McpAuthRequired(ENDPOINT, resource_metadata_url=PRM_URL, resource=ENDPOINT)
    specs = [McpToolSpec("drive_search_files", "Search files", {"type": "object"})]
    _patch_network(monkeypatch, [([], challenge), (specs, None)])

    created = client.post(
        f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A,
        json={"name": "Protected MCP", "transport": "streamable_http", "endpoint": ENDPOINT},
    )
    assert created.status_code == 201, created.text
    body = created.json()
    assert body["auth_required"] is True
    for secret_marker in ("code_verifier", "client_secret", "access_token", "refresh_token"):
        assert secret_marker not in created.text

    params = parse_qs(urlparse(body["authorization_url"]).query)
    assert params["response_type"] == ["code"]
    assert params["code_challenge_method"] == ["S256"]
    assert params["resource"] == [ENDPOINT]
    assert params["state"][0]
    assert params["client_id"][0].endswith("/.well-known/mcp-client.json")
    state = params["state"][0]

    callback = client.get(
        f"/api/v1/mcp/oauth/callback?code=one-time-code&state={quote(state)}",
        follow_redirects=False,
    )
    assert callback.status_code in (302, 307)
    assert "mcp-oauth=success" in callback.headers["location"]
    assert "tools=1" in callback.headers["location"]

    server = db.get(McpServer, body["server"]["id"])
    assert server.auth_mode == "oauth"
    assert server.encrypted_auth_ref
    assert decrypt_secret(server.encrypted_auth_ref) == "oauth-access"
    assert decrypt_secret(server.encrypted_refresh_token_ref) == "oauth-refresh"
    assert len(client.get(f"/api/v1/mcp-servers/{server.id}/tools", headers=USER_A).json()) == 1

    # The same state cannot authorize a second time.
    replay = client.get(
        f"/api/v1/mcp/oauth/callback?code=replay&state={quote(state)}",
        follow_redirects=False,
    )
    assert "mcp-oauth=error" in replay.headers["location"]


def test_tampered_state_is_rejected(client, monkeypatch):
    _patch_network(monkeypatch, [])
    response = client.get(
        "/api/v1/mcp/oauth/callback?code=abc&state=not-a-valid-state",
        follow_redirects=False,
    )
    assert response.status_code in (302, 307)
    assert "mcp-oauth=error" in response.headers["location"]


def test_expired_oauth_token_refreshes_server_side(client, db, monkeypatch):
    ws = _workspace(client)
    challenge = McpAuthRequired(ENDPOINT, resource_metadata_url=PRM_URL, resource=ENDPOINT)
    specs = [McpToolSpec("drive_search_files", "Search files", {"type": "object"})]
    _patch_network(monkeypatch, [([], challenge), (specs, None), (specs, None)])
    created = client.post(
        f"/api/v1/workspaces/{ws['id']}/mcp-servers", headers=USER_A,
        json={"name": "Refresh MCP", "transport": "streamable_http", "endpoint": ENDPOINT},
    ).json()
    state = parse_qs(urlparse(created["authorization_url"]).query)["state"][0]
    client.get(f"/api/v1/mcp/oauth/callback?code=abc&state={quote(state)}", follow_redirects=False)

    server = db.get(McpServer, created["server"]["id"])
    config = dict(server.config)
    config["expires_at"] = (datetime.now(UTC) - timedelta(minutes=5)).isoformat()
    server.config = config
    db.commit()

    TokenResponse.token = {
        "access_token": "refreshed-access", "refresh_token": "refreshed-refresh",
        "expires_in": 3600, "scope": "mcp:tools",
    }
    reconnected = client.post(
        f"/api/v1/mcp-servers/{server.id}/connect", headers=USER_A
    )
    assert reconnected.status_code == 200, reconnected.text
    db.refresh(server)
    assert decrypt_secret(server.encrypted_auth_ref) == "refreshed-access"
    assert decrypt_secret(server.encrypted_refresh_token_ref) == "refreshed-refresh"


def test_dcr_client_secret_basic_is_supported():
    flow = McpOAuthFlow(
        id="flow-basic",
        state_hash="test-state-hash",
        server_id="server-1",
        workspace_id="workspace-1",
        user_id="user-a",
        client_id="dcr-client",
        encrypted_client_secret=encrypt_secret("dcr-secret"),
        token_endpoint_auth_method="client_secret_basic",
        expires_at=utcnow(),
    )
    body, headers = mcp_oauth._token_auth(flow, {"grant_type": "refresh_token"})
    assert "client_secret" not in body
    assert headers["Authorization"].startswith("Basic ")


def test_ssrf_blocked_metadata_url_is_skipped(monkeypatch):
    settings = get_settings()
    private_metadata = "https://127.0.0.1/.well-known/oauth-protected-resource"
    blocked: list[str] = []
    fetched: list[str] = []

    def fake_validate(url, _settings):
        if "127.0.0.1" in url:
            blocked.append(url)
            raise SsrfBlocked("private address")
        return url

    def fake_fetch(url, settings, label):
        mcp_oauth._safe_url(url, settings, label)  # same guard as the real fetch
        fetched.append(url)
        if url == PRM_URL:
            return PRM
        raise mcp_oauth.McpOAuthError("no metadata here")

    monkeypatch.setattr(mcp_oauth, "validate_endpoint", fake_validate)
    monkeypatch.setattr(mcp_oauth, "_fetch_json", fake_fetch)

    challenge = McpAuthRequired(ENDPOINT, resource_metadata_url=private_metadata)
    assert mcp_oauth.protected_resource_metadata(ENDPOINT, settings, challenge) == PRM
    assert private_metadata in blocked
    assert private_metadata not in fetched  # never fetched, only rejected


def test_ssrf_blocked_token_endpoint_is_not_contacted(monkeypatch):
    settings = get_settings()

    def fake_validate(url, _settings):
        if "127.0.0.1" in url:
            raise SsrfBlocked("private address")
        return url

    monkeypatch.setattr(mcp_oauth, "validate_endpoint", fake_validate)
    monkeypatch.setattr(
        mcp_oauth.httpx,
        "Client",
        lambda *_args, **_kwargs: pytest.fail("blocked endpoint must not be contacted"),
    )

    with pytest.raises(mcp_oauth.McpOAuthError, match="Blocked token endpoint"):
        mcp_oauth._exchange(
            settings, "https://127.0.0.1/token", {"grant_type": "authorization_code"}
        )


def test_ssrf_blocked_registration_endpoint_is_not_contacted(monkeypatch):
    settings = get_settings()

    def fake_validate(url, _settings):
        if "127.0.0.1" in url:
            raise SsrfBlocked("private address")
        return url

    monkeypatch.setattr(mcp_oauth, "validate_endpoint", fake_validate)
    monkeypatch.setattr(
        mcp_oauth.httpx,
        "Client",
        lambda *_args, **_kwargs: pytest.fail("blocked endpoint must not be contacted"),
    )

    metadata = {"registration_endpoint": "https://127.0.0.1/register"}
    with pytest.raises(mcp_oauth.McpOAuthError, match="Blocked registration endpoint"):
        mcp_oauth.register_client(metadata, settings)
