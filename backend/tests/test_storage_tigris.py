"""Tigris (S3-compatible) storage backend: selection, bucket prefixing, and the
upload/download/delete flow through the uploads router."""
from __future__ import annotations

from app.adapters.storage import StorageAdapter, StorageError
from app.config import Settings, get_settings
from app.routers import uploads
from app.services import retention

from .conftest import USER_A


class FakeClientError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.response = {"Error": {"Code": code}}


class FakeS3:
    def __init__(self):
        self.buckets: set[str] = set()
        self.objects: dict[tuple[str, str], bytes] = {}
        self.content_types: dict[tuple[str, str], str] = {}
        self.presigned: list[tuple[str, str, int]] = []
        self.cors: dict[str, dict] = {}

    def head_bucket(self, Bucket: str):
        if Bucket not in self.buckets:
            raise FakeClientError("404")
        return {}

    def create_bucket(self, Bucket: str):
        self.buckets.add(Bucket)
        return {}

    def put_bucket_cors(self, Bucket: str, CORSConfiguration: dict):
        self.cors[Bucket] = CORSConfiguration
        return {}

    def head_object(self, Bucket: str, Key: str):
        if (Bucket, Key) not in self.objects:
            raise FakeClientError("404")
        return {}

    def put_object(self, Bucket: str, Key: str, Body: bytes, ContentType: str = ""):
        self.objects[(Bucket, Key)] = bytes(Body)
        self.content_types[(Bucket, Key)] = ContentType
        return {}

    def get_object(self, Bucket: str, Key: str, Range: str | None = None):
        if (Bucket, Key) not in self.objects:
            raise FakeClientError("NoSuchKey")
        data = self.objects[(Bucket, Key)]
        if Range:
            start_text, end_text = Range.removeprefix("bytes=").split("-", 1)
            start = int(start_text)
            end = int(end_text) if end_text else len(data) - 1
            if start >= len(data):
                raise FakeClientError("InvalidRange")
            data = data[start:end + 1]

        class Body:
            def __init__(self, payload: bytes):
                self._data = payload

            def read(self) -> bytes:
                return self._data

        return {"Body": Body(data)}

    def delete_object(self, Bucket: str, Key: str):
        self.objects.pop((Bucket, Key), None)
        return {}

    def generate_presigned_url(self, operation: str, Params: dict, ExpiresIn: int):
        assert operation in {"get_object", "put_object"}
        self.presigned.append((Params["Bucket"], Params["Key"], ExpiresIn))
        return f"https://{Params['Bucket']}.t3.storage.dev/{Params['Key']}?sig=x"


def _tigris_settings(**overrides) -> Settings:
    return Settings(
        secrets={"TIGRIS_ACCESS_KEY_ID": "tid", "TIGRIS_SECRET_ACCESS_KEY": "tsecret"},
        tigris_bucket_prefix="dhira-",
        **overrides,
    )


def test_auto_selects_tigris_when_keys_present():
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(), s3_client=s3)
    assert adapter.backend == "tigris"


def test_explicit_backend_overrides_keys():
    adapter = StorageAdapter(_tigris_settings(storage_backend="local"), s3_client=FakeS3())
    assert adapter.backend == "local"


def test_put_get_delete_and_prefix_mapping(tmp_path):
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=s3)
    key = adapter.put("uploads", "ws/2026-01-01/a.txt", b"hello", "text/plain")
    assert key == "uploads/ws/2026-01-01/a.txt"
    # Physical bucket is prefixed; storage_key keeps the logical bucket.
    assert ("dhira-uploads", "ws/2026-01-01/a.txt") in s3.objects
    assert s3.content_types[("dhira-uploads", "ws/2026-01-01/a.txt")] == "text/plain"
    assert adapter.get(key) == b"hello"
    adapter.delete(key)
    assert ("dhira-uploads", "ws/2026-01-01/a.txt") not in s3.objects


def test_get_range_reads_bounded_slice_on_tigris(tmp_path):
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=s3)
    key = adapter.put("uploads", "ws/big.txt", b"0123456789", "text/plain")
    assert adapter.get_range(key, start=2, length=4) == b"2345"
    assert adapter.get_range(key, start=99, length=4) == b""


def test_signed_url_uses_physical_bucket(tmp_path):
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=s3)
    adapter.put("skill-bundles", "s/SKILL.md", b"# skill")
    url = adapter.signed_url("skill-bundles/s/SKILL.md", expires_in=120)
    assert url.startswith("https://dhira-skill-bundles.t3.storage.dev/")
    assert s3.presigned[-1] == ("dhira-skill-bundles", "s/SKILL.md", 120)


def test_presigned_upload_uses_put_and_configures_cors(tmp_path):
    s3 = FakeS3()
    settings = _tigris_settings(
        storage_local_dir=tmp_path,
        allowed_origins=["https://dhira.pages.dev"],
    )
    adapter = StorageAdapter(settings, s3_client=s3)
    result = adapter.presigned_upload("uploads", "ws/a.txt", "text/plain", expires_in=120)
    assert result["method"] == "PUT"
    assert result["headers"] == {"Content-Type": "text/plain"}
    assert s3.presigned[-1] == ("dhira-uploads", "ws/a.txt", 120)
    origins = s3.cors["dhira-uploads"]["CORSRules"][0]["AllowedOrigins"]
    assert "https://dhira.pages.dev" in origins
    assert adapter.exists("uploads/ws/a.txt") is False


def test_presign_direct_upload_and_complete(client, db, monkeypatch, tmp_path):
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=s3)
    monkeypatch.setattr(uploads, "get_storage", lambda: adapter)
    monkeypatch.setattr(retention, "get_storage", lambda: adapter)
    client.app.dependency_overrides[get_settings] = lambda: _tigris_settings(
        storage_local_dir=tmp_path
    )
    try:
        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        presigned = client.post(
            f"/api/v1/workspaces/{ws['id']}/uploads/presign",
            headers=USER_A,
            json={"file_name": "report.txt", "mime_type": "text/plain", "size": 9},
        )
        assert presigned.status_code == 201, presigned.text
        data = presigned.json()
        assert data["method"] == "PUT"
        assert data["upload_url"].startswith("https://dhira-uploads.t3.storage.dev/")
        assert data["headers"] == {"Content-Type": "text/plain"}

        key = data["storage_key"].split("/", 1)[1]
        assert s3.objects.get(("dhira-uploads", key)) is None
        s3.objects[("dhira-uploads", key)] = b"video brief"

        completed = client.post(
            f"/api/v1/uploads/{data['upload_id']}/complete", headers=USER_A
        )
        assert completed.status_code == 200, completed.text
        row = completed.json()
        assert row["status"] == "active"
        assert row["storage_key"] == data["storage_key"]
        assert row["download_url"].startswith("https://dhira-uploads.t3.storage.dev/")
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_missing_object_raises_storage_error(tmp_path):
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=FakeS3())
    try:
        adapter.get("uploads/nope.txt")
        raise AssertionError("expected StorageError")
    except StorageError as exc:
        assert "not found" in str(exc).lower()


def test_uploads_router_roundtrip_on_tigris(client, db, monkeypatch, tmp_path):
    s3 = FakeS3()
    adapter = StorageAdapter(_tigris_settings(storage_local_dir=tmp_path), s3_client=s3)
    monkeypatch.setattr(uploads, "get_storage", lambda: adapter)
    monkeypatch.setattr(retention, "get_storage", lambda: adapter)
    client.app.dependency_overrides[get_settings] = lambda: _tigris_settings(
        storage_local_dir=tmp_path
    )
    try:
        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        created = client.post(
            f"/api/v1/workspaces/{ws['id']}/uploads",
            headers=USER_A,
            files={"file": ("brief.txt", b"video brief", "text/plain")},
        )
        assert created.status_code == 201
        upload = created.json()
        assert upload["storage_key"].startswith("uploads/")
        assert ("dhira-uploads", upload["storage_key"].split("/", 1)[1]) in s3.objects

        download = client.get(f"/api/v1/uploads/{upload['id']}/download", headers=USER_A)
        assert download.status_code == 200
        assert download.json()["download_url"].startswith(
            "https://dhira-uploads.t3.storage.dev/"
        )

        deleted = client.delete(f"/api/v1/uploads/{upload['id']}", headers=USER_A)
        assert deleted.status_code == 204
        assert s3.objects == {}
    finally:
        client.app.dependency_overrides.pop(get_settings, None)
