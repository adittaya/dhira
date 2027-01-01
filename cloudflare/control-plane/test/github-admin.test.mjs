import assert from "node:assert/strict";
import { test } from "node:test";

import worker from "../src/index.ts";
import {
  decryptGitHubToken,
  ensureDeployRepositoryAccess,
  normalizeGitHubRepositoryInput,
  resolveAdminGitHubContext,
} from "../src/github_admin.ts";
import { runRunnerOperation } from "../src/lifecycle.ts";
import { initiateShutdown } from "../src/shutdown.ts";
import {
  doRequest,
  jsonRequest,
  jsonResponse,
  makeEnv,
  makeExecutionContext,
  mockFetch,
} from "./helpers.mjs";

const ADMIN_HEADERS = { authorization: "Bearer test-admin-token" };
const ADMIN_LOGIN = "repo-admin";
const ADMIN_TOKEN_VALUE = "ghp_fakeAdminRepositoryToken1234567890";
const DEPLOY_LOGIN = "deploy-user";
const DEPLOY_TOKEN_VALUE = "ghp_fakeDeployAccountToken1234567890";
const REPOSITORY = "acme/private-repo";

function repoPayload(overrides = {}) {
  return {
    id: 4242,
    full_name: REPOSITORY,
    private: true,
    default_branch: "main",
    html_url: `https://github.com/${REPOSITORY}`,
    permissions: { admin: true, maintain: true, push: true, triage: true, pull: true },
    ...overrides,
  };
}

async function seedAdminConfig(env, { token = ADMIN_TOKEN_VALUE, login = ADMIN_LOGIN } = {}) {
  const mock = mockFetch(async (call) => {
    if (call.url === "https://api.github.com/user" && call.method === "GET") {
      return jsonResponse({ login, email: "admin@example.com" });
    }
    if (call.url === `https://api.github.com/repos/${REPOSITORY}` && call.method === "GET") {
      return jsonResponse(repoPayload());
    }
    return jsonResponse({ message: "unexpected call" }, 500);
  });
  try {
    const response = await worker.fetch(
      jsonRequest("/api/v1/infra/github/config", {
        method: "PUT",
        headers: ADMIN_HEADERS,
        body: {
          admin_login: login,
          repository: `https://github.com/${REPOSITORY}.git`,
          email: "admin@example.com",
          token,
        },
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(response.status, 200);
    return await response.json();
  } finally {
    mock.restore();
  }
}

async function seedRunner(env, {
  id = "runner-admin-test",
  scope = "user:admin-test",
  user = "user-admin-test",
  workspace = "ws-admin-test",
  operationId = "op-admin-test",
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

test("Admin GitHub config validates the repo, encrypts the write-only token and blocks the admin account from deploying", async () => {
  const env = makeEnv({
    GITHUB_REPOSITORY: "env/fallback-repo",
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
  });
  // Pre-seed the same account as a normally authorized deploy account; saving
  // the admin config must downgrade it and block deployment.
  await doRequest(env, "/_do/account/upsert", {
    method: "POST",
    body: {
      login: ADMIN_LOGIN,
      pat_index: 1,
      authorization_status: "authorized",
      eligibility: "eligible",
      available_codespaces: 2,
      max_runners: 2,
    },
  });

  const body = await seedAdminConfig(env);
  assert.equal(body.ok, true);
  assert.equal(body.token_write_only, true);
  assert.equal(body.repository_access_verified, true);
  assert.equal(body.config.configured, true);
  assert.equal(body.config.source, "admin");
  assert.equal(body.config.admin_login, ADMIN_LOGIN);
  assert.equal(body.config.email, "admin@example.com");
  assert.equal(body.config.repository, REPOSITORY);
  assert.equal(body.config.repository_private, true);
  assert.equal(body.config.repository_default_branch, "main");
  assert.equal(body.config.repository_permissions.admin, true);
  assert.equal(body.config.token_configured, true);
  assert.equal(body.config.admin_account_cannot_deploy, true);
  const serialized = JSON.stringify(body);
  assert.ok(!serialized.includes(ADMIN_TOKEN_VALUE));
  assert.ok(!serialized.includes("ciphertext"));
  assert.ok(!serialized.includes("token_encrypted"));

  // Persisted record contains only ciphertext that decrypts with the Worker key.
  const stored = await env.FLEET_DO.storage.get("github_admin_config");
  assert.ok(stored);
  assert.equal(stored.login, ADMIN_LOGIN);
  assert.equal(stored.repository, REPOSITORY);
  assert.ok(!JSON.stringify(stored).includes(ADMIN_TOKEN_VALUE));
  assert.equal(stored.token_encrypted.algorithm, "AES-256-GCM");
  assert.ok(stored.token_encrypted.ciphertext.length > 0);
  assert.equal(await decryptGitHubToken(env, stored.token_encrypted), ADMIN_TOKEN_VALUE);

  // The admin account is excluded from deployment and provisioning accounting.
  const account = await doRequest(env, `/_do/account/get?login=${ADMIN_LOGIN}`);
  assert.equal(account.data.account.role, "repository_admin");
  assert.equal(account.data.account.authorization_status, "ineligible");
  assert.equal(account.data.account.eligibility, "ineligible");
  assert.equal(account.data.account.available_codespaces, 0);
  assert.equal(account.data.account.runner_allocation, 0);
  assert.equal(account.data.account.usage_info.repository_admin, true);
  assert.equal(account.data.account.usage_info.deployment_blocked, true);
  const selected = await doRequest(env, "/_do/account/select", {
    method: "POST",
    body: { reserve: true },
  });
  assert.equal(selected.status, 409);
  assert.equal(selected.data.error.code, "no_eligible_account");
  const provisioning = await doRequest(env, "/_do/account/record-provisioning", {
    method: "POST",
    body: { login: ADMIN_LOGIN, success: true, created: true },
  });
  assert.equal(provisioning.status, 409);
  assert.equal(provisioning.data.error.code, "admin_account_not_deployable");

  // GET returns the same sanitized status; DELETE clears the stored config.
  const getResponse = await worker.fetch(
    jsonRequest("/api/v1/infra/github/config", { headers: ADMIN_HEADERS }),
    env,
    makeExecutionContext(),
  );
  assert.equal(getResponse.status, 200);
  const getText = await getResponse.text();
  assert.ok(!getText.includes(ADMIN_TOKEN_VALUE));
  assert.ok(!getText.includes("ciphertext"));
  const getBody = JSON.parse(getText);
  assert.equal(getBody.config.repository, REPOSITORY);
  assert.equal(getBody.config.token_write_only, true);

  const deleteResponse = await worker.fetch(
    jsonRequest("/api/v1/infra/github/config", { method: "DELETE", headers: ADMIN_HEADERS }),
    env,
    makeExecutionContext(),
  );
  assert.equal(deleteResponse.status, 200);
  const deleteBody = await deleteResponse.json();
  assert.equal(deleteBody.deleted, true);
  assert.equal(deleteBody.config.configured, false);
  assert.equal(deleteBody.config.repository, "env/fallback-repo");
  assert.equal(await env.FLEET_DO.storage.get("github_admin_config"), undefined);
});

test("Admin GitHub config rejects invalid links, non-private repos, missing admin permission and account mismatches", async () => {
  const env = makeEnv({
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
  });
  let mode = "public";
  const mock = mockFetch(async (call) => {
    if (call.url === "https://api.github.com/user") {
      if (mode === "mismatch") return jsonResponse({ login: "different-account" });
      return jsonResponse({ login: ADMIN_LOGIN });
    }
    if (call.url === `https://api.github.com/repos/${REPOSITORY}`) {
      if (mode === "public") return jsonResponse(repoPayload({ private: false }));
      if (mode === "no-admin") {
        return jsonResponse(repoPayload({ permissions: { push: true, pull: true, admin: false } }));
      }
      return jsonResponse(repoPayload());
    }
    return jsonResponse({ message: "unexpected call" }, 500);
  });
  const put = async (body) => {
    const response = await worker.fetch(
      jsonRequest("/api/v1/infra/github/config", {
        method: "PUT",
        headers: ADMIN_HEADERS,
        body,
      }),
      env,
      makeExecutionContext(),
    );
    return { status: response.status, text: await response.text() };
  };
  try {
    const validBase = {
      admin_login: ADMIN_LOGIN,
      repository: REPOSITORY,
      email: "admin@example.com",
      token: ADMIN_TOKEN_VALUE,
    };
    const invalidLink = await put({ ...validBase, repository: "https://github.com/only-owner" });
    assert.equal(invalidLink.status, 400);
    assert.equal(JSON.parse(invalidLink.text).error.code, "repository_invalid");

    mode = "public";
    const publicRepo = await put({ ...validBase, repository: `https://github.com/${REPOSITORY}` });
    assert.equal(publicRepo.status, 422);
    assert.equal(JSON.parse(publicRepo.text).error.code, "repository_not_private");

    mode = "no-admin";
    const noAdmin = await put({ ...validBase, repository: `https://github.com/${REPOSITORY}` });
    assert.equal(noAdmin.status, 422);
    assert.equal(JSON.parse(noAdmin.text).error.code, "repository_admin_required");

    mode = "mismatch";
    const mismatch = await put({ ...validBase, repository: `https://github.com/${REPOSITORY}` });
    assert.equal(mismatch.status, 422);
    assert.equal(JSON.parse(mismatch.text).error.code, "github_account_mismatch");

    for (const outcome of [invalidLink, publicRepo, noAdmin, mismatch]) {
      assert.ok(!outcome.text.includes(ADMIN_TOKEN_VALUE));
    }
    assert.equal(await env.FLEET_DO.storage.get("github_admin_config"), undefined);
  } finally {
    mock.restore();
  }
  assert.equal(normalizeGitHubRepositoryInput("https://github.com/acme/private-repo/tree/main"), REPOSITORY);
  assert.equal(normalizeGitHubRepositoryInput("git@github.com:acme/private-repo.git"), REPOSITORY);
  assert.equal(normalizeGitHubRepositoryInput("acme/private-repo"), REPOSITORY);
  assert.equal(normalizeGitHubRepositoryInput("not a repo"), null);
});

test("Deploy account repository access is repaired with an admin invite without using admin credentials for Codespaces", async () => {
  const env = makeEnv({
    GITHUB_REPOSITORY: "env/other-repo",
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
    GITHUB_TOKEN_1: DEPLOY_TOKEN_VALUE,
  });
  await seedAdminConfig(env);

  let deployRepoChecks = 0;
  let collaboratorInviteBody = null;
  const codespaceCalls = [];
  const mock = mockFetch(async (call) => {
    const auth = call.headers.get("authorization");
    if (auth === `Bearer ${ADMIN_TOKEN_VALUE}`) {
      if (call.url === `https://api.github.com/repos/${REPOSITORY}`) {
        return jsonResponse(repoPayload());
      }
      if (
        call.url === `https://api.github.com/repos/${REPOSITORY}/collaborators/${DEPLOY_LOGIN}`
        && call.method === "PUT"
      ) {
        collaboratorInviteBody = call.body;
        return jsonResponse({ invited: true }, 201);
      }
      if (call.url.includes("/user/codespaces")) {
        codespaceCalls.push({ token: "admin", ...call });
        return jsonResponse({ message: "admin token must not touch Codespaces" }, 500);
      }
      return jsonResponse({ message: "unexpected admin call" }, 500);
    }
    if (auth === `Bearer ${DEPLOY_TOKEN_VALUE}`) {
      if (call.url === "https://api.github.com/user") {
        return jsonResponse({ login: DEPLOY_LOGIN, email: "deploy@example.com" });
      }
      if (call.url === `https://api.github.com/repos/${REPOSITORY}`) {
        deployRepoChecks += 1;
        if (deployRepoChecks === 1) {
          return jsonResponse({ message: "Resource not accessible by personal access token" }, 403);
        }
        return jsonResponse(repoPayload({ permissions: { admin: false, push: true, pull: true } }));
      }
      if (call.url.startsWith("https://api.github.com/user/repository_invitations") && call.method === "GET") {
        return jsonResponse([
          { id: 77, repository: { full_name: REPOSITORY }, permissions: "write" },
        ]);
      }
      if (call.url === "https://api.github.com/user/repository_invitations/77" && call.method === "PATCH") {
        return new Response(null, { status: 204 });
      }
      if (call.url.startsWith("https://api.github.com/user/codespaces") && call.method === "GET") {
        codespaceCalls.push({ token: "deploy", ...call });
        return jsonResponse({ codespaces: [] });
      }
      return jsonResponse({ message: "unexpected deploy call" }, 500);
    }
    return jsonResponse({ message: "unexpected token" }, 401);
  });

  try {
    const response = await worker.fetch(
      jsonRequest("/api/v1/infra/accounts/refresh", {
        method: "POST",
        headers: ADMIN_HEADERS,
      }),
      env,
      makeExecutionContext(),
    );
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.repository, REPOSITORY);
    assert.equal(body.authorized, 1);
    assert.equal(body.accounts.length, 1);
    const account = body.accounts[0];
    assert.equal(account.login, DEPLOY_LOGIN);
    assert.equal(account.authorization_status, "authorized");
    assert.equal(account.eligibility, "eligible");
    assert.equal(account.usage_info.repository, REPOSITORY);
    assert.equal(account.usage_info.repository_access, true);
    assert.equal(account.usage_info.repository_access_repaired, true);
    assert.equal(account.usage_info.admin_invite_attempted, true);

    assert.deepEqual(collaboratorInviteBody, { permission: "push" });
    assert.equal(deployRepoChecks, 2);
    assert.equal(codespaceCalls.length, 1);
    assert.equal(codespaceCalls[0].token, "deploy");
    assert.ok(codespaceCalls.every((call) => call.token !== "admin"));
  } finally {
    mock.restore();
  }
});

test("ensureDeployRepositoryAccess rejects the admin identity and token before any deploy repository lookup", async () => {
  const env = makeEnv({
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
  });
  await seedAdminConfig(env);
  const adminContext = await resolveAdminGitHubContext(env);
  assert.ok(adminContext.record);
  assert.equal(adminContext.token, ADMIN_TOKEN_VALUE);

  let fetchCalls = 0;
  const mock = mockFetch(async () => {
    fetchCalls += 1;
    return jsonResponse(repoPayload());
  });
  try {
    const byLogin = await ensureDeployRepositoryAccess(
      env,
      "ghp_someOtherToken1234567890",
      ADMIN_LOGIN,
      REPOSITORY,
      adminContext,
    );
    assert.equal(byLogin.result.ok, false);
    assert.equal(byLogin.result.status, 403);
    assert.equal(byLogin.admin_invite_attempted, false);
    assert.match(byLogin.result.error ?? "", /repository-admin/i);

    const byToken = await ensureDeployRepositoryAccess(
      env,
      ADMIN_TOKEN_VALUE,
      DEPLOY_LOGIN,
      REPOSITORY,
      adminContext,
    );
    assert.equal(byToken.result.ok, false);
    assert.equal(byToken.result.status, 403);
    assert.equal(byToken.admin_invite_attempted, false);
    assert.equal(fetchCalls, 0);
  } finally {
    mock.restore();
  }
});

test("Admin credentials are never used to create or inspect Codespaces during lifecycle operations", async () => {
  const env = makeEnv({
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
    GITHUB_TOKEN_1: ADMIN_TOKEN_VALUE,
    GITHUB_REPOSITORY: REPOSITORY,
    TOKEN_ACTIVATE_RETRIES: "1",
  });
  await seedAdminConfig(env);
  await seedRunner(env, {
    id: "runner-life-admin",
    scope: "user:life-admin",
    user: "life-admin",
    workspace: "ws-life-admin",
    operationId: "op-life-admin",
  });
  await doRequest(env, "/_do/op/create", {
    method: "POST",
    body: {
      operation_id: "op-life-admin",
      runner_id: "runner-life-admin",
      workspace_id: "ws-life-admin",
      actor_id: "life-admin",
      operation_type: "provision",
      trigger: "bootstrap",
      status: "requested",
    },
  });

  const calls = [];
  const mock = mockFetch(async (call) => {
    calls.push({
      url: call.url,
      method: call.method,
      token: call.headers.get("authorization"),
    });
    if (call.url === "https://api.github.com/user" && call.method === "GET") {
      return jsonResponse({ login: ADMIN_LOGIN });
    }
    if (call.url.includes("/user/codespaces")) {
      return jsonResponse({ message: "admin credential must not perform Codespace operations" }, 500);
    }
    return jsonResponse({ message: "unexpected call" }, 500);
  });
  try {
    await runRunnerOperation(env, {
      runner_id: "runner-life-admin",
      operation_id: "op-life-admin",
      action: "provision",
      workspace_id: "ws-life-admin",
      user_id: "life-admin",
      trigger: "bootstrap",
    });
  } finally {
    mock.restore();
  }

  assert.ok(calls.some((call) => call.url === "https://api.github.com/user" && call.token === `Bearer ${ADMIN_TOKEN_VALUE}`));
  assert.ok(calls.every((call) => !call.url.includes("/user/codespaces")));
  // The admin token must not even be sent to repository endpoints here: the
  // account was rejected before repository verification/provisioning.
  assert.ok(calls.every((call) => !call.url.includes("/repos/")));

  const operation = await doRequest(env, "/_do/op/get?id=op-life-admin&include_events=1");
  assert.equal(operation.status, 200);
  assert.equal(operation.data.operation.status, "failed");
  assert.equal(operation.data.operation.error_stage, "account.validation");
  const runner = await doRequest(env, "/_do/runner/get?id=runner-life-admin");
  assert.equal(runner.data.runner.status, "FAILED");
});

test("Shutdown skips the GitHub stop call when the runner token belongs to the repository-admin account", async () => {
  const env = makeEnv({
    GITHUB_CONFIG_ENCRYPTION_KEY: "test-encryption-key-material",
    GITHUB_TOKEN_1: ADMIN_TOKEN_VALUE,
    GITHUB_REPOSITORY: REPOSITORY,
  });
  await seedAdminConfig(env);
  await seedRunner(env, {
    id: "runner-stop-admin",
    scope: "user:stop-admin",
    user: "stop-admin",
    workspace: "ws-stop-admin",
    operationId: "op-seed-stop",
  });
  for (const status of ["STARTING", "DEPLOYING", "VERIFYING", "READY"]) {
    const transition = await doRequest(env, "/_do/runner/transition", {
      method: "POST",
      body: {
        id: "runner-stop-admin",
        newStatus: status,
        ...(status === "READY" ? { update: { codespace_name: "admin-cs" } } : {}),
      },
    });
    assert.equal(transition.status, 200);
  }
  await doRequest(env, "/_do/runner/update", {
    method: "POST",
    body: {
      id: "runner-stop-admin",
      patch: {
        codespace_id: "cs-admin-1",
        codespace_name: "admin-cs",
        github_account_login: ADMIN_LOGIN,
        github_pat_index: 1,
      },
    },
  });

  const released = await doRequest(env, "/_do/lease/release", {
    method: "POST",
    body: { key: "runner:runner-stop-admin", holder: "op-seed-stop" },
  });
  assert.equal(released.status, 200);

  const calls = [];
  const mock = mockFetch(async (call) => {
    calls.push({ url: call.url, method: call.method, token: call.headers.get("authorization") });
    return jsonResponse({ message: `unexpected call to ${call.url}` }, 500);
  });
  try {
    const runner = (await doRequest(env, "/_do/runner/get?id=runner-stop-admin")).data.runner;
    const ctx = makeExecutionContext();
    const result = await initiateShutdown(env, ctx, runner, {
      operation_id: "op-stop-admin",
      trigger: "test",
    });
    assert.equal(result.ok, true);
    assert.equal(result.status, 202);
    await ctx.drain();
  } finally {
    mock.restore();
  }

  assert.ok(calls.every((call) => !call.url.includes("/user/codespaces")), "admin token must not stop Codespaces");
  assert.ok(calls.every((call) => call.token !== `Bearer ${ADMIN_TOKEN_VALUE}`));
  const op = await doRequest(env, "/_do/op/get?id=op-stop-admin&include_events=1");
  assert.equal(op.status, 200);
  assert.equal(op.data.operation.status, "completed");
  const skipEvent = op.data.events.find(
    (event) => event.event_type === "shutdown.codespace" && event.status === "warn",
  );
  assert.ok(skipEvent);
  assert.equal(skipEvent.details.repository_admin_excluded, true);
  const runnerAfter = await doRequest(env, "/_do/runner/get?id=runner-stop-admin");
  assert.equal(runnerAfter.data.runner.status, "STOPPED");
});
