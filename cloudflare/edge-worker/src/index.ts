/**
 * dhira-edge
 *
 * Thin, stateless Cloudflare Worker in front of the DHIRA control
 * plane and optional Codespaces backend.
 *
 * Responsibilities:
 *   - Proxy public browser-facing routes to the optional active Codespace
 *   - Proxy /api/v1/infra/* to the control plane (bootstrap + admin APIs)
 *   - Proxy client-facing /api/v1/automations/* to the optional Codespace
 *   - Apply CORS and optional per-IP rate limiting
 *
 * Security invariants:
 *   - Never issues tokens or JWTs (removed legacy /api/v1/token/issue)
 *   - Never proxies chat, SSE, inference, message or agent-run traffic;
 *     clients connect directly to the Codespace backend discovered via the
 *     control plane
 *   - Never proxies internal scheduler endpoints
 *   - Never embeds or logs secrets or backend URLs
 */

interface Env {
  CONTROL_PLANE_URL: string;
  CODESPACE_URL?: string;
  SUPABASE_PROJECT_URL?: string;
  SUPABASE_URL?: string;
  SUPABASE_ANON_KEY?: string;
  SUPABASE_SERVICE_ROLE_KEY?: string;
  GOOGLE_CLIENT_ID?: string;
  GOOGLE_CLIENT_SECRET?: string;
  CONTROL_SIGNING_KEY?: string;
  ADMIN_TOKEN?: string;
  RATE_LIMIT_KV?: KVNamespace;
  RATE_LIMIT_MAX_REQUESTS?: string;
  RATE_LIMIT_WINDOW_SECONDS?: string;
  ALLOWED_ORIGINS?: string;
  // Auto-wake: GitHub Codespaces integration.
  // When the backend Codespace is sleeping, the Worker starts it on demand.
  GITHUB_TOKEN?: string;          // Deploy account PAT with codespace:write scope
  CODESPACE_NAME?: string;        // e.g. supreme-space-couscous-wwpq6jrpv563gjvv
  GITHUB_REPO_OWNER?: string;     // e.g. adittaya
  GITHUB_REPO_NAME?: string;      // e.g. dhira
  AUTO_WAIT_BACKEND_SECONDS?: string; // Max seconds to wait for backend (default 120)
}

/// <reference lib="dom" />
// Cloudflare Workers provide Buffer natively at runtime.
declare const Buffer: {
  from(input: string, encoding?: string): { toString(enc?: string): string };
  from(input: ArrayBuffer | Uint8Array): { toString(enc?: string): string };
};

const DEFAULT_RATE_LIMIT_MAX = 120;
const DEFAULT_RATE_LIMIT_WINDOW_SECONDS = 60;

const HOP_BY_HOP_HEADERS = new Set([
  "connection",
  "keep-alive",
  "proxy-authenticate",
  "proxy-authorization",
  "te",
  "trailer",
  "transfer-encoding",
  "upgrade",
]);

const BLOCKED_PREFIXES = [
  "/api/v1/chats",
  "/api/v1/messages",
  "/api/v1/agent-runs",
  "/api/v1/inference",
];

const PUBLIC_EXACT_PATHS = new Set(["/", "/health", "/ready"]);
const PUBLIC_PREFIXES = ["/.well-known/", "/connectors/", "/mcp/oauth/"];

function pathMatchesPrefix(pathname: string, prefix: string): boolean {
  return pathname === prefix || pathname.startsWith(`${prefix}/`);
}

function envInt(env: Env, key: "RATE_LIMIT_MAX_REQUESTS" | "RATE_LIMIT_WINDOW_SECONDS", fallback: number): number {
  const raw = (env as unknown as Record<string, unknown>)[key];
  const parsed = Number.parseInt(String(raw ?? ""), 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : fallback;
}

function clientIp(request: Request): string {
  return (
    request.headers.get("cf-connecting-ip") ||
    request.headers.get("x-real-ip") ||
    "unknown"
  );
}

function corsHeaders(origin: string | null, env: Env): Headers {
  const headers = new Headers();
  const configured = (env.ALLOWED_ORIGINS ?? "")
    .split(",")
    .map((value) => value.trim())
    .filter(Boolean);

  if (configured.length > 0) {
    if (origin && configured.includes(origin)) {
      headers.set("access-control-allow-origin", origin);
      headers.set("vary", "Origin");
    }
  } else if (origin) {
    // Flutter web / local dev origins are dynamic; auth is Bearer-based, so
    // credentials are intentionally not enabled.
    headers.set("access-control-allow-origin", origin);
    headers.set("vary", "Origin");
  } else {
    headers.set("access-control-allow-origin", "*");
  }
  headers.set(
    "access-control-allow-headers",
    [
      "authorization",
      "content-type",
      "accept",
      "cache-control",
      "x-correlation-id",
      "x-api-key",
      "x-backend-auth-token",
      "last-event-id",
    ].join(", "),
  );
  headers.set("access-control-allow-methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS");
  headers.set("access-control-expose-headers", "x-correlation-id, retry-after");
  headers.set("access-control-max-age", "86400");
  return headers;
}

function jsonResponse(
  body: unknown,
  status: number,
  origin: string | null,
  env: Env,
  extra?: Record<string, string>,
): Response {
  const headers = corsHeaders(origin, env);
  headers.set("content-type", "application/json; charset=utf-8");
  headers.set("x-content-type-options", "nosniff");
  if (extra) {
    for (const [key, value] of Object.entries(extra)) headers.set(key, value);
  }
  return new Response(JSON.stringify(body), { status, headers });
}

function errorResponse(
  code: string,
  message: string,
  status: number,
  origin: string | null,
  env: Env,
  extra?: Record<string, string>,
): Response {
  return jsonResponse({ ok: false, error: { code, message } }, status, origin, env, extra);
}

async function checkRateLimit(request: Request, env: Env): Promise<Response | null> {
  const kv = env.RATE_LIMIT_KV;
  if (!kv) return null;
  const maxRequests = envInt(env, "RATE_LIMIT_MAX_REQUESTS", DEFAULT_RATE_LIMIT_MAX);
  const windowSeconds = envInt(env, "RATE_LIMIT_WINDOW_SECONDS", DEFAULT_RATE_LIMIT_WINDOW_SECONDS);
  const key = `rl:${clientIp(request)}`;
  try {
    const current = await kv.get(key);
    const count = current ? Number.parseInt(current, 10) || 0 : 0;
    if (count >= maxRequests) {
      return new Response(
        JSON.stringify({
          ok: false,
          error: { code: "rate_limited", message: "Too many requests." },
        }),
        {
          status: 429,
          headers: (() => {
            const headers = corsHeaders(request.headers.get("origin"), env);
            headers.set("content-type", "application/json; charset=utf-8");
            headers.set("retry-after", String(windowSeconds));
            return headers;
          })(),
        },
      );
    }
    await kv.put(key, String(count + 1), { expirationTtl: Math.max(60, windowSeconds) });
  } catch {
    // Rate limiting is best-effort; never fail closed on KV errors.
    return null;
  }
  return null;
}

function parseBaseUrl(raw: string | undefined): URL | null {
  if (!raw || !raw.trim()) return null;
  try {
    const parsed = new URL(raw.trim());
    if (parsed.protocol !== "https:" && parsed.protocol !== "http:") return null;
    return parsed;
  } catch {
    return null;
  }
}

function buildUpstreamUrl(base: URL, requestUrl: URL): URL {
  const upstream = new URL(base.origin);
  const basePath = base.pathname.replace(/\/+$/, "");
  upstream.pathname = `${basePath}${requestUrl.pathname}` || "/";
  upstream.search = requestUrl.search;
  upstream.hash = "";
  return upstream;
}

function buildUpstreamHeaders(request: Request, upstream: URL): Headers {
  const headers = new Headers();
  for (const [key, value] of request.headers.entries()) {
    const lower = key.toLowerCase();
    if (HOP_BY_HOP_HEADERS.has(lower) || lower === "host" || lower === "accept-encoding") {
      continue;
    }
    headers.set(key, value);
  }
  const incomingHost = new URL(request.url).host;
  headers.set("x-forwarded-host", incomingHost);
  headers.set("x-forwarded-proto", "https");
  headers.set("x-real-ip", clientIp(request));
  const priorForwardedFor = request.headers.get("x-forwarded-for");
  headers.set(
    "x-forwarded-for",
    priorForwardedFor ? `${priorForwardedFor}, ${clientIp(request)}` : clientIp(request),
  );
  headers.set("host", upstream.host);
  return headers;
}

async function proxyTo(
  request: Request,
  upstreamUrl: URL,
  origin: string | null,
  env: Env,
  options: { noStore?: boolean; upstreamName: string; rewriteLocation?: boolean },
): Promise<Response> {
  const headers = buildUpstreamHeaders(request, upstreamUrl);
  const hasBody = request.method !== "GET" && request.method !== "HEAD";
  let upstreamResponse: Response;
  try {
    upstreamResponse = await fetch(upstreamUrl.toString(), {
      method: request.method,
      headers,
      body: hasBody ? request.body : undefined,
      redirect: "manual",
    });
  } catch {
    return errorResponse(
      `${options.upstreamName}_unavailable`,
      `Upstream ${options.upstreamName} is unreachable.`,
      502,
      origin,
      env,
    );
  }

  const responseHeaders = new Headers();
  for (const [key, value] of upstreamResponse.headers.entries()) {
    const lower = key.toLowerCase();
    if (HOP_BY_HOP_HEADERS.has(lower)) continue;
    if (lower.startsWith("access-control-")) continue;
    // Workers fetch follows content decoding; never copy stale encoding headers.
    if (lower === "content-encoding" || lower === "content-length") continue;
    let headerValue = value;
    // Rewrite Supabase callback Location headers to the edge Worker origin so
    // the browser never sees the supabase.co project domain during OAuth.
    if (options.rewriteLocation && lower === "location") {
      const upstreamOrigin = upstreamUrl.origin;
      if (headerValue.startsWith(`${upstreamOrigin}/auth/v1/callback`)) {
        headerValue = headerValue.replace(upstreamOrigin, "");
      }
    }
    responseHeaders.append(key, headerValue);
  }
  for (const [key, value] of corsHeaders(origin, env).entries()) {
    responseHeaders.set(key, value);
  }
  responseHeaders.set("x-content-type-options", "nosniff");
  if (options.noStore) responseHeaders.set("cache-control", "no-store");

  return new Response(upstreamResponse.body, {
    status: upstreamResponse.status,
    statusText: upstreamResponse.statusText,
    headers: responseHeaders,
  });
}

function isBlockedPath(pathname: string): boolean {
  for (const prefix of BLOCKED_PREFIXES) {
    if (pathMatchesPrefix(pathname, prefix)) return true;
  }
  // Workspace-scoped chat routes are also chat traffic.
  if (/^\/api\/v1\/workspaces\/[^/]+\/chats(?:\/|$)/.test(pathname)) return true;
  return false;
}

function isPublicRoute(pathname: string): boolean {
  if (PUBLIC_EXACT_PATHS.has(pathname)) return true;
  return PUBLIC_PREFIXES.some((prefix) => pathname.startsWith(prefix));
}

function isInfraRoute(pathname: string): boolean {
  return pathname === "/api/v1/infra" || pathname.startsWith("/api/v1/infra/");
}

function isAutomationsRoute(pathname: string): boolean {
  return pathname === "/api/v1/automations" || pathname.startsWith("/api/v1/automations/");
}

function isInternalAutomationsRoute(pathname: string): boolean {
  return pathname === "/api/v1/automations/internal" || pathname.startsWith("/api/v1/automations/internal/");
}

function isSupabaseAuthRoute(pathname: string): boolean {
  return pathname === "/auth/v1" || pathname.startsWith("/auth/v1/");
}

function rewriteSupabaseLocation(location: string | null, upstream: string): string | null {
  if (!location) return null;
  if (location.startsWith(`${upstream}/auth/v1/callback`)) {
    return location.replace(upstream, "");
  }
  return location;
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const pathname = url.pathname;
    const origin = request.headers.get("origin");

    // CORS preflight for any allowed route family.
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: corsHeaders(origin, env) });
    }

    // Explicitly reject always-blocked direct-only routes first.
    if (isBlockedPath(pathname)) {
      return errorResponse(
        "direct_connection_required",
        "Chat, messages, agent runs, SSE and inference traffic must connect directly to the discovered Codespace backend URL; Cloudflare Workers never proxy it.",
        403,
        origin,
        env,
      );
    }

    // Internal scheduler endpoints are never client-accessible.
    if (isInternalAutomationsRoute(pathname)) {
      return errorResponse("forbidden", "Internal scheduler endpoints are not exposed.", 403, origin, env);
    }

    // Legacy public token issuance is removed; tokens come only from the
    // user-authenticated control-plane bootstrap handshake.
    if (pathname === "/api/v1/token/issue" || pathname.startsWith("/api/v1/token/")) {
      return errorResponse(
        "not_found",
        "Edge token issuance was removed. Use POST /api/v1/infra/bootstrap.",
        404,
        origin,
        env,
      );
    }

    const limited = await checkRateLimit(request, env);
    if (limited) return limited;

    // ------------------------------------------------------------------
    // Control plane: infra / discovery / bootstrap / admin APIs
    // ------------------------------------------------------------------
    if (isInfraRoute(pathname)) {
      const controlPlane = parseBaseUrl(env.CONTROL_PLANE_URL);
      if (!controlPlane) {
        return errorResponse(
          "control_plane_unavailable",
          "CONTROL_PLANE_URL is not configured.",
          503,
          origin,
          env,
          { "cache-control": "no-store" },
        );
      }
      return await proxyTo(request, buildUpstreamUrl(controlPlane, url), origin, env, {
        noStore: true,
        upstreamName: "control_plane",
      });
    }

    // ------------------------------------------------------------------
    // Public routes + client-facing automation CRUD -> optional Codespace
    // ------------------------------------------------------------------
    if (isPublicRoute(pathname) || isAutomationsRoute(pathname)) {
      if (isPublicRoute(pathname) && request.method !== "GET" && request.method !== "HEAD") {
        return errorResponse("method_not_allowed", "Public routes accept GET or HEAD only.", 405, origin, env);
      }
      const codespace = parseBaseUrl(env.CODESPACE_URL);
      if (!codespace) {
        return errorResponse(
          "backend_unavailable",
          "No active Codespaces backend is configured.",
          503,
          origin,
          env,
        );
      }

      // Auto-wake: start the Codespace backend if it is sleeping.
      const awake = await ensureBackendAwake(env);
      if (!awake) {
        return errorResponse(
          "backend_sleeping",
          "Codespace backend is starting up. Please try again in a moment.",
          503,
          origin,
          env,
          { "cache-control": "no-store", "retry-after": "30" },
        );
      }

      return await proxyTo(request, buildUpstreamUrl(codespace, url), origin, env, {
        noStore: isAutomationsRoute(pathname),
        upstreamName: "codespace",
      });
    }

    // ------------------------------------------------------------------
    // Supabase Auth proxy: hides the qzuhxpgphlnzfrrlvggq.supabase.co project
    // domain from the browser during Google OAuth (authorize + callback).
    // Configure Supabase Dashboard → Authentication → Providers → Google
    // Redirect URI to https://dhira-edge.adityahalder829.workers.dev/auth/v1/callback
    // ------------------------------------------------------------------
    if (isSupabaseAuthRoute(pathname)) {
      const supabase = parseBaseUrl(env.SUPABASE_PROJECT_URL);
      if (!supabase) {
        return errorResponse(
          "supabase_unconfigured",
          "SUPABASE_PROJECT_URL is not configured on the edge Worker.",
          503,
          origin,
          env,
        );
      }
      return await proxyTo(request, buildUpstreamUrl(supabase, url), origin, env, {
        noStore: true,
        upstreamName: "supabase_auth",
        rewriteLocation: true,
      });
    }

    // ------------------------------------------------------------------
    // Google OAuth code exchange: Flutter sends the authorization code
    // received at /auth/callback, the Worker exchanges it with Google
    // server-side (client_secret never reaches the browser), stores tokens
    // in Supabase, and returns a session token.
    // ------------------------------------------------------------------
    if (pathname === "/auth/exchange-code" && request.method === "POST") {
      return await handleExchangeCode(request, env, origin);
    }

    return errorResponse(
      "not_found",
      "Not found. Use the discovery/bootstrap flow to obtain the direct Codespace backend URL for chat, SSE and workspace APIs.",
      404,
      origin,
      env,
    );
  },
} satisfies ExportedHandler<Env>;

/**
 * Exchange a Google authorization code for tokens, store them in Supabase,
 * and return a session token to the client.
 */
async function handleExchangeCode(
  request: Request,
  env: Env,
  origin: string | null,
): Promise<Response> {
  const clientId = env.GOOGLE_CLIENT_ID;
  const clientSecret = env.GOOGLE_CLIENT_SECRET;
  const supabaseUrl = env.SUPABASE_URL;
  const supabaseAnonKey = env.SUPABASE_ANON_KEY;
  const supabaseServiceRole = env.SUPABASE_SERVICE_ROLE_KEY;

  if (!clientId || !clientSecret) {
    return errorResponse(
      "oauth_not_configured",
      "Google OAuth is not configured on the edge Worker.",
      503,
      origin,
      env,
    );
  }

  let body: { code?: string };
  try {
    body = (await request.json()) as { code?: string };
  } catch {
    return errorResponse("invalid_request", "Expected JSON body with { code }", 400, origin, env);
  }
  const code = body.code;
  if (!code || typeof code !== "string") {
    return errorResponse("invalid_request", "Missing authorization code", 400, origin, env);
  }

  // 1. Exchange code with Google (server-side, client_secret never leaves the Worker).
  const tokenResp = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      code,
      client_id: clientId,
      client_secret: clientSecret,
      redirect_uri: "https://dhira.pages.dev/auth/callback",
      grant_type: "authorization_code",
    }),
  });

  if (!tokenResp.ok) {
    const errorText = await tokenResp.text().catch(() => "");
    return errorResponse(
      "google_token_exchange_failed",
      `Google token exchange failed: ${errorText}`,
      400,
      origin,
      env,
    );
  }

  const tokens = (await tokenResp.json()) as {
    access_token?: string;
    id_token?: string;
    refresh_token?: string;
    expires_in?: number;
    scope?: string;
    token_type?: string;
  };

  // 2. Decode id_token to get user info (no signature verification needed here;
  //    Google already validated the code).
  let userInfo: { sub?: string; email?: string; name?: string; picture?: string } = {};
  if (tokens.id_token) {
    try {
      const payload = tokens.id_token.split(".")[1];
      const decoded = JSON.parse(
        Buffer.from(payload.replace(/-/g, "+").replace(/_/g, "/"), "base64").toString(),
      );
      userInfo = {
        sub: decoded.sub,
        email: decoded.email,
        name: decoded.name,
        picture: decoded.picture,
      };
    } catch {
      // Ignore decode errors; we still have the tokens.
    }
  }

  // 3. Store tokens in Supabase database.
  let tokensStored = false;
  if (supabaseUrl && supabaseServiceRole && userInfo.email) {
    try {
      const upsertResp = await fetch(`${supabaseUrl}/rest/v1/google_oauth_tokens`, {
        method: "POST",
        headers: {
          apikey: supabaseServiceRole,
          Authorization: `Bearer ${supabaseServiceRole}`,
          "Content-Type": "application/json",
          Prefer: "resolution=merge-duplicates",
        },
        body: JSON.stringify({
          email: userInfo.email,
          google_id: userInfo.sub,
          name: userInfo.name,
          picture: userInfo.picture,
          access_token: tokens.access_token,
          id_token: tokens.id_token,
          refresh_token: tokens.refresh_token,
          token_type: tokens.token_type,
          expires_in: tokens.expires_in ?? null,
          updated_at: new Date().toISOString(),
        }),
      });
      tokensStored = upsertResp.ok;
    } catch {
      // Supabase storage failure should not block auth.
    }
  }

  // 4. Exchange Google ID token with Supabase to get a real Supabase session
  // token. This is required so the control plane's bootstrap endpoint can
  // validate the token as a Supabase JWT (using SUPABASE_JWT_SECRET).
  let supabaseSessionToken: string | null = null;
  if (supabaseUrl && supabaseAnonKey && tokens.id_token) {
    try {
      const supabaseTokenResp = await fetch(`${supabaseUrl}/auth/v1/token?grant_type=id_token`, {
        method: "POST",
        headers: {
          apikey: supabaseAnonKey,
          "Content-Type": "application/json",
          Accept: "application/json",
        },
        body: JSON.stringify({
          id_token: tokens.id_token,
          provider: "google",
        }),
      });
      if (supabaseTokenResp.ok) {
        const supabaseTokenData = (await supabaseTokenResp.json()) as {
          access_token?: string;
          refresh_token?: string;
          expires_in?: number;
          token_type?: string;
          user?: { id?: string; email?: string };
        };
        supabaseSessionToken = supabaseTokenData.access_token ?? null;
        // Override user info from Supabase response if available.
        if (supabaseTokenData.user?.email) {
          userInfo.email = supabaseTokenData.user.email;
        }
        if (supabaseTokenData.user?.id) {
          userInfo.sub = supabaseTokenData.user.id;
        }
      } else {
        const errorText = await supabaseTokenResp.text().catch(() => "");
        // Supabase ID token exchange failed — continue with Google tokens only.
        // The control plane bootstrap will fail gracefully if no Supabase token.
      }
    } catch {
      // Supabase unreachable — continue without Supabase session token.
    }
  }

  return jsonResponse(
    {
      ok: true,
      session_token: supabaseSessionToken ?? tokens.id_token ?? "",
      user: {
        id: userInfo.sub ?? `google:${userInfo.email}`,
        email: userInfo.email,
        name: userInfo.name,
        picture: userInfo.picture,
        provider: "google",
      },
      tokens_stored: tokensStored,
      supabase_session: supabaseSessionToken ? true : false,
    },
    200,
    origin,
    env,
  );
}

/**
 * Sign a session JWT using the control signing key or a fallback.
 */
async function signSessionJwt(
  payload: Record<string, unknown>,
  env: Env,
): Promise<string> {
  const header = Buffer.from(
    JSON.stringify({ alg: "HS256", typ: "JWT" }),
  ).toString("base64url");
  const body = Buffer.from(JSON.stringify(payload)).toString("base64url");
  const signingKey =
    env.CONTROL_SIGNING_KEY ?? env.ADMIN_TOKEN ?? "default-session-key-change-me";
  const data = `${header}.${body}`;
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(signingKey),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(data));
  const signature = Buffer.from(new Uint8Array(sig)).toString("base64url");
  return `${data}.${signature}`;
}

/* ========================================================================
   Auto-wake: Start the Codespace backend on demand when traffic arrives.
   ======================================================================== */

const AUTO_WAKE_HEALTH_PATH = "/health";
const AUTO_WAKE_POLL_INTERVAL_MS = 3000;

function autoWaitSeconds(env: Env): number {
  const raw = env.AUTO_WAIT_BACKEND_SECONDS ?? "120";
  const parsed = Number.parseInt(raw, 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 120;
}

async function fetchWithTimeout(
  url: string,
  init: RequestInit,
  ms: number,
): Promise<Response> {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), ms);
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timeout);
  }
}

async function isBackendReachable(codespaceUrl: URL): Promise<boolean> {
  const healthUrl = new URL(AUTO_WAKE_HEALTH_PATH, codespaceUrl.origin);
  try {
    const resp = await fetchWithTimeout(
      healthUrl.toString(),
      { method: "GET" },
      5000,
    );
    return resp.ok;
  } catch {
    return false;
  }
}

async function getCodespaceState(env: Env): Promise<{ state?: string } | null> {
  if (!env.GITHUB_TOKEN || !env.GITHUB_REPO_OWNER || !env.GITHUB_REPO_NAME || !env.CODESPACE_NAME) {
    return null;
  }
  const apiUrl = `https://api.github.com/repos/${env.GITHUB_REPO_OWNER}/${env.GITHUB_REPO_NAME}/codespaces/${env.CODESPACE_NAME}`;
  try {
    const resp = await fetchWithTimeout(
      apiUrl,
      {
        method: "GET",
        headers: {
          Authorization: `Bearer ${env.GITHUB_TOKEN}`,
          Accept: "application/vnd.github+json",
          "X-GitHub-Api-Version": "2022-11-28",
        },
      },
      8000,
    );
    if (!resp.ok) return null;
    const data = (await resp.json()) as { state?: string };
    return { state: data.state };
  } catch {
    return null;
  }
}

async function startCodespace(env: Env): Promise<boolean> {
  if (!env.GITHUB_TOKEN || !env.GITHUB_REPO_OWNER || !env.GITHUB_REPO_NAME || !env.CODESPACE_NAME) {
    return false;
  }
  const apiUrl = `https://api.github.com/repos/${env.GITHUB_REPO_OWNER}/${env.GITHUB_REPO_NAME}/codespaces/${env.CODESPACE_NAME}/start`;
  try {
    const resp = await fetchWithTimeout(
      apiUrl,
      {
        method: "POST",
        headers: {
          Authorization: `Bearer ${env.GITHUB_TOKEN}`,
          Accept: "application/vnd.github+json",
          "X-GitHub-Api-Version": "2022-11-28",
        },
      },
      10000,
    );
    return resp.ok || resp.status === 202 || resp.status === 201;
  } catch {
    return false;
  }
}

/**
 * Ensure the Codespace backend is awake. Returns true when reachable.
 * Starts the Codespace via GitHub API if needed, then polls /health.
 */
async function ensureBackendAwake(env: Env): Promise<boolean> {
  const codespace = parseBaseUrl(env.CODESPACE_URL);
  if (!codespace) return false;

  // Quick check: is it already reachable?
  if (await isBackendReachable(codespace)) return true;

  // Not reachable — check Codespace state and start if needed.
  const state = await getCodespaceState(env);
  if (state && state.state !== "Starting" && state.state !== "Started") {
    await startCodespace(env);
  }

  // Poll until backend is healthy or timeout.
  const maxWait = autoWaitSeconds(env);
  const deadline = Date.now() + maxWait * 1000;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, AUTO_WAKE_POLL_INTERVAL_MS));
    if (await isBackendReachable(codespace)) return true;
  }
  return false;
}


