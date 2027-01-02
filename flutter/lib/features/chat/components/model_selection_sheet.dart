import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';

import '../../../models/models.dart';
import '../../../theme/app_theme.dart';

/// Modal bottom sheet for selecting a model from configured providers.
class ModelSelectionSheet extends StatelessWidget {
  const ModelSelectionSheet({
    required this.activatedModels,
    required this.selectedProvider,
    required this.selectedModel,
    required this.onModelChanged,
    Key? key,
  }) : super(key: key);

  final List<ActivatedModel> activatedModels;
  final String? selectedProvider;
  final String? selectedModel;
  final ValueChanged<ActivatedModel> onModelChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final providerGroups = <String, List<ActivatedModel>>{};
    for (final model in activatedModels) {
      providerGroups.putIfAbsent(model.provider, () => []).add(model);
    }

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
          Container(
            margin: const EdgeInsets.fromLTRB(0, 10, 0, 4),
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: AppColors.textMuted.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Row(
              children: [
                const Icon(Icons.model_training, color: AppColors.accentBlue, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Select model',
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
          ),
          Divider(),
          // Model list
          Expanded(
            child: ListView.builder(
              itemCount: providerGroups.length,
              itemBuilder: (context, index) {
                final provider = providerGroups.keys.elementAt(index);
                final models = providerGroups[provider]!;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                      child: Row(
                        children: [
                          Icon(
                            _providerIcon(provider),
                            color: AppColors.accentBlue,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            provider.toUpperCase(),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: scheme.onSurfaceVariant,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ...models.map((model) {
                      final isSelected = selectedProvider == provider &&
                          selectedModel == model.modelId;
                      return ListTile(
                        contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                        title: Text(
                          model.modelId,
                          style: TextStyle(
                            fontSize: 14,
                            color: scheme.onSurface,
                            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          model.providerDisplayName,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: isSelected
                            ? const Icon(
                                Icons.check_circle,
                                color: AppColors.accentBlue,
                                size: 20,
                              )
                            : null,
                        onTap: () {
                          onModelChanged(model);
                          Navigator.of(context).pop();
                        },
                        selected: isSelected,
                        selectedTileColor: AppColors.accentBlue.withValues(alpha: 0.10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppShapes.buttonRadius),
                        ),
                      );
                    }).toList(),
                    const SizedBox(height: 16),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  IconData _providerIcon(String provider) => switch (provider.toLowerCase()) {
        'nvidia' => Icons.memory,
        'openai' => Icons.chat_bubble,
        'anthropic' => Icons.smart_toy,
        'google' => Icons.apps,
        'groq' => Icons.flash_on,
        'mistral' => Icons.auto_awesome,
        'deepseek' => Icons.explore,
        'xai' => Icons.star,
        'together' => Icons.people,
        'fireworks' => Icons.local_fire_department,
        'openrouter' => Icons.route,
        'cerebras' => Icons.memory,
        'cohere' => Icons.memory,
        'huggingface' => Icons.hourglass_empty,
        'perplexity' => Icons.search,
        'sambanova' => Icons.speed,
        'azure_openai' => Icons.cloud,
        'ollama' => Icons.calendar_today,
        'lmstudio' => Icons.laptop,
        'vllm' => Icons.videocam,
        _ => Icons.extension,
      };
}

/// Show the model selection sheet as a modal bottom sheet.
Future<void> showModelSelectionSheet(BuildContext context, {
  required List<ActivatedModel> activatedModels,
  required String? selectedProvider,
  required String? selectedModel,
  required ValueChanged<ActivatedModel> onModelChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
    ),
    builder: (_) => ModelSelectionSheet(
      activatedModels: activatedModels,
      selectedProvider: selectedProvider,
      selectedModel: selectedModel,
      onModelChanged: onModelChanged,
    ),
  );
}