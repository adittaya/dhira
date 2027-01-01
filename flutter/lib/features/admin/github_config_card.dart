import 'package:flutter/material.dart';

import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

typedef GitHubConfigSaver = Future<String?> Function({
  required String adminLogin,
  required String repository,
  required String email,
  required String token,
});

/// Admin form for configuring the private GitHub repository and dedicated
/// repository-admin account used by the Cloudflare control plane.
///
/// The token is write-only: it is sent once to the backend/control plane and is
/// never prefilled or displayed. The admin account can manage repository access
/// for deploy accounts but can never create, run or deploy Codespaces.
class GitHubConfigCard extends StatefulWidget {
  const GitHubConfigCard({
    required this.config,
    required this.loading,
    required this.onSave,
    required this.onClear,
    super.key,
  });

  final AdminGitHubConfig? config;
  final bool loading;
  final GitHubConfigSaver onSave;
  final Future<String?> Function() onClear;

  @override
  State<GitHubConfigCard> createState() => _GitHubConfigCardState();
}

class _GitHubConfigCardState extends State<GitHubConfigCard> {
  final TextEditingController _login = TextEditingController();
  final TextEditingController _repository = TextEditingController();
  final TextEditingController _email = TextEditingController();
  final TextEditingController _token = TextEditingController();

  bool _dirty = false;
  bool _saving = false;
  bool _clearing = false;
  bool _obscureToken = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _syncFromConfig();
  }

  @override
  void didUpdateWidget(covariant GitHubConfigCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dirty && !_saving && !_clearing && oldWidget.config != widget.config) {
      _syncFromConfig();
    }
  }

  @override
  void dispose() {
    _login.dispose();
    _repository.dispose();
    _email.dispose();
    _token.dispose();
    super.dispose();
  }

  void _syncFromConfig() {
    final config = widget.config;
    _login.text = config?.adminLogin ?? '';
    _repository.text = config?.repository ?? '';
    _email.text = config?.email ?? '';
    _token.clear();
  }

  void _markDirty(String _) {
    _dirty = true;
  }

  Future<void> _save() async {
    final login = _login.text.trim();
    final repository = _repository.text.trim();
    final email = _email.text.trim();
    final token = _token.text.trim();
    String? validation;
    if (login.isEmpty) {
      validation = 'Admin GitHub account is required';
    } else if (repository.isEmpty) {
      validation = 'Repository link is required';
    } else if (email.isEmpty || !email.contains('@') || !email.contains('.')) {
      validation = 'Enter a valid email address';
    } else if (token.isEmpty && widget.config?.tokenConfigured != true) {
      validation = 'A GitHub access token is required';
    }
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(
      adminLogin: login,
      repository: repository,
      email: email,
      token: token,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = error;
      if (error == null) {
        _dirty = false;
        _syncFromConfig();
      }
    });
  }

  Future<void> _clear() async {
    final confirmed = await confirmDialog(
      context,
      title: 'Clear admin GitHub config?',
      message:
          'Remove the stored repository-admin account and token? Deploy accounts will fall back to the environment repository configuration.',
      confirmLabel: 'Clear',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _clearing = true;
      _error = null;
    });
    final error = await widget.onClear();
    if (!mounted) return;
    setState(() {
      _clearing = false;
      _error = error;
      if (error == null) {
        _dirty = false;
        _syncFromConfig();
      }
    });
  }

  Widget _metadataRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          '$label: $value',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final busy = _saving || _clearing;
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.source_outlined, color: AppColors.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('GitHub repository access',
                          style: theme.textTheme.titleMedium),
                      const SizedBox(height: 2),
                      Text(
                        config?.sourceLabel ??
                            (widget.loading ? 'Loading…' : 'Unavailable'),
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (config != null)
                  StatusChip(
                    label: config.isConfigured ? 'Configured' : 'Env fallback',
                    tone: config.isConfigured
                        ? StatusTone.success
                        : StatusTone.warning,
                  ),
              ],
            ),
            if (config != null) ...[
              const SizedBox(height: 10),
              if (config.repository.isNotEmpty)
                _metadataRow('Repository', config.repository),
              if (config.adminLogin != null)
                _metadataRow('Admin account', config.adminLogin!),
              if (config.email != null) _metadataRow('Email', config.email!),
              _metadataRow(
                'Private / admin permission',
                '${config.repositoryPrivate == true ? 'yes' : 'no'} / '
                '${config.hasAdminPermission ? 'yes' : 'no'}',
              ),
              _metadataRow(
                'Token stored',
                config.tokenConfigured ? 'yes (write-only)' : 'no',
              ),
              _metadataRow(
                'Deploy account tokens',
                '${config.deployAccountsConfigured}',
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.warning_amber_rounded,
                      size: 18, color: AppColors.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'The admin GitHub account is used only to manage repository access. '
                      'It can never create, run, or deploy Codespaces; deploy accounts need '
                      'their own separate GITHUB_TOKEN_N secret.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('github-admin-login'),
              controller: _login,
              enabled: !busy,
              onChanged: _markDirty,
              decoration: const InputDecoration(
                labelText: 'Admin GitHub account',
                hintText: 'GitHub username with repository admin permission',
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('github-repository'),
              controller: _repository,
              enabled: !busy,
              onChanged: _markDirty,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Repository link',
                hintText: 'https://github.com/owner/private-repo',
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('github-email'),
              controller: _email,
              enabled: !busy,
              onChanged: _markDirty,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Email',
                hintText: 'Repository admin contact email',
              ),
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('github-token'),
              controller: _token,
              enabled: !busy,
              onChanged: _markDirty,
              obscureText: _obscureToken,
              decoration: InputDecoration(
                labelText: 'GitHub token (write-only)',
                hintText: widget.config?.tokenConfigured == true
                    ? 'Stored token present — leave blank to keep it'
                    : 'PAT with admin permission on the private repository',
                suffixIcon: IconButton(
                  tooltip: _obscureToken ? 'Show token' : 'Hide token',
                  onPressed: busy
                      ? null
                      : () => setState(() => _obscureToken = !_obscureToken),
                  icon: Icon(
                    _obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                ),
              ),
              autocorrect: false,
              enableSuggestions: false,
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: busy ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_outlined, size: 18),
                  label: const Text('Save GitHub config'),
                ),
                if (config?.isConfigured == true)
                  OutlinedButton.icon(
                    onPressed: busy ? null : _clear,
                    icon: _clearing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Clear admin config'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
