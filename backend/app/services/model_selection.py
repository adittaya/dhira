from __future__ import annotations

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import Message
from .thinking import normalize_thinking_level

PROVIDER_PARAM = "dhira_provider="
MODEL_PARAM = "dhira_model="
THINKING_PARAM = "dhira_thinking="


def encode_gateway_model(
    base_model: str,
    *,
    provider: str | None = None,
    model: str | None = None,
    thinking_level: str | None = None,
) -> str:
    base, _, query = base_model.partition("?")
    parts = [
        part for part in query.split("&")
        if part and not part.startswith((PROVIDER_PARAM, MODEL_PARAM, THINKING_PARAM))
    ]
    if provider:
        parts.append(f"{PROVIDER_PARAM}{provider}")
    if model:
        parts.append(f"{MODEL_PARAM}{model}")
    level = normalize_thinking_level(thinking_level)
    if level:
        parts.append(f"{THINKING_PARAM}{level}")
    return f"{base}?{'&'.join(parts)}" if parts else base


def decode_gateway_model(raw_model: str) -> tuple[str, str | None, str | None, str | None]:
    base, sep, query = raw_model.partition("?")
    if not sep:
        return raw_model, None, None, None
    parts: list[str] = []
    provider = model = level = None
    for part in query.split("&"):
        if part.startswith(PROVIDER_PARAM):
            provider = part[len(PROVIDER_PARAM):] or None
        elif part.startswith(MODEL_PARAM):
            model = part[len(MODEL_PARAM):] or None
        elif part.startswith(THINKING_PARAM):
            try:
                level = normalize_thinking_level(part[len(THINKING_PARAM):])
            except ValueError:
                level = None
        elif part:
            parts.append(part)
    return (base + (f"?{'&'.join(parts)}" if parts else "")), provider, model, level


def latest_selection(db: Session, chat_id: str | None) -> tuple[str | None, str | None, str | None]:
    if not chat_id:
        return None, None, None
    context = db.scalar(
        select(Message.context).where(
            Message.chat_id == chat_id, Message.role == "user"
        ).order_by(Message.created_at.desc(), Message.id.desc()).limit(1)
    )
    if not isinstance(context, dict):
        return None, None, None
    provider = str(context.get("provider") or "") or None
    model = str(context.get("model") or "") or None
    thinking = context.get("thinking_level")
    if thinking is None:
        for key in ("thinking_variant", "thinking", "reasoning_effort"):
            if key in context:
                thinking = context.get(key)
                break
    try:
        normalized = normalize_thinking_level(thinking)
    except ValueError:
        normalized = None
    return provider, model, normalized
