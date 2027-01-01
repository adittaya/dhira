from __future__ import annotations

from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import Message

THINKING_LEVELS: tuple[str, ...] = ("minimal", "low", "medium", "high", "xhigh")
_THINKING_LEVEL_SET = frozenset(THINKING_LEVELS)
_THINKING_KEYS = ("thinking_level", "thinking_variant", "thinking", "reasoning_effort")
_MODEL_PARAM = "dhira_thinking="

THINKING_DIRECTIVES: dict[str, str] = {
    "minimal": "Reasoning depth: minimal. Keep internal analysis very short and answer directly.",
    "low": "Reasoning depth: low. Use brief, focused analysis before answering.",
    "medium": "Reasoning depth: medium. Balance concise analysis with careful verification.",
    "high": "Reasoning depth: high. Work through the problem carefully and check assumptions before answering.",
    "xhigh": "Reasoning depth: maximum. Use thorough step-by-step internal analysis, verify edge cases, and double-check the final result.",
}

OPENAI_REASONING_EFFORT: dict[str, str] = {
    "minimal": "low",
    "low": "low",
    "medium": "medium",
    "high": "high",
    "xhigh": "high",
}


def normalize_thinking_level(value: Any) -> str | None:
    if value is None:
        return None
    text = str(value).strip().lower()
    if text in ("", "default", "auto", "none", "off"):
        return None
    if text == "extra_high":
        text = "xhigh"
    if text not in _THINKING_LEVEL_SET:
        raise ValueError(
            "thinking_level must be one of: default, " + ", ".join(THINKING_LEVELS)
        )
    return text


def thinking_level_from_context(context: dict[str, Any] | None) -> str | None:
    if not isinstance(context, dict):
        return None
    for key in _THINKING_KEYS:
        if key in context:
            return normalize_thinking_level(context.get(key))
    return None


def latest_thinking_level(db: Session, chat_id: str | None) -> str | None:
    if not chat_id:
        return None
    context = db.scalar(
        select(Message.context).where(
            Message.chat_id == chat_id, Message.role == "user"
        ).order_by(Message.created_at.desc(), Message.id.desc()).limit(1)
    )
    if not isinstance(context, dict):
        return None
    return thinking_level_from_context(context)


def encode_model_thinking(model: str, level: str | None) -> str:
    normalized = normalize_thinking_level(level)
    if normalized is None:
        return decode_model_thinking(model)[0]
    base, _, query = model.partition("?")
    parts = [part for part in query.split("&") if part and not part.startswith(_MODEL_PARAM)]
    parts.append(f"{_MODEL_PARAM}{normalized}")
    return f"{base}?{'&'.join(parts)}"


def decode_model_thinking(model: str) -> tuple[str, str | None]:
    base, sep, query = model.partition("?")
    if not sep:
        return model, None
    parts: list[str] = []
    level: str | None = None
    for part in query.split("&"):
        if part.startswith(_MODEL_PARAM):
            try:
                level = normalize_thinking_level(part[len(_MODEL_PARAM):])
            except ValueError:
                level = None
        elif part:
            parts.append(part)
    return (base + (f"?{'&'.join(parts)}" if parts else "")), level


def thinking_directive(level: str | None) -> str | None:
    return THINKING_DIRECTIVES.get(normalize_thinking_level(level) or "")
