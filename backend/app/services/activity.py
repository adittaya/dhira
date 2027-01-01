"""Thread-safe activity tracker for idle shutdown decisions.

Tracks in-process backend activity (HTTP requests, agent tasks, background
operations, executions, task leases, streams, pending operations) and
exposes ``is_genuinely_idle()`` used by the control-plane idle shutdown
policy (15-minute grace period by default).

A backend is considered genuinely idle only when:

* every activity counter is zero,
* no task leases are outstanding,
* ``idle_since`` is set, and
* the idle grace period has elapsed.

Any active task, stream, lease, background operation or pending operation
prevents idle shutdown regardless of how long the process has been quiet.
"""

from __future__ import annotations

import threading
from contextlib import contextmanager
from datetime import UTC, datetime
from typing import Any, Iterator


class ActivityState:
    """In-memory, thread-safe activity state for a single backend process.

    State is reset on every backend restart (temporary, in-process only).
    """

    # Counters that must all be zero for the backend to be considered idle.
    _COUNTER_KEYS = (
        "active_http_requests",
        "active_agent_tasks",
        "background_operations",
        "running_executions",
        "pending_operations",
        "active_streams",
    )

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.active_http_requests = 0
        self.active_agent_tasks = 0
        self.background_operations = 0
        self.running_executions = 0
        self.pending_operations = 0
        self.active_streams = 0
        self.task_leases: list[str] = []
        self.heartbeats: list[str] = []
        self.last_meaningful_activity: str | None = None
        self.recent_execution_status: str | None = None
        self.idle_since: str | None = None
        self.started_at = datetime.now(UTC).isoformat()
        self.registered_backend_url: str | None = None
        self.registered_at: str | None = None
        self.shutdown_requested = False
        self.shutdown_requested_at: str | None = None

    # ------------------------------------------------------------------ #
    # Idle detection
    # ------------------------------------------------------------------ #
    def _all_counters_zero_locked(self) -> bool:
        return all(getattr(self, key) == 0 for key in self._COUNTER_KEYS)

    def _idle_preconditions_met_locked(self) -> bool:
        return self._all_counters_zero_locked() and not self.task_leases

    def _maybe_start_idle_locked(self) -> None:
        if self._idle_preconditions_met_locked():
            if not self.idle_since:
                self.idle_since = datetime.now(UTC).isoformat()
        else:
            self.idle_since = None

    def is_genuinely_idle(self, idle_grace_minutes: int = 15) -> tuple[bool, float | None]:
        """Return ``(is_idle, idle_minutes_or_none)``.

        Never idle while agent tasks, streams, leases, background
        operations or pending operations are active. Idle additionally
        requires ``idle_since`` to be set and the grace period to have
        elapsed.
        """
        now = datetime.now(UTC)
        with self._lock:
            idle_minutes: float | None = None
            if self.idle_since:
                try:
                    idle_dt = datetime.fromisoformat(self.idle_since)
                    idle_minutes = round(
                        (now - idle_dt).total_seconds() / 60, 1
                    )
                except ValueError:
                    idle_minutes = None

            grace_met = idle_minutes is not None and idle_minutes >= idle_grace_minutes
            is_idle = self._idle_preconditions_met_locked() and grace_met
            return is_idle, idle_minutes

    # ------------------------------------------------------------------ #
    # Activity recording
    # ------------------------------------------------------------------ #
    def record_activity(self, activity_dict: dict[str, Any]) -> None:
        """Update counters from a dict and (re)start the idle timer when quiet.

        Heartbeats and metadata updates alone do not count as activity;
        only non-zero counters or outstanding leases prevent idle shutdown.
        """
        now = datetime.now(UTC).isoformat()
        with self._lock:
            has_activity = False
            for key in self._COUNTER_KEYS:
                if key in activity_dict:
                    value = int(activity_dict.get(key) or 0)
                    setattr(self, key, value)
                    if value > 0:
                        has_activity = True

            leases = activity_dict.get("task_leases")
            if leases is not None:
                self.task_leases = [str(lease) for lease in leases]
                if self.task_leases:
                    has_activity = True

            beats = activity_dict.get("heartbeats")
            if beats is not None:
                self.heartbeats.extend(str(beat) for beat in beats)
                if len(self.heartbeats) > 50:
                    self.heartbeats = self.heartbeats[-50:]

            if "last_meaningful_activity" in activity_dict:
                self.last_meaningful_activity = activity_dict.get("last_meaningful_activity")

            if "recent_execution_status" in activity_dict:
                self.recent_execution_status = activity_dict.get("recent_execution_status")

            if has_activity:
                self.idle_since = None
            else:
                self._maybe_start_idle_locked()

    # ------------------------------------------------------------------ #
    # Counter / lease helpers
    # ------------------------------------------------------------------ #
    def increment(self, key: str) -> int:
        """Increment a counter by 1 and return the new value."""
        with self._lock:
            if key not in self._COUNTER_KEYS:
                raise KeyError(f"Unknown activity counter: {key}")
            new_value = int(getattr(self, key)) + 1
            setattr(self, key, new_value)
            self.idle_since = None
            return new_value

    def decrement(self, key: str) -> int:
        """Decrement a counter by 1 (floored at 0) and return the new value."""
        with self._lock:
            if key not in self._COUNTER_KEYS:
                raise KeyError(f"Unknown activity counter: {key}")
            new_value = max(0, int(getattr(self, key)) - 1)
            setattr(self, key, new_value)
            self._maybe_start_idle_locked()
            return new_value

    def add_lease(self, lease_id: str) -> None:
        """Register an outstanding task lease (prevents idle shutdown)."""
        with self._lock:
            if lease_id not in self.task_leases:
                self.task_leases.append(lease_id)
            self.idle_since = None

    def remove_lease(self, lease_id: str) -> None:
        """Release a task lease; may start the idle timer if fully quiet."""
        with self._lock:
            self.task_leases = [lease for lease in self.task_leases if lease != lease_id]
            self._maybe_start_idle_locked()

    def mark_meaningful(self, detail: str | None = None) -> None:
        """Mark meaningful user/agent work without changing counters."""
        with self._lock:
            self.last_meaningful_activity = detail or datetime.now(UTC).isoformat()
            self.idle_since = None

    def set_recent_status(self, status: str | None) -> None:
        with self._lock:
            self.recent_execution_status = status

    def request_shutdown(self) -> None:
        """Record that a graceful shutdown has been requested."""
        with self._lock:
            self.shutdown_requested = True
            self.shutdown_requested_at = datetime.now(UTC).isoformat()

    # ------------------------------------------------------------------ #
    # Serialization
    # ------------------------------------------------------------------ #
    def to_dict(self) -> dict[str, Any]:
        with self._lock:
            return {
                "active_http_requests": self.active_http_requests,
                "active_agent_tasks": self.active_agent_tasks,
                "background_operations": self.background_operations,
                "running_executions": self.running_executions,
                "task_leases": list(self.task_leases),
                "heartbeats": list(self.heartbeats),
                "last_meaningful_activity": self.last_meaningful_activity,
                "pending_operations": self.pending_operations,
                "active_streams": self.active_streams,
                "recent_execution_status": self.recent_execution_status,
                "idle_since": self.idle_since,
                "started_at": self.started_at,
                "registered_backend_url": self.registered_backend_url,
                "registered_at": self.registered_at,
                "shutdown_requested": self.shutdown_requested,
                "shutdown_requested_at": self.shutdown_requested_at,
            }


# Singleton instance used by the infra router and middleware.
activity_state = ActivityState()


@contextmanager
def track_counter(key: str) -> Iterator[None]:
    """Increment a counter for the duration of the block, always decrementing."""
    activity_state.increment(key)
    try:
        yield
    finally:
        activity_state.decrement(key)


@contextmanager
def track_lease(lease_id: str) -> Iterator[None]:
    """Hold an outstanding task lease until the block exits."""
    activity_state.add_lease(lease_id)
    try:
        yield
    finally:
        activity_state.remove_lease(lease_id)


@contextmanager
def track_execution(lease_id: str, *, agent_task: bool = False) -> Iterator[None]:
    """Track a running agent execution plus its lease."""
    if agent_task:
        activity_state.increment("active_agent_tasks")
    activity_state.increment("running_executions")
    activity_state.add_lease(lease_id)
    activity_state.set_recent_status("running")
    try:
        yield
    finally:
        activity_state.remove_lease(lease_id)
        activity_state.decrement("running_executions")
        if agent_task:
            activity_state.decrement("active_agent_tasks")
