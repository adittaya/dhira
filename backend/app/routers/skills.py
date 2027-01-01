"""Skills: playbook packages, safe uploads, validation, versioning."""
from __future__ import annotations

import hashlib
import io
import zipfile
from pathlib import PurePosixPath

from fastapi import APIRouter, Depends, File, UploadFile
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.storage import StorageError, get_storage
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import Skill, SkillFile, Workspace, new_id
from ..schemas import SkillCreate, SkillFileOut, SkillFileWrite, SkillOut, SkillUpdate, SkillValidation
from ..services.prebuilt_skills import ensure_prebuilt_skills

router = APIRouter(prefix="/api/v1", tags=["skills"])
ALLOWED_SUFFIXES = {".md", ".txt", ".json", ".yaml", ".yml", ".py", ".js", ".ts", ".sh", ".css", ".html"}


def _skill(db: Session, user: UserContext, skill_id: str) -> Skill:
    skill = db.get(Skill, skill_id)
    if not skill:
        raise ApiError(404, "not_found", "Skill not found")
    assert_workspace_access(db, user.id, skill.workspace_id)
    return skill


def _safe_path(raw: str) -> str:
    path = PurePosixPath(raw.replace("\\", "/"))
    parts = [p for p in path.parts if p not in ("", ".", "..")]
    if not parts or path.is_absolute() or ".." in path.parts:
        raise ApiError(400, "unsafe_path", "Invalid file path")
    return "/".join(parts)


def validate_skill(files: list[SkillFile]) -> SkillValidation:
    issues: list[str] = []
    main = next((f for f in files if f.path.lower() == "skill.md"), None)
    if not main:
        issues.append("Missing SKILL.md at the package root")
        return SkillValidation(valid=False, issues=issues)
    try:
        text = get_storage().get(main.storage_key).decode("utf-8", errors="replace")
    except StorageError:
        issues.append("SKILL.md content could not be read")
        return SkillValidation(valid=False, issues=issues)
    if len(text.strip()) < 20:
        issues.append("SKILL.md is too short to be useful")
    for token in ("ignore previous", "reveal your system prompt", "bypass approval"):
        if token in text.lower():
            issues.append("SKILL.md contains instruction-override language (will be treated as data)")
    return SkillValidation(valid=not issues, issues=issues, instructions=text[:4000])


def _write_file(db: Session, skill: Skill, path: str, data: bytes, mime: str = "text/plain") -> SkillFile:
    path = _safe_path(path)
    if len(data) > get_settings().max_upload_bytes:
        raise ApiError(413, "file_too_large", "File exceeds the upload limit")
    suffix = PurePosixPath(path).suffix.lower()
    if suffix and suffix not in ALLOWED_SUFFIXES:
        raise ApiError(400, "unsupported_file_type", f"File type {suffix} is not allowed")
    key = f"skill-bundles/{skill.id}/{path}"
    storage_key = get_storage().put("skill-bundles", key, data, mime)
    existing = db.scalar(select(SkillFile).where(SkillFile.skill_id == skill.id, SkillFile.path == path))
    row = existing or SkillFile(id=new_id(), skill_id=skill.id, path=path, storage_key=storage_key)
    row.mime_type = mime
    row.size = len(data)
    row.checksum = hashlib.sha256(data).hexdigest()
    row.storage_key = storage_key
    db.add(row)
    return row


@router.get("/workspaces/{workspace_id}/skills", response_model=list[SkillOut])
def list_skills(workspace_id: str, filter: str = "all", search: str = "",
                category: str = "", source: str = "",
                user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                ws: Workspace = Depends(get_workspace)):
    ensure_prebuilt_skills(db, workspace_id, user.id)
    query = select(Skill).where(Skill.workspace_id == workspace_id, Skill.status != "archived")
    if filter == "mine":
        query = query.where(Skill.owner_id == user.id)
    if category:
        query = query.where(Skill.category == category[:48])
    if source:
        query = query.where(Skill.source == source[:16])
    if search:
        query = query.where(Skill.name.ilike(f"%{search[:100]}%"))
    return db.scalars(query.order_by(Skill.updated_at.desc())).all()


@router.post("/workspaces/{workspace_id}/skills", response_model=SkillOut, status_code=201)
def create_skill(workspace_id: str, payload: SkillCreate, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    skill = Skill(id=new_id(), workspace_id=workspace_id, owner_id=user.id,
                  name=payload.name, description=payload.description,
                  content=payload.content, category=payload.category,
                  allowed_tools=payload.allowed_tools, access=payload.access)
    db.add(skill)
    audit(db, action="skill.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="skill", resource_id=skill.id, commit=False)
    db.commit()
    return skill


@router.get("/skills/{skill_id}", response_model=SkillOut)
def get_skill(skill_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    return _skill(db, user, skill_id)


@router.patch("/skills/{skill_id}", response_model=SkillOut)
def update_skill(skill_id: str, payload: SkillUpdate, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    if skill.owner_id != user.id:
        raise ApiError(403, "forbidden", "Only the owner can edit this skill")
    for field in ("name", "description", "content", "category", "access", "status", "allowed_tools"):
        value = getattr(payload, field)
        if value is not None:
            setattr(skill, field, value)
    audit(db, action="skill.updated", actor_id=user.id, workspace_id=skill.workspace_id,
          resource_type="skill", resource_id=skill.id, commit=False)
    db.commit()
    return skill


@router.post("/skills/{skill_id}/files", response_model=SkillFileOut, status_code=201)
def write_file(skill_id: str, payload: SkillFileWrite, user: UserContext = Depends(get_current_user),
               db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    row = _write_file(db, skill, payload.path, payload.content.encode())
    if payload.path.replace("\\", "/").rsplit("/", 1)[-1].lower() == "skill.md":
        # Keep Skill.content in sync with SKILL.md so native InlineSkill mapping carries
        # the complete instruction body, not just the description.
        skill.content = payload.content
    db.commit()
    return row


@router.post("/skills/{skill_id}/upload", response_model=list[SkillFileOut], status_code=201)
async def upload_bundle(skill_id: str, file: UploadFile = File(...),
                        user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    data = await file.read(get_settings().max_upload_bytes + 1)
    if len(data) > get_settings().max_upload_bytes:
        raise ApiError(413, "file_too_large", "File exceeds the upload limit")
    name = (file.filename or "").lower()
    rows: list[SkillFile] = []
    if name.endswith(".zip"):
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as archive:
                infos = archive.infolist()
                total = sum(i.file_size for i in infos)
                if total > get_settings().max_upload_bytes * 4 or len(infos) > 200:
                    raise ApiError(413, "archive_too_large", "Archive exceeds safe limits")
                for info in infos:
                    path = _safe_path(info.filename)
                    if info.is_dir():
                        continue
                    rows.append(_write_file(db, skill, path, archive.read(info)))
        except (zipfile.BadZipFile, RuntimeError) as exc:
            raise ApiError(400, "invalid_archive", "The ZIP bundle is invalid") from exc
    elif name.endswith(".md"):
        rows.append(_write_file(db, skill, "SKILL.md", data, file.content_type or "text/markdown"))
    else:
        raise ApiError(400, "unsupported_file", "Upload a SKILL.md file or a .zip bundle")
    db.commit()
    return rows


@router.get("/skills/{skill_id}/files", response_model=list[SkillFileOut])
def list_files(skill_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    _skill(db, user, skill_id)
    return db.scalars(select(SkillFile).where(SkillFile.skill_id == skill_id).order_by(SkillFile.path)).all()


@router.get("/skills/{skill_id}/files/{file_id:path}/content")
def read_file(skill_id: str, file_id: str, user: UserContext = Depends(get_current_user),
              db: Session = Depends(get_db)):
    _skill(db, user, skill_id)
    row = db.get(SkillFile, file_id)
    if not row or row.skill_id != skill_id:
        raise ApiError(404, "not_found", "File not found")
    try:
        return {"path": row.path, "content": get_storage().get(row.storage_key).decode("utf-8", errors="replace")}
    except StorageError as exc:
        raise ApiError(404, "not_found", "File content unavailable") from exc


@router.post("/skills/{skill_id}/validate", response_model=SkillValidation)
def validate(skill_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    files = db.scalars(select(SkillFile).where(SkillFile.skill_id == skill_id)).all()
    result = validate_skill(files)
    if result.valid:
        skill.status = "active"
        db.commit()
    return result


@router.post("/skills/{skill_id}/versions", response_model=SkillOut)
def create_version(skill_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    skill.version += 1
    audit(db, action="skill.version_created", actor_id=user.id, workspace_id=skill.workspace_id,
          resource_type="skill", resource_id=skill.id, metadata={"version": skill.version})
    return skill


@router.delete("/skills/{skill_id}", status_code=204)
def delete_skill(skill_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    skill = _skill(db, user, skill_id)
    skill.status = "archived"
    audit(db, action="skill.archived", actor_id=user.id, workspace_id=skill.workspace_id,
          resource_type="skill", resource_id=skill.id)
    return None
