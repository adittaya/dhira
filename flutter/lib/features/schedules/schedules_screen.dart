import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

class SchedulesScreen extends StatefulWidget {
  const SchedulesScreen({super.key});

  @override
  State<SchedulesScreen> createState() => _SchedulesScreenState();
}

class _SchedulesScreenState extends State<SchedulesScreen> {
  List<Automation> _automations = <Automation>[];
  List<Agent> _agents = <Agent>[];
  final Map<String, List<AutomationRun>> _runs = <String, List<AutomationRun>>{};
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
      final rows = await context.app.api
          .get('/api/v1/automations?workspace_id=${workspace.id}') as List<dynamic>;
      final agents = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/agents') as List<dynamic>;
      final automations = rows.whereType<Map<String, dynamic>>().map(Automation.fromJson).toList();
      final runs = <String, List<AutomationRun>>{};
      for (final automation in automations) {
        final items = await context.app.api
            .get('/api/v1/automations/${automation.id}/runs') as List<dynamic>;
        runs[automation.id] = items.whereType<Map<String, dynamic>>().map(AutomationRun.fromJson).toList();
      }
      if (!mounted) return;
      setState(() {
        _automations = automations;
        _agents = agents.whereType<Map<String, dynamic>>().map(Agent.fromJson).toList();
        _runs.clear();
        _runs.addAll(runs);
        _error = null;
      });
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _create() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    if (_agents.isEmpty) {
      showAppSnackBar(context, 'Create an agent first', isError: true);
      return;
    }
    final name = TextEditingController();
    final prompt = TextEditingController();
    final timezone = TextEditingController(text: 'UTC');
    String frequency = 'daily';
    int interval = 1;
    int hour = 9;
    int minute = 0;
    int weekday = 0;
    int dayOfMonth = 1;
    String agentId = _agents.first.id;
    String missedRunPolicy = 'skip';
    int maxRetries = 3;
    int retryDelaySeconds = 300;

    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('New automation'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: agentId,
                    decoration: const InputDecoration(labelText: 'Agent'),
                    items: _agents
                        .map((agent) => DropdownMenuItem<String>(value: agent.id, child: Text(agent.name)))
                        .toList(),
                    onChanged: (value) => setDialogState(() => agentId = value ?? agentId),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: prompt,
                    decoration: const InputDecoration(labelText: 'Prompt', alignLabelWithHint: true),
                    minLines: 3,
                    maxLines: 6,
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          initialValue: frequency,
                          decoration: const InputDecoration(labelText: 'Frequency'),
                          items: const ['hourly', 'daily', 'weekly', 'monthly', 'one_time']
                              .map((value) => DropdownMenuItem<String>(value: value, child: Text(value[0].toUpperCase() + value.substring(1))))
                              .toList(),
                          onChanged: (value) => setDialogState(() => frequency = value ?? frequency),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          initialValue: '1',
                          decoration: const InputDecoration(labelText: 'Every N'),
                          keyboardType: TextInputType.number,
                          onChanged: (value) => interval = int.tryParse(value) ?? 1,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          initialValue: '9',
                          decoration: const InputDecoration(labelText: 'Hour (0-23)'),
                          keyboardType: TextInputType.number,
                          onChanged: (value) => hour = int.tryParse(value) ?? 9,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          initialValue: '0',
                          decoration: const InputDecoration(labelText: 'Minute'),
                          keyboardType: TextInputType.number,
                          onChanged: (value) => minute = int.tryParse(value) ?? 0,
                        ),
                      ),
                    ],
                  ),
                  if (frequency == 'weekly') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int>(
                      initialValue: weekday,
                      decoration: const InputDecoration(labelText: 'Weekday (0 = Monday)'),
                      items: List<int>.generate(7, (index) => index)
                          .map((value) => DropdownMenuItem<int>(value: value, child: Text('$value')))
                          .toList(),
                      onChanged: (value) => setDialogState(() => weekday = value ?? weekday),
                    ),
                  ],
                  if (frequency == 'monthly') ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<int>(
                      initialValue: dayOfMonth,
                      decoration: const InputDecoration(labelText: 'Day of month (1-31)'),
                      items: List<int>.generate(31, (index) => index + 1)
                          .map((value) => DropdownMenuItem<int>(value: value, child: Text('$value')))
                          .toList(),
                      onChanged: (value) => setDialogState(() => dayOfMonth = value ?? dayOfMonth),
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: timezone,
                    decoration: const InputDecoration(labelText: 'Timezone (IANA, e.g. UTC, America/New_York)'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: missedRunPolicy,
                    decoration: const InputDecoration(labelText: 'Missed run policy'),
                    items: const [
                      'skip',
                      'retry',
                      'queue',
                    ].map((value) => DropdownMenuItem<String>(
                      value: value,
                      child: Text(value[0].toUpperCase() + value.substring(1)),
                    )).toList(),
                    onChanged: (value) => setDialogState(() => missedRunPolicy = value ?? missedRunPolicy),
                  ),
                  if (missedRunPolicy == 'retry') ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextFormField(
                            initialValue: '$maxRetries',
                            decoration: const InputDecoration(labelText: 'Max retries'),
                            keyboardType: TextInputType.number,
                            onChanged: (value) => maxRetries = int.tryParse(value) ?? 3,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            initialValue: '$retryDelaySeconds',
                            decoration: const InputDecoration(labelText: 'Retry delay (s)'),
                            keyboardType: TextInputType.number,
                            onChanged: (value) => retryDelaySeconds = int.tryParse(value) ?? 300,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Create')),
          ],
        ),
      ),
    );
    if (created != true || name.text.trim().isEmpty || prompt.text.trim().isEmpty) return;
    try {
      await context.app.api.post(
        '/api/v1/automations',
        body: <String, dynamic>{
          'agent_id': agentId,
          'name': name.text.trim(),
          'prompt': prompt.text.trim(),
          'timezone': timezone.text.trim().isEmpty ? 'UTC' : timezone.text.trim(),
          'recurrence': <String, dynamic>{
            'frequency': frequency,
            'interval': interval,
            'hour': hour,
            'minute': minute,
            if (frequency == 'weekly') 'weekday': weekday,
            if (frequency == 'monthly') 'day_of_month': dayOfMonth,
          },
          'notification_preferences': <String, dynamic>{},
          'missed_run_policy': missedRunPolicy,
          'max_retries': maxRetries,
          'retry_delay_seconds': retryDelaySeconds,
        },
      );
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _toggle(Automation automation) async {
    try {
      await context.app.api.post(
        '/api/v1/automations/${automation.id}/${automation.enabled ? 'pause' : 'resume'}',
      );
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _runNow(Automation automation) async {
    try {
      await context.app.api.post('/api/v1/automations/${automation.id}/run-now');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _delete(Automation automation) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete automation'),
        content: Text('Disable "${automation.name}"? This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Disable')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await context.app.api.delete('/api/v1/automations/${automation.id}');
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'completed': return AppColors.success;
      case 'failed': return AppColors.danger;
      case 'running': return AppColors.accent;
      case 'queued': return AppColors.accent;
      case 'retrying': return AppColors.accent;
      case 'missed': return AppColors.quiet;
      default: return AppColors.quiet;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SecondaryPageScaffold(
      title: 'Automations',
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                const copy = Text(
                  'Automations run your agents on a schedule, even when you are offline. '
                  'Execution is coordinated by Cloudflare and dispatched to your backend.',
                );
                final button = FilledButton.icon(
                  onPressed: _loading ? null : _create,
                  icon: const Icon(Icons.add),
                  label: const Text('New automation'),
                );
                if (constraints.maxWidth < 540) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [copy, const SizedBox(height: 12), button],
                  );
                }
                return Row(
                  children: [
                    const Expanded(child: copy),
                    const SizedBox(width: 12),
                    button,
                  ],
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
                : _automations.isEmpty
                    ? EmptyState(
                        icon: Icons.auto_awesome,
                        title: 'No automations',
                        message: 'Create an automation to run your agent on a schedule.',
                        actionLabel: 'New automation',
                        onAction: _create,
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        itemCount: _automations.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final automation = _automations[index];
                          final runs = _runs[automation.id] ?? <AutomationRun>[];
                          return Card(
                            clipBehavior: Clip.antiAlias,
                            child: ExpansionTile(
                              leading: Icon(
                                automation.enabled ? Icons.auto_awesome : Icons.pause_circle,
                                color: automation.enabled ? AppColors.accent : AppColors.quiet,
                              ),
                              title: Text(automation.name),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(automation.scheduleLabel, style: const TextStyle(fontSize: 12)),
                                  if (automation.nextRunAt != null)
                                    Text('Next: ${_formatDateTime(automation.nextRunAt!)}', style: const TextStyle(fontSize: 12, color: AppColors.quiet)),
                                ],
                              ),
                              trailing: Wrap(spacing: 8, children: [
                                StatusChip(
                                  label: automation.enabled ? 'enabled' : 'disabled',
                                  tone: automation.enabled ? StatusTone.success : StatusTone.neutral,
                                ),
                                TextButton.icon(
                                  onPressed: () => _toggle(automation),
                                  icon: Icon(automation.enabled ? Icons.pause : Icons.play_arrow, size: 16),
                                  label: Text(automation.enabled ? 'Pause' : 'Resume'),
                                ),
                                TextButton.icon(
                                  onPressed: () => _runNow(automation),
                                  icon: const Icon(Icons.play_circle, size: 16),
                                  label: const Text('Run now'),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => _delete(automation),
                                ),
                              ]),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(automation.prompt, style: const TextStyle(fontSize: 13)),
                                      const SizedBox(height: 8),
                                      if (automation.description.isNotEmpty)
                                        Text(automation.description, style: TextStyle(fontSize: 12, color: AppColors.quiet)),
                                      if (automation.missedRunPolicy != 'skip') ...[
                                        const SizedBox(height: 8),
                                        Text('Missed run: ${automation.missedRunPolicy[0].toUpperCase()}${automation.missedRunPolicy.substring(1)}',
                                            style: const TextStyle(fontSize: 12)),
                                        if (automation.maxRetries > 0)
                                          Text('Max retries: ${automation.maxRetries}, retry delay: ${automation.retryDelaySeconds}s',
                                              style: const TextStyle(fontSize: 12)),
                                      ],
                                      const SizedBox(height: 12),
                                      const Text('Execution history', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                                      const SizedBox(height: 8),
                                      if (runs.isEmpty)
                                        const ListTile(title: Text('No runs yet'))
                                      else
                                        ...runs.take(10).map((run) => ListTile(
                                              leading: Icon(
                                                run.isCompleted ? Icons.check_circle :
                                                run.isFailed ? Icons.error :
                                                run.isRunning ? Icons.hourglass_empty :
                                                run.isQueued ? Icons.pending : Icons.help,
                                                color: _statusColor(run.status),
                                                size: 20,
                                              ),
                                              title: Text(
                                                run.status[0].toUpperCase() + run.status.substring(1),
                                                style: const TextStyle(fontSize: 13),
                                              ),
                                              subtitle: Text(
                                                '${_formatDateTime(run.scheduledAt)}'
                                                '${run.startedAt != null ? ' • started ${_formatDateTime(run.startedAt!)}' : ''}'
                                                '${run.finishedAt != null ? ' • finished ${_formatDateTime(run.finishedAt!)}' : ''}',
                                                style: const TextStyle(fontSize: 11, color: AppColors.quiet),
                                              ),
                                              trailing: run.error != null
                                                  ? Tooltip(
                                                      message: run.error!,
                                                      child: const Icon(Icons.error_outline, size: 16, color: AppColors.danger),
                                                    )
                                                  : run.summary.isNotEmpty
                                                      ? Text(run.summary, style: const TextStyle(fontSize: 11, color: AppColors.quiet))
                                                      : null,
                                            )),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  String _formatDateTime(DateTime dt) {
    return dt.toLocal().toString().substring(0, 16);
  }
}