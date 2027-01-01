import type { Env, GitHubAccount, RunnerState, RunnerStatus } from "./types.ts";
import { isValidTransition, nowIso } from "./types.ts";
import { controlHeaders, CONTROL_ACTS } from "./control_assert.ts";
import {
  envInt,
  envStr,
  errorMessage,
  generateToken,
  sanitizeText,
  sanitizeValue,
  sha256Hex,
  sleep,
  StageError,
  timedFetch,
} from "./util.ts";
import {
  createCodespace,
  deleteCodespace,
  discoverForwardedUrl,
  getCodespace,
  isCodespaceAvailable,
  isCodespaceFailed,
  isCodespaceStopped,
  listCodespaces,
  startCodespace,
  stopCodespace,
  type GitHubCodespace,
  type GitHubRepository,
} from "./github.ts";
import { githubTokenForPatIndexAsync } from "./github_tokens.ts";
import {
  ensureDeployRepositoryAccess,
  isRepositoryAdminAccount,
  resolveAdminGitHubContext,
  resolveRepository,
} from "./github_admin.ts";
import {
  refreshGitHubAccounts,
  releaseAccountReservation,
  recordProvisioning,
  selectAccount,
} from "./accounts.ts";
import {
  createOperation,
  doJson,
  emitEvent,
  fleetStub,
  getOperation,
  importSetupScriptEvents,
  listRunnersFromDO,
  syncOperation,
  updateOperation,
  flushOperationLog,
} from "./operations.ts";
import {
  activateBackendTokenOnBackend,
  defaultTokenTtlSeconds,
  revokeBackendToken,
  revokeRunnerTokens,
  storeTokenSession,
} from "./tokens.ts";

export interface LifecycleParams {
  runner_id: string;
  operation_id: string;
  action: "provision" | "start";
  workspace_id?: string | null;
  user_id?: string | null;
  trigger?: string;
  operation_type?: string;
}

interface Ctx {
  env: Env;
  runnerId: string;
  operationId: string;
  operationType: string;
  trigger: string;
  workspaceId: string | null;
  userId: string | null;
  startedAtMs: number;
  timeoutMs: number;
  backendUrl: string | null;
  syncBackendUrl: string | null;
  repository: string;
  accountReserved: boolean;
  accountLogin: string | null;
  tokenIssued: boolean;
}

const PROGRESS_ORDER: Record<string, number> = {
  PROVISIONING: 1,
  STARTING: 2,
  DEPLOYING: 3,
  VERIFYING: 4,
  READY: 5,
};
const PROGRESS_NAMES: RunnerStatus[] = ["PROVISIONING", "STARTING", "DEPLOYING", "VERIFYING", "READY"];

async function emit(
  ctx: Ctx,
  event: {
    event_id?: string;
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
  options: { sync?: boolean } = {},
): Promise<Record<string, unknown> | null> {
  return await emitEvent(ctx.env, ctx.operationId, event, {
    sync: options.sync !== false,
    syncBackendUrl: ctx.syncBackendUrl,
  });
}

async function transitionRunner(
  ctx: Ctx,
  runner: RunnerState,
  newStatus: RunnerStatus,
  patch?: Partial<RunnerState>,
): Promise<RunnerState> {
  if (newStatus !== runner.status && !isValidTransition(runner.status, newStatus)) {
    throw new StageError(
      "runner.transition",
      `Invalid runner transition ${runner.status} -> ${newStatus}`,
    );
  }
  const result = await doJson<{ ok: boolean; runner?: RunnerState; error?: { message?: string } }>(
    fleetStub(ctx.env),
    "/_do/runner/transition",
    "POST",
    { id: runner.id, newStatus, update: patch ?? {} },
  );
  if (!result.data.ok || !result.data.runner) {
    throw new StageError(
      "runner.transition",
      `Runner transition ${runner.status} -> ${newStatus} failed: ${result.data.error?.message ?? `HTTP ${result.status}`}`,
    );
  }
  Object.assign(runner, result.data.runner);
  return runner;
}

async function moveRunnerTo(
  ctx: Ctx,
  runner: RunnerState,
  target: RunnerStatus,
  finalPatch?: Partial<RunnerState>,
): Promise<RunnerState> {
  if (runner.status === target) {
    if (finalPatch) await transitionRunner(ctx, runner, target, finalPatch);
    return runner;
  }
  let guard = 0;
  while (runner.status !== target && guard < 8) {
    guard += 1;
    const current = runner.status;
    const currentRank = PROGRESS_ORDER[current];
    const targetRank = PROGRESS_ORDER[target];
    let next: RunnerStatus;
    if (currentRank && targetRank) {
      if (currentRank > targetRank) {
        if (finalPatch) await transitionRunner(ctx, runner, current, finalPatch);
        return runner;
      }
      next = PROGRESS_NAMES[currentRank];
    } else if (current === "NOT_CREATED" || current === "FAILED") {
      next = "PROVISIONING";
    } else if (current === "STOPPED" || current === "UNHEALTHY") {
      if (target === "PROVISIONING") next = "PROVISIONING";
      else next = "STARTING";
    } else if (current === "READY" || current === "IDLE" || current === "BUSY") {
      if (target === "READY") {
        if (finalPatch) await transitionRunner(ctx, runner, current, finalPatch);
        return runner;
      }
      throw new StageError("runner.transition", `Cannot move ${current} runner to ${target}`);
    } else {
      throw new StageError("runner.transition", `Cannot move ${current} runner to ${target}`);
    }
    const isLast = next === target || (targetRank !== undefined && PROGRESS_ORDER[next] !== undefined && PROGRESS_ORDER[next] >= targetRank);
    await transitionRunner(ctx, runner, next, isLast ? finalPatch : undefined);
  }
  if (runner.status !== target) {
    throw new StageError("runner.transition", `Unable to reach runner state ${target} from ${runner.status}`);
  }
  return runner;
}

async function patchRunner(
  ctx: Ctx,
  runner: RunnerState,
  patch: Partial<RunnerState>,
): Promise<RunnerState> {
  return await transitionRunner(ctx, runner, runner.status, patch);
}

async function getRunner(env: Env, runnerId: string): Promise<RunnerState | null> {
  try {
    const result = await doJson<{ ok: boolean; runner?: RunnerState }>(
      fleetStub(env),
      `/_do/runner/get?id=${encodeURIComponent(runnerId)}`,
    );
    return result.data.ok && result.data.runner ? result.data.runner : null;
  } catch {
    return null;
  }
}

async function releaseLease(env: Env, runnerId: string, operationId: string): Promise<void> {
  try {
    await doJson(fleetStub(env), "/_do/lease/release", "POST", {
      key: `runner:${runnerId}`,
      holder: operationId,
    });
  } catch {
    // Lease expires automatically if release fails.
  }
}

interface ProbeResult {
  ok: boolean;
  status: number;
  error: string | null;
}

async function probe(url: string, timeoutMs: number): Promise<ProbeResult> {
  try {
    const response = await timedFetch(url, { method: "GET" }, timeoutMs);
    if (response.ok) return { ok: true, status: response.status, error: null };
    const body = await response.text().catch(() => "");
    return {
      ok: false,
      status: response.status,
      error: sanitizeText(`HTTP ${response.status}${body ? `: ${body.slice(0, 200)}` : ""}`, 400),
    };
  } catch (err) {
    return { ok: false, status: 0, error: errorMessage(err) };
  }
}

function pollTimeoutMs(ctx: Ctx): number {
  return Math.max(60_000, ctx.timeoutMs);
}

async function waitForCodespaceAvailable(
  ctx: Ctx,
  token: string,
  runner: RunnerState,
  initial: GitHubCodespace,
): Promise<GitHubCodespace> {
  if (isCodespaceAvailable(initial.state)) return initial;
  const pollMs = Math.max(50, envInt(ctx.env, "CODESPACE_POLL_INTERVAL_MS", 5000));
  const deadline = Date.now() + pollTimeoutMs(ctx);
  const startedAt = Date.now();
  let lastState = initial.state;
  let lastError: string | null = null;
  let attempt = 0;

  await emit(ctx, {
    event_type: "codespace.poll",
    stage: "codespace.poll",
    action: "wait for Codespace to become available",
    status: "running",
    message: `Waiting for Codespace ${runner.codespace_name ?? initial.name} (state: ${initial.state})`,
    details: { codespace_state: initial.state },
  });
  while (Date.now() < deadline) {
    attempt += 1;
    if (attempt > 1) await sleep(Math.min(pollMs, Math.max(0, deadline - Date.now())));
    if (Date.now() >= deadline) break;
    const result = await getCodespace(token, initial.name);
    if (!result.ok || !result.data) {
      lastError = result.error ?? "Codespace lookup failed";
      await emit(ctx, {
        event_type: "codespace.poll.retry",
        stage: "codespace.poll",
        action: "GET /user/codespaces/{name}",
        status: "retrying",
        message: `Codespace poll attempt ${attempt} failed: ${lastError}`,
        retry_attempt: attempt,
        details: { http_status: result.status },
      });
      continue;
    }
    const codespace = result.data;
    if (isCodespaceAvailable(codespace.state)) {
      await patchRunner(ctx, runner, {
        codespace_id: codespace.id,
        codespace_name: codespace.name,
      });
      await emit(ctx, {
        event_type: "codespace.poll",
        stage: "codespace.poll",
        action: "wait for Codespace to become available",
        status: "success",
        message: `Codespace ${codespace.name} is available`,
        duration_ms: Date.now() - startedAt,
        details: { codespace_state: codespace.state },
      });
      return codespace;
    }
    if (isCodespaceFailed(codespace.state)) {
      const message = `Codespace ${codespace.name} entered failed state: ${codespace.state}`;
      await emit(ctx, {
        event_type: "codespace.poll",
        stage: "codespace.poll",
        action: "wait for Codespace to become available",
        status: "failed",
        message,
        duration_ms: Date.now() - startedAt,
        details: { codespace_state: codespace.state },
      });
      throw new StageError("codespace.poll", message, { exitCode: 1 });
    }
    if (codespace.state !== lastState) {
      lastState = codespace.state;
      await emit(ctx, {
        event_type: "codespace.state",
        stage: "codespace.poll",
        action: "observe Codespace state change",
        status: "info",
        message: `Codespace ${codespace.name} state is ${codespace.state}`,
        details: { codespace_state: codespace.state },
      });
    } else if (attempt % 3 === 0) {
      await emit(ctx, {
        event_type: "codespace.poll.retry",
        stage: "codespace.poll",
        action: "wait for Codespace to become available",
        status: "retrying",
        message: `Codespace still in state ${codespace.state} (attempt ${attempt})`,
        retry_attempt: attempt,
        details: { codespace_state: codespace.state },
      });
    }
  }
  const message = `Codespace did not become available within ${Math.round(pollTimeoutMs(ctx) / 1000)}s${lastError ? `: ${lastError}` : ` (state: ${lastState})`}`;
  await emit(ctx, {
    event_type: "codespace.poll",
    stage: "codespace.poll",
    action: "wait for Codespace to become available",
    status: "failed",
    message,
    duration_ms: Date.now() - startedAt,
    exit_code: 1,
    details: { codespace_state: lastState },
  });
  throw new StageError("codespace.poll", message, { exitCode: 1 });
}

async function startExistingCodespace(
  ctx: Ctx,
  token: string,
  runner: RunnerState,
  codespace: GitHubCodespace,
): Promise<GitHubCodespace> {
  const startedAt = Date.now();
  await emit(ctx, {
    event_type: "codespace.start",
    stage: "codespace.start",
    action: "POST /user/codespaces/{name}/start",
    status: "running",
    message: `Starting Codespace ${codespace.name}`,
  });
  const result = await startCodespace(token, codespace.name);
  if (!result.ok) {
    const check = await getCodespace(token, codespace.name);
    if (check.ok && check.data && !isCodespaceFailed(check.data.state) && !isCodespaceStopped(check.data.state)) {
      await emit(ctx, {
        event_type: "codespace.start",
        stage: "codespace.start",
        action: "POST /user/codespaces/{name}/start",
        status: "success",
        message: `Codespace ${codespace.name} is already starting or available (state: ${check.data.state})`,
        duration_ms: Date.now() - startedAt,
        details: { codespace_state: check.data.state },
      });
      return check.data;
    }
    await emit(ctx, {
      event_type: "codespace.start",
      stage: "codespace.start",
      action: "POST /user/codespaces/{name}/start",
      status: "failed",
      message: result.error ?? "GitHub start Codespace request failed",
      duration_ms: Date.now() - startedAt,
      exit_code: 1,
      details: { http_status: result.status },
    });
    throw new StageError("codespace.start", result.error ?? "GitHub start Codespace request failed", {
      exitCode: 1,
      details: { http_status: result.status },
    });
  }
  await emit(ctx, {
    event_type: "codespace.start",
    stage: "codespace.start",
    action: "POST /user/codespaces/{name}/start",
    status: "success",
    message: `GitHub accepted start request for Codespace ${codespace.name}`,
    duration_ms: Date.now() - startedAt,
  });
  return { ...codespace, state: "Starting" };
}

async function restartUnhealthyCodespace(
  ctx: Ctx,
  token: string,
  runner: RunnerState,
  codespace: GitHubCodespace,
): Promise<GitHubCodespace> {
  const startedAt = Date.now();
  await emit(ctx, {
    event_type: "recovery.started",
    stage: "recovery",
    action: "restart unhealthy Codespace",
    status: "running",
    message: `Recovering unhealthy Codespace ${codespace.name}: stopping before restart`,
  }, { sync: true });
  const stopResult = await stopCodespace(token, codespace.name);
  if (!stopResult.ok) {
    await emit(ctx, {
      event_type: "recovery.retry",
      stage: "recovery",
      action: "POST /user/codespaces/{name}/stop",
      status: "retrying",
      message: `Stop request returned ${stopResult.error ?? "error"}; will still attempt restart`,
      details: { http_status: stopResult.status },
    });
  }
  const pollMs = Math.max(100, envInt(ctx.env, "CODESPACE_POLL_INTERVAL_MS", 5000));
  const deadline = Date.now() + Math.min(pollTimeoutMs(ctx), 180_000);
  let latest: GitHubCodespace = codespace;
  while (Date.now() < deadline) {
    await sleep(pollMs);
    const check = await getCodespace(token, codespace.name);
    if (!check.ok || !check.data) continue;
    latest = check.data;
    if (isCodespaceStopped(latest.state)) break;
    if (isCodespaceAvailable(latest.state)) {
      // Stop may be asynchronous/ignored; request start to ensure lifecycle runs.
      break;
    }
  }
  const restart = await startExistingCodespace(ctx, token, runner, latest);
  await emit(ctx, {
    event_type: "recovery.completed",
    stage: "recovery",
    action: "restart unhealthy Codespace",
    status: "success",
    message: `Restarted Codespace ${codespace.name}`,
    duration_ms: Date.now() - startedAt,
  });
  return restart;
}

function usableAccount(account: GitHubAccount | undefined): account is GitHubAccount {
  return Boolean(
    account
    && account.authorization_status === "authorized"
    && (account.eligibility === "eligible" || account.eligibility === "unknown"),
  );
}

async function chooseAccount(
  ctx: Ctx,
  runner: RunnerState,
  accounts: GitHubAccount[],
): Promise<{ account: GitHubAccount; token: string }> {
  const adminContext = await resolveAdminGitHubContext(ctx.env);
  const existing = runner.github_account_login
    ? accounts.find((item) => item.login === runner.github_account_login)
    : undefined;
  if (
    usableAccount(existing)
    && !isRepositoryAdminAccount(adminContext, existing.login, existing.role)
  ) {
    const token = await githubTokenForPatIndexAsync(ctx.env, existing.pat_index)
      ?? await githubTokenForPatIndexAsync(ctx.env, runner.github_pat_index);
    if (token && !isRepositoryAdminAccount(adminContext, existing.login, existing.role, token)) {
      await emit(ctx, {
        event_type: "account.selection",
        stage: "account.selection",
        action: "reuse authorized GitHub account",
        status: "success",
        message: `Using authorized GitHub account ${existing.login}`,
        details: { github_account_login: existing.login, pat_index: existing.pat_index },
      });
      return { account: existing, token };
    }
  }
  if (runner.codespace_id && runner.github_account_login) {
    throw new StageError(
      "account.validation",
      `GitHub account ${runner.github_account_login} is not authorized/eligible for its existing Codespace`,
    );
  }
  if (runner.github_account_login) {
    // Release stale reservation before selecting another account.
    await releaseAccountReservation(ctx.env, runner.github_account_login);
  }
  const t0 = Date.now();
  await emit(ctx, {
    event_type: "account.selection",
    stage: "account.selection",
    action: "select eligible GitHub account",
    status: "running",
    message: "Selecting an authorized GitHub account for provisioning",
  });
  const adminLogin = adminContext.record?.login;
  const account = await selectAccount(ctx.env, {
    reserve: true,
    exclude_logins: adminLogin ? [adminLogin] : [],
  });
  if (!account) {
    await emit(ctx, {
      event_type: "account.selection",
      stage: "account.selection",
      action: "select eligible GitHub account",
      status: "failed",
      message: "No eligible GitHub account with available runner capacity",
      duration_ms: Date.now() - t0,
      exit_code: 1,
    });
    throw new StageError("account.selection", "No eligible GitHub account available", { exitCode: 1 });
  }
  ctx.accountReserved = true;
  ctx.accountLogin = account.login;
  await patchRunner(ctx, runner, {
    github_account_login: account.login,
    github_pat_index: account.pat_index,
  });
  const token = await githubTokenForPatIndexAsync(ctx.env, account.pat_index);
  if (!token) {
    await releaseAccountReservation(ctx.env, account.login);
    ctx.accountReserved = false;
    throw new StageError("account.selection", `GitHub token secret is missing for ${account.login}`);
  }
  if (isRepositoryAdminAccount(adminContext, account.login, account.role, token)) {
    await releaseAccountReservation(ctx.env, account.login);
    ctx.accountReserved = false;
    ctx.accountLogin = null;
    const reason = "Admin GitHub account is reserved for repository management and cannot deploy Codespaces";
    await emit(ctx, {
      event_type: "account.selection",
      stage: "account.selection",
      action: "reject repository-admin account",
      status: "failed",
      message: reason,
      duration_ms: Date.now() - t0,
      exit_code: 1,
      details: { github_account_login: account.login, pat_index: account.pat_index },
    });
    throw new StageError("account.selection", reason, { exitCode: 1 });
  }
  await emit(ctx, {
    event_type: "account.selection",
    stage: "account.selection",
    action: "select eligible GitHub account",
    status: "success",
    message: `Selected GitHub account ${account.login}`,
    duration_ms: Date.now() - t0,
    details: { github_account_login: account.login, pat_index: account.pat_index, runner_allocation: account.runner_allocation },
  });
  return { account, token };
}

interface CodespaceSelection {
  codespace: GitHubCodespace;
  reused: boolean;
}

async function discoverOrCreateCodespace(
  ctx: Ctx,
  runner: RunnerState,
  token: string,
): Promise<CodespaceSelection> {
  const repo = ctx.repository;
  const t0 = Date.now();
  await emit(ctx, {
    event_type: "codespace.discovery",
    stage: "codespace.discovery",
    action: "list authorized Codespaces inventory",
    status: "running",
    message: "Inspecting existing GitHub Codespaces for reuse",
  });
  const inventory = await listCodespaces(token);
  if (!inventory.ok || !inventory.data) {
    await emit(ctx, {
      event_type: "codespace.discovery",
      stage: "codespace.discovery",
      action: "list authorized Codespaces inventory",
      status: "failed",
      message: inventory.error ?? "Unable to list GitHub Codespaces",
      duration_ms: Date.now() - t0,
      exit_code: 1,
      details: { http_status: inventory.status },
    });
    throw new StageError("codespace.discovery", inventory.error ?? "Unable to list GitHub Codespaces", {
      exitCode: 1,
      details: { http_status: inventory.status },
    });
  }
  const runners = await listRunnersFromDO(ctx.env);
  const claimed = new Set(
    runners
      .filter((item) => item.id !== runner.id && item.codespace_name)
      .map((item) => item.codespace_name as string),
  );
  const repoItems = inventory.data.filter((item) => !item.repository || item.repository === repo);
  const reusable = repoItems.filter((item) => !claimed.has(item.name));
  const active = reusable.find((item) => isCodespaceAvailable(item.state));
  const stopped = reusable.find((item) => isCodespaceStopped(item.state));
  const transitional = reusable.find((item) =>
    !isCodespaceAvailable(item.state) && !isCodespaceStopped(item.state) && !isCodespaceFailed(item.state),
  );
  const candidate = active ?? stopped ?? transitional;
  await emit(ctx, {
    event_type: "codespace.discovery",
    stage: "codespace.discovery",
    action: "list authorized Codespaces inventory",
    status: "success",
    message: `Found ${inventory.data.length} Codespace(s); ${reusable.length} reusable for ${repo}`,
    duration_ms: Date.now() - t0,
    details: {
      total_codespaces: inventory.data.length,
      repo_codespaces: repoItems.length,
      reusable_codespaces: reusable.length,
      claimed_codespaces_excluded: claimed.size,
    },
  });

  if (candidate) {
    await patchRunner(ctx, runner, {
      codespace_id: candidate.id,
      codespace_name: candidate.name,
    });
    await emit(ctx, {
      event_type: "codespace.reuse",
      stage: "codespace.reuse",
      action: "reuse existing Codespace",
      status: "success",
      message: `Reusing Codespace ${candidate.name} (state: ${candidate.state})`,
      details: { codespace_name: candidate.name, codespace_state: candidate.state },
    });
    let current = candidate;
    if (isCodespaceStopped(current.state)) {
      current = await startExistingCodespace(ctx, token, runner, current);
    }
    return { codespace: current, reused: true };
  }

  const createStart = Date.now();
  await emit(ctx, {
    event_type: "codespace.create",
    stage: "codespace.create",
    action: "POST /user/codespaces",
    status: "running",
    message: `Creating new Codespace for ${repo}`,
  });
  const machine = envStr(ctx.env, "GITHUB_CODESPACE_MACHINE", "basicLinux32gb");
  const created = await createCodespace(token, ctx.env, repo);
  if (!created.ok || !created.data) {
    await emit(ctx, {
      event_type: "codespace.create",
      stage: "codespace.create",
      action: "POST /user/codespaces",
      status: "failed",
      message: created.error ?? "GitHub Codespace creation failed",
      duration_ms: Date.now() - createStart,
      exit_code: 1,
      details: { http_status: created.status, machine },
    });
    throw new StageError("codespace.create", created.error ?? "GitHub Codespace creation failed", {
      exitCode: 1,
      details: { http_status: created.status, machine },
    });
  }
  const codespace = created.data;
  await patchRunner(ctx, runner, {
    codespace_id: codespace.id,
    codespace_name: codespace.name,
  });
  await emit(ctx, {
    event_type: "codespace.create",
    stage: "codespace.create",
    action: "POST /user/codespaces",
    status: "success",
    message: `Created Codespace ${codespace.name} using machine ${machine}`,
    duration_ms: Date.now() - createStart,
    details: { codespace_name: codespace.name, machine, initial_state: codespace.state },
  });
  return { codespace, reused: false };
}

async function verifyRepositoryAccess(
  ctx: Ctx,
  account: GitHubAccount,
  token: string,
): Promise<GitHubRepository> {
  const repository = ctx.repository;
  const startedAt = Date.now();
  await emit(ctx, {
    event_type: "repository.verification",
    stage: "repository.verification",
    action: "verify configured GitHub repository is accessible",
    status: "running",
    message: `Verifying repository ${repository} for GitHub account ${account.login}`,
    details: { repository, github_account_login: account.login },
  });
  const adminContext = await resolveAdminGitHubContext(ctx.env);
  const access = await ensureDeployRepositoryAccess(
    ctx.env,
    token,
    account.login,
    repository,
    adminContext,
  );
  const result = access.result;
  if (!result.ok || !result.data) {
    const message = result.status === 404
      ? `Repository ${repository} does not exist or is not accessible by GitHub account ${account.login}. Create the repository and grant access before provisioning.`
      : result.status === 403
        ? `GitHub account ${account.login} does not have permission to access repository ${repository} (HTTP 403). Grant repository access before provisioning.`
        : result.error ?? `Repository ${repository} lookup failed`;
    await emit(ctx, {
      event_type: "repository.verification",
      stage: "repository.verification",
      action: "verify configured GitHub repository is accessible",
      status: "failed",
      message,
      duration_ms: Date.now() - startedAt,
      exit_code: 1,
      details: {
        repository,
        github_account_login: account.login,
        http_status: result.status,
        repository_access_repaired: access.repaired,
        admin_invite_attempted: access.admin_invite_attempted,
        ...(access.admin_invite_error ? { admin_invite_error: access.admin_invite_error } : {}),
      },
    });
    throw new StageError("repository.verification", message, {
      exitCode: 1,
      details: {
        repository,
        github_account_login: account.login,
        http_status: result.status,
        repository_access_repaired: access.repaired,
        admin_invite_attempted: access.admin_invite_attempted,
        ...(access.admin_invite_error ? { admin_invite_error: access.admin_invite_error } : {}),
      },
    });
  }
  const repo = result.data;
  await emit(ctx, {
    event_type: "repository.verification",
    stage: "repository.verification",
    action: "verify configured GitHub repository is accessible",
    status: "success",
    message: `Repository ${repo.full_name} is accessible to GitHub account ${account.login}`,
    duration_ms: Date.now() - startedAt,
    details: {
      repository: repo.full_name,
      github_account_login: account.login,
      private: repo.private,
      default_branch: repo.default_branch,
      permissions: repo.permissions,
      repository_access_repaired: access.repaired,
      admin_invite_attempted: access.admin_invite_attempted,
    },
  });
  return repo;
}

async function prepareCodespace(
  ctx: Ctx,
  runner: RunnerState,
  token: string,
  initialStatus: RunnerStatus,
): Promise<GitHubCodespace> {
  if (runner.codespace_id && runner.codespace_name) {
    const t0 = Date.now();
    await emit(ctx, {
      event_type: "codespace.discovery",
      stage: "codespace.discovery",
      action: "inspect assigned Codespace",
      status: "running",
      message: `Checking assigned Codespace ${runner.codespace_name}`,
    });
    const existing = await getCodespace(token, runner.codespace_name);
    if (existing.ok && existing.data) {
      let codespace = existing.data;
      if (isCodespaceFailed(codespace.state)) {
        await emit(ctx, {
          event_type: "recovery.started",
          stage: "recovery",
          action: "replace failed Codespace",
          status: "running",
          message: `Codespace ${codespace.name} is ${codespace.state}; deleting and recreating`,
          duration_ms: Date.now() - t0,
        });
        const removed = await deleteCodespace(token, codespace.name);
        await patchRunner(ctx, runner, { codespace_id: null, codespace_name: null });
        if (!removed.ok) {
          await emit(ctx, {
            event_type: "recovery.retry",
            stage: "recovery",
            action: "DELETE /user/codespaces/{name}",
            status: "retrying",
            message: `Failed to delete failed Codespace (${removed.error ?? removed.status}); creating replacement`,
          });
        } else {
          await emit(ctx, {
            event_type: "recovery.completed",
            stage: "recovery",
            action: "delete failed Codespace",
            status: "success",
            message: `Deleted failed Codespace ${codespace.name}`,
          });
        }
        const selection = await discoverOrCreateCodespace(ctx, runner, token);
        if (!selection.reused) {
          await emit(ctx, {
            event_type: "recovery.completed",
            stage: "recovery",
            action: "recreate Codespace",
            status: "success",
            message: `Replacement Codespace ${selection.codespace.name} created`,
            details: { codespace_name: selection.codespace.name },
          });
        }
        return selection.codespace;
      }
      await emit(ctx, {
        event_type: "codespace.discovery",
        stage: "codespace.discovery",
        action: "inspect assigned Codespace",
        status: "success",
        message: `Assigned Codespace ${codespace.name} found (state: ${codespace.state})`,
        duration_ms: Date.now() - t0,
        details: { codespace_state: codespace.state },
      });
      await emit(ctx, {
        event_type: "codespace.reuse",
        stage: "codespace.reuse",
        action: "reuse assigned Codespace",
        status: "success",
        message: `Reusing assigned Codespace ${codespace.name}`,
        details: { codespace_state: codespace.state },
      });
      if (isCodespaceAvailable(codespace.state) && (initialStatus === "UNHEALTHY" || initialStatus === "FAILED")) {
        codespace = await restartUnhealthyCodespace(ctx, token, runner, codespace);
      } else if (isCodespaceStopped(codespace.state)) {
        codespace = await startExistingCodespace(ctx, token, runner, codespace);
      }
      return codespace;
    }
    if (existing.status === 404) {
      await emit(ctx, {
        event_type: "codespace.discovery",
        stage: "codespace.discovery",
        action: "inspect assigned Codespace",
        status: "warn",
        message: `Assigned Codespace ${runner.codespace_name} no longer exists; provisioning replacement`,
        duration_ms: Date.now() - t0,
        details: { http_status: 404 },
      });
      await patchRunner(ctx, runner, { codespace_id: null, codespace_name: null });
      const selection = await discoverOrCreateCodespace(ctx, runner, token);
      return selection.codespace;
    }
    await emit(ctx, {
      event_type: "codespace.discovery",
      stage: "codespace.discovery",
      action: "inspect assigned Codespace",
      status: "failed",
      message: existing.error ?? "GitHub Codespace lookup failed",
      duration_ms: Date.now() - t0,
      exit_code: 1,
      details: { http_status: existing.status },
    });
    throw new StageError("codespace.discovery", existing.error ?? "GitHub Codespace lookup failed", {
      exitCode: 1,
      details: { http_status: existing.status },
    });
  }
  const selection = await discoverOrCreateCodespace(ctx, runner, token);
  return selection.codespace;
}

export async function runRunnerOperation(env: Env, params: LifecycleParams): Promise<void> {
  let runner = await getRunner(env, params.runner_id);
  const repository = await resolveRepository(env);
  const operation = await getOperation(env, params.operation_id, false);
  const startedAtMs = operation?.operation?.started_at
    ? Date.parse(operation.operation.started_at)
    : Date.now();
  const ctx: Ctx = {
    env,
    runnerId: params.runner_id,
    operationId: params.operation_id,
    operationType: params.operation_type ?? (params.action === "provision" ? "provision" : "start"),
    trigger: params.trigger ?? "api",
    workspaceId: params.workspace_id ?? runner?.workspace_id ?? null,
    userId: params.user_id ?? runner?.assigned_user_id ?? null,
    startedAtMs: Number.isFinite(startedAtMs) ? startedAtMs : Date.now(),
    timeoutMs: Math.max(60, envInt(env, "PROVISIONING_TIMEOUT_SECONDS", 900)) * 1000,
    backendUrl: null,
    syncBackendUrl: null,
    repository,
    accountReserved: false,
    accountLogin: null,
    tokenIssued: false,
  };
  try {
    await emit(ctx, {
      event_type: "operation.requested",
      stage: "request",
      action: "lifecycle operation requested",
      status: "info",
      message: `Requested ${ctx.operationType} operation for runner ${params.runner_id}`,
      details: {
        runner_id: params.runner_id,
        operation_type: ctx.operationType,
        trigger: ctx.trigger,
        action: params.action,
        scope: runner?.scope ?? null,
      },
    });
    await emit(ctx, {
      event_type: "operation.accepted",
      stage: "request",
      action: "lifecycle operation accepted",
      status: "info",
      message: "Control plane accepted the operation and acquired the runner lease",
    });
    await emit(ctx, {
      event_type: "operation.running",
      stage: "request",
      action: "start runner lifecycle",
      status: "running",
      message: `Starting ${ctx.operationType} operation`,
    });
    if (!runner) {
      throw new StageError("runner.lookup", `Runner ${params.runner_id} was not found`);
    }
    const initialStatus = runner.status;
    const repo = ctx.repository;

    // 1. Validate all configured GitHub tokens/accounts.
    const validateStart = Date.now();
    await emit(ctx, {
      event_type: "account.validation",
      stage: "account.validation",
      action: "validate configured GitHub credentials",
      status: "running",
      message: "Validating configured GitHub account tokens via GitHub API",
    });
    const accountSummary = await refreshGitHubAccounts(env, repo);
    if (accountSummary.authorized === 0) {
      const message = `No authorized GitHub accounts available for repository ${repo} (invalid=${accountSummary.invalid}, rate_limited=${accountSummary.rate_limited}, repository_unavailable=${accountSummary.repository_unavailable})`;
      await emit(ctx, {
        event_type: "account.validation",
        stage: "account.validation",
        action: "validate configured GitHub credentials",
        status: "failed",
        message,
        duration_ms: Date.now() - validateStart,
        exit_code: 1,
        details: {
          repository: repo,
          invalid_accounts: accountSummary.invalid,
          rate_limited_accounts: accountSummary.rate_limited,
          repository_unavailable_accounts: accountSummary.repository_unavailable,
          errors: accountSummary.errors,
        },
      });
      throw new StageError("account.validation", message, {
        exitCode: 1,
        details: {
          repository: repo,
          errors: accountSummary.errors,
        },
      });
    }
    await emit(ctx, {
      event_type: "account.validation",
      stage: "account.validation",
      action: "validate configured GitHub credentials",
      status: "success",
      message: `${accountSummary.authorized} authorized GitHub account(s) validated for repository ${repo}`,
      duration_ms: Date.now() - validateStart,
      details: {
        repository: repo,
        authorized_accounts: accountSummary.authorized,
        invalid_accounts: accountSummary.invalid,
        rate_limited_accounts: accountSummary.rate_limited,
        repository_unavailable_accounts: accountSummary.repository_unavailable,
        codespaces_in_repo: accountSummary.codespaces_in_repo,
      },
    });

    const { account, token } = await chooseAccount(ctx, runner, accountSummary.accounts);
    ctx.accountLogin = account.login;
    if (runner.github_account_login !== account.login || runner.github_pat_index !== account.pat_index) {
      await patchRunner(ctx, runner, {
        github_account_login: account.login,
        github_pat_index: account.pat_index,
      });
    }
    await updateOperation(env, params.operation_id, {
      metadata: {
        github_account_login: account.login,
        pat_index: account.pat_index,
        repository: repo,
        codespace_name: runner.codespace_name,
      },
    });
    await verifyRepositoryAccess(ctx, account, token);
    const lifecycleAdminContext = await resolveAdminGitHubContext(env);
    if (isRepositoryAdminAccount(lifecycleAdminContext, account.login, account.role, token)) {
      throw new StageError(
        "account.selection",
        "Admin GitHub account is reserved for repository management and cannot deploy Codespaces",
        { exitCode: 1 },
      );
    }

    // 2. Discover/reuse/start/create Codespace.
    const codespace = await prepareCodespace(ctx, runner, token, initialStatus);
    if (runner.status === "PROVISIONING" || runner.status === "STOPPED" || runner.status === "UNHEALTHY" || runner.status === "NOT_CREATED") {
      await moveRunnerTo(ctx, runner, "STARTING");
    } else if (runner.status === "FAILED") {
      await moveRunnerTo(ctx, runner, "PROVISIONING");
      await moveRunnerTo(ctx, runner, "STARTING");
    }
    const available = await waitForCodespaceAvailable(ctx, token, runner, codespace);
    await updateOperation(env, params.operation_id, {
      metadata: {
        codespace_name: available.name,
        codespace_id: available.id,
        codespace_state: available.state,
      },
    });

    // 3. Deploying: wait for Codespace lifecycle scripts + backend startup.
    await moveRunnerTo(ctx, runner, "DEPLOYING");
    const setupStarted = Date.now();
    await emit(ctx, {
      event_type: "setup.started",
      stage: "setup",
      action: "Codespace postCreate/postStart scripts and backend startup",
      status: "running",
      message: "Waiting for project setup/start scripts to bring the backend online",
    });
    const backendUrl = await discoverForwardedUrl(token, available, 8000, env);
    ctx.backendUrl = backendUrl;
    await emit(ctx, {
      event_type: "readiness.url_discovery",
      stage: "readiness.url_discovery",
      action: "discover forwarded backend URL",
      status: "success",
      message: `Discovered backend URL ${backendUrl}`,
      details: { backend_url: backendUrl, port: 8000 },
    });

    const pollMs = Math.max(50, envInt(env, "HEALTH_POLL_INTERVAL_MS", 5000));
    const probeTimeout = Math.max(500, envInt(env, "HEALTH_PROBE_TIMEOUT_MS", 8000));
    const readinessDeadline = Math.max(Date.now() + 30_000, ctx.startedAtMs + ctx.timeoutMs);
    const healthStart = Date.now();
    let readyStart: number | null = null;
    let healthAnnounced = false;
    let readyAnnounced = false;
    let attempt = 0;
    let lastHealthError = "no response";
    let lastReadyError = "no response";
    await emit(ctx, {
      event_type: "readiness.health",
      stage: "readiness.health",
      action: "GET /health",
      status: "running",
      message: "Polling backend /health endpoint",
    });
    while (true) {
      attempt += 1;
      const health = await probe(`${backendUrl}/health`, probeTimeout);
      if (health.ok) {
        if (!healthAnnounced) {
          healthAnnounced = true;
          await emit(ctx, {
            event_type: "readiness.health",
            stage: "readiness.health",
            action: "GET /health",
            status: "success",
            message: "Backend /health responded successfully",
            duration_ms: Date.now() - healthStart,
            details: { http_status: health.status, attempts: attempt },
          });
        }
      } else {
        lastHealthError = health.error ?? `HTTP ${health.status}`;
        await emit(ctx, {
          event_type: "readiness.health.retry",
          stage: "readiness.health",
          action: "GET /health",
          status: "retrying",
          message: `Backend /health check failed (attempt ${attempt}): ${lastHealthError}`,
          retry_attempt: attempt,
          details: { http_status: health.status },
        });
      }

      if (readyStart === null) {
        readyStart = Date.now();
        await emit(ctx, {
          event_type: "readiness.ready",
          stage: "readiness.ready",
          action: "GET /ready",
          status: "running",
          message: "Polling backend /ready endpoint",
        });
      }
      const ready = await probe(`${backendUrl}/ready`, probeTimeout);
      if (ready.ok) {
        if (!readyAnnounced) {
          readyAnnounced = true;
          await emit(ctx, {
            event_type: "readiness.ready",
            stage: "readiness.ready",
            action: "GET /ready",
            status: "success",
            message: "Backend /ready responded successfully",
            duration_ms: Date.now() - (readyStart ?? Date.now()),
            details: { http_status: ready.status, attempts: attempt },
          });
        }
      } else {
        lastReadyError = ready.error ?? `HTTP ${ready.status}`;
        await emit(ctx, {
          event_type: "readiness.ready.retry",
          stage: "readiness.ready",
          action: "GET /ready",
          status: "retrying",
          message: `Backend /ready check failed (attempt ${attempt}): ${lastReadyError}`,
          retry_attempt: attempt,
          details: { http_status: ready.status },
        });
      }

      if (healthAnnounced && readyAnnounced) break;
      const remaining = readinessDeadline - Date.now();
      if (remaining <= 0) {
        const failedStage = !healthAnnounced ? "readiness.health" : "readiness.ready";
        const detail = failedStage === "readiness.health" ? lastHealthError : lastReadyError;
        await emit(ctx, {
          event_type: failedStage,
          stage: failedStage,
          action: failedStage === "readiness.health" ? "GET /health" : "GET /ready",
          status: "failed",
          message: `Backend did not become ready within timeout: ${detail}`,
          duration_ms: failedStage === "readiness.health" ? Date.now() - healthStart : Date.now() - (readyStart ?? Date.now()),
          exit_code: 1,
          details: { attempts: attempt, last_error: detail },
        });
        throw new StageError(failedStage, `Backend did not become ready within timeout: ${detail}`, {
          exitCode: 1,
          details: { attempts: attempt, last_error: detail },
        });
      }
      await sleep(Math.min(pollMs, Math.max(0, remaining)));
    }

    // 4. Verifying / token activation.
    await moveRunnerTo(ctx, runner, "VERIFYING", { backend_url: backendUrl });
    await updateOperation(env, params.operation_id, { backend_url: backendUrl });
    ctx.syncBackendUrl = backendUrl;
    await emit(ctx, {
      event_type: "setup.completed",
      stage: "setup",
      action: "Codespace lifecycle scripts and backend startup",
      status: "success",
      message: "Backend /health and /ready are responding; setup/start scripts finished",
      duration_ms: Date.now() - setupStarted,
    });
    // Flush buffered provisioning events now that backend exists.
    await syncOperation(env, params.operation_id, backendUrl).catch(() => undefined);

    const tokenStart = Date.now();
    await emit(ctx, {
      event_type: "token.activation",
      stage: "token.activation",
      action: "activate temporary BACKEND_AUTH_TOKEN",
      status: "running",
      message: "Generating and activating a fresh temporary backend auth token",
    });
    const ttlSeconds = defaultTokenTtlSeconds(env);
    const backendToken = generateToken();
    const maxAttempts = Math.max(1, envInt(env, "TOKEN_ACTIVATE_RETRIES", 3));
    const retryDelay = Math.max(50, envInt(env, "TOKEN_ACTIVATE_RETRY_MS", 2000));
    let tokenExpiresAt: string | null = null;
    let activationError: string | null = null;
    for (let activationAttempt = 1; activationAttempt <= maxAttempts; activationAttempt += 1) {
      try {
        const activated = await activateBackendTokenOnBackend(env, backendUrl, backendToken, ttlSeconds, runner.id);
        tokenExpiresAt = activated.tokenExpiresAt;
        activationError = null;
        break;
      } catch (err) {
        activationError = errorMessage(err);
        await emit(ctx, {
          event_type: "token.activation.attempt",
          stage: "token.activation",
          action: "POST /api/v1/infra/token/activate",
          status: "failed",
          message: `Token activation attempt ${activationAttempt}/${maxAttempts} failed: ${activationError}`,
          retry_attempt: activationAttempt,
          exit_code: 1,
          details: { attempt: activationAttempt, max_attempts: maxAttempts },
        });
        if (activationAttempt < maxAttempts) await sleep(retryDelay);
      }
    }
    if (!tokenExpiresAt || activationError) {
      await emit(ctx, {
        event_type: "token.activation",
        stage: "token.activation",
        action: "activate temporary BACKEND_AUTH_TOKEN",
        status: "failed",
        message: `Token activation failed after ${maxAttempts} attempt(s): ${activationError ?? "unknown error"}`,
        duration_ms: Date.now() - tokenStart,
        exit_code: 1,
        details: { attempts: maxAttempts },
      });
      throw new StageError("token.activation", activationError ?? "Token activation failed", {
        exitCode: 1,
        details: { attempts: maxAttempts },
      });
    }
    const tokenHash = await sha256Hex(backendToken);
    await revokeRunnerTokens(env, runner.id);
    await storeTokenSession(env, {
      tokenHash,
      runnerId: runner.id,
      workspaceId: ctx.workspaceId,
      userId: ctx.userId,
      expiresAt: tokenExpiresAt,
    });
    ctx.tokenIssued = true;
    await emit(ctx, {
      event_type: "token.activation",
      stage: "token.activation",
      action: "activate temporary BACKEND_AUTH_TOKEN",
      status: "success",
      message: `Temporary backend auth token activated (expires ${tokenExpiresAt})`,
      duration_ms: Date.now() - tokenStart,
      details: { token_expires_at: tokenExpiresAt, ttl_seconds: ttlSeconds },
    });

    const readyAt = nowIso();
    await moveRunnerTo(ctx, runner, "READY", {
      backend_url: backendUrl,
      token_hash: tokenHash,
      token_expires_at: tokenExpiresAt,
      codespace_id: available.id,
      codespace_name: available.name,
      github_account_login: account.login,
      github_pat_index: account.pat_index,
      last_health_check: readyAt,
      last_meaningful_activity: readyAt,
      idle_since: readyAt,
      last_error: null,
      last_error_stage: null,
      current_operation_id: null,
    });
    await emit(ctx, {
      event_type: "runner.ready",
      stage: "readiness.registration",
      action: "mark runner READY",
      status: "success",
      message: `Runner ${runner.id} marked READY with token expiration ${tokenExpiresAt}`,
      details: { backend_url: backendUrl, token_expires_at: tokenExpiresAt },
    });
    // The account allocation was reserved during selection; record success
    // without double-incrementing the allocation counter.
    await recordProvisioning(ctx.env, account.login, true, false).catch(() => undefined);

    // 5. Registration with backend.
    const registerStart = Date.now();
    await emit(ctx, {
      event_type: "readiness.registration",
      stage: "readiness.registration",
      action: "POST /api/v1/infra/register",
      status: "running",
      message: "Registering backend URL with the backend runtime",
    });
    try {
      const registerPath = "/api/v1/infra/register";
      const registerBody = { backend_url: backendUrl };
      const registerHeaders = await controlHeaders(env, {
        act: CONTROL_ACTS.register,
        runnerId: runner.id,
        method: "POST",
        path: registerPath,
        body: registerBody,
      });
      const registerResp = await timedFetch(`${backendUrl}${registerPath}`, {
        method: "POST",
        headers: { ...registerHeaders, "x-backend-base-url": backendUrl },
        body: JSON.stringify(registerBody),
      }, 15000);
      if (!registerResp.ok) {
        const text = sanitizeText(await registerResp.text().catch(() => ""), 400);
        throw new StageError("readiness.registration", `Register failed: HTTP ${registerResp.status} ${text}`, {
          exitCode: 1,
          details: { http_status: registerResp.status },
        });
      }
      await emit(ctx, {
        event_type: "readiness.registration",
        stage: "readiness.registration",
        action: "POST /api/v1/infra/register",
        status: "success",
        message: "Backend URL registered with backend runtime",
        duration_ms: Date.now() - registerStart,
        details: { http_status: registerResp.status },
      });
    } catch (err) {
      if (err instanceof StageError) throw err;
      const message = errorMessage(err);
      await emit(ctx, {
        event_type: "readiness.registration",
        stage: "readiness.registration",
        action: "POST /api/v1/infra/register",
        status: "failed",
        message: `Backend registration failed: ${message}`,
        duration_ms: Date.now() - registerStart,
        exit_code: 1,
      });
      throw new StageError("readiness.registration", message, { exitCode: 1 });
    }

    // 6. Client availability check (public endpoint + active token status).
    const clientStart = Date.now();
    await emit(ctx, {
      event_type: "readiness.client_availability",
      stage: "readiness.client_availability",
      action: "verify public client readiness and token status",
      status: "running",
      message: "Verifying client reachability and active token state",
    });
    const publicReady = await probe(`${backendUrl}/ready`, probeTimeout);
    let tokenActive = false;
    try {
      const statusHeaders = await controlHeaders(env, {
        act: CONTROL_ACTS.tokenStatus,
        runnerId: runner.id,
        method: "GET",
        path: "/api/v1/infra/token/status",
        contentType: false,
      });
      const statusResp = await timedFetch(`${backendUrl}/api/v1/infra/token/status`, {
        headers: statusHeaders,
      }, 10000);
      if (statusResp.ok) {
        const data = (await statusResp.json().catch(() => ({}))) as { token_active?: boolean };
        tokenActive = data.token_active === true;
      }
    } catch {
      tokenActive = false;
    }
    if (!publicReady.ok || !tokenActive) {
      const message = `Client availability check failed: ready=${publicReady.ok}, token_active=${tokenActive}`;
      await emit(ctx, {
        event_type: "readiness.client_availability",
        stage: "readiness.client_availability",
        action: "verify public client readiness and token status",
        status: "failed",
        message,
        duration_ms: Date.now() - clientStart,
        exit_code: 1,
        details: { ready_ok: publicReady.ok, token_active: tokenActive },
      });
      throw new StageError("readiness.client_availability", message, { exitCode: 1 });
    }
    await emit(ctx, {
      event_type: "readiness.client_availability",
      stage: "readiness.client_availability",
      action: "verify public client readiness and token status",
      status: "success",
      message: "Backend is publicly reachable and the temporary auth token is active",
      duration_ms: Date.now() - clientStart,
      details: { ready_ok: true, token_active: true, backend_url: backendUrl },
    });

    // 7. Import real setup/start script telemetry from the Codespace.
    const imported = await importSetupScriptEvents(env, backendUrl, runner.id, params.operation_id, {
      workspace_id: ctx.workspaceId,
      operation_type: "deploy",
      clear_file: true,
    });
    if (imported.ok) {
      await emit(ctx, {
        event_type: "setup.import",
        stage: "setup",
        action: "import Codespace setup/start script telemetry",
        status: imported.accepted > 0 ? "success" : "skipped",
        message: imported.accepted > 0
          ? `Imported ${imported.accepted} setup/start script event(s)`
          : "No buffered Codespace setup/start script events were found",
        details: { accepted: imported.accepted },
      });
    } else {
      await emit(ctx, {
        event_type: "setup.import",
        stage: "setup",
        action: "import Codespace setup/start script telemetry",
        status: "warn",
        message: `Setup script telemetry import failed: ${imported.error ?? "unknown error"}`,
        details: { error: imported.error ?? "unknown" },
      });
    }

    // 8. Complete operation + finalize logs.
    const totalDuration = Date.now() - ctx.startedAtMs;
    await updateOperation(env, params.operation_id, {
      metadata: {
        github_account_login: account.login,
        codespace_name: available.name,
        backend_url: backendUrl,
        ready_at: nowIso(),
        setup_events_imported: imported.accepted,
        success: true,
      },
    });
    await emit(ctx, {
      event_type: "operation.completed",
      stage: "runner.ready",
      action: "infrastructure READY — client availability verified",
      status: "success",
      message: `Runner ${runner.id} is READY at ${backendUrl}; clients may connect directly`,
      duration_ms: totalDuration,
      details: {
        backend_url: backendUrl,
        runner_id: runner.id,
        codespace_name: available.name,
        github_account_login: account.login,
        token_expires_at: tokenExpiresAt,
        setup_events_imported: imported.accepted,
      },
    });
    await syncOperation(env, params.operation_id, backendUrl).catch(() => undefined);
    await flushOperationLog(env, backendUrl, params.operation_id).catch(() => undefined);
  } catch (err) {
    await failRunnerOperation(ctx, runner, err);
  } finally {
    await releaseLease(env, params.runner_id, params.operation_id);
  }
}

async function failRunnerOperation(
  ctx: Ctx,
  runner: RunnerState | null,
  err: unknown,
): Promise<void> {
  const stageError = err instanceof StageError
    ? err
    : new StageError("internal", errorMessage(err), {
        exitCode: 1,
        details: {
          stack: err instanceof Error ? sanitizeText(err.stack ?? "", 2000) : undefined,
        },
      });
  const message = sanitizeText(stageError.message, 1500);
  const duration = Math.max(0, Date.now() - ctx.startedAtMs);
  try {
    await emit(ctx, {
      event_type: "operation.failed",
      stage: stageError.stage,
      action: "operation failed",
      status: "failed",
      message: `${stageError.stage}: ${message}`,
      duration_ms: duration,
      exit_code: stageError.exitCode,
      details: {
        error_stage: stageError.stage,
        error: message,
        exit_code: stageError.exitCode,
        ...(sanitizeValue(stageError.details ?? {}) as Record<string, unknown>),
      },
    });
  } catch {
    // best effort telemetry; still persist failed status below
  }

  // Revoke any token activated before a late-stage failure.
  if (ctx.tokenIssued && runner) {
    const backendUrl = runner.backend_url ?? ctx.backendUrl;
    try {
      await revokeBackendToken(ctx.env, backendUrl, ctx.runnerId, runner.token_hash);
    } catch {
      // ignore
    }
    ctx.tokenIssued = false;
  }

  if (runner) {
    // Release an account reservation only if no Codespace was assigned.
    if (ctx.accountReserved && !runner.codespace_id && ctx.accountLogin) {
      await releaseAccountReservation(ctx.env, ctx.accountLogin).catch(() => undefined);
      ctx.accountReserved = false;
      await patchRunner(ctx, runner, {
        github_account_login: null,
        github_pat_index: null,
      }).catch(() => undefined);
    }
    if (ctx.accountLogin) {
      await recordProvisioning(ctx.env, ctx.accountLogin, false, false).catch(() => undefined);
    }
    const patch: Partial<RunnerState> = {
      backend_url: null,
      token_hash: null,
      token_expires_at: null,
      last_error: message,
      last_error_stage: stageError.stage,
      current_operation_id: null,
      idle_since: null,
    };
    try {
      if (runner.status === "STOPPING") {
        await transitionRunner(ctx, runner, "FAILED", patch);
      } else if (runner.status === "FAILED") {
        await transitionRunner(ctx, runner, "FAILED", patch);
      } else if (isValidTransition(runner.status, "FAILED")) {
        await transitionRunner(ctx, runner, "FAILED", patch);
      }
    } catch {
      // State transition failures must not lose the operation failure record.
    }
  }

  await updateOperation(ctx.env, ctx.operationId, {
    status: "failed",
    error: message,
    error_stage: stageError.stage,
    exit_code: stageError.exitCode,
    finished_at: nowIso(),
    duration_ms: duration,
    metadata: {
      success: false,
      error_stage: stageError.stage,
      account_login: ctx.accountLogin,
    },
  }).catch(() => undefined);
  await syncOperation(ctx.env, ctx.operationId, ctx.syncBackendUrl ?? undefined).catch(() => undefined);
}

/** Create a DO operation record if missing and return the existing/new operation. */
export async function ensureLifecycleOperation(
  env: Env,
  input: {
    operation_id: string;
    runner_id: string;
    workspace_id?: string | null;
    actor_id?: string | null;
    operation_type: string;
    trigger: string;
    status?: string;
    metadata?: Record<string, unknown>;
  },
): Promise<void> {
  await createOperation(env, {
    operation_id: input.operation_id,
    runner_id: input.runner_id,
    workspace_id: input.workspace_id ?? null,
    actor_id: input.actor_id ?? null,
    operation_type: input.operation_type,
    trigger: input.trigger,
    status: input.status ?? "requested",
    metadata: input.metadata ?? {},
  });
}

export { getRunner };
