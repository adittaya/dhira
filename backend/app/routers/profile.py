"""Signed-in user profile and appearance preferences."""
from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from ..audit import audit
from ..auth import UserContext, get_current_user
from ..db import get_db
from ..models import Profile
from ..schemas import ProfileOut, ProfileUpdate

router = APIRouter(prefix="/api/v1", tags=["profile"])


@router.get("/me", response_model=ProfileOut)
def get_me(user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    profile = db.get(Profile, user.id)
    if not profile:  # get_current_user normally ensures it, but keep this endpoint self-contained.
        from ..auth import ensure_profile
        return ensure_profile(db, user)
    return profile


@router.patch("/me", response_model=ProfileOut)
def update_me(payload: ProfileUpdate, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    from ..auth import ensure_profile
    profile = ensure_profile(db, user)
    for field in ("display_name", "avatar_url"):
        value = getattr(payload, field)
        if value is not None:
            setattr(profile, field, value)
    if payload.preferences is not None:
        profile.preferences = {**profile.preferences, **payload.preferences}
    audit(db, action="profile.updated", actor_id=user.id, resource_type="profile", resource_id=user.id,
          metadata={"fields": sorted(k for k, v in payload.model_dump().items() if v is not None)})
    return profile
