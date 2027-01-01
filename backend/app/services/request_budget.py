from __future__ import annotations

import random
import re
import time
from collections.abc import Mapping
from dataclasses import dataclass
from typing import Any

from sqlalchemy.orm import Session

from ..config import Settings
from .platform_settings import get_json, set_json

FULL = "full"
COMPACT = "compact"
MINIMAL = "minimal"
TIERS = (FULL, COMPACT, MINIMAL)
_RANK = {FULL: 0, COMPACT: 1, MINIMAL: 2}
_BUDGET_KEY = "model_request_budgets"

_LIMIT_PAIR = re.compile(
    r"limit\s*[:=]?\s*(\d+(?:\.\d+)?)\s*([KkMm])?\s*,?\s*"
    r"(?:used\s*[:=]?\s*\d+(?:\.\d+)?\s*[KkMm]?\s*,?\s*)?"
    r"requested\s*[:=]?\s*(\d+(?:\.\d+)?)\s*([KkMm])?",
    re.IGNORECASE,
)
_LIMIT_SINGLE = re.compile(
    r"(?:tokens per minute|tpm|itpm|output tokens per minute|otpm)[^\n]{0,120}?"
    r"limit\s*[:=]?\s*(\d+(?:\.\d+)?)\s*([KkMm])?",
    re.IGNORECASE,
)
_RETRY_TEXT = re.compile(
    r"try again in\s+(?:(\d+)\s*m)?\s*(?:(\d+(?:\.\d+)?)\s*s)?",
    re.IGNORECASE,
)
_RATE_HEADERS = {
    "x-ratelimit-limit-tokens": "tpm_limit",
    "anthropic-ratelimit-tokens-limit": "tpm_limit",
    "anthropic-ratelimit-input-tokens-limit": "itpm_limit",
    "anthropic-ratelimit-output-tokens-limit": "otpm_limit",
    "x-ratelimit-remaining-tokens": "remaining_tokens",
    "anthropic-ratelimit-tokens-remaining": "remaining_tokens",
    "x-ratelimit-limit-requests": "rpm_limit",
    "anthropic-ratelimit-requests-limit": "rpm_limit",
    "retry-after": "retry_after",
}


@dataclass(frozen=True, slots=True)
class BudgetConfig:
    tier: str
    payload_chars: int
    history_chars: int
    history_turns: int
    per_message_chars: int
    mcp_tools_per_server: int
    schema_desc_chars: int
    doc_chars: int
    tool_result_chars: int
    inline_skills_limit: int
    inline_skill_chars: int
    enable_subagents: bool
    eager_mcp: bool
    builtin_overhead_chars: int


TIER_CONFIG: dict[str, BudgetConfig] = {
    FULL: BudgetConfig(
        FULL, 120_000, 120_000, 4, 20_000, 200, 2_000, 2_000, 50_000,
        50, 200_000, True, True, 30_000,
    ),
    COMPACT: BudgetConfig(
        COMPACT, 36_000, 24_000, 6, 8_000, 16, 400, 500, 15_000,
        5, 30_000, False, False, 10_000,
    ),
    MINIMAL: BudgetConfig(
        MINIMAL, 12_000, 12_000, 3, 4_000, 8, 200, 160, 8_000,
        3, 12_000, False, False, 8_000,
    ),
}


@dataclass(slots=True)
class TpmError:
    kind: str
    status: int = 0
    limit: int | None = None
    requested: int | None = None
    retry_after: float | None = None
    limit_type: str = "TPM"

    @property
    def is_size(self) -> bool:
        return self.kind == "size"

    @property
    def is_rate(self) -> bool:
        return self.kind == "rate"


def _scale(value: str, suffix: str | None) -> int:
    number = float(value)
    unit = (suffix or "").upper()
    if unit == "K":
        number *= 1_000
    elif unit == "M":
        number *= 1_000_000
    return int(number)


def parse_retry_after(value: Any) -> float | None:
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return max(0.0, float(value))
    text = str(value).strip()
    try:
        return max(0.0, float(text))
    except ValueError:
        pass
    match = re.search(r"(?:(\d+)\s*m)?\s*(\d+(?:\.\d+)?)\s*s", text, re.IGNORECASE)
    if match:
        return max(0.0, (int(match.group(1) or 0) * 60) + float(match.group(2)))
    return None


def parse_tpm_error(text: str, status: int = 0) -> TpmError | None:
    raw = str(text or "")
    if not raw:
        return None
    lower = raw.lower()
    is_size = status == 413 or "request too large" in lower or "request entity too large" in lower
    is_rate = status == 429 or "rate limit" in lower or "resource_exhausted" in lower or "too many requests" in lower
    if not (is_size or is_rate):
        return None
    limit: int | None = None
    requested: int | None = None
    limit_type = "TPM"
    match = _LIMIT_PAIR.search(raw)
    if match:
        limit = _scale(match.group(1), match.group(2))
        requested = _scale(match.group(3), match.group(4))
    else:
        single = _LIMIT_SINGLE.search(raw)
        if single:
            limit = _scale(single.group(1), single.group(2))
    for candidate, label in (
        ("tokens per day", "TPD"), ("tpd", "TPD"),
        ("input tokens per minute", "ITPM"), ("itpm", "ITPM"),
        ("output tokens per minute", "OTPM"), ("otpm", "OTPM"),
        ("requests per minute", "RPM"), ("rpm", "RPM"),
        ("requests per day", "RPD"), ("rpd", "RPD"),
    ):
        if candidate in lower:
            limit_type = label
            break
    retry_after: float | None = None
    retry_match = _RETRY_TEXT.search(raw)
    if retry_match:
        retry_after = max(0.0, (int(retry_match.group(1) or 0) * 60) + float(retry_match.group(2) or 0))
    return TpmError(
        kind="size" if is_size else "rate",
        status=status,
        limit=limit,
        requested=requested,
        retry_after=retry_after,
        limit_type=limit_type,
    )


def parse_rate_headers(headers: Mapping[str, Any] | None) -> dict[str, Any]:
    out: dict[str, Any] = {}
    if not headers:
        return out
    folded = {str(k).lower(): v for k, v in headers.items()}
    for name, key in _RATE_HEADERS.items():
        if name in folded:
            value = folded[name]
            parsed = parse_retry_after(value) if key == "retry_after" else None
            out[key] = parsed if parsed is not None else _scale(str(value), None) if key.endswith("_limit") or key == "remaining_tokens" else str(value)
    return out


def tier_for_limit(limit: int | None) -> str:
    if limit is None:
        return COMPACT
    if limit < 12_000:
        return MINIMAL
    if limit < 40_000:
        return COMPACT
    return FULL


def lower_tier(tier: str) -> str:
    return TIERS[min(_RANK.get(tier, 0) + 1, len(TIERS) - 1)]


def worse_tier(first: str, second: str) -> str:
    return first if _RANK.get(first, 0) >= _RANK.get(second, 0) else second


def estimate_tokens(chars: int, chars_per_token: float = 4.5) -> int:
    return max(1, int(max(0, chars) / max(2.0, min(8.0, chars_per_token))))


def estimate_request_tokens(
    *,
    prompt: str,
    payload_chars: int,
    tools: list[Any] | None = None,
    native_mcp_configs: list[Any] | None = None,
    inline_skills: list[Any] | None = None,
    tier: str = FULL,
    chars_per_token: float = 4.5,
) -> int:
    cfg = TIER_CONFIG.get(tier, TIER_CONFIG[COMPACT])
    tool_chars = sum(len(str(getattr(tool, "input_schema", "") or "")) for tool in (tools or []))
    mcp_chars = sum(
        max(0, len(getattr(m, "enabled_tools", None) or []) - 1) * 700
        + len(str(getattr(m, "name", "") or ""))
        for m in (native_mcp_configs or [])
    )
    skill_chars = sum(
        len(str(getattr(s, "name", "") or "")) + len(str(getattr(s, "description", "") or ""))
        + len(str(getattr(s, "content", "") or ""))
        for s in (inline_skills or [])
    )
    total = (
        len(prompt) + payload_chars + tool_chars + mcp_chars + skill_chars
        + cfg.builtin_overhead_chars
    )
    return estimate_tokens(total, chars_per_token)


def payload_chars_for_tier(tier: str, limit: int | None = None, settings: Settings | None = None) -> int:
    cfg = TIER_CONFIG.get(tier, TIER_CONFIG[COMPACT])
    cap = cfg.payload_chars
    if limit:
        cap = min(cap, max(5_000, int(limit * 3.2)))
    if tier == MINIMAL and settings is not None:
        cap = min(cap, max(4_000, settings.antigravity_compact_payload_chars))
    return max(4_000, cap)


def _default_state() -> dict[str, Any]:
    return {
        "tpm_limit": None,
        "limit_type": "TPM",
        "limit_source": "",
        "tier": COMPACT,
        "ok_streak": 0,
        "peak_prompt_tokens": 0,
        "chars_per_token": 4.5,
        "cooldown_until": 0.0,
        "cooldown_tier": MINIMAL,
        "requests": 0,
        "budget_retries": 0,
    }


def _key(provider: str, model: str) -> str:
    return f"{provider or 'unknown'}/{model or 'unknown'}"


def get_budget_state(db: Session, provider: str, model: str) -> dict[str, Any]:
    data = get_json(db, _BUDGET_KEY)
    state = _default_state()
    stored = data.get(_key(provider, model))
    if isinstance(stored, dict):
        state.update({k: v for k, v in stored.items() if k in state})
    return state


def save_budget_state(db: Session, provider: str, model: str, **updates: Any) -> dict[str, Any]:
    data = get_json(db, _BUDGET_KEY)
    key = _key(provider, model)
    state = get_budget_state(db, provider, model)
    state.update(updates)
    data[key] = state
    set_json(db, _BUDGET_KEY, data)
    return state


def record_tpm_limit(
    db: Session, provider: str, model: str, limit: int, *,
    limit_type: str = "TPM", source: str = "error",
) -> dict[str, Any]:
    state = get_budget_state(db, provider, model)
    if limit <= 0:
        return state
    previous = state.get("tpm_limit")
    if previous is not None and source != "header" and int(previous) <= limit:
        return state
    return save_budget_state(
        db, provider, model,
        tpm_limit=int(limit),
        limit_type=limit_type,
        limit_source=source,
        ok_streak=0,
    )


def record_rate_headers(db: Session, provider: str, model: str, headers: Mapping[str, Any] | None) -> dict[str, Any]:
    parsed = parse_rate_headers(headers)
    updates: dict[str, Any] = {}
    if parsed.get("tpm_limit"):
        updates["tpm_limit"] = int(parsed["tpm_limit"])
        updates["limit_type"] = "ITPM" if parsed.get("itpm_limit") else "TPM"
        updates["limit_source"] = "header"
        updates["ok_streak"] = max(0, int(get_budget_state(db, provider, model).get("ok_streak", 0)))
    if not updates:
        return get_budget_state(db, provider, model)
    return save_budget_state(db, provider, model, **updates)


def record_usage(
    db: Session, provider: str, model: str, *,
    prompt_tokens: int, completion_tokens: int = 0, estimated_chars: int = 0,
) -> dict[str, Any]:
    state = get_budget_state(db, provider, model)
    peak = max(int(state.get("peak_prompt_tokens") or 0), int(prompt_tokens or 0))
    ratio = float(state.get("chars_per_token") or 4.5)
    if estimated_chars > 0 and prompt_tokens > 0:
        observed = max(2.5, min(6.5, estimated_chars / max(1, prompt_tokens)))
        ratio = round((ratio * 0.7) + (observed * 0.3), 2)
    return save_budget_state(
        db, provider, model,
        peak_prompt_tokens=peak,
        chars_per_token=ratio,
        requests=int(state.get("requests") or 0) + 1,
        ok_streak=int(state.get("ok_streak") or 0) + 1,
    )


def record_budget_failure(
    db: Session, provider: str, model: str, tier: str, err: TpmError,
) -> tuple[str, dict[str, Any]]:
    state = get_budget_state(db, provider, model)
    next_tier = lower_tier(tier)
    updates: dict[str, Any] = {
        "tier": next_tier,
        "ok_streak": 0,
        "budget_retries": int(state.get("budget_retries") or 0) + 1,
    }
    if (
        err.limit and err.limit_type in ("TPM", "ITPM")
        and (err.is_size or state.get("tpm_limit") is None or int(state["tpm_limit"]) > err.limit)
    ):
        updates["tpm_limit"] = int(err.limit)
        updates["limit_type"] = err.limit_type
        updates["limit_source"] = "error_413" if err.is_size else "error_429"
    if err.is_rate:
        updates["cooldown_until"] = time.time() + 60
        updates["cooldown_tier"] = MINIMAL
    else:
        updates["cooldown_until"] = 0.0
    return next_tier, save_budget_state(db, provider, model, **updates)


def choose_tier(db: Session, provider: str, model: str) -> tuple[str, dict[str, Any]]:
    state = get_budget_state(db, provider, model)
    limit = state.get("tpm_limit")
    if limit:
        tier = tier_for_limit(int(limit))
        if float(state.get("cooldown_until") or 0) > time.time():
            tier = worse_tier(tier, str(state.get("cooldown_tier") or MINIMAL))
        return tier, state
    tier = str(state.get("tier") or COMPACT)
    streak = int(state.get("ok_streak") or 0)
    if streak >= 3 and tier == COMPACT:
        tier = FULL
    elif streak >= 2 and tier == MINIMAL:
        tier = COMPACT
    return tier, state


def backoff_seconds(
    err: TpmError | None, headers: Mapping[str, Any] | None = None,
    attempt: int = 0, rng: Any = random.random,
) -> float:
    if err is not None and err.is_size:
        return 0.0
    retry_after = None
    if err is not None:
        retry_after = err.retry_after
    if retry_after is None:
        retry_after = parse_rate_headers(headers).get("retry_after")
    if retry_after is not None:
        return min(30.0, max(0.0, float(retry_after)) + rng() * 0.3)
    return min(8.0, (1.5 ** max(0, attempt)) + rng() * 0.4)


def fit_gateway_request(
    parsed: dict[str, Any], limit: int, *, chars_per_token: float = 4.5,
) -> dict[str, Any]:
    budget_chars = max(2_000, int(limit * 0.8 * chars_per_token))
    messages = [dict(m) for m in (parsed.get("messages") or []) if isinstance(m, dict)]
    system = [m for m in messages if m.get("role") == "system"]
    rest = [m for m in messages if m.get("role") != "system"]

    tools = [dict(t) for t in (parsed.get("tools") or []) if isinstance(t, dict)]
    for tool in tools:
        function = tool.get("function")
        if isinstance(function, dict) and isinstance(function.get("description"), str):
            function["description"] = function["description"][:200]

    def size(msgs: list[dict[str, Any]], tool_list: list[dict[str, Any]] | None = None) -> int:
        return len(str({"messages": msgs, "tools": tools if tool_list is None else tool_list}))

    while rest and size(system + rest, []) > budget_chars and len(rest) > 1:
        next_user = next((i for i, m in enumerate(rest[1:], 1) if m.get("role") == "user"), None)
        drop = next_user if next_user is not None else 1
        rest = rest[drop:]
    if rest and size(system + rest, []) > budget_chars:
        rest[-1]["content"] = str(rest[-1].get("content") or "")[: max(1_000, budget_chars // 3)]
    for message in reversed(rest[:-1]):
        if size(system + rest, []) <= budget_chars:
            break
        content = str(message.get("content") or "")
        if len(content) > 400:
            message["content"] = content[:400]

    while tools and size(system + rest, tools) > budget_chars:
        tools.pop()
    if system and size(system + rest, tools) > budget_chars:
        system[0]["content"] = str(system[0].get("content") or "")[: max(500, budget_chars // 4)]
    return {**parsed, "messages": system + rest, "tools": tools or None}
