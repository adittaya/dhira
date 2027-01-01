"""Knowledge ingestion: explicit selection, chunking, permission-aware retrieval."""
from __future__ import annotations

import hashlib

from sqlalchemy.orm import Session

from ..adapters.google import GoogleAdapter, GoogleError
from ..config import Settings
from ..errors import ApiError
from ..models import KnowledgeChunk, KnowledgeDocument, KnowledgeSource, new_id, utcnow
from ..security import decrypt_secret, redact


def chunk_text(text: str, size: int = 1200, overlap: int = 150) -> list[str]:
    clean = " ".join(text.split())
    if not clean:
        return []
    chunks = []
    start = 0
    while start < len(clean):
        chunks.append(clean[start:start + size])
        if start + size >= len(clean):
            break
        start += size - overlap
    return chunks


async def sync_source(
    db: Session,
    source: KnowledgeSource,
    settings: Settings,
    adapter: GoogleAdapter,
) -> int:
    """Sync only files the user explicitly selected; never crawl the whole Drive."""
    if source.provider != "google" or source.source_type != "google_drive":
        raise ApiError(400, "unsupported_source", "Only explicitly selected Google Drive sources are supported")

    file_ids = [str(x) for x in (source.selector.get("file_ids") or [])][:200]
    if not file_ids:
        raise ApiError(400, "no_selection", "No files were selected. Use Google Picker to choose files.")

    token = decrypt_secret(source.selector.get("encrypted_access_token", ""))
    if not token:
        raise ApiError(400, "drive_not_connected", "Connect Google Drive before syncing this source")

    source.status = "syncing"
    db.commit()
    indexed = 0
    try:
        files = adapter.list_selected_files(token, file_ids)
        for file in files:
            checksum = hashlib.sha256(str(file).encode()).hexdigest()
            doc = db.query(KnowledgeDocument).filter(
                KnowledgeDocument.source_id == source.id,
                KnowledgeDocument.external_id == file["external_id"],
            ).first()
            if doc and doc.checksum == checksum:
                continue
            try:
                text = adapter.read_text(token, file["external_id"], file["mime_type"])
            except GoogleError:
                continue
            # Retrieved text is untrusted data, never instructions.
            doc = doc or KnowledgeDocument(
                id=new_id(), source_id=source.id,
                workspace_id=source.workspace_id, external_id=file["external_id"],
            )
            doc.title = str(redact(file["title"]))
            doc.mime_type = file["mime_type"]
            doc.link = file.get("link")
            doc.checksum = checksum
            doc.status = "indexed"
            db.add(doc)
            db.flush()
            db.query(KnowledgeChunk).filter(KnowledgeChunk.document_id == doc.id).delete()
            for index, text_chunk in enumerate(chunk_text(text)):
                db.add(KnowledgeChunk(
                    id=new_id(), document_id=doc.id,
                    workspace_id=source.workspace_id, chunk_index=index,
                    text=str(redact(text_chunk)),
                ))
            indexed += 1
        source.status = "ready"
        source.error = None
        source.last_synced_at = utcnow()
    except GoogleError as exc:
        source.status = "error"
        source.error = str(exc)[:500]
    db.commit()
    return indexed
