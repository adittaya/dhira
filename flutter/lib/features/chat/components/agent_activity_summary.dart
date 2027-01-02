import 'package:flutter/material.dart';

import '../../../theme/app_theme.dart';
import 'chat_header.dart';

/// Compact agent activity summary shown directly under a request or task.
/// Displays the latest activity status with a disclosure arrow to expand.
class AgentActivitySummary extends StatefulWidget {
  const AgentActivitySummary({
    required this.label,
    this.detail,
    this.status = RunActivityStatus.pending,
    this.kind,
    this.durationMs,
    this.error,
    this.onRetry,
    this.onTap,
    super.key,
  });

  final String label;
  final String? detail;
  final RunActivityStatus status;
  final String? kind;
  final int? durationMs;
  final String? error;
  final VoidCallback? onRetry;
  final VoidCallback? onTap;

  @override
  State<AgentActivitySummary> createState() => _AgentActivitySummaryState();
}

class _AgentActivitySummaryState extends State<AgentActivitySummary> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (widget.status) {
      RunActivityStatus.running => AppColors.accentBlue,
      RunActivityStatus.completed => AppColors.success,
      RunActivityStatus.failed => AppColors.error,
      RunActivityStatus.waiting => AppColors.accentBlue,
      RunActivityStatus.cancelled => AppColors.textMuted,
      RunActivityStatus.pending => AppColors.textMuted,
    };

    return InkWell(
      onTap: widget.onTap,
      borderRadius: BorderRadius.circular(AppShapes.cardRadius),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppShapes.cardRadius),
          border: Border.all(color: color.withValues(alpha: 0.25), width: 1),
        ),
        child: Row(
          children: [
            if (widget.status == RunActivityStatus.running)
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: color,
                  strokeCap: StrokeCap.round,
                ),
              )
            else
              Icon(_iconData(widget.status), size: 13, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          widget.label,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (widget.kind != null && widget.kind!.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            widget.kind!,
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: color,
                            ),
                          ),
                        ),
                      if (widget.durationMs != null)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            _durationText(widget.durationMs!),
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ),
                      const SizedBox(width: 8),
                      Text(
                        _statusLabel(widget.status),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: color,
                        ),
                      ),
                    ],
                  ),
                  if (widget.detail != null && widget.detail!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        widget.detail!,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                          height: 1.3,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (widget.error != null && widget.error!.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        widget.error!,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.error,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
            ),
            if (widget.error != null && widget.onRetry != null) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: 'Retry',
                child: InkWell(
                  onTap: widget.onRetry,
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.refresh, color: AppColors.error, size: 16),
                  ),
                ),
              ),
            ],
            const Icon(Icons.chevron_right, size: 16, color: AppColors.textMuted),
          ],
        ),
      ),
    );
  }

  IconData _iconData(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => Icons.radio_button_checked,
        RunActivityStatus.completed => Icons.check_circle,
        RunActivityStatus.failed => Icons.error,
        RunActivityStatus.waiting => Icons.hourglass_top,
        RunActivityStatus.cancelled => Icons.cancel,
        RunActivityStatus.pending => Icons.radio_button_unchecked,
      };

  String _statusLabel(RunActivityStatus status) => switch (status) {
        RunActivityStatus.running => 'Running',
        RunActivityStatus.completed => 'Done',
        RunActivityStatus.failed => 'Failed',
        RunActivityStatus.waiting => 'Waiting',
        RunActivityStatus.cancelled => 'Cancelled',
        RunActivityStatus.pending => 'Pending',
      };

  String _durationText(int ms) {
    final seconds = (ms / 1000).round();
    if (seconds < 60) return '${seconds}s';
    final minutes = (seconds / 60).round();
    return '${minutes}m ${seconds % 60}s';
  }
}

/// Activity status enum used across the workspace.
enum RunActivityStatus { pending, running, completed, failed, waiting, cancelled }