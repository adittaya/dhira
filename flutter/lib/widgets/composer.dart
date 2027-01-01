import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../features/chat/mentions/mention_models.dart';
import '../models/models.dart';
import 'model_thinking_controls.dart';
import 'send_stop_button.dart';

class Composer extends StatelessWidget {
  const Composer({
    required this.controller,
    required this.onSend,
    required this.onAddContext,
    this.onAttachFiles,
    this.onOpenArtifacts,
    this.focusNode,
    this.onChanged,
    this.onKeyEvent,
    this.sending = false,
    this.canStop = false,
    this.onStop,
    this.hint = 'Ask anything…',
    this.chips = const <String>[],
    this.onRemoveChip,
    this.mentionChips = const <MentionChip>[],
    this.onRemoveMention,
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
  final VoidCallback onAddContext;
  final VoidCallback? onAttachFiles;
  final VoidCallback? onOpenArtifacts;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final FocusOnKeyEventCallback? onKeyEvent;
  final bool sending;
  final bool canStop;
  final VoidCallback? onStop;
  final String hint;
  final List<String> chips;
  final ValueChanged<String>? onRemoveChip;
  final List<MentionChip> mentionChips;
  final ValueChanged<MentionChip>? onRemoveMention;
  final List<ActivatedModel> activatedModels;
  final String? selectedProvider;
  final String? selectedModel;
  final ValueChanged<ActivatedModel>? onModelChanged;
  final String? thinkingLevel;
  final ValueChanged<String?>? onThinkingChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      color: scheme.surface,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (chips.isNotEmpty)
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: chips.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final chip = chips[index];
                    return Chip(
                      label: Text(chip, overflow: TextOverflow.ellipsis),
                      deleteIcon: const Icon(Icons.close, size: 15),
                      shape: StadiumBorder(side: BorderSide.none),
                      onDeleted: onRemoveChip == null ? null : () => onRemoveChip!(chip),
                    );
                  },
                ),
              ),
            if (chips.isNotEmpty || mentionChips.isNotEmpty) const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedSize(
                    duration: (MediaQuery.maybeOf(context)?.disableAnimations ?? false)
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    alignment: Alignment.bottomCenter,
                    child: mentionChips.isNotEmpty
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(4, 2, 4, 6),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                for (final chip in mentionChips)
                                  Chip(
                                    avatar: Icon(chip.icon, size: 14, color: chip.accent(context)),
                                    label: Text('@${chip.label}', overflow: TextOverflow.ellipsis),
                                    labelStyle: TextStyle(fontSize: 12, color: scheme.onSurface),
                                    backgroundColor: scheme.surface,
                                    deleteIcon: const Icon(Icons.close, size: 14),
                                    shape: StadiumBorder(side: BorderSide.none),
                                    visualDensity: VisualDensity.compact,
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    onDeleted: onRemoveMention == null
                                        ? null
                                        : () => onRemoveMention!(chip),
                                  ),
                              ],
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  Focus(
                    canRequestFocus: false,
                    onKeyEvent: onKeyEvent,
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: controller,
                      builder: (context, value, _) {
                        final hasText = value.text.trim().isNotEmpty;
                        return TextField(
                          controller: controller,
                          focusNode: focusNode,
                          onChanged: onChanged,
                          minLines: 2,
                          maxLines: 6,
                          textInputAction: TextInputAction.newline,
                          decoration: InputDecoration(
                            hintText: hint,
                            prefixIcon: (onAttachFiles != null || onOpenArtifacts != null)
                                ? PopupMenuButton<String>(
                                    tooltip: 'Add context or files',
                                    icon: const Icon(Icons.add),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    onSelected: (action) {
                                      if (action == 'attach') {
                                        onAttachFiles?.call();
                                      } else if (action == 'context') {
                                        onAddContext();
                                      } else if (action == 'artifacts') {
                                        onOpenArtifacts?.call();
                                      }
                                    },
                                    itemBuilder: (context) => [
                                      if (onAttachFiles != null)
                                        const PopupMenuItem<String>(
                                          value: 'attach',
                                          child: Row(
                                            children: [
                                              Icon(Icons.attach_file, size: 18),
                                              SizedBox(width: 10),
                                              Text('Attach files'),
                                            ],
                                          ),
                                        ),
                                      const PopupMenuItem<String>(
                                        value: 'context',
                                        child: Row(
                                          children: [
                                            Icon(Icons.library_books_outlined, size: 18),
                                            SizedBox(width: 10),
                                            Text('Knowledge context'),
                                          ],
                                        ),
                                      ),
                                      if (onOpenArtifacts != null)
                                        const PopupMenuItem<String>(
                                          value: 'artifacts',
                                          child: Row(
                                            children: [
                                              Icon(Icons.auto_awesome_motion, size: 18),
                                              SizedBox(width: 10),
                                              Text('Artifacts'),
                                            ],
                                          ),
                                        ),
                                    ],
                                  )
                                : IconButton(
                                    tooltip: 'Add context',
                                    onPressed: onAddContext,
                                    icon: const Icon(Icons.add),
                                  ),
                            suffixIcon: Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: SendStopButton(
                                onSend: onSend,
                                enabled: hasText,
                                sending: sending,
                                canStop: canStop,
                                onStop: onStop,
                                size: 38,
                              ),
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                          ),
                        );
                      },
                    ),
                  ),
                  if (onModelChanged != null || onThinkingChanged != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 2),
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
                            ),
                          ],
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
}
