import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../features/chat/dynamic_ui/widgets/upload_support.dart';
import '../features/chat/mentions/mention_models.dart';
import '../features/chat/rich/content_blocks.dart';
import '../models/models.dart';
import '../theme/app_theme.dart';
import 'model_thinking_controls.dart';
import 'motion.dart';
import 'send_stop_button.dart';

/// Presentational pieces for the dark mobile conversation screen. All actions
/// are callbacks so the chat screen keeps ownership of backend state.
class MessagingTopBar extends StatelessWidget {
  const MessagingTopBar({
    required this.title,
    required this.onClose,
    required this.onTitleTap,
    required this.onContextTap,
    super.key,
  });

  final String title;
  final VoidCallback onClose;
  final VoidCallback onTitleTap;
  final VoidCallback onContextTap;

  Widget _circle(IconData icon, VoidCallback onPressed, String tooltip) => PressableScale(
        onTap: onPressed,
        child: Tooltip(
          message: tooltip,
          child: Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: const Color(0xFF2A2A2E),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFF3A3A3A)),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 19, color: Colors.white),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: Row(
          children: [
            _circle(Icons.close, onClose, 'Close chat'),
            const SizedBox(width: 10),
            Expanded(
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A2A2E),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFF3A3A3A)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: onTitleTap,
                        borderRadius: BorderRadius.circular(16),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    InkWell(
                      onTap: onContextTap,
                      borderRadius: BorderRadius.circular(14),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                        child: Icon(Icons.keyboard_arrow_down, size: 16, color: Colors.white70),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            _circle(Icons.add_comment_outlined, onContextTap, 'Context and attachments'),
          ],
        ),
      );
}

String _timestamp(DateTime? at) {
  final value = at ?? DateTime.now();
  final hour = value.hour % 12 == 0 ? 12 : value.hour % 12;
  final minute = value.minute.toString().padLeft(2, '0');
  final suffix = value.hour >= 12 ? 'PM' : 'AM';
  final now = DateTime.now();
  final sameDay = value.year == now.year && value.month == now.month && value.day == now.day;
  final day = sameDay
      ? 'Today'
      : '${_months[value.month - 1]} ${value.day}';
  return '$day at $hour:$minute $suffix';
}

const List<String> _months = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

void _copy(BuildContext context, String text, String message) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
  );
}

class UserMessageBubble extends StatelessWidget {
  const UserMessageBubble({required this.message, this.onEdit, super.key});

  final ChatMessage message;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final maxBubbleWidth = (width * 0.84).clamp(0.0, 620.0);
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxBubbleWidth),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 7),
          padding: const EdgeInsets.fromLTRB(15, 13, 13, 8),
          decoration: BoxDecoration(
            color: const Color(0xFF2A2A2E),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(5),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SelectableText(
                message.content,
                style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.4),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _timestamp(message.createdAt),
                    style: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 11),
                  ),
                  const SizedBox(width: 6),
                  _bubbleAction(
                    icon: Icons.content_copy,
                    tooltip: 'Copy message',
                    onTap: () => _copy(context, message.content, 'Message copied'),
                  ),
                  if (onEdit != null) ...[
                    const SizedBox(width: 2),
                    _bubbleAction(
                      icon: Icons.edit_outlined,
                      tooltip: 'Edit message',
                      onTap: onEdit!,
                    ),
                  ],
                  const SizedBox(width: 2),
                  _bubbleAction(
                    icon: Icons.link,
                    tooltip: 'Copy chat link',
                    onTap: () => _copy(
                      context,
                      '${Uri.base.origin}/app/?chat=${message.chatId}',
                      'Chat link copied',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bubbleAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) =>
      Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            child: Center(child: Icon(icon, size: 14, color: Colors.white70)),
          ),
        ),
      );
}

class StatusUpdateRow extends StatefulWidget {
  const StatusUpdateRow({required this.text, required this.detail, super.key});

  final String text;
  final String detail;

  @override
  State<StatusUpdateRow> createState() => _StatusUpdateRowState();
}

class _StatusUpdateRowState extends State<StatusUpdateRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          borderRadius: BorderRadius.circular(10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.chevron_right,
                size: 16,
                color: Colors.white60,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.text,
                      style: const TextStyle(color: Color(0xFFD8D8D8), fontSize: 13, height: 1.35),
                    ),
                    if (_expanded && widget.detail.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          widget.detail,
                          style: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 12, height: 1.4),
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

class AssistantMessageBlock extends StatefulWidget {
  const AssistantMessageBlock({
    required this.message,
    required this.onMore,
    this.onUseText,
    this.onRegenerate,
    this.onExport,
    this.onFeedback,
    this.isLatest = false,
    this.streaming = false,
    super.key,
  });

  final ChatMessage message;
  final VoidCallback onMore;
  final ValueChanged<String>? onUseText;
  final VoidCallback? onRegenerate;
  final VoidCallback? onExport;
  final ValueChanged<String?>? onFeedback;
  final bool isLatest;
  final bool streaming;

  @override
  State<AssistantMessageBlock> createState() => _AssistantMessageBlockState();
}

class _AssistantMessageBlockState extends State<AssistantMessageBlock> {
  static const _urlPattern = r'https?://[^\s<>")\]]+';
  String? _feedback;

  void _toggleFeedback(String value) {
    final next = _feedback == value ? null : value;
    setState(() => _feedback = next);
    widget.onFeedback?.call(next);
    if (next != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(next == 'up' ? 'Marked response helpful' : 'Feedback noted'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _actionRow(BuildContext context, List<ContentBlock> blocks) {
    final copyText = widget.message.content.trim().isNotEmpty
        ? widget.message.content
        : blocks.map((b) => b.content).where((s) => s.trim().isNotEmpty).join('\n\n');
    final upSelected = _feedback == 'up';
    final downSelected = _feedback == 'down';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _action(
          upSelected ? Icons.thumb_up_alt : Icons.thumb_up_off_alt,
          'Good response',
          () => _toggleFeedback('up'),
          color: upSelected ? AppColors.accent : Colors.white60,
        ),
        const SizedBox(width: 12),
        _action(
          downSelected ? Icons.thumb_down_alt : Icons.thumb_down_off_alt,
          'Bad response',
          () => _toggleFeedback('down'),
          color: downSelected ? AppColors.danger : Colors.white60,
        ),
        const SizedBox(width: 12),
        _action(
          Icons.content_copy,
          'Copy response',
          () => _copy(context, copyText, 'Response copied'),
        ),
        if (widget.onRegenerate != null && widget.isLatest) ...[
          const SizedBox(width: 12),
          _action(Icons.refresh, 'Regenerate', widget.onRegenerate!),
        ],
        if (widget.onExport != null) ...[
          const SizedBox(width: 12),
          _action(Icons.download, 'Export', widget.onExport!),
        ],
        const SizedBox(width: 12),
        _action(Icons.more_horiz, 'More', widget.onMore),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // Rich content-block rendering: if the message carries validated blocks in
    // its context, render each block with its dedicated native widget.
    final blocks = parseBlocks(widget.message.context);
    if (blocks.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ContentBlockList(blocks: blocks, onUseText: widget.onUseText),
            const SizedBox(height: 8),
            _actionRow(context, blocks),
          ],
        ),
      );
    }
    // Plain text / Markdown rendering.
    if (!widget.streaming) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RichMarkdownView(content: widget.message.content),
            const SizedBox(height: 8),
            _actionRow(context, const <ContentBlock>[]),
          ],
        ),
      );
    }
    final spans = _linkedSpans(widget.message.content);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText.rich(
            TextSpan(
              children: [
                ...spans,
                if (widget.streaming)
                  const TextSpan(text: '▋', style: TextStyle(color: AppColors.accent)),
              ],
              style: const TextStyle(color: Colors.white, fontSize: 14, height: 1.45),
            ),
          ),
          const SizedBox(height: 8),
          _actionRow(context, const <ContentBlock>[]),
        ],
      ),
    );
  }

  Widget _action(
    IconData icon,
    String tooltip,
    VoidCallback onTap, {
    Color color = Colors.white60,
  }) =>
      Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(icon, size: 15, color: color),
          ),
        ),
      );

  List<InlineSpan> _linkedSpans(String content) {
    final regex = RegExp(_urlPattern);
    final spans = <InlineSpan>[];
    var start = 0;
    for (final match in regex.allMatches(content)) {
      if (match.start > start) {
        spans.add(TextSpan(text: content.substring(start, match.start)));
      }
      final url = match.group(0)!;
      final recognizer = TapGestureRecognizer()
        ..onTap = () => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      spans.add(TextSpan(
        text: url,
        style: const TextStyle(color: Color(0xFF8AB4FF), decoration: TextDecoration.underline),
        recognizer: recognizer,
      ));
      start = match.end;
    }
    if (start < content.length) spans.add(TextSpan(text: content.substring(start)));
    return spans;
  }
}

class SuggestionChips extends StatelessWidget {
  const SuggestionChips({required this.suggestions, required this.onTap, super.key});

  final List<String> suggestions;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final suggestion in suggestions) ...[
                InkWell(
                  onTap: () => onTap(suggestion),
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A2A2E),
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: Text(
                      suggestion,
                      style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
        ),
      );
}

class MessagingComposer extends StatelessWidget {
  const MessagingComposer({
    required this.controller,
    required this.onSend,
    required this.onToggleMenu,
    required this.onChanged,
    this.focusNode,
    this.onKeyEvent,
    this.chips = const <String>[],
    this.onRemoveChip,
    this.mentionChips = const <MentionChip>[],
    this.onRemoveMention,
    this.menuOpen = false,
    this.sending = false,
    this.canStop = false,
    this.onStop,
    this.activatedModels = const <ActivatedModel>[],
    this.selectedProvider,
    this.selectedModel,
    this.onModelChanged,
    this.thinkingLevel,
    this.onThinkingChanged,
    super.key,
  });

  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback onToggleMenu;
  final ValueChanged<String> onChanged;
  final FocusNode? focusNode;
  final FocusOnKeyEventCallback? onKeyEvent;
  final List<String> chips;
  final ValueChanged<String>? onRemoveChip;
  final List<MentionChip> mentionChips;
  final ValueChanged<MentionChip>? onRemoveMention;
  final bool menuOpen;
  final bool sending;
  final bool canStop;
  final VoidCallback? onStop;
  final List<ActivatedModel> activatedModels;
  final String? selectedProvider;
  final String? selectedModel;
  final ValueChanged<ActivatedModel>? onModelChanged;
  final String? thinkingLevel;
  final ValueChanged<String?>? onThinkingChanged;

  Widget _circle(IconData icon, VoidCallback onPressed, String tooltip) => Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(18),
          child: Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(18),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 18, color: Colors.white),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
        decoration: BoxDecoration(
          color: const Color(0xFF2B2B30),
          borderRadius: BorderRadius.circular(22),
        ),
        child: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            final hasText = value.text.trim().isNotEmpty;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
            AnimatedSize(
              duration: (MediaQuery.maybeOf(context)?.disableAnimations ?? false)
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              alignment: Alignment.bottomCenter,
              child: (chips.isNotEmpty || mentionChips.isNotEmpty)
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final chip in chips)
                            Chip(
                              avatar: const Icon(Icons.attach_file, size: 14, color: Colors.white70),
                              label: Text(chip, overflow: TextOverflow.ellipsis),
                              labelStyle: const TextStyle(fontSize: 12, color: Colors.white),
                              backgroundColor: Colors.white.withValues(alpha: 0.08),
                              deleteIcon: const Icon(Icons.close, size: 14, color: Colors.white70),
                              shape: StadiumBorder(side: BorderSide.none),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              onDeleted: onRemoveChip == null ? null : () => onRemoveChip!(chip),
                            ),
                          for (final chip in mentionChips)
                            Chip(
                              avatar: Icon(chip.icon, size: 14, color: chip.accent(context)),
                              label: Text('@${chip.label}', overflow: TextOverflow.ellipsis),
                              labelStyle: const TextStyle(fontSize: 12, color: Colors.white),
                              backgroundColor: Colors.white.withValues(alpha: 0.08),
                              deleteIcon: const Icon(Icons.close, size: 14, color: Colors.white70),
                              shape: StadiumBorder(side: BorderSide.none),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              onDeleted: onRemoveMention == null ? null : () => onRemoveMention!(chip),
                            ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: _circle(menuOpen ? Icons.close : Icons.add, onToggleMenu, 'Context menu'),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: TextSelectionTheme(
                    data: const TextSelectionThemeData(
                      cursorColor: Color(0xFF0066FF),
                      selectionColor: Color(0x660066FF),
                      selectionHandleColor: Color(0xFF0066FF),
                    ),
                    child: Focus(
                      canRequestFocus: false,
                      onKeyEvent: onKeyEvent,
                      child: TextField(
                        controller: controller,
                        focusNode: focusNode,
                        minLines: 1,
                        maxLines: 6,
                        scrollPadding: EdgeInsets.zero,
                        onChanged: onChanged,
                        onSubmitted: (_) {
                          if (!sending && hasText) onSend();
                        },
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: const InputDecoration(
                          hintText: 'Ask DHIRA anything...',
                          hintStyle: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                          filled: false,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: SendStopButton(
                    onSend: onSend,
                    enabled: hasText,
                    sending: sending,
                    canStop: canStop,
                    onStop: onStop,
                    background: Colors.white,
                    foreground: Colors.black,
                  ),
                ),
              ],
            ),
            if (onModelChanged != null || onThinkingChanged != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
                child: Row(
                  children: [
                    if (onModelChanged != null)
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: ModelSelector(
                            models: activatedModels,
                            selectedProvider: selectedProvider,
                            selectedModel: selectedModel,
                            onChanged: onModelChanged!,
                            compact: true,
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (onThinkingChanged != null) ...[
                      const SizedBox(width: 8),
                      ThinkingSelector(
                        value: thinkingLevel,
                        onChanged: onThinkingChanged!,
                        compact: true,
                      ),
                    ],
                  ],
                ),
              ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class MessagingMenuItem {
  const MessagingMenuItem({
    required this.id,
    required this.label,
    required this.icon,
    this.trailingChevron = true,
    this.trailingChevrons = false,
  });

  final String id;
  final String label;
  final IconData icon;
  final bool trailingChevron;
  final bool trailingChevrons;
}

class ContextMenuOverlay extends StatelessWidget {
  const ContextMenuOverlay({
    required this.searchController,
    required this.onSearchChanged,
    required this.items,
    required this.highlightedId,
    required this.onTap,
    super.key,
  });

  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final List<MessagingMenuItem> items;
  final String highlightedId;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
          decoration: BoxDecoration(
            color: const Color(0xFF2A2A2E),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFF3A3A3A)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 28,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Icon(Icons.search, size: 18, color: Colors.white60),
                    ),
                    Expanded(
                      child: TextField(
                        controller: searchController,
                        onChanged: onSearchChanged,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: const InputDecoration(
                          hintText: 'Search...',
                          hintStyle: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 10),
                          filled: false,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              ...items.map(
                (item) => InkWell(
                  onTap: () => onTap(item.id),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    decoration: BoxDecoration(
                      color: item.id == highlightedId
                          ? Colors.white.withValues(alpha: 0.14)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 24,
                          child: Icon(item.icon, size: 20, color: Colors.white70),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            item.label,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: item.id == highlightedId ? FontWeight.w700 : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (item.trailingChevrons)
                          const Icon(Icons.unfold_more, size: 15, color: Colors.white54)
                        else if (item.trailingChevron)
                          const Icon(Icons.chevron_right, size: 17, color: Colors.white54),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

class MessagingChoice {
  const MessagingChoice({
    required this.id,
    required this.label,
    required this.icon,
    this.color = Colors.white70,
    this.letter,
  });

  final String id;
  final String label;
  final IconData icon;
  final Color color;
  final String? letter;
}

/// Second-level picker (Connectors / Projects) with a back chevron and its own
/// search field, used from the conversation context menu.
class SelectionMenuOverlay extends StatelessWidget {
  const SelectionMenuOverlay({
    required this.hint,
    required this.searchController,
    required this.onSearchChanged,
    required this.onBack,
    required this.items,
    required this.highlightedId,
    required this.onTap,
    super.key,
  });

  final String hint;
  final TextEditingController searchController;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onBack;
  final List<MessagingChoice> items;
  final String highlightedId;
  final ValueChanged<String> onTap;

  Widget _leading(MessagingChoice item) {
    if (item.letter != null) {
      return Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(color: item.color, shape: BoxShape.circle),
        alignment: Alignment.center,
        child: Text(
          item.letter!,
          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800),
        ),
      );
    }
    return Icon(item.icon, size: 20, color: item.color);
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
          decoration: BoxDecoration(
            color: const Color(0xFF2A2A2E),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFF3A3A3A)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 28,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  InkWell(
                    onTap: onBack,
                    borderRadius: BorderRadius.circular(18),
                    child: const SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(Icons.chevron_left, size: 22, color: Colors.white70),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Container(
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: TextField(
                        controller: searchController,
                        onChanged: onSearchChanged,
                        style: const TextStyle(color: Colors.white, fontSize: 14),
                        decoration: InputDecoration(
                          hintText: hint,
                          hintStyle: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 14),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                          filled: false,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: items.isEmpty
                        ? const [
                            Padding(
                              padding: EdgeInsets.symmetric(vertical: 18),
                              child: Text(
                                'No results',
                                style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 13),
                              ),
                            ),
                          ]
                        : items
                            .map(
                              (item) => InkWell(
                                onTap: () => onTap(item.id),
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                                  decoration: BoxDecoration(
                                    color: item.id == highlightedId
                                        ? Colors.white.withValues(alpha: 0.14)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    children: [
                                      SizedBox(width: 24, child: _leading(item)),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          item.label,
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 14,
                                            fontWeight: item.id == highlightedId
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
}

/// Message metadata sheet opened from an assistant message's three-dot action.
class MessageDetailsSheet extends StatelessWidget {
  const MessageDetailsSheet({
    required this.onAction,
    this.chatTime = '7m 42s',
    this.messageCount = 2,
    super.key,
  });

  final ValueChanged<String> onAction;
  final String chatTime;
  final int messageCount;

  Widget _row(String label, String? value, IconData? trailing) => InkWell(
        onTap: () => onAction(label),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
                ),
              ),
              if (value != null)
                if (label == 'Credits used to chat')
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0066FF),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      value,
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  )
                else
                  Text(
                    value,
                    style: const TextStyle(color: Color(0xFFCFCFCF), fontSize: 13),
                  ),
              if (value != null && trailing != null) const SizedBox(width: 10),
              if (trailing != null)
                Icon(trailing, size: 18, color: Colors.white60),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 10, bottom: 12),
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFF5A5A5A),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            _row('Chat time', chatTime, null),
            _row('All messages ($messageCount)', null, Icons.chevron_right),
            const SizedBox(height: 10),
          ],
        ),
      );
}

/// Context/attachments sheet opened from the header action or title chevron.
class ContextSheet extends StatelessWidget {
  const ContextSheet({
    required this.onAction,
    this.attachedFiles = const <StagedFile>[],
    this.contextLabels = const <String>[],
    this.onRemoveFile,
    this.onRemoveLabel,
    super.key,
  });

  final ValueChanged<String> onAction;
  final List<StagedFile> attachedFiles;
  final List<String> contextLabels;
  final ValueChanged<StagedFile>? onRemoveFile;
  final ValueChanged<String>? onRemoveLabel;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 14),
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF5A5A5A),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Context',
                            style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800),
                          ),
                        ),
                        InkWell(
                          onTap: () => onAction('Attach files'),
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: const Color(0xFF5A5A5A)),
                            ),
                            child: const Text(
                              'Attach files',
                              style: TextStyle(color: Color(0xFFCFCFCF), fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => onAction('Add context'),
                          borderRadius: BorderRadius.circular(18),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: const Color(0xFF5A5A5A)),
                            ),
                            child: const Text(
                              'Your files',
                              style: TextStyle(color: Color(0xFFCFCFCF), fontSize: 12, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (contextLabels.isNotEmpty) ...[
                      const SizedBox(height: 18),
                      const Text(
                        'Labels',
                        style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          for (final label in contextLabels)
                            Chip(
                              label: Text(label),
                              labelStyle: const TextStyle(color: Colors.white, fontSize: 12),
                              backgroundColor: Colors.white.withValues(alpha: 0.08),
                              deleteIcon: const Icon(Icons.close, size: 14, color: Colors.white70),
                              shape: const StadiumBorder(side: BorderSide.none),
                              onDeleted: onRemoveLabel == null ? null : () => onRemoveLabel!(label),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 20),
                    const Text(
                      'Files',
                      style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    if (attachedFiles.isEmpty)
                      const Text(
                        'No files attached yet. Tap Attach files to upload one.',
                        style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 13),
                      )
                    else
                      for (final file in attachedFiles)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.attach_file, size: 16, color: Colors.white70),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  file.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
                                ),
                              ),
                              if (onRemoveFile != null)
                                IconButton(
                                  tooltip: 'Remove file',
                                  onPressed: () => onRemoveFile!(file),
                                  icon: const Icon(Icons.close, size: 16, color: Colors.white60),
                                  visualDensity: VisualDensity.compact,
                                ),
                            ],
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

/// Chat settings sheet opened from the title pill. Actions are handled by the
/// host chat screen through [onAction].
class ChatSettingsSheet extends StatelessWidget {
  const ChatSettingsSheet({
    required this.onAction,
    this.pinned = false,
    this.archived = false,
    super.key,
  });

  final ValueChanged<String> onAction;
  final bool pinned;
  final bool archived;

  Widget _action(IconData icon, String label, {Color color = Colors.white}) => InkWell(
        onTap: () => onAction(label),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 11),
          child: Row(
            children: [
              SizedBox(width: 26, child: Icon(icon, size: 20, color: color)),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w500),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 16),
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF5A5A5A),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _action(Icons.push_pin_outlined, pinned ? 'Unpin chat' : 'Pin chat'),
                    _action(Icons.edit_outlined, 'Rename'),
                    _action(Icons.sentiment_satisfied_alt_outlined, 'Change icon'),
                    const Divider(color: Color(0xFF3A3A3A), height: 20),
                    _action(Icons.inventory_2_outlined, archived ? 'Unarchive' : 'Archive'),
                    _action(
                      Icons.delete_outline,
                      'Delete',
                      color: const Color(0xFFFF6B6B),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}

class SavedToast extends StatelessWidget {
  const SavedToast({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xEE2A2A2E),
          borderRadius: BorderRadius.circular(22),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.4),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Text(
          text,
          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
        ),
      );
}
