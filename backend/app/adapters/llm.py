"""Model adapters for admin-managed providers.

Three wire protocols cover the popular hosted and local providers:
OpenAI-compatible Chat Completions (NVIDIA NIM, OpenAI, Groq, ...), native
Anthropic Messages and Google Gemini. Custom endpoints choose one of those
protocols in the admin panel. API keys stay backend-side and are encrypted at
rest; no adapter returns a key, logs one, or places one in a URL.
"""
from __future__ import annotations

import contextvars
import json
import logging
import re
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlencode

import httpx

from ..config import Settings
from ..security import decrypt_secret

log = logging.getLogger(__name__)

_SECRET_PATTERN = re.compile(
    r"(?:sk-[A-Za-z0-9_\-]{8,}|nvapi-[A-Za-z0-9_\-]{8,}|AIza[A-Za-z0-9_\-]{8,}|"
    r"(?:Bearer|api-key|x-api-key|x-goog-api-key)\s+[A-Za-z0-9_\-\.]{8,})",
    re.IGNORECASE,
)


def _redact(text: str) -> str:
    """Best-effort redaction before an upstream error body reaches a client."""
    return _SECRET_PATTERN.sub("[REDACTED]", text)[:500]


def _value(row: Any, name: str, default: Any = None) -> Any:
    if isinstance(row, dict):
        return row.get(name, default)
    return getattr(row, name, default)


def _call_id() -> str:
    from uuid import uuid4
    return f"call_{uuid4().hex[:16]}"


@dataclass(slots=True)
class Completion:
    content: str
    tool_calls: list[dict[str, Any]] = field(default_factory=list)
    usage: dict[str, int] = field(default_factory=dict)
    model: str = ""


@dataclass(slots=True)
class StreamEvent:
    content: str = ""
    tool_call_deltas: list[dict[str, Any]] = field(default_factory=list)
    finish_reason: str | None = None
    usage: dict[str, int] | None = None
    model: str = ""


class ModelAdapterError(RuntimeError):
    def __init__(self, message: str, *, status_code: int | None = None, headers: dict[str, str] | None = None):
        super().__init__(message)
        self.status_code = status_code
        self.headers = dict(headers or {})


last_response_headers: contextvars.ContextVar[dict[str, str] | None] = contextvars.ContextVar(
    "dhira_last_response_headers", default=None
)
last_error_info: contextvars.ContextVar[dict[str, Any] | None] = contextvars.ContextVar(
    "dhira_last_error_info", default=None
)


class ModelAdapter:
    name = "base"
    provider = "base"
    model = ""
    protocol = "base"

    async def complete(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
        model: str | None = None,
        thinking_level: str | None = None,
    ) -> Completion:
        raise NotImplementedError

    async def stream(self, messages: list[dict[str, Any]], model: str | None = None) -> AsyncIterator[str]:
        raise NotImplementedError
        yield ""  # pragma: no cover - marks this method as an async generator


def provider_headers(row: Any, settings: Settings, protocol: str | None = None) -> dict[str, str]:
    """Build auth headers from the encrypted provider key. Never returns the key alone."""
    protocol = protocol or str(_value(row, "protocol", "openai"))
    key = decrypt_secret(str(_value(row, "encrypted_api_key", "") or ""))
    provider = str(_value(row, "provider", ""))
    if not key and provider == "nvidia":
        # Existing deployments keep NVIDIA_API_KEY as a write-only env fallback.
        key = settings.secret("NVIDIA_API_KEY") or ""

    headers: dict[str, str] = {"Content-Type": "application/json"}
    if provider == "azure_openai":
        if key:
            headers["api-key"] = key
    elif protocol == "anthropic":
        if key:
            headers["x-api-key"] = key
        headers["anthropic-version"] = "2023-06-01"
    elif protocol == "gemini":
        if key:
            headers["x-goog-api-key"] = key
    elif key:
        headers["Authorization"] = f"Bearer {key}"

    extra = _value(row, "config", {}) or {}
    if isinstance(extra, dict):
        for name, value in (extra.get("extra_headers") or {}).items():
            lower = str(name).lower()
            if lower in {"authorization", "api-key", "x-api-key", "x-goog-api-key", "content-type"}:
                continue
            if isinstance(value, str) and len(value) < 1000:
                headers[str(name)] = value
    return headers


def require_key(row: Any, settings: Settings, requires_key: bool) -> str:
    headers = provider_headers(row, settings)
    has_key = any(
        name in headers for name in ("Authorization", "api-key", "x-api-key", "x-goog-api-key")
    )
    if requires_key and not has_key:
        raise ModelAdapterError(
            f"{_value(row, 'display_name', _value(row, 'provider', 'Provider'))} needs an API key. "
            "Add it from Admin → Models; the value is write-only."
        )
    return ""


async def _post_json(url: str, headers: dict[str, str], payload: dict, timeout: float, label: str) -> dict:
    try:
        async with httpx.AsyncClient(timeout=timeout, follow_redirects=False) as client:
            response = await client.post(url, headers=headers, json=payload)
    except httpx.HTTPError as exc:
        raise ModelAdapterError(f"{label} unreachable: {exc.__class__.__name__}") from exc
    headers = dict(response.headers)
    if response.status_code >= 400:
        body = _redact(response.text)
        last_error_info.set({"status": response.status_code, "headers": headers, "body": body})
        raise ModelAdapterError(
            f"{label} returned {response.status_code}: {body}",
            status_code=response.status_code,
            headers=headers,
        )
    last_response_headers.set(headers)
    try:
        data = response.json()
    except ValueError as exc:
        raise ModelAdapterError(f"{label} returned invalid JSON") from exc
    if not isinstance(data, dict):
        raise ModelAdapterError(f"{label} returned an unexpected payload")
    return data


def _usage(data: dict, protocol: str) -> dict[str, int]:
    raw = data.get("usage") or data.get("usageMetadata") or {}
    if protocol == "anthropic":
        return {
            "prompt_tokens": int(raw.get("input_tokens", 0)),
            "completion_tokens": int(raw.get("output_tokens", 0)),
        }
    if protocol == "gemini":
        return {
            "prompt_tokens": int(raw.get("promptTokenCount", 0)),
            "completion_tokens": int(raw.get("candidatesTokenCount", 0)),
        }
    return {
        "prompt_tokens": int(raw.get("prompt_tokens", raw.get("promptTokens", 0))),
        "completion_tokens": int(raw.get("completion_tokens", raw.get("completionTokens", 0))),
    }


class OpenAICompatibleAdapter(ModelAdapter):
    """Chat Completions adapter for NVIDIA NIM and every OpenAI-compatible provider."""

    protocol = "openai"

    def __init__(self, row: Any, model: str, settings: Settings, requires_key: bool = True):
        require_key(row, settings, requires_key)
        self.row = row
        self.provider = str(_value(row, "provider", "custom"))
        self.display_name = str(_value(row, "display_name", self.provider))
        self.model = model
        self.base_url = str(_value(row, "base_url", "") or "").rstrip("/")
        if not self.base_url:
            raise ModelAdapterError(f"{self.display_name} needs a base URL from Admin → Models")
        self.config = _value(row, "config", {}) or {}
        self.headers = provider_headers(row, settings, "openai")
        self.timeout = settings.llm_timeout_seconds

    def _url(self, suffix: str) -> str:
        url = f"{self.base_url}{suffix}"
        version = self.config.get("api_version") if isinstance(self.config, dict) else None
        if version:
            separator = "&" if "?" in url else "?"
            url += separator + urlencode({"api-version": str(version)})
        return url

    def _payload(
        self,
        messages,
        tools=None,
        model=None,
        stream=False,
        thinking_level=None,
    ) -> dict:
        selected_model = model or self.model
        payload: dict[str, Any] = {
            "model": selected_model,
            "messages": messages,
            "temperature": 0.3,
            "max_tokens": 2048,
            "stream": stream,
        }
        if stream:
            payload["stream_options"] = {"include_usage": True}
        if tools:
            payload["tools"] = tools
            payload["tool_choice"] = "auto"
        if thinking_level and self.provider == "openai" and any(
            tag in selected_model.lower() for tag in ("o1", "o3", "o4", "gpt-5")
        ):
            from ..services.thinking import OPENAI_REASONING_EFFORT

            effort = OPENAI_REASONING_EFFORT.get(thinking_level)
            if effort:
                payload["reasoning_effort"] = effort
        return payload

    async def complete(self, messages, tools=None, model=None, thinking_level=None) -> Completion:
        data = await _post_json(
            self._url("/chat/completions"), self.headers,
            self._payload(messages, tools, model, thinking_level=thinking_level),
            self.timeout, self.display_name,
        )
        choice = (data.get("choices") or [{}])[0]
        message = choice.get("message", {})
        return Completion(
            content=message.get("content") or "",
            tool_calls=message.get("tool_calls") or [],
            usage=_usage(data, "openai"),
            model=data.get("model") or model or self.model,
        )

    async def stream_events(
        self,
        messages: list[dict[str, Any]],
        tools: list[dict[str, Any]] | None = None,
        model: str | None = None,
        thinking_level: str | None = None,
    ) -> AsyncIterator[StreamEvent]:
        try:
            async with (
                httpx.AsyncClient(timeout=self.timeout, follow_redirects=False) as client,
                client.stream(
                    "POST",
                    self._url("/chat/completions"),
                    headers=self.headers,
                    json=self._payload(
                        messages,
                        tools=tools,
                        model=model,
                        stream=True,
                        thinking_level=thinking_level,
                    ),
                ) as response,
            ):
                if response.status_code >= 400:
                    body = _redact((await response.aread()).decode("utf-8", "replace"))
                    headers = dict(response.headers)
                    last_error_info.set({"status": response.status_code, "headers": headers, "body": body})
                    raise ModelAdapterError(
                        f"{self.display_name} stream returned {response.status_code}: {body}",
                        status_code=response.status_code,
                        headers=headers,
                    )
                last_response_headers.set(dict(response.headers))
                async for line in response.aiter_lines():
                    if not line.startswith("data:"):
                        continue
                    chunk = line[5:].strip()
                    if chunk == "[DONE]":
                        break
                    try:
                        data = json.loads(chunk)
                    except json.JSONDecodeError:
                        continue
                    choices = data.get("choices") or []
                    choice = choices[0] if choices else {}
                    delta = choice.get("delta") or {}
                    usage = _usage(data, "openai") if data.get("usage") else None
                    content = str(delta.get("content") or "")
                    tool_calls = delta.get("tool_calls") if isinstance(delta.get("tool_calls"), list) else []
                    finish_reason = choice.get("finish_reason")
                    if content or tool_calls or finish_reason or usage is not None:
                        yield StreamEvent(
                            content=content,
                            tool_call_deltas=tool_calls,
                            finish_reason=finish_reason,
                            usage=usage,
                            model=str(data.get("model") or model or self.model),
                        )
        except httpx.HTTPError as exc:
            raise ModelAdapterError(f"{self.display_name} stream failed: {exc.__class__.__name__}") from exc

    async def stream(
        self,
        messages,
        tools=None,
        model=None,
        thinking_level=None,
    ) -> AsyncIterator[str]:
        async for event in self.stream_events(
            messages, tools=tools, model=model, thinking_level=thinking_level
        ):
            if event.content:
                yield event.content


class AnthropicAdapter(ModelAdapter):
    protocol = "anthropic"

    def __init__(self, row: Any, model: str, settings: Settings, requires_key: bool = True):
        require_key(row, settings, requires_key)
        self.row = row
        self.provider = str(_value(row, "provider", "anthropic"))
        self.display_name = str(_value(row, "display_name", "Anthropic"))
        self.model = model
        self.base_url = str(_value(row, "base_url", "") or "").rstrip("/")
        self.headers = provider_headers(row, settings, "anthropic")
        self.timeout = settings.llm_timeout_seconds

    def _messages(self, messages: list[dict[str, Any]]) -> tuple[str, list[dict]]:
        system: list[str] = []
        converted: list[dict] = []
        for message in messages:
            role = message.get("role")
            content = message.get("content") or ""
            if role == "system":
                system.append(str(content))
            elif role == "tool":
                converted.append({
                    "role": "user",
                    "content": [{
                        "type": "tool_result",
                        "tool_use_id": message.get("tool_call_id", ""),
                        "content": str(content)[:50_000],
                    }],
                })
            elif role == "assistant":
                blocks: list[dict] = []
                if content:
                    blocks.append({"type": "text", "text": str(content)})
                for call in message.get("tool_calls") or []:
                    function = call.get("function", {})
                    try:
                        arguments = json.loads(function.get("arguments") or "{}")
                    except json.JSONDecodeError:
                        arguments = {}
                    blocks.append({
                        "type": "tool_use", "id": call.get("id") or _call_id(),
                        "name": function.get("name", ""), "input": arguments,
                    })
                converted.append({"role": "assistant", "content": blocks})
            else:
                converted.append({"role": role, "content": str(content)})
        return "\n\n".join(system), converted

    @staticmethod
    def _tools(tools: list[dict] | None) -> list[dict]:
        result = []
        for tool in tools or []:
            function = tool.get("function", tool)
            result.append({
                "name": function.get("name", ""),
                "description": function.get("description", ""),
                "input_schema": function.get("parameters") or {"type": "object", "properties": {}},
            })
        return result

    def _payload(self, messages, tools=None, stream=False) -> dict:
        system, converted = self._messages(messages)
        payload: dict[str, Any] = {"model": self.model, "max_tokens": 2048, "messages": converted}
        if system:
            payload["system"] = system
        if tools:
            payload["tools"] = self._tools(tools)
        if stream:
            payload["stream"] = True
        return payload

    async def complete(self, messages, tools=None, model=None) -> Completion:
        data = await _post_json(
            f"{self.base_url}/messages", self.headers,
            self._payload(messages, tools), self.timeout, self.display_name,
        )
        blocks = data.get("content") or []
        text = "".join(str(block.get("text", "")) for block in blocks if block.get("type") == "text")
        calls = [
            {
                "id": block.get("id") or _call_id(),
                "type": "function",
                "function": {"name": block.get("name", ""),
                             "arguments": json.dumps(block.get("input") or {})},
            }
            for block in blocks if block.get("type") == "tool_use"
        ]
        return Completion(
            content=text, tool_calls=calls, usage=_usage(data, "anthropic"),
            model=data.get("model") or model or self.model,
        )

    async def stream(self, messages, model=None) -> AsyncIterator[str]:
        try:
            async with (
                httpx.AsyncClient(timeout=self.timeout, follow_redirects=False) as client,
                client.stream(
                    "POST", f"{self.base_url}/messages", headers=self.headers,
                    json=self._payload(messages, stream=True),
                ) as response,
            ):
                if response.status_code >= 400:
                    body = _redact((await response.aread()).decode("utf-8", "replace"))
                    headers = dict(response.headers)
                    last_error_info.set({"status": response.status_code, "headers": headers, "body": body})
                    raise ModelAdapterError(
                        f"{self.display_name} stream returned {response.status_code}: {body}",
                        status_code=response.status_code,
                        headers=headers,
                    )
                last_response_headers.set(dict(response.headers))
                async for line in response.aiter_lines():
                    if not line.startswith("data:"):
                        continue
                    try:
                        event = json.loads(line[5:].strip())
                    except json.JSONDecodeError:
                        continue
                    delta = event.get("delta") or {}
                    if event.get("type") == "content_block_delta" and delta.get("text"):
                        yield delta["text"]
        except httpx.HTTPError as exc:
            raise ModelAdapterError(f"{self.display_name} stream failed: {exc.__class__.__name__}") from exc


class GeminiAdapter(ModelAdapter):
    protocol = "gemini"

    def __init__(self, row: Any, model: str, settings: Settings, requires_key: bool = True):
        require_key(row, settings, requires_key)
        self.row = row
        self.provider = str(_value(row, "provider", "google"))
        self.display_name = str(_value(row, "display_name", "Google Gemini"))
        self.model = model.removeprefix("models/")
        self.base_url = str(_value(row, "base_url", "") or "").rstrip("/")
        if not self.base_url:
            raise ModelAdapterError(f"{self.display_name} needs a base URL from Admin → Models")
        self.headers = provider_headers(row, settings, "gemini")
        self.timeout = settings.llm_timeout_seconds

    @staticmethod
    def _parts(content: Any) -> list[dict]:
        return [{"text": str(content)}] if content else []

    def _contents(self, messages: list[dict[str, Any]]) -> tuple[str, list[dict]]:
        system: list[str] = []
        contents: list[dict] = []
        for message in messages:
            role = message.get("role")
            content = message.get("content") or ""
            if role == "system":
                system.append(str(content))
            elif role == "tool":
                contents.append({
                    "role": "user",
                    "parts": [{
                        "functionResponse": {
                            "name": str(message.get("name") or "tool"),
                            "response": {"result": str(content)[:50_000]},
                        }
                    }],
                })
            elif role == "assistant":
                parts = self._parts(content)
                for call in message.get("tool_calls") or []:
                    function = call.get("function", {})
                    try:
                        arguments = json.loads(function.get("arguments") or "{}")
                    except json.JSONDecodeError:
                        arguments = {}
                    parts.append({
                        "functionCall": {"name": function.get("name", ""), "args": arguments}
                    })
                contents.append({"role": "model", "parts": parts})
            else:
                contents.append({"role": "user", "parts": self._parts(content)})
        return "\n\n".join(system), contents

    def _payload(self, messages, tools=None) -> dict:
        system, contents = self._contents(messages)
        payload: dict[str, Any] = {
            "contents": contents,
            "generationConfig": {"temperature": 0.3, "maxOutputTokens": 2048},
        }
        if system:
            payload["systemInstruction"] = {"parts": [{"text": system}]}
        declarations = []
        for tool in tools or []:
            function = tool.get("function", tool)
            declarations.append({
                "name": function.get("name", ""),
                "description": function.get("description", ""),
                "parameters": function.get("parameters") or {"type": "OBJECT", "properties": {}},
            })
        if declarations:
            payload["tools"] = [{"functionDeclarations": declarations}]
        return payload

    async def complete(self, messages, tools=None, model=None) -> Completion:
        data = await _post_json(
            f"{self.base_url}/models/{self.model}:generateContent", self.headers,
            self._payload(messages, tools), self.timeout, self.display_name,
        )
        candidate = (data.get("candidates") or [{}])[0]
        parts = ((candidate.get("content") or {}).get("parts") or [])
        text = "".join(str(part.get("text", "")) for part in parts if part.get("text"))
        calls = [
            {
                "id": _call_id(),
                "type": "function",
                "function": {
                    "name": (part.get("functionCall") or {}).get("name", ""),
                    "arguments": json.dumps((part.get("functionCall") or {}).get("args") or {}),
                },
            }
            for part in parts if part.get("functionCall")
        ]
        return Completion(
            content=text, tool_calls=calls, usage=_usage(data, "gemini"),
            model=model or self.model,
        )

    async def stream(self, messages, model=None) -> AsyncIterator[str]:
        completion = await self.complete(messages, model=model)
        if completion.content:
            yield completion.content


def build_adapter(row: Any, model: str, settings: Settings, requires_key: bool = True) -> ModelAdapter:
    protocol = str(_value(row, "protocol", "openai"))
    if protocol == "anthropic":
        return AnthropicAdapter(row, model, settings, requires_key)
    if protocol == "gemini":
        return GeminiAdapter(row, model, settings, requires_key)
    return OpenAICompatibleAdapter(row, model, settings, requires_key)


async def fetch_remote_models(row: Any, settings: Settings) -> list[str]:
    """Read /models from the configured provider. Manual entries are still allowed."""
    protocol = str(_value(row, "protocol", "openai"))
    requires_key = bool(_value(row, "requires_key", True))
    require_key(row, settings, requires_key)
    base_url = str(_value(row, "base_url", "") or "").rstrip("/")
    if not base_url:
        raise ModelAdapterError("A base URL is required before model discovery")
    headers = provider_headers(row, settings, protocol)
    try:
        async with httpx.AsyncClient(timeout=settings.llm_timeout_seconds, follow_redirects=False) as client:
            response = await client.get(f"{base_url}/models", headers=headers)
    except httpx.HTTPError as exc:
        raise ModelAdapterError(f"Model discovery failed: {exc.__class__.__name__}") from exc
    if response.status_code >= 400:
        raise ModelAdapterError(
            f"Model discovery returned {response.status_code}: {_redact(response.text)}"
        )
    try:
        data = response.json()
    except ValueError as exc:
        raise ModelAdapterError("Model discovery returned invalid JSON") from exc

    models: list[str] = []
    if protocol == "gemini":
        for item in data.get("models") or []:
            name = str(item.get("name", ""))
            name = name.removeprefix("models/")
            if name:
                models.append(name)
    else:
        for item in data.get("data") or []:
            name = item.get("id") or item.get("name")
            if name:
                models.append(str(name))
    return list(dict.fromkeys(models))
