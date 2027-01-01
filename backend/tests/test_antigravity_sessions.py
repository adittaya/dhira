"""Native-session helper tests (conversation_id resolution, resumption payload, config, sync).

The full run() resumption path requires the live harness; these unit tests cover the
session logic in isolation so the flag-gated behaviour is verified without a model.
"""
from __future__ import annotations

from app.config import Settings
from app.models import AgentRun, Chat
from app.services.antigravity_sessions import (
    config_session_args,
    resolve_session,
    resume_payload,
    sync_session,
)

_CONV = "a1b2c3d4e5f6g7h8i9j0k1l2m3n4o5p6"  # 32 chars, SDK-valid charset


def _run(db, chat_id="chat-1") -> AgentRun:
    run = AgentRun(
        id="run-1", workspace_id="ws-1", actor_id="user-1", status="running",
        provider="antigravity", model="m", chat_id=chat_id,
    )
    db.add(run)
    db.commit()
    return run


def _chat(db, conv_id=None, chat_id="chat-1") -> Chat:
    chat = Chat(id=chat_id, workspace_id="ws-1", owner_id="user-1", antigravity_conversation_id=conv_id)
    db.add(chat)
    db.commit()
    return chat


def _on() -> Settings:
    return Settings(antigravity_native_sessions=True)


def test_resolve_session_disabled(db):
    _chat(db, conv_id=_CONV)
    chat, saved, resuming = resolve_session(db, _run(db), Settings())
    assert chat is None and saved is None and resuming is False


def test_resolve_session_new_chat(db):
    _chat(db, conv_id=None)
    chat, saved, resuming = resolve_session(db, _run(db), _on())
    assert chat is not None and saved is None and resuming is False


def test_resolve_session_resumes_saved_id(db):
    _chat(db, conv_id=_CONV)
    _, saved, resuming = resolve_session(db, _run(db), _on())
    assert saved == _CONV and resuming is True


def test_resolve_session_no_chat_id(db):
    chat, saved, resuming = resolve_session(db, _run(db, chat_id=None), _on())
    assert chat is None and saved is None and resuming is False


def test_resume_payload_picks_newest_user_message():
    messages = [
        {"role": "system", "content": "policy"},
        {"role": "user", "content": "first"},
        {"role": "assistant", "content": "reply"},
        {"role": "tool", "content": "tool output"},
        {"role": "user", "content": "the new one"},
    ]
    assert resume_payload(messages) == "the new one"


def test_resume_payload_empty_when_no_user_message():
    assert resume_payload([{"role": "assistant", "content": "x"}]) == ""


def test_config_session_args_disabled():
    assert config_session_args(Settings(), _CONV) == {}


def test_config_session_args_new_conversation():
    assert config_session_args(_on(), None) == {}


def test_config_session_args_resume():
    args = config_session_args(_on(), _CONV)
    assert args["conversation_id"] == _CONV
    assert args["session_continuation_mode"].value == "create_or_resume"


def test_sync_session_persists_on_completion(db):
    chat = _chat(db, conv_id=None)
    sync_session(db, chat, _CONV, True)
    assert chat.antigravity_conversation_id == _CONV


def test_sync_session_clears_on_pause_or_failure(db):
    chat = _chat(db, conv_id=_CONV)
    sync_session(db, chat, None, False)
    assert chat.antigravity_conversation_id is None


def test_sync_session_noop_without_chat(db):
    sync_session(db, None, _CONV, True)  # must not raise


def test_config_injects_session_args(db):
    """_config wires conversation_id + continuation mode into the real SDK config."""
    from app.services.harness import AntigravityHarness

    harness = AntigravityHarness()
    args = config_session_args(_on(), _CONV)
    cfg = harness._config(harness._sdk(), _on(), "prompt", [], [], [], db, session_args=args)
    assert cfg.conversation_id == _CONV
    assert cfg.session_continuation_mode.value == "create_or_resume"


def test_config_omits_session_args_when_disabled(db):
    from app.services.harness import AntigravityHarness

    harness = AntigravityHarness()
    cfg = harness._config(harness._sdk(), Settings(), "prompt", [], [], [], db, session_args={})
    assert cfg.conversation_id is None