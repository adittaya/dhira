import 'dart:html' as html;
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/app_scope.dart';
import '../../../theme/app_theme.dart';

/// Full-screen artifact viewer with preview and source-code modes.
class ArtifactViewer extends StatefulWidget {
  const ArtifactViewer({
    required this.artifactId,
    super.key,
  });

  final String artifactId;

  @override
  State<ArtifactViewer> createState() => _ArtifactViewerState();
}

class _ArtifactViewerState extends State<ArtifactViewer> {
  bool _showSource = false;
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = const {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final apiBase = Uri.base.origin;
      final data = await context.app.api.get('/api/v1/artifacts/$widget.artifactId') as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _download() {
    final apiBase = Uri.base.origin;
    launchUrl(
      Uri.parse('$apiBase/api/v1/artifacts/${widget.artifactId}/export'),
      mode: LaunchMode.externalApplication,
    );
  }

  void _copySource(String source) {
    html.window.navigator.clipboard?.writeText(source);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Source copied'), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = (_data['title'] ?? 'Untitled').toString();
    final kind = (_data['kind'] ?? 'file').toString();
    final version = (_data['current_version'] ?? 1).toString();
    final content = (_data['content'] ?? '').toString();

    return Scaffold(
      backgroundColor: AppColors.conversationBackground,
      appBar: AppBar(
        backgroundColor: AppColors.conversationBackground,
        leading: const BackButton(),
        title: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        actions: [
          IconButton(
            tooltip: _showSource ? 'Preview' : 'Source code',
            onPressed: () => setState(() => _showSource = !_showSource),
            icon: Icon(_showSource ? Icons.visibility : Icons.code, size: 20),
          ),
          IconButton(
            tooltip: 'Download',
            onPressed: _download,
            icon: const Icon(Icons.download, size: 20),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _error != null
          ? Center(child: Text('Error: $_error', style: const TextStyle(color: AppColors.error)))
          : Column(
              children: [
                // Info bar
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Row(
                    children: [
                      const Icon(Icons.insert_drive_file, size: 16, color: AppColors.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              kind.toUpperCase(),
                              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AppColors.textMuted),
                            ),
                            Text(
                              'v$version',
                              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, color: AppColors.border),
                // Content
                Expanded(
                  child: _showSource
                      ? _buildSourceView(content)
                      : _buildPreviewView(content, kind),
                ),
              ],
            ),
      );
  }

  Widget _buildSourceView(String content) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Source code',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textSecondary),
              ),
              InkWell(
                onTap: () => _copySource(content),
                borderRadius: BorderRadius.circular(8),
                child: const Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(Icons.copy, size: 16, color: AppColors.accentBlue),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF030307),
              borderRadius: BorderRadius.circular(AppShapes.cardRadius),
              border: Border.all(color: AppColors.border),
            ),
            child: SelectableText(
              content,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewView(String content, String kind) {
    switch (kind.toLowerCase()) {
      case 'video':
      case 'mp4':
        return Center(
          child: Text(
            'Video preview\n$content',
            style: const TextStyle(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        );
      case 'html':
      case 'website':
        return Center(
          child: Text(
            'HTML preview\n$content',
            style: const TextStyle(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        );
      case 'image':
        return Center(
          child: Text(
            'Image preview\n$content',
            style: const TextStyle(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        );
      default:
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Text(
            content.isEmpty ? '(empty)' : content,
            style: const TextStyle(fontSize: 14, height: 1.6, color: AppColors.textSecondary),
          ),
        );
    }
  }
}