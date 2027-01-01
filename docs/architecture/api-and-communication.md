# DHIRA — API & Communication

**Status:** Finalized
**Key principle:** Direct client-to-Codespaces routing after provisioning; Cloudflare is control plane only

---

## 1. Communication Topology

```
┌─────────────┐      control-plane API      ┌──────────────────────┐
│   Client    │◄───── tokens, URLs ─────────│  Cloudflare Workers  │
│  (Flutter)  │      (discovery, bootstrap) │   (control plane)    │
└──────┬──────┘                             └───────────┬───────────┘
        │ direct REST + SSE (authenticated)             │
        │ (NOT proxied by edge Worker)                  │ provisioning, health
        │                                               │ token bootstrap
        ▼                                               ▼
┌─────────────────────────────────────────────────────────────────┐
│   GitHub Codespaces — Python AI Backend (port 8000)             │
│   /api/v1/* — all application API routes                        │
│   SSE /agent-runs/{run_id}/events                               │
│   BACKEND_AUTH_TOKEN validation (per-request)                   │
└─────────────────────────────────────────────────────────────────┘
```

Cloudflare Workers do NOT proxy chat messages or SSE streams. They only handle provisioning, token issuance, health monitoring, and admin APIs. The edge Worker handles public routes + infra/discovery proxying, not chat proxying.

---

## 2. Two API Layers

### 2.1 Control-Plane API (Cloudflare Workers)

Infrastructure supervision endpoints — never exposed to ordinary chat clients (admin routes accept `Authorization: Bearer <ADMIN_TOKEN>` or a verified Supabase user JWT whose email is in the Worker's `ADMIN_ALLOWED_EMAILS` — the Admin Panel path; bootstrap routes require a verified Supabase user JWT):

| Method | Path | Auth | Purpose |
|--------|------|------|---------|
| GET | `/api/v1/infra/health`, `/health`, `/` | None | Control plane health |
| POST | `/api/v1/infra/bootstrap` | User Supabase JWT | Discover/claim user runner; `202` pending or `200` ready `{backend_url, token, expires_at, token_expires_at, ttl_seconds}` |
| POST | `/api/v1/infra/bootstrap/revoke` | User Supabase JWT | Revoke caller's backend token |
| GET | `/api/v1/infra/runners` | ADMIN_TOKEN | List runner registry entries (DO) |
| GET | `/api/v1/infra/runners/{id}` | ADMIN_TOKEN | Get runner state (DO authoritative) |
| POST | `/api/v1/infra/runners` | ADMIN_TOKEN | Provision Codespace (DO lease prevents duplicates; async `202`) |
| DELETE | `/api/v1/infra/runners/{id}` | ADMIN_TOKEN | Delete runner state |
| POST | `/api/v1/infra/runners/{id}/start` | ADMIN_TOKEN | Start existing Codespace (async) |
| POST | `/api/v1/infra/runners/{id}/stop` | ADMIN_TOKEN | Stop Codespace + revoke token |
| GET/POST | `/api/v1/infra/runners/{id}/health` | ADMIN_TOKEN | Health check / activity heartbeat |
| POST | `/api/v1/infra/tokens/issue` | ADMIN_TOKEN | **Token bootstrap handshake**: generate + register token with backend, return to client |
| POST | `/api/v1/infra/tokens/revoke` | ADMIN_TOKEN | Revoke token (explicit, regardless of TTL) |
| GET/POST | `/api/v1/infra/accounts` | ADMIN_TOKEN | List accounts or register/refresh deploy accounts (`pat_index`; secrets rejected in body) |
| POST | `/api/v1/infra/accounts/refresh` | ADMIN_TOKEN | Refresh deploy-account eligibility/repository access |
| GET | `/api/v1/infra/fleet/stats\|runners\|accounts` | ADMIN_TOKEN | Fleet views (admin account excluded from deployable selection) |
| GET | `/api/v1/infra/operations`, `/operations/{id}` | ADMIN_TOKEN | Durable operation outbox/events |
| POST | `/api/v1/infra/operations/sync`, `/operations/{id}/flush` | ADMIN_TOKEN | Sync pending operations and flush logs to backend |
| GET | `/api/v1/infra/scheduler/stats` | ADMIN_TOKEN | Scheduler DO state/stats |
| GET/PUT/DELETE | `/api/v1/infra/github/config` | ADMIN_TOKEN | Manage private-repository admin account/email/write-only token |

### 2.2 Python Backend API (Codespaces)

Preserved existing `/api/v1/*` routes plus Phase 1 infrastructure/automation/internal routes:

| Domain | Endpoints |
|--------|-----------|
| Chat | `/chats`, `/messages`, `/agent-runs`, `/agent-runs/{id}/events` (SSE) |
| Models | `/models`, `/models/providers/*`, `/models/default` |
| Admin | `/admin/access`, `/admin/models`, `/admin/tools`, `/admin/sandboxes`, `/admin/monitor`, `/admin/storage` |
| Admin infra | `/admin/infra/operations`, `/admin/infra/operations/{id}`, `.../events`, `.../events/stream` (SSE replay), `.../logs/{log\|txt\|json}`, `.../logs/{fmt}/download`, `.../logs/live`, `.../flush`, `/admin/infra/github/config` (GET/PUT/DELETE) |
| Uploads | `/uploads`, `/uploads/presign`, `/uploads/{id}/complete` |
| Agents | `/agents`, `/agent-versions` |
| Artifacts | `/artifacts` |
| Skills | `/skills` |
| MCP | `/mcp/*` |
| Connectors | `/connectors/*` |
| Knowledge | `/knowledge/*` |
| Schedules | `/scheduled-tasks/*` |
| Approvals | `/approvals/*` |
| Tenancy | `/workspaces`, `/organisations` |
| Profile | `/profile` |
| API Keys | `/api-keys` |
| Health | `/health`, `/ready` |
| UI Interactions | `/ui-interactions/*` |
| Infra | `/infra/register`, `/infra/token/activate`, `/infra/token/revoke`, `/infra/token/status`, `/infra/activity`, `/infra/activity/heartbeat`, `/infra/operations`, `/infra/events`, `/infra/events/import`, `/infra/operations/{id}/complete`, `/infra/operations/{id}/flush`, `/infra/logs/flush`, `/infra/internal/shutdown` |
| Automations | `/automations`, `/automations/{id}`, `/automations/{id}/pause`, `/automations/{id}/resume`, `/automations/{id}/run-now`, `/automations/{id}/runs`, `/automations/{id}/runs/{run_id}/events`, `/automations/internal/scheduler/due`, `/automations/internal/scheduler/dispatch`, `/automations/internal/scheduler/execute` |

**All user-facing backend `/api/v1/*` routes require both:**

- `Authorization: Bearer <supabase_jwt>` — user identification (existing auth.py)
- `X-Backend-Auth-Token: <backend_token>` — active registered backend access token (middleware in main.py, expiry + revocation enforced)

**Control-plane bootstrap/shutdown routes** (`/api/v1/infra/*` including `/register`, `/token/activate|revoke|status`, `/activity`, `/activity/heartbeat`, operation/event ingestion, `/internal/shutdown`) require `Authorization: Bearer <ADMIN_TOKEN>` instead. Internal scheduler routes (`/api/v1/automations/internal/scheduler/*`, `/api/v1/scheduled/internal/scheduler/*`, `/api/v1/internal/scheduler/tick`) require `X-Scheduler-Token` matching `SCHEDULER_TOKEN` or `SCHEDULER_TICK_TOKEN`. Public paths are `/`, `/health`, `/ready`.

---

## 3. Client Bootstrap Flow (with Token Handshake)

1. Client opens Flutter app at `https://dhira.pages.dev/app/`
2. App has no hardcoded backend URL in production (`API_BASE_URL` unset); build supplies only non-secret `CONTROL_PLANE_URL`
3. Client authenticates with Supabase (Google) and calls `POST /api/v1/infra/bootstrap` via the edge proxy to the control plane with its Supabase user JWT
4. Control plane:
   - Checks `CodespaceFleetCoordinator` DO (authoritative, KV cache) for the user's runner
   - If starting/provisioning needed: claims runner via DO lease; verifies repository access (only eligible deploy accounts; repository-admin account/token rejected; inaccessible accounts become `authorization_status=ineligible`, `eligibility=ineligible`, `usage_info.repository_access=false`)
   - If `STOPPED`: starts existing Codespace asynchronously; if missing: provisions new 2-core private-repo Codespace asynchronously
   - Returns `202 { status, runner_id, operation_id }` (with current stage when in progress) while lifecycle runs
   - After Codespace startup: discovers forwarded URL, verifies `GET <backend-url>/health` **and** `/ready`
   - **Token bootstrap handshake:** generates cryptographically random `BACKEND_AUTH_TOKEN`, calls `POST <backend-url>/api/v1/infra/token/activate` with `Authorization: Bearer <ADMIN_TOKEN>`, backend stores/activates token with TTL; control plane stores token hash in Fleet DO (KV cache) and marks `READY`
   - Returns `200 { backend_url, token, expires_at, token_expires_at, ttl_seconds }` to the authenticated bootstrap caller
5. Client polls too-many-requests-safe until ready; stores token in memory (not localStorage — `flutter_secure_storage` where available); logout/cancel can call `POST /api/v1/infra/bootstrap/revoke`
6. Client connects **directly** to Codespaces backend for all subsequent API calls (REST/chat/SSE/tasks/files); Workers do not proxy them

---

## 4. Authentication

### Token Validation (Python Backend)

Two separate authentication layers on every `/api/v1/*` request:

**Layer 1 — Backend access control** (`X-Backend-Auth-Token` header):
Enforced by middleware in `backend/app/main.py`:
1. Skip public paths (`/`, `/health`, `/ready`) and CORS preflight; skip internal scheduler routes (they use `X-Scheduler-Token` dependency check)
2. For bootstrap/ingest/shutdown routes (`/api/v1/infra/*` and `/api/v1/internal/shutdown`): require control-plane authentication — an Ed25519 control assertion (`X-Control-Assertion`, verified by `app/control_auth.py`) or the legacy `Authorization: Bearer <ADMIN_TOKEN>` constant-time compare
3. For all other `/api/v1/*` routes: require `X-Backend-Auth-Token` matching active registered token
4. Reject if token is revoked (`token_revoked`) or expired (`token_expires_at`)
5. If no backend auth token is active yet (initial bootstrap/dev mode): allow all until activation

**Layer 2 — User identification** (`Authorization: Bearer` header):
Handled by existing `auth.py get_current_user`:
1. Read `Authorization: Bearer <supabase_jwt>` (or `X-API-Key`)
2. Validate Supabase JWT (HS256 or RS256/ES256 via JWKS)
3. Check admin allowlist (`ADMIN_ALLOWED_EMAILS`) for admin routes
4. Ensure profile exists in database

Both layers must pass for user-facing requests. Admin infra routes under `/api/v1/admin/infra/*` additionally use `require_google_admin` (allowlisted admin) and validate workspace access for workspace-scoped operations. The GitHub config proxy routes call the control plane with the shared `ADMIN_TOKEN` and `CONTROL_PLANE_URL`; the GitHub token is write-only and never returned or audited.

### Token Lifecycle (Cloudflare Control Plane + Python Backend)

| Step | Actor | Action |
|------|-------|--------|
| 1 | Control plane | Generate cryptographically random token at Codespace readiness |
| 2 | Control plane → Backend | `POST /api/v1/infra/token/activate` with an Ed25519 control assertion (`X-Control-Assertion`); legacy deployments may send `Authorization: Bearer <ADMIN_TOKEN>`; body `{ token, ttl_seconds }` |
| 3 | Backend | Validate the assertion (signature/expiry/action/body-hash/replay) or legacy admin token, store/activate token in app state with TTL + expiry |
| 4 | Backend → Control plane | Return `{ ok: true, token_expires_at }` |
| 5 | Control plane | Store token hash in Fleet DO token sessions (authoritative; KV cache) with `expires_at`; plaintext never persisted/logged |
| 6 | Control plane → Client | Return plaintext token (Flutter bootstrap, memory only) |
| 7 | Client → Backend | Send `X-Backend-Auth-Token: <token>` on each request |
| 8 | Backend middleware | Validate: token active, not expired, not revoked |
| 9 | Control plane (shutdown) | `POST /api/v1/infra/token/revoke` — explicit revocation regardless of TTL |
| 10 | Backend | Clear active token, mark revoked |

| Property | Value |
|----------|-------|
| Generation | Cryptographically random (Worker `crypto.getRandomValues` / `secrets.token_urlsafe`) |
| Lifetime | Configurable via `BACKEND_AUTH_TOKEN_TTL_SECONDS` (default 3600s = 1 hour) |
| Binding | Bound to specific Codespace runner + user/workspace bootstrap session |
| Revocation | **Explicit** — control plane calls backend revoke endpoint; bootstrap caller can `POST /api/v1/infra/bootstrap/revoke` |
| Expiry enforcement | Backend checks `token_expires_at` on every request |
| Persistence | Only SHA-256 hash stored in Fleet DO (+ KV cache); plaintext returned once to memory |
| Exposure | Never in source, never in logs, never in URL |
| Storage | Frontend memory only (`flutter_secure_storage` preferred) |
| Header | `X-Backend-Auth-Token` (separate from `Authorization: Bearer`) |

### Rate Limiting

- Edge proxy Worker: optional per-IP fixed-window rate limiting via `RATE_LIMIT_KV` (defaults `RATE_LIMIT_MAX_REQUESTS=120`, `RATE_LIMIT_WINDOW_SECONDS=60`; fail-open if KV unavailable)
- Backend: per-token rate limiting (in-memory counter, resets on restart)
- Admin endpoints: stricter limits

### CORS

- Edge proxy: `ALLOWED_ORIGINS` comma-separated allowlist when set; otherwise reflects the request `Origin` (or `*` when absent). Bearer-based auth, credentials intentionally not enabled on dynamic origins.
- Backend: `allowed_origins` from config (default `http://localhost:8080`; production uses `https://dhira.pages.dev`).
- Allowed headers include `authorization, content-type, accept, cache-control, x-correlation-id, x-api-key, x-backend-auth-token, last-event-id`
- Methods: `GET, POST, PUT, PATCH, DELETE, OPTIONS`

---

## 5. Streaming (SSE)

### Endpoint

`GET /api/v1/agent-runs/{run_id}/events` — durable SSE run events

**Format (preserved from existing implementation):**
```
id: {seq}
event: {type}
data: {json({"seq","run_id","type",**payload})}
```

**Event types:** `run.status`, `run.finished`, `assistant.delta`, `assistant.thinking`, `tool.started`, `tool.finished`, `approval.required`, `ui.request/response/update`, `artifact.*`, `step.*`, `subagent.*`, `workflow.*`, `link.*`, `background_task.*`

**Client consumption:**
- Flutter `ApiClient.streamEvents()` with `Last-Event-ID` support for replay
- Reconnection on network interruption with cursor resume
- Token included in SSE connection headers (`X-Backend-Auth-Token`)

### Streaming Authentication

- `BACKEND_AUTH_TOKEN` sent in `X-Backend-Auth-Token` header on SSE connection
- Backend validates token before establishing stream (middleware)
- Token revocation mid-stream: backend rejects subsequent requests with 401
- SSE traffic is **direct** client-to-Codespace — never proxied by edge Worker

---

## 6. Error Handling

| Status | Meaning | Client Action |
|--------|---------|---------------|
| 401 | Invalid/expired/revoked backend auth token | Re-bootstrap from control plane |
| 403 | Workspace authorization failure | Show error, no retry |
| 404 | Resource not found | Show error |
| 409 | Conflict (shutdown refused due to active work, duplicate task) | Wait, retry later |
| 429 | Rate limited | Backoff, retry after delay |
| 502 | Backend unavailable | Request new runner from control plane |
| 503 | Admin not configured / no backend | Show setup message |
| 504 | Gateway timeout | Retry, check runner health |

All errors return JSON envelope: `{"error": {"code", "message", "correlation_id", ...details}}` with `X-Correlation-ID` header.

---

## 7. Direct Routing Security

**Mandatory controls:**

- ✅ Short-lived authentication (BACKEND_AUTH_TOKEN, configurable TTL)
- ✅ Token bootstrap handshake (control plane registers token with backend before returning to client)
- ✅ User and workspace authorization (server-side, never trust frontend workspace IDs)
- ✅ Runner/session binding (token bound to specific Codespace)
- ✅ Request authorization (per-endpoint role checks)
- ✅ Rate limiting (edge + backend)
- ✅ CORS restrictions (only Pages origin)
- ✅ Origin validation (check `Origin`/`Referer` headers)
- ✅ Secure streaming authentication (token on SSE connection)
- ✅ Task ownership validation (user owns chat/workspace)
- ✅ Token revocation (explicit on shutdown + expiry)
- ✅ Replay protection (correlation IDs, short token lifetime)
- ✅ **No chat/SSE proxying through edge Worker** — direct client-to-Codespace only
- ✅ Repository-admin GitHub account/token isolated from deploy selection and Codespace lifecycle (write-only, encrypted AES-256-GCM in Fleet DO)
- ✅ Private repository access required before provisioning (inaccessible accounts marked ineligible)
- ✅ Infra events/logs sanitized/redacted before persistence, SSE replay and private signed downloads

**What is NOT exposed:**
- ❌ Administrative lifecycle endpoints (`/api/v1/infra/*`) to ordinary clients
- ❌ GitHub tokens (deploy PATs or repository-admin token/ciphertext) or admin GitHub login credentials
- ❌ Cloudflare infrastructure credentials
- ❌ Tigris credentials (presigned URLs only, short-lived)
- ❌ Supabase database connection strings
- ❌ Persistent application credentials (`DATABASE_URL`, `TIGRIS_*`, AI provider keys) — never confused with `BACKEND_AUTH_TOKEN`

---

## 8. Port Forwarding (Codespaces)

- Port 8000: FastAPI backend
- Visibility: the forwarded port must be reachable by the browser for direct client access; the control plane discovers the URL via GitHub Codespaces ports API with a deterministic `https://<codespace>-8000.app.github.dev` fallback
- Authentication: active `BACKEND_AUTH_TOKEN` on all API routes (port visibility ≠ auth); bootstrap/shutdown routes require `ADMIN_TOKEN`
- After restart the control plane re-discovers the forwarded URL and verifies `/health` + `/ready` before marking `READY`

**Trade-off:** A publicly forwarded port means anyone with the URL can reach the backend, but without a valid `X-Backend-Auth-Token` they get 401 on all `/api/v1/*` routes. Health endpoints remain public and expose no secrets. Use private forwarded visibility with authenticated access where supported, and never expose admin/GitHub credentials in runtime env.

---

## 9. AI Agent Tool Access for Automations

AI agents (Antigravity SDK agent runs) can create, manage, and execute automations through built-in tools. These tools are registered in the tool registry (`builtin:*` namespace) and are available to agents in both chat and agent runs.

### Available Automation Tools

| Tool | Description | Approval Required |
|------|-------------|-------------------|
| `builtin:list_automations` | List all automations in the current workspace with schedule and status | No |
| `builtin:create_automation` | Create a new scheduled automation (hourly, daily, weekly, monthly, one-time) | No |
| `builtin:pause_automation` | Pause (disable) a scheduled automation | No |
| `builtin:resume_automation` | Resume (enable) a paused automation; recalculates next run time | No |
| `builtin:run_automation_now` | Run an automation immediately (one-time execution, bypasses schedule) | No |
| `builtin:list_automation_runs` | List execution history for an automation (status, errors, retries) | No |

### Tool Discovery

Automation tools are advertised to agents when the user's message hints at scheduling concepts (automation, schedule, recurring, cron, timer, daily, weekly, monthly, hourly, one-time, run now, pause, resume). Chat-scope gating uses the `automation_scheduling` category hints in `tools.py`.

### Workspace Isolation

All automation tools enforce workspace isolation — agents can only create, manage, and execute automations within their own workspace. Cross-workspace access is rejected at the database level.

### Example Agent Workflow

An agent can:
1. `builtin:list_automations` — discover existing automations
2. `builtin:create_automation` — create a daily automation that runs a reporting agent at 9 AM UTC
3. `builtin:list_automation_runs` — check execution history and results
4. `builtin:pause_automation` / `builtin:resume_automation` — manage the automation lifecycle
5. `builtin:run_automation_now` — trigger an immediate execution for testing

---

## 10. Admin GitHub Configuration API

**Backend proxy (Flutter-facing, allowlisted admin + backend auth token):**

| Method | Path | Body/Response |
|--------|------|---------------|
| GET | `/api/v1/admin/infra/github/config` | `{ ok, config: AdminGitHubConfigPublic }` — sanitized public status only; nil token/ciphertext |
| PUT | `/api/v1/admin/infra/github/config` | Body `{ admin_login, repository, email, token? }`; token optional/write-only (omit to keep existing); response `{ ok, config, repository_access_verified: true, token_write_only: true }` |
| DELETE | `/api/v1/admin/infra/github/config` | `{ ok, deleted, config }` — clears stored admin config |

- Backend calls `CONTROL_PLANE_URL/api/v1/infra/github/config` with `Authorization: Bearer <ADMIN_TOKEN>`.
- Control plane validates: token `/user` login equals `admin_login`; repository normalized to `owner/repo`; repository `private=true`; token `permissions.admin=true`.
- Encrypts token AES-256-GCM in Fleet DO (`GITHUB_CONFIG_ENCRYPTION_KEY`, fallback `ADMIN_TOKEN`); response never includes token/ciphertext.
- Saving/refresh marks matching fleet accounts `role=repository_admin` / ineligible (`usage_info.repository_admin=true`, `deployment_blocked=true`); `/_do/account/select`, `record-provisioning` and admin config errors return `409 admin_account_not_deployable` where applicable. Shutdown skips admin credentials with sanitized `repository_admin_excluded: true` event.
- Backend audit metadata records repository/admin login/flags (`admin_access_updated` boolean) only; upstream 400/404/409/422/429 propagate with same status, other upstream failures return 502, unset config returns 503 `control_plane_not_configured`.

---

## 11. Admin Infrastructure Activity & Logs API

**Backend admin routes (allowlisted admin + backend auth token; workspace-scoped ops also enforce workspace access):**

| Method | Path | Purpose |
|--------|------|---------|
| GET | `/api/v1/admin/infra/operations` | List/filter operations (`runner_id`, `operation_id`, `status`, `operation_type`, `after`, `limit`) |
| GET | `/api/v1/admin/infra/operations/{operation_id}` | Operation summary + endpoint links |
| GET | `/api/v1/admin/infra/operations/{operation_id}/events?after=&limit=` | Ordered persisted sanitized events |
| GET | `/api/v1/admin/infra/operations/{operation_id}/events/stream` | SSE replay/reconnect using `after`/`Last-Event-ID`; ends with `stream.end` |
| GET | `/api/v1/admin/infra/operations/{operation_id}/logs/live?format=log\|txt\|json` | Inline rendered log |
| GET | `/api/v1/admin/infra/operations/{operation_id}/logs/{fmt}` | JSON with short-lived signed/private URL (or inline if local storage; `?redirect=true` redirects) |
| GET | `/api/v1/admin/infra/operations/{operation_id}/logs/{fmt}/download` | Attachment download (private/signed via StorageAdapter) |
| POST | `/api/v1/admin/infra/operations/{operation_id}/flush` | Flush events to private log object |

Control plane ingestion (with `Authorization: Bearer <ADMIN_TOKEN>`): `POST /api/v1/infra/register`, `/operations`, `/events`, `/events/import`, `/operations/{id}/complete`, `/operations/{id}/flush`, `/logs/flush`; read `GET /api/v1/infra/operations`, `/operations/{id}`, `/activity`, `/token/status`.

Events are redacted before persistence/rendering; downloadable logs are private and retention-pruned. Admin GET reads are idle-neutral so polling history never prevents idle shutdown.