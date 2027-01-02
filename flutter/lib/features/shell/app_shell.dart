import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../config/app_config.dart';
import '../../core/app_scope.dart';
import '../../models/models.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion.dart';
import '../admin/admin_screen.dart';
import '../agents/agents_screen.dart';
import '../approvals/approvals_screen.dart';
import '../chat/chat_screen.dart';
import '../connectors/connectors_screen.dart';
import '../connectors/mcp_screen.dart';
import '../home/home_screen.dart';
import '../knowledge/knowledge_screen.dart';
import '../projects/projects_screen.dart';
import '../schedules/schedules_screen.dart';
import '../settings/settings_screen.dart';
import '../skills/skills_screen.dart';
import '../management/management_hub_screen.dart';
import 'conversation_list.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class ShellDestination {
  const ShellDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.builder,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final WidgetBuilder builder;
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  int _chatRevision = 0;
  String? _selectedChatId;
  bool _showSidebar = true;
  bool _sidebarInitialized = false;
  bool _showArtifactPanel = false;

  late final List<ShellDestination> _destinations = <ShellDestination>[
    ShellDestination(
      icon: Icons.home_outlined,
      selectedIcon: Icons.home,
      label: 'Home',
      builder: (_) => HomeScreen(
        onOpenApps: _openMore,
        onOpenChat: () => setState(() => _index = 1),
        onOpenDestination: (index) => setState(() => _index = index),
        onOpenSecondary: _openSecondary,
      ),
    ),
    ShellDestination(
      icon: Icons.chat_bubble_outline,
      selectedIcon: Icons.chat_bubble,
      label: 'Chats',
      builder: (_) => _buildChatView(),
    ),
    ShellDestination(
      icon: Icons.grid_view_outlined,
      selectedIcon: Icons.grid_view,
      label: 'Projects',
      builder: (_) => ProjectsScreen(onOpenChat: () => _openConversation(returnTab: 2)),
    ),
    ShellDestination(
      icon: Icons.smart_toy_outlined,
      selectedIcon: Icons.smart_toy,
      label: 'Agents',
      builder: (_) => const AgentsScreen(),
    ),
    ShellDestination(
      icon: Icons.psychology_outlined,
      selectedIcon: Icons.psychology,
      label: 'Skills',
      builder: (_) => const SkillsScreen(),
    ),
    ShellDestination(
      icon: Icons.menu_book_outlined,
      selectedIcon: Icons.menu_book,
      label: 'Knowledge',
      builder: (_) => const KnowledgeScreen(),
    ),
    ShellDestination(
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings,
      label: 'Management',
      builder: (_) => const ManagementHubScreen(),
    ),
  ];

  late final List<ShellDestination> _secondary = <ShellDestination>[
    ShellDestination(
      icon: Icons.extension_outlined,
      selectedIcon: Icons.extension,
      label: 'Connectors',
      builder: (_) => ConnectorsScreen(
        onOpenMcp: () => _openSecondary(1),
        onOpenSettings: () => _openSecondary(4),
      ),
    ),
    ShellDestination(
      icon: Icons.hub_outlined,
      selectedIcon: Icons.hub,
      label: 'MCP',
      builder: (_) => const McpHubScreen(),
    ),
    ShellDestination(
      icon: Icons.schedule_outlined,
      selectedIcon: Icons.schedule,
      label: 'Schedules',
      builder: (_) => const SchedulesScreen(),
    ),
    ShellDestination(
      icon: Icons.fact_check_outlined,
      selectedIcon: Icons.fact_check,
      label: 'Approvals',
      builder: (_) => const ApprovalsScreen(),
    ),
    ShellDestination(
      icon: Icons.settings_outlined,
      selectedIcon: Icons.settings,
      label: 'Settings',
      builder: (_) => const SettingsScreen(),
    ),
    ShellDestination(
      icon: Icons.admin_panel_settings_outlined,
      selectedIcon: Icons.admin_panel_settings,
      label: 'Admin',
      builder: (_) => const AdminScreen(),
    ),
  ];

  ValueNotifier<int>? _chatTick;
  bool _conversationOpen = false;
  bool _suppressReturnTab = false;

  @override
  void initState() {
    super.initState();
    // On desktop, start with sidebar open; on mobile, closed.
    _showSidebar = false; // Will be set in didChangeDependencies based on width
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _chatTick ??= context.app.newChatTick..addListener(_onNewChatRequested);
    if (!_sidebarInitialized) {
      _sidebarInitialized = true;
      _showSidebar = MediaQuery.sizeOf(context).width >= 1100;
    }
  }

  void _onNewChatRequested() {
    if (!mounted) return;
    _openConversation(returnTab: _index);
  }

  void _openConversation({int? returnTab}) {
    if (!mounted || _conversationOpen) return;
    _conversationOpen = true;
    _suppressReturnTab = false;
    final previousTab = returnTab ?? _index;
    final revision = ++_chatRevision;
    Navigator.of(context)
        .push<void>(MaterialPageRoute<void>(
      builder: (_) => SafeArea(
        child: ChatScreen(
          revision: revision,
          onOpenProjects: () {
            _suppressReturnTab = true;
            Navigator.of(context).pop();
            setState(() => _index = 2);
          },
          onOpenConnectors: () {
            Navigator.of(context).pop();
            _openSecondary(0);
          },
          onOpenFiles: () {
            _suppressReturnTab = true;
            Navigator.of(context).pop();
            setState(() => _index = 5);
          },
        ),
      ),
    ))
        .whenComplete(() {
          _conversationOpen = false;
          final restore = !_suppressReturnTab;
          _suppressReturnTab = false;
          if (mounted) {
            if (restore && _index != previousTab) {
              setState(() => _index = previousTab);
            }
            context.app.notifyChatsChanged();
          }
        });
  }

  void _openSecondary(int index) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: _secondary[index].builder,
      ));

  void _openMore() {
    const order = <int>[5, 0, 1, 2, 3, 4];
    final destinations = order.map((index) => _secondary[index]).toList();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => MoreScreen(
        destinations: destinations,
        onOpen: (index) => _openSecondary(order[index]),
      ),
    ));
  }

  Widget _buildChatView() {
    final state = context.app;
    final workspace = state.workspace;
    final wide = MediaQuery.sizeOf(context).width >= 1100;

    if (workspace == null) {
      return const Center(
        child: Text('No workspace selected. Please create or select a workspace.'),
      );
    }

    if (wide) {
      return Row(
        children: [
          // Left sidebar: conversation list
          ConversationList(
            workspace: workspace,
            onSelectChat: (chatId) {
              setState(() {
                _selectedChatId = chatId;
                _showArtifactPanel = false;
              });
            },
            onNewChat: _startNewChat,
            selectedChatId: _selectedChatId,
          ),
          const VerticalDivider(width: 1),
          // Main: conversation + optional artifact panel
          Expanded(
            child: Row(
              children: [
                Expanded(
                  flex: _showArtifactPanel ? 2 : 4,
                  child: ChatScreen(
                    revision: _chatRevision,
                    selectedChatId: _selectedChatId,
                    onSelectChat: (chatId) {
                      setState(() {
                        _selectedChatId = chatId;
                        _showArtifactPanel = false;
                      });
                    },
                    onNewChat: _startNewChat,
                    onOpenProjects: () => setState(() => _index = 2),
                    onOpenConnectors: () => _openSecondary(0),
                    onOpenFiles: () => setState(() => _index = 5),
                  ),
                ),
                if (_showArtifactPanel) ...[
                  const VerticalDivider(width: 1),
                  Expanded(
                    flex: 2,
                    child: _ArtifactPanel(
                      workspace: workspace,
                      onClose: () => setState(() => _showArtifactPanel = false),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    }

    // Mobile: full-screen conversation with conversation drawer
    return ChatScreen(
      revision: _chatRevision,
      selectedChatId: _selectedChatId,
      onSelectChat: (chatId) {
        setState(() {
          _selectedChatId = chatId;
          _showSidebar = false;
        });
      },
      onNewChat: _startNewChat,
      drawer: Drawer(
        backgroundColor: AppColors.canvas,
        width: 330,
        child: SafeArea(
          child: Builder(
            builder: (drawerContext) => ConversationList(
              workspace: workspace,
              selectedChatId: _selectedChatId,
              onSelectChat: (chatId) {
                Navigator.of(drawerContext).pop();
                setState(() {
                  _selectedChatId = chatId;
                });
              },
              onNewChat: () {
                Navigator.of(drawerContext).pop();
                _startNewChat();
              },
            ),
          ),
        ),
      ),
      onOpenProjects: () => setState(() => _index = 2),
      onOpenConnectors: () => _openSecondary(0),
      onOpenFiles: () => setState(() => _index = 5),
    );
  }

  void _startNewChat() {
    setState(() {
      _selectedChatId = null;
      _showArtifactPanel = false;
      _chatRevision++;
    });
  }

  void _toggleArtifactPanel() {
    setState(() => _showArtifactPanel = !_showArtifactPanel);
  }

  void _toggleSidebar() {
    setState(() => _showSidebar = !_showSidebar);
  }

  @override
  void dispose() {
    _chatTick?.removeListener(_onNewChatRequested);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.app;
    final wide = MediaQuery.sizeOf(context).width >= 1100;
    final immersive = _index <= 2;
    final workspaceKey = state.workspace?.id ?? 'none';
    final destinations = <ShellDestination>[..._destinations, ..._secondary];
    final content = _index < _destinations.length
        ? _destinations[_index].builder(context)
        : const SizedBox.shrink();

    PreferredSizeWidget? appBar;
    if (!immersive) {
      appBar = AppBar(
        title: Row(
          children: [
            const Icon(Icons.auto_awesome, color: AppColors.accent, size: 20),
            const SizedBox(width: 8),
            const Text(AppConfig.productName),
          ],
        ),
        actions: [
          _WorkspaceSelector(workspace: state.workspace, workspaces: state.workspaces),
          IconButton(
            tooltip: 'New chat',
            onPressed: state.requestNewChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
          IconButton(
            tooltip: 'Sign out',
            onPressed: state.signOut,
            icon: const Icon(Icons.logout_outlined),
          ),
          const SizedBox(width: 8),
        ],
      );
    }

    Widget? bottomBar;
    if (!wide) {
      if (immersive) {
        final navIndex = _index == 0 ? 0 : _index == 2 ? 1 : 2;
        bottomBar = SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: HomeBottomNav(
              activeIndex: navIndex,
              onHome: () => setState(() => _index = 0),
              onApps: () => setState(() => _index = 2),
              onChat: () => setState(() => _index = 1),
              onMore: _openMore,
            ),
          ),
        );
      } else {
        bottomBar = NavigationBar(
          selectedIndex: _index >= _destinations.length ? _destinations.length : _index,
          onDestinationSelected: (value) {
            if (value == _destinations.length) {
              _openMore();
            } else {
              setState(() => _index = value);
            }
          },
          destinations: [
            ..._destinations.map((d) => NavigationDestination(
                  icon: Icon(d.icon),
                  selectedIcon: Icon(d.selectedIcon),
                  label: d.label,
                )),
            const NavigationDestination(icon: Icon(Icons.more_horiz), label: 'More'),
          ],
        );
      }
    }

    return Scaffold(
      extendBody: !wide && _index == 0,
      appBar: appBar,
      body: Row(
        children: [
          if (wide)
            SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: MediaQuery.sizeOf(context).height),
                child: IntrinsicHeight(
                  child: NavigationRail(
                    selectedIndex: _index < destinations.length ? _index : 0,
                    onDestinationSelected: (value) {
                      if (value < _destinations.length) {
                        setState(() => _index = value);
                      } else {
                        _openSecondary(value - _destinations.length);
                      }
                    },
                    labelType: NavigationRailLabelType.all,
                    leading: Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 8),
                      child: FilledButton.icon(
                        onPressed: state.requestNewChat,
                        icon: const Icon(Icons.add),
                        label: const Text('New chat'),
                      ),
                    ),
                    destinations: destinations
                        .map((d) => NavigationRailDestination(
                              icon: Icon(d.icon),
                              selectedIcon: Icon(d.selectedIcon),
                              label: Text(d.label),
                            ))
                        .toList(),
                  ),
                ),
              ),
            ),
          if (wide) const VerticalDivider(width: 1),
          Expanded(
            child: Column(
              children: [
                if (!wide && immersive && _index != 0 && state.workspaces.isNotEmpty)
                  SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Row(
                        children: [
                          const Text(
                            'Workspace',
                            style: TextStyle(fontSize: 12, color: AppColors.quiet),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _WorkspaceSelector(
                              workspace: state.workspace,
                              workspaces: state.workspaces,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (!wide && !immersive && _index != 0)
                  const Divider(height: 1),
                Expanded(
                  child: KeyedSubtree(
                    key: ValueKey<String>('${workspaceKey}_$_index'),
                    child: content,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: bottomBar,
    );
  }
}

class _WorkspaceSelector extends StatelessWidget {
  const _WorkspaceSelector({required this.workspace, required this.workspaces});

  final Workspace? workspace;
  final List<Workspace> workspaces;

  @override
  Widget build(BuildContext context) {
    if (workspaces.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 240, minHeight: 40),
      child: DropdownButton<String>(
        value: workspace?.id,
        underline: const SizedBox.shrink(),
        isDense: false,
        itemHeight: 48,
        items: workspaces
            .map((ws) => DropdownMenuItem<String>(value: ws.id, child: Text(ws.name, overflow: TextOverflow.ellipsis)))
            .toList(),
        onChanged: (value) {
          if (value == null) return;
          for (final ws in workspaces) {
            if (ws.id == value) {
              context.app.selectWorkspace(ws);
              break;
            }
          }
        },
      ),
    );
  }
}

class MoreScreen extends StatelessWidget {
  const MoreScreen({required this.destinations, required this.onOpen, super.key});

  final List<ShellDestination> destinations;
  final ValueChanged<int> onOpen;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ResponsivePageBody(
        maxWidth: 760,
        child: ListView.separated(
          itemCount: destinations.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final item = destinations[index];
            return SmoothReveal(
              delay: Duration(milliseconds: (index * 30).clamp(0, 180)),
              child: InteractiveSurfaceCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                radius: AppTheme.radius,
                onTap: () => onOpen(index),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      alignment: Alignment.center,
                      child: Icon(item.icon, color: AppColors.accent, size: 21),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        item.label,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Artifact panel shown in split workspace on desktop.
class _ArtifactPanel extends StatelessWidget {
  const _ArtifactPanel({required this.workspace, required this.onClose, super.key});

  final Workspace workspace;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Panel header
        Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            border: Border(bottom: BorderSide(color: AppColors.border.withOpacity(0.5))),
          ),
          child: Row(
            children: [
              const Icon(Icons.auto_awesome_motion, color: AppColors.accent, size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Artifacts',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Close panel',
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
        ),
        // Artifact list
        Expanded(
          child: FutureBuilder<List<dynamic>>(
            future: context.app.api.get(
              '/api/v1/workspaces/${workspace.id}/artifacts',
              query: {'limit': '20'},
            ) as Future<List<dynamic>>,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator(strokeWidth: 2));
              }
              if (snapshot.hasError) {
                return Center(child: Text('Error: ${snapshot.error}'));
              }
              final rows = snapshot.data ?? <dynamic>[];
              if (rows.isEmpty) {
                return const Center(
                  child: Text('No artifacts yet', style: TextStyle(color: AppColors.muted, fontSize: 13)),
                );
              }
              final artifacts = rows.whereType<Map<String, dynamic>>().toList();
              return ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: artifacts.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final a = artifacts[index];
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.description_outlined, color: AppColors.accent, size: 20),
                      title: Text(
                        a['title'] ?? 'Untitled',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${a['kind'] ?? 'file'} · v${a['current_version'] ?? 1}',
                        style: const TextStyle(fontSize: 11, color: AppColors.muted),
                      ),
                      trailing: IconButton(
                        tooltip: 'Download',
                        onPressed: () {
                          final apiBase = Uri.base.origin;
                          launchUrl(
                            Uri.parse('$apiBase/api/v1/artifacts/${a['id']}/export'),
                            mode: LaunchMode.externalApplication,
                          );
                        },
                        icon: const Icon(Icons.download, size: 18, color: AppColors.muted),
                      ),
                      onTap: () {
                        // Open artifact in full-screen viewer
                        Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => _ArtifactViewer(artifactId: a['id']),
                        ));
                      },
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Full-screen artifact viewer.
class _ArtifactViewer extends StatelessWidget {
  const _ArtifactViewer({required this.artifactId, super.key});

  final String artifactId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Artifact'),
        leading: const BackButton(),
      ),
      body: FutureBuilder<Map<String, dynamic>>(
        future: context.app.api.get('/api/v1/artifacts/$artifactId') as Future<Map<String, dynamic>>,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator(strokeWidth: 2));
          }
          if (snapshot.hasError) {
            return Center(child: Text('Error: ${snapshot.error}'));
          }
          final data = snapshot.data ?? <String, dynamic>{};
          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data['title'] ?? 'Untitled',
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                Text(
                  '${data['kind'] ?? 'file'} · v${data['current_version'] ?? 1}',
                  style: const TextStyle(color: AppColors.muted, fontSize: 12),
                ),
                const SizedBox(height: 20),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Text(
                    data['content'] ?? '(empty)',
                    style: const TextStyle(fontSize: 14, height: 1.6),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        final apiBase = Uri.base.origin;
                        launchUrl(
                          Uri.parse('$apiBase/api/v1/artifacts/$artifactId/export'),
                          mode: LaunchMode.externalApplication,
                        );
                      },
                      icon: const Icon(Icons.download, size: 18),
                      label: const Text('Download'),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close, size: 18),
                      label: const Text('Close'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}