# DHIRA

DHIRA is a multi-workspace AI-agent platform with chat, agents, versioned artifacts and comments, skills, custom MCP servers, connectors, Google Drive knowledge, approvals, usage/audit views, scheduled tasks, and Google-allowlisted admin controls.

Repository: `https://github.com/adittaya/dhira` (branch `main`).

## Stack

| Part | Host | What it serves |
| --- | --- | --- |
| Frontend | Cloudflare Pages (`dhira`) | Static landing at `/` and Flutter web app at `/app/` |
| Backend | Render (`dhira-api`, `infra/render.yaml`) | FastAPI built from `backend/Dockerfile` |
| Database & Auth | Supabase | PostgreSQL and Google-only Supabase Auth; migrations in `backend/migrations/` |
| Object storage | Tigris | S3-compatible buckets (`dhira-` prefix) for uploads, artifacts and workspaces |

Live endpoints: https://dhira.pages.dev/app/ (frontend) and https://dhira-cr7u.onrender.com (API, `/health`, `/openapi.json`).

## Deploy

1. **Render backend** — connect `https://github.com/adittaya/dhira` (`main`) using `infra/render.yaml`. Set the `sync: false` values in the Render dashboard first (see below). Render builds `backend/Dockerfile` from `./backend` and checks `/health`.
2. **Pages frontend** — build the Flutter web app with the Render API URL, assemble `pages-dist/` from `landing/.` and `flutter/build/web/` under `app/`, and deploy:

   ```bash
   cd flutter
   flutter build web --release --base-href /app/ \
     --dart-define=API_BASE_URL=https://dhira-cr7u.onrender.com \
     --dart-define=NEXT_PUBLIC_SUPABASE_URL=<supabase-url> \
     --dart-define=SUPABASE_ANON_KEY=<supabase-anon-key>

   cd ..
   mkdir -p pages-dist/app
   cp -R landing/. pages-dist/
   cp -R flutter/build/web/. pages-dist/app/
   wrangler pages deploy pages-dist --project-name=dhira
   ```

3. **Supabase** — apply migrations from `backend/migrations/` and configure Google OAuth redirect URLs (`https://dhira.pages.dev/auth/v1/callback`). `supabase/config.jsonc` is only for Supabase CLI local development.

## Required configuration by service

Use `credential.example.json` as the key template; real values belong only in owner-local `credential.json`, `.env` or each host's dashboard. Never commit or print secrets.

- **Render (`infra/render.yaml`, `sync: false` in dashboard):** `SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_URL`, `SUPABASE_DB_POOLER_HOST` (IPv4 pooler), `SUPABASE_ACCESS_TOKEN`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_DATABASE_PASSWORD`, `SUPABASE_JWT_SECRET`, `NVIDIA_API_KEY`, `GOOGLE_OAUTH_CLIENT_ID`, `GOOGLE_OAUTH_CLIENT_SECRET`, `GOOGLE_DRIVE_API_KEY`, `ADMIN_ALLOWED_EMAILS`, `MCP_EGRESS_ALLOWLIST`, `MCP_SECRET_ENCRYPTION_KEY`, `SCHEDULER_TICK_TOKEN`, `TIGRIS_ACCESS_KEY_ID`, `TIGRIS_SECRET_ACCESS_KEY`. Non-secret values in `infra/render.yaml` set `API_BASE_URL`/`OAUTH_CALLBACK_BASE_URL` to `https://dhira-cr7u.onrender.com`, `FRONTEND_URL`/`ALLOWED_ORIGINS` to `https://dhira.pages.dev`, and `STORAGE_BACKEND=tigris` with `TIGRIS_BUCKET_PREFIX=dhira-`.
- **Cloudflare Pages:** build-time `--dart-define` values above (`API_BASE_URL`, `NEXT_PUBLIC_SUPABASE_URL`, `SUPABASE_ANON_KEY`). `landing/functions/auth/[[path]].ts` proxies `/auth/v1/*` to the Supabase project URL.
- **Supabase:** project URL, anon/service-role keys, JWT secret, database password, session-pooler host, and Google OAuth client credentials.
- **Tigris:** `TIGRIS_ACCESS_KEY_ID`, `TIGRIS_SECRET_ACCESS_KEY`, endpoint `https://t3.storage.dev`, region `auto`, bucket prefix `dhira-`.

## Local development & CI

```bash
python3 -m venv /tmp/opencode/dhira-venv
/tmp/opencode/dhira-venv/bin/pip install -e './backend[dev]'
/tmp/opencode/dhira-venv/bin/python -m pytest -q backend/tests
```

Keep build caches under `/tmp/opencode`. `.github/workflows/backend-setup-check.yml` installs backend dependencies and runs `python -m pytest -q backend/tests` on pushes and PRs to `main` touching `backend/**`.

See `landing/README.md`, `supabase/README.md`, `backend/README.md` and `flutter/README.md` for component details.
