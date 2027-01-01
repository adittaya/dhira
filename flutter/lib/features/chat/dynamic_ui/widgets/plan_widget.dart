import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../dynamic_component.dart';

/// Contract §2.4 `plan`: task plan / checklist / progress timeline. Live
/// progress arrives through `ui.update` (the chat screen swaps data in place).
class DynamicPlan extends StatelessWidget {
  const DynamicPlan({required this.spec, super.key});

  final DynamicComponentSpec spec;

  List<Map<String, dynamic>> get _steps => spec.data['steps'] is List
      ? (spec.data['steps'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : const <Map<String, dynamic>>[];

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    final title = spec.data['title']?.toString();
    final summary = spec.data['summary']?.toString();
    final done = steps.where((step) => (step['status'] ?? '').toString() == 'done').length;
    final progress = steps.isEmpty ? 0.0 : done / steps.length;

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
            if (steps.isNotEmpty) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 6,
                  backgroundColor: AppColors.border.withOpacity(0.5),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$done of ${steps.length} steps done',
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (steps.isEmpty)
              Text(
                'No steps yet.',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < steps.length; i++) ...[
                    _PlanStepRow(step: steps[i], isLast: i == steps.length - 1),
                    if (i != steps.length - 1)
                      const Padding(
                        padding: EdgeInsets.only(left: 13),
                        child: SizedBox(
                          width: 2,
                          height: 12,
                          child: ColoredBox(color: AppColors.border),
                        ),
                      ),
                  ],
                ],
              ),
            if (summary != null && summary.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                summary,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PlanStepRow extends StatelessWidget {
  const _PlanStepRow({required this.step, required this.isLast});

  final Map<String, dynamic> step;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final status = (step['status'] ?? 'pending').toString().toLowerCase();
    final label = (step['label'] ?? '').toString();
    final detail = step['detail']?.toString();
    final indicator = switch (status) {
      'done' || 'completed' => const Icon(Icons.check_circle, size: 18, color: AppColors.success),
      'active' || 'running' => const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
        ),
      'failed' || 'error' => const Icon(Icons.error, size: 18, color: AppColors.danger),
      'skipped' => const Icon(Icons.remove_circle_outline, size: 18, color: AppColors.quiet),
      _ => const Icon(Icons.circle_outlined, size: 18, color: AppColors.quiet),
    };
    final labelStyle = switch (status) {
      'done' || 'completed' =>
        const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      'active' || 'running' =>
        const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.accent),
      'failed' || 'error' =>
        const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.danger),
      'skipped' =>
        TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
      _ => TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface),
    };
    final leading = SizedBox(width: 28, child: Center(child: indicator));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        leading,
        const SizedBox(width: 10),
        Expanded(
          child: Padding(
            padding: EdgeInsets.only(bottom: isLast ? 0 : 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: labelStyle),
                if (detail != null && detail.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    detail,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.4,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}