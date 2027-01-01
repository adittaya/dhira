import type { Env, RunnerState } from "./types.ts";
import { doJson, fleetStub, updateOperation } from "./operations.ts";
import { controlHeaders, CONTROL_ACTS } from "./control_assert.ts";
import { envInt, errorMessage, generateToken, sanitizeText, sha256Hex, sleep, timedFetch } from "./util.ts";

export interface TokenIssueResult {
  token: string;
  tokenHash: string;
  tokenExpiresAt: string;
  expiresAt: string;
  ttlSeconds: number;
}

export function defaultTokenTtlSeconds(env: Env): number {
  const raw = Number.parseInt(String(env.BACKEND_AUTH_TOKEN_TTL_SECONDS ?? "3600"), 10);
  if (!Number.isFinite(raw) || raw < 60) return 3600;
  return Math.min(Math.max(raw, 60), 7 * 24 * 3600);
}

export function resolveTtlSeconds(env: Env, body: Record<string, unknown> | null | undefined = {}): number {
  const fallback = defaultTokenTtlSeconds(env);
  if (!body) return fallback;
  const rawTtl = body.ttlSeconds ?? body.ttl_seconds;
  const rawHours = body.ttlHours ?? body.ttl_hours;
  let ttl = fallback;
  if (rawTtl !== undefined && rawTtl !== null && rawTtl !== "") {
    const parsed = Number(rawTtl);
    if (Number.isFinite(parsed) && parsed > 0) ttl = parsed;
  } else if (rawHours !== undefined && rawHours !== null && rawHours !== "") {
    const parsed = Number(rawHours);
    if (Number.isFinite(parsed) && parsed > 0) ttl = parsed * 3600;
  }
  return Math.min(7 * 24 * 3600, Math.max(60, Math.floor(ttl)));
}

export async function activateBackendTokenOnBackend(
  env: Env,
  backendUrl: string,
  token: string,
  ttlSeconds: number,
  runnerId?: string | null,
): Promise<{ tokenExpiresAt: string }> {
  const path = "/api/v1/infra/token/activate";
  const body = { token, ttl_seconds: ttlSeconds };
  const headers = await controlHeaders(env, {
    act: CONTROL_ACTS.tokenActivate,
    runnerId: runnerId ?? undefined,
    method: "POST",
    path,
    body,
  });
  const response = await timedFetch(
    `${backendUrl.replace(/\/$/, "")}${path}`,
    {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    },
    15000,
  );
  const text = await response.text().catch(() => "");
  let data: { ok?: boolean; token_expires_at?: string; detail?: string } = {};
  try {
    data = text ? JSON.parse(text) : {};
  } catch {
    data = {};
  }
  if (!response.ok || data.ok !== true) {
    const detail = sanitizeText(data.detail ?? (text ? text.slice(0, 300) : ""), 400);
    throw new Error(`Backend token activation failed: HTTP ${response.status}${detail ? `: ${detail}` : ""}`);
  }
  const expiresAt = data.token_expires_at
    ?? new Date(Date.now() + ttlSeconds * 1000).toISOString();
  return { tokenExpiresAt: expiresAt };
}

export async function storeTokenSession(
  env: Env,
  input: {
    tokenHash: string;
    runnerId: string;
    workspaceId?: string | null;
    userId?: string | null;
    expiresAt: string;
  },
): Promise<void> {
  await doJson(fleetStub(env), "/_do/token/store", "POST", {
    token_hash: input.tokenHash,
    runner_id: input.runnerId,
    workspace_id: input.workspaceId ?? null,
    user_id: input.userId ?? null,
    expires_at: input.expiresAt,
  });
}

export async function revokeRunnerTokens(env: Env, runnerId: string, tokenHash?: string | null): Promise<void> {
  const body: Record<string, unknown> = { runner_id: runnerId };
  if (tokenHash) body.token_hash = tokenHash;
  await doJson(fleetStub(env), "/_do/token/revoke", "POST", body);
}

export async function revokeBackendToken(
  env: Env,
  backendUrl: string | null | undefined,
  runnerId: string,
  tokenHash?: string | null,
): Promise<void> {
  if (backendUrl) {
    try {
      const path = "/api/v1/infra/token/revoke";
      const body = { token_hash: tokenHash ?? null };
      const headers = await controlHeaders(env, {
        act: CONTROL_ACTS.tokenRevoke,
        runnerId,
        method: "POST",
        path,
        body,
      });
      await timedFetch(`${backendUrl.replace(/\/$/, "")}${path}`, {
        method: "POST",
        headers,
        body: JSON.stringify(body),
      }, 10000);
    } catch {
      // Backend may already be stopped; DO token sessions are still revoked.
    }
  }
  await revokeRunnerTokens(env, runnerId, tokenHash);
}

export async function issueTokenForRunner(
  env: Env,
  runner: RunnerState,
  options: {
    ttlSeconds?: number;
    userId?: string | null;
    workspaceId?: string | null;
    retries?: number;
    retryDelayMs?: number;
    onAttemptFailure?: (attempt: number, error: string) => Promise<void> | void;
  } = {},
): Promise<TokenIssueResult> {
  const backendUrl = runner.backend_url;
  if (!backendUrl) throw new Error("Runner has no backend_url");
  const ttlSeconds = options.ttlSeconds ?? defaultTokenTtlSeconds(env);
  const retries = Math.max(1, options.retries ?? envInt(env, "TOKEN_ACTIVATE_RETRIES", 3));
  const delay = Math.max(100, options.retryDelayMs ?? envInt(env, "TOKEN_ACTIVATE_RETRY_MS", 2000));
  const token = generateToken();
  const expiresAt = new Date(Date.now() + ttlSeconds * 1000).toISOString();
  let tokenExpiresAt = expiresAt;
  let lastError: unknown = null;
  for (let attempt = 1; attempt <= retries; attempt += 1) {
    try {
      const result = await activateBackendTokenOnBackend(env, backendUrl, token, ttlSeconds, runner.id);
      tokenExpiresAt = result.tokenExpiresAt;
      lastError = null;
      break;
    } catch (err) {
      lastError = err;
      if (options.onAttemptFailure) {
        try {
          await options.onAttemptFailure(attempt, errorMessage(err));
        } catch {
          // telemetry callback must not mask activation error
        }
      }
      if (attempt < retries) await sleep(delay);
    }
  }
  if (lastError) {
    throw new Error(errorMessage(lastError));
  }
  const tokenHash = await sha256Hex(token);
  // Only one active backend token exists per backend; revoke prior DO sessions.
  await revokeRunnerTokens(env, runner.id);
  await storeTokenSession(env, {
    tokenHash,
    runnerId: runner.id,
    workspaceId: options.workspaceId ?? runner.workspace_id,
    userId: options.userId ?? runner.assigned_user_id,
    expiresAt: tokenExpiresAt,
  });
  await doJson(fleetStub(env), "/_do/runner/update", "POST", {
    id: runner.id,
    patch: { token_hash: tokenHash, token_expires_at: tokenExpiresAt },
  });
  return { token, tokenHash, tokenExpiresAt, expiresAt: tokenExpiresAt, ttlSeconds };
}

export async function updateOperationBackendUrl(
  env: Env,
  operationId: string,
  backendUrl: string,
): Promise<void> {
  await updateOperation(env, operationId, { backend_url: backendUrl });
}
