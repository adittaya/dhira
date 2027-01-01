import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.2 `card`: contextual info / result panel with optional actions.
class DynamicCard extends StatefulWidget {
  const DynamicCard({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicCard> createState() => _DynamicCardState();
}

class _DynamicCardState extends State<DynamicCard> {
  bool _busy = false;

  Future<void> _act(String action) async {
    setState(() => _busy = true);
    try {
      await widget.spec.onRespond(<String, dynamic>{'action': action});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final data = spec.data;
    final title = (data['title'] ?? '').toString();
    final body = (data['body'] ?? '').toString();
    final status = data['status']?.toString();
    final tone = data['tone']?.toString();
    final items = data['items'] is List
        ? (data['items'] as List).whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList()
        : const <Map<String, dynamic>>[];
    final actions = data['actions'] is List
        ? (data['actions'] as List).whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList()
        : const <Map<String, dynamic>>[];
    final chosen = spec.response?['action']?.toString();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    title.isEmpty ? 'Details' : title,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if ((status ?? '').isNotEmpty || (tone ?? '').isNotEmpty) ...[
                  const SizedBox(width: 8),
                  StatusChip(
                    label: (status ?? '').isNotEmpty ? status! : tone!,
                    tone: toneFromName(tone ?? status),
                  ),
                ],
              ],
            ),
            if (spec.prompt != null && spec.prompt!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                spec.prompt!,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (body.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(body, style: const TextStyle(fontSize: 13, height: 1.5)),
            ],
            if (items.isNotEmpty) ...[
              const SizedBox(height: 12),
              ...items.map((item) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            (item['label'] ?? '').toString(),
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            (item['value'] ?? '').toString(),
                            textAlign: TextAlign.right,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  )),
            ],
            if (!spec.isResolved && actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: actions.map((action) {
                  final id = (action['id'] ?? '').toString();
                  final label = (action['label'] ?? id).toString();
                  final style = (action['style'] ?? '').toString();
                  final button = style == 'primary'
                      ? FilledButton(onPressed: _busy ? null : () => _act(id), child: Text(label))
                      : OutlinedButton(onPressed: _busy ? null : () => _act(id), child: Text(label));
                  return button;
                }).toList(),
              ),
            ],
            if (spec.isResolved && chosen != null && chosen.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(Icons.check_circle_outline, size: 15, color: AppColors.success),
                  const SizedBox(width: 6),
                  Text(
                    'Action sent: $chosen',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}