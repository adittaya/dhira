import 'package:flutter/material.dart';

// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:html' as html;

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
    bool googleCallbackHandled = false;
    try {
      await _state.consumeOAuthCallback();
      googleCallbackHandled = await _state.consumeGoogleCallback();
      await _state.consumeConnectorOAuthCallback();
      await _state.consumeMcpOAuthCallback();
      await _state.initialize();
    } catch (_) {
      _state.finishBoot();
    }
    if (!mounted) return;
    // After a successful Google callback, redirect from /auth/callback to /app/
    // so the browser shows the clean app URL.
    if (googleCallbackHandled && _state.isAuthenticated) {
      html.window.location.replace('/app/');
      return;
    }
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
    // The UI and Cloudflare-hosted Admin Panel remain usable even when no
    // Codespace runner is available; show a compact status banner indicating
    // whether the app is in Cloudflare-only mode or connected to a Codespace
    // backend. Backend discovery auto-retries in the background.
    final showBanner = AppConfig.useBackendDiscovery;
    final showWorkspaceBootstrap =
        !AppConfig.useBackendDiscovery && _state.workspaces.isEmpty;
    return Column(
      children: [
        if (showBanner) _BackendStatusBanner(state: _state),
        Expanded(
          child: showWorkspaceBootstrap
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
              : const AppShell(),
        ),
      ],
    );
  }
}

class _BackendStatusBanner extends StatelessWidget {
  const _BackendStatusBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ready = state.backendStatus == 'ready';
    final starting = state.backendStatus == 'starting'
        || state.backendStatus == 'connecting';

    IconData icon;
    Color iconColor;
    Color bgColor;
    String label;
    String actionLabel;
    VoidCallback? onAction;

    if (ready) {
      icon = Icons.cloud_done;
      iconColor = Colors.green;
      bgColor = Colors.green.withValues(alpha: 0.12);
      label = 'Connected to backend runner — chat, SSE and AI work via Codespace.';
      actionLabel = 'Disconnect';
      onAction = state.retryBackend; // force re-discover (will drop and reconnect)
    } else if (starting) {
      icon = Icons.hourglass_top;
      iconColor = scheme.onPrimaryContainer;
      bgColor = scheme.primaryContainer;
      label = state.backendMessage ?? 'Backend runner is starting…';
      actionLabel = 'Retry';
      onAction = state.retryBackend;
    } else {
      icon = Icons.cloud_off_outlined;
      iconColor = AppColors.danger;
      bgColor = AppColors.danger.withValues(alpha: 0.14);
      label = state.backendMessage ?? 'Cloudflare-only mode. Backend runner unavailable — chat, SSE and AI are disabled.';
      actionLabel = 'Retry';
      onAction = state.retryBackend;
    }

    return Material(
      color: bgColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 16, color: iconColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: onAction,
              child: Text(actionLabel),
            ),
          ],
        ),
      ),
    );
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
