"""DHIRA FastAPI application."""
from __future__ import annotations

import asyncio
import logging
import os
import time
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import inspect, select
from sqlalchemy.orm import Session
from starlette.exceptions import HTTPException as StarletteHTTPException

from . import __version__
from .config import get_settings
from .db import SessionLocal, engine
from .services.activity import ActivityState, activity_state
from .services import infra_events, infra_logs
from .errors import ApiError, _correlation_id, _error_body, api_error_handler, http_error_handler, unexpected_error_handler
from fastapi.responses import JSONResponse
from .migrations import apply_migrations
from .models import Base, ConnectorDefinition
from .routers import (
    admin,
    agents,
    api_keys,
    approvals,
    artifacts,
    automations,
    chat,
    connectors,
    custom_connectors,
    health,
    inference,
    infra,
    infra_admin,
    knowledge,
    mcp,
    mentions,
    models,
    profile,
    scheduled,
    skills,
    tenancy,
    ui_interactions,
    uploads,
)

logging.basicConfig(level=get_settings().log_level)
log = logging.getLogger(__name__)

CONNECTORS = [
    ("google_drive", "Google Drive", "Index only the files you explicitly pick.", "Data", True,
     ["https://www.googleapis.com/auth/drive.file"]),
    ("github", "GitHub", "Repositories, issues and pull requests.", "Engineering", True, ["repo", "read:user"]),
    ("gmail", "Gmail", "Read and draft email with approval before sending.", "Collaboration", True, ["gmail.readonly"]),
    ("slack", "Slack", "Search conversations and draft messages.", "Collaboration", True, ["search:read"]),
    ("confluence", "Confluence", "Search and read team knowledge.", "Data", False, ["read:confluence-content.summary"]),
    ("discord", "Discord", "Read server messages and channels.", "Collaboration", False, ["identify"]),
    ("google_meet", "Google Meet", "Meeting metadata and transcripts where available.", "Collaboration", False, []),
    ("google_maps_platform", "Google Maps Platform", "Places, routes and geocoding.", "Data", False, []),
    ("firecrawl", "Firecrawl", "Crawl approved websites into knowledge sources.", "Data", False, []),
    ("google_search_console", "Google Search Console", "Search performance and indexing data.", "Data", False, []),
]


def seed(db: Session) -> None:
    existing = {row.provider for row in db.scalars(select(ConnectorDefinition)).all()}
    for provider, name, description, category, featured, scopes in CONNECTORS:
        if provider in existing:
            continue
        db.add(ConnectorDefinition(
            provider=provider, display_name=name, description=description,
            category=category, featured=featured, scopes=scopes,
            enabled=provider == "google_drive",
            meta={"credential_required": provider != "google_drive"},
        ))
    db.commit()
    # Public provider descriptors only; no API key value is ever seeded.
    from .services.model_management import seed_model_providers
    seed_model_providers(db, get_settings())
    # Refresh platform prebuilt skills across existing workspaces on deploy.
    from .models import Workspace
    from .services.prebuilt_skills import ensure_prebuilt_skills
    for workspace in db.scalars(select(Workspace)).all():
        if workspace.created_by:
            ensure_prebuilt_skills(db, workspace.id, workspace.created_by)


async def _run_recovery_sweeper() -> None:
    """Periodically reclaim orphaned runs and prune/retain infrastructure logs."""
    from .services.run_recovery import recover_interrupted_runs

    sweep = 0
    while True:
        await asyncio.sleep(60)
        sweep += 1
        db = SessionLocal()
        try:
            recover_interrupted_runs(db)
            if sweep % 60 == 0:
                try:
                    infra_logs.prune_infra_history(db, get_settings())
                except Exception:  # noqa: BLE001 - retention must never kill the sweeper
                    log.exception("Infrastructure log retention sweep failed")
        except Exception:  # pragma: no cover - sweeper must never crash the app
            log.exception("Run recovery sweep failed")
        finally:
            db.close()


def _lifecycle_operation() -> tuple[str, str] | None:
    operation_id = (os.getenv("DHIRA_OPERATION_ID") or "").strip()
    runner_id = (os.getenv("DHIRA_RUNNER_ID") or "").strip()
    if not operation_id or not runner_id:
        return None
    return operation_id, runner_id


def _record_backend_lifecycle(
    event_type: str,
    status: str,
    message: str,
    *,
    operation: tuple[str, str] | None = None,
) -> None:
    target = operation or _lifecycle_operation()
    if not target:
        return
    operation_id, runner_id = target
    db = SessionLocal()
    try:
        existing = infra_events.get_operation(db, operation_id)
        if existing is not None:
            infra_logs.flush_operation_log(db, existing, settings=get_settings())
            db.commit()
            infra_events.ingest_events(
                db,
                operation_id,
                [
                    {
                        "event_id": f"backend-{event_type}-{uuid.uuid4().hex}",
                        "event_type": event_type,
                        "stage": "backend.lifecycle",
                        "action": event_type.replace(".", " "),
                        "status": status,
                        "message": message,
                    }
                ],
                runner_id=runner_id,
                flush_log_fn=lambda session, row: infra_logs.flush_operation_log(
                    session, row, settings=get_settings()
                ),
            )
        else:
            infra_events.ingest_events(
                db,
                operation_id,
                [
                    {
                        "event_id": f"backend-{event_type}-{uuid.uuid4().hex}",
                        "event_type": event_type,
                        "stage": "backend.lifecycle",
                        "action": event_type.replace(".", " "),
                        "status": status,
                        "message": message,
                    }
                ],
                runner_id=runner_id,
                operation_type="deploy",
                trigger="backend",
                flush_log_fn=lambda session, row: infra_logs.flush_operation_log(
                    session, row, settings=get_settings()
                ),
            )
    except Exception:  # noqa: BLE001 - lifecycle telemetry must never block boot
        log.warning("Could not record backend lifecycle event %s", event_type, exc_info=True)
    finally:
        db.close()


def _import_boot_script_events() -> None:
    target = _lifecycle_operation()
    if not target:
        return
    operation_id, runner_id = target
    db = SessionLocal()
    try:
        infra_logs.import_setup_events(
            db,
            runner_id=runner_id,
            operation_id=operation_id,
            operation_type="deploy",
            settings=get_settings(),
            clear_file=True,
        )
    except Exception:  # noqa: BLE001
        log.warning("Could not import boot script events", exc_info=True)
    finally:
        db.close()


@asynccontextmanager
async def lifespan(app: FastAPI):
    settings = get_settings()
    apply_migrations(engine)
    if engine.url.get_backend_name() == "sqlite" or not inspect(engine).has_table("workspaces"):
        Base.metadata.create_all(engine)
        log.info("Created database schema")
    db = SessionLocal()
    try:
        seed(db)
        # Single worker: no background task survives a restart, so every
        # non-terminal run at startup is a zombie from the previous deploy.
        from .services.run_recovery import recover_interrupted_runs

        recovered = recover_interrupted_runs(db, startup=True)
        if recovered:
            log.warning("Recovered %d orphaned run(s) from previous deploy", recovered)
    finally:
        db.close()
    sweeper = asyncio.create_task(_run_recovery_sweeper())
    log.info("DHIRA %s started (%s)", __version__, settings.environment)
    _import_boot_script_events()
    _record_backend_lifecycle("backend.started", "success", "Backend process started and ready")
    app.state.admin_token = os.getenv("ADMIN_TOKEN") or settings.admin_token or None
    # Systematic boot visibility: log effective Antigravity + storage settings
    # so configuration drift is caught immediately. No secret values are logged.
    log.info(
        "antigravity/storage config: harness=%s backend=%s model=%s "
        "native_storage=%s native_mcp=%s native_events=%s native_cancel=%s "
        "native_sessions=%s native_skills=%s native_policies=%s "
        "storage_backend=%s tigris_endpoint=%s tigris_bucket_prefix=%s "
        "upload_bucket=%s antigravity_storage_bucket=%s",
        settings.agent_harness,
        settings.antigravity_backend,
        settings.antigravity_model,
        settings.antigravity_native_storage,
        settings.antigravity_native_mcp,
        settings.antigravity_native_events,
        settings.antigravity_native_cancel,
        settings.antigravity_native_sessions,
        settings.antigravity_native_skills,
        settings.antigravity_native_policies,
        settings.storage_backend,
        settings.tigris_endpoint,
        settings.tigris_bucket_prefix,
        settings.upload_bucket if hasattr(settings, "upload_bucket") else "uploads",
        settings.antigravity_storage_bucket,
    )
    yield
    sweeper.cancel()
    try:
        _record_backend_lifecycle(
            "backend.stopped", "success", "Backend process shutting down; logs flushed"
        )
    except Exception:  # noqa: BLE001
        log.warning("Could not record backend shutdown lifecycle event")
    log.info("DHIRA stopped")


app = FastAPI(
    title="DHIRA API",
    version=__version__,
    description="Tenant-scoped AI agent platform — chat, agents, artifacts, skills, MCP, connectors, knowledge and schedules.",
    lifespan=lifespan,
)

# Backend auth token bootstrap state. Populated by
# POST /api/v1/infra/token/activate; consumed by the backend_auth_token
# middleware for all other /api/v1/* routes.
app.state.active_backend_token: str | None = None
app.state.token_expires_at: float | None = None
app.state.token_revoked: bool = False
app.state.admin_token: str | None = None

settings = get_settings()
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.allowed_origins,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


@app.middleware("http")
async def correlation_id(request: Request, call_next):
    request_id = request.headers.get("X-Correlation-ID") or str(uuid.uuid4())
    request.state.correlation_id = request_id
    response = await call_next(request)
    response.headers["X-Correlation-ID"] = request_id
    return response


# Control-plane bootstrap routes are gated by the ADMIN_TOKEN
# (Authorization: Bearer). Every other /api/v1/* route requires the
# registered backend auth token (X-Backend-Auth-Token).
_ADMIN_BOOTSTRAP_PATHS = {
    "/api/v1/infra/token/activate",
    "/api/v1/infra/token/revoke",
    "/api/v1/infra/register",
    "/api/v1/infra/activity",
    "/api/v1/infra/activity/heartbeat",
    "/api/v1/internal/shutdown",
}


def _auth_error(request: Request, status_code: int, code: str, message: str) -> JSONResponse:
    """Return an auth error response from middleware (bypasses route handlers)."""
    correlation_id = _correlation_id(request)
    return JSONResponse(
        status_code=status_code,
        content=_error_body(code, message, correlation_id),
        headers={"X-Correlation-ID": correlation_id},
    )


@app.middleware("http")
async def backend_auth_token(request: Request, call_next):
    """Authenticate infrastructure/bootstrap vs user-facing /api/v1/* routes.

    All ``/api/v1/infra/*`` bootstrap endpoints and ``/api/v1/internal/shutdown``
    require control-plane authentication: either the legacy
    ``Authorization: Bearer <ADMIN_TOKEN>`` or an Ed25519-signed control
    assertion (``X-Control-Assertion``) verified by the route dependency
    (``control_auth.require_control_auth``), which also binds the request body.
    Internal scheduler routes verify their own SCHEDULER_TOKEN header. Every
    other API route requires ``X-Backend-Auth-Token`` matching the active
    registered token (expiry and revocation enforced), while
    ``Authorization: Bearer`` remains the Supabase user JWT handled by auth.py.
    Public health endpoints and CORS preflight are always skipped. Dev mode
    (no token configured yet) keeps routes open.
    """
    path = request.url.path

    if path in {"/", "/health", "/ready"} or request.method == "OPTIONS":
        return await call_next(request)

    is_internal_scheduler = (
        path.startswith("/api/v1/automations/internal/scheduler/")
        or path.startswith("/api/v1/scheduled/internal/scheduler/")
        or path == "/api/v1/internal/scheduler/tick"
    )

    if (
        path in _ADMIN_BOOTSTRAP_PATHS
        or path.startswith("/api/v1/infra/")
        or path == "/api/v1/internal/shutdown"
    ):
        import hmac as _hmac

        admin_token = os.getenv("ADMIN_TOKEN") or request.app.state.admin_token
        authorization = request.headers.get("authorization", "")
        bearer_ok = (
            bool(admin_token)
            and authorization.lower().startswith("bearer ")
            and _hmac.compare_digest(authorization.split(" ", 1)[1].strip(), admin_token)
        )
        if bearer_ok:
            return await call_next(request)
        # Control assertions are fully verified (signature, expiry, replay,
        # action scope, body hash) by the route dependency; garbage headers
        # are rejected there with 401.
        if request.headers.get("x-control-assertion"):
            return await call_next(request)
        return _auth_error(request, 401, "unauthorized", "Admin token required")

    if path.startswith("/api/v1/") and not is_internal_scheduler:
        configured = request.app.state.active_backend_token
        if request.app.state.token_revoked:
            return _auth_error(request, 401, "unauthorized", "Backend auth token revoked")
        if not configured:
            return await call_next(request)
        import hmac as _hmac

        token = request.headers.get("x-backend-auth-token", "")
        if not token or not _hmac.compare_digest(token, configured):
            return _auth_error(request, 401, "unauthorized", "Backend auth token required")
        expires_at = request.app.state.token_expires_at
        if expires_at is not None and time.time() > expires_at:
            return _auth_error(request, 401, "unauthorized", "Backend auth token expired")

    return await call_next(request)


def _idle_neutral_path(method: str, path: str) -> bool:
    """Health polling, infra control, and admin history reads must not reset idle."""
    if path in {"/", "/health", "/ready"}:
        return True
    if path.startswith("/api/v1/infra/") or path == "/api/v1/internal/shutdown":
        return True
    if path.startswith("/api/v1/admin/infra/") and method == "GET":
        return True
    return False


@app.middleware("http")
async def infra_activity_middleware(request: Request, call_next):
    """Track authenticated application HTTP activity for safe idle shutdown."""
    if request.method == "OPTIONS" or _idle_neutral_path(request.method, request.url.path):
        return await call_next(request)
    activity_state.increment("active_http_requests")
    activity_state.mark_meaningful()
    try:
        return await call_next(request)
    finally:
        activity_state.decrement("active_http_requests")


app.add_exception_handler(ApiError, api_error_handler)
app.add_exception_handler(StarletteHTTPException, http_error_handler)
app.add_exception_handler(Exception, unexpected_error_handler)

for module in (health, admin, tenancy, profile, api_keys, chat, artifacts, agents, skills, connectors, custom_connectors, mcp, mentions, models, knowledge, inference, infra, infra_admin, automations, uploads, scheduled, approvals, ui_interactions):
    app.include_router(module.router)
app.include_router(infra.internal_router)


@app.get("/", tags=["health"])
def root():
    return {
        "service": "DHIRA",
        "version": __version__,
        "docs": "/docs",
        "openapi": "/openapi.json",
        "api": "/api/v1",
    }
