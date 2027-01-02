import 'package:flutter/material.dart';

import '../../../models/models.dart';
import '../../../theme/app_theme.dart';
import '../mentions/mention_models.dart';
import 'model_selection_sheet.dart';
import 'permissions_sheet.dart';
import 'thinking_effort_sheet.dart';

/// Dark-themed chat composer matching the reference UI.
/// Fixed bottom container with rounded input, plus button, model selector,
/// shield icon, voice, and send button.
class ChatComposer extends StatefulWidget {
  const ChatComposer({
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onAttachFiles,
    required this.onOpenAttachmentMenu,
    this.onChanged,
    this.onKeyEvent,
    this.onModelChanged,
    this.onThinkingChanged,
    this.onPermissionsChanged,
    this.onVoiceInput,
    this.onStop,
    this.activatedModels = const <ActivatedModel>[],
    this.selectedProvider,
    this.selectedModel,
    this.thinkingLevel,
    this.sending = false,
    this.hint = 'Steer or ask',
    this.chips = const <String>[],
    this.onRemoveChip,
    this.mentionChips = const <MentionChip>[],
    this.onRemoveMention,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onAttachFiles;
  final VoidCallback onOpenAttachmentMenu;
  final ValueChanged<String>? onChanged;
  final FocusOnKeyEventCallback? onKeyEvent;
  final ValueChanged<ActivatedModel>? onModelChanged;
  final ValueChanged<String?>? onThinkingChanged;
  final ValueChanged<String>? onPermissionsChanged;
  final VoidCallback? onVoiceInput;
  final VoidCallback? onStop;
  final List<ActivatedModel> activatedModels;
  final String? selectedProvider;
  final String? selectedModel;
  final String? thinkingLevel;
  final bool sending;
  final String hint;
  final List<String> chips;
  final ValueChanged<String>? onRemoveChip;
  final List<MentionChip> mentionChips;
  final ValueChanged<MentionChip>? onRemoveMention;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  String _permissionMode = 'request_review';

  ActivatedModel? get _currentModel {
    for (final model in widget.activatedModels) {
      if (model.provider == widget.selectedProvider &&
          model.modelId == widget.selectedModel) {
        return model;
      }
    }
    return null;
  }

  void _openModelSheet() {
    if (widget.activatedModels.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No models are activated yet. Add one in Admin → Models.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    showModelSelectionSheet(
      context,
      activatedModels: widget.activatedModels,
      selectedProvider: widget.selectedProvider,
      selectedModel: widget.selectedModel,
      onModelChanged: (model) => widget.onModelChanged?.call(model),
    );
  }

  void _openThinkingSheet() {
    ThinkingEffortSheet.show(
      context,
      currentValue: widget.thinkingLevel,
      onChanged: (level) => widget.onThinkingChanged?.call(level),
    );
  }

  void _openPermissionsSheet() {
    if (widget.sending) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Permissions cannot be changed while the agent is running.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    PermissionsSheet.show(
      context,
      selectedMode: _permissionMode,
      onModeChanged: (mode) {
        setState(() => _permissionMode = mode);
        widget.onPermissionsChanged?.call(mode);
      },
    );
  }

  Widget _actionButton({
    required IconData icon,
    required String tooltip,
    VoidCallback? onTap,
    Color color = Colors.white70,
    double size = 20,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppShapes.iconButtonRadius),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, color: color, size: size),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = _currentModel;
    final modelLabel = current?.displayName ?? 'Model';
    final hasChips = widget.chips.isNotEmpty || widget.mentionChips.isNotEmpty;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasChips)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  for (final label in widget.chips) ...[
                    _chip(
                      icon: Icons.attach_file,
                      label: label,
                      onRemove: widget.onRemoveChip == null
                          ? null
                          : () => widget.onRemoveChip!(label),
                    ),
                    const SizedBox(width: 6),
                  ],
                  for (final chip in widget.mentionChips) ...[
                    _chip(
                      icon: chip.icon,
                      label: '@${chip.label}',
                      onRemove: widget.onRemoveMention == null
                          ? null
                          : () => widget.onRemoveMention!(chip),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
          Focus(
            onKeyEvent: widget.onKeyEvent,
            child: TextField(
              controller: widget.controller,
              focusNode: widget.focusNode,
              minLines: 1,
              maxLines: 5,
              style: const TextStyle(fontSize: 14, color: AppColors.textPrimary),
              textInputAction: TextInputAction.newline,
              onChanged: widget.onChanged,
              decoration: InputDecoration(
                hintText: widget.hint,
                hintStyle: const TextStyle(fontSize: 14, color: Colors.white38),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              ),
            ),
          ),
          const SizedBox(height: 6),
          // Action row
          Row(
            children: [
              _actionButton(
                icon: Icons.add,
                tooltip: 'Attach',
                onTap: widget.onOpenAttachmentMenu,
              ),
              const SizedBox(width: 2),
              Flexible(
                child: InkWell(
                  onTap: _openModelSheet,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.auto_awesome, color: Colors.white70, size: 16),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            modelLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: Colors.white70),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 2),
              _actionButton(
                icon: Icons.shield_outlined,
                tooltip: 'Permissions',
                onTap: _openPermissionsSheet,
                size: 18,
              ),
              if (widget.onThinkingChanged != null) ...[
                const SizedBox(width: 2),
                _actionButton(
                  icon: Icons.psychology_outlined,
                  tooltip: 'Thinking effort',
                  onTap: _openThinkingSheet,
                  size: 18,
                ),
              ],
              if (widget.onVoiceInput != null) ...[
                const SizedBox(width: 2),
                _actionButton(
                  icon: Icons.mic_none,
                  tooltip: 'Voice',
                  onTap: widget.onVoiceInput,
                  size: 18,
                ),
              ],
              const Spacer(),
              if (widget.sending)
                Tooltip(
                  message: 'Stop generating',
                  child: InkWell(
                    onTap: widget.onStop,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.stop_rounded, color: AppColors.error, size: 18),
                    ),
                  ),
                )
              else
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: widget.controller,
                  builder: (context, value, _) {
                    final canSend = value.text.trim().isNotEmpty;
                    return InkWell(
                      onTap: canSend ? widget.onSend : null,
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: canSend
                              ? AppColors.accentBlue
                              : AppColors.border,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.arrow_upward_rounded,
                          color: canSend ? Colors.white : AppColors.textMuted,
                          size: 18,
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip({
    required IconData icon,
    required String label,
    VoidCallback? onRemove,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.surfaceSelected,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: AppColors.textSecondary),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.textPrimary),
            ),
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 2),
            InkWell(
              onTap: onRemove,
              child: const Icon(Icons.close, size: 12, color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}
