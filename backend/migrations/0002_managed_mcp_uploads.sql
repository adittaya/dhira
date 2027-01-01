-- DHIRA — platform-managed MCPs + short-window upload retention.
-- Apply AFTER migrations/0001_init.sql. Safe to re-run.
-- No endpoint, token, account email or other credential value is stored in this file.

CREATE TABLE IF NOT EXISTS managed_mcp_servers (
	id VARCHAR(36) NOT NULL,
	provider VARCHAR(32) NOT NULL,
	display_name TEXT NOT NULL,
	description TEXT NOT NULL,
	endpoint TEXT NOT NULL,
	encrypted_auth_ref TEXT NOT NULL,
	config JSON NOT NULL,
	shared_account_group VARCHAR(24),
	status VARCHAR(24) NOT NULL,
	health VARCHAR(24) NOT NULL,
	last_checked_at TIMESTAMP WITH TIME ZONE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_managed_mcp_provider UNIQUE (provider)
);

CREATE TABLE IF NOT EXISTS managed_mcp_tools (
	id VARCHAR(36) NOT NULL,
	server_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	description TEXT NOT NULL,
	input_schema JSON NOT NULL,
	enabled BOOLEAN NOT NULL,
	requires_approval BOOLEAN NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_managed_mcp_tool UNIQUE (server_id, name)
);

CREATE TABLE IF NOT EXISTS platform_settings (
	key VARCHAR(64) NOT NULL,
	value JSON NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (key)
);

CREATE TABLE IF NOT EXISTS uploaded_files (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	storage_key TEXT NOT NULL,
	file_name TEXT NOT NULL,
	mime_type VARCHAR(200) NOT NULL,
	size INTEGER NOT NULL,
	status VARCHAR(20) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_uploaded_file_storage_key UNIQUE (storage_key)
);

CREATE INDEX IF NOT EXISTS ix_uploaded_files_retention ON uploaded_files (status, created_at);
CREATE INDEX IF NOT EXISTS ix_managed_mcp_tools_server ON managed_mcp_tools (server_id);

DO $$ BEGIN ALTER TABLE managed_mcp_tools ADD CONSTRAINT managed_mcp_tools_server_id_fkey FOREIGN KEY (server_id) REFERENCES managed_mcp_servers (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE uploaded_files ADD CONSTRAINT uploaded_files_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE uploaded_files ADD CONSTRAINT uploaded_files_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- The three available options are descriptors in code, not seeded endpoints.
-- The administrator registers each provider from /app → More → Admin.
