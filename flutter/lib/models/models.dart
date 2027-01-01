/// API response models. All JSON is treated as untrusted data: only typed fields
/// are exposed, and no field is ever interpreted as an instruction.
String _str(dynamic value, [String fallback = '']) =>
    value is String ? value : (value == null ? fallback : value.toString());

String? _strOrNull(dynamic value) => value == null ? null : value.toString();

Map<String, dynamic> _map(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

List<dynamic> _list(dynamic value) => value is List ? List<dynamic>.from(value) : <dynamic>[];

DateTime? _date(dynamic value) =>
    value == null ? null : DateTime.tryParse(value.toString())?.toLocal();

bool _bool(dynamic value, [bool fallback = false]) => value is bool ? value : fallback;

int _int(dynamic value, [int fallback = 0]) =>
    value is int ? value : (value is num ? value.toInt() : fallback);

int? _intOrNull(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

bool? _boolOrNull(dynamic value) {
  if (value is bool) return value;
  if (value is String) {
    if (value.toLowerCase() == 'true') return true;
    if (value.toLowerCase() == 'false') return false;
  }
  return null;
}

Map<String, bool> _boolMap(dynamic value) {
  if (value is! Map) return const <String, bool>{};
  final out = <String, bool>{};
  value.forEach((key, item) {
    if (item is bool) out[key.toString()] = item;
  });
  return out;
}

Map<String, String> _stringMap(dynamic value) {
  if (value is! Map) return const <String, String>{};
  final out = <String, String>{};
  value.forEach((key, item) {
    if (item != null) out[key.toString()] = item.toString();
  });
  return out;
}

class Profile {
  Profile({required this.id, this.displayName, this.avatarUrl, this.preferences = const {}});

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
        id: _str(json['id']),
        displayName: _strOrNull(json['display_name']),
        avatarUrl: _strOrNull(json['avatar_url']),
        preferences: _map(json['preferences']),
      );

  final String id;
  final String? displayName;
  final String? avatarUrl;
  final Map<String, dynamic> preferences;

  String get appearance => _str(preferences['appearance'], 'system');
}

class ApiKey {
  ApiKey({
    required this.id,
    required this.name,
    required this.keyPrefix,
    this.createdAt,
    this.lastUsedAt,
    this.expiresAt,
    this.revoked = false,
    this.key,
  });

  factory ApiKey.fromJson(Map<String, dynamic> json) => ApiKey(
        id: _str(json['id']),
        name: _str(json['name']),
        keyPrefix: _str(json['key_prefix']),
        createdAt: _date(json['created_at']),
        lastUsedAt: _date(json['last_used_at']),
        expiresAt: _date(json['expires_at']),
        revoked: _bool(json['revoked']),
        key: _strOrNull(json['key']),
      );

  final String id;
  final String name;
  final String keyPrefix;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;
  final DateTime? expiresAt;
  final bool revoked;

  /// Plaintext value, present only in the one-time creation response.
  final String? key;
}

class Organisation {
  Organisation({required this.id, required this.name, required this.ownerId});

  factory Organisation.fromJson(Map<String, dynamic> json) => Organisation(
        id: _str(json['id']),
        name: _str(json['name'], 'Organisation'),
        ownerId: _str(json['owner_id']),
      );

  final String id;
  final String name;
  final String ownerId;
}

class Workspace {
  Workspace({
    required this.id,
    required this.organisationId,
    required this.name,
    required this.slug,
  });

  factory Workspace.fromJson(Map<String, dynamic> json) => Workspace(
        id: _str(json['id']),
        organisationId: _str(json['organisation_id']),
        name: _str(json['name'], 'Workspace'),
        slug: _str(json['slug']),
      );

  final String id;
  final String organisationId;
  final String name;
  final String slug;
}

class Chat {
  Chat({
    required this.id,
    required this.workspaceId,
    required this.title,
    this.agentId,
    this.ownerId,
    this.pinned = false,
    this.archived = false,
    this.unread = false,
    this.icon = '',
    this.createdAt,
    this.updatedAt,
  });

  factory Chat.fromJson(Map<String, dynamic> json) => Chat(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        title: _str(json['title'], 'New chat'),
        agentId: _strOrNull(json['agent_id']),
        ownerId: _strOrNull(json['owner_id']),
        pinned: _bool(json['pinned']),
        archived: _bool(json['archived']),
        unread: _bool(json['unread']),
        icon: _str(json['icon']),
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
      );

  final String id;
  final String workspaceId;
  final String title;
  final String? agentId;
  final String? ownerId;
  final bool pinned;
  final bool archived;
  final bool unread;
  final String icon;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Chat copyWith({
    String? title,
    bool? pinned,
    bool? archived,
    bool? unread,
    String? icon,
  }) =>
      Chat(
        id: id,
        workspaceId: workspaceId,
        title: title ?? this.title,
        agentId: agentId,
        ownerId: ownerId,
        pinned: pinned ?? this.pinned,
        archived: archived ?? this.archived,
        unread: unread ?? this.unread,
        icon: icon ?? this.icon,
        createdAt: createdAt,
        updatedAt: updatedAt,
      );
}

class ChatMessage {
  ChatMessage({
    required this.id,
    required this.chatId,
    required this.role,
    required this.content,
    this.status = 'completed',
    this.context = const {},
    this.agentRunId,
    this.createdAt,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: _str(json['id']),
        chatId: _str(json['chat_id']),
        role: _str(json['role']),
        content: _str(json['content']),
        status: _str(json['status'], 'completed'),
        context: _map(json['context']),
        agentRunId: _strOrNull(json['agent_run_id']),
        createdAt: _date(json['created_at']),
      );

  final String id;
  final String chatId;
  final String role;
  final String content;
  final String status;
  final Map<String, dynamic> context;
  final String? agentRunId;
  final DateTime? createdAt;

  bool get isTool => role == 'tool';

  /// A dynamic-UI message: the spec lives in [context] (see [UIInteraction]).
  bool get isUi => role == 'ui';
}

class AgentRun {
  AgentRun({
    required this.id,
    required this.status,
    this.chatId,
    this.error,
    this.usage = const {},
    this.finishedAt,
  });

  factory AgentRun.fromJson(Map<String, dynamic> json) => AgentRun(
        id: _str(json['id']),
        status: _str(json['status'], 'queued'),
        chatId: _strOrNull(json['chat_id']),
        error: _strOrNull(json['error']),
        usage: _map(json['usage']),
        finishedAt: _date(json['finished_at']),
      );

  final String id;
  final String status;
  final String? chatId;
  final String? error;
  final Map<String, dynamic> usage;
  final DateTime? finishedAt;

  bool get isTerminal => const {'completed', 'failed', 'cancelled'}.contains(status);
}

class AgentVersion {
  AgentVersion({
    required this.id,
    required this.version,
    required this.instructions,
    this.config = const {},
    this.checksum = '',
    this.createdAt,
  });

  factory AgentVersion.fromJson(Map<String, dynamic> json) => AgentVersion(
        id: _str(json['id']),
        version: _int(json['version'], 1),
        instructions: _str(json['instructions']),
        config: _map(json['config']),
        checksum: _str(json['checksum']),
        createdAt: _date(json['created_at']),
      );

  final String id;
  final int version;
  final String instructions;
  final Map<String, dynamic> config;
  final String checksum;
  final DateTime? createdAt;
}

class Agent {
  Agent({
    required this.id,
    required this.workspaceId,
    required this.name,
    required this.description,
    this.visibility = 'private',
    this.status = 'draft',
    this.published = false,
    this.icon,
    this.currentVersionId,
    this.version,
    this.createdAt,
    this.updatedAt,
  });

  factory Agent.fromJson(Map<String, dynamic> json) => Agent(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        name: _str(json['name'], 'Untitled agent'),
        description: _str(json['description']),
        visibility: _str(json['visibility'], 'private'),
        status: _str(json['status'], 'draft'),
        published: _bool(json['published']),
        icon: _strOrNull(json['icon']),
        currentVersionId: _strOrNull(json['current_version_id']),
        version: json['version'] is Map
            ? AgentVersion.fromJson(_map(json['version']))
            : null,
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
      );

  final String id;
  final String workspaceId;
  final String name;
  final String description;
  final String visibility;
  final String status;
  final bool published;
  final String? icon;
  final String? currentVersionId;
  final AgentVersion? version;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  String get instructions => version?.instructions ?? '';
}

class AgentTemplate {
  AgentTemplate({
    required this.key,
    required this.name,
    required this.description,
    required this.instructions,
  });

  factory AgentTemplate.fromJson(Map<String, dynamic> json) => AgentTemplate(
        key: _str(json['key']),
        name: _str(json['name']),
        description: _str(json['description']),
        instructions: _str(json['instructions']),
      );

  final String key;
  final String name;
  final String description;
  final String instructions;
}

class ToolPermission {
  ToolPermission({
    required this.toolRef,
    required this.name,
    required this.description,
    required this.allowed,
    required this.requiresApproval,
    required this.source,
  });

  factory ToolPermission.fromJson(Map<String, dynamic> json) => ToolPermission(
        toolRef: _str(json['tool_ref']),
        name: _str(json['name']),
        description: _str(json['description']),
        allowed: _bool(json['allowed']),
        requiresApproval: _bool(json['requires_approval']),
        source: _str(json['source']),
      );

  final String toolRef;
  final String name;
  final String description;
  final bool allowed;
  final bool requiresApproval;
  final String source;
}

class Skill {
  Skill({
    required this.id,
    required this.workspaceId,
    required this.name,
    required this.description,
    this.content = '',
    this.category = 'general_productivity',
    this.source = 'custom',
    this.allowedTools = const <String>[],
    this.access = 'private',
    this.version = 1,
    this.status = 'draft',
    this.ownerId = '',
  });

  factory Skill.fromJson(Map<String, dynamic> json) => Skill(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        ownerId: _str(json['owner_id']),
        name: _str(json['name'], 'Untitled skill'),
        description: _str(json['description']),
        content: _str(json['content']),
        category: _str(json['category'], 'general_productivity'),
        source: _str(json['source'], 'custom'),
        allowedTools: (json['allowed_tools'] as List? ?? const <dynamic>[])
            .map((item) => item.toString())
            .toList(),
        access: _str(json['access'], 'private'),
        version: _int(json['version'], 1),
        status: _str(json['status'], 'draft'),
      );

  final String id;
  final String workspaceId;
  final String ownerId;
  final String name;
  final String description;
  final String content;
  final String category;
  final String source;
  final List<String> allowedTools;
  final String access;
  final int version;
  final String status;
}

class SkillFile {
  SkillFile({
    required this.id,
    required this.skillId,
    required this.path,
    required this.size,
    this.mimeType = 'text/plain',
    this.checksum = '',
    this.content,
  });

  factory SkillFile.fromJson(Map<String, dynamic> json) => SkillFile(
        id: _str(json['id']),
        skillId: _str(json['skill_id']),
        path: _str(json['path']),
        mimeType: _str(json['mime_type'], 'text/plain'),
        size: _int(json['size']),
        checksum: _str(json['checksum']),
      );

  final String id;
  final String skillId;
  final String path;
  final String mimeType;
  final int size;
  final String checksum;
  final String? content;

  SkillFile withContent(String value) => SkillFile(
        id: id,
        skillId: skillId,
        path: path,
        mimeType: mimeType,
        size: size,
        checksum: checksum,
        content: value,
      );
}

class SkillValidation {
  SkillValidation({required this.valid, required this.issues, this.instructions = ''});

  factory SkillValidation.fromJson(Map<String, dynamic> json) => SkillValidation(
        valid: _bool(json['valid']),
        issues: _list(json['issues']).map((e) => e.toString()).toList(),
        instructions: _str(json['instructions']),
      );

  final bool valid;
  final List<String> issues;
  final String instructions;
}

class Connector {
  Connector({
    required this.provider,
    required this.displayName,
    required this.description,
    required this.category,
    required this.featured,
    required this.scopes,
    required this.enabled,
  });

  factory Connector.fromJson(Map<String, dynamic> json) => Connector(
        provider: _str(json['provider']),
        displayName: _str(json['display_name']),
        description: _str(json['description']),
        category: _str(json['category'], 'Data'),
        featured: _bool(json['featured']),
        scopes: _list(json['scopes']).map((e) => e.toString()).toList(),
        enabled: _bool(json['enabled']),
      );

  final String provider;
  final String displayName;
  final String description;
  final String category;
  final bool featured;
  final List<String> scopes;
  final bool enabled;
}

class CustomConnector {
  CustomConnector({
    required this.id,
    required this.workspaceId,
    required this.name,
    this.shortDescription = '',
    this.description = '',
    this.category = 'Productivity',
    this.logoUrl = '',
    this.documentationUrl = '',
    this.authMethod = 'Bearer token',
    this.credentialLabel = 'API Key',
    this.baseUrl = '',
    this.testMethod = 'GET',
    this.testPath = '',
    this.knowledge = const <Map<String, dynamic>>[],
    this.enabled = true,
  });

  factory CustomConnector.fromJson(Map<String, dynamic> json) => CustomConnector(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        name: _str(json['name'], 'Custom connector'),
        shortDescription: _str(json['short_description']),
        description: _str(json['description']),
        category: _str(json['category'], 'Productivity'),
        logoUrl: _str(json['logo_url']),
        documentationUrl: _str(json['documentation_url']),
        authMethod: _str(json['auth_method'], 'Bearer token'),
        credentialLabel: _str(json['credential_label'], 'API Key'),
        baseUrl: _str(json['base_url']),
        testMethod: _str(json['test_method'], 'GET'),
        testPath: _str(json['test_path']),
        knowledge: _list(json['knowledge'])
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList(),
        enabled: _bool(json['enabled'], true),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'short_description': shortDescription,
        'description': description,
        'category': category,
        'logo_url': logoUrl,
        'documentation_url': documentationUrl,
        'auth_method': authMethod,
        'credential_label': credentialLabel,
        'base_url': baseUrl,
        'test_method': testMethod,
        'test_path': testPath,
        'knowledge': knowledge,
        'enabled': enabled,
      };

  final String id;
  final String workspaceId;
  final String name;
  final String shortDescription;
  final String description;
  final String category;
  final String logoUrl;
  final String documentationUrl;
  final String authMethod;
  final String credentialLabel;
  final String baseUrl;
  final String testMethod;
  final String testPath;
  final List<Map<String, dynamic>> knowledge;
  final bool enabled;
}

class ConnectorAccount {
  ConnectorAccount({
    required this.id,
    required this.workspaceId,
    required this.provider,
    required this.status,
    required this.scopes,
    this.displayName = '',
  });

  factory ConnectorAccount.fromJson(Map<String, dynamic> json) => ConnectorAccount(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        provider: _str(json['provider']),
        status: _str(json['status']),
        displayName: _str(json['display_name']),
        scopes: _list(json['scopes']).map((e) => e.toString()).toList(),
      );

  final String id;
  final String workspaceId;
  final String provider;
  final String status;
  final String displayName;
  final List<String> scopes;
}

class McpServer {
  McpServer({
    required this.id,
    required this.name,
    required this.endpoint,
    this.description = '',
    this.status = 'draft',
    this.health = 'unchecked',
    this.transport = 'streamable_http',
    this.authMode = 'none',
    this.lastCheckedAt,
  });

  factory McpServer.fromJson(Map<String, dynamic> json) => McpServer(
        id: _str(json['id']),
        name: _str(json['name']),
        endpoint: _str(json['endpoint']),
        description: _str(json['description']),
        status: _str(json['status'], 'draft'),
        health: _str(json['health'], 'unchecked'),
        transport: _str(json['transport'], 'streamable_http'),
        authMode: _str(json['auth_mode'], 'none'),
        lastCheckedAt: _date(json['last_checked_at']),
      );

  final String id;
  final String name;
  final String endpoint;
  final String description;
  final String status;
  final String health;
  final String transport;
  /// none | bearer | oauth — tokens are always held by the backend.
  final String authMode;
  final DateTime? lastCheckedAt;
}

class McpConnectResult {
  McpConnectResult({
    required this.server,
    this.authRequired = false,
    this.authorizationUrl,
    this.tools = const <McpTool>[],
    this.error,
  });

  factory McpConnectResult.fromJson(Map<String, dynamic> json) => McpConnectResult(
        server: McpServer.fromJson((json['server'] as Map).cast<String, dynamic>()),
        authRequired: _bool(json['auth_required']),
        authorizationUrl: json['authorization_url'] as String?,
        tools: (json['tools'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(McpTool.fromJson)
            .toList(),
        error: json['error'] as String?,
      );

  final McpServer server;
  final bool authRequired;
  final String? authorizationUrl;
  final List<McpTool> tools;
  final String? error;
}

class McpTool {
  McpTool({
    required this.id,
    required this.serverId,
    required this.name,
    required this.description,
    this.enabled = false,
    this.requiresApproval = true,
    this.inputSchema = const {},
  });

  factory McpTool.fromJson(Map<String, dynamic> json) => McpTool(
        id: _str(json['id']),
        serverId: _str(json['server_id']),
        name: _str(json['name']),
        description: _str(json['description']),
        enabled: _bool(json['enabled']),
        requiresApproval: _bool(json['requires_approval'], true),
        inputSchema: _map(json['input_schema']),
      );

  final String id;
  final String serverId;
  final String name;
  final String description;
  final bool enabled;
  final bool requiresApproval;
  final Map<String, dynamic> inputSchema;
}

class KnowledgeSource {
  KnowledgeSource({
    required this.id,
    required this.name,
    required this.provider,
    required this.sourceType,
    this.status = 'pending',
    this.selector = const {},
    this.lastSyncedAt,
    this.error,
  });

  factory KnowledgeSource.fromJson(Map<String, dynamic> json) => KnowledgeSource(
        id: _str(json['id']),
        name: _str(json['name']),
        provider: _str(json['provider']),
        sourceType: _str(json['source_type']),
        status: _str(json['status'], 'pending'),
        selector: _map(json['selector']),
        lastSyncedAt: _date(json['last_synced_at']),
        error: _strOrNull(json['error']),
      );

  final String id;
  final String name;
  final String provider;
  final String sourceType;
  final String status;
  final Map<String, dynamic> selector;
  final DateTime? lastSyncedAt;
  final String? error;

  List<String> get fileIds =>
      _list(selector['file_ids']).map((e) => e.toString()).toList();
}

class KnowledgeDocument {
  KnowledgeDocument({
    required this.id,
    required this.sourceId,
    required this.title,
    required this.status,
    this.externalId = '',
    this.mimeType = 'text/plain',
    this.link,
  });

  factory KnowledgeDocument.fromJson(Map<String, dynamic> json) => KnowledgeDocument(
        id: _str(json['id']),
        sourceId: _str(json['source_id']),
        title: _str(json['title'], 'Untitled'),
        status: _str(json['status']),
        externalId: _str(json['external_id']),
        mimeType: _str(json['mime_type'], 'text/plain'),
        link: _strOrNull(json['link']),
      );

  final String id;
  final String sourceId;
  final String title;
  final String status;
  final String externalId;
  final String mimeType;
  final String? link;
}

class ScheduledTask {
  ScheduledTask({
    required this.id,
    required this.name,
    required this.prompt,
    required this.agentId,
    required this.recurrence,
    required this.timezone,
    this.enabled = true,
    this.nextRunAt,
    this.lastRunAt,
    this.description = '',
  });

  factory ScheduledTask.fromJson(Map<String, dynamic> json) => ScheduledTask(
        id: _str(json['id']),
        name: _str(json['name']),
        prompt: _str(json['prompt']),
        agentId: _str(json['agent_id']),
        recurrence: _map(json['recurrence']),
        timezone: _str(json['timezone'], 'UTC'),
        enabled: _bool(json['enabled'], true),
        nextRunAt: _date(json['next_run_at']),
        lastRunAt: _date(json['last_run_at']),
        description: _str(json['description']),
      );

  final String id;
  final String name;
  final String prompt;
  final String agentId;
  final Map<String, dynamic> recurrence;
  final String timezone;
  final bool enabled;
  final DateTime? nextRunAt;
  final DateTime? lastRunAt;
  final String description;

  String get scheduleLabel {
    final frequency = _str(recurrence['frequency'], 'daily');
    final interval = _int(recurrence['interval'], 1);
    final hour = _int(recurrence['hour'], 9).toString().padLeft(2, '0');
    final minute = _int(recurrence['minute'], 0).toString().padLeft(2, '0');
    return '$frequency every $interval at $hour:$minute ($timezone)';
  }
}

class ScheduledTaskRun {
  ScheduledTaskRun({
    required this.id,
    required this.taskId,
    required this.status,
    required this.scheduledAt,
    this.summary = '',
    this.error,
    this.finishedAt,
  });

  factory ScheduledTaskRun.fromJson(Map<String, dynamic> json) => ScheduledTaskRun(
        id: _str(json['id']),
        taskId: _str(json['task_id']),
        status: _str(json['status']),
        scheduledAt: _date(json['scheduled_at']) ?? DateTime.now(),
        summary: _str(json['summary']),
        error: _strOrNull(json['error']),
        finishedAt: _date(json['finished_at']),
      );

  final String id;
  final String taskId;
  final String status;
  final DateTime scheduledAt;
  final String summary;
  final String? error;
  final DateTime? finishedAt;
}

class Automation {
  Automation({
    required this.id,
    required this.name,
    required this.prompt,
    required this.agentId,
    required this.recurrence,
    required this.timezone,
    this.enabled = true,
    this.nextRunAt,
    this.lastRunAt,
    this.description = '',
    this.notificationPreferences = const {},
    this.missedRunPolicy = 'skip',
    this.maxRetries = 3,
    this.retryDelaySeconds = 300,
  });

  factory Automation.fromJson(Map<String, dynamic> json) => Automation(
        id: _str(json['id']),
        name: _str(json['name']),
        prompt: _str(json['prompt']),
        agentId: _str(json['agent_id']),
        recurrence: _map(json['recurrence']),
        timezone: _str(json['timezone'], 'UTC'),
        enabled: _bool(json['enabled'], true),
        nextRunAt: _date(json['next_run_at']),
        lastRunAt: _date(json['last_run_at']),
        description: _str(json['description']),
        notificationPreferences: _map(json['notification_preferences']),
        missedRunPolicy: _str(json['missed_run_policy'], 'skip'),
        maxRetries: _int(json['max_retries'], 3),
        retryDelaySeconds: _int(json['retry_delay_seconds'], 300),
      );

  final String id;
  final String name;
  final String prompt;
  final String agentId;
  final Map<String, dynamic> recurrence;
  final String timezone;
  final bool enabled;
  final DateTime? nextRunAt;
  final DateTime? lastRunAt;
  final String description;
  final Map<String, dynamic> notificationPreferences;
  final String missedRunPolicy;
  final int maxRetries;
  final int retryDelaySeconds;

  String get scheduleLabel {
    final frequency = _str(recurrence['frequency'], 'daily');
    final interval = _int(recurrence['interval'], 1);
    final hour = _int(recurrence['hour'], 9).toString().padLeft(2, '0');
    final minute = _int(recurrence['minute'], 0).toString().padLeft(2, '0');
    final dayOfMonth = _int(recurrence['day_of_month'], 1);
    if (frequency == 'monthly') {
      return '$frequency every $interval months on day $dayOfMonth at $hour:$minute ($timezone)';
    }
    if (frequency == 'one_time') {
      return 'One-time at $hour:$minute ($timezone)';
    }
    return '$frequency every $interval at $hour:$minute ($timezone)';
  }

  bool get isDue {
    if (!enabled || nextRunAt == null) return false;
    return nextRunAt!.isBefore(DateTime.now());
  }
}

class AutomationRun {
  AutomationRun({
    required this.id,
    required this.automationId,
    required this.status,
    required this.scheduledAt,
    this.summary = '',
    this.error,
    this.startedAt,
    this.finishedAt,
    this.retryCount = 0,
  });

  factory AutomationRun.fromJson(Map<String, dynamic> json) => AutomationRun(
        id: _str(json['id']),
        automationId: _str(json['automation_id']),
        status: _str(json['status']),
        scheduledAt: _date(json['scheduled_at']) ?? DateTime.now(),
        summary: _str(json['summary']),
        error: _strOrNull(json['error']),
        startedAt: _date(json['started_at']),
        finishedAt: _date(json['finished_at']),
        retryCount: _int(json['retry_count'], 0),
      );

  final String id;
  final String automationId;
  final String status;
  final DateTime scheduledAt;
  final String summary;
  final String? error;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final int retryCount;

  bool get isCompleted => status == 'completed';
  bool get isFailed => status == 'failed';
  bool get isRunning => status == 'running';
  bool get isQueued => status == 'queued';
}

class Approval {
  Approval({
    required this.id,
    required this.workspaceId,
    required this.action,
    required this.description,
    this.status = 'pending',
    this.agentRunId,
    this.createdAt,
  });

  factory Approval.fromJson(Map<String, dynamic> json) => Approval(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        action: _str(json['action']),
        description: _str(json['description'], 'Approval required'),
        status: _str(json['status'], 'pending'),
        agentRunId: _strOrNull(json['agent_run_id']),
        createdAt: _date(json['created_at']),
      );

  final String id;
  final String workspaceId;
  final String action;
  final String description;
  final String status;
  final String? agentRunId;
  final DateTime? createdAt;
}

/// A dynamic UI interaction requested by an agent. [response] is redacted
/// server-side: secret field values arrive as "[STORED]" placeholders and
/// plaintext secrets never reach the client.
class UIInteraction {
  UIInteraction({
    required this.id,
    this.workspaceId = '',
    required this.componentType,
    this.status = 'pending',
    this.chatId,
    this.agentRunId,
    this.prompt,
    this.data = const {},
    this.response,
    this.blocking = true,
    this.createdAt,
    this.answeredAt,
  });

  factory UIInteraction.fromJson(Map<String, dynamic> json) => UIInteraction(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        componentType: _str(json['component_type']),
        status: _str(json['status'], 'pending'),
        chatId: _strOrNull(json['chat_id']),
        agentRunId: _strOrNull(json['agent_run_id']),
        prompt: _strOrNull(json['prompt']),
        data: _map(json['data']),
        response: json['response'] is Map ? _map(json['response']) : null,
        blocking: _bool(json['blocking'], true),
        createdAt: _date(json['created_at']),
        answeredAt: _date(json['answered_at']),
      );

  /// Reads the spec persisted in a role=="ui" ChatMessage.context
  /// (interaction_id, component_type, data, prompt, status, response).
  factory UIInteraction.fromMessageContext(Map<String, dynamic> context) => UIInteraction(
        id: _str(context['interaction_id']),
        componentType: _str(context['component_type']),
        status: _str(context['status'], 'pending'),
        prompt: _strOrNull(context['prompt']),
        data: _map(context['data']),
        response: context['response'] is Map ? _map(context['response']) : null,
        blocking: _bool(context['blocking'], true),
      );

  final String id;
  final String workspaceId;
  final String componentType;
  final String status;
  final String? chatId;
  final String? agentRunId;
  final String? prompt;
  final Map<String, dynamic> data;
  final Map<String, dynamic>? response;
  final bool blocking;
  final DateTime? createdAt;
  final DateTime? answeredAt;

  bool get isPending => status == 'pending';

  bool get isResolved => const {'answered', 'dismissed', 'expired'}.contains(status);
}

class UsageSummary {
  UsageSummary({
    required this.events,
    required this.units,
    required this.estimatedCostUsd,
    required this.items,
    this.provider = 'nvidia',
  });

  factory UsageSummary.fromJson(Map<String, dynamic> json) => UsageSummary(
        events: _int(json['events']),
        units: _int(json['units']),
        estimatedCostUsd: (json['estimated_cost_usd'] as num?)?.toDouble() ?? 0,
        items: _list(json['items']).whereType<Map>().toList(),
        provider: _str(json['provider'], 'nvidia'),
      );

  final int events;
  final int units;
  final double estimatedCostUsd;
  final List<dynamic> items;
  final String provider;
}

/// Platform MCP option returned by /api/v1/admin/managed-mcp.
/// Endpoints and tokens are write-only and are never present here.
class ManagedMcpOption {
  ManagedMcpOption({
    this.serverId = '',
    this.sessionKey = 'default',
    this.sessionLabel,
    this.accountEmail,
    this.accountScoped = false,
    required this.provider,
    required this.displayName,
    required this.description,
    required this.authRequired,
    required this.configured,
    required this.status,
    required this.health,
    required this.toolCount,
    required this.enabledToolCount,
    this.sharedAccountGroup,
    this.lastCheckedAt,
  });

  factory ManagedMcpOption.fromJson(Map<String, dynamic> json) => ManagedMcpOption(
        serverId: _str(json['server_id']),
        sessionKey: _str(json['session_key'], 'default'),
        sessionLabel: _strOrNull(json['session_label']),
        accountEmail: _strOrNull(json['account_email']),
        accountScoped: _bool(json['account_scoped']),
        provider: _str(json['provider']),
        displayName: _str(json['display_name'], 'MCP server'),
        description: _str(json['description']),
        authRequired: _bool(json['auth_required']),
        configured: _bool(json['configured']),
        status: _str(json['status'], 'not_configured'),
        health: _str(json['health'], 'unchecked'),
        toolCount: _int(json['tool_count']),
        enabledToolCount: _int(json['enabled_tool_count']),
        sharedAccountGroup: _strOrNull(json['shared_account_group']),
        lastCheckedAt: _date(json['last_checked_at']),
      );

  final String serverId;
  final String sessionKey;
  final String? sessionLabel;
  final String? accountEmail;
  final bool accountScoped;
  final String provider;
  final String displayName;
  final String description;
  final bool authRequired;
  final bool configured;
  final String status;
  final String health;
  final int toolCount;
  final int enabledToolCount;
  final String? sharedAccountGroup;
  final DateTime? lastCheckedAt;

  bool get isActive => status == 'active';

  ManagedMcpOption copyWith({
    bool? configured,
    String? status,
    int? toolCount,
    int? enabledToolCount,
  }) =>
      ManagedMcpOption(
        serverId: serverId,
        sessionKey: sessionKey,
        sessionLabel: sessionLabel,
        accountEmail: accountEmail,
        accountScoped: accountScoped,
        provider: provider,
        displayName: displayName,
        description: description,
        authRequired: authRequired,
        configured: configured ?? this.configured,
        status: status ?? this.status,
        health: health,
        toolCount: toolCount ?? this.toolCount,
        enabledToolCount: enabledToolCount ?? this.enabledToolCount,
        sharedAccountGroup: sharedAccountGroup,
        lastCheckedAt: lastCheckedAt,
      );
}

class ManagedMcpTool {
  ManagedMcpTool({
    required this.id,
    required this.serverId,
    required this.name,
    required this.description,
    required this.enabled,
    required this.requiresApproval,
    this.provider = '',
    this.sessionKey = '',
    this.inputSchema = const {},
  });

  factory ManagedMcpTool.fromJson(Map<String, dynamic> json) => ManagedMcpTool(
        id: _str(json['id']),
        serverId: _str(json['server_id']),
        name: _str(json['name']),
        description: _str(json['description']),
        enabled: _bool(json['enabled'], true),
        requiresApproval: _bool(json['requires_approval'], true),
        provider: _str(json['provider']),
        sessionKey: _str(json['session_key']),
        inputSchema: _map(json['input_schema']),
      );

  ManagedMcpTool copyWith({bool? enabled, bool? requiresApproval}) => ManagedMcpTool(
        id: id,
        serverId: serverId,
        name: name,
        description: description,
        enabled: enabled ?? this.enabled,
        requiresApproval: requiresApproval ?? this.requiresApproval,
        provider: provider,
        sessionKey: sessionKey,
        inputSchema: inputSchema,
      );

  final String id;
  final String serverId;
  final String name;
  final String description;
  final bool enabled;
  final bool requiresApproval;
  final String provider;
  final String sessionKey;
  final Map<String, dynamic> inputSchema;
}

class ManagedGoogleAccount {
  ManagedGoogleAccount({required this.email, required this.providers});

  factory ManagedGoogleAccount.fromJson(Map<String, dynamic> json) => ManagedGoogleAccount(
        email: _str(json['email']),
        providers: _list(json['providers']).map((e) => e.toString()).toList(),
      );

  final String email;
  final List<String> providers;
}

/// One Google account's paired platform MCPs.
class ManagedGoogleSession {
  ManagedGoogleSession({
    required this.sessionKey,
    required this.accountEmail,
    required this.sessionLabel,
    this.colab,
    this.drive,
  });

  factory ManagedGoogleSession.fromJson(Map<String, dynamic> json) => ManagedGoogleSession(
        sessionKey: _str(json['session_key']),
        accountEmail: _str(json['account_email']),
        sessionLabel: _str(json['session_label'], _str(json['account_email'])),
        colab: json['colab'] is Map
            ? ManagedMcpOption.fromJson(_map(json['colab']))
            : null,
        drive: json['drive'] is Map
            ? ManagedMcpOption.fromJson(_map(json['drive']))
            : null,
      );

  final String sessionKey;
  final String accountEmail;
  final String sessionLabel;
  final ManagedMcpOption? colab;
  final ManagedMcpOption? drive;
}

/// Write-only summary of one sandbox MCP. Endpoints and tokens are never sent.
class SandboxMcp {
  SandboxMcp({
    required this.provider,
    this.configured = false,
    this.toolCount = 0,
    this.enabledToolCount = 0,
    this.status = 'not_configured',
  });

  factory SandboxMcp.fromJson(Map<String, dynamic> json) => SandboxMcp(
        provider: _str(json['provider']),
        configured: _bool(json['configured']),
        toolCount: _int(json['tool_count']),
        enabledToolCount: _int(json['enabled_tool_count']),
        status: _str(json['status'], 'not_configured'),
      );

  final String provider;
  final bool configured;
  final int toolCount;
  final int enabledToolCount;
  final String status;
}

/// An owner-named sandbox: one Colab MCP and one Drive MCP for a Google account.
class Sandbox {
  Sandbox({
    required this.id,
    required this.name,
    required this.email,
    required this.status,
    required this.colab,
    required this.drive,
  });

  factory Sandbox.fromJson(Map<String, dynamic> json) => Sandbox(
        id: _str(json['id']),
        name: _str(json['name'], 'Sandbox'),
        email: _str(json['email']),
        status: _str(json['status'], 'draft'),
        colab: json['colab'] is Map
            ? SandboxMcp.fromJson(_map(json['colab']))
            : SandboxMcp(provider: 'google_colab'),
        drive: json['drive'] is Map
            ? SandboxMcp.fromJson(_map(json['drive']))
            : SandboxMcp(provider: 'google_drive'),
      );

  final String id;
  final String name;
  final String email;
  final String status;
  final SandboxMcp colab;
  final SandboxMcp drive;
}

/// Result of scanning a pasted sandbox MCP link.
class SandboxConnectResult {
  SandboxConnectResult({
    required this.provider,
    this.configured = false,
    this.authRequired = false,
    this.tools = const <ManagedMcpTool>[],
    this.error,
  });

  factory SandboxConnectResult.fromJson(Map<String, dynamic> json) =>
      SandboxConnectResult(
        provider: _str(json['provider']),
        configured: _bool(json['configured']),
        authRequired: _bool(json['auth_required']),
        tools: _list(json['tools'])
            .whereType<Map<String, dynamic>>()
            .map(ManagedMcpTool.fromJson)
            .toList(),
        error: _strOrNull(json['error']),
      );

  final String provider;
  final bool configured;
  final bool authRequired;
  final List<ManagedMcpTool> tools;
  final String? error;
}

class StoragePolicy {
  StoragePolicy({
    required this.retentionDays,
    required this.quotaBytes,
    required this.usedBytes,
    required this.freeBytes,
    required this.usedPercent,
    required this.activeFiles,
    required this.expiredFiles,
    required this.usageSource,
    this.plan,
    this.quotaSource = 'unavailable',
    this.quotaDetected = false,
  });

  factory StoragePolicy.fromJson(Map<String, dynamic> json) => StoragePolicy(
        retentionDays: _int(json['retention_days'], 7),
        quotaBytes: _int(json['quota_bytes']),
        usedBytes: _int(json['used_bytes']),
        freeBytes: _int(json['free_bytes']),
        usedPercent: (json['used_percent'] as num?)?.toDouble() ?? 0,
        activeFiles: _int(json['active_files']),
        expiredFiles: _int(json['expired_files']),
        usageSource: _str(json['usage_source'], 'tracked'),
        plan: _strOrNull(json['plan']),
        quotaSource: _str(json['quota_source'], 'unavailable'),
        quotaDetected: _bool(json['quota_detected']),
      );

  final int retentionDays;
  final int quotaBytes;
  final int usedBytes;
  final int freeBytes;
  final double usedPercent;
  final int activeFiles;
  final int expiredFiles;
  final String usageSource;
  final String? plan;
  final String quotaSource;
  final bool quotaDetected;

  String get usedLabel => _bytes(usedBytes);
  String get freeLabel => _bytes(freeBytes);
  String get quotaLabel => _bytes(quotaBytes);
  String get retentionLabel => retentionDays == 0
      ? 'Never'
      : retentionDays == 1
          ? '1 day'
          : '$retentionDays days';
  String get quotaDetailLabel => quotaDetected
      ? '${plan ?? 'Supabase'} plan limit · live scan'
      : 'Configured limit · plan scan unavailable';

  static String _bytes(int value) {
    if (value >= 1024 * 1024 * 1024) return '${(value / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
    if (value >= 1024 * 1024) return '${(value / 1024 / 1024).toStringAsFixed(0)} MB';
    if (value >= 1024) return '${(value / 1024).toStringAsFixed(0)} KB';
    return '$value B';
  }
}

class ModelEntry {
  ModelEntry({
    required this.id,
    required this.provider,
    required this.modelId,
    required this.displayName,
    required this.enabled,
    required this.isDefault,
    required this.available,
    required this.source,
    this.contextWindow = 0,
    this.lastSeenAt,
    this.unavailableSince,
  });

  factory ModelEntry.fromJson(Map<String, dynamic> json) => ModelEntry(
        id: _str(json['id']),
        provider: _str(json['provider']),
        modelId: _str(json['model_id']),
        displayName: _str(json['display_name'], _str(json['model_id'], 'Model')),
        enabled: _bool(json['enabled'], true),
        isDefault: _bool(json['is_default']),
        available: _bool(json['available'], true),
        source: _str(json['source'], 'preset'),
        contextWindow: _int(json['context_window']),
        lastSeenAt: _date(json['last_seen_at']),
        unavailableSince: _date(json['unavailable_since']),
      );

  final String id;
  final String provider;
  final String modelId;
  final String displayName;
  final int contextWindow;
  final bool enabled;
  final bool isDefault;
  final bool available;
  final DateTime? lastSeenAt;
  final DateTime? unavailableSince;
  final String source;

  bool get isUnavailable => !available;
}

class ModelProvider {
  ModelProvider({
    required this.provider,
    required this.displayName,
    required this.description,
    required this.protocol,
    required this.baseUrl,
    required this.defaultModel,
    required this.credentialConfigured,
    required this.credentialSource,
    required this.enabled,
    required this.builtin,
    required this.modelCount,
    required this.enabledModelCount,
    required this.health,
    required this.models,
    this.lastDiscoveryAt,
    this.lastDiscoveryError = '',
  });

  factory ModelProvider.fromJson(Map<String, dynamic> json) => ModelProvider(
        provider: _str(json['provider']),
        displayName: _str(json['display_name'], _str(json['provider'], 'Provider')),
        description: _str(json['description']),
        protocol: _str(json['protocol'], 'openai'),
        baseUrl: _str(json['base_url']),
        defaultModel: _str(json['default_model']),
        credentialConfigured: _bool(json['credential_configured']),
        credentialSource: _str(json['credential_source'], 'none'),
        enabled: _bool(json['enabled']),
        builtin: _bool(json['builtin'], true),
        modelCount: _int(json['model_count']),
        enabledModelCount: _int(json['enabled_model_count']),
        health: _str(json['health'], 'unchecked'),
        lastDiscoveryAt: _date(json['last_discovery_at']),
        lastDiscoveryError: _str(json['last_discovery_error']),
        models: _list(json['models'])
            .whereType<Map<String, dynamic>>()
            .map(ModelEntry.fromJson)
            .toList(),
      );

  final String provider;
  final String displayName;
  final String description;
  final String protocol;
  final String baseUrl;
  final String defaultModel;
  final bool credentialConfigured;
  final String credentialSource;
  final bool enabled;
  final bool builtin;
  final int modelCount;
  final int enabledModelCount;
  final String health;
  final DateTime? lastDiscoveryAt;
  final String lastDiscoveryError;
  final List<ModelEntry> models;

  String get scanLabel {
    final at = lastDiscoveryAt;
    if (at == null) return 'Not scanned yet';
    final minutes = DateTime.now().difference(at).inMinutes;
    if (minutes < 1) return 'Scanned just now';
    if (minutes < 60) return 'Scanned $minutes min ago';
    final hours = minutes ~/ 60;
    if (hours < 24) return 'Scanned ${hours}h ago';
    return 'Scanned ${hours ~/ 24}d ago';
  }

  String get credentialLabel => credentialConfigured
      ? credentialSource == 'environment'
          ? 'Key from environment'
          : 'Key configured'
      : 'No key';
}

class ModelAlert {
  ModelAlert({
    required this.level,
    required this.provider,
    required this.message,
    this.model = '',
  });

  factory ModelAlert.fromJson(Map<String, dynamic> json) => ModelAlert(
        level: _str(json['level'], 'warning'),
        provider: _str(json['provider']),
        model: _str(json['model']),
        message: _str(json['message']),
      );

  final String level;
  final String provider;
  final String model;
  final String message;
}

class ModelManagement {
  ModelManagement({
    required this.providers,
    this.defaultProvider,
    this.defaultModel,
    this.alerts = const <ModelAlert>[],
  });

  factory ModelManagement.fromJson(Map<String, dynamic> json) => ModelManagement(
        providers: _list(json['providers'])
            .whereType<Map<String, dynamic>>()
            .map(ModelProvider.fromJson)
            .toList(),
        defaultProvider: _strOrNull(json['default_provider']),
        defaultModel: _strOrNull(json['default_model']),
        alerts: _list(json['alerts'])
            .whereType<Map<String, dynamic>>()
            .map(ModelAlert.fromJson)
            .toList(),
      );

  final List<ModelProvider> providers;
  final String? defaultProvider;
  final String? defaultModel;
  final List<ModelAlert> alerts;
}

class ModelTestResult {
  ModelTestResult({
    required this.provider,
    required this.model,
    required this.ok,
    this.latencyMs = 0,
    this.contentPreview = '',
    this.error,
  });

  factory ModelTestResult.fromJson(Map<String, dynamic> json) => ModelTestResult(
        provider: _str(json['provider']),
        model: _str(json['model']),
        ok: _bool(json['ok']),
        latencyMs: _int(json['latency_ms']),
        contentPreview: _str(json['content_preview']),
        error: _strOrNull(json['error']),
      );

  final String provider;
  final String model;
  final bool ok;
  final int latencyMs;
  final String contentPreview;
  final String? error;
}

class UploadedFile {
  UploadedFile({
    required this.id,
    required this.workspaceId,
    required this.storageKey,
    required this.fileName,
    required this.mimeType,
    required this.size,
    required this.status,
    required this.createdAt,
    this.expiresAt,
  });

  factory UploadedFile.fromJson(Map<String, dynamic> json) => UploadedFile(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        storageKey: _str(json['storage_key']),
        fileName: _str(json['file_name'], 'Upload'),
        mimeType: _str(json['mime_type'], 'application/octet-stream'),
        size: _int(json['size']),
        status: _str(json['status'], 'active'),
        createdAt: _date(json['created_at']) ?? DateTime.now(),
        expiresAt: _date(json['expires_at']),
      );

  final String id;
  final String workspaceId;
  final String storageKey;
  final String fileName;
  final String mimeType;
  final int size;
  final String status;
  final DateTime createdAt;
  final DateTime? expiresAt;
}

class Artifact {
  Artifact({
    required this.id,
    required this.workspaceId,
    required this.title,
    required this.kind,
    required this.format,
    required this.content,
    required this.status,
    required this.currentVersion,
    this.chatId,
    this.agentRunId,
    this.ownerId,
    this.checksum = '',
    this.meta = const {},
    this.createdAt,
    this.updatedAt,
  });

  factory Artifact.fromJson(Map<String, dynamic> json) => Artifact(
        id: _str(json['id']),
        workspaceId: _str(json['workspace_id']),
        title: _str(json['title']),
        kind: _str(json['kind'], 'document'),
        format: _str(json['format'], 'markdown'),
        content: _str(json['content']),
        status: _str(json['status'], 'draft'),
        currentVersion: _int(json['current_version'], 1),
        chatId: _strOrNull(json['chat_id']),
        agentRunId: _strOrNull(json['agent_run_id']),
        ownerId: _strOrNull(json['owner_id']),
        checksum: _str(json['checksum']),
        meta: _map(json['meta']),
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
      );

  final String id;
  final String workspaceId;
  final String title;
  final String kind;
  final String format;
  final String content;
  final String status;
  final int currentVersion;
  final String? chatId;
  final String? agentRunId;
  final String? ownerId;
  final String checksum;
  final Map<String, dynamic> meta;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

class ArtifactVersion {
  ArtifactVersion({
    required this.id,
    required this.artifactId,
    required this.workspaceId,
    required this.version,
    required this.title,
    required this.content,
    required this.format,
    required this.note,
    required this.checksum,
    required this.createdBy,
    this.meta = const {},
    this.createdAt,
  });

  factory ArtifactVersion.fromJson(Map<String, dynamic> json) => ArtifactVersion(
        id: _str(json['id']),
        artifactId: _str(json['artifact_id']),
        workspaceId: _str(json['workspace_id']),
        version: _int(json['version']),
        title: _str(json['title']),
        content: _str(json['content']),
        format: _str(json['format'], 'markdown'),
        note: _str(json['note']),
        checksum: _str(json['checksum']),
        createdBy: _str(json['created_by']),
        meta: _map(json['meta']),
        createdAt: _date(json['created_at']),
      );

  final String id;
  final String artifactId;
  final String workspaceId;
  final int version;
  final String title;
  final String content;
  final String format;
  final String note;
  final String checksum;
  final String createdBy;
  final Map<String, dynamic> meta;
  final DateTime? createdAt;
}

class ArtifactComment {
  ArtifactComment({
    required this.id,
    required this.artifactId,
    required this.workspaceId,
    required this.authorId,
    required this.version,
    required this.quote,
    required this.body,
    required this.status,
    this.resolvedBy,
    this.resolvedAt,
    this.createdAt,
    this.updatedAt,
  });

  factory ArtifactComment.fromJson(Map<String, dynamic> json) => ArtifactComment(
        id: _str(json['id']),
        artifactId: _str(json['artifact_id']),
        workspaceId: _str(json['workspace_id']),
        authorId: _str(json['author_id']),
        version: _int(json['version']),
        quote: _str(json['quote']),
        body: _str(json['body']),
        status: _str(json['status'], 'open'),
        resolvedBy: _strOrNull(json['resolved_by']),
        resolvedAt: _date(json['resolved_at']),
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
      );

  final String id;
  final String artifactId;
  final String workspaceId;
  final String authorId;
  final int version;
  final String quote;
  final String body;
  final String status;
  final String? resolvedBy;
  final DateTime? resolvedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

class ActivatedModel {
  const ActivatedModel({
    required this.id,
    required this.provider,
    required this.providerDisplayName,
    required this.modelId,
    required this.displayName,
  });

  factory ActivatedModel.fromJson(Map<String, dynamic> json) => ActivatedModel(
        id: _str(json['id']),
        provider: _str(json['provider']),
        providerDisplayName: _str(json['provider_display_name'], _str(json['provider'])),
        modelId: _str(json['model_id']),
        displayName: _str(json['display_name'], _str(json['model_id'])),
      );

  final String id;
  final String provider;
  final String providerDisplayName;
  final String modelId;
  final String displayName;

  String get label => displayName == modelId ? modelId : '$displayName ($modelId)';
}

/// One infrastructure lifecycle operation (provision/start/restart/recover/
/// shutdown) returned by `/api/v1/admin/infra/operations`.
class InfraOperation {
  InfraOperation({
    required this.operationId,
    required this.runnerId,
    this.workspaceId,
    this.actorId,
    this.operationType = 'provision',
    this.trigger = 'api',
    this.status = 'requested',
    this.currentStage = '',
    this.currentAction = '',
    this.startedAt,
    this.finishedAt,
    this.durationMs,
    this.exitCode,
    this.error,
    this.errorStage,
    this.retryCount = 0,
    this.recoveryAction,
    this.recoverySucceeded,
    this.eventsCount = 0,
    this.metadata = const {},
    this.logStorageKey,
    this.logBytes = 0,
    this.logLineCount = 0,
    this.logFlushedAt,
    this.logError,
    this.createdAt,
    this.updatedAt,
    this.downloads = const {},
    this.signedUrlEndpoint,
    this.liveLogEndpoint,
    this.eventsEndpoint,
    this.eventsStreamEndpoint,
  });

  factory InfraOperation.fromJson(Map<String, dynamic> json) => InfraOperation(
        operationId: _str(json['operation_id'] ?? json['id']),
        runnerId: _str(json['runner_id']),
        workspaceId: _strOrNull(json['workspace_id']),
        actorId: _strOrNull(json['actor_id']),
        operationType: _str(json['operation_type'], 'provision'),
        trigger: _str(json['trigger'], 'api'),
        status: _str(json['status'], 'requested'),
        currentStage: _str(json['current_stage']),
        currentAction: _str(json['current_action']),
        startedAt: _date(json['started_at']),
        finishedAt: _date(json['finished_at']),
        durationMs: _intOrNull(json['duration_ms']),
        exitCode: _intOrNull(json['exit_code']),
        error: _strOrNull(json['error']),
        errorStage: _strOrNull(json['error_stage']),
        retryCount: _int(json['retry_count']),
        recoveryAction: _strOrNull(json['recovery_action']),
        recoverySucceeded: _boolOrNull(json['recovery_succeeded']),
        eventsCount: _int(json['events_count']),
        metadata: _map(json['metadata']),
        logStorageKey: _strOrNull(json['log_storage_key']),
        logBytes: _int(json['log_bytes']),
        logLineCount: _int(json['log_line_count']),
        logFlushedAt: _date(json['log_flushed_at']),
        logError: _strOrNull(json['log_error']),
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
        downloads: _stringMap(json['downloads']),
        signedUrlEndpoint: _strOrNull(json['signed_url_endpoint']),
        liveLogEndpoint: _strOrNull(json['live_log_endpoint']),
        eventsEndpoint: _strOrNull(json['events_endpoint']),
        eventsStreamEndpoint: _strOrNull(json['events_stream_endpoint']),
      );

  final String operationId;
  final String runnerId;
  final String? workspaceId;
  final String? actorId;
  final String operationType;
  final String trigger;
  final String status;
  final String currentStage;
  final String currentAction;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final int? durationMs;
  final int? exitCode;
  final String? error;
  final String? errorStage;
  final int retryCount;
  final String? recoveryAction;
  final bool? recoverySucceeded;
  final int eventsCount;
  final Map<String, dynamic> metadata;
  final String? logStorageKey;
  final int logBytes;
  final int logLineCount;
  final DateTime? logFlushedAt;
  final String? logError;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final Map<String, String> downloads;
  final String? signedUrlEndpoint;
  final String? liveLogEndpoint;
  final String? eventsEndpoint;
  final String? eventsStreamEndpoint;

  bool get isTerminal =>
      const {'completed', 'failed', 'cancelled'}.contains(status.toLowerCase());

  bool get isActive => !isTerminal;
}

/// One ordered infrastructure execution event from an operation timeline.
class InfraEvent {
  InfraEvent({
    required this.eventId,
    this.runnerId = '',
    this.operationId = '',
    this.sequenceNumber = 0,
    this.eventType = '',
    this.stage = '',
    this.action = '',
    this.status = 'info',
    this.message = '',
    this.timestamp,
    this.durationMs,
    this.exitCode,
    this.retryAttempt,
    this.details = const {},
  });

  factory InfraEvent.fromJson(Map<String, dynamic> json) => InfraEvent(
        eventId: _str(json['event_id'] ?? json['id']),
        runnerId: _str(json['runner_id']),
        operationId: _str(json['operation_id']),
        sequenceNumber: _int(json['sequence_number']),
        eventType: _str(json['event_type']),
        stage: _str(json['stage']),
        action: _str(json['action']),
        status: _str(json['status'], 'info'),
        message: _str(json['message']),
        timestamp: _date(json['timestamp']),
        durationMs: _intOrNull(json['duration_ms']),
        exitCode: _intOrNull(json['exit_code']),
        retryAttempt: _intOrNull(json['retry_attempt']),
        details: _map(json['details']),
      );

  final String eventId;
  final String runnerId;
  final String operationId;
  final int sequenceNumber;
  final String eventType;
  final String stage;
  final String action;
  final String status;
  final String message;
  final DateTime? timestamp;
  final int? durationMs;
  final int? exitCode;
  final int? retryAttempt;
  final Map<String, dynamic> details;
}


/// Admin-managed GitHub repository/account configuration returned by
/// `/api/v1/admin/infra/github/config`.
///
/// The GitHub token is write-only: it is never included in this payload.
class AdminGitHubConfig {
  AdminGitHubConfig({
    this.configured = false,
    this.source = 'env',
    this.adminLogin,
    this.email,
    this.repository = '',
    this.repositoryPrivate,
    this.repositoryDefaultBranch,
    this.repositoryHtmlUrl,
    this.repositoryPermissions = const <String, bool>{},
    this.tokenConfigured = false,
    this.tokenWriteOnly = true,
    this.validatedAt,
    this.createdAt,
    this.updatedAt,
    this.deployAccountsConfigured = 0,
    this.adminAccountCannotDeploy = true,
  });

  factory AdminGitHubConfig.fromJson(Map<String, dynamic> json) => AdminGitHubConfig(
        configured: _bool(json['configured']),
        source: _str(json['source'], 'env'),
        adminLogin: _strOrNull(json['admin_login']),
        email: _strOrNull(json['email']),
        repository: _str(json['repository']),
        repositoryPrivate: _boolOrNull(json['repository_private']),
        repositoryDefaultBranch: _strOrNull(json['repository_default_branch']),
        repositoryHtmlUrl: _strOrNull(json['repository_html_url']),
        repositoryPermissions: _boolMap(json['repository_permissions']),
        tokenConfigured: _bool(json['token_configured']),
        tokenWriteOnly: json['token_write_only'] is bool ? json['token_write_only'] as bool : true,
        validatedAt: _date(json['validated_at']),
        createdAt: _date(json['created_at']),
        updatedAt: _date(json['updated_at']),
        deployAccountsConfigured: _int(json['deploy_accounts_configured']),
        adminAccountCannotDeploy: json['admin_account_cannot_deploy'] is bool
            ? json['admin_account_cannot_deploy'] as bool
            : true,
      );

  final bool configured;
  final String source;
  final String? adminLogin;
  final String? email;
  final String repository;
  final bool? repositoryPrivate;
  final String? repositoryDefaultBranch;
  final String? repositoryHtmlUrl;
  final Map<String, bool> repositoryPermissions;
  final bool tokenConfigured;
  final bool tokenWriteOnly;
  final DateTime? validatedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final int deployAccountsConfigured;
  final bool adminAccountCannotDeploy;

  bool get isConfigured => configured;
  bool get isSourceAdmin => source == 'admin';
  bool get hasAdminPermission => repositoryPermissions['admin'] == true;

  String get sourceLabel => isSourceAdmin ? 'Admin configured' : 'Environment fallback';
}

/// One stored vault credential from the control-plane vault
/// (`/api/v1/infra/credentials`).
///
/// Values are write-only: the API never returns secret values, only the fact
/// that one is configured (`valueConfigured`).
class VaultCredential {
  VaultCredential({
    required this.key,
    this.category = '',
    this.scopes = const <String>[],
    this.enabled = true,
    this.secret = true,
    this.updatedBy,
    this.updatedAt,
    this.label,
    this.description,
    this.required = false,
    this.rotationDueAt,
    this.lastValidatedAt,
    this.lastValidationOk,
    this.lastValidationError,
    this.validationStatus = 'never',
    this.runtimeVisible = false,
    this.valueConfigured = true,
  });

  factory VaultCredential.fromJson(Map<String, dynamic> json) => VaultCredential(
        key: _str(json['key']),
        category: _str(json['category']),
        scopes: (json['scopes'] as List? ?? const <dynamic>[])
            .map((item) => item.toString())
            .toList(),
        enabled: _bool(json['enabled'], true),
        secret: _bool(json['secret'], true),
        updatedBy: _strOrNull(json['updated_by']),
        updatedAt: _date(json['updated_at']),
        label: _strOrNull(json['label']),
        description: _strOrNull(json['description']),
        required: _bool(json['required']),
        rotationDueAt: _date(json['rotation_due_at']),
        lastValidatedAt: _date(json['last_validated_at']),
        lastValidationOk: _boolOrNull(json['last_validation_ok']),
        lastValidationError: _strOrNull(json['last_validation_error']),
        validationStatus: _str(json['validation_status'], 'never'),
        runtimeVisible: _bool(json['runtime_visible']),
        valueConfigured: _bool(json['value_configured'], true),
      );

  final String key;
  final String category;
  final List<String> scopes;
  final bool enabled;
  final bool secret;
  final String? updatedBy;
  final DateTime? updatedAt;
  final String? label;
  final String? description;
  final bool required;
  final DateTime? rotationDueAt;
  final DateTime? lastValidatedAt;
  final bool? lastValidationOk;
  final String? lastValidationError;

  /// One of `valid`, `invalid`, `unverified`, `never`, `disabled`.
  final String validationStatus;
  final bool runtimeVisible;
  final bool valueConfigured;

  bool get isHealthy => enabled && validationStatus == 'valid';
  bool get isDisabled => !enabled;
  bool get hasValidationProblem =>
      validationStatus == 'invalid' || lastValidationOk == false;

  /// Label shown in the UI; the optional human label wins over the raw key.
  String get displayName =>
      (label != null && label!.isNotEmpty) ? label! : key;
}

/// Catalog entry describing a known vault key
/// (`catalog` map of `/api/v1/infra/credentials`).
class VaultCatalogEntry {
  VaultCatalogEntry({
    required this.key,
    this.secret = true,
    this.description = '',
    this.category = '',
    this.defaultScopes = const <String>[],
  });

  factory VaultCatalogEntry.fromJson(Map<String, dynamic> json) => VaultCatalogEntry(
        key: _str(json['key']),
        secret: _bool(json['secret'], true),
        description: _str(json['description']),
        category: _str(json['category']),
        defaultScopes: (json['default_scopes'] as List? ?? const <dynamic>[])
            .map((item) => item.toString())
            .toList(),
      );

  final String key;
  final bool secret;
  final String description;
  final String category;
  final List<String> defaultScopes;
}

/// One audit record from `/api/v1/infra/credentials/audit`.
class VaultAuditEntry {
  VaultAuditEntry({
    this.at,
    this.actor = '',
    this.action = '',
    this.runnerId,
    this.keys = const <String>[],
    this.outcome = '',
  });

  factory VaultAuditEntry.fromJson(Map<String, dynamic> json) => VaultAuditEntry(
        at: _date(json['at']),
        actor: _str(json['actor']),
        action: _str(json['action']),
        runnerId: _strOrNull(json['runner_id']),
        keys: (json['keys'] as List? ?? const <dynamic>[])
            .map((item) => item.toString())
            .toList(),
        outcome: _str(json['outcome']),
      );

  final DateTime? at;
  final String actor;
  final String action;
  final String? runnerId;
  final List<String> keys;
  final String outcome;

  bool get isOk => const {'ok', 'success', 'succeeded', 'allowed', 'completed'}
      .contains(outcome.toLowerCase());
  bool get isFailure => const {'error', 'failed', 'failure', 'denied', 'rejected'}
      .contains(outcome.toLowerCase());
}

/// One registered Codespaces fleet account from `/api/v1/infra/accounts`.
class FleetAccount {
  FleetAccount({
    required this.id,
    this.login = '',
    this.email = '',
    this.patIndex = 0,
    this.authorizationStatus = '',
    this.eligibility = '',
    this.availableCodespaces = 0,
    this.maxRunners = 0,
    this.lastHealthCheck,
    this.role,
    this.usageInfo = const <String, dynamic>{},
  });

  factory FleetAccount.fromJson(Map<String, dynamic> json) => FleetAccount(
        id: _str(json['id']),
        login: _str(json['login']),
        email: _str(json['email']),
        patIndex: _int(json['pat_index']),
        authorizationStatus: _str(json['authorization_status']),
        eligibility: _str(json['eligibility']),
        availableCodespaces: _int(json['available_codespaces']),
        maxRunners: _int(json['max_runners']),
        lastHealthCheck: _date(json['last_health_check']),
        role: _strOrNull(json['role']),
        usageInfo: _map(json['usage_info']),
      );

  final String id;
  final String login;
  final String email;
  final int patIndex;
  final String authorizationStatus;
  final String eligibility;
  final int availableCodespaces;
  final int maxRunners;
  final DateTime? lastHealthCheck;
  final String? role;
  final Map<String, dynamic> usageInfo;

  bool get isHealthy =>
      authorizationStatus.toLowerCase() == 'authorized' &&
      eligibility.toLowerCase() == 'eligible';

  String get displayName =>
      login.isNotEmpty ? login : (email.isNotEmpty ? email : id);
}
