/**
 * Manager -> backend control authentication.
 *
 * Codespace runtimes no longer hold a persistent ADMIN_TOKEN, so every
 * control-plane call to a backend (`/api/v1/infra/*`, shutdown, log sync,
 * activity probes) is authenticated with a short-lived Ed25519-signed
 * assertion delivered in the `X-Control-Assertion` header. The backend
 * verifies the signature against the public JWK exposed at
 * `GET /api/v1/infra/control/pubkey`.
 *
 * Legacy deployments that still configure ADMIN_TOKEN keep working: when no
 * signing key is configured, controlHeaders() falls back to the static bearer
 * token.
 *
 * Security invariants:
 *  - The private key exists only as a Worker secret (CONTROL_SIGNING_KEY).
 *  - Assertions expire quickly (default 120s) and bind the action ("act"),
 *    runner, HTTP method+path and SHA-256 body hash, so a captured header
 *    cannot be replayed for a different request.
 */
import type { Env } from "./types.ts";
import { bytesToBase64Url, envStr, sha256Hex } from "./util.ts";

export const CONTROL_ASSERTION_HEADER = "X-Control-Assertion";

/** Action scopes enforced by the backend for control-plane calls. */
export const CONTROL_ACTS = {
  tokenActivate: "token.activate",
  tokenRevoke: "token.revoke",
  tokenStatus: "token.status",
  register: "register",
  activityRead: "activity.read",
  activityHeartbeat: "activity.heartbeat",
  operationsSync: "operations.sync",
  logsFlush: "logs.flush",
  shutdown: "shutdown",
} as const;

export type ControlAct = (typeof CONTROL_ACTS)[keyof typeof CONTROL_ACTS];

const DEFAULT_TTL_SECONDS = 120;

interface ControlClaims {
  iss: "dhira-control";
  aud: "dhira-backend";
  act: string;
  jti: string;
  iat: number;
  exp: number;
  runner_id?: string;
  method?: string;
  path?: string;
  body_hash?: string;
}

let cachedKey: { material: string; privateKey: CryptoKey } | null = null;

function importPrivateKey(material: string): Promise<CryptoKey> {
  const raw = material.trim();
  let der: Uint8Array;
  try {
    // Accept base64/std64 PKCS8 DER. Hex is rejected by design.
    const normalized = raw.replace(/-/g, "+").replace(/_/g, "/");
    const binary = atob(normalized + "=".repeat((4 - (normalized.length % 4)) % 4));
    der = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i += 1) der[i] = binary.charCodeAt(i);
  } catch {
    throw new Error("CONTROL_SIGNING_KEY must be a base64-encoded PKCS8 Ed25519 private key");
  }
  // extractable=true is required to derive the public JWK for /control/pubkey;
  // the private material stays Worker-memory-only and is never served.
  return crypto.subtle.importKey("pkcs8", der, { name: "Ed25519" }, true, ["sign"]);
}

export async function hasControlSigningKey(env: Env): Promise<boolean> {
  return Boolean(envStr(env, "CONTROL_SIGNING_KEY"));
}

async function signingKey(env: Env): Promise<CryptoKey> {
  const material = envStr(env, "CONTROL_SIGNING_KEY");
  if (material) {
    if (!cachedKey || cachedKey.material !== material) {
      cachedKey = { material, privateKey: await importPrivateKey(material) };
    }
    return cachedKey.privateKey;
  }
  throw new Error("CONTROL_SIGNING_KEY is not configured as a Worker secret");
}

function base64UrlEncodeJson(value: unknown): string {
  return bytesToBase64Url(new TextEncoder().encode(JSON.stringify(value)));
}

export interface ControlAssertionInput {
  act: ControlAct | string;
  runnerId?: string | null;
  method?: string;
  path?: string;
  body?: unknown;
  ttlSeconds?: number;
  keyId?: string | null;
}

export interface ControlAssertion {
  token: string;
  claims: ControlClaims & { kid?: string };
}

/** Sign a control assertion for one outbound backend request. */
export async function signControlAssertion(
  env: Env,
  input: ControlAssertionInput,
): Promise<ControlAssertion> {
  const privateKey = await signingKey(env);
  const now = Math.floor(Date.now() / 1000);
  const ttl = Math.min(600, Math.max(15, Math.floor(input.ttlSeconds ?? DEFAULT_TTL_SECONDS)));
  const claims: ControlClaims & { kid?: string } = {
    iss: "dhira-control",
    aud: "dhira-backend",
    act: String(input.act),
    jti: crypto.randomUUID(),
    iat: now,
    exp: now + ttl,
  };
  if (input.runnerId) claims.runner_id = input.runnerId;
  if (input.method) claims.method = input.method.toUpperCase();
  if (input.path) claims.path = input.path;
  if (input.body !== undefined) {
    claims.body_hash = await sha256Hex(typeof input.body === "string" ? input.body : JSON.stringify(input.body));
  }
  const kid = input.keyId !== undefined ? input.keyId : envStr(env, "CONTROL_SIGNING_KEY_ID");
  if (kid) claims.kid = kid;

  const header = { alg: "EdDSA", typ: "JWT", ...(kid ? { kid } : {}) };
  const signingInput = `${base64UrlEncodeJson(header)}.${base64UrlEncodeJson(claims)}`;
  const signature = await crypto.subtle.sign(
    { name: "Ed25519" },
    privateKey,
    new TextEncoder().encode(signingInput),
  );
  return {
    token: `${signingInput}.${bytesToBase64Url(new Uint8Array(signature))}`,
    claims,
  };
}

/**
 * Build headers for an authenticated control-plane -> backend call.
 * Falls back to the legacy static bearer token when no signing key is set.
 */
export async function controlHeaders(
  env: Env,
  input: ControlAssertionInput & { contentType?: boolean },
): Promise<Record<string, string>> {
  const headers: Record<string, string> = {};
  if (await hasControlSigningKey(env)) {
    const assertion = await signControlAssertion(env, input);
    headers[CONTROL_ASSERTION_HEADER] = assertion.token;
  } else {
    const adminToken = envStr(env, "ADMIN_TOKEN");
    if (!adminToken) throw new Error("Neither CONTROL_SIGNING_KEY nor ADMIN_TOKEN is configured for control-plane calls");
    headers.Authorization = `Bearer ${adminToken}`;
  }
  if (input.contentType !== false) headers["Content-Type"] = "application/json";
  return headers;
}

/** Public JWK for the configured signing key (safe to serve unauthenticated). */
export async function controlPublicJwk(env: Env): Promise<{ alg: string; kty: string; crv: string; x: string; kid: string | null; key_ops: string[] }> {
  const privateKey = await signingKey(env);
  // Exporting an Ed25519 private key as JWK yields both halves; we keep only
  // the public `x` parameter.
  const jwk = await crypto.subtle.exportKey("jwk", privateKey) as JsonWebKey;
  if (!jwk.x) throw new Error("Unable to derive public key from CONTROL_SIGNING_KEY");
  const kid = envStr(env, "CONTROL_SIGNING_KEY_ID");
  return {
    alg: "EdDSA",
    kty: "OKP",
    crv: "Ed25519",
    x: jwk.x,
    kid: kid || null,
    key_ops: ["verify"],
  };
}

export async function handleControlPubkey(env: Env): Promise<Response> {
  if (!(await hasControlSigningKey(env))) {
    return new Response(
      JSON.stringify({ ok: false, error: { code: "signing_key_not_configured", message: "CONTROL_SIGNING_KEY is not configured; legacy ADMIN_TOKEN auth is active" } }),
      { status: 404, headers: { "content-type": "application/json" } },
    );
  }
  try {
    const jwk = await controlPublicJwk(env);
    return new Response(JSON.stringify({ ok: true, jwk }), {
      status: 200,
      headers: { "content-type": "application/json", "cache-control": "public, max-age=300" },
    });
  } catch (err) {
    return new Response(
      JSON.stringify({ ok: false, error: { code: "signing_key_invalid", message: err instanceof Error ? err.message : String(err) } }),
      { status: 503, headers: { "content-type": "application/json" } },
    );
  }
}
