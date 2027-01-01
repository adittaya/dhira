import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../dynamic_component.dart';

/// Contract §2.11 `summary`: structured final result — title, sections
/// (heading/text/items), meta chips, footer.
class DynamicSummary extends StatelessWidget {
  const DynamicSummary({required this.spec, super.key});

  final DynamicComponentSpec spec;

  List<Map<String, dynamic>> get _sections => spec.data['sections'] is List
      ? (spec.data['sections'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  List<Map<String, dynamic>> get _meta => spec.data['meta'] is List
      ? (spec.data['meta'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  @override
  Widget build(BuildContext context) {
    final data = spec.data;
    final title = (data['title'] ?? 'Summary').toString();
    final footer = data['footer']?.toString();
    final sections = _sections;
    final meta = _meta;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.auto_awesome, size: 18, color: AppColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(title, style: Theme.of(context).textTheme.titleSmall),
                ),
              ],
            ),
            if (meta.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: meta.map((item) {
                  final label = (item['label'] ?? '').toString();
                  final value = (item['value'] ?? '').toString();
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.elevated.withOpacity(0.7),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      label.isEmpty ? value : '$label: $value',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: muted,
                        letterSpacing: 0.3,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
            if (sections.isEmpty) ...[
              const SizedBox(height: 8),
              Text('No summary content.', style: TextStyle(fontSize: 12, color: muted)),
            ] else
              ...sections.map((section) => Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((section['heading'] ?? '').toString().isNotEmpty) ...[
                          Text(
                            section['heading'].toString(),
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 4),
                        ],
                        if ((section['text'] ?? '').toString().isNotEmpty)
                          Text(
                            section['text'].toString(),
                            style: const TextStyle(fontSize: 13, height: 1.5),
                          ),
                        if (section['items'] is List && (section['items'] as List).isNotEmpty) ...[
                          const SizedBox(height: 6),
                          ...(section['items'] as List).map((item) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Padding(
                                      padding: EdgeInsets.only(top: 6, right: 8),
                                      child: SizedBox(
                                        width: 4,
                                        height: 4,
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: AppColors.accent,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Text(
                                        item.toString(),
                                        style: const TextStyle(fontSize: 12, height: 1.45),
                                      ),
                                    ),
                                  ],
                                ),
                              )),
                        ],
                      ],
                    ),
                  )),
            if (footer != null && footer.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Text(
                footer,
                style: TextStyle(fontSize: 11, height: 1.45, color: muted),
              ),
            ],
          ],
        ),
      ),
    );
  }
}