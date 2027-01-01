import {
  type Env,
  type RunnerState,
  type RunnerStatus,
  isValidTransition,
  newRunner,
  nowIso,
} from "./types.ts";
import { isGenuinelyIdleRunner } from "./util_more.ts";

/** Legacy per-runner Durable Object retained for compatibility. Fleet DO is authoritative. */
export class RunnerCoordinator implements DurableObject {
  private state: DurableObjectState;
  private env: Env;
  private runner: RunnerState;
  private loaded = false;

  constructor(state: DurableObjectState, env: Env) {
    this.state = state;
    this.env = env;
    this.runner = newRunner(state.id.toString());
    state.blockConcurrencyWhile(async () => {
      const stored = await state.storage.get<RunnerState>("runner");
      if (stored) this.runner = stored;
      this.loaded = true;
    });
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;
    if (!this.loaded) {
      const stored = await this.state.storage.get<RunnerState>("runner");
      if (stored) this.runner = stored;
      this.loaded = true;
    }
    try {
      if (pathname === "/_do/get" && request.method === "GET") {
        return json({ ok: true, runner: this.runner });
      }
      if (pathname === "/_do/transition" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as {
          newStatus?: RunnerStatus;
          update?: Partial<RunnerState>;
        };
        const newStatus = body.newStatus;
        if (!newStatus || !isValidTransition(this.runner.status, newStatus)) {
          return json({
            ok: false,
            error: { code: "invalid_transition", message: `Cannot transition ${this.runner.status} -> ${newStatus}` },
          }, 409);
        }
        this.runner.status = newStatus;
        if (body.update) Object.assign(this.runner, body.update);
        this.runner.updated_at = nowIso();
        if (newStatus === "IDLE") this.runner.idle_since = this.runner.idle_since ?? nowIso();
        if (newStatus === "READY") this.runner.idle_since = null;
        if (newStatus === "STOPPED" || newStatus === "STOPPING") this.runner.idle_since = null;
        await this.state.storage.put("runner", this.runner);
        await this.cache();
        return json({ ok: true, runner: this.runner });
      }
      if (pathname === "/_do/acquire-lease" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as { ttlSeconds?: number };
        const ttl = body.ttlSeconds ?? 300;
        const existing = await this.state.storage.get<{ holder: string; expiresAt: number }>("lease");
        const now = Date.now();
        if (existing && existing.expiresAt > now) {
          return json({ ok: false, error: { code: "lease_held", message: "Runner lease already held" } }, 409);
        }
        await this.state.storage.put("lease", { holder: "control-plane", expiresAt: now + ttl * 1000 });
        return json({ ok: true, leaseTtlSeconds: ttl });
      }
      if (pathname === "/_do/release-lease" && request.method === "POST") {
        await this.state.storage.delete("lease");
        return json({ ok: true });
      }
      if (pathname === "/_do/heartbeat" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as Record<string, unknown>;
        for (const key of [
          "active_task_count", "active_stream_count", "active_lease_count",
          "background_operation_count", "pending_operation_count",
          "running_execution_count", "active_http_request_count",
        ] as const) {
          if (typeof body[key] === "number") (this.runner[key] as number) = body[key] as number;
        }
        if (typeof body.last_meaningful_activity === "string") {
          this.runner.last_meaningful_activity = body.last_meaningful_activity;
        }
        this.runner.updated_at = nowIso();
        const active = runnerHasActivity(this.runner);
        if (active) {
          this.runner.idle_since = null;
        } else if (!this.runner.idle_since && ["READY", "IDLE", "BUSY"].includes(this.runner.status)) {
          this.runner.idle_since = nowIso();
        }
        await this.state.storage.put("runner", this.runner);
        await this.cache();
        return json({ ok: true, runner: this.runner });
      }
      if (pathname === "/_do/is-idle" && request.method === "GET") {
        return json({ ok: true, idle: isGenuinelyIdleRunner(this.runner), runner: this.runner });
      }
      if (pathname === "/_do/create" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as {
          codespaceId?: string;
          githubAccountLogin?: string;
        };
        if (!["NOT_CREATED", "FAILED", "STOPPED"].includes(this.runner.status)) {
          return json({
            ok: false,
            error: { code: "runner_exists", message: `Runner already exists in state ${this.runner.status}` },
            runner: this.runner,
          }, 409);
        }
        this.runner.codespace_id = body.codespaceId ?? null;
        this.runner.github_account_login = body.githubAccountLogin ?? null;
        this.runner.status = "PROVISIONING";
        this.runner.current_operation_id = null;
        this.runner.updated_at = nowIso();
        await this.state.storage.put("runner", this.runner);
        await this.cache();
        return json({ ok: true, runner: this.runner });
      }
      if (pathname === "/_do/delete" && request.method === "DELETE") {
        await this.state.storage.delete("runner");
        await this.state.storage.delete("lease");
        return json({ ok: true });
      }
      return json({ error: { code: "not_found", message: "DO endpoint not found" } }, 404);
    } catch (err) {
      return json({ error: { code: "internal_error", message: err instanceof Error ? err.message : String(err) } }, 500);
    }
  }

  private async cache(): Promise<void> {
    try {
      if (this.env?.CONFIG_KV) await this.env.CONFIG_KV.put(`runner:${this.runner.id}`, JSON.stringify(this.runner));
    } catch {
      // cache only
    }
  }
}

function runnerHasActivity(runner: RunnerState): boolean {
  return [
    runner.active_task_count, runner.active_stream_count, runner.active_lease_count,
    runner.background_operation_count, runner.pending_operation_count,
    runner.running_execution_count, runner.active_http_request_count,
  ].some((value) => Number(value) > 0);
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json" } });
}
