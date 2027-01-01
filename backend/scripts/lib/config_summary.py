#!/usr/bin/env python3
"""Print non-secret runtime config summary used by start.sh config stage."""
from __future__ import annotations

from app.config import get_settings


def main() -> int:
    settings = get_settings()
    backend = settings.database_url.split(":", 1)[0]
    print(
        "config: "
        f"environment={settings.environment} "
        f"database_backend={backend} "
        f"storage_backend={settings.storage_backend or 'auto'} "
        f"agent_harness={settings.agent_harness} "
        f"api_port={settings.api_port}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
