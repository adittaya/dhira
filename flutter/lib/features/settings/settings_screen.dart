import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/app_config.dart';
import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.app;
    return SecondaryPageScaffold(
      title: 'Settings',
      maxWidth: 880,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
        _ProfileCard(state: state),
        const SizedBox(height: 16),
        const SectionTitle('Appearance'),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(spacing: 10, children: [
                  ChoiceChip(
                    label: const Text('System'),
                    showCheckmark: false,
                    selected: state.themeMode == ThemeMode.system,
                    onSelected: (_) => _setAppearance(state, 'system'),
                  ),
                  ChoiceChip(
                    label: const Text('Light'),
                    showCheckmark: false,
                    selected: state.themeMode == ThemeMode.light,
                    onSelected: (_) => _setAppearance(state, 'light'),
                  ),
                  ChoiceChip(
                    label: const Text('Dark'),
                    showCheckmark: false,
                    selected: state.themeMode == ThemeMode.dark,
                    onSelected: (_) => _setAppearance(state, 'dark'),
                  ),
                ]),
                const SizedBox(height: 8),
                Text(
                  'Preference is saved to your profile. The interface currently uses the dark charcoal theme.',
                  style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        SectionTitle(
          'Workspaces',
          action: TextButton.icon(
            onPressed: () => _createWorkspace(context, state),
            icon: const Icon(Icons.add),
            label: const Text('New'),
          ),
        ),
        const SizedBox(height: 8),
        ...state.workspaces.map((workspace) => Card(
              child: ListTile(
                leading: const Icon(Icons.workspaces_outlined, color: AppColors.accent),
                title: Text(workspace.name),
                subtitle: Text(workspace.slug),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (state.workspace?.id == workspace.id)
                      const StatusChip(label: 'active', tone: StatusTone.success)
                    else
                      TextButton(
                        onPressed: () => state.selectWorkspace(workspace),
                        child: const Text('Switch'),
                      ),
                    IconButton(
                      tooltip: 'Rename workspace',
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      onPressed: () => _renameWorkspace(context, state, workspace),
                    ),
                  ],
                ),
              ),
            )),
        const SizedBox(height: 16),
        const SectionTitle('Organisations'),
        const SizedBox(height: 8),
        ...state.organisations.map((org) => Card(
              child: ListTile(
                leading: const Icon(Icons.business_outlined),
                title: Text(org.name),
                subtitle: Text(org.id),
              ),
            )),
        TextButton.icon(
          onPressed: () => _createOrganisation(context, state),
          icon: const Icon(Icons.add_business_outlined),
          label: const Text('New organisation'),
        ),
        const SizedBox(height: 16),
        const SectionTitle('Connection'),
        const SizedBox(height: 8),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('API base URL'),
                subtitle: SelectableText(AppConfig.apiBaseUrl, style: const TextStyle(fontSize: 12)),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('Credential handling'),
                subtitle: const Text(
                  'All provider secrets stay server-side. The client holds only an in-memory access token.',
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.publish_outlined),
                title: const Text('Publishing'),
                subtitle: const Text('Publish/unpublish changes internal status only; no destination is configured.'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _ApiKeysSection(state: state),
        const SizedBox(height: 24),
        Center(
          child: TextButton.icon(
            onPressed: state.signOut,
            icon: const Icon(Icons.logout),
            label: const Text('Sign out'),
          ),
        ),
        ],
      ),
    );
  }

  Future<void> _setAppearance(dynamic state, String value) async {
    try {
      await (state as dynamic).setAppearance(value);
    } on ApiException catch (_) {
      // Appearance still changes locally; profile sync can retry later.
    }
  }

  Future<void> _createWorkspace(BuildContext context, dynamic state) async {
    final name = TextEditingController();
    final slug = TextEditingController();
    final organisations = (state.organisations as List<Organisation>);
    String? organisationId = organisations.isNotEmpty ? organisations.first.id : null;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('New workspace'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
              const SizedBox(height: 10),
              TextField(controller: slug, decoration: const InputDecoration(labelText: 'Slug')),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: organisationId,
                decoration: const InputDecoration(labelText: 'Organisation'),
                items: organisations
                    .map((org) => DropdownMenuItem<String>(value: org.id, child: Text(org.name)))
                    .toList(),
                onChanged: (value) => setDialogState(() => organisationId = value),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (saved != true || organisationId == null) return;
    try {
      await (state as dynamic).createWorkspace(
        organisationId: organisationId,
        name: name.text.trim(),
        slug: slug.text.trim(),
      );
    } on ApiException catch (exc) {
      if (context.mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _renameWorkspace(BuildContext context, dynamic state, Workspace workspace) async {
    final name = TextEditingController(text: workspace.name);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Workspace settings'),
        content: TextField(controller: name, decoration: const InputDecoration(labelText: 'Workspace name')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Save')),
        ],
      ),
    );
    if (saved != true || name.text.trim().isEmpty) return;
    try {
      await (state as dynamic).renameWorkspace(workspace.id, name.text.trim());
      if (context.mounted) showAppSnackBar(context, 'Workspace renamed.');
    } on ApiException catch (exc) {
      if (context.mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _createOrganisation(BuildContext context, dynamic state) async {
    final name = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('New organisation'),
        content: TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Create')),
        ],
      ),
    );
    if (saved != true || name.text.trim().isEmpty) return;
    try {
      await (state as dynamic).createOrganisation(name.text.trim());
    } on ApiException catch (exc) {
      if (context.mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({required this.state});

  final dynamic state;

  @override
  Widget build(BuildContext context) {
    final Profile? profile = state.profile as Profile?;
    final rawName = (profile?.displayName ?? '').trim();
    final initial = rawName.isNotEmpty ? rawName[0].toUpperCase() : 'U';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            CircleAvatar(
              radius: 28,
              backgroundColor: AppColors.accent,
              child: Text(
                initial,
                style: const TextStyle(color: AppColors.canvas, fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(rawName.isNotEmpty ? rawName : 'Your profile',
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(profile?.id ?? '',
                      style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Edit display name',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () async {
                final displayName = TextEditingController(text: rawName);
                final saved = await showDialog<bool>(
                  context: context,
                  builder: (dialogContext) => AlertDialog(
                    title: const Text('Display name'),
                    content: TextField(
                      controller: displayName,
                      decoration: const InputDecoration(labelText: 'Name'),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.of(dialogContext).pop(false),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        child: const Text('Save'),
                      ),
                    ],
                  ),
                );
                final nextName = displayName.text.trim();
                displayName.dispose();
                if (saved == true && context.mounted) {
                  try {
                    await (state as dynamic).updateProfile(displayName: nextName);
                  } on ApiException catch (exc) {
                    if (context.mounted) showAppSnackBar(context, exc.message, isError: true);
                  }
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ApiKeysSection extends StatefulWidget {
  const _ApiKeysSection({required this.state});

  final dynamic state;

  @override
  State<_ApiKeysSection> createState() => _ApiKeysSectionState();
}

class _ApiKeysSectionState extends State<_ApiKeysSection> {
  List<ApiKey> _keys = <ApiKey>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await widget.state.api.get('/api/v1/api-keys') as List<dynamic>;
      _keys = rows.whereType<Map<String, dynamic>>().map(ApiKey.fromJson).toList();
    } on ApiException catch (exc) {
      _error = exc.message;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final name = TextEditingController();
    final days = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('New API key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 10),
            TextField(
              controller: days,
              decoration: const InputDecoration(
                labelText: 'Expires in days (optional)',
                helperText: 'Leave empty for no expiry.',
              ),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (confirmed != true || name.text.trim().isEmpty) return;
    final body = <String, dynamic>{'name': name.text.trim()};
    final daysValue = int.tryParse(days.text.trim());
    if (daysValue != null && daysValue > 0) body['expires_in_days'] = daysValue;
    try {
      final json =
          await widget.state.api.post('/api/v1/api-keys', body: body) as Map<String, dynamic>;
      if (mounted) await _showKeyOnce(ApiKey.fromJson(json));
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _showKeyOnce(ApiKey key) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Copy your API key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This is the only time the full key is shown. It is stored hashed on the server and cannot be recovered.',
            ),
            const SizedBox(height: 12),
            SelectableText(
              key.key ?? '',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: key.key ?? ''));
              if (mounted) showAppSnackBar(context, 'API key copied to clipboard.');
            },
            icon: const Icon(Icons.copy),
            label: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _revoke(ApiKey key) async {
    try {
      await widget.state.api.delete('/api/v1/api-keys/${key.id}');
      if (mounted) showAppSnackBar(context, 'API key revoked.');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          'API Keys',
          action: TextButton.icon(
            onPressed: _create,
            icon: const Icon(Icons.add),
            label: const Text('New'),
          ),
        ),
        const SizedBox(height: 8),
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_error != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(_error!),
            ),
          )
        else if (_keys.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(
                'No API keys yet. Create one to call the API with an X-API-Key header — ideal for automation and scripted testing.',
                style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ),
          )
        else
          ..._keys.map(_keyCard),
      ],
    );
  }

  Widget _keyCard(ApiKey key) {
    final used = key.lastUsedAt == null ? 'never used' : 'used ${_fmt(key.lastUsedAt!)}';
    final expiry = key.expiresAt == null ? '' : ' · expires ${_fmt(key.expiresAt!)}';
    return Card(
      child: ListTile(
        leading: Icon(
          key.revoked ? Icons.key_off_outlined : Icons.vpn_key_outlined,
          color: key.revoked ? null : AppColors.accent,
        ),
        title: Text(key.name),
        subtitle: Text(
          '${key.keyPrefix}… · ${key.revoked ? 'revoked' : used}$expiry',
          style: const TextStyle(fontSize: 12),
        ),
        trailing: key.revoked
            ? null
            : IconButton(
                tooltip: 'Revoke',
                icon: const Icon(Icons.delete_outline, size: 20),
                onPressed: () => _revoke(key),
              ),
      ),
    );
  }

  String _fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}
