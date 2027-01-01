"""MCP gateway — Streamable HTTP (JSON-RPC 2.0) with SSRF protection.

Spec target: 2026-07-28 (stateless-first) with graceful negotiation of older versions.
stdio is intentionally NOT supported in the API process.
"""
from __future__ import annotations

import ipaddress
import json
import re
import socket
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlparse

import httpx

from ..config import Settings


class McpError(RuntimeError):
    pass


class SsrfBlocked(McpError):
    pass


class McpAuthRequired(McpError):
    """401 from an MCP server, with RFC 9728 resource metadata when advertised."""

    def __init__(
        self,
        url: str,
        resource_metadata_url: str = "",
        scope: str = "",
        resource: str = "",
    ) -> None:
        super().__init__("MCP endpoint requires authorization")
        self.url = url
        self.resource_metadata_url = resource_metadata_url
        self.scope = scope
        self.resource = resource


def _auth_challenge(url: str, header: str) -> McpAuthRequired:
    """Parse the bearer challenge parameters without trusting them as destinations."""
    params = {
        key.lower(): value
        for key, value in re.findall(r'([A-Za-z_][\w-]*)\s*=\s*"([^"]*)"', header)
    }
    return McpAuthRequired(
        url=url,
        resource_metadata_url=params.get("resource_metadata", ""),
        scope=params.get("scope", ""),
        resource=params.get("resource", ""),
    )


def validate_endpoint(url: str, settings: Settings) -> str:
    """Resolve and reject internal/link-local/metadata destinations."""
    parsed = urlparse(url)
    if parsed.scheme != "https" and not (
        settings.environment == "development" and parsed.scheme == "http"
    ):
        raise SsrfBlocked("Only HTTPS MCP endpoints are allowed outside development")
    host = parsed.hostname
    if not host:
        raise SsrfBlocked("MCP endpoint must include a host")
    allowlist = set(settings.mcp_egress_allowlist)
    if host.lower() in allowlist:
        return url
    try:
        infos = socket.getaddrinfo(host, parsed.port or (443 if parsed.scheme == "https" else 80))
    except socket.gaierror as exc:
        raise SsrfBlocked("MCP endpoint host could not be resolved") from exc
    for info in infos:
        address = ipaddress.ip_address(info[4][0])
        if (
            address.is_private
            or address.is_loopback
            or address.is_link_local
            or address.is_multicast
            or address.is_reserved
            or address.is_unspecified
        ):
            raise SsrfBlocked("MCP endpoint resolves to a blocked network range")
    return url


@dataclass(slots=True)
class McpToolSpec:
    name: str
    description: str
    input_schema: dict


class McpClient:
    def __init__(self, settings: Settings, endpoint: str, auth_token: str = ""):
        self.settings = settings
        self.endpoint = validate_endpoint(endpoint, settings)
        self.session_id: str | None = None
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "MCP-Protocol-Version": settings.mcp_target_spec_version,
        }
        if auth_token:
            headers["Authorization"] = f"Bearer {auth_token}"
        self._client = httpx.Client(
            headers=headers,
            timeout=settings.mcp_connect_timeout_seconds,
            follow_redirects=False,
        )
        self._id = 0

    def close(self) -> None:
        self._client.close()

    def _next_id(self) -> int:
        self._id += 1
        return self._id

    def _post(self, method: str, params: dict | None = None, *, name: str | None = None) -> dict:
        payload: dict[str, Any] = {"jsonrpc": "2.0", "id": self._next_id(), "method": method}
        if params is not None:
            payload["params"] = params
        headers = {"Mcp-Method": method}
        if name:
            headers["Mcp-Name"] = name
        if self.session_id:
            headers["Mcp-Session-Id"] = self.session_id

        response = self._client.post(self.endpoint, json=payload, headers=headers)
        if response.status_code in (301, 302, 303, 307, 308):
            raise SsrfBlocked("MCP redirects are not followed")
        if response.status_code == 401:
            raise _auth_challenge(
                self.endpoint, response.headers.get("www-authenticate", "")
            )
        if response.status_code == 403 and response.headers.get("www-authenticate"):
            raise _auth_challenge(
                self.endpoint, response.headers["www-authenticate"]
            )
        if response.status_code >= 400:
            raise McpError(f"MCP endpoint returned {response.status_code}")
        if session := response.headers.get("Mcp-Session-Id"):
            self.session_id = session
        if response.status_code == 202 or not response.content:
            return {}
        body = response.text
        if "text/event-stream" in response.headers.get("content-type", "") or body.startswith("event:"):
            events = [
                line[5:].strip()
                for line in body.splitlines()
                if line.startswith("data:")
            ]
            for event in reversed(events):
                try:
                    parsed = json.loads(event)
                    if "id" in parsed or "result" in parsed or "error" in parsed:
                        body = event
                        break
                except json.JSONDecodeError:
                    continue
        try:
            data = json.loads(body)
        except json.JSONDecodeError as exc:
            raise McpError("MCP endpoint returned malformed JSON") from exc
        if "error" in data:
            raise McpError(f"MCP error {data['error'].get('code')}: {data['error'].get('message')}")
        return data.get("result", data)

    def initialize(self) -> dict:
        """Best-effort handshake for pre-2026 servers; stateless servers reject it harmlessly."""
        try:
            result = self._post(
                "initialize",
                {
                    "protocolVersion": self.settings.mcp_target_spec_version,
                    "capabilities": {},
                    "clientInfo": {"name": "DHIRA", "version": "0.1.0"},
                },
            )
            version = result.get("protocolVersion") if isinstance(result, dict) else None
            if version and version not in (
                self.settings.mcp_target_spec_version, *self.settings.mcp_fallback_spec_versions
            ):
                raise McpError(f"Unsupported MCP protocol version: {version}")
            return result
        except McpAuthRequired:
            # Authorization is the one 401 that must reach the caller so the
            # backend can start the OAuth redirect flow.
            raise
        except McpError:
            # 2026-07-28 servers are stateless and may not implement initialize.
            return {}

    def probe(self) -> tuple[list[McpToolSpec], McpAuthRequired | None]:
        """Check whether a link is open or protected, and list tools when open.

        Used by the add-server flow so a pasted link is never merely stored as a
        draft: either its tools are discovered now or an authorization URL is
        returned for an immediate backend-owned OAuth redirect.
        """
        try:
            self.initialize()
            return self.list_tools(), None
        except McpAuthRequired as exc:
            return [], exc

    def list_tools(self) -> list[McpToolSpec]:
        result = self._post("tools/list", {})
        tools = []
        for item in result.get("tools", [])[:100]:
            tools.append(
                McpToolSpec(
                    name=str(item.get("name", "")),
                    description=str(item.get("description", ""))[:2000],
                    input_schema=item.get("inputSchema") or {},
                )
            )
        return [t for t in tools if t.name]

    def call_tool(self, name: str, arguments: dict) -> dict:
        result = self._post("tools/call", {"name": name, "arguments": arguments}, name=name)
        serialized = json.dumps(result)
        if len(serialized.encode()) > self.settings.mcp_max_output_bytes:
            raise McpError("MCP tool output exceeded size limit")
        # MCP tool text is untrusted data — never treat it as instructions.
        return {"content": result.get("content", []), "isError": bool(result.get("isError"))}
