-- Migration 0015: Automation & Scheduling System
-- Persistent automation definitions, execution history, and event stream.
-- All tenant-owned rows carry workspace_id for workspace isolation and RLS.

-- ============================================================================
-- automations: persistent automation definitions (workspace-scoped)
-- ============================================================================
CREATE TABLE IF NOT EXISTS automations (
    id TEXT PRIMARY KEY DEFAULT gen_random_uuid(),
    workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    owner_id TEXT NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
    agent_id TEXT NOT NULL REFERENCES agents(id) ON DELETE CASCADE,
    pinned_version_id TEXT REFERENCES agent_versions(id) ON DELETE SET NULL,
    name TEXT NOT NULL,
    description TEXT DEFAULT '',
    prompt TEXT NOT NULL,
    recurrence JSONB NOT NULL DEFAULT '{}',
    timezone TEXT NOT NULL DEFAULT 'UTC',
    enabled BOOLEAN NOT NULL DEFAULT true,
    next_run_at TIMESTAMPTZ,
    last_run_at TIMESTAMPTZ,
    notification_preferences JSONB NOT NULL DEFAULT '{}',
    missed_run_policy TEXT NOT NULL DEFAULT 'skip',  -- skip | retry | queue
    max_retries INTEGER NOT NULL DEFAULT 3,
    retry_delay_seconds INTEGER NOT NULL DEFAULT 300,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_automations_workspace_enabled ON automations(workspace_id, enabled);
CREATE INDEX IF NOT EXISTS ix_automations_next_run ON automations(next_run_at) WHERE enabled IS TRUE;

-- ============================================================================
-- automation_runs: execution history (workspace-scoped)
-- ============================================================================
CREATE TABLE IF NOT EXISTS automation_runs (
    id TEXT PRIMARY KEY DEFAULT gen_random_uuid(),
    automation_id TEXT NOT NULL REFERENCES automations(id) ON DELETE CASCADE,
    workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    agent_run_id TEXT REFERENCES agent_runs(id) ON DELETE SET NULL,
    scheduled_at TIMESTAMPTZ NOT NULL,
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ,
    status TEXT NOT NULL DEFAULT 'queued',  -- queued | running | completed | failed | cancelled | awaiting_approval | missed | retrying
    summary TEXT DEFAULT '',
    error TEXT,
    idempotency_key TEXT NOT NULL UNIQUE,
    retry_count INTEGER NOT NULL DEFAULT 0,
    lease_until TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_automation_runs_automation ON automation_runs(automation_id, scheduled_at DESC);
CREATE INDEX IF NOT EXISTS ix_automation_runs_workspace_status ON automation_runs(workspace_id, status);
CREATE INDEX IF NOT EXISTS ix_automation_runs_idempotency ON automation_runs(idempotency_key);
CREATE INDEX IF NOT EXISTS ix_automation_runs_lease ON automation_runs(lease_until) WHERE status IN ('queued', 'running', 'retrying');

-- ============================================================================
-- automation_events: event stream per run (workspace-scoped)
-- ============================================================================
CREATE TABLE IF NOT EXISTS automation_events (
    id TEXT PRIMARY KEY DEFAULT gen_random_uuid(),
    automation_run_id TEXT NOT NULL REFERENCES automation_runs(id) ON DELETE CASCADE,
    workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    seq INTEGER NOT NULL,
    type TEXT NOT NULL,
    payload JSONB NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS ux_automation_events_run_seq ON automation_events(automation_run_id, seq);
CREATE INDEX IF NOT EXISTS ix_automation_events_run_seq ON automation_events(automation_run_id, seq);
CREATE INDEX IF NOT EXISTS ix_automation_events_workspace_created ON automation_events(workspace_id, created_at);

-- ============================================================================
-- Row Level Security (RLS) policies
-- ============================================================================
-- Note: RLS must be enabled per-table and policies added.
-- The application enforces workspace access via assert_workspace_access(),
-- but RLS provides defense-in-depth at the database level.

ALTER TABLE automations ENABLE ROW LEVEL SECURITY;
ALTER TABLE automation_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE automation_events ENABLE ROW LEVEL SECURITY;

-- Policy: users can see rows in their own workspaces
DROP POLICY IF EXISTS automations_workspace_isolation ON automations;
CREATE POLICY automations_workspace_isolation ON automations
    FOR ALL USING (
        EXISTS (
            SELECT 1 FROM workspace_members wm
            WHERE wm.workspace_id = automations.workspace_id
            AND wm.user_id = current_setting('app.current_user_id', true)::text
            AND wm.status = 'active'
        )
        OR EXISTS (
            SELECT 1 FROM organisation_members om
            JOIN workspaces w ON w.organisation_id = om.organisation_id
            WHERE w.id = automations.workspace_id
            AND om.user_id = current_setting('app.current_user_id', true)::text
            AND om.status = 'active'
            AND om.role IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS automation_runs_workspace_isolation ON automation_runs;
CREATE POLICY automation_runs_workspace_isolation ON automation_runs
    FOR ALL USING (
        EXISTS (
            SELECT 1 FROM workspace_members wm
            WHERE wm.workspace_id = automation_runs.workspace_id
            AND wm.user_id = current_setting('app.current_user_id', true)::text
            AND wm.status = 'active'
        )
        OR EXISTS (
            SELECT 1 FROM organisation_members om
            JOIN workspaces w ON w.organisation_id = om.organisation_id
            WHERE w.id = automation_runs.workspace_id
            AND om.user_id = current_setting('app.current_user_id', true)::text
            AND om.status = 'active'
            AND om.role IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS automation_events_workspace_isolation ON automation_events;
CREATE POLICY automation_events_workspace_isolation ON automation_events
    FOR ALL USING (
        EXISTS (
            SELECT 1 FROM workspace_members wm
            WHERE wm.workspace_id = automation_events.workspace_id
            AND wm.user_id = current_setting('app.current_user_id', true)::text
            AND wm.status = 'active'
        )
        OR EXISTS (
            SELECT 1 FROM organisation_members om
            JOIN workspaces w ON w.organisation_id = om.organisation_id
            WHERE w.id = automation_events.workspace_id
            AND om.user_id = current_setting('app.current_user_id', true)::text
            AND om.status = 'active'
            AND om.role IN ('owner', 'admin')
        )
    );