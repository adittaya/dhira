-- DHIRA — Migration 0017: Auth provisioning for Supabase Auth users.
--
-- Purpose:
--   Ensure every Supabase Auth user who signs up gets a matching profile,
--   organisation, workspace, and memberships — automatically. Supabase GoTrue
--   creates the auth.users row, but nothing else provisions the app-side rows.
--   This migration adds a helper function that can be called from a backend
--   /auth/signup endpoint after GoTrue user creation, plus a helper to backfill
--   users who signed up before this migration.
--
-- Apply AFTER migrations/0016_infra_activity_logs.sql. Safe to re-run.
--
-- NOTE: Supabase `auth.users` lives in the `auth` schema. Triggers on auth.users
-- require superuser privileges that client connections don't have. Instead, call
-- provision_user_for_supabase_auth_id('<auth_user_id>') from your backend
-- /auth/signup endpoint immediately after GoTrue user creation, or run
-- provision_existing_users() to backfill existing users.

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
    INSERT INTO profiles (id, display_name, preferences, created_at, updated_at)
    VALUES (
        auth_user_id::text,
        COALESCE(split_part(v_email, '@', 1), 'user-' || substr(auth_user_id::text, 1, 8)),
        json_build_object('appearance', 'system'),
        NOW(),
        NOW()
    )
    ON CONFLICT (id) DO UPDATE
        SET updated_at = NOW(),
            preferences = COALESCE(profiles.preferences, '{"appearance": "system"}'::json)
    RETURNING id INTO v_profile_id;

    -- 2) organisation owned by the user
    INSERT INTO organisations (id, name, owner_id, created_at, updated_at)
    VALUES (
        gen_random_uuid()::text,
        COALESCE(split_part(v_email, '@', 1), 'user') || ' Organisation',
        v_profile_id,
        NOW(),
        NOW()
    )
    RETURNING id INTO v_org_id;

    -- 3) organisation membership (owner)
    INSERT INTO organisation_members (id, organisation_id, user_id, role, status, created_at, updated_at)
    VALUES (gen_random_uuid()::text, v_org_id, v_profile_id, 'owner', 'active', NOW(), NOW())
    ON CONFLICT ON CONSTRAINT uq_org_member DO NOTHING;

    -- 4) default workspace
    INSERT INTO workspaces (id, organisation_id, name, slug, created_by, created_at, updated_at)
    VALUES (
        gen_random_uuid()::text,
        v_org_id,
        'Default',
        'default',
        v_profile_id,
        NOW(),
        NOW()
    )
    ON CONFLICT ON CONSTRAINT uq_workspace_slug DO UPDATE
        SET updated_at = NOW()
    RETURNING id INTO v_workspace_id;

    -- 5) workspace membership (owner)
    INSERT INTO workspace_members (id, workspace_id, user_id, role, status, created_at, updated_at)
    VALUES (gen_random_uuid()::text, v_workspace_id, v_profile_id, 'owner', 'active', NOW(), NOW())
    ON CONFLICT ON CONSTRAINT uq_ws_member DO NOTHING;

    RETURN QUERY SELECT v_profile_id, v_org_id, v_workspace_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ---------------------------------------------------------------------------
-- 2. Helper: provision an existing user who signed up before this migration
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
-- 3. Indexes for common lookups
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS ix_profiles_id ON profiles (id);
CREATE INDEX IF NOT EXISTS ix_workspaces_created_by ON workspaces (created_by);
CREATE INDEX IF NOT EXISTS ix_workspace_members_user_id ON workspace_members (user_id);

-- ---------------------------------------------------------------------------
-- 4. Backend-issued session tokens (optional, for future use)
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
-- 5. Comments
-- ---------------------------------------------------------------------------
COMMENT ON FUNCTION provision_user_for_supabase_auth_id IS 'Provisions profile, organisation, workspace for a Supabase Auth user.';
COMMENT ON FUNCTION provision_existing_users IS 'Provisions all existing Supabase Auth users missing a profile row.';
