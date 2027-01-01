"""User-facing catalog of admin-activated chat models."""
from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from ..auth import UserContext, get_current_user
from ..db import get_db
from ..schemas import ActivatedModelsOut
from ..services.model_management import activated_models
from ..services.platform_settings import get_json

router = APIRouter(prefix="/api/v1/models", tags=["models"])


@router.get("/activated", response_model=ActivatedModelsOut)
def list_activated_models(
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    policy = get_json(db, "model_policy")
    return ActivatedModelsOut(
        models=[item for item in activated_models(db)],
        default_provider=policy.get("provider"),
        default_model=policy.get("model"),
    )
