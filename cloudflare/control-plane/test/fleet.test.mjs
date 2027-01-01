import assert from "node:assert/strict";
import { test } from "node:test";

import { doRequest, makeEnv, schedulerRequest } from "./helpers.mjs";

test("Fleet DO accounts support upsert, reservation, quota, release and provisioning accounting", async () => {
  const env = makeEnv();
  const upsert = await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: {
      login: "octo-a",
      pat_index: 1,
      authorization_status: "authorized",
      eligibility: "eligible",
      max_runners: 1,
    },
  });
  assert.equal(upsert.status, 200);
  assert.equal(upsert.data.account.login, "octo-a");
  assert.equal(upsert.data.account.runner_allocation, 0);

  await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: {
      login: "octo-ineligible",
      pat_index: 2,
      authorization_status: "revoked",
      eligibility: "ineligible",
      max_runners: 5,
    },
  });

  const first = await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { reserve: true, exclude_logins: ["octo-ineligible"] },
  });
  assert.equal(first.status, 200);
  assert.equal(first.data.account.login, "octo-a");
  assert.equal(first.data.account.runner_allocation, 1);

  const exhausted = await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { reserve: true },
  });
  assert.equal(exhausted.status, 409);
  assert.equal(exhausted.data.error.code, "no_eligible_account");

  const excluded = await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { exclude_logins: ["octo-a"] },
  });
  assert.equal(excluded.status, 409);

  await doRequest(env, "/_do/account/release", {
    method: "POST",
    body: { login: "octo-a" },
  });
  const reselect = await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { reserve: true },
  });
  assert.equal(reselect.status, 200);
  assert.equal(reselect.data.account.runner_allocation, 1);

  // Reusing an existing Codespace (created=false) does not increment allocation.
  const reused = await doRequest(env, "/_do/account/record-provisioning", {
    method: "POST",
    body: { login: "octo-a", success: true, created: false },
  });
  assert.equal(reused.data.account.runner_allocation, 1);

  const created = await doRequest(env, "/_do/account/record-provisioning", {
    method: "POST",
    body: { login: "octo-a", success: true, created: true },
  });
  assert.equal(created.data.account.runner_allocation, 2);

  const failed = await doRequest(env, "/_do/account/record-provisioning", {
    method: "POST",
    body: { login: "octo-a", success: false, created: false },
  });
  assert.equal(failed.data.account.provisioning_failures, 1);
  assert.equal(failed.data.account.runner_allocation, 2);

  const missing = await doRequest(env, "/_do/account/record-provisioning", {
    method: "POST",
    body: { login: "unknown", success: true },
  });
  assert.equal(missing.status, 404);
});

test("Fleet DO runner claim, idempotency, transitions, heartbeat counters and idle grace", async () => {
  const env = makeEnv();
  const claim = await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope: "user:a",
      candidate_runner_id: "runner-a",
      workspace_id: "ws-a",
      assigned_user_id: "user-a",
      operation_id: "op-1",
      lease_ttl_seconds: 300,
    },
  });
  assert.equal(claim.status, 200);
  assert.equal(claim.data.created, true);
  assert.equal(claim.data.action, "provision");
  assert.equal(claim.data.runner.status, "PROVISIONING");
  assert.equal(claim.data.runner.current_operation_id, "op-1");

  const duplicate = await doRequest(env, "/_do/runner/claim", {
    method: "POST",
    body: { runner_id: "runner-a", operation_id: "op-2", lease_ttl_seconds: 300 },
  });
  assert.equal(duplicate.status, 200);
  assert.equal(duplicate.data.action, "in_progress");
  assert.equal(duplicate.data.runner.status, "PROVISIONING");

  const invalid = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-a", newStatus: "READY" },
  });
  assert.equal(invalid.status, 409);
  assert.equal(invalid.data.error.code, "invalid_transition");

  for (const status of ["STARTING", "DEPLOYING", "VERIFYING", "READY"]) {
    const transition = await doRequest(env, "/_do/runner/transition", {
      method: "POST",
      body: { id: "runner-a", newStatus: status },
    });
    assert.equal(transition.status, 200, `transition to ${status}`);
    assert.equal(transition.data.runner.status, status);
  }

  const sameState = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-a", newStatus: "READY", update: { last_error: "patched" } },
  });
  assert.equal(sameState.status, 200);
  assert.equal(sameState.data.runner.status, "READY");
  assert.equal(sameState.data.runner.last_error, "patched");

  const stopping = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-a", newStatus: "STOPPING" },
  });
  assert.equal(stopping.status, 200);
  const validate = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-a", newStatus: "STOPPED" },
  });
  assert.equal(validate.status, 200);
  assert.equal(validate.data.runner.idle_since, null);
  assert.equal(validate.data.runner.scope, "user:a");
  assert.equal(validate.data.runner.codespace_id, null);

  const invalidRestart = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-a", newStatus: "READY" },
  });
  assert.equal(invalidRestart.status, 409); // STOPPED -> READY is not a direct transition

  const stopped = await doRequest(env, "/_do/runner/get?id=runner-a");
  assert.equal(stopped.data.runner.status, "STOPPED");
});

test("Fleet DO heartbeat updates busy/idle counters and idle grace is enforced", async () => {
  const env = makeEnv({ IDLE_GRACE_MINUTES: "15" });
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope: "user:b",
      candidate_runner_id: "runner-b",
      operation_id: "op-b",
    },
  });
  for (const status of ["STARTING", "DEPLOYING", "VERIFYING", "READY"]) {
    await doRequest(env, "/_do/runner/transition", {
      method: "POST",
      body: { id: "runner-b", newStatus: status },
    });
  }

  const idleHeartbeat = await doRequest(env, "/_do/heartbeat", {
    method: "POST",
    body: { runner_id: "runner-b", active_task_count: 0 },
  });
  assert.equal(idleHeartbeat.status, 200);
  assert.equal(idleHeartbeat.data.runner.status, "READY");
  assert.ok(idleHeartbeat.data.runner.idle_since);

  const busyHeartbeat = await doRequest(env, "/_do/heartbeat", {
    method: "POST",
    body: {
      runner_id: "runner-b",
      active_task_count: 1,
      active_stream_count: 1,
      active_lease_count: 1,
      background_operation_count: 0,
      pending_operation_count: 0,
      running_execution_count: 0,
      active_http_request_count: 2,
    },
  });
  assert.equal(busyHeartbeat.status, 200);
  assert.equal(busyHeartbeat.data.runner.status, "BUSY");
  assert.equal(busyHeartbeat.data.runner.idle_since, null);
  assert.equal(busyHeartbeat.data.runner.active_http_request_count, 2);

  const clearHeartbeat = await doRequest(env, "/_do/heartbeat", {
    method: "POST",
    body: {
      runner_id: "runner-b",
      active_task_count: 0,
      active_stream_count: 0,
      active_lease_count: 0,
      active_http_request_count: 0,
    },
  });
  assert.equal(clearHeartbeat.data.runner.status, "IDLE");
  assert.ok(clearHeartbeat.data.runner.idle_since);

  const notIdleYet = await doRequest(env, "/_do/runner/is-idle?id=runner-b");
  assert.equal(notIdleYet.data.idle, false);

  const oldIdle = new Date(Date.now() - 16 * 60 * 1000).toISOString();
  await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-b", newStatus: "IDLE", update: { idle_since: oldIdle } },
  });
  const genuinelyIdle = await doRequest(env, "/_do/runner/is-idle?id=runner-b");
  assert.equal(genuinelyIdle.status, 200);
  assert.equal(genuinelyIdle.data.idle, true);

  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: { id: "runner-b", patch: { pending_operation_count: 1 } },
  });
  const activeAgain = await doRequest(env, "/_do/runner/is-idle?id=runner-b");
  assert.equal(activeAgain.data.idle, false);
  assert.equal(activeAgain.data.grace_minutes, 15);

  const badTransition = await doRequest(env, "/_do/runner/transition", {
    method: "POST",
    body: { id: "runner-b", newStatus: "STOPPED", update: { idle_since: null } },
  });
  assert.equal(badTransition.status, 409);
});

test("Fleet DO leases enforce holder ownership and release", async () => {
  const env = makeEnv();
  const acquired = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-a", ttlSeconds: 60, operation_id: "op-a" },
  });
  assert.equal(acquired.status, 200);
  assert.equal(acquired.data.lease.holder, "op-a");

  const conflict = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-b", ttlSeconds: 60 },
  });
  assert.equal(conflict.status, 409);
  assert.equal(conflict.data.error.code, "lease_held");

  const sameHolder = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-a", ttlSeconds: 60 },
  });
  assert.equal(sameHolder.status, 200);

  await doRequest(env, "/_do/lease/release", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-b" },
  });
  const stillHeld = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-b", ttlSeconds: 60 },
  });
  assert.equal(stillHeld.status, 409);

  await doRequest(env, "/_do/lease/release", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-a" },
  });
  const reacquired = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:r1", holder: "op-b", ttlSeconds: 60 },
  });
  assert.equal(reacquired.status, 200);
});

test("Fleet DO operations preserve ordering, dedup, failures and recovery across retries", async () => {
  const env = makeEnv();
  const created = await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: {
      operation_id: "op-1",
      runner_id: "runner-1",
      workspace_id: "ws-1",
      operation_type: "provision",
      trigger: "bootstrap",
      metadata: { api_key: "sk-verysecret123456789" },
    },
  });
  assert.equal(created.status, 200);
  assert.equal(created.data.created, true);
  assert.equal(created.data.operation.metadata.api_key, "[REDACTED]");

  const duplicateCreate = await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "op-1", runner_id: "runner-1" },
  });
  assert.equal(duplicateCreate.data.created, false);
  assert.equal(duplicateCreate.data.operation.operation_id, "op-1");

  const emit = async (id, event) => {
    const response = await doRequest(env, "/_do/op/event", {
      method: "POST",
      body: { operation_id: "op-1", event: { event_id: id, ...event } },
    });
    assert.equal(response.status, 200);
    return response.data;
  };

  await emit("e1", {
    event_type: "operation.requested",
    stage: "request",
    action: "requested",
    status: "info",
    message: "Requested",
  });
  await emit("e2", {
    event_type: "operation.accepted",
    stage: "request",
    action: "accepted",
    status: "info",
    message: "Accepted",
  });
  await emit("e3", {
    event_type: "operation.running",
    stage: "request",
    action: "running",
    status: "running",
    message: "Running",
  });
  const failedEvent = await emit("e4", {
    event_type: "readiness.health",
    stage: "readiness.health",
    action: "GET /health",
    status: "failed",
    message: "HTTP 503 from /health; Authorization: Bearer abcdefghijklmnop",
    exit_code: 1,
    retry_attempt: 1,
    details: { token: "raw-secret", http_status: 503 },
  });
  assert.equal(failedEvent.event.sequence_number, 4);
  assert.equal(failedEvent.event.details.token, "[REDACTED]");
  assert.ok(!failedEvent.event.message.includes("abcdefghijklmnop"));
  assert.ok(failedEvent.event.message.includes("[REDACTED]"));

  const duplicateEvent = await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: { operation_id: "op-1", event: { event_id: "e4", message: "changed" } },
  });
  assert.equal(duplicateEvent.data.duplicate, true);
  assert.equal(duplicateEvent.data.operation.events_count, 4);

  const retry = await emit("e5", {
    event_type: "readiness.health.retry",
    stage: "readiness.health",
    action: "GET /health",
    status: "retrying",
    message: "Retrying health check",
    retry_attempt: 2,
  });
  assert.equal(retry.operation.status, "retrying");
  assert.equal(retry.operation.retry_count, 2);
  assert.match(retry.operation.error, /HTTP 503 from \/health/);
  assert.ok(!retry.operation.error.includes("abcdefghijklmnop"));
  assert.equal(retry.operation.error_stage, "readiness.health");

  const recovered = await emit("e6", {
    event_type: "recovery.completed",
    stage: "recovery",
    action: "restart Codespace",
    status: "success",
    message: "Restarted Codespace",
  });
  assert.equal(recovered.operation.recovery_succeeded, true);
  assert.match(recovered.operation.recovery_action, /Restarted Codespace/);
  assert.equal(recovered.operation.error_stage, "readiness.health");

  const completed = await emit("e7", {
    event_type: "operation.completed",
    stage: "runner.ready",
    action: "infrastructure READY",
    status: "success",
    message: "Ready",
  });
  assert.equal(completed.operation.status, "completed");
  assert.ok(completed.operation.finished_at);
  assert.equal(completed.operation.events_count, 7);
  assert.equal(completed.operation.synced_event_count, 0);
  assert.equal(completed.operation.completion_synced, false);
  assert.equal(completed.operation.pending_batches, 1);

  const ack = await doRequest(env, "/_do/op/sync-ack", {
    method: "POST",
    body: { operation_id: "op-1", synced_event_count: 7, completion_synced: true },
  });
  assert.equal(ack.data.operation.synced_to_backend, true);
  assert.equal(ack.data.operation.pending_batches, 0);

  const fetched = await doRequest(env, "/_do/op/get?id=op-1&include_events=1&after=4");
  assert.equal(fetched.status, 200);
  assert.deepEqual(fetched.data.events.map((event) => event.sequence_number), [5, 6, 7]);

  const state = await doRequest(env, "/_do/state");
  assert.equal(state.data.operations[0].events, undefined);
  assert.equal(state.data.operations[0].error_stage, "readiness.health");
});

test("Fleet DO persists accounts, runners, tokens and operations across Worker restarts", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: { login: "octo", pat_index: 1, max_runners: 2 },
  });
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: {
      scope: "user:persist",
      candidate_runner_id: "runner-persist",
      operation_id: "op-persist",
    },
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "op-persist", runner_id: "runner-persist" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "op-persist",
      event: { event_id: "persist-e1", event_type: "operation.running", status: "running", message: "Still running" },
    },
  });
  await doRequest(env, "/_do/token/store", {
    method: "POST",
    body: {
      token_hash: "hash-123",
      runner_id: "runner-persist",
      expires_at: new Date(Date.now() + 60_000).toISOString(),
    },
  });

  const before = env.FLEET_DO.storage.snapshot();
  assert.ok(before.runners["runner-persist"]);
  assert.ok(before.operations["op-persist"]);

  // Simulate a Worker/DO restart: drop in-memory instances but keep durable storage.
  await env.FLEET_DO.restart();
  const runners = await doRequest(env, "/_do/runners");
  assert.equal(runners.data.runners.length, 1);
  assert.equal(runners.data.runners[0].id, "runner-persist");
  assert.equal(runners.data.runners[0].status, "PROVISIONING");

  const operation = await doRequest(env, "/_do/op/get?id=op-persist&include_events=1");
  assert.equal(operation.data.operation.operation_id, "op-persist");
  assert.equal(operation.data.events.length, 1);
  assert.equal(operation.data.operation.events_count, 1);

  const tokenLookup = await doRequest(env, "/_do/token/get", {
    method: "POST",
    body: { token_hash: "hash-123" },
  });
  assert.equal(tokenLookup.data.active, true);
  assert.equal(tokenLookup.data.session.runner_id, "runner-persist");

  const state = await doRequest(env, "/_do/state");
  assert.equal(state.data.tokens[0].token_hash, "[REDACTED]");
  assert.ok(!JSON.stringify(state.data).includes("hash-123"));
});

test("Fleet DO terminal outbox pruning removes only old synced operations", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "old-done", runner_id: "r1" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "old-done",
      event: { event_id: "old-e1", event_type: "operation.completed", status: "success", message: "done" },
    },
  });
  await doRequest(env, "/_do/op/sync-ack", {
    method: "POST",
    body: { operation_id: "old-done", synced_event_count: 1, completion_synced: true },
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "recent-done", runner_id: "r2" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "recent-done",
      event: { event_id: "recent-e1", event_type: "operation.completed", status: "success", message: "done" },
    },
  });
  await doRequest(env, "/_do/op/sync-ack", {
    method: "POST",
    body: { operation_id: "recent-done", synced_event_count: 1, completion_synced: true },
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: { operation_id: "old-incomplete", runner_id: "r3" },
  });
  await doRequest(env, "/_do/op/event", {
    method: "POST",
    body: {
      operation_id: "old-incomplete",
      event: { event_id: "old-inc-e1", event_type: "operation.running", status: "running", message: "running" },
    },
  });

  // Age the persisted operations directly to simulate retention time passing.
  const stored = await env.FLEET_DO.storage.get("operations");
  const old = new Date(Date.now() - 10 * 24 * 60 * 60 * 1000).toISOString();
  stored["old-done"].updated_at = old;
  stored["old-incomplete"].updated_at = old;
  await env.FLEET_DO.storage.put("operations", stored);
  await env.FLEET_DO.restart();

  const pruned = await doRequest(env, "/_do/op/outbox-prune", {
    method: "POST",
    body: { keep_days: 7 },
  });
  assert.equal(pruned.status, 200);
  assert.equal(pruned.data.pruned, 1);
  const remaining = await doRequest(env, "/_do/ops");
  const ids = remaining.data.operations.map((op) => op.operation_id).sort();
  assert.deepEqual(ids, ["old-incomplete", "recent-done"]);
});

test("Fleet DO runner delete releases account allocation, lease and token sessions", async () => {
  const env = makeEnv();
  await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: { login: "octo", pat_index: 1, max_runners: 2 },
  });
  await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { reserve: true },
  });
  await doRequest(env, "/_do/provision/claim", {
    method: "POST",
    body: { scope: "user:x", candidate_runner_id: "runner-x", operation_id: "op-x" },
  });
  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: { id: "runner-x", patch: { github_account_login: "octo" } },
  });
  await doRequest(env, "/_do/token/store", {
    method: "POST",
    body: {
      token_hash: "hash-x",
      runner_id: "runner-x",
      expires_at: new Date(Date.now() + 60_000).toISOString(),
    },
  });

  const removed = await doRequest(env, "/_do/runner/delete", {
    method: "POST",
    body: { id: "runner-x" },
  });
  assert.equal(removed.status, 200);
  assert.equal(removed.data.deleted, true);

  const account = await doRequest(env, "/_do/account/get?login=octo");
  assert.equal(account.data.account.runner_allocation, 0);
  const runner = await doRequest(env, "/_do/runner/get?id=runner-x");
  assert.equal(runner.status, 404);
  const token = await doRequest(env, "/_do/token/get", {
    method: "POST",
    body: { token_hash: "hash-x" },
  });
  assert.equal(token.data.active, false);
  const lease = await doRequest(env, "/_do/lease/acquire", {
    method: "POST",
    body: { key: "runner:runner-x", holder: "new-op", ttlSeconds: 30 },
  });
  assert.equal(lease.status, 200);
});

test("Fleet DO token sessions reject expired/revoked and never expose hashes", async () => {
  const env = makeEnv();
  const future = new Date(Date.now() + 60_000).toISOString();
  await doRequest(env, "/_do/token/store", {
    method: "POST",
    body: { token_hash: "hash-live", runner_id: "r-live", expires_at: future, user_id: "u1" },
  });
  await doRequest(env, "/_do/token/store", {
    method: "POST",
    body: {
      token_hash: "hash-expired",
      runner_id: "r-expired",
      expires_at: new Date(Date.now() - 1000).toISOString(),
    },
  });
  // Storing a valid token prunes expired sessions.
  const expiredLookup = await doRequest(env, "/_do/token/get", {
    method: "POST",
    body: { token_hash: "hash-expired" },
  });
  assert.equal(expiredLookup.data.active, false);

  const list = await doRequest(env, "/_do/token/list");
  assert.equal(list.data.sessions.length, 1);
  assert.equal(list.data.sessions[0].runner_id, "r-live");
  assert.ok(!JSON.stringify(list.data).includes("hash-live"));

  const revoked = await doRequest(env, "/_do/token/revoke", {
    method: "POST",
    body: { runner_id: "r-live" },
  });
  assert.equal(revoked.data.revoked_count, 1);
  const lookup = await doRequest(env, "/_do/token/get", {
    method: "POST",
    body: { token_hash: "hash-live" },
  });
  assert.equal(lookup.data.active, false);
});

test("Scheduler DO enforces scan leases and idempotent dispatch claims across restarts", async () => {
  const env = makeEnv();
  const lease = await schedulerRequest(env, "/_do/acquire-scan-lease", {
    method: "POST",
    body: { ttlSeconds: 60, holder: "cron-a" },
  });
  assert.equal(lease.status, 200);
  assert.equal(lease.data.ok, true);

  const blocked = await schedulerRequest(env, "/_do/acquire-scan-lease", {
    method: "POST",
    body: { ttlSeconds: 60, holder: "cron-b" },
  });
  assert.equal(blocked.status, 409);

  const claim = await schedulerRequest(env, "/_do/claim-dispatch", {
    method: "POST",
    body: { automationId: "auto-1", scheduledAt: "2026-12-30T10:00:00Z", ttlSeconds: 300 },
  });
  assert.equal(claim.status, 200);
  assert.equal(claim.data.ok, true);

  const duplicate = await schedulerRequest(env, "/_do/claim-dispatch", {
    method: "POST",
    body: { automationId: "auto-1", scheduledAt: "2026-12-30T10:00:00Z", ttlSeconds: 300 },
  });
  assert.equal(duplicate.status, 409);
  assert.equal(duplicate.data.error.code, "already_dispatched");

  const nextInstant = await schedulerRequest(env, "/_do/claim-dispatch", {
    method: "POST",
    body: { automationId: "auto-1", scheduledAt: "2026-12-30T11:00:00Z", ttlSeconds: 300 },
  });
  assert.equal(nextInstant.status, 200);

  const invalid = await schedulerRequest(env, "/_do/claim-dispatch", {
    method: "POST",
    body: { automationId: "auto-1" },
  });
  assert.equal(invalid.status, 400);

  await schedulerRequest(env, "/_do/set-due-count", {
    method: "POST",
    body: { due_count: 2 },
  });
  await schedulerRequest(env, "/_do/record-dispatch-result", {
    method: "POST",
    body: { success: false },
  });

  // Simulate restart; scheduler state and dispatch claims persist.
  await env.SCHEDULER_DO.restart();
  const stats = await schedulerRequest(env, "/_do/stats");
  assert.equal(stats.data.scheduler.due_count, 2);
  assert.equal(stats.data.scheduler.failed_count, 1);
  assert.equal(stats.data.scheduler.dispatched_count, 2);
  assert.equal(stats.data.scheduler.status, "ERROR");

  const stillClaimed = await schedulerRequest(env, "/_do/claim-dispatch", {
    method: "POST",
    body: { automationId: "auto-1", scheduledAt: "2026-12-30T10:00:00Z", ttlSeconds: 300 },
  });
  assert.equal(stillClaimed.status, 409);

  const released = await schedulerRequest(env, "/_do/release-scan-lease", { method: "POST", body: {} });
  assert.equal(released.data.ok, true);
  const reacquired = await schedulerRequest(env, "/_do/acquire-scan-lease", {
    method: "POST",
    body: { ttlSeconds: 60, holder: "cron-b" },
  });
  assert.equal(reacquired.status, 200);

  const okResult = await schedulerRequest(env, "/_do/record-dispatch-result", {
    method: "POST",
    body: { success: true },
  });
  assert.equal(okResult.data.scheduler.status, "IDLE");
});
