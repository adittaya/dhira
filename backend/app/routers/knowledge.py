"""Knowledge sources with Google Drive as a first-class, explicitly selected source."""
from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.google import GoogleAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import ConnectorAccount, KnowledgeDocument, KnowledgeSource, Workspace, new_id
from ..schemas import KnowledgeDocumentOut, KnowledgeSourceCreate, KnowledgeSourceOut
from ..security import decrypt_secret, encrypt_secret
from ..services.knowledge import sync_source

router = APIRouter(prefix="/api/v1", tags=["knowledge"])


def _source(db: Session, user: UserContext, source_id: str) -> KnowledgeSource:
    source = db.get(KnowledgeSource, source_id)
    if not source:
        raise ApiError(404, "not_found", "Knowledge source not found")
    assert_workspace_access(db, user.id, source.workspace_id)
    return source


@router.get("/workspaces/{workspace_id}/knowledge-sources", response_model=list[KnowledgeSourceOut])
def list_sources(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                 ws: Workspace = Depends(get_workspace)):
    return db.scalars(select(KnowledgeSource).where(KnowledgeSource.workspace_id == workspace_id)).all()


@router.post("/workspaces/{workspace_id}/knowledge-sources", response_model=KnowledgeSourceOut, status_code=201)
def create_source(workspace_id: str, payload: KnowledgeSourceCreate, user: UserContext = Depends(get_current_user),
                  db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    selector = dict(payload.selector)
    account = db.scalar(
        select(ConnectorAccount).where(
            ConnectorAccount.workspace_id == workspace_id,
            ConnectorAccount.provider == "google_drive",
            ConnectorAccount.status == "connected",
        )
    )
    if account and account.encrypted_token_ref and "encrypted_access_token" not in selector:
        selector["encrypted_access_token"] = encrypt_secret(decrypt_secret(account.encrypted_token_ref))
    source = KnowledgeSource(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id, name=payload.name,
        source_type=payload.source_type, provider=payload.provider, selector=selector,
    )
    db.add(source)
    audit(db, action="knowledge_source.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="knowledge_source", resource_id=source.id,
          metadata={"file_count": len(selector.get("file_ids", []))}, commit=False)
    db.commit()
    return source


@router.post("/knowledge-sources/google-drive/authorize")
def drive_authorize(workspace_id: str, user: UserContext = Depends(get_current_user),
                    db: Session = Depends(get_db), settings: Settings = Depends(get_settings),
                    ws: Workspace = Depends(get_workspace)):
    """Return the Picker configuration after an explicit Drive connection."""
    account = db.scalar(
        select(ConnectorAccount).where(
            ConnectorAccount.workspace_id == workspace_id,
            ConnectorAccount.provider == "google_drive",
            ConnectorAccount.status == "connected",
        )
    )
    if not account:
        raise ApiError(400, "drive_not_connected", "Connect Google Drive first")
    return {
        "connected": True,
        # The browser Picker key is a public identifier; expose only whether it is
        # configured, never the value itself (secrets stay server-side).
        "picker_configured": bool(settings.secret("GOOGLE_DRIVE_API_KEY")),
        "scope": "https://www.googleapis.com/auth/drive.file",
        "import_mode": "selective_picker",
        "note": "Only files the user explicitly picks are indexed.",
    }


@router.post("/knowledge-sources/{source_id}/sync")
async def sync(source_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
               settings: Settings = Depends(get_settings)):
    source = _source(db, user, source_id)
    adapter = GoogleAdapter(settings)
    indexed = await sync_source(db, source, settings, adapter)
    return {"status": source.status, "documents_indexed": indexed, "error": source.error}


@router.get("/knowledge-sources/{source_id}/documents", response_model=list[KnowledgeDocumentOut])
def documents(source_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    _source(db, user, source_id)
    return db.scalars(
        select(KnowledgeDocument).where(KnowledgeDocument.source_id == source_id)
    ).all()


@router.delete("/knowledge-sources/{source_id}", status_code=204)
def delete_source(source_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    source = _source(db, user, source_id)
    source.status = "removed"
    source.selector = {}
    audit(db, action="knowledge_source.removed", actor_id=user.id, workspace_id=source.workspace_id,
          resource_type="knowledge_source", resource_id=source.id)
    return None
