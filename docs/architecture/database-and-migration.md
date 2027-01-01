# DHIRA — Database & Migration

**Status:** Finalized
**Primary database:** Supabase PostgreSQL (preserved — no migration)
**Existing schema:** 47 tables from `backend/app/models.py`, 16 handwritten migrations (through `0016_infra_activity_logs.sql`)
**Live migration status (2026-12-30):** `0001`–`0016` applied and verified on live Supabase (16/16 checksums, 47 model tables, RLS/policies/indexes, transactional smoke rollback)
**Zero-payment:** Supabase free tier already provisioned, no new payment required

---

## 1. Database Strategy

**Supabase PostgreSQL is the primary application database.** Per the user's decision, no database migration to Cloudflare D1 or any other provider will be performed. The existing Supabase instance remains the source of truth.

**Guiding principles:**
- No database migration — Supabase stays as-is
- Existing SQLAlchemy 2.0 models work unchanged with psycopg
- Existing handwritten SQL migrations (`backend/migrations/0001…0016.sql`) continue to apply via `python -m app.migrations` on PostgreSQL; CI verifies a fresh apply plus idempotent re-run against an isolated PostgreSQL instance
- File bytes stored in Tigris; only metadata/ownership/relationships in Supabase
- Workspace isolation enforced server-side (never trust frontend workspace IDs)
- All tenant-owned rows carry `workspace_id` and/or `organisation_id`

---

## 2. Existing Schema (Preserved)

All existing tables in `backend/app/models.py` are preserved; Phase 1 adds the infrastructure activity tables below:

### Tenancy
`users` (profiles), `organisations`, `organisation_members`, `workspaces`, `workspace_members`

### Chat & Agent Execution
`chats`, `messages`, `agent_runs`, `agent_run_events`, `tool_calls`

### Agents
`agents`, `agent_versions`, `agent_skills`

### Artifacts
`artifacts`, `artifact_versions`, `artifact_comments`

### Skills
`skills`, `skill_files`

### MCP / Connectors
`mcp_servers`, `mcp_tools`, `managed_mcp_servers`, `managed_mcp_tools`, `connector_accounts`, `custom_connectors`

### Knowledge
`knowledge_sources`, `knowledge_documents`, `knowledge_chunks`

### Storage (metadata only)
`uploaded_files` — metadata + `storage_key` referencing Tigris object (bytes in Tigris)

### Scheduling
`scheduled_tasks`, `scheduled_task_runs`, `automations`, `automation_runs`, `automation_events`

### Approvals / UI
`approvals`, `ui_interactions`

### Providers / Models
`model_providers`, `model_entries`

### Platform / Audit / Usage
`platform_settings`, `audit_events`, `usage_events`

### Infrastructure Activity & Logs (Phase 1, migration `0016`)

- `infra_operations` — one lifecycle operation (provision/start/restart/recover/shutdown) with runner/workspace linkage, operation type, status, stage/action, operation metadata, timestamps and log object key.
- `infra_execution_events` — ordered structured events per operation with idempotent `event_id`, monotonic `sequence_number`, stage/action/status, sanitized message and sanitized metadata JSON.
- Both tables enable RLS with workspace isolation policies and indexes for runner/timestamp/status queries.
- Downloadable sanitized logs are stored in private object storage via `StorageAdapter` (Tigris in production); the DB holds metadata and object keys only.

### Runner Infrastructure State (Cloudflare control plane)

Authoritative fleet/runner state lives in Durable Objects (`CodespaceFleetCoordinator`, `RunnerCoordinator`, `SchedulerCoordinator`); KV is only a read-through cache for runner/token/config reads. Supabase stores application data plus the infrastructure operations/events history above — there is no separate `runner_registry` table.

---

## 3. Connection from Codespaces

When the Python backend runs in GitHub Codespaces, it connects to Supabase PostgreSQL:

| Config | Source | Value |
|--------|--------|-------|
| `DATABASE_URL_OVERRIDE` | Optional Codespaces secret / runtime config | Explicit SQLAlchemy URL; use a Supabase session-pooler URL on IPv4-only networks (`postgresql+psycopg://postgres.<ref>:<password>@aws-0-<region>.pooler.supabase.com:5432/postgres`) |
| `SUPABASE_DATABASE_PASSWORD` | Codespaces secret | From `credential.json` / `.env`; with `NEXT_PUBLIC_SUPABASE_URL` derives the default direct URL `postgresql+psycopg://postgres:<password>@db.<ref>.supabase.co:5432/postgres` |
| `NEXT_PUBLIC_SUPABASE_URL` | Codespaces secret / runtime config | `https://<ref>.supabase.co` (project URL) |
| `SUPABASE_JWT_SECRET` | Codespaces secret | For JWT validation (if Supabase Auth retained) |
| `SUPABASE_ANON_KEY` | Codespaces secret | For Supabase client (if used) |

**Networking note:** Supabase's direct `db.<ref>.supabase.co:5432` host resolves to IPv6 only. If the runtime network lacks IPv6 connectivity, use the Supabase session pooler via `DATABASE_URL_OVERRIDE` (verified while applying migrations; user format `postgres.<ref>`, port `5432`). Never print or log the resulting URL.

**Secrets management:** Supabase credentials are control-plane/infrastructure secrets. They are injected into Codespaces via GitHub Codespaces secrets or runtime configuration — never in `.env` files committed to the repo.

---

## 4. No Migration Required

Since Supabase is preserved:

| Migration Step | Status | Reason |
|---------------|--------|--------|
| Schema audit | ⏭️ Skipped | Schema already exists and works |
| Data export | ⏭️ Skipped | Data already in Supabase |
| D1 provisioning | ⏭️ Skipped | Not using D1 |
| Data import | ⏭️ Skipped | No import needed |
| Application migration | ⏭️ Skipped | SQLAlchemy + psycopg already work with Supabase |
| Validation | ✅ Existing | Backend tests already pass against Supabase schema |
| Rollback | ⏭️ Not needed | No migration performed |

---

## 5. Authorization Design (API + RLS)

The application enforces workspace authorization in the API layer (existing pattern preserved), and migrations `0015`/`0016` add defense-in-depth RLS workspace-isolation policies for the automation and infrastructure tables:

```python
# Pattern used on every workspace-scoped endpoint:
def assert_workspace_access(db, user_id, workspace_id):
    ws = db.get(Workspace, workspace_id)  # 404 if missing (no leak)
    member = check_workspace_member(ws.id, user_id, status="active")
    if not member:
        org_member = check_org_member(ws.organisation_id, user_id, role in ["owner","admin"])
        if not org_member:
            raise ApiError(404, "not_found", "Resource not found")
```

**Enforcement points:**
- Chat routes: `assert_workspace_access` before any chat/message operation
- Upload routes: workspace_id from URL, validated against user membership
- Model/admin routes: admin allowlist check (`require_google_admin`)
- API key routes: key owner must match workspace user

**Data layer:** All SELECT/INSERT/UPDATE/DELETE include `WHERE workspace_id = ? AND user_id = ?` or equivalent membership join.

**Supabase RLS:** `automations`, `automation_runs`, `automation_events`, `infra_operations` and `infra_execution_events` have RLS enabled with `workspace_members`/organisation-admin policies (workspace-null infrastructure rows are accessible only through the backend/table owner, i.e. allowlisted admin routes). The backend connects as the table-owning `postgres` role, which bypasses RLS, so API authorization remains mandatory; RLS protects direct Supabase clients as defense in depth.

---

## 6. Zero-Payment Verification

| Aspect | Status |
|--------|--------|
| Supabase free tier | Already provisioned — 500MB database, 2GB bandwidth, 1GB file storage |
| New payment required | No — existing instance continues on free tier |
| Database migration cost | $0 — no migration performed |
| Code changes for DB | None — SQLAlchemy + psycopg unchanged |

---

## 7. What Is NOT Changed

- Supabase PostgreSQL remains the primary database (not migrated to D1)
- All existing application tables preserved; only additive migration `0016` adds infrastructure activity tables
- SQLAlchemy 2.0 models keep the existing conventions; psycopg driver unchanged
- Existing connection logic in `config.py` / `db.py` unchanged
- Supabase Auth (Google OAuth) may remain during transition
