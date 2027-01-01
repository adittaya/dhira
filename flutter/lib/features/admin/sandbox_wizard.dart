import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';

/// Guided sandbox creation: name + Google account → paste MCP links →
/// automatic tool scan → confirmation card. The sandbox is created as a draft
/// at step one and discarded if the owner cancels before confirming.
class SandboxWizard extends StatefulWidget {
  const SandboxWizard({
    required this.onCreate,
    required this.onScan,
    required this.onConfirm,
    required this.onDiscard,
    super.key,
  });

  final Future<Sandbox> Function(String name, String email) onCreate;
  final Future<SandboxConnectResult> Function(
    String key,
    String provider,
    String endpoint,
    String? authToken,
  ) onScan;
  final Future<Sandbox> Function(String key) onConfirm;
  final Future<void> Function(String key) onDiscard;

  @override
  State<SandboxWizard> createState() => _SandboxWizardState();
}

class _SandboxWizardState extends State<SandboxWizard> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _email = TextEditingController();
  final TextEditingController _colabLink = TextEditingController();
  final TextEditingController _driveLink = TextEditingController();
  final TextEditingController _colabToken = TextEditingController();
  final TextEditingController _driveToken = TextEditingController();
  final Map<String, List<ManagedMcpTool>> _tools = <String, List<ManagedMcpTool>>{};

  int _step = 0;
  bool _busy = false;
  String? _error;
  Sandbox? _sandbox;

  static const List<String> _providers = <String>['google_colab', 'google_drive'];
  static const Map<String, String> _labels = <String, String>{
    'google_colab': 'MCP for Google Colab',
    'google_drive': 'that account MCP for Google Drive',
  };
  static const Map<String, String> _examples = <String, String>{
    'google_colab': 'https://agentmesh-aoq.pages.dev/ritam-gaming/Collab/MCP',
    'google_drive': 'https://agentmesh-aoq.pages.dev/ritam-gaming/Drive/MCP',
  };

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _colabLink.dispose();
    _driveLink.dispose();
    _colabToken.dispose();
    _driveToken.dispose();
    super.dispose();
  }

  String _message(Object error) =>
      error is ApiException ? error.message : error.toString();

  Future<void> _create() async {
    final name = _name.text.trim();
    final email = _email.text.trim().toLowerCase();
    if (name.isEmpty || !email.contains('@') || email.startsWith('@')) {
      setState(() => _error = 'Enter a sandbox name and a valid Gmail address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final created = await widget.onCreate(name, email);
      if (!mounted) return;
      setState(() {
        _sandbox = created;
        _step = 1;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _message(error);
      });
    }
  }

  Future<void> _scan() async {
    final sandbox = _sandbox;
    if (sandbox == null) return;
    final links = <String, String>{
      'google_colab': _colabLink.text.trim(),
      'google_drive': _driveLink.text.trim(),
    };
    if (links.values.every((link) => link.isEmpty)) {
      setState(() => _error = 'Paste at least one sandbox MCP link.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _tools.clear();
    });
    try {
      for (final provider in _providers) {
        final endpoint = links[provider] ?? '';
        if (endpoint.isEmpty) continue;
        final rawToken = provider == 'google_colab'
            ? _colabToken.text.trim()
            : _driveToken.text.trim();
        final result = await widget.onScan(
          sandbox.id,
          provider,
          endpoint,
          rawToken.isEmpty ? null : rawToken,
        );
        if (result.authRequired) {
          throw ApiException(
            result.error ?? 'This MCP link requires authorization.',
          );
        }
        _tools[provider] = result.tools;
      }
      if (!mounted) return;
      setState(() {
        _step = 2;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _message(error);
      });
    }
  }

  Future<void> _confirm() async {
    final sandbox = _sandbox;
    if (sandbox == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final created = await widget.onConfirm(sandbox.id);
      if (!mounted) return;
      setState(() => _sandbox = null);
      Navigator.of(context).pop<Sandbox>(created);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _message(error);
      });
    }
  }

  Future<void> _cancel() async {
    final sandbox = _sandbox;
    setState(() => _sandbox = null);
    if (sandbox != null) {
      try {
        await widget.onDiscard(sandbox.id);
      } catch (_) {
        // A draft left behind is harmless; the admin list can still remove it.
      }
    }
    if (mounted) Navigator.of(context).pop(null);
  }

  Widget _linkField({
    required String provider,
    required TextEditingController controller,
    required TextEditingController token,
  }) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(_labels[provider] ?? provider,
              style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          TextField(
            controller: controller,
            decoration: InputDecoration(
              labelText: 'MCP link',
              hintText: _examples[provider],
              border: const OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
          ),
          const SizedBox(height: 6),
          TextField(
            controller: token,
            decoration: const InputDecoration(
              labelText: 'Access token (optional)',
              border: OutlineInputBorder(),
            ),
            obscureText: true,
          ),
          const SizedBox(height: 14),
        ],
      );

  Widget _detailsStep() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            decoration: const InputDecoration(
              labelText: 'Sandbox name',
              hintText: 'Sandbox 1',
              border: OutlineInputBorder(),
            ),
            autofocus: true,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _email,
            decoration: const InputDecoration(
              labelText: 'Gmail address',
              hintText: 'sandbox@gmail.com',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.emailAddress,
          ),
          const SizedBox(height: 8),
          const Text(
            'Name the sandbox and give it the Google account that backs its '
            'Colab and Drive MCPs.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      );

  Widget _linksStep() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _linkField(
            provider: 'google_colab',
            controller: _colabLink,
            token: _colabToken,
          ),
          _linkField(
            provider: 'google_drive',
            controller: _driveLink,
            token: _driveToken,
          ),
          const Text(
            'Links are probed immediately. All published tools are scanned '
            'before the confirmation card appears.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      );

  Widget _confirmCard(String provider) {
    final tools = _tools[provider] ?? <ManagedMcpTool>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_labels[provider] ?? provider,
                style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 6),
            Text('${tools.length} tools scanned',
                style: Theme.of(context).textTheme.bodySmall),
            ...tools.map(
              (tool) => ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                leading: const Icon(Icons.terminal, size: 16),
                title: Text(tool.name, style: const TextStyle(fontSize: 13)),
                subtitle: tool.description.isEmpty
                    ? null
                    : Text(
                        tool.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
            ),
            if (tools.isEmpty)
              const Text('No tools scanned', style: TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _confirmStep() {
    final sandbox = _sandbox!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(sandbox.name, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(sandbox.email, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ),
        ..._providers.map(_confirmCard),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) _cancel();
        },
        child: AlertDialog(
          title: Text(switch (_step) {
            0 => 'Name your sandbox',
            1 => 'Sandbox MCP links',
            _ => 'Confirm sandbox',
          }),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Step ${_step + 1} of 3',
                      style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 12),
                  switch (_step) {
                    0 => _detailsStep(),
                    1 => _linksStep(),
                    _ => _confirmStep(),
                  },
                  if (_busy) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(minHeight: 3),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!,
                        style: const TextStyle(
                            color: AppColors.danger, fontSize: 12)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy ? null : _cancel,
              child: const Text('Cancel'),
            ),
            if (_step == 2)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _step = 1;
                          _error = null;
                        }),
                child: const Text('Back'),
              ),
            FilledButton(
              onPressed: _busy
                  ? null
                  : (switch (_step) {
                      0 => _create,
                      1 => _scan,
                      _ => _confirm,
                    }),
              child: Text(switch (_step) {
                0 => 'Next',
                1 => 'Scan tools',
                _ => 'Confirm & create',
              }),
            ),
          ],
        ),
      );
}
