#!/usr/bin/env python3
"""Verify database connectivity without printing credentials."""
from __future__ import annotations

from sqlalchemy import text

from app.db import engine


def main() -> int:
    backend = engine.url.get_backend_name()
    with engine.connect() as connection:
        value = connection.execute(text("SELECT 1")).scalar_one()
    if int(value) != 1:
        print(f"database connectivity check returned unexpected value from {backend}")
        return 1
    print(f"database connectivity verified ({backend})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
