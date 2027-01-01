# DHIRA — Cloudflare + Codespaces Migration Plan

**Status:** Phase 1 implemented and locally verified; Worker/backend/Flutter deployment and fresh native Codespace E2E pending.
**Goal:** Move infrastructure management to Cloudflare, run the Python AI backend in native Linux 2-core GitHub Codespaces, connect clients directly for chat/SSE, preserve Supabase PostgreSQL + Tigris + Antigravity SDK, and keep GitHub Actions limited to CI/testing.
**Canonical details:** `docs/architecture/architecture-overview.md`, `cloudflare-infrastructure.md`, `codespaces-runner.md`, `api-and-communication.md`, `security-and-zero-payment-policy.md`, and `phase-1-completion-report.md`.

---

## 1. Target Architecture

| Layer | Host | Responsibility |
|-------|------|----------------|
| Frontend | Cloudflare Pages | Flutter web at `/app/`, static landing at `/`; runtime bootstrap via `CONTROL_PLANE_URL` |
| Edge | Cloudflare Worker `dhira-edge` | `/api/v1/infra/*` → control plane; public routes + client automations → optional `CODESPACE_URL`; **blocks chat/SSE/internal scheduler**; no secrets |
| Control plane | Cloudflare Worker `dhira-control` + Durable Objects + KV cache | Fleet/runner lifecycle, accounts/eligibility, admin GitHub config, token bootstrap/revocation, operation outbox/events, scheduled due-work + health/idle shutdown |
| Backend/API | GitHub Codespaces (native Linux, 2-core, Python 3.12 prebuilt devcontainer, port 8000) | FastAPI `/api/v1/*`, Antigravity SDK, direct SSE, admin infra APIs/config proxy, scheduler internal routes |
| Database | Supabase PostgreSQL (preserved) | All application data + `infra_operations`/`infra_execution_events`; migrations through `0016_infra_activity_logs.sql` |
| Object storage | Tigris (preserved) | Private app files via presigned URLs + private sanitized execution logs via `StorageAdapter` |
| Scheduler | Cloudflare Cron (`* * * * *`, `*/5 * * * *`) | External scheduler → manager → Codespace → FastAPI → Supabase; wakes/provisions backend while users offline; normal idle shutdown follows |

**Durable Objects are authoritative:** `CodespaceFleetCoordinator` (accounts/runners/leases/tokens/operations/admin GitHub config), `SchedulerCoordinator` (scan lease + dispatch claims), `RunnerCoordinator` (per-runner state/lease). `CONFIG_KV` is read-through cache only. Queues/Workflows are not provisioned/bound in Phase 1; async lifecycle uses DO leases + `ctx.waitUntil` + durable operation outbox.

**Direct communication:** Cloudflare never proxies chat/messages/agent-runs/inference/SSE. Clients call user-authenticated `POST /api/v1/infra/bootstrap`; on ready (`200`) they receive `backend_url`, short-lived token, expiry; pending returns `202`. Only token hashes are stored; plaintext never persisted/logged.

---

## 2. Phase 1 Implemented Scope

- **Control plane/fleet lifecycle:** async `PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY`, reuse/start stopped Codespaces, recover unhealthy, verify `/health` + `/ready`, fresh `BACKEND_AUTH_TOKEN` activation, duplicate-provisioning prevention, operation outbox/event sync to backend.
- **Admin GitHub repository configuration:** Admin → Platform form → backend proxy `/api/v1/admin/infra/github/config` → control plane `/api/v1/infra/github/config`. Validates private repo + admin permission + `/user` login match; encrypts token AES-256-GCM in Fleet DO (`GITHUB_CONFIG_ENCRYPTION_KEY`, fallback `ADMIN_TOKEN`); write-only responses; deploy PATs remain `GITHUB_TOKEN_N` secrets. Admin account (`role=repository_admin`/matching login) excluded from deploy selection, provisioning, lifecycle and shutdown; missing deploy repository access marks account ineligible and uses admin token only for repo verification/invitation repair.
- **Scheduler:** every-minute control-plane cron + `SchedulerCoordinator` DO; starts/provisions scheduler runner when users offline; calls backend due/dispatch/execute with `X-Scheduler-Token`; runs persisted in Supabase; deleted `.github/workflows/scheduler-tick.yml`.
- **Activity timeline/logs:** sanitized JSONL from setup/start scripts; persistent `infra_operations`/`infra_execution_events`; private `StorageAdapter` log flush + signed/private downloads; SSE replay/reconnect; Flutter Admin → Monitor UI.
- **Edge routing:** `/api/v1/infra/*` proxied `no-store`; public/automations optional backend; chat/SSE/internal blocked 403; legacy token issuance 404; optional KV rate limiting + configurable CORS; no secrets.
- **Backend/scripts/devcontainer:** prebuilt Python 3.12 devcontainer (no custom Docker build), dependency reuse on restart, structured event emission, admin proxy, activity/idle readiness, scheduler contract.
- **Flutter:** bootstrap discovery via control plane (202/200), direct token headers, monitor timeline/log download, admin GitHub config card, schedules fixes; `API_BASE_URL` not baked into production.
- **Security/cleanup:** removed leaked literal token from source/toml, deleted unintended deploy/scheduler workflows and stray test scripts, sanitized remote URL, `.gitignore` hardened, docs reconciled. **Historical leaked classic PAT/password still require owner revocation/rotation** — this migration has no token/password rotation tooling.

---

## 3. Required Deployment Order (Owner-Authorized, After Local Verification)

Do not provision production Codespaces during development. Deploy only when the owner explicitly asks, then follow `docs/architecture/phase-1-completion-report.md`:

1. **Rotate leaked credentials:** revoke historical classic GitHub PAT and leaked admin password; update owner-local secrets.
2. **Backend DB/storage:** ✅ Supabase migrations `0015_automation_scheduling.sql` and `0016_infra_activity_logs.sql` were applied live on 2026-12-30 via `app.migrations` over the IPv4 session pooler (16/16 checksums, all 47 model tables, RLS/policies/indexes verified, transactional smoke rollback passed). Still verify private log storage path/bucket and retention, plus Codespaces runtime DB connectivity (use `DATABASE_URL_OVERRIDE` session pooler if IPv6 is unavailable).
3. **Backend runtime env:** set `ADMIN_TOKEN` (matching Worker), `CONTROL_PLANE_URL`, `SCHEDULER_TOKEN` (or `SCHEDULER_TICK_TOKEN`); preserve Supabase/Tigris/AI/MCP credentials untouched. Deploy backend changes through Codespace scripts/pipeline only after owner approval.
4. **Control plane:** `cd cloudflare/control-plane && npm ci && npm test && npm run typecheck && npx wrangler deploy`; ensure DO migrations `v3`/`v4` and bindings `FLEET_DO`, `SCHEDULER_DO`, `RUNNER_DO`, `CONFIG_KV`; set secrets `ADMIN_TOKEN`, `SCHEDULER_TOKEN`, deploy `GITHUB_TOKEN_N`, `GITHUB_CONFIG_ENCRYPTION_KEY`, Supabase JWT validation env.
5. **Edge:** `cd cloudflare/edge-worker && npm ci && npm test && npm run typecheck && npx wrangler deploy` with `CONTROL_PLANE_URL`; keep `CODESPACE_URL` optional.
6. **Admin GitHub config:** in Admin → Platform configure repository-admin login/email/private repo/write-only token; verify status omits token; refresh deploy accounts; confirm admin account ineligible/non-deployable and deploy accounts have repo access.
7. **Flutter/Pages:** build with `--dart-define=CONTROL_PLANE_URL=...` + Supabase defines (`API_BASE_URL` unset) and deploy `wrangler pages deploy /tmp/opencode/pages-dist --project-name=dhira`.
8. **Live E2E:** fresh native Codespace provision/start/verify → direct bootstrap/chat/SSE → browser disconnect survival → idle 15-min shutdown → restart fresh token → scheduler offline wake/execute → activity timeline/log download/redaction → admin exclusion/ineligible repo account. Only after all pass may Phase 1 be called production-ready.

---

## 4. Rollback

- Keep legacy Render (`infra/render.yaml`) only as rollback until live E2E passes; do not treat it as target architecture.
- Cloudflare: revert Worker deployment / remove new DO classes if required; KV/D1 not migrated.
- Backend: migration `0016` is additive; existing Supabase data untouched.
- Scheduler: stop control-plane cron usage and temporarily run one alternative (`python -m app.worker` or legacy tick), never both.
- Frontend: rebuild Pages against legacy configuration if rollback required.
- Tigris/Supabase remain unchanged throughout.

---

## 5. Zero-Payment & Security Invariants

- Only free-tier Cloudflare Workers, DO, KV, Cron, Pages + GitHub Codespaces free hours + existing Supabase/Tigris; no credit card/billing required; no D1/R2/Queues/Workflows provisioned.
- GitHub/Cloudflare/Supabase/Tigris/AI/MCP secrets remain server-side, redacted from logs/events/audit/errors and never returned to clients; admin GitHub token write-only encrypted at rest.
- GitHub Actions limited to CI/testing (`.github/workflows/backend-setup-check.yml`); no deploy or scheduler workflows.
- Never proxy chat/SSE through Workers; never rebuild dependencies on every restart; never use unnecessary Docker; never touch persistent Supabase/Tigris/AI/MCP credentials during lifecycle operations.
