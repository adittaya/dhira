import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../widgets/common.dart';

/// Admin Tool Manager (#2/#5): every platform tool — built-ins and MCP operations —
/// grouped by capability category, with search, category filter, and per-operation
/// enable toggles. Built-ins are platform-level (shown read-only); MCP tools toggle.
class ToolsTab extends StatefulWidget {
  const ToolsTab({super.key});

  @override
  State<ToolsTab> createState() => _ToolsTabState();
}

class _ToolsTabState extends State<ToolsTab> {
  List<Map<String, dynamic>> _categories = const [];
  List<Map<String, dynamic>> _tools = const [];
  bool _loading = true;
  bool _loaded = false;
  String? _error;
  String _search = '';
  String? _categoryFilter;
  String? _busyId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _load();
    }
  }

  Future<void> _load() async {
    final api = context.app.api;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await api.get('/api/v1/admin/tools');
      if (result is Map<String, dynamic>) {
        _categories = (result['categories'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
        _tools = (result['tools'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
      } else {
        _error = 'Unexpected tool catalog response.';
      }
    } on ApiException catch (exc) {
      _error = exc.message;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggle(Map<String, dynamic> tool, bool enabled) async {
    final api = context.app.api;
    final id = '${tool['id']}';
    setState(() => _busyId = id);
    try {
      await api.patch('/api/v1/admin/managed-mcp/tools/$id', body: {'enabled': enabled});
      await _load();
      if (mounted) showAppSnackBar(context, enabled ? 'Tool enabled.' : 'Tool disabled.');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  List<Map<String, dynamic>> get _filtered {
    final q = _search.toLowerCase();
    return _tools.where((t) {
      final name = '${t['name']}'.toLowerCase();
      final desc = '${t['description']}'.toLowerCase();
      final searchOk = q.isEmpty || name.contains(q) || desc.contains(q);
      final catOk = _categoryFilter == null || t['category'] == _categoryFilter;
      return searchOk && catOk;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final byCategory = <String, List<Map<String, dynamic>>>{};
    for (final t in _filtered) {
      byCategory.putIfAbsent('${t['category']}', () => <Map<String, dynamic>>[]).add(t);
    }
    final orderedCats = _categories
        .map((c) => '${c['id']}')
        .where((id) => byCategory.containsKey(id))
        .toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            children: [
              TextField(
                decoration: const InputDecoration(
                  hintText: 'Search tools…',
                  prefixIcon: Icon(Icons.search, size: 20),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _search = v.trim()),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      showCheckmark: false,
                      selected: _categoryFilter == null,
                      onSelected: (_) => setState(() => _categoryFilter = null),
                    ),
                    for (final c in _categories)
                      if (_tools.any((t) => '${t['category']}' == '${c['id']}'))
                        ChoiceChip(
                          label: Text('${c['label']}'),
                          showCheckmark: false,
                          selected: _categoryFilter == '${c['id']}',
                          onSelected: (_) => setState(() {
                            final id = '${c['id']}';
                            _categoryFilter = _categoryFilter == id ? null : id;
                          }),
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? ListView(
                        padding: const EdgeInsets.all(16),
                        children: [Text(_error!)],
                      )
                    : ListView(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        children: [
                          for (final catId in orderedCats) ...[
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: SectionTitle('${byCategory[catId]!.first['category_label']}'),
                            ),
                            Card(
                              child: Column(
                                children: [for (final t in byCategory[catId]!) _toolTile(t)],
                              ),
                            ),
                          ],
                          if (orderedCats.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(24),
                              child: Center(child: Text('No tools match.')),
                            ),
                        ],
                      ),
          ),
        ),
      ],
    );
  }

  Widget _toolTile(Map<String, dynamic> tool) {
    final name = '${tool['name']}';
    final desc = '${tool['description']}';
    final source = '${tool['source_label']}';
    final enabled = tool['enabled'] == true;
    final toggleable = tool['toggleable'] == true;
    final approval = tool['requires_approval'] == true;
    final busy = _busyId == '${tool['id']}';
    return ListTile(
      dense: true,
      title: Row(
        children: [
          Expanded(
            child: Text(name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ),
          if (approval) ...[
            const SizedBox(width: 6),
            const StatusChip(label: 'approval', tone: StatusTone.warning),
          ],
        ],
      ),
      subtitle: Text(
        desc.isEmpty ? source : '$source — $desc',
        style: const TextStyle(fontSize: 11),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: toggleable
          ? (busy
              ? const SizedBox(
                  width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Switch(value: enabled, onChanged: (v) => _toggle(tool, v)))
          : const StatusChip(label: 'built-in', tone: StatusTone.neutral),
    );
  }
}