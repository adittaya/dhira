import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.8 `preview`: image / video / audio / document preview.
/// Media that cannot render inline gets a poster placeholder + open-in-new
/// (url_launcher); a missing url degrades gracefully.
class DynamicPreview extends StatelessWidget {
  const DynamicPreview({required this.spec, super.key});

  final DynamicComponentSpec spec;

  Future<void> _open(BuildContext context, String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      showAppSnackBar(context, 'That link is not a valid URL.', isError: true);
      return;
    }
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && context.mounted) {
      showAppSnackBar(context, 'Could not open the link.', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = spec.data;
    final title = data['title']?.toString();
    final mediaType = (data['mediaType'] ?? 'document').toString().toLowerCase();
    final url = (data['url'] ?? '').toString();
    final caption = data['caption']?.toString();
    final downloadName = data['downloadName']?.toString();
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    Widget body;
    if (url.isEmpty) {
      body = _placeholder(context, Icons.link_off, 'No preview URL available.');
    } else {
      switch (mediaType) {
        case 'image':
          body = ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.network(
              url,
              fit: BoxFit.cover,
              height: 220,
              width: double.infinity,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return _placeholder(context, Icons.hourglass_top, 'Loading image…');
              },
              errorBuilder: (context, error, stackTrace) =>
                  _placeholder(context, Icons.broken_image_outlined, 'Image could not be loaded.'),
            ),
          );
        case 'video':
          body = Column(
            children: [
              _placeholder(context, Icons.movie_outlined, 'Video — open in a new tab to play.'),
              const SizedBox(height: 10),
              _openButton(context, url, 'Open video'),
            ],
          );
        case 'audio':
          body = Column(
            children: [
              _placeholder(context, Icons.audio_file, 'Audio — open in a new tab to play.'),
              const SizedBox(height: 10),
              _openButton(context, url, 'Open audio'),
            ],
          );
        default:
          body = Row(
            children: [
              const Icon(Icons.description_outlined, size: 34, color: AppColors.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      downloadName?.isNotEmpty == true ? downloadName! : _nameFromUrl(url),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      (data['mimeType'] ?? 'document').toString(),
                      style: TextStyle(fontSize: 11, color: muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _openButton(context, url, 'Open'),
            ],
          );
      }
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null && title.isNotEmpty) ...[
              Text(title, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 10),
            ],
            body,
            if (caption != null && caption.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                caption,
                style: TextStyle(fontSize: 12, height: 1.45, color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _placeholder(BuildContext context, IconData icon, String message) => Container(
        width: double.infinity,
        height: 110,
        decoration: BoxDecoration(
          color: AppColors.elevated.withOpacity(0.6),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 28, color: AppColors.quiet),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _openButton(BuildContext context, String url, String label) => OutlinedButton.icon(
        onPressed: () => _open(context, url),
        icon: const Icon(Icons.open_in_new, size: 15),
        label: Text(label),
      );

  static String _nameFromUrl(String url) {
    final path = Uri.tryParse(url)?.path ?? url;
    final name = path.split('/').where((part) => part.isNotEmpty).toList();
    return name.isEmpty ? url : name.last;
  }
}