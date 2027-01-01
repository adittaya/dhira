"""Connector catalogue and OAuth account lifecycle."""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import secrets
import time
from urllib.parse import quote

from fastapi import APIRouter, Depends
from fastapi.responses import RedirectResponse
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.google import GoogleAdapter, GoogleError
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import ConnectorAccount, ConnectorDefinition, Workspace, new_id
from ..schemas import ConnectorAccountOut, ConnectorOut
from ..security import encrypt_secret

router = APIRouter(prefix="/api/v1", tags=["connectors"])
DRIVE_SCOPE = "https://www.googleapis.com/auth/drive.file"


def _sign(payload: dict, settings: Settings) -> str:
    key = settings.secret("SUPABASE_JWT_SECRET") or settings.encryption_key
    raw = base64.urlsafe_b64encode(json.dumps(payload, separators=(",", ":")).encode()).decode().rstrip("=")
    sig = hmac.new(key.encode(), raw.encode(), hashlib.sha256).hexdigest()
    return f"{raw}.{sig}"


def _verify(state: str, settings: Settings) -> dict:
    try:
        raw, sig = state.rsplit(".", 1)
    except ValueError as exc:
        raise ApiError(400, "invalid_state", "Invalid OAuth state") from exc
    key = settings.secret("SUPABASE_JWT_SECRET") or settings.encryption_key
    expected = hmac.new(key.encode(), raw.encode(), hashlib.sha256).hexdigest()
    if not hmac.compare_digest(sig, expected):
        raise ApiError(400, "invalid_state", "Invalid OAuth state")
    padded = raw + "=" * (-len(raw) % 4)
    payload = json.loads(base64.urlsafe_b64decode(padded))
    if payload.get("exp", 0) < time.time():
        raise ApiError(400, "expired_state", "OAuth state expired")
    return payload


@router.get("/connectors/catalog", response_model=list[ConnectorOut])
def catalog(user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    return db.scalars(select(ConnectorDefinition).order_by(ConnectorDefinition.featured.desc(),
                                                           ConnectorDefinition.display_name)).all()


@router.get("/github-mcp", summary="Owner-provided GitHub MCP — no credential required")
def github_mcp(settings: Settings = Depends(get_settings)):
    return {
        "configured": True,
        "protocol": "JSON-RPC 2.0",
        "auth_required": False,
        "note": "Endpoint retained locally by the owner. Call tools/list before tools/call.",
    }


@router.get("/workspaces/{workspace_id}/connector-accounts", response_model=list[ConnectorAccountOut])
def list_accounts(workspace_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                  ws: Workspace = Depends(get_workspace)):
    return db.scalars(
        select(ConnectorAccount).where(ConnectorAccount.workspace_id == workspace_id)
    ).all()


@router.post("/connectors/{provider}/authorize")
def authorize(provider: str, workspace_id: str, user: UserContext = Depends(get_current_user),
              db: Session = Depends(get_db), settings: Settings = Depends(get_settings),
              ws: Workspace = Depends(get_workspace)):
    definition = db.get(ConnectorDefinition, provider)
    if not definition or not definition.enabled:
        raise ApiError(404, "connector_unavailable", "This connector is not configured")
    state = _sign({
        "provider": provider, "workspace_id": workspace_id, "user_id": user.id,
        "exp": time.time() + 600, "nonce": secrets.token_hex(16),
    }, settings)
    adapter = GoogleAdapter(settings)
    if not adapter.configured:
        raise ApiError(
            503, "oauth_not_configured",
            "Google OAuth is not configured yet. Ask the owner to add the client credentials.",
        )
    redirect_uri = f"{settings.oauth_callback_base_url}/connectors/{provider}/callback"
    url = adapter.authorization_url(state, redirect_uri)
    audit(db, action="connector.authorize_started", actor_id=user.id, workspace_id=workspace_id,
          resource_type="connector", resource_id=provider)
    return {"authorization_url": url, "state": state, "redirect_uri": redirect_uri}


def _callback_redirect(settings: Settings, provider: str, status: str) -> RedirectResponse:
    target = f"{settings.frontend_url.rstrip('/')}/app/"
    return RedirectResponse(f"{target}#connector={quote(provider, safe='')}&status={status}")


@router.get("/connectors/{provider}/callback")
def callback(provider: str, code: str, state: str, db: Session = Depends(get_db),
             settings: Settings = Depends(get_settings)):
    try:
        payload = _verify(state, settings)
        if payload.get("provider") != provider:
            raise ApiError(400, "invalid_state", "OAuth state provider mismatch")
        adapter = GoogleAdapter(settings)
        redirect_uri = f"{settings.oauth_callback_base_url}/connectors/{provider}/callback"
        try:
            tokens = adapter.exchange_code(code, redirect_uri)
        except GoogleError as exc:
            raise ApiError(502, "oauth_exchange_failed", str(exc)) from exc
        access_token = tokens.get("access_token", "")
        if not access_token:
            raise ApiError(502, "oauth_exchange_failed", "No access token returned")
        try:
            subject = adapter.profile_subject(access_token)
        except GoogleError:
            subject = "google-user"
        account = db.scalar(
            select(ConnectorAccount).where(
                ConnectorAccount.workspace_id == payload["workspace_id"],
                ConnectorAccount.provider == provider,
                ConnectorAccount.provider_subject == subject,
            )
        )
        if not account:
            account = ConnectorAccount(
                id=new_id(), workspace_id=payload["workspace_id"], owner_id=payload["user_id"],
                provider=provider, provider_subject=subject, display_name=provider,
            )
            db.add(account)
        account.owner_id = payload["user_id"]
        account.encrypted_token_ref = encrypt_secret(access_token)
        account.scopes = [DRIVE_SCOPE] if provider == "google_drive" else []
        account.status = "connected"
        audit(db, action="connector.connected", actor_id=payload["user_id"],
              workspace_id=payload["workspace_id"], resource_type="connector", resource_id=provider)
        return _callback_redirect(settings, provider, "connected")
    except ApiError:
        return _callback_redirect(settings, provider, "error")


@router.post("/connector-accounts/{account_id}/disconnect")
def disconnect(account_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    account = db.get(ConnectorAccount, account_id)
    if not account:
        raise ApiError(404, "not_found", "Connector account not found")
    assert_workspace_access(db, user.id, account.workspace_id)
    account.status = "disconnected"
    account.encrypted_token_ref = ""
    audit(db, action="connector.disconnected", actor_id=user.id, workspace_id=account.workspace_id,
          resource_type="connector", resource_id=account.id)
    return {"status": "disconnected"}
