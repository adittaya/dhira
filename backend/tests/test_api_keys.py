"""API key auth: one-time display, bearer authentication, revocation, expiry, isolation,
admin inheritance and at-rest hashing."""
from __future__ import annotations

from datetime import timedelta

from sqlalchemy import select

from app.auth import authenticate_api_key
from app.config import Settings, get_settings
from app.models import ApiKey, utcnow
from app.security import hash_api_key

from .conftest import USER_A, USER_B


def _create_key(client, headers, name="agent", **extra):
    response = client.post("/api/v1/api-keys", headers=headers, json={"name": name, **extra})
    assert response.status_code == 201, response.text
    return response.json()


def test_create_returns_plaintext_once_and_list_hides_it(client):
    created = _create_key(client, USER_A, name="laptop")
    assert created["key"].startswith("v365_")
    assert created["name"] == "laptop"
    assert created["revoked"] is False
    assert created["key_prefix"].startswith("v365_")

    listed = client.get("/api/v1/api-keys", headers=USER_A)
    assert listed.status_code == 200
    rows = listed.json()
    assert len(rows) == 1
    assert rows[0]["key_prefix"] == created["key_prefix"]
    # The plaintext key is never returned again, in any list row.
    assert "key" not in rows[0]
    assert created["key"] not in listed.text


def test_key_stored_hashed_not_plaintext(client, db):
    created = _create_key(client, USER_A)
    row = db.scalar(select(ApiKey).where(ApiKey.user_id == "user-a"))
    assert row is not None
    assert row.key_hash == hash_api_key(created["key"])
    assert row.key_hash != created["key"]
    assert created["key"] not in (row.key_prefix, row.name)


def test_key_authenticates_as_owner_and_records_usage(client, db):
    created = _create_key(client, USER_A)
    me = client.get("/api/v1/me", headers={"X-API-Key": created["key"]})
    assert me.status_code == 200
    assert me.json()["id"] == "user-a"

    row = db.scalar(select(ApiKey).where(ApiKey.id == created["id"]))
    assert row.last_used_at is not None


def test_key_grants_workspace_access(client):
    created = _create_key(client, USER_A)
    workspaces = client.get("/api/v1/workspaces", headers={"X-API-Key": created["key"]})
    assert workspaces.status_code == 200
    assert isinstance(workspaces.json(), list)


def test_invalid_key_rejected(client):
    response = client.get("/api/v1/me", headers={"X-API-Key": "v365_not_a_real_key"})
    assert response.status_code == 401
    assert response.json()["error"]["code"] == "unauthorized"


def test_revoked_key_rejected(client):
    created = _create_key(client, USER_A)
    revoke = client.delete(f"/api/v1/api-keys/{created['id']}", headers=USER_A)
    assert revoke.status_code == 200
    assert revoke.json()["revoked"] is True

    response = client.get("/api/v1/me", headers={"X-API-Key": created["key"]})
    assert response.status_code == 401


def test_expired_key_rejected(client, db):
    created = _create_key(client, USER_A)
    row = db.scalar(select(ApiKey).where(ApiKey.id == created["id"]))
    row.expires_at = utcnow() - timedelta(days=1)
    db.commit()

    response = client.get("/api/v1/me", headers={"X-API-Key": created["key"]})
    assert response.status_code == 401


def test_future_expiry_still_works(client, db):
    created = _create_key(client, USER_A, expires_in_days=30)
    assert created["expires_at"] is not None
    response = client.get("/api/v1/me", headers={"X-API-Key": created["key"]})
    assert response.status_code == 200


def test_keys_are_isolated_per_user(client):
    a_key = _create_key(client, USER_A, name="a")
    b_key = _create_key(client, USER_B, name="b")
    a_list = {row["id"] for row in client.get("/api/v1/api-keys", headers=USER_A).json()}
    b_list = {row["id"] for row in client.get("/api/v1/api-keys", headers=USER_B).json()}
    assert a_key["id"] in a_list and a_key["id"] not in b_list
    assert b_key["id"] in b_list and b_key["id"] not in a_list


def test_cannot_revoke_another_users_key(client):
    b_key = _create_key(client, USER_B)
    response = client.delete(f"/api/v1/api-keys/{b_key['id']}", headers=USER_A)
    assert response.status_code == 404
    # B's key still works for B.
    assert client.get("/api/v1/me", headers={"X-API-Key": b_key["key"]}).json()["id"] == "user-b"


def test_api_key_inherits_admin_access(client):
    client.app.dependency_overrides[get_settings] = lambda: Settings(
        admin_allowed_emails=frozenset({"dev@example.local"})
    )
    try:
        created = _create_key(client, USER_A, name="admin-agent")
        response = client.get("/api/v1/admin/models", headers={"X-API-Key": created["key"]})
        assert response.status_code == 200, response.text
    finally:
        client.app.dependency_overrides.pop(get_settings, None)


def test_non_admin_key_cannot_reach_admin(client):
    created = _create_key(client, USER_A)
    # Default settings have an empty admin allowlist, so the gate rejects.
    response = client.get("/api/v1/admin/models", headers={"X-API-Key": created["key"]})
    assert response.status_code in (403, 503)


def test_authenticate_api_key_reconstructs_identity(client, db):
    created = _create_key(client, USER_A)
    context = authenticate_api_key(db, created["key"])
    assert context is not None
    assert context.id == "user-a"
    assert context.email == "dev@example.local"
    assert context.provider == "google"
    assert context.email_verified is True
    assert authenticate_api_key(db, "v365_missing") is None