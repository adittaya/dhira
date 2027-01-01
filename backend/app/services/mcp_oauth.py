"""Backend-owned MCP authorization (OAuth 2.1 + PKCE, MCP spec 2026-07-28).

The browser never sees tokens, client secrets or code verifiers. Flutter posts a
pasted MCP link, receives either an immediate tool list or an authorization URL,
and the backend completes the code exchange and discovery after the redirect.

Discovery follows RFC 9728 Protected Resource Metadata, RFC 8414 / OIDC
Authorization Server Metadata and RFC 8707 resource indicators. Registration
prefers a public Client ID Metadata Document hosted on our own Pages domain and
falls back to Dynamic Client Registration. PKCE S256 is mandatory.
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import secrets
import time
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta
from urllib.parse import urlencode, urlparse

import httpx
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.mcp import McpAuthRequired, SsrfBlocked, validate_endpoint
from ..config import Settings
from ..errors import ApiError
from ..models import McpOAuthFlow, McpServer, new_id, utcnow
from ..security import decrypt_secret, encrypt_secret

STATE_TTL_SECONDS = 600
CLIENT_METADATA_PATH = "/.well-known/mcp-client.json"


class McpOAuthError(RuntimeError):
    """Discovery, registration or token exchange failed."""


@dataclass(slots=True)
class ClientRegistration:
    client_id: str
    client_secret: str = ""
    token_endpoint_auth_method: str = "none"


@dataclass(slots=True)
class OAuthStart:
    authorization_url: str
    state: str
    expires_at: datetime


def callback_url(settings: Settings) -> str:
    return f"{settings.oauth_callback_base_url.rstrip('/')}/mcp/oauth/callback"


def client_metadata_url(settings: Settings) -> str:
    return f"{settings.frontend_url.rstrip('/')}{CLIENT_METADATA_PATH}"


def _canonical(url: str) -> str:
    parsed = urlparse(url.strip())
    path = parsed.path.rstrip("/")
    return f"{parsed.scheme.lower()}://{parsed.netloc.lower()}{path}"


def _state_key(settings: Settings) -> str:
    return settings.secret("SUPABASE_JWT_SECRET") or settings.encryption_key


def sign_state(payload: dict, settings: Settings) -> str:
    raw = base64.urlsafe_b64encode(
        json.dumps(payload, separators=(",", ":")).encode()
    ).decode().rstrip("=")
    signature = hmac.new(_state_key(settings).encode(), raw.encode(), hashlib.sha256).hexdigest()
    return f"{raw}.{signature}"


def verify_state(state: str, settings: Settings) -> dict:
    try:
        raw, signature = state.rsplit(".", 1)
    except ValueError as exc:
        raise ApiError(400, "invalid_state", "Invalid OAuth state") from exc
    expected = hmac.new(_state_key(settings).encode(), raw.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(signature, expected):
        raise ApiError(400, "invalid_state", "Invalid OAuth state")
    try:
        payload = json.loads(base64.urlsafe_b64decode(raw + "=" * (-len(raw) % 4)))
    except (ValueError, json.JSONDecodeError) as exc:
        raise ApiError(400, "invalid_state", "Invalid OAuth state") from exc
    if payload.get("exp", 0) < time.time():
        raise ApiError(400, "expired_state", "OAuth state expired")
    return payload


def _safe_url(url: str, settings: Settings, label: str) -> str:
    if not url or not isinstance(url, str):
        raise McpOAuthError(f"Authorization server did not provide a {label}")
    try:
        return validate_endpoint(url, settings)
    except SsrfBlocked as exc:
        raise McpOAuthError(f"Blocked {label}: {exc}") from exc


def _fetch_json(url: str, settings: Settings, label: str) -> dict:
    _safe_url(url, settings, label)
    try:
        with httpx.Client(
            timeout=settings.mcp_connect_timeout_seconds,
            follow_redirects=False,
            headers={"Accept": "application/json"},
        ) as client:
            response = client.get(url)
        if response.status_code >= 400:
            raise McpOAuthError(f"{label} returned HTTP {response.status_code}")
        data = response.json()
    except (httpx.HTTPError, ValueError) as exc:
        raise McpOAuthError(f"Could not read {label}: {exc}") from exc
    if not isinstance(data, dict):
        raise McpOAuthError(f"{label} was not a JSON object")
    return data


def _http_post(
    url: str,
    settings: Settings,
    label: str,
    *,
    data: dict | None = None,
    json_body: dict | None = None,
    headers: dict | None = None,
) -> dict:
    """Single narrow POST seam for registration and token exchange."""
    _safe_url(url, settings, label)
    request_headers = {"Accept": "application/json"}
    if headers:
        request_headers.update(headers)
    try:
        with httpx.Client(
            timeout=settings.mcp_connect_timeout_seconds, follow_redirects=False
        ) as client:
            response = client.post(url, data=data, json=json_body, headers=request_headers)
        if response.status_code >= 400:
            raise McpOAuthError(f"{label} returned HTTP {response.status_code}")
        payload = response.json()
    except (httpx.HTTPError, ValueError) as exc:
        raise McpOAuthError(f"{label} failed: {exc}") from exc
    if not isinstance(payload, dict):
        raise McpOAuthError(f"{label} was not a JSON object")
    return payload


def protected_resource_metadata(
    endpoint: str, settings: Settings, challenge: McpAuthRequired
) -> dict:
    """Fetch RFC 9728 metadata from the advertised URL or well-known fallback."""
    parsed = urlparse(endpoint)
    base = f"{parsed.scheme}://{parsed.netloc}"
    path = parsed.path.rstrip("/")
    candidates = [
        challenge.resource_metadata_url,
        f"{base}/.well-known/oauth-protected-resource{path}",
        f"{base}/.well-known/oauth-protected-resource",
    ]
    errors: list[str] = []
    for url in candidates:
        if not url:
            continue
        try:
            data = _fetch_json(url, settings, "protected resource metadata")
        except McpOAuthError as exc:
            errors.append(str(exc))
            continue
        declared = data.get("resource")
        if declared and _canonical(str(declared)) != _canonical(endpoint):
            raise McpOAuthError("Protected resource metadata does not match this MCP endpoint")
        return data
    raise McpOAuthError(
        "Could not discover authorization: " + (errors[-1] if errors else "no metadata URL")
    )


def authorization_server_metadata(url: str, settings: Settings) -> dict:
    parsed = urlparse(url)
    base = f"{parsed.scheme}://{parsed.netloc}"
    path = parsed.path.rstrip("/")
    candidates = [
        f"{base}/.well-known/oauth-authorization-server{path}",
        f"{base}/.well-known/openid-configuration{path}",
        f"{url.rstrip('/')}/.well-known/oauth-authorization-server",
    ]
    errors: list[str] = []
    for candidate in candidates:
        try:
            data = _fetch_json(candidate, settings, "authorization server metadata")
        except McpOAuthError as exc:
            errors.append(str(exc))
            continue
        issuer = data.get("issuer")
        if issuer and _canonical(str(issuer)) != _canonical(url):
            errors.append("issuer mismatch")
            continue
        return data
    raise McpOAuthError(
        "Could not read authorization server metadata: "
        + (errors[-1] if errors else "no candidates")
    )


def register_client(metadata: dict, settings: Settings) -> ClientRegistration:
    """Prefer our hosted CIMD; fall back to DCR for older authorization servers."""
    if metadata.get("client_id_metadata_document_supported"):
        url = client_metadata_url(settings)
        _safe_url(url, settings, "client metadata document")
        return ClientRegistration(client_id=url)

    registration_endpoint = metadata.get("registration_endpoint")
    if not registration_endpoint:
        raise McpOAuthError(
            "Authorization server supports neither Client ID Metadata Documents "
            "nor dynamic client registration"
        )
    _safe_url(str(registration_endpoint), settings, "registration endpoint")
    body = {
        "client_name": "DHIRA",
        "client_uri": settings.frontend_url,
        "redirect_uris": [callback_url(settings)],
        "grant_types": ["authorization_code", "refresh_token"],
        "response_types": ["code"],
        "token_endpoint_auth_method": "none",
    }
    data = _http_post(
        str(registration_endpoint), settings, "client registration", json_body=body
    )
    client_id = data.get("client_id")
    if not client_id:
        raise McpOAuthError("Client registration did not return a client_id")
    return ClientRegistration(
        client_id=str(client_id),
        client_secret=str(data.get("client_secret") or ""),
        token_endpoint_auth_method=str(data.get("token_endpoint_auth_method") or "none"),
    )


def start_flow(
    db: Session,
    settings: Settings,
    server: McpServer,
    user_id: str,
    challenge: McpAuthRequired,
) -> OAuthStart:
    prm = protected_resource_metadata(server.endpoint, settings, challenge)
    authorization_servers = prm.get("authorization_servers") or []
    if not isinstance(authorization_servers, list) or not authorization_servers:
        raise McpOAuthError("Protected resource metadata has no authorization servers")

    last_error: McpOAuthError | None = None
    for as_url in authorization_servers[:4]:
        try:
            metadata = authorization_server_metadata(str(as_url), settings)
        except McpOAuthError as exc:
            last_error = exc
            continue
        methods = metadata.get("code_challenge_methods_supported") or []
        if "S256" not in methods:
            raise McpOAuthError("Authorization server does not support PKCE S256")
        authorization_endpoint = _safe_url(
            str(metadata.get("authorization_endpoint") or ""), settings, "authorization endpoint"
        )
        token_endpoint = _safe_url(
            str(metadata.get("token_endpoint") or ""), settings, "token endpoint"
        )
        break
    else:
        raise last_error or McpOAuthError("No usable authorization server found")

    registration = register_client(metadata, settings)
    verifier = secrets.token_urlsafe(48)
    code_challenge = base64.urlsafe_b64encode(
        hashlib.sha256(verifier.encode()).digest()
    ).rstrip(b"=").decode()
    expires = utcnow() + timedelta(seconds=STATE_TTL_SECONDS)
    state = sign_state({
        "server_id": server.id,
        "workspace_id": server.workspace_id,
        "user_id": user_id,
        "nonce": secrets.token_hex(16),
        "exp": expires.timestamp(),
    }, settings)

    scopes = prm.get("scopes_supported") or metadata.get("scopes_supported") or []
    if challenge.scope and not scopes:
        scopes = challenge.scope.split()
    resource = str(prm.get("resource") or challenge.resource or server.endpoint)
    redirect_uri = callback_url(settings)
    db.add(McpOAuthFlow(
        id=new_id(),
        state_hash=hashlib.sha256(state.encode()).hexdigest(),
        server_id=server.id,
        workspace_id=server.workspace_id,
        user_id=user_id,
        authorization_server=str(metadata.get("issuer") or as_url),
        token_endpoint=token_endpoint,
        client_id=registration.client_id,
        encrypted_client_secret=encrypt_secret(registration.client_secret),
        encrypted_code_verifier=encrypt_secret(verifier),
        redirect_uri=redirect_uri,
        resource=resource,
        scopes=[str(scope) for scope in scopes] if isinstance(scopes, list) else [],
        token_endpoint_auth_method=registration.token_endpoint_auth_method,
        expires_at=expires,
        status="pending",
    ))
    db.commit()

    params = {
        "response_type": "code",
        "client_id": registration.client_id,
        "redirect_uri": redirect_uri,
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
        "resource": resource,
    }
    if scopes:
        params["scope"] = " ".join(str(scope) for scope in scopes)
    return OAuthStart(
        authorization_url=f"{authorization_endpoint}?{urlencode(params)}",
        state=state,
        expires_at=expires,
    )


def complete_flow(db: Session, settings: Settings, code: str, state: str) -> McpServer:
    """Exchange a one-time code, store tokens encrypted and return the server."""
    verify_state(state, settings)
    state_hash = hashlib.sha256(state.encode()).hexdigest()
    flow = db.scalar(select(McpOAuthFlow).where(McpOAuthFlow.state_hash == state_hash))
    if not flow or flow.status != "pending":
        raise ApiError(400, "invalid_state", "OAuth state has already been used")
    if flow.expires_at.replace(tzinfo=flow.expires_at.tzinfo or UTC) < utcnow():
        flow.status = "expired"
        db.commit()
        raise ApiError(400, "expired_state", "OAuth state expired")
    server = db.get(McpServer, flow.server_id)
    if not server:
        raise ApiError(404, "not_found", "MCP server not found")

    body = {
        "grant_type": "authorization_code",
        "code": code,
        "redirect_uri": flow.redirect_uri,
        "client_id": flow.client_id,
        "code_verifier": decrypt_secret(flow.encrypted_code_verifier),
        "resource": flow.resource,
    }
    body, headers = _token_auth(flow, body)
    tokens = _exchange(settings, flow.token_endpoint, body, headers)
    _store_tokens(db, server, flow, tokens)
    flow.status = "completed"
    flow.completed_at = utcnow()
    db.commit()
    return server


def _token_auth(flow: McpOAuthFlow, body: dict) -> tuple[dict, dict]:
    """Apply DCR client authentication without ever exposing secrets to callers."""
    headers: dict[str, str] = {}
    if flow.token_endpoint_auth_method == "client_secret_post":
        body["client_secret"] = decrypt_secret(flow.encrypted_client_secret)
    elif flow.token_endpoint_auth_method == "client_secret_basic":
        credentials = f"{flow.client_id}:{decrypt_secret(flow.encrypted_client_secret)}"
        headers["Authorization"] = "Basic " + base64.b64encode(credentials.encode()).decode()
    return body, headers


def _exchange(
    settings: Settings, token_endpoint: str, body: dict, headers: dict | None = None
) -> dict:
    data = _http_post(token_endpoint, settings, "token endpoint", data=body, headers=headers)
    if not data.get("access_token"):
        raise McpOAuthError("Token exchange did not return an access token")
    return data


def _store_tokens(db: Session, server: McpServer, flow: McpOAuthFlow, tokens: dict) -> None:
    issuer = str(tokens.get("iss") or "")
    if issuer and _canonical(issuer) != _canonical(flow.authorization_server):
        raise McpOAuthError("Token issuer does not match the authorization server")
    expires_in = int(tokens.get("expires_in") or 3600)
    config = dict(server.config or {})
    config.update({
        "oauth_flow_id": flow.id,
        "auth_mode": "oauth",
        "issuer": flow.authorization_server,
        "resource": flow.resource,
        "scopes": str(tokens.get("scope") or " ".join(flow.scopes)).split(),
        "expires_at": (utcnow() + timedelta(seconds=expires_in)).isoformat(),
    })
    server.config = config
    server.auth_mode = "oauth"
    server.encrypted_auth_ref = encrypt_secret(str(tokens["access_token"]))
    if tokens.get("refresh_token"):
        server.encrypted_refresh_token_ref = encrypt_secret(str(tokens["refresh_token"]))
    server.health = "unchecked"
    server.status = "draft"


def _expires_at(config: dict) -> datetime | None:
    raw_expiry = str(config.get("expires_at") or "")
    if not raw_expiry:
        return None
    try:
        expires = datetime.fromisoformat(raw_expiry)
    except ValueError:
        return None
    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=UTC)
    return expires


def token_for_server(db: Session, settings: Settings, server: McpServer) -> str:
    """Return a usable bearer token, refreshing it server-side when needed."""
    if server.auth_mode != "oauth":
        return decrypt_secret(server.encrypted_auth_ref) if server.encrypted_auth_ref else ""

    config = dict(server.config or {})
    expires = _expires_at(config)
    if expires and server.encrypted_auth_ref and expires > utcnow() + timedelta(seconds=30):
        return decrypt_secret(server.encrypted_auth_ref)

    with Session(db.get_bind(), expire_on_commit=False) as refresh_db, refresh_db.begin():
        locked = refresh_db.get(McpServer, server.id, with_for_update=True)
        if not locked:
            return decrypt_secret(server.encrypted_auth_ref) if server.encrypted_auth_ref else ""
        locked_config = dict(locked.config or {})
        locked_expires = _expires_at(locked_config)
        if locked_expires and locked.encrypted_auth_ref and locked_expires > utcnow() + timedelta(seconds=30):
            return decrypt_secret(locked.encrypted_auth_ref)

        flow = refresh_db.get(McpOAuthFlow, str(locked_config.get("oauth_flow_id") or ""))
        if not flow or not locked.encrypted_refresh_token_ref:
            return decrypt_secret(locked.encrypted_auth_ref) if locked.encrypted_auth_ref else ""
        body = {
            "grant_type": "refresh_token",
            "refresh_token": decrypt_secret(locked.encrypted_refresh_token_ref),
            "client_id": flow.client_id,
            "resource": flow.resource,
        }
        body, headers = _token_auth(flow, body)
        tokens = _exchange(settings, flow.token_endpoint, body, headers)
        issuer = str(tokens.get("iss") or "")
        if issuer and _canonical(issuer) != _canonical(flow.authorization_server):
            raise McpOAuthError("Token issuer does not match the authorization server")
        access_token = str(tokens["access_token"])
        locked.encrypted_auth_ref = encrypt_secret(access_token)
        if tokens.get("refresh_token"):
            locked.encrypted_refresh_token_ref = encrypt_secret(str(tokens["refresh_token"]))
        locked_config["expires_at"] = (
            utcnow() + timedelta(seconds=int(tokens.get("expires_in") or 3600))
        ).isoformat()
        locked.config = locked_config
        refresh_db.flush()
        server.encrypted_auth_ref = locked.encrypted_auth_ref
        server.encrypted_refresh_token_ref = locked.encrypted_refresh_token_ref
        server.config = locked_config
        return access_token
