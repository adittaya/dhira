from hashlib import sha256
from logging import getLogger
from pathlib import Path

from sqlalchemy import text
from sqlalchemy.engine import Engine

log = getLogger(__name__)


def _migration_paths() -> list[Path]:
    directory = Path(__file__).resolve().parent.parent / "migrations"
    return sorted(directory.glob("*.sql"))


def apply_migrations(engine: Engine) -> None:
    if engine.url.get_backend_name() != "postgresql":
        return

    with engine.begin() as connection:
        connection.exec_driver_sql(
            "SELECT pg_advisory_xact_lock(hashtext('dhira_migrations'))"
        )
        connection.exec_driver_sql(
            "CREATE TABLE IF NOT EXISTS schema_migrations ("
            "version TEXT PRIMARY KEY, applied_at TIMESTAMPTZ NOT NULL DEFAULT now())"
        )
        columns = {
            row[0]
            for row in connection.exec_driver_sql(
                "SELECT column_name FROM information_schema.columns "
                "WHERE table_name = 'schema_migrations'"
            )
        }
        if "checksum" not in columns:
            connection.exec_driver_sql(
                "ALTER TABLE schema_migrations ADD COLUMN checksum TEXT"
            )
        applied = {
            row[0]: row[1]
            for row in connection.exec_driver_sql(
                "SELECT version, checksum FROM schema_migrations"
            )
        }

    for path in _migration_paths():
        version = path.name.split("_", 1)[0]
        checksum = sha256(path.read_bytes()).hexdigest()
        if version in applied:
            recorded = applied[version]
            if recorded and recorded != checksum:
                log.warning(
                    "Migration checksum mismatch for %s (recorded=%s current=%s); keeping applied version",
                    version,
                    recorded,
                    checksum,
                )
            elif not recorded:
                with engine.begin() as connection:
                    connection.execute(
                        text("UPDATE schema_migrations SET checksum = :checksum WHERE version = :version"),
                        {"checksum": checksum, "version": version},
                    )
                log.info("Recorded checksum for previously applied migration %s", version)
            continue
        sql = path.read_text(encoding="utf-8")
        with engine.begin() as connection:
            connection.execute(text(sql))
            connection.execute(
                text("INSERT INTO schema_migrations (version, checksum) VALUES (:version, :checksum)"),
                {"version": version, "checksum": checksum},
            )
        log.info("Applied migration %s", version)


def main() -> None:
    """CLI entrypoint for ``python -m app.migrations``."""
    import logging

    from .db import engine

    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    backend = engine.url.get_backend_name()
    if backend != "postgresql":
        log.info("Skipping SQL migrations for %s backend (schema handled at startup)", backend)
        return
    apply_migrations(engine)
    log.info("Database migrations complete (%d migration files)", len(_migration_paths()))


if __name__ == "__main__":
    main()
