CREATE TABLE IF NOT EXISTS artifacts (
    id VARCHAR(36) PRIMARY KEY,
    workspace_id VARCHAR(36) NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    chat_id VARCHAR(36) REFERENCES chats(id) ON DELETE SET NULL,
    agent_run_id VARCHAR(36) REFERENCES agent_runs(id) ON DELETE SET NULL,
    owner_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
    title TEXT NOT NULL,
    kind VARCHAR(32) NOT NULL DEFAULT 'document',
    format VARCHAR(20) NOT NULL DEFAULT 'markdown',
    content TEXT NOT NULL DEFAULT '',
    status VARCHAR(24) NOT NULL DEFAULT 'draft',
    current_version INTEGER NOT NULL DEFAULT 1,
    checksum VARCHAR(64) NOT NULL DEFAULT '',
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS artifact_versions (
    id VARCHAR(36) PRIMARY KEY,
    artifact_id VARCHAR(36) NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
    workspace_id VARCHAR(36) NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    version INTEGER NOT NULL,
    title TEXT NOT NULL,
    content TEXT NOT NULL DEFAULT '',
    format VARCHAR(20) NOT NULL DEFAULT 'markdown',
    note TEXT NOT NULL DEFAULT '',
    checksum VARCHAR(64) NOT NULL DEFAULT '',
    created_by VARCHAR(36) NOT NULL REFERENCES profiles(id),
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_artifact_version UNIQUE (artifact_id, version)
);

CREATE TABLE IF NOT EXISTS artifact_comments (
    id VARCHAR(36) PRIMARY KEY,
    artifact_id VARCHAR(36) NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
    workspace_id VARCHAR(36) NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    author_id VARCHAR(36) NOT NULL REFERENCES profiles(id),
    version INTEGER NOT NULL DEFAULT 1,
    quote TEXT NOT NULL DEFAULT '',
    body TEXT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'open',
    resolved_by VARCHAR(36),
    resolved_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ix_artifacts_workspace_updated ON artifacts (workspace_id, updated_at);
CREATE INDEX IF NOT EXISTS ix_artifacts_chat ON artifacts (chat_id, id);
CREATE INDEX IF NOT EXISTS ix_artifacts_run ON artifacts (agent_run_id, id);
CREATE INDEX IF NOT EXISTS ix_artifact_comments_artifact ON artifact_comments (artifact_id, created_at);
