import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import '../../../widgets/common.dart';
import 'component_registry.dart';

/// Everything a dynamic component needs to render and reply. Mirrors the
/// persisted role=="ui" ChatMessage.context (interaction_id, component_type,
/// data, prompt, status, response) per the dynamic-UI protocol contract.
class DynamicComponentSpec {
  const DynamicComponentSpec({
    required this.id,
    required this.componentType,
    this.data = const <String, dynamic>{},
    this.prompt,
    this.status = 'pending',
    this.response,
    required this.onRespond,
  });

  final String id;
  final String componentType;
  final Map<String, dynamic> data;
  final String? prompt;
  final String status;
  final Map<String, dynamic>? response;
  final Future<void> Function(Map<String, dynamic> response) onRespond;

  /// answered | dismissed | expired → render the read-only resolved state.
  bool get isResolved =>
      status == 'answered' || status == 'dismissed' || status == 'expired';
}

/// Maps a contract status/tone string onto a [StatusTone]. Unknown values
/// degrade to neutral — never an error.
StatusTone toneFromName(String? value) => switch ((value ?? '').toLowerCase()) {
      'success' || 'done' || 'completed' || 'ok' || 'connected' => StatusTone.success,
      'active' || 'running' || 'pending' || 'warning' || 'awaiting_ui' => StatusTone.warning,
      'failed' || 'error' || 'danger' || 'denied' || 'blocked' => StatusTone.danger,
      _ => StatusTone.neutral,
    };

/// Concrete color for a [StatusTone], matching StatusChip's palette.
Color toneColor(StatusTone tone) => switch (tone) {
      StatusTone.success => AppColors.success,
      StatusTone.warning => AppColors.accent,
      StatusTone.danger => AppColors.danger,
      StatusTone.neutral => AppColors.quiet,
    };

/// Renders one dynamic component by looking up [dynamicComponentRegistry].
/// Unknown component types render a graceful fallback card — never a crash.
class DynamicComponent extends StatelessWidget {
  const DynamicComponent({required this.spec, super.key});

  final DynamicComponentSpec spec;

  @override
  Widget build(BuildContext context) {
    final builder = dynamicComponentRegistry[spec.componentType];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: builder == null ? _UnsupportedComponent(spec: spec) : builder(context, spec),
    );
  }
}

class _UnsupportedComponent extends StatelessWidget {
  const _UnsupportedComponent({required this.spec});

  final DynamicComponentSpec spec;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(AppTheme.spacing),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.extension_outlined, color: AppColors.quiet),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Unsupported component',
                        style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 4),
                    Text(
                      'This message includes a "${spec.componentType}" component '
                      'that this app version cannot display.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}