"""Antigravity native-session helpers (conversation_id persistence + resumption).

Kept separate from the harness so the session logic is unit-testable offline. The
rules that keep resumption correct:

- A chat maps to one SDK conversation. The id is persisted on the Chat row only
  when a turn completes cleanly.
- A turn that pauses for approval/UI, fails, or is cancelled DROPS the stored id:
  the approval/UI resume path uses a separate agent (not the SDK session), so a
  stale session would diverge from the database transcript. Dropping it makes the
  next turn start a fresh session seeded from the full DB transcript.
- On resumption we send only the newest user message; the SDK session already holds
  prior history, so re-sending the transcript would duplicate it.

Every helper is a no-op unless ``ANTIGRAVITY_NATIVE_SESSIONS`` is enabled, so the
default (stateless, full-transcript) behaviour is unchanged.
"""
from __future__ import annotations

from typing import Any

from sqlalchemy.orm import Session

from ..config import Settings
from ..models import AgentRun, Chat


def resolve_session(db: Session, run: AgentRun, settings: Settings) -> tuple[Chat | None, str | None, bool]:
    """Return ``(chat, saved_conversation_id, resuming)`` for a native-session run."""
    if not settings.antigravity_native_sessions or not run.chat_id:
        return None, None, False
    chat = db.get(Chat, run.chat_id)
    if chat is None:
        return None, None, False
    saved = chat.antigravity_conversation_id or None
    return chat, saved, bool(saved)


def resume_payload(messages: list[dict[str, Any]]) -> str:
    """Newest user message content — the only new input when resuming a session."""
    for message in reversed(messages):
        if message.get("role") == "user":
            return str(message.get("content") or "")
    return ""


def config_session_args(settings: Settings, saved_conversation_id: str | None) -> dict[str, Any]:
    """AgentConfig kwargs enabling native session resumption (empty when disabled/new)."""
    if not settings.antigravity_native_sessions or not saved_conversation_id:
        return {}
    from google.antigravity import types

    return {
        "conversation_id": saved_conversation_id,
        "session_continuation_mode": types.SessionContinuationMode.CREATE_OR_RESUME,
    }


def sync_session(db: Session, chat: Chat | None, conversation_id: str | None, completed: bool) -> None:
    """Persist the SDK conversation_id on clean completion; drop it on any other outcome."""
    if chat is None:
        return
    chat.antigravity_conversation_id = conversation_id if completed else None
    db.commit()