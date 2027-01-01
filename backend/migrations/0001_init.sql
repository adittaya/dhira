-- DHIRA — initial schema (PostgreSQL / Supabase).
-- Apply once to an empty database. Generated from backend/app/models.py.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS approvals (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	agent_run_id VARCHAR(36),
	tool_call_id VARCHAR(36),
	requester_id VARCHAR(36) NOT NULL,
	action TEXT NOT NULL,
	description TEXT NOT NULL,
	status VARCHAR(20) NOT NULL,
	decided_by VARCHAR(36),
	decided_at TIMESTAMP WITH TIME ZONE,
	expires_at TIMESTAMP WITH TIME ZONE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS audit_events (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36),
	actor_id VARCHAR(36),
	action TEXT NOT NULL,
	resource_type VARCHAR(48) NOT NULL,
	resource_id VARCHAR(36) NOT NULL,
	metadata JSON NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS connector_definitions (
	provider VARCHAR(48) NOT NULL,
	display_name TEXT NOT NULL,
	description TEXT NOT NULL,
	category VARCHAR(32) NOT NULL,
	featured BOOLEAN NOT NULL,
	scopes JSON NOT NULL,
	metadata JSON NOT NULL,
	enabled BOOLEAN NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (provider)
);

CREATE TABLE IF NOT EXISTS profiles (
	id VARCHAR(36) NOT NULL,
	display_name TEXT,
	avatar_url TEXT,
	preferences JSON NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS tool_calls (
	id VARCHAR(36) NOT NULL,
	agent_run_id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	tool_name TEXT NOT NULL,
	arguments JSON NOT NULL,
	execution_arguments JSON NOT NULL,
	result JSON NOT NULL,
	status VARCHAR(24) NOT NULL,
	approval_id VARCHAR(36),
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS organisations (
	id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS organisation_members (
	id VARCHAR(36) NOT NULL,
	organisation_id VARCHAR(36) NOT NULL,
	user_id VARCHAR(36) NOT NULL,
	role VARCHAR(24) NOT NULL,
	status VARCHAR(24) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_org_member UNIQUE (organisation_id, user_id)
);

CREATE TABLE IF NOT EXISTS workspaces (
	id VARCHAR(36) NOT NULL,
	organisation_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	slug VARCHAR(80) NOT NULL,
	created_by VARCHAR(36) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_workspace_slug UNIQUE (organisation_id, slug)
);

CREATE TABLE IF NOT EXISTS agents (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	description TEXT NOT NULL,
	visibility VARCHAR(20) NOT NULL,
	status VARCHAR(20) NOT NULL,
	published BOOLEAN NOT NULL,
	current_version_id VARCHAR(36),
	icon TEXT,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);
CREATE INDEX IF NOT EXISTS ix_agents_workspace ON agents (workspace_id, status);

CREATE TABLE IF NOT EXISTS connector_accounts (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	provider VARCHAR(48) NOT NULL,
	provider_subject TEXT NOT NULL,
	display_name TEXT NOT NULL,
	encrypted_token_ref TEXT NOT NULL,
	scopes JSON NOT NULL,
	status VARCHAR(24) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_connector_account UNIQUE (workspace_id, provider, provider_subject)
);

CREATE TABLE IF NOT EXISTS knowledge_sources (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	source_type VARCHAR(32) NOT NULL,
	provider VARCHAR(32) NOT NULL,
	status VARCHAR(24) NOT NULL,
	selector JSON NOT NULL,
	last_synced_at TIMESTAMP WITH TIME ZONE,
	error TEXT,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS mcp_servers (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	description TEXT NOT NULL,
	transport VARCHAR(24) NOT NULL,
	endpoint TEXT NOT NULL,
	encrypted_auth_ref TEXT NOT NULL,
	config JSON NOT NULL,
	status VARCHAR(24) NOT NULL,
	health VARCHAR(24) NOT NULL,
	last_checked_at TIMESTAMP WITH TIME ZONE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS skills (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	description TEXT NOT NULL,
	access VARCHAR(20) NOT NULL,
	version INTEGER NOT NULL,
	status VARCHAR(20) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS usage_events (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	actor_id VARCHAR(36) NOT NULL,
	provider VARCHAR(32) NOT NULL,
	model TEXT NOT NULL,
	kind VARCHAR(24) NOT NULL,
	units INTEGER NOT NULL,
	cost_estimate_usd DOUBLE PRECISION NOT NULL,
	metadata JSON NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS workspace_members (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	user_id VARCHAR(36) NOT NULL,
	role VARCHAR(24) NOT NULL,
	status VARCHAR(24) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_ws_member UNIQUE (workspace_id, user_id)
);

CREATE TABLE IF NOT EXISTS agent_skills (
	id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36) NOT NULL,
	skill_id VARCHAR(36) NOT NULL,
	enabled BOOLEAN NOT NULL,
	priority INTEGER NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_agent_skill UNIQUE (agent_id, skill_id)
);

CREATE TABLE IF NOT EXISTS agent_tool_permissions (
	id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36) NOT NULL,
	tool_ref TEXT NOT NULL,
	allowed BOOLEAN NOT NULL,
	approval_mode VARCHAR(20) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_agent_tool UNIQUE (agent_id, tool_ref)
);

CREATE TABLE IF NOT EXISTS agent_versions (
	id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36) NOT NULL,
	version INTEGER NOT NULL,
	instructions TEXT NOT NULL,
	config JSON NOT NULL,
	created_by VARCHAR(36) NOT NULL,
	checksum VARCHAR(64) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_agent_version UNIQUE (agent_id, version)
);

CREATE TABLE IF NOT EXISTS chats (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36),
	title TEXT NOT NULL,
	status VARCHAR(24) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);
CREATE INDEX IF NOT EXISTS ix_chats_workspace_updated ON chats (workspace_id, updated_at);

CREATE TABLE IF NOT EXISTS knowledge_documents (
	id VARCHAR(36) NOT NULL,
	source_id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	external_id TEXT NOT NULL,
	title TEXT NOT NULL,
	mime_type TEXT NOT NULL,
	link TEXT,
	modified_at TIMESTAMP WITH TIME ZONE,
	checksum VARCHAR(64) NOT NULL,
	status VARCHAR(24) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_kb_doc UNIQUE (source_id, external_id)
);

CREATE TABLE IF NOT EXISTS mcp_tools (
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
	CONSTRAINT uq_mcp_tool UNIQUE (server_id, name)
);

CREATE TABLE IF NOT EXISTS scheduled_tasks (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	owner_id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36) NOT NULL,
	pinned_version_id VARCHAR(36),
	name TEXT NOT NULL,
	description TEXT NOT NULL,
	prompt TEXT NOT NULL,
	recurrence JSON NOT NULL,
	timezone VARCHAR(64) NOT NULL,
	enabled BOOLEAN NOT NULL,
	next_run_at TIMESTAMP WITH TIME ZONE,
	last_run_at TIMESTAMP WITH TIME ZONE,
	notification_preferences JSON NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS skill_files (
	id VARCHAR(36) NOT NULL,
	skill_id VARCHAR(36) NOT NULL,
	path TEXT NOT NULL,
	storage_key TEXT NOT NULL,
	mime_type TEXT NOT NULL,
	size INTEGER NOT NULL,
	checksum VARCHAR(64) NOT NULL,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	CONSTRAINT uq_skill_file_path UNIQUE (skill_id, path)
);

CREATE TABLE IF NOT EXISTS agent_runs (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	actor_id VARCHAR(36) NOT NULL,
	agent_id VARCHAR(36),
	version_id VARCHAR(36),
	chat_id VARCHAR(36),
	scheduled_task_run_id VARCHAR(36),
	status VARCHAR(28) NOT NULL,
	is_playground BOOLEAN NOT NULL,
	provider VARCHAR(32) NOT NULL,
	model TEXT NOT NULL,
	usage JSON NOT NULL,
	error TEXT,
	finished_at TIMESTAMP WITH TIME ZONE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);
CREATE INDEX IF NOT EXISTS ix_runs_workspace_status ON agent_runs (workspace_id, status);

CREATE TABLE IF NOT EXISTS knowledge_chunks (
	id VARCHAR(36) NOT NULL,
	document_id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	chunk_index INTEGER NOT NULL,
	text TEXT NOT NULL,
	embedding_ref TEXT,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);

CREATE TABLE IF NOT EXISTS messages (
	id VARCHAR(36) NOT NULL,
	chat_id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	role VARCHAR(20) NOT NULL,
	content TEXT NOT NULL,
	status VARCHAR(24) NOT NULL,
	context JSON NOT NULL,
	agent_run_id VARCHAR(36),
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id)
);
CREATE INDEX IF NOT EXISTS ix_messages_chat_created ON messages (chat_id, created_at);

CREATE TABLE IF NOT EXISTS scheduled_task_runs (
	id VARCHAR(36) NOT NULL,
	task_id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	agent_run_id VARCHAR(36),
	scheduled_at TIMESTAMP WITH TIME ZONE NOT NULL,
	started_at TIMESTAMP WITH TIME ZONE,
	finished_at TIMESTAMP WITH TIME ZONE,
	status VARCHAR(24) NOT NULL,
	summary TEXT NOT NULL,
	error TEXT,
	idempotency_key VARCHAR(96) NOT NULL,
	lease_until TIMESTAMP WITH TIME ZONE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL,
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL,
	PRIMARY KEY (id),
	UNIQUE (idempotency_key)
);

-- Foreign keys added after all tables exist (breaks the approvals/tool_calls cycle).
DO $$ BEGIN ALTER TABLE approvals ADD CONSTRAINT approvals_agent_run_id_fkey FOREIGN KEY (agent_run_id) REFERENCES agent_runs (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE approvals ADD CONSTRAINT approvals_requester_id_fkey FOREIGN KEY (requester_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE approvals ADD CONSTRAINT approvals_tool_call_id_fkey FOREIGN KEY (tool_call_id) REFERENCES tool_calls (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE approvals ADD CONSTRAINT approvals_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE tool_calls ADD CONSTRAINT tool_calls_agent_run_id_fkey FOREIGN KEY (agent_run_id) REFERENCES agent_runs (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE tool_calls ADD CONSTRAINT tool_calls_approval_id_fkey FOREIGN KEY (approval_id) REFERENCES approvals (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE tool_calls ADD CONSTRAINT tool_calls_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE organisations ADD CONSTRAINT organisations_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE organisation_members ADD CONSTRAINT organisation_members_organisation_id_fkey FOREIGN KEY (organisation_id) REFERENCES organisations (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE organisation_members ADD CONSTRAINT organisation_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE workspaces ADD CONSTRAINT workspaces_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE workspaces ADD CONSTRAINT workspaces_organisation_id_fkey FOREIGN KEY (organisation_id) REFERENCES organisations (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agents ADD CONSTRAINT agents_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agents ADD CONSTRAINT agents_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE connector_accounts ADD CONSTRAINT connector_accounts_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE connector_accounts ADD CONSTRAINT connector_accounts_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_sources ADD CONSTRAINT knowledge_sources_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_sources ADD CONSTRAINT knowledge_sources_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE mcp_servers ADD CONSTRAINT mcp_servers_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE mcp_servers ADD CONSTRAINT mcp_servers_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE skills ADD CONSTRAINT skills_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE skills ADD CONSTRAINT skills_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE usage_events ADD CONSTRAINT usage_events_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE usage_events ADD CONSTRAINT usage_events_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE workspace_members ADD CONSTRAINT workspace_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE workspace_members ADD CONSTRAINT workspace_members_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_skills ADD CONSTRAINT agent_skills_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_skills ADD CONSTRAINT agent_skills_skill_id_fkey FOREIGN KEY (skill_id) REFERENCES skills (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_tool_permissions ADD CONSTRAINT agent_tool_permissions_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_versions ADD CONSTRAINT agent_versions_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_versions ADD CONSTRAINT agent_versions_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE chats ADD CONSTRAINT chats_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE chats ADD CONSTRAINT chats_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE chats ADD CONSTRAINT chats_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_documents ADD CONSTRAINT knowledge_documents_source_id_fkey FOREIGN KEY (source_id) REFERENCES knowledge_sources (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_documents ADD CONSTRAINT knowledge_documents_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE mcp_tools ADD CONSTRAINT mcp_tools_server_id_fkey FOREIGN KEY (server_id) REFERENCES mcp_servers (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_tasks ADD CONSTRAINT scheduled_tasks_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_tasks ADD CONSTRAINT scheduled_tasks_owner_id_fkey FOREIGN KEY (owner_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_tasks ADD CONSTRAINT scheduled_tasks_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE skill_files ADD CONSTRAINT skill_files_skill_id_fkey FOREIGN KEY (skill_id) REFERENCES skills (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_runs ADD CONSTRAINT agent_runs_actor_id_fkey FOREIGN KEY (actor_id) REFERENCES profiles (id) ON DELETE NO ACTION; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_runs ADD CONSTRAINT agent_runs_agent_id_fkey FOREIGN KEY (agent_id) REFERENCES agents (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_runs ADD CONSTRAINT agent_runs_chat_id_fkey FOREIGN KEY (chat_id) REFERENCES chats (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_runs ADD CONSTRAINT agent_runs_version_id_fkey FOREIGN KEY (version_id) REFERENCES agent_versions (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE agent_runs ADD CONSTRAINT agent_runs_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_chunks ADD CONSTRAINT knowledge_chunks_document_id_fkey FOREIGN KEY (document_id) REFERENCES knowledge_documents (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE knowledge_chunks ADD CONSTRAINT knowledge_chunks_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE messages ADD CONSTRAINT messages_agent_run_id_fkey FOREIGN KEY (agent_run_id) REFERENCES agent_runs (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE messages ADD CONSTRAINT messages_chat_id_fkey FOREIGN KEY (chat_id) REFERENCES chats (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE messages ADD CONSTRAINT messages_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_task_runs ADD CONSTRAINT scheduled_task_runs_agent_run_id_fkey FOREIGN KEY (agent_run_id) REFERENCES agent_runs (id) ON DELETE SET NULL; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_task_runs ADD CONSTRAINT scheduled_task_runs_task_id_fkey FOREIGN KEY (task_id) REFERENCES scheduled_tasks (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN ALTER TABLE scheduled_task_runs ADD CONSTRAINT scheduled_task_runs_workspace_id_fkey FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE; EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Connector catalogue seed. Only Google Drive is enabled by default.
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('google_drive', 'Google Drive', 'Index only the files you explicitly pick.', 'Data', TRUE, '["https://www.googleapis.com/auth/drive.file"]', '{"credential_required": false}', TRUE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('github', 'GitHub', 'Repositories, issues and pull requests.', 'Engineering', TRUE, '["repo", "read:user"]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('gmail', 'Gmail', 'Read and draft email with approval before sending.', 'Collaboration', TRUE, '["gmail.readonly"]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('slack', 'Slack', 'Search conversations and draft messages.', 'Collaboration', TRUE, '["search:read"]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('confluence', 'Confluence', 'Search and read team knowledge.', 'Data', FALSE, '["read:confluence-content.summary"]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('discord', 'Discord', 'Read server messages and channels.', 'Collaboration', FALSE, '["identify"]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('google_meet', 'Google Meet', 'Meeting metadata and transcripts where available.', 'Collaboration', FALSE, '[]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('google_maps_platform', 'Google Maps Platform', 'Places, routes and geocoding.', 'Data', FALSE, '[]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('firecrawl', 'Firecrawl', 'Crawl approved websites into knowledge sources.', 'Data', FALSE, '[]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
INSERT INTO connector_definitions (provider, display_name, description, category, featured, scopes, metadata, enabled, created_at, updated_at) VALUES ('google_search_console', 'Google Search Console', 'Search performance and indexing data.', 'Data', FALSE, '[]', '{"credential_required": true}', FALSE, NOW(), NOW()) ON CONFLICT (provider) DO NOTHING;
