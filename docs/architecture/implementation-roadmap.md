# DHIRA — Implementation Roadmap

**Status:** Phase 1 implementation complete and locally verified; live deployment + fresh native Codespace E2E pending
**Approach:** Controlled phases — Cloudflare foundation → Codespaces manager → Python backend runtime → Direct communication → Supabase persistence → Frontend integration → Testing
**Database:** Supabase PostgreSQL preserved (no migration)

---

## 1. Implementation Phases

### Phase A — Cloudflare Foundation ✅ COMPLETE (code + local verification)

| Task | Description | Status |
|------|-------------|--------|
| A1 | Create KV namespace (`CONFIG_KV`) | ✅ Done — `cc1bd46b59e24d518b727c31c7f3a09c` (read-through cache only) |
| A2 | Queue (`INFRA_QUEUE`) | ⏸️ Not used in Phase 1 — async lifecycle uses DO leases + `ctx.waitUntil` + durable operation outbox |
| A3 | Scaffold control-plane Worker project | ✅ Done — separately deployable `cloudflare/control-plane` |
| A4 | Implement Durable Objects: `CodespaceFleetCoordinator` (authoritative fleet), `SchedulerCoordinator` (scan/dispatch leases), `RunnerCoordinator` | ✅ Done — migrations v3/v4 SQLite classes |
| A5 | Implement KV read-through cache only (DO is authoritative) | ✅ Done |
| A6 | Implement control-plane APIs (bootstrap, runner lifecycle, tokens, fleet/accounts/operations, admin GitHub config, scheduler stats) | ✅ Done |
| A7 | Implement Cron triggers (`* * * * *` due-work, `*/5 * * * *` health/idle shutdown) | ✅ Done (in `wrangler.toml`) |
| A8 | Implement quota/eligibility/repository-access/admin-account exclusion | ✅ Done |
| A9 | Secure secrets management (deploy PATs `GITHUB_TOKEN_N`, `ADMIN_TOKEN`, `SCHEDULER_TOKEN`, `GITHUB_CONFIG_ENCRYPTION_KEY`, encrypted admin GitHub token) | ✅ Done — no literal tokens in source/toml |

**Exit criterion:** Control plane deployable at `https://dhira-control.adityahalder829.workers.dev`; edge at `https://dhira-edge.adityahalder829.workers.dev`; no D1 provisioning required. **Deployment of Phase 1 code pending.**

### Phase B — GitHub Codespaces Manager ✅ COMPLETE (code + local verification)

| Task | Description | Status |
|------|-------------|--------|
| B1 | Implement GitHub API adapter (validate PAT, resolve private repo, create/list/get/start/stop/delete Codespaces, port URL discovery, invitations) | ✅ Done |
| B2 | Implement authorized deploy account management (eligibility, capacity, repository access check, admin exclusion) | ✅ Done — deploy PATs registered via secret index; repository-admin config write-only |
| B3 | Implement Codespaces discovery/reuse via Fleet DO (authoritative) + KV cache | ✅ Done |
| B4 | Implement async provisioning from configured private repo + prebuilt devcontainer | ✅ Done — returns `202`; inaccessible accounts ineligible |
| B5 | Implement startup/monitoring until available | ✅ Done |
| B6 | Implement deployment (start Python backend without reinstalling deps each restart) | ✅ Done — `setup.sh` + `codespace-start.sh` + `start.sh` |
| B7 | Implement readiness verification (`/health` AND `/ready`) before `READY` | ✅ Done |
| B8 | Implement shutdown (all activity counters zero for 15-min grace, graceful shutdown, explicit token revoke, GitHub stop) + admin skip | ✅ Done |
| B9 | Implement recovery (unhealthy → restart/recover, failed → reprovision) | ✅ Done |
| B10 | Implement duplicate prevention (DO leases, claims, idempotent operations) | ✅ Done |
| B11 | Admin GitHub repository config + access repair (`ensureDeployRepositoryAccess`) | ✅ Done — write-only token AES-GCM encrypted in Fleet DO; admin token never used for Codespace lifecycle |

**Exit criterion:** Cloudflare can automatically create/start/stop/recover a Codespace using eligible deploy accounts only. **Live E2E pending.**

### Phase C — Python Backend Runtime ✅ COMPLETE (code + local verification)

| Task | Description | Status |
|------|-------------|--------|
| C1 | `.devcontainer/devcontainer.json` (Python 3.12 prebuilt Linux image, no custom Docker build, port 8000) | ✅ Done |
| C2 | Shared `backend/scripts/setup.sh` + `backend/start.sh` + `codespace-start.sh`; CI setup/startup check | ✅ Done |
| C3 | Backend runtime config (`DATABASE_URL` Supabase, `STORAGE_BACKEND=tigris`, persistent credentials untouched) | ✅ Done |
| C4 | Registered runtime token auth middleware (`X-Backend-Auth-Token`, expiry/revocation; admin bootstrap routes require `ADMIN_TOKEN`; internal scheduler routes `X-Scheduler-Token`) | ✅ Done |
| C5 | Health + readiness endpoints (`/health`, `/ready`) | ✅ Done |
| C6 | Structured activity reporting + heartbeat + idle counters (`/api/v1/infra/activity`) | ✅ Done |
| C7 | Graceful shutdown endpoint (`/api/v1/internal/shutdown`, refuses 409 while active work remains) | ✅ Done |
| C8 | Preserve Antigravity + MCP integrations | ✅ Done |
| C9 | Supabase connection preservation (psycopg; additive migration `0016`) | ✅ Done |
| C10 | Persistent sanitized activity events/logs (`infra_operations`, `infra_execution_events`, private `StorageAdapter` log flush, signed admin downloads, SSE replay) | ✅ Done |
| C11 | Backend admin GitHub-config proxy (`/api/v1/admin/infra/github/config`) | ✅ Done |

**Exit criterion:** Python backend runs in Codespaces, validates runtime tokens, reports activity, persists timeline/logs, shuts down gracefully, connects to Supabase. **Live Codespace E2E pending.**

### Phase D — Direct Communication ✅ COMPLETE (code + local verification)

| Task | Description | Verification |
|------|-------------|--------------|
| D1 | Flutter bootstrap via user-authenticated `POST /api/v1/infra/bootstrap` (202 pending / 200 ready) | Unit tests + widget tests |
| D2 | Secure connection info delivery (`backend_url`, short-lived token, expiry; revoke endpoint) | Control-plane/backend/Flutter tests |
| D3 | Direct REST communication (Flutter → Codespaces backend) | Flutter API client tests |
| D4 | Direct SSE streaming from Codespaces to client; edge blocks chat/SSE | Edge + Flutter tests |
| D5 | Token expiry + revocation handling (401 triggers re-bootstrap) | Backend/Flutter tests |
| D6 | Task ownership + workspace authorization | Backend tests |
| D7 | Port 8000 discovery/token auth | Control-plane tests |

**Exit criterion:** Client chats directly with Codespaces backend via short-lived token; Cloudflare never in message/SSE path. **Live verification pending.**

### Phase E — Supabase Persistence & Tigris Storage ✅ migrations applied live; runtime verification pending

| Task | Description | Verification |
|------|-------------|--------------|
| E1 | Verify Supabase connection from Codespaces (psycopg) | Live Supabase session-pooler connection verified from workspace; Codespaces runtime connection pending (direct host is IPv6-only) |
| E2 | Verify migrations apply (16 SQL files through `0016_infra_activity_logs.sql`, fresh + idempotent) | ✅ Local CI fresh + idempotent check and live Supabase applied 2026-12-30: 16/16 checksums, all 47 model tables, RLS/policies/indexes, transactional smoke rollback |
| E3 | Tigris storage preserved (presigned URLs, private-by-default; private log objects) | Unit tests; live pending |
| E4 | Workspace isolation | Backend tests; live runtime RLS/API verification pending |
| E5 | Asset workflows (uploads, artifacts, skill files) | Backend tests; live pending |

**Exit criterion:** All application data persists in Supabase; file bytes/logs in private storage; no database migration performed. Migrations are live-applied; Codespaces runtime persistence/E2E remains pending.

### Phase F — Frontend Integration ✅ COMPLETE (code + local verification)

| Task | Description | Verification |
|------|-------------|--------------|
| F1 | Flutter discovers backend URL/token via control-plane bootstrap (`CONTROL_PLANE_URL`; no baked production `API_BASE_URL`) | Flutter tests |
| F2 | Provisioning/reconnecting UI states (202 polling, stage/action progress) | Flutter tests |
| F3 | Direct backend connection + `X-Backend-Auth-Token` header | Flutter tests |
| F4 | SSE streaming + token renewal/re-bootstrap on 401 | Flutter tests |
| F5 | Connection error handling / graceful degradation | Flutter tests |
| F6 | Task continuity across browser disconnect | Backend activity tests; live pending |
| F7 | Existing screens preserved + new Admin Monitor timeline/logs, Platform GitHub config, schedules fixes | Flutter analyze/tests |
| F8 | Admin GitHub repository/account/email/write-only token form with clear confirm + non-deployable warning | Flutter tests |

**Exit criterion:** Flutter works end-to-end with Codespaces via control plane. **Live E2E pending.**

### Phase G — Live Verification ⏳ PENDING

No production Codespace provisioning or live Worker/backend/Flutter deployment was performed during development. See `phase-1-completion-report.md` for the required deployment and live E2E checklist.

---

## 2. Testing & Verification

### Mandatory Live Tests (Phase G)

| # | Test | Method |
|---|------|--------|
| 1 | First-request automatic Codespace provisioning | E2E (control plane → GitHub API → readiness `/health` + `/ready`) |
| 2 | Existing Codespace discovery/reuse | Fleet DO return existing runner |
| 3 | Codespace startup | GitHub start API → startup script → health |
| 4 | Python backend deployment | Backend listens on port 8000 |
| 5 | Readiness verification | `/health` 200 and `/ready` 200 |
| 6 | Dynamic backend URL registration/discovery | DO stores URL + bootstrap returns it |
| 7 | Token bootstrap activation | Fresh token returned and accepted by backend |
| 8 | Direct client-to-backend authentication | Flutter → Codespaces with token |
| 9 | Chat + SSE streaming | Events received directly, edge never proxies |
| 10 | Browser disconnect during agent task | Task continues, client reconnects; SSE replay |
| 11 | Active-task protection during idle monitoring | No shutdown while counters > 0 |
| 12 | 15-minute idle shutdown | Codespace stops after grace |
| 13 | Token revocation during shutdown | Old token rejected after stop |
| 14 | Fresh token after restart | Old token permanently invalid; new token works |
| 15 | Multiple deploy account selection / repository access ineligible | Fallback/ineligible behavior verified |
| 16 | Duplicate provisioning prevention | One Codespace per claim/lease |
| 17 | Failure recovery | Unhealthy → recover → READY |
| 18 | Admin GitHub config write-only encryption + admin account exclusion | Admin cannot select/provision/lifecycle; status omits token; invite repair works |
| 19 | Supabase runtime persistence/workspace isolation (migrations 0015 + 0016 applied & verified live 2026-12-30) | Live Supabase reads/writes correct from Codespaces |
| 20 | Workspace isolation | Cross-workspace rejected |
| 21 | Tigris uploads/downloads + private log storage/signed download | Presigned flow + log download work |
| 22 | Offline scheduler wake/provision/execute + idle shutdown | Cron runs due automation while user offline |
| 23 | Activity timeline/log persistence, redaction, replay/retention | Events/logs sanitized, SSE reconnect, download formats |
| 24 | Zero-payment restrictions | No card/billing activated |

### Test Classification

| Classification | Meaning |
|---------------|---------|
| Implemented | Code written and committed |
| Locally tested | Unit/widget/integration tests pass locally |
| Integration tested | Tested with multiple local components |
| Live infrastructure verified | Tested against real Cloudflare/Codespaces/Tigris/Supabase |
| Blocked | Cannot test without deployment/credentials/permissions |

**Do not claim live verification unless actually executed.**

---

## 3. Rollback Plan

| Component | Rollback Action |
|-----------|-----------------|
| Cloudflare control plane | Keep previous Worker deployment; remove new DO classes/secrets if needed |
| Codespaces | Stop/delete Codespaces via GitHub API/control plane |
| Python backend | Legacy Render deployment (`infra/render.yaml`) preserved as fallback until live E2E passes |
| Database | Migration `0016` is additive; Supabase remains primary throughout |
| Frontend | Rebuild Pages with legacy backend configuration if needed (no `API_BASE_URL` in target) |
| Tigris | No change (preserved throughout) |
| Scheduler | Legacy in-process `python -m app.worker` or previous tick path can be temporarily used; do not run alongside control-plane cron |

**Rollback trigger:** Any Phase A-G failure that cannot be resolved within 48 hours, or zero-payment violation discovered.
**Rollback decision:** Owner (user) explicitly authorizes.

---

## 4. Completion Criteria

- [x] Architecture documents created and internally consistent (Phase 1 reconciliation + completion report)
- [x] Phase A-F implemented and locally verified
- [x] Admin GitHub repository/account management implemented with write-only encrypted token and deploy-account isolation
- [x] Infrastructure activity timeline + downloadable sanitized logs (DB + private storage + SSE replay + Flutter admin UI)
- [x] Zero-payment compliance verified for selected services; Queues/Workflows not provisioned
- [x] Existing functionality preserved (chat, models, admin, uploads, artifacts, MCP, skills)
- [x] Supabase remains primary database (no migration; additive migration 0016 only)
- [x] Local verification passes before commit
- [ ] Phase G global live tests executed and recorded (pending deployment)
- [ ] Leaked historical credentials revoked/rotated by owner
- [ ] No deployment without explicit owner authorization

---

## 5. Dependencies

| Dependency | Source | Status |
|------------|--------|--------|
| Cloudflare account + API token | Owner (`CLOUDFLARE_API_TOKEN`) | Available / deployment pending |
| Deploy GitHub PATs (`codespace` scope) | Worker secrets `GITHUB_TOKEN_N` | Owner-managed; verify before E2E |
| Repository-admin GitHub PAT (private repo admin) | Admin → Platform write-only config | To configure after control-plane deploy |
| Codespaces-enabled private GitHub repo | `ritamgaming829-spec/dhira` (configurable) | Default configured in Worker; verify access |
| Supabase database | Already provisioned | Available |
| Supabase credentials | Owner `credential.json` / `.env` | Available locally |
| Tigris access keys | Owner Codespaces secrets | Persistent; configure/verify for log flush |
| Flutter build tooling | Available | Available |
| Python backend deps | Available | Available |
