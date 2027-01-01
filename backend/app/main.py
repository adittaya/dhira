"""DHIRA FastAPI application."""
from __future__ import annotations

import asyncio
import logging
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import inspect, select
from sqlalchemy.orm import Session

from . import __version__
from .config import get_settings
from .db import SessionLocal, engine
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
    from .services import infra_logs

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
    app.state.admin_token = settings.admin_token or None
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
        settings.upload_bucket,
        settings.antigravity_storage_bucket,
    )
    yield
    sweeper.cancel()
    log.info("DHIRA stopped")


app = FastAPI(
    title="DHIRA API",
    version=__version__,
    description="Tenant-scoped AI agent platform — chat, agents, artifacts, skills, MCP, connectors, knowledge and schedules.",
    lifespan=lifespan,
)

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


app.add_exception_handler(ApiError, api_error_handler)
app.add_exception_handler(Exception, unexpected_error_handler)
# Starlette/FastAPI HTTPException (e.g. 405) bypasses our ApiError handler;
# normalize it to the same {"error": {...}} envelope.
from starlette.exceptions import HTTPException as StarletteHTTPException  # noqa: E402
app.add_exception_handler(StarletteHTTPException, http_error_handler)

for router in (
    health.router, profile.router, tenancy.router, agents.router, automations.router,
    scheduled.router, api_keys.router, mcp.router, custom_connectors.router, connectors.router,
    knowledge.router, skills.router, models.router, mentions.router,
    chat.router, inference.router, artifacts.router, approvals.router, ui_interactions.router, admin.router, infra_admin.router,
    uploads.router,
):
    app.include_router(router)


@app.get("/")
def root() -> dict:
    return {"name": "DHIRA", "version": __version__, "docs": "/docs"}
