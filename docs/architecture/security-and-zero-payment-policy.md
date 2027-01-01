# DHIRA — Security & Zero-Payment Policy

**Status:** Finalized
**Zero-payment compliance:** All services verified free-tier, no credit card required to start

---

## 1. Security Model

### 1.1 Trust Boundaries

| Boundary | Trust Level | Controls |
|----------|-------------|----------|
| Client (Flutter web) | Untrusted | Token auth, workspace authorization, CORS, input validation |
| Edge proxy (Worker) | Semi-trusted | CORS, optional rate limiting, auth passthrough, no business logic, never proxies chat/SSE |
| Control plane (Worker + Durable Objects) | Trusted | Fleet/runner/scheduler state (DO authoritative), encrypted admin GitHub config, deploy/admin tokens, KV cache write access |
| Codespaces backend | Trusted | Runtime token validation, workspace access, Antigravity SDK, Supabase connection, sanitized infra event/log ingestion |
| Supabase PostgreSQL | Trusted | Server-side only, never exposed to client |
| Tigris storage | Trusted | Server-side keys, presigned URLs for client |

### 1.2 Secrets Management

| Secret | Where stored | Never exposed |
|--------|-------------|---------------|
| Deploy GitHub PAT (`codespace` scope) | Cloudflare Worker secret (`GITHUB_TOKEN_N`) | Client, logs, source code, database; owner sets with `wrangler secret put`, never accepted in API bodies |
| Admin GitHub PAT (repository management) | Admin panel → backend proxy → control plane; encrypted AES-256-GCM in Fleet DO `github_admin_config` (`GITHUB_CONFIG_ENCRYPTION_KEY`, fallback `ADMIN_TOKEN`) | Client after submit (write-only), logs, source, API responses, audit metadata; never used for Codespace lifecycle |
| Cloudflare API / account tokens | Owner local `credential.json` / deploy environment | Client, logs, source, Codespaces runtime |
| `ADMIN_TOKEN` | Cloudflare Worker secret; backend runtime env (shared for control-plane/server bootstrap + admin proxy) | Client, logs, source; never placed in CLI args or responses |
| `SCHEDULER_TOKEN` (or `SCHEDULER_TICK_TOKEN`) | Cloudflare Worker secret; backend runtime env | Client, logs, source; sent only as `X-Scheduler-Token` on internal scheduler routes |
| `BACKEND_AUTH_TOKEN` | Fleet DO token hash (authoritative, KV cache), frontend memory | Plaintext never persisted/logged; runtime value only in backend process memory after `/infra/token/activate` |
| Tigris access keys | Codespaces runtime secrets | Client, source, GitHub/Cloudflare lifecycle code |
| Supabase database password | Codespaces runtime secrets | Client, source code, logs |
| Supabase JWT secret | Codespaces runtime secrets / Worker user-JWT validation | Client, source code, logs |
| D1 connection string | N/A — not used | N/A |

**Rules:**
- ✅ Secrets remain server-side
- ✅ GitHub tokens never exposed to clients
- ✅ Cloudflare credentials never hardcoded
- ✅ Tigris credentials protected (presigned URLs only)
- ✅ Supabase credentials protected (never in client code)
- ✅ Runtime tokens short-lived and revocable
- ✅ No secrets or private chain-of-thought in logs

### 1.3 Token Lifecycle (`BACKEND_AUTH_TOKEN`)

```
Generation (cryptographically random, secrets.token_urlsafe)
    │
    ▼
Register with backend: POST /api/v1/infra/token/activate (Authorization: Bearer ADMIN_TOKEN)
    │
    ▼
Backend stores token + expiry in app memory; control plane stores only hash in Fleet DO (KV cache)
    │
    ▼
Return plaintext to bootstrap caller (Flutter memory only)
    │
    ▼
Client sends on every backend request (X-Backend-Auth-Token header)
    │
    ▼
Backend middleware validates active + expiry + revocation; Authorization: Bearer remains Supabase user JWT
    │
    ▼
On shutdown: control plane calls POST /api/v1/infra/token/revoke, hash marked revoked in DO; backend rejects token
    │
    ▼
On restart: generate fresh token, old token permanently invalid
```

**Token properties:**
- New credential per runtime session (never reused)
- Limited lifetime (configurable via `BACKEND_AUTH_TOKEN_TTL_SECONDS`, default 3600s / 1 hour, or until shutdown)
- Bound to runner ID + bootstrap user/workspace
- Explicit revocation support (bootstrap revoke + shutdown)
- Expiry enforcement (backend checks active token and expiry on every request)
- Never one permanent shared token for all sessions
- Plaintext never persisted in KV/DO, logs, activity events or downloadable logs

**Admin GitHub configuration and repository access:**
- Admin GitHub account/token is entered only in the admin UI and proxied through `GET/PUT/DELETE /api/v1/admin/infra/github/config`; PUT accepts the token once, responses expose only `token_configured` and `token_write_only` status.
- Validation requires login match against `GET /user`, repository normalization to `owner/repo`, repository `private=true`, and token `permissions.admin=true`.
- The repository-admin account is excluded from deploy selection, provisioning records and shutdown; `role=repository_admin` or a matching login is blocked even if its PAT is placed in `GITHUB_TOKEN_N`.
- Saving/refreshing config marks matching fleet accounts ineligible (`usage_info.repository_admin=true`, `deployment_blocked=true`); `/_do/account/select` and `record-provisioning` return 409 `admin_account_not_deployable`.
- Provisioning requires repository access for the deploy account. If inaccessible, accounts are marked `authorization_status=ineligible` / `eligibility=ineligible` with `usage_info.repository_access=false`; the stored admin token may be used only to verify the repo and invite the deploy account, never for Codespaces operations.
- Audit metadata for save/clear records repository/admin login and `admin_access_updated` boolean only; token values are never logged or stored in the backend database.

**Infrastructure activity/log sanitization:**
- Lifecycle/setup/start scripts emit structured sanitized events; backend persists `infra_operations` and `infra_execution_events` ordered per operation with idempotent `event_id` and monotonic sequence.
- Sensitive values (GitHub/token/admin/password/API key/credential/private key patterns and env vars) are redacted before persistence, SSE streaming or downloadable log rendering.
- Downloadable logs are stored in private object storage via `StorageAdapter` (Tigris when configured) with short-lived signed URLs; admin routes require the allowlisted admin gate and workspace authorization.

**What is NOT touched during token revocation:**
- `DATABASE_URL` — Supabase PostgreSQL (persistent)
- `TIGRIS_ACCESS_KEY_ID` / `TIGRIS_SECRET_ACCESS_KEY` — Tigris storage (persistent)
- AI provider keys (persistent)
- `MCP_SECRET_ENCRYPTION_KEY` / MCP credentials (persistent)
- `SUPABASE_JWT_SECRET` / `SUPABASE_ANON_KEY` — Supabase Auth (persistent)

Only `BACKEND_AUTH_TOKEN` is revoked and regenerated.

---

## 1.4 Provider & Quota Management

### Provider Eligibility States

Every provider is tracked with an explicit state:

| State | Meaning | Action |
|-------|---------|--------|
| `DISCOVERED` | Provider identified, not yet evaluated | Research eligibility |
| `UNDER_REVIEW` | Under active evaluation | Do not activate |
| `VERIFIED_FREE` | Zero-payment verified | Safe to use |
| `ACTIVE` | Currently in production use | Monitor quotas |
| `QUOTA_EXHAUSTED` | Free tier limit reached | Block new operations, alert |
| `DISABLED` | Manually disabled | Do not route traffic |
| `INELIGIBLE` | Requires payment/card | Never activate |
| `VERIFICATION_EXPIRED` | Verification needs renewal | Re-verify before use |

### Quota Protection Rules

1. **Never assume free-tier quotas are unlimited** — check before potentially billable operations
2. **Before billable operation:** verify eligibility + quota headroom
3. **Never silently fall back to paid providers** — explicit error to user
4. **Never discard unsupported model parameters silently** — report capability check failure
5. **Use explicit provider capability checks** + clear error reporting

### Provider Registry

Tracks: identity, capabilities, API compatibility, auth method, eligibility, free-tier limits, current usage, rate limits, availability, failure status. Stored in KV or Supabase.

---

## 1.5 Workspace Authorization

**Server-side enforcement on every request:**
- Workspace ID from URL parameter is never trusted
- Backend verifies user membership in workspace (or org owner/admin)
- `assert_workspace_access()` returns 404 (not 403) to avoid leaking workspace existence
- Cross-workspace data access is rejected

---

## 1.6 Rate Limiting

| Layer | Limit | Implementation |
|-------|-------|----------------|
| Edge proxy (Worker) | 100 req/60s per IP | Optional KV counter |
| Backend | Per-token rate limit | KV-backed counter |
| Admin endpoints | Stricter | Fixed window per admin token |

---

## 1.7 Audit Logging

Consequential infrastructure actions recorded in Supabase `audit_events`:
- Codespace provision/start/stop
- Token issue/revoke
- Runner state transitions
- Admin actions
- Provider eligibility changes

**Audit metadata redacted** — secrets never reach audit table (existing `audit.redact()` pattern preserved).

---

## 1.8 Zero-Payment Policy Enforcement

### Mandatory Constraints (All Verified)

| Constraint | Verification |
|------------|--------------|
| No credit/debit card requirement | All services verified no-card-to-start |
| No billing profile requirement | Confirmed for Workers, KV, DO, Queues, Cron, Workflows, Pages, Codespaces, Tigris, Supabase |
| No payment verification | Not required for any selected free tier |
| No paid subscriptions | All services on free tier |
| No purchased credits | None needed |
| No automatic paid upgrades | Free tiers don't auto-upgrade |
| No paid fallback | No paid fallback configured |
| No automatic overages | Free tiers fail closed (return errors) when limits exceeded |

### Provider Eligibility Tracking (Current)

| Service | State | Evidence |
|---------|-------|----------|
| Cloudflare Workers | VERIFIED_FREE | 100k req/day, no card (developers.cloudflare.com) |
| Cloudflare KV | VERIFIED_FREE | 100K reads/day, 1 GB (KV pricing page) |
| Cloudflare Durable Objects | VERIFIED_FREE | ~3M req/month, 5 GB (DO pricing) |
| Cloudflare Queues | VERIFIED_FREE | 10K queues (Queues limits) |
| Cloudflare Cron Triggers | VERIFIED_FREE | 5 per account (Workers limits) |
| Cloudflare Workflows | VERIFIED_FREE | Free tier (Workflows limits) |
| Cloudflare Pages | VERIFIED_FREE | Already deployed free (live) |
| Cloudflare D1 | NOT USED | Supabase is primary DB instead |
| GitHub Codespaces | VERIFIED_FREE | 120 core-hrs/month, 15 GB (GitHub billing docs) |
| Supabase PostgreSQL | VERIFIED_FREE | Already provisioned free tier |
| Tigris | VERIFIED_FREE | 5 GB, no card to start (Tigris pricing + third-party confirmation) |

---

## 1.9 What Is NOT Allowed

- ❌ No Cloudflare D1 as primary database (Supabase is used instead)
- ❌ No Cloudflare R2 for storage (requires billing on Cloudflare account)
- ❌ No Cloudflare Workers AI for inference (not needed; Antigravity + existing providers)
- ❌ No Supabase API keys or database credentials exposed to clients
- ❌ No paid fallback providers
- ❌ No automatic overage activation
- ❌ No permanent shared tokens
- ❌ No secrets in frontend source code
- ❌ No stopping Codespace while agent work is active
