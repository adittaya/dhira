import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../widgets/chat_icon.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';

/// Minimal dark Projects list. Chats are surfaced as projects so the mobile
/// bottom-navigation middle tab has a useful, backend-backed destination.
class ProjectsScreen extends StatefulWidget {
  const ProjectsScreen({required this.onOpenChat, super.key});

  final VoidCallback onOpenChat;

  @override
  State<ProjectsScreen> createState() => _ProjectsScreenState();
}

class _ProjectsScreenState extends State<ProjectsScreen> {
  final _search = TextEditingController();
  List<Chat> _chats = <Chat>[];
  bool _loading = true;
  bool _searching = false;
  String? _error;
  final String _sort = 'newest';
  String _filter = 'recent';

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
  void dispose() {
    _search.dispose();
    super.dispose();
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

  String get _ownerName {
    final raw = context.app.profile?.displayName?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    final email = context.app.profile?.preferences['email']?.toString().trim();
    if (email != null && email.isNotEmpty) return email.split('@').first;
    return 'You';
  }

  String _relativeTime(Chat chat) {
    final at = chat.updatedAt ?? chat.createdAt;
    if (at == null) return 'just now';
    final diff = DateTime.now().difference(at);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    if (diff.inDays < 30) return '${diff.inDays} days ago';
    return '${_months[at.month - 1]} ${at.day}, ${at.year}';
  }

  List<Chat> get _visibleChats {
    final query = _search.text.trim().toLowerCase();
    final profileId = context.app.profile?.id;
    final rows = _chats.where((chat) {
      final matches = query.isEmpty || chat.title.toLowerCase().contains(query);
      if (!matches) return false;
      if (_filter == 'owned') return chat.ownerId == null || chat.ownerId == profileId;
      return true;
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
        title: const Text('Rename project', style: TextStyle(color: Colors.white)),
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

  Future<void> _duplicate(Chat chat, {required bool open}) async {
    try {
      final copy = await context.app.duplicateChat(chat.id);
      if (!mounted) return;
      await _load();
      if (open) context.app.openChat(copy.id);
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Future<void> _deleteChat(Chat chat) async {
    final confirmed = await confirmDialog(
      context,
      title: 'Delete "${chat.title}"?',
      message: 'This project and its messages will be removed.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await context.app.deleteChat(chat.id);
      await _load();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  void _openChat(Chat chat) {
    context.app.openChat(chat.id);
    widget.onOpenChat();
  }

  Future<void> _newProject() async {
    final workspace = context.app.workspace;
    if (workspace == null) return;
    try {
      final created = await context.app.api.post(
        '/api/v1/workspaces/${workspace.id}/chats',
        body: <String, dynamic>{'title': 'New project'},
      );
      final chat = Chat.fromJson(created as Map<String, dynamic>);
      if (!mounted) return;
      context.app.openChat(chat.id);
      widget.onOpenChat();
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    }
  }

  Widget _filterRow(String label, {required bool selected}) => Row(
        children: [
          SizedBox(
            width: 18,
            child: selected ? const Icon(Icons.check, size: 16, color: Colors.white) : null,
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
      'recent': 'Recently viewed',
      'owned': 'Owned by me',
      'all': 'All projects',
    };
    final choice = await showMenu<String>(
      context: context,
      position: rect,
      color: const Color(0xFF222222),
      elevation: 20,
      constraints: const BoxConstraints(minWidth: 190, maxWidth: 230),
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

  Widget _menuRow(IconData icon, String label, {bool trailing = false, Color color = Colors.white}) =>
      Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: color, fontSize: 14, fontWeight: FontWeight.w500),
            ),
          ),
          if (trailing) const Icon(Icons.chevron_right, size: 17, color: Colors.white54),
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
      constraints: BoxConstraints(
        minWidth: 226,
        maxWidth: 250,
        maxHeight: MediaQuery.sizeOf(context).height * 0.56,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: [
        PopupMenuItem<String>(
          value: 'chat',
          child: _menuRow(Icons.chat_bubble_outlined, 'Chat about this project'),
        ),
        PopupMenuItem<String>(
          value: 'pin',
          child: _menuRow(Icons.push_pin_outlined, chat.pinned ? 'Unpin' : 'Pin'),
        ),
        PopupMenuItem<String>(value: 'remix', child: _menuRow(Icons.add_box_outlined, 'Remix')),
        const PopupMenuDivider(height: 1),
        PopupMenuItem<String>(value: 'copy', child: _menuRow(Icons.copy, 'Copy', trailing: true)),
        PopupMenuItem<String>(
          value: 'open',
          child: _menuRow(Icons.visibility_outlined, 'Open', trailing: true),
        ),
        PopupMenuItem<String>(
          value: 'edit',
          child: _menuRow(Icons.edit_outlined, 'Edit', trailing: true),
        ),
        PopupMenuItem<String>(
          value: 'settings',
          child: _menuRow(Icons.settings_outlined, 'Settings'),
        ),
        const PopupMenuDivider(height: 1),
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
    if (choice == 'chat' || choice == 'open') {
      _openChat(chat);
      return;
    }
    if (choice == 'copy') {
      await _duplicate(chat, open: false);
      return;
    }
    if (choice == 'remix') {
      await _duplicate(chat, open: true);
      return;
    }
    if (choice == 'edit' || choice == 'settings') {
      await _renameChat(chat);
      return;
    }
    if (choice == 'delete') {
      await _deleteChat(chat);
      return;
    }
    if (choice == 'pin') {
      try {
        await _reloadChat(await context.app.updateChat(chat.id, pinned: !chat.pinned));
      } on ApiException catch (exc) {
        if (mounted) showAppSnackBar(context, exc.message, isError: true);
      }
      return;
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

  Widget _thumbnail(Chat chat, int index) {
    final light = index.isEven && chat.icon.isEmpty;
    return Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: light ? Colors.white : const Color(0xFF2A2A2E),
        borderRadius: BorderRadius.circular(15),
      ),
      alignment: Alignment.center,
      child: chat.icon.isNotEmpty
          ? ChatIcon(chat.icon, size: 28)
          : Icon(
              light ? Icons.blur_on : Icons.favorite_border,
              size: 25,
              color: light ? const Color(0xFF111111) : Colors.white70,
            ),
    );
  }

  Widget _projectRow(Chat chat, int index) => InkWell(
        onTap: () => _openChat(chat),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              _thumbnail(chat, index),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '$_ownerName · ${_relativeTime(chat)}',
                      style: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 12),
                    ),
                  ],
                ),
              ),
              Builder(
                builder: (buttonContext) => IconButton(
                  icon: const Icon(Icons.more_horiz, color: Colors.white60),
                  tooltip: 'Project options',
                  onPressed: () => _showItemMenu(buttonContext, chat),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _newProjectButton() => SizedBox(
        width: double.infinity,
        child: PressableScale(
          onTap: _newProject,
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
                Text('New project', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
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
                        'Projects',
                        style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800),
                      ),
                      const Spacer(),
                      _circleButton(
                        Icons.search,
                        () => setState(() {
                          _searching = !_searching;
                          if (!_searching) _search.clear();
                        }),
                      ),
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
                    child: Container(
                      height: 42,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1A1A1A),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFF3A3A3A)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.search, size: 18, color: Colors.white60),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              controller: _search,
                              onChanged: (_) => setState(() {}),
                              style: const TextStyle(color: Colors.white, fontSize: 14),
                              decoration: const InputDecoration(
                                hintText: 'Search...',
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
                const SizedBox(height: 10),
                Expanded(
                  child: _loading
                      ? const LoadingView(label: 'Loading projects…')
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
                                  icon: Icons.folder_open_outlined,
                                  title: 'No projects yet',
                                  message: 'Create one with New project below.',
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
                                  itemCount: rows.length,
                                  separatorBuilder: (_, __) => const Divider(
                                    height: 1,
                                    indent: 20,
                                    endIndent: 20,
                                    color: Color(0xFF242424),
                                  ),
                                  itemBuilder: (context, index) => _projectRow(rows[index], index),
                                ),
                ),
              ],
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 18,
              child: _newProjectButton(),
            ),
          ],
        ),
      ),
    );
  }
}
