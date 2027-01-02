import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Secrets / Credential Management - Securely manage API keys and credentials.
/// Secrets are never displayed in plaintext after entry.
class SecretsManagementScreen extends StatefulWidget {
  const SecretsManagementScreen({super.key});

  @override
  State<SecretsManagementScreen> createState() => _SecretsManagementScreenState();
}

class _SecretsManagementScreenState extends State<SecretsManagementScreen> {
  List<Map<String, dynamic>> _secrets = <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;
  bool _revealAll = false;

  @override
  void initState() {
    super.initState();
    _loadSecrets();
  }

  Future<void> _loadSecrets() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final rows = await context.app.api.get(
        '/api/v1/secrets',
        query: {'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _secrets = rows.whereType<Map<String, dynamic>>().toList();
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addSecret() async {
    final nameController = TextEditingController();
    final valueController = TextEditingController();
    final typeController = TextEditingController(text: 'secret');

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Add Secret', style: TextStyle(color: AppColors.textPrimary)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Secret Name (e.g., NVIDIA_API_KEY)',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: valueController,
                obscureText: true,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Secret Value',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: typeController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Type (secret, api_key, oauth, url)',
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
              if (nameController.text.trim().isEmpty || valueController.text.trim().isEmpty) return;
              Navigator.of(dc).pop({
                'name': nameController.text.trim(),
                'value': valueController.text.trim(),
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
        '/api/v1/secrets',
        body: {
          'workspace_id': workspace.id,
          'name': result['name'],
          'value': result['value'],
          'type': result['type'],
        },
      );
      _loadSecrets();
      _showToast('Secret added securely');
    } catch (exc) {
      _showToast('Failed to add secret: $exc', isError: true);
    }
  }

  Future<void> _deleteSecret(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Delete Secret', style: TextStyle(color: AppColors.textPrimary)),
        content: const Text('This action cannot be undone.', style: TextStyle(color: AppColors.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dc).pop(false),
            child: const Text('Cancel', style: TextStyle(color: AppColors.textSecondary)),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dc).pop(true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await context.app.api.delete('/api/v1/secrets/$id');
      _loadSecrets();
      _showToast('Secret deleted');
    } catch (exc) {
      _showToast('Failed to delete: $exc', isError: true);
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
      case 'secret': return Icons.lock;
      case 'api_key': return Icons.key;
      case 'oauth': return Icons.login;
      case 'url': return Icons.link;
      default: return Icons.vpn_key;
    }
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.vpn_key, size: 64, color: AppColors.textMuted),
          const SizedBox(height: 16),
          Text('No secrets configured', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Securely store API keys and credentials for agents.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
          const SizedBox(height: 24),
          FilledButton(onPressed: _addSecret, child: const Text('Add Secret')),
        ],
      ),
    );
  }

  Widget _buildSecretsList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _secrets.length,
      itemBuilder: (context, index) {
        final s = _secrets[index];
        final name = s['name'] ?? 'Unknown';
        final type = s['type'] ?? 'secret';
        final created = s['created_at'] ?? '';
        final hasValue = s['has_value'] ?? false;

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: AppColors.accentBlue.withValues(alpha: 0.15),
              child: Icon(_iconForType(type), color: AppColors.accentBlue, size: 20),
            ),
            title: Text(
              name,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 4),
                Row(
                  children: [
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
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: hasValue ? AppColors.success.withValues(alpha: 0.15) : AppColors.textMuted.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        hasValue ? 'Configured' : 'Missing',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: hasValue ? AppColors.success : AppColors.textMuted),
                      ),
                    ),
                    if (created.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        created.length > 10 ? created.substring(0, 10) : created,
                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: () => _deleteSecret(s['id']),
                  icon: const Icon(Icons.delete, color: AppColors.error, size: 18),
                  tooltip: 'Delete',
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
        title: const Text('Secrets & Credentials', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        actions: [
          InkWell(
            onTap: _addSecret,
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
          : _secrets.isEmpty
          ? _buildEmptyState()
          : _buildSecretsList(),
    );
  }
}