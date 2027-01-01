import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../core/sse.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/common.dart';

/// Admin observability: runtime status, token usage, recent runs, and the
/// live infrastructure execution timeline with durable downloadable logs.
///
/// The timeline auto-updates from polling and from the dedicated infra SSE
/// stream (`/api/v1/admin/infra/operations/{id}/events/stream`) using
/// `Last-Event-ID` replay on reconnect. Chat SSE is a separate stream.
class MonitorTab extends StatefulWidget {
  const MonitorTab({super.key});

  @override
  State<MonitorTab> createState() => _MonitorTabState();
}

class _MonitorTabState extends State<MonitorTab> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  bool _loaded = false;
  String? _error;

  // Infrastructure operations state.
  final TextEditingController _runnerFilter = TextEditingController();
  final TextEditingController _operationFilter = TextEditingController();
  String? _statusFilter;
  DateTime? _dateFrom;
  DateTime? _dateTo;
  List<InfraOperation> _operations = <InfraOperation>[];
  bool _operationsLoading = true;
  String? _operationsError;
  DateTime? _operationsUpdatedAt;

  Timer? _pollTimer;
  bool _polling = false;

  // Per-operation expanded timeline state.
  final Set<String> _expanded = <String>{};
  final Map<String, List<InfraEvent>> _events = <String, List<InfraEvent>>{};
  final Map<String, bool> _timelineLoading = <String, bool>{};
  final Map<String, String?> _timelineError = <String, String?>{};

  // SSE reconnect/replay state, isolated per operation.
  final Map<String, StreamSubscription<SseEvent>> _streamSubscriptions = <String, StreamSubscription<SseEvent>>{};
  final Map<String, int> _streamGeneration = <String, int>{};
  final Map<String, int> _lastEventId = <String, int>{};
  final Map<String, int> _reconnectAttempts = <String, int>{};
  final Map<String, Timer> _reconnectTimers = <String, Timer>{};
  final Map<String, String> _streamState = <String, String>{};
  final Map<String, String?> _streamError = <String, String?>{};

  // Live execution log state.
  final Map<String, String> _liveLogs = <String, String>{};
  final Map<String, bool> _liveLogLoading = <String, bool>{};
  final Map<String, String?> _liveLogError = <String, String?>{};
  final Map<String, DateTime> _liveLogFetchedAt = <String, DateTime>{};
  final Map<String, Timer> _logRefreshTimers = <String, Timer>{};
  final Set<String> _downloading = <String>{};

  static const List<String> _statuses = <String>[
    'requested',
    'accepted',
    'running',
    'retrying',
    'completed',
    'failed',
    'cancelled',
    'stopping',
    'stopped',
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _load();
      _loadOperations();
      _pollTimer = Timer.periodic(const Duration(seconds: 5), (_) => _poll());
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    for (final timer in _reconnectTimers.values) {
      timer.cancel();
    }
    for (final timer in _logRefreshTimers.values) {
      timer.cancel();
    }
    for (final subscription in _streamSubscriptions.values) {
      subscription.cancel();
    }
    _runnerFilter.dispose();
    _operationFilter.dispose();
    super.dispose();
  }

  Future<void> _poll() async {
    if (!mounted || _polling) return;
    _polling = true;
    try {
      await _loadOperations(silent: true);
      final now = DateTime.now();
      for (final opId in _expanded.toList()) {
        final op = _operationById(opId);
        if (op == null || op.isTerminal) continue;
        final lastLog = _liveLogFetchedAt[opId];
        if (lastLog == null || now.difference(lastLog) > const Duration(seconds: 8)) {
          await _loadLiveLog(opId, silent: true);
        }
      }
    } finally {
      _polling = false;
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
      final result = await api.get('/api/v1/admin/observability');
      if (!mounted) return;
      setState(() {
        _data = result is Map<String, dynamic> ? result : null;
        if (_data == null) _error = 'Unexpected observability response.';
        _loading = false;
      });
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _error = exc.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load observability data.';
        _loading = false;
      });
    }
  }

  Map<String, String> _filterQuery() {
    final query = <String, String>{'limit': '50'};
    final runner = _runnerFilter.text.trim();
    if (runner.isNotEmpty) query['runner_id'] = runner;
    final operationId = _operationFilter.text.trim();
    if (operationId.isNotEmpty) query['operation_id'] = operationId;
    final status = _statusFilter;
    if (status != null && status.isNotEmpty) query['status'] = status;
    if (_dateFrom != null) {
      query['date_from'] =
          DateTime.utc(_dateFrom!.year, _dateFrom!.month, _dateFrom!.day).toIso8601String();
    }
    if (_dateTo != null) {
      // Include the whole selected end day.
      final end = DateTime.utc(_dateTo!.year, _dateTo!.month, _dateTo!.day)
          .add(const Duration(days: 1))
          .subtract(const Duration(seconds: 1));
      query['date_to'] = end.toIso8601String();
    }
    return query;
  }

  Future<void> _loadOperations({bool silent = false}) async {
    final api = context.app.api;
    if (!mounted) return;
    if (!silent) {
      setState(() {
        _operationsLoading = true;
        _operationsError = null;
      });
    }
    try {
      final result = await api.get(
        '/api/v1/admin/infra/operations',
        query: _filterQuery(),
      );
      if (!mounted) return;
      final rows = result is Map<String, dynamic> && result['operations'] is List
          ? (result['operations'] as List)
              .whereType<Map<String, dynamic>>()
              .map(InfraOperation.fromJson)
              .toList()
          : <InfraOperation>[];
      setState(() {
        _operations = rows;
        _operationsLoading = false;
        _operationsError = null;
        _operationsUpdatedAt = DateTime.now();
      });
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _operationsLoading = false;
        _operationsError = exc.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _operationsLoading = false;
        _operationsError = 'Could not load infrastructure operations.';
      });
    }
  }

  void _applyFilters() {
    _loadOperations();
  }

  void _clearFilters() {
    setState(() {
      _runnerFilter.clear();
      _operationFilter.clear();
      _statusFilter = null;
      _dateFrom = null;
      _dateTo = null;
    });
    _loadOperations();
  }

  Future<void> _pickDate({required bool from}) async {
    final initial = (from ? _dateFrom : _dateTo) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (from) {
        _dateFrom = picked;
      } else {
        _dateTo = picked;
      }
    });
    _loadOperations();
  }

  InfraOperation? _operationById(String operationId) {
    for (final op in _operations) {
      if (op.operationId == operationId) return op;
    }
    return null;
  }

  void _replaceOperation(InfraOperation updated) {
    final index = _operations.indexWhere((op) => op.operationId == updated.operationId);
    if (index >= 0) {
      _operations[index] = updated;
    }
  }

  // ---------------------------------------------------------------------------
  // Expandable timeline + SSE stream (reconnect/replay by Last-Event-ID)
  // ---------------------------------------------------------------------------
  void _handleExpansion(String operationId, bool expanded) {
    if (expanded) {
      _expanded.add(operationId);
      _timelineError[operationId] = null;
      _events.putIfAbsent(operationId, () => <InfraEvent>[]);
      _openOperation(operationId);
    } else {
      _expanded.remove(operationId);
      _closeOperation(operationId);
    }
  }

  Future<void> _openOperation(String operationId) async {
    final ok = await _loadOperationDetail(operationId, initial: true);
    if (!mounted || !_expanded.contains(operationId)) return;
    if (!ok) return;
    final op = _operationById(operationId);
    if (op != null && op.isTerminal) {
      setState(() => _streamState[operationId] = 'complete');
    } else {
      await _startEventStream(operationId);
    }
    await _loadLiveLog(operationId);
  }

  void _closeOperation(String operationId) {
    _cancelEventStream(operationId);
    final logTimer = _logRefreshTimers.remove(operationId);
    logTimer?.cancel();
  }

  Future<bool> _loadOperationDetail(
    String operationId, {
    bool initial = false,
    bool refreshStream = false,
  }) async {
    final api = context.app.api;
    if (!mounted) return false;
    if (initial) {
      setState(() {
        _timelineLoading[operationId] = true;
        _timelineError[operationId] = null;
      });
    }
    try {
      final result = await api.get(
        '/api/v1/admin/infra/operations/${Uri.encodeComponent(operationId)}',
      );
      if (!mounted) return false;
      if (result is! Map<String, dynamic>) {
        setState(() => _timelineError[operationId] = 'Unexpected operation response.');
        return false;
      }
      final operationJson = result['operation'];
      final eventRows = result['events'];
      final parsedEvents = eventRows is List
          ? eventRows
              .whereType<Map<String, dynamic>>()
              .map(InfraEvent.fromJson)
              .toList()
          : <InfraEvent>[];
      setState(() {
        if (operationJson is Map<String, dynamic>) {
          _replaceOperation(InfraOperation.fromJson(operationJson));
        }
        _mergeEvents(operationId, parsedEvents);
        _timelineLoading[operationId] = false;
        _timelineError[operationId] = null;
      });
      if (refreshStream && _expanded.contains(operationId)) {
        await _startEventStream(operationId);
      }
      return true;
    } on ApiException catch (exc) {
      if (!mounted) return false;
      setState(() {
        _timelineLoading[operationId] = false;
        _timelineError[operationId] = exc.message;
      });
      return false;
    } catch (_) {
      if (!mounted) return false;
      setState(() {
        _timelineLoading[operationId] = false;
        _timelineError[operationId] = 'Could not load operation timeline.';
      });
      return false;
    }
  }

  void _mergeEvents(String operationId, List<InfraEvent> incoming) {
    final existing = _events.putIfAbsent(operationId, () => <InfraEvent>[]);
    final seenIds = existing.map((event) => event.eventId).where((id) => id.isNotEmpty).toSet();
    final seenSequences = existing.map((event) => event.sequenceNumber).toSet();
    for (final event in incoming) {
      if (event.eventId.isNotEmpty && seenIds.contains(event.eventId)) continue;
      if (event.sequenceNumber > 0 && seenSequences.contains(event.sequenceNumber)) continue;
      existing.add(event);
      if (event.eventId.isNotEmpty) seenIds.add(event.eventId);
      if (event.sequenceNumber > 0) seenSequences.add(event.sequenceNumber);
      final current = _lastEventId[operationId] ?? 0;
      if (event.sequenceNumber > current) {
        _lastEventId[operationId] = event.sequenceNumber;
      }
    }
    existing.sort((a, b) {
      if (a.sequenceNumber != b.sequenceNumber) return a.sequenceNumber.compareTo(b.sequenceNumber);
      final aTime = a.timestamp?.microsecondsSinceEpoch ?? 0;
      final bTime = b.timestamp?.microsecondsSinceEpoch ?? 0;
      return aTime.compareTo(bTime);
    });
  }

  Future<void> _startEventStream(String operationId) async {
    if (!mounted || !_expanded.contains(operationId)) return;
    _cancelEventStream(operationId);
    if (!mounted || !_expanded.contains(operationId)) return;
    final api = context.app.api;
    final generation = (_streamGeneration[operationId] ?? 0) + 1;
    _streamGeneration[operationId] = generation;
    setState(() {
      _streamState[operationId] = 'connecting';
      _streamError[operationId] = null;
    });
    final lastId = _lastEventId[operationId];
    try {
      final stream = api.streamEvents(
        '/api/v1/admin/infra/operations/${Uri.encodeComponent(operationId)}/events/stream',
        lastEventId: lastId != null && lastId > 0 ? '$lastId' : null,
      );
      final subscription = stream.listen(
        (event) {
          if (!mounted ||
              !_expanded.contains(operationId) ||
              _streamGeneration[operationId] != generation) {
            return;
          }
          if (event.event == 'stream.end') {
            _handleStreamClosed(operationId, generation);
            return;
          }
          final id = int.tryParse(event.id ?? '');
          if (id != null) {
            final current = _lastEventId[operationId] ?? 0;
            if (id > current) _lastEventId[operationId] = id;
          }
          final raw = event.data.trim();
          if (raw.isEmpty) return;
          try {
            final decoded = jsonDecode(raw);
            if (decoded is! Map<String, dynamic>) return;
            final parsed = InfraEvent.fromJson(decoded);
            setState(() {
              _mergeEvents(operationId, <InfraEvent>[parsed]);
              _streamState[operationId] = 'live';
              _streamError[operationId] = null;
              _reconnectAttempts[operationId] = 0;
            });
            _scheduleLiveLogRefresh(operationId);
            if (parsed.eventType == 'operation.completed' ||
                parsed.eventType == 'operation.failed' ||
                parsed.eventType == 'operation.cancelled') {
              _scheduleOperationRefresh(operationId);
            }
          } catch (_) {
            // Ignore malformed stream frames; replay will recover durable events.
          }
        },
        onError: (Object error, StackTrace stack) {
          if (_streamGeneration[operationId] != generation) return;
          _handleStreamClosed(operationId, generation, error: _streamErrorMessage(error));
        },
        onDone: () {
          if (_streamGeneration[operationId] != generation) return;
          _handleStreamClosed(operationId, generation);
        },
        cancelOnError: true,
      );
      _streamSubscriptions[operationId] = subscription;
    } catch (error) {
      if (_streamGeneration[operationId] != generation) return;
      _handleStreamClosed(operationId, generation, error: _streamErrorMessage(error));
    }
  }

  void _cancelEventStream(String operationId) {
    _streamGeneration[operationId] = (_streamGeneration[operationId] ?? 0) + 1;
    _reconnectTimers.remove(operationId)?.cancel();
    _streamSubscriptions.remove(operationId)?.cancel();
  }

  String _streamErrorMessage(Object error) {
    if (error is ApiException) return error.message;
    if (error is TimeoutException) return 'Event stream timed out.';
    return 'Event stream disconnected.';
  }

  Future<void> _handleStreamClosed(
    String operationId,
    int generation, {
    String? error,
  }) async {
    if (!mounted || _streamGeneration[operationId] != generation) return;
    _streamSubscriptions.remove(operationId)?.cancel();
    _streamSubscriptions.remove(operationId);
    if (!_expanded.contains(operationId)) return;

    // Refresh the operation status before deciding that the stream is done.
    var reachable = true;
    try {
      final api = context.app.api;
      final result = await api.get(
        '/api/v1/admin/infra/operations/${Uri.encodeComponent(operationId)}',
      );
      if (!mounted || _streamGeneration[operationId] != generation) return;
      if (result is Map<String, dynamic>) {
        final opJson = result['operation'];
        final rows = result['events'];
        setState(() {
          if (opJson is Map<String, dynamic>) {
            _replaceOperation(InfraOperation.fromJson(opJson));
          }
          if (rows is List) {
            _mergeEvents(
              operationId,
              rows.whereType<Map<String, dynamic>>().map(InfraEvent.fromJson).toList(),
            );
          }
        });
      }
    } on ApiException catch (exc) {
      reachable = false;
      error ??= exc.message;
    } catch (_) {
      reachable = false;
      error ??= 'Could not refresh operation status.';
    }
    if (!mounted || !_expanded.contains(operationId) || _streamGeneration[operationId] != generation) {
      return;
    }
    final op = _operationById(operationId);
    if (reachable && op != null && op.isTerminal) {
      setState(() {
        _streamState[operationId] = 'complete';
        _streamError[operationId] = error;
      });
      return;
    }
    final attempts = (_reconnectAttempts[operationId] ?? 0) + 1;
    _reconnectAttempts[operationId] = attempts;
    final delaySeconds = (1 << attempts.clamp(1, 4)).clamp(2, 15);
    setState(() {
      _streamState[operationId] = 'reconnecting';
      _streamError[operationId] = error;
    });
    _reconnectTimers[operationId]?.cancel();
    _reconnectTimers[operationId] = Timer(Duration(seconds: delaySeconds), () {
      if (!mounted || !_expanded.contains(operationId)) return;
      _startEventStream(operationId);
    });
  }

  void _scheduleOperationRefresh(String operationId) {
    // Small delay lets the backend persist the terminal transition/operation row.
    Timer(const Duration(milliseconds: 350), () {
      if (!mounted || !_expanded.contains(operationId)) return;
      _loadOperationDetail(operationId);
      _loadOperations(silent: true);
    });
  }

  Future<void> _replayFromLastEvent(String operationId) async {
    if (!_expanded.contains(operationId)) return;
    await _loadOperationDetail(operationId);
    if (!mounted || !_expanded.contains(operationId)) return;
    await _startEventStream(operationId);
  }

  // ---------------------------------------------------------------------------
  // Live execution log + durable downloads
  // ---------------------------------------------------------------------------
  void _scheduleLiveLogRefresh(String operationId) {
    _logRefreshTimers.remove(operationId)?.cancel();
    _logRefreshTimers[operationId] = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || !_expanded.contains(operationId)) return;
      _loadLiveLog(operationId, silent: true);
    });
  }

  Future<void> _loadLiveLog(String operationId, {bool silent = false}) async {
    if (_liveLogLoading[operationId] == true) return;
    final api = context.app.api;
    if (!mounted) return;
    setState(() {
      _liveLogLoading[operationId] = true;
      if (!silent) _liveLogError[operationId] = null;
    });
    try {
      final response = await api.getBytes(
        '/api/v1/admin/infra/operations/${Uri.encodeComponent(operationId)}/logs/live',
        query: const <String, String>{'format': 'log'},
        accept: 'text/plain',
      );
      if (!mounted) return;
      setState(() {
        _liveLogs[operationId] = response.text;
        _liveLogError[operationId] = null;
        _liveLogLoading[operationId] = false;
        _liveLogFetchedAt[operationId] = DateTime.now();
      });
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _liveLogLoading[operationId] = false;
        _liveLogError[operationId] = exc.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _liveLogLoading[operationId] = false;
        _liveLogError[operationId] = 'Could not load execution log.';
      });
    }
  }

  Future<void> _downloadLog(InfraOperation operation, String format) async {
    final key = '${operation.operationId}:$format';
    if (_downloading.contains(key)) return;
    final api = context.app.api;
    setState(() => _downloading.add(key));
    try {
      final response = await api.getBytes(
        '/api/v1/admin/infra/operations/${Uri.encodeComponent(operation.operationId)}/logs/$format',
      );
      if (!mounted) return;
      final contentType = response.contentType.toLowerCase();
      Map<String, dynamic>? signedLink;
      final inlineText = response.text;
      if (contentType.contains('application/json')) {
        try {
          final decoded = jsonDecode(response.text);
          if (decoded is Map<String, dynamic> &&
              decoded['mode'] == 'signed_url' &&
              decoded['url'] is String) {
            signedLink = decoded;
          }
        } catch (_) {
          // Not a signed-link envelope; treat as the inline JSON log.
        }
      }
      if (signedLink != null) {
        await _showSignedLinkDialog(operation, format, signedLink);
      } else {
        await _showInlineLogDialog(operation, format, inlineText);
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } catch (_) {
      if (mounted) showAppSnackBar(context, 'Could not download the execution log.', isError: true);
    } finally {
      if (mounted) setState(() => _downloading.remove(key));
    }
  }

  Future<void> _showSignedLinkDialog(
    InfraOperation operation,
    String format,
    Map<String, dynamic> link,
  ) async {
    final url = link['url'].toString();
    final expiresAt = link['expires_at']?.toString();
    final filename = link['filename']?.toString() ?? '${operation.operationId}.$format';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Download $filename'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Private expiring download link issued for this admin session. Do not share it.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              SelectableText(url, style: const TextStyle(fontFamily: 'monospace', fontSize: 11)),
              if (expiresAt != null && expiresAt.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Expires: ${_formatTimestamp(DateTime.tryParse(expiresAt))}',
                    style: const TextStyle(fontSize: 12)),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url));
              if (mounted) showAppSnackBar(context, 'Signed download link copied');
            },
            child: const Text('Copy link'),
          ),
          FilledButton.icon(
            onPressed: () async {
              final uri = Uri.parse(url);
              if (!await launchUrl(uri, mode: LaunchMode.externalApplication) && mounted) {
                showAppSnackBar(context, 'Could not open the download link.', isError: true);
              }
            },
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('Open download'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showInlineLogDialog(
    InfraOperation operation,
    String format,
    String content,
  ) async {
    final filename = '${operation.operationId}.$format';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Execution log · $filename'),
        content: SizedBox(
          width: 720,
          height: 420,
          child: SingleChildScrollView(
            child: SelectableText(
              content.isEmpty ? '(empty log)' : content,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: content));
              if (mounted) showAppSnackBar(context, '$filename copied');
            },
            child: const Text('Copy log'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait<void>(<Future<void>>[_load(), _loadOperations()]);
      },
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_error!),
              ),
            )
          else
            ..._sections(_data ?? const <String, dynamic>{}),
          const SizedBox(height: 20),
          _infraSection(),
        ],
      ),
    );
  }

  List<Widget> _sections(Map<String, dynamic> data) {
    final runtime = data['runtime'] is Map ? data['runtime'] as Map : const <String, dynamic>{};
    final usage = data['usage'] is List ? data['usage'] as List : const <dynamic>[];
    final runs = data['recent_runs'] is List ? data['recent_runs'] as List : const <dynamic>[];
    final activeRuns = data['active_runs'] ?? 0;
    return [
      const SectionTitle('Runtime'),
      const SizedBox(height: 8),
      Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.memory_outlined),
              title: const Text('Harness'),
              subtitle: Text('${runtime['harness']}'),
            ),
            ListTile(
              leading: const Icon(Icons.bolt_outlined),
              title: const Text('Active runs'),
              subtitle: Text('$activeRuns in-process'),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _flag('Native events', runtime['native_events']),
                  _flag('Native sessions', runtime['native_sessions']),
                  _flag('Native cancel', runtime['native_cancel']),
                ],
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 16),
      const SectionTitle('Model usage (7 days)'),
      const SizedBox(height: 8),
      if (usage.isEmpty)
        _emptyCard('No usage recorded yet.')
      else
        Card(
          child: Column(
            children: [
              for (final row in usage)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.auto_awesome, size: 18),
                  title: Text('${row['provider']} · ${row['model']}',
                      style: const TextStyle(fontSize: 13)),
                  trailing: Text('${row['tokens']} tok · ${row['calls']} calls',
                      style: const TextStyle(fontSize: 12)),
                ),
            ],
          ),
        ),
      const SizedBox(height: 16),
      const SectionTitle('Recent runs'),
      const SizedBox(height: 8),
      if (runs.isEmpty)
        _emptyCard('No runs yet.')
      else
        Card(child: Column(children: [for (final run in runs) _runTile(run)])),
    ];
  }

  Widget _infraSection() {
    final updated = _operationsUpdatedAt == null
        ? ''
        : ' · updated ${TimeOfDay.fromDateTime(_operationsUpdatedAt!).format(context)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          'Infrastructure operations$updated',
          action: IconButton(
            tooltip: 'Refresh infrastructure operations',
            onPressed: _operationsLoading ? null : () => _loadOperations(),
            icon: const Icon(Icons.refresh, size: 20),
          ),
        ),
        const SizedBox(height: 8),
        _filterCard(),
        const SizedBox(height: 10),
        if (_operationsLoading && _operations.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_operationsError != null && _operations.isEmpty)
          ErrorView(message: _operationsError!, onRetry: () => _loadOperations())
        else if (_operations.isEmpty)
          _emptyCard('No infrastructure operations recorded for these filters.')
        else ...[
          if (_operationsError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                'Refresh failed: $_operationsError',
                style: const TextStyle(color: AppColors.danger, fontSize: 12),
              ),
            ),
          for (final operation in _operations) _operationCard(operation),
        ],
      ],
    );
  }

  Widget _filterCard() {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 190,
                  child: TextField(
                    controller: _runnerFilter,
                    decoration: const InputDecoration(
                      labelText: 'Runner ID',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _applyFilters(),
                  ),
                ),
                SizedBox(
                  width: 190,
                  child: TextField(
                    controller: _operationFilter,
                    decoration: const InputDecoration(
                      labelText: 'Operation ID',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _applyFilters(),
                  ),
                ),
                SizedBox(
                  width: 170,
                  child: DropdownButtonFormField<String?>(
                    initialValue: _statusFilter,
                    decoration: const InputDecoration(labelText: 'Status', isDense: true),
                    items: <DropdownMenuItem<String?>>[
                      const DropdownMenuItem<String?>(value: null, child: Text('Any status')),
                      for (final status in _statuses)
                        DropdownMenuItem<String?>(
                          value: status,
                          child: Text(status[0].toUpperCase() + status.substring(1)),
                        ),
                    ],
                    onChanged: (value) => setState(() => _statusFilter = value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: () => _pickDate(from: true),
                  icon: const Icon(Icons.event_outlined, size: 16),
                  label: Text(_dateFrom == null ? 'Date from' : 'From ${_shortDate(_dateFrom!)}'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _pickDate(from: false),
                  icon: const Icon(Icons.event_outlined, size: 16),
                  label: Text(_dateTo == null ? 'Date to' : 'To ${_shortDate(_dateTo!)}'),
                ),
                FilledButton.icon(
                  onPressed: _operationsLoading ? null : _applyFilters,
                  icon: const Icon(Icons.filter_alt_outlined, size: 16),
                  label: const Text('Apply'),
                ),
                TextButton(
                  onPressed: _operationsLoading ? null : _clearFilters,
                  child: const Text('Clear'),
                ),
                if (_operationsLoading)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _operationCard(InfraOperation operation) {
    final expanded = _expanded.contains(operation.operationId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: ExpansionTile(
          key: PageStorageKey<String>('infra-op-${operation.operationId}'),
          initiallyExpanded: expanded,
          onExpansionChanged: (open) => _handleExpansion(operation.operationId, open),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          childrenPadding: EdgeInsets.zero,
          leading: Icon(_operationIcon(operation), color: _statusColor(operation.status)),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  operation.operationType.toUpperCase(),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 8),
              StatusChip(label: operation.status, tone: _statusTone(operation.status)),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${operation.runnerId} · ${operation.operationId}',
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                ),
                const SizedBox(height: 2),
                Text(
                  _operationSummary(operation),
                  style: const TextStyle(fontSize: 11),
                ),
                if (operation.error != null && operation.error!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${operation.errorStage ?? 'error'}: ${operation.error}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: AppColors.danger),
                    ),
                  ),
              ],
            ),
          ),
          children: [
            if (expanded) _operationExpanded(operation),
          ],
        ),
      ),
    );
  }

  Widget _operationExpanded(InfraOperation operation) {
    final opId = operation.operationId;
    final events = _events[opId] ?? const <InfraEvent>[];
    final loading = _timelineLoading[opId] == true;
    final timelineError = _timelineError[opId];
    final streamState = _streamState[opId] ?? 'idle';
    final streamError = _streamError[opId];
    final liveLog = _liveLogs[opId];
    final logLoading = _liveLogLoading[opId] == true;
    final logError = _liveLogError[opId];
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StatusChip(label: 'stream $streamState', tone: _streamTone(streamState)),
              if (operation.currentStage.isNotEmpty)
                Text('stage: ${operation.currentStage}', style: const TextStyle(fontSize: 11)),
              if (operation.currentAction.isNotEmpty)
                Text('· ${operation.currentAction}', style: const TextStyle(fontSize: 11)),
              IconButton(
                tooltip: 'Replay events from last event ID',
                onPressed: () => _replayFromLastEvent(opId),
                icon: const Icon(Icons.sync, size: 18),
              ),
              IconButton(
                tooltip: 'Refresh operation timeline',
                onPressed: () => _loadOperationDetail(opId, refreshStream: true),
                icon: const Icon(Icons.refresh, size: 18),
              ),
            ],
          ),
          if (streamError != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Event stream: $streamError (retrying with Last-Event-ID replay)',
                style: const TextStyle(fontSize: 11, color: AppColors.danger),
              ),
            ),
          if (operation.error != null || operation.recoveryAction != null || operation.exitCode != null)
            _diagnosticsCard(operation),
          const SizedBox(height: 10),
          const Text('Execution timeline', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          if (loading && events.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
            )
          else if (timelineError != null && events.isEmpty)
            Row(
              children: [
                Expanded(
                  child: Text(timelineError, style: const TextStyle(fontSize: 12, color: AppColors.danger)),
                ),
                TextButton(
                  onPressed: () => _openOperation(opId),
                  child: const Text('Retry'),
                ),
              ],
            )
          else if (events.isEmpty)
            const Text('Waiting for events…', style: TextStyle(fontSize: 12))
          else
            ...events.map((event) => _eventTile(event, events)),
          const SizedBox(height: 12),
          Row(
            children: [
              const Expanded(
                child: Text('Execution log', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              ),
              TextButton.icon(
                onPressed: logLoading ? null : () => _loadLiveLog(opId),
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('Refresh log'),
              ),
            ],
          ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _downloadButton(operation, 'log', 'Download .log'),
              _downloadButton(operation, 'txt', 'Download .txt'),
              _downloadButton(operation, 'json', 'Download .json'),
            ],
          ),
          const SizedBox(height: 8),
          if (logError != null)
            Text(logError, style: const TextStyle(fontSize: 12, color: AppColors.danger))
          else if (logLoading && liveLog == null)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Center(child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))),
            ),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 44, maxHeight: 260),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                liveLog == null || liveLog.isEmpty ? '(no log lines yet)' : liveLog,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, height: 1.4),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _downloadButton(InfraOperation operation, String format, String label) {
    final busy = _downloading.contains('${operation.operationId}:$format');
    return OutlinedButton.icon(
      onPressed: busy ? null : () => _downloadLog(operation, format),
      icon: busy
          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.file_download_outlined, size: 16),
      label: Text(label),
    );
  }

  Widget _diagnosticsCard(InfraOperation operation) {
    final rows = <MapEntry<String, String>>[
      if (operation.errorStage != null && operation.errorStage!.isNotEmpty)
        MapEntry('error stage', operation.errorStage!),
      if (operation.error != null && operation.error!.isNotEmpty)
        MapEntry('original error', operation.error!),
      if (operation.exitCode != null) MapEntry('exit code', '${operation.exitCode}'),
      if (operation.retryCount > 0) MapEntry('retries', '${operation.retryCount}'),
      if (operation.recoveryAction != null && operation.recoveryAction!.isNotEmpty)
        MapEntry('recovery', '${operation.recoveryAction} (${operation.recoverySucceeded == true ? 'succeeded' : 'failed'})'),
      if (operation.logFlushedAt != null)
        MapEntry('log flushed', _formatTimestamp(operation.logFlushedAt)),
      if (operation.logBytes > 0) MapEntry('log size', '${operation.logBytes} bytes'),
      if (operation.logError != null && operation.logError!.isNotEmpty)
        MapEntry('log upload', operation.logError!),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: SelectableText(
                '${row.key}: ${row.value}',
                style: const TextStyle(fontSize: 11, height: 1.35),
              ),
            ),
        ],
      ),
    );
  }

  Widget _eventTile(InfraEvent event, List<InfraEvent> allEvents) {
    final color = _statusColor(event.status);
    final isLast = identical(allEvents.last, event);
    final timestamp = _formatTimestamp(event.timestamp);
    final details = event.details;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 18,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                ),
              ),
              if (!isLast)
                Container(width: 1, height: 42, color: Theme.of(context).colorScheme.outlineVariant),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      event.stage.isEmpty ? event.eventType : event.stage,
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                    StatusChip(label: _eventStatusLabel(event.status), tone: _statusTone(event.status)),
                    if (event.durationMs != null)
                      Text('· ${_formatDuration(event.durationMs)}',
                          style: const TextStyle(fontSize: 11)),
                    if (event.exitCode != null)
                      Text('· exit ${event.exitCode}', style: const TextStyle(fontSize: 11)),
                    if (event.retryAttempt != null && event.retryAttempt! > 0)
                      Text('· retry #${event.retryAttempt}', style: const TextStyle(fontSize: 11)),
                  ],
                ),
                if (event.action.isNotEmpty)
                  Text(event.action, style: const TextStyle(fontSize: 11.5)),
                if (event.timestamp != null)
                  Text(timestamp, style: TextStyle(fontSize: 10, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                if (event.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: SelectableText(event.message, style: const TextStyle(fontSize: 11.5, height: 1.35)),
                  ),
                if (details.isNotEmpty) _eventDetails(details),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _eventDetails(Map<String, dynamic> details) {
    final pretty = const JsonEncoder.withIndent('  ').convert(details);
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 6),
        dense: true,
        title: const Text('Safe diagnostics', style: TextStyle(fontSize: 11)),
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SelectableText(
              pretty,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  String _operationSummary(InfraOperation operation) {
    final parts = <String>[];
    if (operation.startedAt != null) parts.add(_formatTimestamp(operation.startedAt));
    if (operation.durationMs != null) parts.add(_formatDuration(operation.durationMs));
    if (operation.eventsCount > 0) parts.add('${operation.eventsCount} events');
    if (operation.retryCount > 0) parts.add('${operation.retryCount} retries');
    if (operation.logFlushedAt != null) parts.add('log saved');
    return parts.join(' · ');
  }

  String _eventStatusLabel(String status) => switch (status.toLowerCase()) {
        'success' => 'PASS',
        'failed' => 'FAIL',
        'retrying' => 'RETRY',
        'warn' => 'WARN',
        'skipped' => 'SKIP',
        'running' => 'RUNNING',
        'pending' => 'PENDING',
        'info' => 'INFO',
        _ => status.toUpperCase(),
      };

  StatusTone _statusTone(String status) => switch (status.toLowerCase()) {
        'completed' || 'success' || 'ready' || 'stopped' => StatusTone.success,
        'failed' || 'error' || 'cancelled' => StatusTone.danger,
        'running' || 'retrying' || 'pending' || 'requested' || 'accepted' || 'stopping' || 'warn' => StatusTone.warning,
        _ => StatusTone.neutral,
      };

  StatusTone _streamTone(String state) => switch (state) {
        'live' => StatusTone.success,
        'connecting' || 'reconnecting' => StatusTone.warning,
        'complete' => StatusTone.success,
        'offline' => StatusTone.danger,
        _ => StatusTone.neutral,
      };

  Color _statusColor(String status) => switch (_statusTone(status)) {
        StatusTone.success => AppColors.success,
        StatusTone.warning => AppColors.accent,
        StatusTone.danger => AppColors.danger,
        StatusTone.neutral => Theme.of(context).colorScheme.onSurfaceVariant,
      };

  IconData _operationIcon(InfraOperation operation) {
    if (operation.isActive) return Icons.autorenew;
    if (operation.status == 'failed') return Icons.error_outline;
    if (operation.status == 'cancelled') return Icons.cancel_outlined;
    return Icons.check_circle_outline;
  }

  String _shortDate(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String _formatTimestamp(DateTime? value) {
    if (value == null) return '';
    final local = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  String _formatDuration(int? milliseconds) {
    if (milliseconds == null) return '';
    if (milliseconds < 1000) return '${milliseconds}ms';
    final seconds = milliseconds / 1000;
    if (seconds < 60) return '${seconds.toStringAsFixed(seconds < 10 ? 1 : 0)}s';
    final minutes = milliseconds ~/ 60000;
    final remaining = ((milliseconds % 60000) / 1000).round();
    return '${minutes}m ${remaining}s';
  }

  Widget _flag(String label, dynamic on) {
    final enabled = on == true;
    return StatusChip(
      label: '$label ${enabled ? 'on' : 'off'}',
      tone: enabled ? StatusTone.success : StatusTone.neutral,
    );
  }

  Widget _emptyCard(String message) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(message, style: const TextStyle(fontSize: 13)),
        ),
      );

  Widget _runTile(dynamic run) {
    final map = run is Map ? run : const <String, dynamic>{};
    final status = '${map['status']}';
    final usage = map['usage'] is Map ? map['usage'] as Map : const <String, dynamic>{};
    final prompt = usage['prompt_tokens'] ?? 0;
    final completion = usage['completion_tokens'] ?? 0;
    final provider = '${map['provider']}';
    final model = '${map['model']}';
    final title = (model.isNotEmpty && model != 'null') ? '$provider · $model' : provider;
    final subtitle = (prompt != 0 || completion != 0) ? '$prompt+$completion tokens' : '';
    return ListTile(
      dense: true,
      leading: Icon(_runIcon(status), size: 18),
      title: Text(title, style: const TextStyle(fontSize: 13)),
      subtitle: subtitle.isEmpty ? null : Text(subtitle, style: const TextStyle(fontSize: 11)),
      trailing: StatusChip(label: status, tone: toneForStatus(status)),
    );
  }

  IconData _runIcon(String status) => switch (status) {
        'completed' => Icons.check_circle_outline,
        'failed' => Icons.error_outline,
        'cancelled' => Icons.cancel_outlined,
        'running' => Icons.autorenew,
        'awaiting_approval' || 'awaiting_ui' => Icons.pause_circle_outline,
        _ => Icons.radio_button_unchecked,
      };
}
