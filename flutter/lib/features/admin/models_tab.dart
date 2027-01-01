import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class ModelChoice {
  const ModelChoice({
    required this.provider,
    required this.providerLabel,
    required this.modelId,
    required this.label,
    required this.current,
  });

  final String provider;
  final String providerLabel;
  final String modelId;
  final String label;
  final bool current;
}

List<ModelChoice> selectableModelChoices(ModelManagement data) {
  final choices = <ModelChoice>[];
  for (final provider in data.providers) {
    if (!provider.enabled) continue;
    for (final model in provider.models) {
      if (model.isUnavailable) continue;
      choices.add(ModelChoice(
        provider: provider.provider,
        providerLabel: provider.displayName,
        modelId: model.modelId,
        label: model.displayName,
        current: provider.provider == data.defaultProvider &&
            model.modelId == data.defaultModel,
      ));
    }
  }
  choices.sort((a, b) {
    if (a.current != b.current) return a.current ? -1 : 1;
    final providerOrder = a.providerLabel.compareTo(b.providerLabel);
    if (providerOrder != 0) return providerOrder;
    return a.modelId.compareTo(b.modelId);
  });
  return choices;
}

String _choiceKey(String provider, String model) => '$provider\n$model';

/// Owner controls for the backend model registry. Provider keys are write-only:
/// this screen never receives a stored value and never renders one after save.
class ModelsTab extends StatefulWidget {
  const ModelsTab({
    required this.data,
    required this.loading,
    required this.onRefresh,
    super.key,
  });

  final ModelManagement? data;
  final bool loading;
  final Future<void> Function() onRefresh;

  @override
  State<ModelsTab> createState() => _ModelsTabState();
}

class _ModelsTabState extends State<ModelsTab> {
  final Set<String> _expanded = <String>{};
  String? _busy;

  static final RegExp _slug = RegExp(r'^[a-z0-9][a-z0-9_-]{0,47}$');
  static const Duration _modelRequestTimeout = Duration(seconds: 90);

  Future<void> _mutate(Future<void> Function() action, String message) async {
    setState(() => _busy = message);
    try {
      await action();
      await widget.onRefresh();
      if (mounted) showAppSnackBar(context, message);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _reselectModel() async {
    setState(() => _busy = 'Rescanning model catalogs…');
    try {
      final raw = await context.app.api.post(
        '/api/v1/admin/models/rescan',
        body: <String, dynamic>{},
        timeout: _modelRequestTimeout,
      );
      final response = raw is Map<String, dynamic> ? raw : <String, dynamic>{};
      final refreshed = ModelManagement.fromJson(response);
      final errors = <String>[];
      for (final item in (response['rescan_errors'] as List<dynamic>? ?? const <dynamic>[])) {
        if (item is Map<String, dynamic>) {
          errors.add("${item['provider']}: ${item['message']}");
        } else {
          errors.add(item.toString());
        }
      }
      if (!mounted) return;
      final choice = await _pickModel(refreshed, errors);
      if (mounted) await widget.onRefresh();
      if (choice == null || !mounted) return;

      setState(() => _busy = 'Setting ${choice.modelId} as active…');
      await _setDefaultDirect(choice.provider, choice.modelId);
      await widget.onRefresh();
      if (mounted) {
        showAppSnackBar(
          context,
          'Active model set to ${choice.providerLabel} · ${choice.modelId}',
        );
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<ModelChoice?> _pickModel(
    ModelManagement data,
    List<String> errors,
  ) async {
    final choices = selectableModelChoices(data);
    if (choices.isEmpty) {
      if (mounted) {
        showAppSnackBar(
          context,
          'No selectable models yet. Configure and scan a provider first.',
          isError: true,
        );
      }
      return null;
    }

    var selectedKey = _choiceKey(choices.first.provider, choices.first.modelId);
    for (final choice in choices) {
      if (choice.current) {
        selectedKey = _choiceKey(choice.provider, choice.modelId);
        break;
      }
    }
    final search = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final query = search.text.trim().toLowerCase();
          final visible = choices.where((choice) {
            if (query.isEmpty) return true;
            return choice.label.toLowerCase().contains(query) ||
                choice.modelId.toLowerCase().contains(query) ||
                choice.providerLabel.toLowerCase().contains(query) ||
                choice.provider.toLowerCase().contains(query);
          }).toList();
          return AlertDialog(
            title: const Text('Reselect active model'),
            content: SizedBox(
              width: 520,
              height: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: search,
                    decoration: const InputDecoration(
                      labelText: 'Search provider or model',
                      prefixIcon: Icon(Icons.search, size: 18),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  if (errors.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Theme.of(dialogContext).colorScheme.errorContainer,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${errors.length} provider scan(s) could not be refreshed. '
                        'The latest available catalog is shown.',
                        style: TextStyle(
                          color: Theme.of(dialogContext).colorScheme.error,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                  if (!choices.any((choice) => choice.current)) ...[
                    const SizedBox(height: 8),
                    Text(
                      'The current selection is unavailable or disabled. Choose a new model.',
                      style: TextStyle(
                        color: Theme.of(dialogContext).colorScheme.error,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Expanded(
                    child: visible.isEmpty
                        ? const Center(child: Text('No models match this search.'))
                        : RadioGroup<String>(
                            groupValue: selectedKey,
                            onChanged: (value) => setDialogState(() {
                              selectedKey = value ?? selectedKey;
                            }),
                            child: ListView.builder(
                              itemCount: visible.length,
                              itemBuilder: (_, index) {
                                final choice = visible[index];
                                final key = _choiceKey(choice.provider, choice.modelId);
                                return RadioListTile<String>(
                                  dense: true,
                                  value: key,
                                  secondary: choice.current
                                      ? const Icon(Icons.star, size: 18, color: AppColors.accent)
                                      : const Icon(Icons.smart_toy_outlined, size: 18),
                                  title: Text(choice.label, overflow: TextOverflow.ellipsis),
                                  subtitle: Text(
                                    '${choice.providerLabel} · ${choice.modelId}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(null),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(selectedKey),
                child: const Text('Use model'),
              ),
            ],
          );
        },
      ),
    );
    search.dispose();
    if (result == null) return null;
    for (final choice in choices) {
      if (_choiceKey(choice.provider, choice.modelId) == result) {
        return choice;
      }
    }
    return null;
  }

  Future<void> _setDefaultDirect(String provider, String model) async {
    await context.app.api.post(
      '/api/v1/admin/models/default',
      body: <String, dynamic>{'provider': provider, 'model': model},
    );
  }

  Future<Map<String, dynamic>?> _providerForm(ModelProvider? provider) async {
    final key = TextEditingController(text: provider?.provider ?? '');
    final displayName = TextEditingController(
      text: provider != null && !provider.builtin ? provider.displayName : '',
    );
    final url = TextEditingController(text: provider?.baseUrl ?? '');
    final apiKey = TextEditingController();
    final builtin = provider?.builtin ?? false;
    var protocol = provider?.protocol ?? 'openai';
    var enabled = provider?.enabled ?? true;
    var clearKey = false;
    var error = '';

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(provider == null ? 'Add custom model provider' : 'Configure ${provider.displayName}'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (provider == null)
                    TextField(
                      controller: key,
                      decoration: const InputDecoration(
                        labelText: 'Provider key',
                        hintText: 'my-provider',
                        helperText: 'Lowercase letters, numbers, - or _',
                        border: OutlineInputBorder(),
                      ),
                      autofocus: true,
                    )
                  else
                    InputDecorator(
                      decoration: const InputDecoration(labelText: 'Provider key'),
                      child: Text(provider.provider),
                    ),
                  if (!builtin) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: displayName,
                      decoration: const InputDecoration(
                        labelText: 'Display name',
                        hintText: 'AgentMesh',
                        helperText: 'Friendly label shown in model selectors',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: url,
                    decoration: InputDecoration(
                      labelText: 'Base URL',
                      hintText: provider?.provider == 'azure_openai'
                          ? 'https://YOUR_RESOURCE.openai.azure.com/openai/deployments'
                          : 'https://api.example.com/v1',
                      helperText: builtin
                          ? 'Preset endpoint; local hosts need MCP_EGRESS_ALLOWLIST'
                          : 'OpenAI-compatible, Anthropic Messages or Gemini endpoint',
                      border: const OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                  ),
                  const SizedBox(height: 12),
                  if (!builtin)
                    DropdownButtonFormField<String>(
                      initialValue: protocol,
                      decoration: const InputDecoration(
                        labelText: 'Protocol',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'openai', child: Text('OpenAI-compatible')),
                        DropdownMenuItem(value: 'anthropic', child: Text('Anthropic Messages')),
                        DropdownMenuItem(value: 'gemini', child: Text('Google Gemini')),
                      ],
                      onChanged: (value) => setDialogState(() => protocol = value ?? 'openai'),
                    ),
                  if (builtin) ...[
                    const SizedBox(height: 10),
                    Text('Protocol: $protocol',
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: apiKey,
                    decoration: const InputDecoration(
                      labelText: 'API key (write-only)',
                      helperText: 'Leave blank to keep the existing key. Never stored in the app.',
                      border: OutlineInputBorder(),
                    ),
                    obscureText: true,
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Clear stored key'),
                    value: clearKey,
                    onChanged: provider == null || provider.credentialSource == 'none'
                        ? null
                        : (value) => setDialogState(() => clearKey = value ?? false),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Enable provider'),
                    value: enabled,
                    onChanged: (value) => setDialogState(() => enabled = value ?? false),
                  ),
                  if (error.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(null),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final slug = key.text.trim();
                if (!_slug.hasMatch(slug)) {
                  setDialogState(() => error = 'Use a lowercase provider key (max 48 characters).');
                  return;
                }
                if (url.text.trim().isEmpty) {
                  setDialogState(() => error = 'A base URL is required.');
                  return;
                }
                Navigator.of(dialogContext).pop(<String, dynamic>{
                  'key': slug,
                  'display_name': displayName.text.trim(),
                  'base_url': url.text.trim(),
                  'api_key': apiKey.text.trim(),
                  'clear_key': clearKey,
                  'protocol': protocol,
                  'enabled': enabled,
                });
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    key.dispose();
    displayName.dispose();
    url.dispose();
    apiKey.dispose();
    return result;
  }

  Future<void> _saveProvider([ModelProvider? provider]) async {
    final form = await _providerForm(provider);
    if (form == null) return;
    final slug = form['key'] as String;
    final body = <String, dynamic>{
      'base_url': form['base_url'],
      'enabled': form['enabled'],
      if ((provider == null || !provider.builtin) &&
          (form['display_name'] as String).isNotEmpty)
        'display_name': form['display_name'],
      if ((form['api_key'] as String).isNotEmpty) 'api_key': form['api_key'],
      if (form['clear_key'] == true) 'clear_api_key': true,
      if (provider == null || !provider.builtin) 'protocol': form['protocol'],
    };
    await _mutate(
      () => context.app.api.put(
        '/api/v1/admin/models/providers/${Uri.encodeComponent(slug)}',
        body: body,
        timeout: _modelRequestTimeout,
      ),
      '${provider == null ? 'Added' : 'Saved'} $slug · models will scan automatically',
    );
  }

  Future<void> _toggleProvider(ModelProvider provider) => _mutate(
        () => context.app.api.put(
          '/api/v1/admin/models/providers/${Uri.encodeComponent(provider.provider)}',
          body: <String, dynamic>{'enabled': !provider.enabled},
        ),
        provider.enabled ? '${provider.displayName} disabled' : '${provider.displayName} enabled',
      );

  Future<void> _scan(ModelProvider provider) => _mutate(
        () => context.app.api.post(
          '/api/v1/admin/models/providers/${Uri.encodeComponent(provider.provider)}/discover',
          body: <String, dynamic>{},
          timeout: _modelRequestTimeout,
        ),
        '${provider.displayName} model list refreshed',
      );

  Future<void> _deleteProvider(ModelProvider provider) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Remove ${provider.displayName}?',
      message: 'Its catalog entries and stored key will be removed from the backend.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed) return;
    await _mutate(
      () => context.app.api.delete(
        '/api/v1/admin/models/providers/${Uri.encodeComponent(provider.provider)}',
      ),
      '${provider.displayName} removed',
    );
  }

  Future<void> _test(ModelProvider provider, String model) async {
    setState(() => _busy = 'Testing $model');
    try {
      final json = await context.app.api.post(
        '/api/v1/admin/models/providers/${Uri.encodeComponent(provider.provider)}/test',
        query: <String, String>{'model': model},
        body: <String, dynamic>{},
        timeout: _modelRequestTimeout,
      );
      final result = ModelTestResult.fromJson(json as Map<String, dynamic>);
      if (!mounted) return;
      showAppSnackBar(
        context,
        result.ok
            ? 'OK · ${result.latencyMs} ms${result.contentPreview.isEmpty ? '' : ' · ${result.contentPreview}'}'
            : result.error ?? 'Model test failed',
        isError: !result.ok,
      );
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<String?> _manualModelForm(ModelProvider provider) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Add a model to ${provider.displayName}'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Model ID',
            helperText: 'Only needed when automatic discovery is unavailable.',
            border: OutlineInputBorder(),
          ),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(null),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (value.isNotEmpty) Navigator.of(dialogContext).pop(value);
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<void> _addModel(ModelProvider provider) async {
    final modelId = await _manualModelForm(provider);
    if (modelId == null) return;
    await _mutate(
      () => context.app.api.post(
        '/api/v1/admin/models/providers/${Uri.encodeComponent(provider.provider)}/models',
        body: <String, dynamic>{'model_id': modelId},
      ),
      '$modelId added',
    );
  }

  Future<void> _toggleModel(ModelProvider provider, ModelEntry model) => _mutate(
        () => context.app.api.patch(
          '/api/v1/admin/models/models/${Uri.encodeComponent(model.id)}',
          body: <String, dynamic>{'enabled': !model.enabled},
        ),
        model.enabled ? '${model.modelId} deactivated' : '${model.modelId} activated for chat',
      );

  Future<void> _setDefault(ModelProvider provider, ModelEntry model) async {
    if (model.isUnavailable) {
      showAppSnackBar(context, 'Refresh the model list before selecting an unavailable model.',
          isError: true);
      return;
    }
    await _mutate(
      () => _setDefaultDirect(provider.provider, model.modelId),
      'Default set to ${provider.displayName} · ${model.modelId}',
    );
  }

  Future<void> _deleteModel(ModelEntry model) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Remove ${model.modelId}?',
      message: 'This removes the manual fallback entry from the catalog.',
      confirmLabel: 'Remove',
      destructive: true,
    );
    if (!confirmed) return;
    await _mutate(
      () => context.app.api.delete(
        '/api/v1/admin/models/models/${Uri.encodeComponent(model.id)}',
      ),
      '${model.modelId} removed',
    );
  }

  Widget _action(IconData icon, String tooltip, VoidCallback onPressed,
          {Color? color, bool enabled = true}) =>
      IconButton(
        icon: Icon(icon, size: 18, color: color),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
        onPressed: enabled ? onPressed : null,
      );

  Widget _alertCard(ModelAlert alert) => Card(
        color: alert.level == 'error'
            ? Theme.of(context).colorScheme.errorContainer
            : Theme.of(context).colorScheme.secondaryContainer,
        child: ListTile(
          leading: Icon(
            alert.level == 'error' ? Icons.error_outline : Icons.warning_amber_outlined,
            color: alert.level == 'error'
                ? Theme.of(context).colorScheme.error
                : AppColors.accent,
          ),
          title: Text(alert.model.isEmpty ? alert.provider : '${alert.provider} · ${alert.model}'),
          subtitle: Text(alert.message),
        ),
      );

  Widget _modelRow(ModelProvider provider, ModelEntry model) {
    final selected = widget.data?.defaultProvider == provider.provider &&
        widget.data?.defaultModel == model.modelId;
    return ListTile(
      dense: true,
      leading: Icon(
        selected ? Icons.star : Icons.star_border,
        size: 18,
        color: selected ? AppColors.accent : AppColors.quiet,
      ),
      title: Row(
        children: [
          Expanded(child: Text(model.displayName, overflow: TextOverflow.ellipsis)),
          if (model.isUnavailable)
            const StatusChip(label: 'Unavailable', tone: StatusTone.danger),
        ],
      ),
      subtitle: Text(
        '${model.modelId} · ${model.source}${model.contextWindow > 0 ? ' · ${model.contextWindow} ctx' : ''}',
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _action(
            Icons.play_arrow,
            'Test ${model.modelId}',
            () => _test(provider, model.modelId),
          ),
          _action(
            Icons.star_border,
            'Use as default',
            () => _setDefault(provider, model),
            color: selected ? AppColors.accent : null,
            enabled: !selected && !model.isUnavailable,
          ),
          if (model.source == 'manual')
            _action(Icons.delete_outline, 'Remove manual model', () => _deleteModel(model)),
          Tooltip(
            message: model.enabled ? 'Activated for chat' : 'Activate for chat',
            child: Switch(
              value: model.enabled,
              onChanged: (_) => _toggleModel(provider, model),
            ),
          ),
        ],
      ),
    );
  }

  Widget _providerCard(ModelProvider provider) {
    final expanded = _expanded.contains(provider.provider);
    final defaultHere = provider.models.where((model) => model.isDefault).length;
    final unavailable = provider.models.where((model) => model.isUnavailable).length;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: Icon(
              provider.builtin ? Icons.cloud_outlined : Icons.account_tree_outlined,
              color: AppColors.accent,
            ),
            title: Row(
              children: [
                Expanded(child: Text(provider.displayName)),
                StatusChip(
                  label: provider.enabled ? 'Enabled' : 'Disabled',
                  tone: provider.enabled ? StatusTone.success : StatusTone.neutral,
                ),
              ],
            ),
            subtitle: Text(
              '${provider.protocol} · ${provider.credentialLabel} · '
              '${provider.enabledModelCount}/${provider.modelCount} activated · ${provider.scanLabel}',
            ),
            onTap: () => setState(() {
              if (expanded) {
                _expanded.remove(provider.provider);
              } else {
                _expanded.add(provider.provider);
              }
            }),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () => _saveProvider(provider),
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Configure'),
                ),
                TextButton.icon(
                  onPressed: () => _scan(provider),
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('Scan models'),
                ),
                TextButton.icon(
                  onPressed: provider.defaultModel.isEmpty
                      ? null
                      : () => _test(provider, provider.defaultModel),
                  icon: const Icon(Icons.network_check, size: 16),
                  label: const Text('Test'),
                ),
                TextButton.icon(
                  onPressed: () => _toggleProvider(provider),
                  icon: Icon(provider.enabled ? Icons.block : Icons.play_arrow, size: 16),
                  label: Text(provider.enabled ? 'Disable' : 'Enable'),
                ),
                if (!provider.builtin)
                  TextButton.icon(
                    onPressed: () => _deleteProvider(provider),
                    icon: const Icon(Icons.delete_outline, size: 16),
                    label: const Text('Remove'),
                  ),
              ],
            ),
          ),
          if (expanded) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(provider.description.isEmpty
                      ? 'Automatic model discovery uses the provider /models endpoint.'
                      : provider.description),
                  const SizedBox(height: 4),
                  Text(
                    '${provider.baseUrl.isEmpty ? 'No base URL configured' : provider.baseUrl} · '
                    '$defaultHere selected · $unavailable unavailable',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (provider.lastDiscoveryError.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Last scan error: ${provider.lastDiscoveryError}',
                        style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
            if (provider.models.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: Text('No models found yet. Run “Scan models”.')),
              )
            else
              Column(
                children: [
                  for (var index = 0; index < provider.models.length; index++) ...[
                    _modelRow(provider, provider.models[index]),
                    if (index < provider.models.length - 1) const Divider(height: 1),
                  ],
                ],
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => _addModel(provider),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add model ID manually'),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    if (data == null) {
      return Center(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.loading ? Icons.hourglass_top : Icons.cloud_off_outlined,
                    size: 40, color: AppColors.quiet),
                const SizedBox(height: 10),
                Text(widget.loading
                    ? 'Loading model registry…'
                    : 'Model registry is unavailable.'),
                if (!widget.loading) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: () async => widget.onRefresh(),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }
    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: widget.onRefresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              SectionTitle(
                'Models',
                action: FilledButton.icon(
                  onPressed: () => _saveProvider(),
                  icon: const Icon(Icons.add),
                  label: const Text('Add provider'),
                ),
              ),
              const SizedBox(height: 6),
              Card(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.auto_awesome, color: AppColors.accent),
                      title: const Text('Active model'),
                      subtitle: Text(
                        'Default: ${data.defaultProvider ?? 'none'} · ${data.defaultModel ?? 'none'}'
                        ' · ${data.providers.fold<int>(0, (sum, p) => sum + p.enabledModelCount)} activated for chat',
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.tonalIcon(
                          onPressed: _busy == null ? _reselectModel : null,
                          icon: const Icon(Icons.refresh, size: 16),
                          label: const Text('Rescan & select'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (data.alerts.isNotEmpty) ...[
                const SizedBox(height: 10),
                ...data.alerts.map(_alertCard),
              ],
              const SizedBox(height: 14),
              const SectionTitle('Model providers'),
              const SizedBox(height: 8),
              ...data.providers.map(_providerCard),
              const SizedBox(height: 12),
              const Text(
                'Enable a provider, expand it, then switch on only the models you want in '
                'chat. Pick from one provider, several providers, or a mix — the chat '
                'composer lists only these activated models. Disabling the current '
                'default is blocked until you choose another default. API keys are '
                'encrypted backend-side and are never returned to this app.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        if (_busy != null)
          const Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: LinearProgressIndicator(minHeight: 3),
          ),
      ],
    );
  }
}
