import { createHmac } from "node:crypto";

import { CodespaceFleetCoordinator } from "../src/fleet_do.ts";
import { RunnerCoordinator } from "../src/runner_do.ts";
import { SchedulerCoordinator } from "../src/scheduler_do.ts";

export class MemoryStorage {
  constructor(initial = undefined) {
    this.map = new Map();
    if (initial) {
      for (const [key, value] of Object.entries(initial)) {
        this.map.set(key, structuredClone(value));
      }
    }
  }

  async get(key) {
    if (!this.map.has(key)) return undefined;
    return structuredClone(this.map.get(key));
  }

  async put(key, value) {
    this.map.set(key, structuredClone(value));
  }

  async delete(key) {
    return this.map.delete(key);
  }

  async list() {
    return new Map(structuredClone([...this.map.entries()]));
  }

  snapshot() {
    return Object.fromEntries(structuredClone([...this.map.entries()]));
  }
}

export class FakeState {
  constructor(storage = new MemoryStorage()) {
    this.storage = storage;
    this.id = { name: "fake-do", toString: () => "fake-do" };
    this.promise = Promise.resolve();
  }

  blockConcurrencyWhile(fn) {
    this.promise = this.promise.then(fn);
    return this.promise;
  }

  ready() {
    return this.promise;
  }
}

export class FakeKV {
  constructor() {
    this.map = new Map();
  }

  async get(key) {
    return this.map.has(key) ? this.map.get(key) : null;
  }

  async put(key, value) {
    this.map.set(key, String(value));
  }

  async delete(key) {
    return this.map.delete(key);
  }
}

function createNamespace(ctor, getEnv, storage = new MemoryStorage()) {
  const instances = new Map();
  const namespace = {
    storage,
    lastEntry: null,
    idFromName(name) {
      return { name: String(name), toString: () => String(name) };
    },
    get(id) {
      const key = id?.name ?? String(id);
      let entry = instances.get(key);
      if (!entry) {
        const state = new FakeState(storage);
        const instance = ctor(state, getEnv());
        entry = { state, instance, ready: state.ready() };
        instances.set(key, entry);
        namespace.lastEntry = entry;
      }
      return {
        async fetch(input, init) {
          await entry.ready;
          const request = input instanceof Request ? input : new Request(String(input), init);
          return entry.instance.fetch(request);
        },
      };
    },
    async callInstance(path, init = {}) {
      const entry = namespace.lastEntry;
      if (!entry) throw new Error("No DO instance created yet");
      await entry.ready;
      return entry.instance.fetch(new Request(`http://do${path}`, init));
    },
    async restart() {
      instances.clear();
      namespace.lastEntry = null;
    },
  };
  return namespace;
}

export function makeEnv(overrides = {}) {
  const env = {
    ADMIN_TOKEN: "test-admin-token",
    SUPABASE_JWT_SECRET: "test-jwt-secret",
    IDLE_GRACE_MINUTES: "15",
    BACKEND_AUTH_TOKEN_TTL_SECONDS: "3600",
    ...overrides,
  };
  env.CONFIG_KV = overrides.CONFIG_KV ?? new FakeKV();
  env.FLEET_DO = overrides.FLEET_DO ?? createNamespace(
    (state, currentEnv) => new CodespaceFleetCoordinator(state, currentEnv),
    () => env,
  );
  env.SCHEDULER_DO = overrides.SCHEDULER_DO ?? createNamespace(
    (state, currentEnv) => new SchedulerCoordinator(state, currentEnv),
    () => env,
  );
  env.RUNNER_DO = overrides.RUNNER_DO ?? createNamespace(
    (state, currentEnv) => new RunnerCoordinator(state, currentEnv),
    () => env,
  );
  return env;
}

export function makeExecutionContext() {
  const waits = [];
  return {
    waits,
    waitUntil(promise) {
      waits.push(Promise.resolve(promise));
    },
    passThroughOnException() {},
    async drain() {
      return await Promise.allSettled(waits);
    },
  };
}

export function jsonRequest(url, options = {}) {
  const { method = "GET", body, headers = {} } = options;
  const init = { method, headers: { ...headers } };
  if (body !== undefined) {
    init.headers["content-type"] = init.headers["content-type"] ?? "application/json";
    init.body = typeof body === "string" ? body : JSON.stringify(body);
  }
  return new Request(url.startsWith("http") ? url : `https://control.example${url}`, init);
}

export async function callWorker(worker, path, options = {}, env = null, ctx = null) {
  const request = path instanceof Request ? path : jsonRequest(path, options);
  return await worker.fetch(request, env, ctx ?? makeExecutionContext());
}

export function jsonResponse(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", ...headers },
  });
}

export function mockFetch(handler) {
  const original = globalThis.fetch;
  const calls = [];
  globalThis.fetch = async (input, init = {}) => {
    const request = input instanceof Request ? input : new Request(String(input), init);
    const url = request.url;
    const method = request.method.toUpperCase();
    let parsedBody = null;
    if (!["GET", "HEAD"].includes(method)) {
      const text = await request.clone().text().catch(() => "");
      if (text) {
        try {
          parsedBody = JSON.parse(text);
        } catch {
          parsedBody = text;
        }
      }
    }
    const call = { url, method, headers: request.headers, body: parsedBody, request };
    calls.push(call);
    return await handler(call, calls);
  };
  return {
    calls,
    restore() {
      globalThis.fetch = original;
    },
  };
}

function base64Url(value) {
  return Buffer.from(value).toString("base64url");
}

export function signTestJwt(secret, payload, header = { alg: "HS256", typ: "JWT" }) {
  const encodedHeader = base64Url(JSON.stringify(header));
  const encodedPayload = base64Url(JSON.stringify(payload));
  const signature = createHmac("sha256", secret)
    .update(`${encodedHeader}.${encodedPayload}`)
    .digest("base64url");
  return `${encodedHeader}.${encodedPayload}.${signature}`;
}

export function userJwt(user = { sub: "user-a", email: "user-a@example.com" }, secret = "test-jwt-secret") {
  const now = Math.floor(Date.now() / 1000);
  return signTestJwt(secret, {
    sub: user.sub,
    email: user.email,
    iat: now,
    exp: now + 3600,
    ...user.extra,
  });
}

export async function doRequest(env, path, { method = "GET", body, headers = {} } = {}) {
  const stub = env.FLEET_DO.get(env.FLEET_DO.idFromName("global"));
  const init = { method, headers: { ...headers } };
  if (body !== undefined) {
    init.headers["content-type"] = "application/json";
    init.body = JSON.stringify(body);
  }
  const response = await stub.fetch(`http://do${path}`, init);
  let data = null;
  try {
    data = await response.json();
  } catch {
    data = null;
  }
  return { status: response.status, data };
}

export async function schedulerRequest(env, path, { method = "GET", body } = {}) {
  const stub = env.SCHEDULER_DO.get(env.SCHEDULER_DO.idFromName("global"));
  const init = { method, headers: {} };
  if (body !== undefined) {
    init.headers["content-type"] = "application/json";
    init.body = JSON.stringify(body);
  }
  const response = await stub.fetch(`http://do${path}`, init);
  return { status: response.status, data: await response.json() };
}
