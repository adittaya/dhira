CREATE TABLE IF NOT EXISTS agent_run_events (
    id text PRIMARY KEY,
    run_id text NOT NULL REFERENCES agent_runs(id) ON DELETE CASCADE,
    workspace_id text NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    seq integer NOT NULL,
    type text NOT NULL,
    payload jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT uq_run_events_run_seq UNIQUE (run_id, seq)
);

CREATE INDEX IF NOT EXISTS ix_run_events_run_seq ON agent_run_events (run_id, seq);
CREATE INDEX IF NOT EXISTS ix_run_events_workspace_created ON agent_run_events (workspace_id, created_at);

CREATE INDEX IF NOT EXISTS ix_approvals_workspace_status_created ON approvals (workspace_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_usage_events_workspace_created ON usage_events (workspace_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_audit_events_workspace_created ON audit_events (workspace_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_scheduled_tasks_enabled_next_run ON scheduled_tasks (enabled, next_run_at);
CREATE INDEX IF NOT EXISTS ix_scheduled_task_runs_task_scheduled ON scheduled_task_runs (task_id, scheduled_at DESC);
CREATE INDEX IF NOT EXISTS ix_knowledge_chunks_workspace_document ON knowledge_chunks (workspace_id, document_id);
CREATE INDEX IF NOT EXISTS ix_uploaded_files_workspace_status_created ON uploaded_files (workspace_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS ix_chats_workspace_id ON chats (workspace_id, id);
