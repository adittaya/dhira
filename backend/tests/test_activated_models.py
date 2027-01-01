from app.adapters.llm import Completion
from app.config import Settings
from app.models import ModelEntry, ModelProvider
from app.providers import set_model_adapter
from app.services.model_management import (
    _apply_discovered_models,
    activated_models,
    runtime_model,
)

from .conftest import USER_A, wait_for_run
from .test_model_management import _admin, _clear


def _activate(db, provider: str, model_id: str) -> None:
    entry = db.query(ModelEntry).filter(
        ModelEntry.provider == provider, ModelEntry.model_id == model_id
    ).first()
    assert entry is not None
    entry.enabled = True
    db.commit()


def _enable_provider(db, provider: str) -> None:
    row = db.get(ModelProvider, provider)
    assert row is not None
    row.enabled = True
    row.last_discovery_at = None
    db.commit()


def test_seed_activates_only_default_model(db):
    settings = Settings()
    from app.main import seed
    seed(db)
    active = db.query(ModelEntry).filter(ModelEntry.enabled.is_(True)).all()
    assert [(entry.provider, entry.model_id) for entry in active] == [
        ("nvidia", settings.nvidia_model)
    ]


def test_activated_models_endpoint_is_user_facing_and_whitelisted(client, db):
    _enable_provider(db, "google")
    _enable_provider(db, "openai")
    _activate(db, "google", "gemini-2.5-pro")
    _activate(db, "google", "gemini-2.5-flash")
    _activate(db, "openai", "gpt-4o")

    response = client.get("/api/v1/models/activated", headers=USER_A)
    assert response.status_code == 200, response.text
    body = response.json()
    items = [(item["provider"], item["model_id"]) for item in body["models"]]
    assert ("google", "gemini-2.5-flash") in items
    assert ("google", "gemini-2.5-pro") in items
    assert ("openai", "gpt-4o") in items
    assert ("google", "gemini-2.0-flash") not in items
    assert body["default_provider"] == "nvidia"
    assert body["default_model"] == Settings().nvidia_model
    for item in body["models"]:
        assert set(item) == {"id", "provider", "provider_display_name", "model_id", "display_name"}


def test_activation_survives_discovery_and_runtime_resolves_selection(db):
    settings = Settings()
    from app.main import seed
    seed(db)
    _enable_provider(db, "google")
    _activate(db, "google", "gemini-2.5-pro")
    from datetime import UTC, datetime

    _apply_discovered_models(
        db, "user-a", db.get(ModelProvider, "google"), "google",
        ["gemini-2.5-pro", "gemini-2.5-flash", "gemini-3.0-pro"],
        datetime.now(UTC), auto=False,
    )
    activated = [(item["provider"], item["model_id"]) for item in activated_models(db)]
    assert ("google", "gemini-2.5-pro") in activated
    assert ("google", "gemini-2.5-flash") not in activated
    assert ("google", "gemini-3.0-pro") not in activated

    row, model = runtime_model(db, settings, provider="google", model="gemini-2.5-pro")
    assert row["provider"] == "google" and model == "gemini-2.5-pro"


def test_set_default_activates_and_deactivating_default_is_guarded(client, db):
    _enable_provider(db, "google")
    _admin(client)
    try:
        response = client.post(
            "/api/v1/admin/models/default",
            headers=USER_A,
            json={"provider": "google", "model": "gemini-2.5-pro"},
        )
        assert response.status_code == 200, response.text
        entry = db.query(ModelEntry).filter(
            ModelEntry.provider == "google", ModelEntry.model_id == "gemini-2.5-pro"
        ).first()
        assert entry.enabled is True

        bad = client.patch(
            f"/api/v1/admin/models/models/{entry.id}",
            headers=USER_A,
            json={"enabled": False},
        )
        assert bad.status_code == 409
        assert bad.json()["error"]["code"] == "default_model_in_use"
    finally:
        _clear(client)


def test_post_message_accepts_only_activated_model_selection(client, db, fake_adapter, monkeypatch):
    from datetime import UTC, datetime

    from app.routers import chat as chat_router

    _enable_provider(db, "google")
    _activate(db, "google", "gemini-2.5-pro")
    db.get(ModelProvider, "google").last_discovery_at = datetime.now(UTC)
    db.commit()
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    chat = client.post(
        f"/api/v1/workspaces/{ws['id']}/chats",
        headers=USER_A, json={"title": "Models"},
    ).json()

    bad = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={"content": "Hello", "provider": "google", "model": "gemini-2.0-flash"},
    )
    assert bad.status_code == 400
    assert bad.json()["error"]["code"] == "model_not_activated"

    fake_adapter.queue = [Completion(content="Selected model ok", model="gemini-2.5-pro")]
    set_model_adapter(fake_adapter)
    monkeypatch.setattr(chat_router, "build_runtime_adapter", lambda *a, **kw: fake_adapter)
    try:
        good = client.post(
            f"/api/v1/chats/{chat['id']}/messages",
            headers=USER_A,
            json={
                "content": "Hello",
                "provider": "google",
                "model": "gemini-2.5-pro",
                "thinking_level": "high",
            },
        )
    finally:
        set_model_adapter(None)
    assert good.status_code == 200, good.text
    assert wait_for_run(client, good.json()["id"])["status"] == "completed"
