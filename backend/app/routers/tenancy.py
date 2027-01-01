"""Organisation / workspace context endpoints."""
from __future__ import annotations

from fastapi import APIRouter, Depends, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..auth import UserContext, ensure_profile, get_current_user
from ..db import get_db
from ..deps import ensure_dev_tenant
from ..errors import ApiError
from ..models import Organisation, OrganisationMember, Workspace, WorkspaceMember, new_id
from ..schemas import OrganisationCreate, OrganisationOut, WorkspaceCreate, WorkspaceOut, WorkspaceUpdate

router = APIRouter(prefix="/api/v1/workspaces", tags=["tenancy"])


@router.get("/organisations", response_model=list[OrganisationOut])
def list_organisations(user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    ensure_profile(db, user)
    rows = db.scalars(
        select(Organisation)
        .join(OrganisationMember, OrganisationMember.organisation_id == Organisation.id)
        .where(OrganisationMember.user_id == user.id, OrganisationMember.status == "active")
    ).all()
    if not rows:
        ensure_dev_tenant(db, user.id)
        rows = db.scalars(select(Organisation).where(Organisation.owner_id == user.id)).all()
    return rows


@router.post("/organisations", response_model=OrganisationOut, status_code=status.HTTP_201_CREATED)
def create_organisation(payload: OrganisationCreate, user: UserContext = Depends(get_current_user),
                        db: Session = Depends(get_db)):
    org = Organisation(id=new_id(), name=payload.name, owner_id=user.id)
    db.add(org)
    db.flush()
    db.add(OrganisationMember(id=new_id(), organisation_id=org.id, user_id=user.id, role="owner"))
    audit(db, action="organisation.created", actor_id=user.id, resource_type="organisation",
          resource_id=org.id, metadata={"name": payload.name})
    return org


@router.get("", response_model=list[WorkspaceOut])
def list_workspaces(user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    rows = db.scalars(
        select(Workspace)
        .join(WorkspaceMember, WorkspaceMember.workspace_id == Workspace.id)
        .where(WorkspaceMember.user_id == user.id, WorkspaceMember.status == "active")
    ).all()
    if not rows:
        ws = ensure_dev_tenant(db, user.id)
        return [ws]
    return rows


@router.post("", response_model=WorkspaceOut, status_code=status.HTTP_201_CREATED)
def create_workspace(payload: WorkspaceCreate, user: UserContext = Depends(get_current_user),
                     db: Session = Depends(get_db)):
    member = db.scalar(
        select(OrganisationMember).where(
            OrganisationMember.organisation_id == payload.organisation_id,
            OrganisationMember.user_id == user.id,
            OrganisationMember.status == "active",
            OrganisationMember.role.in_(["owner", "admin"]),
        )
    )
    if not member:
        raise ApiError(403, "forbidden", "Only organisation owners/admins can create workspaces")
    if db.scalar(select(Workspace).where(Workspace.organisation_id == payload.organisation_id,
                                         Workspace.slug == payload.slug)):
        raise ApiError(409, "slug_exists", "Workspace slug already exists in this organisation")
    ws = Workspace(id=new_id(), organisation_id=payload.organisation_id, name=payload.name,
                   slug=payload.slug, created_by=user.id)
    db.add(ws)
    db.flush()
    db.add(WorkspaceMember(id=new_id(), workspace_id=ws.id, user_id=user.id, role="owner"))
    audit(db, action="workspace.created", actor_id=user.id, workspace_id=ws.id,
          resource_type="workspace", resource_id=ws.id)
    return ws


@router.patch("/{workspace_id}", response_model=WorkspaceOut)
def update_workspace(workspace_id: str, payload: WorkspaceUpdate, user: UserContext = Depends(get_current_user),
                     db: Session = Depends(get_db)):
    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == workspace_id,
            WorkspaceMember.user_id == user.id,
            WorkspaceMember.status == "active",
            WorkspaceMember.role.in_(["owner", "admin"]),
        )
    )
    if not member:
        raise ApiError(403, "forbidden", "Only workspace owners/admins can change workspace settings")
    ws = db.get(Workspace, workspace_id)
    if not ws:
        raise ApiError(404, "not_found", "Workspace not found")
    if payload.name is not None:
        ws.name = payload.name.strip()
    db.commit()
    audit(db, action="workspace.updated", actor_id=user.id, workspace_id=ws.id,
          resource_type="workspace", resource_id=ws.id)
    return ws
