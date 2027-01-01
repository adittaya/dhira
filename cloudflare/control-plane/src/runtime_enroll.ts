/**
 * Codespace runtime enrollment and the runtime credential broker endpoint.
 *
 * A fresh Codespace holds NO persistent credentials. At startup its runtime
 * proves identity with the two values GitHub Codespaces provides built-in:
 *   - CODESPACE_NAME (unique, bound to the user's account)
 *   - GITHUB_TOKEN   (repo-scoped token representing the Codespace user)
 *
 * The control plane verifies both against the GitHub API (token owner must be
 * the runner's deploy account and the codespace must belong to that user),
 * matches the runner registered in the Fleet DO, then issues a short-lived
 * RUNTIME token (hash-only at rest). The runtime uses that token to fetch its
 * authorized application credentials from the broker.
 *
 * The runtime token never grants client access: it is a distinct token kind
 * ("runtime") and is checked for binding, expiry and revocation on every
 * broker call.
 */
import type { Env, RunnerState, TokenSession } from "./types.ts";
import { nowIso } from "./types.ts";
import { getCodespace, validateGitHubToken } from "./github.ts";
import { doJson, fleetStub } from "./operations.ts";
import { resolveAdminGitHubContext, isRepositoryAdminAccount } from "./github_admin.ts";
import { bytesToBase64Url, envInt, errorResponse, jsonResponse, sanitizeText, sha256Hex } from "./util.ts";

export const RUNTIME_SCOPES = ["credentials:read"];

export function runtimeTokenTtlSeconds(env: Env): number {
  const raw = envInt(env, "RUNTIME_TOKEN_TTL_SECONDS", 3600);
  return Math.min(Math.max(raw, 300), 24 * 3600);
}

function normalizeCodespaceName(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  // Codespace names are <sanitized-repo>-<hash-ish>; be permissive but bounded.
  return /^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$/.test(trimmed) ? trimmed : null;
}

async function listRunnersFromDO(env: Env): Promise<RunnerState[]> {
  const result = await doJson<{ ok: boolean; runners?: RunnerState[] }>(fleetStub(env), "/_do/runners");
  return result.data.runners ?? [];
}

/**
 * Issue a fresh runtime token for a runner, rotating (revoking) any previous
 * runtime sessions for that runner. Client tokens are left untouched.
 */
export async function issueRuntimeToken(
  env: Env,
  runner: RunnerState,
  options: { ttlSeconds?: number; scopes?: string[] } = {},
): Promise<{ token: string; expiresAt: string; ttlSeconds: number; scopes: string[] }> {
  const ttlSeconds = options.ttlSeconds ?? runtimeTokenTtlSeconds(env);
  const scopes = options.scopes ?? RUNTIME_SCOPES;
  const tokenBytes = new Uint8Array(32);
  crypto.getRandomValues(tokenBytes);
  const token = bytesToBase64Url(tokenBytes);
  const tokenHash = await sha256Hex(token);
  const expiresAt = new Date(Date.now() + ttlSeconds * 1000).toISOString();

  // Revoke prior runtime sessions for this runner (rotation); keep client sessions.
  const all = await doJson<{ ok: boolean; tokens?: TokenSession[] }>(fleetStub(env), "/_do/token/list-all");
  for (const session of all.data.tokens ?? []) {
    if (session.runner_id === runner.id && (session.kind ?? "client") === "runtime" && !session.revoked) {
      await doJson(fleetStub(env), "/_do/token/revoke", "POST", { token_hash: session.token_hash });
    }
  }

  await doJson(fleetStub(env), "/_do/token/store", "POST", {
    token_hash: tokenHash,
    runner_id: runner.id,
    workspace_id: runner.workspace_id,
    user_id: runner.assigned_user_id,
    expires_at: expiresAt,
    kind: "runtime",
    scopes,
  });
  return { token, expiresAt, ttlSeconds, scopes };
}

export async function handleRuntimeEnroll(request: Request, env: Env): Promise<Response> {
  let body: Record<string, unknown> = {};
  try {
    const parsed = await request.json();
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) body = parsed as Record<string, unknown>;
  } catch {
    // Validated as empty below.
  }
  const codespaceName = normalizeCodespaceName(body.codespace_name ?? body.codespaceName);
  const githubToken = typeof body.github_token === "string" ? body.github_token.trim() : "";
  if (!codespaceName || !githubToken) {
    return errorResponse("invalid_request", "codespace_name and github_token are required", 400);
  }

  // 1. Verify the token owner via the GitHub API.
  const validation = await validateGitHubToken(githubToken);
  if (!validation.ok) {
    return errorResponse(
      "github_token_invalid",
      "GitHub rejected the Codespace token; the runtime cannot be identified",
      validation.rateLimited ? 429 : 401,
    );
  }
  const login = validation.user.login;

  // 2. The repository-admin account must never host runtimes.
  const adminContext = await resolveAdminGitHubContext(env);
  if (isRepositoryAdminAccount(adminContext, login)) {
    return errorResponse("forbidden", "The repository-admin account cannot enroll as a runtime", 403);
  }

  // 3. Confirm the codespace exists and belongs to the token owner.
  const codespace = await getCodespace(githubToken, codespaceName);
  if (!codespace.ok || !codespace.data) {
    return errorResponse("codespace_unverified", "Could not verify the Codespace with the GitHub API", 403);
  }

  // 4. Bind to a runner this control plane provisioned for that account.
  const runners = await listRunnersFromDO(env);
  const runner = runners.find(
    (item) =>
      item.codespace_name
      && item.codespace_name === codespaceName
      && item.github_account_login
      && item.github_account_login.toLowerCase() === login.toLowerCase(),
  );
  if (!runner) {
    // Deliberately generic: do not reveal which part failed.
    return errorResponse("enrollment_denied", "This Codespace is not a registered DHIRA runtime", 403);
  }

  // 5. Issue + store the runtime token (rotate previous ones).
  const issued = await issueRuntimeToken(env, runner);

  return jsonResponse({
    ok: true,
    runtime_token: issued.token,
    token_type: "runtime",
    expires_at: issued.expiresAt,
    ttl_seconds: issued.ttlSeconds,
    scopes: issued.scopes,
    runner_id: runner.id,
    manager_url: new URL(request.url).origin,
    enrolled_at: nowIso(),
  });
}
