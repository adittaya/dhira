"""Tenant-scoped uploads held in connected object storage for a short context window."""
from __future__ import annotations

import re
from datetime import date
from uuid import uuid4

import mimetypes
from pathlib import Path

from fastapi import APIRouter, Depends, File, UploadFile
from fastapi.responses import Response
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..adapters.storage import StorageError, get_storage
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import Skill, SkillFile, UploadedFile, Workspace, new_id
from ..schemas import UploadedFileOut, UploadPresignOut, UploadPresignRequest
from ..services.platform_settings import effective_quota_bytes, effective_retention_days
from ..services.retention import expires_at

router = APIRouter(prefix="/api/v1", tags=["uploads"])
CHUNK_SIZE = 1024 * 1024


def _out(
    row: UploadedFile,
    settings: Settings,
    db: Session | None = None,
    include_download_url: bool = False,
) -> dict:
    retention = effective_retention_days(db, settings) if db is not None else settings.upload_retention_days
    result = {
        "id": row.id,
        "workspace_id": row.workspace_id,
        "storage_key": row.storage_key,
        "file_name": row.file_name,
        "mime_type": row.mime_type,
        "size": row.size,
        "status": row.status,
        "created_at": row.created_at,
        "expires_at": expires_at(row, settings, retention),
    }
    if include_download_url:
        try:
            result["download_url"] = get_storage().signed_url(row.storage_key, expires_in=3600)
        except StorageError:
            result["download_url"] = None
    return result


def _used_bytes(db: Session, workspace_id: str, include_pending: bool = False) -> int:
    statuses = ["active", "pending"] if include_pending else ["active"]
    upload_bytes = int(db.scalar(
        select(func.coalesce(func.sum(UploadedFile.size), 0)).where(
            UploadedFile.workspace_id == workspace_id,
            UploadedFile.status.in_(statuses),
        )
    ) or 0)
    skill_bytes = int(db.scalar(
        select(func.coalesce(func.sum(SkillFile.size), 0))
        .join(Skill, SkillFile.skill_id == Skill.id)
        .where(Skill.workspace_id == workspace_id)
    ) or 0)
    return upload_bytes + skill_bytes


def _storage_key(workspace_id: str, file_name: str, settings: Settings) -> tuple[str, str]:
    original = safe_filename(file_name)
    key = f"{workspace_id}/{date.today().isoformat()}/{uuid4().hex}-{original}"
    return original, key


def _check_upload_size(size: int, used_bytes: int, quota_bytes: int, settings: Settings) -> None:
    if size > settings.max_upload_bytes:
        raise ApiError(413, "file_too_large", "File exceeds the upload limit")
    if used_bytes + size > quota_bytes:
        raise ApiError(413, "storage_quota_exceeded", "Workspace storage quota exceeded")


def _upload(db: Session, user: UserContext, upload_id: str) -> UploadedFile:
    row = db.get(UploadedFile, upload_id)
    if not row:
        raise ApiError(404, "not_found", "Upload not found")
    assert_workspace_access(db, user.id, row.workspace_id)
    return row


@router.post("/workspaces/{workspace_id}/uploads", response_model=UploadedFileOut, status_code=201)
async def upload_file(
    workspace_id: str,
    file: UploadFile = File(...),
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    ws: Workspace = Depends(get_workspace),
):
    quota_bytes = effective_quota_bytes(db, settings)
    used_bytes = _used_bytes(db, workspace_id)

    declared_size = getattr(file, "size", None)
    if isinstance(declared_size, int):
        _check_upload_size(declared_size, used_bytes, quota_bytes, settings)

    original, key = _storage_key(workspace_id, file.filename or "upload", settings)
    size = 0
    data = bytearray()
    while True:
        chunk = await file.read(CHUNK_SIZE)
        if not chunk:
            break
        size += len(chunk)
        _check_upload_size(size, used_bytes, quota_bytes, settings)
        data.extend(chunk)

    storage_key = get_storage().put(
        settings.upload_bucket, key, data, file.content_type or "application/octet-stream"
    )
    row = UploadedFile(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id,
        storage_key=storage_key, file_name=original,
        mime_type=(file.content_type or "application/octet-stream")[:200], size=size,
    )
    db.add(row)
    audit(db, action="upload.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="uploaded_file", resource_id=row.id, commit=False)
    db.commit()
    return _out(row, settings, db, include_download_url=True)


@router.post("/workspaces/{workspace_id}/uploads/presign", response_model=UploadPresignOut, status_code=201)
def presign_upload(
    workspace_id: str,
    payload: UploadPresignRequest,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    ws: Workspace = Depends(get_workspace),
):
    original, key = _storage_key(workspace_id, payload.file_name, settings)
    mime_type = (payload.mime_type or "application/octet-stream")[:200]
    _check_upload_size(
        payload.size,
        _used_bytes(db, workspace_id, include_pending=True),
        effective_quota_bytes(db, settings),
        settings,
    )
    try:
        direct = get_storage().presigned_upload(
            settings.upload_bucket,
            key,
            mime_type,
            expires_in=600,
        )
    except StorageError as exc:
        if "require" in str(exc).lower():
            raise ApiError(501, "direct_upload_unavailable", str(exc)) from exc
        raise ApiError(502, "storage_upload_url_failed", "Could not create a direct upload URL") from exc

    row = UploadedFile(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id,
        storage_key=f"{settings.upload_bucket}/{key}", file_name=original,
        mime_type=mime_type, size=payload.size, status="pending",
    )
    db.add(row)
    audit(db, action="upload.presigned", actor_id=user.id, workspace_id=workspace_id,
          resource_type="uploaded_file", resource_id=row.id, commit=False)
    db.commit()
    return UploadPresignOut(
        upload_id=row.id,
        storage_key=row.storage_key,
        upload_url=direct["url"],
        method=str(direct.get("method") or "PUT"),
        headers=dict(direct.get("headers") or {}),
        expires_in=int(direct.get("expires_in") or 600),
    )


@router.post("/uploads/{upload_id}/complete", response_model=UploadedFileOut)
def complete_upload(
    upload_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    row = _upload(db, user, upload_id)
    if row.status == "active":
        return _out(row, settings, db, include_download_url=True)
    if row.status != "pending":
        raise ApiError(409, "upload_not_pending", "Upload is no longer pending")
    if not get_storage().exists(row.storage_key):
        raise ApiError(409, "upload_incomplete", "Uploaded file was not found in storage")
    row.status = "active"
    audit(db, action="upload.completed", actor_id=user.id, workspace_id=row.workspace_id,
          resource_type="uploaded_file", resource_id=row.id, commit=False)
    db.commit()
    return _out(row, settings, db, include_download_url=True)


@router.get("/workspaces/{workspace_id}/uploads", response_model=list[UploadedFileOut])
def list_uploads(
    workspace_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    ws: Workspace = Depends(get_workspace),
):
    rows = db.scalars(
        select(UploadedFile).where(
            UploadedFile.workspace_id == workspace_id,
            UploadedFile.status == "active",
        ).order_by(UploadedFile.created_at.desc())
    ).all()
    return [_out(row, settings, db) for row in rows]


@router.get("/uploads/{upload_id}/download")
def download_upload(
    upload_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = _upload(db, user, upload_id)
    storage = get_storage()
    try:
        url = storage.signed_url(row.storage_key, expires_in=300)
        return {"download_url": url, "expires_in": 300, "file_name": row.file_name}
    except StorageError:
        # Local development has no signing service; stream through the authenticated API.
        try:
            content = storage.get(row.storage_key)
        except StorageError as exc:
            raise ApiError(404, "not_found", "Uploaded file is no longer available") from exc
        return Response(content=content, media_type=row.mime_type,
                        headers={"Content-Disposition": f'attachment; filename="{row.file_name}"'})


@router.delete("/uploads/{upload_id}", status_code=204)
def delete_upload(
    upload_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = _upload(db, user, upload_id)
    try:
        get_storage().delete(row.storage_key)
    except StorageError:
        # Keep the row active so the retention sweep can retry the deletion.
        raise ApiError(502, "storage_delete_failed", "Could not delete the stored file")
    row.status = "purged"
    audit(db, action="upload.deleted", actor_id=user.id, workspace_id=row.workspace_id,
          resource_type="uploaded_file", resource_id=row.id)
    return None



@router.get("/files/download/{filepath:path}")
def download_local_file(
    filepath: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    """Serve a file directly from the local workspace filesystem.

    The path is resolved relative to the workspace root and must stay within
    that root (no directory traversal). This lets agents serve any file they
    created locally — the browser downloads straight from the backend.
    """
    roots = []
    local_dir = settings.storage_local_dir or ".local-storage"
    roots.append(Path(local_dir).resolve())
    roots.append(Path(__file__).resolve().parents[3])  # repo root (dhira/)

    target = None
    for root in roots:
        candidate = (root / filepath).resolve()
        try:
            candidate.relative_to(root)
        except ValueError:
            continue
        if candidate.is_file():
            target = candidate
            break

    if target is None:
        raise ApiError(404, "not_found", "File not found")

    content_bytes = target.read_bytes()
    mime_type, _ = mimetypes.guess_type(str(target))
    return Response(
        content=content_bytes,
        media_type=mime_type or "application/octet-stream",
        headers={"Content-Disposition": f'attachment; filename="{target.name}"'},
    )


def safe_filename(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]", "_", name.split("/")[-1].split("\\")[-1])[:120] or "upload"
