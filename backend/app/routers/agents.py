"""Agent directory, builder, versions, playground and dedicated chat support."""
from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..adapters.llm import ModelAdapter
from ..audit import audit
from ..auth import UserContext, get_current_user
from ..config import Settings, get_settings
from ..db import get_db
from ..deps import assert_workspace_access, get_workspace
from ..errors import ApiError
from ..models import (
    Agent,
    AgentRun,
    AgentToolPermission,
    AgentVersion,
    Chat,
    ManagedMcpServer,
    ManagedMcpTool,
    McpServer,
    McpTool,
    Message,
    Workspace,
    new_id,
)
from ..providers import get_model_adapter
from ..schemas import (
    AgentCreate,
    AgentDetailOut,
    AgentOut,
    AgentUpdate,
    AgentVersionOut,
    AgentVersionUpsert,
    PlaygroundRunIn,
    TemplateOut,
    ToolPermissionOut,
    ToolPermissionUpsert,
)
from ..services.agents import TEMPLATES, create_version, template_by_key
from ..services.runtime import run_turn
from ..services.tools import BUILTIN_TOOL_REFS, build_registry

router = APIRouter(prefix="/api/v1", tags=["agents"])


def _agent(db: Session, user: UserContext, agent_id: str) -> Agent:
    agent = db.get(Agent, agent_id)
    if not agent:
        raise ApiError(404, "not_found", "Agent not found")
    assert_workspace_access(db, user.id, agent.workspace_id)
    return agent


def _detail(db: Session, agent: Agent) -> AgentDetailOut:
    version = db.get(AgentVersion, agent.current_version_id) if agent.current_version_id else None
    data = AgentDetailOut.model_validate(agent)
    data.version = AgentVersionOut.model_validate(version) if version else None
    return data


@router.get("/agent-templates", response_model=list[TemplateOut])
def list_templates(user: UserContext = Depends(get_current_user)):
    return TEMPLATES


@router.get("/workspaces/{workspace_id}/agents", response_model=list[AgentOut])
def list_agents(workspace_id: str, scope: str = "all", search: str = "", limit: int = 100,
                user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                ws: Workspace = Depends(get_workspace)):
    query = select(Agent).where(Agent.workspace_id == workspace_id, Agent.status != "archived")
    if scope == "mine":
        query = query.where(Agent.owner_id == user.id)
    if search:
        query = query.where(Agent.name.ilike(f"%{search[:100]}%"))
    return db.scalars(query.order_by(Agent.updated_at.desc()).limit(min(limit, 200))).all()


@router.post("/workspaces/{workspace_id}/agents", response_model=AgentDetailOut, status_code=201)
def create_agent(workspace_id: str, payload: AgentCreate, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db), ws: Workspace = Depends(get_workspace)):
    template = template_by_key(payload.template) if payload.template else None
    instructions = payload.instructions or (template["instructions"] if template else "")
    agent = Agent(
        id=new_id(), workspace_id=workspace_id, owner_id=user.id, name=payload.name,
        description=payload.description or (template["description"] if template else ""),
        visibility=payload.visibility, icon=payload.icon,
    )
    db.add(agent)
    db.flush()
    create_version(db, agent, instructions, payload.config, user.id)
    audit(db, action="agent.created", actor_id=user.id, workspace_id=workspace_id,
          resource_type="agent", resource_id=agent.id,
          metadata={"template": payload.template, "ai_assisted": bool(payload.template)}, commit=False)
    db.commit()
    return _detail(db, agent)


@router.get("/agents/{agent_id}", response_model=AgentDetailOut)
def get_agent(agent_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    return _detail(db, _agent(db, user, agent_id))


@router.patch("/agents/{agent_id}", response_model=AgentDetailOut)
def update_agent(agent_id: str, payload: AgentUpdate, user: UserContext = Depends(get_current_user),
                 db: Session = Depends(get_db)):
    agent = _agent(db, user, agent_id)
    if agent.owner_id != user.id:
        raise ApiError(403, "forbidden", "Only the owner can edit this agent")
    for field in ("name", "description", "visibility", "status", "icon"):
        value = getattr(payload, field)
        if value is not None:
            setattr(agent, field, value)
    if payload.instructions is not None or payload.config is not None:
        version = db.get(AgentVersion, agent.current_version_id) if agent.current_version_id else None
        create_version(
            db, agent,
            payload.instructions if payload.instructions is not None else (version.instructions if version else ""),
            payload.config if payload.config is not None else (version.config if version else {}),
            user.id,
        )
    audit(db, action="agent.updated", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id, commit=False)
    db.commit()
    return _detail(db, agent)


@router.post("/agents/{agent_id}/versions", response_model=AgentVersionOut, status_code=201)
def create_agent_version(agent_id: str, payload: AgentVersionUpsert,
                         user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    agent = _agent(db, user, agent_id)
    if agent.owner_id != user.id:
        raise ApiError(403, "forbidden", "Only the owner can create versions")
    version = create_version(db, agent, payload.instructions, payload.config, user.id)
    audit(db, action="agent.version_created", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id, metadata={"version": version.version}, commit=False)
    db.commit()
    return version


@router.get("/agents/{agent_id}/versions", response_model=list[AgentVersionOut])
def list_agent_versions(agent_id: str, user: UserContext = Depends(get_current_user),
                        db: Session = Depends(get_db)):
    _agent(db, user, agent_id)
    return db.scalars(
        select(AgentVersion).where(AgentVersion.agent_id == agent_id).order_by(AgentVersion.version.desc())
    ).all()


@router.post("/agents/{agent_id}/clone", response_model=AgentDetailOut, status_code=201)
def clone_agent(agent_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    source = _agent(db, user, agent_id)
    version = db.get(AgentVersion, source.current_version_id) if source.current_version_id else None
    clone = Agent(
        id=new_id(), workspace_id=source.workspace_id, owner_id=user.id,
        name=f"{source.name} (copy)", description=source.description,
        visibility="private", status="draft", icon=source.icon,
    )
    db.add(clone)
    db.flush()
    create_version(db, clone, version.instructions if version else "", version.config if version else {}, user.id)
    db.commit()
    return _detail(db, clone)


@router.post("/agents/{agent_id}/publish", response_model=AgentOut)
def publish_agent(agent_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    """Status-only publishing. No external destination is implemented."""
    agent = _agent(db, user, agent_id)
    agent.published = True
    audit(db, action="agent.published", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id, metadata={"destination": "internal_status_only"})
    return agent


@router.post("/agents/{agent_id}/unpublish", response_model=AgentOut)
def unpublish_agent(agent_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    agent = _agent(db, user, agent_id)
    agent.published = False
    audit(db, action="agent.unpublished", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id)
    return agent


@router.delete("/agents/{agent_id}", status_code=204)
def delete_agent(agent_id: str, user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    agent = _agent(db, user, agent_id)
    agent.status = "archived"
    audit(db, action="agent.archived", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id)
    return None


@router.get("/agents/{agent_id}/tool-permissions", response_model=list[ToolPermissionOut])
def list_tool_permissions(agent_id: str, user: UserContext = Depends(get_current_user),
                          db: Session = Depends(get_db)):
    """All tools the agent could use, with this agent's current allow/approval policy."""
    agent = _agent(db, user, agent_id)
    perms = {p.tool_ref: p for p in db.scalars(
        select(AgentToolPermission).where(AgentToolPermission.agent_id == agent_id)
    ).all()}
    rows = db.execute(
        select(McpTool, McpServer)
        .join(McpServer, McpTool.server_id == McpServer.id)
        .where(McpServer.workspace_id == agent.workspace_id, McpTool.enabled.is_(True))
    ).all()
    managed_rows = db.execute(
        select(ManagedMcpTool, ManagedMcpServer)
        .join(ManagedMcpServer, ManagedMcpTool.server_id == ManagedMcpServer.id)
        .where(ManagedMcpTool.enabled.is_(True))
    ).all()
    tools: list[ToolPermissionOut] = []
    for ref in BUILTIN_TOOL_REFS:
        perm = perms.get(ref)
        tools.append(ToolPermissionOut(
            tool_ref=ref, name=ref.split(":", 1)[1], description=f"Built-in tool {ref}",
            allowed=perm.allowed if perm else True,
            requires_approval=perm.approval_mode == "always" if perm and perm.approval_mode != "default" else False,
            source="builtin",
        ))
    for tool, server in rows:
        ref = f"mcp:{server.id}:{tool.name}"
        perm = perms.get(ref)
        tools.append(ToolPermissionOut(
            tool_ref=ref, name=f"{tool.name} ({server.name})", description=tool.description,
            allowed=perm.allowed if perm else False,
            requires_approval=(perm.approval_mode == "always" if perm and perm.approval_mode != "default"
                               else tool.requires_approval),
            source="mcp",
        ))
    for tool, server in managed_rows:
        ref = f"managed:{server.provider}:{server.id}:{tool.name}"
        perm = perms.get(ref)
        session_tag = server.session_label or server.id[:8]
        tools.append(ToolPermissionOut(
            tool_ref=ref,
            name=f"{tool.name} ({session_tag})",
            description=f"[Platform {server.display_name}] {tool.description}",
            allowed=perm.allowed if perm else True,
            requires_approval=(perm.approval_mode == "always" if perm and perm.approval_mode != "default"
                               else tool.requires_approval),
            source="managed",
        ))
    return tools


@router.put("/agents/{agent_id}/tool-permissions/{tool_ref:path}", response_model=ToolPermissionOut)
def set_tool_permission(agent_id: str, tool_ref: str, payload: ToolPermissionUpsert,
                        user: UserContext = Depends(get_current_user), db: Session = Depends(get_db)):
    agent = _agent(db, user, agent_id)
    if agent.owner_id != user.id:
        raise ApiError(403, "forbidden", "Only the owner can change tool permissions")
    perm = db.scalar(
        select(AgentToolPermission).where(
            AgentToolPermission.agent_id == agent_id, AgentToolPermission.tool_ref == tool_ref
        )
    )
    if not perm:
        perm = AgentToolPermission(id=new_id(), agent_id=agent_id, tool_ref=tool_ref)
        db.add(perm)
    perm.allowed = payload.allowed
    perm.approval_mode = payload.approval_mode
    audit(db, action="agent.tool_permission_updated", actor_id=user.id, workspace_id=agent.workspace_id,
          resource_type="agent", resource_id=agent.id, metadata={"tool_ref": tool_ref, "allowed": payload.allowed})
    return ToolPermissionOut(
        tool_ref=tool_ref, name=tool_ref, description="Agent tool policy",
        allowed=perm.allowed,
        requires_approval=payload.approval_mode == "always",
        source=("mcp" if tool_ref.startswith("mcp:") else
                "managed" if tool_ref.startswith("managed:") else "builtin"),
    )


@router.post("/agents/{agent_id}/playground-runs", response_model=dict)
async def playground_run(agent_id: str, payload: PlaygroundRunIn,
                         user: UserContext = Depends(get_current_user), db: Session = Depends(get_db),
                         adapter: ModelAdapter = Depends(get_model_adapter),
                         settings: Settings = Depends(get_settings)):
    agent = _agent(db, user, agent_id)
    chat = Chat(id=new_id(), workspace_id=agent.workspace_id, owner_id=user.id,
                agent_id=agent.id, title="Playground test")
    db.add(chat)
    db.flush()
    db.add(Message(id=new_id(), chat_id=chat.id, workspace_id=agent.workspace_id,
                   role="user", content=payload.message, status="completed"))
    run = AgentRun(id=new_id(), workspace_id=agent.workspace_id, actor_id=user.id,
                   agent_id=agent.id, version_id=agent.current_version_id,
                   chat_id=chat.id, status="queued", is_playground=True)
    db.add(run)
    db.commit()
    specs = build_registry(db, settings, agent.workspace_id, user.id, agent.id,
                           chat_id=run.chat_id, run_id=run.id)
    outcome = await run_turn(db, run, specs, adapter, settings)
    return {"run_id": run.id, "chat_id": chat.id, "status": outcome.status,
            "content": outcome.content, "approval_id": outcome.approval_id}
