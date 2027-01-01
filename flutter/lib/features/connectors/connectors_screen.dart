import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_motion.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';
import 'custom_connector_screen.dart';

/// Dark connector marketplace with working search, tabs, custom connector
/// descriptors and account connection/disconnect actions.
class ConnectorsScreen extends StatefulWidget {
  const ConnectorsScreen({
    this.onOpenMcp,
    this.onOpenSettings,
    super.key,
  });

  final VoidCallback? onOpenMcp;
  final VoidCallback? onOpenSettings;

  @override
  State<ConnectorsScreen> createState() => _ConnectorsScreenState();
}

class _ConnectorsScreenState extends State<ConnectorsScreen> {
  static const List<String> _tabs = <String>[
    'Home',
    'All connectors',
    'Enabled',
    'Custom',
  ];

  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  List<Connector> _catalog = <Connector>[];
  List<ConnectorAccount> _accounts = <ConnectorAccount>[];
  List<CustomConnector> _custom = <CustomConnector>[];
  String _tab = 'Home';
  bool _loading = true;
  bool _searching = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final catalog = await context.app.api.get('/api/v1/connectors/catalog') as List<dynamic>;
      final accounts = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/connector-accounts') as List<dynamic>;
      final custom = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/custom-connectors') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _catalog = catalog.whereType<Map<String, dynamic>>().map(Connector.fromJson).toList();
        _accounts = accounts.whereType<Map<String, dynamic>>().map(ConnectorAccount.fromJson).toList();
        _custom = custom.whereType<Map<String, dynamic>>().map(CustomConnector.fromJson).toList();
        _loading = false;
      });
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _error = exc.message;
        _loading = false;
      });
    }
  }

  bool _connected(String provider) => _accounts.any(
        (item) => item.provider == provider && item.status == 'connected',
      );

  Future<void> _authorize(Connector connector) async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final result = await context.app.api.post(
        '/api/v1/connectors/${connector.provider}/authorize',
        query: <String, String>{'workspace_id': workspace.id},
      ) as Map<String, dynamic>;
      final url = Uri.tryParse((result['authorization_url'] ?? '').toString());
      if (url == null || !url.hasScheme) {
        throw const ApiException('No authorization URL returned');
      }
      final launched = await launchUrl(url, mode: LaunchMode.externalApplication);
      if (!launched && mounted) showAppSnackBar(context, 'Could not open the authorization page', isError: true);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _disconnect(ConnectorAccount account) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Disconnect ${account.displayName.isEmpty ? account.provider : account.displayName}?',
      message: 'The stored access token will be removed from this workspace.',
      confirmLabel: 'Disconnect',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.api.post('/api/v1/connector-accounts/${account.id}/disconnect');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _deleteCustom(CustomConnector connector) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Delete ${connector.name}?',
      message: 'This connector descriptor will be removed from this workspace.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.api.delete('/api/v1/custom-connectors/${connector.id}');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _openCustomEditor([CustomConnector? existing]) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) => CustomConnectorScreen(existing: existing),
      ),
    );
    if (changed == true) await _load();
  }

  void _showAddCustomMenu(BuildContext buttonContext) async {
    final box = buttonContext.findRenderObject() as RenderBox;
    final rect = RelativeRect.fromRect(
      box.localToGlobal(Offset.zero) & box.size,
      Offset.zero & MediaQuery.sizeOf(context),
    );
    final choice = await showMenu<String>(
      context: context,
      position: rect,
      color: const Color(0xFF222222),
      elevation: 20,
      constraints: const BoxConstraints(minWidth: 250, maxWidth: 300),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      items: const [
        PopupMenuItem<String>(
          value: 'custom',
          child: _MenuRow(Icons.extension_outlined, 'Custom connector', 'Connect an API to your workspace'),
        ),
        PopupMenuItem<String>(
          value: 'mcp',
          child: _MenuRow(Icons.hub_outlined, 'MCP server', 'Connect an MCP to your chat'),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'custom') {
      await _openCustomEditor();
    } else if (choice == 'mcp') {
      widget.onOpenMcp?.call();
    }
  }

  IconData _iconFor(String provider) {
    final p = provider.toLowerCase();
    if (p.contains('drive')) return Icons.folder_shared_outlined;
    if (p.contains('gmail')) return Icons.mail_outline;
    if (p.contains('github')) return Icons.code;
    if (p.contains('slack')) return Icons.chat_bubble_outline;
    if (p.contains('maps')) return Icons.map_outlined;
    if (p.contains('search')) return Icons.bar_chart;
    if (p.contains('firecrawl')) return Icons.local_fire_department_outlined;
    return Icons.extension_outlined;
  }

  bool _matches(String value) {
    final query = _search.text.trim().toLowerCase();
    return query.isEmpty || value.toLowerCase().contains(query);
  }

  Widget _connectorRow({
    required IconData icon,
    required String name,
    required String description,
    Widget? trailing,
    VoidCallback? onTap,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: InteractiveSurfaceCard(
          onTap: onTap,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          radius: 16,
          color: const Color(0xFF222222),
          borderColor: const Color(0xFF2E2E2E),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                alignment: Alignment.center,
                child: Icon(icon, color: const Color(0xFF3B3B3B), size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    if (description.isNotEmpty)
                      Text(
                        description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
                      ),
                  ],
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
        ),
      );

  Widget _section(String title, List<Widget> rows) {
    final visible = rows.where((row) => row is! SizedBox || true).toList();
    if (visible.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 4, 10),
          child: Row(
            children: [
              Text(
                title,
                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const Spacer(),
              const Icon(Icons.chevron_right, color: Colors.white54),
            ],
          ),
        ),
        ...visible,
        const SizedBox(height: 12),
      ],
    );
  }

  List<Widget> _catalogRows(Iterable<Connector> rows) => rows.where((item) => _matches(item.displayName)).map((item) {
        final isConnected = _connected(item.provider);
        return _connectorRow(
          icon: _iconFor(item.provider),
          name: item.displayName,
          description: item.description,
          trailing: item.enabled
              ? TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(64, 40)),
                  onPressed: isConnected ? null : () => _authorize(item),
                  child: Text(isConnected ? 'Connected' : 'Connect'),
                )
              : const Text('Soon', style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
        );
      }).toList();

  List<Widget> _customRows() => _custom.where((item) => _matches(item.name)).map((item) => _connectorRow(
        icon: Icons.extension_outlined,
        name: item.name,
        description: item.shortDescription.isEmpty ? item.category : item.shortDescription,
        trailing: PopupMenuButton<String>(
          icon: const Icon(Icons.more_horiz, color: Colors.white70),
          color: const Color(0xFF222222),
          onSelected: (choice) {
            if (choice == 'edit') {
              _openCustomEditor(item);
            } else {
              _deleteCustom(item);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem<String>(value: 'edit', child: Text('Edit', style: TextStyle(color: Colors.white))),
            PopupMenuItem<String>(
              value: 'delete',
              child: Text('Delete', style: TextStyle(color: Color(0xFFFF6B6B))),
            ),
          ],
        ),
        onTap: () => _openCustomEditor(item),
      )).toList();

  List<Widget> _accountRows() => _accounts.where((item) => _matches(item.displayName)).map((item) => _connectorRow(
        icon: Icons.link,
        name: item.displayName.isEmpty ? item.provider : item.displayName,
        description: item.status,
        trailing: TextButton(
          onPressed: () => _disconnect(item),
          child: const Text('Disconnect'),
        ),
      )).toList();

  List<Widget> _body() {
    if (_tab == 'Custom') {
      return [
        if (_customRows().isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Text('No custom connectors yet. Use Add custom to create one.',
                style: TextStyle(color: Color(0xFFA1A1AA))),
          )
        else
          ..._customRows(),
      ];
    }
    if (_tab == 'Enabled') {
      return [
        _section('Connected', _accountRows()),
        _section('Enabled', _catalogRows(_catalog.where((item) => item.enabled))),
        _section('Custom', _custom.where((item) => item.enabled).map((item) => _connectorRow(
              icon: Icons.extension_outlined,
              name: item.name,
              description: item.shortDescription,
              trailing: TextButton(onPressed: () => _openCustomEditor(item), child: const Text('Edit')),
            )).toList()),
      ];
    }
    if (_tab == 'All connectors') {
      return [
        _section('Custom', _customRows()),
        _section('All connectors', _catalogRows(_catalog)),
      ];
    }
    final popularOrder = <String>[
      'google_search_console',
      'google_maps_platform',
      'gmail',
      'google_drive',
      'github',
      'slack',
      'confluence',
      'firecrawl',
    ];
    final popular = <Connector>[];
    for (final provider in popularOrder) {
      final match = _catalog.where((item) => item.provider == provider);
      if (match.isNotEmpty) popular.add(match.first);
    }
    return [
      _section('Popular', _catalogRows(popular)),
      _section('Get found and grow', _catalogRows(_catalog.where(
        (item) => <String>['google_search_console', 'google_maps_platform', 'gmail', 'google_meet']
            .contains(item.provider),
      ))),
      _section('Sell and get paid', _customRows()),
      _section('Connected', _accountRows()),
    ];
  }

  @override
  Widget build(BuildContext context) => SecondaryPageScaffold(
        title: 'Connectors',
        maxWidth: 960,
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
          children: [
            Row(
              children: [
                const Icon(Icons.hub_outlined, color: Colors.white, size: 26),
                const Spacer(),
                Builder(
                  builder: (buttonContext) => OutlinedButton.icon(
                    onPressed: () => _showAddCustomMenu(buttonContext),
                    icon: const Icon(Icons.keyboard_arrow_down, size: 16),
                    label: const Text('Add custom'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Color(0xFF4A4A4A)),
                      shape: const StadiumBorder(),
                    ),
                  ),
                ),
                if (widget.onOpenSettings != null) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    onPressed: widget.onOpenSettings!,
                    icon: const Icon(Icons.settings_outlined, color: Colors.white),
                    tooltip: 'Connector settings',
                  ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _search,
              focusNode: _searchFocus,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Search connectors',
                hintStyle: const TextStyle(color: Color(0xFF8A8A8A)),
                prefixIcon: const Icon(Icons.search, color: Colors.white70),
                filled: true,
                fillColor: const Color(0xFF1A1A1A),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(30),
                  borderSide: BorderSide(
                    color: _searching ? const Color(0xFF2F7DFF) : const Color(0xFF333333),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(30),
                  borderSide: BorderSide(
                    color: _searching ? const Color(0xFF2F7DFF) : const Color(0xFF333333),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(30),
                  borderSide: const BorderSide(color: Color(0xFF2F7DFF)),
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              ),
              onTap: () => setState(() => _searching = true),
            ),
            const SizedBox(height: 14),
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _tabs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, index) {
                  final tab = _tabs[index];
                  final selected = tab == _tab;
                  return ChoiceChip(
                    label: Text(tab),
                    showCheckmark: false,
                    selected: selected,
                    onSelected: (_) => setState(() => _tab = tab),
                    backgroundColor: const Color(0xFF1A1A1A),
                    selectedColor: Colors.white,
                    side: BorderSide(
                      color: selected ? Colors.white : const Color(0xFF333333),
                    ),
                    labelStyle: TextStyle(
                      color: selected ? Colors.black : Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                },
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 12)),
              ),
            if (_loading)
              const Padding(padding: EdgeInsets.symmetric(vertical: 40), child: LoadingView())
            else
              AnimatedSwitcher(
                duration: AppMotion.duration(context, AppMotion.medium),
                switchInCurve: AppMotion.easeOut,
                switchOutCurve: Curves.easeIn,
                child: Column(
                  key: ValueKey<String>('$_tab|${_search.text.trim()}'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _body(),
                ),
              ),
          ],
          ),
        ),
      );
}

class _MenuRow extends StatelessWidget {
  const _MenuRow(this.icon, this.title, this.subtitle);

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Icon(icon, size: 20, color: Colors.white70),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                Text(subtitle, style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12)),
              ],
            ),
          ),
        ],
      );
}
