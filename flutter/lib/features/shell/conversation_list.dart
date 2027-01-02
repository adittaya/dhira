import 'package:flutter/material.dart';

import '../../config/app_config.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_theme.dart';

/// Left-rail conversation list for desktop. Shows pinned conversations first,
/// then recent conversations, with search, rename, archive and delete.
class ConversationList extends StatefulWidget {
  const ConversationList({
    required this.workspace,
    required this.onSelectChat,
    required this.onNewChat,
    this.selectedChatId,
    super.key,
  });

  final Workspace workspace;
  final ValueChanged<String> onSelectChat;
  final VoidCallback onNewChat;
  final String? selectedChatId;

  @override
  State<ConversationList> createState() => _ConversationListState();
}

class _ConversationListState extends State<ConversationList> {
  final _search = TextEditingController();
  List<Chat> _chats = <Chat>[];
  bool _loading = false;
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
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await context.app.api.get(
        '/api/v1/workspaces/${widget.workspace.id}/chats',
        query: {'limit': '100'},
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _chats = rows
            .whereType<Map<String, dynamic>>()
            .map(Chat.fromJson)
            .toList()
          ..sort((a, b) {
            final pa = a.pinned ? 0 : 1;
            final pb = b.pinned ? 0 : 1;
            final c = pa.compareTo(pb);
            if (c != 0) return c;
            final da = a.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            final db = b.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
            return db.compareTo(da);
          });
      });
    } catch (exc) {
      if (mounted) setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Chat> get _visibleChats {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return _chats;
    return _chats
        .where((c) => c.title.toLowerCase().contains(q))
        .toList();
  }

  Future<void> _deleteChat(Chat chat) async {
    try {
      await context.app.api.delete('/api/v1/chats/${chat.id}');
      if (!mounted) return;
      _load();
      // If the deleted chat was selected, select the first chat.
      if (widget.selectedChatId == chat.id && _chats.isNotEmpty) {
        widget.onSelectChat(_chats.first.id);
      }
    } catch (exc) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete conversation: $exc'), behavior: SnackBarBehavior.floating),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1100;

    return Container(
      width: wide ? 280 : null,
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(right: BorderSide(color: AppColors.border.withOpacity(0.5), width: 1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Row(
              children: [
                const Icon(Icons.auto_awesome, color: AppColors.accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    AppConfig.productName,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, letterSpacing: 0.4),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                InkWell(
                  onTap: widget.onNewChat,
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.add, color: AppColors.accent, size: 20),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // Search
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 13, color: AppColors.text),
              decoration: InputDecoration(
                hintText: 'Search conversations',
                hintStyle: const TextStyle(fontSize: 12, color: AppColors.muted),
                prefixIcon: const Icon(Icons.search, size: 18, color: AppColors.muted),
                filled: true,
                fillColor: AppColors.elevated,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: AppColors.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
                ),
                isDense: true,
              ),
            ),
          ),

          const SizedBox(height: 8),

          // Conversations list
          Expanded(
            child: _loading && _chats.isEmpty
                ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
                : _chats.isEmpty
                ? Center(
                    child: Text(
                      _search.text.isNotEmpty ? 'No matching conversations' : 'No conversations yet',
                      style: const TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: _visibleChats.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 2),
                    itemBuilder: (context, index) {
                      final chat = _visibleChats[index];
                      final selected = chat.id == widget.selectedChatId;
                      final pinned = chat.pinned;
                      final archived = chat.archived;

                      return InkWell(
                        onTap: () => widget.onSelectChat(chat.id),
                        onLongPress: archived ? null : () => _showChatMenu(context, chat),
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            color: selected
                                ? AppColors.accent.withOpacity(0.12)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            border: selected
                                ? Border.all(color: AppColors.accent, width: 1.5)
                                : null,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                pinned ? Icons.push_pin : Icons.chat_bubble_outline,
                                size: 18,
                                color: pinned ? AppColors.accent : AppColors.muted,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      chat.title,
                                      style: TextStyle(
                                        color: selected ? Colors.white : AppColors.text,
                                        fontSize: 13,
                                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatTime(chat.updatedAt),
                                      style: const TextStyle(color: AppColors.muted, fontSize: 10),
                                    ),
                                  ],
                                ),
                              ),
                              if (pinned)
                                const Icon(Icons.push_pin, size: 14, color: AppColors.accent),
                              if (archived)
                                const Icon(Icons.archive, size: 14, color: AppColors.muted),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),

          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_error!, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
            ),
        ],
      ),
    );
  }

  String _formatTime(DateTime? at) {
    if (at == null) return '';
    final now = DateTime.now();
    final today = at.year == now.year && at.month == now.month && at.day == now.day;
    if (today) {
      return '${at.hour % 12 == 0 ? 12 : at.hour % 12}:${at.minute.toString().padLeft(2, '0')} ${at.hour >= 12 ? 'PM' : 'AM'}';
    }
    return '${_months[at.month - 1]} ${at.day}';
  }

  void _showChatMenu(BuildContext context, Chat chat) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.elevated,
        title: Text(chat.title, style: const TextStyle(color: AppColors.text, fontSize: 14)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 18, color: AppColors.muted),
              title: const Text('Rename', style: TextStyle(color: AppColors.text, fontSize: 13)),
              onTap: () => _renameChat(dialogContext, chat),
            ),
            ListTile(
              leading: Icon(chat.archived ? Icons.unarchive : Icons.archive, size: 18, color: AppColors.muted),
              title: Text(
                chat.archived ? 'Unarchive' : 'Archive',
                style: const TextStyle(color: AppColors.text, fontSize: 13),
              ),
              onTap: () => _archiveChat(dialogContext, chat),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, size: 18, color: AppColors.danger),
              title: const Text('Delete', style: TextStyle(color: AppColors.danger, fontSize: 13)),
              onTap: () => _confirmDelete(dialogContext, chat),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _renameChat(BuildContext dialogContext, Chat chat) async {
    final controller = TextEditingController(text: chat.title);
    final newName = await showDialog<String>(
      context: dialogContext,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.elevated,
        title: const Text('Rename conversation', style: TextStyle(color: AppColors.text)),
        content: TextField(
          controller: controller,
          style: const TextStyle(color: AppColors.text),
          decoration: const InputDecoration(
            hintText: 'Conversation name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dc).pop(), child: const Text('Cancel', style: TextStyle(color: AppColors.muted))),
          FilledButton(
            onPressed: () => Navigator.of(dc).pop(controller.text.trim()),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    if (newName != null && newName.isNotEmpty && mounted) {
      try {
        await context.app.api.patch(
          '/api/v1/chats/${chat.id}',
          body: {'title': newName},
        );
        _load();
      } catch (exc) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not rename: $exc'), behavior: SnackBarBehavior.floating),
        );
      }
    }
  }

  Future<void> _archiveChat(BuildContext dialogContext, Chat chat) async {
    Navigator.of(dialogContext).pop();
    try {
      await context.app.api.patch(
        '/api/v1/chats/${chat.id}',
        body: {'archived': !chat.archived},
      );
      _load();
    } catch (exc) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not archive: $exc'), behavior: SnackBarBehavior.floating),
      );
    }
  }

  Future<void> _confirmDelete(BuildContext dialogContext, Chat chat) async {
    Navigator.of(dialogContext).pop();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        backgroundColor: AppColors.elevated,
        title: const Text('Delete conversation?', style: TextStyle(color: AppColors.text)),
        content: const Text('This cannot be undone.', style: TextStyle(color: AppColors.muted, fontSize: 13)),
        actions: [
          TextButton(onPressed: () => Navigator.of(dc).pop(false), child: const Text('Cancel', style: TextStyle(color: AppColors.muted))),
          FilledButton(
            onPressed: () => Navigator.of(dc).pop(true),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      _deleteChat(chat);
    }
  }
}

const _months = <String>[
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];