import type { Env, GitHubAccount } from "./types.ts";
import { nowIso } from "./types.ts";
import {
  listCodespaces,
  maxRunnersPerAccount,
  repositoryTemplateFromEnv,
  validateGitHubToken,
} from "./github.ts";
import { resolveGitHubPatIndices, resolveGitHubTokenForPatIndex } from "./github_tokens.ts";
import {
  ensureDeployRepositoryAccess,
  isRepositoryAdminAccount,
  resolveAdminGitHubContext,
  type AdminGitHubContext,
} from "./github_admin.ts";
import { doJson, fleetStub } from "./operations.ts";

export interface AccountRefreshSummary {
  repository: string;
  accounts: GitHubAccount[];
  authorized: number;
  invalid: number;
  rate_limited: number;
  repository_unavailable: number;
  admin_blocked: number;
  codespaces_in_repo: number;
  errors: Array<{ pat_index: number; login: string | null; error: string }>;
}

export async function listAccountsFromDO(env: Env): Promise<GitHubAccount[]> {
  const result = await doJson<{ ok: boolean; accounts?: GitHubAccount[] }>(fleetStub(env), "/_do/accounts");
  return result.data.accounts ?? [];
}

export async function upsertAccountFromDO(env: Env, account: Partial<GitHubAccount>): Promise<GitHubAccount> {
  const result = await doJson<{ ok: boolean; account: GitHubAccount }>(
    fleetStub(env),
    "/_do/account/upsert",
    "POST",
    account,
  );
  return result.data.account;
}

export async function refreshGitHubAccounts(
  env: Env,
  repository: string,
  adminContextArg?: AdminGitHubContext,
): Promise<AccountRefreshSummary> {
  const existing = await listAccountsFromDO(env);
  const byIndex = new Map<number, GitHubAccount>();
  for (const account of existing) byIndex.set(account.pat_index, account);
  const indices = await resolveGitHubPatIndices(env);
  const maxRunners = maxRunnersPerAccount(env);
  const templateRepository = repositoryTemplateFromEnv(env);
  const accounts: GitHubAccount[] = [];
  const errors: Array<{ pat_index: number; login: string | null; error: string }> = [];
  let authorized = 0;
  let invalid = 0;
  let rateLimitedCount = 0;
  let repositoryUnavailable = 0;
  let adminBlocked = 0;
  let codespacesInRepo = 0;
  const adminContext: AdminGitHubContext = adminContextArg ?? await resolveAdminGitHubContext(env);

  for (const patIndex of indices) {
    const token = (await resolveGitHubTokenForPatIndex(env, patIndex))?.token ?? null;
    const prior = byIndex.get(patIndex);
    const id = prior?.id ?? `github-pat-${patIndex}`;
    if (!token) {
      invalid += 1;
      accounts.push(await upsertAccountFromDO(env, {
        id,
        login: prior?.login ?? `token-${patIndex}`,
        email: prior?.email ?? null,
        pat_index: patIndex,
        authorization_status: "revoked",
        eligibility: "ineligible",
        max_runners: maxRunners,
        last_health_check: nowIso(),
      }));
      continue;
    }

    const validation = await validateGitHubToken(token);
    if (!validation.ok) {
      const rateLimitedStatus = validation.status === 429 || validation.rateLimited;
      const revoked = validation.status === 401 || validation.status === 403 && !validation.rateLimited;
      const status = rateLimitedStatus ? "rate_limited" : revoked ? "revoked" : "pending";
      if (rateLimitedStatus) rateLimitedCount += 1;
      else invalid += 1;
      errors.push({ pat_index: patIndex, login: prior?.login ?? null, error: validation.error });
      accounts.push(await upsertAccountFromDO(env, {
        id,
        login: prior?.login ?? `token-${patIndex}`,
        email: prior?.email ?? null,
        pat_index: patIndex,
        authorization_status: status,
        eligibility: rateLimitedStatus ? "rate_limited" : "ineligible",
        max_runners: maxRunners,
        last_health_check: nowIso(),
        provisioning_failures: prior?.provisioning_failures ?? 0,
      }));
      continue;
    }

    const login = validation.user.login;
    // If a PAT secret now resolves to a different GitHub account, treat as a new account record.
    const idForLogin = prior && prior.login === login ? id : `github-pat-${patIndex}`;
    const isAdminAccount = isRepositoryAdminAccount(adminContext, login, prior?.role, token);
    if (isAdminAccount) {
      adminBlocked += 1;
      const reason = "Admin GitHub account is reserved for repository management and cannot deploy Codespaces";
      errors.push({ pat_index: patIndex, login, error: reason });
      accounts.push(await upsertAccountFromDO(env, {
        id: idForLogin,
        login,
        email: validation.user.email,
        pat_index: patIndex,
        role: "repository_admin",
        authorization_status: "ineligible",
        eligibility: "ineligible",
        available_codespaces: 0,
        max_runners: maxRunners,
        usage_info: {
          repository,
          repository_admin: true,
          deployment_blocked: true,
          deployment_block_reason: reason,
          repository_access: false,
          codespaces_in_repo: 0,
          checked_at: nowIso(),
        },
        last_health_check: nowIso(),
        provisioning_failures: prior?.provisioning_failures ?? 0,
      }));
      continue;
    }
    const access = await ensureDeployRepositoryAccess(env, token, login, repository, adminContext);
    const repositoryResult = access.result;
    if (!repositoryResult.ok || !repositoryResult.data) {
      const repoRateLimited = repositoryResult.rateLimited || repositoryResult.status === 429;
      let message = repositoryResult.status === 404
        ? `Repository ${repository} was not found or is not accessible by GitHub account ${login}`
        : repositoryResult.status === 403 && !repoRateLimited
          ? `GitHub account ${login} does not have permission to access repository ${repository}`
          : `Repository ${repository} lookup failed for ${login}: ${repositoryResult.error ?? `HTTP ${repositoryResult.status}`}`;
      if (access.admin_invite_error) message = `${message} (${access.admin_invite_error})`;
      const autoCreatePending = !repoRateLimited && repositoryResult.status === 404 && Boolean(templateRepository);
      if (autoCreatePending) {
        errors.push({
          pat_index: patIndex,
          login,
          error: `${message}; will attempt creation from template ${templateRepository} during provisioning`,
        });
      } else {
        errors.push({ pat_index: patIndex, login, error: message });
        if (repoRateLimited) rateLimitedCount += 1;
        else repositoryUnavailable += 1;
      }
      accounts.push(await upsertAccountFromDO(env, {
        id: idForLogin,
        login,
        email: validation.user.email,
        pat_index: patIndex,
        authorization_status: autoCreatePending ? "authorized" : repoRateLimited ? "rate_limited" : "ineligible",
        eligibility: autoCreatePending ? "unknown" : repoRateLimited ? "rate_limited" : "ineligible",
        available_codespaces: 0,
        max_runners: maxRunners,
        usage_info: {
          repository,
          repository_access: false,
          repository_http_status: repositoryResult.status,
          repository_error: message,
          repository_access_repaired: access.repaired,
          admin_invite_attempted: access.admin_invite_attempted,
          ...(access.admin_invite_error ? { admin_invite_error: access.admin_invite_error } : {}),
          ...(autoCreatePending ? { repository_auto_create_template: templateRepository } : {}),
          codespaces_in_repo: 0,
          total_codespaces: 0,
          active_codespaces: 0,
          stopped_codespaces: 0,
          checked_at: nowIso(),
        },
        last_health_check: nowIso(),
        provisioning_failures: prior?.provisioning_failures ?? 0,
      }));
      if (autoCreatePending) authorized += 1;
      continue;
    }
    const repositoryInfo = repositoryResult.data;
    let availableInRepo = 0;
    let activeCount = 0;
    let stoppedCount = 0;
    let totalCount = 0;
    let eligibility: GitHubAccount["eligibility"] = "eligible";
    let authorizationStatus: GitHubAccount["authorization_status"] = "authorized";
    const inventory = await listCodespaces(token);
    if (inventory.ok && inventory.data) {
      const repoItems = inventory.data.filter((item) => !item.repository || item.repository === repository);
      availableInRepo = repoItems.length;
      totalCount = inventory.data.length;
      activeCount = repoItems.filter((item) => ["Available", "active"].includes(item.state)).length;
      stoppedCount = repoItems.filter((item) => ["Shutdown", "Stopped", "shutdown", "stopped"].includes(item.state)).length;
      codespacesInRepo += availableInRepo;
    } else if (inventory.rateLimited || inventory.status === 429) {
      eligibility = "rate_limited";
      authorizationStatus = "rate_limited";
      rateLimitedCount += 1;
      errors.push({ pat_index: patIndex, login, error: inventory.error ?? "GitHub rate limited" });
    } else {
      // Token is valid even if inventory failed transiently.
      eligibility = "unknown";
      errors.push({ pat_index: patIndex, login, error: inventory.error ?? "Codespace inventory failed" });
    }
    if (authorizationStatus === "authorized") authorized += 1;

    accounts.push(await upsertAccountFromDO(env, {
      id: idForLogin,
      login,
      email: validation.user.email,
      pat_index: patIndex,
      authorization_status: authorizationStatus,
      eligibility,
      available_codespaces: availableInRepo,
      max_runners: maxRunners,
      usage_info: {
        codespaces_in_repo: availableInRepo,
        total_codespaces: totalCount,
        active_codespaces: activeCount,
        stopped_codespaces: stoppedCount,
        checked_at: nowIso(),
        repository: repositoryInfo.full_name,
        repository_access: true,
        repository_access_repaired: access.repaired,
        admin_invite_attempted: access.admin_invite_attempted,
        repository_private: repositoryInfo.private,
        repository_default_branch: repositoryInfo.default_branch,
        repository_permissions: repositoryInfo.permissions,
        repository_html_url: repositoryInfo.html_url,
      },
      last_health_check: nowIso(),
    }));
  }

  // Revoke accounts whose PAT secret was removed.
  const activeIndices = new Set(indices);
  for (const prior of existing) {
    if (!activeIndices.has(prior.pat_index)) {
      invalid += 1;
      accounts.push(await upsertAccountFromDO(env, {
        ...prior,
        authorization_status: "revoked",
        eligibility: "ineligible",
        last_health_check: nowIso(),
      }));
    }
  }

  return {
    repository,
    accounts,
    authorized,
    invalid,
    rate_limited: rateLimitedCount,
    repository_unavailable: repositoryUnavailable,
    admin_blocked: adminBlocked,
    codespaces_in_repo: codespacesInRepo,
    errors,
  };
}

export async function selectAccount(
  env: Env,
  options: { reserve?: boolean; exclude_logins?: string[] } = {},
): Promise<GitHubAccount | null> {
  const result = await doJson<{ ok: boolean; account?: GitHubAccount }>(
    fleetStub(env),
    "/_do/account/select",
    "POST",
    { reserve: options.reserve ?? false, exclude_logins: options.exclude_logins ?? [] },
  );
  return result.data.ok ? result.data.account ?? null : null;
}

export async function selectAccountOrNull(env: Env): Promise<GitHubAccount | null> {
  const result = await doJson<{ ok: boolean; account?: GitHubAccount }>(
    fleetStub(env),
    "/_do/account/select",
    "POST",
    { reserve: false },
  );
  return result.data.ok ? result.data.account ?? null : null;
}

export async function releaseAccountReservation(env: Env, login: string | null | undefined): Promise<void> {
  if (!login) return;
  await doJson(fleetStub(env), "/_do/account/release", "POST", { login });
}

export async function recordProvisioning(
  env: Env,
  login: string,
  success: boolean,
  created: boolean,
): Promise<void> {
  await doJson(fleetStub(env), "/_do/account/record-provisioning", "POST", {
    login,
    success,
    created,
  });
}
