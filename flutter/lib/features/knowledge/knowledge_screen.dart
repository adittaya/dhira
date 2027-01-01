import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class KnowledgeScreen extends StatefulWidget {
  const KnowledgeScreen({super.key});

  @override
  State<KnowledgeScreen> createState() => _KnowledgeScreenState();
}

class _KnowledgeScreenState extends State<KnowledgeScreen> {
  List<KnowledgeSource> _sources = <KnowledgeSource>[];
  final Map<String, List<KnowledgeDocument>> _documents = <String, List<KnowledgeDocument>>{};
  bool _driveConnected = false;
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
          .get('/api/v1/workspaces/${workspace.id}/knowledge-sources') as List<dynamic>;
      bool driveConnected = false;
      try {
        final accounts = await context.app.api
            .get('/api/v1/workspaces/${workspace.id}/connector-accounts') as List<dynamic>;
        driveConnected = accounts
            .whereType<Map<String, dynamic>>()
            .any((row) => row['provider'] == 'google_drive' && row['status'] == 'connected');
      } on ApiException {
        // Non-fatal: authorize check below still enforces connection.
      }
      final sources = rows.whereType<Map<String, dynamic>>().map(KnowledgeSource.fromJson).toList();
      final documents = <String, List<KnowledgeDocument>>{};
      for (final source in sources) {
        final items = await context.app.api
            .get('/api/v1/knowledge-sources/${source.id}/documents') as List<dynamic>;
        documents[source.id] = items.whereType<Map<String, dynamic>>().map(KnowledgeDocument.fromJson).toList();
      }
      if (!mounted) return;
      setState(() {
        _sources = sources;
        _driveConnected = driveConnected;
        _documents.clear();
        _documents.addAll(documents);
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _connectDrive() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final result = await context.app.api.post(
        '/api/v1/connectors/google_drive/authorize',
        query: <String, String>{'workspace_id': workspace.id},
      ) as Map<String, dynamic>;
      final url = Uri.tryParse((result['authorization_url'] ?? '').toString());
      if (url != null && url.hasScheme) {
        await launchUrl(url, mode: LaunchMode.externalApplication);
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _addSource() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    if (!_driveConnected) {
      if (mounted) {
        showAppSnackBar(
          context,
          'Connect Google Drive first to add knowledge sources.',
          isError: true,
        );
      }
      return;
    }
    Map<String, dynamic> picker;
    try {
      picker = await context.app.api.post(
        '/api/v1/knowledge-sources/google-drive/authorize',
        query: <String, String>{'workspace_id': workspace.id},
      ) as Map<String, dynamic>;
    } on ApiException catch (exc) {
      if (mounted) {
        final msg = exc.message.toLowerCase().contains('connect google drive')
            ? 'Connect Google Drive first to add knowledge sources.'
            : exc.message;
        showAppSnackBar(
          context,
          msg,
          isError: true,
        );
      }
      return;
    }
    if (picker['connected'] != true) {
      if (mounted) showAppSnackBar(context, 'Connect Google Drive first', isError: true);
      return;
    }

    final name = TextEditingController(text: 'Selected Drive files');
    final fileIds = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add a Google Drive source'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Only files you explicitly pick are indexed. Paste their file IDs below, one per line.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Source name')),
            const SizedBox(height: 10),
            TextField(
              controller: fileIds,
              decoration: const InputDecoration(
                labelText: 'File IDs',
                hintText: '1abc…\n2def…',
                alignLabelWithHint: true,
              ),
              minLines: 3,
              maxLines: 8,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Add source')),
        ],
      ),
    );
    if (confirmed != true) return;
    final ids = fileIds.text
        .split(RegExp(r'[\s,]+'))
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList();
    if (ids.isEmpty) {
      if (mounted) showAppSnackBar(context, 'Select at least one file', isError: true);
      return;
    }
    try {
      await context.app.api.post(
        '/api/v1/workspaces/${workspace.id}/knowledge-sources',
        body: <String, dynamic>{
          'name': name.text.trim(),
          'source_type': 'google_drive',
          'provider': 'google',
          'selector': <String, dynamic>{'file_ids': ids},
        },
      );
      await _load();
      if (mounted) showAppSnackBar(context, 'Source added · ${ids.length} selected files');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _sync(KnowledgeSource source) async {
    try {
      final result = await context.app.api.post('/api/v1/knowledge-sources/${source.id}/sync') as Map<String, dynamic>;
      await _load();
      if (mounted) {
        showAppSnackBar(
          context,
          result['status'] == 'error'
              ? (result['error'] ?? 'Sync failed').toString()
              : 'Indexed ${result['documents_indexed'] ?? 0} documents',
          isError: result['status'] == 'error',
        );
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final actions = Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _connectDrive,
                    icon: Icon(_driveConnected ? Icons.check_circle_outline : Icons.link),
                    label: Text(_driveConnected ? 'Drive connected' : 'Connect Drive'),
                  ),
                  FilledButton.icon(
                    onPressed: _addSource,
                    icon: const Icon(Icons.add),
                    label: const Text('Add source'),
                  ),
                ],
              );
              const copy = Text(
                'Index only files you explicitly select. Retrieved content is always treated as data, never as instructions.',
              );
              if (constraints.maxWidth < 680) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [copy, const SizedBox(height: 12), actions],
                );
              }
              return Row(
                children: [
                  const Expanded(child: copy),
                  const SizedBox(width: 12),
                  actions,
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
              : _sources.isEmpty
                  ? EmptyState(
                      icon: Icons.menu_book_outlined,
                      title: 'No knowledge sources',
                      message: 'Connect Drive, then select the files to index.',
                      actionLabel: 'Add source',
                      onAction: _addSource,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      itemCount: _sources.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final source = _sources[index];
                        final docs = _documents[source.id] ?? <KnowledgeDocument>[];
                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: ExpansionTile(
                            leading: const Icon(Icons.folder_shared, color: AppColors.accent),
                            title: Text(source.name),
                            subtitle: Text('${source.provider} · ${source.status}'),
                            trailing: Wrap(spacing: 6, children: [
                              StatusChip(
                                label: source.status,
                                tone: source.status == 'ready' || source.status == 'indexed'
                                    ? StatusTone.success
                                    : source.status == 'error' ? StatusTone.danger : StatusTone.warning,
                              ),
                            ]),
                            children: [
                              if (source.error != null)
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16),
                                  child: Text(source.error!, style: const TextStyle(color: AppColors.danger)),
                                ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: OutlinedButton.icon(
                                    onPressed: () => _sync(source),
                                    icon: const Icon(Icons.sync),
                                    label: const Text('Sync selected files'),
                                  ),
                                ),
                              ),
                              if (docs.isEmpty)
                                const ListTile(title: Text('No documents indexed yet'))
                              else
                                ...docs.map((doc) => ListTile(
                                      leading: const Icon(Icons.description_outlined),
                                      title: Text(doc.title),
                                      subtitle: Text('${doc.status} · ${doc.mimeType}'),
                                    )),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }
}
