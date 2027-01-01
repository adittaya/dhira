#!/usr/bin/env python3
"""Ensure SQLAlchemy metadata exists for SQLite/dev environments."""
from __future__ import annotations

from sqlalchemy import inspect

from app.db import engine
from app.models import Base


def main() -> int:
    backend = engine.url.get_backend_name()
    if backend == "sqlite" or not inspect(engine).has_table("workspaces"):
        Base.metadata.create_all(engine)
        print(f"schema created/ensured for {backend}")
    else:
        print(f"schema present for {backend}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
