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
    this.durationMs,
    this.error,
    this.onRetry,
  });

  final String id;
  final String label;
  final RunActivityStatus status;
  final String detail;
  final String kind;
  final DateTime? at;
  final int? durationMs;
  final String? error;
  final VoidCallback? onRetry;

  RunActivityEntry copyWith({
    String? label,
    RunActivityStatus? status,
    String? detail,
    String? kind,
    DateTime? at,
    int? durationMs,
    String? error,
    VoidCallback? onRetry,
  }) => RunActivityEntry(
        id: id,
        label: label ?? this.label,
        status: status ?? this.status,
        detail: detail ?? this.detail,
        kind: kind ?? this.kind,
        at: at ?? this.at,
        durationMs: durationMs ?? this.durationMs,
        error: error ?? this.error,
        onRetry: onRetry ?? this.onRetry,
      );
}

String _durationText(int? ms) {
  if (ms == null) return '';
  final seconds = (ms / 1000).round();
  if (seconds < 60) return '${seconds}s';
  final minutes = (seconds / 60).round();
  return '${minutes}m ${seconds % 60}s';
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

  static IconData _iconData(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => Icons.radio_button_checked,
        RunActivityStatus.completed => Icons.check_circle,
        RunActivityStatus.failed => Icons.error,
        RunActivityStatus.waiting => Icons.hourglass_top,
        RunActivityStatus.cancelled => Icons.cancel,
        RunActivityStatus.pending => Icons.radio_button_unchecked,
      };

  IconData _icon(RunActivityStatus status) => _iconData(status);

  static Color _colorData(RunActivityStatus status, ColorScheme scheme) => switch (status) {
        RunActivityStatus.running => AppColors.accent,
        RunActivityStatus.completed => AppColors.success,
        RunActivityStatus.failed => AppColors.danger,
        RunActivityStatus.waiting => AppColors.accent,
        RunActivityStatus.cancelled => scheme.onSurfaceVariant,
        RunActivityStatus.pending => scheme.onSurfaceVariant,
      };

  Color _color(RunActivityStatus status, ColorScheme scheme) => _colorData(status, scheme);

  static String _statusLabelData(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => 'Running',
        RunActivityStatus.completed => 'Done',
        RunActivityStatus.failed => 'Failed',
        RunActivityStatus.waiting => 'Waiting',
        RunActivityStatus.cancelled => 'Cancelled',
        RunActivityStatus.pending => 'Pending',
      };

  String _statusLabel(RunActivityStatus status) => _statusLabelData(status);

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
                        return _ActivityEntryRow(
                          entry: entry,
                          color: color,
                          scheme: scheme,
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

/// Single activity entry row rendered inside the expanded timeline.
class _ActivityEntryRow extends StatelessWidget {
  const _ActivityEntryRow({
    required this.entry,
    required this.color,
    required this.scheme,
  });

  final RunActivityEntry entry;
  final Color color;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final isFailed = entry.status == RunActivityStatus.failed;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(_RunActivityTimelineState._iconData(entry.status), size: 14, color: color),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Text(
                                  entry.label,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: scheme.onSurface,
                                    height: 1.25,
                                  ),
                                ),
                                if (entry.kind.trim().isNotEmpty)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      entry.kind,
                                      style: TextStyle(
                                        fontSize: 9,
                                        color: color,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                if (entry.durationMs != null)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                    decoration: BoxDecoration(
                                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      _durationText(entry.durationMs!),
                                      style: TextStyle(
                                        fontSize: 9,
                                        color: scheme.onSurfaceVariant,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                const SizedBox(width: 8),
                                Text(
                                  _RunActivityTimelineState._statusLabelData(entry.status),
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: color,
                                    fontWeight: FontWeight.w600,
                                  ),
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
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                            if (entry.error != null && entry.error!.trim().isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(
                                  entry.error!,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: AppColors.danger,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (isFailed && entry.onRetry != null) ...[
                        const SizedBox(width: 8),
                        Tooltip(
                          message: 'Retry',
                          child: InkWell(
                            onTap: entry.onRetry,
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: AppColors.danger.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(Icons.refresh, color: AppColors.danger, size: 16),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}