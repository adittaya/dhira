"""Personal API keys — generate, list and revoke bearer credentials.

A key authenticates every request as its owner (``X-API-Key`` header), inheriting all
their workspace memberships and — when the owner is an allowlisted admin — admin access.
The plaintext key is returned exactly once at creation and never stored or re-surfaced.
"""
from __future__ import annotations

from datetime import timedelta

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..auth import UserContext, get_current_user
from ..db import get_db
from ..errors import ApiError
from ..models import ApiKey, new_id, utcnow
from ..schemas import ApiKeyCreate, ApiKeyCreated, ApiKeyOut
from ..security import generate_api_key

router = APIRouter(prefix="/api/v1/api-keys", tags=["api-keys"])


@router.post("", response_model=ApiKeyCreated, status_code=201)
def create_api_key(
    payload: ApiKeyCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    plaintext, prefix, key_hash = generate_api_key()
    expires_at = utcnow() + timedelta(days=payload.expires_in_days) if payload.expires_in_days else None
    row = ApiKey(
        id=new_id(),
        user_id=user.id,
        name=payload.name,
        key_prefix=prefix,
        key_hash=key_hash,
        email=user.email or "",
        provider=user.provider or "",
        expires_at=expires_at,
    )
    db.add(row)
    audit(db, action="api_key.created", actor_id=user.id, resource_type="api_key",
          resource_id=row.id, metadata={"name": payload.name}, commit=False)
    db.commit()
    return ApiKeyCreated(**ApiKeyOut.model_validate(row).model_dump(), key=plaintext)


@router.get("", response_model=list[ApiKeyOut])
def list_api_keys(
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return db.scalars(
        select(ApiKey).where(ApiKey.user_id == user.id).order_by(ApiKey.created_at.desc())
    ).all()


@router.delete("/{key_id}", response_model=ApiKeyOut)
def revoke_api_key(
    key_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = db.scalar(select(ApiKey).where(ApiKey.id == key_id, ApiKey.user_id == user.id))
    if row is None:
        raise ApiError(404, "not_found", "API key not found")
    row.revoked_at = utcnow()
    audit(db, action="api_key.revoked", actor_id=user.id, resource_type="api_key",
          resource_id=row.id, commit=False)
    db.commit()
    return row