import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// MCP / Tool Management Screen - Connect, configure, test external tools.
class McpManagementScreen extends StatefulWidget {
  const McpManagementScreen({super.key});

  @override
  State<McpManagementScreen> createState() => _McpManagementScreenState();
}

class _McpManagementScreenState extends State<McpManagementScreen> {
  List<Map<String, dynamic>> _connectors = <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadConnectors();
  }

  Future<void> _loadConnectors() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final rows = await context.app.api.get(
        '/api/v1/connectors',
        query: {'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _connectors = rows.whereType<Map<String, dynamic>>().toList();
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleConnector(String id, bool currentlyConnected) async {
    try {
      await context.app.api.post(
        '/api/v1/connectors/$id/${currentlyConnected ? 'disconnect' : 'connect'}',
      );
      _loadConnectors();
      _showToast('Connector ${currentlyConnected ? 'disconnected' : 'connected'}');
    } catch (exc) {
      _showToast('Failed: $exc', isError: true);
    }
  }

  Future<void> _addConnector() async {
    final nameController = TextEditingController();
    final urlController = TextEditingController();
    final typeController = TextEditingController(text: 'mcp');

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Add Connector', style: TextStyle(color: AppColors.textPrimary)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Connector Name',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Server URL',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: typeController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Type (mcp, rest, graphql)',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dc).pop(),
            child: const Text('Cancel', style: TextStyle(color: AppColors.textSecondary)),
          ),
          FilledButton(
            onPressed: () {
              if (nameController.text.trim().isEmpty || urlController.text.trim().isEmpty) return;
              Navigator.of(dc).pop({
                'name': nameController.text.trim(),
                'url': urlController.text.trim(),
                'type': typeController.text.trim(),
              });
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );

    if (result == null) return;

    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      await context.app.api.post(
        '/api/v1/connectors',
        body: {
          'workspace_id': workspace.id,
          'name': result['name'],
          'server_url': result['url'],
          'type': result['type'],
          'status': 'connected',
        },
      );
      _loadConnectors();
      _showToast('Connector added');
    } catch (exc) {
      _showToast('Failed to add connector: $exc', isError: true);
    }
  }

  void _showToast(String text, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(text, style: const TextStyle(fontSize: 12)),
        backgroundColor: isError ? AppColors.error : AppColors.accentBlue,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  IconData _iconForType(String type) {
    switch (type.toLowerCase()) {
      case 'mcp': return Icons.extension;
      case 'rest': return Icons.api;
      case 'graphql': return Icons.network_wifi;
      default: return Icons.link;
    }
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.extension, size: 64, color: AppColors.textMuted),
          const SizedBox(height: 16),
          Text('No connectors yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Connect external tools and services to extend agent capabilities.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
          const SizedBox(height: 24),
          FilledButton(onPressed: _addConnector, child: const Text('Add Connector')),
        ],
      ),
    );
  }

  Widget _buildConnectorsList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _connectors.length,
      itemBuilder: (context, index) {
        final c = _connectors[index];
        final name = c['name'] ?? 'Unknown';
        final type = c['type'] ?? 'mcp';
        final status = c['status'] ?? 'disconnected';
        final url = c['server_url'] ?? '';
        final isConnected = status == 'connected';

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: isConnected ? AppColors.success.withValues(alpha: 0.2) : AppColors.textMuted.withValues(alpha: 0.2),
              child: Icon(_iconForType(type), color: isConnected ? AppColors.success : AppColors.textMuted, size: 20),
            ),
            title: Text(
              name,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Text(
                  url,
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: isConnected ? AppColors.success.withValues(alpha: 0.15) : AppColors.textMuted.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        isConnected ? 'Connected' : 'Disconnected',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: isConnected ? AppColors.success : AppColors.textMuted),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.accentBlue.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        type.toUpperCase(),
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.accentBlue),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: () => _toggleConnector(c['id'], isConnected),
                  icon: Icon(isConnected ? Icons.link_off : Icons.link, color: isConnected ? AppColors.error : AppColors.accentBlue, size: 18),
                  tooltip: isConnected ? 'Disconnect' : 'Connect',
                ),
                IconButton(
                  onPressed: () => _showToast('Test coming soon'),
                  icon: const Icon(Icons.play_circle, color: AppColors.accentTeal, size: 18),
                  tooltip: 'Test',
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.conversationBackground,
      appBar: AppBar(
        backgroundColor: AppColors.conversationBackground,
        leading: const BackButton(),
        title: const Text('Tool & MCP Management', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        actions: [
          InkWell(
            onTap: _addConnector,
            borderRadius: BorderRadius.circular(AppShapes.iconButtonRadius),
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: Icon(Icons.add, color: AppColors.accentBlue, size: 20),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _error != null
          ? Center(child: Text('Error: $_error', style: const TextStyle(color: AppColors.error)))
          : _connectors.isEmpty
          ? _buildEmptyState()
          : _buildConnectorsList(),
    );
  }
}