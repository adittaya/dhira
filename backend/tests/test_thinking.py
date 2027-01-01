from types import SimpleNamespace

from app.adapters.llm import Completion, OpenAICompatibleAdapter
from app.config import Settings
from app.models import Message
from app.providers import set_model_adapter
from app.services.harness import AntigravityHarness
from app.services.thinking import (
    decode_model_thinking,
    encode_model_thinking,
    normalize_thinking_level,
)

from .conftest import USER_A, wait_for_run


def _chat(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    return client.post(
        f"/api/v1/workspaces/{ws['id']}/chats",
        headers=USER_A,
        json={"title": "Thinking"},
    ).json()


def test_thinking_level_normalization_and_model_encoding():
    assert normalize_thinking_level(None) is None
    assert normalize_thinking_level("default") is None
    assert normalize_thinking_level("extra_high") == "xhigh"
    assert normalize_thinking_level("HIGH") == "high"
    assert decode_model_thinking("default") == ("default", None)
    assert decode_model_thinking(encode_model_thinking("default", "xhigh")) == ("default", "xhigh")
    assert decode_model_thinking("default?api=1&dhira_thinking=low") == ("default?api=1", "low")


def test_post_message_persists_and_validates_thinking_level(client, db):
    chat = _chat(client)
    bad = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={"content": "Hello", "thinking_level": "ultra"},
    )
    assert bad.status_code == 400
    assert bad.json()["error"]["code"] == "invalid_thinking_level"

    response = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={"content": "Hello", "thinking_level": "extra_high"},
    )
    assert response.status_code == 200, response.text
    assert wait_for_run(client, response.json()["id"])["status"] == "completed"
    message = db.query(Message).filter(
        Message.chat_id == chat["id"], Message.role == "user"
    ).first()
    assert message.context["thinking_level"] == "xhigh"


def test_gateway_applies_thinking_directive_and_forwards_level(client, fake_adapter):
    fake_adapter.queue = [Completion(content="ok", model="default")]
    set_model_adapter(fake_adapter)
    try:
        response = client.post(
            "/api/v1/inference/gateway/chat/completions",
            json={
                "model": "default?dhira_thinking=high",
                "messages": [{"role": "user", "content": "Explain this"}],
            },
        )
    finally:
        set_model_adapter(None)
    assert response.status_code == 200, response.text
    assert fake_adapter.thinking_levels[-1] == "high"
    assert fake_adapter.last_messages[0]["role"] == "system"
    assert "Reasoning depth: high" in fake_adapter.last_messages[0]["content"]
    assert response.json()["model"] == "default"


def test_harness_config_passes_thinking_level_to_openai_and_native_gateway(client, db):
    chat = _chat(client)
    response = client.post(
        f"/api/v1/chats/{chat['id']}/messages",
        headers=USER_A,
        json={"content": "Think carefully", "thinking_level": "medium"},
    )
    assert response.status_code == 200, response.text
    assert wait_for_run(client, response.json()["id"])["status"] == "completed"

    harness = AntigravityHarness()
    sdk = harness._sdk()
    openai_config = harness._config(
        sdk, Settings(antigravity_backend="openai", gateway_model="default"),
        "system", [], [], [], db, chat_id=chat["id"],
    )
    assert openai_config.model == "default?dhira_thinking=medium"

    native_config = harness._config(
        sdk, Settings(antigravity_backend="gemini"),
        "system", [], [], [], db, chat_id=chat["id"],
    )
    assert native_config.model.endpoint.options.thinking_level.value == "medium"


def test_openai_adapter_adds_reasoning_effort_only_for_supported_models():
    settings = Settings()
    row = SimpleNamespace(
        provider="openai", display_name="OpenAI", base_url="https://api.openai.com/v1",
        encrypted_api_key="", config={},
    )
    adapter = OpenAICompatibleAdapter(row, "gpt-5-mini", settings, requires_key=False)
    assert adapter._payload([], thinking_level="xhigh")["reasoning_effort"] == "high"
    adapter_generic = OpenAICompatibleAdapter(row, "meta/llama-3.3-70b-instruct", settings, requires_key=False)
    assert "reasoning_effort" not in adapter_generic._payload([], thinking_level="high")
