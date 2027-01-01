import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class ApprovalsScreen extends StatefulWidget {
  const ApprovalsScreen({super.key});

  @override
  State<ApprovalsScreen> createState() => _ApprovalsScreenState();
}

class _ApprovalsScreenState extends State<ApprovalsScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SecondaryPageScaffold(
      title: 'Approvals',
      child: Column(
        children: [
          TabBar(
            controller: _tabs,
            tabs: const [
              Tab(text: 'Approvals'),
              Tab(text: 'Usage'),
              Tab(text: 'Audit'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: const [
                _PendingApprovals(),
                _UsagePanel(),
                _AuditPanel(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingApprovals extends StatefulWidget {
  const _PendingApprovals();

  @override
  State<_PendingApprovals> createState() => _PendingApprovalsState();
}

class _PendingApprovalsState extends State<_PendingApprovals> {
  List<Approval> _approvals = <Approval>[];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _loading = true);
    try {
      final rows = await context.app.api.get(
        '/api/v1/approvals/pending',
        query: <String, String>{'workspace_id': workspace.id},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _approvals = rows.whereType<Map<String, dynamic>>().map(Approval.fromJson).toList();
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _decide(Approval approval, bool approve) async {
    try {
      final result = await context.app.api.post(
        '/api/v1/approvals/${approval.id}/decision',
        body: <String, dynamic>{'approve': approve},
      ) as Map<String, dynamic>;
      await _load();
      if (mounted) {
        showAppSnackBar(
          context,
          approve ? 'Approved · run ${result['run_status'] ?? 'updated'}' : 'Denied',
        );
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LoadingView();
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    if (_approvals.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            EmptyState(
              icon: Icons.fact_check_outlined,
              title: 'Nothing to review',
              message: 'High-impact tool calls pause here until you approve or deny them.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.all(16),
        itemCount: _approvals.length,
        separatorBuilder: (_, __) => const SizedBox(height: 10),
        itemBuilder: (context, index) {
          final approval = _approvals[index];
          return Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  StatusChip(label: approval.status, tone: StatusTone.warning),
                  const SizedBox(height: 10),
                  Text(approval.description, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 6),
                  Text('Action: ${approval.action}',
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 12)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _decide(approval, false),
                        icon: const Icon(Icons.close),
                        label: const Text('Deny'),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: () => _decide(approval, true),
                        icon: const Icon(Icons.check),
                        label: const Text('Approve'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _UsagePanel extends StatefulWidget {
  const _UsagePanel();

  @override
  State<_UsagePanel> createState() => _UsagePanelState();
}

class _UsagePanelState extends State<_UsagePanel> {
  UsageSummary? _summary;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final json = await context.app.api.get('/api/v1/workspaces/${workspace.id}/usage') as Map<String, dynamic>;
      if (mounted) setState(() => _summary = UsageSummary.fromJson(json));
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LoadingView();
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    final summary = _summary;
    if (summary == null) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            EmptyState(
              icon: Icons.bar_chart_outlined,
              title: 'No usage yet',
              message: 'Usage will appear after workspace activity.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(spacing: 12, runSpacing: 12, children: [
            _MetricCard(label: 'Events', value: '${summary.events}'),
            _MetricCard(label: 'Units', value: '${summary.units}'),
            _MetricCard(label: 'Estimated cost', value: '\$${summary.estimatedCostUsd.toStringAsFixed(4)}'),
            _MetricCard(label: 'Provider', value: summary.provider),
          ]),
          const SizedBox(height: 18),
          const SectionTitle('Recent events'),
          const SizedBox(height: 8),
          if (summary.items.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 32),
              child: EmptyState(
                icon: Icons.receipt_long_outlined,
                title: 'No recent events',
                message: 'New usage events will show up here.',
              ),
            )
          else
            ...summary.items.map((item) {
              final row = item is Map ? Map<String, dynamic>.from(item) : <String, dynamic>{};
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.bar_chart, color: AppColors.accent),
                  title: Text((row['model'] ?? row['kind'] ?? 'event').toString()),
                  subtitle: Text('${row['kind'] ?? ''} · ${row['units'] ?? 0} units'),
                  trailing: Text((row['created_at'] ?? '').toString().split('T').first),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _MetricCard extends StatelessWidget {
  const _MetricCard({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final cardWidth = screenWidth < 460 ? (screenWidth - 44) / 2 : 180.0;
    return SizedBox(
      width: cardWidth,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AuditPanel extends StatefulWidget {
  const _AuditPanel();

  @override
  State<_AuditPanel> createState() => _AuditPanelState();
}

class _AuditPanelState extends State<_AuditPanel> {
  List<dynamic> _events = <dynamic>[];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await context.app.api.get('/api/v1/workspaces/${workspace.id}/audit-events') as List<dynamic>;
      if (mounted) setState(() => _events = rows);
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const LoadingView();
    if (_error != null) return ErrorView(message: _error!, onRetry: _load);
    if (_events.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 120),
            EmptyState(
              icon: Icons.history,
              title: 'No audit events',
              message: 'Workspace actions will appear here once they happen.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _events.length,
        separatorBuilder: (_, __) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final row = _events[index];
          final map = row is Map<String, dynamic> ? row : <String, dynamic>{};
          return ListTile(
            leading: const Icon(Icons.history, color: AppColors.accent),
            title: Text((map['action'] ?? 'event').toString()),
            subtitle: Text('${map['resource_type'] ?? ''} · ${map['resource_id'] ?? ''}'),
            trailing: Text((map['created_at'] ?? '').toString().split('T').first),
          );
        },
      ),
    );
  }
}
