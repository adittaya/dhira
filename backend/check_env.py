"""Debug script: report which backend env vars are present/missing.

MINIMAL Render stack: Supabase (DB + Auth) + Tigris (object storage).
LLM API keys and MCP servers are managed via the admin panel (stored in
Supabase DB), so they are NOT required env vars on Render.

Run locally:  set -a && . ./.env && set +a && uv run python backend/check_env.py
Prints only variable NAMES and presence — never secret values.
"""
import os
import sys

REQUIRED = {
    # --- Supabase / Postgres (critical) ---
    "SUPABASE_URL": "Supabase project URL",
    "NEXT_PUBLIC_SUPABASE_URL": "Supabase public URL (preferred)",
    "SUPABASE_ANON_KEY": "Supabase anon / publishable key",
    "SUPABASE_SERVICE_ROLE_KEY": "Supabase service-role JWT",
    "SUPABASE_DATABASE_PASSWORD": "Supabase DB password",
    "SUPABASE_DB_POOLER_HOST": "Supabase pooler host (IPv4 for Render)",
    "SUPABASE_JWT_SECRET": "Supabase JWT secret (HS256 verification)",
    # --- Tigris object storage ---
    "STORAGE_BACKEND": 'should be "tigris"',
    "TIGRIS_ACCESS_KEY_ID": "Tigris access key id",
    "TIGRIS_SECRET_ACCESS_KEY": "Tigris secret access key",
    "TIGRIS_ENDPOINT": "https://t3.storage.dev",
    "TIGRIS_REGION": "auto",
    "TIGRIS_BUCKET_PREFIX": "dhira-",
    # --- App / CORS / URLs ---
    "APP_ENVIRONMENT": "production",
    "API_BASE_URL": "https://<your-service>.onrender.com",
    "OAUTH_CALLBACK_BASE_URL": "https://<your-service>.onrender.com/api/v1",
    "FRONTEND_URL": "https://dhira.pages.dev",
    "ALLOWED_ORIGINS": "https://dhira.pages.dev",
}
OPTIONAL = {
    "MCP_SECRET_ENCRYPTION_KEY": "Fernet key for encrypted MCP/LLM credentials in DB "
    "(ephemeral if unset — admin panel can set it later)",
    "ADMIN_ALLOWED_EMAILS": "comma-separated admin emails",
    "SCHEDULER_TICK_TOKEN": "external cron tick token",
    "NVIDIA_API_KEY": "NOT required — LLM keys managed by admin panel",
}


def present(name):
    return bool(os.getenv(name, "").strip())


def main():
    missing_required = [k for k in REQUIRED if not present(k)]
    missing_optional = [k for k in OPTIONAL if not present(k)]

    print("=== Backend env var debug (minimal: Supabase + Tigris) ===")
    print(f"APP_ENVIRONMENT={os.getenv('APP_ENVIRONMENT', '(not set)')}")
    print()

    if missing_required:
        print("MISSING REQUIRED (set these in Render dashboard):")
        for k in missing_required:
            print(f"  [ ] {k}  ({REQUIRED[k]})")
    else:
        print("All REQUIRED vars are present.")

    print()
    print("Optional (LLM keys + MCP servers managed by admin panel):")
    for k in OPTIONAL:
        mark = "[x]" if present(k) else "[ ]"
        print(f"  {mark} {k}  ({OPTIONAL[k]})")

    print()
    from app.config import Settings
    try:
        s = Settings()
        print("Resolved database_url:", s.database_url)
        if "sqlite" in s.database_url:
            print("  WARNING: using SQLite (ephemeral on Render) — "
                  "set SUPABASE_DATABASE_PASSWORD + SUPABASE_DB_POOLER_HOST")
    except Exception as e:
        print("Settings load error:", e)

    print()
    if missing_required:
        print("RESULT: NOT READY for Render — set the missing vars above.")
        sys.exit(1)
    print("RESULT: Ready for Render (Supabase + Tigris only).")


if __name__ == "__main__":
    main()
