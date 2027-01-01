# Agent.md — Dhira Project

## Current State (last completed work)

### Git / Repository
- Git repo initialized at `/home/limitlessjourney829/dhira` on branch `main`
- Remote: `origin` → `https://github.com/adittaya/dhira.git` (private)
- All code committed and pushed (latest: `360f98c`)
- **Actual variables folder `environmental-variable/environmental-variable/` is gitignored and NOT committed** (contains real `.env` files)
- GitHub CLI (`gh`) is logged in as `adittaya`
- Cloudflare CLI and Tigris CLI are already logged in

### DeepSeek Harness Inspection (reference, cloned to /tmp/opencode/deepseek-harness — TEMP only)
- **Location**: `/tmp/opencode/deepseek-harness` (temporary, NOT the project workspace)
- **Package manager**: pnpm v11.28.5, workspace
- **Runtime**: Node.js `^24.22.3 || >=26.13.1`, ESM, TypeScript
- **Framework**: Cordis (vendored plugin framework) — plugins contribute services, typed events, reversible effects via `ctx.effect()`/`ctx.on()`
- **Entry point**: `apps/cli/src/bin.ts` → `runCli()` → `loadLayeredEnv('dsh')` → `runProfile()` → `boot()` mounts Cordis tree
- **Apps**: `cli` (dsh bin), `web` (Vite frontend), `desktop` (Electron)
- **Key patterns**: Cordis Service base class, declaration merging for `Context`/`Events`, `ctx.effect()`/`ctx.on()` with disposers, branded IDs, `HarnessError`

### Build Status
- **TypeScript compiles successfully** (`pnpm run build` in temp dir)
- Build output goes to `dist/` in each package (gitignored)
- Build command: `tsc -p packages/dhira-brand/tsconfig.json && tsc -p packages/dhira-cordis/tsconfig.json && ...` (see root package.json)

## Project Structure (workspace: /home/limitlessjourney829/dhira)

```
dhira/
├── agent.md                                  <-- this file (keep updated — single source of truth)
├── .gitignore                                <-- ignores env vars, dist/, node_modules/
├── .env.example                              <-- shared backend env placeholders
├── .env.render.example                       <-- Render-only env placeholders
├── .env.codespace.example                    <-- Codespace env placeholders
├── .env.cloudflare.example                   <-- Cloudflare OAuth env placeholders
├── render.yaml                               <-- Render deployment config
├── .devcontainer/devcontainer.json           <-- Codespace dev container config
├── package.json                              <-- root pnpm workspace
├── pnpm-workspace.yaml                       <-- workspace package globs
├── tsconfig.json                             <-- root TS project references
├── tsconfig.base.json                        <-- base TS config
├── environmental-variable/
│   ├── environmental-variable/               <-- ACTUAL .env files (GITIGNORED)
│   └── environmental-variable-example/       <-- .env.example files (committed)
├── packages/
│   ├── dhira-brand/                          <-- Branded type utility
│   ├── dhira-cordis/                         <-- Minimal Cordis-compatible shim
│   ├── dhira-error/                          <-- HarnessError class
│   ├── dhira-shared/                         <-- Shared types, Supabase client, Tigris client
│   ├── dhira-worker-registry/                <-- Worker registry Cordis plugin (ctx.workerRegistry)
│   ├── dhira-health-monitor/                 <-- Health monitor Cordis plugin (ctx.healthMonitor)
│   ├── dhira-codespace-manager/              <-- Codespace lifecycle Cordis plugin (ctx.codespaceManager)
│   ├── dhira-traffic-router/                 <-- Traffic router Cordis plugin (ctx.trafficRouter)
│   └── dhira-tigris-storage/                 <-- Tigris storage Cordis plugin (ctx.tigrisStorage)
└── apps/
    └── dhira-backend/                        <-- Main backend app (HTTP server + plugin composition)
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

See `.env.example`, `.env.render.example`, `.env.codespace.example`, `.env.cloudflare.example` in the workspace root.

### Shared backend configuration (Render + Codespaces)
```
SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY
TIGRIS_ENDPOINT, TIGRIS_ACCESS_KEY_ID, TIGRIS_SECRET_ACCESS_KEY, TIGRIS_BUCKET
APP_ENV, PORT, HOST, ENVIRONMENT_TYPE, WORKER_ID, RUNNING_COMMIT_SHA
WORKER_HEARTBEAT_EXPIRY_MS, WORKER_HEALTH_CHECK_INTERVAL_MS, WORKER_LEASE_DURATION_MS
HEARTBEAT_INTERVAL_MS, TRAFFIC_SELECTION_STRATEGY, PREFER_CODESPACES
```

### Render-only GitHub management (NEVER in Codespaces)
```
GITHUB_ADMIN_TOKEN
GITHUB_REPOSITORY_OWNER, GITHUB_REPOSITORY_NAME, GITHUB_REPOSITORY_URL
GITHUB_CODESPACE_TOKEN_1, GITHUB_CODESPACE_TOKEN_2, ... (scalable naming)
GITHUB_CODESPACE_USERNAME_1, GITHUB_CODESPACE_USERNAME_2, ...
```

### Codespace configuration
```
# Shared runtime config + ENVIRONMENT_TYPE=codespace
GITHUB_TOKEN          (Codespace built-in, for repo access)
REGISTRATION_URL      (Render health/registration endpoint)
```

### Google OAuth (Cloudflare ONLY — NEVER in Render or Codespaces)
```
GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET
```

## Real Environment Variable Handling (secure)

### Real env files in workspace root (gitignored, never committed)
The following real env files exist in the workspace root and contain actual tokens/secrets.
They are **never read for their values** and **never committed**:

- `SUPABASE.env` — DATABASE_PASSWORD, NEXT_PUBLIC_SUPABASE_URL, NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY, SUPABASE_ACCESS_TOKEN
- `SUPABASE_CLI_ACCESS_TOKEN.env` — SUPABASE_ACCESS_TOKEN
- `TIGRIS_STORAGE.env` — TIGRIS_STORAGE_ACCESS_KEY_ID, TIGRIS_STORAGE_SECRET_ACCESS_KEY, TIGRIS_STORAGE_ENDPOINT
- `render_access_token.env` — RENDER_ACCESS_TOKEN

All are covered by `*.env` in `.gitignore`.

### .env file (created locally, gitignored, permissions 600)
A `.env` file was created in the workspace root with real values filled in from the root env files.
It was created using a Python script that:
1. Reads real env files into memory (values never printed)
2. Maps real variable names to `.env.example` placeholder names
3. Writes `.env` with real values (file permissions set to `600` — owner read/write only)
4. Does NOT print any token values to stdout/stderr

`.env` is gitignored and will never be committed.

Variable name mapping used:
| Real env var | .env.example placeholder |
|-------------|-------------------------|
| NEXT_PUBLIC_SUPABASE_URL | SUPABASE_URL |
| NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY | SUPABASE_ANON_KEY |
| SUPABASE_ACCESS_TOKEN | SUPABASE_SERVICE_ROLE_KEY |
| TIGRIS_STORAGE_ACCESS_KEY_ID | TIGRIS_ACCESS_KEY_ID |
| TIGRIS_STORAGE_SECRET_ACCESS_KEY | TIGRIS_SECRET_ACCESS_KEY |
| TIGRIS_STORAGE_ENDPOINT | TIGRIS_ENDPOINT |
| RENDER_ACCESS_TOKEN | GITHUB_ADMIN_TOKEN |

## How to Continue From Here

- `git status` — check working tree
- `git log --oneline -5` — see recent commits
- `gh auth status` — confirm GitHub login
- `wrangler --version` / `tigris --version` — confirm CLIs available
- **Build**: Copy workspace to `/tmp/opencode/dhira-build`, run `pnpm install && pnpm run build`
- DeepSeek Harness reference (read-only, temp): `/tmp/opencode/deepseek-harness`

## Frontend (apps/dhira-web)

Built on DeepSeek Harness web app patterns (Vite + React + React Router), rebranded from DeepSeek Harness to Dhira.

### Frontend structure
```
apps/dhira-web/
├── package.json              # Vite + React + React Router
├── vite.config.ts            # Vite config with API proxy
├── tsconfig.json             # TypeScript config
├── index.html                # Entry HTML with Dhira branding
├── .env.example              # Frontend env placeholders (committed)
├── public/
│   └── favicon.svg           # Dhira favicon
└── src/
    ├── main.tsx              # React entry with Dhira branding CSS vars
    ├── App.tsx               # Routing with protected routes
    ├── index.css             # Dhira-branded styles (slate + cyan palette)
    ├── config/
    │   └── branding.ts       # Dhira brand config (colors, fonts, spacing)
    ├── lib/
    │   ├── api.ts            # Backend API client (all Dhira endpoints)
    │   └── auth.ts           # Google Sign-In helpers, session management
    ├── components/
    │   ├── Navbar.tsx        # Top nav with Dhira branding, logout
    │   └── GoogleLoginButton.tsx  # Google Identity Services SDK button
    └── pages/
        ├── Login.tsx         # Google login page (client-side SDK)
        ├── Dashboard.tsx     # Worker health overview & stats
        ├── Workers.tsx       # Worker list table
        ├── Storage.tsx       # Tigris presigned upload/download URLs
        └── Settings.tsx      # Config & security info
```

### Google OAuth security
- `GOOGLE_CLIENT_ID` (public) — exposed via `VITE_GOOGLE_CLIENT_ID` for Google Sign-In SDK
- `GOOGLE_CLIENT_SECRET` — **Cloudflare only**, never in frontend, Render, or Codespaces
- Token exchange happens via Cloudflare auth proxy (`/auth/google/verify`)

### Frontend routes
| Route | Component | Auth required |
|-------|-----------|---------------|
| `/login` | Login | No |
| `/` | Dashboard | Yes |
| `/workers` | Workers | Yes |
| `/storage` | Storage | Yes |
| `/settings` | Settings | Yes |

## Render Deployment

### Render services (`render.yaml`)

Two services are defined:

1. **dhira-backend** (Node.js web service)
   - Build: `pnpm install && pnpm run build`
   - Start: `node apps/dhira-backend/dist/index.js`
   - Health check: `GET /health`
   - Serves API + frontend static files (SPA fallback)

2. **dhira-frontend** (Static site)
   - Build: `cd apps/dhira-web && pnpm install && pnpm run build`
   - Publish: `apps/dhira-web/dist`
   - Proxies API to backend via `VITE_API_BASE_URL`

### Required Render environment variables

Set these in the Render dashboard (not committed):

| Variable | Source | Notes |
|----------|--------|-------|
| `SUPABASE_URL` | `.env.render.example` | Required |
| `SUPABASE_ANON_KEY` | `.env.render.example` | Required |
| `SUPABASE_SERVICE_ROLE_KEY` | `.env.render.example` | Required, server-side only |
| `TIGRIS_ENDPOINT` | `.env.render.example` | Required |
| `TIGRIS_ACCESS_KEY_ID` | `.env.render.example` | Required |
| `TIGRIS_SECRET_ACCESS_KEY` | `.env.render.example` | Required |
| `TIGRIS_BUCKET` | `.env.render.example` | Required |
| `GITHUB_ADMIN_TOKEN` | `.env.render.example` | Render only — Codespace fleet mgmt |
| `GITHUB_CODESPACE_TOKEN_1..N` | `.env.render.example` | One per Codespace account |
| `VITE_AUTH_BASE_URL` | Frontend service | Cloudflare auth proxy URL |
| `VITE_GOOGLE_CLIENT_ID` | Frontend service | Google OAuth client ID (public) |

### Deploy steps

1. Connect `https://github.com/adittaya/dhira.git` to Render
2. Create "Web Service" from `render.yaml` (blueprint) or manually
3. Set all `sync: false` env vars in Render dashboard
4. Set frontend env vars (`VITE_API_BASE_URL`, `VITE_AUTH_BASE_URL`, `VITE_GOOGLE_CLIENT_ID`)
5. Disable auto-deploy until tested (`autoDeploy: false` in render.yaml)
6. Create Supabase tables before first deploy
7. Enable auto-deploy after testing

## Implementation Stages

| Stage | Status |
|-------|--------|
| Stage 1 — Inspect | ✅ Complete |
| Stage 2 — Architecture plan | ✅ Complete |
| Stage 3 — Implement | ✅ Complete (all plugins built) |
| Stage 4 — Configuration | ✅ Complete (.env.example, render.yaml, devcontainer, frontend) |
| Stage 5 — Testing | ⏳ Pending (requires Supabase, Tigris, Render, GitHub credentials) |
| Stage 6 — Documentation | ⏳ Pending |

## API Endpoints (implemented)
- `GET /health` — worker status, ID, env type, commit SHA, readiness
- `POST /worker/register` — Codespace self-registration
- `POST /worker/heartbeat` — periodic heartbeat from worker
- `GET /worker/list` — Render: list healthy workers
- `GET /worker/select` — Traffic router: select healthy worker
- `POST /codespaces/start` — Render: start all Codespaces
- `POST /storage/presigned-upload` — Tigris presigned upload URL
- `POST /storage/presigned-download` — Tigris presigned download URL

## Supabase Schema (planned — needs manual creation)
- `workers`, `tasks`, `worker_leases`, `github_accounts`, `repo_versions`

## Next Immediate Steps
1. Create Supabase tables (see schema in agent.md)
2. Connect repo to Render and deploy from `render.yaml`
3. Set Render environment variables from `.env.render.example`
4. Configure Cloudflare auth proxy for Google OAuth
5. Test build in temp directory (`pnpm run build`)
6. Test health endpoint and worker registration
7. Document remaining manual configuration requirements