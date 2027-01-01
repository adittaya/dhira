import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { LeaseRecord, RunnerState, RunnerStatus } from "./types.ts";
import { isValidTransition, newRunner, nowIso } from "./types.ts";
import { isGenuinelyIdleRunner } from "./util_more.ts";
import { envInt } from "./util.ts";

function pruneLeases(ctx: FleetContext): boolean {
  const now = Date.now();
  let changed = false;
  for (const [key, lease] of Object.entries(ctx.leases)) {
    if (lease.expires_at <= now) {
      delete ctx.leases[key];
      changed = true;
    }
  }
  return changed;
}

function activeLease(ctx: FleetContext, key: string): LeaseRecord | null {
  const lease = ctx.leases[key];
  if (lease && lease.expires_at > Date.now()) return lease;
  return null;
}

async function acquireLease(
  ctx: FleetContext,
  key: string,
  holder: string,
  ttlSeconds: number,
  operationId: string | null,
): Promise<LeaseRecord | Response> {
  const existing = activeLease(ctx, key);
  if (existing && existing.holder !== holder) {
    return json({ ok: false, error: { code: "lease_held", message: "Lease already held" } }, 409);
  }
  const now = Date.now();
  const lease: LeaseRecord = {
    key,
    holder,
    operation_id: operationId,
    acquired_at: existing?.acquired_at ?? now,
    expires_at: now + Math.max(5, ttlSeconds) * 1000,
  };
  ctx.leases[key] = lease;
  await ctx.persistLeases();
  return lease;
}

async function claimExisting(
  ctx: FleetContext,
  runner: RunnerState,
  operationId: string,
  ttlSeconds: number,
): Promise<Response> {
  pruneLeases(ctx);
  const leaseKey = `runner:${runner.id}`;
  const active = activeLease(ctx, leaseKey);

  if (["READY", "BUSY", "IDLE"].includes(runner.status)) {
    return json({ ok: true, action: "ready", runner, operation_id: runner.last_operation_id });
  }
  if (runner.status === "STOPPING") {
    return json({
      ok: true, action: "stopping", runner,
      operation_id: runner.current_operation_id ?? runner.last_operation_id,
    });
  }
  if (active) {
    return json({
      ok: true, action: "in_progress", runner,
      operation_id: runner.current_operation_id ?? runner.last_operation_id ?? active.operation_id,
    });
  }

  let action: "provision" | "start";
  if (runner.status === "NOT_CREATED" || runner.status === "FAILED") {
    if (!isValidTransition(runner.status, "PROVISIONING")) {
      return json({ ok: false, error: { code: "invalid_transition", message: `Cannot start from ${runner.status}` } }, 409);
    }
    runner.status = "PROVISIONING";
    action = "provision";
  } else if (runner.status === "PROVISIONING" || runner.status === "STARTING" || runner.status === "DEPLOYING" || runner.status === "VERIFYING") {
    action = runner.status === "PROVISIONING" ? "provision" : "start";
  } else if (runner.status === "STOPPED" || runner.status === "UNHEALTHY") {
    action = "start";
  } else {
    return json({ ok: false, error: { code: "invalid_state", message: `Cannot claim runner in ${runner.status}` } }, 409);
  }

  const lease = await acquireLease(ctx, leaseKey, operationId, ttlSeconds, operationId);
  if (lease instanceof Response) return lease;
  runner.current_operation_id = operationId;
  runner.last_operation_id = operationId;
  runner.updated_at = nowIso();
  await ctx.persistRunners();
  await ctx.cacheRunner(runner);
  return json({ ok: true, action, created: false, runner, operation_id: operationId });
}

export async function handleFleetRunnerRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
  url: URL,
): Promise<Response | null> {
  if (pathname === "/_do/runner/get" && request.method === "GET") {
    const id = url.searchParams.get("id") ?? "";
    const runner = ctx.runners[id];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    return json({ ok: true, runner });
  }

  if (pathname === "/_do/runner/is-idle" && request.method === "GET") {
    const id = url.searchParams.get("id") ?? "";
    const runner = ctx.runners[id];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    const grace = Math.max(0, envInt(ctx.env, "IDLE_GRACE_MINUTES", 15));
    return json({ ok: true, idle: isGenuinelyIdleRunner(runner, grace), runner, grace_minutes: grace });
  }

  if (pathname === "/_do/runner/transition" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      id?: string;
      newStatus?: RunnerStatus;
      update?: Partial<RunnerState>;
      allowSame?: boolean;
    };
    const runner = ctx.runners[body.id ?? ""];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    const newStatus = body.newStatus;
    if (!newStatus) return json({ ok: false, error: { code: "invalid_transition", message: "newStatus required" } }, 400);
    if (newStatus !== runner.status && !isValidTransition(runner.status, newStatus)) {
      return json({
        ok: false,
        error: { code: "invalid_transition", message: `Cannot transition ${runner.status} -> ${newStatus}` },
        runner,
      }, 409);
    }
    const update = { ...(body.update ?? {}) } as Partial<RunnerState>;
    delete (update as Record<string, unknown>).id;
    delete (update as Record<string, unknown>).status;
    delete (update as Record<string, unknown>).created_at;
    Object.assign(runner, update);
    runner.status = newStatus;
    runner.updated_at = nowIso();
    if (newStatus === "READY" || newStatus === "BUSY") {
      if (update.idle_since === undefined) runner.idle_since = null;
    } else if (newStatus === "IDLE") {
      runner.idle_since = update.idle_since ?? runner.idle_since ?? nowIso();
    } else if (newStatus === "STOPPED" || newStatus === "STOPPING" || newStatus === "FAILED") {
      runner.idle_since = null;
    }
    await ctx.persistRunners();
    await ctx.cacheRunner(runner);
    return json({ ok: true, runner });
  }

  if (pathname === "/_do/runner/update" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { id?: string; patch?: Partial<RunnerState> };
    const runner = ctx.runners[body.id ?? ""];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    const patch = { ...(body.patch ?? {}) } as Record<string, unknown>;
    delete patch.id;
    delete patch.status;
    delete patch.created_at;
    Object.assign(runner, patch);
    runner.updated_at = nowIso();
    await ctx.persistRunners();
    await ctx.cacheRunner(runner);
    return json({ ok: true, runner });
  }

  if (pathname === "/_do/runner/delete" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { id?: string };
    const id = body.id ?? url.searchParams.get("id") ?? "";
    const removed = ctx.runners[id];
    if (!removed) return json({ ok: true, deleted: false });
    if (removed.github_account_login) {
      const account = ctx.accounts.find((a) => a.login === removed.github_account_login);
      if (account && (account.runner_allocation || 0) > 0) {
        account.runner_allocation = (account.runner_allocation || 0) - 1;
        account.updated_at = nowIso();
        await ctx.persistAccounts();
      }
    }
    delete ctx.runners[id];
    delete ctx.leases[`runner:${id}`];
    let tokenChanged = false;
    for (const [hash, session] of Object.entries(ctx.tokens)) {
      if (session.runner_id === id) {
        delete ctx.tokens[hash];
        tokenChanged = true;
      }
    }
    await ctx.persistRunners();
    await ctx.persistLeases();
    if (tokenChanged) await ctx.persistTokens();
    try {
      if (ctx.env?.CONFIG_KV) await ctx.env.CONFIG_KV.delete(`runner:${id}`);
    } catch {
      // cache only
    }
    return json({ ok: true, deleted: true });
  }

  if (pathname === "/_do/runner/claim" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      runner_id?: string;
      operation_id?: string;
      lease_ttl_seconds?: number;
    };
    if (!body.runner_id || !body.operation_id) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id and operation_id required" } }, 400);
    }
    const runner = ctx.runners[body.runner_id];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    return await claimExisting(ctx, runner, body.operation_id, body.lease_ttl_seconds ?? 1800);
  }

  if (pathname === "/_do/provision/claim" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      scope?: string;
      candidate_runner_id?: string;
      workspace_id?: string | null;
      assigned_user_id?: string | null;
      operation_id?: string;
      lease_ttl_seconds?: number;
    };
    const scope = String(body.scope ?? "").trim();
    if (!scope || !body.candidate_runner_id || !body.operation_id) {
      return json({ ok: false, error: { code: "invalid_request", message: "scope, candidate_runner_id and operation_id required" } }, 400);
    }
    const existing = Object.values(ctx.runners).find((r) => r.scope === scope);
    if (existing) {
      return await claimExisting(ctx, existing, body.operation_id, body.lease_ttl_seconds ?? 1800);
    }
    const runner = newRunner(body.candidate_runner_id);
    runner.scope = scope;
    runner.workspace_id = body.workspace_id ?? null;
    runner.assigned_user_id = body.assigned_user_id ?? null;
    runner.status = "PROVISIONING";
    runner.current_operation_id = body.operation_id;
    runner.last_operation_id = body.operation_id;
    ctx.runners[runner.id] = runner;
    const lease = await acquireLease(ctx, `runner:${runner.id}`, body.operation_id, body.lease_ttl_seconds ?? 1800, body.operation_id);
    if (lease instanceof Response) return lease;
    await ctx.persistRunners();
    await ctx.cacheRunner(runner);
    return json({ ok: true, action: "provision", created: true, runner, operation_id: body.operation_id });
  }

  if (pathname === "/_do/heartbeat" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as Record<string, unknown>;
    const id = String(body.runner_id ?? body.runnerId ?? "");
    const runner = ctx.runners[id];
    if (!runner) return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    const numericKeys = [
      "active_task_count", "active_stream_count", "active_lease_count",
      "background_operation_count", "pending_operation_count",
      "running_execution_count", "active_http_request_count",
    ] as const;
    for (const key of numericKeys) {
      if (typeof body[key] === "number" && Number.isFinite(body[key] as number)) {
        (runner[key] as number) = Math.max(0, Math.floor(body[key] as number));
      }
    }
    if (typeof body.last_meaningful_activity === "string") {
      runner.last_meaningful_activity = body.last_meaningful_activity;
    }
    runner.last_health_check = nowIso();
    const active = numericKeys.some((key) => Number(runner[key]) > 0);
    if (active) {
      runner.idle_since = null;
      runner.last_meaningful_activity = nowIso();
      if (runner.status === "READY" || runner.status === "IDLE") {
        if (isValidTransition(runner.status, "BUSY")) runner.status = "BUSY";
      }
    } else {
      if (runner.status === "BUSY" && isValidTransition("BUSY", "IDLE")) runner.status = "IDLE";
      if (!runner.idle_since && ["READY", "IDLE", "BUSY"].includes(runner.status)) {
        runner.idle_since = nowIso();
      }
    }
    runner.updated_at = nowIso();
    await ctx.persistRunners();
    await ctx.cacheRunner(runner);
    return json({ ok: true, runner });
  }

  if (pathname === "/_do/lease/acquire" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      key?: string;
      holder?: string;
      ttlSeconds?: number;
      operation_id?: string;
    };
    if (!body.key || !body.holder) {
      return json({ ok: false, error: { code: "invalid_request", message: "key and holder required" } }, 400);
    }
    pruneLeases(ctx);
    const lease = await acquireLease(ctx, body.key, body.holder, body.ttlSeconds ?? 300, body.operation_id ?? null);
    if (lease instanceof Response) return lease;
    return json({ ok: true, lease, leaseTtlSeconds: body.ttlSeconds ?? 300 });
  }

  if (pathname === "/_do/lease/release" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { key?: string; holder?: string };
    if (!body.key) return json({ ok: false, error: { code: "invalid_request", message: "key required" } }, 400);
    const existing = ctx.leases[body.key];
    if (existing && (!body.holder || existing.holder === body.holder)) {
      delete ctx.leases[body.key];
      await ctx.persistLeases();
    }
    return json({ ok: true });
  }

  return null;
}
