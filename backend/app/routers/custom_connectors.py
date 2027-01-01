"""Workspace-authored connector descriptors.

These are no-credential definitions: display metadata, a public base URL, a test
request shape and optional agent knowledge. Users enter credential values only
when they connect a real account; this API never accepts or returns secrets.
"""
from __future__ import annotations

from fastapi import APIRouter, Depends, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..auth import UserContext, get_current_user
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import CustomConnector, Workspace, new_id
from ..schemas import (
    CustomConnectorCreate,
    CustomConnectorOut,
    CustomConnectorUpdate,
)

router = APIRouter(prefix="/api/v1", tags=["connectors"])


def _connector(db: Session, user: UserContext, connector_id: str) -> CustomConnector:
    row = db.get(CustomConnector, connector_id)
    if not row:
        raise ApiError(404, "not_found", "Custom connector not found")
    assert_workspace_access(db, user.id, row.workspace_id)
    return row


@router.get(
    "/workspaces/{workspace_id}/custom-connectors",
    response_model=list[CustomConnectorOut],
)
def list_custom_connectors(
    workspace_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
):
    return db.scalars(
        select(CustomConnector)
        .where(CustomConnector.workspace_id == workspace_id)
        .order_by(CustomConnector.name)
    ).all()


@router.post(
    "/workspaces/{workspace_id}/custom-connectors",
    response_model=CustomConnectorOut,
    status_code=status.HTTP_201_CREATED,
)
def create_custom_connector(
    workspace_id: str,
    payload: CustomConnectorCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
):
    row = CustomConnector(
        id=new_id(), workspace_id=workspace_id, created_by=user.id,
        **payload.model_dump(),
    )
    db.add(row)
    audit(db, action="custom_connector.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="custom_connector", resource_id=row.id, metadata={"name": row.name})
    db.commit()
    return row


@router.get("/custom-connectors/{connector_id}", response_model=CustomConnectorOut)
def get_custom_connector(
    connector_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return _connector(db, user, connector_id)


@router.patch("/custom-connectors/{connector_id}", response_model=CustomConnectorOut)
def update_custom_connector(
    connector_id: str,
    payload: CustomConnectorUpdate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = _connector(db, user, connector_id)
    for field, value in payload.model_dump(exclude_unset=True).items():
        setattr(row, field, value)
    audit(db, action="custom_connector.updated", actor_id=user.id, workspace_id=row.workspace_id,
          resource_type="custom_connector", resource_id=row.id,
          metadata={"fields": sorted(payload.model_dump(exclude_unset=True))})
    db.commit()
    return row


@router.delete("/custom-connectors/{connector_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_custom_connector(
    connector_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = _connector(db, user, connector_id)
    workspace_id = row.workspace_id
    db.delete(row)
    audit(db, action="custom_connector.deleted", actor_id=user.id, workspace_id=workspace_id,
          resource_type="custom_connector", resource_id=connector_id)
    db.commit()
    return None
