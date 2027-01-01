"""Durable scheduler worker.

Runs the same `/api/v1/internal/scheduler/tick` logic in-process. A platform cron can
also call that endpoint with `X-Scheduler-Token`; use one or the other, not both.
The worker resolves the admin-selected model adapter from the database on each tick,
matching API runtime model selection. It never holds provider credentials directly.
"""
from __future__ import annotations

import asyncio
import logging

from .adapters.llm import ModelAdapterError
from .config import get_settings
from .db import SessionLocal
from .errors import ApiError
from .services.model_management import build_runtime_adapter
from .services.scheduler import tick

logging.basicConfig(level=get_settings().log_level)
log = logging.getLogger(__name__)


async def main() -> None:
    settings = get_settings()
    log.info("Scheduler worker started (poll=%ss)", settings.scheduler_poll_seconds)
    try:
        while True:
            db = SessionLocal()
            try:
                adapter = build_runtime_adapter(db, settings)
                result = await tick(db, adapter, settings)
                if result["claimed"]:
                    log.info("Scheduler tick: %s", result)
            except (ModelAdapterError, ApiError) as exc:
                log.warning("Scheduler tick unavailable: %s", exc)
            except Exception:
                log.exception("Scheduler tick failed")
            finally:
                db.close()
            await asyncio.sleep(settings.scheduler_poll_seconds)
    except KeyboardInterrupt:  # pragma: no cover
        log.info("Scheduler worker stopped")


if __name__ == "__main__":  # pragma: no cover
    asyncio.run(main())
