import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../core/app_state.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';
import '../../widgets/chat_icon.dart';
import '../../widgets/common.dart';
import '../../widgets/composer.dart';
import '../../widgets/messaging.dart';
import '../../widgets/run_activity_timeline.dart';
import '../artifacts/artifacts_screen.dart';
import 'dynamic_ui/dynamic_component.dart';
import 'mentions/mention_models.dart';
import 'mentions/mention_panel.dart';
import 'dynamic_ui/widgets/upload_support.dart';

class _ApprovalBanner extends StatelessWidget {
  const _ApprovalBanner({
    required this.label,
    required this.busy,
    required this.onApprove,
    required this.onDeny,
  });

  final String label;
  final bool busy;
  final VoidCallback onApprove;
  final VoidCallback onDeny;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        color: AppColors.accent.withOpacity(0.12),
        padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
        child: Row(
          children: [
            const Icon(Icons.lock_clock, size: 16, color: AppColors.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Approval needed: $label',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface),
              ),
            ),
            const SizedBox(width: 8),
            if (busy)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else ...[
              TextButton(
                onPressed: onDeny,
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                child: const Text('Deny'),
              ),
              const SizedBox(width: 4),
              FilledButton(onPressed: onApprove, child: const Text('Approve')),
            ],
          ],
        ),
      );
}

class _MentionToken {
  const _MentionToken({required this.start, required this.end, required this.query});

  final int start;
  final int end;
  final String query;
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.revision,
    this.onOpenProjects,
    this.onOpenConnectors,
    this.onOpenFiles,
    super.key,
  });

  /// Incrementing this value selects the "new chat" state.
  final int revision;

  /// Optional tab shortcuts used by the mobile conversation overlay menu.
  final VoidCallback? onOpenProjects;
  final VoidCallback? onOpenConnectors;
  final VoidCallback? onOpenFiles;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _controller = TextEditingController();
  final _composerFocus = FocusNode();
  final _searchController = TextEditingController();
  final _submenuSearchController = TextEditingController();
  final _scroll = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final List<String> _contextChips = <String>[];
  final List<StagedFile> _attachedFiles = <StagedFile>[];
  final Map<String, MentionItem> _selectedMentions = <String, MentionItem>{};
  final RegExp _mentionPattern = RegExp(r'(?:^|[\s(])@([^\s@]{0,60})$');
  Timer? _toastTimer;
  Timer? _mentionDebounce;
  String? _mentionQuery;
  String? _thinkingLevel;
  List<MentionItem> _mentions = <MentionItem>[];
  bool _mentionsLoading = false;
  String? _mentionsError;
  int _mentionSelectedIndex = 0;
  int _mentionRequestId = 0;
  MentionType? _mentionFilter;
  bool _menuOpen = false;
  String? _submenu;
  bool _showScrollDown = false;
  bool _toastVisible = false;
  String _toastText = '';

  List<Chat> _chats = <Chat>[];
  Chat? _chat;
  List<ChatMessage> _messages = <ChatMessage>[];
  List<String> _suggestions = <String>[];
  bool _loading = true;
  bool _sending = false;
  String? _error;
  int? _lastRevision;
  String? _queuedPrompt;
  String? _pendingChatId;
  bool _pendingNewChat = false;
  StreamSubscription<dynamic>? _runSubscription;
  String _streamedText = '';
  String? _activeRunId;
  String? _lastFailedPrompt;
  String? _lastSentPrompt;
  final List<RunActivityEntry> _activityEntries = <RunActivityEntry>[];
  bool _activityActive = false;
  String? _pendingApprovalId;
  String _pendingApprovalLabel = '';
  bool _approving = false;

  static const _streamingMessageId = 'local-streaming';

  @override
  void initState() {
    super.initState();
    _pendingNewChat = context.app.takePendingNewChat();
    final pendingId = context.app.takePendingChatId();
    if (pendingId != null) _pendingChatId = pendingId;
    final queued = context.app.takePendingPrompt();
    if (queued != null && queued.trim().isNotEmpty) {
      _queuedPrompt = queued.trim();
    }
    _scroll.addListener(_onScroll);
    _loadChats();
    context.app.loadActivatedModels();
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision) {
      _lastRevision = widget.revision;
      final wantsNewChat = context.app.takePendingNewChat();
      final pendingId = context.app.takePendingChatId();
      if (pendingId != null) {
        final match = _chats.where((chat) => chat.id == pendingId).toList();
        if (match.isNotEmpty) {
          _selectChat(match.first);
        } else {
          _openChatById(pendingId);
        }
        return;
      }
      final queued = context.app.takePendingPrompt();
      if (wantsNewChat || (queued != null && queued.trim().isNotEmpty)) {
        _startNewChat(
          prompt: queued != null && queued.trim().isNotEmpty ? queued.trim() : null,
        );
      } else {
        _startNewChat();
      }
    }
  }

  @override
  void dispose() {
    _runSubscription?.cancel();
    _toastTimer?.cancel();
    _mentionDebounce?.cancel();
    _composerFocus.dispose();
    _controller.dispose();
    _searchController.dispose();
    _submenuSearchController.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadChats() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _loading = true);
    try {
      final rows = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/chats', query: {'limit': '50'}) as List<dynamic>;
      final chats = rows.whereType<Map<String, dynamic>>().map(Chat.fromJson).toList();
      if (!mounted) return;
      setState(() {
        _chats = chats;
        _error = null;
      });
      if (_queuedPrompt != null) {
        final prompt = _queuedPrompt!;
        _queuedPrompt = null;
        _pendingNewChat = false;
        _lastRevision = widget.revision;
        _startNewChat(prompt: prompt);
      } else if (_pendingChatId != null) {
        final id = _pendingChatId!;
        _pendingChatId = null;
        _pendingNewChat = false;
        _lastRevision = widget.revision;
        final match = chats.where((chat) => chat.id == id).toList();
        if (match.isNotEmpty) {
          _selectChat(match.first);
        } else {
          await _openChatById(id);
        }
      } else if (_pendingNewChat) {
        _pendingNewChat = false;
        _lastRevision = widget.revision;
        _startNewChat();
      } else if (_lastRevision != widget.revision) {
        _lastRevision = widget.revision;
        if (chats.isNotEmpty) {
          await _selectChat(chats.first);
        } else {
          _startNewChat();
        }
      }
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
      unawaited(_loadSuggestions());
    }
  }

  void _startNewChat({String? prompt}) {
    if (!mounted) return;
    setState(() {
      _chat = null;
      _messages = <ChatMessage>[];
      _contextChips.clear();
      _attachedFiles.clear();
      _selectedMentions.clear();
      _mentionDebounce?.cancel();
      _mentionRequestId++;
      _mentionQuery = null;
      _mentions = <MentionItem>[];
      _mentionsLoading = false;
      _mentionsError = null;
      _mentionSelectedIndex = 0;
      _error = null;
      _activeRunId = null;
      _lastFailedPrompt = null;
      _lastSentPrompt = null;
      _pendingApprovalId = null;
      _pendingApprovalLabel = '';
      _approving = false;
      _controller.text = prompt ?? '';
    });
    unawaited(_loadSuggestions());
    if (prompt != null && prompt.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _send();
      });
    }
  }

  Future<void> _openChatById(String id) async {
    setState(() => _loading = true);
    try {
      final api = context.app.api;
      final chatJson = await api.get('/api/v1/chats/$id') as Map<String, dynamic>;
      final chat = Chat.fromJson(chatJson);
      final rows = await api.get('/api/v1/chats/$id/messages') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _chat = chat;
        final exists = _chats.any((item) => item.id == chat.id);
        _chats = exists ? _chats.map((item) => item.id == chat.id ? chat : item).toList() : [chat, ..._chats];
        _messages = rows.whereType<Map<String, dynamic>>().map(ChatMessage.fromJson).toList();
        _error = null;
        _pendingApprovalId = null;
        _pendingApprovalLabel = '';
        _approving = false;
      });
      _scrollToEnd();
    } on ApiException catch (exc) {
      if (mounted) {
        setState(() => _error = exc.message);
        showAppSnackBar(context, exc.message, isError: true);
      }
    } catch (_) {
      if (mounted) {
        const message = 'Could not load that chat. Please try again.';
        setState(() => _error = message);
        showAppSnackBar(context, message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
      unawaited(_loadSuggestions());
    }
  }

  Future<void> _selectChat(Chat chat) async {
    setState(() {
      _chat = chat;
      _loading = true;
      _selectedMentions.clear();
      _mentionDebounce?.cancel();
      _mentionRequestId++;
      _mentionQuery = null;
      _mentions = <MentionItem>[];
      _mentionsLoading = false;
      _mentionsError = null;
      _mentionSelectedIndex = 0;
      _pendingApprovalId = null;
      _pendingApprovalLabel = '';
      _approving = false;
    });
    try {
      final rows = await context.app.api.get('/api/v1/chats/${chat.id}/messages') as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _messages = rows.whereType<Map<String, dynamic>>().map(ChatMessage.fromJson).toList();
        _error = null;
      });
      _scrollToEnd();
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } finally {
      if (mounted) setState(() => _loading = false);
      unawaited(_loadSuggestions());
    }
  }

  Future<void> _reloadMessages(String chatId) async {
    final api = context.app.api;
    final rows = await api.get('/api/v1/chats/$chatId/messages') as List<dynamic>;
    if (!mounted) return;
    setState(() {
      _messages = rows.whereType<Map<String, dynamic>>().map(ChatMessage.fromJson).toList();
      _error = null;
    });
    _scrollToEnd();
    unawaited(_loadSuggestions());
  }

  Future<void> _loadSuggestions() async {
    final workspace = context.app.workspace;
    if (workspace == null || _activeRunId != null) return;
    final chatId = _chat?.id;
    try {
      final data = await context.app.api.get(
        '/api/v1/suggestions',
        query: <String, String>{'workspace_id': workspace.id, if (chatId != null) 'chat_id': chatId},
      ) as Map<String, dynamic>;
      if (!mounted || _activeRunId != null || data['chat_id'] != _chat?.id) return;
      final rows = (data['suggestions'] as List<dynamic>? ?? []).whereType<String>().toList();
      setState(() => _suggestions = rows);
    } catch (_) {}
  }

  _MentionToken? _activeMentionToken() {
    final text = _controller.text;
    final caret = _controller.selection.base.offset;
    if (caret < 0) return null;
    final end = caret.clamp(0, text.length);
    final before = text.substring(0, end);
    final match = _mentionPattern.firstMatch(before);
    if (match == null) return null;
    final matched = match.group(0)!;
    final start = matched.startsWith('@') ? match.start : match.start + 1;
    return _MentionToken(start: start, end: end, query: match.group(1) ?? '');
  }

  void _closeMentions() {
    _mentionDebounce?.cancel();
    if (_mentionQuery == null && _mentions.isEmpty && !_mentionsLoading && _mentionsError == null) {
      return;
    }
    _mentionRequestId++;
    setState(() {
      _mentionQuery = null;
      _mentions = <MentionItem>[];
      _mentionsLoading = false;
      _mentionsError = null;
      _mentionSelectedIndex = 0;
      _mentionFilter = null;
    });
  }

  void _onComposerChanged(String value) {
    final token = _activeMentionToken();
    if (token == null) {
      _closeMentions();
      setState(() {});
      return;
    }
    if (_menuOpen) {
      setState(() => _menuOpen = false);
    }
    if (_mentionQuery == token.query) {
      setState(() {});
      return;
    }
    _mentionDebounce?.cancel();
    final requestId = ++_mentionRequestId;
    setState(() {
      _mentionQuery = token.query;
      _mentionSelectedIndex = 0;
      _mentionsLoading = true;
      _mentionsError = null;
    });
    _mentionDebounce = Timer(
      const Duration(milliseconds: 160),
      () => _loadMentions(token.query, requestId),
    );
  }

  Future<void> _loadMentions(String query, int requestId) async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final data = await context.app.api.get(
        '/api/v1/workspaces/${workspace.id}/mentions',
        query: <String, String>{'q': query, 'limit': '40'},
      ) as Map<String, dynamic>;
      if (!mounted || requestId != _mentionRequestId || _mentionQuery != query) return;
      final rows = (data['items'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(MentionItem.fromJson)
          .toList();
      setState(() {
        _mentions = rows;
        _mentionsLoading = false;
        _mentionsError = null;
        _mentionSelectedIndex = 0;
      });
    } on ApiException catch (exc) {
      if (!mounted || requestId != _mentionRequestId || _mentionQuery != query) return;
      setState(() {
        _mentionsLoading = false;
        _mentionsError = exc.message;
      });
    } catch (_) {
      if (!mounted || requestId != _mentionRequestId || _mentionQuery != query) return;
      setState(() {
        _mentionsLoading = false;
        _mentionsError = 'Could not load mentions.';
      });
    }
  }

  List<MentionItem> get _visibleMentions {
    final query = _mentionQuery ?? '';
    final order = <MentionType, int>{
      for (var i = 0; i < MentionType.values.length; i++) MentionType.values[i]: i,
    };
    final visible = _mentions.where((item) =>
        (_mentionFilter == null || item.type == _mentionFilter) && item.matches(query)).toList();
    visible.sort((a, b) => order[a.type]!.compareTo(order[b.type]!));
    return visible;
  }

  void _selectMention(MentionItem item) {
    final token = _activeMentionToken();
    final text = _controller.text;
    final start = token?.start ?? text.length;
    final end = token?.end ?? text.length;
    final insertion = '@${item.insertText.replaceFirst('@', '')} ';
    final next = text.substring(0, start) + insertion + text.substring(end);
    _mentionDebounce?.cancel();
    _mentionRequestId++;
    setState(() {
      _controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: start + insertion.length),
      );
      _selectedMentions[item.key] = item;
      _mentionQuery = null;
      _mentions = <MentionItem>[];
      _mentionsLoading = false;
      _mentionsError = null;
      _mentionSelectedIndex = 0;
      _mentionFilter = null;
    });
  }

  void _removeMentionChip(MentionChip chip) {
    setState(() => _selectedMentions.remove(chip.key));
  }

  KeyEventResult _handleComposerKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    final ctrlOrMeta = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if (_mentionQuery == null) {
      if (isEnter && ctrlOrMeta) {
        if (!_sending && _activeRunId == null && _controller.text.trim().isNotEmpty) {
          _send();
        }
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape && _activeRunId != null) {
        _stopRun();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _closeMentions();
      return KeyEventResult.handled;
    }
    final visible = _visibleMentions;
    if (visible.isEmpty) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      setState(() => _mentionSelectedIndex = (_mentionSelectedIndex + 1) % visible.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      setState(() => _mentionSelectedIndex =
          (_mentionSelectedIndex - 1) % visible.length);
      return KeyEventResult.handled;
    }
    if (isEnter || event.logicalKey == LogicalKeyboardKey.tab) {
      _selectMention(visible[_mentionSelectedIndex.clamp(0, visible.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _mentionPanel(bool wide) => AnimatedSize(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        alignment: Alignment.bottomCenter,
        child: _mentionQuery == null
            ? const SizedBox.shrink()
            : MentionAutocompletePanel(
                items: _visibleMentions,
                query: _mentionQuery!,
                loading: _mentionsLoading,
                error: _mentionsError,
                selectedIndex: _mentionSelectedIndex,
                filter: _mentionFilter,
                selectedKeys: _selectedMentions.keys.toSet(),
                onFilterChanged: (type) => setState(() {
                      _mentionFilter = type;
                      _mentionSelectedIndex = 0;
                    }),
                onSelect: _selectMention,
                onClose: _closeMentions,
                onRetry: () {
                  final query = _mentionQuery;
                  if (query == null) return;
                  final requestId = ++_mentionRequestId;
                  setState(() => _mentionsLoading = true);
                  _loadMentions(query, requestId);
                },
                wide: wide,
              ),
      );

  void _showStreamingText(String text) {
    if (!mounted) return;
    setState(() {
      _messages.removeWhere((m) => m.id == _streamingMessageId);
      _messages.add(ChatMessage(
        id: _streamingMessageId,
        chatId: _chat?.id ?? '',
        role: 'assistant',
        content: text,
        status: 'streaming',
        createdAt: DateTime.now(),
      ));
    });
    _scrollToEnd();
  }

  Future<void> _streamRun(AgentRun run, String chatId, AppState app) async {
    var lastEventId = 0;
    for (var attempt = 0; attempt < 3; attempt++) {
      final stream = app.api.streamEvents(
        '/api/v1/agent-runs/${run.id}/events',
        query: {'after': '$lastEventId'},
        lastEventId: lastEventId == 0 ? null : '$lastEventId',
      );
      final completer = Completer<void>();
      var finished = false;
      void finish() {
        if (finished) return;
        finished = true;
        if (!completer.isCompleted) completer.complete();
      }

      void fail(Object error) {
        if (finished) return;
        finished = true;
        if (!completer.isCompleted) completer.completeError(error);
      }

      _runSubscription = stream.listen(
        (event) async {
          if (finished || !mounted) return;
          try {
            final seq = int.tryParse(event.id ?? '') ?? lastEventId + 1;
            if (seq > lastEventId) lastEventId = seq;
            final data = jsonDecode(event.data) as Map<String, dynamic>;
            _progressActivity(event.event, data);
            switch (event.event) {
              case 'assistant.delta':
                final delta = (data['delta'] ?? data['content'])?.toString() ?? '';
                if (delta.isNotEmpty) {
                  _streamedText += delta;
                  _showStreamingText(_streamedText);
                }
              case 'approval.required':
                final approvalId = (data['approval_id'] ?? '').toString();
                final label = (data['name'] ?? data['tool'] ?? 'this action').toString();
                if (approvalId.isNotEmpty) {
                  setState(() {
                    _pendingApprovalId = approvalId;
                    _pendingApprovalLabel = label;
                  });
                }
                await _reloadMessages(chatId);
                finish();
              case 'ui.request':
              case 'ui.response':
                await _reloadMessages(chatId);
              case 'ui.update':
                _applyUiUpdate(data);
              case 'status':
                await _reloadMessages(chatId);
                finish();
              case 'run.status':
                final status = data['status']?.toString();
                if (status == 'queued' || status == 'running') break;
                if (status == 'awaiting_approval' || status == 'awaiting_ui') break;
                if (status == 'failed') {
                  _lastFailedPrompt = _lastSentPrompt;
                  showAppSnackBar(context, 'The run failed. You can retry.', isError: true);
                } else if (status == 'cancelled') {
                  showAppSnackBar(context, 'Run stopped.');
                }
                await _reloadMessages(chatId);
                finish();
              case 'run.finished':
                final status = data['status']?.toString();
                if (status == 'failed') {
                  _lastFailedPrompt = _lastSentPrompt;
                  showAppSnackBar(context, 'The run failed. You can retry.', isError: true);
                } else if (status == 'cancelled') {
                  showAppSnackBar(context, 'Run stopped.');
                }
                await _reloadMessages(chatId);
                finish();
            }
          } catch (error) {
            fail(error);
          }
        },
        onError: fail,
        onDone: finish,
      );
      try {
        await completer.future;
        return;
      } on ApiException catch (exc) {
        if (!exc.isRetryable || attempt == 2 || !mounted) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
      } finally {
        await _runSubscription?.cancel();
        _runSubscription = null;
      }
    }
  }

  Future<void> _stopRun() async {
    final runId = _activeRunId;
    final chatId = _chat?.id;
    if (runId == null) return;
    await _runSubscription?.cancel();
    _runSubscription = null;
    try {
      await context.app.api.post('/api/v1/agent-runs/$runId/cancel');
    } catch (_) {
      if (mounted) {
        showAppSnackBar(context, 'Could not stop the run. Please try again.', isError: true);
      }
      return;
    }
    if (chatId != null) {
      try {
        await _reloadMessages(chatId);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _sending = false;
      _activeRunId = null;
      _activityActive = false;
      _upsertActivity('run', 'Run cancelled', RunActivityStatus.cancelled, kind: 'run');
      _messages.removeWhere((m) => m.id == _streamingMessageId);
    });
    showAppSnackBar(context, 'Run stopped.');
  }

  Future<void> _decideApproval(bool approve) async {
    final approvalId = _pendingApprovalId;
    if (approvalId == null || _approving) return;
    final chatId = _chat?.id;
    setState(() => _approving = true);
    try {
      await context.app.api.post(
        '/api/v1/approvals/$approvalId/decision',
        body: <String, dynamic>{'approve': approve},
      );
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } catch (_) {
      if (mounted) {
        showAppSnackBar(context, 'Could not submit the decision. Please try again.', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _pendingApprovalId = null;
          _pendingApprovalLabel = '';
          _approving = false;
        });
      }
      if (chatId != null) {
        try {
          await _reloadMessages(chatId);
        } catch (_) {}
      }
    }
  }

  /// Posts a dynamic-UI response (contract §5). On success the chat reloads
  /// (answered state + the continued run); on failure the component stays
  /// interactive and the error is shown.
  Future<void> _respondUi(String interactionId, Map<String, dynamic> response) async {
    final chatId = _chat?.id;
    try {
      await context.app.api.post(
        '/api/v1/ui-interactions/$interactionId/response',
        body: <String, dynamic>{'response': response},
      );
      if (chatId != null) {
        try {
          await _reloadMessages(chatId);
        } catch (_) {}
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } catch (_) {
      if (mounted) {
        showAppSnackBar(context, 'Could not submit your response. Please try again.', isError: true);
      }
    }
  }

  /// `ui.update` (contract §3): swap the in-memory role=="ui" message's
  /// context.data for live plan/activity progress — no full reload.
  void _applyUiUpdate(Map<String, dynamic> data) {
    final interactionId = (data['interaction_id'] ?? '').toString();
    final update = data['data'];
    if (interactionId.isEmpty || update is! Map) return;
    if (!mounted) return;
    setState(() {
      _messages = _messages.map((message) {
        if (!message.isUi) return message;
        if ((message.context['interaction_id'] ?? '').toString() != interactionId) return message;
        final contextMap = Map<String, dynamic>.from(message.context);
        contextMap['data'] = Map<String, dynamic>.from(update);
        return ChatMessage(
          id: message.id,
          chatId: message.chatId,
          role: message.role,
          content: message.content,
          status: message.status,
          context: contextMap,
          agentRunId: message.agentRunId,
          createdAt: message.createdAt,
        );
      }).toList();
    });
  }

  void _retryLast() {
    final prompt = _lastFailedPrompt;
    if (prompt == null || _sending || _activeRunId != null) return;
    _controller.text = prompt;
    _send();
  }

  void _upsertActivity(String id, String label, RunActivityStatus status,
      {String detail = '', String kind = ''}) {
    if (!mounted) return;
    setState(() {
      _activityActive = status == RunActivityStatus.running || status == RunActivityStatus.waiting || _activityActive;
      if (status == RunActivityStatus.completed || status == RunActivityStatus.failed || status == RunActivityStatus.cancelled) {
        // keep active true only when there are running entries
      }
      final index = _activityEntries.indexWhere((e) => e.id == id);
      final entry = RunActivityEntry(
        id: id,
        label: label,
        status: status,
        detail: detail,
        kind: kind,
        at: DateTime.now(),
      );
      if (index >= 0) {
        _activityEntries[index] = _activityEntries[index].copyWith(
          label: label,
          status: status,
          detail: detail.isEmpty ? _activityEntries[index].detail : detail,
          kind: kind.isEmpty ? _activityEntries[index].kind : kind,
          at: DateTime.now(),
        );
      } else {
        _activityEntries.add(entry);
        if (_activityEntries.length > 40) {
          _activityEntries.removeRange(0, _activityEntries.length - 40);
        }
      }
      _activityActive = _activityEntries.any((e) =>
          e.status == RunActivityStatus.running || e.status == RunActivityStatus.waiting);
    });
  }

  void _recordActivityEvent(String? type, Map<String, dynamic> data) {
    String label() {
      final value = data['name'] ?? data['tool'] ?? data['label'] ?? data['title'] ?? data['task'] ?? data['component_type'];
      return value?.toString() ?? '';
    }
    final name = label();
    final statusText = data['status']?.toString() ?? '';
    final error = (data['error'] ?? data['message'] ?? '').toString();
    switch (type) {
      case 'run.status':
      case 'run.finished':
        final status = data['status']?.toString() ?? '';
        if (status == 'queued') _upsertActivity('run', 'Request queued', RunActivityStatus.running, kind: 'run');
        if (status == 'running') _upsertActivity('run', 'Working on your request', RunActivityStatus.running, kind: 'run');
        if (status == 'completed' || status == 'succeeded') _upsertActivity('run', 'Response ready', RunActivityStatus.completed, kind: 'run');
        if (status == 'failed') _upsertActivity('run', 'Run failed', RunActivityStatus.failed, detail: error, kind: 'run');
        if (status == 'cancelled') _upsertActivity('run', 'Run cancelled', RunActivityStatus.cancelled, kind: 'run');
        if (status == 'awaiting_approval' || status == 'awaiting_ui') {
          _upsertActivity('run', 'Waiting for your input', RunActivityStatus.waiting, kind: 'run');
        }
        if (status == 'completed' || status == 'succeeded' || status == 'failed' || status == 'cancelled') {
          _activityActive = false;
        }
        return;
      case 'assistant.thinking':
        _upsertActivity('thinking', 'Understanding request', RunActivityStatus.running, kind: 'thinking');
        return;
      case 'assistant.delta':
        _upsertActivity('thinking', 'Generating response', RunActivityStatus.completed, kind: 'thinking');
        _upsertActivity('respond', 'Generating response', RunActivityStatus.running, kind: 'response');
        return;
      case 'tool.started':
        final id = (data['tool_call_id'] ?? data['id'] ?? 'tool:${name.isEmpty ? DateTime.now().microsecondsSinceEpoch : name}').toString();
        _upsertActivity(id, name.isEmpty ? 'Using tool' : 'Using $name', RunActivityStatus.running, kind: 'tool');
        return;
      case 'tool.finished':
        final id = (data['tool_call_id'] ?? data['id'] ?? 'tool:${name.isEmpty ? 'unknown' : name}').toString();
        final failed = statusText == 'failed' || statusText == 'error';
        _upsertActivity(id, name.isEmpty ? (failed ? 'Tool failed' : 'Tool complete') : (failed ? 'Tool failed: $name' : 'Tool complete: $name'),
            failed ? RunActivityStatus.failed : RunActivityStatus.completed,
            detail: failed ? error : '', kind: 'tool');
        return;
      case 'step.started':
      case 'step.progress':
        final id = (data['step_id'] ?? data['id'] ?? 'step:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Working on step' : name, RunActivityStatus.running, detail: (data['detail'] ?? '').toString(), kind: 'step');
        return;
      case 'step.finished':
        final id = (data['step_id'] ?? data['id'] ?? 'step:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Step complete' : name, RunActivityStatus.completed, kind: 'step');
        return;
      case 'step.failed':
        final id = (data['step_id'] ?? data['id'] ?? 'step:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Step failed' : name, RunActivityStatus.failed, detail: error, kind: 'step');
        return;
      case 'subagent.started':
      case 'subagent.progress':
        final id = (data['subagent_id'] ?? data['id'] ?? 'subagent:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Specialist working' : 'Specialist: $name', RunActivityStatus.running, kind: 'subagent');
        return;
      case 'subagent.finished':
        final id = (data['subagent_id'] ?? data['id'] ?? 'subagent:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Specialist complete' : 'Specialist: $name', RunActivityStatus.completed, kind: 'subagent');
        return;
      case 'subagent.failed':
        final id = (data['subagent_id'] ?? data['id'] ?? 'subagent:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Specialist failed' : 'Specialist: $name', RunActivityStatus.failed, detail: error, kind: 'subagent');
        return;
      case 'workflow.started':
      case 'workflow.progress':
        final id = (data['workflow_id'] ?? data['id'] ?? 'workflow:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Workflow running' : 'Workflow: $name', RunActivityStatus.running, kind: 'workflow');
        return;
      case 'workflow.finished':
        final id = (data['workflow_id'] ?? data['id'] ?? 'workflow:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Workflow complete' : 'Workflow: $name', RunActivityStatus.completed, kind: 'workflow');
        return;
      case 'workflow.failed':
        final id = (data['workflow_id'] ?? data['id'] ?? 'workflow:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Workflow failed' : 'Workflow: $name', RunActivityStatus.failed, detail: error, kind: 'workflow');
        return;
      case 'ui.request':
        _upsertActivity('ui', name.isEmpty ? 'Waiting for your input' : 'Input needed: $name', RunActivityStatus.waiting, kind: 'ui');
        return;
      case 'ui.update':
        _upsertActivity('ui-update', 'Updating live view', RunActivityStatus.running, kind: 'ui');
        return;
      case 'artifact.created':
      case 'artifact.version':
        final title = (data['title'] ?? 'artifact').toString();
        _upsertActivity('artifact:${data['artifact_id'] ?? title}', 'Artifact: $title', RunActivityStatus.completed, kind: 'artifact');
        return;
      case 'background_task.started':
      case 'background_task.progress':
        final id = (data['task_id'] ?? data['id'] ?? 'bg:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Background task running' : 'Background: $name', RunActivityStatus.running, kind: 'background');
        return;
      case 'background_task.finished':
        final id = (data['task_id'] ?? data['id'] ?? 'bg:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Background task complete' : 'Background: $name', RunActivityStatus.completed, kind: 'background');
        return;
      case 'background_task.failed':
        final id = (data['task_id'] ?? data['id'] ?? 'bg:$name').toString();
        _upsertActivity(id, name.isEmpty ? 'Background task failed' : 'Background: $name', RunActivityStatus.failed, detail: error, kind: 'background');
        return;
      default:
        return;
    }
  }

  String? _progressActivity(String? type, Map<String, dynamic> data) {
    _recordActivityEvent(type, data);
    String label() {
      final value =
          data['name'] ?? data['tool'] ?? data['label'] ?? data['title'] ?? data['task'];
      return value?.toString() ?? '';
    }
    final status = data['status']?.toString() ?? '';
    switch (type) {
      case 'assistant.thinking':
        return 'Thinking…';
      case 'tool.started':
        final name = label();
        return name.isEmpty ? 'Using a tool…' : 'Using $name…';
      case 'tool.finished':
        final name = label();
        return status == 'failed' ? 'Tool failed: $name' : 'Done: $name';
      case 'step.started':
      case 'step.progress':
        final name = label();
        return name.isEmpty ? 'Working…' : 'Step: $name';
      case 'step.finished':
        return 'Step complete';
      case 'subagent.started':
      case 'subagent.progress':
        final name = label();
        return name.isEmpty ? 'Subagent working…' : 'Subagent: $name';
      case 'subagent.finished':
        return 'Subagent complete';
      case 'workflow.started':
      case 'workflow.progress':
        final name = label();
        return name.isEmpty ? 'Workflow running…' : 'Workflow: $name';
      case 'workflow.finished':
        return 'Workflow complete';
      case 'ui.request':
        final component = data['component_type']?.toString() ?? 'input';
        return 'Agent requested input: $component';
      case 'ui.update':
        return 'Updating live view…';
      case 'artifact.created':
        final title = data['title']?.toString() ?? 'artifact';
        return 'Created artifact: $title';
      case 'artifact.version':
        return 'Artifact updated (v${data['version'] ?? ''})';
      case 'link.created':
        return 'Link added';
      case 'background_task.started':
      case 'background_task.progress':
        final task = label();
        return task.isEmpty ? 'Background task…' : 'Background: $task';
      case 'background_task.finished':
        return 'Background task complete';
      case 'background_task.failed':
        return 'Background task failed';
      case 'step.failed':
        return 'Step failed';
      case 'subagent.failed':
      case 'workflow.failed': {
        final name = label();
        final kind = type == 'subagent.failed' ? 'Subagent' : 'Workflow';
        return name.isEmpty ? '$kind failed' : '$kind failed: $name';
      }
      case 'link.removed':
        return 'Link removed';
      default:
        return null;
    }
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending || _activeRunId != null || _mentionQuery != null) return;
    final app = context.app;
    final workspace = app.workspace;
    if (workspace == null) return;

    final local = ChatMessage(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      chatId: _chat?.id ?? '',
      role: 'user',
      content: text,
      createdAt: DateTime.now(),
    );
    setState(() {
      _sending = true;
      _error = null;
      _streamedText = '';
      _lastFailedPrompt = null;
      _lastSentPrompt = text;
      _pendingApprovalId = null;
      _pendingApprovalLabel = '';
      _approving = false;
      _activityEntries.clear();
      _activityActive = true;
      _messages.add(local);
      _controller.clear();
    });
    _upsertActivity('run', 'Request queued', RunActivityStatus.running, kind: 'run');
    _scrollToEnd();

    Chat? activeChat;
    var posted = false;
    try {
      var chat = _chat;
      if (chat == null) {
        final pendingAgentId = app.pendingAgentId;
        final created = await app.api.post(
          '/api/v1/workspaces/${workspace.id}/chats',
          body: <String, dynamic>{
            'title': text.length > 48 ? '${text.substring(0, 48)}…' : text,
            if (pendingAgentId != null) 'agent_id': pendingAgentId,
          },
        );
        app.pendingAgentId = null;
        chat = Chat.fromJson(created as Map<String, dynamic>);
        _chats = [chat, ..._chats];
        app.notifyChatsChanged();
      }
      activeChat = chat;
      final contextMap = <String, dynamic>{
        if (_contextChips.isNotEmpty) 'labels': _contextChips,
        if (_attachedFiles.isNotEmpty)
          'files': _attachedFiles.map((file) => file.toJson()).toList(),
        if (_selectedMentions.isNotEmpty)
          'mentions': _selectedMentions.values.map((item) => item.toJson()).toList(),
      };
      final runJson = await app.api.post(
        '/api/v1/chats/${chat.id}/messages',
        body: <String, dynamic>{
          'content': text,
          'context': contextMap,
          if (app.selectedProvider != null && app.selectedModel != null)
            'provider': app.selectedProvider,
          if (app.selectedProvider != null && app.selectedModel != null)
            'model': app.selectedModel,
          if (_thinkingLevel != null) 'thinking_level': _thinkingLevel,
        },
      );
      final run = AgentRun.fromJson(runJson as Map<String, dynamic>);
      posted = true;
      app.notifyChatsChanged();
      if (!mounted) return;
      setState(() {
        _chat = chat;
        _activeRunId = run.id;
      });
      await _streamRun(run, chat.id, app);
      if (mounted) {
        try {
          await _reloadMessages(chat.id);
        } catch (_) {}
      }
    } on ApiException catch (exc) {
      if (mounted) {
        setState(() {
          if (!posted) {
            _messages.removeWhere((m) => m.id == local.id);
            _error = exc.message;
            _lastFailedPrompt = text;
          } else {
            _lastFailedPrompt = null;
          }
        });
        showAppSnackBar(
          context,
          posted ? 'The run stopped before it finished.' : exc.message,
          isError: true,
        );
      }
      if (posted && activeChat != null) {
        try {
          await _reloadMessages(activeChat.id);
        } catch (_) {}
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          if (!posted) {
            _messages.removeWhere((m) => m.id == local.id);
            _error = 'Could not send the message. Please try again.';
            _lastFailedPrompt = text;
          } else {
            _lastFailedPrompt = null;
          }
        });
        showAppSnackBar(
          context,
          posted ? 'The run stopped before it finished.' : 'Could not send the message. You can retry.',
          isError: true,
        );
      }
      if (posted && activeChat != null) {
        try {
          await _reloadMessages(activeChat.id);
        } catch (_) {}
      }
    } finally {
      await _runSubscription?.cancel();
      _runSubscription = null;
      if (mounted) {
        setState(() {
          _sending = false;
          _activeRunId = null;
          _activityActive = false;
          _pendingApprovalId = null;
          _pendingApprovalLabel = '';
          _approving = false;
          _messages.removeWhere((m) => m.id == _streamingMessageId);
        });
      }
      unawaited(_loadSuggestions());
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final show = _scroll.position.maxScrollExtent - _scroll.position.pixels > 140;
    if (show != _showScrollDown && mounted) setState(() => _showScrollDown = show);
  }

  void _scrollToLatest() {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOut,
    );
  }

  Future<void> _addContext() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final rows = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/knowledge-sources') as List<dynamic>;
      final sources = rows.whereType<Map<String, dynamic>>().map(KnowledgeSource.fromJson).toList();
      if (!mounted) return;
      final selected = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Attach context label'),
          content: sources.isEmpty
              ? const Text('No knowledge sources yet. Create one in the Knowledge tab first.')
              : SizedBox(
                  width: 320,
                  child: ListView(
                    shrinkWrap: true,
                    children: sources
                        .map((source) => ListTile(
                              title: Text(source.name),
                              subtitle: Text(source.provider),
                              onTap: () => Navigator.of(dialogContext).pop(source.name),
                            ))
                        .toList(),
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
      if (selected != null && !_contextChips.contains(selected)) {
        setState(() => _contextChips.add(selected));
      }
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  static const List<MessagingMenuItem> _contextItems = <MessagingMenuItem>[
    MessagingMenuItem(id: 'projects', label: 'Projects', icon: Icons.grid_view_outlined),
    MessagingMenuItem(id: 'connectors', label: 'Connectors', icon: Icons.hub_outlined),
    MessagingMenuItem(id: 'artifacts', label: 'Artifacts', icon: Icons.auto_awesome_motion, trailingChevron: false),
    MessagingMenuItem(
      id: 'your_files',
      label: 'Your files',
      icon: Icons.description_outlined,
      trailingChevron: false,
      trailingChevrons: true,
    ),
    MessagingMenuItem(id: 'attach_files', label: 'Attach files', icon: Icons.attach_file, trailingChevron: false),
  ];

  static const List<MessagingChoice> _connectorChoices = <MessagingChoice>[
    MessagingChoice(id: 'gmail', label: 'Gmail', icon: Icons.mail, letter: 'M', color: Color(0xFFEA4335)),
    MessagingChoice(id: 'slack', label: 'Slack', icon: Icons.tag, letter: '#', color: Color(0xFF36C5F0)),
    MessagingChoice(id: 'google_maps', label: 'Google Maps Platform', icon: Icons.place, color: Color(0xFFEA4335)),
    MessagingChoice(id: 'google_drive', label: 'Google Drive', icon: Icons.change_history, color: Color(0xFF34A853)),
    MessagingChoice(id: 'firecrawl', label: 'Firecrawl', icon: Icons.local_fire_department, color: Color(0xFFFF5E1C)),
    MessagingChoice(id: 'google_search_console', label: 'Google Search Console', icon: Icons.search, letter: 'G', color: Color(0xFF4285F4)),
  ];

  List<MessagingChoice> get _visibleConnectorChoices {
    final query = _submenuSearchController.text.trim().toLowerCase();
    if (query.isEmpty) return _connectorChoices;
    return _connectorChoices.where((item) => item.label.toLowerCase().contains(query)).toList();
  }

  List<MessagingChoice> get _visibleProjectChoices {
    final query = _submenuSearchController.text.trim().toLowerCase();
    final rows = _chats
        .where((chat) => query.isEmpty || chat.title.toLowerCase().contains(query))
        .map(
          (chat) => MessagingChoice(
            id: chat.id,
            label: chat.title,
            icon: Icons.diamond_outlined,
            color: Colors.white70,
          ),
        )
        .toList();
    return rows;
  }

  List<MessagingMenuItem> get _visibleContextItems {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return _contextItems;
    return _contextItems.where((item) => item.label.toLowerCase().contains(query)).toList();
  }

  void _toggleMenu() {
    _closeMentions();
    setState(() {
      _menuOpen = !_menuOpen;
      _submenu = null;
      _searchController.clear();
      _submenuSearchController.clear();
    });
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() {
      _toastText = text;
      _toastVisible = true;
    });
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toastVisible = false);
    });
  }

  String _mimeFor(String name) {
    switch (name.split('.').last.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'gif':
        return 'image/gif';
      case 'pdf':
        return 'application/pdf';
      case 'txt':
      case 'md':
        return 'text/plain';
      case 'json':
        return 'application/json';
      case 'csv':
        return 'text/csv';
      case 'mp4':
        return 'video/mp4';
      case 'mp3':
        return 'audio/mpeg';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _attachFiles() async {
    final app = context.app;
    final workspace = app.workspace;
    if (workspace == null) {
      showAppSnackBar(context, 'Select a workspace before attaching files.', isError: true);
      return;
    }
    final result = await FilePicker.pickFiles(allowMultiple: true, withData: true);
    if (result == null || result.files.isEmpty || !mounted) return;
    var uploaded = 0;
    String? firstError;
    for (final file in result.files) {
      try {
        final bytes = await file.xFile.readAsBytes();
        final staged = await uploadDynamicFile(
          context,
          filename: file.name,
          bytes: bytes,
          mimeType: _mimeFor(file.name),
        );
        _attachedFiles.removeWhere((item) => item.name == staged.name);
        _attachedFiles.add(staged);
        uploaded++;
        if (!_contextChips.contains(file.name)) _contextChips.add(file.name);
      } on ApiException catch (exc) {
        firstError ??= exc.message;
      } catch (_) {
        firstError ??= 'Could not attach ${file.name}.';
      }
    }
    if (!mounted) return;
    if (uploaded > 0) {
      setState(() {});
      _showToast('$uploaded file${uploaded == 1 ? '' : 's'} attached');
    }
    if (firstError != null) {
      showAppSnackBar(context, firstError, isError: true);
    }
  }

  void _onContextTap(String id) {
    if (id == 'attach_files') {
      setState(() {
        _menuOpen = false;
        _submenu = null;
      });
      _attachFiles();
      return;
    }
    if (id == 'projects' || id == 'connectors') {
      setState(() {
        _submenu = id;
        _submenuSearchController.clear();
      });
      return;
    }
    if (id == 'artifacts') {
      setState(() {
        _menuOpen = false;
        _submenu = null;
      });
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => const ArtifactsScreen(),
      ));
      return;
    }
    setState(() {
      _menuOpen = false;
      _submenu = null;
    });
    if (id == 'your_files') {
      widget.onOpenFiles?.call();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _onChoiceTap(String id) {
    if (_submenu == 'projects') {
      final match = _chats.where((chat) => chat.id == id).toList();
      setState(() {
        _menuOpen = false;
        _submenu = null;
      });
      if (match.isNotEmpty) _selectChat(match.first);
      return;
    }
    setState(() {
      _menuOpen = false;
      _submenu = null;
    });
    widget.onOpenConnectors?.call();
  }

  String _chatTime() {
    final times = _messages.map((message) => message.createdAt).whereType<DateTime>().toList();
    if (times.length < 2) return 'just now';
    final diff = times.last.difference(times.first);
    if (diff.inMinutes < 1) return 'under a minute';
    if (diff.inHours < 1) return '${diff.inMinutes}m ${diff.inSeconds % 60}s';
    if (diff.inDays < 1) return '${diff.inHours}h ${diff.inMinutes % 60}m';
    return '${diff.inDays}d ${diff.inHours % 24}h';
  }

  Future<void> _updateActiveChat({
    String? title,
    bool? pinned,
    bool? archived,
    String? icon,
  }) async {
    final chat = _chat;
    if (chat == null) {
      showAppSnackBar(context, 'Start a chat before changing its settings.');
      return;
    }
    try {
      final updated = await context.app.updateChat(
        chat.id,
        title: title,
        pinned: pinned,
        archived: archived,
        icon: icon,
      );
      if (!mounted) return;
      setState(() {
        _chat = updated;
        final index = _chats.indexWhere((item) => item.id == updated.id);
        if (index >= 0) _chats[index] = updated;
      });
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _renameActiveChat() async {
    final chat = _chat;
    if (chat == null) return;
    final controller = TextEditingController(text: chat.title);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF222222),
        title: const Text('Rename chat', style: TextStyle(color: Colors.white)),
        content: TextField(controller: controller, style: const TextStyle(color: Colors.white)),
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
    if (saved == true && controller.text.trim().isNotEmpty) {
      await _updateActiveChat(title: controller.text.trim());
    }
  }

  Future<void> _changeActiveIcon() async {
    final labels = <String, String>{
      'pin': 'Pinned',
      'rocket': 'Launch',
      'clapperboard': 'Video',
      'chart': 'Analytics',
      'brain': 'Ideas',
      'palette': 'Design',
    };
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        backgroundColor: const Color(0xFF222222),
        title: const Text('Change icon', style: TextStyle(color: Colors.white)),
        children: labels.entries
            .map(
              (entry) => SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(entry.key),
                child: Row(
                  children: [
                    ChatIcon(entry.key, size: 24),
                    const SizedBox(width: 12),
                    Text(entry.value, style: const TextStyle(color: Colors.white, fontSize: 14)),
                  ],
                ),
              ),
            )
            .toList(),
      ),
    );
    if (choice != null) await _updateActiveChat(icon: choice);
  }

  Future<void> _deleteActiveChat() async {
    final chat = _chat;
    if (chat == null) return;
    final confirmed = await confirmDialog(
      context,
      title: 'Delete "${chat.title}"?',
      message: 'This chat and its messages will be removed.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.deleteChat(chat.id);
      if (mounted) Navigator.of(context).maybePop();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  void _showMessageDetails() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => MessageDetailsSheet(
        chatTime: _chatTime(),
        messageCount: _messages.length,
        onAction: (label) {
          Navigator.of(context).maybePop();
          if (label == 'All messages (${_messages.length})') {
            showAppSnackBar(context, 'Showing all ${_messages.length} messages in this chat.');
          }
        },
      ),
    );
  }

  void _showContextSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (sheetContext, setSheetState) => ContextSheet(
          attachedFiles: List<StagedFile>.unmodifiable(_attachedFiles),
          contextLabels: List<String>.unmodifiable(_contextChips),
          onRemoveFile: (file) {
            setState(() {
              _attachedFiles.removeWhere((item) => item == file);
              _contextChips.remove(file.name);
            });
            setSheetState(() {});
          },
          onRemoveLabel: (label) {
            setState(() {
              _contextChips.remove(label);
              _attachedFiles.removeWhere((item) => item.name == label);
            });
            setSheetState(() {});
          },
          onAction: (label) {
            Navigator.of(context).maybePop();
            if (label == 'Attach files') {
              _attachFiles();
            } else if (label == 'Add context') {
              widget.onOpenFiles?.call();
            }
          },
        ),
      ),
    );
  }

  Future<void> _handleChatSetting(String label) async {
    Navigator.of(context).maybePop();
    if (label == 'Pin chat' || label == 'Unpin chat') {
      await _updateActiveChat(pinned: label == 'Pin chat');
    } else if (label == 'Rename') {
      await _renameActiveChat();
    } else if (label == 'Change icon') {
      await _changeActiveIcon();
    } else if (label == 'Archive' || label == 'Unarchive') {
      await _updateActiveChat(archived: label == 'Archive');
    } else if (label == 'Delete') {
      await _deleteActiveChat();
    }
  }

  void _showChatSettings() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => ChatSettingsSheet(
        pinned: _chat?.pinned ?? false,
        archived: _chat?.archived ?? false,
        onAction: _handleChatSetting,
      ),
    );
  }

  void _onSuggestion(String text) {
    _controller.text = text;
    _send();
  }

  void _useDraftText(String text) {
    if (!mounted) return;
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    showAppSnackBar(context, 'Message inserted into the composer.');
  }

  void _editMessage(ChatMessage message) {
    if (_sending || _activeRunId != null) return;
    _controller.text = message.content;
    _controller.selection = TextSelection.collapsed(offset: _controller.text.length);
    _composerFocus.requestFocus();
    showAppSnackBar(context, 'Message loaded for editing.');
  }

  void _regenerateFromAssistant(int assistantIndex) {
    if (_sending || _activeRunId != null) return;
    String? prompt;
    for (var i = assistantIndex - 1; i >= 0; i--) {
      final m = _messages[i];
      if (m.role == 'user' && m.content.trim().isNotEmpty) {
        prompt = m.content.trim();
        break;
      }
    }
    if (prompt == null) {
      showAppSnackBar(context, 'No user message to regenerate from.', isError: true);
      return;
    }
    _controller.text = prompt;
    _send();
  }

  Widget _messageTile(int index) {
    final message = _messages[index];
    final Widget child;
    if (message.role == 'user') {
      child = UserMessageBubble(message: message, onEdit: () => _editMessage(message));
    } else if (message.isUi) {
      final interaction = UIInteraction.fromMessageContext(message.context);
      child = DynamicComponent(
        spec: DynamicComponentSpec(
          id: interaction.id,
          componentType: interaction.componentType,
          data: interaction.data,
          prompt: interaction.prompt,
          status: interaction.status,
          response: interaction.response,
          onRespond: (response) => _respondUi(interaction.id, response),
        ),
      );
    } else if (message.isTool) {
      final first = message.content.split('\n').first.trim();
      final label = first.isEmpty
          ? 'Updated the workspace'
          : first.length > 84
              ? '${first.substring(0, 81)}…'
              : first;
      child = StatusUpdateRow(text: label, detail: message.content);
    } else {
      final isLatestAssistant = !_messages.skip(index + 1).any((m) => m.role == 'assistant' && !m.isUi);
      child = AssistantMessageBlock(
        message: message,
        onMore: _showMessageDetails,
        onUseText: _useDraftText,
        onRegenerate: () => _regenerateFromAssistant(index),
        isLatest: isLatestAssistant,
        streaming: _sending && message.id == _streamingMessageId,
      );
    }
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (reduceMotion) return child;
    return TweenAnimationBuilder<double>(
      key: ValueKey('msg-${message.id}'),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, value, c) => Opacity(
        opacity: value,
        child: Transform.translate(offset: Offset(0, (1 - value) * 6), child: c),
      ),
      child: child,
    );
  }

  Widget _wideMessages() {
    if (_loading && _messages.isEmpty) {
      return const LoadingView(label: 'Loading conversation…');
    }
    if (_messages.isEmpty) {
      return const EmptyState(
        icon: Icons.auto_awesome,
        title: 'Start a new chat',
        message: 'Ask a question. Agents and their tools are configured in the Agents tab.',
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      itemCount: _messages.length + (_sending ? 1 : 0),
      itemBuilder: (context, index) {
        final Widget tile;
        if (index == _messages.length) {
          tile = const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          );
        } else {
          tile = _messageTile(index);
        }
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: tile,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final conversation = Column(
      children: [
        if (_error != null)
          Container(
            width: double.infinity,
            color: AppColors.danger.withOpacity(0.12),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Expanded(child: Text(_error!, style: const TextStyle(color: AppColors.danger, fontSize: 12))),
                if (_lastFailedPrompt != null && !_sending)
                  TextButton(onPressed: _retryLast, child: const Text('Retry')),
              ],
            ),
          ),
        Expanded(child: _wideMessages()),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 888),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_sending || _activityEntries.isNotEmpty)
                  RunActivityTimeline(entries: List<RunActivityEntry>.unmodifiable(_activityEntries), active: _activityActive || _sending),
                if (_pendingApprovalId != null)
                  _ApprovalBanner(
                    label: _pendingApprovalLabel,
                    busy: _approving,
                    onApprove: () => _decideApproval(true),
                    onDeny: () => _decideApproval(false),
                  ),
                if (_suggestions.isNotEmpty && !_sending && _activeRunId == null && _mentionQuery == null)
                  SuggestionChips(suggestions: _suggestions, onTap: _onSuggestion),
                _mentionPanel(true),
                Composer(
                  controller: _controller,
                  focusNode: _composerFocus,
                  onSend: _send,
                  onAddContext: _addContext,
                  onAttachFiles: _attachFiles,
                  onOpenArtifacts: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => const ArtifactsScreen()),
                  ),
                  onChanged: _onComposerChanged,
                  onKeyEvent: _handleComposerKey,
                  sending: _sending,
                  canStop: _activeRunId != null,
                  onStop: _activeRunId == null ? null : _stopRun,
                  chips: _contextChips,
                  onRemoveChip: (chip) => setState(() {
                        _contextChips.remove(chip);
                        _attachedFiles.removeWhere((file) => file.name == chip);
                      }),
                  mentionChips: _selectedMentions.values.map(MentionChip.fromItem).toList(),
                  onRemoveMention: _removeMentionChip,
                  activatedModels: context.app.activatedModels,
                  selectedProvider: context.app.selectedProvider,
                  selectedModel: context.app.selectedModel,
                  onModelChanged: (model) => context.app.selectModel(model.provider, model.modelId),
                  thinkingLevel: _thinkingLevel,
                  onThinkingChanged: (level) => setState(() => _thinkingLevel = level),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    if (!wide) {
      final title = _chat?.title ?? 'New chat';
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            SafeArea(
              child: Column(
                children: [
                  MessagingTopBar(
                    title: title,
                    onClose: () => Navigator.of(context).maybePop(),
                    onTitleTap: _showChatSettings,
                    onContextTap: _showContextSheet,
                  ),
                  if (_error != null)
                    Container(
                      width: double.infinity,
                      color: AppColors.danger.withOpacity(0.12),
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text(_error!, style: TextStyle(color: AppColors.danger, fontSize: 12)),
                    ),
                  Expanded(
                    child: _loading && _messages.isEmpty
                        ? const LoadingView(label: 'Loading conversation…')
                        : _messages.isEmpty
                            ? const EmptyState(
                                icon: Icons.auto_awesome,
                                title: 'Start a new chat',
                                message: 'Ask anything to create a real run.',
                              )
                            : ListView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
                                itemCount: _messages.length + (_sending ? 1 : 0),
                                itemBuilder: (context, index) {
                                  if (index == _messages.length) {
                                    return const Padding(
                                      padding: EdgeInsets.all(12),
                                      child: Center(
                                        child: CircularProgressIndicator(strokeWidth: 2),
                                      ),
                                    );
                                  }
                                  return _messageTile(index);
                                },
                              ),
                  ),
                  if (_lastFailedPrompt != null && !_sending)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _retryLast,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry last message'),
                        ),
                      ),
                    ),
                  if (_sending || _activityEntries.isNotEmpty)
                    RunActivityTimeline(entries: List<RunActivityEntry>.unmodifiable(_activityEntries), active: _activityActive || _sending),
                  if (_pendingApprovalId != null)
                    _ApprovalBanner(
                      label: _pendingApprovalLabel,
                      busy: _approving,
                      onApprove: () => _decideApproval(true),
                      onDeny: () => _decideApproval(false),
                    ),
                  if (_suggestions.isNotEmpty && !_sending && _activeRunId == null && _mentionQuery == null)
                    SuggestionChips(suggestions: _suggestions, onTap: _onSuggestion),
                  _mentionPanel(false),
                  MessagingComposer(
                    controller: _controller,
                    focusNode: _composerFocus,
                    onSend: _send,
                    onToggleMenu: _toggleMenu,
                    onChanged: _onComposerChanged,
                    onKeyEvent: _handleComposerKey,
                    chips: _contextChips,
                    onRemoveChip: (chip) => setState(() {
                      _contextChips.remove(chip);
                      _attachedFiles.removeWhere((file) => file.name == chip);
                    }),
                    mentionChips: _selectedMentions.values.map(MentionChip.fromItem).toList(),
                    onRemoveMention: _removeMentionChip,
                    activatedModels: context.app.activatedModels,
                    selectedProvider: context.app.selectedProvider,
                    selectedModel: context.app.selectedModel,
                    onModelChanged: (model) => context.app.selectModel(model.provider, model.modelId),
                    thinkingLevel: _thinkingLevel,
                    onThinkingChanged: (level) => setState(() => _thinkingLevel = level),
                    menuOpen: _menuOpen,
                    sending: _sending,
                    canStop: _activeRunId != null,
                    onStop: _activeRunId == null ? null : _stopRun,
                  ),
                ],
              ),
            ),
            if (_showScrollDown && !_menuOpen && _mentionQuery == null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 152,
                child: Center(
                  child: InkWell(
                    onTap: _scrollToLatest,
                    borderRadius: BorderRadius.circular(21),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: const Color(0xFF2A2A2E),
                        shape: BoxShape.circle,
                        border: Border.all(color: const Color(0xFF5A5A5A)),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      alignment: Alignment.center,
                      child: const Icon(Icons.arrow_downward, size: 19, color: Colors.white),
                    ),
                  ),
                ),
              ),
            if (_menuOpen)
              Positioned(
                left: 16,
                right: 16,
                bottom: 82,
                child: Center(
                  child: _submenu == null
                      ? ContextMenuOverlay(
                          searchController: _searchController,
                          onSearchChanged: (_) => setState(() {}),
                          items: _visibleContextItems,
                          highlightedId: 'projects',
                          onTap: _onContextTap,
                        )
                      : SelectionMenuOverlay(
                          hint: _submenu == 'projects' ? 'Search projects...' : 'Search connectors...',
                          searchController: _submenuSearchController,
                          onSearchChanged: (_) => setState(() {}),
                          onBack: () => setState(() {
                            _submenu = null;
                            _submenuSearchController.clear();
                          }),
                          items: _submenu == 'projects'
                              ? _visibleProjectChoices
                              : _visibleConnectorChoices,
                          highlightedId: _submenu == 'projects' && _chats.isNotEmpty
                              ? _chats.first.id
                              : '',
                          onTap: _onChoiceTap,
                        ),
                ),
              ),
            if (_toastVisible)
              Positioned(
                left: 0,
                right: 0,
                bottom: 108,
                child: Center(child: SavedToast(text: _toastText)),
              ),
          ],
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: InkWell(
          onTap: _chat == null ? null : _showChatSettings,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _chat?.title ?? 'New chat',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_chat != null) ...[
                  const SizedBox(width: 4),
                  const Icon(Icons.keyboard_arrow_down, size: 18, color: AppColors.muted),
                ],
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Context and attachments',
            onPressed: _showContextSheet,
            icon: Badge(
              isLabelVisible: _attachedFiles.isNotEmpty || _contextChips.isNotEmpty,
              label: Text('${_attachedFiles.length + _contextChips.length}'),
              child: const Icon(Icons.attach_file),
            ),
          ),
          if (_chat != null)
            IconButton(
              tooltip: 'Chat settings',
              onPressed: _showChatSettings,
              icon: const Icon(Icons.tune),
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Row(
        children: [
          SizedBox(
            width: 280,
            child: DecoratedBox(
              decoration: const BoxDecoration(color: AppColors.surface),
              child: _ChatListPane(
                chats: _chats,
                selectedId: _chat?.id,
                onSelect: _selectChat,
                onNew: _startNewChat,
              ),
            ),
          ),
          const VerticalDivider(width: 1),
          Expanded(child: conversation),
        ],
      ),
    );
  }
}

class _ChatListPane extends StatelessWidget {
  const _ChatListPane({
    required this.chats,
    required this.selectedId,
    required this.onSelect,
    required this.onNew,
  });

  final List<Chat> chats;
  final String? selectedId;
  final ValueChanged<Chat> onSelect;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onNew,
              icon: const Icon(Icons.add),
              label: const Text('New chat'),
            ),
          ),
        ),
        Expanded(
          child: chats.isEmpty
              ? EmptyState(icon: Icons.chat_bubble_outline, title: 'No chats', message: 'Start one to begin.')
              : ListView.separated(
                  itemCount: chats.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final chat = chats[index];
                    return ListTile(
                      selected: chat.id == selectedId,
                      selectedTileColor: AppColors.accent.withOpacity(0.10),
                      leading: ChatIcon(chat.icon, size: 22),
                      title: Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: chat.pinned
                          ? const Icon(Icons.push_pin, size: 14, color: AppColors.accent)
                          : null,
                      onTap: () => onSelect(chat),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
