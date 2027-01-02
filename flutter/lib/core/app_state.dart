import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../config/app_config.dart';
import '../models/models.dart';
import 'api_client.dart';
import 'api_exception.dart';
import 'platform_url.dart';

/// Shared application state. Access tokens are kept in the OS secure store and
/// in memory; no token is ever written to application config or logs.
class AppState extends ChangeNotifier {
  AppState({ApiClient? api, FlutterSecureStorage? storage})
      : api = api ?? ApiClient(),
        _storage = storage ?? const FlutterSecureStorage();

  static const _tokenKey = 'dhira_access_token';

  final ApiClient api;
  final FlutterSecureStorage _storage;

  Profile? profile;
  List<Workspace> workspaces = <Workspace>[];
  List<Organisation> organisations = <Organisation>[];
  Workspace? workspace;
  ThemeMode themeMode = ThemeMode.system;

  List<ActivatedModel> activatedModels = <ActivatedModel>[];

  // Management collections
  List<Map<String, dynamic>> agents = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> connectors = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> knowledgeSources = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> automations = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> secrets = <Map<String, dynamic>>[];
  String? defaultProvider;
  String? defaultModel;
  String? selectedProvider;
  String? selectedModel;

  /// Set when an agent screen starts a chat, consumed by the next message send.
  String? pendingAgentId;

  /// Prompt entered on the gradient home screen, consumed by the chat screen.
  String? pendingPrompt;

  /// Specific project/chat to open, consumed by the chat screen.
  String? pendingChatId;

  /// Explicitly requests a blank new chat instead of auto-selecting the first chat.
  bool pendingNewChat = false;

  /// One-time notice returned by the backend after a user MCP OAuth redirect.
  String? pendingNotice;

  final ValueNotifier<int> newChatTick = ValueNotifier<int>(0);
  final ValueNotifier<int> chatsVersion = ValueNotifier<int>(0);

  String? _error;
  bool _loading = false;
  bool _initialised = false;

  bool get loading => _loading;
  String? get error => _error;
  bool get initialised => _initialised;
  bool get isAuthenticated =>
      AppConfig.devUserId.isNotEmpty || (api.accessToken ?? '').isNotEmpty;

  void clearError() {
    _error = null;
    notifyListeners();
  }

  /// Guarantee the startup gate opens even if a boot step times out or fails.
  void finishBoot({String? error}) {
    _initialised = true;
    _loading = false;
    if (error != null) _error = error;
    notifyListeners();
  }

  void requestNewChat({String? agentId, String? prompt}) {
    pendingNewChat = true;
    pendingChatId = null;
    pendingAgentId = agentId;
    if (prompt != null && prompt.trim().isNotEmpty) {
      pendingPrompt = prompt.trim();
    }
    newChatTick.value++;
  }

  bool takePendingNewChat() {
    final value = pendingNewChat;
    pendingNewChat = false;
    return value;
  }

  void notifyChatsChanged() {
    chatsVersion.value++;
  }

  String? takePendingPrompt() {
    final prompt = pendingPrompt;
    pendingPrompt = null;
    return prompt;
  }

  void openChat(String id) {
    pendingNewChat = false;
    pendingChatId = id;
    newChatTick.value++;
  }

  String? takePendingChatId() {
    final id = pendingChatId;
    pendingChatId = null;
    return id;
  }

  Future<void> restoreSession() async {
    final token = await _storage.read(key: _tokenKey);
    if (token != null && token.isNotEmpty) api.setAccessToken(token);
  }

  /// Supabase returns from Google with the session in the URL fragment. Consume
  /// it once, store the token, and remove it from the address bar.
  Future<bool> consumeOAuthCallback() async {
    try {
      final fragment = currentUrlFragment();
      if (fragment.isEmpty || !fragment.contains('access_token=')) return false;
      final params = Uri.splitQueryString(fragment.replaceFirst('#', ''));
      final token = params['access_token'];
      if (token == null || token.isEmpty) return false;
      clearUrlFragment();
      await _persistToken(token);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// The backend MCP callback returns status in a fragment; it contains no token.
  Future<bool> consumeMcpOAuthCallback() async {
    try {
      final fragment = currentUrlFragment();
      if (fragment.isEmpty) return false;
      final params = Uri.splitQueryString(fragment.replaceFirst('#', ''));
      final status = params['mcp-oauth'];
      if (status == null) return false;
      clearUrlFragment();
      final tools = params['tools'] ?? '';
      pendingNotice = status == 'success'
          ? 'MCP connected${tools.isNotEmpty && tools != '0' ? ' · $tools tools discovered' : ''}'
          : 'MCP authorization failed (${params['reason'] ?? 'unknown'}). Try connecting again.';
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> consumeConnectorOAuthCallback() async {
    try {
      final fragment = currentUrlFragment();
      if (fragment.isNotEmpty) {
        final params = Uri.splitQueryString(fragment.replaceFirst('#', ''));
        final connector = params['connector'];
        if (connector != null && connector.isNotEmpty) {
          clearUrlFragment();
          _setConnectorNotice(connector, params['status'], params['reason']);
          return true;
        }
      }
      final base = Uri.base;
      final connector = base.queryParameters['connector'];
      if (connector != null && connector.isNotEmpty) {
        _setConnectorNotice(
          connector,
          base.queryParameters['status'],
          base.queryParameters['reason'],
        );
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  void _setConnectorNotice(String connector, String? status, String? reason) {
    final name = connector
        .split(RegExp(r'[_\-\s]+'))
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
    final ok = status == 'connected' || status == 'success';
    pendingNotice = ok
        ? '$name connected.'
        : '$name connection failed${(reason != null && reason.isNotEmpty) ? ' ($reason)' : ''}.';
    notifyListeners();
  }

  String? takeNotice() {
    final notice = pendingNotice;
    pendingNotice = null;
    return notice;
  }

  /// Start the signed-in session by loading profile, workspaces and models from
  /// the Render API using the Supabase access token.
  Future<void> initialize({bool preserveAuthError = false}) async {
    if (!isAuthenticated) {
      _initialised = true;
      _setLoading(false);
      notifyListeners();
      return;
    }
    _setLoading(true);
    try {
      await _loadSessionData();
      _error = null;
    } on ApiException catch (exc) {
      if (exc.statusCode == 401) {
        await signOut();
        if (preserveAuthError) _error = exc.message;
      } else {
        _error = exc.message;
      }
    } catch (exc) {
      _error = 'Could not reach the API: ${exc.runtimeType}';
    } finally {
      _initialised = true;
      _setLoading(false);
    }
  }

  Future<void> _loadSessionData() async {
    final profileJson = await api.get('/api/v1/me') as Map<String, dynamic>;
    profile = Profile.fromJson(profileJson);
    _applyAppearance(profile!.appearance);
    await refreshWorkspaces();
    await loadActivatedModels();
  }

  Future<void> refreshWorkspaces() async {
    final rows = await api.get('/api/v1/workspaces') as List<dynamic>;
    workspaces = rows
        .whereType<Map<String, dynamic>>()
        .map(Workspace.fromJson)
        .toList();
    try {
      final orgs = await api.get('/api/v1/workspaces/organisations') as List<dynamic>;
      organisations = orgs
          .whereType<Map<String, dynamic>>()
          .map(Organisation.fromJson)
          .toList();
    } on ApiException {
      organisations = <Organisation>[];
    }
    if (workspaces.isNotEmpty) {
      workspace = workspaces.firstWhere(
        (item) => item.id == workspace?.id,
        orElse: () => workspaces.first,
      );
    }
    notifyListeners();
  }

  void selectWorkspace(Workspace selected) {
    if (workspace?.id == selected.id) return;
    workspace = selected;
    _error = null;
    pendingAgentId = null;
    pendingPrompt = null;
    pendingChatId = null;
    notifyListeners();
  }

  /// Load management collections for the current workspace.
  Future<void> loadManagementCollections() async {
    final ws = workspace;
    if (ws == null) return;
    final wid = ws.id;

    try {
      final agents = await api.get(
        '/api/v1/agents',
        query: {'workspace_id': wid},
      ) as List<dynamic>;
      this.agents = agents.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      this.agents = <Map<String, dynamic>>[];
    }

    try {
      final connectors = await api.get(
        '/api/v1/connectors',
        query: {'workspace_id': wid},
      ) as List<dynamic>;
      this.connectors = connectors.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      this.connectors = <Map<String, dynamic>>[];
    }

    try {
      final sources = await api.get(
        '/api/v1/knowledge-sources',
        query: {'workspace_id': wid},
      ) as List<dynamic>;
      this.knowledgeSources = sources.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      this.knowledgeSources = <Map<String, dynamic>>[];
    }

    try {
      final autos = await api.get(
        '/api/v1/automations',
        query: {'workspace_id': wid},
      ) as List<dynamic>;
      this.automations = autos.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      this.automations = <Map<String, dynamic>>[];
    }

    try {
      final secrets = await api.get(
        '/api/v1/secrets',
        query: {'workspace_id': wid},
      ) as List<dynamic>;
      this.secrets = secrets.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      this.secrets = <Map<String, dynamic>>[];
    }

    notifyListeners();
  }

  Future<Organisation> createOrganisation(String name) async {
    final json = await api.post('/api/v1/workspaces/organisations', body: {'name': name});
    final created = Organisation.fromJson(json as Map<String, dynamic>);
    await refreshWorkspaces();
    return created;
  }

  Future<Workspace> createWorkspace({
    required String organisationId,
    required String name,
    required String slug,
  }) async {
    final json = await api.post(
      '/api/v1/workspaces',
      body: {'organisation_id': organisationId, 'name': name, 'slug': slug},
    );
    final created = Workspace.fromJson(json as Map<String, dynamic>);
    await refreshWorkspaces();
    selectWorkspace(created);
    return created;
  }

  Future<Workspace> renameWorkspace(String workspaceId, String name) async {
    final json = await api.patch(
      '/api/v1/workspaces/$workspaceId',
      body: <String, dynamic>{'name': name},
    );
    final updated = Workspace.fromJson(json as Map<String, dynamic>);
    await refreshWorkspaces();
    if (workspace?.id == updated.id) selectWorkspace(updated);
    return updated;
  }

  Future<Chat> updateChat(
    String chatId, {
    String? title,
    bool? pinned,
    bool? archived,
    bool? unread,
    String? icon,
  }) async {
    final body = <String, dynamic>{
      if (title != null) 'title': title,
      if (pinned != null) 'pinned': pinned,
      if (archived != null) 'archived': archived,
      if (unread != null) 'unread': unread,
      if (icon != null) 'icon': icon,
    };
    final json = await api.patch('/api/v1/chats/$chatId', body: body);
    notifyChatsChanged();
    return Chat.fromJson(json as Map<String, dynamic>);
  }

  Future<Chat> duplicateChat(String chatId) async {
    final json = await api.post('/api/v1/chats/$chatId/duplicate');
    notifyChatsChanged();
    return Chat.fromJson(json as Map<String, dynamic>);
  }

  Future<void> deleteChat(String chatId) async {
    await api.delete('/api/v1/chats/$chatId');
    notifyChatsChanged();
  }

  Future<void> updateProfile({
    String? displayName,
    String? avatarUrl,
    Map<String, dynamic>? preferences,
  }) async {
    final body = <String, dynamic>{
      if (displayName != null) 'display_name': displayName,
      if (avatarUrl != null) 'avatar_url': avatarUrl,
      if (preferences != null) 'preferences': preferences,
    };
    final json = await api.patch('/api/v1/me', body: body);
    profile = Profile.fromJson(json as Map<String, dynamic>);
    _applyAppearance(profile!.appearance);
    notifyListeners();
  }

  Future<void> loadActivatedModels() async {
    try {
      final json = await api.get('/api/v1/models/activated') as Map<String, dynamic>;
      final items = (json['models'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(ActivatedModel.fromJson)
          .toList();
      defaultProvider = json['default_provider'] as String?;
      defaultModel = json['default_model'] as String?;
      final valid = items.where(
        (item) => item.provider == selectedProvider && item.modelId == selectedModel,
      );
      if (valid.isEmpty) {
        final preferred = items.where(
          (item) => item.provider == defaultProvider && item.modelId == defaultModel,
        );
        final chosen = preferred.isNotEmpty ? preferred.first : (items.isNotEmpty ? items.first : null);
        selectedProvider = chosen?.provider;
        selectedModel = chosen?.modelId;
      }
      activatedModels = items;
      notifyListeners();
    } on ApiException {
      return;
    }
  }

  void selectModel(String provider, String modelId) {
    selectedProvider = provider;
    selectedModel = modelId;
    notifyListeners();
  }

  void _applyAppearance(String value) {
    themeMode = switch (value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setAppearance(String value) async {
    _applyAppearance(value);
    notifyListeners();
    await updateProfile(preferences: {'appearance': value});
  }

  Future<void> _persistToken(String token) async {
    api.setAccessToken(token);
    await _storage.write(key: _tokenKey, value: token);
  }

  /// Sign in with email and password against Supabase GoTrue.
  /// The backend only accepts email sessions whose verified email is in
  /// `ADMIN_ALLOWED_EMAILS`.
  Future<void> signInWithPassword({
    required String email,
    required String password,
    http.Client? httpClient,
  }) async {
    if (!AppConfig.hasPublicAuthConfig) {
      throw const ApiException('Authentication is not configured for this build.');
    }
    final client = httpClient ?? http.Client();
    final ownsClient = httpClient == null;
    try {
      final uri = Uri.parse('${AppConfig.supabaseUrl}/auth/v1/token?grant_type=password');
      final response = await client.post(
        uri,
        headers: <String, String>{
          'apikey': AppConfig.supabaseAnonKey,
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
        body: jsonEncode(<String, String>{
          'email': email.trim(),
          'password': password,
        }),
      ).timeout(const Duration(seconds: 20));

      final decoded = response.body.isNotEmpty
          ? jsonDecode(utf8.decode(response.bodyBytes))
          : null;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final msg = decoded is Map<String, dynamic>
            ? (decoded['error_description'] ??
                    decoded['msg'] ??
                    decoded['message'] ??
                    'Invalid email or password')
                .toString()
            : 'Sign-in failed (${response.statusCode})';
        throw ApiException(msg, statusCode: response.statusCode);
      }
      final token = decoded is Map<String, dynamic>
          ? decoded['access_token']?.toString()
          : null;
      if (token == null || token.isEmpty) {
        throw const ApiException('Sign-in did not return an access token.');
      }
      await _persistToken(token);
      await initialize(preserveAuthError: true);
      if (_error != null || profile == null) {
        final err = _error ?? 'Your session was rejected by the server.';
        await signOut();
        throw ApiException(err);
      }
    } finally {
      if (ownsClient) client.close();
    }
  }

  Future<void> signOut() async {
    await _storage.delete(key: _tokenKey);
    api.setAccessToken(null);
    profile = null;
    workspaces = <Workspace>[];
    organisations = <Organisation>[];
    workspace = null;
    activatedModels = <ActivatedModel>[];
    defaultProvider = null;
    defaultModel = null;
    selectedProvider = null;
    selectedModel = null;
    pendingAgentId = null;
    pendingPrompt = null;
    pendingChatId = null;
    pendingNewChat = false;
    _error = null;
    notifyListeners();
  }

  void _setLoading(bool value) {
    _loading = value;
    notifyListeners();
  }

  @override
  void dispose() {
    newChatTick.dispose();
    chatsVersion.dispose();
    super.dispose();
  }
}
