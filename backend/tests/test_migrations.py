from __future__ import annotations

from contextlib import nullcontext
from hashlib import sha256

from sqlalchemy.engine import URL

from app import migrations


class FakeConnection:
    def __init__(self, applied_rows: list[tuple[str, str | None]]) -> None:
        self.applied_rows = applied_rows
        self.executed: list[tuple[str, dict]] = []
        self.driver_calls: list[str] = []

    def exec_driver_sql(self, sql: str, parameters: dict | None = None):
        if parameters:
            raise AssertionError("named parameters must go through execute(text(...))")
        self.driver_calls.append(sql)
        if "information_schema.columns" in sql:
            return [("version",), ("applied_at",)]
        if "SELECT version, checksum" in sql:
            return self.applied_rows
        return None

    def execute(self, statement, parameters: dict | None = None):
        self.executed.append((str(statement), parameters or {}))
        return None


class FakeEngine:
    url = URL.create("postgresql", host="localhost", database="test")

    def __init__(self, applied_rows: list[tuple[str, str | None]]) -> None:
        self.connection = FakeConnection(applied_rows)

    def begin(self):
        return nullcontext(self.connection)


def _apply(tmp_path, monkeypatch, applied_rows: list[tuple[str, str | None]]) -> tuple[FakeConnection, str]:
    path = tmp_path / "0001_test.sql"
    path.write_text("SELECT '%' AS literal", encoding="utf-8")
    monkeypatch.setattr(migrations, "_migration_paths", lambda: [path])
    engine = FakeEngine(applied_rows)
    migrations.apply_migrations(engine)
    return engine.connection, sha256(path.read_bytes()).hexdigest()


def test_backfills_checksums_with_bound_parameters(tmp_path, monkeypatch) -> None:
    connection, checksum = _apply(tmp_path, monkeypatch, [("0001", None)])
    assert any(
        "UPDATE schema_migrations" in sql
        and params == {"checksum": checksum, "version": "0001"}
        for sql, params in connection.executed
    )


def test_inserts_new_migration_with_bound_parameters(tmp_path, monkeypatch) -> None:
    connection, checksum = _apply(tmp_path, monkeypatch, [])
    assert any(
        "INSERT INTO schema_migrations" in sql
        and params == {"version": "0001", "checksum": checksum}
        for sql, params in connection.executed
    )
    assert any("SELECT '%' AS literal" in sql for sql, _ in connection.executed)
    assert not any("SELECT '%' AS literal" in sql for sql in connection.driver_calls)
