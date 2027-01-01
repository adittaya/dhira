import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.5 `activity`: tool/subagent execution card with status chip,
/// sub-steps and expandable detail.
class DynamicActivity extends StatefulWidget {
  const DynamicActivity({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicActivity> createState() => _DynamicActivityState();
}

class _DynamicActivityState extends State<DynamicActivity> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final data = spec.data;
    final title = (data['title'] ?? 'Activity').toString();
    final tool = data['tool']?.toString();
    final status = (data['status'] ?? 'pending').toString();
    final detail = data['detail']?.toString();
    final steps = data['steps'] is List
        ? (data['steps'] as List)
            .whereType<Map>()
            .map((row) => Map<String, dynamic>.from(row))
            .toList()
        : const <Map<String, dynamic>>[];
    final hasExtra = (detail != null && detail.isNotEmpty) || steps.isNotEmpty;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppTheme.spacing, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: hasExtra ? () => setState(() => _expanded = !_expanded) : null,
              child: Row(
                children: [
                  _ActivityIcon(status: status),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        if (tool != null && tool.isNotEmpty)
                          Text(
                            'Tool: $tool',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusChip(label: status, tone: toneFromName(status)),
                  if (hasExtra) ...[
                    const SizedBox(width: 4),
                    Icon(
                      _expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                      size: 18,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
            ),
            if (_expanded && hasExtra) ...[
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 10),
                child: Divider(height: 1),
              ),
              if (detail != null && detail.isNotEmpty)
                Text(
                  detail,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.5,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              if (steps.isNotEmpty) ...[
                if (detail != null && detail.isNotEmpty) const SizedBox(height: 10),
                ...steps.map((step) => Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          Icon(
                            _stepIcon((step['status'] ?? '').toString()),
                            size: 14,
                            color: toneColor(toneFromName(step['status']?.toString())),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              (step['label'] ?? '').toString(),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                          Text(
                            (step['status'] ?? '').toString(),
                            style: TextStyle(
                              fontSize: 10,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    )),
              ],
            ],
          ],
        ),
      ),
    );
  }

  static IconData _stepIcon(String status) => switch (status.toLowerCase()) {
        'done' || 'completed' => Icons.check_circle,
        'failed' || 'error' => Icons.error,
        'running' || 'active' => Icons.play_circle,
        _ => Icons.circle_outlined,
      };
}

class _ActivityIcon extends StatelessWidget {
  const _ActivityIcon({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    switch (status.toLowerCase()) {
      case 'done':
      case 'completed':
        return const Icon(Icons.check_circle, size: 18, color: AppColors.success);
      case 'failed':
      case 'error':
        return const Icon(Icons.error, size: 18, color: AppColors.danger);
      case 'running':
      case 'active':
        return const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
        );
      default:
        return const Icon(Icons.schedule, size: 18, color: AppColors.quiet);
    }
  }
}