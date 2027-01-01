# DHIRA Backend

FastAPI backend for DHIRA, deployed on Render (Docker) with Supabase for data/auth and Tigris for object storage.

## What this service does

- Exposes the DHIRA API (`/api/v1/*`) for chat, agents, artifacts, skills, MCP, connectors, knowledge, schedules, and admin operations.
- Uses Supabase Postgres as the primary database and Supabase JWT/JWKS for user authentication.
- Stores uploaded files and generated artifacts in object storage (Tigris preferred; local fallback for development).
- Runs long-horizon agent/chat execution with background workers and run recovery.

## Local development

```bash
cd backend
uv sync
uv run uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

The API will be available at `http://localhost:8000` (`/docs` for OpenAPI).

## Configuration

Configuration is loaded from environment variables and the repo-root flat files (`credential.json` / `.env`) for secret and deploy identifiers (see `app/config.py`).

Important settings:

- `SUPABASE_*` / database settings: Supabase project URL, keys, and database connection.
- `TIGRIS_*` / storage settings: object storage endpoint/bucket/credentials (or local storage fallback).
- `NVIDIA_API_KEY` / model settings: model provider credentials and defaults.
- `ADMIN_TOKEN`, `ADMIN_ALLOWED_EMAILS`: admin access controls.
- `SCHEDULER_*`: scheduler tick/lease settings for scheduled runs.

Non-secret defaults live in code; secrets must not be committed.

## Storage

- Primary object storage: Tigris (S3-compatible) when configured.
- Fallback: local storage under the configured local storage directory (development only).
- Uploads and infra logs use dedicated buckets/prefixes.

## Database migrations

Migrations are applied automatically on startup (`apply_migrations`). For local development you can also run the app once to bring the schema up to date.

## Tests

```bash
cd backend
uv run pytest -q
```

## Deploy (Render)

The backend is packaged via `backend/Dockerfile` and run as a web service on Render. Configure the required environment variables/secrets in the Render service, point it at Supabase and Tigris, and deploy the container image.
