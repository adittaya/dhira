"""SQLAlchemy models. Every tenant-owned row carries an organisation/workspace boundary."""
from __future__ import annotations

import uuid
from datetime import UTC, datetime

from sqlalchemy import JSON, Boolean, DateTime, ForeignKey, Index, Integer, String, Text, UniqueConstraint, text
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column


def new_id() -> str:
    return str(uuid.uuid4())


def utcnow() -> datetime:
    return datetime.now(UTC)


class Base(DeclarativeBase):
    pass


class TsMixin:
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, nullable=False)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow, nullable=False
    )


class Profile(Base, TsMixin):
    __tablename__ = "profiles"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)  # Supabase auth user id
    display_name: Mapped[str | None] = mapped_column(Text)
    avatar_url: Mapped[str | None] = mapped_column(Text)
    preferences: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)


class ApiKey(Base, TsMixin):
    """Bearer credential that authenticates as its owner across every route they can reach.

    Only ``key_hash`` is stored; ``key_prefix`` is a short display hint. ``email`` and
    ``provider`` are snapshotted from the creator so the admin allowlist gate keeps working.
    """
    __tablename__ = "api_keys"
    __table_args__ = (
        Index("ix_api_keys_hash", "key_hash"),
        Index("ix_api_keys_user", "user_id", "created_at"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    user_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id", ondelete="CASCADE"), nullable=False)
    name: Mapped[str] = mapped_column(String(120), nullable=False)
    key_prefix: Mapped[str] = mapped_column(String(24), nullable=False)
    key_hash: Mapped[str] = mapped_column(String(64), nullable=False)
    email: Mapped[str] = mapped_column(String(320), default="", nullable=False)
    provider: Mapped[str] = mapped_column(String(48), default="", nullable=False)
    last_used_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))

    @property
    def revoked(self) -> bool:
        return self.revoked_at is not None


class Organisation(Base, TsMixin):
    __tablename__ = "organisations"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    name: Mapped[str] = mapped_column(Text, nullable=False)
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"), nullable=False)


class OrganisationMember(Base, TsMixin):
    __tablename__ = "organisation_members"
    __table_args__ = (UniqueConstraint("organisation_id", "user_id", name="uq_org_member"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    organisation_id: Mapped[str] = mapped_column(String(36), ForeignKey("organisations.id", ondelete="CASCADE"))
    user_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    role: Mapped[str] = mapped_column(String(24), default="member", nullable=False)  # owner/admin/member
    status: Mapped[str] = mapped_column(String(24), default="active", nullable=False)


class Workspace(Base, TsMixin):
    __tablename__ = "workspaces"
    __table_args__ = (UniqueConstraint("organisation_id", "slug", name="uq_workspace_slug"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    organisation_id: Mapped[str] = mapped_column(String(36), ForeignKey("organisations.id", ondelete="CASCADE"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    slug: Mapped[str] = mapped_column(String(80), nullable=False)
    created_by: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))


class WorkspaceMember(Base, TsMixin):
    __tablename__ = "workspace_members"
    __table_args__ = (UniqueConstraint("workspace_id", "user_id", name="uq_ws_member"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    user_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    role: Mapped[str] = mapped_column(String(24), default="member", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="active", nullable=False)


class Chat(Base, TsMixin):
    __tablename__ = "chats"
    __table_args__ = (Index("ix_chats_workspace_updated", "workspace_id", "updated_at"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    agent_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agents.id", ondelete="SET NULL"))
    title: Mapped[str] = mapped_column(Text, default="New chat", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="active", nullable=False)
    pinned: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    archived: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    unread: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    icon: Mapped[str] = mapped_column(Text, default="", nullable=False)
    # Antigravity native session id (>=32 chars, [a-zA-Z0-9-]); set when ANTIGRAVITY_NATIVE_SESSIONS is on.
    antigravity_conversation_id: Mapped[str | None] = mapped_column(String(64))


class Message(Base, TsMixin):
    __tablename__ = "messages"
    __table_args__ = (Index("ix_messages_chat_created", "chat_id", "created_at"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    chat_id: Mapped[str] = mapped_column(String(36), ForeignKey("chats.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    role: Mapped[str] = mapped_column(String(20), nullable=False)  # user/assistant/tool/system
    content: Mapped[str] = mapped_column(Text, default="", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="completed", nullable=False)
    context: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)  # context chips, redacted
    agent_run_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="SET NULL"))


class Agent(Base, TsMixin):
    __tablename__ = "agents"
    __table_args__ = (Index("ix_agents_workspace", "workspace_id", "status"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    visibility: Mapped[str] = mapped_column(String(20), default="private", nullable=False)  # private/workspace
    status: Mapped[str] = mapped_column(String(20), default="draft", nullable=False)  # draft/active/archived
    published: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    current_version_id: Mapped[str | None] = mapped_column(String(36))
    icon: Mapped[str | None] = mapped_column(Text)


class AgentVersion(Base, TsMixin):
    __tablename__ = "agent_versions"
    __table_args__ = (UniqueConstraint("agent_id", "version", name="uq_agent_version"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    agent_id: Mapped[str] = mapped_column(String(36), ForeignKey("agents.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(Integer, nullable=False)
    instructions: Mapped[str] = mapped_column(Text, default="", nullable=False)
    config: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    created_by: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    checksum: Mapped[str] = mapped_column(String(64), default="", nullable=False)


class AgentRun(Base, TsMixin):
    __tablename__ = "agent_runs"
    __table_args__ = (Index("ix_runs_workspace_status", "workspace_id", "status"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    actor_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    agent_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agents.id", ondelete="SET NULL"))
    version_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_versions.id", ondelete="SET NULL"))
    chat_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("chats.id", ondelete="SET NULL"))
    scheduled_task_run_id: Mapped[str | None] = mapped_column(String(36))
    status: Mapped[str] = mapped_column(String(28), default="queued", nullable=False)
    is_playground: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    provider: Mapped[str] = mapped_column(String(48), default="nvidia", nullable=False)
    model: Mapped[str] = mapped_column(Text, default="", nullable=False)
    usage: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    error: Mapped[str | None] = mapped_column(Text)
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class AgentRunEvent(Base, TsMixin):
    __tablename__ = "agent_run_events"
    __table_args__ = (
        UniqueConstraint("run_id", "seq", name="uq_run_events_run_seq"),
        Index("ix_run_events_run_seq", "run_id", "seq"),
        Index("ix_run_events_workspace_created", "workspace_id", "created_at"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    run_id: Mapped[str] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    seq: Mapped[int] = mapped_column(Integer, nullable=False)
    type: Mapped[str] = mapped_column(String(40), nullable=False)
    payload: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)


class ToolCall(Base, TsMixin):
    __tablename__ = "tool_calls"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    agent_run_id: Mapped[str] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    tool_name: Mapped[str] = mapped_column(Text, nullable=False)
    # `arguments` is redacted for storage/display; `execution_arguments` is the
    # original payload used only when resuming an approved tool call.
    arguments: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    execution_arguments: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    result: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="pending", nullable=False)
    approval_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("approvals.id", ondelete="SET NULL"))


class Artifact(Base, TsMixin):
    __tablename__ = "artifacts"
    __table_args__ = (
        Index("ix_artifacts_workspace_updated", "workspace_id", "updated_at"),
        Index("ix_artifacts_chat", "chat_id", "id"),
        Index("ix_artifacts_run", "agent_run_id", "id"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    chat_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("chats.id", ondelete="SET NULL"))
    agent_run_id: Mapped[str | None] = mapped_column(
        String(36), ForeignKey("agent_runs.id", ondelete="SET NULL")
    )
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    title: Mapped[str] = mapped_column(Text, nullable=False)
    kind: Mapped[str] = mapped_column(String(32), default="document", nullable=False)
    format: Mapped[str] = mapped_column(String(20), default="markdown", nullable=False)
    content: Mapped[str] = mapped_column(Text, default="", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="draft", nullable=False)
    current_version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    checksum: Mapped[str] = mapped_column(String(64), default="", nullable=False)
    meta: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)


class ArtifactVersion(Base, TsMixin):
    __tablename__ = "artifact_versions"
    __table_args__ = (UniqueConstraint("artifact_id", "version", name="uq_artifact_version"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    artifact_id: Mapped[str] = mapped_column(String(36), ForeignKey("artifacts.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    version: Mapped[int] = mapped_column(Integer, nullable=False)
    title: Mapped[str] = mapped_column(Text, nullable=False)
    content: Mapped[str] = mapped_column(Text, default="", nullable=False)
    format: Mapped[str] = mapped_column(String(20), default="markdown", nullable=False)
    note: Mapped[str] = mapped_column(Text, default="", nullable=False)
    checksum: Mapped[str] = mapped_column(String(64), default="", nullable=False)
    created_by: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    meta: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)


class ArtifactComment(Base, TsMixin):
    __tablename__ = "artifact_comments"
    __table_args__ = (Index("ix_artifact_comments_artifact", "artifact_id", "created_at"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    artifact_id: Mapped[str] = mapped_column(String(36), ForeignKey("artifacts.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    author_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    quote: Mapped[str] = mapped_column(Text, default="", nullable=False)
    body: Mapped[str] = mapped_column(Text, nullable=False)
    status: Mapped[str] = mapped_column(String(20), default="open", nullable=False)
    resolved_by: Mapped[str | None] = mapped_column(String(36))
    resolved_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Skill(Base, TsMixin):
    __tablename__ = "skills"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    # Markdown instruction body — maps to the SDK InlineSkill.content the model selects on.
    content: Mapped[str] = mapped_column(Text, default="", nullable=False)
    # Library category (e.g. "video_production"); curated taxonomy, not inferred from name.
    category: Mapped[str] = mapped_column(String(48), default="general_productivity", nullable=False)
    # "prebuilt" = official platform skill, "custom" = user/workspace-created. Never mislabel custom as official.
    source: Mapped[str] = mapped_column(String(16), default="custom", nullable=False)
    # Tools this skill may use (maps to InlineSkill.allowed_tools); empty = inherit agent tools.
    allowed_tools: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    access: Mapped[str] = mapped_column(String(20), default="private", nullable=False)  # private/workspace
    version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    status: Mapped[str] = mapped_column(String(20), default="draft", nullable=False)


class SkillFile(Base, TsMixin):
    __tablename__ = "skill_files"
    __table_args__ = (UniqueConstraint("skill_id", "path", name="uq_skill_file_path"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    skill_id: Mapped[str] = mapped_column(String(36), ForeignKey("skills.id", ondelete="CASCADE"))
    path: Mapped[str] = mapped_column(Text, nullable=False)
    storage_key: Mapped[str] = mapped_column(Text, nullable=False)
    mime_type: Mapped[str] = mapped_column(Text, default="text/plain", nullable=False)
    size: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    checksum: Mapped[str] = mapped_column(String(64), default="", nullable=False)


class AgentSkill(Base, TsMixin):
    __tablename__ = "agent_skills"
    __table_args__ = (UniqueConstraint("agent_id", "skill_id", name="uq_agent_skill"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    agent_id: Mapped[str] = mapped_column(String(36), ForeignKey("agents.id", ondelete="CASCADE"))
    skill_id: Mapped[str] = mapped_column(String(36), ForeignKey("skills.id", ondelete="CASCADE"))
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    priority: Mapped[int] = mapped_column(Integer, default=0, nullable=False)


class ConnectorDefinition(Base, TsMixin):
    __tablename__ = "connector_definitions"
    provider: Mapped[str] = mapped_column(String(48), primary_key=True)
    display_name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    category: Mapped[str] = mapped_column(String(32), default="Data", nullable=False)
    featured: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    scopes: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    meta: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)


class CustomConnector(Base, TsMixin):
    """Workspace-authored connector descriptor. Never stores credential values."""

    __tablename__ = "custom_connectors"
    __table_args__ = (Index("ix_custom_connectors_workspace", "workspace_id", "category"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    created_by: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    short_description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    category: Mapped[str] = mapped_column(String(48), default="Productivity", nullable=False)
    logo_url: Mapped[str] = mapped_column(Text, default="", nullable=False)
    documentation_url: Mapped[str] = mapped_column(Text, default="", nullable=False)
    auth_method: Mapped[str] = mapped_column(String(48), default="Bearer token", nullable=False)
    credential_label: Mapped[str] = mapped_column(String(80), default="API Key", nullable=False)
    base_url: Mapped[str] = mapped_column(Text, default="", nullable=False)
    test_method: Mapped[str] = mapped_column(String(12), default="GET", nullable=False)
    test_path: Mapped[str] = mapped_column(Text, default="", nullable=False)
    knowledge: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)


class ConnectorAccount(Base, TsMixin):
    __tablename__ = "connector_accounts"
    __table_args__ = (UniqueConstraint("workspace_id", "provider", "provider_subject", name="uq_connector_account"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    provider: Mapped[str] = mapped_column(String(48), nullable=False)
    provider_subject: Mapped[str] = mapped_column(Text, default="unknown", nullable=False)
    display_name: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_token_ref: Mapped[str] = mapped_column(Text, default="", nullable=False)
    scopes: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="connected", nullable=False)


class McpServer(Base, TsMixin):
    __tablename__ = "mcp_servers"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    transport: Mapped[str] = mapped_column(String(24), default="streamable_http", nullable=False)
    endpoint: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_auth_ref: Mapped[str] = mapped_column(Text, default="", nullable=False)
    # none | bearer | oauth. OAuth tokens are obtained by the backend broker and
    # never pasted into the client.
    auth_mode: Mapped[str] = mapped_column(String(16), default="none", nullable=False)
    encrypted_refresh_token_ref: Mapped[str] = mapped_column(Text, default="", nullable=False)
    config: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="draft", nullable=False)
    health: Mapped[str] = mapped_column(String(24), default="unchecked", nullable=False)
    last_checked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class McpOAuthFlow(Base, TsMixin):
    """One short-lived, single-use user MCP authorization exchange."""

    __tablename__ = "mcp_oauth_flows"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    state_hash: Mapped[str] = mapped_column(String(64), unique=True, nullable=False)
    server_id: Mapped[str] = mapped_column(String(36), ForeignKey("mcp_servers.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    user_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    authorization_server: Mapped[str] = mapped_column(Text, default="", nullable=False)
    token_endpoint: Mapped[str] = mapped_column(Text, default="", nullable=False)
    client_id: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_client_secret: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_code_verifier: Mapped[str] = mapped_column(Text, default="", nullable=False)
    redirect_uri: Mapped[str] = mapped_column(Text, default="", nullable=False)
    resource: Mapped[str] = mapped_column(Text, default="", nullable=False)
    scopes: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    token_endpoint_auth_method: Mapped[str] = mapped_column(String(32), default="none", nullable=False)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    status: Mapped[str] = mapped_column(String(16), default="pending", nullable=False)
    completed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class McpTool(Base, TsMixin):
    __tablename__ = "mcp_tools"
    __table_args__ = (UniqueConstraint("server_id", "name", name="uq_mcp_tool"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    server_id: Mapped[str] = mapped_column(String(36), ForeignKey("mcp_servers.id", ondelete="CASCADE"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    input_schema: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    requires_approval: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)


class ManagedMcpServer(Base, TsMixin):
    """Platform-owned MCP server. Not tenant-scoped: configured only by the admin."""

    __tablename__ = "managed_mcp_servers"
    __table_args__ = (
        UniqueConstraint("provider", "session_key", name="uq_managed_mcp_provider_session"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    provider: Mapped[str] = mapped_column(String(32), nullable=False)
    # session_key is "default" for single-instance providers and the normalized
    # Google account email for Drive/Colab, which pairs one Drive MCP with one
    # Colab MCP per account.
    session_key: Mapped[str] = mapped_column(String(320), default="default", nullable=False)
    session_label: Mapped[str | None] = mapped_column(String(120))
    account_email: Mapped[str | None] = mapped_column(String(320))
    display_name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    endpoint: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_auth_ref: Mapped[str] = mapped_column(Text, default="", nullable=False)
    config: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    shared_account_group: Mapped[str | None] = mapped_column(String(24))
    status: Mapped[str] = mapped_column(String(24), default="draft", nullable=False)
    health: Mapped[str] = mapped_column(String(24), default="unchecked", nullable=False)
    last_checked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class ManagedMcpTool(Base, TsMixin):
    __tablename__ = "managed_mcp_tools"
    __table_args__ = (UniqueConstraint("server_id", "name", name="uq_managed_mcp_tool"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    server_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("managed_mcp_servers.id", ondelete="CASCADE")
    )
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    input_schema: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    requires_approval: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)


class SandboxRuntime(Base, TsMixin):
    """One CPU runtime inside an admin-connected sandbox.

    Multiple sandboxes can each expose several runtimes. The agent claims an idle
    runtime before doing machine work, runs the tool there, then releases it. This
    keeps files, sessions and outputs isolated per runtime and lets long jobs
    (for example video rendering) be chunked across runtimes on the same or
    different sandboxes.
    """

    __tablename__ = "sandbox_runtimes"
    __table_args__ = (
        UniqueConstraint("sandbox_id", "runtime_index", name="uq_sandbox_runtime_index"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    sandbox_id: Mapped[str] = mapped_column(
        String(36), ForeignKey("managed_mcp_servers.id", ondelete="CASCADE"), nullable=False
    )
    runtime_index: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    cpu_count: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="idle", nullable=False)  # idle/busy/draining/offline
    current_job_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    last_heartbeat_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    capabilities: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)  # e.g. {"ffmpeg": true}


class PlatformSetting(Base, TsMixin):
    """Admin-managed platform values; keys are fixed, values are JSON."""

    __tablename__ = "platform_settings"
    key: Mapped[str] = mapped_column(String(64), primary_key=True)
    value: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)


class ModelProvider(Base, TsMixin):
    """One admin-managed LLM provider. API keys are encrypted and write-only."""

    __tablename__ = "model_providers"
    provider: Mapped[str] = mapped_column(String(48), primary_key=True)
    display_name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    protocol: Mapped[str] = mapped_column(String(16), default="openai", nullable=False)
    base_url: Mapped[str] = mapped_column(Text, default="", nullable=False)
    encrypted_api_key: Mapped[str] = mapped_column(Text, default="", nullable=False)
    config: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    builtin: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    health: Mapped[str] = mapped_column(String(24), default="unchecked", nullable=False)
    last_checked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_discovery_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_discovery_error: Mapped[str] = mapped_column(Text, default="", nullable=False)


class ModelEntry(Base, TsMixin):
    """A model offered by a provider; catalog rows are discovered or added by admin."""

    __tablename__ = "model_entries"
    __table_args__ = (UniqueConstraint("provider", "model_id", name="uq_model_entry"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    provider: Mapped[str] = mapped_column(
        String(48), ForeignKey("model_providers.provider", ondelete="CASCADE"), nullable=False
    )
    model_id: Mapped[str] = mapped_column(Text, nullable=False)
    display_name: Mapped[str] = mapped_column(Text, default="", nullable=False)
    context_window: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    capabilities: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    pricing: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    is_default: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    available: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    last_seen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    unavailable_since: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    source: Mapped[str] = mapped_column(String(16), default="preset", nullable=False)


class UploadedFile(Base, TsMixin):
    """User upload in Supabase Storage, retained for the configured short window."""

    __tablename__ = "uploaded_files"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    storage_key: Mapped[str] = mapped_column(Text, nullable=False, unique=True)
    file_name: Mapped[str] = mapped_column(Text, nullable=False)
    mime_type: Mapped[str] = mapped_column(String(200), default="application/octet-stream", nullable=False)
    size: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    status: Mapped[str] = mapped_column(String(20), default="active", nullable=False)


class AgentToolPermission(Base, TsMixin):
    __tablename__ = "agent_tool_permissions"
    __table_args__ = (UniqueConstraint("agent_id", "tool_ref", name="uq_agent_tool"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    agent_id: Mapped[str] = mapped_column(String(36), ForeignKey("agents.id", ondelete="CASCADE"))
    tool_ref: Mapped[str] = mapped_column(Text, nullable=False)  # "mcp:<id>:<tool>" or "builtin:<name>"
    allowed: Mapped[bool] = mapped_column(Boolean, default=False, nullable=False)
    approval_mode: Mapped[str] = mapped_column(String(20), default="always", nullable=False)


class KnowledgeSource(Base, TsMixin):
    __tablename__ = "knowledge_sources"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    source_type: Mapped[str] = mapped_column(String(32), default="upload", nullable=False)
    provider: Mapped[str] = mapped_column(String(32), default="local", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="pending", nullable=False)
    selector: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)  # explicitly chosen file ids
    last_synced_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    error: Mapped[str | None] = mapped_column(Text)


class KnowledgeDocument(Base, TsMixin):
    __tablename__ = "knowledge_documents"
    __table_args__ = (UniqueConstraint("source_id", "external_id", name="uq_kb_doc"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    source_id: Mapped[str] = mapped_column(String(36), ForeignKey("knowledge_sources.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    external_id: Mapped[str] = mapped_column(Text, nullable=False)
    title: Mapped[str] = mapped_column(Text, default="", nullable=False)
    mime_type: Mapped[str] = mapped_column(Text, default="text/plain", nullable=False)
    link: Mapped[str | None] = mapped_column(Text)
    modified_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    checksum: Mapped[str] = mapped_column(String(64), default="", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="indexed", nullable=False)


class KnowledgeChunk(Base, TsMixin):
    __tablename__ = "knowledge_chunks"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    document_id: Mapped[str] = mapped_column(String(36), ForeignKey("knowledge_documents.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    chunk_index: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    text: Mapped[str] = mapped_column(Text, default="", nullable=False)
    embedding_ref: Mapped[str | None] = mapped_column(Text)


class ScheduledTask(Base, TsMixin):
    __tablename__ = "scheduled_tasks"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    agent_id: Mapped[str] = mapped_column(String(36), ForeignKey("agents.id", ondelete="CASCADE"))
    pinned_version_id: Mapped[str | None] = mapped_column(String(36))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    prompt: Mapped[str] = mapped_column(Text, nullable=False)
    recurrence: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    timezone: Mapped[str] = mapped_column(String(64), default="UTC", nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    next_run_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_run_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    notification_preferences: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)


class ScheduledTaskRun(Base, TsMixin):
    __tablename__ = "scheduled_task_runs"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    task_id: Mapped[str] = mapped_column(String(36), ForeignKey("scheduled_tasks.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    agent_run_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="SET NULL"))
    scheduled_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    status: Mapped[str] = mapped_column(String(24), default="queued", nullable=False)
    summary: Mapped[str] = mapped_column(Text, default="", nullable=False)
    error: Mapped[str | None] = mapped_column(Text)
    idempotency_key: Mapped[str] = mapped_column(String(96), nullable=False, unique=True)
    lease_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class Approval(Base, TsMixin):
    __tablename__ = "approvals"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    agent_run_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="SET NULL"))
    tool_call_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("tool_calls.id", ondelete="SET NULL"))
    requester_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    action: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    status: Mapped[str] = mapped_column(String(20), default="pending", nullable=False)
    decided_by: Mapped[str | None] = mapped_column(String(36))
    decided_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    expires_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class UIInteraction(Base, TsMixin):
    """One AI-requested dynamic UI component (form, confirmation, chart, ...).

    `secrets` is backend-only: Fernet ciphertext keyed by form field name.
    It is never exposed through events, messages or API responses.
    """

    __tablename__ = "ui_interactions"
    __table_args__ = (
        Index("ix_ui_interactions_workspace_created", "workspace_id", "created_at"),
        Index("ix_ui_interactions_run", "agent_run_id", "id"),
        Index("ix_ui_interactions_chat", "chat_id", "id"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    chat_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("chats.id", ondelete="SET NULL"))
    agent_run_id: Mapped[str | None] = mapped_column(
        String(36), ForeignKey("agent_runs.id", ondelete="SET NULL")
    )
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    component_type: Mapped[str] = mapped_column(String(32), nullable=False)
    data: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    prompt: Mapped[str | None] = mapped_column(Text)
    status: Mapped[str] = mapped_column(String(16), default="pending", nullable=False)
    response: Mapped[dict | None] = mapped_column(JSON)
    secrets: Mapped[dict | None] = mapped_column(JSON)
    blocking: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    answered_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class AuditEvent(Base, TsMixin):
    __tablename__ = "audit_events"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str | None] = mapped_column(String(36))
    actor_id: Mapped[str | None] = mapped_column(String(36))
    action: Mapped[str] = mapped_column(Text, nullable=False)
    resource_type: Mapped[str] = mapped_column(String(48), default="", nullable=False)
    resource_id: Mapped[str] = mapped_column(String(36), default="", nullable=False)
    meta: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)


class UsageEvent(Base, TsMixin):
    __tablename__ = "usage_events"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    actor_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id"))
    provider: Mapped[str] = mapped_column(String(48), default="nvidia", nullable=False)
    model: Mapped[str] = mapped_column(Text, default="", nullable=False)
    kind: Mapped[str] = mapped_column(String(24), default="model", nullable=False)  # model/tool
    units: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    cost_estimate_usd: Mapped[float] = mapped_column(default=0.0, nullable=False)
    meta: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)


# ============================================================================
# Automation & Scheduling Models
# ============================================================================

class Automation(Base, TsMixin):
    """Persistent automation definition. Workspace-scoped, executed on schedule
    or on demand via the Cloudflare control plane + Codespace backend."""
    __tablename__ = "automations"
    __table_args__ = (
        Index("ix_automations_workspace_enabled", "workspace_id", "enabled"),
        Index("ix_automations_next_run", "next_run_at",
              postgresql_where=text("enabled IS TRUE")),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    owner_id: Mapped[str] = mapped_column(String(36), ForeignKey("profiles.id", ondelete="CASCADE"))
    agent_id: Mapped[str] = mapped_column(String(36), ForeignKey("agents.id", ondelete="CASCADE"))
    pinned_version_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_versions.id", ondelete="SET NULL"))
    name: Mapped[str] = mapped_column(Text, nullable=False)
    description: Mapped[str] = mapped_column(Text, default="", nullable=False)
    prompt: Mapped[str] = mapped_column(Text, nullable=False)
    recurrence: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    timezone: Mapped[str] = mapped_column(String(64), default="UTC", nullable=False)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True, nullable=False)
    next_run_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    last_run_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    notification_preferences: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
    missed_run_policy: Mapped[str] = mapped_column(String(20), default="skip", nullable=False)  # skip | retry | queue
    max_retries: Mapped[int] = mapped_column(Integer, default=3, nullable=False)
    retry_delay_seconds: Mapped[int] = mapped_column(Integer, default=300, nullable=False)


class AutomationRun(Base, TsMixin):
    """One execution of an automation. Tracks status, retries, idempotency."""
    __tablename__ = "automation_runs"
    __table_args__ = (
        Index("ix_automation_runs_automation", "automation_id", "scheduled_at"),
        Index("ix_automation_runs_workspace_status", "workspace_id", "status"),
        Index("ix_automation_runs_idempotency", "idempotency_key", unique=True),
        Index("ix_automation_runs_lease", "lease_until",
              postgresql_where=text("status IN ('queued', 'running', 'retrying')")),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    automation_id: Mapped[str] = mapped_column(String(36), ForeignKey("automations.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    agent_run_id: Mapped[str | None] = mapped_column(String(36), ForeignKey("agent_runs.id", ondelete="SET NULL"))
    scheduled_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False)
    started_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    status: Mapped[str] = mapped_column(String(24), default="queued", nullable=False)
    summary: Mapped[str] = mapped_column(Text, default="", nullable=False)
    error: Mapped[str | None] = mapped_column(Text)
    idempotency_key: Mapped[str] = mapped_column(String(96), nullable=False, unique=True)
    retry_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    lease_until: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))


class AutomationEvent(Base, TsMixin):
    """Event stream for one automation run."""
    __tablename__ = "automation_events"
    __table_args__ = (
        UniqueConstraint("automation_run_id", "seq", name="uq_automation_events_run_seq"),
        Index("ix_automation_events_run_seq", "automation_run_id", "seq"),
        Index("ix_automation_events_workspace_created", "workspace_id", "created_at"),
    )
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_id)
    automation_run_id: Mapped[str] = mapped_column(String(36), ForeignKey("automation_runs.id", ondelete="CASCADE"))
    workspace_id: Mapped[str] = mapped_column(String(36), ForeignKey("workspaces.id", ondelete="CASCADE"))
    seq: Mapped[int] = mapped_column(Integer, nullable=False)
    type: Mapped[str] = mapped_column(String(40), nullable=False)
    payload: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)


# ============================================================================
# Infrastructure activity & persistent deployment logs
# ============================================================================

class InfraOperation(Base, TsMixin):
    """One infrastructure lifecycle operation (provision/start/restart/recover/shutdown).

    Metadata and search indexes live in the application database; sanitized
    execution log files live in private object storage (Tigris when configured).
    """
    __tablename__ = "infra_operations"
    __table_args__ = (
        Index("ix_infra_operations_runner_started", "runner_id", "started_at"),
        Index("ix_infra_operations_status_started", "status", "started_at"),
        Index("ix_infra_operations_workspace_started", "workspace_id", "started_at"),
    )
    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    runner_id: Mapped[str] = mapped_column(String(128), nullable=False)
    workspace_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    actor_id: Mapped[str | None] = mapped_column(String(64), nullable=True)
    operation_type: Mapped[str] = mapped_column(String(32), default="provision", nullable=False)
    trigger: Mapped[str] = mapped_column(String(32), default="api", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="requested", nullable=False)
    current_stage: Mapped[str] = mapped_column(String(80), default="", nullable=False)
    current_action: Mapped[str] = mapped_column(String(120), default="", nullable=False)
    started_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, nullable=False)
    finished_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    duration_ms: Mapped[int | None] = mapped_column(Integer)
    exit_code: Mapped[int | None] = mapped_column(Integer)
    error: Mapped[str | None] = mapped_column(Text)
    error_stage: Mapped[str | None] = mapped_column(String(80))
    retry_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    recovery_action: Mapped[str | None] = mapped_column(Text)
    recovery_succeeded: Mapped[bool | None] = mapped_column(Boolean)
    events_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    metadata_json: Mapped[dict] = mapped_column("metadata", JSON, default=dict, nullable=False)
    log_storage_key: Mapped[str | None] = mapped_column(Text)
    log_bytes: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    log_line_count: Mapped[int] = mapped_column(Integer, default=0, nullable=False)
    log_flushed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    log_error: Mapped[str | None] = mapped_column(Text)


class InfraExecutionEvent(Base, TsMixin):
    """Ordered, idempotent infrastructure event for real-time streaming and logs."""
    __tablename__ = "infra_execution_events"
    __table_args__ = (
        UniqueConstraint("operation_id", "sequence_number", name="uq_infra_events_op_seq"),
        Index("ix_infra_events_operation_seq", "operation_id", "sequence_number"),
        Index("ix_infra_events_runner_timestamp", "runner_id", "timestamp"),
        Index("ix_infra_events_timestamp", "timestamp"),
    )
    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    operation_id: Mapped[str] = mapped_column(
        String(64), ForeignKey("infra_operations.id", ondelete="CASCADE"), nullable=False
    )
    runner_id: Mapped[str] = mapped_column(String(128), nullable=False)
    workspace_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    sequence_number: Mapped[int] = mapped_column(Integer, nullable=False)
    event_type: Mapped[str] = mapped_column(String(64), nullable=False)
    stage: Mapped[str] = mapped_column(String(80), default="", nullable=False)
    action: Mapped[str] = mapped_column(String(120), default="", nullable=False)
    status: Mapped[str] = mapped_column(String(24), default="pending", nullable=False)
    message: Mapped[str] = mapped_column(Text, default="", nullable=False)
    timestamp: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow, nullable=False)
    duration_ms: Mapped[int | None] = mapped_column(Integer)
    exit_code: Mapped[int | None] = mapped_column(Integer)
    retry_attempt: Mapped[int | None] = mapped_column(Integer)
    details: Mapped[dict] = mapped_column(JSON, default=dict, nullable=False)
