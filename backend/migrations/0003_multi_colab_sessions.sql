-- DHIRA — one Google Drive MCP per Google Colab session.
-- Apply AFTER 0002_managed_mcp_uploads.sql. Safe to re-run.
-- No endpoint, token, account email or other credential value is stored in this file.

ALTER TABLE managed_mcp_servers
  ADD COLUMN IF NOT EXISTS session_key VARCHAR(320) NOT NULL DEFAULT 'default',
  ADD COLUMN IF NOT EXISTS session_label VARCHAR(120),
  ADD COLUMN IF NOT EXISTS account_email VARCHAR(320);

-- Existing rows predate account-scoped sessions. Backfill from the write-only
-- config, then let the service keep the explicit columns in sync from now on.
UPDATE managed_mcp_servers
SET account_email = LOWER(TRIM(config ->> 'account_email'))
WHERE account_email IS NULL AND NULLIF(TRIM(COALESCE(config ->> 'account_email', '')), '') IS NOT NULL;

UPDATE managed_mcp_servers
SET session_key = account_email
WHERE session_key = 'default' AND account_email IS NOT NULL;

UPDATE managed_mcp_servers
SET session_label = account_email
WHERE session_label IS NULL AND account_email IS NOT NULL;

-- Replace the one-row-per-provider rule with one row per provider+session.
-- For Drive/Colab session_key is the normalized account email, so each account
-- gets exactly one Drive MCP and one Colab MCP. GitHub keeps the 'default' key.
ALTER TABLE managed_mcp_servers DROP CONSTRAINT IF EXISTS uq_managed_mcp_provider;
CREATE UNIQUE INDEX IF NOT EXISTS uq_managed_mcp_provider_session
  ON managed_mcp_servers (provider, session_key);

-- Managed tool refs used to be managed:<provider>:<tool>. Two Colab sessions can
-- expose the same tool name, so refs now include the server id.
UPDATE agent_tool_permissions AS perm
SET tool_ref = 'managed:' || server.provider || ':' || server.id || ':'
                 || SUBSTRING(perm.tool_ref FROM LENGTH('managed:' || server.provider || ':') + 1)
FROM managed_mcp_servers AS server
WHERE perm.tool_ref LIKE 'managed:' || server.provider || ':%'
  AND perm.tool_ref NOT LIKE 'managed:' || server.provider || ':' || server.id || ':%';
