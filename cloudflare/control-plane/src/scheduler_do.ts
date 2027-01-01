import { type Env, type SchedulerState, emptyScheduler, nowIso } from "./types.ts";

interface ScanLease { holder: string; expiresAt: number; }
interface DispatchClaim { claimedAt: number; expiresAt: number; }

/** Distributed due-work coordination: single scan lease + idempotent dispatch claims. */
export class SchedulerCoordinator implements DurableObject {
  private state: DurableObjectState;
  private env: Env;
  private scheduler: SchedulerState;
  private loaded = false;

  constructor(state: DurableObjectState, env: Env) {
    this.state = state;
    this.env = env;
    this.scheduler = emptyScheduler();
    state.blockConcurrencyWhile(async () => {
      const stored = await state.storage.get<SchedulerState>("scheduler");
      if (stored) this.scheduler = stored;
      this.loaded = true;
    });
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;
    if (!this.loaded) {
      const stored = await this.state.storage.get<SchedulerState>("scheduler");
      if (stored) this.scheduler = stored;
      this.loaded = true;
    }
    try {
      if (pathname === "/_do/get" || pathname === "/_do/stats") {
        return json({ ok: true, scheduler: this.scheduler });
      }
      if (pathname === "/_do/acquire-scan-lease" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as { ttlSeconds?: number; holder?: string };
        const ttl = Math.max(5, body.ttlSeconds ?? 120);
        const now = Date.now();
        const existing = await this.state.storage.get<ScanLease>("scan_lease");
        if (existing && existing.expiresAt > now) {
          return json({ ok: false, error: { code: "lease_held", message: "Scan lease already held" } }, 409);
        }
        await this.state.storage.put("scan_lease", {
          holder: body.holder ?? "control-plane",
          expiresAt: now + ttl * 1000,
        });
        this.scheduler.status = "SCANNING";
        this.scheduler.last_scan_at = nowIso();
        this.scheduler.updated_at = nowIso();
        await this.state.storage.put("scheduler", this.scheduler);
        return json({ ok: true, leaseTtlSeconds: ttl });
      }
      if (pathname === "/_do/release-scan-lease" && request.method === "POST") {
        await this.state.storage.delete("scan_lease");
        this.scheduler.status = "IDLE";
        this.scheduler.updated_at = nowIso();
        await this.state.storage.put("scheduler", this.scheduler);
        return json({ ok: true });
      }
      if (pathname === "/_do/claim-dispatch" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as {
          automationId?: string;
          scheduledAt?: string;
          ttlSeconds?: number;
        };
        if (!body.automationId || !body.scheduledAt) {
          return json({ ok: false, error: { code: "invalid_request", message: "automationId and scheduledAt required" } }, 400);
        }
        const ttl = Math.max(10, body.ttlSeconds ?? 300);
        const claimKey = `dispatch:${body.automationId}:${body.scheduledAt}`;
        const now = Date.now();
        const existing = await this.state.storage.get<DispatchClaim>(claimKey);
        if (existing && existing.expiresAt > now) {
          return json({ ok: false, error: { code: "already_dispatched", message: "Automation already dispatched for this instant" } }, 409);
        }
        await this.state.storage.put(claimKey, { claimedAt: now, expiresAt: now + ttl * 1000 });
        this.scheduler.status = "DISPATCHING";
        this.scheduler.last_dispatch_at = nowIso();
        this.scheduler.dispatched_count = (this.scheduler.dispatched_count ?? 0) + 1;
        this.scheduler.updated_at = nowIso();
        await this.state.storage.put("scheduler", this.scheduler);
        return json({ ok: true, claimKey });
      }
      if (pathname === "/_do/record-dispatch-result" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as { success?: boolean };
        if (body.success) {
          this.scheduler.status = "IDLE";
        } else {
          this.scheduler.failed_count = (this.scheduler.failed_count ?? 0) + 1;
          this.scheduler.status = "ERROR";
        }
        this.scheduler.updated_at = nowIso();
        await this.state.storage.put("scheduler", this.scheduler);
        return json({ ok: true, scheduler: this.scheduler });
      }
      if (pathname === "/_do/set-due-count" && request.method === "POST") {
        const body = (await request.json().catch(() => ({}))) as { due_count?: number };
        if (typeof body.due_count === "number") this.scheduler.due_count = body.due_count;
        this.scheduler.updated_at = nowIso();
        await this.state.storage.put("scheduler", this.scheduler);
        return json({ ok: true, scheduler: this.scheduler });
      }
      return json({ error: { code: "not_found", message: "DO endpoint not found" } }, 404);
    } catch (err) {
      return json({ error: { code: "internal_error", message: err instanceof Error ? err.message : String(err) } }, 500);
    }
  }
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), { status, headers: { "content-type": "application/json" } });
}
