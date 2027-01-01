-- DHIRA — chat workspace actions and workspace-authored connectors.
-- Apply AFTER migrations/0005_model_providers.sql. Safe to re-run.
-- All columns are metadata only; no credential values are ever stored here.

ALTER TABLE chats ADD COLUMN IF NOT EXISTS pinned BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE chats ADD COLUMN IF NOT EXISTS archived BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE chats ADD COLUMN IF NOT EXISTS unread BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE chats ADD COLUMN IF NOT EXISTS icon TEXT NOT NULL DEFAULT '';

CREATE TABLE IF NOT EXISTS custom_connectors (
	id VARCHAR(36) NOT NULL,
	workspace_id VARCHAR(36) NOT NULL,
	created_by VARCHAR(36) NOT NULL,
	name TEXT NOT NULL,
	short_description TEXT NOT NULL DEFAULT '',
	description TEXT NOT NULL DEFAULT '',
	category VARCHAR(48) NOT NULL DEFAULT 'Productivity',
	logo_url TEXT NOT NULL DEFAULT '',
	documentation_url TEXT NOT NULL DEFAULT '',
	auth_method VARCHAR(48) NOT NULL DEFAULT 'Bearer token',
	credential_label VARCHAR(80) NOT NULL DEFAULT 'API Key',
	base_url TEXT NOT NULL DEFAULT '',
	test_method VARCHAR(12) NOT NULL DEFAULT 'GET',
	test_path TEXT NOT NULL DEFAULT '',
	knowledge JSON NOT NULL DEFAULT '[]'::json,
	enabled BOOLEAN NOT NULL DEFAULT TRUE,
	created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	PRIMARY KEY (id)
);

CREATE INDEX IF NOT EXISTS ix_custom_connectors_workspace ON custom_connectors (workspace_id, category);

DO $$ BEGIN
	ALTER TABLE custom_connectors
	ADD CONSTRAINT custom_connectors_workspace_fkey
	FOREIGN KEY (workspace_id) REFERENCES workspaces (id) ON DELETE CASCADE;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
	ALTER TABLE custom_connectors
	ADD CONSTRAINT custom_connectors_created_by_fkey
	FOREIGN KEY (created_by) REFERENCES profiles (id);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
