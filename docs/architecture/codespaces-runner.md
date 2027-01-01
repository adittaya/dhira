# DHIRA — GitHub Codespaces Runner

**Status:** Finalized
**Role:** Complete Python AI backend execution environment (not database, not control plane)
**Machine:** 2-core (lowest suitable, ~60 free hours/month on GitHub Free)
**Zero-payment:** 120 core-hours/month, 15 GB storage — no credit card required to start

---

## 1. Overview

The Codespaces backend runs the complete DHIRA Python AI stack:

- FastAPI application (`backend/app/main:app`)
- Antigravity SDK agent execution
- Universal MCP Bridge + specialist agents + skills
- REST API (`/api/v1/*`)
- SSE streaming (`/agent-runs/{run_id}/events`) — **direct client-to-Codespace**
- Background tasks (scheduler, retention, run recovery)
- File processing (uploads → Tigris presigned URLs)
- Structured activity reporting for health monitoring
- BACKEND_AUTH_TOKEN validation on every `/api/v1/*` request

The Codespace is created and managed by the Cloudflare control plane, not manually.

---

## 2. Runner State Machine (Corrected)

Each Codespace runner has an authoritative lifecycle state persisted in Cloudflare Durable Objects (KV is read-through cache only).

```
NOT_CREATED → PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY
                                                      ↓         ↑
                                               IDLE ←─────┘
                                                       ↓
                                                    BUSY (active task)
                                                       ↓
                                                    IDLE (ALL activity ended)
                                                       ↓ (15 min idle + genuinely idle)
                                                    STOPPING → STOPPED
                                                       ↓ (on failure)
                                                    UNHEALTHY → FAILED
```

**Critical rule: IDLE begins only after ALL meaningful activity ends.**

A runner is genuinely idle only when ALL of the following are zero:
- Active agent tasks
- Active SSE streams
- Active execution leases
- Background operations
- Pending operations

**Never shut down while any of these remain active**, regardless of how long the process has been quiet. "No logs" ≠ idle — long-running agents may work silently.

**State definitions:**

| State | Meaning | Transition trigger |
|-------|---------|-------------------|
| `NOT_CREATED` | No Codespace exists | First request for this account |
| `PROVISIONING` | Codespace being created via GitHub API | Control plane issued creation (DO lease held) |
| `STARTING` | Codespace created, starting up | GitHub reports building state |
| `DEPLOYING` | Python backend being deployed/started | Startup script running |
| `VERIFYING` | Waiting for health readiness | Polling `/health` endpoint |
| `READY` | Backend accepting requests | Health check passed, token bootstrapped |
| `BUSY` | Active agent task executing | Client submitted work |
| `IDLE` | ALL meaningful activity ended | Tasks/streams/leases/background ops all zero |
| `STOPPING` | Graceful shutdown in progress | Idle > 15 min + genuinely idle, or explicit stop |
| `STOPPED` | Codespace stopped | GitHub confirms stopped state, token revoked |
| `UNHEALTHY` | Health checks failing | Repeated health check failures |
| `FAILED` | Provisioning/deployment failed | Unrecoverable error |

**Invalid transitions are prevented** by the Durable Object `RunnerCoordinator` (single-writer validation with state transition matrix).

**Shutdown guard:** The backend `/api/v1/internal/shutdown` endpoint refuses shutdown if `is_genuinely_idle()` returns false. The control plane cron also checks the backend `/api/v1/infra/activity` endpoint before initiating shutdown.

---

## 3. Provisioning Flow (First Request)

When a user submits a request and no runner exists:

1. **Client** → Cloudflare edge/control plane: authenticated `POST /api/v1/infra/bootstrap` (user Supabase JWT)
2. **Control plane** identifies user/workspace and checks the runner registry in `CodespaceFleetCoordinator` DO (authoritative) with KV read-through cache
3. **Control plane** verifies repository access before provisioning. The configured repository is private and comes from the admin GitHub config (or `GITHUB_REPOSITORY` env fallback). Deploy accounts without repository access are marked `authorization_status=ineligible`, `eligibility=ineligible`, `usage_info.repository_access=false` and are not selected.
4. **Control plane** checks eligible deploy accounts (capacity, admin-account exclusion) and acquires a DO lease (prevents duplicate provisioning)
5. **Control plane** selects an eligible deploy account (never the `repository_admin` account/token) → creates Codespace via GitHub API (`POST /user/codespaces`)
   - Repository: stored admin-configured private repository (default `ritamgaming829-spec/dhira`)
   - Machine: 2-core (lowest suitable, `basicLinux32gb`)
   - Dev container: `.devcontainer/devcontainer.json` (Python 3.12 prebuilt image; shared setup/start scripts)
6. **Control plane** returns `202` immediately with runner/operation metadata while lifecycle continues asynchronously in the Worker (`ctx.waitUntil`), monitored through GitHub API and durable operation events
7. **Codespace** starts → runs deployment/startup script → Python backend listens on port 8000
8. **Control plane** verifies readiness: GET `<backend-url>/health` **and** `/ready`
9. **Control plane** activates a fresh runtime token:
   - Generates cryptographically random `BACKEND_AUTH_TOKEN`
   - Calls `POST <backend-url>/api/v1/infra/token/activate` with an Ed25519-signed control assertion (`X-Control-Assertion`; legacy deployments may use `Authorization: Bearer <ADMIN_TOKEN>`)
   - Body: `{ "token": "...", "ttl_seconds": 3600 }`
   - Backend validates the assertion (signature, expiry, action scope, body hash, replay) and stores/activates the token with configurable TTL
   - Control plane stores only the token hash in Fleet DO (authoritative) + KV cache; plaintext is never persisted or logged
10. **Control plane** registers backend URL + runtime session in DO (authoritative) + KV (cache) and marks the runner `READY` only after verification
11. **Bootstrap caller** receives `200` with `{ backend_url, token, expires_at, token_expires_at, ttl_seconds }`; while starting it polls and receives `202` pending status/operation metadata. `POST /api/v1/infra/bootstrap/revoke` revokes the caller's token.
12. **Client** stores token in memory (not localStorage — `flutter_secure_storage` where available)
13. **Client** connects directly to Codespaces backend for all subsequent API calls

**States recorded:** NOT_CREATED → PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY

---

## 4. Backend URL & Temporary Token Architecture

### Token Bootstrap Handshake (Secure)

The control plane does NOT simply pass a token to the client. It performs a secure handshake:

| Step | Actor | Action |
|------|-------|--------|
| 1 | Control plane | Generate cryptographically random `BACKEND_AUTH_TOKEN` |
| 2 | Control plane → Backend | `POST /api/v1/infra/token/activate` with `Authorization: Bearer <ADMIN_TOKEN>`, body `{ token, ttl_seconds }` |
| 3 | Backend | Validate admin token, store/activate token in app state with TTL + expiry |
| 4 | Backend → Control plane | Return `{ ok: true, token_expires_at }` |
| 5 | Control plane | Store token hash in Fleet DO (authoritative; KV read-through cache) for revocation tracking; plaintext is never persisted or logged |
| 6 | Control plane → Client | Return `{ backend_url, token, expires_at, token_expires_at, ttl_seconds }` |
| 7 | Client | Store token in memory, send as `X-Backend-Auth-Token` on each request |
| 8 | Backend | Validate token on every `/api/v1/*` request: check active, expiry, revocation |

### Only Two Temporary Runtime Values

Per architecture decision, Cloudflare manages **exactly two** temporary runtime values:

| Value | Purpose | Managed By | Lifecycle |
|-------|---------|------------|-----------|
| `BACKEND_BASE_URL` | Dynamic URL of the active Codespaces backend | Control plane | Registered on start, cleared on shutdown |
| `BACKEND_AUTH_TOKEN` | Temporary communication credential for client-to-backend auth | Control plane + Backend | Generated on bootstrap, revoked on shutdown |

**All existing credentials are preserved as-is and are no longer injected into
Codespaces as static secrets.** They are stored once, encrypted, in the
control-plane credential vault and brokered to authorized runtimes at startup
(see [credential-broker.md](credential-broker.md)):
- Supabase PostgreSQL password / pooler host (persistent application secret)
- `TIGRIS_ACCESS_KEY_ID` / `TIGRIS_SECRET_ACCESS_KEY` — Tigris storage (persistent application secret)
- `NVIDIA_API_KEY` / AI provider keys (persistent application secret)
- `MCP_SECRET_ENCRYPTION_KEY` / MCP credentials (persistent application secret)
- `SUPABASE_JWT_SECRET` / `SUPABASE_ANON_KEY` — Supabase Auth (persistent application secret)

At startup a Codespace enrolls with its built-in `CODESPACE_NAME` +
`GITHUB_TOKEN`, receives a short-lived runtime token, and fetches its
authorized credentials into process memory via `POST
/api/v1/infra/runtime/credentials`. Credentials are never written to disk
inside the Codespace (outside ephemeral `/tmp` scratch for the runtime token,
mode 0600), never logged, and stop working on revocation.

**None of these existing credentials are deleted, regenerated, or modified during Codespace shutdown.** Only `BACKEND_AUTH_TOKEN` is revoked and regenerated.

### BACKEND_AUTH_TOKEN Properties

| Property | Value |
|----------|-------|
| Generation | Cryptographically random (`secrets.token_urlsafe(32)`) |
| Lifetime | Configurable via `BACKEND_AUTH_TOKEN_TTL_SECONDS` (default 3600s = 1 hour) |
| Binding | Bound to specific Codespace runner + session |
| Revocation | **Explicit** — control plane calls backend `/api/v1/infra/token/revoke`, backend clears active token, KV marks hash revoked |
| Expiry | Backend checks `token_expires_at` on every request; expired tokens rejected |
| Exposure | Never in source, never in logs, never in URL |
| Storage | Frontend memory only (`flutter_secure_storage` preferred) |
| Header | `X-Backend-Auth-Token` (separate from `Authorization: Bearer`) |

### Token Lifecycle

1. Generated at readiness verification (after health check passes)
2. Registered with backend via bootstrap handshake (`POST /api/v1/infra/token/activate`)
3. Stored as hash in Fleet DO token sessions (authoritative, KV cache) with `expires_at`
4. Plaintext token returned to the bootstrap caller (Flutter in memory only)
5. Client sends as `X-Backend-Auth-Token: <token>` on each request
6. Backend validates token against registered active token (middleware checks active + expiry + revocation)
7. **On Codespace shutdown: token explicitly revoked via `POST /api/v1/infra/token/revoke`** (regardless of remaining TTL)
8. On next startup: fresh token generated, old token permanently invalid

---

## 5. Codespace Startup Behavior

When a Codespace is first created, `.devcontainer/devcontainer.json` runs
`bash ${containerWorkspaceFolder}/backend/scripts/setup.sh`, which creates
`backend/.venv` and installs dependencies from `backend/pyproject.toml`.

When an existing Codespace starts again (including restarts):

1. GitHub starts the Codespace (existing configuration and `backend/.venv` are preserved)
2. Dev container `postStartCommand` runs `bash ${containerWorkspaceFolder}/backend/scripts/codespace-start.sh`:
   - Reuses the existing `backend/.venv` (runs `setup.sh` only if the environment is missing/incomplete)
   - Is idempotent: skips launch if `GET http://127.0.0.1:8000/health` already succeeds
   - Launches `backend/start.sh` in the background and logs to `/tmp/dhira-backend.log`
3. `backend/start.sh` validates runtime config and dependencies, applies PostgreSQL migrations
   (`python -m app.migrations`), ensures/seeds the schema, and starts FastAPI on port 8000
   - Runtime config comes from Codespaces secrets/env: `DATABASE_URL` (Supabase), `STORAGE_BACKEND=tigris`, `TIGRIS_*` keys, AI provider keys
   - **Does NOT set `BACKEND_AUTH_TOKEN`** — token is registered via bootstrap handshake after startup
4. Control plane verifies health: GET `<backend-url>/health`
5. Control plane performs **token bootstrap handshake** (generate + register with backend)
6. Control plane marks runner `READY` in DO (authoritative) + KV (cache)
7. Authorized client connections allowed only after verification

The same `backend/scripts/setup.sh` and `backend/start.sh` scripts are exercised by
`.github/workflows/backend-setup-check.yml` on an Ubuntu runner (no Docker build), which
captures timestamped stage logs and job summaries for setup, dependency/import/config checks,
PostgreSQL migrations, and FastAPI `/health` + `/ready` startup/restart.

**Runtime configuration kept minimal:**
- `BACKEND_BASE_URL` — discovered dynamically (only temporary value)
- `BACKEND_AUTH_TOKEN` — registered via bootstrap handshake (only temporary communication token)
- `DATABASE_URL` — Supabase connection string (persistent, never touched)
- `STORAGE_BACKEND=tigris`, `TIGRIS_ENDPOINT`, `TIGRIS_ACCESS_KEY_ID`, `TIGRIS_SECRET_ACCESS_KEY` (persistent, never touched)
- `ADMIN_ALLOWED_EMAILS` — admin allowlist (persistent, never touched)
- `AGENT_HARNESS=inprocess` (or antigravity) — harness selection (persistent, never touched)
- `ANTIGRAVITY_*` flags — locked systematic defaults (persistent, never touched)
- AI provider keys, MCP credentials (persistent, never touched)
- `ADMIN_TOKEN` — shared secret used by the backend to authenticate control-plane bootstrap/shutdown calls and to call the control plane admin GitHub-config proxy (persistent)
- `CONTROL_PLANE_URL` — control-plane Worker origin for the backend admin GitHub-config proxy (persistent)
- `SCHEDULER_TOKEN` (or `SCHEDULER_TICK_TOKEN`) — shared secret for internal scheduler routes called by the control-plane cron (persistent)
- `BACKEND_AUTH_TOKEN_TTL_SECONDS` — token TTL requested by the control plane (persistent default 3600)

**Not in Codespace runtime config:** GitHub PATs (deploy `GITHUB_TOKEN_N` or repository-admin token), `GITHUB_CONFIG_ENCRYPTION_KEY`, Cloudflare account/API tokens, and other Cloudflare control-plane secrets. Admin GitHub configuration and deploy PATs stay in the control plane only; `ADMIN_TOKEN`/`CONTROL_PLANE_URL` are shared with the backend to support bootstrap validation and the admin proxy without ever exposing GitHub credentials.

---

## 6. Shutdown Behavior (Activity-Aware)

When a Codespace is stopped/shut down:

1. **Control plane Cron** (5-min interval) scans runners via Durable Objects
2. For each runner: checks authoritative DO state for active tasks, streams, leases, background ops, pending ops, running executions and active HTTP requests
3. **Additional check:** polls backend `/api/v1/infra/activity` for real-time activity
4. **Shutdown guard:** If backend reports `is_genuinely_idle === false`, shutdown is skipped and activity counters are updated in DO
5. **Admin account guard:** runners/credentials associated with the repository-admin account are skipped with a sanitized warn event (`repository_admin_excluded: true`); admin GitHub credentials are never used to create/start/stop/delete/list/get a Codespace
6. If genuinely idle > 15 min: control plane calls `POST <backend-url>/api/v1/internal/shutdown`
7. **Backend shutdown endpoint** refuses if any meaningful activity remains (returns 409)
8. On shutdown approval:
   - Backend records `shutdown_requested = true`
   - Control plane **explicitly revokes `BACKEND_AUTH_TOKEN`** via `POST /api/v1/infra/token/revoke` (regardless of remaining TTL)
   - Control plane marks runner `STOPPED` in DO + KV
   - GitHub stops the Codespace using deploy-account credentials only
9. **Old credentials cannot authenticate after shutdown** — token is revoked; backend rejects revoked/expired tokens

**Persistent data preserved** — Supabase database + Tigris storage survive Codespace stop/start.

---

## 7. Health Monitoring & Automatic Shutdown

### Monitoring (Cloudflare Cron, 5-minute interval)

The control plane Cron Worker:

1. Scans runner registry via Durable Objects for runners in `READY`, `BUSY`, or `IDLE` state
2. For each runner: reads authoritative DO state (including admin-account exclusion metadata)
3. **Queries backend `/api/v1/infra/activity`** for real-time activity:
   - Active HTTP requests
   - Active agent tasks
   - Background operations
   - Running executions
   - Task / automation leases
   - Heartbeats
   - Last meaningful activity
   - Pending operations
   - Active streams
   - Recent execution status
   - Current idle duration
4. **Idle determination:** A backend is NOT idle if any of the above are non-zero. "No logs" ≠ idle — long-running agents may work silently. Browser disconnect does not decrement active work owners.
5. **Shutdown trigger:** Every counter is zero for a continuous 15-minute grace period AND genuinely idle → recheck → graceful shutdown
6. **Admin skip:** runners tied to the repository-admin account are excluded from lifecycle actions and produce a sanitized warning event instead of a GitHub stop call

### Idle Shutdown Sequence

| Step | Action |
|------|--------|
| 1 | Cron detects runner in READY/BUSY/IDLE state |
| 2 | Read authoritative state from Durable Object |
| 3 | Query backend `/api/v1/infra/activity` for real-time activity |
| 4 | If any activity remains: update DO counters, skip shutdown |
| 5 | If genuinely idle: wait 15-minute grace period |
| 6 | Recheck state (all still idle) |
| 7 | Call `POST /api/v1/internal/shutdown` on backend |
| 8 | Backend refuses if active work remains (409) |
| 9 | On approval: explicitly revoke `BACKEND_AUTH_TOKEN` (regardless of TTL) |
| 10 | Mark runner STOPPED in DO + KV after confirming actual state |
| 11 | GitHub stops the Codespace |

### Browser Disconnection Protection

- If browser closes while agent is executing: Codespace is NOT stopped
- Agent work is independent of browser connection
- Task state persisted in Supabase → execution survives client disconnection
- Client can reconnect later and query task status
- Structured activity timeline events are persisted in DB and replayable over SSE with `Last-Event-ID` after reconnect

---

## 8. Recovery

### State transitions on user request

| Current state | User requests work | Action |
|--------------|-------------------|--------|
| `READY` | Connect directly | Return backend URL + issue fresh token via bootstrap handshake |
| `BUSY` | Connect when capacity permits | Queue or wait; return when IDLE |
| `STOPPED` | Start existing Codespace | GitHub start API → startup → verify → bootstrap token → READY |
| Missing (NOT_CREATED) | Provision new | Full provisioning flow |
| `STARTING`/`DEPLOYING`/`VERIFYING` | Wait for readiness | Poll until READY or FAILED |
| `UNHEALTHY` | Attempt safe recovery | Restart Codespace, redeploy, verify |
| `FAILED` | Investigate + recover | Reprovision or alert admin |

### Duplicate Prevention

- Durable Object lease prevents concurrent provisioning for same account
- Idempotency keys on provisioning requests
- Never create duplicate Codespaces for same account
- One reusable Codespace per authorized GitHub account initially

### Uncertainty Handling

- Use `UNKNOWN` state when operation may have succeeded but confirmation unavailable
- Do not blindly retry when upstream status uncertain
- Investigate before retrying FAILED runners

---

## 9. Authorized GitHub Accounts & Repository Admin

Two distinct roles exist and must never be mixed:

- **Deploy accounts** host Codespaces. Their PATs are Cloudflare Worker secrets named `GITHUB_TOKEN_1`, `GITHUB_TOKEN_2`, ... (`codespace` scope). They are configured by the owner with `wrangler secret put` and registered/refreshed through `POST /api/v1/infra/accounts` / `POST /api/v1/infra/accounts/refresh`. Credentials never travel in account request bodies.
- **Repository admin account** (`role=repository_admin`) is configured from the Flutter Admin → Platform tab (or via API). The Worker validates the token (`GET /user` login matches, repository resolves, repository is private, token has `permissions.admin=true`), encrypts it with AES-256-GCM inside the Fleet DO record `github_admin_config`, and exposes only a write-only sanitized status. This account is used solely for repository metadata/invitation management; it can never create, list, get, start, stop, delete or discover ports of Codespaces.

**Tracking (in `CodespaceFleetCoordinator` DO, authoritative; KV is cache):**
- `account_id`, `login`, `email`, `role` (`deploy` or `repository_admin`)
- `authorization_status` (authorized/pending/revoked/ineligible/rate_limited)
- `eligibility` (eligible/ineligible/unknown/rate_limited)
- `available_codespaces` (capacity remaining)
- `runner_allocation` (current runner count, configurable max per account)
- `usage_info` (repository access result, core hours/capacity where available, deployment block flags)
- `last_health_check`, `last_successful_provisioning`, `provisioning_failures`

**Repository access rules:**
- Provisioning requires an accessible private repository. Accounts without access are marked `authorization_status=ineligible`, `eligibility=ineligible`, `usage_info.repository_access=false`.
- Refresh checks the stored repository first; on 403/404 the control plane may use the stored repository-admin token only to verify the repo and invite the deploy account as a collaborator, then the deploy PAT accepts the pending invitation via `/user/repository_invitations` and rechecks access.
- Saving the repository-admin config marks any existing account matching that login ineligible with `usage_info.repository_admin=true` and `deployment_blocked=true`. `record-provisioning`, `/_do/account/select`, fleet stats and shutdown skip/admin-block those identities.
- If no deploy account has repository access, provisioning fails with an authorization/ineligibility error and no Codespace is created.

**Admin panel management:**
- Admin → Platform → GitHub Configuration: set admin GitHub account login, private repository link, email and write-only token; clear configuration. Backend proxy: `GET/PUT/DELETE /api/v1/admin/infra/github/config` (Google-admin only).
- Refresh deploy accounts: `POST /api/v1/infra/accounts/refresh`; view per-account eligibility/capacity via `GET /api/v1/infra/accounts` or `/fleet/accounts`.
- Deploy PAT add/remove/rotate remains an owner Worker-secret operation (`wrangler secret put/delete GITHUB_TOKEN_N`), never a browser-submitted secret.

**Secret handling:** Deploy PATs and the admin GitHub token are never in source code, `.env` files, logs, API responses or audit metadata. The admin token is encrypted at rest in the DO; `GITHUB_CONFIG_ENCRYPTION_KEY` (fallback `ADMIN_TOKEN`) derives the AES-GCM key. Never use the admin account's token for Codespace lifecycle operations.

---

## 10. Dev Container

**Location:** `.devcontainer/devcontainer.json`

Uses the prebuilt `mcr.microsoft.com/devcontainers/python:3.12` image directly
(no custom Docker build required in Codespaces), with port 8000 forwarded.

**Setup (once on create):** `backend/scripts/setup.sh` — creates/reuses `backend/.venv`
and installs dependencies from `backend/pyproject.toml`.

**Startup (on every start/restart):** `backend/scripts/codespace-start.sh` — starts
`backend/start.sh` in the background, which validates deps/config, applies migrations,
ensures/seeds schema, and runs uvicorn on port 8000. Dependencies are not reinstalled on
restart while `backend/.venv` remains valid.

---

## 11. Security

- Port 8000: public forwarding with `BACKEND_AUTH_TOKEN` required on all API routes
- Token validated per-request by backend middleware (active + expiry + revocation)
- Token revoked explicitly on shutdown (regardless of remaining TTL)
- Fresh token issued on every restart
- CORS configurable (`ALLOWED_ORIGINS` on edge Worker; backend `allowed_origins`); production origin is `https://dhira.pages.dev`
- Admin GitHub token write-only and encrypted at rest (AES-256-GCM); only hash of `BACKEND_AUTH_TOKEN` persisted
- Admin repository account excluded from deploy selection, provisioning, lifecycle and shutdown; never used for Codespace API operations
- No GitHub PATs, `GITHUB_CONFIG_ENCRYPTION_KEY` or Cloudflare account credentials in Codespace runtime env
- `BACKEND_AUTH_TOKEN` and GitHub tokens never logged; execution events/logs are sanitized/redacted before persistence and downloadable only by allowlisted admins through private/signed storage
- Persistent credentials (Supabase, Tigris, AI providers, MCP) never touched by token lifecycle or Codespace stop/start