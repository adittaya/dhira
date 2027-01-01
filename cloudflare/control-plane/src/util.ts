import type { Env } from "./types.ts";

export function jsonResponse(data: unknown, status = 200, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...headers },
  });
}

export function errorResponse(code: string, message: string, status = 400, extra: Record<string, unknown> = {}): Response {
  return jsonResponse({ error: { code, message }, ...extra }, status);
}

export function envInt(env: Env, name: string, fallback: number): number {
  const raw = env[name];
  if (raw === undefined || raw === null || raw === "") return fallback;
  const parsed = Number.parseInt(String(raw), 10);
  return Number.isFinite(parsed) ? parsed : fallback;
}

export function envStr(env: Env, name: string, fallback = ""): string {
  const raw = env[name];
  return raw === undefined || raw === null ? fallback : String(raw).trim();
}

export function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, Math.max(0, ms)));
}

export function timingSafeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const left = enc.encode(a ?? "");
  const right = enc.encode(b ?? "");
  const len = Math.max(left.length, right.length);
  let diff = left.length ^ right.length;
  for (let i = 0; i < len; i += 1) {
    diff |= (left[i] ?? 0) ^ (right[i] ?? 0);
  }
  return diff === 0;
}

export function bytesToBase64Url(bytes: Uint8Array): string {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 1) binary += String.fromCharCode(bytes[i]);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function base64UrlToBytes(input: string): Uint8Array {
  let b64 = input.replace(/-/g, "+").replace(/_/g, "/");
  while (b64.length % 4) b64 += "=";
  const binary = atob(b64);
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
  return out;
}

export function generateToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return bytesToBase64Url(bytes);
}

export async function sha256Hex(value: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

export async function timedFetch(url: string, init: RequestInit = {}, timeoutMs = 15000): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), Math.max(1, timeoutMs));
  try {
    return await fetch(url, { ...init, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

const SECRET_PATTERNS: Array<[RegExp, string]> = [
  [/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----/g, "[REDACTED_PRIVATE_KEY]"],
  [/gh[pousr]_[A-Za-z0-9]{20,}/g, "[REDACTED]"],
  [/github_pat_[A-Za-z0-9_]{20,}/g, "[REDACTED]"],
  [/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/g, "[REDACTED_JWT]"],
  [/\b(?:sk-|nvapi-|cfat_|v365_)[A-Za-z0-9_-]{12,}\b/g, "[REDACTED]"],
  [/(Bearer\s+)[A-Za-z0-9._~+/=-]{8,}/gi, "$1[REDACTED]"],
  [/(authorization\s*[:=]\s*)(?:bearer\s+)?[^\s,;]+/gi, "$1[REDACTED]"],
  [/((?:[A-Z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|APIKEY|ACCESS_KEY|CREDENTIAL|PRIVATE_KEY|SERVICE_ROLE|DATABASE_URL|CONNECTION_STRING|DSN|JWT|CLIENT_SECRET)[A-Z0-9_]*)\s*[:=]\s*)("[^"]*"|'[^']*'|\S+)/gi, "$1[REDACTED]"],
  [/(https?:\/\/)([^/\s:@]+):([^/\s@]+)@/gi, "$1[REDACTED]@"],
  [/([?&](?:token|access_token|api_key|key|secret|password|sig|signature)=)[^&\s#]+/gi, "$1[REDACTED]"],
  [/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g, "[REDACTED_EMAIL]"],
];

const SENSITIVE_KEY = /(token|secret|password|passwd|api_key|apikey|authorization|credential|private_key|service_role|access_key|database_url|connection_string|dsn|jwt|cookie|session)/i;

export function sanitizeText(value: unknown, limit = 4000): string {
  if (value === null || value === undefined) return "";
  let text = String(value);
  for (const [pattern, replacement] of SECRET_PATTERNS) text = text.replace(pattern, replacement);
  return text.slice(0, limit);
}

export function sanitizeValue(value: unknown, depth = 0): unknown {
  if (depth > 5) return "[TRUNCATED]";
  if (Array.isArray(value)) return value.slice(0, 100).map((item) => sanitizeValue(item, depth + 1));
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value as Record<string, unknown>).slice(0, 80)) {
      const safeKey = sanitizeText(key, 120);
      out[safeKey] = SENSITIVE_KEY.test(key) ? "[REDACTED]" : sanitizeValue(item, depth + 1);
    }
    return out;
  }
  if (typeof value === "string") return sanitizeText(value, 4000);
  if (value === null || typeof value === "boolean" || typeof value === "number") return value;
  return sanitizeText(value, 500);
}

export class StageError extends Error {
  stage: string;
  exitCode: number;
  details: Record<string, unknown>;
  constructor(stage: string, message: string, options: { exitCode?: number; details?: Record<string, unknown> } = {}) {
    super(sanitizeText(message, 1500));
    this.name = "StageError";
    this.stage = stage;
    this.exitCode = options.exitCode ?? 1;
    this.details = options.details ?? {};
  }
}

export function errorMessage(err: unknown): string {
  if (err instanceof Error) return sanitizeText(err.message || err.name, 1500);
  return sanitizeText(err, 1500);
}

export function corsHeaders(origin: string | null, env?: Env): Headers {
  const headers = new Headers();
  const configured = env ? envStr(env, "ALLOWED_ORIGINS") : "";
  const allowed = configured
    ? configured.split(",").map((item) => item.trim()).filter(Boolean)
    : ["https://dhira.pages.dev", "http://localhost:8080", "http://localhost:3000"];
  const allowOrigin = origin && (allowed.includes(origin) || origin.startsWith("http://localhost:") || origin.startsWith("http://127.0.0.1:"))
    ? origin
    : (origin ? allowed[0] : "*");
  headers.set("access-control-allow-origin", allowOrigin);
  headers.set("access-control-allow-credentials", "true");
  headers.set("access-control-allow-headers", "authorization, content-type, x-correlation-id, x-api-key, x-backend-auth-token, last-event-id");
  headers.set("access-control-allow-methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS");
  headers.set("access-control-expose-headers", "x-correlation-id");
  headers.set("access-control-max-age", "86400");
  headers.set("vary", "Origin");
  return headers;
}

export function withCors(response: Response, origin: string | null, env?: Env): Response {
  const headers = new Headers(response.headers);
  for (const [key, value] of corsHeaders(origin, env)) headers.set(key, value);
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

export interface VerifiedUser {
  id: string;
  email?: string;
}

export async function verifySupabaseJwt(secret: string, token: string): Promise<VerifiedUser | null> {
  try {
    const parts = token.split(".");
    if (parts.length !== 3) return null;
    const [headerB64, payloadB64, signatureB64] = parts;
    const header = JSON.parse(new TextDecoder().decode(base64UrlToBytes(headerB64))) as { alg?: string };
    if (header.alg !== "HS256") return null;
    const key = await crypto.subtle.importKey(
      "raw",
      new TextEncoder().encode(secret),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["verify"],
    );
    const valid = await crypto.subtle.verify(
      "HMAC",
      key,
      base64UrlToBytes(signatureB64),
      new TextEncoder().encode(`${headerB64}.${payloadB64}`),
    );
    if (!valid) return null;
    const payload = JSON.parse(new TextDecoder().decode(base64UrlToBytes(payloadB64))) as Record<string, unknown>;
    const now = Math.floor(Date.now() / 1000);
    if (typeof payload.exp === "number" && payload.exp + 30 < now) return null;
    if (typeof payload.nbf === "number" && payload.nbf - 30 > now) return null;
    const sub = typeof payload.sub === "string" ? payload.sub : "";
    if (!sub) return null;
    return { id: sub, email: typeof payload.email === "string" ? payload.email : undefined };
  } catch {
    return null;
  }
}

export async function authenticateUser(
  request: Request,
  env: Env,
): Promise<{ ok: true; user: VerifiedUser } | { ok: false; response: Response }> {
  const header = request.headers.get("authorization") ?? "";
  if (!header.toLowerCase().startsWith("bearer ")) {
    return { ok: false, response: errorResponse("unauthorized", "User access token required", 401) };
  }
  const token = header.slice(7).trim();
  if (!token) return { ok: false, response: errorResponse("unauthorized", "User access token required", 401) };

  let user: VerifiedUser | null = null;
  const jwtSecret = envStr(env, "SUPABASE_JWT_SECRET");
  if (jwtSecret) {
    user = await verifySupabaseJwt(jwtSecret, token);
  }
  if (!user) {
    const supabaseUrl = envStr(env, "SUPABASE_URL").replace(/\/$/, "");
    const anonKey = envStr(env, "SUPABASE_ANON_KEY");
    if (supabaseUrl && anonKey) {
      try {
        const resp = await timedFetch(`${supabaseUrl}/auth/v1/user`, {
          headers: { Authorization: `Bearer ${token}`, apikey: anonKey },
        }, 8000);
        if (resp.ok) {
          const data = (await resp.json()) as { id?: string; email?: string };
          if (data.id) user = { id: data.id, email: data.email };
        }
      } catch {
        // fall through to unauthorized/config error below
      }
    }
  }
  if (!user) return { ok: false, response: errorResponse("unauthorized", "Invalid or expired user token", 401) };

  const allowedEmails = envStr(env, "BOOTSTRAP_ALLOWED_EMAILS");
  if (allowedEmails) {
    const allowed = allowedEmails.split(",").map((item) => item.trim().toLowerCase()).filter(Boolean);
    if (!user.email || !allowed.includes(user.email.toLowerCase())) {
      return { ok: false, response: errorResponse("forbidden", "User is not allowed to bootstrap", 403) };
    }
  }
  return { ok: true, user };
}

export function isAdminRequest(request: Request, env: Env): boolean {
  const header = request.headers.get("authorization") ?? "";
  if (!header.toLowerCase().startsWith("bearer ")) return false;
  const token = header.slice(7).trim();
  return Boolean(env.ADMIN_TOKEN) && timingSafeEqual(token, env.ADMIN_TOKEN);
}

export interface AdminIdentity {
  /** "admin-token" (legacy Worker secret bearer) or "admin-user" (Supabase JWT). */
  kind: "admin-token" | "admin-user";
  /** Audit actor: "admin-token" or the verified admin email (lowercase). */
  actor: string;
}

/**
 * Authenticate an infrastructure-admin request.
 *
 * Two accepted principals:
 *  1. Legacy: Authorization: Bearer <ADMIN_TOKEN> (Worker secret).
 *  2. Admin Panel: a verified Supabase user JWT (same verification as
 *     bootstrap) whose email is in the ADMIN_ALLOWED_EMAILS allowlist.
 *
 * The user-JWT path fails closed when ADMIN_ALLOWED_EMAILS is not configured.
 */
export async function authenticateAdmin(
  request: Request,
  env: Env,
): Promise<{ ok: true; identity: AdminIdentity } | { ok: false; response: Response }> {
  const header = request.headers.get("authorization") ?? "";
  if (header.toLowerCase().startsWith("bearer ")) {
    const token = header.slice(7).trim();
    if (token && Boolean(env.ADMIN_TOKEN) && timingSafeEqual(token, env.ADMIN_TOKEN)) {
      return { ok: true, identity: { kind: "admin-token", actor: "admin-token" } };
    }
  }
  const auth = await authenticateUser(request, env);
  if (!auth.ok) {
    return { ok: false, response: errorResponse("unauthorized", "Admin authentication required", 401) };
  }
  const email = (auth.user.email ?? "").trim().toLowerCase();
  const allowed = envStr(env, "ADMIN_ALLOWED_EMAILS")
    .split(",")
    .map((item) => item.trim().toLowerCase())
    .filter(Boolean);
  if (!email || !allowed.includes(email)) {
    return { ok: false, response: errorResponse("forbidden", "This account is not authorized for infrastructure administration", 403) };
  }
  return { ok: true, identity: { kind: "admin-user", actor: email } };
}
