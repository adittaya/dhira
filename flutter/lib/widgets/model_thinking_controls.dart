import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme/app_theme.dart';

const String _defaultThinkingVariant = '__dhira_default_thinking__';

const List<MapEntry<String?, String>> thinkingVariants = <MapEntry<String?, String>>[
  MapEntry<String?, String>(null, 'Default'),
  MapEntry<String?, String>('minimal', 'Minimal'),
  MapEntry<String?, String>('low', 'Low'),
  MapEntry<String?, String>('medium', 'Medium'),
  MapEntry<String?, String>('high', 'High'),
  MapEntry<String?, String>('xhigh', 'Maximum'),
];

String thinkingLabel(String? level) => thinkingVariants
        .where((entry) => entry.key == level)
        .map((entry) => entry.value)
        .firstOrNull ??
    'Default';

class ModelSelector extends StatelessWidget {
  const ModelSelector({
    required this.models,
    required this.selectedProvider,
    required this.selectedModel,
    required this.onChanged,
    this.compact = false,
    super.key,
  });

  final List<ActivatedModel> models;
  final String? selectedProvider;
  final String? selectedModel;
  final ValueChanged<ActivatedModel> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final current = models.where(
      (item) => item.provider == selectedProvider && item.modelId == selectedModel,
    );
    final label = current.isEmpty
        ? 'Select model'
        : current.first.providerDisplayName == current.first.modelId
            ? current.first.modelId
            : '${current.first.providerDisplayName} · ${current.first.modelId}';

    if (models.isEmpty) {
      return Tooltip(
        message: 'No models activated by admin',
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hub_outlined, size: compact ? 16 : 15, color: AppColors.quiet),
              const SizedBox(width: 4),
              Text('No models', style: TextStyle(fontSize: 12, color: AppColors.quiet)),
            ],
          ),
        ),
      );
    }

    final groups = <String, List<ActivatedModel>>{};
    for (final model in models) {
      groups.putIfAbsent(model.providerDisplayName, () => <ActivatedModel>[]).add(model);
    }

    return PopupMenuButton<ActivatedModel>(
      tooltip: 'Choose an activated model',
      color: const Color(0xFF242428),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: EdgeInsets.zero,
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final entry in groups.entries) ...[
          PopupMenuItem<ActivatedModel>(
            enabled: false,
            height: 34,
            child: Text(
              entry.key.toUpperCase(),
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: AppColors.quiet,
              ),
            ),
          ),
          for (final model in entry.value)
            PopupMenuItem<ActivatedModel>(
              value: model,
              child: Row(
                children: [
                  Icon(
                    model.provider == selectedProvider && model.modelId == selectedModel
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    size: 16,
                    color: model.provider == selectedProvider && model.modelId == selectedModel
                        ? AppColors.accent
                        : AppColors.muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      model.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: AppColors.text),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ],
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        constraints: const BoxConstraints(minHeight: 36),
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.accent.withValues(alpha: 0.24)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hub_outlined, size: compact ? 15 : 14, color: AppColors.accent),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: compact ? 200 : 280),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.text),
              ),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down, size: 14, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}

class ThinkingSelector extends StatelessWidget {
  const ThinkingSelector({
    required this.value,
    required this.onChanged,
    this.compact = false,
    super.key,
  });

  final String? value;
  final ValueChanged<String?> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final isDefault = value == null;
    return PopupMenuButton<String>(
      tooltip: 'Thinking variant',
      color: const Color(0xFF242428),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: EdgeInsets.zero,
      onSelected: (value) => onChanged(value == _defaultThinkingVariant ? null : value),
      itemBuilder: (context) => [
        for (final variant in thinkingVariants)
          PopupMenuItem<String>(
            value: variant.key ?? _defaultThinkingVariant,
            child: Row(
              children: [
                Icon(
                  value == variant.key ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 16,
                  color: value == variant.key ? AppColors.accent : AppColors.muted,
                ),
                const SizedBox(width: 8),
                Text(variant.value, style: const TextStyle(fontSize: 13, color: AppColors.text)),
              ],
            ),
          ),
      ],
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        constraints: const BoxConstraints(minHeight: 36),
        padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 12, vertical: 7),
        decoration: BoxDecoration(
          color: isDefault
              ? Colors.white.withValues(alpha: 0.08)
              : AppColors.accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isDefault
                ? Colors.white.withValues(alpha: 0.10)
                : AppColors.accent.withValues(alpha: 0.24),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.psychology_outlined,
              size: compact ? 15 : 14,
              color: isDefault ? AppColors.muted : AppColors.accent,
            ),
            const SizedBox(width: 5),
            Text(
              compact
                  ? (isDefault ? 'Thinking' : thinkingLabel(value))
                  : (isDefault ? 'Thinking' : 'Thinking · ${thinkingLabel(value)}'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: isDefault ? AppColors.muted : AppColors.text,
              ),
            ),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down, size: 14, color: AppColors.muted),
          ],
        ),
      ),
    );
  }
}
