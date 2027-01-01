import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dhira/features/admin/github_config_card.dart';
import 'package:dhira/models/models.dart';
import 'package:dhira/theme/app_theme.dart';

void main() {
  test('AdminGitHubConfig parses sanitized write-only status payload', () {
    final config = AdminGitHubConfig.fromJson(<String, dynamic>{
      'configured': true,
      'source': 'admin',
      'admin_login': 'repo-admin',
      'email': 'owner@example.com',
      'repository': 'octo/private-repo',
      'repository_private': true,
      'repository_default_branch': 'main',
      'repository_html_url': 'https://github.com/octo/private-repo',
      'repository_permissions': <String, dynamic>{'admin': true, 'push': true},
      'token_configured': true,
      'token_write_only': true,
      'validated_at': '2026-01-01T00:00:00Z',
      'created_at': '2026-01-01T00:00:00Z',
      'updated_at': '2026-01-01T00:00:00Z',
      'deploy_accounts_configured': 3,
      'admin_account_cannot_deploy': true,
    });

    expect(config.isConfigured, isTrue);
    expect(config.isSourceAdmin, isTrue);
    expect(config.sourceLabel, 'Admin configured');
    expect(config.adminLogin, 'repo-admin');
    expect(config.repository, 'octo/private-repo');
    expect(config.repositoryPrivate, isTrue);
    expect(config.hasAdminPermission, isTrue);
    expect(config.tokenConfigured, isTrue);
    expect(config.tokenWriteOnly, isTrue);
    expect(config.deployAccountsConfigured, 3);
    expect(config.adminAccountCannotDeploy, isTrue);
    expect(config.validatedAt, isNotNull);
  });

  test('AdminGitHubConfig defaults are safe for env fallback and missing fields', () {
    final config = AdminGitHubConfig.fromJson(const <String, dynamic>{});

    expect(config.isConfigured, isFalse);
    expect(config.isSourceAdmin, isFalse);
    expect(config.repository, '');
    expect(config.tokenConfigured, isFalse);
    expect(config.tokenWriteOnly, isTrue);
    expect(config.adminAccountCannotDeploy, isTrue);
    expect(config.hasAdminPermission, isFalse);
  });

  testWidgets('GitHubConfigCard validates, saves write-only token, and clears token field',
      (tester) async {
    String? savedLogin;
    String? savedRepository;
    String? savedEmail;
    String? savedToken;
    var clearCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: GitHubConfigCard(
              config: AdminGitHubConfig(
                configured: false,
                repository: 'env/repo',
              ),
              loading: false,
              onSave: ({
                required String adminLogin,
                required String repository,
                required String email,
                required String token,
              }) async {
                savedLogin = adminLogin;
                savedRepository = repository;
                savedEmail = email;
                savedToken = token;
                return null;
              },
              onClear: () async {
                clearCalls += 1;
                return null;
              },
            ),
          ),
        ),
      ),
    );

    expect(
      find.textContaining('can never create, run, or deploy Codespaces'),
      findsOneWidget,
    );
    expect(find.text('Clear admin config'), findsNothing);

    await tester.tap(find.text('Save GitHub config'));
    await tester.pump();
    expect(find.text('Admin GitHub account is required'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('github-admin-login')),
      'repo-admin',
    );
    await tester.enterText(
      find.byKey(const Key('github-repository')),
      'https://github.com/octo/private-repo',
    );
    await tester.enterText(
      find.byKey(const Key('github-email')),
      'owner@example.com',
    );
    await tester.enterText(
      find.byKey(const Key('github-token')),
      'ghp_writeOnlySecret1234567890',
    );
    await tester.tap(find.text('Save GitHub config'));
    await tester.pumpAndSettle();

    expect(savedLogin, 'repo-admin');
    expect(savedRepository, 'https://github.com/octo/private-repo');
    expect(savedEmail, 'owner@example.com');
    expect(savedToken, 'ghp_writeOnlySecret1234567890');
    final tokenField = tester.widget<TextField>(
      find.byKey(const Key('github-token')),
    );
    expect(tokenField.controller?.text, isEmpty);
    expect(clearCalls, 0);
  });

  testWidgets('GitHubConfigCard allows keeping stored token and confirms clear',
      (tester) async {
    String? savedToken;
    var clearCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: GitHubConfigCard(
              config: AdminGitHubConfig(
                configured: true,
                source: 'admin',
                adminLogin: 'repo-admin',
                email: 'owner@example.com',
                repository: 'octo/private-repo',
                repositoryPrivate: true,
                repositoryPermissions: const <String, bool>{'admin': true},
                tokenConfigured: true,
                deployAccountsConfigured: 2,
              ),
              loading: false,
              onSave: ({
                required String adminLogin,
                required String repository,
                required String email,
                required String token,
              }) async {
                savedToken = token;
                return null;
              },
              onClear: () async {
                clearCalls += 1;
                return null;
              },
            ),
          ),
        ),
      ),
    );

    expect(find.text('CONFIGURED'), findsOneWidget);
    expect(find.text('Clear admin config'), findsOneWidget);
    expect(find.textContaining('Deploy account tokens: 2'), findsOneWidget);

    await tester.tap(find.text('Save GitHub config'));
    await tester.pumpAndSettle();
    expect(savedToken, '');

    await tester.tap(find.text('Clear admin config'));
    await tester.pumpAndSettle();
    expect(find.text('Clear admin GitHub config?'), findsOneWidget);
    expect(clearCalls, 0);

    await tester.tap(find.widgetWithText(FilledButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(clearCalls, 1);
  });
}
