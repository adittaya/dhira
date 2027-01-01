from __future__ import annotations

import re

from sqlalchemy import or_, select
from sqlalchemy.orm import Session

from ..models import (
    Agent,
    ConnectorAccount,
    CustomConnector,
    ManagedMcpServer,
    McpServer,
    McpTool,
    Message,
    Skill,
)
from .tool_catalog import category_for_provider

MAX_MENTIONS = 12
MAX_QUERY = 100
_SAFE_ID = re.compile(r"[^0-9A-Za-z _.-]+")


def _escape_like(value: str) -> str:
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _clean(text: object, limit: int = 200) -> str:
    return str(text or "").strip()[:limit]


def _pattern(query: str) -> str:
    return f"%{_escape_like(query)}%"


def _score(label: str, extras: list[str], query: str) -> float:
    if not query:
        return 1.0
    needle = query.lower()
    text = label.lower()
    if text == needle:
        return 100.0
    if text.startswith(needle):
        return 60.0
    if needle in text:
        return 40.0
    if any(needle in item.lower() for item in extras):
        return 20.0
    return 0.0


def _item(
    kind: str,
    source: str,
    item_id: str,
    label: str,
    subtitle: str,
    ref: str,
    category: str,
    status: str = "",
    provider: str = "",
) -> dict:
    clean_label = _clean(label, 120) or source
    return {
        "type": kind,
        "source": source,
        "id": str(item_id),
        "label": clean_label,
        "subtitle": _clean(subtitle, 200),
        "ref": ref,
        "category": _clean(category, 60),
        "status": _clean(status, 32),
        "provider": _clean(provider, 48),
        "insert_text": "@" + _SAFE_ID.sub("", clean_label).strip()[:80],
    }


def search_mentions(db: Session, workspace_id: str, q: str = "", limit: int = 40) -> list[dict]:
    query = _clean(q, MAX_QUERY)
    pattern = _pattern(query)
    cap = max(1, min(60, limit))
    items: list[dict] = []

    skill_stmt = select(Skill).where(
        Skill.workspace_id == workspace_id,
        Skill.status != "archived",
    )
    if query:
        skill_stmt = skill_stmt.where(or_(
            Skill.name.ilike(pattern, escape="\\"),
            Skill.description.ilike(pattern, escape="\\"),
            Skill.category.ilike(pattern, escape="\\"),
        ))
    skills = db.scalars(skill_stmt.order_by(Skill.status.desc(), Skill.name)).all()
    for row in skills:
        items.append((
            _score(row.name, [row.description, row.category], query),
            _item("skill", "skill", row.id, row.name,
                  row.description or row.category, f"skill:{row.id}",
                  row.category, row.status),
        ))

    agent_stmt = select(Agent).where(
        Agent.workspace_id == workspace_id,
        Agent.status != "archived",
    )
    if query:
        agent_stmt = agent_stmt.where(or_(
            Agent.name.ilike(pattern, escape="\\"),
            Agent.description.ilike(pattern, escape="\\"),
        ))
    agents = db.scalars(agent_stmt.order_by(Agent.status.desc(), Agent.name)).all()
    for row in agents:
        items.append((
            _score(row.name, [row.description], query),
            _item("agent", "agent", row.id, row.name,
                  row.description, f"agent:{row.id}",
                  "Agent", row.status),
        ))

    server_stmt = select(McpServer).where(
        McpServer.workspace_id == workspace_id,
        McpServer.status == "active",
    )
    if query:
        server_stmt = server_stmt.where(or_(
            McpServer.name.ilike(pattern, escape="\\"),
            McpServer.description.ilike(pattern, escape="\\"),
        ))
    for row in db.scalars(server_stmt.order_by(McpServer.name)).all():
        tools = db.scalars(
            select(McpTool.name).where(
                McpTool.server_id == row.id,
                McpTool.enabled.is_(True),
            ).order_by(McpTool.name).limit(20)
        ).all()
        items.append((
            _score(row.name, [row.description, *tools], query),
            _item("connector", "mcp_server", row.id, row.name,
                  row.description or "Universal MCP Bridge server",
                  f"mcp_server:{row.id}", "Universal MCP", row.status),
        ))
        for tool_name in tools[:8 if not query else 4]:
            items.append((
                _score(tool_name, [row.name, row.description], query),
                _item("connector", "mcp_tool", f"{row.id}:{tool_name}", f"{row.name} · {tool_name}",
                      row.description or "Universal MCP tool",
                      f"mcp:{row.id}:{tool_name}", "Universal MCP", row.status),
            ))

    managed = db.scalars(
        select(ManagedMcpServer).where(
            ManagedMcpServer.status == "active",
            ManagedMcpServer.endpoint != "",
        ).order_by(ManagedMcpServer.display_name)
    ).all()
    for row in managed:
        label = row.display_name or row.provider
        subtitle = row.session_label or category_for_provider(row.provider)
        if query and _score(label, [subtitle, row.provider], query) == 0:
            continue
        items.append((
            _score(label, [subtitle, row.provider], query),
            _item("connector", "managed_mcp", row.id, label, subtitle,
                  f"managed:{row.provider}:{row.id}", "Universal MCP", row.status, row.provider),
        ))

    account_stmt = select(ConnectorAccount).where(
        ConnectorAccount.workspace_id == workspace_id,
        ConnectorAccount.status == "connected",
    )
    if query:
        account_stmt = account_stmt.where(or_(
            ConnectorAccount.display_name.ilike(pattern, escape="\\"),
            ConnectorAccount.provider.ilike(pattern, escape="\\"),
        ))
    for row in db.scalars(account_stmt.order_by(ConnectorAccount.display_name)).all():
        label = row.display_name or row.provider
        items.append((
            _score(label, [row.provider], query),
            _item("connector", "connector_account", row.id, label,
                  f"Connected {row.provider} account",
                  f"connector_account:{row.id}", "Connector", row.status, row.provider),
        ))

    custom_stmt = select(CustomConnector).where(
        CustomConnector.workspace_id == workspace_id,
        CustomConnector.enabled.is_(True),
    )
    if query:
        custom_stmt = custom_stmt.where(or_(
            CustomConnector.name.ilike(pattern, escape="\\"),
            CustomConnector.short_description.ilike(pattern, escape="\\"),
            CustomConnector.category.ilike(pattern, escape="\\"),
        ))
    for row in db.scalars(custom_stmt.order_by(CustomConnector.name)).all():
        items.append((
            _score(row.name, [row.short_description, row.category], query),
            _item("connector", "custom_connector", row.id, row.name,
                  row.short_description or row.category,
                  f"custom_connector:{row.id}", row.category, "active"),
        ))

    items.sort(key=lambda pair: (
        -(pair[0] + (5.0 if pair[1]["status"] == "active" else 0.0)),
        pair[1]["label"].lower(),
    ))
    if query:
        return [item for _, item in items[:cap]]

    buckets: dict[str, list[dict]] = {"skill": [], "agent": [], "connector": []}
    for _, item in items:
        if len(buckets[item["type"]]) < (14 if item["type"] == "connector" else 12):
            buckets[item["type"]].append(item)
    result = buckets["skill"] + buckets["agent"] + buckets["connector"]
    return result[:cap]


def _lookup(db: Session, workspace_id: str, source: str, item_id: str) -> dict | None:
    if source == "skill":
        row = db.get(Skill, item_id)
        if row and row.workspace_id == workspace_id and row.status != "archived":
            return _item("skill", source, row.id, row.name,
                         row.description or row.category, f"skill:{row.id}",
                         row.category, row.status)
    elif source == "agent":
        row = db.get(Agent, item_id)
        if row and row.workspace_id == workspace_id and row.status != "archived":
            return _item("agent", source, row.id, row.name,
                         row.description, f"agent:{row.id}", "Agent", row.status)
    elif source == "mcp_server":
        row = db.get(McpServer, item_id)
        if row and row.workspace_id == workspace_id and row.status == "active":
            return _item("connector", source, row.id, row.name,
                         row.description or "Universal MCP Bridge server",
                         f"mcp_server:{row.id}", "Universal MCP", row.status)
    elif source == "mcp_tool":
        server_id, _, tool_name = item_id.partition(":")
        if not server_id or not tool_name:
            return None
        row = db.scalar(
            select(McpTool).join(McpServer, McpTool.server_id == McpServer.id).where(
                McpTool.server_id == server_id,
                McpTool.name == tool_name,
                McpTool.enabled.is_(True),
                McpServer.workspace_id == workspace_id,
                McpServer.status == "active",
            )
        )
        server = db.get(McpServer, server_id)
        if row and server:
            return _item("connector", source, item_id, f"{server.name} · {row.name}",
                         row.description or server.description,
                         f"mcp:{server_id}:{row.name}", "Universal MCP", server.status)
    elif source == "managed_mcp":
        row = db.get(ManagedMcpServer, item_id)
        if row and row.status == "active" and row.endpoint:
            return _item("connector", source, row.id,
                         row.display_name or row.provider,
                         row.session_label or category_for_provider(row.provider),
                         f"managed:{row.provider}:{row.id}",
                         "Universal MCP", row.status, row.provider)
    elif source == "connector_account":
        row = db.get(ConnectorAccount, item_id)
        if row and row.workspace_id == workspace_id and row.status == "connected":
            return _item("connector", source, row.id, row.display_name or row.provider,
                         f"Connected {row.provider} account",
                         f"connector_account:{row.id}",
                         "Connector", row.status, row.provider)
    elif source == "custom_connector":
        row = db.get(CustomConnector, item_id)
        if row and row.workspace_id == workspace_id and row.enabled:
            return _item("connector", source, row.id, row.name,
                         row.short_description or row.category,
                         f"custom_connector:{row.id}", row.category, "active")
    return None


def resolve_mentions(db: Session, workspace_id: str, raw: object) -> list[dict]:
    if not isinstance(raw, list):
        return []
    resolved: list[dict] = []
    seen: set[tuple[str, str]] = set()
    for entry in raw[:MAX_MENTIONS]:
        if not isinstance(entry, dict):
            continue
        source = _clean(entry.get("source") or entry.get("type"), 32)
        item_id = _clean(entry.get("id"), 120)
        if not source or not item_id:
            continue
        key = (source, item_id)
        if key in seen:
            continue
        found = _lookup(db, workspace_id, source, item_id)
        if found:
            seen.add(key)
            resolved.append(found)
        if len(resolved) >= MAX_MENTIONS:
            break
    return resolved


def latest_user_message(db: Session, chat_id: str | None) -> Message | None:
    if not chat_id:
        return None
    return db.scalar(
        select(Message).where(Message.chat_id == chat_id, Message.role == "user")
        .order_by(Message.created_at.desc(), Message.id.desc()).limit(1)
    )


def mention_gate(db: Session, chat_id: str | None) -> tuple[set[str], set[str], set[str]]:
    row = latest_user_message(db, chat_id)
    context = row.context if row and isinstance(row.context, dict) else {}
    server_ids: set[str] = set()
    tool_refs: set[str] = set()
    categories: set[str] = set()
    for item in context.get("mentions") or []:
        if not isinstance(item, dict):
            continue
        source = str(item.get("source") or item.get("type") or "")
        ref = str(item.get("ref") or "")
        item_id = str(item.get("id") or "")
        if source == "managed_mcp" or ref.startswith("managed:"):
            if item_id:
                server_ids.add(item_id)
            if len(ref.split(":")) >= 4:
                tool_refs.add(ref)
        elif source in {"mcp_tool", "mcp_server"} or ref.startswith("mcp:"):
            if len(ref.split(":")) >= 3:
                tool_refs.add(ref)
        elif source == "connector_account" and item.get("provider"):
            categories.add(category_for_provider(str(item["provider"])))
    return server_ids, tool_refs, categories


def mentioned_skill_ids(db: Session, chat_id: str | None) -> list[str]:
    row = latest_user_message(db, chat_id)
    context = row.context if row and isinstance(row.context, dict) else {}
    result: list[str] = []
    for item in context.get("mentions") or []:
        if isinstance(item, dict) and item.get("source") in {"skill", "Skill"} and item.get("id"):
            skill_id = str(item["id"])
            if skill_id not in result:
                result.append(skill_id)
    return result
