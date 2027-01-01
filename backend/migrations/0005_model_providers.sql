-- DHIRA — admin-managed model providers and catalog.
-- Apply AFTER migrations/0004_mcp_oauth.sql. Safe to re-run.
-- Provider descriptors (URLs and model names) live in code; no API key value is
-- ever stored in a migration, response, log or audit event.

CREATE TABLE IF NOT EXISTS model_providers (
	provider VARCHAR(48) NOT NULL,
	display_name TEXT NOT NULL,
	description TEXT NOT NULL DEFAULT '',
	protocol VARCHAR(16) NOT NULL,
	base_url TEXT NOT NULL DEFAULT '',
	encrypted_api_key TEXT NOT NULL DEFAULT '',
	config JSON NOT NULL DEFAULT '{}'::json,
	enabled BOOLEAN NOT NULL DEFAULT FALSE,
	builtin BOOLEAN NOT NULL DEFAULT TRUE,
	health VARCHAR(24) NOT NULL DEFAULT 'unchecked',
	last_checked_at TIMESTAMP WITH TIME ZONE,
	last_discovery_at TIMESTAMP WITH TIME ZONE,
	last_discovery_error TEXT NOT NULL DEFAULT '',
	created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	PRIMARY KEY (provider)
);

CREATE TABLE IF NOT EXISTS model_entries (
	id VARCHAR(36) NOT NULL,
	provider VARCHAR(48) NOT NULL,
	model_id TEXT NOT NULL,
	display_name TEXT NOT NULL DEFAULT '',
	context_window INTEGER NOT NULL DEFAULT 0,
	capabilities JSON NOT NULL DEFAULT '{}'::json,
	pricing JSON NOT NULL DEFAULT '{}'::json,
	enabled BOOLEAN NOT NULL DEFAULT TRUE,
	is_default BOOLEAN NOT NULL DEFAULT FALSE,
	available BOOLEAN NOT NULL DEFAULT TRUE,
	last_seen_at TIMESTAMP WITH TIME ZONE,
	unavailable_since TIMESTAMP WITH TIME ZONE,
	source VARCHAR(16) NOT NULL DEFAULT 'preset',
	created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
	PRIMARY KEY (id),
	CONSTRAINT uq_model_entry UNIQUE (provider, model_id)
);

CREATE INDEX IF NOT EXISTS ix_model_entries_provider ON model_entries (provider, enabled);

DO $$ BEGIN
	ALTER TABLE model_entries
	ADD CONSTRAINT model_entries_provider_fkey
	FOREIGN KEY (provider) REFERENCES model_providers (provider) ON DELETE CASCADE;
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

-- Runtime metrics record the actual selected provider, which may be a custom slug.
ALTER TABLE agent_runs ALTER COLUMN provider TYPE VARCHAR(48);
ALTER TABLE usage_events ALTER COLUMN provider TYPE VARCHAR(48);
