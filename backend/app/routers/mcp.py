"""Custom MCP servers: paste link → auto-discover or OAuth → explicit enable.

A pasted link is never just stored as a draft. The backend probes it immediately:
open servers have all tools discovered now, protected servers return an
authorization URL and the backend completes the OAuth 2.1/PKCE exchange and
discovery after the redirect. Tokens and client secrets never reach Flutter.
"""
from __future__ import annotations

from fastapi import APIRouter, Depends
from fastapi.responses import RedirectResponse
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.mcp import (
    McpAuthRequired,
    McpClient,
    McpError,
    McpToolSpec,
    SsrfBlocked,
    validate_endpoint,
)
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import McpServer, McpTool, Workspace, new_id, utcnow
from ..schemas import (
    McpConnectResult,
    McpServerCreate,
    McpServerOut,
    McpServerUpdate,
    McpTestIn,
    McpToolOut,
    McpToolUpdate,
)
from ..security import encrypt_secret
from ..services import mcp_oauth

router = APIRouter(prefix="/api/v1", tags=["mcp"])


def _server(db: Session, user: UserContext, server_id: str) -> McpServer:
    server = db.get(McpServer, server_id)
    if not server:
        raise ApiError(404, "not_found", "MCP server not found")
    assert_workspace_access(db, user.id, server.workspace_id)
    return server


def _client(db: Session, settings: Settings, server: McpServer) -> McpClient:
    return McpClient(
        settings,
        server.endpoint,
        mcp_oauth.token_for_server(db, settings, server),
    )


def _sync_tools(
    db: Session, server: McpServer, discovered: list[McpToolSpec], actor_id: str
) -> list[McpTool]:
    """Persist the full tool list. New tools stay disabled until explicitly enabled."""
    existing = {t.name: t for t in db.scalars(
        select(McpTool).where(McpTool.server_id == server.id)
    ).all()}
    for spec in discovered:
        row = existing.get(spec.name)
        if row:
            row.description = spec.description
            row.input_schema = spec.input_schema
        else:
            db.add(McpTool(
                id=new_id(), server_id=server.id, name=spec.name,
                description=spec.description, input_schema=spec.input_schema,
            ))
    server.health = "healthy"
    server.last_checked_at = utcnow()
    audit(db, action="mcp_tools.discovered", actor_id=actor_id, workspace_id=server.workspace_id,
          resource_type="mcp_server", resource_id=server.id,
          metadata={"count": len(discovered)}, commit=False)
    db.commit()
    return db.scalars(select(McpTool).where(McpTool.server_id == server.id)).all()


def _connect(
    db: Session, settings: Settings, user: UserContext, server: McpServer
) -> McpConnectResult:
    client: McpClient | None = None
    try:
        client = _client(db, settings, server)
        discovered, challenge = client.probe()
        if challenge is not None:
            try:
                started = mcp_oauth.start_flow(db, settings, server, user.id, challenge)
            except (mcp_oauth.McpOAuthError, ApiError) as exc:
                server.health = "unhealthy"
                db.commit()
                return McpConnectResult(server=server, auth_required=True, error=str(exc)[:400])
            server.status = "awaiting_auth"
            server.health = "unchecked"
            db.commit()
            audit(db, action="mcp_server.authorization_required", actor_id=user.id,
                  workspace_id=server.workspace_id, resource_type="mcp_server", resource_id=server.id)
            return McpConnectResult(
                server=server,
                auth_required=True,
                authorization_url=started.authorization_url,
            )
        tools = _sync_tools(db, server, discovered, user.id)
        return McpConnectResult(server=server, auth_required=False, tools=tools)
    except SsrfBlocked as exc:
        server.health = "blocked"
        db.commit()
        return McpConnectResult(server=server, error=f"Blocked MCP endpoint: {exc}"[:400])
    except mcp_oauth.McpOAuthError as exc:
        server.health = "unhealthy"
        db.commit()
        return McpConnectResult(server=server, error=str(exc)[:400])
    except McpError as exc:
        server.health = "unhealthy"
        db.commit()
        return McpConnectResult(server=server, error=f"MCP server unreachable: {exc}"[:400])
    finally:
        if client is not None:
            client.close()


@router.get("/workspaces/{workspace_id}/mcp-servers", response_model=list[McpServerOut])
def list_servers(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                 ws: Workspace = Depends(get_workspace)):
    return db.scalars(select(McpServer).where(McpServer.workspace_id == workspace_id)).all()


@router.post("/workspaces/{workspace_id}/mcp-servers", response_model=McpConnectResult, status_code=201)
def create_server(workspace_id: str, payload: McpServerCreate, user: UserContext = Depends(get_current_user),
                  db: Session = Depends(get_db), settings: Settings = Depends(get_settings),
                  ws: Workspace = Depends(get_workspace)):
    if payload.transport != "streamable_http":
        raise ApiError(400, "unsupported_transport", "Only streamable_http is supported")
    if not payload.endpoint.strip():
        raise ApiError(400, "endpoint_required", "Paste an MCP link to connect")
    try:
        validate_endpoint(payload.endpoint, settings)
    except SsrfBlocked as exc:
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc
    server = McpServer(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id,
        name=payload.name, description=payload.description, transport=payload.transport,
        endpoint=payload.endpoint, config=payload.config,
        auth_mode="bearer" if payload.auth_token else "none",
        encrypted_auth_ref=encrypt_secret(payload.auth_token) if payload.auth_token else "",
    )
    db.add(server)
    audit(db, action="mcp_server.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="mcp_server", resource_id=server.id, commit=False)
    db.commit()
    return _connect(db, settings, user, server)


@router.post("/mcp-servers/{server_id}/connect", response_model=McpConnectResult)
def connect_server(server_id: str, user: UserContext = Depends(get_current_user),
                   db: Session = Depends(get_db), settings: Settings = Depends(get_settings)):
    """Retry discovery or start/restart OAuth for an existing server."""
    return _connect(db, settings, user, _server(db, user, server_id))


@router.get("/mcp/oauth/callback")
def oauth_callback(code: str, state: str, db: Session = Depends(get_db),
                   settings: Settings = Depends(get_settings)):
    """AS redirect target. State is single-use and binds user, workspace and server."""
    app_url = f"{settings.frontend_url.rstrip('/')}/app/"
    try:
        server = mcp_oauth.complete_flow(db, settings, code, state)
    except ApiError as exc:
        return RedirectResponse(f"{app_url}#mcp-oauth=error&reason={exc.code}")
    except mcp_oauth.McpOAuthError:
        return RedirectResponse(f"{app_url}#mcp-oauth=error&reason=exchange_failed")

    count = 0
    client: McpClient | None = None
    try:
        client = _client(db, settings, server)
        discovered, challenge = client.probe()
        if challenge is None:
            count = len(_sync_tools(db, server, discovered, server.owner_id))
    except (McpError, mcp_oauth.McpOAuthError, SsrfBlocked):
        count = 0
    finally:
        if client is not None:
            client.close()
    audit(db, action="mcp_server.oauth_connected", actor_id=server.owner_id,
          workspace_id=server.workspace_id, resource_type="mcp_server", resource_id=server.id,
          metadata={"tools": count})
    return RedirectResponse(f"{app_url}#mcp-oauth=success&server={server.id}&tools={count}")


@router.post("/mcp-servers/{server_id}/oauth/disconnect")
def oauth_disconnect(server_id: str, user: UserContext = Depends(get_current_user),
                     db: Session = Depends(get_db)):
    server = _server(db, user, server_id)
    if server.auth_mode != "oauth":
        raise ApiError(400, "not_oauth_server", "This server is not connected with OAuth")
    server.encrypted_auth_ref = ""
    server.encrypted_refresh_token_ref = ""
    server.auth_mode = "none"
    server.status = "draft"
    server.health = "unchecked"
    config = dict(server.config or {})
    config.pop("oauth_flow_id", None)
    config.pop("expires_at", None)
    server.config = config
    audit(db, action="mcp_server.oauth_disconnected", actor_id=user.id,
          workspace_id=server.workspace_id, resource_type="mcp_server", resource_id=server.id)
    return {"auth_mode": "none"}


@router.patch("/mcp-servers/{server_id}", response_model=McpServerOut)
def update_server(server_id: str, payload: McpServerUpdate, user: UserContext = Depends(get_current_user),
                  db: Session = Depends(get_db), settings: Settings = Depends(get_settings)):
    server = _server(db, user, server_id)
    for field in ("name", "description", "endpoint", "config", "status"):
        value = getattr(payload, field)
        if value is not None:
            setattr(server, field, value)
    if payload.endpoint:
        try:
            validate_endpoint(payload.endpoint, settings)
        except SsrfBlocked as exc:
            raise ApiError(400, "ssrf_blocked", str(exc)) from exc
        server.health = "unchecked"
    if payload.auth_token:
        server.encrypted_auth_ref = encrypt_secret(payload.auth_token)
        server.auth_mode = "bearer"  # manual token replaces an OAuth grant
    audit(db, action="mcp_server.updated", actor_id=user.id, workspace_id=server.workspace_id,
          resource_type="mcp_server", resource_id=server.id, commit=False)
    db.commit()
    return server


@router.post("/mcp-servers/{server_id}/test")
def test_server(server_id: str, payload: McpTestIn, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db), settings: Settings = Depends(get_settings)):
    server = _server(db, user, server_id)
    client: McpClient | None = None
    try:
        client = _client(db, settings, server)
        client.initialize()
        tools = client.list_tools()
        result = None
        if payload.tool_name:
            spec = next((t for t in tools if t.name == payload.tool_name), None)
            if not spec:
                raise ApiError(404, "tool_not_found", "Tool was not discovered on this server")
            result = client.call_tool(payload.tool_name, payload.arguments)
        server.health = "healthy"
    except McpAuthRequired as exc:
        server.health = "unauthorized"
        db.commit()
        raise ApiError(401, "mcp_authorization_required",
                       "This server requires authorization. Use Connect to open the sign-in page.") from exc
    except SsrfBlocked as exc:
        server.health = "blocked"
        raise ApiError(400, "ssrf_blocked", str(exc)) from exc
    except McpError as exc:
        server.health = "unhealthy"
        raise ApiError(502, "mcp_unreachable", str(exc)[:500]) from exc
    finally:
        if client is not None:
            client.close()
        server.last_checked_at = utcnow()
        db.commit()
    return {"healthy": True, "tools": [t.name for t in tools], "result": result}


@router.post("/mcp-servers/{server_id}/discover-tools", response_model=list[McpToolOut])
def discover_tools(server_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                   settings: Settings = Depends(get_settings)):
    server = _server(db, user, server_id)
    client: McpClient | None = None
    try:
        client = _client(db, settings, server)
        client.initialize()
        discovered = client.list_tools()
    except McpAuthRequired as exc:
        server.health = "unauthorized"
        db.commit()
        raise ApiError(401, "mcp_authorization_required",
                       "This server requires authorization. Use Connect to open the sign-in page.") from exc
    except (McpError, SsrfBlocked) as exc:
        server.health = "unhealthy" if not isinstance(exc, SsrfBlocked) else "blocked"
        db.commit()
        raise ApiError(502, "mcp_discovery_failed", str(exc)[:500]) from exc
    finally:
        if client is not None:
            client.close()
    return _sync_tools(db, server, discovered, user.id)


@router.get("/mcp-servers/{server_id}/tools", response_model=list[McpToolOut])
def list_tools(server_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    _server(db, user, server_id)
    return db.scalars(select(McpTool).where(McpTool.server_id == server_id)).all()


@router.patch("/mcp-tools/{tool_id}", response_model=McpToolOut)
def update_tool(tool_id: str, payload: McpToolUpdate, user: UserContext = Depends(get_current_user),
                db: Session = Depends(get_db)):
    tool = db.get(McpTool, tool_id)
    if not tool:
        raise ApiError(404, "not_found", "Tool not found")
    server = _server(db, user, tool.server_id)
    if payload.enabled is not None:
        tool.enabled = payload.enabled
    if payload.requires_approval is not None:
        tool.requires_approval = payload.requires_approval
    if payload.enabled:
        server.status = "active"  # explicit enablement is what makes tools callable
    audit(db, action="mcp_tool.permissions_updated", actor_id=user.id, workspace_id=server.workspace_id,
          resource_type="mcp_tool", resource_id=tool.id,
          metadata={"enabled": tool.enabled, "approval": tool.requires_approval})
    return tool


@router.delete("/mcp-servers/{server_id}", status_code=204)
def delete_server(server_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    server = _server(db, user, server_id)
    server.status = "disabled"
    audit(db, action="mcp_server.disabled", actor_id=user.id, workspace_id=server.workspace_id,
          resource_type="mcp_server", resource_id=server.id)
    return None
