/**
 * dhira-control
 *
 * Cloudflare Workers control plane for DHIRA infrastructure.
 *
 * Responsibilities:
 *   - Centralized Codespace fleet management via GitHub API
 *   - Multi-account GitHub PAT management with eligibility and quota tracking
 *   - Runner registry: Durable Objects (authoritative) + KV (read-through cache)
 *   - User-authenticated backend discovery/bootstrap (short-lived tokens)
 *   - Cron-triggered due-work reconciliation for scheduled automations
 *   - Cron-triggered health monitoring + idle shutdown after a 15-minute grace
 *   - Admin APIs for infrastructure, fleet, operations and logs
 *
 * Security:
 *   - Admin endpoints require Authorization: Bearer <ADMIN_TOKEN>
 *   - Bootstrap endpoints require a verified Supabase user access token
 *   - GitHub PATs are Worker secrets only (GITHUB_TOKEN_1, GITHUB_TOKEN_2, ...)
 *   - Plaintext BACKEND_AUTH_TOKEN is never persisted or logged; only hashes
 *   - Chat and SSE traffic is never proxied through Cloudflare Workers
 */

import type {
  Env,
  FleetOperation,
  FleetStats,
  GitHubAccount,
  RunnerState,
  SchedulerState,
} from "./types.ts";
import { isTerminalStatus, nowIso, publicRunner } from "./types.ts";
import {
  authenticateAdmin,
  authenticateUser,
  corsHeaders,
  envInt,
  envStr,
  errorMessage,
  errorResponse,
  generateToken,
  isAdminRequest,
  jsonResponse,
  sanitizeText,
  sha256Hex,
  sleep,
  StageError,
  timedFetch,
  withCors,
} from "./util.ts";
import { isGenuinelyIdleRunner, idleGraceMinutesFor } from "./util_more.ts";
import {
  doJson,
  emitEvent,
  fleetStub,
  flushOperationLog,
  getOperation,
  importSetupScriptEvents,
  listOperations,
  listRunnersFromDO,
  syncOperation,
  syncPendingOperations,
  updateOperation,
} from "./operations.ts";
import {
  ensureRepository,
  listCodespaces,
  maxRunnersPerAccount,
  repositoryPrivateFromEnv,
  repositoryTemplateFromEnv,
  validateGitHubToken,
} from "./github.ts";
import { githubTokenForPatIndexAsync } from "./github_tokens.ts";
import {
  ensureDeployRepositoryAccess,
  handleDeleteGitHubAdminConfig,
  handleGetGitHubAdminConfig,
  handlePutGitHubAdminConfig,
  isRepositoryAdminToken,
  resolveAdminGitHubContext,
  resolveRepository,
} from "./github_admin.ts";
import {
  listAccountsFromDO,
  refreshGitHubAccounts,
  upsertAccountFromDO,
} from "./accounts.ts";
import {
  defaultTokenTtlSeconds,
  issueTokenForRunner,
  resolveTtlSeconds,
  revokeBackendToken,
  revokeRunnerTokens,
} from "./tokens.ts";
import {
  ensureLifecycleOperation,
  getRunner,
  runRunnerOperation,
} from "./lifecycle.ts";
import { initiateShutdown } from "./shutdown.ts";
import {
  controlHeaders,
  handleControlPubkey,
} from "./control_assert.ts";
import { handleRuntimeEnroll } from "./runtime_enroll.ts";
import { CodespaceFleetCoordinator } from "./fleet_do.ts";
import { SchedulerCoordinator } from "./scheduler_do.ts";
import { RunnerCoordinator } from "./runner_do.ts";

export { CodespaceFleetCoordinator, SchedulerCoordinator, RunnerCoordinator };

const PROVISIONING_STATUSES = new Set([
  "PROVISIONING",
  "STARTING",
  "DEPLOYING",
  "VERIFYING",
]);

const ACTIVE_RUNNER_STATUSES = new Set(["READY", "BUSY", "IDLE"]);

function schedulerStub(env: Env): DurableObjectStub {
  return env.SCHEDULER_DO.get(env.SCHEDULER_DO.idFromName("global"));
}

function schedulerToken(env: Env): string {
  return envStr(env, "SCHEDULER_TOKEN") || envStr(env, "SCHEDULER_TICK_TOKEN");
}

function lifecycleTimeoutSeconds(env: Env): number {
  return Math.max(60, envInt(env, "PROVISIONING_TIMEOUT_SECONDS", 900));
}

async function parseJsonBody<T extends Record<string, unknown> = Record<string, unknown>>(
  request: Request,
): Promise<T> {
  try {
    const parsed = await request.json();
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      return parsed as T;
    }
  } catch {
    // Empty or invalid body -> treat as empty object.
  }
  return {} as T;
}

async function launchLifecycle(
  env: Env,
  ctx: ExecutionContext,
  input: {
    runner_id: string;
    operation_id: string;
    action: "provision" | "start";
    workspace_id?: string | null;
    user_id?: string | null;
    trigger: string;
    operation_type?: string;
    metadata?: Record<string, unknown>;
  },
): Promise<void> {
  await ensureLifecycleOperation(env, {
    operation_id: input.operation_id,
    runner_id: input.runner_id,
    workspace_id: input.workspace_id ?? null,
    actor_id: input.user_id ?? null,
    operation_type: input.operation_type ?? (input.action === "provision" ? "provision" : "start"),
    trigger: input.trigger,
    status: "requested",
    metadata: input.metadata ?? {},
  });
  ctx.waitUntil(
    runRunnerOperation(env, {
      runner_id: input.runner_id,
      operation_id: input.operation_id,
      action: input.action,
      workspace_id: input.workspace_id ?? null,
      user_id: input.user_id ?? null,
      trigger: input.trigger,
      operation_type: input.operation_type ?? (input.action === "provision" ? "provision" : "start"),
    }),
  );
}

// ============================================================================
// User-authenticated bootstrap / discovery
// ============================================================================

function scopeForUser(userId: string): string {
  return `user:${userId}`;
}

function userOwnsRunner(runner: RunnerState, userId: string): boolean {
  if (runner.assigned_user_id && runner.assigned_user_id === userId) return true;
  return runner.scope === scopeForUser(userId);
}

async function issueBootstrapToken(
  env: Env,
  runner: RunnerState,
  userId: string,
  body: Record<string, unknown>,
): Promise<Response> {
  if (!runner.backend_url) {
    return errorResponse("runner_not_ready", "Runner has no backend URL", 409, {
      status: runner.status,
      runner_id: runner.id,
      operation_id: runner.last_operation_id,
    });
  }
  try {
    const ttlSeconds = resolveTtlSeconds(env, body);
    const result = await issueTokenForRunner(env, runner, {
      ttlSeconds,
      userId,
      workspaceId: runner.workspace_id,
    });
    return jsonResponse({
      ok: true,
      status: "READY",
      runner_id: runner.id,
      operation_id: runner.last_operation_id,
      backend_url: runner.backend_url,
      token: result.token,
      expires_at: result.expiresAt,
      token_expires_at: result.tokenExpiresAt,
      ttl_seconds: result.ttlSeconds,
    });
  } catch (err) {
    return errorResponse("token_activation_failed", errorMessage(err), 502, {
      status: "FAILED",
      runner_id: runner.id,
      operation_id: runner.last_operation_id,
    });
  }
}

async function pendingOperationResponse(
  env: Env,
  runner: RunnerState,
): Promise<Response> {
  const opId = runner.current_operation_id ?? runner.last_operation_id;
  let currentStage: string | null = null;
  let currentAction: string | null = null;
  if (opId) {
    const snapshot = await getOperation(env, opId, false).catch(() => null);
    if (snapshot?.operation) {
      currentStage = snapshot.operation.current_stage ?? null;
      currentAction = snapshot.operation.current_action ?? null;
    }
  }
  return jsonResponse(
    {
      ok: true,
      status: runner.status,
      runner_id: runner.id,
      operation_id: opId,
      current_stage: currentStage,
      current_action: currentAction,
    },
    202,
  );
}

async function claimAndLaunchRunner(
  env: Env,
  ctx: ExecutionContext,
  runner: RunnerState,
  userId: string,
  workspaceId: string | null,
  trigger: string,
): Promise<Response> {
  const operationId = `op-${crypto.randomUUID()}`;
  const claim = await doJson<{
    ok: boolean;
    action?: "ready" | "stopping" | "in_progress" | "provision" | "start";
    runner?: RunnerState;
    operation_id?: string;
    error?: { code?: string; message?: string };
  }>(fleetStub(env), "/_do/runner/claim", "POST", {
    runner_id: runner.id,
    operation_id: operationId,
    lease_ttl_seconds: lifecycleTimeoutSeconds(env),
  });
  if (!claim.data.ok) {
    return errorResponse(
      "runner_unavailable",
      claim.data.error?.message ?? "Runner could not be claimed",
      claim.status === 400 ? 400 : 409,
      { runner_id: runner.id },
    );
  }
  const action = claim.data.action;
  const claimedRunner = claim.data.runner ?? runner;
  if (action === "ready") {
    return await issueBootstrapToken(env, claimedRunner, userId, {});
  }
  if (action === "stopping" || action === "in_progress") {
    return await pendingOperationResponse(env, {
      ...claimedRunner,
      current_operation_id: claim.data.operation_id ?? claimedRunner.current_operation_id,
    });
  }
  const operationType = action === "provision" ? "provision" : "start";
  await launchLifecycle(env, ctx, {
    runner_id: claimedRunner.id,
    operation_id: operationId,
    action: operationType,
    workspace_id: workspaceId ?? claimedRunner.workspace_id,
    user_id: userId,
    trigger,
    operation_type: operationType,
    metadata: {
      scope: claimedRunner.scope,
      workspace_id: workspaceId ?? claimedRunner.workspace_id,
      user_id: userId,
    },
  });
  return jsonResponse(
    {
      ok: true,
      status: claimedRunner.status,
      runner_id: claimedRunner.id,
      operation_id: operationId,
    },
    202,
  );
}

async function handleBootstrap(
  request: Request,
  env: Env,
  ctx: ExecutionContext,
): Promise<Response> {
  const auth = await authenticateUser(request, env);
  if (!auth.ok) return auth.response;
  const user = auth.user;
  const body = await parseJsonBody(request);
  const requestedRunnerId = typeof body.runner_id === "string"
    ? body.runner_id.trim()
    : typeof body.runnerId === "string"
      ? body.runnerId.trim()
      : "";
  const workspaceId = typeof body.workspace_id === "string" && body.workspace_id.trim()
    ? body.workspace_id.trim()
    : null;
  const userScope = scopeForUser(user.id);

  let runner: RunnerState | null = null;
  if (requestedRunnerId) {
    runner = await getRunner(env, requestedRunnerId);
    if (!runner) {
      return errorResponse("not_found", "Runner not found", 404);
    }
    if (!userOwnsRunner(runner, user.id)) {
      return errorResponse("forbidden", "Runner is not owned by the authenticated user", 403);
    }
  } else {
    const allRunners = await listRunnersFromDO(env);
    runner =
      allRunners.find((item) => item.scope === userScope)
      ?? allRunners.find((item) => item.assigned_user_id === user.id && !item.scope)
      ?? null;
  }

  if (!runner) {
    const candidateRunnerId = `runner-${crypto.randomUUID()}`;
    const operationId = `op-${crypto.randomUUID()}`;
    const claim = await doJson<{
      ok: boolean;
      action?: "provision" | "start" | "ready" | "stopping" | "in_progress";
      runner?: RunnerState;
      operation_id?: string;
      created?: boolean;
      error?: { code?: string; message?: string };
    }>(fleetStub(env), "/_do/provision/claim", "POST", {
      scope: userScope,
      candidate_runner_id: candidateRunnerId,
      workspace_id: workspaceId,
      assigned_user_id: user.id,
      operation_id: operationId,
      lease_ttl_seconds: lifecycleTimeoutSeconds(env),
    });
    if (!claim.data.ok || !claim.data.runner) {
      return errorResponse(
        "provision_claim_failed",
        claim.data.error?.message ?? "Unable to claim runner provisioning",
        claim.status === 400 ? 400 : 409,
      );
    }
    const claimed = claim.data.runner;
    const action = claim.data.action;
    if (action === "ready") {
      return await issueBootstrapToken(env, claimed, user.id, body);
    }
    if (action === "stopping" || action === "in_progress") {
      return await pendingOperationResponse(env, {
        ...claimed,
        current_operation_id: claim.data.operation_id ?? claimed.current_operation_id,
      });
    }
    const operationType = action === "provision" ? "provision" : "start";
    await launchLifecycle(env, ctx, {
      runner_id: claimed.id,
      operation_id: claim.data.operation_id ?? operationId,
      action: operationType,
      workspace_id: workspaceId ?? claimed.workspace_id,
      user_id: user.id,
      trigger: "bootstrap",
      operation_type: operationType,
      metadata: { scope: userScope, workspace_id: workspaceId, user_id: user.id },
    });
    return jsonResponse(
      {
        ok: true,
        status: claimed.status,
        runner_id: claimed.id,
        operation_id: claim.data.operation_id ?? operationId,
      },
      202,
    );
  }

  if (ACTIVE_RUNNER_STATUSES.has(runner.status)) {
    return await issueBootstrapToken(env, runner, user.id, body);
  }
  if (PROVISIONING_STATUSES.has(runner.status) || runner.status === "STOPPING") {
    return await pendingOperationResponse(env, runner);
  }
  if (["STOPPED", "UNHEALTHY", "FAILED", "NOT_CREATED"].includes(runner.status)) {
    return await claimAndLaunchRunner(
      env,
      ctx,
      runner,
      user.id,
      workspaceId ?? runner.workspace_id,
      "bootstrap",
    );
  }
  return await pendingOperationResponse(env, runner);
}

async function handleBootstrapRevoke(
  request: Request,
  env: Env,
): Promise<Response> {
  const auth = await authenticateUser(request, env);
  if (!auth.ok) return auth.response;
  const user = auth.user;
  const body = await parseJsonBody(request);
  const token = typeof body.token === "string" ? body.token.trim() : "";
  if (!token) {
    return errorResponse("invalid_request", "token is required", 400);
  }
  const tokenHash = await sha256Hex(token);
  const lookup = await doJson<{
    ok: boolean;
    active?: boolean;
    session?: { runner_id?: string; user_id?: string | null } | null;
  }>(fleetStub(env), "/_do/token/get", "POST", { token_hash: tokenHash });
  const session = lookup.data.session;
  if (!session?.runner_id) {
    return jsonResponse({ ok: true, revoked: false });
  }
  const runner = await getRunner(env, session.runner_id);
  if (!runner) {
    await doJson(fleetStub(env), "/_do/token/revoke", "POST", { token_hash: tokenHash });
    return jsonResponse({ ok: true, revoked: true });
  }
  const ownerById = session.user_id ? session.user_id === user.id : false;
  if (!ownerById && !userOwnsRunner(runner, user.id)) {
    return errorResponse("forbidden", "Token session is not owned by the authenticated user", 403);
  }
  await revokeBackendToken(env, runner.backend_url, runner.id, tokenHash).catch(() => undefined);
  return jsonResponse({ ok: true, revoked: true, runner_id: runner.id });
}

// ============================================================================
// Admin APIs
// ============================================================================

async function handleListRunners(env: Env, url: URL): Promise<Response> {
  let runners = await listRunnersFromDO(env);
  const status = url.searchParams.get("status");
  if (status) runners = runners.filter((runner) => runner.status === status);
  const workspaceId = url.searchParams.get("workspace_id");
  if (workspaceId) runners = runners.filter((runner) => runner.workspace_id === workspaceId);
  return jsonResponse({ ok: true, runners: runners.map(publicRunner) });
}

async function handleCreateRunner(
  request: Request,
  env: Env,
  ctx: ExecutionContext,
): Promise<Response> {
  const body = await parseJsonBody(request);
  const candidateRunnerId = typeof body.runner_id === "string" && body.runner_id.trim()
    ? body.runner_id.trim()
    : `runner-${crypto.randomUUID()}`;
  const workspaceId = typeof body.workspace_id === "string" && body.workspace_id.trim()
    ? body.workspace_id.trim()
    : null;
  const userId = typeof body.user_id === "string" && body.user_id.trim()
    ? body.user_id.trim()
    : null;
  const scope = typeof body.scope === "string" && body.scope.trim()
    ? body.scope.trim()
    : workspaceId
      ? `workspace:${workspaceId}`
      : userId
        ? scopeForUser(userId)
        : `admin:${candidateRunnerId}`;
  const operationId = `op-${crypto.randomUUID()}`;
  const claim = await doJson<{
    ok: boolean;
    action?: "provision" | "start" | "ready" | "stopping" | "in_progress";
    runner?: RunnerState;
    operation_id?: string;
    created?: boolean;
    error?: { code?: string; message?: string };
  }>(fleetStub(env), "/_do/provision/claim", "POST", {
    scope,
    candidate_runner_id: candidateRunnerId,
    workspace_id: workspaceId,
    assigned_user_id: userId,
    operation_id: operationId,
    lease_ttl_seconds: lifecycleTimeoutSeconds(env),
  });
  if (!claim.data.ok || !claim.data.runner) {
    return errorResponse(
      "provision_claim_failed",
      claim.data.error?.message ?? "Unable to claim runner provisioning",
      claim.status === 400 ? 400 : 409,
    );
  }
  const runner = claim.data.runner;
  const action = claim.data.action;
  if (action === "ready") {
    return jsonResponse({ ok: true, runner: publicRunner(runner), status: runner.status }, 200);
  }
  if (action === "stopping" || action === "in_progress") {
    return jsonResponse(
      {
        ok: true,
        runner: publicRunner(runner),
        status: runner.status,
        operation_id: claim.data.operation_id ?? runner.current_operation_id ?? runner.last_operation_id,
      },
      202,
    );
  }
  const operationType = action === "provision" ? "provision" : "start";
  await launchLifecycle(env, ctx, {
    runner_id: runner.id,
    operation_id: claim.data.operation_id ?? operationId,
    action: operationType,
    workspace_id: workspaceId,
    user_id: userId,
    trigger: "admin",
    operation_type: operationType,
    metadata: { scope, workspace_id: workspaceId, user_id: userId },
  });
  return jsonResponse(
    {
      ok: true,
      runner: publicRunner(runner),
      status: runner.status,
      operation_id: claim.data.operation_id ?? operationId,
    },
    202,
  );
}

async function handleStartRunner(
  request: Request,
  env: Env,
  ctx: ExecutionContext,
  runnerId: string,
): Promise<Response> {
  const runner = await getRunner(env, runnerId);
  if (!runner) return errorResponse("not_found", "Runner not found", 404);
  if (ACTIVE_RUNNER_STATUSES.has(runner.status)) {
    return jsonResponse({ ok: true, runner: publicRunner(runner), status: runner.status }, 200);
  }
  if (runner.status === "STOPPING") {
    return jsonResponse(
      {
        ok: true,
        status: runner.status,
        runner_id: runner.id,
        operation_id: runner.current_operation_id ?? runner.last_operation_id,
      },
      202,
    );
  }
  const operationId = `op-start-${crypto.randomUUID()}`;
  const claim = await doJson<{
    ok: boolean;
    action?: "ready" | "stopping" | "in_progress" | "provision" | "start";
    runner?: RunnerState;
    operation_id?: string;
    error?: { code?: string; message?: string };
  }>(fleetStub(env), "/_do/runner/claim", "POST", {
    runner_id: runner.id,
    operation_id: operationId,
    lease_ttl_seconds: lifecycleTimeoutSeconds(env),
  });
  if (!claim.data.ok) {
    return errorResponse(
      "runner_unavailable",
      claim.data.error?.message ?? "Runner could not be claimed",
      claim.status === 400 ? 400 : 409,
      { runner_id: runner.id },
    );
  }
  const claimedRunner = claim.data.runner ?? runner;
  const action = claim.data.action;
  if (action === "ready") {
    return jsonResponse({ ok: true, runner: publicRunner(claimedRunner), status: claimedRunner.status }, 200);
  }
  if (action === "stopping" || action === "in_progress") {
    return jsonResponse(
      {
        ok: true,
        status: claimedRunner.status,
        runner_id: claimedRunner.id,
        operation_id: claim.data.operation_id ?? claimedRunner.current_operation_id,
      },
      202,
    );
  }
  const operationType = action === "provision" ? "provision" : "start";
  await launchLifecycle(env, ctx, {
    runner_id: claimedRunner.id,
    operation_id: operationId,
    action: operationType,
    workspace_id: claimedRunner.workspace_id,
    user_id: claimedRunner.assigned_user_id,
    trigger: "admin",
    operation_type: operationType,
    metadata: { scope: claimedRunner.scope },
  });
  return jsonResponse(
    {
      ok: true,
      status: claimedRunner.status,
      runner_id: claimedRunner.id,
      operation_id: operationId,
    },
    202,
  );
}

async function handleStopRunner(
  request: Request,
  env: Env,
  ctx: ExecutionContext,
  runnerId: string,
  options: { delete_runner?: boolean } = {},
): Promise<Response> {
  const runner = await getRunner(env, runnerId);
  if (!runner) return errorResponse("not_found", "Runner not found", 404);
  const body = options.delete_runner ? {} : await parseJsonBody(request);
  const result = await initiateShutdown(env, ctx, runner, {
    trigger: "api",
    delete_runner: options.delete_runner ?? Boolean(body.delete_runner),
    operation_id: typeof body.operation_id === "string" && body.operation_id.trim()
      ? body.operation_id.trim()
      : undefined,
  });
  if (!result.ok) {
    return errorResponse("cannot_shutdown", result.error ?? "Unable to stop runner", result.status || 409, {
      runner_id: runner.id,
    });
  }
  return jsonResponse(
    {
      ok: true,
      status: "STOPPING",
      runner_id: runner.id,
      operation_id: result.operation_id,
      previous_status: result.previous_status,
    },
    202,
  );
}

async function handleDeleteRunner(
  env: Env,
  ctx: ExecutionContext,
  runnerId: string,
): Promise<Response> {
  const runner = await getRunner(env, runnerId);
  if (!runner) return errorResponse("not_found", "Runner not found", 404);
  if (PROVISIONING_STATUSES.has(runner.status) || runner.status === "STOPPING") {
    return errorResponse(
      "runner_busy",
      `Runner has an active operation (${runner.status}); wait for it before deleting`,
      409,
      { runner_id: runner.id },
    );
  }
  if (["READY", "BUSY", "IDLE", "UNHEALTHY"].includes(runner.status)) {
    const result = await initiateShutdown(env, ctx, runner, {
      trigger: "api",
      delete_runner: true,
    });
    if (!result.ok) {
      return errorResponse("cannot_shutdown", result.error ?? "Unable to stop runner", result.status || 409, {
        runner_id: runner.id,
      });
    }
    return jsonResponse(
      { ok: true, status: "STOPPING", runner_id: runner.id, operation_id: result.operation_id, delete_requested: true },
      202,
    );
  }
  await revokeRunnerTokens(env, runner.id).catch(() => undefined);
  if (runner.backend_url) {
    await revokeBackendToken(env, runner.backend_url, runner.id, runner.token_hash).catch(() => undefined);
  }
  await doJson(fleetStub(env), "/_do/runner/delete", "POST", { id: runner.id });
  return jsonResponse({ ok: true, deleted: true, runner_id: runner.id });
}

async function handleRunnerHealth(env: Env, runnerId: string): Promise<Response> {
  const runner = await getRunner(env, runnerId);
  if (!runner) return errorResponse("not_found", "Runner not found", 404);
  if (!runner.backend_url) {
    return jsonResponse({
      ok: false,
      healthy: false,
      status: runner.status,
      runner_id: runner.id,
      reason: "no_backend_url",
    });
  }
  const started = Date.now();
  let healthy = false;
  let httpStatus = 0;
  let detail: string | null = null;
  try {
    const response = await timedFetch(
      `${runner.backend_url.replace(/\/$/, "")}/health`,
      { method: "GET" },
      Math.max(500, envInt(env, "HEALTH_PROBE_TIMEOUT_MS", 8000)),
    );
    healthy = response.ok;
    httpStatus = response.status;
    if (!response.ok) {
      detail = sanitizeText(await response.text().catch(() => ""), 300) || `HTTP ${response.status}`;
    }
  } catch (err) {
    detail = errorMessage(err);
  }
  const now = nowIso();
  await doJson(fleetStub(env), "/_do/runner/update", "POST", {
    id: runner.id,
    patch: { last_health_check: now },
  }).catch(() => undefined);
  return jsonResponse({
    ok: healthy,
    healthy,
    status: runner.status,
    runner_id: runner.id,
    http_status: httpStatus,
    duration_ms: Date.now() - started,
    error: detail,
    last_health_check: now,
  }, healthy ? 200 : 503);
}

async function handleTokenIssue(
  request: Request,
  env: Env,
): Promise<Response> {
  const body = await parseJsonBody(request);
  const runnerId = typeof body.runner_id === "string"
    ? body.runner_id.trim()
    : typeof body.runnerId === "string"
      ? body.runnerId.trim()
      : "";
  if (!runnerId) return errorResponse("invalid_request", "runner_id is required", 400);
  const runner = await getRunner(env, runnerId);
  if (!runner) return errorResponse("not_found", "Runner not found", 404);
  if (!ACTIVE_RUNNER_STATUSES.has(runner.status) || !runner.backend_url) {
    return errorResponse(
      "runner_not_ready",
      `Runner is not ready for token issuance (status: ${runner.status})`,
      409,
      { runner_id: runner.id, status: runner.status },
    );
  }
  const ttlSeconds = resolveTtlSeconds(env, body);
  const userId = typeof body.user_id === "string" && body.user_id.trim()
    ? body.user_id.trim()
    : runner.assigned_user_id;
  const workspaceId = typeof body.workspace_id === "string" && body.workspace_id.trim()
    ? body.workspace_id.trim()
    : runner.workspace_id;
  try {
    const result = await issueTokenForRunner(env, runner, {
      ttlSeconds,
      userId,
      workspaceId,
    });
    return jsonResponse({
      ok: true,
      token: result.token,
      backend_url: runner.backend_url,
      runner_id: runner.id,
      expires_at: result.expiresAt,
      token_expires_at: result.tokenExpiresAt,
      ttl_seconds: result.ttlSeconds,
    });
  } catch (err) {
    return errorResponse("token_activation_failed", errorMessage(err), 502, {
      runner_id: runner.id,
    });
  }
}

async function handleTokenRevoke(
  request: Request,
  env: Env,
): Promise<Response> {
  const body = await parseJsonBody(request);
  const token = typeof body.token === "string" ? body.token.trim() : "";
  let tokenHash = typeof body.token_hash === "string"
    ? body.token_hash.trim()
    : typeof body.tokenHash === "string"
      ? body.tokenHash.trim()
      : "";
  const runnerId = typeof body.runner_id === "string"
    ? body.runner_id.trim()
    : typeof body.runnerId === "string"
      ? body.runnerId.trim()
      : "";
  if (token) tokenHash = await sha256Hex(token);
  if (!tokenHash && !runnerId) {
    return errorResponse("invalid_request", "token, token_hash or runner_id is required", 400);
  }
  let resolvedRunnerId = runnerId;
  if (tokenHash) {
    const lookup = await doJson<{
      ok: boolean;
      session?: { runner_id?: string } | null;
      active?: boolean;
    }>(fleetStub(env), "/_do/token/get", "POST", { token_hash: tokenHash });
    if (lookup.data.session?.runner_id) {
      resolvedRunnerId = resolvedRunnerId || lookup.data.session.runner_id;
    } else if (!resolvedRunnerId) {
      await doJson(fleetStub(env), "/_do/token/revoke", "POST", { token_hash: tokenHash });
      return jsonResponse({ ok: true, revoked: false });
    }
  }
  if (!resolvedRunnerId) {
    return jsonResponse({ ok: true, revoked: false });
  }
  const runner = await getRunner(env, resolvedRunnerId);
  if (runner?.backend_url) {
    await revokeBackendToken(env, runner.backend_url, runner.id, tokenHash || runner.token_hash);
  } else {
    await revokeRunnerTokens(env, resolvedRunnerId, tokenHash || null).catch(() => undefined);
  }
  return jsonResponse({ ok: true, revoked: true, runner_id: resolvedRunnerId });
}

async function handleAccountsRefresh(env: Env): Promise<Response> {
  const repository = await resolveRepository(env);
  const summary = await refreshGitHubAccounts(env, repository);
  return jsonResponse({
    ok: true,
    repository: summary.repository,
    authorized: summary.authorized,
    invalid: summary.invalid,
    rate_limited: summary.rate_limited,
    repository_unavailable: summary.repository_unavailable,
    admin_blocked: summary.admin_blocked,
    codespaces_in_repo: summary.codespaces_in_repo,
    accounts: summary.accounts,
    errors: summary.errors,
  });
}

async function handleAccountsRegister(
  request: Request,
  env: Env,
): Promise<Response> {
  const body = await parseJsonBody(request);
  if (body.pat !== undefined || body.token !== undefined || body.github_token !== undefined) {
    return errorResponse(
      "secret_in_body",
      "GitHub PATs must be configured as Worker secrets (wrangler secret put GITHUB_TOKEN_N) or vault entries (GITHUB_DEPLOY_TOKEN_N via the Admin Panel)",
      400,
    );
  }
  const patIndexRequested = body.pat_index !== undefined || body.patIndex !== undefined;
  // A bare { pat_index } body registers/validates that specific deploy
  // account (Admin Panel flow); refresh is explicit or the fallback when
  // neither pat_index nor login is provided.
  const refresh = body.refresh === true
    || body.action === "refresh"
    || (!patIndexRequested && !body.login);
  if (refresh) {
    return await handleAccountsRefresh(env);
  }
  const patIndex = Number(body.pat_index ?? body.patIndex ?? 0);
  if (!Number.isFinite(patIndex) || patIndex < 1) {
    return errorResponse(
      "invalid_pat_index",
      "pat_index is required and must refer to a configured GITHUB_TOKEN_N Worker secret",
      400,
    );
  }
  const token = await githubTokenForPatIndexAsync(env, patIndex);
  if (!token) {
    return errorResponse(
      "secret_not_configured",
      `No GitHub token is configured for pat_index ${patIndex} (GITHUB_TOKEN_${patIndex} Worker secret or GITHUB_DEPLOY_TOKEN_${patIndex} vault entry)`,
      400,
    );
  }
  const validation = await validateGitHubToken(token);
  if (!validation.ok) {
    const status = validation.rateLimited ? "rate_limited" : "revoked";
    const account = await upsertAccountFromDO(env, {
      id: `github-pat-${patIndex}`,
      login: typeof body.login === "string" && body.login.trim() ? body.login.trim() : `token-${patIndex}`,
      email: typeof body.email === "string" ? body.email : null,
      pat_index: patIndex,
      authorization_status: status,
      eligibility: validation.rateLimited ? "rate_limited" : "ineligible",
      max_runners: maxRunnersPerAccount(env),
      last_health_check: nowIso(),
    });
    return errorResponse("token_validation_failed", validation.error, 422, { account });
  }
  const adminContext = await resolveAdminGitHubContext(env);
  const adminLogin = adminContext.record?.login.toLowerCase() ?? null;
  if (
    (adminLogin && validation.user.login.toLowerCase() === adminLogin)
    || await isRepositoryAdminToken(env, token, adminContext)
  ) {
    const reason = "Admin GitHub account is reserved for repository management and cannot deploy Codespaces";
    const account = await upsertAccountFromDO(env, {
      id: `github-pat-${patIndex}`,
      login: validation.user.login,
      email: validation.user.email,
      pat_index: patIndex,
      role: "repository_admin",
      authorization_status: "ineligible",
      eligibility: "ineligible",
      available_codespaces: 0,
      max_runners: maxRunnersPerAccount(env),
      usage_info: {
        repository: adminContext.repository,
        repository_admin: true,
        deployment_blocked: true,
        deployment_block_reason: reason,
        repository_access: false,
        codespaces_in_repo: 0,
        checked_at: nowIso(),
      },
      last_health_check: nowIso(),
    });
    return errorResponse("admin_account_not_deployable", reason, 422, { account });
  }
  const repository = await resolveRepository(env);
  const access = await ensureDeployRepositoryAccess(
    env,
    token,
    validation.user.login,
    repository,
    adminContext,
  );
  let repositoryResult = access.result;
  let repositoryCreated = false;
  if (
    (!repositoryResult.ok || !repositoryResult.data)
    && repositoryResult.status === 404
    && !access.admin_invite_attempted
    && repositoryTemplateFromEnv(env)
  ) {
    const ensured = await ensureRepository(token, repository, {
      templateRepository: repositoryTemplateFromEnv(env),
      private: repositoryPrivateFromEnv(env),
    });
    repositoryResult = ensured.result;
    repositoryCreated = ensured.created;
  }
  if (!repositoryResult.ok || !repositoryResult.data) {
    const repoRateLimited = repositoryResult.rateLimited || repositoryResult.status === 429;
    let message = repositoryResult.error
      ? repositoryResult.status === 404 && !repositoryTemplateFromEnv(env)
        ? `Repository ${repository} was not found or is not accessible by GitHub account ${validation.user.login}. Create the repository and grant access before provisioning.`
        : repositoryResult.error
      : repositoryResult.status === 403 && !repoRateLimited
        ? `GitHub account ${validation.user.login} does not have permission to access repository ${repository}`
        : `Repository ${repository} lookup failed: HTTP ${repositoryResult.status}`;
    if (access.admin_invite_error && !message.includes(access.admin_invite_error)) {
      message = `${message} (${access.admin_invite_error})`;
    }
    const account = await upsertAccountFromDO(env, {
      id: `github-pat-${patIndex}`,
      login: validation.user.login,
      email: validation.user.email,
      pat_index: patIndex,
      authorization_status: repoRateLimited ? "rate_limited" : "ineligible",
      eligibility: repoRateLimited ? "rate_limited" : "ineligible",
      available_codespaces: 0,
      max_runners: maxRunnersPerAccount(env),
      usage_info: {
        repository,
        repository_access: false,
        repository_http_status: repositoryResult.status,
        repository_error: message,
        repository_access_repaired: access.repaired,
        admin_invite_attempted: access.admin_invite_attempted,
        ...(access.admin_invite_error ? { admin_invite_error: access.admin_invite_error } : {}),
        codespaces_in_repo: 0,
        checked_at: nowIso(),
      },
      last_health_check: nowIso(),
    });
    return errorResponse(
      repoRateLimited ? "repository_lookup_rate_limited" : "repository_access_failed",
      message,
      repoRateLimited ? 429 : 422,
      { account },
    );
  }
  const repositoryInfo = repositoryResult.data;
  const inventory = await listCodespaces(token);
  const available = inventory.ok && inventory.data
    ? inventory.data.filter((item) => !item.repository || item.repository === repository).length
    : 0;
  const account = await upsertAccountFromDO(env, {
    id: `github-pat-${patIndex}`,
    login: validation.user.login,
    email: validation.user.email,
    pat_index: patIndex,
    authorization_status: "authorized",
    eligibility: inventory.ok ? "eligible" : "unknown",
    available_codespaces: available,
    max_runners: maxRunnersPerAccount(env),
    usage_info: {
      repository: repositoryInfo.full_name,
      repository_access: true,
      repository_access_repaired: access.repaired,
      admin_invite_attempted: access.admin_invite_attempted,
      repository_private: repositoryInfo.private,
      repository_default_branch: repositoryInfo.default_branch,
      repository_permissions: repositoryInfo.permissions,
      repository_html_url: repositoryInfo.html_url,
      codespaces_in_repo: available,
      checked_at: nowIso(),
    },
    last_health_check: nowIso(),
  });
  return jsonResponse({ ok: true, account, repository_created: repositoryCreated });
}

async function handleListOperations(env: Env, url: URL): Promise<Response> {
  const limit = Math.min(200, Math.max(1, Number.parseInt(url.searchParams.get("limit") ?? "100", 10) || 100));
  const runnerId = url.searchParams.get("runner_id") ?? "";
  const status = url.searchParams.get("status") ?? "";
  const operationId = url.searchParams.get("operation_id") ?? "";
  let operations = await listOperations(env, limit);
  if (runnerId) operations = operations.filter((op) => op.runner_id === runnerId);
  if (status) operations = operations.filter((op) => op.status === status);
  if (operationId) operations = operations.filter((op) => op.operation_id === operationId);
  const summaries = operations.map(({ events: _events, ...rest }) => rest);
  return jsonResponse({ ok: true, operations: summaries });
}

async function handleGetOperation(env: Env, operationId: string): Promise<Response> {
  const snapshot = await getOperation(env, operationId, true);
  if (!snapshot) return errorResponse("not_found", "Operation not found", 404);
  return jsonResponse({
    ok: true,
    operation: snapshot.operation,
    events: snapshot.events ?? snapshot.operation.events ?? [],
  });
}

async function handleFlushOperation(env: Env, operationId: string): Promise<Response> {
  const snapshot = await getOperation(env, operationId, false);
  if (!snapshot) return errorResponse("not_found", "Operation not found", 404);
  const sync = await syncOperation(env, operationId, snapshot.operation.backend_url ?? undefined);
  let flush: { ok: boolean; error?: string } = { ok: false, error: sync.error ?? "not_synced" };
  if (sync.synced && sync.backend_url) {
    flush = await flushOperationLog(env, sync.backend_url, operationId);
  }
  return jsonResponse({
    ok: Boolean(sync.synced && flush.ok),
    sync,
    flush,
  }, sync.synced && flush.ok ? 200 : 503);
}

// ============================================================================
// Codespace command gateway session management
// ============================================================================

async function doFleetJson<T = unknown>(
  env: Env,
  pathname: string,
  method: "GET" | "POST" | "DELETE" = "GET",
  body?: unknown,
): Promise<{ ok: boolean; status: number; data?: T; error?: string }> {
  const result = await doJson<T>(fleetStub(env), pathname, method, body);
  return {
    ok: result.status < 400,
    status: result.status,
    data: result.data as T,
    error: result.status >= 400 ? String(result.data) : undefined,
  };
}

async function handleSessionChallenge(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  const result = await doFleetJson(
    env,
    `/_do/session/challenge?runner_id=${encodeURIComponent(runnerId)}`,
    "POST",
  );
  return jsonResponse(result.data ?? { ok: false }, result.status);
}

async function handleSessionRegister(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  const body = (await request.json().catch(() => ({}))) as Record<string, unknown>;
  const result = await doFleetJson(
    env,
    `/_do/session/register?runner_id=${encodeURIComponent(runnerId)}`,
    "POST",
    { ...body, runner_id: runnerId },
  );
  return jsonResponse(result.data ?? { ok: false }, result.status);
}

async function handleSessionVerify(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  const result = await doFleetJson(
    env,
    `/_do/session/verify?runner_id=${encodeURIComponent(runnerId)}`,
    "POST",
    { runner_id: runnerId },
  );
  return jsonResponse(result.data ?? { ok: false }, result.status);
}

async function handleSessionStatus(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  const result = await doFleetJson(
    env,
    `/_do/session/status?runner_id=${encodeURIComponent(runnerId)}`,
    "GET",
  );
  return jsonResponse(result.data ?? { ok: false }, result.status);
}

async function handleSessionToken(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  // Return the stored session token hash and metadata to authorized callers.
  // The plaintext token is never returned; callers use the session status to
  // obtain the gateway URL and authenticate with their own X-Github-Token.
  const result = await doFleetJson(
    env,
    `/_do/session/status?runner_id=${encodeURIComponent(runnerId)}`,
    "GET",
  );
  if (!result.ok || !result.data) {
    return jsonResponse({ ok: false, error: { code: "session_not_found", message: "Session not found" } }, result.status);
  }
  const data = result.data as Record<string, unknown>;
  return jsonResponse({
    ok: true,
    runner_id: runnerId,
    session_registered: data.session_registered,
    session_token: data.session_token,
    session_token_expires_at: data.session_token_expires_at,
    session_expired: data.session_expired,
    command_gateway_url: data.command_gateway_url,
    command_gateway_ready: data.command_gateway_ready,
    ready: data.ready,
  }, result.status);
}

async function handleSessionInvalidate(
  request: Request,
  env: Env,
  runnerId: string,
): Promise<Response> {
  const result = await doFleetJson(
    env,
    `/_do/session?runner_id=${encodeURIComponent(runnerId)}`,
    "DELETE",
  );
  return jsonResponse(result.data ?? { ok: false }, result.status);
}

async function handleAdminRequest(
  request: Request,
  env: Env,
  ctx: ExecutionContext,
  url: URL,
  adminActor: string = "admin-token",
): Promise<Response> {
  const pathname = url.pathname;


  if (pathname === "/api/v1/infra/github/config") {
    if (request.method === "GET") return await handleGetGitHubAdminConfig(env);
    if (request.method === "PUT") return await handlePutGitHubAdminConfig(request, env);
    if (request.method === "DELETE") return await handleDeleteGitHubAdminConfig(env);
    return errorResponse("method_not_allowed", "Use GET, PUT or DELETE for GitHub configuration", 405);
  }

  if (pathname === "/api/v1/infra/runners" && request.method === "GET") {
    return await handleListRunners(env, url);
  }
  if (pathname === "/api/v1/infra/runners" && request.method === "POST") {
    return await handleCreateRunner(request, env, ctx);
  }
  const runnerMatch = pathname.match(/^\/api\/v1\/infra\/runners\/([^/]+)$/);
  if (runnerMatch) {
    const runnerId = decodeURIComponent(runnerMatch[1]);
    if (request.method === "GET") {
      const runner = await getRunner(env, runnerId);
      if (!runner) return errorResponse("not_found", "Runner not found", 404);
      return jsonResponse({ ok: true, runner: publicRunner(runner) });
    }
    if (request.method === "DELETE") {
      return await handleDeleteRunner(env, ctx, runnerId);
    }
  }
  const runnerActionMatch = pathname.match(/^\/api\/v1\/infra\/runners\/([^/]+)\/(start|stop|health|session)$/);
  if (runnerActionMatch) {
    const runnerId = decodeURIComponent(runnerActionMatch[1]);
    const action = runnerActionMatch[2];
    if (action === "start" && request.method === "POST") {
      return await handleStartRunner(request, env, ctx, runnerId);
    }
    if (action === "stop" && request.method === "POST") {
      return await handleStopRunner(request, env, ctx, runnerId);
    }
    if (action === "health" && (request.method === "GET" || request.method === "POST")) {
      return await handleRunnerHealth(env, runnerId);
    }
    if (action === "session") {
      if (request.method === "DELETE") {
        return await handleSessionInvalidate(request, env, runnerId);
      }
      return errorResponse("method_not_allowed", "Use DELETE for session invalidation", 405);
    }
  }

  // Session management routes
  const sessionMatch = pathname.match(/^\/api\/v1\/infra\/runners\/([^/]+)\/session\/(challenge|register|verify|status|token)$/);
  if (sessionMatch) {
    const runnerId = decodeURIComponent(sessionMatch[1]);
    const subAction = sessionMatch[2];
    if (subAction === "challenge" && request.method === "POST") {
      return await handleSessionChallenge(request, env, runnerId);
    }
    if (subAction === "register" && request.method === "POST") {
      return await handleSessionRegister(request, env, runnerId);
    }
    if (subAction === "verify" && request.method === "POST") {
      return await handleSessionVerify(request, env, runnerId);
    }
    if (subAction === "status" && request.method === "GET") {
      return await handleSessionStatus(request, env, runnerId);
    }
    if (subAction === "token" && request.method === "GET") {
      return await handleSessionToken(request, env, runnerId);
    }
    return errorResponse("method_not_allowed", "Method not allowed for session sub-action", 405);
  }

  if (pathname === "/api/v1/infra/tokens/issue" && request.method === "POST") {
    return await handleTokenIssue(request, env);
  }
  if (pathname === "/api/v1/infra/tokens/revoke" && request.method === "POST") {
    return await handleTokenRevoke(request, env);
  }

  if (pathname === "/api/v1/infra/accounts" && request.method === "GET") {
    return jsonResponse({ ok: true, accounts: await listAccountsFromDO(env) });
  }
  if (pathname === "/api/v1/infra/accounts" && request.method === "POST") {
    return await handleAccountsRegister(request, env);
  }
  if (pathname === "/api/v1/infra/accounts/refresh" && request.method === "POST") {
    return await handleAccountsRefresh(env);
  }

  if (pathname === "/api/v1/infra/fleet/stats" && request.method === "GET") {
    const result = await doJson<{ ok: boolean; stats?: FleetStats }>(fleetStub(env), "/_do/stats");
    return jsonResponse({ ok: true, stats: result.data.stats ?? null });
  }
  if (pathname === "/api/v1/infra/fleet/runners" && request.method === "GET") {
    return await handleListRunners(env, url);
  }
  if (pathname === "/api/v1/infra/fleet/accounts" && request.method === "GET") {
    return jsonResponse({ ok: true, accounts: await listAccountsFromDO(env) });
  }

  if (pathname === "/api/v1/infra/operations" && request.method === "GET") {
    return await handleListOperations(env, url);
  }
  if (pathname === "/api/v1/infra/operations/sync" && request.method === "POST") {
    const result = await syncPendingOperations(env);
    return jsonResponse({ ok: true, ...result });
  }
  const opFlushMatch = pathname.match(/^\/api\/v1\/infra\/operations\/([^/]+)\/flush$/);
  if (opFlushMatch && request.method === "POST") {
    return await handleFlushOperation(env, decodeURIComponent(opFlushMatch[1]));
  }
  const opMatch = pathname.match(/^\/api\/v1\/infra\/operations\/([^/]+)$/);
  if (opMatch && request.method === "GET") {
    return await handleGetOperation(env, decodeURIComponent(opMatch[1]));
  }

  if (pathname === "/api/v1/infra/scheduler/stats" && request.method === "GET") {
    const result = await doJson<{ ok: boolean; scheduler?: SchedulerState }>(
      schedulerStub(env),
      "/_do/stats",
    );
    return jsonResponse({ ok: true, scheduler: result.data.scheduler ?? null });
  }

  return errorResponse("not_found", "Not found", 404);
}

// ============================================================================
// Cron: health monitoring, idle shutdown, recovery, maintenance
// ============================================================================

async function probeBackend(
  url: string,
  timeoutMs: number,
  headers?: Record<string, string>,
): Promise<{ ok: boolean; status: number; error: string | null; body?: unknown }> {
  try {
    const response = await timedFetch(url, { method: "GET", headers }, timeoutMs);
    let body: unknown = null;
    try {
      body = await response.json();
    } catch {
      body = null;
    }
    if (response.ok) return { ok: true, status: response.status, error: null, body };
    return {
      ok: false,
      status: response.status,
      error: sanitizeText(`HTTP ${response.status}`, 300),
      body,
    };
  } catch (err) {
    return { ok: false, status: 0, error: errorMessage(err) };
  }
}

async function triggerRunnerRecovery(
  env: Env,
  ctx: ExecutionContext,
  runner: RunnerState,
): Promise<void> {
  const operationId = `op-recover-${crypto.randomUUID()}`;
  const claim = await doJson<{
    ok: boolean;
    action?: string;
    runner?: RunnerState;
    operation_id?: string;
  }>(fleetStub(env), "/_do/runner/claim", "POST", {
    runner_id: runner.id,
    operation_id: operationId,
    lease_ttl_seconds: lifecycleTimeoutSeconds(env),
  }).catch(() => ({
    status: 0,
    data: { ok: false } as {
      ok: boolean; action?: string; runner?: RunnerState; operation_id?: string;
    },
  }));
  if (!claim.data.ok) return;
  const action = claim.data.action;
  if (action !== "provision" && action !== "start") return;
  const claimedRunner = claim.data.runner ?? runner;
  await ensureLifecycleOperation(env, {
    operation_id: operationId,
    runner_id: runner.id,
    workspace_id: runner.workspace_id,
    actor_id: runner.assigned_user_id,
    operation_type: "recover",
    trigger: "health-cron",
    status: "requested",
    metadata: { reason: runner.last_error ?? "health check failed", scope: runner.scope },
  });
  await emitEvent(env, operationId, {
    event_type: "recovery.scheduled",
    stage: "recovery",
    action: "schedule unhealthy runner recovery",
    status: "running",
    message: `Health monitoring scheduled recovery for runner ${runner.id}`,
    details: { previous_error: runner.last_error, previous_stage: runner.last_error_stage },
  }).catch(() => undefined);
  ctx.waitUntil(
    runRunnerOperation(env, {
      runner_id: claimedRunner.id,
      operation_id: operationId,
      action: action === "provision" ? "provision" : "start",
      workspace_id: runner.workspace_id,
      user_id: runner.assigned_user_id,
      trigger: "health-cron",
      operation_type: "recover",
    }),
  );
}

async function runHealthMaintenance(env: Env, ctx: ExecutionContext): Promise<void> {
  const graceMinutes = idleGraceMinutesFor(env);
  const probeTimeout = Math.max(500, envInt(env, "HEALTH_PROBE_TIMEOUT_MS", 8000));
  const runners = await listRunnersFromDO(env);

  for (const runner of runners) {
    if (!["READY", "BUSY", "IDLE", "UNHEALTHY"].includes(runner.status)) continue;
    if (!runner.backend_url) continue;
    const baseUrl = runner.backend_url.replace(/\/$/, "");

    if (runner.status === "UNHEALTHY") {
      await triggerRunnerRecovery(env, ctx, runner);
      continue;
    }

    const health = await probeBackend(`${baseUrl}/health`, probeTimeout);
    let activity: Record<string, unknown> | null = null;
    let activityOk = false;
    if (health.ok) {
      const activityResult = await probeBackend(
        `${baseUrl}/api/v1/infra/activity`,
        probeTimeout,
        await controlHeaders(env, {
          act: "activity.read",
          runnerId: runner.id,
          method: "GET",
          path: "/api/v1/infra/activity",
          contentType: false,
        }).catch(() => undefined as Record<string, string> | undefined),
      );
      if (activityResult.ok && activityResult.body && typeof activityResult.body === "object") {
        activity = activityResult.body as Record<string, unknown>;
        activityOk = true;
      }
    }

    if (!health.ok || !activityOk || !activity) {
      const now = nowIso();
      const message = `Health check failed: ${health.error ?? (activity ? "activity endpoint failed" : "activity endpoint unavailable")}`;
      const transition = await doJson<{ ok: boolean; runner?: RunnerState }>(
        fleetStub(env),
        "/_do/runner/transition",
        "POST",
        {
          id: runner.id,
          newStatus: "UNHEALTHY",
          update: {
            last_health_check: now,
            last_error: sanitizeText(message, 500),
            last_error_stage: "health.monitor",
          },
        },
      ).catch(() => ({
        status: 0,
        data: { ok: false } as { ok: boolean; runner?: RunnerState },
      }));
      if (transition.data.ok && transition.data.runner) {
        await triggerRunnerRecovery(env, ctx, transition.data.runner);
      }
      continue;
    }

    const activeHttp = Number(activity.active_http_requests ?? 0);
    const activeTasks = Number(activity.active_agent_tasks ?? 0);
    const backgroundOps = Number(activity.background_operations ?? 0);
    const runningExecutions = Number(activity.running_executions ?? 0);
    const taskLeases = Array.isArray(activity.task_leases) ? activity.task_leases.length : 0;
    const pendingOps = Number(activity.pending_operations ?? 0);
    const activeStreams = Number(activity.active_streams ?? 0);
    const heartbeat = await doJson<{ ok: boolean; runner?: RunnerState }>(
      fleetStub(env),
      "/_do/heartbeat",
      "POST",
      {
        runner_id: runner.id,
        active_http_request_count: activeHttp,
        active_task_count: activeTasks,
        background_operation_count: backgroundOps,
        running_execution_count: runningExecutions,
        active_lease_count: taskLeases,
        pending_operation_count: pendingOps,
        active_stream_count: activeStreams,
        last_meaningful_activity: typeof activity.last_meaningful_activity === "string"
          ? activity.last_meaningful_activity
          : undefined,
      },
    ).catch(() => ({
      status: 0,
      data: { ok: false } as { ok: boolean; runner?: RunnerState },
    }));
    if (!heartbeat.data.ok || !heartbeat.data.runner) continue;
    const updated = heartbeat.data.runner;

    const backendIdle = activity.is_genuinely_idle === true;
    const noCounters = [
      activeHttp, activeTasks, backgroundOps, runningExecutions, taskLeases, pendingOps, activeStreams,
    ].every((value) => value === 0);
    if (
      noCounters
      && backendIdle
      && isGenuinelyIdleRunner(updated, graceMinutes)
    ) {
      await initiateShutdown(env, ctx, updated, { trigger: "idle" }).catch(() => undefined);
    }
  }

  // Fleet maintenance: refresh GitHub account eligibility/quota, sync durable
  // pending operations/logs, prune old outbox records, resume interrupted work.
  const repository = await resolveRepository(env).catch(() => envStr(env, "GITHUB_REPOSITORY", "ritamgaming829-spec/dhira"));
  await refreshGitHubAccounts(env, repository).catch(() => undefined);
  await syncPendingOperations(env).catch(() => undefined);
  await doJson(fleetStub(env), "/_do/op/outbox-prune", "POST", { keep_days: 7 }).catch(() => undefined);
  await resumeInterruptedLifecycles(env, ctx).catch(() => undefined);
  await flushAllBackendLogs(env, runners).catch(() => undefined);
}

async function flushAllBackendLogs(env: Env, runners: RunnerState[]): Promise<void> {
  const ready = runners.find(
    (runner) => runner.backend_url && ACTIVE_RUNNER_STATUSES.has(runner.status),
  );
  if (!ready?.backend_url) return;
  const headers = await controlHeaders(env, {
    act: "logs.flush",
    runnerId: ready.id,
    method: "POST",
    path: "/api/v1/infra/logs/flush",
    body: {},
  }).catch(() => undefined);
  if (!headers) return;
  await timedFetch(
    `${ready.backend_url.replace(/\/$/, "")}/api/v1/infra/logs/flush`,
    {
      method: "POST",
      headers,
      body: JSON.stringify({}),
    },
    15000,
  ).catch(() => undefined);
}

async function resumeInterruptedLifecycles(env: Env, ctx: ExecutionContext): Promise<void> {
  const state = await doJson<{
    ok: boolean;
    runners?: RunnerState[];
    leases?: Record<string, { expires_at?: number }>;
    operations?: Array<Record<string, unknown>>;
  }>(fleetStub(env), "/_do/state").catch(() => ({
    status: 0,
    data: { ok: false } as {
      ok: boolean;
      runners?: RunnerState[];
      leases?: Record<string, { expires_at?: number }>;
      operations?: Array<Record<string, unknown>>;
    },
  }));
  if (!state.data.ok) return;
  const now = Date.now();
  const leases = state.data.leases ?? {};
  const runners = state.data.runners ?? [];
  const operations = state.data.operations ?? [];
  const byRunner = new Map(runners.map((runner) => [runner.id, runner]));
  for (const raw of operations) {
    const operationId = String(raw.operation_id ?? "");
    const runnerId = String(raw.runner_id ?? "");
    const status = String(raw.status ?? "");
    if (!operationId || !runnerId || isTerminalStatus(status)) continue;
    if (!["provision", "start", "restart", "recover", "deploy"].includes(String(raw.operation_type ?? ""))) continue;
    const runner = byRunner.get(runnerId);
    if (!runner) continue;
    if (!PROVISIONING_STATUSES.has(runner.status)) continue;
    const activeLease = leases[`runner:${runnerId}`];
    if (activeLease && Number(activeLease.expires_at ?? 0) > now) continue;
    const action = runner.status === "PROVISIONING" ? "provision" : "start";
    await emitEvent(env, operationId, {
      event_type: "operation.resumed",
      stage: "recovery",
      action: "resume interrupted lifecycle operation",
      status: "running",
      message: `Resuming interrupted ${String(raw.operation_type)} operation after Worker restart/crash`,
    }).catch(() => undefined);
    ctx.waitUntil(
      runRunnerOperation(env, {
        runner_id: runnerId,
        operation_id: operationId,
        action,
        workspace_id: typeof raw.workspace_id === "string" ? raw.workspace_id : runner.workspace_id,
        user_id: typeof raw.actor_id === "string" ? raw.actor_id : runner.assigned_user_id,
        trigger: "resume",
        operation_type: typeof raw.operation_type === "string" ? raw.operation_type : action,
      }),
    );
  }
}

// ============================================================================
// Cron: due-work reconciliation
// ============================================================================

interface DueAutomation {
  id: string;
  workspace_id?: string;
  name?: string;
  next_run_at?: string;
  enabled?: boolean;
  recurrence?: unknown;
  timezone?: string;
}

function pickReadyRunner(runners: RunnerState[]): RunnerState | null {
  const ready = runners.filter(
    (runner) => runner.backend_url && ACTIVE_RUNNER_STATUSES.has(runner.status),
  );
  if (!ready.length) return null;
  const idle = ready.find((runner) => runner.status === "IDLE" || runner.status === "READY");
  return idle ?? ready[0];
}

async function ensureSchedulerBackend(env: Env, ctx: ExecutionContext): Promise<void> {
  const runners = await listRunnersFromDO(env);
  const ready = pickReadyRunner(runners);
  if (ready) return;

  // Prefer an existing runner (scheduler-scoped first) that can be started;
  // otherwise provision one dedicated scheduler runner.
  const candidates = [...runners].sort((a, b) => {
    const aScheduler = a.scope === "scheduler" ? 0 : 1;
    const bScheduler = b.scope === "scheduler" ? 0 : 1;
    return aScheduler - bScheduler;
  });
  const existing = candidates.find(
    (runner) => ["STOPPED", "UNHEALTHY", "FAILED", "NOT_CREATED"].includes(runner.status),
  );
  if (existing) {
    const operationId = `op-sched-${crypto.randomUUID()}`;
    const claim = await doJson<{
      ok: boolean;
      action?: string;
      runner?: RunnerState;
    }>(fleetStub(env), "/_do/runner/claim", "POST", {
      runner_id: existing.id,
      operation_id: operationId,
      lease_ttl_seconds: lifecycleTimeoutSeconds(env),
    });
    if (claim.data.ok && (claim.data.action === "provision" || claim.data.action === "start")) {
      const claimed = claim.data.runner ?? existing;
      const action = claim.data.action === "provision" ? "provision" : "start";
      await launchLifecycle(env, ctx, {
        runner_id: claimed.id,
        operation_id: operationId,
        action,
        workspace_id: claimed.workspace_id,
        user_id: claimed.assigned_user_id,
        trigger: "scheduler",
        operation_type: action,
        metadata: { reason: "scheduled automation due-work", scope: claimed.scope },
      });
      return;
    }
  }

  const operationId = `op-sched-${crypto.randomUUID()}`;
  const candidateRunnerId = `runner-scheduler-${crypto.randomUUID()}`;
  const claim = await doJson<{
    ok: boolean;
    action?: string;
    runner?: RunnerState;
    operation_id?: string;
  }>(fleetStub(env), "/_do/provision/claim", "POST", {
    scope: "scheduler",
    candidate_runner_id: candidateRunnerId,
    workspace_id: null,
    assigned_user_id: null,
    operation_id: operationId,
    lease_ttl_seconds: lifecycleTimeoutSeconds(env),
  });
  if (!claim.data.ok || !claim.data.runner) return;
  if (claim.data.action === "provision" || claim.data.action === "start") {
    const action = claim.data.action === "provision" ? "provision" : "start";
    await launchLifecycle(env, ctx, {
      runner_id: claim.data.runner.id,
      operation_id: claim.data.operation_id ?? operationId,
      action,
      workspace_id: null,
      user_id: null,
      trigger: "scheduler",
      operation_type: action,
      metadata: { reason: "scheduled automation due-work", scope: "scheduler" },
    });
  }
}

async function runDueWork(env: Env, ctx: ExecutionContext): Promise<void> {
  const stub = schedulerStub(env);
  const lease = await doJson<{ ok: boolean; error?: { code?: string } }>(
    stub,
    "/_do/acquire-scan-lease",
    "POST",
    { ttlSeconds: envInt(env, "SCHEDULER_SCAN_LEASE_SECONDS", 120), holder: "control-plane-cron" },
  );
  if (!lease.data.ok) return;
  let dispatched = 0;
  let failed = 0;
  let dueCount = 0;
  try {
    const runners = await listRunnersFromDO(env);
    const backendRunner = pickReadyRunner(runners);
    if (!backendRunner?.backend_url) {
      await doJson(stub, "/_do/set-due-count", "POST", { due_count: 0 }).catch(() => undefined);
      await ensureSchedulerBackend(env, ctx).catch(() => undefined);
      return;
    }
    const token = schedulerToken(env);
    if (!token) {
      await doJson(stub, "/_do/record-dispatch-result", "POST", { success: false }).catch(() => undefined);
      return;
    }
    const baseUrl = backendRunner.backend_url.replace(/\/$/, "");
    const dueResp = await timedFetch(`${baseUrl}/api/v1/automations/internal/scheduler/due`, {
      method: "GET",
      headers: {
        "X-Scheduler-Token": token,
        "Content-Type": "application/json",
      },
    }, 15000);
    if (!dueResp.ok) {
      await doJson(stub, "/_do/record-dispatch-result", "POST", { success: false }).catch(() => undefined);
      return;
    }
    const due = await dueResp.json().catch(() => []) as DueAutomation[];
    const dueList = Array.isArray(due) ? due : [];
    dueCount = dueList.length;
    await doJson(stub, "/_do/set-due-count", "POST", { due_count: dueCount }).catch(() => undefined);

    for (const automation of dueList.slice(0, 50)) {
      if (!automation?.id || !automation.next_run_at) continue;
      const scheduledAt = automation.next_run_at;
      const idempotencyKey = `${automation.id}:${scheduledAt}`;
      const claim = await doJson<{ ok: boolean }>(stub, "/_do/claim-dispatch", "POST", {
        automationId: automation.id,
        scheduledAt,
        ttlSeconds: 600,
      });
      if (!claim.data.ok) continue;
      let success = false;
      try {
        const response = await timedFetch(
          `${baseUrl}/api/v1/automations/internal/scheduler/execute`,
          {
            method: "POST",
            headers: {
              "X-Scheduler-Token": token,
              "Content-Type": "application/json",
            },
            body: JSON.stringify({
              automation_id: automation.id,
              idempotency_key: idempotencyKey,
              scheduled_at: scheduledAt,
            }),
          },
          Math.max(30_000, envInt(env, "SCHEDULER_EXECUTE_TIMEOUT_MS", 120_000)),
        );
        const body = await response.json().catch(() => ({})) as { ok?: boolean; status?: string };
        success = response.ok && body.ok !== false;
      } catch {
        success = false;
      }
      if (success) dispatched += 1;
      else failed += 1;
      await doJson(stub, "/_do/record-dispatch-result", "POST", { success }).catch(() => undefined);
    }
    if (dueList.length === 0) {
      await doJson(stub, "/_do/record-dispatch-result", "POST", { success: true }).catch(() => undefined);
    }
  } catch {
    failed += 1;
    await doJson(stub, "/_do/record-dispatch-result", "POST", { success: false }).catch(() => undefined);
  } finally {
    await doJson(stub, "/_do/release-scan-lease", "POST", {}).catch(() => undefined);
  }
  void dispatched;
  void failed;
  void dueCount;
}

// ============================================================================
// Worker entry point
// ============================================================================

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;
    const origin = request.headers.get("origin");

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders(origin, env) });
    }

    let response: Response;
    try {
      if (
        (pathname === "/health" || pathname === "/")
        || (pathname === "/api/v1/infra/health" && request.method === "GET")
      ) {
        response = jsonResponse({
          status: "ok",
          ok: true,
          service: "dhira-control",
          timestamp: nowIso(),
        });
      } else if (
        pathname === "/api/v1/infra/bootstrap"
        || pathname === "/api/v1/infra/bootstrap/revoke"
      ) {
        if (request.method !== "POST") {
          response = errorResponse("method_not_allowed", "Use POST for bootstrap", 405);
        } else if (pathname === "/api/v1/infra/bootstrap/revoke") {
          response = await handleBootstrapRevoke(request, env);
        } else {
          response = await handleBootstrap(request, env, ctx);
        }
      } else if (pathname === "/api/v1/infra/control/pubkey" && request.method === "GET") {
        // Public JWK for verifying manager->backend control assertions.
        response = await handleControlPubkey(env);
      } else if (pathname === "/api/v1/infra/runtime/enroll" && request.method === "POST") {
        // Codespace self-enrollment with built-in CODESPACE_NAME + GITHUB_TOKEN.
        response = await handleRuntimeEnroll(request, env);
      } else if (pathname === "/api/v1/infra/runtime/credentials" && request.method === "POST") {
        // Credential broker removed: application credentials live in GitHub
        // Codespaces Secrets, not Cloudflare. This endpoint is retired.
        response = errorResponse(
          "credential_broker_removed",
          "Application credentials are managed in GitHub Codespaces Secrets, not Cloudflare. The control plane does not broker credentials.",
          410,
        );
      } else if (pathname.startsWith("/api/v1/infra/")) {
        const admin = await authenticateAdmin(request, env);
        if (!admin.ok) {
          response = admin.response;
        } else {
          response = await handleAdminRequest(request, env, ctx, url, admin.identity.actor);
        }
      } else {
        response = errorResponse("not_found", "Not found", 404);
      }
    } catch (err) {
      response = errorResponse("internal_error", errorMessage(err), 500);
    }
    return withCors(response, origin, env);
  },

  async scheduled(
    controller: ScheduledController,
    env: Env,
    ctx: ExecutionContext,
  ): Promise<void> {
    const cron = controller?.cron ?? "";
    if (cron === "*/5 * * * *") {
      ctx.waitUntil(runHealthMaintenance(env, ctx));
      return;
    }
    if (cron === "* * * * *") {
      ctx.waitUntil(runDueWork(env, ctx));
      return;
    }
    // Unknown schedule (local tests/manual trigger): run both safely.
    ctx.waitUntil(Promise.all([
      runDueWork(env, ctx),
      runHealthMaintenance(env, ctx),
    ]).then(() => undefined));
  },
};
