import time

from app.services.request_budget import (
    COMPACT,
    FULL,
    MINIMAL,
    TIER_CONFIG,
    backoff_seconds,
    choose_tier,
    estimate_request_tokens,
    fit_gateway_request,
    get_budget_state,
    lower_tier,
    parse_rate_headers,
    parse_retry_after,
    parse_tpm_error,
    payload_chars_for_tier,
    record_budget_failure,
    record_rate_headers,
    record_tpm_limit,
    record_usage,
    tier_for_limit,
)


def test_parse_groq_413_size_error():
    err = parse_tpm_error(
        'Groq returned 413: {"error":{"message":"Request too large for model '
        "`openai/gpt-oss-120b` ... on tokens per minute (TPM): Limit 8000, "
        'Requested 9531, please reduce your message size"}}',
        413,
    )
    assert err is not None
    assert err.is_size is True
    assert err.limit == 8000
    assert err.requested == 9531
    assert err.limit_type == "TPM"
    assert backoff_seconds(err, {}, 0, rng=lambda: 0) == 0.0


def test_parse_429_rate_error_and_retry_after():
    err = parse_tpm_error(
        "Rate limit reached for model gpt-oss-120b on tokens per day (TPD): "
        "Limit 200000, Used 193487, Requested 7464. Please try again in 6m50.832s.",
        429,
    )
    assert err is not None
    assert err.is_rate is True
    assert err.limit == 200_000
    assert err.limit_type == "TPD"
    assert err.retry_after == 410.832
    assert backoff_seconds(err, {}, 0, rng=lambda: 0) == 30.0


def test_parse_provider_rate_headers():
    groq = parse_rate_headers({
        "x-ratelimit-limit-tokens": "8000",
        "x-ratelimit-remaining-tokens": "17997",
        "retry-after": "2",
    })
    assert groq["tpm_limit"] == 8000
    assert groq["remaining_tokens"] == 17997
    assert groq["retry_after"] == 2.0

    anthropic = parse_rate_headers({
        "anthropic-ratelimit-tokens-limit": "2000000",
        "anthropic-ratelimit-input-tokens-limit": "2000000",
        "retry-after": "7.5",
    })
    assert anthropic["tpm_limit"] == 2_000_000
    assert anthropic["itpm_limit"] == 2_000_000
    assert anthropic["retry_after"] == 7.5
    assert parse_retry_after("2m59.56s") == 179.56


def test_tier_thresholds_and_config_progression():
    assert tier_for_limit(None) == COMPACT
    assert tier_for_limit(8_000) == MINIMAL
    assert tier_for_limit(20_000) == COMPACT
    assert tier_for_limit(70_000) == FULL
    assert lower_tier(FULL) == COMPACT
    assert lower_tier(COMPACT) == MINIMAL
    assert lower_tier(MINIMAL) == MINIMAL
    assert TIER_CONFIG[FULL].enable_subagents is True
    assert TIER_CONFIG[COMPACT].mcp_tools_per_server > TIER_CONFIG[MINIMAL].mcp_tools_per_server
    assert TIER_CONFIG[MINIMAL].doc_chars < TIER_CONFIG[COMPACT].doc_chars
    assert payload_chars_for_tier(MINIMAL, 8_000) <= 12_000


def test_estimate_request_tokens_reflects_tier_and_calibration():
    base = estimate_request_tokens(
        prompt="x" * 2_000, payload_chars=4_000, tier=MINIMAL, chars_per_token=4.5
    )
    full = estimate_request_tokens(
        prompt="x" * 2_000, payload_chars=4_000, tier=FULL, chars_per_token=4.5
    )
    calibrated = estimate_request_tokens(
        prompt="x" * 2_000, payload_chars=4_000, tier=MINIMAL, chars_per_token=3.0
    )
    assert full > base
    assert calibrated > base


def test_budget_state_learns_from_headers_errors_and_success(db):
    assert choose_tier(db, "groq", "openai/gpt-oss-120b")[0] == COMPACT
    record_rate_headers(db, "groq", "openai/gpt-oss-120b", {"x-ratelimit-limit-tokens": "8000"})
    assert choose_tier(db, "groq", "openai/gpt-oss-120b")[0] == MINIMAL

    err = parse_tpm_error("Limit 8000, Requested 9531", 413)
    assert err is not None
    next_tier, state = record_budget_failure(db, "groq", "openai/gpt-oss-120b", FULL, err)
    assert next_tier == COMPACT
    assert state["tpm_limit"] == 8000
    assert state["limit_source"] == "error_413"

    record_usage(db, "groq", "openai/gpt-oss-120b", prompt_tokens=5_623, estimated_chars=28_966)
    assert get_budget_state(db, "groq", "openai/gpt-oss-120b")["ok_streak"] == 1

    record_tpm_limit(db, "groq", "gpt-high", 70_000, source="header")
    assert choose_tier(db, "groq", "gpt-high")[0] == FULL

    assert choose_tier(db, "unknown", "brand-new")[0] == COMPACT
    for _ in range(3):
        record_usage(db, "unknown", "brand-new", prompt_tokens=200, estimated_chars=1_000)
    assert choose_tier(db, "unknown", "brand-new")[0] == FULL


def test_choose_tier_honors_rate_cooldown(db):
    err = parse_tpm_error("Rate limit reached on TPM: Limit 30000. Try again in 2s.", 429)
    assert err is not None
    record_budget_failure(db, "mid", "model", FULL, err)
    assert choose_tier(db, "mid", "model")[0] == MINIMAL
    state = get_budget_state(db, "mid", "model")
    assert state["cooldown_until"] > time.time()


def test_fit_gateway_request_trims_under_low_tpm_limit():
    parsed = {
        "model": "default",
        "stream": False,
        "messages": (
            [{"role": "system", "content": "policy " * 10}]
            + [
                {"role": "user" if i % 2 else "assistant", "content": "y" * 5_000}
                for i in range(8)
            ]
        ),
        "tools": [
            {"type": "function", "function": {"name": f"t{i}", "description": "d" * 3_000}}
            for i in range(40)
        ],
    }
    fitted = fit_gateway_request(parsed, 8_000, chars_per_token=4.5)
    assert len(fitted["messages"]) < len(parsed["messages"])
    assert fitted["messages"][0]["role"] == "system"
    assert fitted["messages"][-1] == parsed["messages"][-1]
    assert len(fitted["tools"]) < len(parsed["tools"])
    assert all(len(t["function"]["description"]) <= 200 for t in fitted["tools"])
