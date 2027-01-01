import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../core/platform_url.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Workspace MCP servers. Only Streamable HTTP is supported; tokens are entered
/// here once and stored encrypted server-side, never in the client.
class McpHubScreen extends StatefulWidget {
  const McpHubScreen({super.key});

  @override
  State<McpHubScreen> createState() => _McpHubScreenState();
}

class _McpHubScreenState extends State<McpHubScreen> {
  List<McpServer> _servers = <McpServer>[];
  final Map<String, List<McpTool>> _tools = <String, List<McpTool>>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _loading = true);
    try {
      final rows = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/mcp-servers') as List<dynamic>;
      final servers = rows.whereType<Map<String, dynamic>>().map(McpServer.fromJson).toList();
      final tools = <String, List<McpTool>>{};
      for (final server in servers) {
        final serverTools = await context.app.api.get('/api/v1/mcp-servers/${server.id}/tools') as List<dynamic>;
        tools[server.id] = serverTools.whereType<Map<String, dynamic>>().map(McpTool.fromJson).toList();
      }
      if (!mounted) return;
      setState(() {
        _servers = servers;
        _tools.clear();
        _tools.addAll(tools);
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final name = TextEditingController();
    final endpoint = TextEditingController();
    final token = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add MCP server'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 10),
            TextField(
              controller: endpoint,
              decoration: const InputDecoration(
                labelText: 'MCP link (HTTPS)',
                hintText: 'https://example.com/Collab/MCP',
              ),
              keyboardType: TextInputType.url,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: token,
              decoration: const InputDecoration(
                labelText: 'Bearer token (only if OAuth is unavailable)',
              ),
              obscureText: true,
            ),
            const SizedBox(height: 8),
            const Text(
              'We check the link automatically: protected servers open their sign-in page, '
              'open servers have all tools discovered at once. Private addresses are blocked.',
              style: TextStyle(fontSize: 11),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (result != true) return;
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final json = await context.app.api.post(
        '/api/v1/workspaces/${workspace.id}/mcp-servers',
        body: <String, dynamic>{
          'name': name.text.trim(),
          'endpoint': endpoint.text.trim(),
          'transport': 'streamable_http',
          if (token.text.isNotEmpty) 'auth_token': token.text,
        },
      ) as Map<String, dynamic>;
      await _finishConnect(McpConnectResult.fromJson(json));
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  /// One place handles both paths: OAuth redirect or immediate tool discovery.
  Future<void> _finishConnect(McpConnectResult result) async {
    await _load();
    if (!mounted) return;
    if (result.error != null) {
      showAppSnackBar(context, result.error!, isError: true);
      return;
    }
    if (result.authRequired && result.authorizationUrl != null) {
      showAppSnackBar(context, 'Opening authorization…');
      await navigateToExternal(result.authorizationUrl!);
      return;
    }
    showAppSnackBar(
      context,
      result.tools.isEmpty
          ? 'Connected · no tools discovered'
          : 'Discovered ${result.tools.length} tools — enable the ones you want',
    );
  }

  Future<void> _connect(McpServer server) async {
    try {
      final json = await context.app.api.post(
        '/api/v1/mcp-servers/${server.id}/connect',
        body: <String, dynamic>{},
      ) as Map<String, dynamic>;
      await _finishConnect(McpConnectResult.fromJson(json));
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _discover(McpServer server) async {
    try {
      final rows = await context.app.api.post('/api/v1/mcp-servers/${server.id}/discover-tools') as List<dynamic>;
      if (!mounted) return;
      setState(() => _tools[server.id] = rows.whereType<Map<String, dynamic>>().map(McpTool.fromJson).toList());
      showAppSnackBar(context, 'Discovered ${_tools[server.id]!.length} tools');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _test(McpServer server) async {
    try {
      final result = await context.app.api.post(
        '/api/v1/mcp-servers/${server.id}/test',
        body: <String, dynamic>{},
      ) as Map<String, dynamic>;
      if (mounted) showAppSnackBar(context, 'Healthy · ${(result['tools'] as List?)?.length ?? 0} tools');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _setTool(McpTool tool, {bool? enabled, bool? requiresApproval}) async {
    final body = <String, dynamic>{
      if (enabled != null) 'enabled': enabled,
      if (requiresApproval != null) 'requires_approval': requiresApproval,
    };
    try {
      final result = await context.app.api.patch('/api/v1/mcp-tools/${tool.id}', body: body) as Map<String, dynamic>;
      final updated = McpTool.fromJson(result);
      if (!mounted) return;
      setState(() {
        final list = _tools[tool.serverId];
        if (list != null) {
          final index = list.indexWhere((item) => item.id == tool.id);
          if (index >= 0) list[index] = updated;
        }
      });
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _delete(McpServer server) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Disable ${server.name}?',
      message: 'Its tools will no longer be available to agents.',
      confirmLabel: 'Disable',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.api.delete('/api/v1/mcp-servers/${server.id}');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SecondaryPageScaffold(
      title: 'MCP',
      child: Column(
        children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              const copy = Text(
                'Paste an MCP link and we will handle sign-in and tool discovery. Tools stay disabled until you enable them here.',
              );
              final button = FilledButton.icon(
                onPressed: _create,
                icon: const Icon(Icons.add),
                label: const Text('Add server'),
              );
              if (constraints.maxWidth < 540) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [copy, const SizedBox(height: 12), button],
                );
              }
              return Row(
                children: [
                  const Expanded(child: copy),
                  const SizedBox(width: 12),
                  button,
                ],
              );
            },
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
          ),
        Expanded(
          child: _loading
              ? const LoadingView()
              : _servers.isEmpty
                  ? EmptyState(
                      icon: Icons.hub_outlined,
                      title: 'No MCP servers',
                      message: 'Add a server to expose its tools to your agents.',
                      actionLabel: 'Add server',
                      onAction: _create,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: _servers.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final server = _servers[index];
                        final tools = _tools[server.id] ?? <McpTool>[];
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: ExpansionTile(
                            leading: const Icon(Icons.hub_outlined, color: AppColors.accent),
                            title: Text(server.name),
                            subtitle: Text(server.endpoint, overflow: TextOverflow.ellipsis),
                            trailing: Wrap(spacing: 6, children: [
                              StatusChip(
                                label: server.health,
                                tone: server.health == 'healthy'
                                    ? StatusTone.success
                                    : server.health == 'blocked' ? StatusTone.danger : StatusTone.neutral,
                              ),
                              StatusChip(label: server.status),
                            ]),
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                child: Wrap(spacing: 8, children: [
                                  if (server.status == 'awaiting_auth' ||
                                      server.health == 'unauthorized')
                                    OutlinedButton.icon(
                                      onPressed: () => _connect(server),
                                      icon: const Icon(Icons.login),
                                      label: const Text('Connect'),
                                    )
                                  else
                                    OutlinedButton.icon(
                                      onPressed: () => _connect(server),
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('Recheck'),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: () => _test(server),
                                    icon: const Icon(Icons.network_check),
                                    label: const Text('Test'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () => _discover(server),
                                    icon: const Icon(Icons.travel_explore),
                                    label: const Text('Discover tools'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () => _delete(server),
                                    icon: const Icon(Icons.block),
                                    label: const Text('Disable'),
                                  ),
                                ]),
                              ),
                              if (tools.isEmpty)
                                const ListTile(title: Text('No tools discovered yet'))
                              else
                                ...tools.map((tool) => SwitchListTile(
                                      title: Text(tool.name),
                                      subtitle: Text(tool.description, maxLines: 2),
                                      value: tool.enabled,
                                      onChanged: (value) => _setTool(tool, enabled: value),
                                      secondary: IconButton(
                                        tooltip: tool.requiresApproval ? 'Approval required' : 'No approval',
                                        icon: Icon(tool.requiresApproval ? Icons.lock : Icons.lock_open),
                                        onPressed: () => _setTool(
                                          tool,
                                          requiresApproval: !tool.requiresApproval,
                                        ),
                                      ),
                                    )),
                            ],
                          ),
                        );
                      },
                     ),
          ),
        ],
      ),
    );
  }
}
