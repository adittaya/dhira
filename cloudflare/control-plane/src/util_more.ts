import type { RunnerState } from "./types.ts";
import { envInt } from "./util.ts";
import type { Env } from "./types.ts";

export function runnerHasActivity(runner: RunnerState): boolean {
  return [
    runner.active_task_count,
    runner.active_stream_count,
    runner.active_lease_count,
    runner.background_operation_count,
    runner.pending_operation_count,
    runner.running_execution_count,
    runner.active_http_request_count,
  ].some((value) => Number(value) > 0);
}

export function isGenuinelyIdleRunner(
  runner: RunnerState,
  idleGraceMinutes = 15,
  nowMs = Date.now(),
): boolean {
  if (runnerHasActivity(runner)) return false;
  if (!runner.idle_since) return false;
  const since = new Date(runner.idle_since).getTime();
  if (!Number.isFinite(since)) return false;
  return nowMs - since >= idleGraceMinutes * 60 * 1000;
}

export function idleGraceMinutesFor(env: Env): number {
  return Math.max(0, envInt(env, "IDLE_GRACE_MINUTES", 15));
}
