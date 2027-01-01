"""Native Skills integration: Skill -> SDK InlineSkill mapping + config wiring + CRUD."""
from __future__ import annotations

from app.config import Settings
from app.models import AgentRun, AgentSkill, Skill
from app.services.harness import AntigravityHarness

from .conftest import USER_A


def _seed_skill(db, skill_id, *, content, description=None, status="active",
                category="general_productivity", source="custom", allowed_tools=None,
                enabled=True, priority=0):
    desc = f"{skill_id} desc" if description is None else description
    db.add(Skill(id=skill_id, workspace_id="ws-1", owner_id="u1", name=skill_id.title(),
                 description=desc, content=content, category=category,
                 source=source, allowed_tools=allowed_tools or [], status=status))
    db.add(AgentSkill(id=f"as-{skill_id}", agent_id="agent-1", skill_id=skill_id,
                      enabled=enabled, priority=priority))


def _run(db):
    run = AgentRun(id="run-sk", workspace_id="ws-1", actor_id="u1", agent_id="agent-1",
                   status="running", provider="antigravity", model="m")
    db.add(run)
    db.commit()
    return run


def test_inline_skills_maps_active_skills(db):
    _seed_skill(db, "sk1", content="## Steps\n1. Define audience",
                category="video_production", allowed_tools=["search_knowledge"])
    _seed_skill(db, "sk2", content="", description="")  # truly empty -> skipped
    run = _run(db)
    harness = AntigravityHarness()
    skills = harness._inline_skills(harness._sdk(), db, run)
    assert len(skills) == 1
    s = skills[0]
    assert s.name == "Sk1"
    assert "Define audience" in s.content
    assert s.allowed_tools == ["search_knowledge"]
    assert s.metadata["category"] == "video_production"
    assert s.metadata["source"] == "custom"


def test_inline_skills_falls_back_to_description(db):
    _seed_skill(db, "sk1", content="", description="Only a description body")
    run = _run(db)
    harness = AntigravityHarness()
    skills = harness._inline_skills(harness._sdk(), db, run)
    assert len(skills) == 1
    assert skills[0].content == "Only a description body"


def test_inline_skills_respects_disabled_assignment(db):
    _seed_skill(db, "sk1", content="real instructions", enabled=False)
    run = _run(db)
    harness = AntigravityHarness()
    assert harness._inline_skills(harness._sdk(), db, run) == []


def test_inline_skills_skips_draft_and_no_agent(db):
    _seed_skill(db, "sk1", content="x", status="draft")
    run = _run(db)
    run.agent_id = None
    db.commit()
    harness = AntigravityHarness()
    assert harness._inline_skills(harness._sdk(), db, run) == []


def test_config_carries_inline_skills(db):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    skill = sdk["types"].InlineSkill(name="x", description="d", content="body")
    cfg = harness._config(sdk, Settings(), "prompt", [], [], [], db, inline_skills=[skill])
    assert len(cfg.inline_skills) == 1
    assert cfg.inline_skills[0].name == "x"


def test_config_omits_inline_skills_when_empty(db):
    harness = AntigravityHarness()
    cfg = harness._config(harness._sdk(), Settings(), "prompt", [], [], [], db, inline_skills=[])
    assert not cfg.inline_skills


def test_skill_crud_persists_native_fields(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    created = client.post(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A, json={
        "name": "SEO Writer", "description": "SEO content", "content": "## Method\nresearch, draft, optimize",
        "category": "marketing_seo", "allowed_tools": ["search_knowledge"],
    }).json()
    assert created["content"] == "## Method\nresearch, draft, optimize"
    assert created["category"] == "marketing_seo"
    assert created["source"] == "custom"
    assert created["allowed_tools"] == ["search_knowledge"]

    updated = client.patch(f"/api/v1/skills/{created['id']}", headers=USER_A,
                           json={"content": "revised", "category": "content_creation"}).json()
    assert updated["content"] == "revised"
    assert updated["category"] == "content_creation"


def test_skill_md_denormalizes_into_content(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    skill = client.post(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
                        json={"name": "Doc Skill", "description": "d"}).json()
    client.post(f"/api/v1/skills/{skill['id']}/files", headers=USER_A,
                json={"path": "SKILL.md", "content": "# Steps\nDo the thing."})
    got = client.get(f"/api/v1/skills/{skill['id']}", headers=USER_A).json()
    assert got["content"] == "# Steps\nDo the thing."


def test_list_skills_filters_by_category_and_source(client):
    ws = client.get("/api/v1/workspaces", headers=USER_A).json()[0]
    client.post(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
                json={"name": "Video Skill", "category": "video_production"})
    client.post(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
                json={"name": "SEO Skill", "category": "marketing_seo"})
    vid = client.get(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
                     params={"category": "video_production", "source": "custom"}).json()
    assert [s["name"] for s in vid] == ["Video Skill"]
    custom = client.get(f"/api/v1/workspaces/{ws['id']}/skills", headers=USER_A,
                        params={"source": "custom"}).json()
    assert len(custom) == 2


def test_ensure_prebuilt_skills_seeds_idempotently(db):
    from sqlalchemy import select as _select

    from app.services.prebuilt_skills import PREBUILT_SKILLS, ensure_prebuilt_skills
    assert ensure_prebuilt_skills(db, "ws-pb", "u1") == len(PREBUILT_SKILLS)
    assert ensure_prebuilt_skills(db, "ws-pb", "u1") == 0  # idempotent
    rows = db.execute(
        _select(Skill).where(Skill.workspace_id == "ws-pb", Skill.source == "prebuilt")
    ).scalars().all()
    assert len(rows) == len(PREBUILT_SKILLS)
    assert all(r.status == "active" for r in rows)
    assert all(r.content.strip() for r in rows)  # every prebuilt skill has real instructions


def test_ensure_prebuilt_skills_refreshes_changed_instructions(db):
    from sqlalchemy import select as _select

    from app.services.prebuilt_skills import ensure_prebuilt_skills
    ensure_prebuilt_skills(db, "ws-pb-refresh", "u1")
    row = db.scalar(_select(Skill).where(
        Skill.workspace_id == "ws-pb-refresh",
        Skill.name == "Large File Sandbox & Storage",
    ))
    old_version = row.version
    row.content = "stale body"
    db.commit()
    assert ensure_prebuilt_skills(db, "ws-pb-refresh", "u1") == 0
    db.refresh(row)
    assert "colab_start_runtime" in row.content
    assert row.version == old_version + 1


def test_prebuilt_interactive_response_ui_skill_teaches_native_tools(db):
    from sqlalchemy import select as _select

    from app.services.prebuilt_skills import ensure_prebuilt_skills
    ensure_prebuilt_skills(db, "ws-pb-ui", "u1")
    row = db.scalar(_select(Skill).where(
        Skill.workspace_id == "ws-pb-ui",
        Skill.name == "Interactive Response UI",
    ))
    assert row is not None
    assert row.source == "prebuilt"
    assert row.category == "general_productivity"
    for tool in ("respond_blocks", "request_ui", "update_ui"):
        assert tool in row.content
    assert "calculator" in row.content
    assert "checklist" in row.content
    assert "Never fabricate" in row.content


def test_prebuilt_multi_sandbox_skill_teaches_native_discovery(db):
    from sqlalchemy import select as _select

    from app.services.prebuilt_skills import ensure_prebuilt_skills
    ensure_prebuilt_skills(db, "ws-pb-sbx", "u1")
    multi = db.scalar(_select(Skill).where(
        Skill.workspace_id == "ws-pb-sbx",
        Skill.name == "Multi-Sandbox Orchestration",
    ))
    assert multi is not None
    assert multi.source == "prebuilt"
    assert "list_sandboxes" in multi.content
    assert "usable=true" in multi.content
    assert "parallel" in multi.content
    large = db.scalar(_select(Skill).where(
        Skill.workspace_id == "ws-pb-sbx",
        Skill.name == "Large File Sandbox & Storage",
    ))
    assert "list_sandboxes" in large.content
    assert "SAME sandbox" in large.content


def test_inline_skills_includes_prebuilt_without_assignment(db):
    from app.services.prebuilt_skills import PREBUILT_SKILLS, ensure_prebuilt_skills
    ensure_prebuilt_skills(db, "ws-pb", "u1")
    run = AgentRun(id="run-pb", workspace_id="ws-pb", actor_id="u1", agent_id=None,
                   status="running", provider="antigravity", model="m")
    db.add(run)
    db.commit()
    harness = AntigravityHarness()
    skills = harness._inline_skills(harness._sdk(), db, run)
    assert len(skills) == len(PREBUILT_SKILLS)
    assert all(s.metadata["source"] == "prebuilt" for s in skills)


def test_subagent_config_accepts_inherited_skills():
    from google.antigravity import types

    cfg = types.SubagentConfig(
        name="specialist", description="Specialist",
        skills_config=types.SubagentInheritSkillsConfig(),
    )
    # The SDK coerces the shorthand inherit config into SubagentSkillsConfig.
    assert isinstance(cfg.skills_config, types.SubagentSkillsConfig)
    assert cfg.skills_config.inherit_config is not None