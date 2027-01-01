import type {
  EncryptedSecret,
  Env,
  GitHubAdminConfigPublic,
  GitHubAdminConfigRecord,
  GitHubRepositoryMetadata,
} from "./types.ts";
import { nowIso } from "./types.ts";
import {
  acceptRepositoryInvitation,
  addRepositoryCollaborator,
  getRepository,
  listRepositoryInvitations,
  validateGitHubToken,
  type GitHubRepository,
  type GitHubResult,
} from "./github.ts";
import { resolveGitHubPatIndices } from "./github_tokens.ts";
import { doJson, fleetStub } from "./operations.ts";
import {
  base64UrlToBytes,
  bytesToBase64Url,
  envStr,
  errorMessage,
  errorResponse,
  jsonResponse,
  sanitizeText,
  timingSafeEqual,
} from "./util.ts";

export const DEFAULT_GITHUB_REPOSITORY = "ritamgaming829-spec/dhira";

export function envRepository(env: Env): string {
  return envStr(env, "GITHUB_REPOSITORY", DEFAULT_GITHUB_REPOSITORY);
}

export async function getStoredGitHubAdminConfig(env: Env): Promise<GitHubAdminConfigRecord | null> {
  try {
    const result = await doJson<{ ok: boolean; config?: GitHubAdminConfigRecord | null }>(
      fleetStub(env),
      "/_do/github-config",
    );
    return result.data.config ?? null;
  } catch {
    return null;
  }
}

export async function persistGitHubAdminConfig(
  env: Env,
  record: GitHubAdminConfigRecord,
): Promise<void> {
  const result = await doJson<{ ok: boolean; config?: GitHubAdminConfigRecord; error?: { message?: string } }>(
    fleetStub(env),
    "/_do/github-config",
    "PUT",
    record,
  );
  if (result.status >= 400 || !result.data.ok) {
    throw new Error(result.data.error?.message ?? `Failed to persist GitHub configuration (HTTP ${result.status})`);
  }
}

export async function deleteGitHubAdminConfig(env: Env): Promise<boolean> {
  const result = await doJson<{ ok: boolean; deleted?: boolean }>(
    fleetStub(env),
    "/_do/github-config",
    "DELETE",
  );
  return Boolean(result.data.deleted);
}

async function configEncryptionKey(env: Env): Promise<CryptoKey> {
  const material = envStr(env, "GITHUB_CONFIG_ENCRYPTION_KEY") || envStr(env, "ADMIN_TOKEN");
  if (!material) {
    throw new Error(
      "GITHUB_CONFIG_ENCRYPTION_KEY (or ADMIN_TOKEN fallback) is required to store the admin GitHub token",
    );
  }
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(`dhira:github-admin-config:v1:${material}`),
  );
  return await crypto.subtle.importKey("raw", digest, { name: "AES-GCM" }, false, ["encrypt", "decrypt"]);
}

export async function encryptGitHubToken(env: Env, token: string): Promise<EncryptedSecret> {
  const key = await configEncryptionKey(env);
  const iv = new Uint8Array(12);
  crypto.getRandomValues(iv);
  const ciphertext = await crypto.subtle.encrypt(
    { name: "AES-GCM", iv },
    key,
    new TextEncoder().encode(token),
  );
  return {
    version: 1,
    algorithm: "AES-256-GCM",
    iv: bytesToBase64Url(iv),
    ciphertext: bytesToBase64Url(new Uint8Array(ciphertext)),
  };
}

export async function decryptGitHubToken(env: Env, encrypted: EncryptedSecret): Promise<string | null> {
  try {
    if (encrypted.version !== 1 || encrypted.algorithm !== "AES-256-GCM") return null;
    const key = await configEncryptionKey(env);
    const plaintext = await crypto.subtle.decrypt(
      { name: "AES-GCM", iv: base64UrlToBytes(encrypted.iv) },
      key,
      base64UrlToBytes(encrypted.ciphertext),
    );
    const token = new TextDecoder().decode(plaintext).trim();
    return token || null;
  } catch {
    return null;
  }
}

export function normalizeGitHubRepositoryInput(input: string): string | null {
  let raw = (input ?? "").trim();
  if (!raw) return null;
  // Accept full repository links, SSH clone links and owner/repo shorthand.
  raw = raw.replace(/^git@github\.com:/i, "").replace(/^ssh:\/\/git@github\.com\//i, "");
  raw = raw.replace(/^https?:\/\/(?:www\.)?github\.com\//i, "").replace(/^github\.com\//i, "");
  raw = raw.split(/[?#]/, 1)[0];
  raw = raw.replace(/\/+$/, "");
  const parts = raw.split("/").filter(Boolean);
  if (parts.length < 2) return null;
  let owner = parts[0];
  let repo = parts[1];
  if (repo.endsWith(".git")) repo = repo.slice(0, -4);
  if (!/^[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?$/.test(owner)) return null;
  if (!/^[A-Za-z0-9._-]+$/.test(repo) || repo === "." || repo === "..") return null;
  if (parts.length > 2) {
    // Allow links like /owner/repo/tree/main but reject arbitrary deep paths.
    const tail = parts[2];
    if (!["tree", "blob", "issues", "pulls", "actions"].includes(tail)) return null;
  }
  return `${owner}/${repo}`;
}

function isValidEmail(value: string): boolean {
  return value.length <= 320 && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(value);
}

function metadataFromRepository(repo: GitHubRepository): GitHubRepositoryMetadata {
  let permissions: Record<string, boolean> | null = null;
  if (repo.permissions) {
    permissions = {};
    for (const key of ["admin", "maintain", "push", "triage", "pull"]) {
      const value = repo.permissions[key as keyof typeof repo.permissions];
      if (typeof value === "boolean") permissions[key] = value;
    }
  }
  return {
    private: repo.private,
    default_branch: repo.default_branch,
    html_url: repo.html_url,
    permissions,
  };
}

export async function publicGitHubAdminConfig(
  env: Env,
  record: GitHubAdminConfigRecord | null,
): Promise<GitHubAdminConfigPublic> {
  let deployAccountsConfigured = 0;
  try {
    deployAccountsConfigured = (await resolveGitHubPatIndices(env)).length;
  } catch {
    deployAccountsConfigured = 0;
  }
  return {
    configured: Boolean(record),
    source: record ? "admin" : "env",
    admin_login: record?.login ?? null,
    email: record?.email ?? null,
    repository: record?.repository ?? envRepository(env),
    repository_private: record?.repository_metadata.private ?? null,
    repository_default_branch: record?.repository_metadata.default_branch ?? null,
    repository_html_url: record?.repository_metadata.html_url ?? null,
    repository_permissions: record?.repository_metadata.permissions ?? null,
    token_configured: Boolean(record),
    token_write_only: true,
    validated_at: record?.validated_at ?? null,
    created_at: record?.created_at ?? null,
    updated_at: record?.updated_at ?? null,
    deploy_accounts_configured: deployAccountsConfigured,
    admin_account_cannot_deploy: true,
  };
}

export async function resolveRepository(env: Env): Promise<string> {
  const record = await getStoredGitHubAdminConfig(env);
  return record?.repository ?? envRepository(env);
}

export interface AdminGitHubContext {
  record: GitHubAdminConfigRecord | null;
  token: string | null;
  repository: string;
}

export async function resolveAdminGitHubContext(env: Env): Promise<AdminGitHubContext> {
  const record = await getStoredGitHubAdminConfig(env);
  if (!record) {
    return { record: null, token: null, repository: envRepository(env) };
  }
  const token = await decryptGitHubToken(env, record.token_encrypted);
  return { record, token, repository: record.repository };
}

/**
 * Return true when an account identity/credential belongs to the configured
 * repository-admin account. Such accounts/tokens may manage repository access
 * but must never create, start, stop or inspect Codespaces.
 */
export function isRepositoryAdminAccount(
  admin: AdminGitHubContext,
  login: string | null | undefined,
  role?: string | null,
  token?: string | null,
): boolean {
  if (role === "repository_admin") return true;
  const adminLogin = admin.record?.login;
  if (adminLogin && login && adminLogin.toLowerCase() === login.toLowerCase()) return true;
  if (token && admin.token && timingSafeEqual(token, admin.token)) return true;
  return false;
}

export async function isRepositoryAdminToken(
  env: Env,
  token: string,
  context?: AdminGitHubContext,
): Promise<boolean> {
  if (!token) return false;
  const admin = context ?? await resolveAdminGitHubContext(env);
  return isRepositoryAdminAccount(admin, null, undefined, token);
}

export interface DeployRepositoryAccessResult {
  result: GitHubResult<GitHubRepository>;
  repaired: boolean;
  admin_invite_attempted: boolean;
  admin_invite_error: string | null;
}

/**
 * Verify a deploy account can reach the configured private repository. The
 * stored admin account may only be used for repository/account management:
 * it verifies repository existence and invites the deploy account as a
 * collaborator. Codespace operations always use the deploy token.
 */
export async function ensureDeployRepositoryAccess(
  env: Env,
  token: string,
  login: string,
  repository: string,
  adminContext?: AdminGitHubContext,
): Promise<DeployRepositoryAccessResult> {
  const admin = adminContext ?? await resolveAdminGitHubContext(env);
  if (isRepositoryAdminAccount(admin, login, undefined, token)) {
    return {
      result: {
        ok: false,
        status: 403,
        data: null,
        error: "The repository-admin GitHub account cannot be used to deploy Codespaces",
        rateLimited: false,
      },
      repaired: false,
      admin_invite_attempted: false,
      admin_invite_error: "Admin GitHub account cannot be used as a deploy account",
    };
  }
  const initial = await getRepository(token, repository);
  if (initial.ok) {
    return { result: initial, repaired: false, admin_invite_attempted: false, admin_invite_error: null };
  }
  if (initial.rateLimited || (initial.status !== 403 && initial.status !== 404)) {
    return { result: initial, repaired: false, admin_invite_attempted: false, admin_invite_error: null };
  }
  if (!login || !admin.record || !admin.token) {
    return { result: initial, repaired: false, admin_invite_attempted: false, admin_invite_error: null };
  }
  const adminRepo = await getRepository(admin.token, repository);
  if (!adminRepo.ok || !adminRepo.data) {
    return {
      result: initial,
      repaired: false,
      admin_invite_attempted: false,
      admin_invite_error: `Admin GitHub account ${admin.record.login} cannot access repository ${repository}${adminRepo.error ? `: ${adminRepo.error}` : ""}`,
    };
  }
  const invite = await addRepositoryCollaborator(admin.token, repository, login, "push");
  if (!invite.ok) {
    const detail = invite.error ?? `HTTP ${invite.status}`;
    return {
      result: {
        ...initial,
        error: `${initial.error ?? `Repository ${repository} is not accessible`}; admin invite failed: ${sanitizeText(detail, 400)}`,
      },
      repaired: false,
      admin_invite_attempted: true,
      admin_invite_error: `Admin GitHub account ${admin.record.login} could not grant repository access to ${login}: ${sanitizeText(detail, 400)}`,
    };
  }

  const invitations = await listRepositoryInvitations(token);
  let inviteAcceptError: string | null = null;
  if (invitations.ok && invitations.data) {
    const matching = invitations.data.filter(
      (item) => item.repository.toLowerCase() === repository.toLowerCase(),
    );
    for (const invitation of matching) {
      const accepted = await acceptRepositoryInvitation(token, invitation.id);
      if (!accepted.ok && !inviteAcceptError) {
        inviteAcceptError = accepted.error ?? `HTTP ${accepted.status}`;
      }
    }
  } else if (!invitations.ok) {
    inviteAcceptError = invitations.error ?? `HTTP ${invitations.status}`;
  }

  const recheck = await getRepository(token, repository);
  if (recheck.ok) {
    return { result: recheck, repaired: true, admin_invite_attempted: true, admin_invite_error: null };
  }
  const reason = inviteAcceptError
    ?? (invitations.ok && invitations.data && invitations.data.length === 0
      ? "no pending invitation was found and repository access has not propagated yet"
      : invitations.ok
        ? "the repository invitation could not be accepted"
        : "repository invitation lookup failed");
  return {
    result: {
      ...recheck,
      error: `Admin GitHub account ${admin.record.login} invited ${login} to ${repository}, but the deploy account still cannot access it: ${sanitizeText(reason, 400)}`,
    },
    repaired: false,
    admin_invite_attempted: true,
    admin_invite_error: sanitizeText(reason, 400),
  };
}

export interface GitHubConfigInput {
  admin_login?: unknown;
  login?: unknown;
  repository?: unknown;
  repository_url?: unknown;
  email?: unknown;
  token?: unknown;
}

type ConfigSaveFailure = { ok: false; status: number; code: string; message: string };

export async function saveGitHubAdminConfig(
  env: Env,
  input: GitHubConfigInput,
): Promise<{ ok: true; config: GitHubAdminConfigPublic; record: GitHubAdminConfigRecord } | ConfigSaveFailure> {
  const rawLogin = input.admin_login ?? input.login;
  const rawRepository = input.repository ?? input.repository_url;
  const rawEmail = input.email;
  const rawToken = input.token;
  const loginInput = typeof rawLogin === "string" ? rawLogin.trim() : "";
  const repositoryInput = typeof rawRepository === "string" ? rawRepository.trim() : "";
  const emailInput = typeof rawEmail === "string" ? rawEmail.trim() : "";
  const tokenInput = typeof rawToken === "string" ? rawToken.trim() : "";

  if (!loginInput) {
    return { ok: false, status: 400, code: "admin_login_required", message: "Admin GitHub account is required" };
  }
  if (!repositoryInput) {
    return { ok: false, status: 400, code: "repository_required", message: "Repository link is required" };
  }
  if (!emailInput || !isValidEmail(emailInput)) {
    return { ok: false, status: 400, code: "email_invalid", message: "A valid email address is required" };
  }
  const repository = normalizeGitHubRepositoryInput(repositoryInput);
  if (!repository) {
    return {
      ok: false,
      status: 400,
      code: "repository_invalid",
      message: "Repository link must point to a GitHub repository (https://github.com/owner/repo or owner/repo)",
    };
  }

  const existing = await getStoredGitHubAdminConfig(env);
  let token = tokenInput;
  if (!token) {
    if (!existing) {
      return { ok: false, status: 400, code: "token_required", message: "A GitHub access token is required" };
    }
    const decrypted = await decryptGitHubToken(env, existing.token_encrypted);
    if (!decrypted) {
      return {
        ok: false,
        status: 409,
        code: "stored_token_unavailable",
        message: "The stored GitHub token cannot be read with the current encryption key; enter the token again",
      };
    }
    token = decrypted;
  }

  const validation = await validateGitHubToken(token);
  if (!validation.ok) {
    return {
      ok: false,
      status: validation.rateLimited ? 429 : 422,
      code: "github_token_invalid",
      message: `GitHub rejected the access token: ${sanitizeText(validation.error, 500)}`,
    };
  }
  if (validation.user.login.toLowerCase() !== loginInput.toLowerCase()) {
    return {
      ok: false,
      status: 422,
      code: "github_account_mismatch",
      message: `Admin GitHub account does not match the token owner (${validation.user.login})`,
    };
  }

  const repoResult = await getRepository(token, repository);
  if (!repoResult.ok || !repoResult.data) {
    const detail = repoResult.status === 404
      ? `Repository ${repository} was not found or is not accessible by the admin GitHub account ${validation.user.login}`
      : repoResult.status === 403
        ? `Admin GitHub account ${validation.user.login} does not have permission to access repository ${repository}`
        : `Repository lookup failed: ${sanitizeText(repoResult.error ?? `HTTP ${repoResult.status}`, 500)}`;
    return {
      ok: false,
      status: repoResult.rateLimited || repoResult.status === 429 ? 429 : 422,
      code: "repository_access_failed",
      message: detail,
    };
  }
  const repo = repoResult.data;
  if (!repo.private) {
    return {
      ok: false,
      status: 422,
      code: "repository_not_private",
      message: "The configured repository must be private",
    };
  }
  const permissions = metadataFromRepository(repo).permissions;
  if (!permissions || permissions.admin !== true) {
    return {
      ok: false,
      status: 422,
      code: "repository_admin_required",
      message: "The admin GitHub token needs admin permission on the repository so the Worker can manage repository access for deploy accounts",
    };
  }

  let encrypted: EncryptedSecret;
  try {
    encrypted = await encryptGitHubToken(env, token);
  } catch (err) {
    return {
      ok: false,
      status: 503,
      code: "token_encryption_unavailable",
      message: errorMessage(err),
    };
  }
  const now = nowIso();
  const record: GitHubAdminConfigRecord = {
    login: validation.user.login,
    email: emailInput,
    repository: repo.full_name || repository,
    token_encrypted: encrypted,
    repository_metadata: metadataFromRepository(repo),
    created_at: existing?.created_at ?? now,
    updated_at: now,
    validated_at: now,
  };
  try {
    await persistGitHubAdminConfig(env, record);
  } catch (err) {
    return { ok: false, status: 503, code: "config_store_failed", message: errorMessage(err) };
  }
  return { ok: true, config: await publicGitHubAdminConfig(env, record), record };
}

export async function handleGetGitHubAdminConfig(env: Env): Promise<Response> {
  const record = await getStoredGitHubAdminConfig(env);
  return jsonResponse({ ok: true, config: await publicGitHubAdminConfig(env, record) });
}

export async function handlePutGitHubAdminConfig(request: Request, env: Env): Promise<Response> {
  let body: Record<string, unknown> = {};
  try {
    const parsed = await request.json();
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
      body = parsed as Record<string, unknown>;
    }
  } catch {
    // Validate as empty below.
  }
  const result = await saveGitHubAdminConfig(env, body as GitHubConfigInput);
  if (!result.ok) {
    return errorResponse(result.code, result.message, result.status);
  }
  return jsonResponse({
    ok: true,
    config: result.config,
    repository_access_verified: true,
    token_write_only: true,
  });
}

export async function handleDeleteGitHubAdminConfig(env: Env): Promise<Response> {
  const deleted = await deleteGitHubAdminConfig(env);
  const record = await getStoredGitHubAdminConfig(env);
  return jsonResponse({
    ok: true,
    deleted,
    config: await publicGitHubAdminConfig(env, record),
  });
}
