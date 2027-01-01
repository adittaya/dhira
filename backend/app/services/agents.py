"""Agent templates and immutable version creation."""
from __future__ import annotations

import hashlib

from sqlalchemy.orm import Session

from ..models import Agent, AgentVersion, new_id


def checksum(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


TEMPLATES = [
    {
        "key": "customer_support",
        "name": "Customer Support",
        "description": "Answers customer questions using approved knowledge and escalates when needed.",
        "instructions": (
            "You are a customer support assistant. Answer using only approved knowledge sources. "
            "Be empathetic and concise. If the answer is not in the knowledge base, say so and offer to escalate. "
            "Never promise refunds, Credits or policy changes."
        ),
    },
    {
        "key": "research_assistant",
        "name": "Research Assistant",
        "description": "Researches topics from connected sources and cites what it found.",
        "instructions": (
            "You are a research assistant. Use the available knowledge and connectors to gather information. "
            "Separate verified facts from inference, cite sources, and flag conflicting information."
        ),
    },
    {
        "key": "daily_briefing",
        "name": "Daily Briefing",
        "description": "Produces a short, structured daily briefing.",
        "instructions": (
            "You produce a daily briefing. Use scheduled-task context when present. "
            "Structure: Top items, Changes since yesterday, Risks, Next actions. Keep it under 300 words."
        ),
    },
    {
        "key": "sales_outreach",
        "name": "Sales Outreach",
        "description": "Drafts personalised outreach for review before sending.",
        "instructions": (
            "You draft sales outreach. Never send messages directly. Produce drafts for human review, "
            "state the assumptions you made, and avoid inventing customer facts."
        ),
    },
]


def template_by_key(key: str) -> dict | None:
    return next((t for t in TEMPLATES if t["key"] == key), None)


def create_version(
    db: Session,
    agent: Agent,
    instructions: str,
    config: dict,
    created_by: str,
) -> AgentVersion:
    version_number = 1
    latest = db.query(AgentVersion).filter(AgentVersion.agent_id == agent.id).order_by(
        AgentVersion.version.desc()
    ).first()
    if latest:
        version_number = latest.version + 1
    row = AgentVersion(
        id=new_id(), agent_id=agent.id, version=version_number,
        instructions=instructions, config=config, created_by=created_by,
        checksum=checksum(instructions + str(config)),
    )
    db.add(row)
    db.flush()
    agent.current_version_id = row.id
    agent.status = "active"
    return row
