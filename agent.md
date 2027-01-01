# Agent.md — Dhira Project

## Architecture Decision (FINAL)

| Layer | Platform | URL | Status |
|-------|----------|-----|--------|
| **Backend** | Render (Python FastAPI + Docker) | `https://dhira-cr7u.onrender.com` | 🔄 To redeploy |
| **Frontend** | Cloudflare Pages + Workers | `https://b5c6d646.dhira.pages.dev` | 🔄 To redeploy |
| **OAuth (Google)** | Cloudflare only | Never in Render | Not yet set |

---

## Project Source

Based on **videoagent365** project at `/tmp/opencode/videoagent365/`, rebranded to **Dhira**.

- **Backend**: Python FastAPI (`backend/app/`) with Docker (`backend/Dockerfile`)
- **Control Plane**: Cloudflare Worker (`cloudflare/control-plane/`)
- **Edge Worker**: Cloudflare Worker (`cloudflare/edge-worker/`)
- **Landing Page**: Static HTML/CSS (`landing/`)
- **Flutter Web**: `flutter/web/`
- **Repo**: `https://github.com/adittaya/dhira.git` (branch `main`)

---

## Rebranding Complete

All 108 files updated:
- `videoagent365` → `dhira` (lowercase)
- `VIDEOAGENT365` → `DHIRA` (uppercase)
- `VideoAgent365` → `Dhira` (mixed case)
- `video_agent_365` → `dhira` (snake_case)
- `VA365` → `DHIRA`
- `va365` → `dhira`
- `videoagent365-control` → `dhira-control`
- `videoagent365-backend` → `dhira-backend`
- `videoagent365.dev` → `dhira.dev`
- `videoagent365.pages.dev` → `dhira.pages.dev`

---

## Environment Variables (Preserved)

### Real env files in workspace root (gitignored, never committed)
- `SUPABASE.env` — Supabase credentials
- `SUPABASE_CLI_ACCESS_TOKEN.env` — Supabase CLI token
- `TIGRIS_STORAGE.env` — Tigris storage credentials
- `render_access_token.env` — Render access token
- `GITHUB_AND_CODESPACE.env` — GitHub tokens
- `CLOUDFLARE.env` — Cloudflare API token and account ID
- `.env` — Local runtime config

All covered by `*.env` in `.gitignore`. Only `environmental-variable/` folder and these env files are kept from the old dhira workspace.

---

## Deployment Plan

### 1. Backend — Render (Python FastAPI + Docker)
- Build: `backend/Dockerfile` (Python 3.12-slim)
- Start: `uvicorn app.main:app --host 0.0.0.0 --port 8000`
- Health: `/health`
- Config: `infra/render.yaml`
- Needs env vars from `SUPABASE.env`, `TIGRIS_STORAGE.env`, `render_access_token.env`, `GITHUB_AND_CODESPACE.env`, `CLOUDFLARE.env`

### 2. Frontend — Cloudflare Pages + Workers
- Landing page: `landing/` (static HTML/CSS)
- Control Plane: `cloudflare/control-plane/`
- Edge Worker: `cloudflare/edge-worker/`
- Flutter Web: `flutter/web/`
- Deploy via `npx wrangler pages deploy` or `cf pages`

### 3. Authentication Phase (Current: None)
- No authentication between frontend and backend during testing
- Google OAuth stays in Cloudflare only — added after testing

---

## Next Steps

1. **Deploy backend to Render**: Use Docker build from `backend/Dockerfile`
2. **Set Render env vars** from env files (no token values printed)
3. **Deploy frontend to Cloudflare Pages**: Landing page + Workers
4. **Set Cloudflare Pages env vars**: `VITE_API_BASE_URL` = Render backend URL
5. **Verify all endpoints** return 200
6. **After testing**: Add Google OAuth + bearer token auth

---

## Rules (strict)

1. **Cloudflare CLI** — `wrangler`/`cf` for Cloudflare work. Google OAuth only. `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET` NEVER in Render or Codespaces.
2. **Tigris CLI** — storage provider. Already logged in.
3. **Home disk space limited** — ALL builds in temp dir (`/tmp/opencode/`). Never build in home/workspace disk.
4. **Actual variables never commit** — `environmental-variable/` stays gitignored. Only `.env.example` committed.
5. **Update agent.md** — whenever work progresses.
6. **No Python backend restriction lifted** — videoagent365 uses Python FastAPI backend.
7. **Never commit real tokens or secrets** — `.env.example` with placeholders only.
8. **Never print token values** — only variable names and IDs.