import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;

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
import '../../widgets/messaging.dart';
import '../../widgets/activity_timeline.dart';
import '../artifacts/artifacts_screen.dart';
import 'components/chat_header.dart';
import 'components/conversation_message.dart';
import 'components/agent_activity_summary.dart';
import 'components/chat_composer.dart';
import 'components/turn_activity_sheet.dart';
import 'components/model_selection_sheet.dart';
import 'components/thinking_effort_sheet.dart';
import 'components/permissions_sheet.dart';
import 'components/attachment_action_sheet.dart';
import 'components/artifact_viewer.dart';
import 'components/artifact_attachment.dart';
import 'dynamic_ui/dynamic_component.dart';
import 'mentions/mention_models.dart';
import 'mentions/mention_panel.dart';
import 'dynamic_ui/widgets/upload_support.dart';
import 'rich/content_blocks.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    required this.revision,
    this.onOpenProjects,
    this.onOpenConnectors,
    this.onOpenFiles,
    this.selectedChatId,
    this.onSelectChat,
    this.onNewChat,
    this.drawer,
    super.key,
  });

  final int revision;
  final String? selectedChatId;
  final ValueChanged<String>? onSelectChat;
  final VoidCallback? onNewChat;
  final Widget? drawer;
  final VoidCallback? onOpenProjects;
  final VoidCallback? onOpenConnectors;
  final VoidCallback? onOpenFiles;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _controller = TextEditingController();
  final _composerFocus = FocusNode();
  final _scroll = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final List<String> _contextChips = <String>[];
  final List<StagedFile> _attachedFiles = <StagedFile>[];
  final Map<String, MentionItem> _selectedMentions = <String, MentionItem>{};
  final RegExp _mentionPattern = RegExp(r'(?:^|[\s(])@([^\s@]{0,60})$');
  Timer? _toastTimer;
  Timer? _mentionDebounce;
  String? _mentionQuery;
  MentionType? _mentionFilter;
  String? _thinkingLevel;
  List<MentionItem> _mentions = <MentionItem>[];
  bool _mentionsLoading = false;
  String? _mentionsError;
  int _mentionSelectedIndex = 0;
  int _mentionRequestId = 0;
  bool _menuOpen = false;
  String? _submenu;
  String? _selectedChatId;
  List<Chat> _chats = <Chat>[];
  Chat? _chat;
  List<ChatMessage> _messages = <ChatMessage>[];
  bool _loading = true;
  bool _sending = false;
  String? _error;
  int? _lastRevision;
  String? _queuedPrompt;
  String? _pendingChatId;
  bool _pendingNewChat = false;
  String? _externalChatId;
  List<RunActivityEntry> _activityEntries = <RunActivityEntry>[];
  bool _activityActive = false;
  String? _pendingApprovalId;
  String _pendingApprovalLabel = '';
  bool _approving = false;
  String? _lastFailedPrompt;
  String? _lastSentPrompt;
  String? _streamedText;
  StreamSubscription<dynamic>? _runSubscription;
  String? _activeRunId;
  List<String> _suggestions = <String>[];
  bool _showScrollDown = false;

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
    _externalChatId = widget.selectedChatId;
    _scroll.addListener(_onScroll);
    _loadChats();
    context.app.loadActivatedModels();
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedChatId != null && widget.selectedChatId != _externalChatId) {
      _externalChatId = widget.selectedChatId;
      final match = _chats.where((chat) => chat.id == widget.selectedChatId).toList();
      if (match.isNotEmpty) {
        _selectChat(match.first);
      } else {
        _openChatById(widget.selectedChatId!);
      }
      return;
    }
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
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadChats() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    setState(() => _loading = true);
    try {
      final rows = await context.app.api.get(
        '/api/v1/workspaces/${workspace.id}/chats',
        query: {'limit': '50'},
      ) as List<dynamic>;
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
      _externalChatId = null;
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
    widget.onSelectChat?.call(chat.id);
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
    return _MentionToken(start: start, end: end, query: match.group(1)!);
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
      if (!mounted || requestId != _mentionRequestId || _mentionQuery != query) return;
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
        _mentionsError = null;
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
    final ctrlOrMeta = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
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
      setState(() => _mentionSelectedIndex = (_mentionSelectedIndex - 1) % visible.length);
      return KeyEventResult.handled;
    }
    if (isEnter || event.logicalKey == LogicalKeyboardKey.tab) {
      _selectMention(visible[_mentionSelectedIndex.clamp(0, visible.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _mentionPanel(bool wide) {
    if (_mentionQuery == null) return const SizedBox.shrink();
    return MentionAutocompletePanel(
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
    );
  }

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
            _recordActivityEvent(event.event, data);
            switch (event.event) {
              case 'assistant.delta':
                final delta = (data['delta'] ?? data['content'])?.toString() ?? '';
                if (delta.isNotEmpty) {
                  _streamedText = (_streamedText ?? '') + delta;
                  _showStreamingText(_streamedText!);
                }
                break;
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
                break;
              case 'ui.request':
              case 'ui.response':
                await _reloadMessages(chatId);
                break;
              case 'ui.update':
                _applyUiUpdate(data);
                break;
              case 'status':
                await _reloadMessages(chatId);
                finish();
                break;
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
                break;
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
                break;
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
    _settleActivities(RunActivityStatus.cancelled);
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
      {String detail = '', String kind = '', int? durationMs, String? error, VoidCallback? onRetry}) {
    if (!mounted) return;
    setState(() {
      _activityActive = status == RunActivityStatus.running ||
          status == RunActivityStatus.waiting || _activityActive;
      final index = _activityEntries.indexWhere((e) => e.id == id);
      final entry = RunActivityEntry(
        id: id,
        label: label,
        status: status,
        detail: detail,
        kind: kind,
        at: DateTime.now(),
        durationMs: durationMs,
        error: error,
        onRetry: onRetry,
      );
      if (index >= 0) {
        _activityEntries[index] = _activityEntries[index].copyWith(
          label: label,
          status: status,
          detail: detail.isEmpty ? _activityEntries[index].detail : detail,
          kind: kind.isEmpty ? _activityEntries[index].kind : kind,
          at: DateTime.now(),
          durationMs: durationMs ?? _activityEntries[index].durationMs,
          error: error ?? _activityEntries[index].error,
          onRetry: onRetry ?? _activityEntries[index].onRetry,
        );
      } else {
        _activityEntries.add(entry);
        if (_activityEntries.length > 40) {
          _activityEntries.removeRange(0, _activityEntries.length - 40);
        }
      }
      _activityActive = _activityEntries.any((e) =>
          e.status == RunActivityStatus.running ||
          e.status == RunActivityStatus.waiting);
    });
  }

  void _settleActivities(RunActivityStatus status, {String? error}) {
    if (!mounted) return;
    if (!_activityEntries.any((entry) =>
        entry.status == RunActivityStatus.running ||
        entry.status == RunActivityStatus.waiting)) {
      return;
    }
    setState(() {
      for (var i = 0; i < _activityEntries.length; i++) {
        final entry = _activityEntries[i];
        if (entry.status != RunActivityStatus.running &&
            entry.status != RunActivityStatus.waiting) {
          continue;
        }
        final label = entry.kind == 'response' &&
                status == RunActivityStatus.completed
            ? 'Response ready'
            : entry.label;
        _activityEntries[i] = entry.copyWith(
          label: label,
          status: status,
          error: status == RunActivityStatus.failed
              ? (error ?? entry.error)
              : entry.error,
        );
      }
      _activityActive = false;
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
        if (status == 'completed' || status == 'succeeded') {
          _upsertActivity('run', 'Response ready', RunActivityStatus.completed, kind: 'run');
          _settleActivities(RunActivityStatus.completed);
        }
        if (status == 'failed') {
          _upsertActivity('run', 'Run failed', RunActivityStatus.failed, detail: error, kind: 'run', error: error);
          _settleActivities(RunActivityStatus.failed, error: error);
        }
        if (status == 'cancelled') {
          _upsertActivity('run', 'Run cancelled', RunActivityStatus.cancelled, kind: 'run');
          _settleActivities(RunActivityStatus.cancelled);
        }
        if (status == 'awaiting_approval' || status == 'awaiting_ui') {
          _upsertActivity('run', 'Waiting for your input', RunActivityStatus.waiting, kind: 'ui');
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
            detail: failed ? error : '', kind: 'tool', error: failed ? error : null);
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
        _upsertActivity(id, name.isEmpty ? 'Step failed' : name, RunActivityStatus.failed, detail: error, kind: 'step', error: error);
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
        _upsertActivity(id, name.isEmpty ? 'Specialist failed' : 'Specialist: $name', RunActivityStatus.failed, detail: error, kind: 'subagent', error: error);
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
        _upsertActivity(id, name.isEmpty ? 'Workflow failed' : 'Workflow: $name', RunActivityStatus.failed, detail: error, kind: 'workflow', error: error);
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
        _upsertActivity(id, name.isEmpty ? 'Background task failed' : 'Background: $name', RunActivityStatus.failed, detail: error, kind: 'workflow', error: error);
        return;
      default:
        return;
    }
  }

  String? _progressActivity(String? type, Map<String, dynamic> data) {
    _recordActivityEvent(type, data);
    String label() {
      final value = data['name'] ?? data['tool'] ?? data['label'] ?? data['title'] ?? data['task'];
      return value?.toString() ?? '';
    }
    final status = data['status']?.toString() ?? '';
    switch (type) {
      case 'assistant.thinking': return 'Thinking…';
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
      case 'step.finished': return 'Step complete';
      case 'subagent.started':
      case 'subagent.progress':
        final name = label();
        return name.isEmpty ? 'Subagent working…' : 'Subagent: $name';
      case 'subagent.finished': return 'Subagent complete';
      case 'workflow.started':
      case 'workflow.progress':
        final name = label();
        return name.isEmpty ? 'Workflow running…' : 'Workflow: $name';
      case 'workflow.finished': return 'Workflow complete';
      case 'ui.request':
        final component = data['component_type']?.toString() ?? 'input';
        return 'Agent requested input: $component';
      case 'ui.update': return 'Updating live view…';
      case 'artifact.created':
        final title = data['title']?.toString() ?? 'artifact';
        return 'Created artifact: $title';
      case 'artifact.version': return 'Artifact updated (v${data['version'] ?? ''})';
      case 'link.created': return 'Link added';
      case 'background_task.started':
      case 'background_task.progress':
        final task = label();
        return task.isEmpty ? 'Background task…' : 'Background: $task';
      case 'background_task.finished': return 'Background task complete';
      case 'background_task.failed': return 'Background task failed';
      case 'step.failed': return 'Step failed';
      case 'subagent.failed':
      case 'workflow.failed':
        final name = label();
        final kind = type == 'subagent.failed' ? 'Subagent' : 'Workflow';
        return name.isEmpty ? '$kind failed' : '$kind failed: $name';
      case 'link.removed': return 'Link removed';
      default: return null;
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
      if (posted) {
        _settleActivities(RunActivityStatus.failed);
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
          posted ? 'The run stopped before it finished.' : 'Could not send the message. You can try again.',
          isError: true,
        );
      }
      if (posted) {
        _settleActivities(RunActivityStatus.failed);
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
        _settleActivities(RunActivityStatus.completed);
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

  Widget _buildMessageTile(int index) {
    final message = _messages[index];
    final Widget child;
    if (message.role == 'user') {
      child = ConversationMessage(
        message: message.content,
        role: message.role,
        onEdit: () => _editMessage(message),
        onCopy: () => _copy(context, message.content),
        isLatest: index == _messages.length - 1,
        streaming: _sending && message.id == _streamingMessageId,
      );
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
      final label = first.isEmpty ? 'Updated the workspace' : first.length > 84 ? '${first.substring(0, 81)}…' : first;
      child = StatusUpdateRow(text: label, detail: message.content);
    } else {
      final isLatestAssistant = !_messages.skip(index + 1).any((m) => m.role == 'assistant' && !m.isUi);
      final blocks = parseBlocks(message.context);
      if (blocks.isNotEmpty) {
        child = AssistantMessageBlock(
          message: message,
          onMore: _showMessageDetails,
          onRegenerate: () => _regenerateFromAssistant(index),
          onExport: () => _exportMessage(message),
          isLatest: isLatestAssistant,
          streaming: _sending && message.id == _streamingMessageId,
        );
      } else {
        child = ConversationMessage(
          message: message.content,
          role: message.role,
          onRegenerate: () => _regenerateFromAssistant(index),
          onRetry: () => _retryLast(),
          onCopy: () => _copy(context, message.content),
          isLatest: isLatestAssistant,
          streaming: _sending && message.id == _streamingMessageId,
        );
      }
    }
    return child;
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

  void _exportMessage(ChatMessage message) {
    final content = message.content.trim();
    if (content.isEmpty) {
      showAppSnackBar(context, 'Nothing to export.', isError: true);
      return;
    }
    final timestamp = DateTime.now().toIso8601String().replaceAll(':', '-').split('.').first;
    final data = 'export:dhira_message\ntitle: ${_chat?.title ?? 'Export'}\ndate: $timestamp\n---\n$content';
    final blob = html.Blob([data]);
    final url = html.Url.createObjectUrlFromBlob(blob);
    final anchor = html.AnchorElement(href: url)
      ..setAttribute('download', 'dhira_export_$timestamp.txt')
      ..click();
    html.Url.revokeObjectUrl(url);
    showAppSnackBar(context, 'Message exported.');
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
      case 'webp':
        return 'image/webp';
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
      case 'wav':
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

  void _showAttachmentMenu() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
      ),
      builder: (sheetContext) => Material(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
        child: SafeArea(
          top: false,
          child: AttachmentActionSheet(
            onPhotos: () {
              Navigator.of(sheetContext).pop();
              _showToast('Photos coming soon');
            },
            onCamera: () {
              Navigator.of(sheetContext).pop();
              _showToast('Camera coming soon');
            },
            onFiles: () {
              Navigator.of(sheetContext).pop();
              _attachFiles();
            },
            onBrowser: () {
              Navigator.of(sheetContext).pop();
              _showToast('Browser coming soon');
            },
            onMentions: () {
              Navigator.of(sheetContext).pop();
              final text = _controller.text;
              _controller.value = TextEditingValue(
                text: '$text@',
                selection: TextSelection.collapsed(offset: text.length + 1),
              );
              _composerFocus.requestFocus();
              _onComposerChanged(_controller.text);
            },
            onActions: () {
              Navigator.of(sheetContext).pop();
              Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const ArtifactsScreen()),
              );
            },
          ),
        ),
      ),
    );
  }

  void _onSuggestion(String text) {
    _controller.text = text;
    _send();
  }

  void _showToast(String text, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.auto_awesome, size: 64, color: AppColors.textMuted),
          const SizedBox(height: 16),
          Text('Start a new chat', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
          const SizedBox(height: 8),
          Text('Ask anything to create a real run.', style: TextStyle(fontSize: 14, color: AppColors.textSecondary)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _chat?.title ?? 'New chat';
    final activityCount = _activityEntries.where((e) => e.status == RunActivityStatus.running || e.status == RunActivityStatus.waiting).length;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: AppColors.conversationBackground,
      drawer: widget.drawer,
      body: SafeArea(
        child: Column(
          children: [
            // Compact header
            ChatHeader(
              title: title,
              onBack: () {
                if (widget.drawer != null) {
                  _scaffoldKey.currentState?.openDrawer();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
              onActivityTap: () => _showTurnActivitySheet(),
              onMore: _showContextSheet,
              activityCount: activityCount,
            ),
            const Divider(height: 1, color: Colors.white12),

            // Message list
            Expanded(
              child: _loading && _messages.isEmpty
                  ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                  : _messages.isEmpty
                  ? const Center(child: Text('Start a new chat', style: TextStyle(color: AppColors.textMuted)))
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
                      itemCount: _messages.length + (_sending ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == _messages.length) {
                          return const Padding(
                            padding: EdgeInsets.all(12),
                            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                          );
                        }
                        return _buildMessageTile(index);
                      },
                    ),
            ),

            // Agent activity summary
            if (_activityEntries.isNotEmpty)
              AgentActivitySummary(
                label: _activityEntries.last.label,
                detail: _activityEntries.last.detail.isNotEmpty ? _activityEntries.last.detail : null,
                status: _activityEntries.last.status,
                kind: _activityEntries.last.kind,
                durationMs: _activityEntries.last.durationMs,
                error: _activityEntries.last.error,
                onRetry: _activityEntries.last.onRetry,
                onTap: () => _showTurnActivitySheet(),
              ),

              if (_pendingApprovalId != null)
                _ApprovalBanner(
                  label: _pendingApprovalLabel,
                  busy: _approving,
                  onApprove: () => _decideApproval(true),
                  onDeny: () => _decideApproval(false),
                ),

                if (_suggestions.isNotEmpty && !_sending && _activeRunId == null && _mentionQuery == null)
                  SizedBox(
                    height: 56,
                    child: SuggestionChips(suggestions: _suggestions, onTap: _onSuggestion),
                  ),

                _mentionPanel(true),

                // Composer
                ChatComposer(
                  controller: _controller,
                  focusNode: _composerFocus,
                  onSend: _send,
                  onChanged: _onComposerChanged,
                  onKeyEvent: _handleComposerKey,
                  onAttachFiles: _attachFiles,
                  onOpenAttachmentMenu: _showAttachmentMenu,
                  onModelChanged: (model) => context.app.selectModel(model.provider, model.modelId),
                  onThinkingChanged: (level) => setState(() => _thinkingLevel = level),
                  onPermissionsChanged: (mode) => _showToast('Permission mode: $mode'),
                  onVoiceInput: () => _showToast('Voice coming soon'),
                  onStop: _activeRunId == null ? null : _stopRun,
                  activatedModels: context.app.activatedModels,
                  selectedProvider: context.app.selectedProvider,
                  selectedModel: context.app.selectedModel,
                  thinkingLevel: _thinkingLevel,
                  sending: _sending,
                  hint: 'Steer or ask',
                  chips: _contextChips,
                  onRemoveChip: (label) => setState(() {
                    _contextChips.remove(label);
                    _attachedFiles.removeWhere((item) => item.name == label);
                  }),
                  mentionChips: _selectedMentions.values.map(MentionChip.fromItem).toList(),
                  onRemoveMention: _removeMentionChip,
                ),
              ],
            ),
          ),
        );
  }

  void _showTurnActivitySheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppShapes.bottomSheetTopRadius)),
      ),
      builder: (_) => TurnActivitySheet(
        entries: List<RunActivityEntry>.unmodifiable(_activityEntries),
        active: _activityActive || _sending,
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

  void _showMessageDetails() {
    _showContextSheet();
  }

  void _showChatSettings() {}

  void _showWorkspaceSelector() {}

  String _chatTime() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  String? _lastFailedPromptValue;
  String? _lastSentPromptValue;

  void _copy(BuildContext context, String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Copied'), behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2)),
    );
  }
}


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
        color: AppColors.accent.withValues(alpha: 0.12),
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
  final int start;
  final int end;
  final String query;

  const _MentionToken({
    required this.start,
    required this.end,
    required this.query,
  });
}