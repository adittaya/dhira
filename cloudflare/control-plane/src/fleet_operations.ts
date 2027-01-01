import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { ControlPlaneEvent, FleetOperation } from "./types.ts";
import { nowIso } from "./types.ts";
import { sanitizeText, sanitizeValue } from "./util.ts";

function validOperationStatus(status: string): boolean {
  return [
    "requested", "accepted", "running", "retrying", "completed", "failed",
    "cancelled", "stopping", "stopped",
  ].includes(status);
}

function applyEvent(op: FleetOperation, event: ControlPlaneEvent): void {
  op.events_count = op.events.length;
  if (event.stage) op.current_stage = event.stage;
  if (event.action) op.current_action = event.action;
  if (event.retry_attempt != null) op.retry_count = Math.max(op.retry_count, event.retry_attempt);

  if (event.status === "failed" || event.event_type.endsWith(".failed")) {
    // Preserve the first/original failure across subsequent retries.
    if (!op.error) op.error = event.message || event.action || "Operation failed";
    if (!op.error_stage) op.error_stage = event.stage || "unknown";
    if (event.exit_code != null && op.exit_code == null) op.exit_code = event.exit_code;
    op.metadata = {
      ...(op.metadata ?? {}),
      last_failure: {
        stage: event.stage,
        action: event.action,
        message: event.message,
        timestamp: event.timestamp,
        exit_code: event.exit_code ?? null,
        retry_attempt: event.retry_attempt ?? null,
      },
    };
  }
  if (event.event_type === "operation.requested" && ["requested", "accepted"].includes(op.status)) {
    op.status = "requested";
  } else if (event.event_type === "operation.accepted" && ["requested", "accepted"].includes(op.status)) {
    op.status = "accepted";
  } else if (event.event_type === "operation.completed" || event.event_type === "infrastructure.ready") {
    if (op.status !== "cancelled") op.status = "completed";
    op.finished_at = op.finished_at ?? event.timestamp;
    if (op.duration_ms == null) {
      op.duration_ms = Math.max(0, Date.parse(event.timestamp) - Date.parse(op.started_at));
    }
  } else if (event.event_type === "operation.failed") {
    op.status = "failed";
    op.finished_at = op.finished_at ?? event.timestamp;
    if (op.duration_ms == null) {
      op.duration_ms = Math.max(0, Date.parse(event.timestamp) - Date.parse(op.started_at));
    }
  } else if (event.event_type === "operation.cancelled") {
    op.status = "cancelled";
    op.finished_at = op.finished_at ?? event.timestamp;
  } else if (["requested", "accepted"].includes(op.status) && ["running", "retrying", "success"].includes(event.status)) {
    op.status = "running";
  }
  if (event.status === "retrying" && !["completed", "failed", "cancelled"].includes(op.status)) {
    op.status = "retrying";
  }

  if (event.event_type === "recovery.completed" || event.event_type.endsWith(".recovered") || (event.stage === "recovery" && event.status === "success")) {
    op.recovery_action = op.recovery_action || event.message || event.action;
    op.recovery_succeeded = true;
  } else if (event.event_type === "recovery.failed") {
    op.recovery_action = op.recovery_action || event.message || event.action;
    op.recovery_succeeded = false;
  }

  const synced = Math.min(op.synced_event_count, op.events_count);
  op.synced_to_backend = synced >= op.events_count && (!["completed", "failed", "cancelled"].includes(op.status) || op.completion_synced);
  op.pending_batches = op.events.length > synced ? Math.ceil((op.events.length - synced) / 100) : (op.completion_synced ? 0 : 1);
  op.updated_at = event.timestamp;
}

export async function handleFleetOperationRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
  url: URL,
): Promise<Response | null> {
  if (pathname === "/_do/op/create" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      operation_id?: string;
      runner_id?: string;
      workspace_id?: string | null;
      actor_id?: string | null;
      operation_type?: string;
      trigger?: string;
      status?: string;
      started_at?: string;
      metadata?: Record<string, unknown>;
    };
    if (!body.operation_id || !body.runner_id) {
      return json({ ok: false, error: { code: "invalid_request", message: "operation_id and runner_id required" } }, 400);
    }
    const existing = ctx.operations[body.operation_id];
    if (existing) return json({ ok: true, operation: existing, created: false });
    const startedAt = body.started_at ?? nowIso();
    const status = validOperationStatus(String(body.status ?? "requested")) ? String(body.status ?? "requested") : "requested";
    const op: FleetOperation = {
      operation_id: body.operation_id,
      runner_id: body.runner_id,
      workspace_id: body.workspace_id ?? null,
      actor_id: body.actor_id ?? null,
      operation_type: body.operation_type ?? "provision",
      trigger: body.trigger ?? "api",
      status,
      current_stage: "request",
      current_action: "operation requested",
      started_at: startedAt,
      updated_at: startedAt,
      finished_at: null,
      duration_ms: null,
      exit_code: null,
      error: null,
      error_stage: null,
      retry_count: 0,
      recovery_action: null,
      recovery_succeeded: null,
      events_count: 0,
      metadata: sanitizeValue(body.metadata ?? {}) as Record<string, unknown>,
      outbox_batch: 0,
      pending_batches: 1,
      synced_to_backend: false,
      events: [],
      synced_event_count: 0,
      completion_synced: false,
      backend_url: null,
    };
    ctx.operations[op.operation_id] = op;
    await ctx.persistOperations();
    return json({ ok: true, operation: op, created: true });
  }

  if (pathname === "/_do/op/update" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      operation_id?: string;
      patch?: Record<string, unknown>;
    };
    const op = body.operation_id ? ctx.operations[body.operation_id] : null;
    if (!op) return json({ ok: false, error: { code: "not_found", message: "Operation not found" } }, 404);
    const patch = body.patch ?? {};
    for (const key of [
      "status", "current_stage", "current_action", "finished_at", "duration_ms",
      "exit_code", "error", "error_stage", "retry_count", "recovery_action",
      "recovery_succeeded", "backend_url", "metadata", "workspace_id", "actor_id",
    ] as const) {
      if (patch[key] !== undefined) {
        if (key === "status") {
          const status = String(patch.status);
          if (validOperationStatus(status)) op.status = status;
        } else if (key === "metadata" && patch.metadata && typeof patch.metadata === "object") {
          op.metadata = { ...(op.metadata ?? {}), ...(sanitizeValue(patch.metadata) as Record<string, unknown>) };
        } else {
          (op as unknown as Record<string, unknown>)[key] = sanitizeValue(patch[key]);
        }
      }
    }
    if (["completed", "failed", "cancelled"].includes(op.status)) {
      op.finished_at = op.finished_at ?? nowIso();
      if (op.duration_ms == null) {
        op.duration_ms = Math.max(0, Date.parse(op.finished_at) - Date.parse(op.started_at));
      }
    }
    op.updated_at = nowIso();
    await ctx.persistOperations();
    return json({ ok: true, operation: op });
  }

  if (pathname === "/_do/op/event" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      operation_id?: string;
      event?: Record<string, unknown>;
    } & Record<string, unknown>;
    const operationId = body.operation_id ?? String((body.event as Record<string, unknown> | undefined)?.operation_id ?? "");
    const op = operationId ? ctx.operations[operationId] : null;
    if (!op) return json({ ok: false, error: { code: "not_found", message: "Operation not found" } }, 404);
    const raw = (body.event ?? body) as Record<string, unknown>;
    const sequence = op.events.length + 1;
    const event: ControlPlaneEvent = {
      event_id: String(raw.event_id ?? `evt-${crypto.randomUUID()}`).slice(0, 64),
      runner_id: op.runner_id,
      operation_id: op.operation_id,
      sequence_number: sequence,
      event_type: sanitizeText(raw.event_type ?? "operation.event", 64) || "operation.event",
      stage: sanitizeText(raw.stage ?? "", 80),
      action: sanitizeText(raw.action ?? "", 200),
      status: sanitizeText(raw.status ?? "info", 24) || "info",
      message: sanitizeText(raw.message ?? "", 6000),
      timestamp: typeof raw.timestamp === "string" && raw.timestamp ? raw.timestamp : nowIso(),
      duration_ms: typeof raw.duration_ms === "number" ? raw.duration_ms : null,
      exit_code: typeof raw.exit_code === "number" ? raw.exit_code : null,
      retry_attempt: typeof raw.retry_attempt === "number" ? raw.retry_attempt : null,
      details: sanitizeValue(raw.details ?? {}) as Record<string, unknown>,
    };
    if (op.events.some((existing) => existing.event_id === event.event_id)) {
      const duplicate = op.events.find((existing) => existing.event_id === event.event_id);
      return json({ ok: true, event: duplicate, duplicate: true, operation: op });
    }
    op.events.push(event);
    // Bound per-operation in-memory event history; durable backend remains complete.
    if (op.events.length > 5000) op.events = op.events.slice(-5000);
    applyEvent(op, event);
    await ctx.persistOperations();
    return json({ ok: true, event, operation: op });
  }

  if (pathname === "/_do/op/sync-ack" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      operation_id?: string;
      synced_event_count?: number;
      completion_synced?: boolean;
    };
    const op = body.operation_id ? ctx.operations[body.operation_id] : null;
    if (!op) return json({ ok: false, error: { code: "not_found", message: "Operation not found" } }, 404);
    if (typeof body.synced_event_count === "number") {
      op.synced_event_count = Math.min(op.events_count, Math.max(op.synced_event_count, Math.floor(body.synced_event_count)));
    }
    if (typeof body.completion_synced === "boolean") op.completion_synced = body.completion_synced;
    op.synced_to_backend = op.synced_event_count >= op.events_count && (!["completed", "failed", "cancelled"].includes(op.status) || op.completion_synced);
    op.pending_batches = op.events.length > op.synced_event_count ? Math.ceil((op.events.length - op.synced_event_count) / 100) : (op.completion_synced ? 0 : 1);
    op.updated_at = nowIso();
    await ctx.persistOperations();
    return json({ ok: true, operation: op });
  }

  if (pathname === "/_do/op/get" && request.method === "GET") {
    const id = url.searchParams.get("id") ?? "";
    const op = ctx.operations[id];
    if (!op) return json({ ok: false, error: { code: "not_found", message: "Operation not found" } }, 404);
    const includeEvents = url.searchParams.get("include_events") === "1";
    const after = Number.parseInt(url.searchParams.get("after") ?? "0", 10) || 0;
    return json({
      ok: true,
      operation: op,
      events: includeEvents ? op.events.filter((event) => (event.sequence_number ?? 0) > after) : undefined,
    });
  }

  if ((pathname === "/_do/ops" || pathname === "/_do/operations") && request.method === "GET") {
    const limit = Math.min(200, Math.max(1, Number.parseInt(url.searchParams.get("limit") ?? "100", 10) || 100));
    const ops = Object.values(ctx.operations)
      .sort((a, b) => String(b.started_at).localeCompare(String(a.started_at)))
      .slice(0, limit);
    return json({ ok: true, operations: ops });
  }

  if (pathname === "/_do/ops/pending" && request.method === "GET") {
    const pending = Object.values(ctx.operations).filter((op) =>
      op.events.length > op.synced_event_count
      || (["completed", "failed", "cancelled"].includes(op.status) && !op.completion_synced)
      || (op.status === "completed" && op.synced_event_count < op.events_count)
    );
    return json({ ok: true, operations: pending });
  }

  if (pathname === "/_do/op/outbox-prune" && request.method === "POST") {
    // Trim already-synced events for old terminal operations past retention.
    const body = (await request.json().catch(() => ({}))) as { keep_days?: number };
    const keepDays = Math.max(1, body.keep_days ?? 7);
    const cutoff = Date.now() - keepDays * 24 * 60 * 60 * 1000;
    let pruned = 0;
    for (const [id, op] of Object.entries(ctx.operations)) {
      const updated = Date.parse(op.updated_at || op.started_at);
      if (
        ["completed", "failed", "cancelled"].includes(op.status)
        && op.completion_synced
        && Number.isFinite(updated)
        && updated < cutoff
      ) {
        delete ctx.operations[id];
        pruned += 1;
      }
    }
    if (pruned > 0) await ctx.persistOperations();
    return json({ ok: true, pruned });
  }

  return null;
}
