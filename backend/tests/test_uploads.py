"""Focused coverage for upload size, quota and bounded streaming semantics."""
from __future__ import annotations

from types import SimpleNamespace

from sqlalchemy import select
from starlette.datastructures import UploadFile as StarletteUploadFile

from app.config import Settings, get_settings
from app.models import UploadedFile
from app.routers import uploads
from app.services.runtime import model_messages
from app.services.tools import build_registry

from .conftest import USER_A


class FakeStorage:
    def __init__(self):
        self.payloads: list[bytes] = []
        self.keys: list[str] = []
        self.objects: dict[str, bytes] = {}
        self.get_calls = 0
        self.range_calls: list[tuple[str, int, int]] = []

    def put(self, bucket, key, data, content_type="application/octet-stream") -> str:
        self.payloads.append(bytes(data))
        self.keys.append(key)
        storage_key = f"{bucket}/{key}"
        self.objects[storage_key] = bytes(data)
        return storage_key

    def get(self, storage_key: str) -> bytes:
        self.get_calls += 1
        return self.objects[storage_key]

    def get_range(self, storage_key: str, start: int = 0, length: int = 65536) -> bytes:
        self.range_calls.append((storage_key, start, length))
        return self.objects[storage_key][start:start + length]

    def presigned_upload(self, bucket, key, content_type="application/octet-stream",
                         expires_in: int = 300) -> dict:
        return {
            "url": f"https://storage.test/put/{bucket}/{key}?expires={expires_in}",
            "method": "PUT",
            "headers": {"Content-Type": content_type},
            "expires_in": expires_in,
        }

    def exists(self, storage_key: str) -> bool:
        return storage_key in self.objects

    def signed_url(self, storage_key: str, expires_in: int = 300) -> str:
        return f"https://storage.test/{storage_key}?expires={expires_in}"

    def delete(self, storage_key: str) -> None:
        pass


def _workspace(client):
    return client.get("/api/v1/workspaces", headers=USER_A).json()[0]


def _override_settings(client, settings: Settings) -> None:
    client.app.dependency_overrides[get_settings] = lambda: settings


def test_upload_rejects_file_over_limit_without_storing(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr(uploads, "get_storage", lambda: storage)
    _override_settings(client, Settings(max_upload_bytes=8))
    try:
        ws = _workspace(client)
        response = client.post(
            f"/api/v1/workspaces/{ws['id']}/uploads",
            headers=USER_A,
            files={"file": ("large.txt", b"x" * 9, "text/plain")},
        )
        assert response.status_code == 413
        assert response.json()["error"]["code"] == "file_too_large"
        assert storage.payloads == []
        assert db.scalars(select(UploadedFile)).all() == []
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_upload_enforces_workspace_storage_quota(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr(uploads, "get_storage", lambda: storage)
    _override_settings(client, Settings(max_upload_bytes=100, storage_quota_bytes=10))
    try:
        ws = _workspace(client)
        url = f"/api/v1/workspaces/{ws['id']}/uploads"
        first = client.post(
            url, headers=USER_A, files={"file": ("a.txt", b"123456", "text/plain")}
        )
        assert first.status_code == 201, first.text
        assert first.json()["size"] == 6

        second = client.post(
            url, headers=USER_A, files={"file": ("b.txt", b"789012", "text/plain")}
        )
        assert second.status_code == 413
        assert second.json()["error"]["code"] == "storage_quota_exceeded"
        assert storage.payloads == [b"123456"]
        assert len(db.scalars(select(UploadedFile)).all()) == 1
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_upload_reads_in_bounded_chunks(client, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr(uploads, "get_storage", lambda: storage)
    monkeypatch.setattr(uploads, "CHUNK_SIZE", 4)
    _override_settings(client, Settings(max_upload_bytes=100))
    reads: list[int] = []
    original_read = StarletteUploadFile.read

    async def recording_read(self, size=-1):
        reads.append(size)
        return await original_read(self, size)

    monkeypatch.setattr(StarletteUploadFile, "read", recording_read)
    try:
        ws = _workspace(client)
        response = client.post(
            f"/api/v1/workspaces/{ws['id']}/uploads",
            headers=USER_A,
            files={"file": ("stream.txt", b"abcdefghij", "text/plain")},
        )
        assert response.status_code == 201, response.text
        assert reads
        assert max(reads) <= 4
        assert len([size for size in reads if size == 4]) >= 2
        assert storage.payloads == [b"abcdefghij"]
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_storage_tools_read_uploads_and_save_outputs(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr("app.services.tools.get_storage", lambda: storage)
    ws = _workspace(client)
    specs = build_registry(db, Settings(), ws["id"], "user-a")

    output = next(s for s in specs if s.ref == "builtin:create_output_file").handler({
        "file_name": "report.csv",
        "content": "a,b\n1,2\n",
        "mime_type": "text/csv",
    })
    assert output["status"] == "stored"
    assert output["download_url"].startswith("https://storage.test/")
    row = db.scalar(select(UploadedFile).where(UploadedFile.id == output["upload_id"]))
    assert row is not None
    assert row.status == "active"
    assert row.file_name == "report.csv"

    preview = next(s for s in specs if s.ref == "builtin:read_uploaded_file").handler({
        "upload_id": row.id,
    })
    assert preview["is_text"] is True
    assert preview["preview"] == "a,b\n1,2\n"
    assert storage.get_calls == 0
    assert storage.range_calls[-1][1:] == (0, 80_000)


def test_direct_output_upload_tools(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr("app.services.tools.get_storage", lambda: storage)
    ws = _workspace(client)
    specs = {s.ref: s for s in build_registry(db, Settings(), ws["id"], "user-a")}

    started = specs["builtin:start_output_upload"].handler({
        "file_name": "large-output.txt",
        "mime_type": "text/plain",
        "size": 10,
    })
    assert started["status"] == "pending"
    assert started["method"] == "PUT"
    assert started["upload_url"].startswith("https://storage.test/put/")
    upload_id = started["upload_id"]

    missing = specs["builtin:complete_output_upload"].handler({"upload_id": upload_id})
    assert missing["isError"] is True

    storage.objects[started["storage_key"]] = b"0123456789"
    completed = specs["builtin:complete_output_upload"].handler({"upload_id": upload_id})
    assert completed["status"] == "stored"
    assert completed["download_url"].startswith("https://storage.test/")
    row = db.scalar(select(UploadedFile).where(UploadedFile.id == upload_id))
    assert row is not None and row.status == "active" and row.size == 10


def test_inline_output_rejects_large_content(client, db, monkeypatch) -> None:
    storage = FakeStorage()
    monkeypatch.setattr("app.services.tools.get_storage", lambda: storage)
    monkeypatch.setattr("app.services.tools.MAX_INLINE_OUTPUT_BYTES", 4)
    ws = _workspace(client)
    specs = {s.ref: s for s in build_registry(db, Settings(), ws["id"], "user-a")}
    result = specs["builtin:create_output_file"].handler({
        "file_name": "big.txt",
        "content": "12345",
    })
    assert result["isError"] is True
    assert "start_output_upload" in result["error"]


def test_model_messages_include_uploaded_file_refs() -> None:
    rows = [SimpleNamespace(
        role="user",
        status="completed",
        content="process this",
        context={"files": [{
            "name": "data.csv",
            "mime": "text/csv",
            "size": 12,
            "upload_id": "up-1",
            "storage_key": "uploads/ws/data.csv",
        }]},
    )]
    db = SimpleNamespace(scalars=lambda _: SimpleNamespace(all=lambda: rows))
    messages = model_messages(db, SimpleNamespace(chat_id="chat-1"), "system")
    assert "<attached_files>" in messages[-1]["content"]
    assert "up-1" in messages[-1]["content"]
    assert "uploads/ws/data.csv" in messages[-1]["content"]
