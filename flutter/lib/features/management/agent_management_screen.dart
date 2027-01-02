import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Agent Management Screen - Create, configure, deploy and monitor agents.
class AgentManagementScreen extends StatefulWidget {
  const AgentManagementScreen({super.key});

  @override
  State<AgentManagementScreen> createState() => _AgentManagementScreenState();
}

class _AgentManagementScreenState extends State<AgentManagementScreen> {
  List<Map<String, dynamic>> _agents = <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;
  String? _selectedAgentId;

  @override
  void initState() {
    super.initState();
    _loadAgents();
  }

  Future<void> _loadAgents() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final rows = await context.app.api.get(
        '/api/v1/agents',
        query: {'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _agents = rows.whereType<Map<String, dynamic>>().toList();
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createAgent() async {
    final nameController = TextEditingController();
    final descController = TextEditingController();
    final modelController = TextEditingController(text: 'nvidia/nemotron-3.5-super-vl-120b-a12b');

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Create Agent', style: TextStyle(color: AppColors.textPrimary)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Agent Name',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Description',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: modelController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Model',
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
              if (nameController.text.trim().isEmpty) return;
              Navigator.of(dc).pop({
                'name': nameController.text.trim(),
                'description': descController.text.trim(),
                'model': modelController.text.trim(),
              });
            },
            child: const Text('Create'),
          ),
        ],
      ),
    );

    if (result == null) return;

    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      await context.app.api.post(
        '/api/v1/agents',
        body: {
          'workspace_id': workspace.id,
          'name': result['name'],
          'description': result['description'],
          'model': result['model'],
          'status': 'active',
        },
      );
      _loadAgents();
      _showToast('Agent created successfully');
    } catch (exc) {
      _showToast('Failed to create agent: $exc', isError: true);
    }
  }

  Future<void> _deleteAgent(String agentId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Delete Agent', style: TextStyle(color: AppColors.textPrimary)),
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
      await context.app.api.delete('/api/v1/agents/$agentId');
      _loadAgents();
      _showToast('Agent deleted');
    } catch (exc) {
      _showToast('Failed to delete agent: $exc', isError: true);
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
          Text('No agents yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Create your first agent to start delegating tasks.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: _createAgent,
            child: const Text('Create Agent'),
          ),
        ],
      ),
    );
  }

  Widget _buildAgentsList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _agents.length,
      itemBuilder: (context, index) {
        final agent = _agents[index];
        final isSelected = _selectedAgentId == agent['id'];
        return ListTile(
          leading: CircleAvatar(
            backgroundColor: AppColors.accentBlue.withValues(alpha: 0.2),
            child: const Icon(Icons.auto_awesome, color: AppColors.accentBlue, size: 20),
          ),
          title: Text(
            agent['name'] ?? 'Unknown',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: AppColors.textPrimary,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 4),
              Text(
                agent['description']?.isNotEmpty == true ? agent['description'] : 'No description',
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
                      color: AppColors.success.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'Active',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.success,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Model: ${agent['model'] ?? 'default'}',
                    style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                  ),
                ],
              ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                onPressed: () {
                  _selectedAgentId = agent['id'];
                  setState(() {});
                },
                icon: const Icon(Icons.edit, color: AppColors.accentBlue, size: 18),
                tooltip: 'Edit',
              ),
              IconButton(
                onPressed: () => _deleteAgent(agent['id']),
                icon: const Icon(Icons.delete, color: AppColors.error, size: 18),
                tooltip: 'Delete',
              ),
            ],
          ),
          onTap: () {
            _selectedAgentId = agent['id'];
            setState(() {});
          },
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
        title: const Text('Agent Management', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        actions: [
          InkWell(
            onTap: _createAgent,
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
          : _agents.isEmpty
          ? _buildEmptyState()
          : _buildAgentsList(),
    );
  }
}