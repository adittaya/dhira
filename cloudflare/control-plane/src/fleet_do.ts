import type {
  Env, FleetOperation, FleetStats, GitHubAccount, GitHubAdminConfigRecord, LeaseRecord, RunnerState, TokenSession,
} from "./types.ts";
import { handleFleetAccountRoute } from "./fleet_accounts.ts";
import { handleFleetGitHubRoute } from "./fleet_github.ts";
import { handleFleetRunnerRoute } from "./fleet_runners.ts";
import { handleFleetTokenRoute } from "./fleet_tokens.ts";
import { handleFleetOperationRoute } from "./fleet_operations.ts";
import { handleFleetSessionRoute } from "./fleet_sessions.ts";

export interface RuntimeSyncRecord {
  runner_id: string;
  config_version: number;
  last_synced_at: string;
  last_error: string | null;
  keys_count: number;
}

export interface FleetContext {
  state: DurableObjectState;
  env: Env;
  accounts: GitHubAccount[];
  runners: Record<string, RunnerState>;
  leases: Record<string, LeaseRecord>;
  tokens: Record<string, TokenSession>;
  operations: Record<string, FleetOperation>;
  configVersion: number;
  runtimeSync: Record<string, RuntimeSyncRecord>;
  githubAdminConfig: GitHubAdminConfigRecord | null;
  persistAccounts(): Promise<void>;
  persistGithubAdminConfig(): Promise<void>;
  persistRunners(): Promise<void>;
  persistLeases(): Promise<void>;
  persistTokens(): Promise<void>;
  persistOperations(): Promise<void>;
  persistConfigMeta(): Promise<void>;
  cacheRunner(runner: RunnerState): Promise<void>;
}

/**
 * Authoritative fleet store: accounts, runners, leases, token session hashes
 * and durable operation outbox. KV is a read-through cache only.
 */
export class CodespaceFleetCoordinator implements DurableObject, FleetContext {
  state: DurableObjectState;
  env: Env;
  accounts: GitHubAccount[] = [];
  runners: Record<string, RunnerState> = {};
  leases: Record<string, LeaseRecord> = {};
  tokens: Record<string, TokenSession> = {};
  operations: Record<string, FleetOperation> = {};
  configVersion = 0;
  runtimeSync: Record<string, RuntimeSyncRecord> = {};
  githubAdminConfig: GitHubAdminConfigRecord | null = null;
  private loaded = false;

  constructor(state: DurableObjectState, env: Env) {
    this.state = state;
    this.env = env;
    state.blockConcurrencyWhile(async () => {
      await this.load();
    });
  }

  private async load(): Promise<void> {
    if (this.loaded) return;
    this.accounts = (await this.state.storage.get<GitHubAccount[]>("accounts")) ?? [];
    this.runners = (await this.state.storage.get<Record<string, RunnerState>>("runners")) ?? {};
    this.leases = (await this.state.storage.get<Record<string, LeaseRecord>>("leases")) ?? {};
    this.tokens = (await this.state.storage.get<Record<string, TokenSession>>("tokens")) ?? {};
    this.operations = (await this.state.storage.get<Record<string, FleetOperation>>("operations")) ?? {};
    this.configVersion = (await this.state.storage.get<number>("config_version")) ?? 0;
    this.runtimeSync = (await this.state.storage.get<Record<string, RuntimeSyncRecord>>("runtime_sync")) ?? {};
    this.githubAdminConfig = (await this.state.storage.get<GitHubAdminConfigRecord>("github_admin_config")) ?? null;
    this.loaded = true;
  }

  async persistAccounts(): Promise<void> {
    await this.state.storage.put("accounts", this.accounts);
  }

  async persistRunners(): Promise<void> {
    await this.state.storage.put("runners", this.runners);
  }

  async persistLeases(): Promise<void> {
    await this.state.storage.put("leases", this.leases);
  }

  async persistTokens(): Promise<void> {
    await this.state.storage.put("tokens", this.tokens);
  }

  async persistOperations(): Promise<void> {
    await this.state.storage.put("operations", this.operations);
  }

  async persistConfigMeta(): Promise<void> {
    await this.state.storage.put("config_version", this.configVersion);
    await this.state.storage.put("runtime_sync", this.runtimeSync);
  }

  async persistGithubAdminConfig(): Promise<void> {
    if (this.githubAdminConfig) {
      await this.state.storage.put("github_admin_config", this.githubAdminConfig);
    } else {
      await this.state.storage.delete("github_admin_config");
    }
  }

  async cacheRunner(runner: RunnerState): Promise<void> {
    try {
      if (this.env?.CONFIG_KV) {
        await this.env.CONFIG_KV.put(`runner:${runner.id}`, JSON.stringify(runner));
      }
    } catch {
      // KV is a read-through cache only; DO storage remains authoritative.
    }
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;
    await this.load();
    try {
      if (pathname === "/_do/state" && request.method === "GET") {
        return json({
          ok: true,
          accounts: this.accounts,
          runners: Object.values(this.runners),
          leases: this.leases,
          tokens: Object.values(this.tokens).map((session) => ({ ...session, token_hash: "[REDACTED]" })),
          operations: Object.values(this.operations).map((op) => ({ ...op, events: undefined })),
        });
      }
      if ((pathname === "/_do/runners" || pathname === "/_do/runner/list") && request.method === "GET") {
        const runners = Object.values(this.runners).sort((a, b) => (b.updated_at ?? "").localeCompare(a.updated_at ?? ""));
        return json({ ok: true, runners });
      }
      if ((pathname === "/_do/accounts" || pathname === "/_do/accounts/list") && request.method === "GET") {
        return json({ ok: true, accounts: this.accounts });
      }
      if (pathname === "/_do/accounts" && request.method === "POST") {
        return json({ error: { code: "method_not_allowed", message: "Use /_do/account/upsert" } }, 405);
      }
      if (pathname === "/_do/stats" && request.method === "GET") {
        const now = Date.now();
        const leases = Object.values(this.leases).filter((lease) => lease.expires_at > now);
        const stats: FleetStats = {
          total_runners: Object.keys(this.runners).length,
          ready_runners: Object.values(this.runners).filter((r) => r.status === "READY").length,
          busy_runners: Object.values(this.runners).filter((r) => r.status === "BUSY").length,
          idle_runners: Object.values(this.runners).filter((r) => r.status === "IDLE").length,
          stopped_runners: Object.values(this.runners).filter((r) => r.status === "STOPPED").length,
          unhealthy_runners: Object.values(this.runners).filter((r) => r.status === "UNHEALTHY").length,
          failed_runners: Object.values(this.runners).filter((r) => r.status === "FAILED").length,
          total_accounts: this.accounts.length,
          eligible_accounts: this.accounts.filter(
            (a) =>
              a.role !== "repository_admin"
              && this.githubAdminConfig?.login.toLowerCase() !== a.login.toLowerCase()
              && a.authorization_status === "authorized"
              && (a.eligibility === "eligible" || a.eligibility === "unknown"),
          ).length,
          total_codespaces: Object.values(this.runners).filter((r) => Boolean(r.codespace_id)).length,
          active_codespaces: Object.values(this.runners).filter((r) => ["READY", "BUSY", "IDLE"].includes(r.status)).length,
          active_leases: leases.length,
        };
        return json({ ok: true, stats });
      }

      for (const handler of [
        handleFleetRunnerRoute,
        handleFleetAccountRoute,
        handleFleetGitHubRoute,
        handleFleetTokenRoute,
        handleFleetOperationRoute,
        handleFleetSessionRoute,
      ]) {
        const handled = await handler(this, pathname, request, url);
        if (handled) return handled;
      }
      return json({ error: { code: "not_found", message: "DO endpoint not found" } }, 404);
    } catch (err) {
      return json({
        ok: false,
        error: { code: "internal_error", message: err instanceof Error ? err.message : String(err) },
      }, 500);
    }
  }
}

export function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json" } });
}
