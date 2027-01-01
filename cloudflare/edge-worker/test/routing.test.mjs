import assert from "node:assert/strict";
import { afterEach, beforeEach, test } from "node:test";

import worker from "../src/index.ts";

const originalFetch = globalThis.fetch;
let fetchCalls = [];

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json",
      "access-control-allow-origin": "https://leak.example",
      "content-encoding": "gzip",
    },
  });
}

function makeEnv(overrides = {}) {
  return {
    CONTROL_PLANE_URL: "https://control.example.workers.dev",
    CODESPACE_URL: "https://demo-8000.app.github.dev",
    ...overrides,
  };
}

async function call(request, env = makeEnv()) {
  return await worker.fetch(request, env);
}

beforeEach(() => {
  fetchCalls = [];
  globalThis.fetch = async (url, init = {}) => {
    fetchCalls.push({ url: String(url), init, headers: new Headers(init.headers) });
    return jsonResponse({ ok: true, upstream: String(url) });
  };
});

afterEach(() => {
  globalThis.fetch = originalFetch;
});

test("OPTIONS preflight returns 204 with CORS headers", async () => {
  const response = await call(
    new Request("https://edge.example/api/v1/infra/bootstrap", {
      method: "OPTIONS",
      headers: { origin: "https://dhira.pages.dev" },
    }),
  );
  assert.equal(response.status, 204);
  assert.equal(
    response.headers.get("access-control-allow-origin"),
    "https://dhira.pages.dev",
  );
  assert.match(
    response.headers.get("access-control-allow-headers") ?? "",
    /x-backend-auth-token/,
  );
  assert.equal(fetchCalls.length, 0);
});

test("infra routes proxy to control plane and force no-store", async () => {
  const request = new Request("https://edge.example/api/v1/infra/bootstrap?x=1", {
    method: "POST",
    headers: {
      authorization: "Bearer user-jwt",
      "content-type": "application/json",
      origin: "https://dhira.pages.dev",
    },
    body: JSON.stringify({ workspace_id: "ws-1" }),
  });
  const response = await call(request);
  assert.equal(response.status, 200);
  assert.equal(fetchCalls.length, 1);
  assert.equal(fetchCalls[0].url, "https://control.example.workers.dev/api/v1/infra/bootstrap?x=1");
  assert.equal(fetchCalls[0].headers.get("authorization"), "Bearer user-jwt");
  assert.equal(fetchCalls[0].headers.get("host"), "control.example.workers.dev");
  assert.equal(fetchCalls[0].init.method, "POST");
  assert.equal(response.headers.get("cache-control"), "no-store");
  // Upstream CORS and stale encoding headers are stripped/overridden.
  assert.equal(
    response.headers.get("access-control-allow-origin"),
    "https://dhira.pages.dev",
  );
  assert.equal(response.headers.get("content-encoding"), null);
});

test("infra routes return 503 when control plane URL is missing", async () => {
  const response = await call(
    new Request("https://edge.example/api/v1/infra/health"),
    makeEnv({ CONTROL_PLANE_URL: "" }),
  );
  assert.equal(response.status, 503);
  const body = await response.json();
  assert.equal(body.error.code, "control_plane_unavailable");
  assert.equal(fetchCalls.length, 0);
});

test("chat, messages, agent-runs, inference and SSE routes are blocked", async () => {
  const blocked = [
    "/api/v1/chats/abc/messages",
    "/api/v1/messages/abc",
    "/api/v1/agent-runs/run-1/events",
    "/api/v1/inference/gateway/chat/completions",
    "/api/v1/workspaces/ws-1/chats",
  ];
  for (const pathname of blocked) {
    const response = await call(
      new Request(`https://edge.example${pathname}`, { method: "POST" }),
    );
    assert.equal(response.status, 403, pathname);
    const body = await response.json();
    assert.equal(body.error.code, "direct_connection_required", pathname);
  }
  assert.equal(fetchCalls.length, 0);
});

test("internal automation scheduler routes are blocked", async () => {
  const response = await call(
    new Request("https://edge.example/api/v1/automations/internal/scheduler/execute", {
      method: "POST",
    }),
  );
  assert.equal(response.status, 403);
  assert.equal(fetchCalls.length, 0);
});

test("legacy public token issuance is removed", async () => {
  const response = await call(
    new Request("https://edge.example/api/v1/token/issue", { method: "POST" }),
  );
  assert.equal(response.status, 404);
  const body = await response.json();
  assert.match(body.error.message, /bootstrap/);
  assert.equal(fetchCalls.length, 0);
});

test("public routes proxy to optional Codespace", async () => {
  const request = new Request("https://edge.example/health", {
    headers: { origin: "https://dhira.pages.dev" },
  });
  const response = await call(request, makeEnv({ CODESPACE_URL: "https://demo-8000.app.github.dev" }));
  assert.equal(response.status, 200);
  assert.equal(fetchCalls[0].url, "https://demo-8000.app.github.dev/health");
  assert.equal(response.headers.get("access-control-allow-origin"), "https://dhira.pages.dev");
});

test("public routes return 503 when no Codespace URL configured", async () => {
  const response = await call(
    new Request("https://edge.example/health"),
    makeEnv({ CODESPACE_URL: "" }),
  );
  assert.equal(response.status, 503);
  const body = await response.json();
  assert.equal(body.error.code, "backend_unavailable");
  assert.equal(fetchCalls.length, 0);
});

test("public routes reject non-GET/HEAD methods", async () => {
  const response = await call(
    new Request("https://edge.example/health", { method: "POST" }),
  );
  assert.equal(response.status, 405);
  assert.equal(fetchCalls.length, 0);
});

test("client automation CRUD proxies to Codespace", async () => {
  const request = new Request("https://edge.example/api/v1/automations", {
    method: "POST",
    headers: { authorization: "Bearer user-jwt", "content-type": "application/json" },
    body: JSON.stringify({ name: "daily" }),
  });
  const response = await call(request);
  assert.equal(response.status, 200);
  assert.equal(fetchCalls[0].url, "https://demo-8000.app.github.dev/api/v1/automations");
  assert.equal(response.headers.get("cache-control"), "no-store");
  const forwardedBody = await new Response(fetchCalls[0].init.body).json();
  assert.equal(forwardedBody.name, "daily");
});

test("unknown routes return 404 with direct connection guidance", async () => {
  const response = await call(new Request("https://edge.example/api/v1/workspaces"));
  assert.equal(response.status, 404);
  const body = await response.json();
  assert.equal(body.error.code, "not_found");
  assert.match(body.error.message, /direct Codespace backend URL/i);
  assert.equal(fetchCalls.length, 0);
});

test("rate limiting returns 429 from KV counter", async () => {
  const store = new Map();
  const kv = {
    async get(key) { return store.get(key) ?? null; },
    async put(key, value) { store.set(key, value); },
  };
  const env = makeEnv({
    RATE_LIMIT_KV: kv,
    RATE_LIMIT_MAX_REQUESTS: "2",
    RATE_LIMIT_WINDOW_SECONDS: "60",
  });
  const makeReq = () => new Request("https://edge.example/api/v1/infra/health", {
    headers: { "cf-connecting-ip": "203.0.113.7" },
  });
  assert.equal((await call(makeReq(), env)).status, 200);
  assert.equal((await call(makeReq(), env)).status, 200);
  const limited = await call(makeReq(), env);
  assert.equal(limited.status, 429);
  assert.equal(limited.headers.get("retry-after"), "60");
  assert.equal(fetchCalls.length, 2);
});

test("ALLOWED_ORIGINS restricts CORS origin", async () => {
  const env = makeEnv({ ALLOWED_ORIGINS: "https://dhira.pages.dev" });
  const response = await call(
    new Request("https://edge.example/api/v1/infra/health", {
      headers: { origin: "https://evil.example" },
    }),
    env,
  );
  assert.equal(response.headers.get("access-control-allow-origin"), null);
});

test("upstream network errors map to 502", async () => {
  globalThis.fetch = async () => { throw new Error("boom"); };
  const response = await call(new Request("https://edge.example/api/v1/infra/health"));
  assert.equal(response.status, 502);
  const body = await response.json();
  assert.equal(body.error.code, "control_plane_unavailable");
});
