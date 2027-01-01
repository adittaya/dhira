-- Migration 0016: Infrastructure activity timeline and downloadable execution logs.
-- Supabase PostgreSQL is the metadata/index source; log files live in private
-- object storage (Tigris when configured) or the local storage adapter in dev.

CREATE TABLE IF NOT EXISTS infra_operations (
    id TEXT PRIMARY KEY,
    runner_id TEXT NOT NULL,
    workspace_id TEXT,
    actor_id TEXT,
    operation_type TEXT NOT NULL DEFAULT 'provision',
    trigger TEXT NOT NULL DEFAULT 'api',
    status TEXT NOT NULL DEFAULT 'requested',
    current_stage TEXT NOT NULL DEFAULT '',
    current_action TEXT NOT NULL DEFAULT '',
    started_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at TIMESTAMPTZ,
    duration_ms INTEGER,
    exit_code INTEGER,
    error TEXT,
    error_stage TEXT,
    retry_count INTEGER NOT NULL DEFAULT 0,
    recovery_action TEXT,
    recovery_succeeded BOOLEAN,
    events_count INTEGER NOT NULL DEFAULT 0,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    log_storage_key TEXT,
    log_bytes INTEGER NOT NULL DEFAULT 0,
    log_line_count INTEGER NOT NULL DEFAULT 0,
    log_flushed_at TIMESTAMPTZ,
    log_error TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_infra_operations_runner_started
    ON infra_operations(runner_id, started_at DESC);
CREATE INDEX IF NOT EXISTS ix_infra_operations_status_started
    ON infra_operations(status, started_at DESC);
CREATE INDEX IF NOT EXISTS ix_infra_operations_workspace_started
    ON infra_operations(workspace_id, started_at DESC);

CREATE TABLE IF NOT EXISTS infra_execution_events (
    id TEXT PRIMARY KEY,
    operation_id TEXT NOT NULL REFERENCES infra_operations(id) ON DELETE CASCADE,
    runner_id TEXT NOT NULL,
    workspace_id TEXT,
    sequence_number INTEGER NOT NULL,
    event_type TEXT NOT NULL,
    stage TEXT NOT NULL DEFAULT '',
    action TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending',
    message TEXT NOT NULL DEFAULT '',
    timestamp TIMESTAMPTZ NOT NULL DEFAULT now(),
    duration_ms INTEGER,
    exit_code INTEGER,
    retry_attempt INTEGER,
    details JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_infra_events_op_seq UNIQUE (operation_id, sequence_number)
);

CREATE INDEX IF NOT EXISTS ix_infra_events_operation_seq
    ON infra_execution_events(operation_id, sequence_number);
CREATE INDEX IF NOT EXISTS ix_infra_events_runner_timestamp
    ON infra_execution_events(runner_id, timestamp DESC);
CREATE INDEX IF NOT EXISTS ix_infra_events_timestamp
    ON infra_execution_events(timestamp DESC);

ALTER TABLE infra_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE infra_execution_events ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS infra_operations_workspace_isolation ON infra_operations;
CREATE POLICY infra_operations_workspace_isolation ON infra_operations
    FOR ALL USING (
        workspace_id IS NOT NULL AND EXISTS (
            SELECT 1 FROM workspace_members wm
            WHERE wm.workspace_id = infra_operations.workspace_id
            AND wm.user_id = current_setting('app.current_user_id', true)::text
            AND wm.status = 'active'
        )
    );

DROP POLICY IF EXISTS infra_events_workspace_isolation ON infra_execution_events;
CREATE POLICY infra_events_workspace_isolation ON infra_execution_events
    FOR ALL USING (
        workspace_id IS NOT NULL AND EXISTS (
            SELECT 1 FROM workspace_members wm
            WHERE wm.workspace_id = infra_execution_events.workspace_id
            AND wm.user_id = current_setting('app.current_user_id', true)::text
            AND wm.status = 'active'
        )
    );
