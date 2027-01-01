import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { GitHubAccount } from "./types.ts";
import { nowIso } from "./types.ts";

export async function handleFleetAccountRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
): Promise<Response | null> {
  if (pathname === "/_do/account/upsert" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as Partial<GitHubAccount>;
    if (!body.login || typeof body.login !== "string") {
      return json({ ok: false, error: { code: "invalid_account", message: "login required" } }, 400);
    }
    const patIndex = typeof body.pat_index === "number" ? body.pat_index : 0;
    const id = typeof body.id === "string" && body.id
      ? body.id
      : `env-token-${patIndex}`;
    const index = ctx.accounts.findIndex(
      (a) => a.id === id || a.login === body.login || (patIndex > 0 && a.pat_index === patIndex),
    );
    const existing = index >= 0 ? ctx.accounts[index] : null;
    const provided = Object.fromEntries(
      Object.entries(body).filter(([, value]) => value !== undefined),
    ) as Partial<GitHubAccount>;
    const account: GitHubAccount = {
      id: existing?.id ?? id,
      login: body.login,
      email: body.email ?? existing?.email ?? null,
      pat_index: patIndex || existing?.pat_index || 0,
      role: provided.role ?? existing?.role ?? "deploy",
      authorization_status: provided.authorization_status ?? existing?.authorization_status ?? "authorized",
      eligibility: provided.eligibility ?? existing?.eligibility ?? "unknown",
      available_codespaces: provided.available_codespaces ?? existing?.available_codespaces ?? 0,
      runner_allocation: provided.runner_allocation ?? existing?.runner_allocation ?? 0,
      max_runners: provided.max_runners ?? existing?.max_runners ?? 1,
      usage_info: provided.usage_info ?? existing?.usage_info ?? {},
      last_health_check: provided.last_health_check ?? existing?.last_health_check ?? null,
      last_successful_provisioning: provided.last_successful_provisioning ?? existing?.last_successful_provisioning ?? null,
      provisioning_failures: provided.provisioning_failures ?? existing?.provisioning_failures ?? 0,
      created_at: existing?.created_at ?? nowIso(),
      updated_at: nowIso(),
    };
    // The repository-admin account may never host Codespaces, even if a stale
    // or misconfigured GITHUB_TOKEN_N secret resolves to the same account.
    const adminLogin = ctx.githubAdminConfig?.login.toLowerCase() ?? null;
    if (account.role === "repository_admin" || (adminLogin && account.login.toLowerCase() === adminLogin)) {
      account.role = "repository_admin";
      account.authorization_status = "ineligible";
      account.eligibility = "ineligible";
      account.available_codespaces = 0;
      account.runner_allocation = 0;
      account.usage_info = {
        ...account.usage_info,
        repository_admin: true,
        deployment_blocked: true,
        deployment_block_reason: "Admin GitHub account cannot deploy Codespaces; use a separate deploy account token",
      };
    }
    if (index >= 0) ctx.accounts[index] = account;
    else ctx.accounts.push(account);
    await ctx.persistAccounts();
    return json({ ok: true, account });
  }

  if (pathname === "/_do/account/delete" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { id?: string; login?: string };
    const before = ctx.accounts.length;
    ctx.accounts = ctx.accounts.filter((a) => {
      if (body.id && a.id === body.id) return false;
      if (body.login && a.login === body.login) return false;
      return true;
    });
    if (ctx.accounts.length !== before) await ctx.persistAccounts();
    return json({ ok: true, deleted: before - ctx.accounts.length });
  }

  if (pathname === "/_do/account/select" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { exclude_logins?: string[]; reserve?: boolean };
    const excluded = new Set((body.exclude_logins ?? []).map((login) => String(login)));
    const adminLogin = ctx.githubAdminConfig?.login.toLowerCase() ?? null;
    const eligible = ctx.accounts.filter(
      (a) => a.role !== "repository_admin"
        && (!adminLogin || a.login.toLowerCase() !== adminLogin)
        && a.authorization_status === "authorized"
        && (a.eligibility === "eligible" || a.eligibility === "unknown")
        && a.runner_allocation < Math.max(1, a.max_runners || 1)
        && !excluded.has(a.login),
    );
    if (eligible.length === 0) {
      return json({
        ok: false,
        error: { code: "no_eligible_account", message: "No eligible GitHub account available" },
      }, 409);
    }
    const repositoryRank = (account: GitHubAccount): number =>
      account.usage_info?.repository_access === false ? 1 : 0;
    eligible.sort((a, b) => {
      const repository = repositoryRank(a) - repositoryRank(b);
      if (repository !== 0) return repository;
      const allocation = (a.runner_allocation || 0) - (b.runner_allocation || 0);
      if (allocation !== 0) return allocation;
      return String(a.last_successful_provisioning ?? "").localeCompare(String(b.last_successful_provisioning ?? ""));
    });
    const chosen = eligible[0];
    if (body.reserve) {
      chosen.runner_allocation = (chosen.runner_allocation || 0) + 1;
      chosen.updated_at = nowIso();
      await ctx.persistAccounts();
    }
    return json({ ok: true, account: chosen });
  }

  if (pathname === "/_do/account/release" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { login?: string };
    const account = ctx.accounts.find((a) => a.login === body.login);
    if (account && (account.runner_allocation || 0) > 0) {
      account.runner_allocation = (account.runner_allocation || 0) - 1;
      account.updated_at = nowIso();
      await ctx.persistAccounts();
    }
    return json({ ok: true, account: account ?? null });
  }

  if (pathname === "/_do/account/get" && request.method === "GET") {
    const login = new URL(request.url).searchParams.get("login") ?? "";
    const account = ctx.accounts.find((a) => a.login === login) ?? null;
    return json({ ok: true, account });
  }

  if (pathname === "/_do/account/record-provisioning" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      login?: string;
      success?: boolean;
      created?: boolean;
      codespace_id?: string;
    };
    const account = ctx.accounts.find((a) => a.login === body.login);
    if (!account) {
      return json({ ok: false, error: { code: "account_not_found", message: "GitHub account not found" } }, 404);
    }
    if (account.role === "repository_admin" || ctx.githubAdminConfig?.login.toLowerCase() === account.login.toLowerCase()) {
      return json(
        {
          ok: false,
          error: {
            code: "admin_account_not_deployable",
            message: "Admin GitHub account cannot deploy Codespaces",
          },
        },
        409,
      );
    }
    if (body.success) {
      account.last_successful_provisioning = nowIso();
      account.provisioning_failures = 0;
      if (body.created !== false) account.runner_allocation = (account.runner_allocation || 0) + 1;
    } else {
      account.provisioning_failures = (account.provisioning_failures || 0) + 1;
    }
    account.updated_at = nowIso();
    await ctx.persistAccounts();
    return json({ ok: true, account });
  }

  return null;
}
