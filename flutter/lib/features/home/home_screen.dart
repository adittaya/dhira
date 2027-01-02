import 'package:flutter/material.dart';

import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../theme/app_motion.dart';
import '../../widgets/common.dart';
import '../../widgets/motion.dart';

class _MenuItem {
  const _MenuItem({required this.id, required this.label, required this.icon});

  final String id;
  final String label;
  final IconData icon;
}

/// The post-login opening screen: a vibrant gradient home with one prompt box.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    required this.onOpenApps,
    required this.onOpenChat,
    required this.onOpenDestination,
    required this.onOpenSecondary,
    super.key,
  });

  final VoidCallback onOpenApps;
  final VoidCallback onOpenChat;
  final ValueChanged<int> onOpenDestination;
  final ValueChanged<int> onOpenSecondary;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const LinearGradient _gradient = LinearGradient(
    colors: [
      Color(0xFF000000),
      Color(0xFF00113A),
      Color(0xFF4C28B8),
      Color(0xFFF5168F),
      Color(0xFFFF5E1C),
    ],
    stops: [0.0, 0.24, 0.52, 0.78, 1.0],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  static const List<_MenuItem> _menuItems = <_MenuItem>[
    _MenuItem(id: 'attach', label: 'Attach', icon: Icons.attach_file),
    _MenuItem(id: 'add_context', label: 'Add context', icon: Icons.add_comment_outlined),
    _MenuItem(id: 'databases', label: 'Databases', icon: Icons.storage),
  ];

  final _controller = TextEditingController();
  final _searchController = TextEditingController();
  bool _menuOpen = false;

  @override
  void dispose() {
    _controller.dispose();
    _searchController.dispose();
    super.dispose();
  }

  String get _displayName {
    final raw = context.app.profile?.displayName?.trim();
    if (raw != null && raw.isNotEmpty) {
      final parts = raw.split(RegExp(r'[\s_\-.]+')).where((part) => part.isNotEmpty).toList();
      if (parts.isNotEmpty) return parts.first;
    }
    final email = _email;
    if (email != null && email.isNotEmpty) return email.split('@').first;
    return 'there';
  }

  String? get _email {
    final prefs = context.app.profile?.preferences;
    final value = prefs?['email'];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    return null;
  }

  String get _avatarLetter {
    final name = _displayName.trim();
    return name.isEmpty ? 'V' : name[0].toUpperCase();
  }

  void _submit() {
    if (_menuOpen) setState(() => _menuOpen = false);
    final text = _controller.text.trim();
    if (text.isEmpty) {
      showAppSnackBar(context, 'Describe what you want to build first.');
      return;
    }
    context.app.requestNewChat(prompt: text);
    _controller.clear();
    widget.onOpenChat();
  }

  Widget _dropdownStatus() {
    final email = _email ?? 'Workspace account';
    return Row(
      children: [
        const Icon(Icons.account_circle_outlined, size: 18, color: Colors.white70),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            email,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  Widget _dropdownAction(IconData icon, String label) => Row(
        children: [
          Icon(icon, size: 18, color: const Color(0xFFE0E0E0)),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
        ],
      );

  Widget _workspaceRow(String name, bool active) => Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: const Color(0xFFA8134F),
              borderRadius: BorderRadius.circular(9),
            ),
            alignment: Alignment.center,
            child: Text(
              name.trim().isEmpty ? 'A' : name.trim()[0].toUpperCase(),
              style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          if (active) const Icon(Icons.check, size: 18, color: Colors.white),
        ],
      );

  Future<void> _showWorkspaceDropdown(BuildContext buttonContext) async {
    final box = buttonContext.findRenderObject() as RenderBox;
    final rect = RelativeRect.fromRect(
      box.localToGlobal(Offset.zero) & box.size,
      Offset.zero & MediaQuery.sizeOf(context),
    );
    final workspaces = context.app.workspaces;
    final choice = await showMenu<String>(
      context: context,
      position: rect,
      color: const Color(0xFF242428),
      elevation: 20,
      constraints: const BoxConstraints(minWidth: 248, maxWidth: 288),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      items: [
        PopupMenuItem<String>(enabled: false, child: _dropdownStatus()),
        const PopupMenuDivider(height: 1),
        const PopupMenuItem<String>(
          enabled: false,
          child: Text(
            'Workspaces',
            style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ),
        ...workspaces.map(
          (workspace) => PopupMenuItem<String>(
            value: 'workspace:${workspace.id}',
            child: _workspaceRow(
              workspace.name,
              workspace.id == context.app.workspace?.id,
            ),
          ),
        ),
        const PopupMenuDivider(height: 1),
        PopupMenuItem<String>(
          value: 'settings',
          child: _dropdownAction(Icons.settings_outlined, 'Workspace settings'),
        ),
        PopupMenuItem<String>(
          value: 'new',
          child: _dropdownAction(Icons.add, 'New workspace'),
        ),
      ],
    );
    if (!mounted || choice == null) return;
    if (choice == 'new') {
      _showCreateWorkspace();
      return;
    }
    if (choice == 'settings') {
      widget.onOpenSecondary(4);
      return;
    }
    if (choice.startsWith('workspace:')) {
      final id = choice.substring('workspace:'.length);
      final match = workspaces.where((workspace) => workspace.id == id).toList();
      if (match.isNotEmpty) context.app.selectWorkspace(match.first);
    }
  }

  void _showCreateWorkspace() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => const _CreateWorkspaceScreen(),
      ),
    );
  }

  void _showProfileSheet() {
    final profile = context.app.profile;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF222222),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => _ProfileMenuSheet(
        name: profile?.displayName?.trim().isNotEmpty == true
            ? profile!.displayName!.trim()
            : (_email?.split('@').first ?? 'Workspace member'),
        email: _email ?? 'No email available',
        avatarUrl: profile?.avatarUrl,
        onAction: (label) {
          Navigator.of(context).maybePop();
          if (label == 'Connectors') {
            widget.onOpenSecondary(0);
          } else if (label == 'Account settings' ||
              label == 'Appearance' ||
              label == 'Notification settings') {
            widget.onOpenSecondary(4);
          } else if (label == 'Log out') {
            context.app.signOut();
          }
        },
      ),
    );
  }

  List<_MenuItem> get _visibleMenuItems {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return _menuItems;
    return _menuItems.where((item) => item.label.toLowerCase().contains(query)).toList();
  }

  void _toggleMenu() => setState(() => _menuOpen = !_menuOpen);

  void _onMenuTap(_) {
    setState(() => _menuOpen = false);
    widget.onOpenDestination(5);
  }

  Widget _menuLeadingIcon(_MenuItem item) =>
      Icon(item.icon, size: 21, color: Colors.white70);

  List<Widget> _menuTrailing(_MenuItem item) {
    if (item.id == 'add_context') {
      return const [
        Text('@', style: TextStyle(color: Colors.white60, fontSize: 14, fontWeight: FontWeight.w700)),
        SizedBox(width: 8),
        Icon(Icons.chevron_right, size: 17, color: Colors.white54),
      ];
    }
    if (item.id == 'databases') {
      return const [Icon(Icons.chevron_right, size: 17, color: Colors.white54)];
    }
    return const <Widget>[];
  }

  Widget _menuRow(_MenuItem item, {required bool active}) => Material(
        color: active ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _onMenuTap(item.id),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(
                children: [
                  SizedBox(width: 24, child: _menuLeadingIcon(item)),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      item.label,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                  ..._menuTrailing(item),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _popupMenu() => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        decoration: BoxDecoration(
          color: const Color(0xFF2A2A2E),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.45),
              blurRadius: 28,
              offset: const Offset(0, 14),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              constraints: const BoxConstraints(minHeight: 44),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10),
                    child: Icon(Icons.search, size: 18, color: Colors.white60),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onChanged: (_) => setState(() {}),
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: const InputDecoration(
                        hintText: 'Search...',
                        hintStyle: TextStyle(color: Colors.white54, fontSize: 14),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(vertical: 11),
                        filled: false,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            ..._visibleMenuItems.map(
              (item) => _menuRow(item, active: item.id == 'attach' && _searchController.text.isEmpty),
            ),
          ],
        ),
      );

  Widget _avatarChip(String letter) => Container(
        width: 38,
        height: 38,
        decoration: const BoxDecoration(color: Color(0xFFA8134F), shape: BoxShape.circle),
        alignment: Alignment.center,
        child: Text(
          letter,
          style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800),
        ),
      );

  Widget _profilePicture() {
    final rawUrl = context.app.profile?.avatarUrl;
    final uri = Uri.tryParse(rawUrl ?? '');
    final hasImage = uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https');
    return Stack(
      children: [
        CircleAvatar(
          radius: 20,
          backgroundColor: const Color(0xFF3A3A3A),
          backgroundImage: hasImage ? NetworkImage(rawUrl!) : null,
          child: hasImage
              ? null
              : const Icon(Icons.person, size: 20, color: Colors.white70),
        ),
        const Positioned(
          right: 0,
          top: 0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0xFFFF3B30),
              shape: BoxShape.circle,
              border: Border.fromBorderSide(BorderSide(color: Colors.white, width: 1.5)),
            ),
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      ],
    );
  }

  Widget _topBar(String name, {required double horizontalPadding}) => Padding(
        padding: EdgeInsets.fromLTRB(horizontalPadding, 8, horizontalPadding, 2),
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: Builder(
                  builder: (buttonContext) => InkWell(
                    onTap: () => _showWorkspaceDropdown(buttonContext),
                    borderRadius: BorderRadius.circular(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _avatarChip(_avatarLetter),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                "$name's DHIRA",
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Icon(Icons.unfold_more, size: 16, color: Colors.white70),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              onTap: _showProfileSheet,
              borderRadius: BorderRadius.circular(24),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: _profilePicture(),
              ),
            ),
          ],
        ),
      );

  Widget _integrationIcon() {
    Widget circle({
      required Color color,
      required Widget child,
      double left = 0,
    }) =>
        Positioned(
          left: left,
          child: Container(
            width: 25,
            height: 25,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            alignment: Alignment.center,
            child: child,
          ),
        );

    return SizedBox(
      width: 65,
      height: 25,
      child: Stack(
        children: [
          circle(
            color: const Color(0xFFEA4335),
            child: const Text('M', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
          ),
          circle(
            left: 19,
            color: const Color(0xFF36C5F0),
            child: const Text('#', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800)),
          ),
          circle(
            left: 38,
            color: Colors.white,
            child: const Icon(Icons.place, size: 16, color: Color(0xFFEA4335)),
          ),
        ],
      ),
    );
  }

  Widget _integrationPill() => ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => widget.onOpenSecondary(0),
            borderRadius: BorderRadius.circular(999),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _integrationIcon(),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      'Connect all your tools',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Icon(Icons.arrow_forward_ios, size: 13, color: Colors.white70),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _greeting(String name) {
    final width = MediaQuery.sizeOf(context).width;
    final fontSize = width < 350 ? 26.0 : width < 430 ? 30.0 : width < 600 ? 34.0 : 38.0;
    return Text(
      'Got an idea, $name?',
      textAlign: TextAlign.center,
      style: TextStyle(
        color: Colors.white,
        fontSize: fontSize,
        fontWeight: FontWeight.w800,
        height: 1.12,
        letterSpacing: -0.6,
      ),
    );
  }

  Widget _roundButton(IconData icon, VoidCallback onPressed, String tooltip) => Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Icon(icon, size: 20, color: Colors.white),
            ),
          ),
        ),
      );

  Widget _buildButton() => Material(
        color: Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: _submit,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 84),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'Build',
                  style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                ),
                SizedBox(width: 3),
                Icon(Icons.keyboard_arrow_down, size: 18, color: Colors.white70),
              ],
            ),
          ),
        ),
      );

  Widget _inputArea() => Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
        decoration: BoxDecoration(
          color: const Color(0xFF2B2B30).withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.30),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 8),
              child: TextField(
                controller: _controller,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _submit(),
                style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
                decoration: const InputDecoration(
                  hintText: 'Create a presentation about...',
                  hintStyle: TextStyle(color: Colors.white54, fontSize: 15),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 6),
                  filled: false,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                _roundButton(
                  _menuOpen ? Icons.close : Icons.add,
                  _toggleMenu,
                  _menuOpen ? 'Close menu' : 'Add context',
                ),
                const SizedBox(width: 8),
                const Spacer(),
                _buildButton(),
              ],
            ),
          ],
        ),
      );

  Widget _composerBlock() => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_menuOpen) ...[
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _popupMenu(),
              ),
            ),
            const SizedBox(height: 10),
          ],
          _inputArea(),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final name = _displayName;
    return DecoratedBox(
      decoration: const BoxDecoration(gradient: _gradient),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, viewport) {
            final width = viewport.maxWidth;
            final horizontal = width < 360 ? 14.0 : width < 480 ? 16.0 : 20.0;
            final side = width > 720 ? (width - 680) / 2 : horizontal;
            return Column(
              children: [
                _topBar(name, horizontalPadding: side),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final height = constraints.maxHeight;
                      final compactHeight = height < 620;
                      final topGap = compactHeight ? 14.0 : height < 760 ? 22.0 : 28.0;
                      final bottomGap = compactHeight ? 10.0 : 16.0;
                      final heroGap = compactHeight ? 14.0 : 18.0;
                      return CustomScrollView(
                        physics: const ClampingScrollPhysics(),
                        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                        slivers: [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(side, topGap, side, bottomGap),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Center(child: SmoothReveal(child: _integrationPill())),
                                  SizedBox(height: heroGap),
                                  SmoothReveal(
                                    delay: const Duration(milliseconds: 50),
                                    child: _greeting(name),
                                  ),
                                  const Spacer(),
                                  SmoothReveal(
                                    delay: const Duration(milliseconds: 100),
                                    child: _composerBlock(),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Floating navigation used on the immersive mobile screens.
class HomeBottomNav extends StatelessWidget {
  const HomeBottomNav({
    required this.activeIndex,
    required this.onHome,
    required this.onApps,
    required this.onChat,
    this.onMore,
    super.key,
  });

  /// 0 = Home, 1 = Projects/apps, 2 = Chat, 3 = More.
  final int activeIndex;
  final VoidCallback onHome;
  final VoidCallback onApps;
  final VoidCallback onChat;
  final VoidCallback? onMore;

  Widget _item({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onPressed,
  }) =>
      Semantics(
        button: true,
        selected: active,
        label: label,
        child: PressableScale(
          onTap: onPressed,
          scale: 0.94,
          child: SizedBox(
            width: 48,
            height: 48,
            child: AnimatedContainer(
              duration: AppMotion.medium,
              curve: AppMotion.easeOut,
              decoration: BoxDecoration(
                color: active ? Colors.white.withValues(alpha: 0.18) : Colors.transparent,
                borderRadius: BorderRadius.circular(24),
              ),
              alignment: Alignment.center,
              child: Icon(
                icon,
                size: 22,
                color: active ? Colors.white : Colors.white.withValues(alpha: 0.68),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: const Color(0xCC1C1C1F),
              borderRadius: BorderRadius.circular(32),
              border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.35),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _item(
                  icon: activeIndex == 0 ? Icons.home : Icons.home_outlined,
                  label: 'Home',
                  active: activeIndex == 0,
                  onPressed: onHome,
                ),
                const SizedBox(width: 4),
                _item(
                  icon: activeIndex == 1 ? Icons.grid_view : Icons.grid_view_outlined,
                  label: 'Projects',
                  active: activeIndex == 1,
                  onPressed: onApps,
                ),
                const SizedBox(width: 4),
                _item(
                  icon: activeIndex == 2 ? Icons.chat_bubble : Icons.chat_bubble_outline,
                  label: 'Chats',
                  active: activeIndex == 2,
                  onPressed: onChat,
                ),
                if (onMore != null) ...[
                  const SizedBox(width: 4),
                  _item(
                    icon: Icons.more_horiz,
                    label: 'More',
                    active: activeIndex == 3,
                    onPressed: onMore!,
                  ),
                ],
              ],
            ),
          ),
        ],
      );
}

/// Special sub-page layouts shared by profile rows that are more than a list.
class _ProfileEntry {
  const _ProfileEntry(this.label, this.icon);

  final String label;
  final IconData icon;
}

class _ProfileMenuSheet extends StatefulWidget {
  const _ProfileMenuSheet({
    required this.name,
    required this.email,
    required this.avatarUrl,
    required this.onAction,
  });

  final String name;
  final String email;
  final String? avatarUrl;
  final ValueChanged<String> onAction;

  @override
  State<_ProfileMenuSheet> createState() => _ProfileMenuSheetState();
}

class _ProfileMenuSheetState extends State<_ProfileMenuSheet> {
  static const _entries = <_ProfileEntry>[
    _ProfileEntry('Account settings', Icons.settings_outlined),
    _ProfileEntry('Connectors', Icons.hub_outlined),
    _ProfileEntry('Appearance', Icons.contrast_outlined),
    _ProfileEntry('Notification settings', Icons.notification_add_outlined),
    _ProfileEntry('Log out', Icons.logout_outlined),
  ];

  Widget _avatar() {
    final uri = Uri.tryParse(widget.avatarUrl ?? '');
    final hasImage = uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https');
    return CircleAvatar(
      radius: 26,
      backgroundColor: const Color(0xFF3A3A3A),
      backgroundImage: hasImage ? NetworkImage(widget.avatarUrl!) : null,
      child: hasImage ? null : const Icon(Icons.person, size: 28, color: Colors.white70),
    );
  }

  Widget _row(_ProfileEntry entry) => InkWell(
        onTap: () => widget.onAction(entry.label),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            children: [
              Icon(entry.icon, size: 21, color: const Color(0xFFE0E0E0)),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  entry.label,
                  style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        ),
      );

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
      child: Row(
        children: [
          _avatar(),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.name,
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 3),
                Text(
                  widget.email,
                  style: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _body() {
    final rows = <Widget>[];
    for (var index = 0; index < _entries.length; index++) {
      if (index == 2) {
        rows.add(const Divider(color: Color(0xFF333333), height: 20));
      }
      rows.add(_row(_entries[index]));
    }
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: height * 0.68, maxHeight: height * 0.88),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 16),
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFF5A5A5A),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              _header(),
              ..._body(),
              const SizedBox(height: 10),
            ],
          ),
        ),
      ),
    );
  }
}

/// Full-screen Create workspace modal. Creating the workspace is live and uses
/// the user's first organisation as the parent.
class _CreateWorkspaceScreen extends StatefulWidget {
  const _CreateWorkspaceScreen();

  @override
  State<_CreateWorkspaceScreen> createState() => _CreateWorkspaceScreenState();
}

class _CreateWorkspaceScreenState extends State<_CreateWorkspaceScreen> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _continue() async {
    final name = _controller.text.trim();
    if (name.isEmpty) {
      showAppSnackBar(context, 'Enter a workspace name first.', isError: true);
      return;
    }
    final organisations = context.app.organisations;
    if (organisations.isEmpty) {
      showAppSnackBar(context, 'No organisation is available for this account.', isError: true);
      return;
    }
    final slugBase = name
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final slug = '${slugBase.isEmpty ? 'workspace' : slugBase}-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
    setState(() => _saving = true);
    try {
      await context.app.createWorkspace(
        organisationId: organisations.first.id,
        name: name,
        slug: slug,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      showAppSnackBar(context, 'Workspace "$name" is ready.');
    } on ApiException catch (exc) {
      if (mounted) showAppSnackBar(context, exc.message, isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _heartLogo() => ShaderMask(
        shaderCallback: (bounds) => const LinearGradient(
          colors: [Color(0xFFFF5E1C), Color(0xFFF5168F), Color(0xFF4C28B8)],
        ).createShader(bounds),
        blendMode: BlendMode.srcIn,
        child: const Icon(Icons.favorite, size: 64, color: Colors.white),
      );

  Widget _button(String label, {required bool filled, required VoidCallback onPressed}) => Expanded(
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(22),
          child: Container(
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: filled ? const Color(0xFF8A8A8A) : Colors.transparent,
              borderRadius: BorderRadius.circular(22),
              border: filled ? null : Border.all(color: const Color(0xFF6A6A6A)),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: filled ? const Color(0xFF191919) : Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF141416),
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 8, 12, 0),
                  child: IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close, color: Colors.white, size: 24),
                    tooltip: 'Close',
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 16),
                      Center(child: _heartLogo()),
                      const SizedBox(height: 24),
                      const Text(
                        'Create a workspace',
                        style: TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Create a new place to make projects or collaborate with others.',
                        style: TextStyle(color: Color(0xFFA0A0A0), fontSize: 14, height: 1.4),
                      ),
                      const SizedBox(height: 30),
                      const Text(
                        'Workspace name',
                        style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _controller,
                        focusNode: _focus,
                        style: const TextStyle(color: Colors.white, fontSize: 15),
                        decoration: InputDecoration(
                          hintText: 'Enter workspace name',
                          hintStyle: const TextStyle(color: Color(0xFF808080), fontSize: 14),
                          filled: true,
                          fillColor: const Color(0xFF1E1E22),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: Color(0xFF4A4A4A)),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: Color(0xFF4A4A4A)),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: Color(0xFF6A6A6A)),
                          ),
                          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: Color(0xFF333333))),
                ),
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                child: Row(
                  children: [
                    _button('Go back', filled: false, onPressed: () => Navigator.of(context).maybePop()),
                    const SizedBox(width: 12),
                    _button(
                      _saving ? 'Creating…' : 'Continue to plan',
                      filled: true,
                      onPressed: _saving ? () {} : _continue,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}
