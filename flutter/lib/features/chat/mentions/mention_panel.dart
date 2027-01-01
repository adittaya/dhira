import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'mention_models.dart';

class MentionAutocompletePanel extends StatelessWidget {
  const MentionAutocompletePanel({
    required this.items,
    required this.query,
    required this.loading,
    required this.error,
    required this.selectedIndex,
    required this.filter,
    required this.selectedKeys,
    required this.onFilterChanged,
    required this.onSelect,
    required this.onClose,
    required this.onRetry,
    this.wide = true,
    super.key,
  });

  final List<MentionItem> items;
  final String query;
  final bool loading;
  final String? error;
  final int selectedIndex;
  final MentionType? filter;
  final Set<String> selectedKeys;
  final ValueChanged<MentionType?> onFilterChanged;
  final ValueChanged<MentionItem> onSelect;
  final VoidCallback onClose;
  final VoidCallback onRetry;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _buildRows(items);
    return Padding(
      padding: EdgeInsets.fromLTRB(wide ? 0 : 10, 4, wide ? 0 : 10, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: wide ? 640 : 520,
            maxHeight: wide ? 380 : 320,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 6, 4),
                  child: Row(
                    children: [
                      Icon(Icons.alternate_email, size: 18, color: AppColors.accent),
                      const SizedBox(width: 8),
                      Text(
                        query.isEmpty ? 'Add @ mention' : 'Search “$query”',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (loading) ...[
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
                        ),
                      ],
                      const Spacer(),
                      IconButton(
                        tooltip: 'Close mentions',
                        visualDensity: VisualDensity.compact,
                        onPressed: onClose,
                        icon: Icon(Icons.close, size: 18, color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final option in <MentionType?>[
                          null,
                          MentionType.skill,
                          MentionType.agent,
                          MentionType.connector,
                        ]) ...[
                          _FilterPill(
                            label: option?.label ?? 'All',
                            selected: filter == option,
                            onTap: () => onFilterChanged(option),
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                ),
                if (error != null && items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(error!, style: TextStyle(fontSize: 12, color: scheme.error)),
                        ),
                        TextButton(onPressed: onRetry, child: const Text('Retry')),
                      ],
                    ),
                  )
                else if (rows.isEmpty && !loading)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                    child: Text(
                      'No matching Skills, Agents or Connectors.',
                      style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                    ),
                  )
                else
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      primary: false,
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        if (row.item == null) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
                            child: Text(
                              row.heading,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.6,
                                color: AppColors.accent,
                              ),
                            ),
                          );
                        }
                        final item = row.item!;
                        final highlighted = row.flatIndex == selectedIndex;
                        final selected = selectedKeys.contains(item.key);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: Material(
                            color: highlighted
                                ? AppColors.accent.withValues(alpha: 0.16)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            child: ListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              leading: Icon(item.type.icon, size: 18, color: AppColors.accent),
                              title: Text(
                                item.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurface,
                                ),
                              ),
                              subtitle: item.subtitle.isEmpty
                                  ? null
                                  : Text(
                                      item.subtitle,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                                    ),
                              trailing: selected
                                  ? Icon(Icons.check_circle, size: 17, color: AppColors.accent)
                                  : (item.category.isEmpty
                                      ? null
                                      : Text(
                                          item.category,
                                          style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
                                        )),
                              onTap: () => onSelect(item),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.5)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  child: Text(
                    '↑↓ navigate  ·  Enter / Tab select  ·  Esc close',
                    style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static List<_MentionRow> _buildRows(List<MentionItem> items) {
    final rows = <_MentionRow>[];
    var index = 0;
    for (final type in MentionType.values) {
      final group = items.where((item) => item.type == type).toList();
      if (group.isEmpty) continue;
      rows.add(_MentionRow(type.label));
      for (final item in group) {
        rows.add(_MentionRow('', item: item, flatIndex: index++));
      }
    }
    return rows;
  }
}

class _MentionRow {
  const _MentionRow(this.heading, {this.item, this.flatIndex = -1});

  final String heading;
  final MentionItem? item;
  final int flatIndex;
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? AppColors.accent : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: selected ? AppColors.canvas : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
