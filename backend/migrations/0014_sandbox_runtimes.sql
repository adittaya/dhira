CREATE TABLE IF NOT EXISTS sandbox_runtimes (
    id VARCHAR(36) PRIMARY KEY,
    sandbox_id VARCHAR(36) NOT NULL REFERENCES managed_mcp_servers(id) ON DELETE CASCADE,
    runtime_index INTEGER NOT NULL DEFAULT 0,
    cpu_count INTEGER NOT NULL DEFAULT 1,
    status VARCHAR(24) NOT NULL DEFAULT 'idle',  -- idle/busy/draining/offline
    current_job_id VARCHAR(36),
    last_heartbeat_at TIMESTAMPTZ,
    capabilities JSON NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE(sandbox_id, runtime_index)
);

CREATE INDEX IF NOT EXISTS ix_sandbox_runtimes_sandbox ON sandbox_runtimes(sandbox_id);
CREATE INDEX IF NOT EXISTS ix_sandbox_runtimes_status ON sandbox_runtimes(status);
CREATE INDEX IF NOT EXISTS ix_sandbox_runtimes_job ON sandbox_runtimes(current_job_id);
