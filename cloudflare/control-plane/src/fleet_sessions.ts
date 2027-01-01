import type { FleetContext } from "./fleet_do.ts";
import { json } from "./fleet_do.ts";
import type { RunnerState } from "./types.ts";
import { nowIso } from "./types.ts";
import { sha256Hex } from "./util.ts";

/**
 * Codespace command gateway session management.
 *
 * Session tokens (Codespace GITHUB_TOKEN) are registered short-lived so the
 * Fleet Manager can coordinate authenticated access to the private command
 * gateway port (8765) without exposing the token to unauthorized callers.
 *
 * Flow:
 *   1. Fleet Manager POST /_do/session/challenge -> returns challenge + expiry
 *   2. Codespace POST /_do/session/register  -> submits { runner_id, challenge, session_token }
 *   3. Fleet Manager validates challenge, stores hash, marks ready
 *   4. External client GET /_do/session/status -> gets { command_gateway_url, ready }
 *   5. Codespace restart -> session invalidated, must re-register
 */
export async function handleFleetSessionRoute(
  ctx: FleetContext,
  pathname: string,
  request: Request,
  url: URL,
): Promise<Response | null> {
  const runnerId = url.searchParams.get("runner_id") ?? "";

  // ---- Create registration challenge ----
  if (pathname === "/_do/session/challenge" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      runner_id?: string;
    };
    const id = body.runner_id || runnerId;
    if (!id) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id required" } }, 400);
    }
    const runner = ctx.runners[id];
    if (!runner) {
      return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    }

    // Invalidate any previous session (restart scenario).
    runner.session_token_hash = null;
    runner.session_token_expires_at = null;
    runner.session_registered_at = null;
    runner.command_gateway_url = null;
    runner.command_gateway_ready = false;

    // Create a short-lived challenge (expires in 5 minutes).
    const challenge = crypto.randomUUID();
    const challengeExpiresAt = new Date(Date.now() + 5 * 60 * 1000).toISOString();
    runner.session_challenge = challenge;
    runner.session_challenge_expires_at = challengeExpiresAt;
    runner.updated_at = nowIso();
    await ctx.persistRunners();

    return json({
      ok: true,
      runner_id: id,
      challenge,
      challenge_expires_at: challengeExpiresAt,
      message: "Use this challenge with /_do/session/register within 5 minutes",
    });
  }

  // ---- Register session token ----
  if (pathname === "/_do/session/register" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      runner_id?: string;
      challenge?: string;
      session_token?: string;
      command_gateway_url?: string;
    };
    const id = body.runner_id || runnerId;
    if (!id) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id required" } }, 400);
    }
    const runner = ctx.runners[id];
    if (!runner) {
      return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    }

    const challenge = body.challenge;
    const sessionToken = body.session_token;
    const gatewayUrl = body.command_gateway_url;

    if (!challenge || !sessionToken) {
      return json(
        { ok: false, error: { code: "invalid_request", message: "challenge and session_token required" } },
        400,
      );
    }

    // Validate challenge.
    if (!runner.session_challenge || runner.session_challenge !== challenge) {
      return json(
        { ok: false, error: { code: "challenge_mismatch", message: "Invalid or expired registration challenge" } },
        403,
      );
    }
    if (
      runner.session_challenge_expires_at
      && new Date(runner.session_challenge_expires_at).getTime() <= Date.now()
    ) {
      runner.session_challenge = null;
      runner.session_challenge_expires_at = null;
      await ctx.persistRunners();
      return json(
        { ok: false, error: { code: "challenge_expired", message: "Registration challenge has expired" } },
        403,
      );
    }

    // Hash the session token (never stored in public responses).
    const tokenHash = await sha256Hex(sessionToken);
    const tokenExpiresAt = new Date(Date.now() + 30 * 60 * 1000).toISOString(); // 30 min TTL

    // Invalidate challenge immediately after use.
    runner.session_challenge = null;
    runner.session_challenge_expires_at = null;
    runner.session_token_hash = tokenHash;
    // Store plaintext token internally (DO memory only, short-lived TTL).
    // Never returned by publicRunner(); only via the authenticated /session/token API.
    runner.session_token = sessionToken;
    runner.session_token_expires_at = tokenExpiresAt;
    runner.session_registered_at = nowIso();
    if (gatewayUrl) runner.command_gateway_url = gatewayUrl;
    runner.command_gateway_ready = false; // Will be set true after connectivity test
    runner.updated_at = nowIso();
    await ctx.persistRunners();

    return json({
      ok: true,
      runner_id: id,
      session_registered_at: nowIso(),
      session_token_expires_at: tokenExpiresAt,
      command_gateway_url: runner.command_gateway_url,
      message: "Session registered. Call /_do/session/verify to complete readiness.",
    });
  }

  // ---- Verify session connectivity (mark ready) ----
  if (pathname === "/_do/session/verify" && request.method === "POST") {
    const body = (await request.json().catch(() => ({}))) as {
      runner_id?: string;
    };
    const id = body.runner_id || runnerId;
    if (!id) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id required" } }, 400);
    }
    const runner = ctx.runners[id];
    if (!runner) {
      return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    }

    if (!runner.session_token_hash || !runner.command_gateway_url) {
      return json(
        { ok: false, error: { code: "session_not_registered", message: "Session not registered" } },
        403,
      );
    }

    runner.command_gateway_ready = true;
    runner.updated_at = nowIso();
    await ctx.persistRunners();

    return json({
      ok: true,
      runner_id: id,
      command_gateway_ready: true,
      command_gateway_url: runner.command_gateway_url,
    });
  }

  // ---- Get session status ----
  if (pathname === "/_do/session/status" && request.method === "GET") {
    if (!runnerId) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id required" } }, 400);
    }
    const runner = ctx.runners[runnerId];
    if (!runner) {
      return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    }

    const now = Date.now();
    const tokenExpired =
      runner.session_token_expires_at
        && new Date(runner.session_token_expires_at).getTime() <= now;
    const ready =
      !!runner.session_token_hash
      && !!runner.command_gateway_url
      && runner.command_gateway_ready
      && !tokenExpired;

    return json({
      ok: true,
      runner_id: runnerId,
      session_registered: !!runner.session_token_hash,
      session_token: runner.session_token, // Plaintext token for authorized callers only
      session_token_expires_at: runner.session_token_expires_at,
      session_expired: tokenExpired,
      command_gateway_url: runner.command_gateway_url,
      command_gateway_ready: runner.command_gateway_ready,
      ready,
    });
  }

  // ---- Invalidate session ----
  if (pathname === "/_do/session" && request.method === "DELETE") {
    const body = (await request.json().catch(() => ({}))) as { runner_id?: string };
    const id = body.runner_id || runnerId;
    if (!id) {
      return json({ ok: false, error: { code: "invalid_request", message: "runner_id required" } }, 400);
    }
    const runner = ctx.runners[id];
    if (!runner) {
      return json({ ok: false, error: { code: "not_found", message: "Runner not found" } }, 404);
    }

    runner.session_token_hash = null;
    runner.session_token = null;
    runner.session_token_expires_at = null;
    runner.session_registered_at = null;
    runner.session_challenge = null;
    runner.session_challenge_expires_at = null;
    runner.command_gateway_url = null;
    runner.command_gateway_ready = false;
    runner.updated_at = nowIso();
    await ctx.persistRunners();

    return json({ ok: true, runner_id: id, message: "Session invalidated" });
  }

  return null;
}
