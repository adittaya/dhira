import 'package:flutter/material.dart';

import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Knowledge Base Management - Upload documents, manage RAG sources.
class KnowledgeManagementScreen extends StatefulWidget {
  const KnowledgeManagementScreen({super.key});

  @override
  State<KnowledgeManagementScreen> createState() => _KnowledgeManagementScreenState();
}

class _KnowledgeManagementScreenState extends State<KnowledgeManagementScreen> {
  List<Map<String, dynamic>> _sources = <Map<String, dynamic>>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSources();
  }

  Future<void> _loadSources() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final workspace = context.app.workspace;
      if (workspace == null) return;
      final rows = await context.app.api.get(
        '/api/v1/knowledge-sources',
        query: {'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _sources = rows.whereType<Map<String, dynamic>>().toList();
        _error = null;
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _uploadDocument() async {
    final nameController = TextEditingController();
    final typeController = TextEditingController(text: 'document');

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Add Knowledge Source', style: TextStyle(color: AppColors.textPrimary)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Source Name',
                  labelStyle: TextStyle(color: AppColors.textSecondary),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: typeController,
                style: const TextStyle(color: AppColors.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Type (document, url, s3)',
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
        '/api/v1/knowledge-sources',
        body: {
          'workspace_id': workspace.id,
          'name': result['name'],
          'type': result['type'],
        },
      );
      _loadSources();
      _showToast('Knowledge source added');
    } catch (exc) {
      _showToast('Failed to add source: $exc', isError: true);
    }
  }

  Future<void> _deleteSource(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.surfaceElevated,
        title: const Text('Delete Source', style: TextStyle(color: AppColors.textPrimary)),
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
      await context.app.api.delete('/api/v1/knowledge-sources/$id');
      _loadSources();
      _showToast('Source deleted');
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
      case 'pdf': return Icons.picture_as_pdf;
      case 'docx': return Icons.description;
      case 'xlsx': return Icons.table_view;
      case 'csv': return Icons.table_view;
      case 'json': return Icons.code;
      case 'html': return Icons.web;
      case 'txt': return Icons.text_snippet;
      case 'md': return Icons.article;
      default: return Icons.insert_drive_file;
    }
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.library_books, size: 64, color: AppColors.textMuted),
          const SizedBox(height: 16),
          Text('No knowledge sources yet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Upload documents to give agents context for RAG.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
          const SizedBox(height: 24),
          FilledButton(onPressed: _uploadDocument, child: const Text('Add Source')),
        ],
      ),
    );
  }

  Widget _buildSourcesList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _sources.length,
      itemBuilder: (context, index) {
        final s = _sources[index];
        final name = s['name'] ?? 'Unknown';
        final kind = s['kind'] ?? 'file';
        final status = s['status'] ?? 'indexed';

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: AppColors.surfaceElevated,
            borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: AppColors.accentBlue.withValues(alpha: 0.1),
              child: Icon(_iconForType(kind), color: AppColors.accentBlue, size: 20),
            ),
            title: Text(
              name,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
                        color: AppColors.success.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        status.toUpperCase(),
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.success),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: IconButton(
              onPressed: () => _deleteSource(s['id']),
              icon: const Icon(Icons.delete, color: AppColors.error, size: 18),
              tooltip: 'Delete',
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
        title: const Text('Knowledge Base', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.textPrimary)),
        actions: [
          InkWell(
            onTap: _uploadDocument,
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
          : _sources.isEmpty
          ? _buildEmptyState()
          : _buildSourcesList(),
    );
  }
}