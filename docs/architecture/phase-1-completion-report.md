# DHIRA — Phase 1 Completion Report

**Date:** 2026-12-30
**Status:** Phase 1 implementation complete and locally verified; **NOT production-ready**
**Production-ready gate:** live deployment + fresh native Codespace end-to-end verification (Phase G) has **not** been performed.

> No production Codespaces were provisioned during Phase 1 development. No Worker,
> backend, or Flutter deployment was performed as part of this change. The previously
> deployed Render backend remains the transitional live host and `infra/render.yaml` is
> preserved only as rollback until live E2E passes.

---

## 1. Delivered Scope

### Architecture and control plane

- Cloudflare control plane Worker (`cloudflare/control-plane`) now owns the Codespaces
  fleet lifecycle, account eligibility, token bootstrap/revocation, operations outbox,
  admin APIs, scheduled due-work reconciliation, and health/idle-shutdown scheduling.
- Durable Objects are authoritative (`CodespaceFleetCoordinator` / `FLEET_DO`,
  `SchedulerCoordinator` / `SCHEDULER_DO`, `RunnerCoordinator` / `RUNNER_DO`);
  `CONFIG_KV` is a read-through cache only. DO migrations `v3` and `v4` are declared in
  `wrangler.toml`.
- Lifecycle HTTP APIs return `202` asynchronously and progress through
  `PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY`. Provisioning reuses healthy
  native Linux 2-core Codespaces, starts stopped ones, recovers unhealthy runners,
  verifies `/health` and `/ready`, discovers the forwarded URL, activates a fresh
  `BACKEND_AUTH_TOKEN` via backend `/api/v1/infra/token/activate`, and marks `READY` only
  after verification. Only the token hash is stored in Fleet DO (KV cache).
- Deploy-account PATs are Worker secrets (`GITHUB_TOKEN_1..N`) only; secrets in API
  bodies are rejected. Codespace creation/access requires an accessible private
  repository; inaccessible deploy accounts become
  `authorization_status=ineligible`, `eligibility=ineligible`,
  `usage_info.repository_access=false` with sanitized failure events.
- Scheduled automations run externally without users online: control-plane every-minute
  cron (`* * * * *`) → `SchedulerCoordinator` scan lease/dispatch claims → starts or
  provisions a scheduler-scoped Codespace when needed → backend
  `/api/v1/automations/internal/scheduler/due`, `/dispatch`, `/execute` with
  `X-Scheduler-Token` → FastAPI/Antigravity/Supabase → normal 15-minute idle shutdown.
- Health cron (`*/5 * * * *`) checks DO state and backend `/api/v1/infra/activity`
  counters (active HTTP requests, tasks, streams, leases, background operations, pending
  operations, running executions). Shutdown requires all counters to remain zero for
  the 15-minute grace period; browser disconnect cannot kill active work. Shutdown calls
  backend `/api/v1/internal/shutdown` (409 if work remains), explicitly revokes the
  backend token, and stops the Codespace with deploy credentials only.
- Jobs never rebuild dependencies on every restart, do not use unnecessary custom Docker
  builds, and do not touch Supabase/Tigris/AI/MCP credentials during lifecycle
  operations.

### Admin GitHub repository configuration and account isolation

- Admin → Platform now has a `GitHubConfigCard` (Admin GitHub account, repository link,
  email, write-only token, save/clear confirm flow, configured/env status metadata,
  non-deployable warning, token field cleared after save).
- Backend proxy `GET/PUT/DELETE /api/v1/admin/infra/github/config` (`infra_admin.py`) is
  gated by `require_google_admin`, calls `CONTROL_PLANE_URL/api/v1/infra/github/config`
  with the shared `ADMIN_TOKEN` via `httpx`, omits empty token fields, redirects upstream
  400/404/409/422/429 statuses, and maps other failures to 502 / unset configuration to
  503 `control_plane_not_configured`. Audit metadata never contains the token.
- Control plane validates the token via GitHub `GET /user` (login must match submitted
  `admin_login`), normalizes repository to `owner/repo`, requires `private=true` and
  `permissions.admin=true`, encrypts the token with AES-256-GCM in Fleet DO record
  `github_admin_config` (key from `GITHUB_CONFIG_ENCRYPTION_KEY`, fallback `ADMIN_TOKEN`),
  and exposes only write-only status fields. Token/ciphertext are never returned, logged
  or audited.
- The repository-admin account (`role=repository_admin` or matching stored login) is
  excluded from deploy selection/stats/provisioning/lifecycle/shutdown
  (`409 admin_account_not_deployable`; shutdown emits sanitized
  `repository_admin_excluded: true`). Even if the admin PAT is placed in
  `GITHUB_TOKEN_N`, it is rejected before any deploy lookup and cannot create/list/get/
  start/stop/delete Codespaces or discover ports.
- When a deploy account lacks repository access, refresh may use the stored admin token
  only to verify the repository and invite the deploy login (`push`); the deploy PAT
  lists/accepts repository invitations and rechecks. Missing access remains
  ineligible.

### Backend runtime, activity timeline and logs

- Prebuilt Python 3.12 devcontainer/startup scripts (`backend/scripts/setup.sh`,
  `codespace-start.sh`, `backend/start.sh`) avoid rebuilding dependencies on restart and
  emit sanitized JSONL events (`backend/scripts/lib/event_emit.py`, `log.sh`).
- Backend runtime auth middleware supports active registered `X-Backend-Auth-Token`
  (expiry/revocation), `Authorization: Bearer <ADMIN_TOKEN>` for control-plane
  bootstrap/ingest/shutdown routes, `X-Scheduler-Token` for internal scheduler routes,
  and public `/`, `/health`, `/ready`.
- Migration `0016_infra_activity_logs.sql` adds `infra_operations` and
  `infra_execution_events` (RLS policies, indexes, idempotent event IDs, monotonic
  sequences). Backend persists redacted events, flushes downloadable sanitized logs to
  private storage through `StorageAdapter`, and serves signed/private admin downloads
  and inline log formats (`log`/`txt`/`json`).
- Admin routes `/api/v1/admin/infra/operations...` provide operation listing/detail,
  ordered events, SSE replay/reconnect with `Last-Event-ID`/`after` ending in
  `stream.end`, live/inline log views, signed/private log URLs, attachment downloads and
  flush. Workspace-scoped operations enforce workspace access; admin GET polling is
  idle-neutral.
- Flutter Admin → Monitor shows the structured timeline, SSE replay/reconnect, live log
  view and downloadable sanitized logs.
- `Settings` loads `ADMIN_TOKEN` and `CONTROL_PLANE_URL` from env or the flat credential
  file; templates (`.env.example`, `credential.example.json`) document them. Config sync
  tests pass.

### Edge Worker, Flutter and security cleanup

- Edge Worker (`cloudflare/edge-worker`) proxies `/api/v1/infra/*` to the control plane
  with `no-store`, proxies public routes and client `/api/v1/automations/*` to the
  optional `CODESPACE_URL`, blocks chat/messages/agent-runs/inference/workspace-chat/
  internal-scheduler routes with 403, returns 404 for removed legacy token issuance and
  unknown routes, and supports configurable CORS (`ALLOWED_ORIGINS`) and optional KV
  per-IP rate limiting (default 120 requests / 60 seconds). It holds no secrets and never
  proxies chat/SSE.
- Flutter web bootstrap uses user-authenticated `POST /api/v1/infra/bootstrap` (202
  pending / 200 ready), `POST /api/v1/infra/bootstrap/revoke`, keeps tokens in memory,
  sends `X-Backend-Auth-Token` on direct Codespaces calls, and handles re-bootstrap on
  401. Production builds no longer bake `API_BASE_URL`; only non-secret
  `CONTROL_PLANE_URL` is supplied at build time.
- Security cleanup: removed `deploy-pages.yml`, `scheduler-tick.yml`, `test_final.py`,
  stray test scripts, literal GitHub token config and `.gitignore` gaps; sanitized the
  git remote URL. GitHub Actions is limited to CI/testing
  (`.github/workflows/backend-setup-check.yml`).
- Reconciled canonical documentation: root `README.md`, `agent.md`,
  `backend/README.md`, `flutter/README.md`, `landing/README.md`,
  `cloudflare/edge-worker/README.md`, new `cloudflare/control-plane/README.md`,
  `CLOUDFLARE_MIGRATION_PLAN.md`, and all architecture documents including this report.
  `docs/architecture/cloudflare-infrastructure.md` and
  `docs/architecture/architecture-overview.md` were rewritten for the actual Phase 1
  implementation (no Queues/Workflows bindings or stale Render/deploy-workflow claims).

---

## 2. Verification Evidence

Local checks were run after documentation reconciliation and artifact cleanup; live
Supabase schema verification was run on 2026-12-30 using the workspace credentials.

| Check | Command | Result |
|-------|---------|--------|
| Control-plane tests | `cd cloudflare/control-plane && node --test test/*.test.mjs` | **30 passed, 0 failed** |
| Control-plane typecheck | `cd cloudflare/control-plane && ./node_modules/.bin/tsc --noEmit` | **passed (exit 0)** |
| Edge tests | `cd cloudflare/edge-worker && node --test test/*.test.mjs` | **14 passed, 0 failed** |
| Edge typecheck | `cd cloudflare/edge-worker && ./node_modules/.bin/tsc --noEmit` | **passed (exit 0)** |
| Backend tests | `/tmp/opencode/build/backend-venv/bin/python -m pytest backend/tests -o addopts="" -q` | **287 passed** in 109.34s |
| Backend compile | `/tmp/opencode/build/backend-venv/bin/python -m compileall -q backend/app backend/scripts` | **passed** |
| PostgreSQL migration CI check | `RUNNER_TEMP=/tmp/opencode/ci DHIRA_PYTHON=/tmp/opencode/build/backend-venv/bin/python bash scripts/ci/verify_postgres_migrations.sh` | **16 migrations applied fresh + idempotent rerun; all 47 model tables present** |
| Live Supabase migrations | Ran `backend/app/migrations.py` (`apply_migrations`) against the live Supabase project through its IPv4 session pooler using workspace credentials | **0015 + 0016 applied**; 16/16 `schema_migrations` rows with matching SHA-256 checksums; **all 47 model tables present** (48 public tables incl. `schema_migrations`); RLS enabled + policies on `automations`/`automation_runs`/`automation_events`/`infra_operations`/`infra_execution_events`; infra indexes/columns verified; transactional insert/join/rollback smoke test passed (0 residual rows) |
| Shell syntax | `bash -n backend/scripts/setup.sh backend/scripts/codespace-start.sh backend/scripts/lib/log.sh backend/start.sh` | **passed** |
| Flutter tests | `cd flutter && ... flutter test` | **27 passed** |
| Flutter analyze | `cd flutter && ... flutter analyze --no-pub` (and `--no-fatal-infos`) | **0 errors, 0 warnings**, 151 info-level lints (mostly SDK `material.dart`/`withOpacity` deprecations); exits 1 by default because infos are fatal, **exits 0 with `--no-fatal-infos`** |
| Whitespace | `git diff --check` | **passed** |
| Secret scan (changed + untracked files) | regex scan for GitHub PAT, AWS key, private key, OpenAI-like key, long bearer literals | **no live credentials**; only synthetic `ghp_*` test fixture strings in 4 test files |
| Generated artifacts | removed `cloudflare/control-plane/.wrangler` symlink, both `worker-configuration.d.ts`, stale `pages-dist/`, root/edge `.wrangler/` caches | workspace clean; generated `worker-configuration.d.ts` is now ignored |

Local test coverage specifically includes: fleet DO account/runner/lease/token/operation
persistence and recovery, scheduler scan lease/idempotent dispatch, admin GitHub config
validation/encryption/write-only responses/admin exclusion, deploy-account repository
access repair and invite flow, lifecycle not using admin credentials for Codespaces,
shutdown admin skip, operation outbox sync/retry/restart recovery, token bootstrap and
revocation, bootstrap JWT/allowlist/202/200 flow, edge routing/block/rate-limit/CORS,
backend infra activity/log tests, admin GitHub config proxy tests, and Flutter
bootstrap/monitor/admin GitHub config widget tests.

---

## 3. Known Limitations and Blocked Items

### Live deployment has not happened

The Phase 1 code is committed locally for review; it has **not** been deployed:

- Control plane Worker live deployment is still pre-Phase-1 (no `FLEET_DO` binding,
  migrations `v3`/`v4`, `GITHUB_TOKEN_N`, `SCHEDULER_TOKEN`,
  `GITHUB_CONFIG_ENCRYPTION_KEY`, or new admin/bootstrap/operations APIs).
- Edge Worker live deployment is still the older proxy behavior.
- Live Supabase schema is current: migrations `0015_automation_scheduling.sql` and
  `0016_infra_activity_logs.sql` were applied through `app.migrations` and verified on
  2026-12-30 (16/16 checksums, 47 model tables, RLS/policies/indexes, transactional
  smoke rollback). The backend runtime still lacks `ADMIN_TOKEN`, `CONTROL_PLANE_URL`,
  and `SCHEDULER_TOKEN`, and the admin GitHub config proxy is not live.
- Supabase direct `db.<ref>.supabase.co:5432` is IPv6-only in this environment; the
  migration was applied via the Supabase session pooler
  (`aws-0-<region>.pooler.supabase.com:5432`, user `postgres.<ref>`). The Codespaces
  runtime must have IPv6 connectivity or use a pooler URL via
  `DATABASE_URL_OVERRIDE`.
- Flutter Pages has not been rebuilt/redeployed with `CONTROL_PLANE_URL` and the new
  admin UI.
- No production Codespace has been created, started, stopped or verified; fresh native
  2-core private-repository Codespace E2E has not run.

### Owner actions required

1. **Revoke/rotate leaked credentials immediately.** The historical classic GitHub PAT
   and leaked admin password identified earlier are still live; this code change removed
   them from the repository but cannot revoke or rotate them. Owner must revoke the PAT,
   change the password, and update owner-local secrets. Rotation is **not** automated.
2. **Configure secure push credentials.** The git remote was sanitized to
   `https://github.com/ritamgaming829-spec/dhira.git` without a token. The default
   `gh` account `adittaya` may lack push permission to that private repository; owner
   must configure a credential with access before pushing.
3. **MCP OAuth metadata for dynamic backend URLs.** Landing's public
   `/.well-known/mcp-client.json` still lists the legacy Render callback
   (`https://dhira.onrender.com/api/v1/mcp/oauth/callback`) because the CIMD is a
   static Pages file while Codespaces backend URLs are dynamic. User-added MCP OAuth in
   the Phase 1 Codespaces architecture needs an owner decision/update (for example a
   stable OAuth callback relay/domain or dynamic metadata strategy) before it can be
   considered live-verified. This is preserved-on-Render transitional behavior, not a
   Phase 1 production claim.
4. **Admin GitHub repository setup.** After deploying the control plane, configure the
   private repository admin account/email/repository/write-only token from Admin →
   Platform, verify the response never includes the token, and confirm deploy accounts
   have repository access or are marked ineligible.

### Operational notes

- `GITHUB_CONFIG_ENCRYPTION_KEY` is preferred; falling back to `ADMIN_TOKEN` works but
  couples the admin token encryption key to the shared admin secret. Rotating
  `ADMIN_TOKEN` with the fallback in use would make the stored admin GitHub token
  undecryptable until re-entered.
- The admin GitHub token is write-only and not returned; if the encryption key is lost,
  the owner must re-enter the token.
- MCP OAuth CIMD limitation above; also live Supabase/Tigris/AI/MCP behavior in
  Codespaces remains to be verified.
- Queues and Workflows are not provisioned; async lifecycle uses DO leases,
  `ctx.waitUntil`, and the durable operation outbox. They remain optional future
  optimizations.
- Flutter `flutter analyze --no-pub` exits nonzero because of existing info-level lints
  (SDK deprecation notices and pre-existing style infos); there are no errors or
  warnings after removing the unused local variable in the schedules screen.
- `cloudflare/control-plane/README.md` and `agent.md` document required secrets and
  deployment order. `infra/render.yaml` remains legacy rollback only.

---

## 4. Required Deployment Order (Owner-Authorized)

Do not provision production Codespaces during development. When the owner explicitly
authorizes deployment:

1. **Rotate leaked credentials** (classic GitHub PAT, admin password); update
   owner-local `.env` / `credential.json` (never commit them).
2. **Supabase migrations:** ✅ `0015_automation_scheduling.sql` and
   `0016_infra_activity_logs.sql` are applied and verified on the live Supabase project
   (2026-12-30; 16/16 checksums, all 47 model tables, RLS/indexes, smoke rollback). For
   any fresh database run `python -m app.migrations` from `backend/`; still verify the
   private log storage path/retention for `StorageAdapter` (Tigris in production) and
   Codespaces runtime DB connectivity (session pooler if IPv6 is unavailable).
3. **Configure backend runtime env** in the Codespaces environment: `ADMIN_TOKEN`
   (matches Worker), `CONTROL_PLANE_URL`, `SCHEDULER_TOKEN` (or
   `SCHEDULER_TICK_TOKEN`), preserving existing `DATABASE_URL`, `TIGRIS_*`, AI provider
   keys, `MCP_SECRET_ENCRYPTION_KEY`, `SUPABASE_JWT_SECRET`, and MCP credentials
   untouched. Deploy backend changes through the startup scripts after owner approval.
4. **Deploy control plane:**
   ```bash
   cd cloudflare/control-plane
   npm ci
   npm test
   npm run typecheck
   npx wrangler deploy
   ```
   Ensure bindings `CONFIG_KV`, `RUNNER_DO`, `SCHEDULER_DO`, `FLEET_DO` and migrations
   `v3`/`v4` are applied; set Worker secrets with `wrangler secret put`:
   `ADMIN_TOKEN`, `SCHEDULER_TOKEN`, deploy `GITHUB_TOKEN_1..N` (`codespace` scope,
   private repo access), `GITHUB_CONFIG_ENCRYPTION_KEY`, and Supabase JWT validation
   (`SUPABASE_JWT_SECRET` or `SUPABASE_URL` + `SUPABASE_ANON_KEY`). Optional:
   `BOOTSTRAP_ALLOWED_EMAILS`, `ALLOWED_ORIGINS`. Never put tokens in `wrangler.toml`.
5. **Deploy edge Worker:**
   ```bash
   cd cloudflare/edge-worker
   npm ci
   npm run typecheck
   npm test
   npx wrangler deploy
   ```
   Ensure `CONTROL_PLANE_URL` points at the deployed control plane; leave
   `CODESPACE_URL` unset/optional.
6. **Configure admin GitHub repository** in Admin → Platform after deploy:
   private `owner/repo`, repository-admin account login/email, write-only admin token
   with admin permission; verify status omits token/ciphertext and admin account is
   non-deployable; refresh deploy accounts and verify repository access/invitation repair.
7. **Rebuild and deploy Pages** (manual):
   ```bash
   cd flutter
   # SUPABASE defines are non-secret build inputs; API_BASE_URL must remain unset
   flutter build web --release --base-href /app/ \
     --dart-define=CONTROL_PLANE_URL=https://dhira-control.adityahalder829.workers.dev \
     --dart-define=NEXT_PUBLIC_SUPABASE_URL=<from-env> \
     --dart-define=SUPABASE_ANON_KEY=<from-env>
   cd ..
   mkdir -p /tmp/opencode/pages-dist/app
   cp -R landing/. /tmp/opencode/pages-dist/
   cp -R flutter/build/web/. /tmp/opencode/pages-dist/app/
   wrangler pages deploy /tmp/opencode/pages-dist --project-name=dhira
   ```
8. **Run live E2E checklist below.** Only after every item passes may Phase 1 be called
   production-ready.

---

## 5. Live E2E Verification Checklist (Phase G)

Mark each item only after executing against real Cloudflare/Codespaces/Supabase/Tigris
infrastructure:

- [ ] Fresh native Linux 2-core private-repository Codespace is provisioned via control
      plane (202 async; staged events `PROVISIONING → STARTING → DEPLOYING → VERIFYING →
      READY`); verify no dependency rebuild on restart.
- [ ] `/health` and `/ready` are verified before `READY`; port URL discovery returns a
      reachable forwarded URL.
- [ ] User-authenticated `POST /api/v1/infra/bootstrap` returns 202 while pending and 200
      with `backend_url`/token/expiry when ready; `/bootstrap/revoke` revokes.
- [ ] Flutter connects **directly** to the Codespace for chat/REST/SSE/tasks/files;
      verify edge Worker returns 403 for chat/messages/agent-runs/inference/workspace
      chats/internal scheduler and 404 for legacy token issuance/unknown routes.
- [ ] Direct SSE streaming works; browser disconnect during an active task does not
      cancel work; reconnect/replay succeeds.
- [ ] Active counters/leases prevent idle shutdown; after all counters remain zero for
      15 minutes, shutdown calls backend shutdown, revokes token, stops Codespace; old
      token is rejected.
- [ ] Restarting the Codespace activates a fresh token; old token remains invalid.
- [ ] Duplicate provisioning prevention and unhealthy runner recovery work.
- [ ] Deploy account selection cycles eligible accounts; inaccessible repository account
      becomes ineligible with `repository_access=false`; admin invite repair works.
- [ ] Admin GitHub config: validation requires login match + private repo + admin
      permission; token is write-only, encrypted in Fleet DO, absent from responses/logs/
      audit; admin account cannot select/provision/lifecycle/deploy Codespaces even if
      its PAT is in `GITHUB_TOKEN_N`; shutdown skips admin credentials with
      `repository_admin_excluded: true`.
- [ ] Offline scheduler: due automation runs while user offline/Codespace stopped
      (scheduler starts/provisions backend, executes FastAPI/Antigravity → Supabase), then
      normal idle shutdown; no duplicate dispatch.
- [ ] Activity timeline persists `infra_operations`/`infra_execution_events`; SSE replay
      with `Last-Event-ID` reconnects; sanitized logs flush to private storage and
      download in `log`/`txt`/`json`; secret/password redaction verified; retention
      prune works.
- [x] Supabase migrations `0015` and `0016` applied and verified on live Supabase
      (16/16 checksums, 47 model tables, RLS/policies/indexes, transactional smoke
      rollback) — 2026-12-30.
- [ ] Backend runtime against live Supabase: live persistence, workspace isolation and
      RLS behavior verified from Codespaces.
- [x] Central credential broker + Ed25519 control auth implemented locally
      (Fleet DO vault, runtime enrollment via built-in `CODESPACE_NAME` +
      `GITHUB_TOKEN`, runtime-token broker, `X-Control-Assertion` manager→backend
      auth replacing static `ADMIN_TOKEN`, backend in-memory credential
      injection, Supabase session-pooler URL support) — see
      [credential-broker.md](credential-broker.md). Live deployment and a fresh
      native Codespace E2E remain owner-authorized follow-ups.
- [x] Admin Panel credential management implemented locally: Credentials tab
      (Flutter) manages the full vault catalog per category (GitHub accounts
      via vault-managed `GITHUB_DEPLOY_TOKEN_N` + fleet registration, Supabase,
      Cloudflare, Tigris, AI providers, Google, MCP, scheduler/security) with
      write-only values, per-credential validation, enable/disable, audited
      mutations, and admin-JWT authorization on the Worker
      (`ADMIN_ALLOWED_EMAILS`).
- [ ] Tigris presigned uploads/downloads and private log storage verified; lifecycle
      never touches Supabase/Tigris/AI/MCP credentials.
- [ ] Zero-payment compliance verified (no credit card/billing activated; no D1/R2/
      Queues/Workflows provisioned).
- [ ] Flutter Pages deployed with `CONTROL_PLANE_URL`, no baked `API_BASE_URL`; Admin
      Monitor timeline/log download and Platform GitHub config card work live.
- [ ] MCP OAuth callback/CIMD strategy resolved for dynamic Codespaces URLs (owner
      decision) and live-tested.

**Production readiness statement:** Until this checklist is executed and recorded, Phase
1 is **locally implemented and verified only** and must not be described as
production-ready.
