import 'package:flutter/material.dart';

/// Individual conversation message bubble - transparent surface, rounded corners.
/// Matches the reference UI: user messages on right, assistant on left,
/// no dashboard-style panels.
class ConversationMessage extends StatelessWidget {
  const ConversationMessage({
    required this.message,
    this.role,
    this.isLatest = false,
    this.streaming = false,
    this.onCopy,
    this.onCopyCode,
    this.onRegenerate,
    this.onRetry,
    this.onEdit,
    super.key,
  });

  final String message;
  final String? role;
  final bool isLatest;
  final bool streaming;
  final VoidCallback? onCopy;
  final VoidCallback? onCopyCode;
  final VoidCallback? onRegenerate;
  final VoidCallback? onRetry;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final isUser = (role ?? '') == 'user';

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: EdgeInsets.fromLTRB(
          isUser ? 60 : 20,
          10,
          isUser ? 20 : 60,
          6,
        ),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: isUser ? const Color(0xFF1A1A1F) : const Color(0xFF121214),
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(18),
            topRight: const Radius.circular(18),
            bottomLeft: const Radius.circular(18),
            bottomRight: Radius.circular(isUser ? 4 : 18),
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Message text
            Text(
              streaming ? '$message▋' : message,
              style: const TextStyle(
                fontSize: 16,
                color: Colors.white,
                height: 1.55,
              ),
            ),
            const SizedBox(height: 12),

            // Action bar
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onEdit != null && isUser) ...[
                  _action(Icons.edit_outlined, 'Edit', onEdit!),
                  const SizedBox(width: 8),
                ],
                if (onCopy != null) ...[
                  _action(Icons.copy_outlined, 'Copy', onCopy!),
                  const SizedBox(width: 8),
                ],
                if (onCopyCode != null) ...[
                  _action(Icons.code_outlined, 'Copy code', onCopyCode!),
                  const SizedBox(width: 8),
                ],
                if (onRegenerate != null && isLatest) ...[
                  _action(Icons.refresh, 'Regenerate', onRegenerate!),
                  const SizedBox(width: 8),
                ],
                if (onRetry != null) ...[
                  _action(Icons.refresh, 'Retry', onRetry!),
                  const SizedBox(width: 8),
                ],
                const SizedBox(width: 4),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(IconData icon, String tooltip, VoidCallback onTap) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, color: Colors.white54, size: 18),
        ),
      ),
    );
  }
}
