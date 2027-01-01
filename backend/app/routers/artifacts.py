import re

from fastapi import APIRouter, Depends
from fastapi.responses import Response
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..audit import audit
from ..auth import UserContext, get_current_user
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import AgentRun, Artifact, ArtifactComment, ArtifactVersion, Chat, Workspace
from ..schemas import (
    ArtifactCommentCreate,
    ArtifactCommentOut,
    ArtifactCommentUpdate,
    ArtifactCreate,
    ArtifactOut,
    ArtifactSummaryOut,
    ArtifactUpdate,
    ArtifactVersionCreate,
    ArtifactVersionOut,
    ArtifactVersionSummaryOut,
)
from ..security import redact
from ..services.artifacts import add_comment, create_artifact, create_version, find_version, resolve_comment

router = APIRouter(prefix="/api/v1", tags=["artifacts"])
_MIME_TYPES = {
    "markdown": "text/markdown; charset=utf-8",
    "text": "text/plain; charset=utf-8",
    "html": "text/html; charset=utf-8",
    "json": "application/json",
    "csv": "text/csv; charset=utf-8",
    "python": "text/x-python; charset=utf-8",
    "sql": "application/sql",
}
_SUFFIXES = {
    "markdown": "md",
    "text": "txt",
    "html": "html",
    "json": "json",
    "csv": "csv",
    "python": "py",
    "sql": "sql",
}


def _artifact(db: Session, user: UserContext, artifact_id: str) -> Artifact:
    artifact = db.get(Artifact, artifact_id)
    if not artifact:
        raise ApiError(404, "not_found", "Artifact not found")
    assert_workspace_access(db, user.id, artifact.workspace_id)
    return artifact


def _comment(db: Session, user: UserContext, comment_id: str) -> ArtifactComment:
    comment = db.get(ArtifactComment, comment_id)
    if not comment:
        raise ApiError(404, "not_found", "Artifact comment not found")
    assert_workspace_access(db, user.id, comment.workspace_id)
    return comment


def _validate_links(db: Session, workspace_id: str, chat_id: str | None, run_id: str | None) -> None:
    if chat_id:
        chat = db.get(Chat, chat_id)
        if not chat or chat.workspace_id != workspace_id:
            raise ApiError(404, "not_found", "Chat not found in this workspace")
    if run_id:
        run = db.get(AgentRun, run_id)
        if not run or run.workspace_id != workspace_id:
            raise ApiError(404, "not_found", "Agent run not found in this workspace")


@router.get("/workspaces/{workspace_id}/artifacts", response_model=list[ArtifactSummaryOut])
def list_artifacts(
    workspace_id: str,
    chat_id: str | None = None,
    agent_run_id: str | None = None,
    kind: str | None = None,
    status: str | None = None,
    search: str = "",
    limit: int = 100,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
):
    query = select(Artifact).where(Artifact.workspace_id == workspace_id)
    if chat_id:
        query = query.where(Artifact.chat_id == chat_id)
    if agent_run_id:
        query = query.where(Artifact.agent_run_id == agent_run_id)
    if kind:
        query = query.where(Artifact.kind == kind)
    if status:
        query = query.where(Artifact.status == status)
    if search:
        query = query.where(Artifact.title.ilike(f"%{search[:100]}%"))
    return db.scalars(query.order_by(Artifact.updated_at.desc(), Artifact.id).limit(min(limit, 200))).all()


@router.post("/workspaces/{workspace_id}/artifacts", response_model=ArtifactOut, status_code=201)
def post_artifact(
    workspace_id: str,
    payload: ArtifactCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
    ws: Workspace = Depends(get_workspace),
):
    _validate_links(db, workspace_id, payload.chat_id, payload.agent_run_id)
    artifact = create_artifact(
        db,
        workspace_id=workspace_id,
        owner_id=user.id,
        title=payload.title,
        content=payload.content,
        kind=payload.kind,
        format=payload.format,
        status=payload.status,
        chat_id=payload.chat_id,
        agent_run_id=payload.agent_run_id,
        meta=payload.meta,
    )
    audit(
        db,
        action="artifact.created",
        actor_id=user.id,
        workspace_id=workspace_id,
        resource_type="artifact",
        resource_id=artifact.id,
        metadata={"kind": artifact.kind, "version": artifact.current_version},
    )
    db.commit()
    return artifact


@router.get("/artifacts/{artifact_id}", response_model=ArtifactOut)
def get_artifact(
    artifact_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return _artifact(db, user, artifact_id)


@router.patch("/artifacts/{artifact_id}", response_model=ArtifactOut)
def patch_artifact(
    artifact_id: str,
    payload: ArtifactUpdate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    fields: list[str] = []
    for field in ("title", "kind", "status"):
        value = getattr(payload, field)
        if value is not None:
            setattr(artifact, field, value)
            fields.append(field)
    if payload.meta is not None:
        artifact.meta = redact(payload.meta)
        fields.append("meta")
    if payload.content is not None:
        create_version(
            db,
            artifact,
            user.id,
            content=payload.content,
            title=payload.title,
            format=payload.format,
            note="Edited in workspace",
            meta=payload.meta,
        )
        fields.append("content")
    elif payload.format is not None:
        artifact.format = payload.format
        fields.append("format")
    if fields:
        audit(
            db,
            action="artifact.updated",
            actor_id=user.id,
            workspace_id=artifact.workspace_id,
            resource_type="artifact",
            resource_id=artifact.id,
            metadata={"fields": fields, "version": artifact.current_version},
        )
    db.commit()
    return artifact


@router.delete("/artifacts/{artifact_id}", status_code=204)
def archive_artifact(
    artifact_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    artifact.status = "archived"
    audit(
        db,
        action="artifact.archived",
        actor_id=user.id,
        workspace_id=artifact.workspace_id,
        resource_type="artifact",
        resource_id=artifact.id,
    )
    return None


@router.get("/artifacts/{artifact_id}/versions", response_model=list[ArtifactVersionSummaryOut])
def list_versions(
    artifact_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    return db.scalars(
        select(ArtifactVersion)
        .where(ArtifactVersion.artifact_id == artifact.id)
        .order_by(ArtifactVersion.version.desc())
        .limit(200)
    ).all()


@router.get("/artifacts/{artifact_id}/versions/{version}", response_model=ArtifactVersionOut)
def get_version(
    artifact_id: str,
    version: int,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    row = find_version(db, artifact, version)
    if not row:
        raise ApiError(404, "not_found", "Artifact version not found")
    return row


@router.post("/artifacts/{artifact_id}/versions", response_model=ArtifactVersionOut, status_code=201)
def post_version(
    artifact_id: str,
    payload: ArtifactVersionCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    version = create_version(
        db,
        artifact,
        user.id,
        content=payload.content,
        title=payload.title,
        format=payload.format,
        note=payload.note,
        meta=payload.meta,
    )
    audit(
        db,
        action="artifact.version_created",
        actor_id=user.id,
        workspace_id=artifact.workspace_id,
        resource_type="artifact",
        resource_id=artifact.id,
        metadata={"version": version.version},
    )
    db.commit()
    return version


@router.post("/artifacts/{artifact_id}/versions/{version}/restore", response_model=ArtifactVersionOut, status_code=201)
def restore_version(
    artifact_id: str,
    version: int,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    source = find_version(db, artifact, version)
    if not source:
        raise ApiError(404, "not_found", "Artifact version not found")
    restored = create_version(
        db,
        artifact,
        user.id,
        content=source.content,
        title=source.title,
        format=source.format,
        note=f"Restored from version {source.version}",
        meta=source.meta,
    )
    audit(
        db,
        action="artifact.version_restored",
        actor_id=user.id,
        workspace_id=artifact.workspace_id,
        resource_type="artifact",
        resource_id=artifact.id,
        metadata={"source_version": source.version, "version": restored.version},
    )
    db.commit()
    return restored


@router.get("/artifacts/{artifact_id}/comments", response_model=list[ArtifactCommentOut])
def list_comments(
    artifact_id: str,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    return db.scalars(
        select(ArtifactComment)
        .where(ArtifactComment.artifact_id == artifact.id)
        .order_by(ArtifactComment.created_at, ArtifactComment.id)
        .limit(500)
    ).all()


@router.post("/artifacts/{artifact_id}/comments", response_model=ArtifactCommentOut, status_code=201)
def post_comment(
    artifact_id: str,
    payload: ArtifactCommentCreate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    version = payload.version or artifact.current_version
    if version < 1 or version > artifact.current_version:
        raise ApiError(400, "invalid_version", "Comment version is not available")
    comment = add_comment(
        db,
        artifact,
        user.id,
        body=payload.body,
        version=version,
        quote=payload.quote,
    )
    audit(
        db,
        action="artifact.comment_created",
        actor_id=user.id,
        workspace_id=artifact.workspace_id,
        resource_type="artifact_comment",
        resource_id=comment.id,
        metadata={"artifact_id": artifact.id, "version": version},
    )
    db.commit()
    return comment


@router.patch("/artifact-comments/{comment_id}", response_model=ArtifactCommentOut)
def patch_comment(
    comment_id: str,
    payload: ArtifactCommentUpdate,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    comment = _comment(db, user, comment_id)
    if payload.body is not None and comment.author_id != user.id:
        raise ApiError(403, "forbidden", "Only the author can edit this comment")
    artifact = _artifact(db, user, comment.artifact_id)
    resolve_comment(
        db,
        artifact,
        comment,
        user.id,
        status=payload.status,
        body=payload.body,
    )
    if payload.body is not None or payload.status is not None:
        audit(
            db,
            action="artifact.comment_updated",
            actor_id=user.id,
            workspace_id=comment.workspace_id,
            resource_type="artifact_comment",
            resource_id=comment.id,
            metadata={"fields": [f for f in ("body", "status") if getattr(payload, f) is not None]},
        )
    db.commit()
    return comment


@router.get("/artifacts/{artifact_id}/export")
def export_artifact(
    artifact_id: str,
    version: int | None = None,
    user: UserContext = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    artifact = _artifact(db, user, artifact_id)
    if version is not None:
        row = find_version(db, artifact, version)
        if not row:
            raise ApiError(404, "not_found", "Artifact version not found")
        content = row.content
        format_value = row.format
    else:
        content = artifact.content
        format_value = artifact.format
    safe_title = re.sub(r"[^A-Za-z0-9._-]+", "-", artifact.title).strip("-") or "artifact"
    suffix = _SUFFIXES.get(format_value, "txt")
    return Response(
        content=content,
        media_type=_MIME_TYPES.get(format_value, "text/plain; charset=utf-8"),
        headers={"Content-Disposition": f'attachment; filename="{safe_title[:80]}.{suffix}"'},
    )
