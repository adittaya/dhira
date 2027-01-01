"""Multi-sandbox runtime pool.

Tracks CPU runtimes inside each admin-connected sandbox. The agent claims an idle
runtime before doing machine work, runs the tool there, then releases it. Long jobs
(for example video rendering) can be chunked across multiple runtimes on the same
or different sandboxes so work runs in parallel instead of sequentially.
"""
from __future__ import annotations

from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..errors import ApiError
from ..models import ManagedMcpServer, SandboxRuntime, new_id, utcnow


def runtime_capacity(db: Session) -> list[dict[str, Any]]:
    """Return capacity per sandbox: total/idle/busy CPUs and runtime list."""
    rows = (
        db.execute(
            select(ManagedMcpServer.id, ManagedMcpServer.display_name, SandboxRuntime)
            .outerjoin(
                SandboxRuntime,
                SandboxRuntime.sandbox_id == ManagedMcpServer.id,
            )
            .order_by(ManagedMcpServer.display_name, SandboxRuntime.runtime_index)
        )
        .all()
    )
    by_sandbox: dict[str, dict[str, Any]] = {}
    for server_id, name, runtime in rows:
        if server_id not in by_sandbox:
            by_sandbox[server_id] = {
                "sandbox_id": server_id,
                "sandbox_name": name or server_id,
                "runtimes": [],
                "total_cpu": 0,
                "idle_count": 0,
                "busy_count": 0,
                "offline_count": 0,
            }
        entry = by_sandbox[server_id]
        if runtime is not None:
            entry["runtimes"].append(
                {
                    "id": runtime.id,
                    "runtime_index": runtime.runtime_index,
                    "cpu_count": runtime.cpu_count,
                    "status": runtime.status,
                    "current_job_id": runtime.current_job_id,
                    "last_heartbeat_at:": (
                        runtime.last_heartbeat_at.isoformat()
                        if runtime.last_heartbeat_at
                        else None
                    ),
                    "capabilities": runtime.capabilities,
                }
            )
            entry["total_cpu"] += runtime.cpu_count
            if runtime.status == "idle":
                entry["idle_count"] += 1
            elif runtime.status == "busy":
                entry["busy_count"] += 1
            else:
                entry["offline_count"] += 1
    return list(by_sandbox.values())


def claim_runtime(
    db: Session,
    sandbox_id: str | None = None,
    min_cpu: int = 1,
    required_capability: str | None = None,
) -> SandboxRuntime | None:
    """Claim the best idle runtime, optionally within one sandbox.

    Selection order: fewest CPUs that satisfy `min_cpu` (to conserve big runtimes),
    then lowest runtime_index. Returns None if no suitable idle runtime exists.
    """
    query = select(SandboxRuntime).where(SandboxRuntime.status == "idle")
    if sandbox_id is not None:
        query = query.where(SandboxRuntime.sandbox_id == sandbox_id)
    if min_cpu > 1:
        query = query.where(SandboxRuntime.cpu_count >= min_cpu)
    if required_capability:
        # PostgreSQL JSON containment: capabilities ? 'ffmpeg'
        query = query.where(SandboxRuntime.capabilities.contains({required_capability: True}))
    query = query.order_by(SandboxRuntime.cpu_count.asc(), SandboxRuntime.runtime_index.asc())
    candidates = list(db.scalars(query).all())
    if not candidates:
        return None
    runtime = candidates[0]
    runtime.status = "busy"
    runtime.current_job_id = None
    runtime.last_heartbeat_at = utcnow()
    db.add(runtime)
    db.commit()
    return runtime


def release_runtime(db: Session, runtime_id: str, success: bool = True) -> None:
    """Release a claimed runtime back to idle."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        return
    runtime.status = "idle"
    runtime.current_job_id = None
    runtime.last_heartbeat_at = utcnow()
    db.add(runtime)
    db.commit()


def heartbeat_runtime(db: Session, runtime_id: str) -> None:
    """Update the runtime heartbeat so the pool knows it is still alive."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        return
    runtime.last_heartbeat_at = utcnow()
    db.add(runtime)
    db.commit()


def mark_runtime_offline(db: Session, runtime_id: str) -> None:
    """Mark a runtime offline (admin or failure path)."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        return
    runtime.status = "offline"
    runtime.current_job_id = None
    runtime.last_heartbeat_at = utcnow()
    db.add(runtime)
    db.commit()


def create_runtime(
    db: Session,
    sandbox_id: str,
    runtime_index: int,
    cpu_count: int = 1,
    capabilities: dict | None = None,
) -> SandboxRuntime:
    """Create a new runtime inside a sandbox. Admin-only path."""
    existing = db.scalar(
        select(SandboxRuntime).where(
            SandboxRuntime.sandbox_id == sandbox_id,
            SandboxRuntime.runtime_index == runtime_index,
        )
    )
    if existing is not None:
        raise ApiError(409, "runtime_exists", "Runtime index already exists in this sandbox")
    runtime = SandboxRuntime(
        id=new_id(),
        sandbox_id=sandbox_id,
        runtime_index=runtime_index,
        cpu_count=cpu_count,
        status="idle",
        capabilities=capabilities or {},
    )
    db.add(runtime)
    db.commit()
    return runtime


def delete_runtime(db: Session, runtime_id: str) -> None:
    """Delete a runtime. Admin-only path; refuses if busy."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        return
    if runtime.status == "busy":
        raise ApiError(409, "runtime_busy", "Cannot delete a busy runtime; release it first")
    db.delete(runtime)
    db.commit()


def select_runtimes_for_job(
    db: Session,
    needed_cpus: int,
    max_runtimes: int | None = None,
    required_capability: str | None = None,
) -> list[SandboxRuntime]:
    """Select the best set of idle runtimes to satisfy `needed_cpus`.

    Greedy: prefer fewer, bigger runtimes first, then fill remaining CPUs with
    smaller idle runtimes. Returns the claimed (busy-marked) runtimes.
    """
    if max_runtimes is None:
        max_runtimes = needed_cpus
    claimed: list[SandboxRuntime] = []
    remaining = needed_cpus

    # First pass: claim runtimes whose cpu_count <= remaining, biggest first,
    # to avoid fragmenting big runtimes across tiny jobs.
    query = select(SandboxRuntime).where(SandboxRuntime.status == "idle")
    if required_capability:
        query = query.where(SandboxRuntime.capabilities.contains({required_capability: True}))
    candidates = list(db.scalars(query.order_by(SandboxRuntime.cpu_count.desc())).all())

    for cand in candidates:
        if remaining <= 0 or len(claimed) >= max_runtimes:
            break
        if cand.cpu_count <= remaining or len(claimed) == 0:
            cand.status = "busy"
            cand.last_heartbeat_at = utcnow()
            db.add(cand)
            claimed.append(cand)
            remaining -= cand.cpu_count

    if remaining > 0:
        # Rollback claims: we could not satisfy the full CPU request.
        for cand in claimed:
            cand.status = "idle"
            db.add(cand)
        db.commit()
        return []

    db.commit()
    return claimed
