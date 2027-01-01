"""Native cancellation: the in-process conversation registry + cancel detection."""
from __future__ import annotations

import asyncio

from app.services import active_runs
from app.services.harness import _is_cancelled


class _FakeConversation:
    def __init__(self, fail: bool = False):
        self.cancelled = False
        self._fail = fail

    async def cancel(self) -> None:
        if self._fail:
            raise RuntimeError("boom")
        self.cancelled = True


def _clear():
    active_runs._active.clear()


def test_register_is_active_cancel_unregister():
    _clear()
    conv = _FakeConversation()
    active_runs.register("run-1", conv)
    assert active_runs.is_active("run-1")
    assert asyncio.run(active_runs.cancel("run-1")) is True
    assert conv.cancelled
    active_runs.unregister("run-1")
    assert not active_runs.is_active("run-1")
    assert asyncio.run(active_runs.cancel("run-1")) is False


def test_cancel_missing_run_returns_false():
    _clear()
    assert asyncio.run(active_runs.cancel("nope")) is False


def test_cancel_failure_is_swallowed():
    _clear()
    active_runs.register("run-2", _FakeConversation(fail=True))
    assert asyncio.run(active_runs.cancel("run-2")) is False  # must not raise
    active_runs.unregister("run-2")


def test_register_ignores_none():
    _clear()
    active_runs.register("run-3", None)
    assert not active_runs.is_active("run-3")


def test_active_run_ids_lists_registered():
    _clear()
    active_runs.register("run-a", _FakeConversation())
    active_runs.register("run-b", _FakeConversation())
    assert set(active_runs.active_run_ids()) == {"run-a", "run-b"}
    _clear()


def test_is_cancelled_detects_sdk_cancel_error():
    class AntigravityCancelledError(Exception):
        pass

    assert _is_cancelled(AntigravityCancelledError("x")) is True


def test_is_cancelled_ignores_other_errors():
    assert _is_cancelled(ValueError("boom")) is False
    assert _is_cancelled(RuntimeError("x")) is False