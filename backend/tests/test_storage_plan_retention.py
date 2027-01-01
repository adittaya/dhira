"""Live plan quota detection and the 'never' retention option."""
from __future__ import annotations

from datetime import UTC, datetime, timedelta

from app.config import Settings, get_settings
from app.models import UploadedFile
from app.services.retention import GB, detect_plan_quota, prune_expired_uploads

from .conftest import USER_A


class FakeResponse:
    def __init__(self, status_code: int, payload: dict | None = None):
        self.status_code = status_code
        self.payload = payload or {}

    def json(self) -> dict:
        return self.payload


class FakeManagementClient:
    """Organization plan is forbidden; live storage config still identifies Free."""

    def __init__(self, *args, **kwargs):
        self.paths: list[str] = []

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def get(self, path: str) -> FakeResponse:
        self.paths.append(path)
        if path.endswith("/config/storage"):
            return FakeResponse(200, {"fileSizeLimit": 50 * 1024 * 1024})
        if path.startswith("/organizations/"):
            return FakeResponse(403)
        return FakeResponse(200, {"organization_slug": "demo-org"})


class FakeStorage:
    def __init__(self):
        self.deleted: list[str] = []

    def put(self, bucket, key, data, mime):
        return f"{bucket}/{key}"

    def delete(self, storage_key):
        self.deleted.append(storage_key)

    def signed_url(self, storage_key, expires_in=300):
        return f"https://storage.test/{storage_key}?expires={expires_in}"


def _admin(client) -> None:
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"}),
        upload_retention_days=7,
    )


def test_detect_plan_quota_uses_live_storage_config(monkeypatch) -> None:
    monkeypatch.setattr("app.services.retention.httpx.Client", FakeManagementClient)
    detected = detect_plan_quota(Settings(
        supabase_url="https://abc123.supabase.co",
        secrets={"SUPABASE_ACCESS_TOKEN": "local-test-token"},
    ))
    assert detected == {
        "available": True,
        "quota_bytes": GB,
        "plan": "free",
        "source": "supabase_storage_config",
    }


def test_admin_storage_reports_detected_plan_quota(client, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr(
        "app.services.retention.detect_plan_quota",
        lambda settings: {
            "available": True,
            "quota_bytes": 100 * GB,
            "plan": "pro",
            "source": "supabase_organization",
        },
    )
    try:
        body = client.get("/api/v1/admin/storage", headers=USER_A).json()
        assert body["quota_bytes"] == 100 * GB
        assert body["plan"] == "pro"
        assert body["quota_source"] == "supabase_organization"
        assert body["quota_detected"] is True
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_never_retention_stops_pruning_and_upload_expiry(client, db, monkeypatch) -> None:
    _admin(client)
    monkeypatch.setattr(
        "app.services.retention.detect_plan_quota",
        lambda settings: {"available": False, "quota_bytes": 0, "plan": None, "source": "unavailable"},
    )
    storage = FakeStorage()
    monkeypatch.setattr("app.services.retention.get_storage", lambda: storage)
    monkeypatch.setattr("app.routers.uploads.get_storage", lambda: storage)
    try:
        response = client.patch(
            "/api/v1/admin/storage", headers=USER_A, json={"retention_days": 0}
        )
        assert response.status_code == 200
        assert response.json()["retention_days"] == 0

        ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
        upload = client.post(
            f"/api/v1/workspaces/{ws['id']}/uploads",
            headers=USER_A,
            files={"file": ("keep.txt", b"keep", "text/plain")},
        )
        assert upload.status_code == 201
        assert upload.json()["expires_at"] is None

        row = db.get(UploadedFile, upload.json()["id"])
        row.created_at = datetime.now(UTC).replace(tzinfo=None) - timedelta(days=900)
        db.commit()

        status = client.get("/api/v1/admin/storage", headers=USER_A).json()
        assert status["expired_files"] == 0
        assert prune_expired_uploads(db, Settings(upload_retention_days=7)) == {
            "deleted": 0, "failed": 0, "retention_days": 0,
        }
        assert db.get(UploadedFile, row.id).status == "active"
        assert storage.deleted == []
    finally:
        client.app.dependency_overrides.pop(get_settings, None)
