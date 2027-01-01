import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { TokenSession } from "./types.ts";

/** Short-lived backend auth token session hashes. Plaintext is never stored. */
export async function handleFleetTokenRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
  url: URL,
): Promise<Response | null> {
  if (pathname === "/_do/token/store" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as Partial<TokenSession>;
    if (!body.token_hash || !body.runner_id || !body.expires_at) {
      return json({ ok: false, error: { code: "invalid_token_session", message: "token_hash, runner_id and expires_at required" } }, 400);
    }
    const now = new Date().toISOString();
    const session: TokenSession = {
      token_hash: String(body.token_hash),
      runner_id: String(body.runner_id),
      workspace_id: body.workspace_id ?? null,
      user_id: body.user_id ?? null,
      created_at: body.created_at ?? now,
      expires_at: String(body.expires_at),
      revoked: false,
      // Default "client" preserves the pre-broker backend access token flow.
      kind: body.kind === "runtime" ? "runtime" : "client",
      scopes: Array.isArray(body.scopes) && body.scopes.length ? body.scopes.map(String) : undefined,
    };
    // Prune expired/revoked sessions to keep DO storage bounded.
    const nowMs = Date.now();
    for (const [hash, existing] of Object.entries(ctx.tokens)) {
      const exp = new Date(existing.expires_at).getTime();
      if (existing.revoked || !Number.isFinite(exp) || exp <= nowMs) delete ctx.tokens[hash];
    }
    ctx.tokens[session.token_hash] = session;
    await ctx.persistTokens();
    return json({ ok: true, token: { ...session, token_hash: "[REDACTED]" } });
  }

  if (pathname === "/_do/token/get" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as { token_hash?: string };
    const session = body.token_hash ? ctx.tokens[body.token_hash] : null;
    if (!session) return json({ ok: true, active: false, session: null });
    const expired = new Date(session.expires_at).getTime() <= Date.now();
    const active = !session.revoked && !expired;
    return json({
      ok: true,
      active,
      session: active
        ? {
            runner_id: session.runner_id,
            workspace_id: session.workspace_id,
            user_id: session.user_id,
            expires_at: session.expires_at,
            kind: session.kind ?? "client",
            scopes: session.scopes ?? [],
          }
        : null,
    });
  }

  if (pathname === "/_do/token/revoke" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      token_hash?: string;
      hash?: string;
      runner_id?: string;
    };
    const hash = body.token_hash ?? body.hash;
    const revoked: string[] = [];
    if (hash) {
      const existing = ctx.tokens[hash];
      if (existing) {
        existing.revoked = true;
        revoked.push(hash);
      }
    }
    if (body.runner_id) {
      for (const [key, session] of Object.entries(ctx.tokens)) {
        if (session.runner_id === body.runner_id && !session.revoked) {
          session.revoked = true;
          revoked.push(key);
        }
      }
    }
    if (revoked.length) await ctx.persistTokens();
    return json({ ok: true, revoked_count: revoked.length });
  }

  if (pathname === "/_do/token/list" && request.method === "GET") {
    const runnerId = url.searchParams.get("runner_id") ?? "";
    const now = Date.now();
    const sessions = Object.values(ctx.tokens)
      .filter((session) => !runnerId || session.runner_id === runnerId)
      .filter((session) => new Date(session.expires_at).getTime() > now && !session.revoked)
      .map((session) => ({
        runner_id: session.runner_id,
        workspace_id: session.workspace_id,
        user_id: session.user_id,
        created_at: session.created_at,
        expires_at: session.expires_at,
        kind: session.kind ?? "client",
      }));
    return json({ ok: true, sessions });
  }

  // Internal route: full sessions including hashes (used for rotation).
  if (pathname === "/_do/token/list-all" && request.method === "GET") {
    return json({ ok: true, tokens: Object.values(ctx.tokens) });
  }

  return null;
}
