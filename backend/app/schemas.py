"""Pydantic request/response schemas."""
from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field


class ORMModel(BaseModel):
    model_config = ConfigDict(from_attributes=True)


# --- auth / tenancy ---
class ProfileOut(ORMModel):
    id: str
    display_name: str | None = None
    avatar_url: str | None = None
    preferences: dict = Field(default_factory=dict)


class ProfileUpdate(BaseModel):
    display_name: str | None = Field(default=None, max_length=200)
    avatar_url: str | None = Field(default=None, max_length=2000)
    preferences: dict | None = None


class ApiKeyCreate(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    expires_in_days: int | None = Field(default=None, ge=1, le=365)


class ApiKeyOut(ORMModel):
    id: str
    name: str
    key_prefix: str
    created_at: datetime
    last_used_at: datetime | None = None
    expires_at: datetime | None = None
    revoked: bool


class ApiKeyCreated(ApiKeyOut):
    key: str


class OrganisationOut(ORMModel):
    id: str
    name: str
    owner_id: str


class WorkspaceOut(ORMModel):
    id: str
    organisation_id: str
    name: str
    slug: str


class WorkspaceCreate(BaseModel):
    organisation_id: str
    name: str
    slug: str


class WorkspaceUpdate(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=200)


class OrganisationCreate(BaseModel):
    name: str


# --- chat ---
class ChatCreate(BaseModel):
    agent_id: str | None = None
    title: str | None = None


class ChatOut(ORMModel):
    id: str
    workspace_id: str
    owner_id: str
    agent_id: str | None = None
    title: str
    status: str
    pinned: bool = False
    archived: bool = False
    unread: bool = False
    icon: str = ""
    created_at: datetime
    updated_at: datetime


class ChatUpdate(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    pinned: bool | None = None
    archived: bool | None = None
    unread: bool | None = None
    icon: str | None = Field(default=None, max_length=32)


class MessageCreate(BaseModel):
    content: str = Field(min_length=1, max_length=100_000)
    context: dict = Field(default_factory=dict)
    provider: str | None = Field(default=None, max_length=48)
    model: str | None = Field(default=None, max_length=200)
    thinking_level: str | None = Field(default=None, max_length=32)
    stream: bool = False


class ActivatedModelOut(BaseModel):
    id: str
    provider: str
    provider_display_name: str
    model_id: str
    display_name: str


class ActivatedModelsOut(BaseModel):
    models: list[ActivatedModelOut]
    default_provider: str | None = None
    default_model: str | None = None


class MessageOutFull(ORMModel):
    id: str
    chat_id: str
    role: str
    content: str
    status: str
    context: dict
    agent_run_id: str | None = None
    created_at: datetime


class AgentRunOut(ORMModel):
    id: str
    workspace_id: str
    agent_id: str | None
    version_id: str | None
    chat_id: str | None
    status: str
    is_playground: bool
    provider: str
    model: str
    usage: dict
    error: str | None = None
    created_at: datetime
    finished_at: datetime | None = None


class ArtifactCreate(BaseModel):
    title: str = Field(min_length=1, max_length=300)
    kind: str = Field(default="document", pattern="^(document|report|spreadsheet|presentation|code|dataset|other)$")
    format: str = Field(default="markdown", pattern="^(markdown|text|html|json|csv|python|sql)$")
    content: str = Field(default="", max_length=2_000_000)
    status: str = Field(default="draft", pattern="^(draft|active|archived)$")
    chat_id: str | None = None
    agent_run_id: str | None = None
    meta: dict = Field(default_factory=dict)


class ArtifactUpdate(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=300)
    kind: str | None = Field(default=None, pattern="^(document|report|spreadsheet|presentation|code|dataset|other)$")
    format: str | None = Field(
        default=None, pattern="^(markdown|text|html|json|csv|python|sql)$"
    )
    content: str | None = Field(default=None, max_length=2_000_000)
    status: str | None = Field(default=None, pattern="^(draft|active|archived)$")
    meta: dict | None = None


class ArtifactSummaryOut(ORMModel):
    id: str
    workspace_id: str
    chat_id: str | None
    agent_run_id: str | None
    owner_id: str
    title: str
    kind: str
    format: str
    status: str
    current_version: int
    checksum: str
    meta: dict
    created_at: datetime
    updated_at: datetime


class ArtifactOut(ArtifactSummaryOut):
    content: str


class ArtifactVersionCreate(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=300)
    content: str = Field(max_length=2_000_000)
    format: str | None = Field(
        default=None, pattern="^(markdown|text|html|json|csv|python|sql)$"
    )
    note: str = Field(default="", max_length=1000)
    meta: dict | None = None


class ArtifactVersionSummaryOut(ORMModel):
    id: str
    artifact_id: str
    workspace_id: str
    version: int
    title: str
    format: str
    note: str
    checksum: str
    created_by: str
    meta: dict
    created_at: datetime


class ArtifactVersionOut(ArtifactVersionSummaryOut):
    content: str


class ArtifactCommentCreate(BaseModel):
    body: str = Field(min_length=1, max_length=20_000)
    version: int | None = Field(default=None, ge=1)
    quote: str = Field(default="", max_length=2000)


class ArtifactCommentUpdate(BaseModel):
    body: str | None = Field(default=None, min_length=1, max_length=20_000)
    status: str | None = Field(default=None, pattern="^(open|resolved)$")


class ArtifactCommentOut(ORMModel):
    id: str
    artifact_id: str
    workspace_id: str
    author_id: str
    version: int
    quote: str
    body: str
    status: str
    resolved_by: str | None
    resolved_at: datetime | None
    created_at: datetime
    updated_at: datetime


# --- dynamic UI interactions (secrets are NEVER exposed) ---
class UIInteractionOut(ORMModel):
    id: str
    workspace_id: str
    chat_id: str | None
    agent_run_id: str | None
    component_type: str
    data: dict
    prompt: str | None
    status: str
    response: dict | None
    blocking: bool
    created_at: datetime
    answered_at: datetime | None


class UIInteractionResponse(BaseModel):
    response: dict | None = None
    note: str | None = Field(default=None, max_length=2000)


# --- agents ---
class AgentVersionUpsert(BaseModel):
    instructions: str = Field(default="", max_length=100_000)
    config: dict = Field(default_factory=dict)


class AgentCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=4000)
    visibility: str = "private"
    icon: str | None = None
    instructions: str = ""
    config: dict = Field(default_factory=dict)
    template: str | None = None


class AgentUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    visibility: str | None = None
    status: str | None = None
    icon: str | None = None
    instructions: str | None = None
    config: dict | None = None


class AgentOut(ORMModel):
    id: str
    workspace_id: str
    owner_id: str
    name: str
    description: str
    visibility: str
    status: str
    published: bool
    current_version_id: str | None = None
    icon: str | None = None
    created_at: datetime
    updated_at: datetime


class AgentVersionOut(ORMModel):
    id: str
    agent_id: str
    version: int
    instructions: str
    config: dict
    created_by: str
    checksum: str
    created_at: datetime


class AgentDetailOut(AgentOut):
    version: AgentVersionOut | None = None


class TemplateOut(BaseModel):
    key: str
    name: str
    description: str
    instructions: str


class PlaygroundRunIn(BaseModel):
    message: str = Field(min_length=1, max_length=50_000)


class ToolPermissionOut(BaseModel):
    tool_ref: str
    name: str
    description: str
    allowed: bool
    requires_approval: bool
    source: str  # builtin | mcp | managed


class ToolPermissionUpsert(BaseModel):
    allowed: bool
    approval_mode: str = Field(default="always", pattern="^(always|never|default)$")


# --- skills ---
class SkillCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = ""
    content: str = Field(default="", max_length=200_000)
    category: str = Field(default="general_productivity", max_length=48)
    access: str = "private"
    allowed_tools: list[str] = Field(default_factory=list)


class SkillUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    content: str | None = Field(default=None, max_length=200_000)
    category: str | None = Field(default=None, max_length=48)
    access: str | None = None
    status: str | None = None
    allowed_tools: list[str] | None = None


class SkillOut(ORMModel):
    id: str
    workspace_id: str
    owner_id: str
    name: str
    description: str
    content: str = ""
    category: str = "general_productivity"
    source: str = "custom"
    allowed_tools: list[str] = Field(default_factory=list)
    access: str
    version: int
    status: str
    created_at: datetime
    updated_at: datetime


class SkillFileOut(ORMModel):
    id: str
    skill_id: str
    path: str
    mime_type: str
    size: int
    checksum: str


class SkillFileWrite(BaseModel):
    path: str = Field(min_length=1, max_length=500)
    content: str = Field(max_length=2_000_000)


class SkillValidation(BaseModel):
    valid: bool
    issues: list[str] = Field(default_factory=list)
    instructions: str = ""


# --- connectors / MCP ---
class ConnectorOut(ORMModel):
    provider: str
    display_name: str
    description: str
    category: str
    featured: bool
    scopes: list
    enabled: bool


class ConnectorAccountOut(ORMModel):
    id: str
    workspace_id: str
    provider: str
    display_name: str
    scopes: list
    status: str
    created_at: datetime


class CustomConnectorBase(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    short_description: str = Field(default="", max_length=500)
    description: str = Field(default="", max_length=20_000)
    category: str = Field(default="Productivity", max_length=48)
    logo_url: str = Field(default="", max_length=2000)
    documentation_url: str = Field(default="", max_length=2000)
    auth_method: str = Field(default="Bearer token", max_length=48)
    credential_label: str = Field(default="API Key", max_length=80)
    base_url: str = Field(default="", max_length=2000)
    test_method: str = Field(default="GET", max_length=12)
    test_path: str = Field(default="", max_length=2000)
    knowledge: list = Field(default_factory=list)
    enabled: bool = True


class CustomConnectorCreate(CustomConnectorBase):
    pass


class CustomConnectorUpdate(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=200)
    short_description: str | None = Field(default=None, max_length=500)
    description: str | None = Field(default=None, max_length=20_000)
    category: str | None = Field(default=None, max_length=48)
    logo_url: str | None = Field(default=None, max_length=2000)
    documentation_url: str | None = Field(default=None, max_length=2000)
    auth_method: str | None = Field(default=None, max_length=48)
    credential_label: str | None = Field(default=None, max_length=80)
    base_url: str | None = Field(default=None, max_length=2000)
    test_method: str | None = Field(default=None, max_length=12)
    test_path: str | None = Field(default=None, max_length=2000)
    knowledge: list | None = None
    enabled: bool | None = None


class CustomConnectorOut(ORMModel):
    id: str
    workspace_id: str
    name: str
    short_description: str
    description: str
    category: str
    logo_url: str
    documentation_url: str
    auth_method: str
    credential_label: str
    base_url: str
    test_method: str
    test_path: str
    knowledge: list
    enabled: bool
    created_at: datetime
    updated_at: datetime


class McpServerCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = ""
    transport: str = "streamable_http"
    endpoint: str = ""
    auth_token: str | None = None
    config: dict = Field(default_factory=dict)


class McpServerUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    endpoint: str | None = None
    auth_token: str | None = None
    config: dict | None = None
    status: str | None = None


class McpServerOut(ORMModel):
    id: str
    workspace_id: str
    name: str
    description: str
    transport: str
    endpoint: str
    status: str
    health: str
    auth_mode: str = "none"
    last_checked_at: datetime | None
    created_at: datetime


class McpToolOut(ORMModel):
    id: str
    server_id: str
    name: str
    description: str
    input_schema: dict
    enabled: bool
    requires_approval: bool


class McpToolUpdate(BaseModel):
    enabled: bool | None = None
    requires_approval: bool | None = None


class McpTestIn(BaseModel):
    tool_name: str | None = None
    arguments: dict = Field(default_factory=dict)


class McpConnectResult(BaseModel):
    """Result of adding/connecting a link: discovered tools or an OAuth redirect.

    Tokens, client secrets, code verifiers and state details are never returned.
    """

    server: McpServerOut
    auth_required: bool = False
    authorization_url: str | None = None
    tools: list[McpToolOut] = Field(default_factory=list)
    error: str | None = None


# --- platform-managed MCP (admin only) ---
class ManagedMcpConfigure(BaseModel):
    endpoint: str = Field(min_length=1, max_length=2000)
    auth_token: str | None = Field(default=None, max_length=8000)
    # Required for Drive + Colab. It is the session key that pairs one Colab
    # MCP with that account's Drive MCP.
    account_email: str | None = Field(default=None, max_length=320)
    session_label: str | None = Field(default=None, max_length=120)


class ManagedGoogleSessionCreate(BaseModel):
    account_email: str = Field(min_length=3, max_length=320)
    session_label: str | None = Field(default=None, max_length=120)


class ManagedMcpOptionOut(BaseModel):
    server_id: str
    provider: str
    session_key: str
    session_label: str | None = None
    account_email: str | None = None
    account_scoped: bool = False
    display_name: str
    description: str
    auth_required: bool
    shared_account_group: str | None = None
    configured: bool
    endpoint_configured: bool
    status: str
    health: str
    tool_count: int
    enabled_tool_count: int
    last_checked_at: datetime | None = None


class ManagedMcpToolOut(ORMModel):
    id: str
    server_id: str
    provider: str = ""
    session_key: str = ""
    name: str
    description: str
    input_schema: dict
    enabled: bool
    requires_approval: bool


class ManagedMcpToolUpdate(BaseModel):
    enabled: bool | None = None
    requires_approval: bool | None = None


class ManagedGoogleAccountOut(BaseModel):
    email: str
    providers: list[str]


class ManagedGoogleSessionOut(BaseModel):
    """One Colab session and the Drive MCP using the same Google account."""

    session_key: str
    account_email: str
    session_label: str | None = None
    colab: ManagedMcpOptionOut | None = None
    drive: ManagedMcpOptionOut | None = None


# --- admin sandboxes (owner-named Colab + Drive MCP pair for one Google account) ---
class SandboxMcpOut(BaseModel):
    """Write-only summary of one sandbox MCP. No endpoint or token is returned."""

    provider: str
    configured: bool = False
    tool_count: int = 0
    enabled_tool_count: int = 0
    status: str = "not_configured"


class SandboxOut(BaseModel):
    id: str
    name: str
    email: str
    status: str
    colab: SandboxMcpOut
    drive: SandboxMcpOut


class SandboxCreate(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    email: str = Field(min_length=3, max_length=320)


class SandboxMcpConnect(BaseModel):
    """A pasted MCP link. Auto-probed; tools are scanned before confirmation."""

    endpoint: str = Field(min_length=1, max_length=2000)
    auth_token: str | None = Field(default=None, max_length=8000)


class SandboxConnectResult(BaseModel):
    provider: str
    configured: bool = False
    auth_required: bool = False
    tools: list[ManagedMcpToolOut] = Field(default_factory=list)
    error: str | None = None


# --- admin sandbox runtimes (CPU runtimes inside a sandbox) ---
class SandboxRuntimeOut(BaseModel):
    id: str
    sandbox_id: str
    runtime_index: int
    cpu_count: int
    status: str
    current_job_id: str | None = None
    last_heartbeat_at: datetime | None = None
    capabilities: dict = Field(default_factory=dict)


class SandboxRuntimeCreate(BaseModel):
    sandbox_id: str
    runtime_index: int = Field(default=0, ge=0)
    cpu_count: int = Field(default=1, ge=1)
    capabilities: dict = Field(default_factory=dict)


class SandboxRuntimeUpdate(BaseModel):
    cpu_count: int | None = Field(default=None, ge=1)
    status: str | None = None
    capabilities: dict | None = None


class SandboxCapacityOut(BaseModel):
    sandbox_id: str
    sandbox_name: str
    runtime_count: int
    idle_count: int
    busy_count: int
    total_cpu: int
    available_cpu: int
    runtimes: list[SandboxRuntimeOut] = Field(default_factory=list)


# --- admin model management (keys are write-only) ---
class ModelEntryOut(BaseModel):
    id: str
    provider: str
    model_id: str
    display_name: str
    context_window: int = 0
    capabilities: dict = Field(default_factory=dict)
    pricing: dict = Field(default_factory=dict)
    enabled: bool = True
    is_default: bool = False
    available: bool = True
    last_seen_at: datetime | None = None
    unavailable_since: datetime | None = None
    source: str = "preset"


class ModelEntryCreate(BaseModel):
    model_id: str = Field(min_length=1, max_length=300)
    display_name: str | None = Field(default=None, max_length=200)
    context_window: int = Field(default=0, ge=0, le=10_000_000)


class ModelEntryUpdate(BaseModel):
    display_name: str | None = Field(default=None, max_length=200)
    enabled: bool | None = None
    is_default: bool | None = None


class ModelProviderOut(BaseModel):
    provider: str
    display_name: str
    description: str
    protocol: str
    base_url: str
    default_model: str = ""
    credential_configured: bool = False
    credential_source: str = "none"
    enabled: bool = False
    builtin: bool = True
    model_count: int = 0
    enabled_model_count: int = 0
    health: str = "unchecked"
    last_checked_at: datetime | None = None
    last_discovery_at: datetime | None = None
    last_discovery_error: str = ""
    config: dict = Field(default_factory=dict)
    models: list[ModelEntryOut] = Field(default_factory=list)


class ModelAlert(BaseModel):
    level: str  # warning | error
    provider: str
    model: str = ""
    message: str


class ModelManagementOut(BaseModel):
    providers: list[ModelProviderOut]
    default_provider: str | None = None
    default_model: str | None = None
    alerts: list[ModelAlert] = Field(default_factory=list)


class ModelProviderConfigure(BaseModel):
    display_name: str | None = Field(default=None, max_length=120)
    base_url: str | None = Field(default=None, max_length=2000)
    api_key: str | None = Field(default=None, max_length=8000)
    clear_api_key: bool = False
    protocol: str | None = Field(default=None, pattern="^(openai|anthropic|gemini)$")
    enabled: bool | None = None
    config: dict | None = None


class ModelDefaultSet(BaseModel):
    provider: str = Field(min_length=1, max_length=48)
    model: str = Field(min_length=1, max_length=300)


class ModelTestResult(BaseModel):
    provider: str
    model: str
    ok: bool
    latency_ms: int = 0
    content_preview: str = ""
    error: str | None = None


class StoragePolicyUpdate(BaseModel):
    # 0 means "never expire". The quota is discovered live from Supabase;
    # quota_bytes remains as a fallback for self-hosted/local development.
    retention_days: int | None = Field(default=None, ge=0, le=3650)
    quota_bytes: int | None = Field(default=None, ge=1024 * 1024, le=10 * 1024**4)


# --- user uploads (short object-storage retention) ---
class UploadedFileOut(ORMModel):
    id: str
    workspace_id: str
    storage_key: str
    file_name: str
    mime_type: str
    size: int
    status: str
    created_at: datetime
    expires_at: datetime | None = None
    download_url: str | None = None


class UploadPresignRequest(BaseModel):
    file_name: str = Field(min_length=1, max_length=255)
    mime_type: str = Field(default="application/octet-stream", max_length=200)
    size: int = Field(gt=0)


class UploadPresignOut(BaseModel):
    upload_id: str
    storage_key: str
    upload_url: str
    method: str
    headers: dict[str, str]
    expires_in: int


# --- knowledge ---
class KnowledgeSourceCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    source_type: str = "google_drive"
    provider: str = "google"
    selector: dict = Field(default_factory=dict)


class KnowledgeSourceOut(ORMModel):
    id: str
    workspace_id: str
    name: str
    source_type: str
    provider: str
    status: str
    selector: dict
    last_synced_at: datetime | None
    error: str | None
    created_at: datetime


class KnowledgeDocumentOut(ORMModel):
    id: str
    source_id: str
    external_id: str
    title: str
    mime_type: str
    link: str | None
    status: str
    modified_at: datetime | None


# --- schedules ---
class Recurrence(BaseModel):
    frequency: str = Field(pattern="^(hourly|daily|weekly|monthly|one_time)$")
    interval: int = Field(default=1, ge=1, le=90)
    hour: int = Field(default=9, ge=0, le=23)
    minute: int = Field(default=0, ge=0, le=59)
    weekday: int = Field(default=0, ge=0, le=6)  # 0 = Monday
    day_of_month: int = Field(default=1, ge=1, le=31)  # for monthly


class ScheduledTaskCreate(BaseModel):
    agent_id: str
    name: str = Field(min_length=1, max_length=200)
    description: str = ""
    prompt: str = Field(min_length=1, max_length=50_000)
    recurrence: Recurrence
    timezone: str = "UTC"
    enabled: bool = True
    pinned_version_id: str | None = None
    notification_preferences: dict = Field(default_factory=dict)


class ScheduledTaskUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    prompt: str | None = None
    recurrence: Recurrence | None = None
    timezone: str | None = None
    enabled: bool | None = None


class ScheduledTaskOut(ORMModel):
    id: str
    workspace_id: str
    agent_id: str
    name: str
    description: str
    prompt: str
    recurrence: dict
    timezone: str
    enabled: bool
    next_run_at: datetime | None
    last_run_at: datetime | None
    created_at: datetime


class ScheduledTaskRunOut(ORMModel):
    id: str
    task_id: str
    scheduled_at: datetime
    started_at: datetime | None
    finished_at: datetime | None
    status: str
    summary: str
    error: str | None


# --- approvals / usage / audit ---
class ApprovalOut(ORMModel):
    id: str
    workspace_id: str
    agent_run_id: str | None
    tool_call_id: str | None
    action: str
    description: str
    status: str
    created_at: datetime


class ApprovalDecision(BaseModel):
    approve: bool


class ToolCallOut(ORMModel):
    id: str
    agent_run_id: str
    tool_name: str
    arguments: dict
    status: str
    result: dict
    created_at: datetime


class AutomationCreate(BaseModel):
    agent_id: str
    name: str = Field(min_length=1, max_length=200)
    description: str = ""
    prompt: str = Field(min_length=1, max_length=50_000)
    recurrence: Recurrence
    timezone: str = "UTC"
    enabled: bool = True
    pinned_version_id: str | None = None
    notification_preferences: dict = Field(default_factory=dict)
    missed_run_policy: str = Field(default="skip", pattern="^(skip|retry|queue)$")
    max_retries: int = Field(default=3, ge=0, le=10)
    retry_delay_seconds: int = Field(default=300, ge=0, le=86400)


class AutomationUpdate(BaseModel):
    name: str | None = None
    description: str | None = None
    prompt: str | None = None
    recurrence: Recurrence | None = None
    timezone: str | None = None
    enabled: bool | None = None
    notification_preferences: dict | None = None
    missed_run_policy: str | None = Field(default=None, pattern="^(skip|retry|queue)$")
    max_retries: int | None = Field(default=None, ge=0, le=10)
    retry_delay_seconds: int | None = Field(default=None, ge=0, le=86400)


class AutomationOut(ORMModel):
    id: str
    workspace_id: str
    owner_id: str
    agent_id: str
    name: str
    description: str
    prompt: str
    recurrence: dict
    timezone: str
    enabled: bool
    next_run_at: datetime | None
    last_run_at: datetime | None
    notification_preferences: dict
    missed_run_policy: str
    max_retries: int
    retry_delay_seconds: int
    created_at: datetime
    updated_at: datetime


class AutomationRunOut(ORMModel):
    id: str
    automation_id: str
    workspace_id: str
    agent_run_id: str | None
    scheduled_at: datetime
    started_at: datetime | None
    finished_at: datetime | None
    status: str
    summary: str
    error: str | None
    retry_count: int


class AutomationEventOut(ORMModel):
    id: str
    automation_run_id: str
    workspace_id: str
    seq: int
    type: str
    payload: dict
    created_at: datetime


# --- internal scheduler dispatch (control plane -> backend) ---
class SchedulerDispatchIn(BaseModel):
    automation_id: str
    idempotency_key: str
    scheduled_at: datetime


class SchedulerDispatchOut(BaseModel):
    ok: bool
    automation_run_id: str | None = None
    status: str | None = None
    error: str | None = None


AgentDetailOut.model_rebuild()


# --- admin-managed GitHub repository/account configuration (write-only token) ---
class AdminGitHubConfigInput(BaseModel):
    admin_login: str = ""
    repository: str = ""
    email: str = ""
    token: str | None = None


class AdminGitHubConfigPublic(BaseModel):
    configured: bool = False
    source: str = "env"
    admin_login: str | None = None
    email: str | None = None
    repository: str = ""
    repository_private: bool | None = None
    repository_default_branch: str | None = None
    repository_html_url: str | None = None
    repository_permissions: dict[str, bool] | None = None
    token_configured: bool = False
    token_write_only: bool = True
    validated_at: str | None = None
    created_at: str | None = None
    updated_at: str | None = None
    deploy_accounts_configured: int = 0
    admin_account_cannot_deploy: bool = True


class AdminGitHubConfigGetOut(BaseModel):
    ok: bool = True
    config: AdminGitHubConfigPublic


class AdminGitHubConfigSaveOut(AdminGitHubConfigGetOut):
    repository_access_verified: bool = True
    token_write_only: bool = True


class AdminGitHubConfigDeleteOut(AdminGitHubConfigGetOut):
    deleted: bool = False
