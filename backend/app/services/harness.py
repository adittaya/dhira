"""Agent harness abstraction with Antigravity as the primary implementation."""
from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import re
from typing import Any, Protocol

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import Completion, ModelAdapter, _redact, last_error_info
from ..adapters.mcp import SsrfBlocked, validate_endpoint
from ..adapters.storage import get_storage
from ..config import Settings
from ..models import (
    AgentRun,
    Approval,
    ManagedMcpServer,
    ManagedMcpTool,
    Message,
    SandboxRuntime,
    ToolCall,
    new_id,
    utcnow,
)
from ..security import decrypt_secret, redact, redact_tool_payload
from . import active_runs, antigravity_storage
from .antigravity_native import RateLimitStepError, consume_native_steps
from .antigravity_sessions import config_session_args, resolve_session, resume_payload, sync_session
from .managed_mcp import sandbox_server_name
from .mentions import mention_gate, mentioned_skill_ids
from .model_management import runtime_model
from .model_selection import encode_gateway_model, latest_selection
from .platform_settings import get_json
from .request_budget import (
    FULL,
    MINIMAL,
    TIER_CONFIG,
    TpmError,
    backoff_seconds,
    choose_tier,
    estimate_request_tokens,
    get_budget_state,
    lower_tier,
    parse_tpm_error,
    payload_chars_for_tier,
    record_budget_failure,
    record_rate_headers,
    record_tpm_limit,
    record_usage,
)
from .run_events import emit_committed_run_event, emit_run_event
from .runtime import (
    SYSTEM_POLICY,
    RunOutcome,
    _finish_with_events,
    _persist_model_usage,
    compact_system_prompt,
    model_messages,
    resume_turn,
    run_turn,
    system_prompt,
)
from .sandbox_pool import heartbeat_runtime, release_runtime, select_runtimes_for_job
from .tool_catalog import category_for_provider
from .tools import ToolSpec, _mcp_category_allowed, execute_tool, sanitize_json_schema

log = logging.getLogger(__name__)

SANDBOX_PROVIDERS = ("google_colab", "google_drive")
_MAX_BUDGET_ATTEMPTS = 4
_SAFE_RETRY_TOOLS = frozenset({
    "builtin:respond_blocks", "builtin:current_time", "builtin:list_agents",
    "builtin:list_sandboxes", "builtin:list_skills", "builtin:list_scheduled_tasks",
    "builtin:search_knowledge", "builtin:read_uploaded_file",
})


def _parse_managed_ref(ref: str) -> tuple[str, str, str] | None:
    """Parse 'managed:{provider}:{server_id}:{tool_name}' into its parts."""
    if not ref.startswith("managed:"):
        return None
    parts = ref.split(":", 3)
    if len(parts) != 4:
        return None
    return parts[1], parts[2], parts[3]


class AgentHarness(Protocol):
    name: str

    async def run(
        self,
        db: Session,
        run: AgentRun,
        specs: list[ToolSpec],
        adapter: ModelAdapter,
        settings: Settings,
    ) -> RunOutcome: ...

    async def resume(
        self,
        db: Session,
        run: AgentRun,
        approved: bool,
        approval: Approval,
        specs: list[ToolSpec],
        adapter: ModelAdapter,
        settings: Settings,
    ) -> RunOutcome: ...


class InProcessHarness:
    name = "inprocess"

    async def run(self, db, run, specs, adapter, settings) -> RunOutcome:
        return await run_turn(db, run, specs, adapter, settings)

    async def resume(self, db, run, approved, approval, specs, adapter, settings) -> RunOutcome:
        return await resume_turn(db, run, approved, approval, specs, adapter, settings)


class AntigravityHarness:
    """Runs turns through Google Antigravity SDK using replaceable tool/provider seams."""

    name = "antigravity"

    @staticmethod
    def _sdk() -> dict[str, Any]:
        from google.antigravity import (
            Agent,
            BuiltinTools,
            CapabilitiesConfig,
            GeminiAPIEndpoint,
            GeminiModelOptions,
            LocalAgentConfig,
            LocalOpenAIAgentConfig,
            ModelTarget,
            ThinkingLevel,
            hooks,
            types,
        )
        from google.antigravity.tools.tool_runner import ToolWithSchema

        return {
            "Agent": Agent,
            "BuiltinTools": BuiltinTools,
            "CapabilitiesConfig": CapabilitiesConfig,
            "GeminiAPIEndpoint": GeminiAPIEndpoint,
            "GeminiModelOptions": GeminiModelOptions,
            "LocalAgentConfig": LocalAgentConfig,
            "LocalOpenAIAgentConfig": LocalOpenAIAgentConfig,
            "ModelTarget": ModelTarget,
            "ThinkingLevel": ThinkingLevel,
            "ToolWithSchema": ToolWithSchema,
            "hooks": hooks,
            "types": types,
        }

    @staticmethod
    def _is_compact(settings: Settings, prompt: str, tools: list[Any], payload_chars: int) -> bool:
        builtin_overhead = 30_000 if settings.antigravity_enable_subagents else 10_000
        estimated_chars = (
            len(prompt)
            + payload_chars
            + sum(len(json.dumps(tool.input_schema or {})) for tool in tools)
            + builtin_overhead
        )
        return estimated_chars > settings.antigravity_compact_payload_chars

    @staticmethod
    def _native_mcp_servers(sdk, settings: Settings, db: Session,
                            user_message: str | None = None, compact: bool = False,
                            tier: str | None = None,
                            mentioned_server_ids: set[str] | None = None,
                            mentioned_categories: set[str] | None = None) -> list[Any]:
        """Build native MCP server configs for admin-configured Colab+Drive pairs.

        Only includes sessions where both providers are active and have endpoints.
        Each server gets an McpStreamableHttpServer config with auth headers and
        the enabled tool list from the database.
        """
        if not settings.antigravity_native_mcp:
            return []
        rows = db.scalars(
            select(ManagedMcpServer).where(
                ManagedMcpServer.provider.in_(SANDBOX_PROVIDERS),
                ManagedMcpServer.status == "active",
                ManagedMcpServer.endpoint != "",
            )
        ).all()
        by_session: dict[str, dict[str, ManagedMcpServer]] = {}
        for row in rows:
            by_session.setdefault(row.session_key, {})[row.provider] = row
        configs = []
        for pair in by_session.values():
            if not all(p in pair for p in SANDBOX_PROVIDERS):
                continue
            for provider in SANDBOX_PROVIDERS:
                server = pair[provider]
                if (
                    server.id not in (mentioned_server_ids or set())
                    and not _mcp_category_allowed(
                        category_for_provider(provider), user_message, mentioned_categories
                    )
                ):
                    continue
                try:
                    endpoint = validate_endpoint(server.endpoint, settings)
                except SsrfBlocked:
                    log.warning("Skipping native MCP server %s: endpoint blocked by SSRF policy", server.id)
                    continue
                tools = db.scalars(
                    select(ManagedMcpTool).where(
                        ManagedMcpTool.server_id == server.id,
                        ManagedMcpTool.enabled.is_(True),
                    )
                ).all()
                if not tools:
                    continue
                headers = {"MCP-Protocol-Version": settings.mcp_target_spec_version}
                if server.encrypted_auth_ref:
                    try:
                        token = decrypt_secret(server.encrypted_auth_ref)
                        if token:
                            headers["Authorization"] = f"Bearer {token}"
                    except Exception:  # noqa: BLE001 - decryption failure is non-fatal
                        log.warning("Could not decrypt auth for native MCP server %s", server.id)
                cfg = TIER_CONFIG[tier or (MINIMAL if compact else FULL)]
                enabled_tools = [t.name for t in tools[:cfg.mcp_tools_per_server]]
                configs.append(sdk["types"].McpStreamableHttpServer(
                    name=sandbox_server_name(provider, server.id),
                    url=endpoint,
                    headers=headers,
                    timeout=int(settings.mcp_connect_timeout_seconds),
                    enabled_tools=enabled_tools,
                    force_all_tools_eager=cfg.eager_mcp,
                ))
        return configs

    @staticmethod
    def _native_server_ids(settings: Settings, db: Session,
                           user_message: str | None = None,
                           mentioned_server_ids: set[str] | None = None,
                           mentioned_categories: set[str] | None = None) -> set[str]:
        """Return the set of server ids that have native MCP configs."""
        if not settings.antigravity_native_mcp:
            return set()
        rows = db.scalars(
            select(ManagedMcpServer).where(
                ManagedMcpServer.provider.in_(SANDBOX_PROVIDERS),
                ManagedMcpServer.status == "active",
                ManagedMcpServer.endpoint != "",
            )
        ).all()
        by_session: dict[str, set[str]] = {}
        for row in rows:
            by_session.setdefault(row.session_key, set()).add(row.provider)
        return {
            row.id for row in rows
            if all(p in by_session.get(row.session_key, set()) for p in SANDBOX_PROVIDERS)
            and (
                row.id in (mentioned_server_ids or set())
                or _mcp_category_allowed(
                    category_for_provider(row.provider), user_message, mentioned_categories
                )
            )
        }

    @staticmethod
    def _filter_native_specs(specs: list[ToolSpec], native_server_ids: set[str]) -> list[ToolSpec]:
        """Filter out sandbox ToolSpecs that are provided natively via mcp_servers."""
        if not native_server_ids:
            return specs
        result = []
        for spec in specs:
            parsed = _parse_managed_ref(spec.ref)
            if parsed and parsed[0] in SANDBOX_PROVIDERS and parsed[1] in native_server_ids:
                continue
            result.append(spec)
        return result

    async def run(self, db, run, specs, adapter, settings) -> RunOutcome:
        """Sync the tenant workspace with storage, run the turn, sync back."""
        if not settings.antigravity_native_storage:
            return await self._run_inner(db, run, specs, adapter, settings, None)
        lock = antigravity_storage.workspace_lock(run.workspace_id)
        async with lock:
            wdir = antigravity_storage.workspace_dir(settings, run.workspace_id)
            snapshot = await asyncio.to_thread(
                antigravity_storage.sync_in, get_storage(),
                settings.antigravity_storage_bucket, run.workspace_id, wdir,
            )
            try:
                return await self._run_inner(db, run, specs, adapter, settings, str(wdir))
            finally:
                try:
                    stats = await asyncio.to_thread(
                        antigravity_storage.sync_out, get_storage(),
                        settings.antigravity_storage_bucket, run.workspace_id, wdir, snapshot,
                    )
                    if stats.get("uploaded") or stats.get("deleted"):
                        log.info("workspace %s synced out: %s", run.workspace_id, stats)
                except Exception:
                    log.exception("Workspace sync-out failed for workspace %s", run.workspace_id)

    @staticmethod
    def _runtime_identity(db: Session, settings: Settings, adapter: ModelAdapter) -> tuple[str, str]:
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
            return provider or "unknown", model or AntigravityHarness._model_name(settings)

    @staticmethod
    def _safe_to_retry(state: dict[str, Any]) -> bool:
        names = state.get("tool_names") or []
        return bool(not state.get("tool_count") or set(names).issubset(_SAFE_RETRY_TOOLS))

    @staticmethod
    def _budget_error(exc: BaseException) -> TpmError | None:
        if isinstance(exc, RateLimitStepError):
            return exc.tpm_error
        info = last_error_info.get() or {}
        err = parse_tpm_error(f"{exc} {info.get('body', '')}", int(info.get("status") or 0))
        if err is None:
            err = parse_tpm_error(str(exc), 0)
        return err

    async def _run_inner(self, db, run, specs, adapter, settings, workspace_path: str | None) -> RunOutcome:
        sdk = self._sdk()
        chat, saved_conv, resuming = resolve_session(db, run, settings)
        new_conv: str | None = None

        run.status = "running"
        run.provider = "antigravity"
        run.model = self._model_name(settings)
        db.commit()
        emit_committed_run_event(db, run, "run.status", status="running")

        user_message = db.scalar(
            select(Message.content).where(
                Message.chat_id == run.chat_id, Message.role == "user"
            ).order_by(Message.created_at.desc(), Message.id.desc()).limit(1)
        ) if run.chat_id else None
        server_ids, _, categories = mention_gate(db, run.chat_id)
        native_server_ids = self._native_server_ids(
            settings, db, user_message,
            mentioned_server_ids=server_ids, mentioned_categories=categories,
        )
        sdk_specs = self._filter_native_specs(specs, native_server_ids)
        provider, model = self._runtime_identity(db, settings, adapter)
        tier, budget_state = choose_tier(db, provider, model)
        estimated = 0

        for attempt in range(1, _MAX_BUDGET_ATTEMPTS + 1):
            cfg = TIER_CONFIG[tier]
            state: dict[str, Any] = {
                "pending_approval": None, "pending_ui": None, "calls": {}, "tool_count": 0,
            }
            prompt = system_prompt(db, run) if tier == FULL else compact_system_prompt(db, run)
            messages = model_messages(db, run, prompt)
            tools = self._tools(sdk, sdk_specs, settings, state, tier=tier)
            hooks_list = self._hooks(sdk, specs, db, run, settings, state)
            inline_skills = (
                self._inline_skills(sdk, db, run, tier=tier)
                if settings.antigravity_native_skills else []
            )
            payload = resume_payload(messages) if resuming else _transcript_for_tier(
                messages, cfg,
                payload_chars_for_tier(tier, budget_state.get("tpm_limit"), settings),
            )
            native_mcp_configs = self._native_mcp_servers(
                sdk, settings, db, user_message, tier=tier,
                mentioned_server_ids=server_ids, mentioned_categories=categories,
            )
            estimated = estimate_request_tokens(
                prompt=prompt, payload_chars=len(payload), tools=tools,
                native_mcp_configs=native_mcp_configs, inline_skills=inline_skills,
                tier=tier, chars_per_token=float(budget_state.get("chars_per_token") or 4.5),
            )
            limit = budget_state.get("tpm_limit")
            if limit and estimated > int(limit * 0.9) and tier != MINIMAL:
                tier = lower_tier(tier)
                budget_state = get_budget_state(db, provider, model)
                continue
            config = self._config(
                sdk, settings, prompt, tools, hooks_list, specs, db,
                session_args=config_session_args(settings, saved_conv),
                inline_skills=inline_skills,
                workspace_path=workspace_path,
                native_mcp_configs=native_mcp_configs,
                payload_chars=len(payload),
                tier=tier,
                chat_id=run.chat_id,
            )
            usage: dict[str, Any] = {}
            try:
                async with sdk["Agent"](config) as agent:
                    if settings.antigravity_native_sessions:
                        new_conv = agent.conversation_id
                    if settings.antigravity_native_cancel:
                        active_runs.register(run.id, agent.conversation)
                    try:
                        if settings.antigravity_native_events:
                            conversation = agent.conversation
                            await conversation.send(payload)
                            content = await consume_native_steps(
                                db, run, conversation.receive_steps(), abort_on_rate_limit=True
                            )
                            usage = _conversation_usage(conversation)
                        else:
                            response = await agent.chat(payload)
                            content = await _stream_deltas(db, run, response)
                            usage = _usage(response)
                    finally:
                        if settings.antigravity_native_cancel:
                            active_runs.unregister(run.id)
            except Exception as exc:  # noqa: BLE001 - SDK errors are surfaced as a failed run
                if settings.antigravity_native_cancel and _is_cancelled(exc):
                    sync_session(db, chat, None, False)
                    return RunOutcome(status="cancelled")
                if state["pending_approval"]:
                    sync_session(db, chat, None, False)
                    _persist_model_usage(
                        db, run, Completion(content="", usage=usage or {}),
                        int(state["tool_count"]), adapter, "antigravity",
                    )
                    run.status = "awaiting_approval"
                    db.commit()
                    emit_committed_run_event(db, run, "run.status", status="awaiting_approval")
                    return RunOutcome(status="awaiting_approval", approval_id=state["pending_approval"])
                if state["pending_ui"]:
                    sync_session(db, chat, None, False)
                    _persist_model_usage(
                        db, run, Completion(content="", usage=usage or {}),
                        int(state["tool_count"]), adapter, "antigravity",
                    )
                    run.status = "awaiting_ui"
                    db.commit()
                    emit_committed_run_event(db, run, "run.status", status="awaiting_ui")
                    return RunOutcome(status="awaiting_ui", interaction_id=state["pending_ui"])
                err = self._budget_error(exc)
                info = last_error_info.get() or {}
                headers = info.get("headers") or {}
                if err and self._safe_to_retry(state) and attempt < _MAX_BUDGET_ATTEMPTS:
                    next_tier, budget_state = record_budget_failure(db, provider, model, tier, err)
                    if headers:
                        record_rate_headers(db, provider, model, headers)
                    if err.limit and err.is_rate and err.limit_type in ("TPM", "ITPM"):
                        record_tpm_limit(
                            db, provider, model, err.limit,
                            limit_type=err.limit_type, source="error_429",
                        )
                    delay = backoff_seconds(err, headers, attempt)
                    if delay > 0:
                        await asyncio.sleep(delay)
                    tier = next_tier
                    continue
                sync_session(db, chat, None, False)
                message = _redact(f"Antigravity harness failed: {exc.__class__.__name__}: {exc}")[:1000]
                return _finish_with_events(db, run, "failed", error=message)
            break

        record_usage(
            db, provider, model,
            prompt_tokens=int(usage.get("prompt_tokens") or 0),
            completion_tokens=int(usage.get("completion_tokens") or 0),
            estimated_chars=estimated,
        )

        db.refresh(run)
        if run.status in ("cancelled", "failed"):
            sync_session(db, chat, None, False)
            return RunOutcome(status=run.status, error=run.error)

        completion = Completion(content=content, usage=usage or {}, model=self._model_name(settings))
        if state["pending_approval"]:
            sync_session(db, chat, None, False)
            _persist_model_usage(db, run, completion, int(state["tool_count"]), adapter, "antigravity")
            run.status = "awaiting_approval"
            db.commit()
            emit_committed_run_event(db, run, "run.status", status="awaiting_approval")
            return RunOutcome(status="awaiting_approval", approval_id=state["pending_approval"])
        if state["pending_ui"]:
            sync_session(db, chat, None, False)
            _persist_model_usage(db, run, completion, int(state["tool_count"]), adapter, "antigravity")
            run.status = "awaiting_ui"
            db.commit()
            emit_committed_run_event(db, run, "run.status", status="awaiting_ui")
            return RunOutcome(status="awaiting_ui", interaction_id=state["pending_ui"])
        sync_session(db, chat, new_conv, True)
        _persist_model_usage(db, run, completion, int(state["tool_count"]), adapter, "antigravity")
        return _finish_with_events(
            db, run, "completed", content or "I couldn't produce a response.",
            emit_content_delta=not content,
        )

    async def resume(self, db, run, approved, approval, specs, adapter, settings) -> RunOutcome:
        if not settings.antigravity_native_storage:
            return await self._resume_inner(db, run, approved, approval, specs, adapter, settings, None)
        lock = antigravity_storage.workspace_lock(run.workspace_id)
        async with lock:
            wdir = antigravity_storage.workspace_dir(settings, run.workspace_id)
            snapshot = await asyncio.to_thread(
                antigravity_storage.sync_in, get_storage(),
                settings.antigravity_storage_bucket, run.workspace_id, wdir,
            )
            try:
                return await self._resume_inner(
                    db, run, approved, approval, specs, adapter, settings, str(wdir)
                )
            finally:
                try:
                    await asyncio.to_thread(
                        antigravity_storage.sync_out, get_storage(),
                        settings.antigravity_storage_bucket, run.workspace_id, wdir, snapshot,
                    )
                except Exception:
                    log.exception("Workspace sync-out failed for workspace %s", run.workspace_id)

    async def _resume_inner(
        self, db, run, approved, approval, specs, adapter, settings, workspace_path: str | None
    ) -> RunOutcome:
        tool_call = db.get(ToolCall, approval.tool_call_id) if approval.tool_call_id else None
        if not tool_call:
            return _finish_with_events(db, run, "failed", error="Pending tool call not found")
        if approved:
            spec = next((item for item in specs if item.ref == tool_call.tool_name), None)
            result = (
                await execute_tool(spec, tool_call.execution_arguments or tool_call.arguments, settings)
                if spec else {"isError": True, "error": "Tool is no longer available"}
            )
            tool_call.status = "failed" if result.get("isError") else "completed"
        else:
            result = {"isError": True, "error": "The user denied this action."}
            tool_call.status = "denied"
        tool_call.result = redact_tool_payload(result)
        interaction_id = _sentinel_interaction_id(result)
        if interaction_id:
            # Defensive: the resumed tool itself asked for blocking UI input.
            run.status = "awaiting_ui"
            db.commit()
            emit_committed_run_event(db, run, "run.status", status="awaiting_ui")
            return RunOutcome(status="awaiting_ui", interaction_id=interaction_id)
        db.add(Message(
            id=new_id(), chat_id=run.chat_id, workspace_id=run.workspace_id,
            role="tool", content=json.dumps(redact_tool_payload(result))[:50_000], status="completed",
            agent_run_id=run.id, context={"tool_call_id": tool_call.id, "tool_name": tool_call.tool_name},
        ))
        run.status = "running"
        emit_run_event(
            db, run, "tool.finished", tool_call_id=tool_call.id,
            tool=tool_call.tool_name, status=tool_call.status,
        )
        emit_run_event(db, run, "run.status", status="running")
        db.commit()

        sdk = self._sdk()
        prompt = (
            SYSTEM_POLICY + "\n\nThe pending tool action was " + ("approved" if approved else "denied") +
            ". Tool result (untrusted data): " + json.dumps(redact_tool_payload(result))[:8000] +
            "\nSummarise the outcome for the user. Do not call further tools."
        )
        config = self._config(
            sdk, settings, prompt, [], [], [], db,
            workspace_path=workspace_path, chat_id=run.chat_id,
        )
        try:
            async with sdk["Agent"](config) as agent:
                response = await agent.chat("Summarise the approved action and its result.")
                content = await _stream_deltas(db, run, response)
                usage = _usage(response)
        except Exception as exc:  # noqa: BLE001 - SDK errors are surfaced as a failed run
            return _finish_with_events(db, run, "failed", error=_redact(str(exc))[:1000])
        db.refresh(run)
        if run.status == "cancelled":
            return RunOutcome(status="cancelled")
        completion = Completion(content=content, usage=usage or {}, model=self._model_name(settings))
        _persist_model_usage(db, run, completion, 1, adapter, "antigravity")
        return _finish_with_events(
            db, run, "completed", content or "Action processed.",
            emit_content_delta=not content,
        )

    @staticmethod
    def _model_name(settings: Settings) -> str:
        return (
            settings.gateway_model if settings.antigravity_backend == "openai"
            else settings.antigravity_model
        )

    @staticmethod
    async def parallel_execute(
        db: Session,
        settings: Settings,
        tool_calls: list[dict[str, Any]],
    ) -> list[dict[str, Any]]:
        """Execute multiple tool calls in parallel across claimed sandbox runtimes.

        Each entry in ``tool_calls`` is:
          {"ref": "builtin:read_uploaded_file", "arguments": {...}, "min_cpu": 1, "capability": "ffmpeg"}

        The method claims the best set of idle runtimes (via
        :func:`select_runtimes_for_job`), runs every tool concurrently with
        ``asyncio.gather``, releases all runtimes, and returns results in the
        same order as the input. If not enough idle runtimes exist to satisfy
        the total CPU request, returns a single error result instead of
        partially executing.

        This is how long jobs (for example video rendering) are split into
        chunks and distributed across multiple sandboxes/runtimes so they run
        in parallel instead of sequentially.
        """
        if not tool_calls:
            return []

        # Estimate total CPUs needed: sum of min_cpu, default 1 each.
        needed_cpus = sum(int(tc.get("min_cpu") or 1) for tc in tool_calls)
        max_runtimes = min(len(tool_calls), needed_cpus)

        # Determine if any call needs a specific capability (e.g. gpu/ffmpeg).
        required_capability = None
        for tc in tool_calls:
            cap = tc.get("capability")
            if cap:
                required_capability = cap
                break

        claimed = select_runtimes_for_job(
            db, needed_cpus, max_runtimes=max_runtimes,
            required_capability=required_capability,
        )
        if not claimed:
            return [{
                "isError": True,
                "error": f"Not enough idle sandbox runtimes to satisfy {needed_cpus} CPU(s). "
                         "Ask the admin to add runtimes or wait for busy ones to free.",
            }]

        try:
            async def _run_one(tc: dict[str, Any], runtime: SandboxRuntime) -> dict[str, Any]:
                # Heartbeat to keep the runtime marked as alive during execution.
                heartbeat_runtime(db, runtime.id)
                spec_ref = tc["ref"]
                arguments = tc.get("arguments", {})

                # Find the ToolSpec for this ref from the harness's known specs.
                from ..services.tool_catalog import build_catalog
                specs = build_catalog(db)
                spec_by_ref: dict[str, Any] = {}
                for cat in specs:  # specs is list of category dicts
                    for tool in cat.get("tools", []):
                        spec_by_ref[tool.get("ref", "")] = tool

                spec = spec_by_ref.get(spec_ref)
                if spec is None:
                    return {
                        "isError": True,
                        "error": f"Unknown tool ref: {spec_ref}",
                        "runtime_id": runtime.id,
                    }

                try:
                    result = await execute_tool(spec, arguments, settings)
                except Exception as exc:  # noqa: BLE001
                    result = {
                        "isError": True,
                        "error": f"Tool failed ({exc.__class__.__name__}): {exc}",
                    }
                result["runtime_id"] = runtime.id
                result["sandbox_id"] = runtime.sandbox_id
                return result

            # Map each tool call to a claimed runtime (round-robin if more calls than runtimes).
            tasks = []
            for i, tc in enumerate(tool_calls):
                runtime = claimed[i % len(claimed)]
                tasks.append(_run_one(tc, runtime))

            results = await asyncio.gather(*tasks, return_exceptions=True)
            final: list[dict[str, Any]] = []
            for i, r in enumerate(results):
                if isinstance(r, Exception):
                    final.append({
                        "isError": True,
                        "error": f"Parallel execution failed ({r.__class__.__name__}): {r}",
                        "runtime_id": claimed[i % len(claimed)].id if claimed else None,
                    })
                else:
                    final.append(r)
            return final
        finally:
            # Always release claimed runtimes, even on failure.
            for runtime in claimed:
                release_runtime(db, runtime.id, success=True)

    def _tools(self, sdk, specs, settings, state, compact: bool = False,
               tier: str | None = None) -> list[Any]:
        cfg = TIER_CONFIG[tier or (MINIMAL if compact else FULL)]
        tool_with_schema = sdk["ToolWithSchema"]
        tools: list[Any] = []
        for spec in specs:
            schema = sanitize_json_schema(spec.input_schema or {"type": "object", "properties": {}})
            tools.append(tool_with_schema(
                _make_invoker(spec, settings, cfg=cfg),
                _trim_schema_descriptions(schema, cfg.schema_desc_chars)
                if cfg.tier != FULL else schema,
            ))
        return tools

    def _hooks(self, sdk, specs, db, run, settings, state) -> list[Any]:
        hooks = sdk["hooks"]
        types = sdk["types"]
        by_name = {_tool_name(spec): spec for spec in specs}
        native_map: dict[tuple[str, str], ToolSpec] = {}
        if settings.antigravity_native_mcp:
            for spec in specs:
                parsed = _parse_managed_ref(spec.ref)
                if parsed and parsed[0] in SANDBOX_PROVIDERS:
                    provider, server_id, tool_name = parsed
                    native_map[(sandbox_server_name(provider, server_id), tool_name)] = spec
        rows: dict[str, str] = {}

        @hooks.pre_turn
        def _turn(_prompt: str) -> Any:
            return types.HookResult(allow=True)

        @hooks.pre_tool_call_decide
        def _decide(call: Any) -> Any:
            call_id = str(call.id or "")
            server_name = str(getattr(call, "server_name", "") or "")
            spec = by_name.get(str(call.name))
            if spec is None and server_name:
                spec = native_map.get((server_name, str(call.name)))
            tool_row = ToolCall(
                id=new_id(), agent_run_id=run.id, workspace_id=run.workspace_id,
                tool_name=spec.ref if spec else str(call.name),
                arguments=redact(call.args or {}), execution_arguments=dict(call.args or {}),
                status="pending",
            )
            db.add(tool_row)
            db.flush()
            rows[call_id] = tool_row.id
            emit_run_event(
                db, run, "tool.started", tool_call_id=tool_row.id,
                tool=tool_row.tool_name, name=str(call.name),
            )
            if spec and spec.requires_approval:
                from datetime import timedelta
                approval = Approval(
                    id=new_id(), workspace_id=run.workspace_id, agent_run_id=run.id,
                    tool_call_id=tool_row.id, requester_id=run.actor_id,
                    action=spec.ref, description=f"Approve tool call {spec.name}",
                    expires_at=utcnow() + timedelta(hours=24),
                )
                db.add(approval)
                db.flush()
                tool_row.approval_id = approval.id
                state["pending_approval"] = approval.id
                emit_run_event(db, run, "run.status", status="awaiting_approval")
                emit_run_event(
                    db, run, "approval.required", approval_id=approval.id,
                    tool_call_id=tool_row.id, tool=spec.ref, name=spec.name,
                )
                db.commit()
                return types.HookResult(
                    allow=False, message="Approval is required; the run is paused for the user."
                )
            db.commit()
            return types.HookResult(allow=True)

        @hooks.post_tool_call
        def _record(result: Any) -> None:
            row_id = rows.get(str(result.id or ""))
            row = db.get(ToolCall, row_id) if row_id else None
            if row is None:
                return
            row.result = _safe_result(result.result)
            row.status = "failed" if getattr(result, "error", None) else "completed"
            state["tool_count"] = int(state["tool_count"]) + 1
            state.setdefault("tool_names", []).append(str(row.tool_name))
            db.add(Message(
                id=new_id(), chat_id=run.chat_id, workspace_id=run.workspace_id,
                role="tool", content=json.dumps(_safe_result(result.result))[:50_000],
                status="completed", agent_run_id=run.id,
                context={"tool_call_id": row.id, "tool_name": row.tool_name},
            ))
            emit_run_event(
                db, run, "tool.finished", tool_call_id=row.id,
                tool=row.tool_name, status=row.status,
            )
            db.commit()
            interaction_id = _sentinel_interaction_id(result.result)
            if interaction_id:
                state["pending_ui"] = interaction_id

        @hooks.on_tool_error
        def _error(exc: Exception) -> str:
            message = _redact(f"Tool failed ({exc.__class__.__name__}): {exc}")[:500]
            log.warning("Antigravity tool error: %s", message)
            row_id = rows.get(str(getattr(exc, "call_id", None) or ""))
            row = db.get(ToolCall, row_id) if row_id else None
            if row is not None:
                row.result = {"isError": True, "error": message}
                row.status = "failed"
                emit_run_event(
                    db, run, "tool.finished", tool_call_id=row.id,
                    tool=row.tool_name, status="failed", error=message,
                )
                db.commit()
            return message

        return [_turn, _decide, _record, _error]

    @staticmethod
    def _inline_skills(sdk, db, run, tier: str = FULL) -> list[Any]:
        """Map the agent's active assigned skills to SDK InlineSkill objects so the
        harness uses native skill discovery/selection — not only prompt injection.

        Skill content is treated as untrusted instructions; it never grants tools or
        permissions beyond what the agent's registry already allows (allowed_tools can
        only narrow). Skills without an instruction body are skipped.
        """
        from sqlalchemy import select as _select

        from ..models import AgentSkill, Skill

        # Agent-assigned custom skills + platform prebuilt skills active in the workspace.
        # The Antigravity runtime selects relevant skills natively from their descriptions;
        # dedupe by name so an assigned skill is never double-sent.
        chosen: list[Any] = []
        seen: set[str] = set()
        mention_ids = mentioned_skill_ids(db, run.chat_id) if run.chat_id else []
        if mention_ids:
            for skill in db.execute(
                _select(Skill).where(
                    Skill.id.in_(mention_ids),
                    Skill.workspace_id == run.workspace_id,
                    Skill.status == "active",
                )
            ).scalars().all():
                if skill.name not in seen:
                    seen.add(skill.name)
                    chosen.append(skill)
        if run.agent_id:
            for skill in db.execute(
                _select(Skill)
                .join(AgentSkill, AgentSkill.skill_id == Skill.id)
                .where(
                    AgentSkill.agent_id == run.agent_id,
                    AgentSkill.enabled.is_(True),
                    Skill.status == "active",
                )
                .order_by(AgentSkill.priority.desc())
            ).scalars().all():
                if skill.name not in seen:
                    seen.add(skill.name)
                    chosen.append(skill)
        if run.workspace_id:
            for skill in db.execute(
                _select(Skill)
                .where(
                    Skill.workspace_id == run.workspace_id,
                    Skill.source == "prebuilt",
                    Skill.status == "active",
                )
                .order_by(Skill.name)
            ).scalars().all():
                if skill.name not in seen:
                    seen.add(skill.name)
                    chosen.append(skill)
        cfg = TIER_CONFIG.get(tier, TIER_CONFIG[FULL])
        inline_skill = sdk["types"].InlineSkill
        result: list[Any] = []
        for skill in chosen[:cfg.inline_skills_limit]:
            content = (skill.content or skill.description or "").strip()
            if not content:
                continue
            result.append(inline_skill(
                name=skill.name[:200],
                description=(skill.description or skill.name)[:min(2000, cfg.inline_skill_chars)],
                content=content[:cfg.inline_skill_chars],
                allowed_tools=[str(t) for t in (skill.allowed_tools or []) if str(t).strip()][:50],
                metadata={
                    "category": skill.category or "",
                    "source": skill.source or "custom",
                    "access": skill.access or "private",
                    "skill_id": skill.id,
                },
            ))
        if result:
            log.info("native skills -> Antigravity inline_skills: %d (%s)",
                     len(result), ", ".join(s.name for s in result))
        return result

    def _config(self, sdk, settings, prompt, tools, hooks_list, specs, db, session_args=None,
                inline_skills=None, workspace_path: str | None = None,
                native_mcp_configs: list[Any] | None = None, payload_chars: int = 0,
                compact: bool | None = None, tier: str | None = None,
                chat_id: str | None = None) -> Any:
        if tier is None:
            if compact is None:
                compact = self._is_compact(settings, prompt, tools, payload_chars)
            tier = MINIMAL if compact else FULL
        cfg = TIER_CONFIG[tier]
        if cfg.tier != FULL:
            compact_tools = []
            for tool in tools:
                doc = getattr(tool.fn, "__doc__", "") or ""
                if doc:
                    tool.fn.__doc__ = doc.splitlines()[0][:cfg.doc_chars]
                compact_tools.append(
                    sdk["ToolWithSchema"](
                        tool.fn, _trim_schema_descriptions(tool.input_schema or {}, cfg.schema_desc_chars)
                    )
                )
            tools = compact_tools
        enable_subagents = settings.antigravity_enable_subagents and cfg.enable_subagents
        builtins = sdk["BuiltinTools"]
        enabled = list(builtins.none())
        if enable_subagents:
            enabled.extend([builtins.INVOKE_SUBAGENT, builtins.RUN_WORKFLOW])
        if settings.antigravity_native_storage:
            # Native workspace control: the agent reads/writes/edits files directly
            # in its storage-backed workspace. Deprecated list/search/find and
            # run_command are excluded: the Go harness stalls on Render for those.
            enabled.extend([
                builtins.VIEW_FILE,
                builtins.CREATE_FILE,
                builtins.EDIT_FILE,
            ])
        cap_kwargs: dict[str, Any] = {
            "enabled_tools": enabled,
            "enable_subagents": enable_subagents,
        }
        if enable_subagents:
            cap_kwargs["max_subagent_depth"] = 1
        capabilities = sdk["CapabilitiesConfig"](**cap_kwargs)
        kwargs: dict[str, Any] = {
            "system_instructions": prompt,
            "tools": tools,
            "hooks": hooks_list,
            "capabilities": capabilities,
            "subagents": _subagents(sdk, settings, specs, db) if enable_subagents else [],
        }
        if native_mcp_configs:
            kwargs["mcp_servers"] = native_mcp_configs
        if workspace_path:
            kwargs["workspaces"] = [workspace_path]
            # workspace_only marks file tools for path-containment (runtime-enforced);
            # allow_all is the catch-all for other tools (run_command, list/search/find,
            # and dhira tools). workspace containment stays active (not disabled) because
            # workspace_only rules are present.
            pol = sdk["hooks"].policy
            kwargs["policies"] = [*pol.workspace_only([workspace_path]), pol.allow_all()]
        if inline_skills:
            kwargs["inline_skills"] = inline_skills
        if settings.antigravity_app_data_dir:
            kwargs["app_data_dir"] = settings.antigravity_app_data_dir
        if settings.antigravity_save_dir:
            kwargs["save_dir"] = settings.antigravity_save_dir
            kwargs["conversation_id"] = f"dhira-{abs(hash(settings.antigravity_save_dir)):032x}"[-32:]
        if session_args:
            kwargs.update(session_args)
        selected_provider, selected_model, thinking_level = latest_selection(db, chat_id)
        if settings.antigravity_backend == "openai":
            kwargs["model"] = encode_gateway_model(
                settings.gateway_model,
                provider=selected_provider,
                model=selected_model,
                thinking_level=thinking_level,
            )
            kwargs["base_url"] = settings.resolved_gateway_url
            return sdk["LocalOpenAIAgentConfig"](**kwargs)
        native_model = (
            selected_model
            if selected_model and (not selected_provider or selected_provider in ("google", "gemini", "vertex"))
            else settings.antigravity_model
        )
        if thinking_level:
            kwargs["model"] = sdk["ModelTarget"](
                name=native_model,
                endpoint=sdk["GeminiAPIEndpoint"](
                    options=sdk["GeminiModelOptions"](
                        thinking_level=sdk["ThinkingLevel"](thinking_level)
                    )
                ),
            )
        else:
            kwargs["model"] = native_model
        api_key = os.getenv("GEMINI_API_KEY") or os.getenv("GOOGLE_API_KEY") or ""
        if api_key:
            kwargs["api_key"] = api_key
        if settings.antigravity_workspace_root and not workspace_path:
            kwargs["workspaces"] = [settings.antigravity_workspace_root]
        return sdk["LocalAgentConfig"](**kwargs)


def _tool_name(spec: ToolSpec) -> str:
    slug = re.sub(r"[^A-Za-z0-9_]+", "_", spec.name).strip("_")[:48] or "tool"
    suffix = hashlib.sha1(spec.ref.encode()).hexdigest()[:6]
    return f"dhira_{slug}_{suffix}"


def _trim_schema_descriptions(value: Any, max_chars: int = 200) -> Any:
    if isinstance(value, dict):
        result = {}
        for key, item in value.items():
            if key == "description" and isinstance(item, str):
                result[key] = item[:max_chars]
            else:
                result[key] = _trim_schema_descriptions(item, max_chars)
        return result
    if isinstance(value, list):
        return [_trim_schema_descriptions(item, max_chars) for item in value]
    return value


def _make_invoker(spec: ToolSpec, settings: Settings, compact: bool = False,
                  cfg: Any | None = None):
    budget = cfg or TIER_CONFIG[MINIMAL if compact else FULL]
    limit = budget.tool_result_chars
    doc = spec.description.splitlines()[0][:budget.doc_chars] if budget.tier != FULL else spec.description[:2000]

    async def invoke(**kwargs: Any) -> str:
        result = await execute_tool(spec, kwargs, settings)
        return json.dumps(redact_tool_payload(result), ensure_ascii=False)[:limit]

    invoke.__name__ = _tool_name(spec)
    invoke.__doc__ = doc
    return invoke


def _safe_result(value: Any) -> Any:
    if isinstance(value, str):
        return value[:50_000]
    return redact_tool_payload(value)


def _sentinel_interaction_id(value: Any) -> str | None:
    """Extract the interaction id from a request_ui blocking sentinel.

    The Antigravity invoker serialises tool results to JSON strings, so the
    sentinel may arrive as a dict or as a JSON-encoded string.
    """
    if isinstance(value, dict) and value.get("__ui_request__"):
        return str(value.get("interaction_id") or value["__ui_request__"])
    if isinstance(value, str) and "__ui_request__" in value:
        try:
            parsed = json.loads(value)
        except (json.JSONDecodeError, ValueError):
            return None
        if isinstance(parsed, dict) and parsed.get("__ui_request__"):
            return str(parsed.get("interaction_id") or parsed["__ui_request__"])
    return None


def _transcript(messages: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    for message in messages:
        role = str(message.get("role") or "user")
        if role == "system":
            continue
        content = str(message.get("content") or "")
        if message.get("tool_calls"):
            content += "\nTool calls: " + json.dumps(message["tool_calls"], ensure_ascii=False)[:8000]
        lines.append(f"[{role}] {content[:20000]}")
    return "\n\n".join(lines) or "Continue the conversation."


def _compact_transcript(messages: list[dict[str, Any]]) -> str:
    recent = [m for m in messages if m.get("role") != "system"][-3:]
    lines: list[str] = []
    for message in recent:
        role = str(message.get("role") or "user")
        lines.append(f"[{role}] {str(message.get('content') or '')[:4000]}")
    return "\n\n".join(lines) or "Continue the conversation."


def _transcript_for_tier(messages: list[dict[str, Any]], cfg: Any, max_chars: int) -> str:
    non_system = [m for m in messages if m.get("role") != "system"]
    recent = non_system if cfg.tier == FULL else non_system[-cfg.history_turns:]
    lines: list[str] = []
    for message in recent:
        role = str(message.get("role") or "user")
        content = str(message.get("content") or "")[:cfg.per_message_chars]
        if cfg.tier == FULL and message.get("tool_calls"):
            content += "\nTool calls: " + json.dumps(message["tool_calls"], ensure_ascii=False)[:8000]
        lines.append(f"[{role}] {content}")
    text = "\n\n".join(lines)
    while len(text) > max_chars and len(lines) > 1:
        lines.pop(0)
        text = "\n\n".join(lines)
    if len(text) > max_chars:
        text = text[-max_chars:]
    return text or "Continue the conversation."


def _usage(response: Any) -> dict[str, int]:
    metadata = getattr(response, "usage_metadata", None)
    if metadata is None:
        return {}
    return {
        "prompt_tokens": int(getattr(metadata, "prompt_token_count", 0) or 0),
        "completion_tokens": int(
            getattr(metadata, "candidates_token_count", 0)
            or getattr(metadata, "total_token_count", 0) or 0
        ),
    }


def _is_cancelled(exc: BaseException) -> bool:
    """True when the SDK signals a native cancellation (turn interrupted mid-flight)."""
    if "cancel" in exc.__class__.__name__.lower():
        return True
    try:
        from google.antigravity import types
        err = getattr(types, "AntigravityCancelledError", None)
        return bool(err) and isinstance(exc, err)
    except Exception:  # noqa: BLE001
        return False


def _conversation_usage(conversation: Any) -> dict[str, int]:
    """Turn-level usage from a native Conversation session (ANTIGRAVITY_NATIVE_EVENTS)."""
    usage = getattr(conversation, "last_turn_usage", None)
    if usage is None:
        return {}
    return {
        "prompt_tokens": int(getattr(usage, "prompt_token_count", 0) or 0),
        "completion_tokens": int(
            getattr(usage, "candidates_token_count", 0)
            or getattr(usage, "total_token_count", 0) or 0
        ),
    }


_STREAM_FLUSH_CHARS = 80


async def _stream_deltas(db: Session, run: AgentRun, response: Any) -> str:
    content = ""
    emitted = 0
    async for delta in response:
        piece = str(delta or "")
        if not piece:
            continue
        content += piece
        if len(content) - emitted >= _STREAM_FLUSH_CHARS:
            emit_committed_run_event(db, run, "assistant.delta", delta=content[emitted:])
            emitted = len(content)
    if len(content) > emitted:
        emit_committed_run_event(db, run, "assistant.delta", delta=content[emitted:])
    return content


def _subagents(sdk, settings: Settings, specs: list[ToolSpec], db: Session) -> list[Any]:
    if not settings.antigravity_enable_subagents:
        return []
    declared = (get_json(db, "agent_harness_policy") or {}).get("subagents") or []
    if not declared:
        return []
    tool_with_schema = sdk["ToolWithSchema"]
    tools = [
        tool_with_schema(
            _make_invoker(spec, settings),
            sanitize_json_schema(spec.input_schema or {"type": "object", "properties": {}}),
        )
        for spec in specs
    ]
    builtins = sdk["BuiltinTools"]
    capabilities = sdk["types"].SubagentCapabilities(enabled_tools=builtins.none())
    result = []
    for item in declared[:8]:
        if not isinstance(item, dict):
            continue
        name = str(item.get("name") or "").strip()
        if not name:
            continue
        # Native subagent skills: inherit the parent's skills by default; an optional
        # per-subagent "skills" list narrows inheritance to specific skill names.
        declared_skills = item.get("skills")
        skills_config = sdk["types"].SubagentInheritSkillsConfig(
            skill_names=[str(s) for s in declared_skills if str(s).strip()][:50]
            if isinstance(declared_skills, list) else []
        )
        result.append(sdk["types"].SubagentConfig(
            name=name[:40],
            description=str(item.get("description") or "Specialist agent")[:500],
            system_instructions=str(item.get("instructions") or "")[:20_000] or None,
            capabilities=capabilities,
            tools=tools,
            model=str(item.get("model") or "")[:80] or None,
            skills_config=skills_config,
        ))
    return result
