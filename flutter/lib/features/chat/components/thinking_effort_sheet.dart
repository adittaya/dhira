import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

/// Modal bottom sheet for selecting thinking effort level.
class ThinkingEffortSheet extends StatelessWidget {
  const ThinkingEffortSheet({
    required this.currentValue,
    required this.onChanged,
    super.key,
  });

  final String? currentValue;
  final ValueChanged<String?> onChanged;

  static const List<MapEntry<String?, String>> _variants = <MapEntry<String?, String>>[
    MapEntry<String?, String>(null, 'Default'),
    MapEntry<String?, String>('low', 'Low'),
    MapEntry<String?, String>('medium', 'Medium'),
    MapEntry<String?, String>('high', 'High'),
    MapEntry<String?, String>('extra', 'Extra'),
  ];

  static const Map<String?, String> _descriptions = <String?, String>{
    null: 'Quickest replies, balanced thinking.',
    'low': 'Fast answers, minimal reasoning.',
    'medium': 'Balanced for most tasks.',
    'high': 'Thinks longer on harder problems.',
    'extra': 'Highest reasoning effort for difficult tasks.',
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppShapes.bottomSheetTopRadius),
        ),
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag handle
          _dragHandle(),
          // Header
          _buildHeader(context, scheme),
          Divider(),
          // Options
          ..._buildOptions(context, scheme),
          const SizedBox(height: 12),
          // Footer info
          _buildFooter(context, scheme),
        ],
      ),
    );
  }

  Widget _dragHandle() {
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 10, 0, 4),
      child: Container(
        width: 36,
        height: 4,
        decoration: BoxDecoration(
          color: AppColors.textMuted.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Row(
        children: [
          const Icon(Icons.psychology, color: AppColors.accentTeal, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Thinking effort',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: scheme.onSurface,
              ),
            ),
          ),
          InkWell(
            onTap: () => Navigator.of(context).pop(),
            borderRadius: BorderRadius.circular(8),
            child: const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                'Done',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accentBlue,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildOptions(BuildContext context, ColorScheme scheme) {
    return _variants.map((variant) {
      final isSelected = variant.key == currentValue;
      final key = variant.key ?? '__default__';
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
        leading: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: isSelected ? AppColors.accentBlue : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isSelected ? AppColors.accentBlue : AppColors.textMuted,
              width: 2,
            ),
          ),
          child: isSelected
              ? const Icon(Icons.check, size: 16, color: Colors.white)
              : null,
        ),
        title: Text(
          key == '__default__' ? 'Default' : variant.value!,
          style: TextStyle(
            fontSize: 14,
            color: scheme.onSurface,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        subtitle: Text(
          _descriptions[variant.key] ?? '',
          style: TextStyle(
            fontSize: 11,
            color: scheme.onSurfaceVariant,
          ),
        ),
        onTap: () {
          onChanged(key == '__default__' ? null : variant.key);
          Navigator.of(context).pop();
        },
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.buttonRadius),
        ),
        selectedTileColor: AppColors.accentBlue.withValues(alpha: 0.10),
      );
    }).toList();
  }

  Widget _buildFooter(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      decoration: BoxDecoration(
        color: AppColors.accentBlue.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppShapes.cardRadius),
        border: Border.all(color: AppColors.accentBlue.withValues(alpha: 0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: AppColors.accentBlue),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Higher effort can take longer before answering.',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.accentBlue,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Show the thinking effort sheet as a modal bottom sheet.
  static Future<void> show(BuildContext context, {
    required String? currentValue,
    required ValueChanged<String?> onChanged,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
      ),
      builder: (_) => ThinkingEffortSheet(
        currentValue: currentValue,
        onChanged: onChanged,
      ),
    );
  }
}