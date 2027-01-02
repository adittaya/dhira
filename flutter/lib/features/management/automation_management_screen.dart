import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Automation / Workflow Management - Scheduled tasks, triggers, background jobs.
class AutomationManagementScreen extends StatefulWidget {
  const AutomationManagementScreen({super.key});

  @override
  State<AutomationManagementScreen> createState() => _AutomationManagementScreenState();
}

class _AutomationManagementScreenState extends State<AutomationManagementScreen> {
  List<Map<String, dynamic>> _automations = <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAutomations();
  }

  Future<void> _loadAutomations() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final rows = await context.app.api.get(
        '/api/v1/automations',
        query: {'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _automations = rows.whereType<Map<String, dynamic>>().toList();
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleAutomation(String id, bool currentlyEnabled) async {
    try {
      await context.app.api.post(
        '/api/v1/automations/$id/${currentlyEnabled ? 'disable' : 'enable'}',
      );
      _loadAutomations();
      _showToast('Automation ${currentlyEnabled ? 'disabled' : 'enabled'}');
    } catch (exc) {
      _showToast('Failed: $exc', isError: true);
    }
  }

  Future<void> _addAutomation() async {
    final nameController = TextEditingController();
    final triggerController = TextEditingController(text: 'cron');
    final actionController = TextEditingController();

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Add Automation', style: TextStyle(color: AppColors.textPrimary)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Automation Name',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: triggerController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Trigger (cron, webhook, event)',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: actionController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Action',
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
              if (nameController.text.trim().isEmpty || actionController.text.trim().isEmpty) return;
              Navigator.of(dc).pop({
                'name': nameController.text.trim(),
                'trigger': triggerController.text.trim(),
                'action': actionController.text.trim(),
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
        '/api/v1/automations',
        body: {
          'workspace_id': workspace.id,
          'name': result['name'],
          'trigger': result['trigger'],
          'action': result['action'],
          'enabled': true,
        },
      );
      _loadAutomations();
      _showToast('Automation added');
    } catch (exc) {
      _showToast('Failed to add automation: $exc', isError: true);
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

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.auto_awesome, size: 64, color: AppColors.textMuted),
          const SizedBox(height: 16),
          Text('No automations yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Create scheduled tasks and background workflows.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _addAutomation,
            child: const Text('Add Automation'),
          ),
        ],
      ),
    );
  }

  Widget _buildAutomationList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _automations.length,
      itemBuilder: (context, index) {
        final a = _automations[index];
        final name = a['name'] ?? 'Unknown';
        final trigger = a['trigger'] ?? 'cron';
        final action = a['action'] ?? '';
        final enabled = a['enabled'] ?? false;
        final lastRun = a['last_run_at'] ?? '';
        final status = a['status'] ?? 'idle';

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: enabled ? AppColors.accentBlue.withValues(alpha: 0.2) : AppColors.textMuted.withValues(alpha: 0.2),
              child: const Icon(Icons.auto_awesome, color: AppColors.accentBlue, size: 20),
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
                  '$trigger → $action',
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
                        color: enabled ? AppColors.accentBlue.withValues(alpha: 0.15) : AppColors.textMuted.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        enabled ? 'Enabled' : 'Disabled',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: enabled ? AppColors.accentBlue : AppColors.textMuted,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.textMuted.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        status.toUpperCase(),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                    if (lastRun.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(
                        lastRun.length > 12 ? '${lastRun.substring(0, 12)}...' : lastRun,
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
                  onPressed: () => _toggleAutomation(a['id'], enabled),
                  icon: Icon(
                    enabled ? Icons.pause : Icons.play_arrow,
                    color: enabled ? AppColors.error : AppColors.accentBlue,
                    size: 18,
                  ),
                  tooltip: enabled ? 'Disable' : 'Enable',
                ),
                IconButton(
                  onPressed: () => _showToast('Run coming soon'),
                  icon: const Icon(Icons.play_circle, color: AppColors.accentTeal, size: 18),
                  tooltip: 'Run Now',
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
        title: const Text('Automation & Workflows', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        actions: [
          InkWell(
            onTap: _addAutomation,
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
          : _automations.isEmpty
          ? _buildEmptyState()
          : _buildAutomationList(),
    );
  }
}