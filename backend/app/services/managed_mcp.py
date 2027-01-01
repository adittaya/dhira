"""Platform-managed MCP catalogue and tool synchronization.

These servers are configured by the Google-allowlisted administrator and are
available to every workspace. Endpoints and tokens are never embedded in source or
returned to clients: the admin panel only sees whether they are configured.

Google Drive and Google Colab are account-scoped. Each Google account is one
session: exactly one Drive MCP and exactly one Colab MCP are paired by the same
normalized account email. This lets an owner run multiple independent Colab
sessions, each with its own Drive access.
"""
from __future__ import annotations

import hashlib

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.mcp import McpToolSpec
from ..errors import ApiError
from ..models import ManagedMcpServer, ManagedMcpTool, new_id, utcnow

# Descriptors only. No endpoint, account or credential value lives here.
PRESETS: dict[str, dict[str, object]] = {
    "github": {
        "display_name": "GitHub (platform)",
        "description": "Owner-provided, no-auth MCP with the full GitHub tool list for repository work.",
        "auth_required": False,
        "shared_account_group": None,
        "account_scoped": False,
    },
    "google_drive": {
        "display_name": "Google Drive (platform)",
        "description": "This session's Drive MCP, using the account paired with its Colab MCP.",
        "auth_required": False,
        "shared_account_group": "google",
        "account_scoped": True,
    },
    "google_colab": {
        "display_name": "Google Colab (platform)",
        "description": "This session's Colab MCP, using the same Google account as its Drive MCP.",
        "auth_required": False,
        "shared_account_group": "google",
        "account_scoped": True,
    },
}

DRIVE_PROVIDER = "google_drive"
COLAB_PROVIDER = "google_colab"


def sandbox_server_name(provider: str, server_id: str) -> str:
    """Deterministic native MCP server name for one sandbox provider row.

    Must match the SDK's server-name constraint (``^[a-zA-Z0-9_-]+$``). The short
    hash keeps identically named sandboxes distinct while staying stable across
    runs so the agent can map ``list_sandboxes`` results to the right MCP server.
    """
    slug = hashlib.sha1(server_id.encode()).hexdigest()[:8]
    short = "colab" if "colab" in provider else "drive"
    return f"sandbox_{short}_{slug}"


def known_provider(provider: str) -> dict[str, object]:
    preset = PRESETS.get(provider)
    if preset is None:
        raise ApiError(404, "unknown_provider", "This managed MCP option does not exist")
    return preset


def normalize_email(value: str | None) -> str:
    return str(value or "").strip().lower()


def all_servers(db: Session) -> list[ManagedMcpServer]:
    return list(db.scalars(select(ManagedMcpServer)).all())


def get_server(
    db: Session, provider: str, session_key: str | None = None
) -> ManagedMcpServer | None:
    """Resolve a server by provider and optional session key.

    Legacy provider-only callers keep working while a provider has one row.
    Once multiple sessions exist they must pass a session_key; otherwise the
    request is ambiguous instead of silently picking one account.
    """
    known_provider(provider)
    query = select(ManagedMcpServer).where(ManagedMcpServer.provider == provider)
    if session_key is not None:
        query = query.where(ManagedMcpServer.session_key == session_key)
    rows = list(db.scalars(query).all())
    if len(rows) > 1:
        raise ApiError(
            409, "ambiguous_session",
            "Multiple sessions exist for this provider; specify session_key",
        )
    return rows[0] if rows else None


def require_server(db: Session, provider: str, session_key: str | None = None) -> ManagedMcpServer:
    server = get_server(db, provider, session_key)
    if not server or not server.endpoint:
        raise ApiError(400, "not_configured", f"{provider} MCP has not been configured yet")
    return server


def option_rows(db: Session) -> list[dict]:
    servers = all_servers(db)
    tools = db.scalars(select(ManagedMcpTool)).all()
    tools_by_server: dict[str, list[ManagedMcpTool]] = {}
    for tool in tools:
        tools_by_server.setdefault(tool.server_id, []).append(tool)

    rows: list[dict] = []
    for provider, preset in PRESETS.items():
        matches = [row for row in servers if row.provider == provider]
        matches.sort(key=lambda row: (
            row.session_label or row.account_email or row.session_key,
            row.id,
        ))
        if not matches:
            matches = [None]
        for server in matches:
            server_tools = tools_by_server.get(server.id, []) if server else []
            account_scoped = bool(preset["account_scoped"])
            rows.append({
                "server_id": server.id if server else "",
                "provider": provider,
                "session_key": server.session_key if server else "default",
                "session_label": server.session_label if server else None,
                "account_email": server.account_email if server else None,
                "account_scoped": account_scoped,
                "display_name": str(preset["display_name"]),
                "description": str(preset["description"]),
                "auth_required": bool(preset["auth_required"]),
                "shared_account_group": preset["shared_account_group"],
                "configured": bool(server and server.endpoint),
                "endpoint_configured": bool(server and server.endpoint),
                "status": server.status if server else "not_configured",
                "health": server.health if server else "unchecked",
                "tool_count": len(server_tools),
                "enabled_tool_count": sum(1 for tool in server_tools if tool.enabled),
                "last_checked_at": server.last_checked_at if server else None,
            })
    return rows


def find_option(
    rows: list[dict], provider: str, session_key: str
) -> dict | None:
    return next(
        (
            row for row in rows
            if row["provider"] == provider and row["session_key"] == session_key
        ),
        None,
    )


def google_sessions(db: Session) -> list[dict]:
    """Pair each Google account's Colab row with its Drive row."""
    rows = option_rows(db)
    keys = {
        row["session_key"]
        for row in rows
        if row["account_scoped"] and row["session_key"] != "default"
    }
    sessions: list[dict] = []
    for key in sorted(keys):
        colab = find_option(rows, COLAB_PROVIDER, key)
        drive = find_option(rows, DRIVE_PROVIDER, key)
        sessions.append({
            "session_key": key,
            "account_email": key,
            "session_label": (colab or drive or {}).get("session_label") or key,
            "colab": colab,
            "drive": drive,
        })
    return sessions


def shared_google_account(db: Session) -> dict | None:
    """Legacy single-account view; the admin UI uses /google-sessions."""
    sessions = google_sessions(db)
    if not sessions:
        return None
    first = sessions[0]
    return {
        "email": first["account_email"],
        "providers": [
            provider
            for provider, option in (
                (COLAB_PROVIDER, first["colab"]),
                (DRIVE_PROVIDER, first["drive"]),
            )
            if option is not None
        ],
    }


def ensure_google_session(
    db: Session, account_email: str, session_label: str | None = None
) -> bool:
    """Add any missing Colab/Drive rows for one account. Caller controls the commit."""
    email = normalize_email(account_email)
    if not email or "@" not in email:
        raise ApiError(400, "invalid_account_email", "A valid Google account email is required")
    existing = [
        server for server in all_servers(db)
        if server.session_key == email
        and server.provider in (COLAB_PROVIDER, DRIVE_PROVIDER)
    ]
    present = {server.provider for server in existing}
    if present == {COLAB_PROVIDER, DRIVE_PROVIDER}:
        return False
    label = str(session_label or "").strip()[:120] or email
    for server in existing:
        if not server.session_label:
            server.session_label = label
    for provider in (COLAB_PROVIDER, DRIVE_PROVIDER):
        if provider in present:
            continue
        preset = known_provider(provider)
        db.add(ManagedMcpServer(
            id=new_id(),
            provider=provider,
            session_key=email,
            session_label=label,
            account_email=email,
            display_name=str(preset["display_name"]),
            description=str(preset["description"]),
            config={"account_email": email},
            shared_account_group="google",
            status="not_configured",
            health="unchecked",
        ))
    # Tests and some deployments disable autoflush; make the new rows visible
    # to the caller's immediate follow-up lookup.
    db.flush()
    return True


def create_google_session(
    db: Session, account_email: str, session_label: str | None = None
) -> dict:
    email = normalize_email(account_email)
    if not ensure_google_session(db, email, session_label):
        raise ApiError(409, "session_exists", "This Google account already has a Colab/Drive session")
    db.commit()
    return next(session for session in google_sessions(db) if session["session_key"] == email)


def delete_google_session(db: Session, session_key: str) -> int:
    key = normalize_email(session_key)
    servers = [
        server for server in all_servers(db)
        if server.session_key == key
        and server.provider in (COLAB_PROVIDER, DRIVE_PROVIDER)
    ]
    for server in servers:
        db.delete(server)
    db.commit()
    return len(servers)


def sandbox_mcp_summary(option: dict | None, provider: str) -> dict:
    option = option or {}
    return {
        "provider": option.get("provider", provider),
        "configured": bool(option.get("configured")),
        "tool_count": int(option.get("tool_count", 0)),
        "enabled_tool_count": int(option.get("enabled_tool_count", 0)),
        "status": option.get("status") or "not_configured",
    }


def sandbox_rows(db: Session) -> list[dict]:
    """Admin-facing view of every sandbox (a named Colab + Drive MCP pair)."""
    rows: list[dict] = []
    for session in google_sessions(db):
        colab = session["colab"] or {}
        drive = session["drive"] or {}
        configured = any(option.get("configured") for option in (colab, drive))
        ready = all(
            option.get("configured") and option.get("status") == "active"
            for option in (colab, drive)
        )
        rows.append({
            "id": session["session_key"],
            "name": session["session_label"] or session["session_key"],
            "email": session["account_email"],
            "status": "ready" if ready else ("connecting" if configured else "draft"),
            "colab": sandbox_mcp_summary(colab, COLAB_PROVIDER),
            "drive": sandbox_mcp_summary(drive, DRIVE_PROVIDER),
        })
    return rows


def sandbox_row(db: Session, session_key: str) -> dict | None:
    key = normalize_email(session_key)
    return next((row for row in sandbox_rows(db) if row["id"] == key), None)


def sandbox_servers(db: Session, session_key: str) -> list[ManagedMcpServer]:
    key = normalize_email(session_key)
    return [
        server for server in all_servers(db)
        if server.session_key == key
        and server.provider in (COLAB_PROVIDER, DRIVE_PROVIDER)
    ]


def agent_sandbox_directory(db: Session) -> list[dict]:
    """Agent-facing sandbox directory: names, readiness and native server mapping.

    Deliberately omits endpoints, tokens and account emails. The agent uses the
    returned provider ``server_name`` values to pick the matching Colab + Drive
    tools from the same sandbox.
    """
    rows = all_servers(db)
    tools = db.scalars(select(ManagedMcpTool)).all()
    tools_by_server: dict[str, list[ManagedMcpTool]] = {}
    for tool in tools:
        tools_by_server.setdefault(tool.server_id, []).append(tool)

    by_session: dict[str, dict[str, ManagedMcpServer]] = {}
    for row in rows:
        if row.provider in (COLAB_PROVIDER, DRIVE_PROVIDER):
            by_session.setdefault(row.session_key, {})[row.provider] = row

    result: list[dict] = []
    for key in sorted(by_session):
        pair = by_session[key]
        colab = pair.get(COLAB_PROVIDER)
        drive = pair.get(DRIVE_PROVIDER)
        label = (colab or drive).session_label or (colab or drive).session_key

        def provider_entry(
            server: ManagedMcpServer | None, provider: str
        ) -> dict:
            if server is None:
                return {
                    "configured": False,
                    "active": False,
                    "server_name": None,
                    "tools": [],
                }
            enabled = sorted(
                tool.name for tool in tools_by_server.get(server.id, []) if tool.enabled
            )
            return {
                "configured": bool(server.endpoint),
                "active": bool(server.endpoint and server.status == "active"),
                "server_name": sandbox_server_name(provider, server.id),
                "tools": enabled,
            }

        colab_entry = provider_entry(colab, COLAB_PROVIDER)
        drive_entry = provider_entry(drive, DRIVE_PROVIDER)
        configured = bool(colab_entry["configured"] or drive_entry["configured"])
        ready = bool(colab_entry["active"] and drive_entry["active"])
        usable = bool(
            ready
            and colab_entry["tools"]
            and drive_entry["tools"]
        )
        result.append({
            "name": label,
            "status": "ready" if ready else ("connecting" if configured else "draft"),
            "usable": usable,
            "colab": colab_entry,
            "drive": drive_entry,
        })
    return result


def confirm_sandbox(db: Session, session_key: str) -> int:
    """Activate the scanned MCPs so their tools become available to agents."""
    servers = [
        server for server in sandbox_servers(db, session_key)
        if server.endpoint and server.status != "awaiting_auth"
    ]
    if not servers:
        raise ApiError(
            400, "sandbox_not_configured",
            "Scan at least one MCP link before confirming this sandbox",
        )
    for server in servers:
        server.status = "active"
        server.health = "healthy"
    return len(servers)


def sync_tools(
    db: Session, server: ManagedMcpServer, discovered: list[McpToolSpec]
) -> list[ManagedMcpTool]:
    """Discover the full tool list; new tools are enabled, existing choices are preserved."""
    existing = {
        row.name: row
        for row in db.scalars(
            select(ManagedMcpTool).where(ManagedMcpTool.server_id == server.id)
        ).all()
    }
    for spec in discovered:
        row = existing.get(spec.name)
        if row:
            row.description = spec.description
            row.input_schema = spec.input_schema
            continue
        row = ManagedMcpTool(
            id=new_id(), server_id=server.id, name=spec.name,
            description=spec.description, input_schema=spec.input_schema,
            enabled=True, requires_approval=True,
        )
        db.add(row)
        existing[spec.name] = row
    server.health = "healthy"
    server.last_checked_at = utcnow()
    if discovered:
        server.status = "active"
    return list(existing.values())
