# Agent.md — Dhira Project

## Current State (last completed work)

### Git / Repository
- Git repo initialized at `/home/limitlessjourney829/dhira` on branch `main`
- Remote: `origin` → `https://github.com/adittaya/dhira.git` (private)
- Initial commit `057ca8b` pushed: `.gitignore` + `environmental-variable/environmental-variable-example/` (`.env.example` files only)
- `agent.md` commit `af6a9d1` pushed
- **Actual variables folder `environmental-variable/environmental-variable/` is gitignored and NOT committed** (contains real `.env` files)
- GitHub CLI (`gh`) is logged in as `adittaya`
- Cloudflare CLI and Tigris CLI are already logged in

### DeepSeek Harness Inspection (reference, cloned to /tmp/opencode/deepseek-harness — TEMP only)
- **Location**: `/tmp/opencode/deepseek-harness` (temporary, NOT the project workspace)
- **Package manager**: pnpm v11.28.5, workspace
- **Runtime**: Node.js `^24.22.3 || >=26.13.1`, ESM (`"type": "module"`), TypeScript
- **Framework**: Cordis (vendored plugin framework) — plugins contribute services, typed events, reversible effects via `ctx.effect()`/`ctx.on()`
- **Entry point**: `apps/cli/src/bin.ts` → `runCli()` → `loadLayeredEnv('dsh')` → `runProfile()` (profile-boot.ts) → `boot()` mounts Cordis tree
- **Apps**: `cli` (dsh bin), `web` (Vite frontend), `desktop` (Electron), `desktop-host`, `desktop-publisher`, `plugin-market-generator`
- **Key packages** (under `packages/`):
  - `host/webserver` — HTTP/HTTPS server, route registration (`register`, `registerFallback`, `registerUpgrade`), auth policies (`anonymous`/`required`/`deny`), `webserver/request` waterfall event, `webserver/authorize` bail event
  - `storage` — Storage hub (`ctx.storage`), `BackendRegistry` (named backends), `StorageForms` (data forms), SQLite/JSON backends
  - `credentials` — `CredentialRef` (env var name), `CredentialKey` (scope/id), `CredentialProvider` abstract class, `credentials/reference-updated` event
  - `account/deepseek-auth` — Auth sources/connections, `DeepSeekAuth` service, `deepseek-auth/sources-changed` event
  - `session` — `SessionEvent` append-only log, `job/registered`, `job/settled` events
  - `jobs` — `JobRegistry` abstract class (`ctx.jobs`), job lifecycle, output rings
  - `llm` — LLM adapter seam (`ctx.llm`)
  - `boot/app-boot` — Profile boot, `loadLayeredEnv`, Cordis Loader, config schema, `app-boot/config-reload` event
- **Config**: `cordis.yml` profiles, bundles, patches, layered env loading via `loadLayeredEnv('dsh')`
- **No `.env.example` files found** — env loaded from `.env` via layered env
- **Plugin pattern**: Services extend `Service` class, declare `ctx` key via declaration merging, use `ctx.effect()`/`ctx.on()` for registrations, every registration has a disposer

## Project Structure (workspace: /home/limitlessjourney829/dhira)

```
dhira/
├── agent.md                                  <-- this file (keep updated — single source of truth)
├── .gitignore                                <-- ignores environmental-variable/environmental-variable/
├── environmental-variable/
│   ├── environmental-variable/               <-- ACTUAL .env files (GITIGNORED, never commit)
│   └── environmental-variable-example/       <-- .env.example files (committed)
└── [Dhira source code to be added here]      <-- TypeScript/Node.js extending DeepSeek Harness patterns
```

## Rules (strict)

1. **Cloudflare CLI** — `wrangler` for Cloudflare work. Google OAuth only. `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET` NEVER in Render or Codespaces.
2. **Tigris CLI** — storage provider. Already logged in. Direct browser-to-Tigris via presigned URLs preferred.
3. **Home disk space limited** — ALL builds, tests, artifacts in temp dir (`/tmp/opencode/...` or `mktemp -d`). Never build in home/workspace disk.
4. **Actual variables never commit** — `environmental-variable/environmental-variable/` stays gitignored. Only `.env.example` committed.
5. **Update agent.md** — whenever work progresses, update this file so it can continue from exactly where it stopped.
6. **No Python backend** — TypeScript/Node.js only, extending DeepSeek Harness patterns.
7. **Preserve existing Harness architecture** — Cordis plugin system, `ctx.effect()`/`ctx.on()`, declaration merging, Service base class.
8. **Never commit real tokens or secrets** — `.env.example` with placeholders only.
9. **Supabase is central coordination DB** — worker registry, task queue, health, URLs, auth.
10. **Render is central controller + fallback backend** — manages Codespace fleet via GitHub API tokens.

## Environment Variable Structure

### Shared backend configuration (Render + Codespaces)
```
SUPABASE_URL
SUPABASE_ANON_KEY
SUPABASE_SERVICE_ROLE_KEY          (server-side only)
TIGRIS_ENDPOINT
TIGRIS_ACCESS_KEY_ID
TIGRIS_SECRET_ACCESS_KEY
TIGRIS_BUCKET
APP_ENV=production
PORT=3000
WORKER_ID
ENVIRONMENT_TYPE=render|codespace
RUNNING_COMMIT_SHA
```

### Render-only GitHub management (NEVER in Codespaces)
```
GITHUB_ADMIN_TOKEN
GITHUB_REPOSITORY_URL
GITHUB_REPOSITORY_OWNER=adittaya
GITHUB_REPOSITORY_NAME=dhira
GITHUB_CODESPACE_TOKEN_1
GITHUB_CODESPACE_TOKEN_2
...
GITHUB_CODESPACE_TOKEN_N
CODESPACE_1_GITHUB_TOKEN
CODESPACE_1_URL
CODESPACE_2_GITHUB_TOKEN
CODESPACE_2_URL
...
```

### Codespace configuration
```
# Shared runtime config (from above)
# WORKER_ID, ENVIRONMENT_TYPE=codespace, RUNNING_COMMIT_SHA, SUPABASE_*, TIGRIS_*
GITHUB_TOKEN                         (Codespace built-in, sufficient for repo access)
REGISTRATION_URL                     (Render health/registration endpoint)
```

### Google OAuth (Cloudflare ONLY — NEVER in Render or Codespaces)
```
GOOGLE_CLIENT_ID
GOOGLE_CLIENT_SECRET
```

## How to Continue From Here

- `git status` — check working tree
- `git log --oneline -5` — see recent commits
- `gh auth status` — confirm GitHub login
- `wrangler --version` / `tigris --version` — confirm CLIs available
- For builds/tests: `TMPDIR=$(mktemp -d)`, run inside it, clean up after
- DeepSeek Harness reference (read-only, temp): `/tmp/opencode/deepseek-harness`

## Dhira Architecture Plan (Stage 2 — complete)

### Core Design
Extend DeepSeek Harness Cordis plugin system with Dhira-specific plugins. Render and Codespaces run the **same** backend code. Render manages the Codespace fleet via individual GitHub account tokens. Supabase is the central worker registry. Tigris handles object storage via presigned URLs.

### Plugins to Create (under packages/dhira-* or apps/dhira-*)

| Plugin | Purpose | Cordis ctx key |
|--------|---------|----------------|
| `dhira-worker-registry` | Supabase-backed worker registry (URLs, health, heartbeats, commit SHA) | `ctx.workerRegistry` |
| `dhira-codespace-manager` | GitHub Codespace lifecycle (start, monitor, URL registration) | `ctx.codespaceManager` |
| `dhira-health-monitor` | Health endpoint, heartbeat, version comparison | `ctx.healthMonitor` |
| `dhira-traffic-router` | Traffic routing/failover between Render and Codespaces | `ctx.trafficRouter` |
| `dhira-tigris-storage` | Tigris object storage integration, presigned URLs | `ctx.tigrisStorage` |
| `dhira-supabase-auth` | Supabase session/token validation | `ctx.supabaseAuth` |

### API Endpoints
- `GET /health` — worker status, ID, env type, commit SHA, readiness
- `POST /worker/register` — Codespace self-registration (URL, token, commit SHA)
- `POST /worker/heartbeat` — periodic heartbeat from worker
- `GET /worker/list` — Render: list healthy workers
- `POST /task` — submit task to queue
- `GET /task/:id` — task status

### Supabase Schema (planned)
- `workers` — id, github_account, codespace_id, current_url, status, last_heartbeat, last_health_check, running_commit_sha, environment_type, created_at
- `worker_leases` — worker_id, task_id, leased_at, expires_at
- `tasks` — id, payload, status, assigned_worker, retry_count, created_at, settled_at
- `github_accounts` — id, token_ref, account_type (admin|codespace), codespace_ids
- `repo_versions` — latest_commit_sha, render_commit_sha, updated_at

### Implementation Stages
- **Stage 1 — Inspect** ✅ (complete: DeepSeek Harness inspected)
- **Stage 2 — Architecture plan** ✅ (complete: above)
- **Stage 3 — Implement** — create Cordis plugins, endpoints, Supabase client, Tigris client
- **Stage 4 — Configuration** — `.env.example` files, Render render.yaml, Codespace devcontainer/startup
- **Stage 5 — Testing** — build/test in temp dir, health checks, registration, failover
- **Stage 6 — Documentation** — env vars, permissions, deployment, troubleshooting

### File Conventions (following DeepSeek Harness)
- ESM everywhere (`"type": "module"`)
- Services extend `Service` from `@deepseek-ai/cordis`
- Declaration merging for `Context` and `Events`
- `ctx.effect()` / `ctx.on()` for registrations, return disposers
- Typed events with `@mode` and `@param` JSDoc
- Branded IDs via `@deepseek-ai/dsh-brand`
- `HarnessError` from `@deepseek-ai/dsh-error` for typed errors
- Structured logging via `ctx.logger`
- No `any` without explanation; `strict: true` TypeScript

## Next Immediate Steps
1. Create package structure under `packages/dhira-*` or `apps/dhira-*`
2. Implement `dhira-worker-registry` (Supabase client + worker CRUD)
3. Implement `dhira-health-monitor` (health endpoint + heartbeat)
4. Implement `dhira-codespace-manager` (GitHub API client)
5. Implement `dhira-tigris-storage` (Tigris client + presigned URLs)
6. Implement `dhira-traffic-router` (routing logic)
7. Create `.env.example` files
8. Create `render.yaml` and Codespace startup config
9. Build and test in temp directory
10. Commit and push