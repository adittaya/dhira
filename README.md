# DHIRA

DHIRA is a multi-workspace AI-agent platform with one all-in-one chat, agents, versioned artifacts and comments, skills, custom MCP servers, connectors, Google Drive knowledge, approvals, usage/audit views, scheduled tasks, and Google-allowlisted admin controls.

## Live deployment

Transitional live deployment (pre-Phase-1):

- App: https://dhira.pages.dev/app/
- Legacy Render API: https://dhira.onrender.com
- OpenAPI: https://dhira.onrender.com/openapi.json
- Last verified live commit: `82a49a7`
- Cloudflare Pages run: `50481844034`
- Flutter bundle: `main.dart.js?v=9b0b50b14729`
- API checks: `/health` 200, `/ready` database ok, `/openapi.json` 97 paths, unauth admin rescan calls 401.

Phase 1 (Cloudflare control plane + GitHub Codespaces runner + direct client-to-Codespace chat/SSE + admin GitHub repository configuration + infrastructure activity/logs) is implemented and locally verified, but has **not** been deployed or proven with a fresh native Codespace E2E. Do not claim production readiness until the live checklist in `docs/architecture/phase-1-completion-report.md` passes.

## Documentation

- `agent.md` — operating manual, setup, security rules, verification and deployment checklist.
- `docs/architecture/` — reconciled architecture, security policy, Codespaces runner, API and Phase 1 completion report.
- `backend/README.md` — FastAPI API, auth, models, MCP, scheduler, infra logs and migration runbook.
- `flutter/README.md` — Flutter client, build, sign-in and navigation conventions.
- `landing/README.md` — static Cloudflare Pages landing layer.
- `DHIRA_BLUEPRINT/` — original specification and UI reference; historical evidence, not a live tracker.

## Local setup

Keep build work and caches under `/tmp/opencode` so the repository stays clean.

```bash
python3 -m venv /tmp/opencode/dhira-venv
/tmp/opencode/dhira-venv/bin/pip install -e './backend[dev]'

cd flutter
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/google/flutter \
PUB_CACHE=/tmp/opencode/pub-cache flutter pub get

cd ../cloudflare/control-plane && npm ci
cd ../edge-worker && npm ci
```

Use `credential.example.json` and `.env.example` as key templates only. Real values belong in owner-local `credential.json`, `.env` or `real.env`; never commit or print them.

## Verification

```bash
/tmp/opencode/dhira-venv/bin/python -m pytest backend/tests -q
/tmp/opencode/dhira-venv/bin/python -m compileall -q backend/app backend/scripts
bash -n backend/scripts/setup.sh backend/scripts/codespace-start.sh backend/scripts/lib/log.sh backend/start.sh
git diff --check

cd cloudflare/control-plane
npm test
npm run typecheck

cd ../edge-worker
npm test
npm run typecheck

cd ../../flutter
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/google/flutter \
PUB_CACHE=/tmp/opencode/pub-cache flutter analyze --no-pub
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0=/google/flutter \
PUB_CACHE=/tmp/opencode/pub-cache flutter test
```

## Architecture

- Flutter web client served at `/app/` by Cloudflare Pages; static landing layer at `/`.
- Edge Worker (`cloudflare/edge-worker`) proxies public routes, client automation CRUD and `/api/v1/infra/*` to the control plane, and blocks chat/SSE/internal scheduler routes. It holds no secrets.
- Control-plane Worker (`cloudflare/control-plane`) owns Codespace fleet lifecycle, repository-admin GitHub config, token bootstrap/revocation, fleet operations, health/idle shutdown and scheduled automation due-work reconciliation. Durable Objects (`CodespaceFleetCoordinator`, `SchedulerCoordinator`, `RunnerCoordinator`) are authoritative; KV is a read-through cache.
- FastAPI backend runs in GitHub Codespaces, verifies short-lived `BACKEND_AUTH_TOKEN` (`X-Backend-Auth-Token`), uses Supabase PostgreSQL + Google-only Supabase auth, keeps Tigris storage keys untouched by lifecycle, and emits/persists sanitized infrastructure activity events and downloadable execution logs.
- Clients chat and stream SSE **directly** to the discovered Codespaces backend; Cloudflare never proxies chat/SSE.
- The admin repository account is configured write-only from Admin → Platform (Admin GitHub account, repository link, email, token). The Worker validates a private repository and admin permission, encrypts the token AES-256-GCM in the Fleet DO, uses it only for repository/account access repair, and excludes that account from deploy selection and lifecycle so it can never create/run/deploy Codespaces. Deploy PATs remain Worker secrets (`GITHUB_TOKEN_N`).
- Scheduled automations run while users are offline/Codespaces are stopped: every-minute control-plane cron acquires the scheduler DO lease, ensures a backend runner, queries due automations, and dispatches/executes via `X-Scheduler-Token` into FastAPI → Supabase, followed by normal idle shutdown.
- Default agent harness is `AntigravityHarness`; `InProcessHarness` is the deterministic fallback used by tests.
- Admin model management supports provider rescans, model rescans and sandbox tool rescans.
- GitHub Actions is limited to CI/testing (`.github/workflows/backend-setup-check.yml`). `infra/render.yaml` is preserved only as legacy rollback until Phase 1 live E2E passes.

Do not deploy unless the owner explicitly asks.
