import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';
import '../../widgets/entity_cards.dart';
import '../../widgets/motion.dart';

class AgentsScreen extends StatefulWidget {
  const AgentsScreen({super.key});

  @override
  State<AgentsScreen> createState() => _AgentsScreenState();
}

class _AgentsScreenState extends State<AgentsScreen> {
  final _search = TextEditingController();
  List<Agent> _agents = <Agent>[];
  List<AgentTemplate> _templates = <AgentTemplate>[];
  String _scope = 'all';
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _loading = true);
    try {
      final rows = await context.app.api.get(
        '/api/v1/workspaces/${workspace.id}/agents',
        query: <String, String>{'scope': _scope, 'search': _search.text.trim()},
      ) as List<dynamic>;
      final templates = await context.app.api.get('/api/v1/agent-templates') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _agents = rows.whereType<Map<String, dynamic>>().map(Agent.fromJson).toList();
        _templates = templates.whereType<Map<String, dynamic>>().map(AgentTemplate.fromJson).toList();
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _open(Agent agent, {bool refreshOnClose = true}) async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
      builder: (_) => AgentEditorScreen(agentId: agent.id),
    ));
    if (changed == true && refreshOnClose && mounted) _load();
  }

  Future<void> _createFromTemplate(AgentTemplate? template) async {
    final nameController = TextEditingController(
      text: template == null ? '' : '${template.name} agent',
    );
    final descriptionController = TextEditingController(text: template?.description ?? '');
    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(template == null ? 'Blank agent' : 'Use ${template.name} template'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: nameController, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 12),
            TextField(
              controller: descriptionController,
              decoration: const InputDecoration(labelText: 'Description'),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(<String, String>{
              'name': nameController.text.trim(),
              'description': descriptionController.text.trim(),
            }),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (result == null || result['name'] == null || result['name']!.isEmpty) return;
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final created = await context.app.api.post(
        '/api/v1/workspaces/${workspace.id}/agents',
        body: <String, dynamic>{
          'name': result['name'],
          'description': result['description'] ?? '',
          if (template != null) 'template': template.key,
        },
      );
      await _load();
      if (mounted) {
        await _open(Agent.fromJson(created as Map<String, dynamic>), refreshOnClose: false);
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  decoration: const InputDecoration(
                    hintText: 'Search agents…',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onSubmitted: (_) => _load(),
                ),
              ),
              const SizedBox(width: 10),
              DropdownButton<String>(
                value: _scope,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All agents')),
                  DropdownMenuItem(value: 'mine', child: Text('Mine')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _scope = value);
                  _load();
                },
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: () => _showTemplatePicker(),
                icon: const Icon(Icons.add),
                label: const Text('New agent'),
              ),
            ],
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(_error!, style: const TextStyle(color: AppColors.danger)),
          ),
        Expanded(
          child: _loading
              ? const LoadingView()
              : _agents.isEmpty
                  ? EmptyState(
                      icon: Icons.smart_toy_outlined,
                      title: 'No agents yet',
                      message: 'Start from a template or build a blank agent.',
                      actionLabel: 'Create agent',
                      onAction: () => _showTemplatePicker(),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: GridView.builder(
                        padding: const EdgeInsets.all(16),
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 460,
                          mainAxisExtent: 156,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                        ),
                        itemCount: _agents.length,
                        itemBuilder: (context, index) => SmoothReveal(
                          delay: Duration(milliseconds: (index * 25).clamp(0, 150)),
                          child: AgentCard(
                            agent: _agents[index],
                            onOpen: () => _open(_agents[index]),
                          ),
                        ),
                      ),
                    ),
        ),
      ],
    );
  }

  Future<void> _showTemplatePicker() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.add_box_outlined, color: AppColors.accent),
              title: const Text('Blank agent'),
              subtitle: const Text('Write your own instructions'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _createFromTemplate(null);
              },
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: _templates
                    .map((template) => ListTile(
                          leading: const Icon(Icons.auto_awesome, color: AppColors.accent),
                          title: Text(template.name),
                          subtitle: Text(template.description, maxLines: 2),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _createFromTemplate(template);
                          },
                        ))
                    .toList(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AgentEditorScreen extends StatefulWidget {
  const AgentEditorScreen({required this.agentId, super.key});

  final String agentId;

  @override
  State<AgentEditorScreen> createState() => _AgentEditorScreenState();
}

class _AgentEditorScreenState extends State<AgentEditorScreen> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _instructions = TextEditingController();
  final _playground = TextEditingController();

  Agent? _agent;
  List<AgentVersion> _versions = <AgentVersion>[];
  List<ToolPermission> _permissions = <ToolPermission>[];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _playgroundOutput;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _instructions.dispose();
    _playground.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final detail = await context.app.api.get('/api/v1/agents/${widget.agentId}') as Map<String, dynamic>;
      final agent = Agent.fromJson(detail);
      final versions = await context.app.api.get('/api/v1/agents/${widget.agentId}/versions') as List<dynamic>;
      final permissions = await context.app.api
          .get('/api/v1/agents/${widget.agentId}/tool-permissions') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _agent = agent;
        _name.text = agent.name;
        _description.text = agent.description;
        _instructions.text = agent.instructions;
        _versions = versions.whereType<Map<String, dynamic>>().map(AgentVersion.fromJson).toList();
        _permissions = permissions.whereType<Map<String, dynamic>>().map(ToolPermission.fromJson).toList();
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (_agent == null) return;
    setState(() => _saving = true);
    try {
      final body = <String, dynamic>{
        'name': _name.text.trim(),
        'description': _description.text.trim(),
        'instructions': _instructions.text,
      };
      final result = await context.app.api.patch('/api/v1/agents/${widget.agentId}', body: body);
      _agent = Agent.fromJson(result as Map<String, dynamic>);
      await _load();
      if (mounted) showAppSnackBar(context, 'Agent saved');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _togglePublish() async {
    final agent = _agent;
    if (agent == null) return;
    try {
      final result = await context.app.api.post(
        '/api/v1/agents/${widget.agentId}/${agent.published ? 'unpublish' : 'publish'}',
      );
      setState(() => _agent = Agent.fromJson(result as Map<String, dynamic>));
      showAppSnackBar(context, agent.published ? 'Unpublished' : 'Status set to published');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _setPermission(ToolPermission tool, bool allowed) async {
    try {
      final result = await context.app.api.put(
        '/api/v1/agents/${widget.agentId}/tool-permissions/${Uri.encodeComponent(tool.toolRef)}',
        body: <String, dynamic>{
          'allowed': allowed,
          'approval_mode': tool.requiresApproval ? 'always' : 'never',
        },
      );
      final updated = ToolPermission.fromJson(result as Map<String, dynamic>);
      setState(() {
        final index = _permissions.indexWhere((item) => item.toolRef == tool.toolRef);
        if (index >= 0) _permissions[index] = updated;
      });
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _runPlayground() async {
    if (_playground.text.trim().isEmpty) return;
    setState(() => _playgroundOutput = null);
    try {
      final result = await context.app.api.post(
        '/api/v1/agents/${widget.agentId}/playground-runs',
        body: <String, dynamic>{'message': _playground.text.trim()},
      );
      if (mounted) setState(() => _playgroundOutput = _formatPlayground(result));
    } on ApiException catch (exc) {
      if (mounted) setState(() => _playgroundOutput = exc.message);
    }
  }

  String _formatPlayground(dynamic data) {
    if (data is! Map) return data.toString();
    final output = data['output'] ?? data['content'] ?? data;
    return output.toString();
  }

  void _startChat() {
    context.app.requestNewChat(agentId: widget.agentId);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final agent = _agent;
    return Scaffold(
      appBar: AppBar(
        title: Text(agent?.name ?? 'Agent'),
        actions: [
          if (agent != null)
            TextButton.icon(
              onPressed: _togglePublish,
              icon: Icon(agent.published ? Icons.unpublished : Icons.publish),
              label: Text(agent.published ? 'Unpublish' : 'Publish'),
            ),
        ],
      ),
      floatingActionButton: agent == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _startChat,
              icon: const Icon(Icons.chat),
              label: const Text('Chat'),
            ),
      body: _loading
          ? const LoadingView()
          : agent == null
              ? ErrorView(message: _error ?? 'Agent not found', onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(spacing: 8, children: [
                              StatusChip(label: agent.visibility),
                              StatusChip(label: agent.status),
                              if (agent.published) const StatusChip(label: 'published', tone: StatusTone.success),
                            ]),
                            const SizedBox(height: 16),
                            TextField(
                              controller: _name,
                              decoration: const InputDecoration(labelText: 'Name'),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _description,
                              decoration: const InputDecoration(labelText: 'Description'),
                              maxLines: 2,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _instructions,
                              decoration: const InputDecoration(
                                labelText: 'Instructions',
                                alignLabelWithHint: true,
                              ),
                              minLines: 6,
                              maxLines: 20,
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: _saving ? null : _save,
                              icon: const Icon(Icons.save_outlined),
                              label: Text(_saving ? 'Saving…' : 'Save new version'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    SectionTitle(
                      'Versions',
                      action: Text('${_versions.length}', style: Theme.of(context).textTheme.bodySmall),
                    ),
                    const SizedBox(height: 8),
                    ..._versions.map((version) => Card(
                          child: ListTile(
                            leading: CircleAvatar(
                              child: Text('${version.version}'),
                            ),
                            title: Text('Version ${version.version}'),
                            subtitle: Text(version.instructions,
                                maxLines: 1, overflow: TextOverflow.ellipsis),
                            trailing: Text(
                              version.checksum.length > 8
                                  ? version.checksum.substring(0, 8)
                                  : version.checksum,
                              style: const TextStyle(fontSize: 10, color: AppColors.quiet),
                            ),
                          ),
                        )),
                    const SizedBox(height: 20),
                    const SectionTitle('Tool permissions'),
                    const SizedBox(height: 8),
                    Card(
                      child: Column(
                        children: _permissions.isEmpty
                            ? const [ListTile(title: Text('No tools available'))]
                            : _permissions.map((tool) => SwitchListTile(
                                title: Text(tool.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: Text('${tool.source}${tool.requiresApproval ? ' · approval required' : ''}'),
                                value: tool.allowed,
                                onChanged: (value) => _setPermission(tool, value),
                              )).toList(),
                      ),
                    ),
                    const SizedBox(height: 20),
                    const SectionTitle('Playground'),
                    const SizedBox(height: 8),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            TextField(
                              controller: _playground,
                              decoration: const InputDecoration(hintText: 'Try a message without a chat…'),
                              maxLines: 3,
                            ),
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: _runPlayground,
                              icon: const Icon(Icons.play_arrow),
                              label: const Text('Run'),
                            ),
                            if (_playgroundOutput != null) ...[
                              const SizedBox(height: 12),
                              SelectableText(_playgroundOutput!),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
