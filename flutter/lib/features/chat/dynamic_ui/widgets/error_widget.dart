import 'package:flutter/material.dart';

import '../../../../theme/app_theme.dart';
import '../../../../widgets/common.dart';
import '../dynamic_component.dart';

/// Contract §2.10 `error`: error / retry / intervention card.
/// Response: {action: retry | dismiss | continue}.
class DynamicError extends StatefulWidget {
  const DynamicError({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  State<DynamicError> createState() => _DynamicErrorState();
}

class _DynamicErrorState extends State<DynamicError> {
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
    final title = (data['title'] ?? 'Something went wrong').toString();
    final message = (data['message'] ?? '').toString();
    final details = data['details']?.toString();
    final canRetry = data['canRetry'] == true;
    final retryLabel = (data['retryLabel'] ?? 'Retry').toString();
    final tone = toneFromName((data['tone'] ?? 'danger').toString());
    final color = toneColor(tone);
    final chosen = spec.response?['action']?.toString();

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.radius),
        side: BorderSide(color: color.withOpacity(0.55)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppTheme.spacing),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 20, color: color),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(title, style: Theme.of(context).textTheme.titleSmall),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: color.withOpacity(0.3)),
              ),
              child: Text(message, style: const TextStyle(fontSize: 13, height: 1.5)),
            ),
            if (details != null && details.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                details,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.45,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (!spec.isResolved)
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_busy)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else ...[
                    if (canRetry) ...[
                      FilledButton.icon(
                        onPressed: () => _act('retry'),
                        icon: const Icon(Icons.refresh, size: 17),
                        label: Text(retryLabel),
                      ),
                      const SizedBox(width: 10),
                    ],
                    OutlinedButton(
                      onPressed: () => _act('dismiss'),
                      child: const Text('Dismiss'),
                    ),
                  ],
                ],
              )
            else
              StatusChip(
                label: chosen ?? spec.status,
                tone: chosen == 'retry' ? StatusTone.warning : StatusTone.neutral,
              ),
          ],
        ),
      ),
    );
  }
}