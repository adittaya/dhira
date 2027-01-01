"""Manager -> backend control authentication.

Codespace runtimes never hold a persistent ADMIN_TOKEN, so the Cloudflare
control plane authenticates its calls to ``/api/v1/infra/*`` and
``/api/v1/internal/shutdown`` with short-lived Ed25519-signed assertions in
the ``X-Control-Assertion`` header (compact JWS, alg EdDSA).

Verification checks, in order:
  1. Signature against the public JWK from ``GET <control plane>/api/v1/infra/control/pubkey``
     (cached in-process, refreshed periodically).
  2. ``iss``/``aud`` and expiry (assertions live ~120 seconds).
  3. ``act`` (action scope) matches the endpoint being called.
  4. ``method``/``path`` binding and SHA-256 ``body_hash`` when present.
  5. ``jti`` single-use within the replay window (in-memory cache).

Legacy deployments that still configure ``ADMIN_TOKEN`` keep working: a
matching ``Authorization: Bearer <ADMIN_TOKEN>`` is accepted everywhere. When
neither mechanism succeeds the request is rejected with 401.
"""
from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import logging
import os
import time
from typing import Any

import httpx
from fastapi import Request
from fastapi import HTTPException

from .config import get_settings

log = logging.getLogger(__name__)

CONTROL_ASSERTION_HEADER = "x-control-assertion"
PUBLIC_KEY_PATH = "/api/v1/infra/control/pubkey"

ISSUER = "dhira-control"
AUDIENCE = "dhira-backend"

# How long a verified assertion's jti stays in the replay cache.
JTI_TTL_SECONDS = 300
PUBLIC_KEY_CACHE_SECONDS = 300.0
MAX_CLOCK_SKEW_SECONDS = 30

# Action scopes the control plane may assert for specific backend paths.
ACT_TOKEN_ACTIVATE = "token.activate"
ACT_TOKEN_REVOKE = "token.revoke"
ACT_TOKEN_STATUS = "token.status"
ACT_REGISTER = "register"
ACT_ACTIVITY_READ = "activity.read"
ACT_ACTIVITY_HEARTBEAT = "activity.heartbeat"
ACT_OPERATIONS_SYNC = "operations.sync"
ACT_LOGS_FLUSH = "logs.flush"
ACT_SHUTDOWN = "shutdown"
ACT_INFRA_ADMIN = "infra.admin"


def act_for_path(method: str, path: str) -> str:
    """Map a backend control endpoint to its required assertion action."""
    if path in {"/api/v1/internal/shutdown"}:
        return ACT_SHUTDOWN
    if path == "/api/v1/infra/token/activate":
        return ACT_TOKEN_ACTIVATE
    if path == "/api/v1/infra/token/revoke":
        return ACT_TOKEN_REVOKE
    if path == "/api/v1/infra/token/status":
        return ACT_TOKEN_STATUS
    if path == "/api/v1/infra/register":
        return ACT_REGISTER
    if path == "/api/v1/infra/activity":
        return ACT_ACTIVITY_READ
    if path == "/api/v1/infra/activity/heartbeat":
        return ACT_ACTIVITY_HEARTBEAT
    if path == "/api/v1/infra/logs/flush":
        return ACT_LOGS_FLUSH
    if path == "/api/v1/infra/operations" and method == "POST":
        return ACT_OPERATIONS_SYNC
    if path == "/api/v1/infra/events" and method == "POST":
        return ACT_OPERATIONS_SYNC
    if path == "/api/v1/infra/events/import" and method == "POST":
        return ACT_OPERATIONS_SYNC
    if path.startswith("/api/v1/infra/operations/") and method == "POST":
        return ACT_OPERATIONS_SYNC if path.endswith("/complete") or path.endswith("/flush") else ACT_INFRA_ADMIN
    return ACT_INFRA_ADMIN


def _b64url_decode(value: str) -> bytes:
    padding = "=" * (-len(value) % 4)
    return base64.urlsafe_b64decode(value + padding)


# ---------------------------------------------------------------------------
# Public key cache
# ---------------------------------------------------------------------------
_cached_jwk: dict[str, Any] | None = None
_cached_jwk_fetched_at: float = 0.0


def _reset_public_key_cache() -> None:
    global _cached_jwk, _cached_jwk_fetched_at
    _cached_jwk = None
    _cached_jwk_fetched_at = 0.0


def _fetch_public_jwk(control_plane_url: str) -> dict[str, Any] | None:
    """Fetch (and cache) the control plane's Ed25519 public JWK. Never raises."""
    global _cached_jwk, _cached_jwk_fetched_at
    now = time.time()
    if _cached_jwk is not None and now - _cached_jwk_fetched_at < PUBLIC_KEY_CACHE_SECONDS:
        return _cached_jwk
    try:
        response = httpx.get(
            f"{control_plane_url.rstrip('/')}{PUBLIC_KEY_PATH}",
            timeout=5.0,
            follow_redirects=False,
        )
        if response.status_code != 200:
            _cached_jwk = None
            _cached_jwk_fetched_at = now
            return None
        payload = response.json()
        jwk = payload.get("jwk") if isinstance(payload, dict) else None
        if not isinstance(jwk, dict) or jwk.get("kty") != "OKP" or jwk.get("crv") != "Ed25519" or not jwk.get("x"):
            _cached_jwk = None
            _cached_jwk_fetched_at = now
            return None
        _cached_jwk = jwk
        _cached_jwk_fetched_at = now
        return jwk
    except Exception:  # noqa: BLE001 - control plane may be unreachable during boot
        _cached_jwk = None
        _cached_jwk_fetched_at = now
        return None


def _verify_signature(signing_input: bytes, signature: bytes, jwk: dict[str, Any]) -> bool:
    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

        public_key = Ed25519PublicKey.from_public_bytes(_b64url_decode(str(jwk["x"])))
        public_key.verify(signature, signing_input)
        return True
    except (InvalidSignature, ValueError, TypeError, binascii.Error):
        return False
    except ImportError:  # pragma: no cover - cryptography is a hard dependency
        log.error("cryptography package unavailable; cannot verify control assertions")
        return False


# ---------------------------------------------------------------------------
# Replay cache (jti single-use)
# ---------------------------------------------------------------------------
_seen_jti: dict[str, float] = {}


def _jti_replayed(jti: str, exp: float) -> bool:
    now = time.time()
    for key, expires in list(_seen_jti.items()):
        if expires <= now:
            _seen_jti.pop(key, None)
    if len(_seen_jti) > 10_000:  # hard bound; prune oldest half under abuse
        for key, _ in sorted(_seen_jti.items(), key=lambda item: item[1])[:5_000]:
            _seen_jti.pop(key, None)
    if jti in _seen_jti:
        return True
    _seen_jti[jti] = min(exp, now + JTI_TTL_SECONDS)
    return False


def _legacy_admin_token() -> str | None:
    admin_token = os.getenv("ADMIN_TOKEN") or ""
    if not admin_token:
        try:
            admin_token = get_settings().admin_token or ""
        except Exception:  # noqa: BLE001 - settings must never break auth
            admin_token = ""
    return admin_token.strip() or None


def verify_control_assertion(
    assertion: str,
    *,
    method: str,
    path: str,
    body: bytes | None = None,
) -> bool:
    """Verify an ``X-Control-Assertion`` compact JWS against the request.

    Returns True only when the signature, claims, action scope, body hash and
    replay checks all pass. Any failure returns False (never raises).
    """
    control_plane_url = ""
    try:
        control_plane_url = get_settings().control_plane_url or ""
    except Exception:  # noqa: BLE001
        control_plane_url = ""
    if not control_plane_url:
        return False
    jwk = _fetch_public_jwk(control_plane_url)
    if not jwk:
        return False

    parts = (assertion or "").strip().split(".")
    if len(parts) != 3:
        return False
    header_b64, payload_b64, signature_b64 = parts
    try:
        header = _decode_json(_b64url_decode(header_b64))
        claims = _decode_json(_b64url_decode(payload_b64))
        signature = _b64url_decode(signature_b64)
    except (ValueError, binascii.Error):
        return False
    if not isinstance(header, dict) or not isinstance(claims, dict):
        return False
    if header.get("alg") != "EdDSA":
        return False
    if not _verify_signature(f"{header_b64}.{payload_b64}".encode(), signature, jwk):
        return False

    now = time.time()
    exp = claims.get("exp")
    iat = claims.get("iat")
    if not isinstance(exp, (int, float)) or now > float(exp):
        return False
    if isinstance(iat, (int, float)) and float(iat) > now + MAX_CLOCK_SKEW_SECONDS:
        return False
    if claims.get("iss") != ISSUER or claims.get("aud") != AUDIENCE:
        return False
    jti = claims.get("jti")
    if not isinstance(jti, str) or not jti or _jti_replayed(jti, float(exp)):
        return False
    if str(claims.get("act") or "") != act_for_path(method, path):
        return False
    bound_method = claims.get("method")
    if isinstance(bound_method, str) and bound_method.upper() != method.upper():
        return False
    bound_path = claims.get("path")
    if isinstance(bound_path, str) and bound_path != path:
        return False
    body_hash = claims.get("body_hash")
    if body_hash is not None:
        if not isinstance(body_hash, str):
            return False
        digest = hashlib.sha256(body or b"").hexdigest()
        if not hmac.compare_digest(body_hash, digest):
            return False
    return True


def _decode_json(raw: bytes) -> Any:
    import json

    return json.loads(raw.decode("utf-8"))


async def require_control_auth(request: Request) -> None:
    """FastAPI dependency: authenticate a control-plane call to this backend.

    Accepts either a valid control assertion (X-Control-Assertion) or the
    legacy ``Authorization: Bearer <ADMIN_TOKEN>``. Raises HTTPException(401)
    otherwise. The request body is read here and cached so route handlers can
    still parse it.
    """
    body = await request.body()
    path = request.url.path
    method = request.method

    assertion = request.headers.get(CONTROL_ASSERTION_HEADER) or ""
    if assertion and verify_control_assertion(assertion, method=method, path=path, body=body):
        return

    authorization = request.headers.get("authorization") or ""
    admin_token = _legacy_admin_token()
    if (
        admin_token
        and authorization.lower().startswith("bearer ")
        and hmac.compare_digest(authorization.split(" ", 1)[1].strip(), admin_token)
    ):
        return

    if assertion:
        log.warning("Rejected control assertion on %s %s (invalid or replayed)", method, path)
    raise HTTPException(status_code=401, detail="Control-plane authentication required")
