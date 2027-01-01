"""Configuration loading.

Flat key/values come ONLY from the repo-root `credential.json` / `.env` files.
The set includes secrets plus deploy identifiers (`CLOUDFLARE_ACCOUNT_ID`,
`NEXT_PUBLIC_SUPABASE_URL`, `GOOGLE_OAUTH_CLIENT_ID`) so all three local files can
share one key list. `NEXT_PUBLIC_*` is only a naming convention here: the value is
an environment/deploy input and is never hardcoded in source. Non-secret config
(model id, flags, limits) lives here with safe defaults and optional environment
overrides. Secrets never live in application config files.
"""
from __future__ import annotations

import json
import logging
import os
from dataclasses import dataclass, field
from functools import lru_cache
from pathlib import Path

log = logging.getLogger(__name__)

REPO_ROOT = Path(__file__).resolve().parents[2]

SECRET_KEYS = (
    "SUPABASE_ACCESS_TOKEN",
    "SUPABASE_SERVICE_ROLE_KEY",
    "SUPABASE_ANON_KEY",
    "SUPABASE_DATABASE_PASSWORD",
    "SUPABASE_JWT_SECRET",
    "CLOUDFLARE_ACCESS_TOKEN",
    "NVIDIA_API_KEY",
    "ADMIN_TOKEN",
    "GOOGLE_OAUTH_CLIENT_SECRET",
    "GOOGLE_DRIVE_API_KEY",
    "MCP_SECRET_ENCRYPTION_KEY",
    "SCHEDULER_TICK_TOKEN",
    "SCHEDULER_TOKEN",
    "TIGRIS_ACCESS_KEY_ID",
    "TIGRIS_SECRET_ACCESS_KEY",
)

# Deploy identifiers share the same flat files; treat all values as local/deploy inputs.
PUBLIC_FLAT_KEYS = (
    "ADMIN_ALLOWED_EMAILS",
    "CONTROL_PLANE_URL",
    "CLOUDFLARE_ACCOUNT_ID",
    "GOOGLE_OAUTH_CLIENT_ID",
    "NEXT_PUBLIC_SUPABASE_URL",
    # Optional Supabase session-pooler host ("host" or "host:port"). Set when the
    # runtime lacks IPv6 (the direct db.<ref>.supabase.co host is IPv6-only).
    "SUPABASE_DB_POOLER_HOST",
)

FLAT_KEYS = SECRET_KEYS + PUBLIC_FLAT_KEYS


class ConfigError(RuntimeError):
    """Raised at startup when required configuration is missing."""


def _decode_env_value(raw: str) -> str:
    """Decode simple dotenv values, including JSON-quoted values from the sync helper."""
    raw = raw.strip()
    if len(raw) >= 2 and raw[0] == raw[-1] == '"':
        try:
            return str(json.loads(raw))
        except json.JSONDecodeError:
            return raw[1:-1]
    if len(raw) >= 2 and raw[0] == raw[-1] == "'":
        return raw[1:-1].replace("\\'", "'").replace("\\\\", "\\")
    return raw


def _read_env_file(path: Path) -> dict[str, str]:
    if not path.exists():
        return {}
    values: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip()
        if key:
            values[key] = _decode_env_value(value)
    return values


def _read_secret_file(path: Path) -> dict[str, str]:
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ConfigError(f"{path.name} is not valid JSON") from exc
    if not isinstance(data, dict):
        raise ConfigError(f"{path.name} must contain a JSON object")
    return {str(k): str(v) for k, v in data.items() if not str(k).startswith("_")}


def _is_placeholder(value: str | None) -> bool:
    return not value or value.startswith(("REPLACE_WITH", "LEAVE_EMPTY", "[YOUR_"))


def _usable_flat_value(values: dict[str, str], name: str) -> str | None:
    value = values.get(name)
    return None if _is_placeholder(value) else value


@dataclass(slots=True)
class Settings:
    # --- flat values (credential.json then .env; environment wins) ---
    # Contains secrets and public identifiers; use secret() only for sensitive keys.
    secrets: dict[str, str] = field(default_factory=dict)

    # --- non-secret application config ---
    environment: str = "development"
    log_level: str = "INFO"
    api_base_url: str = "http://localhost:8000"
    frontend_url: str = "http://localhost:8080"
    allowed_origins: list[str] = field(default_factory=lambda: ["http://localhost:8080"])
    oauth_callback_base_url: str = "http://localhost:8000/api/v1"

    supabase_url: str = "http://localhost:54321"
    google_oauth_client_id: str = ""
    admin_allowed_emails: frozenset[str] = field(default_factory=frozenset)
    admin_token: str = ""
    control_plane_url: str = ""
    supabase_db_pooler_host: str = ""
    database_url_override: str | None = None
    db_echo: bool = False
    db_pool_size: int = 5
    db_max_overflow: int = 5
    db_pool_timeout: int = 30
    db_pool_recycle: int = 1800
    db_statement_timeout_ms: int = 15000

    nvidia_base_url: str = "https://integrate.api.nvidia.com/v1"
    nvidia_model: str = "meta/llama-3.3-70b-instruct"
    llm_timeout_seconds: float = 60.0
    llm_max_iterations: int = 6
    model_discovery_interval_seconds: int = 3600
    model_discovery_timeout_seconds: float = 15.0

    gateway_model: str = "default"
    gateway_base_url: str = ""

    agent_harness: str = "antigravity"
    antigravity_backend: str = "openai"
    antigravity_model: str = "gemini-3.1-pro-high"
    antigravity_enable_subagents: bool = True
    antigravity_compact_payload_chars: int = 12_000
    antigravity_native_events: bool = True
    antigravity_native_sessions: bool = False
    antigravity_native_mcp: bool = True
    antigravity_native_policies: bool = False
    antigravity_native_cancel: bool = True
    antigravity_native_skills: bool = True
    # Native storage: enable the SDK's builtin file/shell tools on a per-workspace
    # directory synchronised with object storage (Tigris/Supabase/local).
    antigravity_native_storage: bool = False
    antigravity_storage_bucket: str = "workspaces"
    antigravity_workspace_root: str = ""
    antigravity_save_dir: str = ""
    antigravity_app_data_dir: str = "/tmp/antigravity-app-data"
    antigravity_run_timeout_s: int = 1800
    api_port: int = 8000

    mcp_target_spec_version: str = "2026-07-28"
    mcp_fallback_spec_versions: tuple[str, ...] = ("2025-11-25", "2025-06-18")
    mcp_egress_allowlist: tuple[str, ...] = ()
    mcp_connect_timeout_seconds: float = 10.0
    mcp_tool_timeout_seconds: float = 30.0
    mcp_max_output_bytes: int = 262_144

    scheduler_poll_seconds: int = 20
    scheduler_lease_seconds: int = 120
    scheduler_tick_token: str = ""

    storage_local_dir: Path = field(default_factory=lambda: REPO_ROOT / ".local-storage")
    # Storage backend: "" (auto: tigris -> supabase -> local), "tigris", "supabase" or "local".
    storage_backend: str = ""
    tigris_endpoint: str = "https://t3.storage.dev"
    tigris_region: str = "auto"
    # Tigris bucket names are globally unique; prefix them to avoid collisions
    # (e.g. "dhira-" makes the logical "uploads" bucket "dhira-uploads").
    tigris_bucket_prefix: str = ""
    max_upload_bytes: int = 100 * 1024 * 1024
    upload_bucket: str = "uploads"
    upload_retention_days: int = 7
    storage_quota_bytes: int = 1024 * 1024 * 1024

    _encryption_key_cache: str = field(default="", init=False, repr=False, compare=False)

    def __post_init__(self) -> None:
        """Compute encryption key cache once so it's stable across accesses."""
        key = self.secret("MCP_SECRET_ENCRYPTION_KEY")
        if key:
            object.__setattr__(self, "_encryption_key_cache", key)
        else:
            from cryptography.fernet import Fernet

            ephemeral = Fernet.generate_key().decode()
            log.warning(
                "MCP_SECRET_ENCRYPTION_KEY not set — using an EPHEMERAL key. "
                "Stored secrets will not survive a restart. Development only."
            )
            object.__setattr__(self, "_encryption_key_cache", ephemeral)

    dev_auth_enabled: bool = True

    # TTL (seconds) for backend auth tokens issued by the control plane.
    # Short-lived by default (1 hour) and rotatable/revocable.
    backend_auth_token_ttl_seconds: int = 3600

    # Infrastructure activity/log persistence and retention.
    infra_log_bucket: str = "infra-logs"
    infra_event_retention_days: int = 30
    infra_log_retention_days: int = 90
    infra_log_signed_url_ttl_seconds: int = 300
    infra_setup_event_file: str = "/tmp/dhira-infra-events.jsonl"

    # ------------------------------------------------------------------
    def secret(self, name: str) -> str | None:
        value = self.secrets.get(name)
        return None if _is_placeholder(value) else value

    @property
    def has_real_supabase_secrets(self) -> bool:
        return bool(self.secret("SUPABASE_JWT_SECRET") or self.secret("SUPABASE_SERVICE_ROLE_KEY"))

    @property
    def cloudflare_account_id(self) -> str | None:
        """Public Cloudflare account identifier from the flat files (never a token)."""
        return self.secret("CLOUDFLARE_ACCOUNT_ID")

    @property
    def public_supabase_url(self) -> str | None:
        """Supabase URL env alias; a deploy input, never hardcoded in source."""
        return self.secret("NEXT_PUBLIC_SUPABASE_URL")

    @property
    def database_url(self) -> str:
        if self.database_url_override:
            return self.database_url_override
        password = self.secret("SUPABASE_DATABASE_PASSWORD")
        if not password:
            return f"sqlite:///{self.storage_local_dir / 'dhira.db'}"
        ref = self.supabase_url.rstrip("/").split("//")[-1].split(".")[0]
        from urllib.parse import quote_plus
        pooler = self.supabase_db_pooler_host.strip()
        if pooler:
            # Session pooler (IPv4-reachable): user is postgres.<ref>, db "postgres".
            host, _, port = pooler.partition(":")
            return (
                f"postgresql+psycopg://postgres.{quote_plus(ref)}:{quote_plus(password)}"
                f"@{host}:{port or '5432'}/postgres"
            )
        return f"postgresql+psycopg://postgres:{quote_plus(password)}@db.{ref}.supabase.co:5432/postgres"

    @property
    def resolved_gateway_url(self) -> str:
        return self.gateway_base_url or (
            f"http://127.0.0.1:{self.api_port}/api/v1/inference/gateway"
        )

    @property
    def encryption_key(self) -> str:
        """Fernet key for connector/MCP secrets. Dev fallback is ephemeral and logged."""
        return self._encryption_key_cache

    @classmethod
    def load(cls) -> Settings:
        secrets = _read_secret_file(REPO_ROOT / "credential.json")
        secrets.update(_read_env_file(REPO_ROOT / ".env"))
        for key in FLAT_KEYS:
            if key in os.environ:
                secrets[key] = os.environ[key]

        def flag(name: str, default: bool) -> bool:
            raw = os.getenv(name)
            if raw is None:
                return default
            return raw.strip().lower() in {"1", "true", "yes", "on"}

        def env_int(name: str, default: int) -> int:
            raw = (os.getenv(name) or "").strip()
            return int(raw) if raw else default

        def env_float(name: str, default: float) -> float:
            raw = (os.getenv(name) or "").strip()
            return float(raw) if raw else default

        origins = os.getenv("ALLOWED_ORIGINS")
        supabase_url_candidates = (
            os.getenv("NEXT_PUBLIC_SUPABASE_URL"),
            os.getenv("SUPABASE_URL"),
            _usable_flat_value(secrets, "NEXT_PUBLIC_SUPABASE_URL"),
        )
        resolved_supabase_url = next(
            (value.rstrip("/") for value in supabase_url_candidates if not _is_placeholder(value)),
            "http://localhost:54321",
        )
        flat_google_client_id = _usable_flat_value(secrets, "GOOGLE_OAUTH_CLIENT_ID")
        flat_admin_emails = _usable_flat_value(secrets, "ADMIN_ALLOWED_EMAILS")
        admin_email_source = os.getenv("ADMIN_ALLOWED_EMAILS") or flat_admin_emails or ""
        flat_admin_token = _usable_flat_value(secrets, "ADMIN_TOKEN")
        flat_control_plane_url = _usable_flat_value(secrets, "CONTROL_PLANE_URL")
        return cls(
            secrets=secrets,
            environment=os.getenv("APP_ENVIRONMENT", "development"),
            log_level=os.getenv("LOG_LEVEL", "INFO"),
            api_base_url=os.getenv("API_BASE_URL", "http://localhost:8000"),
            frontend_url=os.getenv("FRONTEND_URL", "http://localhost:8080"),
            allowed_origins=[o.strip() for o in origins.split(",")] if origins else
                            ["http://localhost:8080"],
            oauth_callback_base_url=os.getenv("OAUTH_CALLBACK_BASE_URL", "http://localhost:8000/api/v1"),
            supabase_url=resolved_supabase_url,
            google_oauth_client_id=(
                os.getenv("GOOGLE_OAUTH_CLIENT_ID") or flat_google_client_id or ""
            ),
            admin_allowed_emails=frozenset(
                email.strip().lower() for email in admin_email_source.split(",") if email.strip()
            ),
            admin_token=(os.getenv("ADMIN_TOKEN") or flat_admin_token or "").strip(),
            control_plane_url=(os.getenv("CONTROL_PLANE_URL") or flat_control_plane_url or "").strip().rstrip("/"),
            supabase_db_pooler_host=(
                os.getenv("SUPABASE_DB_POOLER_HOST")
                or _usable_flat_value(secrets, "SUPABASE_DB_POOLER_HOST")
                or ""
            ).strip(),
            database_url_override=os.getenv("DATABASE_URL_OVERRIDE"),
            db_echo=flag("DB_ECHO", False),
            db_pool_size=max(1, env_int("DB_POOL_SIZE", 5)),
            db_max_overflow=max(0, env_int("DB_MAX_OVERFLOW", 5)),
            db_pool_timeout=max(1, env_int("DB_POOL_TIMEOUT", 30)),
            db_pool_recycle=max(60, env_int("DB_POOL_RECYCLE", 1800)),
            db_statement_timeout_ms=max(
                1000, env_int("DB_STATEMENT_TIMEOUT_MS", 15000)
            ),
            nvidia_base_url=os.getenv("NVIDIA_BASE_URL", "https://integrate.api.nvidia.com/v1"),
            nvidia_model=os.getenv("NVIDIA_DEFAULT_MODEL", "meta/llama-3.3-70b-instruct"),
            llm_timeout_seconds=env_float("LLM_TIMEOUT_SECONDS", 60.0),
            llm_max_iterations=int(os.getenv("LLM_MAX_ITERATIONS", "6")),
            model_discovery_interval_seconds=max(
                60, int(os.getenv("MODEL_DISCOVERY_INTERVAL_SECONDS", "3600"))
            ),
            model_discovery_timeout_seconds=max(
                1.0, float(os.getenv("MODEL_DISCOVERY_TIMEOUT_SECONDS", "15"))
            ),
            gateway_model=os.getenv("GATEWAY_MODEL", "default"),
            gateway_base_url=os.getenv("GATEWAY_BASE_URL", ""),
            agent_harness=os.getenv("AGENT_HARNESS", "antigravity").strip().lower(),
            antigravity_backend=os.getenv("ANTIGRAVITY_BACKEND", "openai").strip().lower(),
            antigravity_model=os.getenv("ANTIGRAVITY_MODEL", "gemini-3.1-pro-high"),
            antigravity_enable_subagents=flag("ANTIGRAVITY_ENABLE_SUBAGENTS", True),
            antigravity_compact_payload_chars=max(
                8_000, int(os.getenv("ANTIGRAVITY_COMPACT_PAYLOAD_CHARS", "12000"))
            ),
            antigravity_native_events=flag("ANTIGRAVITY_NATIVE_EVENTS", True),
            antigravity_native_sessions=flag("ANTIGRAVITY_NATIVE_SESSIONS", False),
            antigravity_native_mcp=flag("ANTIGRAVITY_NATIVE_MCP", True),
            antigravity_native_policies=flag("ANTIGRAVITY_NATIVE_POLICIES", False),
            antigravity_native_cancel=flag("ANTIGRAVITY_NATIVE_CANCEL", True),
            antigravity_native_skills=flag("ANTIGRAVITY_NATIVE_SKILLS", True),
            antigravity_native_storage=flag("ANTIGRAVITY_NATIVE_STORAGE", False),
            antigravity_storage_bucket=os.getenv("ANTIGRAVITY_STORAGE_BUCKET", "workspaces"),
            antigravity_workspace_root=os.getenv("ANTIGRAVITY_WORKSPACE_ROOT", ""),
            antigravity_save_dir=os.getenv("ANTIGRAVITY_SAVE_DIR", ""),
            antigravity_app_data_dir=os.getenv(
                "ANTIGRAVITY_APP_DATA_DIR", "/tmp/antigravity-app-data"
            ),
            antigravity_run_timeout_s=env_int("ANTIGRAVITY_RUN_TIMEOUT_S", 1800),
            api_port=env_int("API_PORT", 8000),
            mcp_target_spec_version=os.getenv("MCP_TARGET_SPEC_VERSION", "2026-07-28"),
            mcp_egress_allowlist=tuple(
                h.strip().lower() for h in os.getenv("MCP_EGRESS_ALLOWLIST", "").split(",") if h.strip()
            ),
            mcp_connect_timeout_seconds=env_float("MCP_CONNECT_TIMEOUT_SECONDS", 10.0),
            mcp_tool_timeout_seconds=env_float("MCP_TOOL_TIMEOUT_SECONDS", 30.0),
            mcp_max_output_bytes=env_int("MCP_MAX_OUTPUT_BYTES", 262144),
            scheduler_poll_seconds=env_int("SCHEDULER_POLL_SECONDS", 20),
            scheduler_lease_seconds=env_int("SCHEDULER_LEASE_SECONDS", 120),
            scheduler_tick_token=os.getenv("SCHEDULER_TICK_TOKEN", ""),
            storage_local_dir=Path(os.getenv("STORAGE_LOCAL_DIR", str(REPO_ROOT / ".local-storage"))),
            storage_backend=os.getenv("STORAGE_BACKEND", "").strip().lower(),
            tigris_endpoint=os.getenv("TIGRIS_ENDPOINT", "https://t3.storage.dev").strip(),
            tigris_region=os.getenv("TIGRIS_REGION", "auto").strip() or "auto",
            tigris_bucket_prefix=os.getenv("TIGRIS_BUCKET_PREFIX", "").strip(),
            max_upload_bytes=env_int("MAX_UPLOAD_BYTES", 100 * 1024 * 1024),
            upload_bucket=os.getenv("UPLOAD_BUCKET") or "uploads",
            upload_retention_days=max(1, env_int("UPLOAD_RETENTION_DAYS", 7)),
            storage_quota_bytes=max(1, env_int("STORAGE_QUOTA_BYTES", 1024 * 1024 * 1024)),
            dev_auth_enabled=flag("DEV_AUTH_ENABLED", False),
            backend_auth_token_ttl_seconds=env_int(
                "BACKEND_AUTH_TOKEN_TTL_SECONDS", 3600
            ),
            infra_log_bucket=os.getenv("INFRA_LOG_BUCKET", "infra-logs").strip() or "infra-logs",
            infra_event_retention_days=max(1, env_int("INFRA_EVENT_RETENTION_DAYS", 30)),
            infra_log_retention_days=max(1, env_int("INFRA_LOG_RETENTION_DAYS", 90)),
            infra_log_signed_url_ttl_seconds=max(
                30, env_int("INFRA_LOG_SIGNED_URL_TTL_SECONDS", 300)
            ),
            infra_setup_event_file=os.getenv(
                "DHIRA_EVENT_FILE", "/tmp/dhira-infra-events.jsonl"
            ),
        )


@lru_cache
def get_settings() -> Settings:
    return Settings.load()
# Force rebuild to pick up AGENT_HARNESS=inprocess
