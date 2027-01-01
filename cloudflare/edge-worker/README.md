# dhira-edge — Cloudflare Worker public edge

## Purpose

Thin, stateless edge Worker in front of the DHIRA control plane and
an optional active Codespaces backend. It handles CORS, optional per-IP rate
limiting, public browser routes, client-facing automation CRUD and the
control-plane `/api/v1/infra/*` API.

It never runs the Antigravity SDK, never issues tokens, never touches
Postgres/Tigris directly, and **never proxies chat/SSE traffic** — clients
discover the Codespaces backend via the control plane bootstrap handshake and
connect to it directly.

## Routing

| Path | Upstream | Notes |
|------|----------|-------|
| `/api/v1/infra/*` | `CONTROL_PLANE_URL` | Bootstrap, discovery, admin APIs; responses `no-store` |
| `/api/v1/automations/*` (except `/internal/*`) | `CODESPACE_URL` (optional) | Client-facing automation CRUD; 503 if unset |
| `/`, `/health`, `/ready`, `/.well-known/*`, `/connectors/*`, `/mcp/oauth/*` | `CODESPACE_URL` (optional) | Public GET/HEAD routes; 503 if unset |
| `/api/v1/chats/*`, `/api/v1/messages/*`, `/api/v1/agent-runs/*`, `/api/v1/inference/*`, `/api/v1/workspaces/*/chats*` | **blocked (403)** | Direct Codespace connection required |
| `/api/v1/automations/internal/*` | **blocked (403)** | Scheduler-internal endpoints |
| `/api/v1/token/*` | **removed (404)** | Use `POST /api/v1/infra/bootstrap` |
| Everything else | 404 | Use the direct Codespace backend URL |

## Variables / bindings

`wrangler.toml` sets:
- `CONTROL_PLANE_URL` — control plane Worker origin (required for `/api/v1/infra/*`)
- `CODESPACE_URL` — optional active Codespace backend origin for public routes + automations

Optional:
- `RATE_LIMIT_KV` — KV binding for per-IP fixed-window rate limiting
- `RATE_LIMIT_MAX_REQUESTS` (default `120`), `RATE_LIMIT_WINDOW_SECONDS` (default `60`)
- `ALLOWED_ORIGINS` — comma-separated CORS origin allowlist (defaults to reflecting the request origin)

No secrets are stored in this Worker.

## Deploy

```bash
cd cloudflare/edge-worker
npm ci
npm run typecheck
npm test
npx wrangler deploy
```

## Local dev

```bash
cd cloudflare/edge-worker
npm ci
npx wrangler dev
```
