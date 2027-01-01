"""Antigravity native workspace storage.

The SDK's builtin file tools (list/view/create/edit/search/find/run_command)
operate on `workspaces` directories. This service maps a tenant workspace to a
local directory that is synchronised with object storage (Tigris/Supabase/local):

  before a run:  storage bucket prefix `<workspace_id>/`  ->  local workspace dir
  after a run:   local workspace dir (new/changed/removed) ->  storage

The agent therefore has full native control over its storage: files it creates,
edits or deletes through builtin tools persist in storage across restarts and
deployments.
"""
from __future__ import annotations

import asyncio
import logging
import shutil
from pathlib import Path
from typing import Any

from ..adapters.storage import StorageAdapter, StorageError
from ..config import Settings

log = logging.getLogger(__name__)

# Directories the SDK/tooling may create that are never user workspace content.
_SKIP_DIRS = frozenset({".git", "__pycache__", "node_modules", ".antigravity", ".venv"})
_MAX_SYNC_FILE_BYTES = 100 * 1024 * 1024

_locks: dict[str, asyncio.Lock] = {}


def workspace_lock(workspace_id: str) -> asyncio.Lock:
    lock = _locks.get(workspace_id)
    if lock is None:
        lock = asyncio.Lock()
        _locks[workspace_id] = lock
    return lock


def workspace_dir(settings: Settings, workspace_id: str) -> Path:
    base = (
        Path(settings.antigravity_workspace_root)
        if settings.antigravity_workspace_root
        else Path(settings.antigravity_app_data_dir) / "workspaces"
    )
    path = base / workspace_id
    path.mkdir(parents=True, exist_ok=True)
    return path


def _rel_safe(local_dir: Path, rel: str) -> Path | None:
    """Resolve a remote key to a path inside local_dir; reject traversal."""
    cleaned = Path(rel)
    if cleaned.is_absolute() or any(part in ("", ".", "..") for part in cleaned.parts):
        return None
    target = (local_dir / cleaned).resolve()
    if local_dir.resolve() not in target.parents:
        return None
    return target


def _iter_local(local_dir: Path) -> list[tuple[str, Path]]:
    files: list[tuple[str, Path]] = []
    if not local_dir.is_dir():
        return files
    for path in sorted(local_dir.rglob("*")):
        if not path.is_file():
            continue
        rel = path.relative_to(local_dir)
        if any(part in _SKIP_DIRS for part in rel.parts):
            continue
        files.append((rel.as_posix(), path))
    return files


def sync_in(storage: StorageAdapter, bucket: str, workspace_id: str, local_dir: Path) -> dict[str, Any]:
    """Download storage prefix `<workspace_id>/` into local_dir.

    Returns a snapshot used by sync_out to detect local changes/deletions.
    """
    local_dir.mkdir(parents=True, exist_ok=True)
    prefix = f"{workspace_id}/"
    remote: dict[str, str] = {}
    local_state: dict[str, tuple[int, int]] = {}
    try:
        items = storage.list(bucket, prefix=prefix)
    except StorageError as exc:
        log.warning("Workspace sync-in list failed: %s", exc)
        items = []
    for item in items:
        key = str(item.get("key") or "")
        if not key.startswith(prefix):
            continue
        rel = key[len(prefix):]
        target = _rel_safe(local_dir, rel)
        if target is None or int(item.get("size") or 0) > _MAX_SYNC_FILE_BYTES:
            continue
        remote[rel] = key
        try:
            data = storage.get(f"{bucket}/{key}")
        except StorageError as exc:
            log.warning("Workspace sync-in fetch failed for %s: %s", rel, exc)
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        stat = target.stat()
        local_state[rel] = (stat.st_size, stat.st_mtime_ns)
    return {"remote": remote, "local": local_state}


def sync_out(
    storage: StorageAdapter,
    bucket: str,
    workspace_id: str,
    local_dir: Path,
    snapshot: dict[str, Any],
) -> dict[str, int]:
    """Upload new/changed local files and delete files removed locally."""
    previous_local: dict[str, tuple[int, int]] = snapshot.get("local") or {}
    previous_remote: dict[str, str] = snapshot.get("remote") or {}
    uploaded = unchanged = deleted = failed = 0

    local_files = _iter_local(local_dir)
    present: set[str] = set()
    for rel, path in local_files:
        present.add(rel)
        stat = path.stat()
        state = (stat.st_size, stat.st_mtime_ns)
        if previous_local.get(rel) == state and rel in previous_remote:
            unchanged += 1
            continue
        if stat.st_size > _MAX_SYNC_FILE_BYTES:
            failed += 1
            continue
        try:
            data = path.read_bytes()
        except OSError:
            failed += 1
            continue
        try:
            storage.put(bucket, f"{workspace_id}/{rel}", data, _guess_content_type(rel))
            uploaded += 1
        except StorageError as exc:
            failed += 1
            log.warning("Workspace sync-out upload failed for %s: %s", rel, exc)

    for rel, key in previous_remote.items():
        if rel in present:
            continue
        try:
            storage.delete(f"{bucket}/{key}")
            deleted += 1
        except StorageError as exc:
            failed += 1
            log.warning("Workspace sync-out delete failed for %s: %s", rel, exc)

    return {"uploaded": uploaded, "unchanged": unchanged, "deleted": deleted, "failed": failed}


def _guess_content_type(rel: str) -> str:
    suffix = Path(rel).suffix.lower()
    return {
        ".md": "text/markdown",
        ".txt": "text/plain",
        ".json": "application/json",
        ".py": "text/x-python",
        ".js": "text/javascript",
        ".ts": "text/typescript",
        ".html": "text/html",
        ".css": "text/css",
        ".csv": "text/csv",
        ".svg": "image/svg+xml",
        ".png": "image/png",
        ".jpg": "image/jpeg",
        ".jpeg": "image/jpeg",
        ".pdf": "application/pdf",
    }.get(suffix, "application/octet-stream")


def clear_local(local_dir: Path) -> None:  # pragma: no cover - maintenance helper
    if local_dir.exists():
        shutil.rmtree(local_dir)
