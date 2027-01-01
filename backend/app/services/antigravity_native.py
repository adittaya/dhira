"""Antigravity native structured-event adapter.

Converts the SDK's structured execution steps (``Conversation.receive_steps()``)
into DHIRA durable run events that drive the live conversation and
activity interface. This is the integration seam for Antigravity's native
lifecycle: model text, thinking activity, workflow stages, specialist (subagent)
trajectories and errors are mapped onto the existing run-event vocabulary.

Verified against ``google-antigravity`` 0.1.24. Design rules:

- Payloads are plain, sanitizer-safe dicts — never raw SDK/pydantic objects
  (the run-event sanitizer stringifies unknown objects and truncates to 500 chars).
- Thinking is surfaced as an activity *status* only; private reasoning text is
  never emitted to a client.
- Tool calls are persisted and emitted by the harness hooks
  (``pre_tool_call_decide`` / ``post_tool_call``); this adapter never duplicates them.
- Lifecycle events are committed so the SSE poller sees them promptly; text deltas
  are batched to bound write volume.
"""
from __future__ import annotations

import asyncio
import logging
from collections.abc import AsyncIterator
from typing import Any

from sqlalchemy.orm import Session

from ..models import AgentRun
from .request_budget import TpmError, parse_tpm_error
from .run_events import emit_committed_run_event, emit_run_event

log = logging.getLogger(__name__)

_FLUSH_CHARS = 80
_MAX_CONSECUTIVE_ERRORS = 12


class RateLimitStepError(RuntimeError):
    def __init__(self, message: str, tpm_error: TpmError):
        super().__init__(message)
        self.tpm_error = tpm_error


def _sdk_types() -> Any:
    from google.antigravity import types

    return types


def _redact_error(value: Any) -> str:
    from ..adapters.llm import _redact

    text = str(value or "")
    return _redact(text)[:500] if text else ""


def _workflow_name(progress: Any) -> str:
    for attr in ("description", "script_path", "script"):
        value = getattr(progress, attr, "") or ""
        if value:
            return str(value)[:200]
    return "workflow"


async def consume_native_steps(
    db: Session,
    run: AgentRun,
    steps: AsyncIterator[Any],
    *,
    flush_chars: int = _FLUSH_CHARS,
    abort_on_rate_limit: bool = False,
) -> str:
    """Consume Antigravity ``Step`` objects, emit run events, return assistant text.

    ``steps`` is an async iterator of ``google.antigravity.types.Step`` (normally
    ``conversation.receive_steps()``). The signature is SDK-agnostic at the type
    level so it is unit-testable with any object exposing the Step fields.
    """
    types = _sdk_types()
    content = ""
    pending = ""
    thinking_active = False
    workflow_name: str | None = None
    seen_subagents: set[str] = set()
    consecutive_errors = 0

    async for step in steps:
        # Cooperative yield so health checks and other requests are not starved
        # during bursts of synchronous event commits.
        await asyncio.sleep(0)
        status = getattr(step, "status", None)
        step_type = getattr(step, "type", None)
        source = getattr(step, "source", None)
        target = getattr(step, "target", None)
        depth = int(getattr(step, "depth", 0) or 0)
        is_error = status == types.StepStatus.ERROR
        is_done = status == types.StepStatus.DONE
        error_text = _redact_error(getattr(step, "error", ""))

        # 1) Model text deltas -> assistant.delta (batched).
        delta = getattr(step, "content_delta", "") or ""
        if (
            delta
            and source == types.StepSource.MODEL
            and target == types.StepTarget.USER
            and not is_error
        ):
            content += delta
            pending += delta
            if len(pending) >= flush_chars:
                emit_committed_run_event(db, run, "assistant.delta", delta=pending)
                pending = ""

        # 2) Thinking -> activity status only (never raw reasoning text).
        is_thinking = bool(getattr(step, "thinking_delta", "") or "") or step_type == types.StepType.THINKING
        if is_thinking and not thinking_active:
            thinking_active = True
            emit_committed_run_event(db, run, "assistant.thinking", status="thinking")
        elif not is_thinking:
            thinking_active = False

        # 3) Workflow stages.
        progress = getattr(step, "workflow_progress", None)
        if progress is not None:
            name = _workflow_name(progress)
            if workflow_name is None:
                workflow_name = name
                emit_committed_run_event(db, run, "workflow.started", name=name)
            if is_error:
                emit_committed_run_event(db, run, "workflow.failed", name=name, error=error_text)
                workflow_name = None
            elif is_done:
                emit_committed_run_event(db, run, "workflow.finished", name=name)
                workflow_name = None
            else:
                emit_run_event(db, run, "workflow.progress", name=name)
            continue

        # 4) Specialist (subagent) work surfaces as nested trajectories (depth > 0).
        if depth > 0:
            trajectory = str(getattr(step, "trajectory_id", "") or "") or f"depth-{depth}"
            label = f"specialist-{depth}"
            if trajectory not in seen_subagents:
                seen_subagents.add(trajectory)
                emit_committed_run_event(db, run, "subagent.started", name=label, depth=depth)
            if is_error:
                emit_committed_run_event(db, run, "subagent.failed", name=label, depth=depth, error=error_text)
            elif is_done:
                emit_committed_run_event(db, run, "subagent.finished", name=label, depth=depth)
            else:
                emit_run_event(db, run, "subagent.progress", name=label, depth=depth)
            continue

        # 5) Root-level errors (tool errors are emitted by the hooks, not here).
        if is_error and step_type != types.StepType.TOOL_CALL:
            if abort_on_rate_limit:
                tpm_error = parse_tpm_error(error_text, 0)
                if tpm_error is not None:
                    raise RateLimitStepError(error_text, tpm_error)
            consecutive_errors += 1
            emit_committed_run_event(db, run, "step.failed", error=error_text)
            if consecutive_errors >= _MAX_CONSECUTIVE_ERRORS:
                raise RuntimeError(
                    f"Antigravity stopped after {consecutive_errors} consecutive step errors: "
                    f"{error_text[:200]}"
                )
        else:
            consecutive_errors = 0

    if pending:
        emit_committed_run_event(db, run, "assistant.delta", delta=pending)
    db.commit()
    return content