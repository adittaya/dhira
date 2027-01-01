# DHIRA — Cloudflare Infrastructure

**Status:** Phase 1 implemented and locally verified; Worker deployment + live Codespace E2E pending
**Services:** Workers, Durable Objects, KV, Cron Triggers, Pages
**Database:** Supabase PostgreSQL (NOT Cloudflare D1 — preserved as primary DB)
**Zero-payment:** All verified free-tier, no credit card required to start

---

## 1. Overview

Cloudflare is the primary infrastructure and control plane for DHIRA. It owns:

- **Codespace fleet lifecycle & state** (**Durable Objects authoritative**, KV read-through cache)
- **Repository-admin GitHub configuration & repository access verification** (write-only encrypted config in the Fleet DO)
- **Authentication coordination & token bootstrap handshake** (Workers + DO + backend activation)
- **Infrastructure management APIs** (Workers; async lifecycle returns `202`)
- **Scheduled monitoring & maintenance** (Cron Triggers: every-minute due-work reconciliation + 5-minute health/idle shutdown)
- **Scheduling coordination & duplicate prevention** (Durable Object `SchedulerCoordinator` for automation dispatch leases/claims)
- **Persistent infrastructure activity timeline & downloadable sanitized logs** (backend PostgreSQL + private object storage; Worker operation outbox/events synced with `ADMIN_TOKEN`)
- **Frontend hosting** (Pages — preserved)

Cloudflare does NOT run AI execution — that happens in GitHub Codespaces. Cloudflare does NOT host the primary database — that's Supabase PostgreSQL. Chat/SSE traffic is never proxied by Cloudflare Workers.

> **Phase 1 implementation note:** Queues and Workflows from the original foundation plan are **not provisioned or bound** in the current Worker. Async lifecycle/provisioning uses Durable Object leases, `ctx.waitUntil(...)`, and a durable operation outbox synced to the backend. They remain optional future optimizations.

---

## 2. Worker Architecture

Two Workers are deployed independently:

| Worker | Name | Responsibility | Route |
|--------|------|---------------|-------|
| Control plane | `dhira-control` | Fleet/runner registry (DO authoritative), account eligibility, Codespace lifecycle, admin GitHub config, token bootstrap handshake, operation outbox/events, scheduler due-work reconciliation, health monitoring, admin APIs | `dhira-control.adityahalder829.workers.dev` |
| Edge proxy | `dhira-edge` | Public routes, `/api/v1/infra/*` proxy to control plane, client automation CRUD, **NOT** chat/SSE proxying, no secrets | `dhira-edge.adityahalder829.workers.dev` |

### Why multiple Workers

- Separation of concerns: authoritative infra control vs. stateless public routing
- Independent deployment cycles
- Different bindings (control plane owns tokens/DOs/GitHub secrets; edge is stateless with `CONTROL_PLANE_URL` + optional `CODESPACE_URL`)
- Avoids a single Worker owning both private lifecycle authority and public internet routing

### Control Plane Worker (`dhira-control`)

**Bindings & configuration (`cloudflare/control-plane/wrangler.toml`):**
- `CONFIG_KV` — KV namespace for read-through cache only
- `RUNNER_DO` — Durable Object class `RunnerCoordinator`
- `SCHEDULER_DO` — Durable Object class `SchedulerCoordinator` (migration `v3`, SQLite-backed)
- `FLEET_DO` — Durable Object class `CodespaceFleetCoordinator` (migration `v4`, SQLite-backed)
- `ADMIN_TOKEN` — secret: admin API bearer token + backend bootstrap/ingest auth
- `SCHEDULER_TOKEN` (or legacy alias `SCHEDULER_TICK_TOKEN`) — secret: `X-Scheduler-Token` for backend internal scheduler routes
- `GITHUB_TOKEN_1`, `GITHUB_TOKEN_2`, ... — secrets: deploy-account PATs (`codespace` scope); registered via `wrangler secret put`, never API bodies
- `GITHUB_CONFIG_ENCRYPTION_KEY` — optional secret: AES-GCM key material for stored admin GitHub token (fallback `ADMIN_TOKEN`; dedicated key preferred)
- `SUPABASE_JWT_SECRET` or `SUPABASE_URL` + `SUPABASE_ANON_KEY` — user JWT validation for bootstrap
- Vars: `BACKEND_AUTH_TOKEN_TTL_SECONDS` (default `3600`), `GITHUB_REPOSITORY` (default `ritamgaming829-spec/dhira`), `GITHUB_CODESPACE_BRANCH` (`main`), `GITHUB_CODESPACE_MACHINE` (`basicLinux32gb`), `PROVISIONING_TIMEOUT_SECONDS` (`900`), `IDLE_GRACE_MINUTES` (`15`)
- Optional: `BOOTSTRAP_ALLOWED_EMAILS`, `ALLOWED_ORIGINS`, `GITHUB_REPOSITORY_TEMPLATE`, `GITHUB_REPOSITORY_PRIVATE`, `GITHUB_MAX_RUNNERS_PER_ACCOUNT`, poll/heartbeat/retry intervals

**Endpoints:**
| Method | Path | Auth | Purpose |
|--------|------|------|---------|
| GET | `/health`, `/`, `/api/v1/infra/health` | None | Control plane health |
| POST | `/api/v1/infra/bootstrap` | User Supabase JWT | Discover/claim user runner; returns `202` pending or `200` ready with `backend_url`, `token`, `expires_at`, `token_expires_at`, `ttl_seconds` |
| POST | `/api/v1/infra/bootstrap/revoke` | User Supabase JWT | Revoke the caller's backend token |
| GET | `/api/v1/infra/runners` | `Authorization: Bearer ADMIN_TOKEN` | List runner states (DO) |
| POST | `/api/v1/infra/runners` | Admin | Provision/claim a runner (DO lease prevents duplicates; async `202`) |
| GET/DELETE | `/api/v1/infra/runners/{id}` | Admin | Get/delete runner state |
| POST | `/api/v1/infra/runners/{id}/start\|stop` | Admin | Start/stop runner lifecycle (async) |
| GET/POST | `/api/v1/infra/runners/{id}/health` | Admin | Health check / activity heartbeat |
| POST | `/api/v1/infra/tokens/issue\|revoke` | Admin | Issue (bootstrap handshake) or revoke a backend token |
| GET/POST | `/api/v1/infra/accounts` | Admin | List accounts or refresh/register deploy accounts (`pat_index` required; secret fields rejected in body) |
| POST | `/api/v1/infra/accounts/refresh` | Admin | Refresh deploy-account eligibility/repository access |
| GET | `/api/v1/infra/fleet/stats\|runners\|accounts` | Admin | DO fleet views (admin account excluded from deployable stats/selection) |
| GET | `/api/v1/infra/operations`, `/operations/{id}` | Admin | Durable operation outbox state/events |
| POST | `/api/v1/infra/operations/sync`, `/operations/{id}/flush` | Admin | Sync pending operations to backend and flush logs |
| GET | `/api/v1/infra/scheduler/stats` | Admin | Scheduler DO state/stats |
| GET/PUT/DELETE | `/api/v1/infra/github/config` | Admin | Manage repository-admin GitHub account/repo/email/write-only token |

All admin routes require `Authorization: Bearer <ADMIN_TOKEN>`. Bootstrap/revoke require a verified Supabase user JWT (with optional `BOOTSTRAP_ALLOWED_EMAILS`).

### Edge Proxy Worker (`dhira-edge`)

**Bindings (`cloudflare/edge-worker/wrangler.toml`):**
- `CONTROL_PLANE_URL` — var: control plane origin for `/api/v1/infra/*`
- `CODESPACE_URL` — optional var: active Codespaces backend origin for public routes + client automations
- `ALLOWED_ORIGINS` — optional comma-separated CORS allowlist (unset reflects request origin; Bearer auth, credentials not enabled)
- `RATE_LIMIT_KV` — optional KV for per-IP fixed-window rate limiting
- `RATE_LIMIT_MAX_REQUESTS` (default `120`), `RATE_LIMIT_WINDOW_SECONDS` (default `60`)

No secrets are stored in this Worker.

**Routing rules:**
| Path Pattern | Action | Upstream |
|-------------|--------|----------|
| `/api/v1/infra/*` | Proxy to control plane (`no-store`) | `CONTROL_PLANE_URL` |
| `/api/v1/automations/*` (except `/internal/*`) | Proxy client-facing automation CRUD | `CODESPACE_URL` (503 if unset) |
| `/`, `/health`, `/ready`, `/.well-known/*`, `/connectors/*`, `/mcp/oauth/*` | Public GET/HEAD proxy | `CODESPACE_URL` (503 if unset) |
| `/api/v1/chats/*`, `/api/v1/messages/*`, `/api/v1/agent-runs/*`, `/api/v1/inference/*`, `/api/v1/workspaces/*/chats*` | **BLOCKED (403)** — direct connection required | N/A |
| `/api/v1/automations/internal/*` | **BLOCKED (403)** — scheduler-internal | N/A |
| `/api/v1/token/*` | **404** — legacy token issuance removed | N/A |
| Everything else | **404** with guidance to use direct Codespace URL | N/A |

Chat and SSE traffic is **never proxied** by the edge Worker. Clients receive the Codespaces backend URL/token through the user-authenticated bootstrap handshake and connect directly.

---

## 3. Durable Objects (Authoritative)

### Fleet Coordination DO (`CodespaceFleetCoordinator`, binding `FLEET_DO`)

**Purpose:** Single authoritative state for the entire Codespace fleet — accounts, runners, leases, token sessions, operations outbox and the admin GitHub config. KV is read-through cache only.

**Stored state:**
- `accounts` — deploy/repository-admin account records, eligibility/authorization status, repository access, capacity/usage, admin block metadata
- `runners` — lifecycle state, Codespace identity, backend URL, token hash/expiry, activity counters (`active_task_count`, `active_stream_count`, `active_lease_count`, `background_operation_count`, `pending_operation_count`, `running_execution_count`, `active_http_request_count`), idle timestamps
- `leases` — provisioning/lifecycle/distributed leases
- `tokens` — token session hashes with user/workspace binding, expiry, revocation
- `operations` — durable lifecycle operation outbox + sanitized events awaiting backend sync/log flush
- `github_admin_config` — encrypted repository-admin token (AES-256-GCM), repository metadata, login/email, validation timestamps

**Key behaviors:**
- Duplicate-provisioning prevention and per-runner claims
- Account selection and `record-provisioning` guard that rejects the repository-admin account (`409 admin_account_not_deployable`) even if its PAT is present as `GITHUB_TOKEN_N`
- Token session issue/get/revoke/digest tracking (plaintext never stored)
- Operations list/get/update/outbox sync with backend ingestion
- Repository-admin config get/put/delete with write-only public response
- Fleet stats exclude/flag non-deployable admin accounts

### Runner Coordination DO (`RunnerCoordinator`, binding `RUNNER_DO`)

**Purpose:** Per-runner single-writer runner state machine/lease helper (legacy/complementary coordination; fleet-level truth lives in Fleet DO).

**Methods:** `get`, `transition` (validated transitions), `acquire-lease`, `release-lease`, `heartbeat`, `is-idle`, `create` (duplicate prevention), `delete`.

### Scheduler Coordination DO (`SchedulerCoordinator`, binding `SCHEDULER_DO`)

**Purpose:** Distributed coordination for due-work reconciliation. Single control-plane instance holds the scan lease at a time; dispatch claims make per-automation/scheduled-instant dispatch idempotent.

**Prevents:** duplicate scans, duplicate dispatch for same automation+instant, lost dispatch results.

**Stored state:** status (`IDLE`/`SCANNING`/`DISPATCHING`/`ERROR`), `last_scan_at`, `last_dispatch_at`, `due_count`, `dispatched_count`, `failed_count`, TTL dispatch claims `dispatch:{automation_id}:{scheduled_at}`, timestamps.

**Methods:** `get`, `acquire-scan-lease`, `release-scan-lease`, `claim-dispatch`, `record-dispatch-result`, `set-due-count`, `stats`.

---

## 4. KV (Read-Through Cache)

**Namespace:** `CONFIG_KV`

**Uses:** runner read-through cache (`runner:{id}`), short-lived discovery/state caches, optional rate-limit counters. Account/runner/token/operation writes go to Durable Objects first; KV is updated as a best-effort cache (`cacheRunner`). KV is **not** the source of truth.

---

## 5. Async Lifecycle & Operation Outbox

Lifecycle HTTP requests return `202` immediately with runner/operation metadata while work continues in `ctx.waitUntil(...)`:

1. Claim runner/account in Fleet DO (lease + duplicate prevention)
2. Verify private repository is accessible; reject repository-admin identity/token
3. Provision/start/reuse 2-core Linux Codespace via GitHub API with deploy PAT only
4. Wait for Codespace/port-forwarded URL discovery
5. Verify backend `/health` and `/ready`
6. Activate a fresh `BACKEND_AUTH_TOKEN` via backend `/api/v1/infra/token/activate`; store hash only
7. Mark `READY` only after verification; emit sanitized lifecycle events to the durable operation outbox
8. Release lease and sync operation/events/flush logs to the backend using `ADMIN_TOKEN`

Queues/Workflows are not bound; the outbox + DO state provide durable retry/observability in Phase 1.

---

## 6. Scheduled Automation Flow (External Scheduler)

The external scheduler is the Cloudflare control-plane cron (`* * * * *`), not a GitHub Actions workflow:

1. Acquire scan lease from `SchedulerCoordinator` DO
2. Find a ready backend runner (`READY`/`BUSY`/`IDLE` with `backend_url`); if none, start an existing runner or provision a dedicated scheduler-scoped runner (allowing runs while users are offline)
3. Require `SCHEDULER_TOKEN`; query backend `GET /api/v1/automations/internal/scheduler/due`
4. For each due automation: claim dispatch in DO (idempotent per automation+scheduled instant), call backend `POST /api/v1/automations/internal/scheduler/dispatch` and `/execute` with `X-Scheduler-Token`
5. Backend executes FastAPI/Antigravity → Supabase and persists run status/events; release scan lease
6. Normal 15-minute idle shutdown applies after all activity counters drop to zero

Backend accepts `SCHEDULER_TOKEN` or `SCHEDULER_TICK_TOKEN` via `X-Scheduler-Token`. `python -m app.worker` is an alternative in-process runner and must not run alongside the cron.

---

## 7. Cron Triggers

Two schedules are configured on the control plane Worker (`wrangler.toml` `crons = ["* * * * *", "*/5 * * * *"]`):

### Every minute (`* * * * *`)
Due-work reconciliation as described in §6.

### Every 5 minutes (`*/5 * * * *`)
1. List runners from DO
2. For active runners (`READY`/`BUSY`/`IDLE`): probe backend `/health` and `/api/v1/infra/activity`; update DO heartbeat counters and idle timers
3. Never shut down unless tasks, streams, leases, background ops, pending ops, running executions and active HTTP requests are all zero for the 15-minute grace period
4. Graceful shutdown calls backend `/api/v1/internal/shutdown` (backend returns 409 if active work remains), revokes `BACKEND_AUTH_TOKEN` explicitly, marks `STOPPED`, and stops the Codespace with deploy credentials only
5. Unhealthy runner health failure triggers guarded recovery; repository-admin/skipped credentials emit `repository_admin_excluded: true` warn events instead of GitHub stop calls
6. Admin account exclusion also applies during shutdown initiation; browser disconnect never kills active work

---

## 8. Admin GitHub Repository Configuration

**Flow:** Flutter Admin → Platform (`GitHubConfigCard`) → backend proxy `GET/PUT/DELETE /api/v1/admin/infra/github/config` (Google admin gate; backend shared `ADMIN_TOKEN` + `CONTROL_PLANE_URL`) → control plane `/api/v1/infra/github/config` (admin bearer).

**Fields:** admin GitHub account login, repository link/normalized `owner/repo`, email, optional write-only token (omitted when blank to keep existing token).

**Validation (PUT):**
- Token validated via GitHub `GET /user`; token login must match submitted `admin_login`
- Repository normalized and resolved via `GET /repos/{owner}/{repo}`
- Repository must be private (`private=true`)
- Token must have `permissions.admin=true`

**Security:**
- Token encrypted AES-256-GCM in Fleet DO record `github_admin_config`; key derived from `GITHUB_CONFIG_ENCRYPTION_KEY` with `ADMIN_TOKEN` fallback
- Public status exposes only `configured`, `source`, login, email, repository metadata, `token_configured`, `token_write_only`, timestamps, `deploy_accounts_configured`, `admin_account_cannot_deploy` — never token/ciphertext
- Saving config marks matching existing account(s) `role=repository_admin` / ineligible with `usage_info.repository_admin=true`, `deployment_blocked=true`
- Admin identity/token is rejected before any deploy lookup and never used for Codespace create/list/get/start/stop/delete/port discovery
- When a deploy account lacks repository access, refresh can use the stored admin token only to verify the repository and invite the deploy login (`push`); the deploy PAT lists/accepts repository invitations via `/user/repository_invitations` and rechecks. Missing access marks the account `authorization_status=ineligible`, `eligibility=ineligible`, `usage_info.repository_access=false`.

**Backend audit:** save/clear records repository/admin login, `repository_private`, `deploy_accounts_configured` and `admin_access_updated` boolean only.

---

## 9. Infrastructure Activity Timeline & Execution Logs

- Setup/start scripts emit sanitized JSONL via `backend/scripts/lib/event_emit.py` / `log.sh` (real command/stage events + exit codes) without secret values.
- Control plane records durable operations/events and syncs to backend `/api/v1/infra/operations`, `/events`, `/events/import`, `/operations/{id}/complete`, `/flush`, `/logs/flush` using `Authorization: Bearer ADMIN_TOKEN`.
- Backend persists `infra_operations` and `infra_execution_events` (migration `0016`), redacting sensitive patterns/fields before persistence; event ordering is idempotent by `event_id`/monotonic sequence.
- Logs are flushed through `StorageAdapter` into private object storage (Tigris in production; local in dev) and served to allowlisted admins via signed/private endpoints with download formats `log`/`txt`/`json`.
- Flutter Admin → Monitor shows the timeline, SSE replay with `Last-Event-ID` reconnect, live log view and downloadable sanitized logs; admin log HTTP activity is idle-neutral.
- Retention pruning uses existing retention settings; object references are sanitized and never returned to ordinary clients.

---

## 10. Pages (Frontend)

**Preserved:**
- Landing at `https://dhira.pages.dev/`
- Flutter web at `https://dhira.pages.dev/app/`

**Deployment:** manual build + `wrangler pages deploy /tmp/opencode/pages-dist --project-name=dhira` (there is **no** `.github/workflows/deploy-pages.yml`; GitHub Actions is limited to CI/testing).

**Configuration:**
- Build Flutter with non-secret `--dart-define=CONTROL_PLANE_URL=...` plus Supabase URL/anon key; leave `API_BASE_URL` unset in production
- Flutter calls `POST /api/v1/infra/bootstrap` at runtime (200 ready returns URL/token/expiry; 202 pending polls) then connects directly to the Codespaces backend for chat/REST/SSE/tasks/files
- Admin → Platform manages the private repository/GitHub admin account/token write-only; Admin → Monitor shows infra operations/events/logs

---

## 11. Bindings & Deployment Summary

```
wrangler.toml (control plane):
  name = dhira-control
  bindings:
    RUNNER_DO (Durable Object)
    SCHEDULER_DO (Durable Object, migration v3 SQLite)
    FLEET_DO (Durable Object, migration v4 SQLite — authoritative)
    CONFIG_KV (KV read-through cache)
    ADMIN_TOKEN (secret)
    SCHEDULER_TOKEN (secret)
    GITHUB_TOKEN_1..N (secrets)
    GITHUB_CONFIG_ENCRYPTION_KEY (secret, optional fallback ADMIN_TOKEN)
    Supabase JWT validation env
  cron: ["* * * * *", "*/5 * * * *"]

wrangler.toml (edge proxy):
  name = dhira-edge
  vars: CONTROL_PLANE_URL, CODESPACE_URL (optional), ALLOWED_ORIGINS (optional)
  optional KV: RATE_LIMIT_KV
```

**Deploy:**
- `cd cloudflare/control-plane && npm ci && npm test && npm run typecheck && npx wrangler deploy`
- `cd cloudflare/edge-worker && npm ci && npm test && npm run typecheck && npx wrangler deploy`
- Apply DO migrations `v3`/`v4` and configure all secrets listed above before exercising lifecycle/admin config
- No D1 database provisioning required; no Queue/Workflow provisioning required in Phase 1

---

## 12. Deployment Status

**Phase 1 code:** implemented and locally verified (control-plane 30 tests, edge 14 tests, backend 287 tests, Flutter 27 tests; typechecks pass). Not yet deployed or live-E2E verified.

| Resource | Current state |
|----------|---------------|
| KV Namespace `CONFIG_KV` | Created (`cc1bd46b59e24d518b727c31c7f3a09c`) |
| Control Plane Worker `dhira-control` | Existing pre-Phase-1 deployment live at health endpoint; new Fleet DO/migrations/admin APIs not yet deployed |
| Edge Proxy Worker `dhira-edge` | Existing pre-Phase-1 deployment live; new routing/block behavior not yet deployed |
| Durable Objects `SchedulerCoordinator`/`CodespaceFleetCoordinator` | Code + migrations ready; deployment pending |
| Deploy GitHub PATs `GITHUB_TOKEN_N` | Owner-managed Worker secrets; configure/verify count before provisioning |
| Admin GitHub token config | Managed via Admin → Platform after deploy; not yet configured live |
| Queue `INFRA_QUEUE` / Workflows | Not provisioned — not used by Phase 1 implementation |

**Required before production-readiness claim:**
- Set Worker secrets (`ADMIN_TOKEN`, `SCHEDULER_TOKEN`, deploy `GITHUB_TOKEN_N`, `GITHUB_CONFIG_ENCRYPTION_KEY`, Supabase JWT validation env) and deploy control plane + edge
- Set backend runtime `ADMIN_TOKEN`, `CONTROL_PLANE_URL`, `SCHEDULER_TOKEN`; apply migration `0016`
- Configure private repository/admin account from Admin → Platform and verify deploy accounts
- Run the live E2E checklist in `docs/architecture/phase-1-completion-report.md` (fresh native 2-core Codespace provision/verify/bootstrap/chat/SSE/idle shutdown/restart/scheduler wake/activity logs/admin exclusion)
- Owner must revoke the leaked historical GitHub PAT and admin password; rotation is not automated here

No production Codespaces were provisioned during Phase 1 development.

---

## 13. Zero-Payment Compliance

| Service | Card required? | Verification source |
|---------|---------------|---------------------|
| Workers | No | Cloudflare pricing page |
| KV | No | KV free tier blog |
| Durable Objects | No | DO pricing page |
| Cron Triggers | No | Workers limits page |
| Pages | No | Already deployed free |

No D1, R2, Queues/Workflows, or Supabase provisioning was added. All Cloudflare services used are verified free-tier, no credit card required.
