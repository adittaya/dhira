"""Ed25519 control assertion verification (manager -> backend auth)."""
from __future__ import annotations

import base64
import hashlib
import json
import time
import uuid

import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

from app import control_auth
from app.control_auth import (
    act_for_path,
    verify_control_assertion,
)


def _b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


@pytest.fixture()
def keypair():
    private_key = Ed25519PrivateKey.generate()
    public_bytes = private_key.public_key().public_bytes_raw()
    jwk = {"kty": "OKP", "crv": "Ed25519", "x": _b64url(public_bytes), "alg": "EdDSA"}
    return private_key, jwk


@pytest.fixture(autouse=True)
def _isolate(monkeypatch, keypair):
    """Fresh replay cache + stubbed control-plane JWK fetch for every test."""
    private_key, jwk = keypair
    monkeypatch.setattr(control_auth, "_seen_jti", {})
    monkeypatch.setattr(control_auth, "_cached_jwk", jwk)
    monkeypatch.setattr(control_auth, "_cached_jwk_fetched_at", time.time())

    class _Settings:
        control_plane_url = "https://control.example"

    monkeypatch.setattr(control_auth, "get_settings", lambda: _Settings())
    return private_key


def sign_assertion(private_key, claims: dict, header: dict | None = None) -> str:
    header = header or {"alg": "EdDSA", "typ": "JWT"}
    signing_input = f"{_b64url(json.dumps(header).encode())}.{_b64url(json.dumps(claims).encode())}"
    signature = private_key.sign(signing_input.encode())
    return f"{signing_input}.{_b64url(signature)}"


def make_assertion(
    private_key,
    *,
    act: str = "activity.read",
    method: str = "GET",
    path: str = "/api/v1/infra/activity",
    body: bytes | None = None,
    ttl: int = 120,
    iat_offset: int = 0,
    iss: str = "dhira-control",
    aud: str = "dhira-backend",
    include_jti: bool = True,
) -> str:
    now = int(time.time()) + iat_offset
    claims = {
        "iss": iss,
        "aud": aud,
        "act": act,
        "iat": now,
        "exp": now + ttl,
    }
    if include_jti:
        claims["jti"] = str(uuid.uuid4())
    if method:
        claims["method"] = method.upper()
    if path:
        claims["path"] = path
    if body is not None:
        claims["body_hash"] = hashlib.sha256(body).hexdigest()
    return sign_assertion(private_key, claims)


def test_act_for_path_mapping():
    assert act_for_path("POST", "/api/v1/infra/token/activate") == "token.activate"
    assert act_for_path("POST", "/api/v1/infra/token/revoke") == "token.revoke"
    assert act_for_path("GET", "/api/v1/infra/token/status") == "token.status"
    assert act_for_path("POST", "/api/v1/infra/register") == "register"
    assert act_for_path("GET", "/api/v1/infra/activity") == "activity.read"
    assert act_for_path("POST", "/api/v1/infra/activity/heartbeat") == "activity.heartbeat"
    assert act_for_path("POST", "/api/v1/infra/events") == "operations.sync"
    assert act_for_path("POST", "/api/v1/infra/events/import") == "operations.sync"
    assert act_for_path("POST", "/api/v1/infra/operations") == "operations.sync"
    assert act_for_path("POST", "/api/v1/infra/operations/op-1/complete") == "operations.sync"
    assert act_for_path("POST", "/api/v1/infra/operations/op-1/flush") == "operations.sync"
    assert act_for_path("POST", "/api/v1/infra/logs/flush") == "logs.flush"
    assert act_for_path("POST", "/api/v1/internal/shutdown") == "shutdown"
    assert act_for_path("GET", "/api/v1/infra/runners") == "infra.admin"


def test_valid_assertion_accepted(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key)
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is True


def test_valid_assertion_with_body_hash(keypair):
    private_key, _ = keypair
    body = json.dumps({"token": "t", "ttl_seconds": 60}).encode()
    assertion = make_assertion(
        private_key,
        act="token.activate",
        method="POST",
        path="/api/v1/infra/token/activate",
        body=body,
    )
    assert verify_control_assertion(assertion, method="POST", path="/api/v1/infra/token/activate", body=body) is True


def test_tampered_body_rejected(keypair):
    private_key, _ = keypair
    body = b'{"a": 1}'
    assertion = make_assertion(
        private_key,
        act="token.activate",
        method="POST",
        path="/api/v1/infra/token/activate",
        body=body,
    )
    assert (
        verify_control_assertion(
            assertion,
            method="POST",
            path="/api/v1/infra/token/activate",
            body=b'{"a": 2}',
        )
        is False
    )


def test_expired_assertion_rejected(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key, iat_offset=-600, ttl=60)
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False


def test_wrong_act_rejected(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key, act="shutdown", method="GET", path="/api/v1/infra/activity")
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False


def test_wrong_audience_or_issuer_rejected(keypair):
    private_key, _ = keypair
    bad_aud = make_assertion(private_key, aud="other-service")
    assert verify_control_assertion(bad_aud, method="GET", path="/api/v1/infra/activity") is False
    bad_iss = make_assertion(private_key, iss="attacker")
    assert verify_control_assertion(bad_iss, method="GET", path="/api/v1/infra/activity") is False


def test_method_and_path_binding_enforced(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key, method="POST", path="/api/v1/infra/register")
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False
    assert verify_control_assertion(assertion, method="POST", path="/api/v1/infra/token/activate") is False


def test_replayed_assertion_rejected(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key)
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is True
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False


def test_assertion_without_jti_rejected(keypair):
    private_key, _ = keypair
    assertion = make_assertion(private_key, include_jti=False)
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False


def test_forged_signature_rejected(keypair, monkeypatch):
    private_key, _ = keypair
    attacker_key = Ed25519PrivateKey.generate()
    assertion = make_assertion(attacker_key)
    # The JWK still points at the real control-plane key; signature must fail.
    assert verify_control_assertion(assertion, method="GET", path="/api/v1/infra/activity") is False


def test_unreachable_public_key_fails_closed(monkeypatch):
    monkeypatch.setattr(control_auth, "_cached_jwk", None)
    monkeypatch.setattr(control_auth, "_cached_jwk_fetched_at", 0.0)
    monkeypatch.setattr(control_auth, "_fetch_public_jwk", lambda url: None)
    assert verify_control_assertion("a.b.c", method="GET", path="/api/v1/infra/activity") is False


def test_legacy_admin_token_fallback(client, monkeypatch):
    """Static ADMIN_TOKEN deployments keep working when no assertion is sent."""
    monkeypatch.setenv("ADMIN_TOKEN", "legacy-token")
    headers = {"Authorization": "Bearer legacy-token"}
    response = client.get("/api/v1/infra/token/status", headers=headers)
    assert response.status_code == 200
    assert response.json()["ok"] is True


def test_garbage_assertion_without_admin_token_rejected(client, monkeypatch):
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    monkeypatch.setattr("app.main.app.state.admin_token", None)
    headers = {"X-Control-Assertion": "not.a.realassertion"}
    response = client.get("/api/v1/infra/token/status", headers=headers)
    assert response.status_code == 401


def test_no_auth_without_admin_token_rejected(client, monkeypatch):
    monkeypatch.delenv("ADMIN_TOKEN", raising=False)
    monkeypatch.setattr("app.main.app.state.admin_token", None)
    response = client.get("/api/v1/infra/token/status")
    assert response.status_code == 401
