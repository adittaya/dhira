"""Local OpenAI-compatible inference gateway for the Antigravity agent."""
from __future__ import annotations

import json
import time
from collections import deque
from typing import Any
from uuid import uuid4

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse, StreamingResponse
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapterError, _redact, last_error_info, last_response_headers
from ..config import Settings, get_settings
from ..db import get_db
from ..errors import ApiError
from ..providers import get_model_adapter
from ..services.model_management import build_runtime_adapter, runtime_model
from ..services.model_selection import decode_gateway_model
from ..services.request_budget import (
    fit_gateway_request,
    get_budget_state,
    parse_tpm_error,
    record_rate_headers,
    record_tpm_limit,
    record_usage,
)
from ..services.thinking import thinking_directive

router = APIRouter(prefix="/api/v1/inference/gateway", tags=["inference"])

_LOCAL_HOSTS = frozenset({"127.0.0.1", "::1", "localhost", "testclient"})

# Ring buffer of the last N gateway requests: role + content size per message,
# plus tool-schema size. Exposed via /admin/observability to diagnose prompt
# bloat (e.g. continuation requests growing per tool round).
gateway_trace: deque[dict[str, Any]] = deque(maxlen=20)


def _trace_request(payload: dict[str, Any]) -> dict[str, Any] | None:
    messages = payload.get("messages") or []
    tools = payload.get("tools") or []
    traced: list[dict[str, Any]] = []
    for m in messages:
        if not isinstance(m, dict):
            continue
        entry: dict[str, Any] = {
            "role": m.get("role"),
            "chars": len(m.get("content") or ""),
        }
        calls = m.get("tool_calls")
        if isinstance(calls, list):
            entry["tool_calls"] = len(calls)
            entry["tool_names"] = [
                str((c.get("function") or {}).get("name") or c.get("name") or "?")[:80]
                for c in calls if isinstance(c, dict)
            ]
            entry["tool_call_args_chars"] = sum(
                len(json.dumps(c.get("function", {}).get("arguments") or ""))
                for c in calls if isinstance(c, dict)
            )
        if m.get("role") == "tool":
            entry["snippet"] = _redact(str(m.get("content") or ""))[:220]
        traced.append(entry)
    tool_sizes = sorted(
        ((len(json.dumps(t)), str((t or {}).get("name") or (t or {}).get("function", {}).get("name") or "?"))
         for t in tools if isinstance(t, dict)),
        reverse=True,
    )
    entry = {
        "ts": int(time.time()),
        "messages": traced,
        "n_messages": len(messages),
        "n_tools": len(tools),
        "tools_chars": sum(sz for sz, _ in tool_sizes),
        "largest_tools": [{"name": name[:48], "chars": sz} for sz, name in tool_sizes[:6]],
        "body_chars": len(json.dumps(payload)),
    }
    gateway_trace.append(entry)
    return entry


def is_local_host(host: str | None) -> bool:
    return (host or "").lower() in _LOCAL_HOSTS


def new_completion_id() -> str:
    return f"chatcmpl-{uuid4().hex[:16]}"


def _local(request: Request, settings: Settings) -> None:
    if is_local_host(request.client.host if request.client else None):
        return
    if settings.environment == "development" and settings.dev_auth_enabled:
        return
    raise ApiError(403, "forbidden", "Inference gateway is local-only")


def _payload(request: dict[str, Any], settings: Settings) -> dict[str, Any]:
    messages = request.get("messages")
    if not isinstance(messages, list) or not messages:
        raise ApiError(400, "invalid_request", "messages must be a non-empty array")
    clean_messages: list[dict[str, Any]] = []
    for message in messages:
        if not isinstance(message, dict):
            raise ApiError(400, "invalid_request", "Each message must be an object")
        clean_messages.append({
            "role": str(message.get("role") or "user"),
            "content": str(message.get("content") or ""),
            **({"tool_calls": message["tool_calls"]} if isinstance(message.get("tool_calls"), list) else {}),
            **({"name": message["name"]} if isinstance(message.get("name"), str) else {}),
            # Tool-result messages MUST carry tool_call_id or the provider rejects
            # the request (400 "missing field tool_call_id") — preserve it verbatim.
            **({"tool_call_id": message["tool_call_id"]} if message.get("tool_call_id") is not None else {}),
        })
    tools = request.get("tools")
    if tools is not None and not isinstance(tools, list):
        raise ApiError(400, "invalid_request", "tools must be an array")
    clean_tools = [tool for tool in (tools or []) if isinstance(tool, dict)]
    model, provider, selected_model, thinking_level = decode_gateway_model(
        str(request.get("model") or settings.gateway_model)
    )
    directive = thinking_directive(thinking_level)
    if directive and not any(
        message["role"] == "system" and directive in str(message["content"])
        for message in clean_messages
    ):
        clean_messages.insert(0, {"role": "system", "content": directive})
    return {
        "messages": clean_messages,
        "tools": clean_tools or None,
        "model": model,
        "provider": provider,
        "selected_model": selected_model,
        "thinking_level": thinking_level,
        "stream": bool(request.get("stream")),
    }


def _budget_identity(db: Session, settings: Settings, adapter: Any) -> tuple[str, str]:
    provider = str(getattr(adapter, "provider", "") or "")
    model = str(getattr(adapter, "model", "") or "")
    if provider and provider != "base":
        return provider, model
    try:
        row, selected_model = runtime_model(db, settings)
        provider = str(
            row.get("provider", "") if isinstance(row, dict)
            else getattr(row, "provider", "")
        )
        return provider, selected_model
    except Exception:  # noqa: BLE001
        return provider or "unknown", model or settings.gateway_model


@router.post("/chat/completions")
@router.post("/v1/chat/completions", include_in_schema=False)
async def chat_completions(
    request: Request,
    payload: dict[str, Any],
    settings: Settings = Depends(get_settings),
    db: Session = Depends(get_db),
):
    _local(request, settings)
    parsed = _payload(payload, settings)
    trace_entry = _trace_request(parsed)
    if parsed["provider"] and parsed["selected_model"]:
        adapter = build_runtime_adapter(
            db, settings, provider=parsed["provider"], model=parsed["selected_model"]
        )
    else:
        adapter = get_model_adapter(db, settings)
    provider, model = _budget_identity(db, settings, adapter)
    state = get_budget_state(db, provider, model)
    chars_per_token = float(state.get("chars_per_token") or 4.5)

    async def _call(current: dict[str, Any]):
        thinking_level = current.get("thinking_level")
        if thinking_level is not None:
            completion = await adapter.complete(
                current["messages"], current["tools"], thinking_level=thinking_level
            )
        else:
            completion = await adapter.complete(current["messages"], current["tools"])
        if trace_entry is not None:
            trace_entry["model"] = completion.model
            trace_entry["prompt_tokens"] = int(completion.usage.get("prompt_tokens", 0))
            trace_entry["completion_tokens"] = int(completion.usage.get("completion_tokens", 0))
        headers = last_response_headers.get()
        if headers:
            record_rate_headers(db, provider, model, headers)
        if int(completion.usage.get("prompt_tokens", 0)) > 0:
            record_usage(
                db, provider, model,
                prompt_tokens=int(completion.usage.get("prompt_tokens", 0)),
                completion_tokens=int(completion.usage.get("completion_tokens", 0)),
                estimated_chars=len(json.dumps(current)),
            )
        return completion

    def _record_stream_stats(
        current: dict[str, Any],
        stream_model: str,
        usage: dict[str, int],
    ) -> None:
        prompt_tokens = int(usage.get("prompt_tokens", 0))
        completion_tokens = int(usage.get("completion_tokens", 0))
        if trace_entry is not None:
            trace_entry["model"] = stream_model
            trace_entry["prompt_tokens"] = prompt_tokens
            trace_entry["completion_tokens"] = completion_tokens
        headers = last_response_headers.get()
        if headers:
            record_rate_headers(db, provider, model, headers)
        if prompt_tokens > 0:
            record_usage(
                db, provider, model,
                prompt_tokens=prompt_tokens,
                completion_tokens=completion_tokens,
                estimated_chars=len(json.dumps(current)),
            )

    def _stream_source(current: dict[str, Any]):
        thinking_level = current.get("thinking_level")
        if thinking_level is not None:
            return adapter.stream_events(
                current["messages"], current["tools"], thinking_level=thinking_level
            )
        return adapter.stream_events(current["messages"], current["tools"])

    async def _start_upstream_stream(current: dict[str, Any]):
        iterator = _stream_source(current).__aiter__()
        try:
            first_event = await iterator.__anext__()
        except StopAsyncIteration:
            return iterator, None
        return iterator, first_event

    if parsed["stream"] and hasattr(adapter, "stream_events"):
        active_req = parsed
        try:
            try:
                iterator, first_event = await _start_upstream_stream(active_req)
            except ModelAdapterError as exc:
                info = last_error_info.get() or {}
                status = exc.status_code or info.get("status") or 0
                err = parse_tpm_error(f"{exc} {info.get('body', '')}", status)
                if err is None or not err.is_size or not err.limit:
                    raise
                record_tpm_limit(
                    db, provider, model, err.limit,
                    limit_type=err.limit_type, source="error_413",
                )
                active_req = fit_gateway_request(parsed, err.limit, chars_per_token=chars_per_token)
                trace_entry = _trace_request(active_req)
                iterator, first_event = await _start_upstream_stream(active_req)
        except ModelAdapterError as exc:
            raise ApiError(502, "model_unavailable", _redact(str(exc))) from exc

        completion_id = new_completion_id()
        created = int(time.time())

        async def upstream_events():
            stream_model = model or settings.gateway_model
            saw_role = False
            saw_tool_calls = False
            finish_reason: str | None = None
            usage: dict[str, int] = {"prompt_tokens": 0, "completion_tokens": 0}

            def chunk(delta: dict[str, Any], reason: str | None = None, mdl: str | None = None) -> str:
                return "data: " + json.dumps({
                    "id": completion_id,
                    "object": "chat.completion.chunk",
                    "created": created,
                    "model": mdl or stream_model,
                    "choices": [{"index": 0, "delta": delta, "finish_reason": reason}],
                }) + "\n\n"

            def handle_event(ev):
                nonlocal stream_model, saw_role, saw_tool_calls, finish_reason, usage
                out: list[str] = []
                if ev.model:
                    stream_model = ev.model
                if ev.usage is not None:
                    usage = ev.usage
                delta: dict[str, Any] = {}
                if ev.content:
                    if not saw_role:
                        delta["role"] = "assistant"
                        saw_role = True
                    delta["content"] = ev.content
                if ev.tool_call_deltas:
                    if not saw_role:
                        delta["role"] = "assistant"
                        saw_role = True
                    saw_tool_calls = True
                    delta["tool_calls"] = ev.tool_call_deltas
                if ev.finish_reason:
                    finish_reason = ev.finish_reason
                if delta or ev.finish_reason:
                    out.append(chunk(delta, ev.finish_reason, stream_model))
                return out

            try:
                if first_event is not None:
                    for line in handle_event(first_event):
                        yield line
                async for ev in iterator:
                    for line in handle_event(ev):
                        yield line
            except ModelAdapterError as exc:
                _record_stream_stats(active_req, stream_model, usage)
                yield "data: " + json.dumps({
                    "error": {"code": "model_unavailable", "message": _redact(str(exc))}
                }) + "\n\n"
                yield "data: [DONE]\n\n"
                return

            if finish_reason is None:
                final_reason = "tool_calls" if saw_tool_calls else "stop"
                yield chunk({}, final_reason, stream_model)
            _record_stream_stats(active_req, stream_model, usage)
            prompt_tokens = int(usage.get("prompt_tokens", 0))
            completion_tokens = int(usage.get("completion_tokens", 0))
            yield "data: " + json.dumps({
                "id": completion_id,
                "object": "chat.completion.chunk",
                "created": created,
                "model": stream_model,
                "choices": [],
                "usage": {
                    "prompt_tokens": prompt_tokens,
                    "completion_tokens": completion_tokens,
                    "total_tokens": prompt_tokens + completion_tokens,
                },
            }) + "\n\n"
            yield "data: [DONE]\n\n"

        return StreamingResponse(
            upstream_events(),
            media_type="text/event-stream",
            headers={"Cache-Control": "no-cache"},
        )

    try:
        try:
            completion = await _call(parsed)
        except ModelAdapterError as exc:
            info = last_error_info.get() or {}
            status = exc.status_code or info.get("status") or 0
            err = parse_tpm_error(f"{exc} {info.get('body', '')}", status)
            if err is None or not err.is_size or not err.limit:
                raise
            record_tpm_limit(
                db, provider, model, err.limit,
                limit_type=err.limit_type, source="error_413",
            )
            fitted = fit_gateway_request(parsed, err.limit, chars_per_token=chars_per_token)
            trace_entry = _trace_request(fitted)
            completion = await _call(fitted)
    except ModelAdapterError as exc:
        raise ApiError(502, "model_unavailable", _redact(str(exc))) from exc

    completion_id = new_completion_id()
    created = int(time.time())
    finish_reason = "tool_calls" if completion.tool_calls else "stop"
    message: dict[str, Any] = {
        "role": "assistant",
        "content": completion.content or None,
    }
    if completion.tool_calls:
        message["tool_calls"] = completion.tool_calls
    body = {
        "id": completion_id,
        "object": "chat.completion",
        "created": created,
        "model": completion.model,
        "choices": [{"index": 0, "message": message, "finish_reason": finish_reason}],
        "usage": {
            "prompt_tokens": int(completion.usage.get("prompt_tokens", 0)),
            "completion_tokens": int(completion.usage.get("completion_tokens", 0)),
            "total_tokens": int(completion.usage.get("prompt_tokens", 0))
            + int(completion.usage.get("completion_tokens", 0)),
        },
    }
    if not parsed["stream"]:
        return JSONResponse(body)

    async def events():
        def chunk(delta: dict[str, Any], reason: str | None = None) -> str:
            return "data: " + json.dumps({
                "id": completion_id,
                "object": "chat.completion.chunk",
                "created": created,
                "model": completion.model,
                "choices": [{"index": 0, "delta": delta, "finish_reason": reason}],
            }) + "\n\n"

        if completion.content:
            yield chunk({"role": "assistant", "content": completion.content})
        if completion.tool_calls:
            deltas = []
            for index, call in enumerate(completion.tool_calls):
                function = call.get("function", {})
                deltas.append({
                    "index": index,
                    "id": call.get("id"),
                    "type": "function",
                    "function": {"name": function.get("name", ""), "arguments": function.get("arguments", "{}")},
                })
            yield chunk({"tool_calls": deltas})
        yield chunk({}, finish_reason)
        # OpenAI streaming convention: a final chunk carrying usage (empty choices)
        # so the agent/harness can record token counts for streamed turns.
        yield "data: " + json.dumps({
            "id": completion_id,
            "object": "chat.completion.chunk",
            "created": created,
            "model": completion.model,
            "choices": [],
            "usage": {
                "prompt_tokens": int(completion.usage.get("prompt_tokens", 0)),
                "completion_tokens": int(completion.usage.get("completion_tokens", 0)),
                "total_tokens": int(completion.usage.get("prompt_tokens", 0))
                + int(completion.usage.get("completion_tokens", 0)),
            },
        }) + "\n\n"
        yield "data: [DONE]\n\n"

    return StreamingResponse(events(), media_type="text/event-stream", headers={"Cache-Control": "no-cache"})
