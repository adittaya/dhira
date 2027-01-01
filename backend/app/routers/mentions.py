from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from ..auth import UserContext, get_current_user
from ..db import get_db
from ..deps import get_workspace
from ..models import Workspace
from ..services.mentions import search_mentions

router = APIRouter(prefix="/api/v1", tags=["mentions"])


@router.get("/workspaces/{workspace_id}/mentions")
def list_mentions(
    workspace_id: str,
    q: str = "",
    types: str = "",
    limit: int = 40,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
) -> dict:
    items = search_mentions(db, ws.id, q, limit)
    allowed = {part.strip().lower() for part in types.split(",") if part.strip()}
    if allowed:
        items = [item for item in items if item["type"] in allowed]
    return {"items": items}
