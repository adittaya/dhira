"""Tests for the Antigravity harness and the local inference gateway."""
from __future__ import annotations

import asyncio
import json

import pytest
from fastapi.testclient import TestClient
from sqlalchemy.orm import sessionmaker

from app.adapters.llm import Completion, ModelAdapter
from app.config import Settings
from app.db import get_db
from app.main import app
from app.providers import get_agent_harness, set_model_adapter
from app.services.harness import AntigravityHarness
from app.services.tools import ToolSpec

from .conftest import USER_A


class _GatewayAdapter(ModelAdapter):
    """Fake admin-selected model adapter; records the gateway call, returns a fixed completion."""
    name = "gateway-fake"

    def __init__(self):
        self.calls: list[dict] = []
        self.completion = Completion(
            content="gateway answer",
            tool_calls=[{
                "id": "call_1",
                "type": "function",
                "function": {"name": "current_time", "arguments": "{}"},
            }],
            usage={"prompt_tokens": 7, "completion_tokens": 3},
            model="selected-model",
        )

    async def complete(self, messages, tools=None, model=None) -> Completion:
        self.calls.append({"messages": messages, "tools": tools, "model": model})
        return self.completion

    async def stream(self, messages, model=None):
        yield "gateway answer"


@pytest.fixture()
def gateway_adapter():
    adapter = _GatewayAdapter()
    set_model_adapter(adapter)
    yield adapter
    set_model_adapter(None)


def test_harness_selection():
    assert isinstance(get_agent_harness(Settings(agent_harness="antigravity")), AntigravityHarness)
    assert get_agent_harness(Settings(agent_harness="inprocess")).name == "inprocess"


def test_antigravity_config_uses_openai_gateway(db):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    settings = Settings(antigravity_backend="openai", gateway_model="default")
    config = harness._config(sdk, settings, "system prompt", [], [], [], db)
    assert config.model == "default"
    assert config.base_url == settings.resolved_gateway_url
    assert config.base_url.endswith("/api/v1/inference/gateway")


def test_antigravity_tools_use_explicit_json_schema():
    spec = ToolSpec(
        "builtin:echo", "echo", "Echo a value.",
        {"type": "object", "properties": {"value": {"type": "string"}}, "required": ["value"]},
        False, lambda args: {"echo": args.get("value", "")},
    )
    tools = AntigravityHarness()._tools(AntigravityHarness()._sdk(), [spec], Settings(), {})
    assert len(tools) == 1
    assert tools[0].input_schema == spec.input_schema
    assert tools[0].fn.__name__.startswith("dhira_echo_")


def test_antigravity_config_compacts_large_payload(db):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    spec = ToolSpec(
        "builtin:echo", "echo", "First line\n" + "detail " * 300,
        {"type": "object", "properties": {"value": {
            "type": "string", "description": "detail " * 100,
        }}},
        False, lambda args: {"echo": args.get("value", "")},
    )
    tools = harness._tools(sdk, [spec], Settings(), {})
    settings = Settings(antigravity_compact_payload_chars=8_000)
    config = harness._config(
        sdk, settings, "x" * 9_000, tools, [], [spec], db, payload_chars=500
    )
    assert config.capabilities.enable_subagents is False
    assert sdk["BuiltinTools"].INVOKE_SUBAGENT not in config.capabilities.enabled_tools
    assert config.subagents == []
    assert len(config.tools[0].fn.__doc__) <= 160
    assert len(config.tools[0].input_schema["properties"]["value"]["description"]) <= 200


def test_compact_transcript_bounds_history():
    from app.services.harness import _compact_transcript

    messages = [{"role": "system", "content": "policy"}] + [
        {"role": "user" if i % 2 else "assistant", "content": "y" * 9_000}
        for i in range(6)
    ]
    compact = _compact_transcript(messages)
    assert len(compact) < 13_000
    assert "policy" not in compact


def test_antigravity_config_keeps_subagents_under_budget(db):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    config = harness._config(
        sdk, Settings(antigravity_compact_payload_chars=40_000), "short prompt", [], [], [], db
    )
    assert config.capabilities.enable_subagents is True
    assert sdk["BuiltinTools"].INVOKE_SUBAGENT in config.capabilities.enabled_tools


def test_inference_gateway_returns_openai_shape(db, gateway_adapter):
    factory = sessionmaker(bind=db.bind, autoflush=False, expire_on_commit=False)
    app.dependency_overrides[get_db] = lambda: factory()
    responses = {}
    try:
        with TestClient(app) as client:
            for path in ("/api/v1/inference/gateway/chat/completions",
                         "/api/v1/inference/gateway/v1/chat/completions"):
                responses[path] = client.post(
                    path,
                    json={
                        "model": "big-pickle",
                        "messages": [{"role": "user", "content": "hello"}],
                        "tools": [{"type": "function", "function": {"name": "current_time", "parameters": {}}}],
                    },
                    headers=USER_A,
                )
    finally:
        app.dependency_overrides.clear()
    for response in responses.values():
        assert response.status_code == 200, response.text
        body = response.json()
        assert body["object"] == "chat.completion"
        assert body["choices"][0]["message"]["content"] == "gateway answer"
        assert body["choices"][0]["message"]["tool_calls"][0]["function"]["name"] == "current_time"
        assert body["usage"] == {"prompt_tokens": 7, "completion_tokens": 3, "total_tokens": 10}
    # The gateway forwards to the admin-selected adapter; the SDK's placeholder
    # model name is ignored (the adapter's selected model is authoritative).
    assert len(gateway_adapter.calls) == 2
    assert gateway_adapter.calls[0]["model"] is None
    assert gateway_adapter.calls[0]["messages"] == [{"role": "user", "content": "hello"}]


def test_inference_gateway_streams_openai_chunks(db, gateway_adapter):
    factory = sessionmaker(bind=db.bind, autoflush=False, expire_on_commit=False)
    app.dependency_overrides[get_db] = lambda: factory()
    try:
        with TestClient(app) as client:
            response = client.post(
                "/api/v1/inference/gateway/chat/completions",
                json={
                    "model": "big-pickle",
                    "messages": [{"role": "user", "content": "hello"}],
                    "stream": True,
                },
                headers=USER_A,
            )
    finally:
        app.dependency_overrides.clear()
    assert response.status_code == 200, response.text
    assert "data: [DONE]" in response.text
    chunks = [
        json.loads(line[5:])
        for line in response.text.splitlines()
        if line.startswith("data: ") and line != "data: [DONE]"
    ]
    # OpenAI streaming: the last chunk carrying choices holds finish_reason;
    # a trailing usage chunk (empty choices) follows it.
    content_chunks = [c for c in chunks if c.get("choices")]
    assert content_chunks[-1]["choices"][0]["finish_reason"] == "tool_calls"
    assert chunks[-1].get("choices") == []
    assert "usage" in chunks[-1]


def test_gateway_payload_preserves_tool_call_id():
    """Tool-result messages must keep tool_call_id or the provider 400s the request."""
    from app.config import Settings
    from app.routers.inference import _payload

    out = _payload({"messages": [
        {"role": "user", "content": "hi"},
        {"role": "assistant", "content": "", "tool_calls": [
            {"id": "tc1", "type": "function", "function": {"name": "f", "arguments": "{}"}}]},
        {"role": "tool", "tool_call_id": "tc1", "content": "result"},
    ]}, Settings())
    msgs = out["messages"]
    assert msgs[2]["role"] == "tool"
    assert msgs[2]["tool_call_id"] == "tc1"
    assert msgs[1]["tool_calls"][0]["id"] == "tc1"


def test_antigravity_stream_deltas_emit_batched_events(db):
    from app.models import AgentRun
    from app.services.harness import _stream_deltas
    from app.services.run_events import list_run_events

    run = AgentRun(
        id="stream-run", workspace_id="ws-1", actor_id="user-1",
        status="running", provider="test", model="test",
    )
    db.add(run)
    db.commit()
    pieces = ["x" * 45, "y" * 45, "z" * 45]

    class FakeResponse:
        async def __aiter__(self):
            for piece in pieces:
                yield piece

    content = asyncio.run(_stream_deltas(db, run, FakeResponse()))
    assert content == "".join(pieces)
    events = list_run_events(db, run.id, after=0, limit=50)
    deltas = [event for event in events if event.type == "assistant.delta"]
    assert len(deltas) >= 2
    assert "".join(delta.payload["delta"] for delta in deltas) == content


def test_finish_with_events_suppresses_redundant_delta(db):
    from app.models import AgentRun
    from app.services.run_events import list_run_events
    from app.services.runtime import _finish_with_events

    run = AgentRun(
        id="fin-run", workspace_id="ws-1", actor_id="user-1", chat_id="chat-1",
        status="running", provider="test", model="test",
    )
    db.add(run)
    db.commit()

    _finish_with_events(db, run, "completed", "full answer", emit_content_delta=False)
    events = list_run_events(db, run.id, after=0, limit=50)
    types = [event.type for event in events]
    assert "assistant.delta" not in types
    assert "run.finished" in types
    assert run.status == "completed"


def test_antigravity_tier_configs_scale_with_budget(db):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    spec = ToolSpec(
        "builtin:echo", "echo", "First line\n" + "detail " * 300,
        {"type": "object", "properties": {"value": {
            "type": "string", "description": "detail " * 100,
        }}},
        False, lambda args: {"echo": args.get("value", "")},
    )
    settings = Settings()
    compact = harness._config(
        sdk, settings, "x" * 2_000, harness._tools(sdk, [spec], settings, {}, tier="compact"),
        [], [spec], db, tier="compact",
    )
    minimal = harness._config(
        sdk, settings, "x" * 2_000, harness._tools(sdk, [spec], settings, {}, tier="minimal"),
        [], [spec], db, tier="minimal",
    )
    full = harness._config(
        sdk, settings, "x" * 2_000, harness._tools(sdk, [spec], settings, {}, tier="full"),
        [], [spec], db, tier="full",
    )
    assert full.capabilities.enable_subagents is True
    assert compact.capabilities.enable_subagents is False
    assert minimal.capabilities.enable_subagents is False
    assert len(compact.tools[0].input_schema["properties"]["value"]["description"]) == 400
    assert len(minimal.tools[0].input_schema["properties"]["value"]["description"]) == 200
    assert len(minimal.tools[0].fn.__doc__) <= 160
    assert len(full.tools[0].input_schema["properties"]["value"]["description"]) > 400


def test_transcript_for_tier_preserves_recent_turns():
    from app.services.harness import _transcript_for_tier
    from app.services.request_budget import TIER_CONFIG

    messages = [{"role": "system", "content": "policy"}] + [
        {"role": "user" if i % 2 else "assistant", "content": f"turn-{i}:" + "y" * 9_000}
        for i in range(6)
    ]
    minimal = _transcript_for_tier(messages, TIER_CONFIG["minimal"], 12_000)
    assert "turn-5" in minimal
    assert "turn-0" not in minimal
    assert "policy" not in minimal
    assert len(minimal) <= 12_000
    full = _transcript_for_tier(messages, TIER_CONFIG["full"], 120_000)
    assert "turn-0" in full


def _fake_antigravity_sdk(responses: list[str | Exception], configs: list):
    from types import SimpleNamespace

    class FakeBuiltins:
        none = staticmethod(list)
        INVOKE_SUBAGENT = "invoke_subagent"
        RUN_WORKFLOW = "run_workflow"
        VIEW_FILE = "view_file"
        CREATE_FILE = "create_file"
        EDIT_FILE = "edit_file"

    class FakeTypes:
        HookResult = staticmethod(lambda **kw: SimpleNamespace(**kw))
        SubagentCapabilities = staticmethod(lambda **kw: SimpleNamespace(**kw))
        SubagentInheritSkillsConfig = staticmethod(lambda **kw: SimpleNamespace(**kw))
        SubagentConfig = staticmethod(lambda **kw: SimpleNamespace(**kw))
        InlineSkill = staticmethod(lambda **kw: SimpleNamespace(**kw))
        McpStreamableHttpServer = staticmethod(lambda **kw: SimpleNamespace(**kw))

    class FakeHooks:
        def pre_turn(self, fn):
            return fn

        def pre_tool_call_decide(self, fn):
            return fn

        def post_tool_call(self, fn):
            return fn

        def on_tool_error(self, fn):
            return fn

    class FakeAgent:
        def __init__(self, config):
            configs.append(config)

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def chat(self, payload):
            outcome = responses.pop(0)
            if isinstance(outcome, Exception):
                raise outcome

            class Response:
                def __aiter__(self):
                    async def gen():
                        yield outcome
                    return gen()

            return Response()

    return {
        "Agent": FakeAgent,
        "BuiltinTools": FakeBuiltins,
        "CapabilitiesConfig": lambda **kw: SimpleNamespace(**kw),
        "LocalAgentConfig": lambda **kw: SimpleNamespace(**kw),
        "LocalOpenAIAgentConfig": lambda **kw: SimpleNamespace(**kw),
        "ToolWithSchema": lambda fn, schema: SimpleNamespace(fn=fn, input_schema=schema),
        "hooks": FakeHooks(),
        "types": FakeTypes(),
    }


def test_adaptive_retry_checks_executed_tools():
    from app.services.harness import AntigravityHarness

    assert AntigravityHarness._safe_to_retry({"tool_count": 0, "tool_names": []}) is True
    assert AntigravityHarness._safe_to_retry({
        "tool_count": 1, "tool_names": ["builtin:respond_blocks"],
    }) is True
    assert AntigravityHarness._safe_to_retry({
        "tool_count": 1, "tool_names": ["sandbox_colab_cc478212.run_code"],
    }) is False
    assert AntigravityHarness._safe_to_retry({
        "tool_count": 2, "tool_names": ["builtin:respond_blocks", "builtin:create_artifact"],
    }) is False


def test_adaptive_harness_downgrades_on_groq_413(db, monkeypatch):
    from app.models import AgentRun, Chat
    from app.services.request_budget import get_budget_state

    configs: list = []
    sdk = _fake_antigravity_sdk([
        RuntimeError(
            'Groq returned 413: {"error":{"message":"Request too large for model '
            "`openai/gpt-oss-120b` ... on tokens per minute (TPM): Limit 8000, "
            'Requested 9531"}}'
        ),
        "recovered answer",
    ], configs)
    monkeypatch.setattr(AntigravityHarness, "_sdk", staticmethod(lambda: sdk))
    db.add(Chat(id="chat-413", workspace_id="ws-1", owner_id="user-1"))
    run = AgentRun(
        id="budget-413-run", chat_id="chat-413", workspace_id="ws-1", actor_id="user-1",
        status="pending", provider="antigravity", model="default",
    )
    db.add(run)
    db.commit()
    settings = Settings(
        antigravity_native_events=False, antigravity_native_cancel=False,
        antigravity_native_mcp=False, antigravity_native_skills=False,
    )
    adapter = _GatewayAdapter()
    provider, model = AntigravityHarness._runtime_identity(db, settings, adapter)
    outcome = asyncio.run(
        AntigravityHarness().run(db, run, [], adapter, settings)
    )
    assert outcome.status == "completed"
    assert outcome.content == "recovered answer"
    assert len(configs) == 2
    state = get_budget_state(db, provider, model)
    assert state["tpm_limit"] == 8000
    assert state["limit_source"] == "error_413"


def test_adaptive_harness_respects_429_retry_after(db, monkeypatch):
    from app.models import AgentRun, Chat
    from app.services import harness as harness_module
    from app.services.request_budget import get_budget_state

    slept: list[float] = []

    async def _fast_sleep(seconds: float):
        slept.append(seconds)

    monkeypatch.setattr(harness_module.asyncio, "sleep", _fast_sleep)
    configs: list = []
    sdk = _fake_antigravity_sdk([
        RuntimeError("Rate limit reached on tokens per minute (TPM): Limit 30000. Try again in 2s."),
        "after backoff",
    ], configs)
    monkeypatch.setattr(AntigravityHarness, "_sdk", staticmethod(lambda: sdk))
    db.add(Chat(id="chat-429", workspace_id="ws-1", owner_id="user-1"))
    run = AgentRun(
        id="budget-429-run", chat_id="chat-429", workspace_id="ws-1", actor_id="user-1",
        status="pending", provider="antigravity", model="default",
    )
    db.add(run)
    db.commit()
    settings = Settings(
        antigravity_native_events=False, antigravity_native_cancel=False,
        antigravity_native_mcp=False, antigravity_native_skills=False,
    )
    adapter = _GatewayAdapter()
    provider, model = AntigravityHarness._runtime_identity(db, settings, adapter)
    outcome = asyncio.run(
        AntigravityHarness().run(db, run, [], adapter, settings)
    )
    assert outcome.status == "completed"
    assert outcome.content == "after backoff"
    assert slept and slept[0] >= 2.0
    state = get_budget_state(db, provider, model)
    assert state["tpm_limit"] == 30000
    assert state["cooldown_until"] > 0


def test_inference_gateway_trims_and_retries_on_413(db, gateway_adapter):
    from app.adapters.llm import ModelAdapter, ModelAdapterError
    from app.services.request_budget import get_budget_state

    class _LowTpmAdapter(ModelAdapter):
        name = "low-tpm"
        provider = "groq"
        model = "openai/gpt-oss-120b"

        def __init__(self):
            self.calls: list[dict] = []

        async def complete(self, messages, tools=None, model=None):
            self.calls.append({"messages": messages, "tools": tools})
            if len(self.calls) == 1:
                raise ModelAdapterError(
                    'Groq returned 413: Request too large ... Limit 8000, Requested 9531',
                    status_code=413,
                    headers={"x-ratelimit-limit-tokens": "8000"},
                )
            return Completion(
                content="trimmed ok",
                usage={"prompt_tokens": 1_200, "completion_tokens": 20},
                model="openai/gpt-oss-120b",
            )

    adapter = _LowTpmAdapter()
    set_model_adapter(adapter)
    factory = sessionmaker(bind=db.bind, autoflush=False, expire_on_commit=False)
    app.dependency_overrides[get_db] = lambda: factory()
    try:
        with TestClient(app) as client:
            response = client.post(
                "/api/v1/inference/gateway/chat/completions",
                json={
                    "model": "default",
                    "messages": [{"role": "system", "content": "policy" * 10}] + [
                        {"role": "user" if i % 2 else "assistant", "content": "y" * 5_000}
                        for i in range(8)
                    ],
                    "tools": [
                        {"type": "function", "function": {
                            "name": f"tool_{i}", "description": "d" * 3_000,
                            "parameters": {"type": "object", "properties": {}},
                        }}
                        for i in range(40)
                    ],
                },
                headers=USER_A,
            )
    finally:
        app.dependency_overrides.clear()
        set_model_adapter(gateway_adapter)
    assert response.status_code == 200, response.text
    assert response.json()["choices"][0]["message"]["content"] == "trimmed ok"
    assert len(adapter.calls) == 2
    assert len(adapter.calls[1]["messages"]) < len(adapter.calls[0]["messages"])
    assert len(adapter.calls[1]["tools"]) < len(adapter.calls[0]["tools"])
    assert get_budget_state(db, "groq", "openai/gpt-oss-120b")["tpm_limit"] == 8000


def test_sanitize_json_schema_adds_items_to_nested_arrays():
    from app.services.tools import sanitize_json_schema

    raw = {
        "type": "object",
        "properties": {
            "tags": {"type": "array"},
            "nested": {
                "type": "object",
                "properties": {
                    "matrix": {
                        "type": "array",
                        "items": {"type": "array"},
                    },
                },
            },
            "variants": {
                "anyOf": [
                    {"type": "array", "items": {}},
                    {"type": "null"},
                ],
            },
        },
    }
    cleaned = sanitize_json_schema(raw)
    assert cleaned["properties"]["tags"]["items"] == {"type": "string"}
    assert cleaned["properties"]["nested"]["properties"]["matrix"]["items"]["items"] == {"type": "string"}
    assert cleaned["properties"]["variants"]["anyOf"][0]["items"] == {"type": "string"}
    # Original dict is not mutated.
    assert "items" not in raw["properties"]["tags"]


def test_inference_gateway_streams_directly_via_adapter_stream_events(db, gateway_adapter):
    from app.adapters.llm import StreamEvent

    class _StreamingAdapter(ModelAdapter):
        name = "upstream-sse"
        provider = "agentmesh"
        model = "models/gemini-4-helium"

        def __init__(self):
            self.complete_called = False
            self.stream_calls: list[dict] = []

        async def complete(self, messages, tools=None, model=None):
            self.complete_called = True
            return Completion(content="should not be called")

        async def stream_events(self, messages, tools=None, model=None):
            self.stream_calls.append({"messages": messages, "tools": tools, "model": model})
            yield StreamEvent(content="Hello ", model="models/gemini-4-helium")
            yield StreamEvent(
                tool_call_deltas=[{
                    "index": 0,
                    "id": "call_1",
                    "type": "function",
                    "function": {"name": "current_time", "arguments": "{}"},
                }],
                finish_reason="tool_calls",
                model="models/gemini-4-helium",
            )
            yield StreamEvent(
                usage={"prompt_tokens": 12, "completion_tokens": 5},
                model="models/gemini-4-helium",
            )

    adapter = _StreamingAdapter()
    set_model_adapter(adapter)
    factory = sessionmaker(bind=db.bind, autoflush=False, expire_on_commit=False)
    app.dependency_overrides[get_db] = lambda: factory()
    try:
        with TestClient(app) as client:
            response = client.post(
                "/api/v1/inference/gateway/chat/completions",
                json={
                    "model": "default",
                    "messages": [{"role": "user", "content": "hi"}],
                    "tools": [{"type": "function", "function": {"name": "current_time", "parameters": {}}}],
                    "stream": True,
                },
                headers=USER_A,
            )
    finally:
        app.dependency_overrides.clear()
        set_model_adapter(gateway_adapter)
    assert response.status_code == 200, response.text
    assert adapter.complete_called is False
    assert len(adapter.stream_calls) == 1
    assert adapter.stream_calls[0]["tools"] is not None
    chunks = [
        json.loads(line[5:])
        for line in response.text.splitlines()
        if line.startswith("data: ") and line != "data: [DONE]"
    ]
    assert chunks[0]["choices"][0]["delta"] == {"role": "assistant", "content": "Hello "}
    assert chunks[1]["choices"][0]["finish_reason"] == "tool_calls"
    assert chunks[1]["choices"][0]["delta"]["tool_calls"][0]["function"]["name"] == "current_time"
    assert chunks[-1]["usage"] == {"prompt_tokens": 12, "completion_tokens": 5, "total_tokens": 17}
