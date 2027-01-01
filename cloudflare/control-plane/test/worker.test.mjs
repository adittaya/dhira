import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { test } from "node:test";

import worker from "../src/index.ts";
import { runRunnerOperation } from "../src/lifecycle.ts";
import {
  doRequest,
  jsonRequest,
  jsonResponse,
  makeEnv,
  makeExecutionContext,
  mockFetch,
  userJwt,
} from "./helpers.mjs";

const CONTROL_URL = "https://control.example";

async function seedRunner(env, {
  id = "runner-seed",
  scope = "user:seed",
  user = "user-seed",
  workspace = "ws-seed",
  operationId = "op-seed",
} = {}) {
  const claim = await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope,
      candidate_runner_id: id,
      workspace_id: workspace,
      assigned_user_id: user,
      operation_id: operationId,
      lease_ttl_seconds: 300,
    },
  });
  assert.equal(claim.status, 200);
  return claim.data.runner;
}

async function transitionToReady(env, id, backendUrl) {
  for (const status of ["STARTING", "DEPLOYING", "VERIFYING"]) {
    const response = await doRequest(env, "/_do/runner/transition", {
      method: "POST",
      body: { id, newStatus: status },
    });
    assert.equal(response.status, 200);
  }
  const ready = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id, newStatus: "READY", update: { backend_url: backendUrl } },
  });
  assert.equal(ready.status, 200);
  return ready.data.runner;
}

test("Worker health/CORS/admin guards and validation reject secrets in request bodies", async () => {
  const env = makeEnv({ ALLOWED_ORIGINS: "https://allowed.example" });

  const health = await worker.fetch(
    jsonRequest("/health", { headers: { origin: "https://allowed.example" } }),
    env,
    makeExecutionContext(),
  );
  assert.equal(health.status, 200);
  const healthBody = await health.json();
  assert.equal(healthBody.status, "ok");
  assert.equal(healthBody.service, "dhira-control");
  assert.equal(health.headers.get("access-control-allow-origin"), "https://allowed.example");

  const options = await worker.fetch(
    new Request(`${CONTROL_URL}/api/v1/infra/runners`, {
      method: "OPTIONS",
      headers: {
        origin: "https://evil.example",
        "access-control-request-method": "GET",
      },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(options.status, 204);
  assert.notEqual(options.headers.get("access-control-allow-origin"), "https://evil.example");

  const unauthenticated = await worker.fetch(
    jsonRequest("/api/v1/infra/runners"),
    env,
    makeExecutionContext(),
  );
  assert.equal(unauthenticated.status, 401);
  assert.equal((await unauthenticated.json()).error.code, "unauthorized");

  const wrongToken = await worker.fetch(
    jsonRequest("/api/v1/infra/runners", { headers: { authorization: "Bearer wrong-token" } }),
    env,
    makeExecutionContext(),
  );
  assert.equal(wrongToken.status, 401);

  const runners = await worker.fetch(
    jsonRequest("/api/v1/infra/runners", {
      headers: { authorization: "Bearer test-admin-token" },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(runners.status, 200);
  assert.deepEqual((await runners.json()).runners, []);

  const secretBody = await worker.fetch(
    jsonRequest("/api/v1/infra/accounts", {
      method: "POST",
      headers: { authorization: "Bearer test-admin-token" },
      body: { login: "octo", pat: "ghp_thisShouldNeverBeAccepted123456" },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(secretBody.status, 400);
  const secretJson = await secretBody.json();
  assert.equal(secretJson.error.code, "secret_in_body");
  assert.ok(!JSON.stringify(secretJson).includes("ghp_thisShouldNeverBeAccepted123456"));

  const wrongMethod = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap"),
    env,
    makeExecutionContext(),
  );
  assert.equal(wrongMethod.status, 405);

  const unknown = await worker.fetch(
    jsonRequest("/not-a-route"),
    env,
    makeExecutionContext(),
  );
  assert.equal(unknown.status, 404);
});

test("Account refresh checks repository access per account and exposes inaccessible repositories", async () => {
  const tokenOne = "ghp_fakeAccountTokenOne1234567890";
  const tokenTwo = "ghp_fakeAccountTokenTwo1234567890";
  const env = makeEnv({
    GITHUB_TOKEN_1: tokenOne,
    GITHUB_TOKEN_2: tokenTwo,
    GITHUB_REPOSITORY: "ritamgaming829-spec/dhira",
  });
  const mock = mockFetch(async (call) => {
    if (call.url === "https://api.github.com/user" && call.method === "GET") {
      if (call.headers.get("authorization") === `Bearer ${tokenOne}`) {
        return jsonResponse({ login: "octo-one", email: "one@example.com" });
      }
      if (call.headers.get("authorization") === `Bearer ${tokenTwo}`) {
        return jsonResponse({ login: "octo-two", email: "two@example.com" });
      }
    }
    if (call.url === "https://api.github.com/repos/ritamgaming829-spec/dhira" && call.method === "GET") {
      if (call.headers.get("authorization") === `Bearer ${tokenOne}`) {
        return jsonResponse({
          id: 12345,
          full_name: "ritamgaming829-spec/dhira",
          private: true,
          default_branch: "main",
          permissions: { pull: true, push: true },
        });
      }
      if (call.headers.get("authorization") === `Bearer ${tokenTwo}`) {
        return jsonResponse({ message: "Not Found" }, 404);
      }
    }
    if (call.url === "https://api.github.com/user/codespaces?per_page=100" && call.method === "GET") {
      return jsonResponse({
        codespaces: [
          {
            id: "cs-one",
            name: "octo-one-codespace",
            state: "Available",
            repository: { full_name: "ritamgaming829-spec/dhira" },
            machine: { name: "basicLinux32gb" },
          },
        ],
      });
    }
    return jsonResponse({ detail: `unexpected ${call.method} ${call.url}` }, 500);
  });

  try {
    const response = await worker.fetch(
      jsonRequest("/api/v1/infra/accounts/refresh", {
        method: "POST",
        headers: { authorization: "Bearer test-admin-token" },
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.repository, "ritamgaming829-spec/dhira");
    assert.equal(body.authorized, 1);
    assert.equal(body.repository_unavailable, 1);
    assert.equal(body.accounts.length, 2);
    const one = body.accounts.find((account) => account.login === "octo-one");
    const two = body.accounts.find((account) => account.login === "octo-two");
    assert.equal(one.authorization_status, "authorized");
    assert.equal(one.eligibility, "eligible");
    assert.equal(one.usage_info.repository_access, true);
    assert.equal(one.available_codespaces, 1);
    assert.equal(two.authorization_status, "ineligible");
    assert.equal(two.eligibility, "ineligible");
    assert.equal(two.usage_info.repository_access, false);
    assert.equal(two.available_codespaces, 0);
    assert.match(two.usage_info.repository_error, /not found or is not accessible/);
    assert.ok(body.errors.some((entry) => entry.login === "octo-two" && /repository/i.test(entry.error)));
    const text = JSON.stringify(body);
    assert.ok(!text.includes(tokenOne));
    assert.ok(!text.includes(tokenTwo));
  } finally {
    mock.restore();
  }
});

test("Lifecycle fails repository verification clearly if repository access disappears after validation", async () => {
  const env = makeEnv({
    GITHUB_TOKEN_1: "ghp_fakeLifecycleToken1234567890",
    GITHUB_REPOSITORY: "ritamgaming829-spec/dhira",
  });
  await seedRunner(env, {
    id: "runner-repo-lost",
    scope: "user:repo-lost",
    user: "repo-user",
    workspace: "ws-repo-lost",
    operationId: "op-repo-lost",
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: {
      operation_id: "op-repo-lost",
      runner_id: "runner-repo-lost",
      workspace_id: "ws-repo-lost",
      actor_id: "repo-user",
      operation_type: "provision",
      trigger: "bootstrap",
      status: "requested",
    },
  });
  let repoLookups = 0;
  const mock = mockFetch(async (call) => {
    if (call.url === "https://api.github.com/user" && call.method === "GET") {
      return jsonResponse({ login: "octo-repo", email: "repo@example.com" });
    }
    if (call.url === "https://api.github.com/repos/ritamgaming829-spec/dhira" && call.method === "GET") {
      repoLookups += 1;
      if (repoLookups === 1) {
        return jsonResponse({
          id: 77,
          full_name: "ritamgaming829-spec/dhira",
          private: true,
          default_branch: "main",
          permissions: { pull: true, push: true },
        });
      }
      return jsonResponse({ message: "Not Found" }, 404);
    }
    if (call.url === "https://api.github.com/user/codespaces?per_page=100" && call.method === "GET") {
      return jsonResponse({ codespaces: [] });
    }
    return jsonResponse({ detail: `unexpected ${call.method} ${call.url}` }, 500);
  });

  try {
    await runRunnerOperation(env, {
      runner_id: "runner-repo-lost",
      operation_id: "op-repo-lost",
      action: "provision",
      workspace_id: "ws-repo-lost",
      user_id: "repo-user",
      trigger: "bootstrap",
      operation_type: "provision",
    });
    const runnerResult = await doRequest(env, "/_do/runner/get?id=runner-repo-lost");
    assert.equal(runnerResult.data.runner.status, "FAILED");
    assert.equal(runnerResult.data.runner.last_error_stage, "repository.verification");
    assert.match(runnerResult.data.runner.last_error, /does not exist or is not accessible/);
    const operation = await doRequest(env, "/_do/op/get?id=op-repo-lost&include_events=1");
    assert.equal(operation.data.operation.status, "failed");
    assert.equal(operation.data.operation.error_stage, "repository.verification");
    const event = operation.data.events.find((item) => item.event_type === "repository.verification" && item.status === "failed");
    assert.ok(event);
    assert.match(event.message, /does not exist or is not accessible/);
    const lease = await doRequest(env, "/_do/lease/acquire", {
      method: "POST",
      body: { key: "runner:runner-repo-lost", holder: "verify-released", ttlSeconds: 30 },
    });
    assert.equal(lease.status, 200);
  } finally {
    mock.restore();
  }
});

test("Bootstrap verifies JWT/allowlist, returns 202 for provisioning and records staged failure", async () => {
  const env = makeEnv({
    BOOTSTRAP_ALLOWED_EMAILS: "allowed@example.com",
    GITHUB_REPOSITORY: "ritamgaming829-spec/dhira",
  });

  const noAuth = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", { method: "POST", body: {} }),
    env,
    makeExecutionContext(),
  );
  assert.equal(noAuth.status, 401);

  const badSignature = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: {},
      headers: { authorization: `Bearer ${userJwt({ sub: "user-a", email: "allowed@example.com" }, "wrong-secret")}` },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(badSignature.status, 401);

  const expired = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: {},
      headers: {
        authorization: `Bearer ${userJwt({
          sub: "user-a",
          email: "allowed@example.com",
          extra: { exp: Math.floor(Date.now() / 1000) - 3600 },
        })}`,
      },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(expired.status, 401);

  const disallowed = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: {},
      headers: { authorization: `Bearer ${userJwt({ sub: "user-b", email: "other@example.com" })}` },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(disallowed.status, 403);

  const ctx = makeExecutionContext();
  const response = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: {},
      headers: { authorization: `Bearer ${userJwt({ sub: "user-a", email: "allowed@example.com" })}` },
    }),
    env,
    ctx,
  );
  assert.equal(response.status, 202);
  const body = await response.json();
  assert.equal(body.ok, true);
  assert.equal(body.runner_id.startsWith("runner-"), true);
  assert.equal(body.operation_id.startsWith("op-"), true);
  assert.equal(body.status, "PROVISIONING");

  await ctx.drain();

  const runner = await doRequest(env, `/_do/runner/get?id=${encodeURIComponent(body.runner_id)}`);
  assert.equal(runner.status, 200);
  assert.equal(runner.data.runner.assigned_user_id, "user-a");
  assert.equal(runner.data.runner.scope, "user:user-a");
  assert.equal(runner.data.runner.status, "FAILED");
  assert.equal(runner.data.runner.last_error_stage, "account.validation");
  assert.equal(runner.data.runner.current_operation_id, null);

  const operation = await doRequest(
    env,
    `/_do/op/get?id=${encodeURIComponent(body.operation_id)}&include_events=1`,
  );
  assert.equal(operation.status, 200);
  assert.equal(operation.data.operation.status, "failed");
  assert.equal(operation.data.operation.error_stage, "account.validation");
  assert.match(operation.data.operation.error, /No authorized GitHub accounts/);
  const eventTypes = operation.data.events.map((event) => event.event_type);
  assert.ok(eventTypes.includes("operation.requested"));
  assert.ok(eventTypes.includes("operation.accepted"));
  assert.ok(eventTypes.includes("operation.running"));
  assert.ok(eventTypes.includes("account.validation"));
  assert.ok(eventTypes.includes("operation.failed"));
  const failedEvent = operation.data.events.find((event) => event.event_type === "operation.failed");
  assert.equal(failedEvent.status, "failed");
  assert.equal(failedEvent.stage, "account.validation");

  const lease = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: `runner:${body.runner_id}`, holder: "verify-released", ttlSeconds: 30 },
  });
  assert.equal(lease.status, 200);
});

test("Bootstrap enforces runner ownership and reports in-progress operations without duplicating work", async () => {
  const env = makeEnv();
  await seedRunner(env, {
    id: "runner-owned",
    scope: "user:owner",
    user: "owner",
    workspace: "ws-owner",
    operationId: "op-owned",
  });

  const forOther = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: { runner_id: "runner-owned" },
      headers: { authorization: `Bearer ${userJwt({ sub: "intruder", email: "intruder@example.com" })}` },
    }),
    env,
    makeExecutionContext(),
  );
  assert.equal(forOther.status, 403);
  assert.equal((await forOther.json()).error.code, "forbidden");

  const ctx = makeExecutionContext();
  const owner = await worker.fetch(
    jsonRequest("/api/v1/infra/bootstrap", {
      method: "POST",
      body: { runner_id: "runner-owned" },
      headers: { authorization: `Bearer ${userJwt({ sub: "owner", email: "owner@example.com" })}` },
    }),
    env,
    ctx,
  );
  assert.equal(owner.status, 202);
  const ownerBody = await owner.json();
  assert.equal(ownerBody.runner_id, "runner-owned");
  assert.equal(ownerBody.operation_id, "op-owned");
  assert.equal(ownerBody.status, "PROVISIONING");
  await ctx.drain();
});

test("Bootstrap issues temporary tokens for READY runners, persists only hashes and enforces revoke ownership", async () => {
  const env = makeEnv({ TOKEN_ACTIVATE_RETRIES: "1" });
  await seedRunner(env, {
    id: "runner-ready",
    scope: "user:ready-user",
    user: "ready-user",
    workspace: "ws-ready",
    operationId: "op-ready",
  });
  await transitionToReady(env, "runner-ready", "https://ready-backend.example");

  let activationBody = null;
  let revokeBody = null;
  const tokenExpiry = new Date(Date.now() + 3600 * 1000).toISOString();
  const mock = mockFetch(async (call) => {
    if (call.url === "https://ready-backend.example/api/v1/infra/token/activate" && call.method === "POST") {
      activationBody = call.body;
      assert.equal(call.headers.get("authorization"), "Bearer test-admin-token");
      return jsonResponse({ ok: true, token_expires_at: tokenExpiry });
    }
    if (call.url === "https://ready-backend.example/api/v1/infra/token/revoke" && call.method === "POST") {
      revokeBody = call.body;
      assert.equal(call.headers.get("authorization"), "Bearer test-admin-token");
      return jsonResponse({ ok: true });
    }
    return jsonResponse({}, 404);
  });

  try {
    const bootstrap = await worker.fetch(
      jsonRequest("/api/v1/infra/bootstrap", {
        method: "POST",
        body: {},
        headers: { authorization: `Bearer ${userJwt({ sub: "ready-user", email: "ready@example.com" })}` },
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(bootstrap.status, 200);
    const body = await bootstrap.json();
    assert.equal(body.status, "READY");
    assert.equal(body.runner_id, "runner-ready");
    assert.equal(body.operation_id, "op-ready");
    assert.equal(body.backend_url, "https://ready-backend.example");
    assert.ok(body.token.length >= 32);
    assert.equal(body.expires_at, tokenExpiry);
    assert.equal(body.token_expires_at, tokenExpiry);
    assert.ok(activationBody);
    assert.equal(activationBody.token, body.token);
    assert.equal(activationBody.ttl_seconds, 3600);

    const expectedHash = createHash("sha256").update(body.token).digest("hex");
    const session = await doRequest(env, "/_do/token/get", {
      method: "POST",
      body: { token_hash: expectedHash },
    });
    assert.equal(session.data.active, true);
    assert.equal(session.data.session.runner_id, "runner-ready");
    assert.equal(session.data.session.user_id, "ready-user");
    const persisted = await env.FLEET_DO.storage.snapshot();
    assert.ok(!JSON.stringify(persisted).includes(body.token));

    const foreignRevoke = await worker.fetch(
      jsonRequest("/api/v1/infra/bootstrap/revoke", {
        method: "POST",
        body: { token: body.token },
        headers: { authorization: `Bearer ${userJwt({ sub: "other-user", email: "other@example.com" })}` },
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(foreignRevoke.status, 403);
    assert.equal(revokeBody, null);

    const ownerRevoke = await worker.fetch(
      jsonRequest("/api/v1/infra/bootstrap/revoke", {
        method: "POST",
        body: { token: body.token },
        headers: { authorization: `Bearer ${userJwt({ sub: "ready-user", email: "ready@example.com" })}` },
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(ownerRevoke.status, 200);
    const revokeJson = await ownerRevoke.json();
    assert.equal(revokeJson.revoked, true);
    assert.ok(revokeBody);
    assert.equal(revokeBody.token_hash, expectedHash);
    const afterRevoke = await doRequest(env, "/_do/token/get", {
      method: "POST",
      body: { token_hash: expectedHash },
    });
    assert.equal(afterRevoke.data.active, false);

    // A failed activation returns a redacted 502 and stores no token session.
    mock.restore();
    const failingMock = mockFetch(async () =>
      jsonResponse({ detail: "activation rejected v365_abcdefghijklmnopqrstuvwx" }, 503),
    );
    try {
      const failed = await worker.fetch(
        jsonRequest("/api/v1/infra/bootstrap", {
          method: "POST",
          body: {},
          headers: { authorization: `Bearer ${userJwt({ sub: "ready-user", email: "ready@example.com" })}` },
        }),
        env,
        makeExecutionContext(),
      );
      assert.equal(failed.status, 502);
      const failedJson = await failed.json();
      assert.equal(failedJson.error.code, "token_activation_failed");
      assert.ok(!JSON.stringify(failedJson).includes("v365_abcdefghijklmnopqrstuvwx"));
      assert.ok(JSON.stringify(failedJson).includes("[REDACTED]"));
    } finally {
      failingMock.restore();
    }
  } finally {
    mock.restore();
  }
});

test("Admin runner/fleet endpoints expose safe runner state and block deleting active runners", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: {
      login: "octo-admin",
      pat_index: 1,
      authorization_status: "authorized",
      eligibility: "eligible",
      max_runners: 2,
    },
  });
  await seedRunner(env, { id: "runner-admin", scope: "user:admin-test", operationId: "op-admin" });
  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: {
      id: "runner-admin",
      patch: { token_hash: "secret-token-hash-value", backend_url: "https://admin-backend.example" },
    },
  });

  const headers = { authorization: "Bearer test-admin-token" };
  const runners = await worker.fetch(
    jsonRequest("/api/v1/infra/runners", { headers }),
    env,
    makeExecutionContext(),
  );
  assert.equal(runners.status, 200);
  const runnersBody = await runners.json();
  assert.equal(runnersBody.runners.length, 1);
  assert.equal(runnersBody.runners[0].id, "runner-admin");
  assert.equal("token_hash" in runnersBody.runners[0], false);
  assert.ok(!JSON.stringify(runnersBody).includes("secret-token-hash-value"));

  const filtered = await worker.fetch(
    jsonRequest("/api/v1/infra/runners?status=READY", { headers }),
    env,
    makeExecutionContext(),
  );
  assert.equal((await filtered.json()).runners.length, 0);

  const stats = await worker.fetch(
    jsonRequest("/api/v1/infra/fleet/stats", { headers }),
    env,
    makeExecutionContext(),
  );
  assert.equal(stats.status, 200);
  const statsBody = await stats.json();
  assert.equal(statsBody.stats.total_runners, 1);
  assert.equal(statsBody.stats.total_accounts, 1);
  assert.equal(statsBody.stats.eligible_accounts, 1);

  const accounts = await worker.fetch(
    jsonRequest("/api/v1/infra/fleet/accounts", { headers }),
    env,
    makeExecutionContext(),
  );
  assert.equal((await accounts.json()).accounts[0].login, "octo-admin");

  const blockedDelete = await worker.fetch(
    jsonRequest("/api/v1/infra/runners/runner-admin", { method: "DELETE", headers }),
    env,
    makeExecutionContext(),
  );
  assert.equal(blockedDelete.status, 409);
  assert.equal((await blockedDelete.json()).error.code, "runner_busy");
});

test("runRunnerOperation reuses an available Codespace, verifies readiness, activates a redacted token and flushes logs", async () => {
  const env = makeEnv({
    GITHUB_TOKEN_1: "ghp_fakeTestToken1234567890abcdef",
    GITHUB_REPOSITORY: "ritamgaming829-spec/dhira",
    GITHUB_MAX_RUNNERS_PER_ACCOUNT: "2",
    TOKEN_ACTIVATE_RETRIES: "1",
    HEALTH_POLL_INTERVAL_MS: "50",
  });
  await seedRunner(env, {
    id: "runner-life",
    scope: "user:life",
    user: "life-user",
    workspace: "ws-life",
    operationId: "op-life",
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: {
      operation_id: "op-life",
      runner_id: "runner-life",
      workspace_id: "ws-life",
      actor_id: "life-user",
      operation_type: "provision",
      trigger: "bootstrap",
      status: "requested",
    },
  });

  const backend = "https://demo-codespace-8000.app.github.dev";
  const seen = new Set();
  let activationToken = null;
  const mock = mockFetch(async (call) => {
    const url = call.url;
    seen.add(`${call.method} ${url}`);
    if (url === "https://api.github.com/user" && call.method === "GET") {
      return jsonResponse({ login: "octo-life", email: "octo-life@example.com" });
    }
    if (url === "https://api.github.com/repos/ritamgaming829-spec/dhira" && call.method === "GET") {
      return jsonResponse({
        id: 12345,
        full_name: "ritamgaming829-spec/dhira",
        private: true,
        default_branch: "main",
        permissions: { pull: true, push: true, admin: false },
      });
    }
    if (url === "https://api.github.com/user/codespaces?per_page=100" && call.method === "GET") {
      return jsonResponse({
        codespaces: [
          {
            id: "cs-life",
            name: "demo-codespace",
            state: "Available",
            repository: { full_name: "ritamgaming829-spec/dhira" },
            machine: { name: "basicLinux32gb" },
            web_url: "https://github.com/codespaces/demo-codespace",
          },
        ],
      });
    }
    if (url === "https://api.github.com/user/codespaces/demo-codespace/ports?per_page=100") {
      return jsonResponse([{ port: 8000, browse_url: backend }]);
    }
    if (url.startsWith(backend)) {
      const path = url.slice(backend.length);
      if (path === "/health" && call.method === "GET") return jsonResponse({ status: "ok" });
      if (path === "/ready" && call.method === "GET") return jsonResponse({ status: "ready" });
      if (path === "/api/v1/infra/token/activate" && call.method === "POST") {
        activationToken = call.body.token;
        return jsonResponse({
          ok: true,
          token_expires_at: new Date(Date.now() + 3600 * 1000).toISOString(),
        });
      }
      if (path === "/api/v1/infra/token/status" && call.method === "GET") {
        return jsonResponse({ token_active: true });
      }
      if (path === "/api/v1/infra/register" && call.method === "POST") return jsonResponse({ ok: true });
      if (path === "/api/v1/infra/events/import" && call.method === "POST") {
        return jsonResponse({ ok: true, accepted: 2 });
      }
      if (path === "/api/v1/infra/operations" && call.method === "POST") return jsonResponse({ ok: true });
      if (path === "/api/v1/infra/events" && call.method === "POST") return jsonResponse({ ok: true });
      if (path === "/api/v1/infra/operations/op-life/complete" && call.method === "POST") {
        return jsonResponse({ ok: true });
      }
      if (path === "/api/v1/infra/operations/op-life/flush" && call.method === "POST") {
        return jsonResponse({ ok: true });
      }
    }
    return jsonResponse({ detail: `unexpected ${call.method} ${url}` }, 500);
  });

  try {
    await runRunnerOperation(env, {
      runner_id: "runner-life",
      operation_id: "op-life",
      action: "provision",
      workspace_id: "ws-life",
      user_id: "life-user",
      trigger: "bootstrap",
      operation_type: "provision",
    });

    const runnerResult = await doRequest(env, "/_do/runner/get?id=runner-life");
    const runner = runnerResult.data.runner;
    assert.equal(runner.status, "READY");
    assert.equal(runner.codespace_name, "demo-codespace");
    assert.equal(runner.backend_url, backend);
    assert.equal(runner.github_account_login, "octo-life");
    assert.equal(runner.current_operation_id, null);
    assert.ok(runner.token_hash);
    assert.ok(runner.token_expires_at);
    assert.ok(activationToken);
    assert.equal(createHash("sha256").update(activationToken).digest("hex"), runner.token_hash);

    const account = await doRequest(env, "/_do/account/get?login=octo-life");
    assert.equal(account.data.account.runner_allocation, 1);
    assert.equal(account.data.account.eligibility, "eligible");
    assert.equal(account.data.account.provisioning_failures, 0);
    assert.ok(account.data.account.last_successful_provisioning);

    const operation = await doRequest(env, "/_do/op/get?id=op-life&include_events=1");
    assert.equal(operation.data.operation.status, "completed");
    assert.equal(operation.data.operation.error, null);
    assert.equal(operation.data.operation.completion_synced, true);
    assert.equal(operation.data.operation.synced_to_backend, true);
    const eventTypes = operation.data.events.map((event) => event.event_type);
    for (const expected of [
      "operation.requested",
      "operation.accepted",
      "operation.running",
      "account.validation",
      "account.selection",
      "codespace.discovery",
      "codespace.reuse",
      "repository.verification",
      "setup.started",
      "readiness.url_discovery",
      "readiness.health",
      "readiness.ready",
      "setup.completed",
      "token.activation",
      "runner.ready",
      "readiness.registration",
      "readiness.client_availability",
      "setup.import",
      "operation.completed",
    ]) {
      assert.ok(eventTypes.includes(expected), `missing event ${expected}`);
    }
    const seenList = [...seen].join("\n");
    assert.ok(seen.has(`POST ${backend}/api/v1/infra/token/activate`), seenList);
    assert.ok(seen.has(`POST ${backend}/api/v1/infra/register`), seenList);
    assert.ok(seen.has(`POST ${backend}/api/v1/infra/events/import`), seenList);
    assert.ok(seen.has(`POST ${backend}/api/v1/infra/operations/op-life/flush`), seenList);

    const persisted = await env.FLEET_DO.storage.snapshot();
    const serialized = JSON.stringify(persisted);
    assert.ok(!serialized.includes(activationToken));
    assert.ok(!serialized.includes("ghp_fakeTestToken1234567890abcdef"));
    assert.ok(!JSON.stringify(operation.data).includes(activationToken));

    const lease = await doRequest(env, "/_do/lease/acquire", {
      method: "POST",
      body: { key: "runner:runner-life", holder: "post-lifecycle", ttlSeconds: 30 },
    });
    assert.equal(lease.status, 200);
  } finally {
    mock.restore();
  }
});
