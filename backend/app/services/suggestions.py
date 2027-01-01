from __future__ import annotations

import re

from sqlalchemy import select
from sqlalchemy.orm import Session

from ..models import Agent, AgentRun, Chat, ManagedMcpServer, Message

_RULES: list[tuple[tuple[str, ...], tuple[str, ...]]] = [
    (
        ("revenue", "cost", "profit", "break-even", "calculate", "math", "$", "₹", "budget", "price"),
        (
            "Break the numbers down in a table",
            "Build an interactive calculator for these values",
            "Show a checklist of cost assumptions",
        ),
    ),
    (
        ("sandbox", "colab", "drive", "notebook", "python", "code", "runtime", "file"),
        (
            "Check what the sandbox can run",
            "List the connected Drive files",
            "Run a quick verification in the sandbox",
        ),
    ),
    (
        ("webinar", "launch", "campaign", "marketing", "distribution", "inbound", "link", "growth"),
        (
            "Draft a launch checklist",
            "Add distribution and inbound-link steps",
            "Estimate costs and break-even",
        ),
    ),
    (
        ("summarize", "summary", "recap", "conversation", "long", "context"),
        (
            "Summarize this conversation",
            "Extract action items as a checklist",
            "List the key decisions so far",
        ),
    ),
    (
        ("tool", "mcp", "agent", "skill", "available", "capability", "capabilities"),
        (
            "What tools and sandboxes are available?",
            "List the agents in this workspace",
            "Use only the tools needed for this task",
        ),
    ),
    (
        ("chart", "graph", "metrics", "kpi", "dashboard", "visual"),
        (
            "Show these results as a chart",
            "Display the key metrics as KPI cards",
            "Compare the options in a table",
        ),
    ),
    (
        ("error", "failed", "retry", "timeout", "413", "429", "limit"),
        (
            "Retry the previous request",
            "Break this into a smaller step",
            "Summarize what went wrong",
        ),
    ),
]

_FALLBACK = (
    "Show a structured summary",
    "Suggest the next best step",
    "What tools should I use next?",
    "Turn this into a checklist",
)

_STARTER = (
    "What tools and sandboxes are available?",
    "Help me plan a task with a checklist",
    "Summarize the agents in this workspace",
    "What can DHIRA do?",
)

_WORD = re.compile(r"[a-z0-9$₹]+")


def _normalize(text: str) -> str:
    return " ".join(_WORD.findall(text.lower()))


def session_suggestions(db: Session, workspace_id: str, chat_id: str | None = None, limit: int = 3) -> list[str]:
    limit = max(1, min(4, limit))
    recent: list[Message] = []
    last_user = ""
    latest_run: AgentRun | None = None
    title = ""

    if chat_id:
        chat_row = db.get(Chat, chat_id)
        title = (chat_row.title or "") if chat_row else ""
        recent = list(db.scalars(
            select(Message).where(
                Message.chat_id == chat_id,
                Message.role.in_(["user", "assistant"]),
                Message.status == "completed",
            ).order_by(Message.created_at.desc(), Message.id.desc()).limit(16)
        ).all())
        recent.reverse()
        users = [m.content for m in recent if m.role == "user"]
        last_user = users[-1] if users else ""
        latest_run = db.scalar(
            select(AgentRun).where(AgentRun.chat_id == chat_id)
            .order_by(AgentRun.created_at.desc(), AgentRun.id.desc()).limit(1)
        )

    corpus = " ".join([title] + [m.content for m in recent]).lower()
    last_lower = last_user.lower()
    scored: dict[str, float] = {}

    def add(phrase: str, score: float) -> None:
        scored[phrase] = max(scored.get(phrase, 0.0), score)

    if latest_run is not None and latest_run.status == "failed":
        add("Retry the previous request", 9.0)
        add("Break this into a smaller step", 8.0)

    for keywords, phrases in _RULES:
        matches = sum(1 for word in keywords if word.lower() in corpus)
        last_matches = sum(1 for word in keywords if word.lower() in last_lower)
        if matches:
            score = matches + last_matches * 2
            for phrase in phrases:
                add(phrase, score)

    if not recent:
        agents = list(db.scalars(
            select(Agent.name).where(Agent.workspace_id == workspace_id, Agent.status == "active").limit(10)
        ).all())
        servers = list(db.scalars(
            select(ManagedMcpServer.provider).where(ManagedMcpServer.status == "active").limit(10)
        ).all())
        for phrase in _STARTER:
            if "agents" in phrase.lower() and not agents:
                continue
            if "sandboxes" in phrase.lower() and not any(p in {"google_colab", "google_drive"} for p in servers):
                continue
            add(phrase, 5.0)

    for phrase in _FALLBACK:
        add(phrase, 1.0)

    exclude = _normalize(last_user)
    ordered = sorted(scored.items(), key=lambda item: (-item[1], list(_FALLBACK + _STARTER).index(item[0])
                                                     if item[0] in (_FALLBACK + _STARTER) else 999))
    result: list[str] = []
    seen: set[str] = set()
    for phrase, _ in ordered:
        key = _normalize(phrase)
        if key in seen or (exclude and (key == exclude or key in exclude or exclude in key)):
            continue
        seen.add(key)
        result.append(phrase)
        if len(result) >= limit:
            break
    return result
