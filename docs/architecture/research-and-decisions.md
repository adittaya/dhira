# DHIRA — Research & Decisions

**Status:** Finalized
**Purpose:** Documents official sources, research findings, free-tier verification, technical decisions, rejected alternatives, and unresolved risks

---

## 1. Official Research Sources

| Service | Source URL | Date Accessed |
|---------|-----------|---------------|
| Cloudflare Workers Pricing | https://developers.cloudflare.com/workers/platform/pricing/ | 2026-12-29 |
| Cloudflare Workers Limits | https://developers.cloudflare.com/workers/platform/limits/ | 2026-12-29 |
| Cloudflare KV Pricing | https://developers.cloudflare.com/kv/platform/pricing/ | 2026-12-29 |
| Cloudflare KV Limits | https://developers.cloudflare.com/kv/platform/limits/ | 2026-12-29 |
| Cloudflare Durable Objects Pricing | https://developers.cloudflare.com/durable-objects/platform/pricing/ | 2026-12-29 |
| Cloudflare Queues Limits | https://developers.cloudflare.com/queues/platform/limits/ | 2026-12-29 |
| Cloudflare Cron Triggers | https://developers.cloudflare.com/workers/configuration/cron-triggers/ | 2026-12-29 |
| Cloudflare Workflows Limits | https://developers.cloudflare.com/workflows/reference/limits/ | 2026-12-29 |
| GitHub Codespaces Billing | https://docs.github.com/en/billing/concepts/product-billing/github-codespaces | 2026-12-29 |
| GitHub Codespaces REST API | https://docs.github.com/en/rest/codespaces/codespaces | 2026-12-29 |
| GitHub Codespaces Machines API | https://docs.github.com/en/rest/codespaces/machines | 2026-12-29 |
| GitHub Codespaces Port Forwarding | https://docs.github.com/en/codespaces/developing-in-a-codespace/forwarding-ports-in-your-codespace | 2026-12-29 |
| GitHub Codespaces Port Visibility | https://docs.github.com/en/codespaces/managing-codespaces-for-your-organization/restricting-the-visibility-of-forwarded-ports | 2026-12-29 |
| Tigris S3 API Compatibility | https://www.tigrisdata.com/docs/api/s3/ | 2026-12-29 |
| Tigris Authentication | https://www.tigrisdata.com/docs/concepts/authnz/ | 2026-12-29 |
| Tigris Pricing | https://www.tigrisdata.com/pricing/ | 2026-12-29 |
| Supabase Pricing (free tier) | https://supabase.com/pricing | 2026-12-29 |

---

## 2. Research Findings — Free-Tier Verification

### Cloudflare Workers — VERIFIED_FREE
- 100,000 requests/day, 10ms CPU per invocation
- No credit card required
- Source: developers.cloudflare.com/workers/platform/pricing/

### Cloudflare KV — VERIFIED_FREE
- 100K reads/day, 1K writes/lists/deletes/day, 1 GB storage
- No credit card required
- Source: developers.cloudflare.com/kv/platform/pricing/

### Cloudflare Durable Objects — VERIFIED_FREE
- ~3M requests/month, ~390K GB-s/month, 5 GB storage
- No credit card required
- Source: developers.cloudflare.com/durable-objects/platform/pricing/

### Cloudflare Queues — VERIFIED_FREE
- 10,000 queues per account
- No credit card required
- Source: developers.cloudflare.com/queues/platform/limits/

### Cloudflare Cron Triggers — VERIFIED_FREE
- 5 triggers per account, 1-minute granularity
- No credit card required
- Source: developers.cloudflare.com/workers/platform/limits/

### Cloudflare Workflows — VERIFIED_FREE
- Unlimited wall time per step, CPU time limits apply
- No credit card required
- Source: developers.cloudflare.com/workflows/reference/limits/

### Cloudflare Pages — VERIFIED_FREE
- Already deployed at dhira.pages.dev
- Source: Existing deployment

### Cloudflare D1 — NOT USED
- Researched but rejected in favor of Supabase PostgreSQL (user decision)
- No D1 provisioning required
- No card requirement question applicable

### GitHub Codespaces — VERIFIED_FREE
- 120 core-hours/month, 15 GB storage (GitHub Free personal account)
- 2-core machine = ~60 hours/month free
- No credit card required to start (free tier doesn't charge)
- Source: docs.github.com/en/billing/concepts/product-billing/github-codespaces

### Tigris — VERIFIED_FREE
- 5 GB storage/month, 10K Class A requests, 100K Class B requests
- "No card to start"
- Unlimited free egress
- Source: tigrisdata.com/pricing/, third-party confirmations (2026/2027)

### Supabase PostgreSQL — VERIFIED_FREE (existing)
- Already provisioned on free tier
- 500MB database, 2GB bandwidth, 1GB file storage
- No new payment required — existing instance continues
- Source: supabase.com/pricing, existing deployment

---

## 3. Technical Decisions

### 3.1 Three-Way Infrastructure Split (Mandatory — Accepted)

| Layer | Technology | Responsibility |
|-------|-----------|---------------|
| Cloudflare | Workers + DO + KV + Cron + Pages (Queues/Workflows researched but not provisioned in Phase 1) | Control plane, infra management |
| Codespaces | Python backend (FastAPI + Antigravity) | AI execution, application API |
| Supabase | PostgreSQL | Primary application database |
| Tigris | Object storage | File bytes only |

### 3.2 Multiple Workers (Accepted — Mandatory)

Two Workers instead of one:
- `dhira-control`: Control plane (runner registry, tokens, health, admin)
- `dhira-edge`: Edge proxy (CORS, rate limit, auth passthrough)

**Reasoning:** Separation of concerns, independent deployment, different secret bindings.

### 3.3 Direct Client-to-Codespaces Routing (Mandatory — Accepted)

Clients talk directly to Codespaces backend after provisioning. Cloudflare Workers do NOT proxy chat messages.

**Reasoning:** Avoids Worker CPU/timeout limits on long SSE streams; avoids Worker request costs on high-volume chat traffic.

### 3.4 `BACKEND_BASE_URL` + `BACKEND_AUTH_TOKEN` (Mandatory — Accepted)

Dynamic, short-lived, revocable runtime credentials. Never hardcoded, never shared, never logged.

**Reasoning:** Security — compromised token limited to one session; revocation on shutdown.

### 3.5 Supabase as Primary Database (Accepted — User Decision)

Supabase PostgreSQL preserved, not migrated to D1 or any other provider.

**Reasoning:** Existing schema works (35 tables / 14 migrations at decision time; now 47 tables / 16 migrations through additive `0016_infra_activity_logs.sql`); SQLAlchemy + psycopg unchanged; no database migration risk; zero additional cost.

### 3.6 Durable Objects for Runner Coordination (Accepted)

Single-writer consistency for runner lifecycle state, locks, leases.

**Reasoning:** Prevents duplicate Codespace provisioning, race conditions on concurrent requests.

### 3.7 15-Minute Idle Shutdown (Mandatory — Accepted)

5-minute monitoring interval, 15-minute grace period before shutdown.

**Reasoning:** Respects Codespaces free quota (120 core-hours/month).

### 3.8 Tigris Preserved (Mandatory — Accepted)

Existing Tigris integration preserved, not replaced.

**Reasoning:** Already working, zero-payment verified, modular.

### 3.9 Antigravity SDK Preserved (Mandatory — Accepted)

Existing Antigravity SDK agent execution preserved, not replaced by Cloudflare Workers AI.

**Reasoning:** Already working, Python SDK cannot run in Workers anyway.

### 3.10 GitHub Codespaces 2-Core Machine (Mandatory — Accepted)

Lowest suitable machine.

**Reasoning:** ~60 free hours/month on GitHub Free; sufficient for FastAPI + Antigravity.

---

## 4. Rejected Alternatives

| Alternative | Reason Rejected |
|-------------|-----------------|
| Cloudflare D1 as primary DB | User decision: Supabase preserved instead |
| Cloudflare R2 for storage | Requires credit card on Cloudflare account — violates zero-payment policy |
| Cloudflare Workers AI for inference | Not needed; Antigravity + existing providers handle LLM routing |
| Supabase as new required dependency | Mandatory: do not introduce Supabase as new required dependency (it already exists) |
| Single Worker for everything | Mandatory: do not force entire platform into one Worker |
| WebSockets for streaming | Existing SSE implementation works; Workers SSE passthrough proven; no need to add WebSocket complexity |
| Docker Compose for local dev | Not present in repo; adds complexity; direct uvicorn works |
| GoRouter for Flutter routing | Existing imperative Navigator.push works; no need to refactor |

---

## 5. Unresolved Risks

| Risk | Impact | Mitigation |
|------|--------|------------|
| Codespaces port 8000 public visibility reverts on restart | Client can't reconnect after restart | Control plane re-discovers the forwarded port URL after start, verifies `/health` and `/ready`, and requires the same verified URL before marking `READY`; verify forwarded-port reachability in live E2E |
| GitHub Codespaces 120 core-hour limit | Backend unavailable after quota exhausted | 15-min idle shutdown; user notified when quota near limit |
| Tigris 5 GB storage limit | Storage full | Retention pruning (7 days), 1 GB/workspace quota |
| Supabase free tier limits (500MB DB) | Database could fill | Monitor usage; retention pruning; archive old data |
| Flutter web CanvasKit rendering (no DOM text) | E2E testing via Playwright limited | Hybrid: Playwright for page load/errors + direct API calls for business logic |
| Cloudflare Cron 5-trigger limit | Only 1 monitoring cron — sufficient | One cron handler covers all monitoring |

---

## 6. Provider Eligibility States (Current)

| Service | State | Last Verified | Next Review |
|---------|-------|---------------|-------------|
| Cloudflare Workers | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Cloudflare KV | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Cloudflare Durable Objects | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Cloudflare Queues | VERIFIED_FREE (not provisioned in Phase 1) | 2026-12-29 | 2027-01-29 |
| Cloudflare Cron Triggers | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Cloudflare Workflows | VERIFIED_FREE (not provisioned in Phase 1) | 2026-12-29 | 2027-01-29 |
| Cloudflare Pages | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Cloudflare D1 | NOT USED | 2026-12-29 | N/A |
| GitHub Codespaces | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Supabase PostgreSQL | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |
| Tigris | VERIFIED_FREE | 2026-12-29 | 2027-01-29 |

---

## 7. Decisions Pending Owner Input

1. **Tigris keys** — Currently empty in `.env`/`credential.json`. Need `TIGRIS_ACCESS_KEY_ID` + `TIGRIS_SECRET_ACCESS_KEY` for Codespaces storage.
2. **Supabase credentials for Codespaces** — `SUPABASE_DATABASE_PASSWORD`, `SUPABASE_JWT_SECRET`, `SUPABASE_ANON_KEY`, `NEXT_PUBLIC_SUPABASE_URL` need to be available in Codespaces environment.
3. **Admin email allowlist** — Existing `ADMIN_ALLOWED_EMAILS` should be preserved for admin access.
4. **GitHub PATs** — Deploy account PATs (`codespace` scope) are owner-set Cloudflare Worker secrets (`GITHUB_TOKEN_1`, `GITHUB_TOKEN_2`, ...) via `wrangler secret put`; they are never accepted in API bodies. The separate repository-admin account, email, private repository and write-only admin token are configured from Admin → Platform and encrypted in the Fleet DO; that admin account is never used for Codespace lifecycle/deployment.
5. **Deployment authorization** — Per existing README: "Do not commit or deploy unless the owner explicitly asks."
