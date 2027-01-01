import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

enum RunActivityStatus { pending, running, completed, failed, waiting, cancelled }

class RunActivityEntry {
  const RunActivityEntry({
    required this.id,
    required this.label,
    required this.status,
    this.detail = '',
    this.kind = '',
    this.at,
  });

  final String id;
  final String label;
  final RunActivityStatus status;
  final String detail;
  final String kind;
  final DateTime? at;

  RunActivityEntry copyWith({
    String? label,
    RunActivityStatus? status,
    String? detail,
    String? kind,
    DateTime? at,
  }) => RunActivityEntry(
        id: id,
        label: label ?? this.label,
        status: status ?? this.status,
        detail: detail ?? this.detail,
        kind: kind ?? this.kind,
        at: at ?? this.at,
      );
}

class RunActivityTimeline extends StatefulWidget {
  const RunActivityTimeline({
    required this.entries,
    required this.active,
    this.title = 'Agent activity',
    super.key,
  });

  final List<RunActivityEntry> entries;
  final bool active;
  final String title;

  @override
  State<RunActivityTimeline> createState() => _RunActivityTimelineState();
}

class _RunActivityTimelineState extends State<RunActivityTimeline> {
  bool _expanded = false;

  IconData _icon(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => Icons.radio_button_checked,
        RunActivityStatus.completed => Icons.check_circle,
        RunActivityStatus.failed => Icons.error,
        RunActivityStatus.waiting => Icons.hourglass_top,
        RunActivityStatus.cancelled => Icons.cancel,
        RunActivityStatus.pending => Icons.radio_button_unchecked,
      };

  Color _color(RunActivityStatus status, ColorScheme scheme) => switch (status) {
        RunActivityStatus.running => AppColors.accent,
        RunActivityStatus.completed => AppColors.success,
        RunActivityStatus.failed => AppColors.danger,
        RunActivityStatus.waiting => AppColors.accent,
        RunActivityStatus.cancelled => scheme.onSurfaceVariant,
        RunActivityStatus.pending => scheme.onSurfaceVariant,
      };

  String _statusLabel(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => 'Running',
        RunActivityStatus.completed => 'Done',
        RunActivityStatus.failed => 'Failed',
        RunActivityStatus.waiting => 'Waiting',
        RunActivityStatus.cancelled => 'Cancelled',
        RunActivityStatus.pending => 'Pending',
      };

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    if (entries.isEmpty && !widget.active) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final latest = entries.isEmpty ? null : entries.last;
    final summary = latest?.label ?? (widget.active ? 'Working…' : 'No activity');
    final hasIssue = entries.any((e) => e.status == RunActivityStatus.failed);
    final accent = hasIssue ? AppColors.danger : AppColors.accent;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 42),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                child: Row(
                  children: [
                    if (widget.active)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: reduceMotion
                            ? Icon(Icons.bolt, size: 14, color: accent)
                            : CircularProgressIndicator(strokeWidth: 2, color: accent),
                      )
                    else
                      Icon(hasIssue ? Icons.error_outline : Icons.check_circle_outline, size: 15, color: accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: AnimatedSwitcher(
                        duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 160),
                        child: Align(
                          key: ValueKey(summary),
                          alignment: Alignment.centerLeft,
                          child: Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: scheme.onSurface, fontWeight: FontWeight.w500),
                          ),
                        ),
                      ),
                    ),
                    if (entries.length > 1)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text('${entries.length}', style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
                      ),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 160),
                      curve: Curves.easeOutCubic,
                      child: Icon(Icons.expand_more, size: 18, color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: _expanded
                ? ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 220),
                    child: ListView.separated(
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      itemCount: entries.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        final color = _color(entry.status, scheme);
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(_icon(entry.status), size: 14, color: color),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          entry.label,
                                          style: TextStyle(fontSize: 12, color: scheme.onSurface, height: 1.25),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        _statusLabel(entry.status),
                                        style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                  if (entry.detail.trim().isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        entry.detail,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant, height: 1.3),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}
