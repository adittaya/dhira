-- DHIRA — backend-owned OAuth for user-added MCP servers.
-- Apply AFTER 0003_multi_colab_sessions.sql. Safe to re-run.
-- No endpoint, token, code verifier or other credential value is stored here.

ALTER TABLE mcp_servers
  ADD COLUMN IF NOT EXISTS auth_mode VARCHAR(16) NOT NULL DEFAULT 'none',
  ADD COLUMN IF NOT EXISTS encrypted_refresh_token_ref TEXT NOT NULL DEFAULT '';

-- Previously entered tokens were supplied by the user; keep them working as
-- bearer credentials. OAuth servers are stamped 'oauth' by the callback.
UPDATE mcp_servers
SET auth_mode = 'bearer'
WHERE auth_mode = 'none' AND encrypted_auth_ref <> '';

CREATE TABLE IF NOT EXISTS mcp_oauth_flows (
  id VARCHAR(36) PRIMARY KEY,
  state_hash VARCHAR(64) NOT NULL UNIQUE,
  server_id VARCHAR(36) NOT NULL REFERENCES mcp_servers(id) ON DELETE CASCADE,
  workspace_id VARCHAR(36) NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
  user_id VARCHAR(36) NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  authorization_server TEXT NOT NULL DEFAULT '',
  token_endpoint TEXT NOT NULL DEFAULT '',
  client_id TEXT NOT NULL DEFAULT '',
  encrypted_client_secret TEXT NOT NULL DEFAULT '',
  encrypted_code_verifier TEXT NOT NULL DEFAULT '',
  redirect_uri TEXT NOT NULL DEFAULT '',
  resource TEXT NOT NULL DEFAULT '',
  scopes JSON NOT NULL DEFAULT '[]'::json,
  token_endpoint_auth_method VARCHAR(32) NOT NULL DEFAULT 'none',
  expires_at TIMESTAMPTZ NOT NULL,
  status VARCHAR(16) NOT NULL DEFAULT 'pending',
  completed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS ix_mcp_oauth_flow_server ON mcp_oauth_flows (server_id);
