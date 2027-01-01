"""Health / readiness endpoints."""
from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy import text
from sqlalchemy.orm import Session

from .. import __version__
from ..config import Settings, get_settings
from ..db import get_db

router = APIRouter(tags=["health"])


@router.get("/health", summary="Liveness")
def health(settings: Settings = Depends(get_settings)) -> dict:
    return {"status": "ok", "service": "dhira", "version": __version__, "environment": settings.environment}


@router.get("/ready", summary="Readiness (checks database)")
def ready(db: Session = Depends(get_db)) -> dict:
    try:
        db.execute(text("SELECT 1"))
    except Exception as exc:  # noqa: BLE001
        return {"status": "degraded", "database": f"unavailable ({exc.__class__.__name__})"}
    return {"status": "ready", "database": "ok"}
