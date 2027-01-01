"""Test fixtures: isolated in-memory DB + fake model adapter."""
from __future__ import annotations

import time
from collections.abc import Iterator

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session, sessionmaker
from sqlalchemy.pool import StaticPool

from app.adapters.llm import Completion, ModelAdapter
from app.db import get_db, get_session_factory
from app.main import app, seed
from app.models import Base
from app.providers import get_agent_harness, get_model_adapter
from app.services.harness import InProcessHarness


class FakeAdapter(ModelAdapter):
    """Deterministic model adapter. Tool calls can be queued per test."""

    name = "fake"

    def __init__(self):
        self.queue: list[Completion] = [
            Completion(content="Hello from the fake model.", usage={"prompt_tokens": 5, "completion_tokens": 4})
        ]
        self.thinking_levels: list[str | None] = []
        self.last_messages: list[dict] = []

    async def complete(self, messages, tools=None, model=None, thinking_level=None) -> Completion:
        self.thinking_levels.append(thinking_level)
        self.last_messages = messages
        return self.queue.pop(0) if self.queue else Completion(
            content="Fake response.", usage={"prompt_tokens": 1, "completion_tokens": 1}
        )

    async def stream(self, messages, model=None):  # pragma: no cover
        yield "fake"


@pytest.fixture()
def engine():
    eng = create_engine(
        "sqlite://", connect_args={"check_same_thread": False}, poolclass=StaticPool
    )
    Base.metadata.create_all(eng)
    yield eng
    eng.dispose()


@pytest.fixture()
def db(engine) -> Iterator[Session]:
    factory = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    session = factory()
    seed(session)
    yield session
    session.close()


@pytest.fixture()
def fake_adapter() -> FakeAdapter:
    return FakeAdapter()


@pytest.fixture()
def client(db, fake_adapter) -> Iterator[TestClient]:
    def override_db():
        yield db

    factory = sessionmaker(bind=db.get_bind(), autoflush=False, expire_on_commit=False)

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_session_factory] = lambda: factory
    app.dependency_overrides[get_model_adapter] = lambda: fake_adapter
    app.dependency_overrides[get_agent_harness] = lambda: InProcessHarness()
    with TestClient(app) as test_client:
        yield test_client
    app.dependency_overrides.clear()


USER_A = {"X-Dev-User-Id": "user-a"}
USER_B = {"X-Dev-User-Id": "user-b"}


def wait_for_run(client: TestClient, run_id: str, timeout: float = 5.0) -> dict:
    deadline = time.monotonic() + timeout
    terminal = {"completed", "failed", "cancelled", "awaiting_approval"}
    while time.monotonic() < deadline:
        response = client.get(f"/api/v1/agent-runs/{run_id}", headers=USER_A)
        if response.status_code == 200:
            body = response.json()
            if body["status"] in terminal:
                return body
        time.sleep(0.02)
    raise AssertionError(f"Run {run_id} did not reach a terminal state")
