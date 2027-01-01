"""Native structured-event adapter tests.

Proves the Antigravity SDK ``Step`` stream maps onto our durable run events,
using real SDK types and a fake ``Connection``->``Conversation`` so the
``receive_steps()`` plumbing is exercised end-to-end with no live model.
"""
from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
from typing import Any

import pytest
from google.antigravity import types
from google.antigravity.connections import connection as conn_mod
from google.antigravity.conversation.conversation import Conversation

from app.models import AgentRun
from app.services.antigravity_native import consume_native_steps
from app.services.run_events import list_run_events


def _run(db) -> AgentRun:
    run = AgentRun(
        id="run-native", workspace_id="ws-1", actor_id="user-1",
        status="running", provider="antigravity", model="test-model",
    )
    db.add(run)
    db.commit()
    return run


def _step(**kw: Any) -> types.Step:
    base: dict[str, Any] = {
        "type": types.StepType.TEXT_RESPONSE,
        "source": types.StepSource.MODEL,
        "target": types.StepTarget.USER,
        "status": types.StepStatus.DONE,
        "depth": 0,
        "trajectory_id": "traj-0",
    }
    base.update(kw)
    return types.Step(**base)


async def _gen(*steps: types.Step) -> AsyncIterator[types.Step]:
    for item in steps:
        yield item


def _events(db, run) -> list[tuple[str, dict]]:
    return [(row.type, row.payload) for row in list_run_events(db, run.id, limit=200)]


def _types(db, run) -> list[str]:
    return [t for t, _ in _events(db, run)]


class _FakeConnection(conn_mod.Connection):
    """Minimal Connection that replays a scripted Step list."""

    def __init__(self, steps: list[types.Step]):
        self._steps = steps
        self.sent: list[Any] = []

    @property
    def is_idle(self) -> bool:
        return True

    @property
    def conversation_id(self) -> str:
        return "fake-conv-" + "x" * 25

    @property
    def cumulative_usage(self) -> types.UsageMetadata:
        return types.UsageMetadata(
            prompt_token_count=5, candidates_token_count=3, total_token_count=8
        )

    async def send(self, prompt: Any, **kwargs: Any) -> None:
        self.sent.append(prompt)

    async def receive_steps(self) -> AsyncIterator[types.Step]:
        for step in self._steps:
            yield step

    async def send_trigger_notification(self, content: str) -> None:
        return None


def test_text_deltas_accumulate_and_thinking_is_not_leaked(db):
    run = _run(db)
    steps = _gen(
        _step(type=types.StepType.THINKING, thinking_delta="secret chain of thought"),
        _step(content_delta="Hello"),
        _step(content_delta=" world"),
        _step(type=types.StepType.FINISH, content="Hello world"),
    )
    content = asyncio.run(consume_native_steps(db, run, steps))
    assert content == "Hello world"
    emitted = _types(db, run)
    assert "assistant.thinking" in emitted
    assert "assistant.delta" in emitted
    for event_type, payload in _events(db, run):
        if event_type == "assistant.thinking":
            assert "secret chain of thought" not in str(payload)


def test_delta_batching_bounds_writes(db):
    run = _run(db)
    steps = _gen(*[_step(content_delta="x" * 30) for _ in range(6)])
    content = asyncio.run(consume_native_steps(db, run, steps))
    assert len(content) == 180
    deltas = [p["delta"] for t, p in _events(db, run) if t == "assistant.delta"]
    assert len(deltas) == 2
    assert "".join(deltas) == content


def test_non_user_text_does_not_stream(db):
    run = _run(db)
    steps = _gen(_step(content_delta="internal", target=types.StepTarget.ENVIRONMENT))
    content = asyncio.run(consume_native_steps(db, run, steps))
    assert content == ""
    assert "assistant.delta" not in _types(db, run)


def test_workflow_stages(db):
    run = _run(db)
    wp = types.WorkflowProgress(description="Build report", script_path="/tmp/w.py")
    steps = _gen(
        _step(type=types.StepType.TOOL_CALL, workflow_progress=wp, status=types.StepStatus.ACTIVE),
        _step(type=types.StepType.TOOL_CALL, workflow_progress=wp, status=types.StepStatus.DONE),
    )
    asyncio.run(consume_native_steps(db, run, steps))
    emitted = _types(db, run)
    assert "workflow.started" in emitted
    assert "workflow.finished" in emitted
    started = next(p for t, p in _events(db, run) if t == "workflow.started")
    assert started["name"] == "Build report"


def test_workflow_failure(db):
    run = _run(db)
    wp = types.WorkflowProgress(description="Do thing")
    steps = _gen(
        _step(type=types.StepType.TOOL_CALL, workflow_progress=wp, status=types.StepStatus.ERROR, error="boom"),
    )
    asyncio.run(consume_native_steps(db, run, steps))
    assert "workflow.started" in _types(db, run)
    assert "workflow.failed" in _types(db, run)


def test_subagent_activity(db):
    run = _run(db)
    steps = _gen(
        _step(depth=1, trajectory_id="sub-1", status=types.StepStatus.ACTIVE),
        _step(depth=1, trajectory_id="sub-1", status=types.StepStatus.DONE),
    )
    asyncio.run(consume_native_steps(db, run, steps))
    emitted = _types(db, run)
    assert "subagent.started" in emitted
    assert "subagent.finished" in emitted
    assert emitted.count("subagent.started") == 1


def test_subagent_failure(db):
    run = _run(db)
    steps = _gen(_step(depth=2, trajectory_id="sub-2", status=types.StepStatus.ERROR, error="nope"))
    asyncio.run(consume_native_steps(db, run, steps))
    assert "subagent.started" in _types(db, run)
    assert "subagent.failed" in _types(db, run)


def test_root_error_emits_step_failed(db):
    run = _run(db)
    steps = _gen(_step(status=types.StepStatus.ERROR, error="root failure"))
    asyncio.run(consume_native_steps(db, run, steps))
    failed = [p for t, p in _events(db, run) if t == "step.failed"]
    assert failed and failed[0]["error"] == "root failure"


def test_tool_call_steps_do_not_duplicate_tool_events(db):
    run = _run(db)
    steps = _gen(
        _step(type=types.StepType.TOOL_CALL, tool_calls=[types.ToolCall(name="some_tool", id="tc-1")]),
    )
    asyncio.run(consume_native_steps(db, run, steps))
    emitted = _types(db, run)
    assert "tool.started" not in emitted
    assert "tool.finished" not in emitted


def test_integration_via_conversation_receive_steps(db):
    """Real Conversation.receive_steps() (SDK code) feeding the adapter."""
    run = _run(db)
    scripted = [
        _step(type=types.StepType.THINKING, thinking_delta="hmm"),
        _step(content_delta="Hi"),
        _step(content_delta=" there"),
        _step(type=types.StepType.FINISH, content="Hi there"),
    ]
    conn = _FakeConnection(scripted)
    conv = Conversation(conn)

    async def drive() -> str:
        await conv.send("hello")
        return await consume_native_steps(db, run, conv.receive_steps())

    content = asyncio.run(drive())
    assert content == "Hi there"
    assert conn.sent == ["hello"]
    assert "assistant.delta" in _types(db, run)
    assert "assistant.thinking" in _types(db, run)


def test_repeated_root_errors_abort_retry_loop(db):
    run = _run(db)
    steps = _gen(
        *[_step(status=types.StepStatus.ERROR, error="temporary gateway error") for _ in range(16)]
    )
    with pytest.raises(RuntimeError, match="consecutive step errors"):
        asyncio.run(consume_native_steps(db, run, steps))
    assert len([t for t, _ in _events(db, run) if t == "step.failed"]) == 12