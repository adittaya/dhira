import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';

/// Modal bottom sheet for conversation permissions (request review vs autonomous).
/// Permissions map to real backend enforcement — the UI never bypasses authorization.
class PermissionsSheet extends StatelessWidget {
  const PermissionsSheet({
    required this.selectedMode,
    required this.onModeChanged,
    super.key,
  });

  final String selectedMode;
  final ValueChanged<String> onModeChanged;

  static const Map<String, Map<String, String>> _modes = <String, Map<String, String>>{
    'request_review': <String, String>{
      'label': 'Request review',
      'description': 'Run sandboxed commands, ask for sensitive actions.',
      'intent': 'Require review for permission-sensitive operations.',
    },
    'turbo': <String, String>{
      'label': 'Turbo',
      'description': 'Run commands according to configured permissions.',
      'intent': 'Use the currently authorized autonomous execution policy.',
    },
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
          _header(context, scheme),
          Divider(),
          // Notice
          _notice(context, scheme),
          const SizedBox(height: 16),
          // Options
          ..._buildModeOptions(context, scheme),
          const SizedBox(height: 12),
          // Footer
          _footer(context, scheme),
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

  Widget _header(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Row(
        children: [
          const Icon(Icons.shield, color: AppColors.accentTeal, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Permissions',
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

  Widget _notice(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppShapes.cardRadius),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 16, color: AppColors.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Permissions cannot be changed while the agent is running.',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.error,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildModeOptions(BuildContext context, ColorScheme scheme) {
    return _modes.entries.map((entry) {
      final id = entry.key;
      final data = entry.value;
      final isSelected = selectedMode == id;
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
          data['label'] ?? id,
          style: TextStyle(
            fontSize: 14,
            color: scheme.onSurface,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              data['description'] ?? '',
              style: TextStyle(
                fontSize: 11,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              data['intent'] ?? '',
              style: TextStyle(
                fontSize: 10,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ),
        onTap: () {
          onModeChanged(id);
          Navigator.of(context).pop();
        },
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppShapes.buttonRadius),
        ),
        selectedTileColor: AppColors.accentBlue.withValues(alpha: 0.10),
      );
    }).toList();
  }

  Widget _footer(BuildContext context, ColorScheme scheme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppShapes.cardRadius),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Icon(Icons.security, size: 16, color: AppColors.textMuted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Applies to this conversation.',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textMuted,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Show the permissions sheet as a modal bottom sheet.
  static Future<void> show(BuildContext context, {
    required String selectedMode,
    required ValueChanged<String> onModeChanged,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
      ),
      builder: (_) => PermissionsSheet(
        selectedMode: selectedMode,
        onModeChanged: onModeChanged,
      ),
    );
  }
}