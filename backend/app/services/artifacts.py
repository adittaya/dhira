from hashlib import sha256
from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import AgentRun, Artifact, ArtifactComment, ArtifactVersion, new_id, utcnow
from ..security import redact
from .run_events import emit_run_event


def checksum(content: str) -> str:
    return sha256(content.encode("utf-8")).hexdigest()


def _linked_run(db: Session, artifact: Artifact) -> AgentRun | None:
    if not artifact.agent_run_id:
        return None
    run = db.get(AgentRun, artifact.agent_run_id)
    if not run or run.workspace_id != artifact.workspace_id:
        return None
    return run


def create_artifact(
    db: Session,
    *,
    workspace_id: str,
    owner_id: str,
    title: str,
    content: str,
    kind: str = "document",
    format: str = "markdown",
    status: str = "draft",
    chat_id: str | None = None,
    agent_run_id: str | None = None,
    meta: dict[str, Any] | None = None,
) -> Artifact:
    metadata = redact(meta or {})
    artifact = Artifact(
        id=new_id(),
        workspace_id=workspace_id,
        chat_id=chat_id,
        agent_run_id=agent_run_id,
        owner_id=owner_id,
        title=title,
        kind=kind,
        format=format,
        content=content,
        status=status,
        current_version=1,
        checksum=checksum(content),
        meta=metadata,
    )
    db.add(artifact)
    db.flush()
    db.add(
        ArtifactVersion(
            id=new_id(),
            artifact_id=artifact.id,
            workspace_id=workspace_id,
            version=1,
            title=title,
            content=content,
            format=format,
            note="Initial version",
            checksum=artifact.checksum,
            created_by=owner_id,
            meta=metadata,
        )
    )
    run = _linked_run(db, artifact)
    if run:
        emit_run_event(
            db,
            run,
            "artifact.created",
            artifact_id=artifact.id,
            version=1,
            kind=kind,
            title=title,
        )
    return artifact


def create_version(
    db: Session,
    artifact: Artifact,
    actor_id: str,
    *,
    content: str,
    title: str | None = None,
    format: str | None = None,
    note: str = "",
    meta: dict[str, Any] | None = None,
) -> ArtifactVersion:
    version_number = artifact.current_version + 1
    artifact.title = title or artifact.title
    artifact.format = format or artifact.format
    artifact.content = content
    artifact.current_version = version_number
    artifact.checksum = checksum(content)
    if meta is not None:
        artifact.meta = redact(meta)
    version = ArtifactVersion(
        id=new_id(),
        artifact_id=artifact.id,
        workspace_id=artifact.workspace_id,
        version=version_number,
        title=artifact.title,
        content=content,
        format=artifact.format,
        note=note,
        checksum=artifact.checksum,
        created_by=actor_id,
        meta=artifact.meta,
    )
    db.add(version)
    db.flush()
    run = _linked_run(db, artifact)
    if run:
        emit_run_event(
            db,
            run,
            "artifact.version",
            artifact_id=artifact.id,
            version=version_number,
            note=note,
        )
    return version


def find_version(db: Session, artifact: Artifact, version: int) -> ArtifactVersion | None:
    return db.scalar(
        select(ArtifactVersion).where(
            ArtifactVersion.artifact_id == artifact.id,
            ArtifactVersion.version == version,
        )
    )


def add_comment(
    db: Session,
    artifact: Artifact,
    author_id: str,
    *,
    body: str,
    version: int | None = None,
    quote: str = "",
) -> ArtifactComment:
    version_number = version or artifact.current_version
    comment = ArtifactComment(
        id=new_id(),
        artifact_id=artifact.id,
        workspace_id=artifact.workspace_id,
        author_id=author_id,
        version=version_number,
        quote=quote,
        body=body,
        status="open",
        created_at=utcnow(),
    )
    db.add(comment)
    db.flush()
    run = _linked_run(db, artifact)
    if run:
        emit_run_event(
            db,
            run,
            "artifact.comment",
            artifact_id=artifact.id,
            version=version_number,
            comment_id=comment.id,
        )
    return comment


def resolve_comment(
    db: Session,
    artifact: Artifact,
    comment: ArtifactComment,
    actor_id: str,
    *,
    status: str | None,
    body: str | None = None,
) -> None:
    if body is not None:
        comment.body = body
    if status is None:
        return
    was_resolved = comment.status == "resolved"
    comment.status = status
    if status == "resolved":
        comment.resolved_by = actor_id
        comment.resolved_at = utcnow()
    else:
        comment.resolved_by = None
        comment.resolved_at = None
    if status == "resolved" and not was_resolved:
        run = _linked_run(db, artifact)
        if run:
            emit_run_event(
                db,
                run,
                "artifact.resolved",
                artifact_id=artifact.id,
                comment_id=comment.id,
            )
