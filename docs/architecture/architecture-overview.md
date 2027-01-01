# DHIRA — Architecture Overview

**Status:** Phase 1 implemented and locally verified; live deployment + fresh native Codespace E2E pending
**Migration:** Cloudflare control plane + GitHub Codespaces + Supabase + Tigris (Render is legacy rollback only)
**Database:** Supabase PostgreSQL (primary application database — preserved, not migrated)
**Zero-payment:** All selected services verified free-tier, no credit card required to start

---

## 1. Purpose

DHIRA is a multi-workspace AI agent platform (chat, agents, versioned artifacts, skills, MCP, connectors, Google Drive knowledge, approvals, usage/audit, scheduled tasks). Target architecture (Phase 1):

- **Frontend:** Flutter web on Cloudflare Pages (`/app/`, landing at `/`)
- **Backend:** FastAPI + Antigravity SDK on native Linux 2-core GitHub Codespaces (port 8000), Supabase PostgreSQL
- **Edge:** Cloudflare Worker for public routes + `/api/v1/infra/*` (discovery/bootstrap/monitoring only — chat/SSE is direct client-to-Codespace)
- **Storage:** Tigris (S3-compatible) on Cloudflare/Tigris, private object storage for app files and sanitized execution logs
- **Scheduler:** Cloudflare Cron Triggers (every-minute due-work reconciliation via control plane) → Codespace FastAPI/Supabase

Transitional note: the previously deployed Render API remains the live legacy host until the Phase 1 control plane/edge/backend/Flutter are deployed and a fresh native Codespace passes live E2E. Do not claim production readiness before that. `infra/render.yaml` is preserved only as rollback.

This architecture migrates the **backend host from Render to GitHub Codespaces**, while keeping:

- **Supabase PostgreSQL** — primary application database (preserved, no D1 migration)
- **Tigris** — object storage (preserved)
- **Antigravity SDK + existing FastAPI routes** — preserved in Codespaces

---

## 2. Infrastructure Responsibilities (Mandatory 3-way split)

### A. Cloudflare — Primary infrastructure & control plane

| Service | Responsibility | Free eligibility |
|---------|---------------|------------------|
| Workers | Central management APIs, token bootstrap handshake, runner lifecycle, admin APIs, admin GitHub config/activity APIs, due-work reconciliation | ✅ 100k req/day, no card |
| Durable Objects | **Authoritative** fleet/runner state, leases, token sessions, operation outbox, admin GitHub config; scheduler scan/dispatch coordination | ✅ ~3M req/month, 5 GB |
| KV | Read-through cache for runner state/token sessions (DO is source of truth) | ✅ 100K reads/1K writes/day, 1 GB |
| Cron Triggers | Every-minute due-work reconciliation + 5-minute health monitoring/idle shutdown | ✅ 5 per account |
| Pages | Landing + Flutter web frontend (preserved) | ✅ Already deployed |

Queues and Workflows from the original foundation plan are **not provisioned or bound** in Phase 1; async lifecycle uses DO leases + `ctx.waitUntil` + durable operation outbox. They remain optional future optimizations.

Cloudflare owns runner/fleet registry (via Durable Objects), lifecycle state, auth coordination (token bootstrap handshake), infrastructure management, admin repository config and sanitized infra event orchestration. Cloudflare does NOT run AI execution and does NOT host the primary database.

### B. GitHub Codespaces — Complete Python execution environment

| Responsibility | Detail |
|---------------|--------|
| Python runtime | FastAPI backend + Antigravity SDK + all provider SDKs (prebuilt Python 3.12 devcontainer; dependencies installed once, not rebuilt each restart) |
| AI agent execution | Universal MCP Bridge, specialist agents, skills, tool loops |
| REST API | `/api/v1/*` chat, models, admin, uploads, artifacts, etc. |
| Streaming | SSE run events (`/agent-runs/{run_id}/events`) — **direct client-to-Codespace** |
| Background tasks | Automations, retention, run recovery |
| File processing | Uploads, artifacts, agent workspace files (via Tigris) |
| Task recovery/checkpoints | Run event durability, resume after disconnect, retry on unhealthy runner |
| Database connection | Connects to Supabase PostgreSQL (psycopg) |
| Token validation | Validates active registered `BACKEND_AUTH_TOKEN` (`X-Backend-Auth-Token`) on every `/api/v1/*` request with expiry + revocation |
| Infra activity/logs | Emits/sanitizes structured events; persists operations/events; flushes logs to private storage |
| Admin integration | Proxies admin GitHub config to control plane (`ADMIN_TOKEN` + `CONTROL_PLANE_URL`); Google/allowlisted admin gate |

Codespaces is the execution environment only — not the database or control plane. Lowest suitable machine (2-core, `basicLinux32gb`) per the mandatory decision. Provisioning requires an accessible private GitHub repository; accounts without access are ineligible. The repository-admin GitHub account/token is never used for Codespace lifecycle operations and can never deploy a Codespace.

### C. Supabase PostgreSQL — Primary application database (preserved)

| Responsibility | Detail |
|---------------|--------|
| Primary relational DB | All application data: users, workspaces, chats, messages, agent runs, models, automations, infra operations/events, etc. |
| Existing schema | 47 tables in `backend/app/models.py`, 16 handwritten migrations through `0016_infra_activity_logs.sql` |
| Auth | Supabase Auth (Google OAuth); allowlisted admin/verified developer accounts for admin/testing |
| Connection | psycopg + SQLAlchemy from Codespaces backend |

Supabase is preserved as the source of truth. No migration to D1 or any other database. Migration `0016_infra_activity_logs.sql` adds `infra_operations` and `infra_execution_events` (RLS workspace policies + indexes).

### D. Tigris — Object storage (preserved)

| Use | Detail |
|-----|--------|
| Generated media, uploads, artifacts, documents, audio/video, agent artifacts | Private-by-default, short-lived presigned URLs |
| Metadata/ownership | Stored in Supabase (primary DB) |
| Actual file bytes | Stored in Tigris |
| Sanitized execution logs | Written via backend `StorageAdapter` to private storage; signed/private admin downloads |

Tigris integration is preserved modularly — not replaced. Codespace lifecycle operations never read, rotate or overwrite Supabase/Tigris/AI/MCP credentials.

---

## 3. Component Relationships

```
┌─────────────────────────────────────────────────────────────────────┐
│                         CLIENT (Flutter web)                        │
│  https://dhira.pages.dev/app/  (Cloudflare Pages)           │
└──────────────────┬──────────────────────────────────────────────────┘
                   │ 1. User-auth bootstrap/discovery (202/200)        │
                   │ 2. DIRECT REST + SSE after bootstrap (no proxy)   │
                   ▼                                                   │
┌─────────────────────────────────────────────────────────────────────┐
│              EDGE PROXY (Cloudflare Worker)                         │
│  dhira-edge.adityahalder829.workers.dev                     │
│  • /api/v1/infra/* → control plane (no-store)                       │
│  • Public routes + client /api/v1/automations/* → optional CODESPACE│
│  • Chat/SSE/internal scheduler BLOCKED (403); legacy token 404      │
│  • No secrets, optional KV rate limit, configurable CORS            │
└──────────────────┬──────────────────────────────────────────────────┘
                   │ (discovery/admin APIs only)                       │
                   ▼                                                   │
┌─────────────────────────────────────────────────────────────────────┐
│  CLOUDFLARE CONTROL PLANE (Workers + Durable Objects + KV)          │
│  dhira-control.adityahalder829.workers.dev                  │
│  • CodespaceFleetCoordinator DO: accounts/runners/leases/tokens/    │
│    operations/admin GitHub config (authoritative)                   │
│  • SchedulerCoordinator DO: scan lease + dispatch claims            │
│  • RunnerCoordinator DO: per-runner state machine/lease             │
│  • KV CONFIG_KV: read-through cache only                            │
│  • Post-verify token bootstrap (hash stored, plaintext never saved) │
│  • Cron * * * * *: scheduler due-work; */5 * * * *: health/idle     │
│  • Sanitized operation outbox/events → backend admin ingest         │
└──────────────────┬──────────────────────────────────────────────────┘
                   │ 3. Direct REST + SSE (client ↔ backend)           │
                   ▼                                                   │
┌─────────────────────────────────────────────────────────────────────┐
│   GITHUB CODESPACES — Python AI Backend (port 8000)                 │
│  https://<codespace>-8000.app.github.dev                            │
│  • FastAPI /api/v1/*                                                │
│  • Antigravity SDK agent execution                                  │
│  • SSE /agent-runs/{run_id}/events (direct, authenticated)          │
│  • BACKEND_AUTH_TOKEN validation (per-request, expiry, revocation)  │
│  • Structured activity + admin infra timeline/logs                  │
│  • Admin GitHub config proxy → control plane                        │
│  • Scheduler internal due/dispatch/execute (X-Scheduler-Token)      │
│  • Supabase PostgreSQL (primary DB, psycopg)                        │
│  • Tigris storage (file bytes, private logs)                        │
└──────────────────┬──────────────────────────────────────────────────┘
                   │ 4. Persistent data (never touched by lifecycle)   │
                   ▼                                                   │
┌─────────────────────────────────────────────────────────────────────┐
│  SUPABASE POSTGRESQL — Primary application database                 │
│  • All application data (47 tables)                                 │
│  • 16 handwritten migrations (through 0016)                         │
│  • audit_events, usage_events, infra_operations/events              │
└──────────────────┬──────────────────────────────────────────────────┘
                   │ Tigris S3 API (presigned/private URLs)            │
                   ▼                                                   │
┌─────────────────────────────────────────────────────────────────────┐
│  TIGRIS — Object storage (file bytes + private logs)                │
└─────────────────────────────────────────────────────────────────────┘
```

---

## 4. Data Flow

### 4.1 First request (bootstrap + async provisioning + token handshake)

1. Flutter calls user-authenticated `POST /api/v1/infra/bootstrap` through the edge Worker to the control plane (Supabase user JWT)
2. Control plane checks `CodespaceFleetCoordinator` DO (authoritative; KV cache) for the user's runner
3. If a runner must be created/started, it verifies repository access using the configured private repository; inaccessible deploy accounts are marked `authorization_status=ineligible`, `eligibility=ineligible`, `usage_info.repository_access=false`; the repository-admin account is rejected/ineligible
4. Control plane claims runner/account with a DO lease and returns `202` with operation metadata while lifecycle runs asynchronously
5. If starting/provisioning: deploy-account GitHub API creates/starts a 2-core Codespace from the configured private repo; startup script runs without rebuilding dependencies; FastAPI listens on port 8000
6. Control plane discovers the forwarded port URL, verifies `GET /health` and `/ready`, then **token bootstrap handshake:**
   - Generates cryptographically random `BACKEND_AUTH_TOKEN`
   - Calls `POST <backend-url>/api/v1/infra/token/activate` with `Authorization: Bearer <ADMIN_TOKEN>`
   - Backend validates admin token, activates token with configurable TTL
   - Control plane stores token hash in Fleet DO (KV cache)
   - Marks runner `READY` only after verification
7. Client polls bootstrap; on ready receives `200` with `{ backend_url, token, expires_at, token_expires_at, ttl_seconds }`; `POST /api/v1/infra/bootstrap/revoke` revokes its token
8. Client stores token in memory (not localStorage — `flutter_secure_storage` preferred) and connects **directly** to the Codespaces backend for all subsequent API calls

Lifecycle states: `NOT_CREATED → PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY` (plus `BUSY`/`IDLE`/`UNHEALTHY`/`STOPPING`/`STOPPED`/`FAILED`).

### 4.2 Normal chat (direct routing, no edge proxy)

1. Client → Codespaces backend `/api/v1/chats/{id}/messages` with `X-Backend-Auth-Token` + `Authorization: Bearer <supabase_jwt>`
2. Backend validates active registered `BACKEND_AUTH_TOKEN` (middleware, per-request, expiry + revocation)
3. Backend validates Supabase JWT (Google identity, workspace authorization)
4. Antigravity agent executes and streams SSE events **directly** to client
5. Results stored in Supabase, file bytes in Tigris; sanitized infra events stored for admin timeline

### 4.3 Idle shutdown (15-minute grace, all-counters-zero)

1. Cloudflare Cron (`*/5 * * * *`) scans runner registry via Durable Objects
2. For each active runner: checks authoritative DO state, probes backend `/health` and `/api/v1/infra/activity`
3. Backend reports active HTTP requests, agent tasks, streams, leases, background ops, pending ops, running executions; **never shuts down while any remain active**
4. Genuinely idle for > 15 continuous minutes → backend `/api/v1/internal/shutdown` (refuses with 409 if active work remains) → explicit token revocation (`/api/v1/infra/token/revoke`) → `STOPPED` → GitHub stop with deploy credentials only
5. Repository-admin identity/credentials are skipped from lifecycle/shutdown with sanitized `repository_admin_excluded: true` warn event
6. On restart: fresh token activated; old token permanently invalid
7. Browser disconnect does not kill active work; persisted tasks/events support reconnect/replay

### 4.4 Automation scheduling (offline-capable, external Cloudflare scheduler)

1. Cloudflare Cron (`* * * * *`) acquires scan lease via `SchedulerCoordinator` DO
2. Finds a ready Codespace backend; if none, starts an existing runner or provisions a dedicated scheduler-scoped runner (so work runs while users are offline/Codespaces stopped)
3. Calls backend `GET /api/v1/automations/internal/scheduler/due` with `X-Scheduler-Token`
4. For each due automation: claims idempotent dispatch in DO, calls `POST /api/v1/automations/internal/scheduler/dispatch` (creates idempotent AutomationRun) and `/execute` (runs Antigravity harness)
5. Results persist in Supabase (`automations`, `automation_runs`, `automation_events`); missed-run policies apply; failures retry per configuration
6. Releases scan lease; scheduler wake/backend then follows normal activity-aware idle shutdown
7. `python -m app.worker` is an alternative in-process runner and must not run alongside the cron

---

## 5. Key Architectural Decisions

| Decision | Rationale |
|----------|-----------|
| **Durable Objects as authoritative fleet/runner/scheduler coordination** | Single-writer state prevents duplicate provisioning/state races; KV is read-through cache only |
| **Async lifecycle (`202`) + durable operation outbox** | Provisioning takes minutes; HTTP requests stay responsive while operations/events/logs remain observable and retryable |
| **Direct client-to-Codespaces routing** | Mandatory — Workers never proxy chat/SSE; avoids Worker CPU/timeout limits on long streams |
| **Token bootstrap handshake** | Control plane generates token, registers it with backend, stores only hash; backend validates/expires/revokes |
| **Repository-admin isolation** | Admin GitHub account/token is write-only encrypted at rest, used only for repo/account access repair, and blocked from all Codespace lifecycle/deploy selection |
| **Repository access prerequisite** | Codespace creation requires a private repo accessible to the deploy account; inaccessible accounts are explicitly ineligible |
| **Supabase PostgreSQL preserved** | No database migration; existing SQLAlchemy/psycopg/migrations continue; migration 0016 is additive for infra activity |
| **BACKEND_AUTH_TOKEN** | Configurable, short-lived (default 1 hour), revocable, bound to runner session; plaintext never persisted/logged |
| **15-minute idle shutdown** | Respects Codespaces free quota (120 core-hours/month); requires all activity counters zero |
| **Offline scheduling via Cloudflare cron** | Runs without users online; scheduler can wake/provision a backend, then normal idle shutdown applies |
| **Sanitized infra activity/logs** | Persistent timeline + SSE replay + private signed downloads with redaction at persistence/render |
| **Tigris preserved** | Already integrated, zero-payment verified; lifecycle never touches credentials |
| **Antigravity SDK preserved** | Not replaced by Cloudflare Workers AI |
| **GitHub Actions limited to CI/testing** | No production deploy/scheduler workflows; Cloudflare is central management plane |

---

## 6. What Is Preserved vs. Changed

**Preserved:**
- Flutter frontend (screens, widgets, models, auth flow; extended with discovery/monitor/admin GitHub config)
- FastAPI backend routes (`/api/v1/*`), Antigravity SDK, harness, tool registry
- Supabase PostgreSQL database (existing tables) — additive migration 0016 only
- Supabase Auth (Google OAuth) and admin allowlist
- Tigris storage integration (private-by-default, presigned URLs)
- Existing API endpoint paths
- Persistent application credentials: `DATABASE_URL`, `TIGRIS_*`, AI provider keys, `MCP_SECRET_ENCRYPTION_KEY`, `SUPABASE_JWT_SECRET` — untouched by lifecycle operations

**Changed:**
- Backend host: Render (legacy rollback) → GitHub Codespaces
- Control plane: Render dashboard → Cloudflare Workers + Durable Objects + KV cache
- Auth: backend runtime token via bootstrap handshake (Supabase Auth remains for user identity)
- Deployment: Render auto-deploy → Cloudflare control plane manages Codespace lifecycle; Workers/Pages deployed via Wrangler; GitHub Actions is CI/testing only
- Edge proxy: `/api/v1/infra/*` to control plane, public/automations to optional backend; chat/SSE/internal scheduler blocked
- Scheduling: deleted GitHub Actions `scheduler-tick.yml` → Cloudflare control-plane every-minute cron + SchedulerCoordinator DO
- Repository management: Admin → Platform write-only GitHub admin config proxied to Worker; admin account excluded from deployment

---

## 7. Zero-Payment Verification Summary

| Service | Free tier | Card required? | Status |
|---------|-----------|----------------|--------|
| Cloudflare Workers | 100k req/day | No | VERIFIED_FREE |
| Cloudflare KV | 100K reads/day, 1 GB | No | VERIFIED_FREE |
| Cloudflare Durable Objects | ~3M req/month, 5 GB | No | VERIFIED_FREE |
| Cloudflare Cron | 5 triggers/account | No | VERIFIED_FREE |
| Cloudflare Pages | Free | No | VERIFIED_FREE (already live) |
| GitHub Codespaces | 120 core-hrs/month, 15 GB | No (to start) | VERIFIED_FREE |
| Supabase PostgreSQL | Free tier (existing) | No (already provisioned) | VERIFIED_FREE |
| Tigris | 5 GB, no card to start | No | VERIFIED_FREE |

Cloudflare Queues/Workflows are not used/provisioned in Phase 1. No service requires a credit card, billing profile, paid subscription, or automatic overage activation.

---

## 8. Documents in This Directory

1. `architecture-overview.md` — this file
2. `cloudflare-infrastructure.md` — Workers, DOs, KV, Cron, Pages, admin config, activity/logs
3. `codespaces-runner.md` — provisioning, tokens, health, shutdown, recovery, account roles
4. `api-and-communication.md` — direct routing, control-plane API, auth, streaming, admin infra APIs
5. `database-and-migration.md` — Supabase as primary DB, additive migration 0016
6. `tigris-storage.md` — Tigris integration, security, workflows, private log storage
7. `security-and-zero-payment-policy.md` — security model, token lifecycle, admin GitHub config isolation, eligibility
8. `implementation-roadmap.md` — phases, testing, rollback, completion criteria
9. `research-and-decisions.md` — sources, findings, rejected alternatives, risks
10. `phase-1-completion-report.md` — delivered scope, verification evidence, limitations, live deployment/E2E checklist
