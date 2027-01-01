"""Supabase JWT validation. Accepts Google sessions and allowlisted verified email sessions."""
from __future__ import annotations

import logging
import time
from dataclasses import dataclass
from datetime import UTC
from typing import Any

import httpx
import jwt
from fastapi import Depends, Header, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from .config import Settings, get_settings
from .db import get_db
from .models import ApiKey, Profile, utcnow
from .security import hash_api_key, redact

log = logging.getLogger(__name__)

_jwks_cache: dict[str, tuple[float, dict[str, Any]]] = {}


@dataclass(frozen=True, slots=True)
class UserContext:
    id: str
    email: str | None = None
    claims: dict = None  # type: ignore[assignment]
    provider: str | None = None
    email_verified: bool = False


def _jwks(supabase_url: str) -> dict[str, Any]:
    cached = _jwks_cache.get(supabase_url)
    if cached and time.time() - cached[0] < 3600:
        return cached[1]
    url = supabase_url.rstrip("/") + "/auth/v1/.well-known/jwks.json"
    with httpx.Client(timeout=10) as client:
        response = client.get(url)
        response.raise_for_status()
        data = response.json()
    _jwks_cache[supabase_url] = (time.time(), data)
    return data


def _token_provider(payload: dict) -> str | None:
    metadata = payload.get("app_metadata") or {}
    providers = metadata.get("providers") or []
    if metadata.get("provider"):
        return str(metadata["provider"])
    if isinstance(providers, list) and len(providers) == 1:
        return str(providers[0])
    return None


def decode_supabase_token(token: str, settings: Settings) -> UserContext:
    try:
        header = jwt.get_unverified_header(token)
    except Exception as exc:
        raise HTTPException(status_code=401, detail="Invalid token") from exc

    issuer = settings.supabase_url.rstrip("/") + "/auth/v1"
    options = {"verify_aud": False}
    try:
        alg = header.get("alg")
        if alg == "HS256":
            secret = settings.secret("SUPABASE_JWT_SECRET")
            if not secret:
                raise HTTPException(status_code=401, detail="Token verification not configured")
            payload = jwt.decode(token, secret, algorithms=["HS256"], issuer=issuer, options=options)
        elif alg in {"RS256", "ES256"}:
            keys = _jwks(settings.supabase_url)
            jwk = next((k for k in keys.get("keys", []) if k.get("kid") == header.get("kid")), None)
            if not jwk:
                raise HTTPException(status_code=401, detail="Unknown signing key")
            public_key = jwt.PyJWK.from_dict(jwk).key
            payload = jwt.decode(token, public_key, algorithms=[alg], issuer=issuer, options=options)
        else:
            raise HTTPException(status_code=401, detail="Unsupported token algorithm")
    except jwt.PyJWTError as exc:
        log.info("JWT validation failed: %s", type(exc).__name__)
        raise HTTPException(status_code=401, detail="Invalid or expired token") from exc

    subject = payload.get("sub")
    if not subject:
        raise HTTPException(status_code=401, detail="Token missing subject")
    user_metadata = payload.get("user_metadata") or {}
    email_verified = bool(
        payload.get("email_verified")
        if "email_verified" in payload
        else user_metadata.get("email_verified", False)
    )
    return UserContext(
        id=str(subject),
        email=payload.get("email"),
        claims=redact(payload),
        provider=_token_provider(payload),
        email_verified=email_verified,
    )


def ensure_profile(db: Session, user: UserContext) -> Profile:
    profile = db.get(Profile, user.id)
    if profile is None:
        profile = Profile(
            id=user.id,
            display_name=(user.email or "User").split("@")[0],
            preferences={"appearance": "system"},
        )
        db.add(profile)
        db.commit()
    return profile


def authenticate_api_key(db: Session, key: str) -> UserContext | None:
    """Resolve an ``X-API-Key`` credential to its owner.

    Returns ``None`` for unknown, revoked or expired keys so the caller can reject them.
    The owner's snapshotted email/provider are restored so the admin allowlist gate and
    every workspace-membership check keep working unchanged.
    """
    if not key:
        return None
    row = db.scalar(select(ApiKey).where(ApiKey.key_hash == hash_api_key(key)))
    if row is None or row.revoked_at is not None:
        return None
    if row.expires_at is not None:
        expires = row.expires_at if row.expires_at.tzinfo else row.expires_at.replace(tzinfo=UTC)
        if expires < utcnow():
            return None
    row.last_used_at = utcnow()
    db.commit()
    return UserContext(
        id=row.user_id,
        email=row.email or None,
        claims={},
        provider=row.provider or None,
        email_verified=row.provider in {"google", "email"},
    )


def _is_allowed_provider(user: UserContext, settings: Settings) -> bool:
    if user.provider == "google":
        return True
    return bool(
        user.provider == "email"
        and user.email_verified
        and user.email
        and user.email.strip().lower() in settings.admin_allowed_emails
    )


def get_current_user(
    authorization: str | None = Header(default=None),
    x_dev_user_id: str | None = Header(default=None, alias="X-Dev-User-Id"),
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> UserContext:
    if x_api_key:
        user = authenticate_api_key(db, x_api_key)
        if user is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid, expired, or revoked API key",
                headers={"WWW-Authenticate": "Bearer"},
            )
        if not _is_allowed_provider(user, settings):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Google sign-in or an allowlisted verified email account is required",
            )
        ensure_profile(db, user)
        return user

    if authorization and authorization.lower().startswith("bearer "):
        user = decode_supabase_token(authorization.split(" ", 1)[1].strip(), settings)
        if not _is_allowed_provider(user, settings):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Google sign-in or an allowlisted verified email account is required",
            )
        ensure_profile(db, user)
        return user

    # Explicit local/test-only escape hatch. Disabled by default in production.
    if settings.dev_auth_enabled and not settings.has_real_supabase_secrets:
        user = UserContext(
            id=x_dev_user_id or "dev-user-001",
            email="dev@example.local",
            provider="google",
            email_verified=True,
        )
        ensure_profile(db, user)
        return user

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Authorization Bearer token required",
        headers={"WWW-Authenticate": "Bearer"},
    )
