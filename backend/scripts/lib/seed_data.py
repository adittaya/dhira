#!/usr/bin/env python3
"""Seed baseline connector/model definitions idempotently."""
from __future__ import annotations

from app.db import SessionLocal
from app.main import seed


def main() -> int:
    db = SessionLocal()
    try:
        seed(db)
        print("seed complete")
    finally:
        db.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
