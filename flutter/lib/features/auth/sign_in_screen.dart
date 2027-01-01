import 'package:flutter/material.dart';

import '../../config/app_config.dart';
import '../../core/api_exception.dart';
import '../../core/app_scope.dart';
import '../../core/platform_url.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion.dart';

/// Sign-in gate supporting Google OAuth and allowlisted developer email/password
/// sign-in. The Supabase OAuth redirect returns to `/app/` where
/// [AppState.consumeOAuthCallback] stores the session.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _busyGoogle = false;
  bool _busyPassword = false;
  bool _obscurePassword = true;
  String? _error;

  bool get _busy => _busyGoogle || _busyPassword;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _startGoogleSignIn() async {
    if (!AppConfig.hasPublicAuthConfig) {
      setState(() => _error = 'Google sign-in is not configured for this build.');
      return;
    }
    if (AppConfig.googleClientId.isEmpty) {
      setState(() => _error = 'Google OAuth client ID is not configured. Set GOOGLE_OAUTH_CLIENT_ID.');
      return;
    }
    setState(() {
      _busyGoogle = true;
      _error = null;
    });
    context.app.clearError();
    try {
      final state = DateTime.now().microsecondsSinceEpoch.toString();
      await navigateToExternal(AppConfig.googleAuthorizeUrl(state));
    } catch (exc) {
      if (mounted) {
        setState(() {
          _error = 'Could not open Google sign-in: $exc';
          _busyGoogle = false;
        });
      }
    }
  }

  Future<void> _signInWithEmail() async {
    if (!AppConfig.hasPublicAuthConfig) {
      setState(() => _error = 'Sign-in is not configured for this build.');
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _busyPassword = true;
      _error = null;
    });
    context.app.clearError();
    try {
      await context.app.signInWithPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );
    } on ApiException catch (exc) {
      if (mounted) setState(() => _error = exc.message);
    } catch (exc) {
      if (mounted) setState(() => _error = 'Sign-in failed: $exc');
    } finally {
      if (mounted) setState(() => _busyPassword = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // Surface boot/discovery failures (e.g. rejected user token or no active
    // runner) instead of returning silently to the sign-in screen.
    final visibleError = _error ?? context.app.error;
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -0.55),
                    radius: 0.95,
                    colors: [
                      AppColors.accent.withValues(alpha: theme.brightness == Brightness.dark ? 0.14 : 0.10),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SmoothReveal(
                        child: Column(
                          children: [
                            Container(
                              width: 64,
                              height: 64,
                              decoration: BoxDecoration(
                                color: AppColors.accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: AppColors.accent.withValues(alpha: 0.35),
                                ),
                              ),
                              alignment: Alignment.center,
                              child: const Icon(Icons.auto_awesome, size: 32, color: AppColors.accent),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              AppConfig.productName,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.6,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Your agents, tools and knowledge in one secure workspace.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.onSurfaceVariant, height: 1.4),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 28),
                      if (AppConfig.hasPublicAuthConfig) ...[
                        SmoothReveal(
                          delay: const Duration(milliseconds: 60),
                          child: Container(
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: scheme.surface.withValues(alpha: 0.94),
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(color: scheme.outline),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.18),
                                  blurRadius: 28,
                                  offset: const Offset(0, 12),
                                ),
                              ],
                            ),
                            child: Form(
                              key: _formKey,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'Developer sign-in',
                                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 12),
                                  TextFormField(
                                    controller: _emailController,
                                    enabled: !_busy,
                                    keyboardType: TextInputType.emailAddress,
                                    textInputAction: TextInputAction.next,
                                    autofillHints: const [AutofillHints.email],
                                    decoration: const InputDecoration(
                                      labelText: 'Email',
                                      prefixIcon: Icon(Icons.email_outlined, size: 20),
                                    ),
                                    validator: (value) {
                                      final v = value?.trim() ?? '';
                                      if (v.isEmpty || !v.contains('@')) {
                                        return 'Enter a valid email address';
                                      }
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 12),
                                  TextFormField(
                                    controller: _passwordController,
                                    enabled: !_busy,
                                    obscureText: _obscurePassword,
                                    textInputAction: TextInputAction.done,
                                    autofillHints: const [AutofillHints.password],
                                    onFieldSubmitted: (_) => _busy ? null : _signInWithEmail(),
                                    decoration: InputDecoration(
                                      labelText: 'Password',
                                      prefixIcon: const Icon(Icons.lock_outline, size: 20),
                                      suffixIcon: IconButton(
                                        tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                                        onPressed: () =>
                                            setState(() => _obscurePassword = !_obscurePassword),
                                        icon: Icon(
                                          _obscurePassword
                                              ? Icons.visibility_outlined
                                              : Icons.visibility_off_outlined,
                                          size: 20,
                                        ),
                                      ),
                                    ),
                                    validator: (value) {
                                      if ((value ?? '').isEmpty) {
                                        return 'Enter your password';
                                      }
                                      return null;
                                    },
                                  ),
                                  const SizedBox(height: 16),
                                  PressableScale(
                                    enabled: !_busy,
                                    onTap: _busy ? null : _signInWithEmail,
                                    child: FilledButton(
                                      onPressed: _busy ? null : _signInWithEmail,
                                      child: _busyPassword
                                          ? const SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(strokeWidth: 2),
                                            )
                                          : const Text('Sign in with Email'),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        SmoothReveal(
                          delay: const Duration(milliseconds: 110),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  const Expanded(child: Divider()),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    child: Text(
                                      'OR',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  const Expanded(child: Divider()),
                                ],
                              ),
                              const SizedBox(height: 18),
                              PressableScale(
                                enabled: !_busy,
                                onTap: _busy ? null : _startGoogleSignIn,
                                child: OutlinedButton.icon(
                                  onPressed: _busy ? null : _startGoogleSignIn,
                                  icon: const Icon(Icons.login),
                                  label: Text(_busyGoogle ? 'Opening Google…' : 'Continue with Google'),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: scheme.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: scheme.outline),
                          ),
                          child: const Text(
                            'Run with --dart-define=NEXT_PUBLIC_SUPABASE_URL=... '
                            '--dart-define=SUPABASE_ANON_KEY=... to enable sign-in, '
                            'or use DEV_USER_ID for local API development.',
                          ),
                        ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        child: visibleError != null && visibleError.isNotEmpty
                            ? Container(
                                margin: const EdgeInsets.only(top: 14),
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                decoration: BoxDecoration(
                                  color: AppColors.danger.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: AppColors.danger.withValues(alpha: 0.4)),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.error_outline, color: AppColors.danger, size: 18),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        visibleError,
                                        style: const TextStyle(color: AppColors.danger, fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'Only authorised accounts can access this workspace.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
