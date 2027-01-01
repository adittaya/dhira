"""Platform administration routes.

Every route depends on `require_google_admin`: the session must come from Google or an
allowlisted verified developer email account via Supabase, and the account email must be in
the owner-controlled allowlist.

This is also where the owner registers the backend-managed GitHub / Drive / Colab
MCPs. Google sessions pair one Drive MCP with one Colab MCP per Google account.
Endpoints and tokens are admin inputs only — they are encrypted at rest and are
never echoed back to a client, log or audit event.
"""
from __future__ import annotations

from datetime import UTC, datetime, timedelta

from fastapi import APIRouter, Depends, Query
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from ..adapters.mcp import McpClient, McpError, SsrfBlocked, validate_endpoint
from ..audit import audit
from ..auth import UserContext
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import require_google_admin
from ..errors import ApiError
from ..models import (
    AgentRun,
    ManagedMcpServer,
    ManagedMcpTool,
    SandboxRuntime,
    UsageEvent,
    new_id,
    utcnow,
)
from ..schemas import (
    ManagedGoogleAccountOut,
    ManagedGoogleSessionCreate,
    ManagedGoogleSessionOut,
    ManagedMcpConfigure,
    ManagedMcpOptionOut,
    ManagedMcpToolOut,
    ManagedMcpToolUpdate,
    McpTestIn,
    ModelDefaultSet,
    ModelEntryCreate,
    ModelEntryUpdate,
    ModelProviderConfigure,
    SandboxCapacityOut,
    SandboxConnectResult,
    SandboxCreate,
    SandboxMcpConnect,
    SandboxOut,
    SandboxRuntimeCreate,
    SandboxRuntimeOut,
    SandboxRuntimeUpdate,
    StoragePolicyUpdate,
)
from ..security import decrypt_secret, encrypt_secret
from ..services import active_runs, model_management, tool_catalog
from ..services.managed_mcp import (
    COLAB_PROVIDER,
    DRIVE_PROVIDER,
    confirm_sandbox,
    create_google_session,
    delete_google_session,
    ensure_google_session,
    find_option,
    get_server,
    google_sessions,
    known_provider,
    normalize_email,
    option_rows,
    require_server,
    sandbox_row,
    sandbox_rows,
    sandbox_servers,
    shared_google_account,
    sync_tools,
)
from ..services.platform_settings import update_storage_policy
from ..services.retention import prune_expired_uploads, storage_status
from ..services.sandbox_pool import (
    create_runtime,
    delete_runtime,
    mark_runtime_offline,
    runtime_capacity,
)

router = APIRouter(prefix="/api/v1/admin", tags=["admin"])


def _ambiguous() -> ApiError:
    return ApiError(
        409, "ambiguous_session",
        "Multiple sessions exist for this provider; specify session_key",
    )


def _option(db: Session, provider: str, session_key: str | None = None) -> dict:
    rows = [row for row in option_rows(db) if row["provider"] == provider]
    if session_key is not None:
        row = find_option(rows, provider, session_key)
        if not row:
            raise ApiError(404, "session_not_found", "Managed MCP session not found")
        return row
    if len(rows) > 1:
        raise _ambiguous()
    if not rows:
        raise ApiError(404, "session_not_found", "Managed MCP session not found")
    return rows[0]


def _configured_server(
    db: Session, provider: str, session_key: str | None = None
) -> ManagedMcpServer:
    return require_server(db, provider, session_key)


def _tool_out(tool: ManagedMcpTool, server: ManagedMcpServer) -> dict:
    return {
        "id": tool.id,
        "server_id": tool.server_id,
        "provider": server.provider,
        "session_key": server.session_key,
        "name": tool.name,
        "description": tool.description,
        "input_schema": tool.input_schema,
        "enabled": tool.enabled,
        "requires_approval": tool.requires_approval,
    }


def _client(settings: Settings, server: ManagedMcpServer) -> McpClient:
    return McpClient(
        settings,
        server.endpoint,
        decrypt_secret(server.encrypted_auth_ref) if server.encrypted_auth_ref else "",
    )


@router.get("/access", summary="Confirm administrator access")
def admin_access(user: UserContext = Depends(require_google_admin)) -> dict:
    return {
        "allowed": True,
        "provider": user.provider,
        "email": user.email,
    }


@router.get("/session", summary="Describe the current admin session without secrets")
def admin_session(user: UserContext = Depends(require_google_admin)) -> dict:
    return {
        "user_id": user.id,
        "email": user.email,
        "email_verified": user.email_verified,
        "provider": user.provider,
        "google_only": False,
    }


@router.get("/observability", summary="Runtime status, model usage and recent runs")
def observability(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
) -> dict:
    """Admin monitoring: harness/native-flag status, active runs, 7-day token usage
    by provider/model, and the 20 most recent runs. Usage is token counts; per-run
    cost estimation is not yet wired (UsageEvent.cost_estimate_usd stays 0)."""
    since = utcnow() - timedelta(days=7)
    usage_rows = db.execute(
        select(
            UsageEvent.provider,
            UsageEvent.model,
            func.coalesce(func.sum(UsageEvent.units), 0),
            func.count(UsageEvent.id),
        )
        .where(UsageEvent.created_at >= since)
        .group_by(UsageEvent.provider, UsageEvent.model)
        .order_by(func.sum(UsageEvent.units).desc())
    ).all()
    runs = db.scalars(select(AgentRun).order_by(AgentRun.created_at.desc()).limit(20)).all()
    from ..routers.inference import gateway_trace

    return {
        "runtime": {
            "harness": settings.agent_harness,
            "native_events": settings.antigravity_native_events,
            "native_sessions": settings.antigravity_native_sessions,
            "native_cancel": settings.antigravity_native_cancel,
        },
        "active_runs": len(active_runs.active_run_ids()),
        "gateway_requests": list(gateway_trace),
        "usage": [
            {"provider": str(r[0]), "model": str(r[1]), "tokens": int(r[2] or 0), "calls": int(r[3] or 0)}
            for r in usage_rows
        ],
        "recent_runs": [
            {
                "id": r.id,
                "status": r.status,
                "provider": r.provider,
                "model": r.model,
                "usage": r.usage or {},
                "created_at": r.created_at,
                "finished_at": r.finished_at,
            }
            for r in runs
        ],
    }


@router.get("/tools", summary="Unified tool catalog organized by capability category")
def tool_catalog_endpoint(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
) -> dict:
    """Every platform tool (built-ins + managed MCP operations) grouped by capability
    category, each with its enable/approval state and toggle target. Categories come
    from a curated provider/source mapping — never inferred from tool names."""
    return {
        "categories": [{"id": cid, "label": label} for cid, label in tool_catalog.CATEGORIES],
        "tools": tool_catalog.build_catalog(db),
    }


@router.get("/managed-mcp", response_model=list[ManagedMcpOptionOut])
def managed_mcp_options(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """One row per configured provider/session. Never contains endpoint or token."""
    return option_rows(db)


@router.get("/managed-mcp/accounts", response_model=list[ManagedGoogleSessionOut])
def managed_google_sessions(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Paired Colab + Drive MCPs for every Google account session."""
    return google_sessions(db)


@router.post("/managed-mcp/google-sessions", response_model=ManagedGoogleSessionOut)
def add_google_session(
    payload: ManagedGoogleSessionCreate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Create the empty Colab + Drive pair for one more Google account."""
    session = create_google_session(db, payload.account_email, payload.session_label)
    audit(
        db, action="managed_mcp.session_created", actor_id=user.id,
        resource_type="managed_mcp", resource_id=session["session_key"],
        metadata={"session_key": session["session_key"]}, commit=False,
    )
    db.commit()
    return session


@router.delete("/managed-mcp/google-sessions/{session_key:path}")
def remove_google_session(
    session_key: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    key = normalize_email(session_key)
    deleted = delete_google_session(db, key)
    if not deleted:
        raise ApiError(404, "session_not_found", "Google MCP session not found")
    audit(
        db, action="managed_mcp.session_deleted", actor_id=user.id,
        resource_type="managed_mcp", resource_id=key,
        metadata={"session_key": key}, commit=False,
    )
    db.commit()
    return {"deleted": deleted, "session_key": key}


@router.get("/sandboxes", response_model=list[SandboxOut])
def list_sandboxes(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Every owner-named sandbox. Endpoints and tokens are never returned."""
    return sandbox_rows(db)


@router.post("/sandboxes", response_model=SandboxOut, status_code=201)
def add_sandbox(
    payload: SandboxCreate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Name a new sandbox and give it the Google account that backs it."""
    name = payload.name.strip()[:120]
    if not name:
        raise ApiError(400, "name_required", "A sandbox name is required")
    session = create_google_session(db, payload.email, name)
    audit(
        db, action="sandbox.created", actor_id=user.id,
        resource_type="sandbox", resource_id=session["session_key"],
        metadata={"name": name}, commit=False,
    )
    db.commit()
    return sandbox_row(db, session["session_key"])


@router.delete("/sandboxes/{session_key}")
def remove_sandbox(
    session_key: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    key = normalize_email(session_key)
    deleted = delete_google_session(db, key)
    if not deleted:
        raise ApiError(404, "sandbox_not_found", "Sandbox not found")
    audit(
        db, action="sandbox.deleted", actor_id=user.id,
        resource_type="sandbox", resource_id=key, commit=False,
    )
    db.commit()
    return {"deleted": deleted, "id": key}


@router.post("/sandboxes/{session_key}/mcp/{provider}", response_model=SandboxConnectResult)
def scan_sandbox_mcp(
    session_key: str,
    provider: str,
    payload: SandboxMcpConnect,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    """Paste a sandbox MCP link: validate, probe and scan every published tool.

    Open links are discovered immediately for the confirmation card. Protected
    links return `auth_required` so the owner can supply a token before retrying.
    No endpoint, token or tool schema is exposed to other tenants.
    """
    key = normalize_email(session_key)
    preset = known_provider(provider)
    if not preset["account_scoped"] or provider not in (COLAB_PROVIDER, DRIVE_PROVIDER):
        raise ApiError(
            400, "invalid_sandbox_provider",
            "Only Google Colab and Google Drive MCPs belong to a sandbox",
        )
    if not sandbox_servers(db, key):
        raise ApiError(404, "sandbox_not_found", "Sandbox not found")

    endpoint = payload.endpoint.strip()
    if not endpoint:
        raise ApiError(400, "endpoint_required", "An HTTPS MCP link is required")
    try:
        validate_endpoint(endpoint, settings)
    except SsrfBlocked as exc:
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc

    server = get_server(db, provider, key)
    if not server:
        raise ApiError(404, "sandbox_not_found", "Sandbox MCP not found")
    was_active = server.status == "active"
    server.endpoint = endpoint
    server.account_email = key
    server.config = {**(server.config or {}), "account_email": key}
    if payload.auth_token:
        server.encrypted_auth_ref = encrypt_secret(payload.auth_token)
    server.status = "configured"
    server.health = "unchecked"
    db.commit()

    token = decrypt_secret(server.encrypted_auth_ref) if server.encrypted_auth_ref else ""
    client = McpClient(settings, endpoint, token)
    try:
        discovered, challenge = client.probe()
    except SsrfBlocked as exc:
        server.health = "blocked"
        db.commit()
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc
    except McpError as exc:
        server.health = "unhealthy"
        db.commit()
        raise ApiError(502, "mcp_discovery_failed", str(exc)[:500]) from exc
    finally:
        client.close()

    if challenge is not None:
        server.status = "awaiting_auth"
        db.commit()
        return SandboxConnectResult(
            provider=provider,
            configured=True,
            auth_required=True,
            error=(
                "This MCP link requires authorization. Add an access token and "
                "scan again, or use an open sandbox MCP link."
            ),
        )

    tools = sync_tools(db, server, discovered)
    # Discovered tools stay inactive until the owner confirms the sandbox.
    if not was_active:
        server.status = "configured"
    audit(
        db, action="sandbox.mcp_scanned", actor_id=user.id,
        resource_type="sandbox", resource_id=key,
        metadata={"provider": provider, "count": len(discovered)}, commit=False,
    )
    db.commit()
    return SandboxConnectResult(
        provider=provider,
        configured=True,
        tools=[_tool_out(tool, server) for tool in tools],
    )


@router.post("/sandboxes/{session_key}/rescan", response_model=SandboxOut)
def rescan_sandbox_tools(
    session_key: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    """Refresh tools from a connected sandbox's stored MCP links, without recreating it."""
    key = normalize_email(session_key)
    servers = [server for server in sandbox_servers(db, key) if server.endpoint]
    if not servers:
        raise ApiError(
            400, "sandbox_not_configured",
            "Configure at least one sandbox MCP link before refreshing tools",
        )

    for server in servers:
        try:
            validate_endpoint(server.endpoint, settings)
        except SsrfBlocked as exc:
            server.health = "blocked"
            db.commit()
            raise ApiError(400, "ssrf_blocked", str(exc)) from exc

        client = _client(settings, server)
        try:
            discovered, challenge = client.probe()
        except SsrfBlocked as exc:
            server.health = "blocked"
            db.commit()
            raise ApiError(400, "ssrf_blocked", str(exc)) from exc
        except McpError as exc:
            server.health = "unhealthy"
            db.commit()
            raise ApiError(502, "mcp_discovery_failed", str(exc)[:500]) from exc
        finally:
            client.close()

        if challenge is not None:
            server.status = "awaiting_auth"
            server.health = "unhealthy"
            db.commit()
            raise ApiError(
                409, "mcp_auth_required",
                f"Stored authorization for {server.provider} is no longer valid. "
                "Update its MCP link, then scan again.",
            )

        sync_tools(db, server, discovered)
        audit(
            db, action="sandbox.tools_rescanned", actor_id=user.id,
            resource_type="sandbox", resource_id=key,
            metadata={"provider": server.provider, "count": len(discovered)}, commit=False,
        )
    db.commit()
    return sandbox_row(db, key)


@router.post("/sandboxes/{session_key}/confirm", response_model=SandboxOut)
def confirm_admin_sandbox(
    session_key: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Finish the wizard: activate scanned MCPs so agents can use their tools."""
    key = normalize_email(session_key)
    if not sandbox_servers(db, key):
        raise ApiError(404, "sandbox_not_found", "Sandbox not found")
    count = confirm_sandbox(db, key)
    audit(
        db, action="sandbox.confirmed", actor_id=user.id,
        resource_type="sandbox", resource_id=key,
        metadata={"mcp_count": count}, commit=False,
    )
    db.commit()
    return sandbox_row(db, key)


@router.get("/managed-mcp/account", response_model=ManagedGoogleAccountOut | None)
def managed_google_account(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Legacy single-account view; use /managed-mcp/accounts for multiple sessions."""
    return shared_google_account(db)


@router.get("/managed-mcp/tools/{tool_id}", response_model=ManagedMcpToolOut)
def managed_tool(
    tool_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    tool = db.get(ManagedMcpTool, tool_id)
    if not tool:
        raise ApiError(404, "not_found", "Managed MCP tool not found")
    server = db.get(ManagedMcpServer, tool.server_id)
    return _tool_out(tool, server) if server else tool


@router.patch("/managed-mcp/tools/{tool_id}", response_model=ManagedMcpToolOut)
def update_managed_tool(
    tool_id: str,
    payload: ManagedMcpToolUpdate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    tool = db.get(ManagedMcpTool, tool_id)
    if not tool:
        raise ApiError(404, "not_found", "Managed MCP tool not found")
    if payload.enabled is not None:
        tool.enabled = payload.enabled
    if payload.requires_approval is not None:
        tool.requires_approval = payload.requires_approval
    server = db.get(ManagedMcpServer, tool.server_id)
    audit(
        db, action="managed_mcp.tool_updated", actor_id=user.id,
        resource_type="managed_mcp", resource_id=tool.id,
        metadata={
            "provider": server.provider if server else "",
            "session_key": server.session_key if server else "",
            "enabled": tool.enabled,
        },
        commit=False,
    )
    db.commit()
    return _tool_out(tool, server) if server else tool


@router.put("/managed-mcp/{provider}", response_model=ManagedMcpOptionOut)
def configure_managed_mcp(
    provider: str,
    payload: ManagedMcpConfigure,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    session_key: str | None = Query(default=None),
):
    """Register an owner-provided MCP. Endpoint/token are write-only."""
    preset = known_provider(provider)
    endpoint = payload.endpoint.strip()
    if not endpoint:
        raise ApiError(400, "endpoint_required", "An HTTPS MCP endpoint is required")
    try:
        validate_endpoint(endpoint, settings)
    except SsrfBlocked as exc:
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc

    config: dict = {}
    account_email: str | None = None
    if preset["account_scoped"]:
        requested_key = normalize_email(session_key)
        payload_email = normalize_email(payload.account_email)
        if requested_key and payload_email and requested_key != payload_email:
            raise ApiError(
                409, "account_mismatch",
                "The session account and the Google account email must match",
            )
        # A provider-only lookup is supported for legacy single-session setups;
        # get_server raises a clear 409 once several accounts exist.
        server = get_server(db, provider, requested_key or payload_email or None)
        if server:
            account_email = (
                payload_email
                or requested_key
                or server.account_email
                or normalize_email((server.config or {}).get("account_email"))
            )
        else:
            account_email = payload_email or requested_key
        if not account_email:
            raise ApiError(
                400, "account_email_required",
                "The Google account email is required for Drive and Colab sessions",
            )
        session_key = account_email
        config["account_email"] = account_email
    else:
        session_key = "default"

    server = get_server(db, provider, session_key)
    if not server:
        if preset["account_scoped"]:
            ensure_google_session(db, account_email or "", payload.session_label)
            server = get_server(db, provider, session_key)
        else:
            server = ManagedMcpServer(
                id=new_id(), provider=provider, session_key=session_key,
                display_name=str(preset["display_name"]),
                description=str(preset["description"]),
            )
            db.add(server)
    server.endpoint = endpoint
    server.session_key = session_key
    if account_email:
        server.account_email = account_email
        server.config = {**(server.config or {}), **config}
    if payload.session_label and preset["account_scoped"]:
        server.session_label = payload.session_label.strip()[:120]
    if payload.auth_token:
        server.encrypted_auth_ref = encrypt_secret(payload.auth_token)
    server.shared_account_group = str(preset["shared_account_group"]) if preset["shared_account_group"] else None
    server.status = "configured"
    server.health = "unchecked"
    audit(
        db, action="managed_mcp.configured", actor_id=user.id,
        resource_type="managed_mcp", resource_id=server.id,
        metadata={"provider": provider, "session_key": session_key}, commit=False,
    )
    db.commit()
    return _option(db, provider, session_key)


@router.post("/managed-mcp/{provider}/discover-tools", response_model=list[ManagedMcpToolOut])
def discover_managed_tools(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    session_key: str | None = Query(default=None),
):
    """Discover the full published tool list; new tools are enabled for all workspaces."""
    server = _configured_server(db, provider, session_key)
    client = _client(settings, server)
    try:
        client.initialize()
        discovered = client.list_tools()
    except SsrfBlocked as exc:
        server.health = "blocked"
        db.commit()
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc
    except McpError as exc:
        server.health = "unhealthy"
        db.commit()
        raise ApiError(502, "mcp_discovery_failed", str(exc)[:500]) from exc
    finally:
        client.close()

    tools = sync_tools(db, server, discovered)
    audit(
        db, action="managed_mcp.tools_discovered", actor_id=user.id,
        resource_type="managed_mcp", resource_id=server.id,
        metadata={
            "provider": provider, "session_key": server.session_key,
            "count": len(discovered),
        },
        commit=False,
    )
    db.commit()
    return [_tool_out(tool, server) for tool in tools]


@router.get("/managed-mcp/{provider}/tools", response_model=list[ManagedMcpToolOut])
def managed_tools(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    session_key: str | None = Query(default=None),
):
    server = _configured_server(db, provider, session_key)
    rows = db.scalars(select(ManagedMcpTool).where(ManagedMcpTool.server_id == server.id)).all()
    return [_tool_out(tool, server) for tool in rows]


@router.post("/managed-mcp/{provider}/test")
def test_managed_mcp(
    provider: str,
    payload: McpTestIn,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
    session_key: str | None = Query(default=None),
):
    server = _configured_server(db, provider, session_key)
    client = _client(settings, server)
    try:
        client.initialize()
        tools = client.list_tools()
        result = None
        if payload.tool_name:
            if not any(tool.name == payload.tool_name for tool in tools):
                raise ApiError(404, "tool_not_found", "Tool was not discovered on this server")
            result = client.call_tool(payload.tool_name, payload.arguments)
        server.health = "healthy"
    except McpError as exc:
        server.health = "unhealthy"
        raise ApiError(502, "mcp_unreachable", str(exc)[:500]) from exc
    finally:
        client.close()
        server.last_checked_at = datetime.now(UTC)
        db.commit()
    return {"healthy": True, "tools": [tool.name for tool in tools], "result": result}


@router.post("/managed-mcp/{provider}/enable", response_model=ManagedMcpOptionOut)
def enable_managed_mcp(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    session_key: str | None = Query(default=None),
):
    server = _configured_server(db, provider, session_key)
    server.status = "active"
    audit(db, action="managed_mcp.enabled", actor_id=user.id, resource_type="managed_mcp",
          resource_id=server.id,
          metadata={"provider": provider, "session_key": server.session_key}, commit=False)
    db.commit()
    return _option(db, provider, server.session_key)


@router.post("/managed-mcp/{provider}/disable", response_model=ManagedMcpOptionOut)
def disable_managed_mcp(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    session_key: str | None = Query(default=None),
):
    server = _configured_server(db, provider, session_key)
    server.status = "disabled"
    audit(db, action="managed_mcp.disabled", actor_id=user.id, resource_type="managed_mcp",
          resource_id=server.id,
          metadata={"provider": provider, "session_key": server.session_key}, commit=False)
    db.commit()
    return _option(db, provider, server.session_key)


# --- model management (write-only credentials, automatic catalog scans) ---
@router.get("/models", summary="Admin model providers, live catalog and availability alerts")
async def admin_models(
    refresh: bool = Query(default=False),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    if refresh:
        await model_management.refresh_stale_providers(db, settings)
    return model_management.model_overview(db, settings)


@router.post("/models/rescan", summary="Rescan every enabled provider before reselecting a model")
async def rescan_models(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    scanned, errors = await model_management.rescan_all_providers(db, settings, user.id)
    audit(
        db, action="model.rescan_requested", actor_id=user.id,
        resource_type="platform_setting", resource_id="model_policy",
        metadata={"scanned": scanned, "failed": len(errors)}, commit=False,
    )
    db.commit()
    return {
        **model_management.model_overview(db, settings).model_dump(),
        "rescanned": scanned,
        "rescan_errors": errors,
    }


@router.post("/models/default", summary="Choose the provider/model used by all agent runs")
def set_default_model(
    payload: ModelDefaultSet,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return model_management.set_default_model(db, settings, user.id, payload)


@router.put("/models/providers/{provider}", summary="Configure a model provider; API key is write-only")
async def configure_model_provider(
    provider: str,
    payload: ModelProviderConfigure,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    result = model_management.configure_provider(db, settings, user.id, provider, payload)
    if result.enabled and result.credential_configured:
        # Automatic first scan after a key/base URL change; no manual model entry needed.
        await model_management.discover_provider_models(
            db, settings, user.id, provider, auto=True,
        )
        result = model_management.provider_out(db, settings, provider)
    return result


@router.post("/models/providers/{provider}/discover", summary="Rescan the provider's live model list")
async def discover_models(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return await model_management.discover_provider_models(db, settings, user.id, provider)


@router.post("/models/providers/{provider}/models", status_code=201, summary="Add a manual fallback model")
def add_model(
    provider: str,
    payload: ModelEntryCreate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return model_management.add_model_entry(db, settings, user.id, provider, payload)


@router.post("/models/providers/{provider}/test", summary="Test a model without returning credentials")
async def test_model(
    provider: str,
    model: str = Query(min_length=1, max_length=300),
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return await model_management.test_provider_model(db, settings, user.id, provider, model)


@router.delete("/models/providers/{provider}", status_code=204, summary="Remove a custom provider")
def remove_provider(
    provider: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    model_management.delete_provider(db, settings, user.id, provider)
    return None


@router.patch("/models/models/{model_id}", summary="Enable, disable or default a catalog model")
def update_model(
    model_id: str,
    payload: ModelEntryUpdate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return model_management.update_model_entry(db, settings, user.id, model_id, payload)


@router.delete("/models/models/{model_id}", status_code=204, summary="Remove a catalog model")
def remove_model(
    model_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    model_management.delete_model_entry(db, settings, user.id, model_id)
    return None


@router.get("/storage")
def admin_storage(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return storage_status(db, settings)


@router.patch("/storage")
def update_storage(
    payload: StoragePolicyUpdate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return {
        **update_storage_policy(
            db, settings, user.id, payload.retention_days, payload.quota_bytes,
        ),
        **storage_status(db, settings),
    }


@router.post("/storage/prune")
def admin_storage_prune(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
    settings: Settings = Depends(get_settings),
):
    return prune_expired_uploads(db, settings)


# --- sandbox runtime pool management ---

@router.get("/sandboxes/capacity", response_model=list[SandboxCapacityOut])
def sandbox_capacity(
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Capacity per sandbox: idle/busy runtimes, CPU totals, capabilities."""
    return runtime_capacity(db)


@router.get("/sandboxes/{sandbox_id}/runtimes", response_model=list[SandboxRuntimeOut])
def sandbox_runtimes(
    sandbox_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """List every runtime inside one sandbox."""
    sandbox = db.get(ManagedMcpServer, sandbox_id)
    if sandbox is None:
        raise ApiError(404, "sandbox_not_found", "Sandbox not found")
    rows = db.scalars(
        select(SandboxRuntime).where(
            SandboxRuntime.sandbox_id == sandbox_id
        ).order_by(SandboxRuntime.runtime_index)
    ).all()
    return rows


@router.post("/sandboxes/{sandbox_id}/runtimes", response_model=SandboxRuntimeOut, status_code=201)
def create_sandbox_runtime(
    sandbox_id: str,
    payload: SandboxRuntimeCreate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Register a new CPU runtime inside a sandbox (admin only)."""
    sandbox = db.get(ManagedMcpServer, sandbox_id)
    if sandbox is None:
        raise ApiError(404, "sandbox_not_found", "Sandbox not found")
    runtime = create_runtime(
        db, sandbox_id, payload.runtime_index,
        cpu_count=payload.cpu_count,
        capabilities=payload.capabilities,
    )
    audit(
        db, action="sandbox.runtime_created", actor_id=user.id,
        resource_type="sandbox_runtime", resource_id=runtime.id,
        metadata={"sandbox_id": sandbox_id, "runtime_index": payload.runtime_index}, commit=False,
    )
    db.commit()
    return runtime


@router.patch("/sandboxes/runtimes/{runtime_id}", response_model=SandboxRuntimeOut)
def update_sandbox_runtime(
    runtime_id: str,
    payload: SandboxRuntimeUpdate,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Change CPU count, status or capabilities of one runtime."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        raise ApiError(404, "runtime_not_found", "Runtime not found")
    if payload.cpu_count is not None:
        runtime.cpu_count = payload.cpu_count
    if payload.status is not None:
        runtime.status = payload.status
    if payload.capabilities is not None:
        runtime.capabilities = payload.capabilities
    runtime.last_heartbeat_at = utcnow()
    db.add(runtime)
    db.commit()
    return runtime


@router.delete("/sandboxes/runtimes/{runtime_id}", status_code=204)
def delete_sandbox_runtime(
    runtime_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Remove a runtime. Refuses if it is busy."""
    delete_runtime(db, runtime_id)
    audit(
        db, action="sandbox.runtime_deleted", actor_id=user.id,
        resource_type="sandbox_runtime", resource_id=runtime_id, commit=False,
    )
    db.commit()
    return None


@router.post("/sandboxes/runtimes/{runtime_id}/offline", response_model=SandboxRuntimeOut)
def mark_runtime_offline_endpoint(
    runtime_id: str,
    user: UserContext = Depends(require_google_admin),
    db: Session = Depends(get_db),
):
    """Mark a runtime offline (failure or maintenance)."""
    runtime = db.get(SandboxRuntime, runtime_id)
    if runtime is None:
        raise ApiError(404, "runtime_not_found", "Runtime not found")
    mark_runtime_offline(db, runtime_id)
    audit(
        db, action="sandbox.runtime_offline", actor_id=user.id,
        resource_type="sandbox_runtime", resource_id=runtime_id, commit=False,
    )
    db.commit()
    return runtime
