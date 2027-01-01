import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// Full-screen descriptor builder for a workspace-owned custom connector.
/// Credential values are deliberately absent: users enter them only when they
/// connect the connector, and this form never stores a secret.
class CustomConnectorScreen extends StatefulWidget {
  const CustomConnectorScreen({this.existing, super.key});

  final CustomConnector? existing;

  @override
  State<CustomConnectorScreen> createState() => _CustomConnectorScreenState();
}

class _KnowledgeForm {
  _KnowledgeForm({this.name = 'usage', this.description = '', this.content = ''}) {
    nameController = TextEditingController(text: name);
    descriptionController = TextEditingController(text: description);
    contentController = TextEditingController(text: content);
  }

  String name;
  String description;
  String content;
  late final TextEditingController nameController;
  late final TextEditingController descriptionController;
  late final TextEditingController contentController;

  void dispose() {
    nameController.dispose();
    descriptionController.dispose();
    contentController.dispose();
  }
}

class _CustomConnectorScreenState extends State<CustomConnectorScreen> {
  static const List<String> _authMethods = <String>[
    'Bearer token',
    'API key in a custom header',
    'API key in a query parameter',
    'Basic auth (username & password)',
    'Advanced',
    'OAuth 2.0',
  ];

  final _name = TextEditingController();
  final _shortDescription = TextEditingController();
  final _description = TextEditingController();
  final _logoUrl = TextEditingController();
  final _documentationUrl = TextEditingController();
  final _credentialLabel = TextEditingController(text: 'API Key');
  final _baseUrl = TextEditingController();
  final _testPath = TextEditingController();
  final List<_KnowledgeForm> _knowledge = <_KnowledgeForm>[];

  late String _category;
  late String _authMethod;
  String _testMethod = 'GET';
  bool _detailsOpen = true;
  bool _authOpen = false;
  bool _dataOpen = false;
  bool _knowledgeOpen = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _name.text = existing?.name ?? '';
    _shortDescription.text = existing?.shortDescription ?? '';
    _description.text = existing?.description ?? '';
    _logoUrl.text = existing?.logoUrl ?? '';
    _documentationUrl.text = existing?.documentationUrl ?? '';
    _credentialLabel.text = existing?.credentialLabel ?? 'API Key';
    _baseUrl.text = existing?.baseUrl ?? '';
    _testPath.text = existing?.testPath ?? '';
    _category = existing?.category ?? 'Productivity';
    _authMethod = existing?.authMethod ?? 'Bearer token';
    _testMethod = existing?.testMethod ?? 'GET';
    _knowledge.addAll(
      (existing?.knowledge ?? const <Map<String, dynamic>>[]).map(
        (row) => _KnowledgeForm(
          name: row['name']?.toString() ?? 'usage',
          description: row['description']?.toString() ?? '',
          content: row['content']?.toString() ?? '',
        ),
      ),
    );
  }

  @override
  void dispose() {
    for (final file in _knowledge) {
      file.dispose();
    }
    _name.dispose();
    _shortDescription.dispose();
    _description.dispose();
    _logoUrl.dispose();
    _documentationUrl.dispose();
    _credentialLabel.dispose();
    _baseUrl.dispose();
    _testPath.dispose();
    super.dispose();
  }

  InputDecoration _input(String hint, {String? helper}) => InputDecoration(
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        hintStyle: const TextStyle(color: Color(0xFF8A8A8A), fontSize: 14),
        helperStyle: const TextStyle(color: Color(0xFF8A8A8A), fontSize: 11),
        filled: true,
        fillColor: const Color(0xFF1A1A1A),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF333333)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF333333)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFF2F7DFF)),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      );

  Widget _field(String label, TextEditingController controller, String hint,
          {String? helper, int maxLines = 1}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: controller,
              maxLines: maxLines,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: _input(hint, helper: helper),
            ),
          ],
        ),
      );

  Widget _dropdown(String label, String value, List<String> options, ValueChanged<String> onChanged) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: value,
              onChanged: (choice) => choice == null ? null : onChanged(choice),
              icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white70),
              decoration: _input(''),
              style: const TextStyle(color: Colors.white, fontSize: 14),
              items: options
                  .map((option) => DropdownMenuItem<String>(value: option, child: Text(option)))
                  .toList(),
            ),
          ],
        ),
      );

  Widget _accordion({
    required String title,
    required bool expanded,
    required bool complete,
    String? subtitle,
    required VoidCallback onTap,
    required List<Widget> children,
  }) =>
      Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: const Color(0xFF1A1A1A),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF2E2E2E)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                child: Row(
                  children: [
                    Icon(
                      complete ? Icons.check_circle : Icons.circle_outlined,
                      size: 19,
                      color: complete ? const Color(0xFF22C55E) : Colors.white54,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                          if (subtitle != null)
                            Text(
                              subtitle,
                              style: const TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
                            ),
                        ],
                      ),
                    ),
                    Icon(
                      expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_right,
                      color: Colors.white70,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded)
              Container(
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0xFF2E2E2E)))),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
              ),
          ],
        ),
      );

  Widget _preview() => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF111111),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFF333333)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'What requests to this API will look like',
              style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12),
            ),
            const SizedBox(height: 10),
            SelectableText(
              '$_testMethod ${_baseUrl.text.isEmpty ? 'https://api.example.com/...' : _baseUrl.text}${_testPath.text}\n'
              'Authorization: ${_credentialLabel.text.isEmpty ? 'API Key' : _credentialLabel.text} <value>',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFFD4D4D4)),
            ),
          ],
        ),
      );

  Widget _knowledgeCard(_KnowledgeForm file, int index) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF222222),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF333333)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(() {
                  file.dispose();
                  _knowledge.removeAt(index);
                }),
                child: const Text('Remove', style: TextStyle(color: Color(0xFFFF6B6B))),
              ),
            ),
            _field('Name', file.nameController, 'usage'),
            _field(
              'Description',
              file.descriptionController,
              'Use when building features that read or write data',
              helper: 'Tells the agent when to read this file.',
            ),
            _field(
              'Content',
              file.contentController,
              'How to call the API through the connector gateway: endpoints, headers and pitfalls.',
              maxLines: 5,
            ),
          ],
        ),
      );

  Future<void> _pickLogo() async {
    final controller = TextEditingController(text: _logoUrl.text);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF222222),
        title: const Text('Upload logo', style: TextStyle(color: Colors.white)),
        content: TextField(
          controller: controller,
          style: const TextStyle(color: Colors.white),
          decoration: _input('https://example.com/logo.png'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Use link'),
          ),
        ],
      ),
    );
    if (saved == true) setState(() => _logoUrl.text = controller.text.trim());
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      showAppSnackBar(context, 'Enter a display name first.', isError: true);
      return;
    }
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _saving = true);
    final body = <String, dynamic>{
      'name': name,
      'short_description': _shortDescription.text.trim(),
      'description': _description.text.trim(),
      'category': _category,
      'logo_url': _logoUrl.text.trim(),
      'documentation_url': _documentationUrl.text.trim(),
      'auth_method': _authMethod,
      'credential_label': _credentialLabel.text.trim().isEmpty
          ? 'API Key'
          : _credentialLabel.text.trim(),
      'base_url': _baseUrl.text.trim(),
      'test_method': _testMethod,
      'test_path': _testPath.text.trim(),
      'knowledge': _knowledge
          .map(
            (file) => <String, dynamic>{
              'name': file.nameController.text.trim(),
              'description': file.descriptionController.text.trim(),
              'content': file.contentController.text.trim(),
            },
          )
          .toList(),
      'enabled': true,
    };
    try {
      final existing = widget.existing;
      if (existing == null) {
        await context.app.api.post(
          '/api/v1/workspaces/${workspace.id}/custom-connectors',
          body: body,
        );
      } else {
        await context.app.api.patch('/api/v1/custom-connectors/${existing.id}', body: body);
      }
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF0A0A0A),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0A0A0A),
          title: const Text('Connectors / Custom connector'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
                  children: [
                    const Text(
                      'Create custom connector',
                      style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Describe a service’s API so people in this workspace can connect to it like any other app connector. '
                      'No credentials go in this form. Whoever connects enters their own.',
                      style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 13, height: 1.45),
                    ),
                    const SizedBox(height: 22),
                    _accordion(
                      title: 'Details',
                      expanded: _detailsOpen,
                      complete: _name.text.trim().isNotEmpty,
                      onTap: () => setState(() => _detailsOpen = !_detailsOpen),
                      children: [
                        _field('Display name', _name, 'Acme'),
                        _field(
                          'Short description',
                          _shortDescription,
                          'Project management boards',
                          helper: 'A few words shown under the name in the connector list.',
                        ),
                        _field(
                          'Description',
                          _description,
                          'What this connector does and when to use it.',
                          helper: "A longer explanation shown on the connector's page.",
                          maxLines: 4,
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('Logo (optional)',
                                style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _pickLogo,
                              icon: const Icon(Icons.upload),
                              label: Text(_logoUrl.text.isEmpty ? 'Upload logo' : 'Change logo link'),
                            ),
                            const Text(
                              'Upload a PNG, JPEG, or WebP link. Square images work best.',
                              style: TextStyle(color: Color(0xFF8A8A8A), fontSize: 11),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        _dropdown('Category', _category, <String>[
                          'Productivity',
                          'Data',
                          'Engineering',
                          'Collaboration',
                          'Communication',
                        ], (value) => setState(() => _category = value)),
                        _field(
                          'Documentation URL (optional)',
                          _documentationUrl,
                          'https://developer.example.com',
                        ),
                      ],
                    ),
                    _accordion(
                      title: 'Authentication',
                      expanded: _authOpen,
                      complete: _baseUrl.text.trim().isNotEmpty,
                      onTap: () => setState(() => _authOpen = !_authOpen),
                      children: [
                        const Text(
                          'How users authenticate when connecting. Credential values are entered by users, never stored here.',
                          style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12, height: 1.4),
                        ),
                        const SizedBox(height: 16),
                        _dropdown('Method', _authMethod, _authMethods,
                            (value) => setState(() => _authMethod = value)),
                        _field(
                          'Credential label',
                          _credentialLabel,
                          'API Key',
                          helper: 'The name people see when asked to enter this value.',
                        ),
                        _preview(),
                        _field(
                          'API base URL',
                          _baseUrl,
                          'https://api.acme.com',
                          helper: 'Every request to this service starts with this address.',
                        ),
                        const Text(
                          'Test request',
                          style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Sent when someone connects, to check their credentials work. Use a simple endpoint that fails '
                          'without valid credentials, like one that returns the current account.',
                          style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12, height: 1.4),
                        ),
                        const SizedBox(height: 12),
                        _dropdown('Method', _testMethod, const <String>['GET', 'POST', 'PUT', 'PATCH'],
                            (value) => setState(() => _testMethod = value)),
                        _field('Path', _testPath, '/v1/me'),
                      ],
                    ),
                    _accordion(
                      title: 'Data',
                      expanded: _dataOpen,
                      complete: true,
                      subtitle: 'Shared team data',
                      onTap: () => setState(() => _dataOpen = !_dataOpen),
                      children: const [
                        Text(
                          'Connected records from this connector are available to this workspace only. '
                          'No additional configuration is needed.',
                          style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12, height: 1.4),
                        ),
                      ],
                    ),
                    _accordion(
                      title: 'Agent knowledge',
                      expanded: _knowledgeOpen || _knowledge.isNotEmpty,
                      complete: _knowledge.isNotEmpty,
                      onTap: () => setState(() => _knowledgeOpen = !_knowledgeOpen),
                      children: [
                        const Text(
                          'Optional. Teach DHIRA how to use this API when it builds apps. Include relative endpoint '
                          'paths, request and response examples, and API-specific details. Never include credentials or '
                          'authentication headers.',
                          style: TextStyle(color: Color(0xFFA1A1AA), fontSize: 12, height: 1.4),
                        ),
                        const SizedBox(height: 20),
                        ..._knowledge.asMap().entries.map((entry) => _knowledgeCard(entry.value, entry.key)),
                        OutlinedButton.icon(
                          onPressed: () => setState(() => _knowledge.add(_KnowledgeForm())),
                          icon: const Icon(Icons.add),
                          label: const Text('Add knowledge file'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              Container(
                decoration: const BoxDecoration(
                  color: Color(0xFF141416),
                  border: Border(top: BorderSide(color: Color(0xFF333333))),
                ),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: Text(_saving ? 'Creating…' : widget.existing == null ? 'Create' : 'Save'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}
