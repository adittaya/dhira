"""Google-only authentication and admin allowlist tests."""
from __future__ import annotations

import jwt
import pytest

from app.auth import UserContext, decode_supabase_token
from app.config import Settings
from app.deps import require_google_admin
from app.errors import ApiError


def _settings(*emails: str) -> Settings:
    return Settings(admin_allowed_emails=frozenset(emails))


def test_admin_accepts_allowed_google_account() -> None:
    user = UserContext(id="u-1", email="Owner@Example.com", provider="google", email_verified=True)

    result = require_google_admin(user, _settings("owner@example.com"))

    assert result is user


def test_admin_rejects_non_google_account() -> None:
    user = UserContext(id="u-1", email="owner@example.com", provider="password")

    with pytest.raises(ApiError) as exc:
        require_google_admin(user, _settings("owner@example.com"))
    assert exc.value.status == 403


def test_admin_accepts_allowed_verified_email_account() -> None:
    user = UserContext(id="u-dev", email="dev-admin@dhira.dev", provider="email", email_verified=True)

    result = require_google_admin(user, _settings("dev-admin@dhira.dev"))

    assert result is user


def test_admin_rejects_unverified_email_account() -> None:
    user = UserContext(id="u-dev", email="dev-admin@dhira.dev", provider="email", email_verified=False)

    with pytest.raises(ApiError) as exc:
        require_google_admin(user, _settings("dev-admin@dhira.dev"))
    assert exc.value.status == 403


def test_admin_rejects_unlisted_email_account() -> None:
    user = UserContext(id="u-dev", email="other@example.com", provider="email", email_verified=True)

    with pytest.raises(ApiError) as exc:
        require_google_admin(user, _settings("dev-admin@dhira.dev"))
    assert exc.value.code == "admin_forbidden"


def test_admin_rejects_unlisted_google_account() -> None:
    user = UserContext(id="u-1", email="other@example.com", provider="google")

    with pytest.raises(ApiError) as exc:
        require_google_admin(user, _settings("owner@example.com"))
    assert exc.value.code == "admin_forbidden"


def test_admin_requires_allowlist_configuration() -> None:
    user = UserContext(id="u-1", email="owner@example.com", provider="google")

    with pytest.raises(ApiError) as exc:
        require_google_admin(user, _settings())
    assert exc.value.status == 503


def test_supabase_token_provider_is_read_from_google_claim() -> None:
    settings = Settings(
        secrets={"SUPABASE_JWT_SECRET": "test-only-signing-key-with-32-bytes-min"},
        supabase_url="https://example.supabase.co",
    )
    token = jwt.encode(
        {
            "sub": "u-1",
            "email": "owner@example.com",
            "app_metadata": {"provider": "google", "providers": ["google"]},
            "email_verified": True,
            "iss": "https://example.supabase.co/auth/v1",
        },
        "test-only-signing-key-with-32-bytes-min",
        algorithm="HS256",
    )

    user = decode_supabase_token(token, settings)

    assert user.provider == "google"
    assert user.email_verified is True


def test_supabase_token_reads_email_verified_from_user_metadata_fallback() -> None:
    settings = Settings(
        secrets={"SUPABASE_JWT_SECRET": "test-only-signing-key-with-32-bytes-min"},
        supabase_url="https://example.supabase.co",
    )
    token = jwt.encode(
        {
            "sub": "u-dev",
            "email": "dev-admin@dhira.dev",
            "app_metadata": {"provider": "email", "providers": ["email"]},
            "user_metadata": {"email_verified": True},
            "iss": "https://example.supabase.co/auth/v1",
        },
        "test-only-signing-key-with-32-bytes-min",
        algorithm="HS256",
    )

    user = decode_supabase_token(token, settings)

    assert user.provider == "email"
    assert user.email_verified is True


def test_supabase_token_without_google_claim_is_not_google() -> None:
    settings = Settings(
        secrets={"SUPABASE_JWT_SECRET": "test-only-signing-key-with-32-bytes-min"},
        supabase_url="https://example.supabase.co",
    )
    token = jwt.encode(
        {
            "sub": "u-1",
            "email": "owner@example.com",
            "app_metadata": {"provider": "password"},
            "iss": "https://example.supabase.co/auth/v1",
        },
        "test-only-signing-key-with-32-bytes-min",
        algorithm="HS256",
    )

    user = decode_supabase_token(token, settings)

    assert user.provider != "google"
