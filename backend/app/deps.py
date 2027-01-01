"""Authorization dependencies — membership and role checks on every tenant-scoped route."""
from __future__ import annotations

from fastapi import Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from .auth import UserContext, get_current_user
from .config import Settings, get_settings
from .db import get_db
from .errors import ApiError
from .models import Organisation, OrganisationMember, Workspace, WorkspaceMember, new_id


def ensure_dev_tenant(db: Session, user_id: str) -> Workspace:
    """Create a deterministic personal org/workspace for local development."""
    org = db.scalar(select(Organisation).where(Organisation.owner_id == user_id, Organisation.name == "My Organisation"))
    if not org:
        org = Organisation(id=new_id(), name="My Organisation", owner_id=user_id)
        db.add(org)
        db.flush()
        db.add(OrganisationMember(id=new_id(), organisation_id=org.id, user_id=user_id, role="owner"))
    ws = db.scalar(select(Workspace).where(Workspace.organisation_id == org.id, Workspace.slug == "default"))
    if not ws:
        ws = Workspace(id=new_id(), organisation_id=org.id, name="Default", slug="default", created_by=user_id)
        db.add(ws)
        db.flush()
        db.add(WorkspaceMember(id=new_id(), workspace_id=ws.id, user_id=user_id, role="owner"))
    db.commit()
    return ws


def get_workspace(
    workspace_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Workspace:
    ws = db.get(Workspace, workspace_id)
    if not ws:
        # Unknown IDs are never silently substituted with another workspace, even in dev mode.
        raise ApiError(404, "not_found", "Workspace not found")
    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == ws.id,
            WorkspaceMember.user_id == user.id,
            WorkspaceMember.status == "active",
        )
    )
    if not member:
        # Owners of the parent organisation implicitly have workspace access.
        org_member = db.scalar(
            select(OrganisationMember).where(
                OrganisationMember.organisation_id == ws.organisation_id,
                OrganisationMember.user_id == user.id,
                OrganisationMember.status == "active",
                OrganisationMember.role.in_(["owner", "admin"]),
            )
        )
        if not org_member:
            raise ApiError(403, "forbidden", "You are not a member of this workspace")
    return ws


def assert_workspace_access(db: Session, user_id: str, workspace_id: str) -> None:
    """Every lookup by ID includes an authorization predicate — no unscoped get()."""
    ws = db.get(Workspace, workspace_id)
    if not ws:
        raise ApiError(404, "not_found", "Resource not found")
    member = db.scalar(
        select(WorkspaceMember).where(
            WorkspaceMember.workspace_id == workspace_id,
            WorkspaceMember.user_id == user_id,
            WorkspaceMember.status == "active",
        )
    )
    if not member:
        org_member = db.scalar(
            select(OrganisationMember).where(
                OrganisationMember.organisation_id == ws.organisation_id,
                OrganisationMember.user_id == user_id,
                OrganisationMember.status == "active",
                OrganisationMember.role.in_(["owner", "admin"]),
            )
        )
        if not org_member:
            raise ApiError(404, "not_found", "Resource not found")


def require_google_admin(
    user: UserContext = Depends(get_current_user),
    settings: Settings = Depends(get_settings),
) -> UserContext:
    """Admin gate for allowlisted Google accounts and verified allowlisted developer email accounts."""
    if user.provider not in {"google", "email"}:
        raise ApiError(403, "google_required", "Google sign-in is required")
    if user.provider == "email" and not user.email_verified:
        raise ApiError(403, "google_required", "Email verification is required")
    if not settings.admin_allowed_emails:
        raise ApiError(503, "admin_not_configured", "Admin allowlist is not configured")
    if not user.email or user.email.strip().lower() not in settings.admin_allowed_emails:
        raise ApiError(403, "admin_forbidden", "This account is not an administrator")
    return user
