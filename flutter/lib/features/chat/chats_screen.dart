import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../widgets/chat_icon.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';

/// Minimal dark Chats list for the floating bottom-navigation Chat tab.
class ChatsScreen extends StatefulWidget {
  const ChatsScreen({required this.onOpenConversation, super.key});

  final VoidCallback onOpenConversation;

  @override
  State<ChatsScreen> createState() => _ChatsScreenState();
}

class _ChatsScreenState extends State<ChatsScreen> {
  final TextEditingController _search = TextEditingController();
  final _searchFocus = FocusNode();
  ValueNotifier<int>? _chatsVersion;
  List<Chat> _chats = <Chat>[];
  bool _loading = true;
  bool _searching = false;
  String? _error;
  final String _sort = 'newest';
  String _filter = 'all';

  static const List<String> _months = <String>[
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _chatsVersion ??= context.app.chatsVersion..addListener(_load);
  }

  @override
  void dispose() {
    _chatsVersion?.removeListener(_load);
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _searching = !_searching;
      if (_searching) {
        _searchFocus.requestFocus();
      } else {
        _search.clear();
        _searchFocus.unfocus();
      }
    });
  }

  Future<void> _load() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await context.app.api
          .get('/api/v1/workspaces/${workspace.id}/chats', query: <String, String>{'limit': '50'})
          as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _chats = rows.whereType<Map<String, dynamic>>().map(Chat.fromJson).toList();
        _loading = false;
      });
    } on ApiException catch (exc) {
      if (!mounted) return;
      setState(() {
        _error = exc.message;
        _loading = false;
      });
    }
  }

  String _relativeTime(Chat chat) {
    final at = chat.updatedAt ?? chat.createdAt;
    if (at == null) return 'just now';
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} hour${diff.inHours == 1 ? '' : 's'} ago';
    if (diff.inDays < 30) return '${diff.inDays} day${diff.inDays == 1 ? '' : 's'} ago';
    return '${_months[at.month - 1]} ${at.day}, ${at.year}';
  }

  List<Chat> get _visibleChats {
    final query = _search.text.trim().toLowerCase();
    final rows = _chats.where((chat) {
      final matches = query.isEmpty || chat.title.toLowerCase().contains(query);
      if (!matches) return false;
      return switch (_filter) {
        'unread' => chat.unread && !chat.archived,
        'archived' => chat.archived,
        _ => !chat.archived,
      };
    }).toList();
    rows.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final at = a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bt = b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      if (_sort == 'az') return a.title.toLowerCase().compareTo(b.title.toLowerCase());
      return _sort == 'oldest' ? at.compareTo(bt) : bt.compareTo(at);
    });
    return rows;
  }

  Future<void> _reloadChat(Chat updated) async {
    if (!mounted) return;
    setState(() {
      final index = _chats.indexWhere((item) => item.id == updated.id);
      if (index >= 0) _chats[index] = updated;
    });
  }

  Future<void> _renameChat(Chat chat) async {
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
    if (saved != true || controller.text.trim().isEmpty) return;
    try {
      await _reloadChat(await context.app.updateChat(chat.id, title: controller.text.trim()));
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _changeIcon(Chat chat) async {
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
    if (choice == null) return;
    try {
      await _reloadChat(await context.app.updateChat(chat.id, icon: choice));
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  void _open(Chat chat) {
    context.app.openChat(chat.id);
    widget.onOpenConversation();
  }

  void _newChat() {
    context.app.requestNewChat();
  }

  Widget _filterRow(String label, {required bool selected}) => Row(
        children: [
          SizedBox(
            width: 18,
            child: selected
                ? const Icon(Icons.check, size: 16, color: Colors.white)
                : null,
          ),
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      );

  void _showFilterMenu(BuildContext buttonContext) async {
    final box = buttonContext.findRenderObject() as RenderBox;
    final rect = RelativeRect.fromRect(
      box.localToGlobal(Offset.zero) & box.size,
      Offset.zero & MediaQuery.sizeOf(context),
    );
    final labels = <String, String>{
      'all': 'All',
      'unread': 'Unread',
      'archived': 'Archived',
    };
    final choice = await showMenu<String>(
      context: context,
      position: rect,
      color: const Color(0xFF222222),
      elevation: 20,
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 220),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: labels.entries
          .map(
            (entry) => PopupMenuItem<String>(
              value: entry.key,
              child: _filterRow(entry.value, selected: entry.key == _filter),
            ),
          )
          .toList(),
    );
    if (!mounted || choice == null) return;
    setState(() => _filter = choice);
  }

  Widget _menuRow(IconData icon, String label, {Color color = Colors.white}) => Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 12),
          Text(
            label,
            style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w500),
          ),
        ],
      );

  void _showItemMenu(BuildContext buttonContext, Chat chat) async {
    final box = buttonContext.findRenderObject() as RenderBox;
    final rect = RelativeRect.fromRect(
      box.localToGlobal(Offset.zero) & box.size,
      Offset.zero & MediaQuery.sizeOf(context),
    );
    final choice = await showMenu<String>(
      context: context,
      position: rect,
      color: const Color(0xFF222222),
      elevation: 20,
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 250),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: [
        PopupMenuItem<String>(
          value: 'pin',
          child: _menuRow(Icons.push_pin_outlined, chat.pinned ? 'Unpin chat' : 'Pin chat'),
        ),
        PopupMenuItem<String>(value: 'rename', child: _menuRow(Icons.edit_outlined, 'Rename')),
        PopupMenuItem<String>(
          value: 'icon',
          child: _menuRow(Icons.sentiment_satisfied_alt_outlined, 'Change icon'),
        ),
        PopupMenuItem<String>(
          value: 'unread',
          child: _menuRow(Icons.markunread_outlined, chat.unread ? 'Mark as read' : 'Mark as unread'),
        ),
        const PopupMenuDivider(height: 1),
        PopupMenuItem<String>(
          value: 'archive',
          child: _menuRow(Icons.inventory_2_outlined, chat.archived ? 'Unarchive' : 'Archive'),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: _menuRow(
            Icons.delete_outline,
            'Delete',
            color: const Color(0xFFFF6B6B),
          ),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'rename') {
      await _renameChat(chat);
      return;
    }
    if (choice == 'icon') {
      await _changeIcon(chat);
      return;
    }
    if (choice == 'delete') {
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
        if (mounted) setState(() => _chats.removeWhere((item) => item.id == chat.id));
      } on ApiException catch (exc) {
        if (mounted) showAppSnackBar(context, exc.message, isError: true);
      }
      return;
    }
    try {
      final updated = switch (choice) {
        'pin' => await context.app.updateChat(chat.id, pinned: !chat.pinned),
        'unread' => await context.app.updateChat(chat.id, unread: !chat.unread),
        'archive' => await context.app.updateChat(chat.id, archived: !chat.archived),
        _ => chat,
      };
      await _reloadChat(updated);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Widget _circleButton(IconData icon, VoidCallback onPressed) => InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: const Color(0xFF1A1A1A),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFF3A3A3A)),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 19, color: Colors.white),
        ),
      );

  Widget _chatRow(Chat chat, int index) {
    return InkWell(
      onTap: () => _open(chat),
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      if (chat.icon.isNotEmpty) ...[
                        ChatIcon(chat.icon, size: 18),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        Text(
                          _relativeTime(chat),
                          style: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 12),
                        ),
                        if (chat.unread) ...[
                          const SizedBox(width: 10),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFF7AC7FF),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Builder(
              builder: (buttonContext) => InkWell(
                onTap: () => _showItemMenu(buttonContext, chat),
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: const BoxDecoration(
                    color: Color(0xFF1A1A1A),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: const Icon(Icons.more_horiz, size: 18, color: Colors.white60),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _newChatButton() => SizedBox(
        width: double.infinity,
        child: PressableScale(
          onTap: _newChat,
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              color: const Color(0xFF2A2A2E),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: const Color(0xFF3A3A3A)),
              boxShadow: [
                BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 8)),
              ],
            ),
            alignment: Alignment.center,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.add, size: 19, color: Colors.white),
                SizedBox(width: 8),
                Text('New chat', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final rows = _visibleChats;
    return ColoredBox(
      color: Colors.black,
      child: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 16, 0),
                  child: Row(
                    children: [
                      const Text(
                        'Chats',
                        style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800),
                      ),
                      const Spacer(),
                      _circleButton(Icons.search, _toggleSearch),
                      const SizedBox(width: 10),
                      Builder(
                        builder: (buttonContext) => _circleButton(
                          Icons.menu,
                          () => _showFilterMenu(buttonContext),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_searching)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                    child: Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 44,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A1A1A),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: const Color(0xFF3A3A3A)),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.search, size: 18, color: Colors.white60),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    controller: _search,
                                    focusNode: _searchFocus,
                                    autofocus: true,
                                    onChanged: (_) => setState(() {}),
                                    style: const TextStyle(color: Colors.white, fontSize: 14),
                                    decoration: const InputDecoration(
                                      hintText: 'Search chats',
                                      hintStyle: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14),
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      focusedBorder: InputBorder.none,
                                      isDense: true,
                                      filled: false,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: _toggleSearch,
                          borderRadius: BorderRadius.circular(22),
                          child: Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A1A1A),
                              shape: BoxShape.circle,
                              border: Border.all(color: const Color(0xFF3A3A3A)),
                            ),
                            alignment: Alignment.center,
                            child: const Icon(Icons.close, size: 19, color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),
                Expanded(
                  child: _loading
                      ? const LoadingView(label: 'Loading chats…')
                      : _error != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 24),
                                child: Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Color(0xFFE9A0A0), fontSize: 13),
                                ),
                              ),
                            )
                          : rows.isEmpty
                              ? const EmptyState(
                                  icon: Icons.chat_bubble_outline,
                                  title: 'No chats yet',
                                  message: 'Start one with New chat below.',
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 120),
                                  itemCount: rows.length,
                                  separatorBuilder: (_, __) => const Divider(
                                    height: 1,
                                    indent: 20,
                                    endIndent: 20,
                                    color: Color(0xFF242424),
                                  ),
                                  itemBuilder: (context, index) => _chatRow(rows[index], index),
                                ),
                ),
              ],
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 18,
              child: _newChatButton(),
            ),
          ],
        ),
      ),
    );
  }
}
