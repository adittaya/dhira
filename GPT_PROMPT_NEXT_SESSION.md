# GPT Prompt — Next AI Session: Dhira Project

You are continuing work on the **Dhira project**. Repository: `/home/limitlessjourney829/dhira` on branch `main`, remote origin → `https://github.com/adittaya/dhira.git` (**PUBLIC**). All code is committed and pushed.

## 1. READ FIRST — agent.md is the single source of truth

**File:** `/home/limitlessjourney829/dhira/agent.md`

Read `agent.md` first — it contains the authoritative project state, build status, deployment status, env var mappings, and next steps. Update `agent.md` whenever work progresses (Rule 5), so the next session can continue from exactly where it stopped.

---

## 2. PROJECT OVERVIEW

- **Stack:** TypeScript/Node.js only (no Python backend), extending DeepSeek Harness patterns.
- **Frontend:** Standalone Vite + React (`apps/dhira-web/`).
- **Backend:** `apps/dhira-backend/` — native `http` server with Cordis plugin system (DeepSeek Harness patterns).
- **Packages:** `dhira-brand`, `dhira-cordis`, `dhira-error`, `dhira-shared`, `dhira-worker-registry`, `dhira-health-monitor`, `dhira-codespace-manager`, `dhira-traffic-router`, `dhira-tigris-storage`.
- **Build:** `pnpm run build` compiles TypeScript to `dist/` in each package; `scripts/patch-imports.cjs` post-build replaces `@dhira/dsh-*` workspace imports with relative paths for Render.

## 3. CRITICAL SECURITY RULES (READ FIRST — ENFORCED)

1. **NEVER print token values** — only variable names and IDs (e.g., `GITHUB_ADMIN_TOKEN`, not `ghp_xxx`).
2. **Never commit `.env` files** — only `.env.example` committed. Real env files are gitignored.
3. **Google OAuth credentials (`GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET`) NEVER in Render or Codespaces — Cloudflare only.**
4. **All builds in `/tmp/opencode/`** — never in home/workspace disk.
5. **TypeScript/Node.js only** — no Python backend.
6. **Never commit real tokens or secrets** — `.env.example` with placeholders only.
7. **Supabase is central coordination DB** — worker registry, task queue, health, URLs, auth.
8. **Render is central controller + fallback backend** — manages the Dhira backend service.
9. **Admin token is precious** — `GITHUB_ADMIN_TOKEN` only for backend repo access (`adittaya/dhira`).
10. **Never print token values** — only variable names and IDs.

## 4. CURRENT DEPLOYMENT STATUS (ALL LIVE)

### Render — `https://dhira-cr7u.onrender.com` ✅ LIVE
- Service: `srv-dcrg2lu8bjmc739krar0`
- Dashboard: `https://dashboard.render.com/web/srv-dcrg2lu8bjmc739krar0`
- `/health/live` → `200 {"status":"alive"}`
- `/health/ready` → `200 {"status":"healthy","ready":true,"services":{"supabase":"connected","tigris":"connected"}}`
- `/health` → `200 {"status":"healthy","ready":true}`
- Running commit: `183a9d4` (latest `main`)
- **17 env vars set** via Render REST API (no token values printed): Supabase, Tigris, GitHub admin/codespace tokens, `ENVIRONMENT_TYPE=render`, `HOST=0.0.0.0`, repo owner/name.
- `DHIRA_WORKER_TOKEN` NOT yet set — needed for worker authentication.
- `autoDeploy: false` in render.yaml.

### Cloudflare Frontend — `https://db74838c.dhira.pages.dev` ✅ LIVE
- Project: `dhira` (dhira.pages.dev)
- Deployed build: Vite + React, output to `dist/`
- Backend URL: `https://dhira-cr7u.onrender.com`
- `VITE_API_BASE_URL` set to `https://dhira-cr7u.onrender.com`
- Frontend injects `window.__DHIRA_API_BASE__` from env var

## 5. AUTHENTICATION

- `gh` CLI logged in locally as `ritamgaming829-spec`.
- Real env files exist in workspace root (**gitignored**, never committed): `SUPABASE.env`, `TIGRIS_STORAGE.env`, `render_access_token.env`, `GITHUB_AND_CODESPACE.env`, `CLOUDFLARE.env`, `SUPABASE_CLI_ACCESS_TOKEN.env`.
- `GITHUB_AND_CODESPACE.env` contains: `GITHUB_ADMIN_TOKEN`, `CODESPACE_1_GITHUB_TOKEN`, `CODESPACE_2_GITHUB_TOKEN`.
- To use a Codespace token: `export GH_TOKEN="$(python3 -c "load GITHUB_AND_CODESPACE.env and print CODESPACE_1_GITHUB_TOKEN value")"`
- **Never print token values** — only variable names and IDs.

## 6. USEFUL COMMANDS

| Purpose | Command |
|---------|---------|
| Check Render deploy | `python3 -c "load render_access_token.env, GET https://api.render.com/v1/services/srv-dcrg2lu8bjmc739krar0/deploys?limit=1"` |
| Trigger Render deploy | `POST https://api.render.com/v1/services/srv-dcrg2lu8bjmc739krar0/deploys` with `{"clearCache":"do_not_clear"}` |
| Render env vars | Set individual var: `PUT https://api.render.com/v1/services/{SERVICE_ID}/env-vars/{KEY}` with `{"value": "..."}` |

## 7. DEPLOYING THE FRONTEND TO CLOUDFLARE PAGES

### Prerequisites
- `wrangler` CLI installed: `npm install -g wrangler`
- Authenticated: `wrangler whoami` (set `CLOUDFLARE_API_TOKEN` env var)

### Steps
1. Build frontend: `pnpm run build` (outputs to `dist/`)
2. Deploy: `wrangler pages deploy dist/ --project-name=dhira`
3. Verify: `https://dhira.pages.dev` or deployment URL from wrangler

### Frontend env var
- `VITE_API_BASE_URL=https://dhira-cr7u.onrender.com` (set in `.env.production`)

## 8. NEXT STEPS (IN ORDER)

**COMPLETED**:
- ✅ Render backend deployed with all 17 env vars set (Supabase+Tigris connected)
- ✅ Render health endpoints: all return 200 (commit `183a9d4`)
- ✅ Cloudflare frontend deployed at `https://db74838c.dhira.pages.dev`
- ✅ Frontend configured with `VITE_API_BASE_URL=https://dhira-cr7u.onrender.com`
- ✅ Storage presigned URLs working (Tigris AWS4-HMAC-SHA256 signing)
- ✅ Worker registration endpoint protected (Bearer token auth)
- ✅ All code committed and pushed to `main`

**REMAINING**:
1. **Fix Supabase workers table schema** — `updated_at` column missing, causing heartbeat failures. Add the column via Supabase dashboard or SQL editor.
2. **Set `DHIRA_WORKER_TOKEN`** in Render dashboard for worker authentication.
3. **Test end-to-end** — worker registration with authorized worker ID, heartbeat after schema fix.
4. **Document remaining manual configuration requirements**.

## 9. BACKEND ENDPOINTS (apps/dhira-backend/src/index.ts)

| Endpoint | Method | Auth | Description |
|----------|--------|------|-------------|
| `/health/live` | GET | Public | Liveness — `{"status":"alive"}` |
| `/health/ready` | GET | Public | Readiness — checks deps |
| `/health` | GET | Public | Backward-compat readiness |
| `/deploy-status` | GET | Public | Deploy status file (`/tmp/dhira-deploy-status.json`) |
| `/worker/register` | POST | Bearer (admin/worker) | Worker registration |
| `/worker/heartbeat` | POST | Bearer (admin/worker) | Worker heartbeat |
| `/worker/list` | GET | Bearer (admin/worker) | List workers (Render only) |
| `/worker/select` | GET | Public | Traffic router worker selection |
| `/codespaces/start` | POST | Bearer (admin/worker) | Start all Codespaces (Render only) |
| `/storage/presigned-upload` | POST | Bearer (admin/worker) | Tigris presigned upload URL |
| `/storage/presigned-download` | POST | Bearer (admin/worker) | Tigris presigned download URL |
| `/chat` | POST | Bearer (admin/worker) | Chat endpoint |

## 10. NOTES

- **No Codespaces** — production stack is Render backend + Cloudflare frontend only.
- Build output goes to `/tmp/opencode/` — never in home/workspace disk.
- All env files are gitignored. Only `.env.example` is committed.
- Render `autoDeploy: false` — triggers must be done manually via Render REST API.
- Supabase workers table needs `updated_at` column for heartbeat functionality.
