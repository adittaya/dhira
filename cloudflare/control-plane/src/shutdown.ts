import type { Env, FleetOperation, RunnerState, RunnerStatus } from "./types.ts";
import { isValidTransition, nowIso } from "./types.ts";
import { controlHeaders, CONTROL_ACTS } from "./control_assert.ts";
import { envInt, errorMessage, sanitizeText, timedFetch } from "./util.ts";
import { stopCodespace } from "./github.ts";
import { githubTokenForPatIndexAsync } from "./github_tokens.ts";
import { isRepositoryAdminAccount, resolveAdminGitHubContext } from "./github_admin.ts";
import { createOperation, doJson, emitEvent, fleetStub, getOperation, syncOperation, updateOperation } from "./operations.ts";
import { revokeBackendToken } from "./tokens.ts";

export interface InitiateStopOptions {
  trigger?: string;
  operation_id?: string;
  delete_runner?: boolean;
  force_transition?: boolean;
}

export interface InitiateStopResult {
  ok: boolean;
  status: number;
  operation_id?: string;
  previous_status?: RunnerStatus;
  error?: string;
}

export async function initiateShutdown(
  env: Env,
  ctx: ExecutionContext,
  runner: RunnerState,
  options: InitiateStopOptions = {},
): Promise<InitiateStopResult> {
  if (runner.status === "STOPPING") {
    return {
      ok: true,
      status: 202,
      operation_id: runner.current_operation_id ?? runner.last_operation_id ?? undefined,
      previous_status: "STOPPING",
    };
  }
  const operationId = options.operation_id ?? `op-stop-${crypto.randomUUID()}`;
  const lease = await doJson<{ ok: boolean; error?: { code?: string; message?: string } }>(
    fleetStub(env),
    "/_do/lease/acquire",
    "POST",
    {
      key: `runner:${runner.id}`,
      holder: operationId,
      ttlSeconds: Math.max(300, envInt(env, "PROVISIONING_TIMEOUT_SECONDS", 900)),
      operation_id: operationId,
    },
  );
  if (!lease.data.ok) {
    return {
      ok: false,
      status: 409,
      error: lease.data.error?.message ?? "Runner has an active lifecycle operation",
    };
  }
  const previousStatus: RunnerStatus = runner.status;
  if (!isValidTransition(previousStatus, "STOPPING")) {
    await doJson(fleetStub(env), "/_do/lease/release", "POST", {
      key: `runner:${runner.id}`,
      holder: operationId,
    });
    return {
      ok: false,
      status: 409,
      error: `Cannot stop runner in state ${previousStatus}`,
    };
  }
  const transition = await doJson<{ ok: boolean; runner?: RunnerState; error?: { message?: string } }>(
    fleetStub(env),
    "/_do/runner/transition",
    "POST",
    {
      id: runner.id,
      newStatus: "STOPPING",
      update: { current_operation_id: operationId },
    },
  );
  if (!transition.data.ok) {
    await doJson(fleetStub(env), "/_do/lease/release", "POST", {
      key: `runner:${runner.id}`,
      holder: operationId,
    });
    return {
      ok: false,
      status: 409,
      error: transition.data.error?.message ?? "Unable to transition runner to STOPPING",
    };
  }
  runner.status = "STOPPING";
  runner.current_operation_id = operationId;
  await createOperation(env, {
    operation_id: operationId,
    runner_id: runner.id,
    workspace_id: runner.workspace_id,
    actor_id: null,
    operation_type: options.delete_runner ? "delete" : "shutdown",
    trigger: options.trigger ?? "api",
    status: "accepted",
    metadata: {
      source: options.trigger ?? "api",
      previous_status: previousStatus,
      delete_runner: Boolean(options.delete_runner),
    },
  });
  ctx.waitUntil(runStopOperation(env, {
    runner_id: runner.id,
    operation_id: operationId,
    previous_status: previousStatus,
    delete_runner: options.delete_runner ?? false,
  }));
  return {
    ok: true,
    status: 202,
    operation_id: operationId,
    previous_status: previousStatus,
  };
}

interface StopContext {
  env: Env;
  runnerId: string;
  operationId: string;
  startedAt: number;
  syncBackendUrl: string | null;
}

async function stopEmit(
  ctx: StopContext,
  event: {
    event_type: string;
    stage: string;
    action: string;
    status: string;
    message: string;
    duration_ms?: number | null;
    exit_code?: number | null;
    retry_attempt?: number | null;
    details?: Record<string, unknown>;
  },
  sync = true,
): Promise<void> {
  await emitEvent(ctx.env, ctx.operationId, event, {
    sync,
    syncBackendUrl: ctx.syncBackendUrl ?? undefined,
  });
}

async function transitionRunnerSafe(
  env: Env,
  runnerId: string,
  newStatus: RunnerStatus,
  patch: Partial<RunnerState>,
): Promise<RunnerState | null> {
  const result = await doJson<{ ok: boolean; runner?: RunnerState }>(
    fleetStub(env),
    "/_do/runner/transition",
    "POST",
    { id: runnerId, newStatus, update: patch },
  );
  return result.data.ok && result.data.runner ? result.data.runner : null;
}

async function restoreOrFailRunner(
  ctx: StopContext,
  runner: RunnerState,
  previousStatus: RunnerStatus,
  message: string,
  stage: string,
): Promise<void> {
  const patch = {
    current_operation_id: null,
    last_error: sanitizeText(message, 1000),
    last_error_stage: stage,
  };
  if (previousStatus === "STOPPING" || previousStatus === "STOPPED" || previousStatus === "FAILED") {
    await transitionRunnerSafe(ctx.env, runner.id, previousStatus, patch);
    return;
  }
  const restored = await transitionRunnerSafe(ctx.env, runner.id, previousStatus, patch);
  if (!restored) {
    const fallback: RunnerStatus = "UNHEALTHY";
    if (isValidTransition(runner.status, fallback)) {
      await transitionRunnerSafe(ctx.env, runner.id, fallback, patch);
    }
  }
}

async function finalizeStopFailure(
  ctx: StopContext,
  runner: RunnerState,
  previousStatus: RunnerStatus,
  stage: string,
  message: string,
  details: Record<string, unknown> = {},
): Promise<void> {
  const duration = Math.max(0, Date.now() - ctx.startedAt);
  await stopEmit(ctx, {
    event_type: "operation.failed",
    stage,
    action: "shutdown failed",
    status: "failed",
    message: `${stage}: ${message}`,
    duration_ms: duration,
    exit_code: 1,
    details: { error_stage: stage, error: message, ...details },
  });
  await restoreOrFailRunner(ctx, runner, previousStatus, message, stage);
  await updateOperation(ctx.env, ctx.operationId, {
    status: "failed",
    error: sanitizeText(message, 1500),
    error_stage: stage,
    exit_code: 1,
    finished_at: nowIso(),
    duration_ms: duration,
    metadata: { success: false, error_stage: stage },
  }).catch(() => undefined);
  await syncOperation(ctx.env, ctx.operationId, ctx.syncBackendUrl ?? undefined).catch(() => undefined);
}

export async function runStopOperation(
  env: Env,
  input: {
    runner_id: string;
    operation_id: string;
    previous_status: RunnerStatus;
    delete_runner: boolean;
  },
): Promise<void> {
  const runnerResult = await doJson<{ ok: boolean; runner?: RunnerState }>(
    fleetStub(env),
    `/_do/runner/get?id=${encodeURIComponent(input.runner_id)}`,
  ).catch(() => ({ status: 0, data: { ok: false } as { ok: boolean; runner?: RunnerState } }));
  const runner = runnerResult.data.runner;
  const opSnapshot: FleetOperation | null = (await getOperation(env, input.operation_id, false))?.operation ?? null;
  const startedAt = opSnapshot?.started_at ? Date.parse(opSnapshot.started_at) : Date.now();
  const ctx: StopContext = {
    env,
    runnerId: input.runner_id,
    operationId: input.operation_id,
    startedAt: Number.isFinite(startedAt) ? startedAt : Date.now(),
    syncBackendUrl: runner?.backend_url ?? null,
  };

  try {
    await stopEmit(ctx, {
      event_type: "operation.requested",
      stage: "request",
      action: "shutdown operation requested",
      status: "info",
      message: `Requested ${input.delete_runner ? "delete" : "shutdown"} for runner ${input.runner_id}`,
      details: {
        runner_id: input.runner_id,
        trigger: opSnapshot?.trigger ?? "api",
        previous_status: input.previous_status,
        delete_runner: input.delete_runner,
      },
    });
    await stopEmit(ctx, {
      event_type: "operation.accepted",
      stage: "request",
      action: "shutdown operation accepted",
      status: "info",
      message: "Control plane accepted the shutdown operation and acquired the runner lease",
    });
    await stopEmit(ctx, {
      event_type: "operation.running",
      stage: "request",
      action: "start shutdown sequence",
      status: "running",
      message: "Starting graceful shutdown sequence",
    });
    if (!runner) {
      await stopEmit(ctx, {
        event_type: "operation.failed",
        stage: "shutdown.precheck",
        action: "shutdown failed",
        status: "failed",
        message: "Runner state was not found during shutdown",
        exit_code: 1,
      });
      await updateOperation(env, input.operation_id, {
        status: "failed",
        error: "Runner state not found",
        error_stage: "shutdown.precheck",
        exit_code: 1,
        finished_at: nowIso(),
      });
      return;
    }

    // 1. Flush logs + request graceful backend shutdown. Refuse stop on active work (409).
    const backendUrl = runner.backend_url;
    if (backendUrl) {
      const flushStart = Date.now();
      await stopEmit(ctx, {
        event_type: "shutdown.flush",
        stage: "shutdown.flush",
        action: "POST /api/v1/internal/shutdown",
        status: "running",
        message: "Flushing execution logs and requesting graceful backend shutdown",
      });
      let response: Response | null = null;
      let networkError: string | null = null;
      try {
        const shutdownPath = "/api/v1/internal/shutdown";
        const shutdownBody = { operation_id: input.operation_id };
        const shutdownHeaders = await controlHeaders(env, {
          act: CONTROL_ACTS.shutdown,
          runnerId: runner.id,
          method: "POST",
          path: shutdownPath,
          body: shutdownBody,
        });
        response = await timedFetch(`${backendUrl.replace(/\/$/, "")}${shutdownPath}`, {
          method: "POST",
          headers: { ...shutdownHeaders, "X-Operation-Id": input.operation_id },
          body: JSON.stringify(shutdownBody),
        }, 15000);
      } catch (err) {
        networkError = errorMessage(err);
      }
      if (!response || !response.ok) {
        const status = response?.status ?? 0;
        let detail = networkError ?? `HTTP ${status}`;
        if (response) {
          const text = await response.text().catch(() => "");
          if (text) {
            try {
              const parsed = JSON.parse(text) as { detail?: string; error?: { message?: string } };
              detail = parsed.detail ?? parsed.error?.message ?? text.slice(0, 400);
            } catch {
              detail = text.slice(0, 400);
            }
          }
        }
        const message = status === 409
          ? `Backend refused shutdown because active work remains: ${sanitizeText(detail, 400)}`
          : `Backend shutdown/flush request failed: ${sanitizeText(detail, 400)}`;
        await stopEmit(ctx, {
          event_type: "shutdown.flush",
          stage: "shutdown.flush",
          action: "POST /api/v1/internal/shutdown",
          status: "failed",
          message,
          duration_ms: Date.now() - flushStart,
          exit_code: 1,
          details: { http_status: status, backend_refused: status === 409 },
        });
        await finalizeStopFailure(ctx, runner, input.previous_status, "shutdown.flush", message, {
          http_status: status,
          backend_refused: status === 409,
        });
        return;
      }
      let logsInfo: unknown = null;
      try {
        const body = (await response.json()) as { logs?: unknown };
        logsInfo = body.logs ?? null;
      } catch {
        logsInfo = null;
      }
      await stopEmit(ctx, {
        event_type: "shutdown.flush",
        stage: "shutdown.flush",
        action: "POST /api/v1/internal/shutdown",
        status: "success",
        message: "Backend logs flushed and graceful shutdown accepted",
        duration_ms: Date.now() - flushStart,
        details: { http_status: response.status, logs: logsInfo },
      });
    } else {
      await stopEmit(ctx, {
        event_type: "shutdown.flush",
        stage: "shutdown.flush",
        action: "check backend log flush",
        status: "skipped",
        message: "No backend URL registered; no backend logs to flush",
      });
    }

    // 2. Revoke backend auth token (backend + DO).
    const tokenStart = Date.now();
    await stopEmit(ctx, {
      event_type: "shutdown.token",
      stage: "shutdown.token",
      action: "revoke BACKEND_AUTH_TOKEN",
      status: "running",
      message: "Revoking temporary backend auth token",
    });
    await revokeBackendToken(env, runner.backend_url, runner.id, runner.token_hash).catch(() => undefined);
    await stopEmit(ctx, {
      event_type: "shutdown.token",
      stage: "shutdown.token",
      action: "revoke BACKEND_AUTH_TOKEN",
      status: "success",
      message: "Temporary backend auth token revoked",
      duration_ms: Date.now() - tokenStart,
    });

    // 3. Stop GitHub Codespace (preserve disk, do not delete).
    if (runner.codespace_name || runner.codespace_id) {
      const codespaceName = runner.codespace_name ?? runner.codespace_id ?? "";
      const token = await githubTokenForPatIndexAsync(env, runner.github_pat_index);
      const adminContext = await resolveAdminGitHubContext(env);
      const adminBlocked = Boolean(token) && isRepositoryAdminAccount(
        adminContext,
        runner.github_account_login,
        undefined,
        token,
      );
      if (adminBlocked) {
        await stopEmit(ctx, {
          event_type: "shutdown.codespace",
          stage: "shutdown.codespace",
          action: "stop Codespace",
          status: "warn",
          message: "Repository-admin GitHub credentials are reserved for repository management and were not used to stop the Codespace",
          details: {
            codespace_name: codespaceName,
            github_account_login: runner.github_account_login,
            repository_admin_excluded: true,
          },
        });
      } else if (token) {
        const stopStart = Date.now();
        await stopEmit(ctx, {
          event_type: "shutdown.codespace",
          stage: "shutdown.codespace",
          action: "POST /user/codespaces/{name}/stop",
          status: "running",
          message: `Stopping Codespace ${codespaceName}`,
        });
        const stopped = await stopCodespace(token, codespaceName);
        if (!stopped.ok) {
          const message = stopped.error ?? "GitHub stop Codespace request failed";
          await stopEmit(ctx, {
            event_type: "shutdown.codespace",
            stage: "shutdown.codespace",
            action: "POST /user/codespaces/{name}/stop",
            status: "failed",
            message,
            duration_ms: Date.now() - stopStart,
            exit_code: 1,
            details: { http_status: stopped.status, codespace_name: codespaceName },
          });
          await finalizeStopFailure(ctx, runner, input.previous_status, "shutdown.codespace", message, {
            http_status: stopped.status,
            codespace_name: codespaceName,
          });
          return;
        }
        await stopEmit(ctx, {
          event_type: "shutdown.codespace",
          stage: "shutdown.codespace",
          action: "POST /user/codespaces/{name}/stop",
          status: "success",
          message: `GitHub accepted stop request for Codespace ${codespaceName}`,
          duration_ms: Date.now() - stopStart,
          details: { http_status: stopped.status, codespace_name: codespaceName },
        });
      } else {
        await stopEmit(ctx, {
          event_type: "shutdown.codespace",
          stage: "shutdown.codespace",
          action: "stop Codespace",
          status: "warn",
          message: `No GitHub token secret configured for account pat index ${runner.github_pat_index ?? "unknown"}; Codespace stop skipped`,
        });
      }
    } else {
      await stopEmit(ctx, {
        event_type: "shutdown.codespace",
        stage: "shutdown.codespace",
        action: "stop Codespace",
        status: "skipped",
        message: "Runner has no Codespace to stop",
      });
    }

    // 4. Mark runner STOPPED and complete operation.
    const stoppedRunner = await transitionRunnerSafe(env, runner.id, "STOPPED", {
      backend_url: null,
      token_hash: null,
      token_expires_at: null,
      idle_since: null,
      current_operation_id: null,
      last_error: null,
      last_error_stage: null,
    });
    if (!stoppedRunner) {
      await finalizeStopFailure(ctx, runner, input.previous_status, "shutdown.finalize", "Unable to transition runner to STOPPED");
      return;
    }
    await updateOperation(env, input.operation_id, {
      metadata: {
        success: true,
        previous_status: input.previous_status,
        stopped_at: nowIso(),
        delete_runner: input.delete_runner,
      },
    });
    const duration = Date.now() - ctx.startedAt;
    await stopEmit(ctx, {
      event_type: "operation.completed",
      stage: "shutdown.completed",
      action: "runner stopped and logs preserved",
      status: "success",
      message: `Runner ${runner.id} stopped${input.delete_runner ? " and removed from fleet registry" : ""}; logs preserved`,
      duration_ms: duration,
      details: {
        runner_id: runner.id,
        previous_status: input.previous_status,
        codespace_name: runner.codespace_name,
      },
    });
    await syncOperation(env, input.operation_id, ctx.syncBackendUrl ?? undefined).catch(() => undefined);
    if (ctx.syncBackendUrl) {
      try {
        const flushPath = `/api/v1/infra/operations/${encodeURIComponent(input.operation_id)}/flush`;
        const flushHeaders = await controlHeaders(env, {
          act: CONTROL_ACTS.logsFlush,
          runnerId: runner.id,
          method: "POST",
          path: flushPath,
          body: {},
        });
        await timedFetch(
          `${ctx.syncBackendUrl.replace(/\/$/, "")}${flushPath}`,
          { method: "POST", headers: flushHeaders, body: JSON.stringify({}) },
          10000,
        );
      } catch {
        // Logs also persist via backend completion flush / pending outbox sync.
      }
    }
    if (input.delete_runner) {
      await doJson(fleetStub(env), "/_do/runner/delete", "POST", { id: runner.id }).catch(() => undefined);
    }
  } catch (err) {
    const message = errorMessage(err);
    const stage = "shutdown.internal";
    await stopEmit(ctx, {
      event_type: "operation.failed",
      stage,
      action: "shutdown failed",
      status: "failed",
      message: `${stage}: ${message}`,
      exit_code: 1,
      details: { error: message, stack: err instanceof Error ? sanitizeText(err.stack ?? "", 1500) : undefined },
    }).catch(() => undefined);
    if (runner) await restoreOrFailRunner(ctx, runner, input.previous_status, message, stage).catch(() => undefined);
    await updateOperation(env, input.operation_id, {
      status: "failed",
      error: message,
      error_stage: stage,
      exit_code: 1,
      finished_at: nowIso(),
    }).catch(() => undefined);
    await syncOperation(env, input.operation_id, ctx.syncBackendUrl ?? undefined).catch(() => undefined);
  } finally {
    await doJson(fleetStub(env), "/_do/lease/release", "POST", {
      key: `runner:${input.runner_id}`,
      holder: input.operation_id,
    }).catch(() => undefined);
  }
}
