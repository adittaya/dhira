"""In-process registry of live agent conversations for native cancellation.

The background task that runs an agent turn registers its ``Conversation`` here;
the cancel endpoint looks it up by run id and calls ``cancel()`` to interrupt the
in-flight turn immediately. This is a best-effort same-process accelerator — the
durable ``AgentRun.status == "cancelled"`` flag remains the cross-worker fallback
(the harness re-checks it when the turn ends). All access happens from the single
asyncio event loop, so the plain dict needs no lock.
"""
from __future__ import annotations

import logging
from typing import Any

log = logging.getLogger(__name__)

_active: dict[str, Any] = {}


def register(run_id: str, conversation: Any) -> None:
    if conversation is not None:
        _active[run_id] = conversation


def unregister(run_id: str) -> None:
    _active.pop(run_id, None)


def is_active(run_id: str) -> bool:
    return run_id in _active


def active_run_ids() -> list[str]:
    return list(_active)


async def cancel(run_id: str) -> bool:
    """Interrupt the live turn for ``run_id``. Returns True if a conversation was cancelled."""
    conversation = _active.get(run_id)
    if conversation is None:
        return False
    try:
        await conversation.cancel()
        return True
    except Exception:  # best-effort; the durable DB-flag fallback still applies
        log.warning("native cancel failed for run %s", run_id, exc_info=True)
        return False