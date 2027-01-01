CREATE TABLE IF NOT EXISTS ui_interactions (
    id VARCHAR(36) PRIMARY KEY,
    workspace_id VARCHAR(36) NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    chat_id VARCHAR(36) REFERENCES chats(id) ON DELETE SET NULL,
    agent_run_id VARCHAR(36) REFERENCES agent_runs(id) ON DELETE SET NULL,
    owner_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
    component_type VARCHAR(32) NOT NULL,
    data JSONB NOT NULL DEFAULT '{}'::jsonb,
    prompt TEXT,
    status VARCHAR(16) NOT NULL DEFAULT 'pending',
    response JSONB,
    secrets JSONB,
    blocking BOOLEAN NOT NULL DEFAULT TRUE,
    answered_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_ui_interactions_workspace_created ON ui_interactions (workspace_id, created_at);
CREATE INDEX IF NOT EXISTS ix_ui_interactions_run ON ui_interactions (agent_run_id, id);
CREATE INDEX IF NOT EXISTS ix_ui_interactions_chat ON ui_interactions (chat_id, id);
