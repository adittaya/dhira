import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { GitHubAdminConfigRecord } from "./types.ts";
import { nowIso } from "./types.ts";

/**
 * Internal Fleet DO routes for the admin-managed GitHub repository/account
 * configuration. The record stores only an AES-GCM encrypted token; plaintext
 * tokens are decrypted in the Worker only for outbound GitHub API calls.
 */
export async function handleFleetGitHubRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
): Promise<Response | null> {
  if (pathname === "/_do/github-config" && request.method === "GET") {
    return json({ ok: true, config: ctx.githubAdminConfig });
  }

  if (pathname === "/_do/github-config" && request.method === "PUT") {
    const body = (await request.json().catch(() => ({}))) as Partial<GitHubAdminConfigRecord>;
    if (!body.login || !body.repository || !body.token_encrypted) {
      return json(
        { ok: false, error: { code: "invalid_github_config", message: "Incomplete GitHub configuration" } },
        400,
      );
    }
    const record: GitHubAdminConfigRecord = {
      login: String(body.login),
      email: String(body.email ?? ""),
      repository: String(body.repository),
      token_encrypted: body.token_encrypted,
      repository_metadata: body.repository_metadata ?? {
        private: true,
        default_branch: null,
        html_url: null,
        permissions: null,
      },
      created_at: typeof body.created_at === "string" && body.created_at ? body.created_at : nowIso(),
      updated_at: nowIso(),
      validated_at: typeof body.validated_at === "string" && body.validated_at ? body.validated_at : nowIso(),
    };
    ctx.githubAdminConfig = record;

    // The repository-admin account must never remain deployable even if the
    // same account was previously configured as a GITHUB_TOKEN_N secret.
    const adminLogin = record.login.toLowerCase();
    let accountsChanged = false;
    for (const account of ctx.accounts) {
      if (account.login.toLowerCase() !== adminLogin) continue;
      account.role = "repository_admin";
      account.authorization_status = "ineligible";
      account.eligibility = "ineligible";
      account.available_codespaces = 0;
      account.usage_info = {
        ...(account.usage_info ?? {}),
        repository_admin: true,
        deployment_blocked: true,
        deployment_block_reason: "Admin GitHub account cannot deploy Codespaces; use a separate deploy account token",
      };
      account.updated_at = nowIso();
      accountsChanged = true;
    }
    if (accountsChanged) await ctx.persistAccounts();
    await ctx.persistGithubAdminConfig();
    return json({ ok: true, config: record });
  }

  if (pathname === "/_do/github-config" && request.method === "DELETE") {
    const existed = Boolean(ctx.githubAdminConfig);
    ctx.githubAdminConfig = null;
    await ctx.persistGithubAdminConfig();
    return json({ ok: true, deleted: existed });
  }

  return null;
}
