"""Tool catalog: capability taxonomy + unified tool inventory for the admin Tool Manager.

Tools are discovered from the platform's existing sources (built-ins + the Universal
MCP Bridge's managed servers) and organized by capability category. Categories are a
curated, extensible taxonomy mapped from a tool's *source/provider* — never inferred
heuristically from the tool's name — so adding a provider only means extending the
mapping below. Each MCP tool is one operation and carries its own enable/approval
toggle target.
"""
from __future__ import annotations

from typing import Any

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import ManagedMcpServer, ManagedMcpTool

# Capability categories (id, display label), ordered for presentation. Mirrors the
# Control Center taxonomy; extend freely as new provider categories appear.
CATEGORIES: list[tuple[str, str]] = [
    ("file_management", "File & Asset Management"),
    ("document_processing", "Document Processing"),
    ("web_research", "Web Research & Retrieval"),
    ("code_execution", "Code Execution & Analysis"),
    ("image_generation", "Image Generation & Editing"),
    ("video_generation", "Video Generation & Editing"),
    ("audio_generation", "Audio & Voice Generation"),
    ("image_understanding", "Image Understanding & Analysis"),
    ("video_understanding", "Video Understanding & Analysis"),
    ("audio_understanding", "Audio Understanding & Analysis"),
    ("transcription", "Transcription & Translation"),
    ("publishing", "Publishing & Integrations"),
    ("communication", "Communication"),
    ("interaction", "Agent Interaction"),
    ("retrieval", "Knowledge Retrieval"),
    ("utility", "Platform Utility"),
    ("other", "Other / Uncategorized"),
]

_CATEGORY_LABELS = dict(CATEGORIES)

# Built-in platform tools (ref, name, concise description, category).
BUILTIN_TOOLS: list[dict[str, str]] = [
    {"ref": "builtin:read_uploaded_file", "name": "read_uploaded_file",
     "description": "Read a workspace upload from connected object storage and return a safe preview or signed URL.",
     "category": "file_management"},
    {"ref": "builtin:start_output_upload", "name": "start_output_upload",
     "description": "Create a presigned direct upload URL for a large output file from the sandbox.",
     "category": "file_management"},
    {"ref": "builtin:complete_output_upload", "name": "complete_output_upload",
     "description": "Verify a direct output upload in object storage and return a signed download URL.",
     "category": "file_management"},
    {"ref": "builtin:create_output_file", "name": "create_output_file",
     "description": "Save a small generated output file to connected object storage and return a signed download URL.",
     "category": "file_management"},
    {"ref": "builtin:create_artifact", "name": "create_artifact",
     "description": "Create a durable artifact (document, report, plan, summary) in the workspace.",
     "category": "document_processing"},
    {"ref": "builtin:request_ui", "name": "request_ui",
     "description": "Render a dynamic UI component in chat to ask the user for input or a decision.",
     "category": "interaction"},
    {"ref": "builtin:update_ui", "name": "update_ui",
     "description": "Live-update an already-rendered UI component (advance a plan, refresh a table).",
     "category": "interaction"},
    {"ref": "builtin:search_knowledge", "name": "search_knowledge",
     "description": "Search approved knowledge sources for relevant passages.",
     "category": "retrieval"},
    {"ref": "builtin:list_agents", "name": "list_agents",
     "description": "List the agents available in the current workspace.",
     "category": "utility"},
    {"ref": "builtin:list_sandboxes", "name": "list_sandboxes",
     "description": "Discover admin-configured sandboxes, their readiness and matching provider server names.",
     "category": "utility"},
    {"ref": "builtin:list_skills", "name": "list_skills",
     "description": "List the skills available in the current workspace.",
     "category": "utility"},
    {"ref": "builtin:list_scheduled_tasks", "name": "list_scheduled_tasks",
     "description": "List scheduled tasks for the workspace.",
     "category": "utility"},
    {"ref": "builtin:current_time", "name": "current_time",
     "description": "Return the current UTC time.",
     "category": "utility"},
]

# MCP provider -> capability category. Curated mapping (not name inference); unknown
# providers fall through to "other" until mapped.
PROVIDER_CATEGORIES: dict[str, str] = {
    "google_drive": "file_management",
    "google_colab": "code_execution",
    "github": "publishing",
    "firecrawl": "web_research",
    "gmail": "communication",
    "slack": "communication",
    "discord": "communication",
    "google_meet": "communication",
    "confluence": "document_processing",
    "google_maps_platform": "web_research",
    "google_search_console": "web_research",
}


def category_for_provider(provider: str) -> str:
    return PROVIDER_CATEGORIES.get((provider or "").strip().lower(), "other")


def category_label(category_id: str) -> str:
    return _CATEGORY_LABELS.get(category_id, category_id)


def build_catalog(db: Session) -> list[dict[str, Any]]:
    """Every platform tool: built-ins + managed MCP tools, each categorized."""
    tools: list[dict[str, Any]] = []
    for builtin in BUILTIN_TOOLS:
        tools.append({
            "id": builtin["ref"],
            "name": builtin["name"],
            "description": builtin["description"],
            "source": "builtin",
            "provider": None,
            "source_label": "Platform built-in",
            "category": builtin["category"],
            "category_label": category_label(builtin["category"]),
            "enabled": True,
            "requires_approval": False,
            "toggleable": False,
            "tool_ref": builtin["ref"],
        })
    rows = db.execute(
        select(ManagedMcpTool, ManagedMcpServer)
        .join(ManagedMcpServer, ManagedMcpTool.server_id == ManagedMcpServer.id)
    ).all()
    for tool, server in rows:
        provider = (server.provider or "").strip().lower()
        category = category_for_provider(provider)
        tools.append({
            "id": tool.id,
            "name": tool.name,
            "description": tool.description,
            "source": "managed_mcp",
            "provider": server.provider,
            "source_label": server.display_name or server.provider,
            "category": category,
            "category_label": category_label(category),
            "enabled": bool(tool.enabled),
            "requires_approval": bool(tool.requires_approval),
            "toggleable": True,
            "tool_ref": f"managed:{server.provider}:{server.id}:{tool.name}",
        })
    tools.sort(key=lambda item: (item["category"], item["source_label"], item["name"]))
    return tools