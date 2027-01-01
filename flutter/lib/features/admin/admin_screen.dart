import 'package:flutter/material.dart';

import '../../config/app_config.dart';
import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../core/control_plane_admin.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';
import 'github_config_card.dart';
import 'models_tab.dart';
import 'monitor_tab.dart';
import 'sandbox_wizard.dart';
import 'tools_tab.dart';

/// Owner-only control surface. The backend gates this route with Google sign-in
/// plus ADMIN_ALLOWED_EMAILS. Endpoints and tokens are write-only.
class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  bool _checking = true;
  bool _allowed = false;
  bool _cloudOnly = false;
  bool _dataLoading = false;
  String? _denied;
  String? _dataError;
  bool _allowlistMissing = false;
  DateTime? _loadedAt;
  final List<ManagedMcpOption> _options = <ManagedMcpOption>[];
  final List<Sandbox> _sandboxes = <Sandbox>[];
  final Map<String, List<ManagedMcpTool>> _toolsByServer = <String, List<ManagedMcpTool>>{};
  final Set<String> _busySandboxes = <String>{};
  StoragePolicy? _storage;
  ModelManagement? _models;
  AdminGitHubConfig? _githubConfig;

  bool _initialLoadScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialLoadScheduled) {
      _initialLoadScheduled = true;
      _load();
    }
  }

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() {
      _checking = true;
      _allowed = false;
      _cloudOnly = false;
      _denied = null;
      _dataError = null;
      _allowlistMissing = false;
      _loadedAt = null;
    });
    await _load();
  }

  /// When no Codespace runner is ready, authorize against the always-on
  /// Cloudflare control plane with the signed-in Supabase token and expose the
  /// vault, Control Worker secrets, and GitHub admin/deploy account controls.
  Future<void> _loadCloudOnly() async {
    final app = context.app;
    final client = ControlPlaneAdminClient(
      baseUrl: AppConfig.controlPlaneUrl,
      accessTokenGetter: () => app.api.accessToken,
      client: app.api.httpClient,
    );
    try {
      await client.get('/api/v1/infra/credentials/status');
      if (!mounted) return;
      setState(() {
        _allowed = true;
        _cloudOnly = true;
        _denied = null;
        _checking = false;
      });
      // GitHub admin config is supplementary; a transient failure must never
      // lock the owner out of the vault or Worker secret controls.
      try {
        final github = await client.get('/api/v1/infra/github/config') as Map<String, dynamic>?;
        final config = github?['config'];
        if (!mounted) return;
        if (config is Map<String, dynamic>) {
          setState(() => _githubConfig = AdminGitHubConfig.fromJson(config));
        }
      } catch (_) {
        // Keep the already-authorized Cloudflare Admin Panel usable.
      }
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _allowed = false;
        _cloudOnly = false;
        _denied = exc.statusCode == 403
            ? 'Your account is not authorized for infrastructure administration.'
            : exc.message;
        _checking = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _allowed = false;
        _cloudOnly = false;
        _denied = 'The Cloudflare control plane could not be reached. Please retry.';
        _checking = false;
      });
    }
  }

  Future<void> _load() async {
    if (AppConfig.useBackendDiscovery && !context.app.backendReady) {
      await _loadCloudOnly();
      return;
    }
    try {
      await context.app.api.get('/api/v1/admin/access') as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _allowed = true;
        _cloudOnly = false;
        _denied = null;
        _allowlistMissing = false;
        _checking = false;
      });
      await _loadData();
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _allowed = false;
        _denied = exc.statusCode == 503 ? 'Admin allowlist is not configured.' : exc.message;
        _allowlistMissing = exc.statusCode == 503;
        _checking = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _allowed = false;
        _denied = 'Admin could not be reached. Please retry.';
        _allowlistMissing = false;
        _checking = false;
      });
    }
  }

  void _noteDataError(String message) {
    _dataError ??= message;
  }

  Future<List<dynamic>> _tryGetList(String path) async {
    try {
      return await context.app.api.get(path) as List<dynamic>;
    } on ApiException catch (exc) {
      if (exc.statusCode != 404) _noteDataError(exc.message);
      return <dynamic>[];
    }
  }

  Future<Map<String, dynamic>?> _tryGetMap(String path) async {
    try {
      final value = await context.app.api.get(path);
      return value is Map<String, dynamic> ? value : null;
    } on ApiException catch (exc) {
      if (exc.statusCode != 404) _noteDataError(exc.message);
      return null;
    }
  }

  Future<List<ManagedMcpTool>> _tryGetTools(ManagedMcpOption option) async {
    try {
      final rows = await context.app.api.get(
        '/api/v1/admin/managed-mcp/${option.provider}/tools',
        query: _sessionQuery(option),
      ) as List<dynamic>;
      return rows
          .whereType<Map<String, dynamic>>()
          .map(ManagedMcpTool.fromJson)
          .toList();
    } on ApiException catch (exc) {
      _noteDataError(exc.message);
      return <ManagedMcpTool>[];
    }
  }

  Future<void> _loadData() async {
    if (!mounted) return;
    setState(() {
      _dataLoading = true;
      _dataError = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        _tryGetList('/api/v1/admin/managed-mcp'),
        _tryGetMap('/api/v1/admin/storage'),
        _tryGetList('/api/v1/admin/sandboxes'),
        _tryGetMap('/api/v1/admin/models'),
        _tryGetMap('/api/v1/admin/infra/github/config'),
      ]);
      final rows = (results[0] as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(ManagedMcpOption.fromJson)
          .toList();
      final sandboxes = (results[2] as List<dynamic>)
          .whereType<Map<String, dynamic>>()
          .map(Sandbox.fromJson)
          .toList();
      final storage = results[1] is Map<String, dynamic>
          ? StoragePolicy.fromJson(results[1] as Map<String, dynamic>)
          : null;
      final modelJson = results[3] is Map<String, dynamic>
          ? ModelManagement.fromJson(results[3] as Map<String, dynamic>)
          : null;
      final githubWrapper = results[4] is Map<String, dynamic>
          ? results[4] as Map<String, dynamic>
          : null;
      final githubConfigJson = githubWrapper?['config'] is Map<String, dynamic>
          ? githubWrapper!['config'] as Map<String, dynamic>
          : null;
      final githubConfig = githubConfigJson != null
          ? AdminGitHubConfig.fromJson(githubConfigJson)
          : null;

      final configured = rows.where((row) => row.configured).toList();
      final toolLists = await Future.wait<List<ManagedMcpTool>>(
        configured.map(_tryGetTools),
      );
      final tools = <String, List<ManagedMcpTool>>{};
      for (var index = 0; index < configured.length; index++) {
        tools[_toolKey(configured[index])] = toolLists[index];
      }

      if (!mounted) return;
      setState(() {
        _options
          ..clear()
          ..addAll(rows);
        _sandboxes
          ..clear()
          ..addAll(sandboxes);
        _toolsByServer
          ..clear()
          ..addAll(tools);
        _storage = storage;
        _models = modelJson;
        _githubConfig = githubConfig;
        _loadedAt = DateTime.now();
      });
    } catch (_) {
      if (!mounted) return;
      _noteDataError('Some admin data could not be loaded.');
    } finally {
      if (mounted) {
        setState(() => _dataLoading = false);
      }
    }
  }

  Map<String, String>? _sessionQuery(ManagedMcpOption option) =>
      option.accountScoped ? <String, String>{'session_key': option.sessionKey} : null;

  String _toolKey(ManagedMcpOption option) =>
      option.serverId.isNotEmpty ? option.serverId : '${option.provider}:${option.sessionKey}';

  List<ManagedMcpTool> _toolsFor(ManagedMcpOption option) =>
      _toolsByServer[_toolKey(option)] ?? <ManagedMcpTool>[];

  Future<void> _addSandbox() async {
    final created = await showDialog<Sandbox>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SandboxWizard(
        onCreate: (name, email) async {
          final json = await context.app.api.post(
            '/api/v1/admin/sandboxes',
            body: <String, dynamic>{'name': name, 'email': email},
          );
          return Sandbox.fromJson(json as Map<String, dynamic>);
        },
        onScan: (key, provider, endpoint, authToken) async {
          final json = await context.app.api.post(
            '/api/v1/admin/sandboxes/${Uri.encodeComponent(key)}/mcp/$provider',
            body: <String, dynamic>{
              'endpoint': endpoint,
              if (authToken != null) 'auth_token': authToken,
            },
          );
          return SandboxConnectResult.fromJson(json as Map<String, dynamic>);
        },
        onConfirm: (key) async {
          final json = await context.app.api.post(
            '/api/v1/admin/sandboxes/${Uri.encodeComponent(key)}/confirm',
          );
          return Sandbox.fromJson(json as Map<String, dynamic>);
        },
        onDiscard: (key) async {
          await context.app.api.delete(
            '/api/v1/admin/sandboxes/${Uri.encodeComponent(key)}',
          );
        },
      ),
    );
    await _loadData();
    if (created != null && mounted) {
      showAppSnackBar(context, '${created.name} created');
    }
  }

  Future<void> _scanSandboxLinks(Sandbox sandbox) async {
    final colab = TextEditingController();
    final drive = TextEditingController();
    final colabToken = TextEditingController();
    final driveToken = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Sandbox MCP links · ${sandbox.name}'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('MCP for Google Colab',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                TextField(
                  controller: colab,
                  decoration: const InputDecoration(
                    labelText: 'MCP link',
                    hintText:
                        'https://agentmesh-aoq.pages.dev/ritam-gaming/Collab/MCP',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.url,
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: colabToken,
                  decoration: const InputDecoration(
                      labelText: 'Access token (optional)',
                      border: OutlineInputBorder()),
                  obscureText: true,
                ),
                const SizedBox(height: 16),
                const Text('that account MCP for Google Drive',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                TextField(
                  controller: drive,
                  decoration: const InputDecoration(
                    labelText: 'MCP link',
                    hintText:
                        'https://agentmesh-aoq.pages.dev/ritam-gaming/Drive/MCP',
                    border: OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.url,
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: driveToken,
                  decoration: const InputDecoration(
                      labelText: 'Access token (optional)',
                      border: OutlineInputBorder()),
                  obscureText: true,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Scan tools')),
        ],
      ),
    );
    if (saved != true) return;
    final links = <String, String>{
      'google_colab': colab.text.trim(),
      'google_drive': drive.text.trim(),
    };
    if (links.values.every((link) => link.isEmpty)) return;
    try {
      for (final provider in links.keys) {
        final endpoint = links[provider] ?? '';
        if (endpoint.isEmpty) continue;
        final raw = provider == 'google_colab'
            ? colabToken.text.trim()
            : driveToken.text.trim();
        final result = await context.app.api.post(
          '/api/v1/admin/sandboxes/${Uri.encodeComponent(sandbox.id)}/mcp/$provider',
          body: <String, dynamic>{
            'endpoint': endpoint,
            if (raw.isNotEmpty) 'auth_token': raw,
          },
        ) as Map<String, dynamic>;
        final parsed = SandboxConnectResult.fromJson(result);
        if (parsed.authRequired) {
          throw ApiException(parsed.error ?? 'MCP link requires authorization');
        }
      }
      await _loadData();
      if (mounted) showAppSnackBar(context, 'Tools rescanned');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _rescanSandbox(Sandbox sandbox) async {
    if (!_busySandboxes.add(sandbox.id)) return;
    if (mounted) setState(() {});
    try {
      await context.app.api.post(
        '/api/v1/admin/sandboxes/${Uri.encodeComponent(sandbox.id)}/rescan',
        body: <String, dynamic>{},
      );
      await _loadData();
      if (mounted) showAppSnackBar(context, '${sandbox.name} tools rescanned');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      _busySandboxes.remove(sandbox.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _confirmSandbox(Sandbox sandbox) async {
    try {
      await context.app.api.post(
        '/api/v1/admin/sandboxes/${Uri.encodeComponent(sandbox.id)}/confirm',
      );
      await _loadData();
      if (mounted) showAppSnackBar(context, '${sandbox.name} is ready');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _deleteSandbox(Sandbox sandbox) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Delete sandbox?',
      message: 'Remove ${sandbox.name} and its Colab and Drive MCPs?',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.api.delete(
        '/api/v1/admin/sandboxes/${Uri.encodeComponent(sandbox.id)}',
      );
      await _loadData();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Widget _sandboxCard(Sandbox sandbox) => Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
          child: Row(
            children: [
              const Icon(Icons.science_outlined, color: AppColors.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(sandbox.name,
                              style: Theme.of(context).textTheme.titleSmall),
                        ),
                        const SizedBox(width: 8),
                        StatusChip(
                            label: sandbox.status,
                            tone: toneForStatus(sandbox.status)),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(sandbox.email,
                        style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 4),
                    Text(
                      'Colab ${sandbox.colab.enabledToolCount}/${sandbox.colab.toolCount} tools · '
                      'Drive ${sandbox.drive.enabledToolCount}/${sandbox.drive.toolCount} tools',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              Wrap(
                children: [
                  _smallAction(
                    Icons.refresh,
                    'Refresh tools',
                    () => _rescanSandbox(sandbox),
                    enabled: sandbox.status != 'draft',
                    busy: _busySandboxes.contains(sandbox.id),
                  ),
                  _smallAction(Icons.link_outlined, 'MCP links',
                      () => _scanSandboxLinks(sandbox)),
                  if (sandbox.status != 'ready')
                    _smallAction(Icons.check_circle_outline, 'Confirm sandbox',
                        () => _confirmSandbox(sandbox)),
                  _smallAction(Icons.delete_outline, 'Delete sandbox',
                      () => _deleteSandbox(sandbox)),
                ],
              ),
            ],
          ),
        ),
      );

  Widget _sandboxTab() => RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SectionTitle(
              'Sandboxes',
              action: FilledButton.icon(
                onPressed: _addSandbox,
                icon: const Icon(Icons.add),
                label: const Text('Add sandbox'),
              ),
            ),
            const SizedBox(height: 8),
            if (_dataLoading)
              const Card(
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 10),
                      Text('Loading sandboxes…'),
                    ],
                  ),
                ),
              )
            else if (_sandboxes.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      const Icon(Icons.science_outlined,
                          size: 40, color: AppColors.quiet),
                      const SizedBox(height: 10),
                      const Text('No sandboxes yet.'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _addSandbox,
                        icon: const Icon(Icons.add),
                        label: const Text('Add sandbox'),
                      ),
                    ],
                  ),
                ),
              )
            else
              ..._sandboxes.map(_sandboxCard),
            const SizedBox(height: 12),
            const Text(
              'A sandbox pairs one Google Colab MCP with one Drive MCP. '
              'Paste a link to scan its tools, then confirm to make them '
              'available to agents. Use Refresh tools later to find newly '
              'published tools without deleting the sandbox.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      );

  Future<void> _configure(ManagedMcpOption option) async {
    final endpoint = TextEditingController();
    final token = TextEditingController();
    final account = TextEditingController(text: option.accountEmail ?? option.sessionKey);
    final shared = option.accountScoped;
    final exampleEndpoint = switch (option.provider) {
      'google_colab' => 'https://agentmesh-aoq.pages.dev/Collab/MCP',
      'google_drive' => 'https://agentmesh-aoq.pages.dev/Drive/MCP',
      _ => 'https://mcp.example.com/mcp',
    };
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Configure ${shared ? option.sessionLabel ?? option.accountEmail ?? "session" : option.displayName}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: endpoint,
                decoration: InputDecoration(
                  labelText: 'Endpoint',
                  hintText: exampleEndpoint,
                ),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: token,
                decoration: const InputDecoration(labelText: 'Token (optional)'),
                obscureText: true,
              ),
              if (shared)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: TextField(
                    controller: account,
                    decoration: const InputDecoration(labelText: 'Google account'),
                    keyboardType: TextInputType.emailAddress,
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Save')),
        ],
      ),
    );
    if (saved != true || endpoint.text.trim().isEmpty) return;
    try {
      await context.app.api.put(
        '/api/v1/admin/managed-mcp/${option.provider}',
        query: _sessionQuery(option),
        body: <String, dynamic>{
          'endpoint': endpoint.text.trim(),
          if (token.text.isNotEmpty) 'auth_token': token.text,
          if (shared) 'account_email': account.text.trim(),
        },
      );
      await _loadData();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _openTools(ManagedMcpOption option) async {
    final local = List<ManagedMcpTool>.from(_toolsFor(option));
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        '${option.sessionLabel ?? option.displayName} · ${option.provider}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.refresh),
                      onPressed: () async {
                        try {
                          final rows = await context.app.api.post(
                                '/api/v1/admin/managed-mcp/${option.provider}/discover-tools',
                                query: _sessionQuery(option),
                                body: <String, dynamic>{},
                              ) as List<dynamic>;
                          final next = rows.whereType<Map<String, dynamic>>()
                              .map(ManagedMcpTool.fromJson)
                              .toList();
                          setSheetState(() => local
                            ..clear()
                            ..addAll(next));
                          await _loadData();
                        } on ApiException catch (exc) {
                          if (mounted) showAppSnackBar(context, exc.message, isError: true);
                        }
                      },
                    ),
                  ],
                ),
                if (local.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Text('No tools'),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: local.length,
                      itemBuilder: (_, index) {
                        final tool = local[index];
                        return SwitchListTile(
                          title: Text(tool.name),
                          value: tool.enabled,
                          onChanged: (value) async {
                            try {
                              await context.app.api.patch(
                                '/api/v1/admin/managed-mcp/tools/${tool.id}',
                                body: <String, dynamic>{'enabled': value},
                              );
                              setSheetState(() => local[index] = tool.copyWith(enabled: value));
                              await _loadData();
                            } on ApiException catch (exc) {
                              if (mounted) showAppSnackBar(context, exc.message, isError: true);
                            }
                          },
                          secondary: IconButton(
                            icon: Icon(tool.requiresApproval ? Icons.lock_outline : Icons.lock_open),
                            onPressed: () async {
                              final next = !tool.requiresApproval;
                              try {
                                await context.app.api.patch(
                                  '/api/v1/admin/managed-mcp/tools/${tool.id}',
                                  body: <String, dynamic>{'requires_approval': next},
                                );
                                setSheetState(() =>
                                    local[index] = tool.copyWith(requiresApproval: next));
                                await _loadData();
                              } on ApiException catch (exc) {
                                if (mounted) showAppSnackBar(context, exc.message, isError: true);
                              }
                            },
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _test(ManagedMcpOption option) async {
    try {
      final result = await context.app.api.post(
            '/api/v1/admin/managed-mcp/${option.provider}/test',
            query: _sessionQuery(option),
            body: <String, dynamic>{},
          ) as Map<String, dynamic>;
      if (mounted) showAppSnackBar(context, 'OK · ${(result['tools'] as List?)?.length ?? 0} tools');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _toggle(ManagedMcpOption option) async {
    try {
      final action = option.status == 'active' ? 'disable' : 'enable';
      await context.app.api.post(
        '/api/v1/admin/managed-mcp/${option.provider}/$action',
        query: _sessionQuery(option),
      );
      await _loadData();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _setRetention(int days) async {
    try {
      await context.app.api.patch(
        '/api/v1/admin/storage',
        body: <String, dynamic>{'retention_days': days},
      );
      await _loadData();
      if (mounted) {
        showAppSnackBar(
          context,
          days == 0 ? 'Uploads will never expire' : 'Retention set to $days days',
        );
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<int?> _askCustomRetention(int current) async {
    final controller = TextEditingController(
      text: current > 0 ? '$current' : '',
    );
    return showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Custom retention'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Days',
            helperText: '1–3650 days, or 0 to keep forever',
            border: OutlineInputBorder(),
          ),
          keyboardType: TextInputType.number,
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(null),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final days = int.tryParse(controller.text.trim());
              if (days == null || days < 0 || days > 3650) return;
              Navigator.of(dialogContext).pop(days);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickRetention() async {
    final current = _storage?.retentionDays ?? 7;
    const presets = <int, String>{
      7: '7 days',
      1: '1 day',
      2: '2 days',
      0: 'Never',
    };
    final selected = await showModalBottomSheet<int>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Row(
                children: [
                  const Icon(Icons.schedule, size: 18),
                  const SizedBox(width: 8),
                  Text('Upload retention', style: Theme.of(context).textTheme.titleMedium),
                ],
              ),
            ),
            ...presets.entries.map(
              (entry) => ListTile(
                leading: Icon(
                  current == entry.key ? Icons.check_circle : Icons.radio_button_unchecked,
                  color: current == entry.key ? AppColors.accent : null,
                ),
                title: Text(entry.value),
                onTap: () => Navigator.of(sheetContext).pop(entry.key),
              ),
            ),
            ListTile(
              leading: Icon(
                presets.containsKey(current) ? Icons.tune : Icons.check_circle,
                color: presets.containsKey(current) ? null : AppColors.accent,
              ),
              title: const Text('Custom…'),
              subtitle: Text('Currently ${_storage?.retentionLabel ?? '7 days'}'),
              onTap: () => Navigator.of(sheetContext).pop(-1),
            ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    if (selected == -1) {
      final custom = await _askCustomRetention(current);
      if (custom != null) await _setRetention(custom);
      return;
    }
    await _setRetention(selected);
  }

  Future<void> _prune() async {
    try {
      final result = await context.app.api.post('/api/v1/admin/storage/prune') as Map<String, dynamic>;
      await _loadData();
      if (mounted) showAppSnackBar(context, 'Purged ${result['deleted'] ?? 0}');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<String?> _saveGitHubConfig({
    required String adminLogin,
    required String repository,
    required String email,
    required String token,
  }) async {
    try {
      await context.app.api.put(
        '/api/v1/admin/infra/github/config',
        body: <String, dynamic>{
          'admin_login': adminLogin,
          'repository': repository,
          'email': email,
          if (token.isNotEmpty) 'token': token,
        },
      );
      await _loadData();
      if (mounted) {
        showAppSnackBar(context, 'GitHub repository configuration saved');
      }
      return null;
    } on ApiException catch (exc) {
      return exc.message;
    } catch (_) {
      return 'Could not save GitHub configuration.';
    }
  }

  Future<String?> _saveCloudGitHubConfig({
    required String adminLogin,
    required String repository,
    required String email,
    required String token,
  }) async {
    final app = context.app;
    final client = ControlPlaneAdminClient(
      baseUrl: AppConfig.controlPlaneUrl,
      accessTokenGetter: () => app.api.accessToken,
      client: app.api.httpClient,
    );
    try {
      final response = await client.put('/api/v1/infra/github/config', body: <String, dynamic>{
        'admin_login': adminLogin,
        'repository': repository,
        'email': email,
        if (token.isNotEmpty) 'token': token,
      });
      if (!mounted) return null;
      final config = (response as Map<String, dynamic>?)?['config'];
      if (config is Map<String, dynamic>) {
        setState(() => _githubConfig = AdminGitHubConfig.fromJson(config));
      }
      showAppSnackBar(context, 'GitHub repository-admin configuration saved');
      return null;
    } on ApiException catch (exc) {
      return exc.message;
    } catch (_) {
      return 'Could not save GitHub configuration.';
    }
  }

  Future<String?> _clearCloudGitHubConfig() async {
    final app = context.app;
    final client = ControlPlaneAdminClient(
      baseUrl: AppConfig.controlPlaneUrl,
      accessTokenGetter: () => app.api.accessToken,
      client: app.api.httpClient,
    );
    try {
      await client.delete('/api/v1/infra/github/config');
      if (!mounted) return null;
      setState(() => _githubConfig = null);
      showAppSnackBar(context, 'Admin GitHub configuration cleared');
      return null;
    } on ApiException catch (exc) {
      return exc.message;
    } catch (_) {
      return 'Could not clear GitHub configuration.';
    }
  }

  Future<String?> _clearGitHubConfig() async {
    try {
      await context.app.api.delete('/api/v1/admin/infra/github/config');
      await _loadData();
      if (mounted) {
        showAppSnackBar(context, 'Admin GitHub configuration cleared');
      }
      return null;
    } on ApiException catch (exc) {
      return exc.message;
    } catch (_) {
      return 'Could not clear GitHub configuration.';
    }
  }

  Widget _smallAction(
    IconData icon,
    String tooltip,
    VoidCallback onPressed, {
    bool enabled = true,
    bool busy = false,
  }) =>
      IconButton(
        icon: busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(icon, size: 18),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
        onPressed: enabled && !busy ? onPressed : null,
      );

  Widget _standaloneCard(ManagedMcpOption option) {
    final tools = _toolsFor(option);
    return InteractiveSurfaceCard(
      padding: EdgeInsets.zero,
      radius: AppTheme.radius,
      onTap: option.configured && tools.isNotEmpty ? () => _openTools(option) : null,
      child: ListTile(
        leading: const Icon(Icons.code, color: AppColors.accent),
        title: Text(option.displayName),
        subtitle: Text('${option.enabledToolCount}/${option.toolCount} tools · ${option.status}'),
        trailing: Wrap(
          children: [
            _smallAction(Icons.edit_outlined, 'Configure', () => _configure(option)),
            if (option.configured) ...[
              _smallAction(Icons.tune, 'Tools', () => _openTools(option)),
              _smallAction(Icons.network_check, 'Test', () => _test(option)),
              _smallAction(
                option.status == 'active' ? Icons.block : Icons.play_arrow,
                option.status == 'active' ? 'Disable' : 'Enable',
                () => _toggle(option),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _platformTab() {
    final storage = _storage;
    final standalone = _options
        .where((option) => !option.accountScoped && option.provider == 'github')
        .toList();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SectionTitle('GitHub repository access'),
        const SizedBox(height: 8),
        GitHubConfigCard(
          config: _githubConfig,
          loading: _dataLoading,
          onSave: _saveGitHubConfig,
          onClear: _clearGitHubConfig,
        ),
        const SizedBox(height: 18),
        if (standalone.isNotEmpty) ...[
          const SectionTitle('Other MCP'),
          const SizedBox(height: 8),
          ...standalone.map(_standaloneCard),
          const SizedBox(height: 18),
        ],
        const SectionTitle('Storage'),
        const SizedBox(height: 8),
        if (storage == null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(_dataLoading ? Icons.hourglass_top : Icons.cloud_off_outlined,
                      color: AppColors.quiet),
                  const SizedBox(height: 8),
                  Text(_dataLoading
                      ? 'Loading storage status…'
                      : 'Storage status is unavailable.'),
                  if (!_dataLoading) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () => _loadData(),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ],
              ),
            ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${storage.freeLabel} left',
                              style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 2),
                          Text(storage.quotaDetailLabel,
                              style: Theme.of(context).textTheme.bodySmall),
                        ],
                      ),
                      Text(storage.quotaLabel,
                          style: Theme.of(context).textTheme.titleSmall),
                    ],
                  ),
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                    value: (storage.usedPercent / 100).clamp(0.0, 1.0).toDouble(),
                    minHeight: 6,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${storage.usedLabel} used · ${storage.activeFiles} files · '
                    '${storage.expiredFiles} expired',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: _pickRetention,
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              border: Border.all(color: Theme.of(context).dividerColor),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.schedule, size: 18),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('Retention',
                                          style: Theme.of(context).textTheme.bodySmall),
                                      Text(storage.retentionLabel,
                                          style: Theme.of(context).textTheme.titleSmall),
                                    ],
                                  ),
                                ),
                                const Icon(Icons.expand_more, size: 18),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _prune,
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: const Text('Prune'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _modelsTab() => ModelsTab(
        data: _models,
        loading: _dataLoading,
        onRefresh: _loadData,
      );

  @override
  Widget build(BuildContext context) {
    Widget content;
    if (_checking) {
      content = const LoadingView(label: 'Checking admin access…');
    } else if (!_allowed) {
      content = Center(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline, size: 40, color: AppColors.accent),
                const SizedBox(height: 12),
                Text('Admin access', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                Text(_denied ?? 'Not allowed', textAlign: TextAlign.center),
                if (_allowlistMissing) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Ask the owner to add your email address to '
                    'ADMIN_ALLOWED_EMAILS on the server.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => _reload(),
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
      );
    } else if (_cloudOnly) {
      content = Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: AppColors.accent.withValues(alpha: 0.12),
            child: Text(
              'Cloudflare control plane online. Backend-dependent admin tabs '
              'appear when a Codespace runner is ready.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          Expanded(
            child: DefaultTabController(
              length: 1,
              child: Column(
                children: [
                  const TabBar(
                    isScrollable: true,
                    tabs: <Widget>[
                      Tab(text: 'GitHub Admin'),
                    ],
                  ),
                  Expanded(
                    child: TabBarView(
                      children: <Widget>[
                        ListView(
                          padding: const EdgeInsets.all(16),
                          children: <Widget>[
                            GitHubConfigCard(
                              config: _githubConfig,
                              loading: _dataLoading,
                              onSave: _saveCloudGitHubConfig,
                              onClear: _clearCloudGitHubConfig,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    } else {
      content = DefaultTabController(
        length: 5,
        child: Column(
          children: [
            if (_dataLoading)
              const LinearProgressIndicator(minHeight: 2, color: AppColors.accent),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.update, size: 14, color: AppColors.quiet),
                  const SizedBox(width: 6),
                  Text(
                    _loadedAt == null
                        ? 'Waiting for admin data…'
                        : 'Updated ${TimeOfDay.fromDateTime(_loadedAt!).format(context)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _dataLoading ? null : () => _loadData(),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Refresh data'),
                  ),
                ],
              ),
            ),
            if (_dataError != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: AppColors.danger.withValues(alpha: 0.12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Some admin data is unavailable: $_dataError',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    TextButton(
                      onPressed: _dataLoading ? null : () => _loadData(),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < 520;
                return TabBar(
                  isScrollable: narrow,
                  tabAlignment: narrow ? TabAlignment.start : TabAlignment.fill,
                  labelPadding: EdgeInsets.symmetric(horizontal: narrow ? 16 : 8),
                  tabs: const [
                    Tab(text: 'Sandbox', icon: Icon(Icons.science_outlined, size: 18)),
                    Tab(text: 'Models', icon: Icon(Icons.auto_awesome, size: 18)),
                    Tab(text: 'Tools', icon: Icon(Icons.build_outlined, size: 18)),
                    Tab(text: 'Monitor', icon: Icon(Icons.dashboard, size: 18)),
                    Tab(text: 'Platform', icon: Icon(Icons.tune, size: 18)),
                  ],
                );
              },
            ),
            Expanded(
              child: TabBarView(
                children: [
                  _sandboxTab(),
                  _modelsTab(),
                  const ToolsTab(),
                  const MonitorTab(),
                  _platformTab(),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin'),
        leading: const BackButton(),
        actions: [
          IconButton(
            tooltip: 'Reload admin',
            onPressed: _checking ? null : () => _reload(),
            icon: const Icon(Icons.refresh),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(child: content),
    );
  }
}
