import type { Env, FleetOperation, RunnerState } from "./types.ts";
import { controlHeaders, CONTROL_ACTS } from "./control_assert.ts";
import { sanitizeText, timedFetch, errorMessage } from "./util.ts";

export function fleetStub(env: Env): DurableObjectStub {
  return env.FLEET_DO.get(env.FLEET_DO.idFromName("global"));
}

export async function doJson<T = Record<string, unknown>>(
  stub: DurableObjectStub,
  path: string,
  method = "GET",
  body?: unknown,
): Promise<{ status: number; data: T }> {
  const init: RequestInit = { method };
  if (body !== undefined) {
    init.headers = { "Content-Type": "application/json" };
    init.body = JSON.stringify(body);
  }
  const response = await stub.fetch(`http://do${path}`, init);
  let data: T;
  try {
    data = (await response.json()) as T;
  } catch {
    data = {} as T;
  }
  return { status: response.status, data };
}

export interface CreateOperationInput {
  operation_id: string;
  runner_id: string;
  workspace_id?: string | null;
  actor_id?: string | null;
  operation_type: string;
  trigger: string;
  status?: string;
  metadata?: Record<string, unknown>;
}

export async function createOperation(env: Env, input: CreateOperationInput): Promise<FleetOperation> {
  const result = await doJson<{ ok: boolean; operation: FleetOperation }>(
    fleetStub(env),
    "/_do/op/create",
    "POST",
    {
      ...input,
      started_at: new Date().toISOString(),
      metadata: input.metadata ?? {},
    },
  );
  if (!result.data.operation) throw new Error("Failed to create control-plane operation record");
  return result.data.operation;
}

export interface EmitEventInput {
  event_id?: string;
  event_type: string;
  stage: string;
  action: string;
  status: string;
  message: string;
  timestamp?: string;
  duration_ms?: number | null;
  exit_code?: number | null;
  retry_attempt?: number | null;
  details?: Record<string, unknown>;
}

export async function emitEvent(
  env: Env,
  operationId: string,
  event: EmitEventInput,
  options: { syncBackendUrl?: string | null; sync?: boolean } = {},
): Promise<Record<string, unknown> | null> {
  try {
    const result = await doJson<{ ok: boolean; event?: Record<string, unknown> }>(
      fleetStub(env),
      "/_do/op/event",
      "POST",
      { operation_id: operationId, event },
    );
    if (!result.data.ok) return null;
    if (options.sync !== false) {
      await syncOperation(env, operationId, options.syncBackendUrl ?? undefined).catch(() => undefined);
    }
    return result.data.event ?? null;
  } catch {
    return null;
  }
}

export async function updateOperation(
  env: Env,
  operationId: string,
  patch: Record<string, unknown>,
): Promise<FleetOperation | null> {
  try {
    const result = await doJson<{ ok: boolean; operation: FleetOperation }>(
      fleetStub(env),
      "/_do/op/update",
      "POST",
      { operation_id: operationId, patch },
    );
    return result.data.ok ? result.data.operation : null;
  } catch {
    return null;
  }
}

export async function getOperation(env: Env, operationId: string, includeEvents = true): Promise<{
  operation: FleetOperation;
  events?: Record<string, unknown>[];
} | null> {
  try {
    const result = await doJson<{ ok: boolean; operation: FleetOperation; events?: Record<string, unknown>[] }>(
      fleetStub(env),
      `/_do/op/get?id=${encodeURIComponent(operationId)}&include_events=${includeEvents ? "1" : "0"}`,
    );
    return result.data.ok && result.data.operation
      ? { operation: result.data.operation, events: result.data.events }
      : null;
  } catch {
    return null;
  }
}

export async function listOperations(env: Env, limit = 100): Promise<FleetOperation[]> {
  try {
    const result = await doJson<{ ok: boolean; operations?: FleetOperation[] }>(
      fleetStub(env),
      `/_do/ops?limit=${limit}`,
    );
    return result.data.operations ?? [];
  } catch {
    return [];
  }
}

export async function listRunnersFromDO(env: Env): Promise<RunnerState[]> {
  try {
    const result = await doJson<{ ok: boolean; runners?: RunnerState[] }>(fleetStub(env), "/_do/runners");
    return result.data.runners ?? [];
  } catch {
    return [];
  }
}

async function findFallbackBackend(env: Env, preferred?: string): Promise<string | null> {
  if (preferred) return preferred.replace(/\/$/, "");
  const runners = await listRunnersFromDO(env);
  const ready = runners.find(
    (runner) => runner.backend_url && ["READY", "BUSY", "IDLE"].includes(runner.status),
  );
  if (ready?.backend_url) return ready.backend_url.replace(/\/$/, "");
  const anyBackend = runners.find((runner) => Boolean(runner.backend_url));
  return anyBackend?.backend_url ? anyBackend.backend_url.replace(/\/$/, "") : null;
}

export interface SyncResult {
  synced: boolean;
  backend_url?: string | null;
  events_synced?: number;
  completed?: boolean;
  reason?: string;
  error?: string;
}

/**
 * Push durable DO operation metadata/events to the persistent backend DB.
 * Idempotent: backend de-duplicates by event_id and sequence_number.
 */
export async function syncOperation(
  env: Env,
  operationId: string,
  preferredBackendUrl?: string,
): Promise<SyncResult> {
  const snapshot = await getOperation(env, operationId, true);
  if (!snapshot) return { synced: false, reason: "operation_not_found" };
  const op = snapshot.operation;
  const events = snapshot.events ?? op.events ?? [];
  const terminal = ["completed", "failed", "cancelled"].includes(op.status);
  const hasPendingEvents = events.length > op.synced_event_count;
  const needsCompletion = terminal && !op.completion_synced;
  if (!hasPendingEvents && !needsCompletion) {
    return { synced: true, events_synced: 0, completed: op.completion_synced };
  }
  const backendUrl = await findFallbackBackend(env, preferredBackendUrl ?? op.backend_url ?? undefined);
  if (!backendUrl) return { synced: false, reason: "no_backend_available" };

  try {
    const controlAuth = async (path: string, body: unknown) => {
      try {
        return await controlHeaders(env, {
          act: CONTROL_ACTS.operationsSync,
          runnerId: op.runner_id,
          method: "POST",
          path,
          body,
        });
      } catch {
        return null;
      }
    };

    const registerPath = "/api/v1/infra/operations";
    const registerBody = {
      operation_id: op.operation_id,
      runner_id: op.runner_id,
      workspace_id: op.workspace_id,
      actor_id: op.actor_id,
      operation_type: op.operation_type,
      trigger: op.trigger,
      status: ["requested", "accepted", "running", "retrying", "completed", "failed", "cancelled", "stopping", "stopped"].includes(op.status) ? op.status : "running",
      started_at: op.started_at,
      metadata: op.metadata ?? {},
    };
    const registerHeaders = await controlAuth(registerPath, registerBody);
    if (!registerHeaders) return { synced: false, reason: "control_auth_unavailable" };
    const registerResp = await timedFetch(`${backendUrl}${registerPath}`, {
      method: "POST",
      headers: registerHeaders,
      body: JSON.stringify(registerBody),
    }, 15000);
    if (!registerResp.ok) {
      const detail = sanitizeText(await registerResp.text().catch(() => ""), 500);
      return { synced: false, backend_url: backendUrl, error: `register failed ${registerResp.status}: ${detail}` };
    }

    let syncedCount = op.synced_event_count;
    for (let start = op.synced_event_count; start < events.length; start += 100) {
      const batch = events.slice(start, start + 100);
      const eventsPath = "/api/v1/infra/events";
      const eventsBody = {
        operation_id: op.operation_id,
        runner_id: op.runner_id,
        workspace_id: op.workspace_id,
        operation_type: op.operation_type,
        trigger: op.trigger,
        metadata: op.metadata ?? {},
        events: batch,
      };
      const eventsHeaders = await controlAuth(eventsPath, eventsBody);
      if (!eventsHeaders) {
        await doJson(fleetStub(env), "/_do/op/sync-ack", "POST", {
          operation_id: operationId,
          synced_event_count: syncedCount,
        });
        return { synced: false, backend_url: backendUrl, events_synced: syncedCount, error: "control_auth_unavailable" };
      }
      const eventsResp = await timedFetch(`${backendUrl}${eventsPath}`, {
        method: "POST",
        headers: eventsHeaders,
        body: JSON.stringify(eventsBody),
      }, 20000);
      if (!eventsResp.ok) {
        const detail = sanitizeText(await eventsResp.text().catch(() => ""), 500);
        await doJson(fleetStub(env), "/_do/op/sync-ack", "POST", {
          operation_id: operationId,
          synced_event_count: syncedCount,
        });
        return { synced: false, backend_url: backendUrl, events_synced: syncedCount, error: `events failed ${eventsResp.status}: ${detail}` };
      }
      syncedCount = Math.min(events.length, start + batch.length);
      await doJson(fleetStub(env), "/_do/op/sync-ack", "POST", {
        operation_id: operationId,
        synced_event_count: syncedCount,
      });
    }

    let completed = op.completion_synced;
    if (terminal && !op.completion_synced) {
      const completePath = `/api/v1/infra/operations/${encodeURIComponent(operationId)}/complete`;
      const completeBody = {
        status: op.status,
        error: op.error,
        error_stage: op.error_stage,
        exit_code: op.exit_code,
        duration_ms: op.duration_ms,
        recovery_action: op.recovery_action,
        recovery_succeeded: op.recovery_succeeded,
        metadata: {
          ...(op.metadata ?? {}),
          control_plane_backend_url: backendUrl,
        },
      };
      const completeHeaders = await controlAuth(completePath, completeBody);
      if (!completeHeaders) {
        return { synced: false, backend_url: backendUrl, events_synced: syncedCount, error: "control_auth_unavailable" };
      }
      const completeResp = await timedFetch(
        `${backendUrl}${completePath}`,
        {
          method: "POST",
          headers: completeHeaders,
          body: JSON.stringify(completeBody),
        },
        20000,
      );
      if (!completeResp.ok) {
        return { synced: false, backend_url: backendUrl, events_synced: syncedCount, error: `complete failed ${completeResp.status}` };
      }
      completed = true;
      await doJson(fleetStub(env), "/_do/op/sync-ack", "POST", {
        operation_id: operationId,
        synced_event_count: syncedCount,
        completion_synced: true,
      });
    }

    return { synced: true, backend_url: backendUrl, events_synced: syncedCount, completed };
  } catch (err) {
    return { synced: false, backend_url: backendUrl, error: errorMessage(err) };
  }
}

export async function syncPendingOperations(env: Env): Promise<{ checked: number; synced: number }> {
  const result = await doJson<{ ok: boolean; operations?: FleetOperation[] }>(
    fleetStub(env),
    "/_do/ops/pending",
  );
  const pending = result.data.operations ?? [];
  let synced = 0;
  for (const op of pending.slice(0, 25)) {
    const outcome = await syncOperation(env, op.operation_id);
    if (outcome.synced) synced += 1;
  }
  return { checked: pending.length, synced };
}

export async function importSetupScriptEvents(
  env: Env,
  backendUrl: string,
  runnerId: string,
  operationId: string,
  options: { workspace_id?: string | null; operation_type?: string; clear_file?: boolean } = {},
): Promise<{ ok: boolean; accepted: number; error?: string }> {
  try {
    const path = "/api/v1/infra/events/import";
    const body = {
      runner_id: runnerId,
      operation_id: operationId,
      workspace_id: options.workspace_id ?? null,
      operation_type: options.operation_type ?? "deploy",
      clear_file: options.clear_file ?? true,
    };
    const headers = await controlHeaders(env, {
      act: CONTROL_ACTS.operationsSync,
      runnerId,
      method: "POST",
      path,
      body,
    });
    const response = await timedFetch(`${backendUrl}${path}`, {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    }, 20000);
    if (!response.ok) {
      return { ok: false, accepted: 0, error: `import failed ${response.status}: ${sanitizeText(await response.text().catch(() => ""), 300)}` };
    }
    const data = (await response.json().catch(() => ({}))) as { accepted?: number };
    return { ok: true, accepted: data.accepted ?? 0 };
  } catch (err) {
    return { ok: false, accepted: 0, error: errorMessage(err) };
  }
}

export async function flushOperationLog(
  env: Env,
  backendUrl: string,
  operationId: string,
): Promise<{ ok: boolean; error?: string }> {
  try {
    const path = `/api/v1/infra/operations/${encodeURIComponent(operationId)}/flush`;
    const headers = await controlHeaders(env, {
      act: CONTROL_ACTS.logsFlush,
      method: "POST",
      path,
      body: {},
    });
    const response = await timedFetch(
      `${backendUrl}${path}`,
      {
        method: "POST",
        headers,
        body: JSON.stringify({}),
      },
      20000,
    );
    return response.ok ? { ok: true } : { ok: false, error: `flush failed ${response.status}` };
  } catch (err) {
    return { ok: false, error: errorMessage(err) };
  }
}
