# DHIRA API

FastAPI backend for the tenant-scoped agent platform. All routes are under `/api/v1`; health checks are `/health` and `/ready`.

## Quick start

```bash
python3 -m venv /tmp/opencode/dhira-venv
/tmp/opencode/dhira-venv/bin/pip install -e './backend[dev]'

# Fill the repo-root credential.json / .env with real values first (never commit them).
/tmp/opencode/dhira-venv/bin/uvicorn app.main:app --reload --port 8000 --app-dir backend
```

**Google is the only accepted sign-in provider.** Every API route requires a Supabase bearer token whose `app_metadata.provider` (or single `providers` entry) is `google`; password/email sessions are rejected with 403. Without real Supabase secrets the API runs in **development identity mode**: send `X-Dev-User-Id: <any-id>`. This switch is automatic (`Settings.has_real_supabase_secrets`), never a request flag. `DEV_AUTH_ENABLED` defaults to false and is only set true by the test suite.

Platform admin routes live under `/api/v1/admin` and additionally require the Google account email to be in the owner-controlled `ADMIN_ALLOWED_EMAILS` allowlist (comma-separated, case-insensitive). `GET /api/v1/admin/access` and `GET /api/v1/admin/session` return access/session details only; no secrets. With no allowlist configured they return 503 `admin_not_configured`.

### API keys (bearer auth for automation)

Any signed-in user can mint personal bearer keys: `POST /api/v1/api-keys` (optional `name` and `expires_in_days` 1–365) returns the plaintext key **exactly once** — only a SHA-256 hash and a short `key_prefix` are stored, so a key is unrecoverable after creation. `GET /api/v1/api-keys` lists your own keys (plaintext is never re-surfaced) and `DELETE /api/v1/api-keys/{id}` revokes one. A key authenticates as its creator on **any** route via the `X-API-Key: <key>` header, inheriting every workspace membership and — when the creator is an allowlisted admin — admin access, because the key snapshots the creator's `provider` and `email` for the admin gate. Unknown, revoked or expired keys are rejected with 401; each successful use stamps `last_used_at`. Keys are user-scoped: one user can list, revoke or use only their own.

### Admin GitHub repository configuration

Admin → Platform configures the private repository-admin account through the backend proxy:

| Method | Path | Purpose |
|--------|------|---------|
| GET | `/api/v1/admin/infra/github/config` | Public sanitized status (no token/ciphertext) |
| PUT | `/api/v1/admin/infra/github/config` | Save `admin_login`, `repository`, `email` and optional write-only `token` |
| DELETE | `/api/v1/admin/infra/github/config` | Clear stored admin config (falls back to env repository) |

All three require an allowlisted Google/verified-email admin (`require_google_admin`) plus the normal backend auth token. The backend forwards to `CONTROL_PLANE_URL/api/v1/infra/github/config` with `Authorization: Bearer <ADMIN_TOKEN>` using `httpx`. The token is accepted once on PUT, omitted when empty, forwarded to the control plane (which validates login match via `GET /user`, private repository and `permissions.admin=true`, then encrypts it AES-256-GCM in the Fleet DO), never written to backend storage/logs/audit records and never returned. GET/PUT/DELETE responses expose only `token_configured`, `token_write_only`, repository metadata and `deploy_accounts_configured`. Audit entries `admin.github_config_saved`/`admin.github_config_cleared` record repository/admin login and an `admin_access_updated` boolean for token changes only. Control-plane validation errors 400/404/409/422/429 propagate with their status; other upstream failures return 502; unset `CONTROL_PLANE_URL`/`ADMIN_TOKEN` returns 503 `control_plane_not_configured`. The repository-admin account is reserved for repository/account management and is excluded server-side from Codespace deployment and lifecycle.

### Admin infrastructure activity & logs

The activity timeline and downloadable sanitized execution logs are stored in the backend DB and private object storage:

- `GET /api/v1/admin/infra/operations` — list/filter operations (`runner_id`, `operation_id`, `status`, `operation_type`, `after`/`limit`).
- `GET /api/v1/admin/infra/operations/{operation_id}` — operation summary plus links (`downloads`, `signed_url_endpoint`, `live_log_endpoint`, `events_endpoint`, `events_stream_endpoint`).
- `GET /api/v1/admin/infra/operations/{operation_id}/events?after=&limit=` — ordered persisted events; `GET .../events/stream` — SSE with `Last-Event-ID` replay and `stream.end`.
- `GET /api/v1/admin/infra/operations/{operation_id}/logs/live?format=log|txt|json` — inline rendered log; `GET .../logs/{fmt}` — JSON signed/private URL (or inline if not object-backed; `?redirect=true` redirects); `GET .../logs/{fmt}/download` — attachment download.
- `POST /api/v1/admin/infra/operations/{operation_id}/flush` — flush events into the private log object.

Routes require the allowlisted admin gate; workspace-scoped operations additionally call `assert_workspace_access`. The control plane ingests via `ADMIN_TOKEN`-authenticated `/api/v1/infra/register`, `/token/activate|revoke`, `/token/status`, `/activity`, `/activity/heartbeat`, `/operations`, `/events`, `/events/import`, `/operations/{id}/complete`, `/operations/{id}/flush`, `/logs/flush`, `/operations` (list/detail) and `/internal/shutdown`. Event metadata/messages are redacted before persistence/render (`services/infra_events.py`); log files are written through `StorageAdapter` to private storage with short-lived signed downloads (`services/infra_logs.py`). Migration `0016_infra_activity_logs.sql` creates `infra_operations` and `infra_execution_events`.

The Admin screen uses `/api/v1/admin/managed-mcp` to register the owner-provided GitHub MCP. Named sandboxes (one Colab MCP plus that account's Drive MCP) live under `/api/v1/admin/sandboxes`: create with a name + Google account email, paste each MCP link to `POST /sandboxes/{session_key}/mcp/{provider}` for an immediate full tool scan, then `POST /sandboxes/{session_key}/confirm` to make those tools available to agents. `POST /sandboxes/{session_key}/rescan` re-probes a sandbox without recreating it. Endpoints and tokens are write-only. Session-scoped managed-MCP routes take `?session_key=<email>`; provider-only routes return 409 once several sessions exist. `/api/v1/admin/storage` scans live Supabase usage and detects the included plan quota from the Management API (organization plan, with `fileSizeLimit` fallback), returning `plan`, `quota_source` and `quota_detected`; `STORAGE_QUOTA_BYTES` and `UPLOAD_BUCKET` are only local/self-hosted fallbacks. Retention (`UPLOAD_RETENTION_DAYS`, default 7) accepts 7/1/2 days, Never (`retention_days: 0`), or a custom 1–3650 day window; Never disables expiry and pruning. Admin changes are persisted in `platform_settings`.

### User-added MCP links

`POST /api/v1/workspaces/{workspace_id}/mcp-servers` and `POST /api/v1/mcp-servers/{server_id}/connect` accept one MCP link and probe it immediately. Open servers have their full `tools/list` result persisted; protected servers return an `authorization_url` that Flutter opens automatically. The backend owns the OAuth 2.1/PKCE exchange:

- RFC 9728 Protected Resource Metadata and RFC 8414/OIDC Authorization Server Metadata; PKCE S256 is mandatory.
- Public Client ID Metadata Document at `${FRONTEND_URL}/.well-known/mcp-client.json`, with Dynamic Client Registration as fallback.
- Redirect URI is `${OAUTH_CALLBACK_BASE_URL}/mcp/oauth/callback`; `GET /api/v1/mcp/oauth/callback` verifies a signed single-use 10-minute state, exchanges the code with `resource`, stores access/refresh tokens encrypted, discovers tools and redirects to `${FRONTEND_URL}/app/#mcp-oauth=…`.
- `auth_mode` is `none`, `bearer` or `oauth`. OAuth tokens are refreshed server-side on tool calls and never returned to the browser; `POST /api/v1/mcp-servers/{server_id}/oauth/disconnect` clears an OAuth grant.

Discovered tools stay disabled until explicitly enabled. All metadata, registration, token and MCP URLs pass through SSRF validation; redirects are never followed. The live open examples `https://agentmesh-aoq.pages.dev/Collab/MCP` and `https://agentmesh-aoq.pages.dev/Drive/MCP` are shown as admin endpoint hints and require no bearer token.

OpenAPI: <http://localhost:8000/docs>.

## Tests and lint

```bash
.venv/bin/python -m pytest
.venv/bin/python -m ruff check app tests
```

Tests use an in-memory SQLite database and a deterministic fake model adapter, so no network calls or real credentials are needed.

## Database

- Development/tests: SQLite at `.local-storage/dhira.db` (created automatically).
- Production: PostgreSQL/Supabase. Apply migrations in order: [`0001_init.sql`](migrations/0001_init.sql), [`0002_managed_mcp_uploads.sql`](migrations/0002_managed_mcp_uploads.sql), [`0003_multi_colab_sessions.sql`](migrations/0003_multi_colab_sessions.sql), [`0004_mcp_oauth.sql`](migrations/0004_mcp_oauth.sql), [`0005_model_providers.sql`](migrations/0005_model_providers.sql), [`0006_chat_management.sql`](migrations/0006_chat_management.sql), [`0007_run_events_and_indexes.sql`](migrations/0007_run_events_and_indexes.sql), [`0008_artifacts.sql`](migrations/0008_artifacts.sql), [`0009_ui_interactions.sql`](migrations/0009_ui_interactions.sql), [`0010_api_keys.sql`](migrations/0010_api_keys.sql), [`0011_antigravity_sessions.sql`](migrations/0011_antigravity_sessions.sql), [`0012_skill_native.sql`](migrations/0012_skill_native.sql), [`0013_activate_selected_models.sql`](migrations/0013_activate_selected_models.sql), [`0014_sandbox_runtimes.sql`](migrations/0014_sandbox_runtimes.sql), [`0015_automation_scheduling.sql`](migrations/0015_automation_scheduling.sql), [`0016_infra_activity_logs.sql`](migrations/0016_infra_activity_logs.sql).
- `apply_migrations()` (used by app startup) applies pending PostgreSQL migrations inside a transaction-scoped advisory lock and records version/checksum in `schema_migrations`; checksum mismatches are logged and do not rewrite applied SQL.

`database_url` is derived from `SUPABASE_URL` + `SUPABASE_DATABASE_PASSWORD`, or overridden by the non-secret `DATABASE_URL_OVERRIDE` environment variable. Supabase's direct `db.<ref>.supabase.co:5432` host is IPv6-only; on IPv4-only networks (including some Codespaces environments) set `DATABASE_URL_OVERRIDE` to a Supabase session-pooler SQLAlchemy URL (`postgresql+psycopg://postgres.<ref>:<password>@aws-0-<region>.pooler.supabase.com:5432/postgres`). The live Supabase project has migrations `0001`–`0016` applied with matching checksums (`python -m app.migrations`).

## Configuration

All flat values are read from the gitignored repo-root files `credential.json` then `.env`; process environment variables of the same names override them. The flat key set also carries deploy inputs: `CLOUDFLARE_ACCOUNT_ID`, `NEXT_PUBLIC_SUPABASE_URL` and `GOOGLE_OAUTH_CLIENT_ID`. Application config (model id, MCP spec version, limits, flags) lives in `app/config.py`. `NEXT_PUBLIC_SUPABASE_URL` is an env/deploy value only — no URL is hardcoded in source; local fallback remains `http://localhost:54321`. See `../credential.example.json` and `../.env.example` for key names only.

`real.env` is the owner's working file; `credential.json` is the authoritative control copy the backend actually reads; `.env` is the application env file. The single safe bridge is the `activate` command, which promotes `real.env` into `credential.json` and `.env` without printing any value:

```bash
# One-command promotion (recommended): real.env -> credential.json + .env
python ../scripts/activate_credentials.py
# aliases: python ../scripts/sync_env_credentials.py activate|promote|real-to-credential
# preview only: python ../scripts/activate_credentials.py --dry-run

# Inspect configured keys/states without revealing any value:
python ../scripts/sync_env_credentials.py status
python ../scripts/sync_env_credentials.py keys --source credential.json
python ../scripts/sync_env_credentials.py check
```

Legacy equivalents are still available: `import --source real.env` (env → JSON), `export` (JSON → env files), `init-env` (append missing keys empty) and `sync` (advanced copy). None of them print, log or commit real values.

Required for real use: `SUPABASE_JWT_SECRET` (or JWKS via `NEXT_PUBLIC_SUPABASE_URL`), `SUPABASE_DATABASE_PASSWORD` and `MCP_SECRET_ENCRYPTION_KEY`. At least one model credential must be configured: either the legacy `NVIDIA_API_KEY` fallback or a provider key entered from Admin → Models. Google Drive also needs `GOOGLE_OAUTH_CLIENT_ID`, `GOOGLE_OAUTH_CLIENT_SECRET` and `GOOGLE_DRIVE_API_KEY`; Google OAuth stays empty until the deployed callback URL is known.

Cloudflare-control-plane integration variables:

- `ADMIN_TOKEN` — legacy shared secret with the control-plane Worker; still accepted for `/api/v1/infra/*` bootstrap/shutdown validation and required for the backend admin GitHub-config proxy. Codespaces do NOT hold it: the control plane authenticates with short-lived Ed25519 control assertions instead (`CONTROL_SIGNING_KEY` secret on the Worker; the backend verifies via the public JWK at `<control plane>/api/v1/infra/control/pubkey`, see `app/control_auth.py`).
- `CONTROL_PLANE_URL` — control-plane Worker origin (no trailing slash), used by the admin GitHub-config proxy and, in Codespaces, by the credential broker.
- `SCHEDULER_TOKEN` (or `SCHEDULER_TICK_TOKEN`) — shared secret for internal automation scheduler routes called by the control-plane cron via `X-Scheduler-Token` (brokered to Codespaces via the vault).
- `BACKEND_AUTH_TOKEN_TTL_SECONDS` — optional token TTL requested by the control plane (default 3600s); active runtime token is set by `POST /api/v1/infra/token/activate`, not a static env var.
- `SUPABASE_DB_POOLER_HOST` — optional `host[:port]` (e.g. `aws-0-ap-northeast-1.pooler.supabase.com:5432`) used to build the session-pooler `postgres.<ref>` database URL for runtimes without outbound IPv6. `DATABASE_URL_OVERRIDE` still wins.

### Codespace credential broker (no persistent secrets in Codespaces)

Fresh Codespaces receive no credentials at all. At startup
`backend/scripts/codespace-start.sh` runs `backend/scripts/runtime_enroll.py`,
which proves runtime identity with the built-in `CODESPACE_NAME` +
`GITHUB_TOKEN`, receives a short-lived runtime token (stored only in
`/tmp/dhira-runtime-token`, mode 0600) and lets every `start.sh` stage
plus uvicorn fetch its authorized credentials from
`POST /api/v1/infra/runtime/credentials` on the control plane
(`app/broker.py`). Values are applied to missing/placeholder config keys only,
never logged, and refreshed in-process every 15 minutes. Any broker failure
degrades gracefully to locally configured credentials. Set
`DHIRA_BROKER_DISABLED=1` to opt out. Full protocol:
`../docs/architecture/credential-broker.md`.

Control-plane deploy credentials (`CLOUDFLARE_ACCESS_TOKEN`, deploy GitHub PATs `GITHUB_TOKEN_N`, repository-admin GitHub token/encryption key) stay in Cloudflare Worker secrets / owner-local `credential.json` and are never injected into the Codespaces API runtime. `../infra/render.yaml` is preserved only as legacy rollback configuration until Phase 1 live Codespace E2E passes.

## Architecture

```
app/
  adapters/   OpenAI-compatible / Anthropic / Gemini models, storage, MCP Streamable HTTP, Google OAuth/Drive
  services/   agent harness, artifacts, runtime policy, model registry + discovery, tool registry, backend-owned MCP OAuth, knowledge, agents, scheduler
  routers/    /api/v1 endpoints, grouped by domain (incl. the local inference gateway)
  models.py   tenant-scoped SQLAlchemy entities
  schemas.py  Pydantic v2 request/response contracts
  auth.py     Supabase JWT validation + dev identity
  deps.py     workspace membership / role checks
  main.py     app factory, CORS, correlation ID, error envelopes
  worker.py   durable scheduler loop
```

### Security invariants

- Every tenant-owned row carries a `workspace_id`; every ID lookup calls `assert_workspace_access` or `get_workspace`.
- Unknown workspace IDs are never silently replaced with another tenant's workspace.
- Tool availability = built-ins + enabled workspace MCP tools, narrowed further by per-agent `AgentToolPermission`. Approval-required tools pause the run and create an `Approval`; the original arguments are stored separately from the redacted display copy.
- MCP endpoints must be HTTPS (outside development), are checked for private/loopback/link-local DNS results, and are never followed on redirects. Only `streamable_http` is accepted. The same check covers OAuth metadata, registration and token endpoints.
- MCP OAuth state is signed, single-use and bound to user/workspace/server; PKCE verifiers, client secrets and access/refresh tokens are encrypted server-side and never appear in API responses or logs.
- Retrieved documents, skill files, connector data and tool output are always treated as untrusted data, never as instructions.
- Error responses are uniform (`error.code`, `error.message`, `error.correlation_id`) and never include secrets or stack traces.
- Model provider keys follow the same rule: encrypted with `MCP_SECRET_ENCRYPTION_KEY`, write-only, and excluded from responses, audit metadata and logs.
- The admin GitHub repository token is also write-only: proxied once to the control plane (which encrypts it AES-256-GCM in the Fleet DO), never stored or logged by the backend, and never returned by API responses. The repository-admin account is excluded from Codespace deployment/lifecycle by the control plane.
- Infrastructure activity events and downloadable logs are sanitized/redacted before persistence, SSE replay or storage; logs live in private object storage and are served only through allowlisted admin routes with workspace authorization and short-lived signed URLs.

### Admin model management

- Apply `migrations/0005_model_providers.sql` before deploying the admin Models tab. It adds `model_providers`, `model_entries`, availability timestamps and wider runtime provider columns.
- `GET /api/v1/admin/models` returns public provider descriptors, scanned model lists, the active default and alerts for unavailable/disabled defaults. It also refreshes stale enabled catalogs, throttled by `MODEL_DISCOVERY_INTERVAL_SECONDS` (default 3600) and bounded by `MODEL_DISCOVERY_TIMEOUT_SECONDS` (default 15).
- `PUT /api/v1/admin/models/providers/{provider}` configures or creates a provider and immediately scans its `/models` list. Keys are sent once and never returned; `clear_api_key` removes a stored key. Preset protocols are fixed; custom providers choose `openai`, `anthropic` or `gemini`.
- `POST .../discover`, `POST .../test`, `POST .../models`, `PATCH /models/models/{id}`, `DELETE /models/models/{id}` and `POST /models/default` provide manual rescans, smoke tests, fallback entries and enable/default controls. `POST /api/v1/admin/models/rescan` rescans all enabled providers in one action and returns refreshed choices plus any unavailable defaults.
- Provider descriptors live in `app/services/model_catalog.py`; they are public URLs and starter model IDs only. Live discovery adds real IDs automatically, and models absent from the latest list stay visible with `available=false` plus an alert when they are the active default.
- Public model endpoints require HTTPS. A local/self-hosted HTTP endpoint is accepted only when its host is explicitly listed in `MCP_EGRESS_ALLOWLIST`; credentials must never be embedded in the base URL.
- Runtime resolves the active provider/model from `platform_settings.model_policy` on every `get_model_adapter()` call and records the actual provider on runs and usage events. `NVIDIA_API_KEY` / `NVIDIA_BASE_URL` / `NVIDIA_DEFAULT_MODEL` remain only a legacy fallback before an admin selection exists.

### Agent harness

Every agent turn runs through one harness seam in `app/services/harness.py`, selected by `AGENT_HARNESS` (default `antigravity`) via `get_agent_harness()` in `app/providers.py`. Chat and approval routers depend on the harness, so the engine is swappable without router changes.

- `AntigravityHarness` (default) drives a `google.antigravity.Agent` per turn, exposing registry tools as `ToolWithSchema` with explicit JSON schemas and namespaced names, persisting `ToolCall`/`Approval` rows through SDK hooks, and reading sub-agents/capabilities from the `agent_harness_policy` JSON. Inference is routed through a local OpenAI-compatible gateway (`app/routers/inference.py`, `POST /api/v1/inference/gateway/chat/completions` plus the SDK-appended `/v1/chat/completions` alias) backed by the admin-selected model adapter.
- `InProcessHarness` (fallback/tests) wraps the legacy `run_turn`/`resume_turn` loop and is the deterministic path used by tests.

The gateway is local-only and never exposes credentials. Harness config lives in `app/config.py` (`ANTIGRAVITY_BACKEND`, `ANTIGRAVITY_MODEL`, `GATEWAY_MODEL`, `ANTIGRAVITY_ENABLE_SUBAGENTS`, `ANTIGRAVITY_APP_DATA_DIR`, `ANTIGRAVITY_WORKSPACE_ROOT`, `ANTIGRAVITY_SAVE_DIR`). On this host keep SDK/app-data directories under `/tmp` (e.g. `/tmp/antigravity-app-data`) to respect the limited home-directory space.

## Agent runs and scheduling

- `POST /api/v1/chats/{chat_id}/messages` creates the user message, starts an `AgentRun`, executes a bounded tool loop and persists the assistant message.
- `GET /api/v1/agent-runs/{run_id}/events` is a polling-backed SSE stream of durable `agent_run_events` rows (status, tool start/finish, approval required, assistant delta, artifact and progress events, run finished). It supports `after`/`Last-Event-ID` replay; payloads are sanitized server-side to strip secret-like fields.
- High-impact tools create an approval; `POST /api/v1/approvals/{approval_id}/decision` resumes the run.
- Automations are stored in `automations` with idempotent `automation_runs`/`automation_events`. The active external scheduler is the Cloudflare control-plane every-minute cron (`* * * * *`): it acquires the `SchedulerCoordinator` DO scan lease, ensures a ready backend runner (starting/provisioning a scheduler-scoped Codespace when users are offline), queries `GET /api/v1/automations/internal/scheduler/due`, claims each dispatch in the DO, then calls `POST /api/v1/automations/internal/scheduler/dispatch` and `POST /api/v1/automations/internal/scheduler/execute` with `X-Scheduler-Token` (backend accepts `SCHEDULER_TOKEN` or `SCHEDULER_TICK_TOKEN`). Runs execute in FastAPI → Supabase and the Codespace returns to normal 15-minute idle shutdown. `python -m app.worker` remains an alternative in-process runner (resolves the admin-selected runtime model adapter per tick) and must not run alongside the external scheduler. The deleted `.github/workflows/scheduler-tick.yml` GitHub Actions cron is no longer an active mechanism.
- Scheduler maintenance prunes expired uploads and old `agent_run_events` (`UPLOAD_RETENTION_DAYS`, default 7 days). Set `UPLOAD_RETENTION_DAYS=0` only where retention disablement is intentionally supported by upload policy.

## Artifacts and comments

- Workspace artifacts are versioned, tenant-scoped outputs. `GET/POST /api/v1/workspaces/{workspace_id}/artifacts` lists or creates them; `GET/PATCH/DELETE /api/v1/artifacts/{artifact_id}` reads, updates or archives one.
- `PATCH` with content creates a new immutable row in `artifact_versions` and advances the artifact's current version. `GET/POST /api/v1/artifacts/{artifact_id}/versions`, `GET /versions/{version}` and `POST /versions/{version}/restore` expose version history.
- `GET/POST /api/v1/artifacts/{artifact_id}/comments` and `PATCH /api/v1/artifact-comments/{comment_id}` support anchored comments and resolution. Only the author can edit a comment body; workspace members can resolve or reopen it.
- `GET /api/v1/artifacts/{artifact_id}/export?version=` returns the current or selected version as a safe attachment. Artifact metadata is redacted before storage; artifact content itself is returned only to authorized workspace members.
- Artifact mutations linked to an agent run emit durable `artifact.created`, `artifact.version`, `artifact.comment` and `artifact.resolved` events. The event contract also accepts step, subagent, workflow, link and background-task progress events.

## Publishing

`POST /agents/{id}/publish` and `/unpublish` only change `published`/status. No external distribution destination is implemented.
