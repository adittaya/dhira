import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';

class SkillsScreen extends StatefulWidget {
  const SkillsScreen({super.key});

  @override
  State<SkillsScreen> createState() => _SkillsScreenState();
}

class _SkillsScreenState extends State<SkillsScreen> {
  final _search = TextEditingController();
  List<Skill> _skills = <Skill>[];
  bool _loading = true;
  String? _error;
  String _categoryFilter = '';
  String _sourceFilter = '';
  bool _mineOnly = false;
  String? _busyId;

  /// Application-level skill categories (the Skills Library taxonomy).
  static const Map<String, String> _categoryLabels = <String, String>{
    'content_creation': 'Content Creation',
    'video_production': 'Video Production',
    'image_generation': 'Image Generation',
    'audio_voice': 'Audio and Voice',
    'research_analysis': 'Research and Analysis',
    'marketing_seo': 'Marketing and SEO',
    'data_analytics': 'Data Analytics',
    'document_creation': 'Document Creation',
    'business_operations': 'Business Operations',
    'design_creative': 'Design and Creative Direction',
    'file_management': 'File Management',
    'general_productivity': 'General Productivity',
  };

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
        '/api/v1/workspaces/${workspace.id}/skills',
        query: <String, String>{
          if (_search.text.trim().isNotEmpty) 'search': _search.text.trim(),
          if (_categoryFilter.isNotEmpty) 'category': _categoryFilter,
          if (_sourceFilter.isNotEmpty) 'source': _sourceFilter,
          if (_mineOnly) 'filter': 'mine',
        },
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _skills = rows.whereType<Map<String, dynamic>>().map(Skill.fromJson).toList();
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleStatus(Skill skill) async {
    final next = skill.status == 'active' ? 'draft' : 'active';
    setState(() => _busyId = skill.id);
    try {
      await context.app.api.patch('/api/v1/skills/${skill.id}',
          body: <String, dynamic>{'status': next});
      await _load();
        if (mounted) showAppSnackBar(context, next == 'active' ? 'Skill enabled.' : 'Skill disabled.');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _create() async {
    final name = TextEditingController();
    final description = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('New skill'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 12),
            TextField(
              controller: description,
              decoration: const InputDecoration(labelText: 'Description'),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Create')),
        ],
      ),
    );
    if (result != true || name.text.trim().isEmpty) return;
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final created = await context.app.api.post(
        '/api/v1/workspaces/${workspace.id}/skills',
        body: <String, dynamic>{
          'name': name.text.trim(),
          'description': description.text.trim(),
        },
      );
      final skill = Skill.fromJson(created as Map<String, dynamic>);
      await _load();
      if (mounted) {
        await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
          builder: (_) => SkillEditorScreen(skillId: skill.id),
        ));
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
                  decoration: const InputDecoration(hintText: 'Search skills…', prefixIcon: Icon(Icons.search)),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _load(),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: _create,
                icon: const Icon(Icons.add),
                label: const Text('New skill'),
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Row(
            children: [
              _chip('All', _sourceFilter.isEmpty && !_mineOnly, () {
                setState(() {
                  _sourceFilter = '';
                  _mineOnly = false;
                });
                _load();
              }),
              _chip('Created by me', _mineOnly, () {
                setState(() {
                  _mineOnly = true;
                  _sourceFilter = '';
                });
                _load();
              }),
              _chip('Prebuilt', _sourceFilter == 'prebuilt', () {
                setState(() {
                  _sourceFilter = 'prebuilt';
                  _mineOnly = false;
                });
                _load();
              }),
              _chip('Custom', _sourceFilter == 'custom', () {
                setState(() {
                  _sourceFilter = 'custom';
                  _mineOnly = false;
                });
                _load();
              }),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final chips = <Widget>[
                _chip('Any category', _categoryFilter.isEmpty, () {
                  setState(() => _categoryFilter = '');
                  _load();
                }),
                for (final entry in _categoryLabels.entries)
                  _chip(entry.value, _categoryFilter == entry.key, () {
                    setState(() => _categoryFilter = _categoryFilter == entry.key ? '' : entry.key);
                    _load();
                  }),
              ];
              if (constraints.maxWidth >= 720) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: 2, runSpacing: 6, children: chips),
                );
              }
              return SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: chips,
                ),
              );
            },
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
              : _skills.isEmpty
                  ? EmptyState(
                      icon: Icons.psychology_outlined,
                      title: 'No skills',
                      message: 'Create a skill or browse prebuilt ones.',
                      actionLabel: 'Create skill',
                      onAction: _create,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(16),
                      itemCount: _skills.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) => _skillCard(_skills[index]),
                    ),
        ),
      ],
    );
  }

  Widget _chip(String label, bool selected, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          label: Text(label),
          showCheckmark: false,
          selected: selected,
          onSelected: (_) => onTap(),
        ),
      );

  Widget _skillCard(Skill skill) {
    final active = skill.status == 'active';
    final prebuilt = skill.source == 'prebuilt';
    final catLabel = _categoryLabels[skill.category] ?? skill.category;
    final busy = _busyId == skill.id;
    return InteractiveSurfaceCard(
      padding: EdgeInsets.zero,
      radius: AppTheme.radius,
      onTap: () async {
        final changed = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
          builder: (_) => SkillEditorScreen(skillId: skill.id),
        ));
        if (changed == true) _load();
      },
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        minVerticalPadding: 10,
        leading: Icon(
          prebuilt ? Icons.verified_outlined : Icons.psychology_outlined,
          color: AppColors.accent,
        ),
        title: Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(skill.name, style: const TextStyle(fontWeight: FontWeight.w600)),
            StatusChip(
              label: prebuilt ? 'prebuilt' : 'custom',
              tone: prebuilt ? StatusTone.success : StatusTone.neutral,
            ),
            StatusChip(
              label: active ? 'enabled' : 'disabled',
              tone: active ? StatusTone.success : StatusTone.warning,
            ),
          ],
        ),
        subtitle: Text(
          '$catLabel · ${skill.description.isEmpty ? skill.access : skill.description}',
          style: const TextStyle(fontSize: 12),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: busy
            ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
            : SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  tooltip: active ? 'Disable' : 'Enable',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(width: 48, height: 48),
                  icon: Icon(active ? Icons.toggle_on_outlined : Icons.toggle_off_outlined),
                  onPressed: () => _toggleStatus(skill),
                ),
              ),
      ),
    );
  }
}

class SkillEditorScreen extends StatefulWidget {
  const SkillEditorScreen({required this.skillId, super.key});

  final String skillId;

  @override
  State<SkillEditorScreen> createState() => _SkillEditorScreenState();
}

class _SkillEditorScreenState extends State<SkillEditorScreen> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _instructions = TextEditingController();
  final _allowedTools = TextEditingController();
  final _path = TextEditingController(text: 'SKILL.md');
  final _content = TextEditingController();
  String _category = 'general_productivity';

  Skill? _skill;
  List<SkillFile> _files = <SkillFile>[];
  SkillValidation? _validation;
  String? _selectedFileId;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;

  static const Map<String, String> _categories = <String, String>{
    'content_creation': 'Content Creation',
    'video_production': 'Video Production',
    'image_generation': 'Image Generation',
    'audio_voice': 'Audio and Voice',
    'research_analysis': 'Research and Analysis',
    'marketing_seo': 'Marketing and SEO',
    'data_analytics': 'Data Analytics',
    'document_creation': 'Document Creation',
    'business_operations': 'Business Operations',
    'design_creative': 'Design and Creative Direction',
    'file_management': 'File Management',
    'general_productivity': 'General Productivity',
  };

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
    _allowedTools.dispose();
    _path.dispose();
    _content.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final json = await context.app.api.get('/api/v1/skills/${widget.skillId}') as Map<String, dynamic>;
      final skill = Skill.fromJson(json);
      final rows = await context.app.api.get('/api/v1/skills/${widget.skillId}/files') as List<dynamic>;
      final files = rows.whereType<Map<String, dynamic>>().map(SkillFile.fromJson).toList();
      if (!mounted) return;
      setState(() {
        _skill = skill;
        _name.text = skill.name;
        _description.text = skill.description;
        _instructions.text = skill.content;
        _category = skill.category;
        _allowedTools.text = skill.allowedTools.join(', ');
        _files = files;
      });
      if (files.isNotEmpty) await _openFile(files.first);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openFile(SkillFile file) async {
    setState(() => _selectedFileId = file.id);
    try {
      final json = await context.app.api
          .get('/api/v1/skills/${widget.skillId}/files/${Uri.encodeComponent(file.id)}/content')
          as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        _path.text = (json['path'] ?? file.path).toString();
        _content.text = (json['content'] ?? '').toString();
        _files = _files.map((item) => item.id == file.id
            ? item.withContent(_content.text)
            : item).toList();
      });
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _saveMetadata() async {
    if (_skill == null) return;
    setState(() => _saving = true);
    try {
      await context.app.api.patch('/api/v1/skills/${widget.skillId}', body: <String, dynamic>{
        'name': _name.text.trim(),
        'description': _description.text.trim(),
        'content': _instructions.text,
        'category': _category,
        'allowed_tools': _allowedTools.text
            .split(',')
            .map((item) => item.trim())
            .where((item) => item.isNotEmpty)
            .toList(),
      });
      _dirty = true;
      if (mounted) showAppSnackBar(context, 'Skill saved');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveFile() async {
    if (_path.text.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      final result = await context.app.api.post('/api/v1/skills/${widget.skillId}/files', body: <String, dynamic>{
        'path': _path.text.trim(),
        'content': _content.text,
      });
      final saved = SkillFile.fromJson(result as Map<String, dynamic>);
      setState(() {
        final index = _files.indexWhere((item) => item.id == saved.id);
        if (index >= 0) {
          _files[index] = saved.withContent(_content.text);
        } else {
          _files.add(saved.withContent(_content.text));
        }
        _files.sort((a, b) => a.path.compareTo(b.path));
        _selectedFileId = saved.id;
      });
      _dirty = true;
      if (mounted) showAppSnackBar(context, 'File saved');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _validate() async {
    try {
      final result = await context.app.api.post('/api/v1/skills/${widget.skillId}/validate') as Map<String, dynamic>;
      setState(() => _validation = SkillValidation.fromJson(result));
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _newVersion() async {
    try {
      final result = await context.app.api.post('/api/v1/skills/${widget.skillId}/versions') as Map<String, dynamic>;
      setState(() => _skill = Skill.fromJson(result));
      _dirty = true;
      if (mounted) showAppSnackBar(context, 'Version ${_skill!.version} created');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _upload() async {
    // Text bundles are written through the editor. ZIP upload is available in the API
    // for advanced use; keep the client surface small and explicit.
    showAppSnackBar(context, 'Use the file editor to add SKILL.md and support files.');
  }

  @override
  Widget build(BuildContext context) {
    final skill = _skill;
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => Navigator.of(context).pop(_dirty),
        ),
        title: Text(skill?.name ?? 'Skill'),
        actions: [
          IconButton(
            tooltip: 'New version',
            onPressed: _newVersion,
            icon: const Icon(Icons.layers_outlined),
          ),
        ],
      ),
      body: _loading
          ? const LoadingView()
          : skill == null
              ? const ErrorView(message: 'Skill not found')
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= 780;
                    final metadataFields = [
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: TextField(
                          controller: _name,
                          decoration: const InputDecoration(labelText: 'Name'),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: TextField(
                          controller: _description,
                          decoration: const InputDecoration(labelText: 'Description'),
                          maxLines: 2,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                        child: DropdownButtonFormField<String>(
                          initialValue: _categories.containsKey(_category) ? _category : 'general_productivity',
                          decoration: const InputDecoration(labelText: 'Category'),
                          items: _categories.entries
                              .map((entry) => DropdownMenuItem<String>(value: entry.key, child: Text(entry.value)))
                              .toList(),
                          onChanged: (value) => setState(() => _category = value ?? _category),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                        child: TextField(
                          controller: _instructions,
                          decoration: const InputDecoration(
                            labelText: 'Instructions',
                            helperText: 'Methodology applied when this skill is selected',
                          ),
                          maxLines: 5,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                        child: TextField(
                          controller: _allowedTools,
                          decoration: const InputDecoration(
                            labelText: 'Allowed tools',
                            helperText: 'Comma-separated; narrows this skill only',
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: OutlinedButton.icon(
                          onPressed: _saving ? null : _saveMetadata,
                          icon: const Icon(Icons.save_outlined),
                          label: const Text('Save details'),
                        ),
                      ),
                      const Divider(height: 1),
                      ..._files.map((file) => ListTile(
                            selected: file.id == _selectedFileId,
                            leading: const Icon(Icons.description_outlined),
                            title: Text(file.path, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${file.size} bytes'),
                            onTap: () => _openFile(file),
                          )),
                    ];
                    final editorHeader = Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: wide ? 260 : double.infinity,
                            child: TextField(
                              controller: _path,
                              decoration: const InputDecoration(
                                labelText: 'File path',
                                prefixIcon: Icon(Icons.folder_outlined),
                              ),
                            ),
                          ),
                          FilledButton.icon(
                            onPressed: _saving ? null : _saveFile,
                            icon: const Icon(Icons.save),
                            label: const Text('Save file'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _upload,
                            icon: const Icon(Icons.upload_file),
                            label: const Text('Upload'),
                          ),
                        ],
                      ),
                    );
                    final validationBanner = _validation == null
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                Icon(
                                  _validation!.valid ? Icons.check_circle : Icons.error_outline,
                                  color: _validation!.valid ? AppColors.success : AppColors.danger,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _validation!.valid
                                        ? 'Valid skill bundle'
                                        : _validation!.issues.join(' · '),
                                    style: TextStyle(
                                      color: _validation!.valid ? AppColors.success : AppColors.danger,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                    final validateAction = Padding(
                      padding: const EdgeInsets.all(16),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.tonalIcon(
                          onPressed: _validate,
                          icon: const Icon(Icons.fact_check_outlined),
                          label: const Text('Validate skill'),
                        ),
                      ),
                    );

                    if (wide) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: 280,
                            child: DecoratedBox(
                              decoration: const BoxDecoration(color: AppColors.surface),
                              child: ListView(children: metadataFields),
                            ),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(
                            child: Column(
                              children: [
                                editorHeader,
                                validationBanner,
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                                    child: TextField(
                                      controller: _content,
                                      maxLines: null,
                                      expands: true,
                                      keyboardType: TextInputType.multiline,
                                      decoration: const InputDecoration(
                                        hintText: 'Write SKILL.md instructions…',
                                        alignLabelWithHint: true,
                                      ),
                                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                                    ),
                                  ),
                                ),
                                validateAction,
                              ],
                            ),
                          ),
                        ],
                      );
                    }

                    return ListView(
                      children: [
                        DecoratedBox(
                          decoration: const BoxDecoration(color: AppColors.surface),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: metadataFields,
                          ),
                        ),
                        const Divider(height: 1),
                        editorHeader,
                        validationBanner,
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: SizedBox(
                            height: 280,
                            child: TextField(
                              controller: _content,
                              maxLines: null,
                              expands: true,
                              keyboardType: TextInputType.multiline,
                              decoration: const InputDecoration(
                                hintText: 'Write SKILL.md instructions…',
                                alignLabelWithHint: true,
                              ),
                              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                            ),
                          ),
                        ),
                        validateAction,
                      ],
                    );
                  },
                ),
    );
  }
}
