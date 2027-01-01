import 'package:flutter/material.dart';

import 'config/app_config.dart';
import 'core/app_scope.dart';
import 'core/app_state.dart';
import 'features/auth/sign_in_screen.dart';
import 'features/shell/app_shell.dart';
import 'theme/app_theme.dart';
import 'widgets/common.dart';

class DHIRAApp extends StatefulWidget {
  const DHIRAApp({super.key});

  @override
  State<DHIRAApp> createState() => _DHIRAAppState();
}

class _DHIRAAppState extends State<DHIRAApp> {
  final AppState _state = AppState();
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  @override
  void initState() {
    super.initState();
    _boot();
  }

  Future<void> _boot() async {
    try {
      await _state.restoreSession();
    } catch (_) {
      // Secure storage can be unavailable in restricted web contexts. Continue
      // signed out instead of leaving the startup screen visible forever.
    }
    try {
      await _state.consumeOAuthCallback();
      await _state.consumeConnectorOAuthCallback();
      await _state.consumeMcpOAuthCallback();
      await _state.initialize();
    } catch (_) {
      _state.finishBoot();
    }
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final notice = _state.takeNotice();
      if (notice != null) {
        _messengerKey.currentState?.showSnackBar(SnackBar(content: Text(notice)));
      }
    });
  }

  @override
  void dispose() {
    _state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: _state,
      child: AnimatedBuilder(
        animation: _state,
        builder: (context, _) {
          return MaterialApp(
            title: AppConfig.productName,
            scaffoldMessengerKey: _messengerKey,
            debugShowCheckedModeBanner: false,
            theme: AppTheme.dark,
            darkTheme: AppTheme.dark,
            themeMode: _state.themeMode,
            home: _buildHome(),
            builder: (context, child) => Stack(
              children: [
                child ?? const SizedBox.shrink(),
                if (_state.loading && _state.initialised)
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildHome() {
    if (!_state.initialised) {
      return const Scaffold(body: LoadingView(label: 'Starting DHIRA…'));
    }
    if (!_state.isAuthenticated) {
      return const AuthGate();
    }
    return _state.workspaces.isEmpty
        ? Scaffold(
            appBar: AppBar(
              title: const Text(AppConfig.productName),
              actions: [
                IconButton(
                  tooltip: 'Sign out',
                  onPressed: _state.signOut,
                  icon: const Icon(Icons.logout),
                ),
              ],
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: _WorkspaceBootstrap(state: _state),
              ),
            ),
          )
        : const AppShell();
  }
}

class _WorkspaceBootstrap extends StatefulWidget {
  const _WorkspaceBootstrap({required this.state});

  final AppState state;

  @override
  State<_WorkspaceBootstrap> createState() => _WorkspaceBootstrapState();
}

class _WorkspaceBootstrapState extends State<_WorkspaceBootstrap> {
  final _name = TextEditingController(text: 'My workspace');
  final _slug = TextEditingController(text: 'my-workspace');
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final orgs = widget.state.organisations;
      final orgId = orgs.isNotEmpty
          ? orgs.first.id
          : (await widget.state.createOrganisation('My organisation')).id;
      await widget.state.createWorkspace(
        organisationId: orgId,
        name: _name.text.trim(),
        slug: _slug.text.trim(),
      );
    } catch (exc) {
      setState(() => _error = exc.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Icon(Icons.workspaces_outlined, size: 44, color: AppColors.accent),
          const SizedBox(height: 14),
          Text('Create your first workspace', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          const Text('Agents, knowledge and schedules are always scoped to a workspace.'),
          const SizedBox(height: 22),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'Workspace name')),
          const SizedBox(height: 12),
          TextField(controller: _slug, decoration: const InputDecoration(labelText: 'URL slug')),
          if (error != null) ...[
            const SizedBox(height: 10),
            Text(error, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
          ],
          const SizedBox(height: 18),
          FilledButton(onPressed: _busy ? null : _create, child: const Text('Create workspace')),
          const SizedBox(height: 12),
          TextButton(
            onPressed: widget.state.signOut,
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
  }
}
