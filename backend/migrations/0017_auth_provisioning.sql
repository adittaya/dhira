-- DHIRA — Migration 0017: Auth provisioning for Supabase Auth users.
--
-- Purpose:
--   Ensure every Supabase Auth user who signs up gets a matching profile,
--   organisation, workspace, and memberships — automatically. Supabase GoTrue
--   creates the auth.users row, but nothing else provisions the app-side rows.
--   This migration adds a trigger function + trigger so that every new auth
--   user is provisioned on signup, plus a helper procedure that can be called
--   manually (or from a backend /auth/signup endpoint) for existing users.
--
-- Apply AFTER migrations/0016_infra_activity_logs.sql. Safe to re-run.
--
-- NOTE: Supabase `auth.users` lives in the `auth` schema, which is a separate
-- schema from the app's `public` schema. Triggers on auth.users require
-- superuser or the `pg_signal_backend`/SECURITY DEFINER setup. If your Supabase
-- project does not allow triggers on auth.users, call
-- provision_user_for_supabase_auth_id('<auth_user_id>') manually from your
-- backend signup endpoint instead.

-- ---------------------------------------------------------------------------
-- 1. Helper: provision a single Supabase Auth user into the app schema
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION provision_user_for_supabase_auth_id(auth_user_id UUID)
RETURNS TABLE (
    profile_id VARCHAR(36),
    organisation_id VARCHAR(36),
    workspace_id VARCHAR(36)
) AS $$
DECLARE
    v_profile_id   VARCHAR(36);
    v_org_id       VARCHAR(36);
    v_workspace_id VARCHAR(36);
    v_email        TEXT;
BEGIN
    -- Look up the email from Supabase auth.users (may be NULL if unconfirmed)
    SELECT au.email INTO v_email
    FROM auth.users au
    WHERE au.id = auth_user_id;

    -- 1) profiles row (id == Supabase auth user id, as text)
    INSERT INTO profiles (id, display_name, preferences)
    VALUES (
        auth_user_id::text,
        COALESCE(split_part(v_email, '@', 1), 'user-' || substr(auth_user_id::text, 1, 8)),
        jsonb_build_object('appearance', 'system')
    )
    ON CONFLICT (id) DO UPDATE
        SET updated_at = NOW(),
            preferences = COALESCE(profiles.preferences, '{"appearance": "system"}'::jsonb)
    RETURNING id INTO v_profile_id;

    -- 2) organisation owned by the user
    INSERT INTO organisations (id, name, owner_id)
    VALUES (
        gen_random_uuid()::text,
        COALESCE(split_part(v_email, '@', 1), 'user') || '\'s Organisation',
        v_profile_id
    )
    RETURNING id INTO v_org_id;

    -- 3) organisation membership (owner)
    INSERT INTO organisation_members (id, organisation_id, user_id, role, status)
    VALUES (gen_random_uuid()::text, v_org_id, v_profile_id, 'owner', 'active')
    ON CONFLICT (organisation_id, user_id) DO NOTHING;

    -- 4) default workspace
    INSERT INTO workspaces (id, organisation_id, name, slug, created_by)
    VALUES (
        gen_random_uuid()::text,
        v_org_id,
        'Default',
        'default',
        v_profile_id
    )
    ON CONFLICT (organisation_id, slug) DO UPDATE
        SET updated_at = NOW()
    RETURNING id INTO v_workspace_id;

    -- 5) workspace membership (owner)
    INSERT INTO workspace_members (id, workspace_id, user_id, role, status)
    VALUES (gen_random_uuid()::text, v_workspace_id, v_profile_id, 'owner', 'active')
    ON CONFLICT (workspace_id, user_id) DO NOTHING;

    RETURN QUERY SELECT v_profile_id, v_org_id, v_workspace_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------------
-- 2. Auto-provision on Supabase Auth signup (trigger)
-- ---------------------------------------------------------------------------
-- This trigger fires on every new row in auth.users. If your Supabase project
-- does not permit triggers on auth.users, call provision_user_for_supabase_auth_id()
-- manually from your backend signup endpoint instead.
CREATE OR REPLACE FUNCTION trg_provision_new_auth_user()
RETURNS EVENT_TRIGGER AS $$
BEGIN
    -- pg_event_trigger_ddl_commands() returns rows for CREATE TABLE etc.,
    -- not INSERT. For INSERT triggers on auth.users we need a regular
    -- per-row trigger, not an event trigger. See the table-level trigger below.
    NULL;
END;
$$ LANGUAGE plpgsql;

-- Per-row trigger on auth.users: provision profile + org + workspace on signup.
-- Requires superuser or appropriate privileges on auth schema.
DROP TRIGGER IF EXISTS trg_provision_new_auth_user_row ON auth.users;
CREATE CONSTRAINT TRIGGER trg_provision_new_auth_user_row
AFTER INSERT ON auth.users
FOR EACH ROW
EXECUTE FUNCTION provision_user_for_supabase_auth_id(NEW.id);

-- ---------------------------------------------------------------------------
-- 3. Helper: provision an existing user who signed up before this migration
-- ---------------------------------------------------------------------------
-- Call: SELECT * FROM provision_existing_users();
-- This finds all auth.users who lack a profiles row and provisions them.
CREATE OR REPLACE FUNCTION provision_existing_users()
RETURNS TABLE (auth_user_id UUID, profile_id VARCHAR(36), organisation_id VARCHAR(36), workspace_id VARCHAR(36)) AS $$
BEGIN
    RETURN QUERY
    SELECT au.id, p.profile_id, p.organisation_id, p.workspace_id
    FROM auth.users au
    CROSS JOIN LATERAL provision_user_for_supabase_auth_id(au.id) AS p(profile_id, organisation_id, workspace_id)
    WHERE NOT EXISTS (SELECT 1 FROM profiles pr WHERE pr.id = au.id::text);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------------
-- 4. Indexes for common lookups
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS ix_profiles_id ON profiles (id);
CREATE INDEX IF NOT EXISTS ix_workspaces_created_by ON workspaces (created_by);
CREATE INDEX IF NOT EXISTS ix_workspace_members_user_id ON workspace_members (user_id);

-- ---------------------------------------------------------------------------
-- 5. Backend-issued session tokens (optional, for future use)
-- ---------------------------------------------------------------------------
-- The backend currently validates Supabase JWTs but does not issue its own
-- session tokens. This table is reserved for future backend-issued sessions
-- (e.g. refresh tokens) if the team decides to move away from direct
-- Supabase GoTrue token validation.
CREATE TABLE IF NOT EXISTS backend_sessions (
    id VARCHAR(36) PRIMARY KEY DEFAULT gen_random_uuid()::text,
    user_id VARCHAR(36) NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    token_hash VARCHAR(64) NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    revoked_at TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS ix_backend_sessions_user_id ON backend_sessions (user_id);
CREATE INDEX IF NOT EXISTS ix_backend_sessions_token_hash ON backend_sessions (token_hash);

-- ---------------------------------------------------------------------------
-- 6. Dev user seed (optional, for local development only)
-- ---------------------------------------------------------------------------
-- Uncomment and run this block manually to create a dev user profile/org/workspace
-- after the auth user exists (created via Supabase dashboard or admin API).
--
-- INSERT INTO profiles (id, display_name, preferences)
-- VALUES (
--   '6c3004ca-60ab-41f0-9bdc-0505bee9171c',
--   'dev',
--   '{"appearance": "system"}'::jsonb
-- )
-- ON CONFLICT (id) DO NOTHING;

COMMENT ON FUNCTION provision_user_for_supabase_auth_id IS 'Provisions profile, organisation, workspace for a Supabase Auth user.';
COMMENT ON FUNCTION provision_existing_users IS 'Provisions all existing Supabase Auth users missing a profile row.';
