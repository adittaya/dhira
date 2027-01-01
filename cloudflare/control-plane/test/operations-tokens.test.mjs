import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { test } from "node:test";

import {
  defaultTokenTtlSeconds,
  issueTokenForRunner,
  resolveTtlSeconds,
} from "../src/tokens.ts";
import {
  syncOperation,
  syncPendingOperations,
} from "../src/operations.ts";
import {
  doRequest,
  jsonResponse,
  makeEnv,
  mockFetch,
} from "./helpers.mjs";

async function seedReadyRunner(env, { id = "runner-fallback", backendUrl = "https://fallback.example" } = {}) {
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope: `scope:${id}`,
      candidate_runner_id: id,
      operation_id: `op-seed-${id}`,
      lease_ttl_seconds: 300,
    },
  });
  for (const status of ["STARTING", "DEPLOYING", "VERIFYING", "READY"]) {
    const response = await doRequest(env, "/_do/runner/transition", {
      method: "POST",
      body: {
        id,
        newStatus: status,
        ...(status === "READY" ? { update: { backend_url: backendUrl } } : {}),
      },
    });
    assert.equal(response.status, 200);
  }
  const runner = await doRequest(env, `/_do/runner/get?id=${encodeURIComponent(id)}`);
  return runner.data.runner;
}

test("syncOperation batches events, retries partial failures without duplicates and completes terminal ops", async () => {
  const env = makeEnv();
  await seedReadyRunner(env);
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: {
      operation_id: "op-sync",
      runner_id: "runner-fallback",
      workspace_id: "ws-1",
      operation_type: "provision",
      trigger: "bootstrap",
    },
  });
  for (let index = 1; index <= 101; index += 1) {
    const terminal = index === 101;
    const response = await doRequest(env, "/_do/op/event", {
      method: "POST",
      body: {
        operation_id: "op-sync",
        event: {
          event_id: `sync-e${index}`,
          event_type: terminal ? "operation.completed" : "stage.progress",
          stage: terminal ? "runner.ready" : "setup",
          action: "step",
          status: "success",
          message: `event ${index}`,
        },
      },
    });
    assert.equal(response.status, 200);
  }

  let failSecondBatch = true;
  const mock = mockFetch(async (call) => {
    if (call.url === "https://fallback.example/api/v1/infra/operations" && call.method === "POST") {
      return jsonResponse({ ok: true });
    }
    if (call.url === "https://fallback.example/api/v1/infra/events" && call.method === "POST") {
      if (call.body.events.length === 1 && failSecondBatch) {
        return jsonResponse({ detail: "temporary outage" }, 503);
      }
      return jsonResponse({ ok: true, accepted: call.body.events.length });
    }
    if (call.url.includes("/api/v1/infra/operations/op-sync/complete") && call.method === "POST") {
      return jsonResponse({ ok: true });
    }
    return jsonResponse({ detail: `unexpected ${call.method} ${call.url}` }, 500);
  });
  try {
    const first = await syncOperation(env, "op-sync");
    assert.equal(first.synced, false);
    assert.equal(first.events_synced, 100);
    assert.match(first.error, /events failed 503/);

    const firstEventsCalls = mock.calls.filter((call) => call.url.endsWith("/api/v1/infra/events"));
    assert.equal(firstEventsCalls.length, 2);
    assert.equal(firstEventsCalls[0].body.events.length, 100);
    assert.equal(firstEventsCalls[0].body.events[0].sequence_number, 1);
    assert.equal(firstEventsCalls[0].body.events[99].sequence_number, 100);
    assert.equal(firstEventsCalls[1].body.events.length, 1);
    assert.equal(firstEventsCalls[1].body.events[0].sequence_number, 101);
    assert.equal(mock.calls.some((call) => call.url.endsWith("/complete")), false);

    let opState = await doRequest(env, "/_do/op/get?id=op-sync");
    assert.equal(opState.data.operation.synced_event_count, 100);
    assert.equal(opState.data.operation.completion_synced, false);
    assert.equal(opState.data.operation.synced_to_backend, false);
    assert.equal(opState.data.operation.pending_batches, 1);

    mock.calls.length = 0;
    failSecondBatch = false;
    const second = await syncOperation(env, "op-sync");
    assert.equal(second.synced, true);
    assert.equal(second.completed, true);
    assert.equal(second.events_synced, 101);
    assert.equal(second.backend_url, "https://fallback.example");

    const retryEventCalls = mock.calls.filter((call) => call.url.endsWith("/api/v1/infra/events"));
    assert.equal(retryEventCalls.length, 1);
    assert.equal(retryEventCalls[0].body.events.length, 1);
    assert.equal(retryEventCalls[0].body.events[0].event_id, "sync-e101");
    const completeCall = mock.calls.find((call) => call.url.endsWith("/api/v1/infra/operations/op-sync/complete"));
    assert.ok(completeCall);
    assert.equal(completeCall.body.status, "completed");
    assert.equal(completeCall.body.metadata.control_plane_backend_url, "https://fallback.example");
    assert.equal(completeCall.headers.get("authorization"), "Bearer test-admin-token");

    opState = await doRequest(env, "/_do/op/get?id=op-sync");
    assert.equal(opState.data.operation.synced_event_count, 101);
    assert.equal(opState.data.operation.completion_synced, true);
    assert.equal(opState.data.operation.synced_to_backend, true);
    assert.equal(opState.data.operation.pending_batches, 0);
  } finally {
    mock.restore();
  }
});

test("syncPendingOperations resumes unsynced operations after a Worker restart", async () => {
  const env = makeEnv();
  await seedReadyRunner(env);
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "op-restart", runner_id: "runner-fallback" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "op-restart",
      event: {
        event_id: "restart-e1",
        event_type: "operation.failed",
        stage: "setup",
        status: "failed",
        message: "setup failed",
        exit_code: 1,
      },
    },
  });

  await env.FLEET_DO.restart();
  const mock = mockFetch(async (call) => {
    if (call.url.endsWith("/api/v1/infra/operations") || call.url.endsWith("/api/v1/infra/events")) {
      return jsonResponse({ ok: true });
    }
    if (call.url.endsWith("/api/v1/infra/operations/op-restart/complete")) {
      return jsonResponse({ ok: true });
    }
    return jsonResponse({}, 404);
  });
  try {
    const result = await syncPendingOperations(env);
    assert.equal(result.checked, 1);
    assert.equal(result.synced, 1);
    const completeCall = mock.calls.find((call) => call.url.endsWith("/complete"));
    assert.ok(completeCall);
    assert.equal(completeCall.body.status, "failed");
    assert.equal(completeCall.body.error_stage, "setup");
    assert.equal(completeCall.body.exit_code, 1);
    const state = await doRequest(env, "/_do/op/get?id=op-restart");
    assert.equal(state.data.operation.completion_synced, true);
    assert.equal(state.data.operation.synced_to_backend, true);
  } finally {
    mock.restore();
  }
});

test("syncOperation reports missing backend/admin configuration and preserves failed register errors", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "op-nobackend", runner_id: "runner-none" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "op-nobackend",
      event: { event_id: "e1", event_type: "operation.running", status: "running", message: "running" },
    },
  });
  const noBackend = await syncOperation(env, "op-nobackend");
  assert.equal(noBackend.synced, false);
  assert.equal(noBackend.reason, "no_backend_available");

  const noAdminEnv = makeEnv({ ADMIN_TOKEN: "" });
  // Seed state into the no-admin env so operation + runner exist there.
  await seedReadyRunner(noAdminEnv, { id: "runner-b", backendUrl: "https://backend-b.example" });
  await doRequest(noAdminEnv, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "op-noadmin", runner_id: "runner-b" },
  });
  await doRequest(noAdminEnv, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "op-noadmin",
      event: { event_id: "e1", event_type: "operation.running", status: "running", message: "running" },
    },
  });
  const noAdmin = await syncOperation(noAdminEnv, "op-noadmin");
  assert.equal(noAdmin.synced, false);
  assert.equal(noAdmin.reason, "control_auth_unavailable");

  const mock = mockFetch(async () => jsonResponse({ detail: "database down" }, 503));
  try {
    const failed = await syncOperation(env, "op-nobackend", "https://backend-b.example");
    assert.equal(failed.synced, false);
    assert.match(failed.error, /register failed 503: .*database down/);
  } finally {
    mock.restore();
  }
});

test("issueTokenForRunner retries activation, revokes prior sessions and stores only token hashes", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope: "user:token",
      candidate_runner_id: "runner-token",
      assigned_user_id: "user-token",
      workspace_id: "ws-token",
      operation_id: "op-token",
    },
  });
  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: { id: "runner-token", patch: { backend_url: "https://token-backend.example" } },
  });
  const runner = (await doRequest(env, "/_do/runner/get?id=runner-token")).data.runner;
  await doRequest(env, "/_do/token/store", {
    method: "POST",
    body: {
      token_hash: "old-token-hash",
      runner_id: "runner-token",
      expires_at: new Date(Date.now() + 60_000).toISOString(),
    },
  });

  let attempts = 0;
  const attemptErrors = [];
  const mock = mockFetch(async (call) => {
    assert.equal(call.url, "https://token-backend.example/api/v1/infra/token/activate");
    assert.equal(call.method, "POST");
    assert.equal(call.headers.get("authorization"), "Bearer test-admin-token");
    attempts += 1;
    if (attempts < 3) return jsonResponse({ detail: "startup not finished" }, 503);
    assert.equal(call.body.ttl_seconds, 120);
    assert.ok(call.body.token.length >= 32);
    return jsonResponse({
      ok: true,
      token_expires_at: new Date(Date.now() + 120_000).toISOString(),
    });
  });
  try {
    const result = await issueTokenForRunner(env, runner, {
      ttlSeconds: 120,
      userId: "user-token",
      workspaceId: "ws-token",
      retries: 3,
      retryDelayMs: 100,
      onAttemptFailure(attempt, message) {
        attemptErrors.push({ attempt, message });
      },
    });
    assert.equal(attempts, 3);
    assert.equal(attemptErrors.length, 2);
    assert.deepEqual(attemptErrors.map((item) => item.attempt), [1, 2]);
    assert.match(attemptErrors[0].message, /HTTP 503/);
    assert.ok(result.token);
    assert.equal(result.ttlSeconds, 120);
    const expectedHash = createHash("sha256").update(result.token).digest("hex");
    assert.equal(result.tokenHash, expectedHash);

    const oldSession = await doRequest(env, "/_do/token/get", {
      method: "POST",
      body: { token_hash: "old-token-hash" },
    });
    assert.equal(oldSession.data.active, false);
    const newSession = await doRequest(env, "/_do/token/get", {
      method: "POST",
      body: { token_hash: expectedHash },
    });
    assert.equal(newSession.data.active, true);
    assert.equal(newSession.data.session.runner_id, "runner-token");
    assert.equal(newSession.data.session.user_id, "user-token");

    const updatedRunner = (await doRequest(env, "/_do/runner/get?id=runner-token")).data.runner;
    assert.equal(updatedRunner.token_hash, expectedHash);
    const storedTokens = await env.FLEET_DO.storage.get("tokens");
    assert.ok(storedTokens[expectedHash]);
    assert.ok(!JSON.stringify(storedTokens).includes(result.token));
  } finally {
    mock.restore();
  }
});

test("issueTokenForRunner reports failed activation after retries with redacted details and no stored session", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: { scope: "user:fail", candidate_runner_id: "runner-fail", operation_id: "op-fail" },
  });
  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: { id: "runner-fail", patch: { backend_url: "https://fail-backend.example" } },
  });
  const runner = (await doRequest(env, "/_do/runner/get?id=runner-fail")).data.runner;
  let attempts = 0;
  const callbackMessages = [];
  const mock = mockFetch(async () => {
    attempts += 1;
    return jsonResponse(
      { detail: "rejected v365_abcdefghijklmnopqrstuvwx ADMIN_TOKEN=supersecretvalue" },
      503,
    );
  });
  try {
    await assert.rejects(
      issueTokenForRunner(env, runner, {
        retries: 2,
        retryDelayMs: 100,
        onAttemptFailure(_attempt, message) {
          callbackMessages.push(message);
        },
      }),
      (error) => {
        assert.match(error.message, /Backend token activation failed/);
        assert.ok(!error.message.includes("v365_abcdefghijklmnopqrstuvwx"));
        assert.ok(!error.message.includes("supersecretvalue"));
        assert.ok(error.message.includes("[REDACTED]"));
        return true;
      },
    );
    assert.equal(attempts, 2);
    assert.equal(callbackMessages.length, 2);
    for (const message of callbackMessages) {
      assert.ok(!message.includes("v365_abcdefghijklmnopqrstuvwx"));
      assert.ok(!message.includes("supersecretvalue"));
    }
    const storedTokens = await env.FLEET_DO.storage.get("tokens");
    assert.equal(storedTokens, undefined);
    const storedRunner = (await doRequest(env, "/_do/runner/get?id=runner-fail")).data.runner;
    assert.equal(storedRunner.token_hash, null);
  } finally {
    mock.restore();
  }
});

test("token TTL resolution enforces safe bounds", () => {
  const env = makeEnv();
  assert.equal(defaultTokenTtlSeconds(env), 3600);
  assert.equal(defaultTokenTtlSeconds(makeEnv({ BACKEND_AUTH_TOKEN_TTL_SECONDS: "10" })), 3600);
  assert.equal(resolveTtlSeconds(env, {}), 3600);
  assert.equal(resolveTtlSeconds(env, { ttl_seconds: 30 }), 60);
  assert.equal(resolveTtlSeconds(env, { ttl_seconds: 900 }), 900);
  assert.equal(resolveTtlSeconds(env, { ttl_hours: 8 }), 8 * 3600);
  assert.equal(resolveTtlSeconds(env, { ttl_hours: 200 }), 7 * 24 * 3600);
  assert.equal(resolveTtlSeconds(env, { ttl_seconds: "bogus" }), 3600);
  assert.equal(resolveTtlSeconds(env, { ttlHours: 2 }), 7200);
  assert.equal(resolveTtlSeconds(makeEnv({ BACKEND_AUTH_TOKEN_TTL_SECONDS: "7200" }), null), 7200);
});
