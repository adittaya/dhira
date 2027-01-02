import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class ArtifactsScreen extends StatefulWidget {
  const ArtifactsScreen({super.key});

  @override
  State<ArtifactsScreen> createState() => _ArtifactsScreenState();
}

class _ArtifactsScreenState extends State<ArtifactsScreen> {
  List<Artifact> _artifacts = <Artifact>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/artifacts') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _artifacts = rows.whereType<Map<String, dynamic>>().map(Artifact.fromJson).toList();
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SecondaryPageScaffold(
      title: 'Artifacts',
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const LoadingView(label: 'Loading artifacts…');
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    if (_artifacts.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            EmptyState(
              icon: Icons.auto_awesome_motion,
              title: 'No artifacts yet',
              message: 'Documents and outputs your agent creates during runs will appear here.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _artifacts.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final artifact = _artifacts[index];
          return Card(
            child: ListTile(
              leading: const Icon(Icons.description_outlined, color: AppColors.accent),
              title: Text(artifact.title),
              subtitle: Text('${artifact.kind} · v${artifact.currentVersion} · ${artifact.status}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => ArtifactDetailScreen(artifactId: artifact.id),
                ));
              },
            ),
          );
        },
      ),
    );
  }
}

class ArtifactDetailScreen extends StatefulWidget {
  const ArtifactDetailScreen({required this.artifactId, super.key});

  final String artifactId;

  @override
  State<ArtifactDetailScreen> createState() => _ArtifactDetailScreenState();
}

class _ArtifactDetailScreenState extends State<ArtifactDetailScreen> {
  final TextEditingController _commentController = TextEditingController();

  Artifact? _artifact;
  List<ArtifactVersion> _versions = <ArtifactVersion>[];
  List<ArtifactComment> _comments = <ArtifactComment>[];
  bool _loading = true;
  bool _downloading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = context.app.api;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final artifact =
          await api.get('/api/v1/artifacts/${widget.artifactId}') as Map<String, dynamic>;
      final versions =
          await api.get('/api/v1/artifacts/${widget.artifactId}/versions') as List<dynamic>;
      final comments =
          await api.get('/api/v1/artifacts/${widget.artifactId}/comments') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _artifact = Artifact.fromJson(artifact);
        _versions = versions.whereType<Map<String, dynamic>>().map(ArtifactVersion.fromJson).toList();
        _comments = comments.whereType<Map<String, dynamic>>().map(ArtifactComment.fromJson).toList();
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addComment() async {
    final body = _commentController.text.trim();
    if (body.isEmpty) return;
    try {
      await context.app.api.post(
        '/api/v1/artifacts/${widget.artifactId}/comments',
        body: <String, dynamic>{'body': body},
      );
      _commentController.clear();
      await _load();
      if (mounted) showAppSnackBar(context, 'Comment added.');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _downloadArtifact() async {
    final artifact = _artifact;
    if (artifact == null) return;
    setState(() => _downloading = true);
    try {
      final apiBase = Uri.base.origin;
      final url = '$apiBase/api/v1/artifacts/${artifact.id}/export';
      if (mounted) launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (mounted) showAppSnackBar(context, 'Downloading ${artifact.title}…');
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Could not download: $e', isError: true);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  Future<void> _setCommentStatus(ArtifactComment comment, String status) async {
    try {
      await context.app.api.patch(
        '/api/v1/artifact-comments/${comment.id}',
        body: <String, dynamic>{'status': status},
      );
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SecondaryPageScaffold(
      title: _artifact?.title ?? 'Artifact',
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const LoadingView(label: 'Loading artifact…');
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    final artifact = _artifact;
    if (artifact == null) {
      return const EmptyState(
        icon: Icons.description_outlined,
        title: 'Not found',
        message: 'This artifact is no longer available.',
      );
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            StatusChip(
              label: artifact.status,
              tone: artifact.status == 'active' ? StatusTone.success : StatusTone.neutral,
            ),
            StatusChip(label: artifact.kind),
            StatusChip(label: artifact.format),
            StatusChip(label: 'v${artifact.currentVersion}'),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: 'Download ${artifact.title}',
                child: InkWell(
                  onTap: _downloading ? null : _downloadArtifact,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: AppColors.accent.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.accent.withOpacity(0.5)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (_downloading)
                          const SizedBox(
                            width: 18, height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
                          )
                        else
                          const Icon(Icons.download, color: AppColors.accent, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          _downloading ? 'Downloading…' : 'Download',
                          style: const TextStyle(
                            color: AppColors.accent,
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              artifact.content.isEmpty ? '(empty)' : artifact.content,
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text('Versions', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_versions.isEmpty)
          Text('No versions recorded.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
        else
          ..._versions.map(
            (version) => Card(
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.history),
                title: Text('v${version.version}'),
                subtitle: Text(version.note.isEmpty ? version.title : version.note),
                trailing: Text(version.createdAt?.toIso8601String().split('T').first ?? ''),
              ),
            ),
          ),
        const SizedBox(height: 18),
        Text('Comments', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_comments.isEmpty)
          Text('No comments yet.',
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant))
        else
          ..._comments.map(
            (comment) => Card(
              child: ListTile(
                dense: true,
                leading: Icon(
                  comment.status == 'resolved'
                      ? Icons.check_circle_outline
                      : Icons.chat_bubble_outline,
                  color: comment.status == 'resolved' ? AppColors.success : null,
                ),
                title: Text(comment.body),
                subtitle: comment.quote.isEmpty ? null : Text('“${comment.quote}”'),
                trailing: comment.status == 'open'
                    ? TextButton(
                        onPressed: () => _setCommentStatus(comment, 'resolved'),
                        child: const Text('Resolve'),
                      )
                    : TextButton(
                        onPressed: () => _setCommentStatus(comment, 'open'),
                        child: const Text('Reopen'),
                      ),
              ),
            ),
          ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _commentController,
                decoration: const InputDecoration(
                  hintText: 'Add a comment…',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(onPressed: _addComment, child: const Text('Post')),
          ],
        ),
      ],
    );
  }
}