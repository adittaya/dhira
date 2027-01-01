import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.3 `confirmation`: approve/deny gate. Pending → Deny/Confirm
/// buttons; answered → the decision, read-only.
class DynamicConfirmation extends StatefulWidget {
  const DynamicConfirmation({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicConfirmation> createState() => _DynamicConfirmationState();
}

class _DynamicConfirmationState extends State<DynamicConfirmation> {
  bool _busy = false;

  Future<void> _decide(bool approved) async {
    setState(() => _busy = true);
    try {
      await widget.spec.onRespond(<String, dynamic>{'approved': approved});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = widget.spec;
    final data = spec.data;
    final title = (data['title'] ?? 'Confirm').toString();
    final message = (data['message'] ?? '').toString();
    final details = data['details']?.toString();
    final confirmLabel = (data['confirmLabel'] ?? 'Confirm').toString();
    final denyLabel = (data['denyLabel'] ?? 'Cancel').toString();
    final approved = spec.response?['approved'] == true;
    final note = spec.response?['note']?.toString();

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  spec.isResolved
                      ? (approved ? Icons.check_circle_outline : Icons.cancel_outlined)
                      : Icons.help_outline,
                  size: 20,
                  color: spec.isResolved
                      ? (approved ? AppColors.success : AppColors.danger)
                      : AppColors.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, style: Theme.of(context).textTheme.titleSmall),
                ),
              ],
            ),
            if (spec.prompt != null && spec.prompt!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                spec.prompt!,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (message.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(message, style: const TextStyle(fontSize: 13, height: 1.5)),
            ],
            if (details != null && details.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.elevated.withOpacity(0.6),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                child: Text(
                  details,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (!spec.isResolved)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_busy) ...[
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 12),
                  ] else ...[
                    OutlinedButton(
                      onPressed: () => _decide(false),
                      child: Text(denyLabel),
                    ),
                    const SizedBox(width: 10),
                    FilledButton(
                      onPressed: () => _decide(true),
                      child: Text(confirmLabel),
                    ),
                  ],
                ],
              )
            else
              Row(
                children: [
                  StatusChip(
                    label: approved ? 'approved' : 'denied',
                    tone: approved ? StatusTone.success : StatusTone.danger,
                  ),
                  if (note != null && note.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }
}