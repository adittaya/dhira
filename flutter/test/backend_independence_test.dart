import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dhira/config/app_config.dart';
import 'package:dhira/core/api_client.dart';
import 'package:dhira/core/app_scope.dart';
import 'package:dhira/core/app_state.dart';
import 'package:dhira/features/admin/admin_screen.dart';

void main() {
  test('signed-in session stays authenticated when backend discovery fails', () async {
    final client = MockClient((request) async => http.Response(
          jsonEncode({'error': {'code': 'runner_unavailable', 'message': 'No eligible GitHub account available'}}),
          503,
          headers: {'content-type': 'application/json'},
        ));
    final state = AppState(api: ApiClient(client: client, baseUrl: 'http://localhost:8000'));
    state.api.setAccessToken('supabase-user-jwt');
    if (!AppConfig.useBackendDiscovery) return;

    final started = DateTime.now();
    await state.initialize();
    expect(DateTime.now().difference(started).inSeconds, lessThan(2));
    // Discovery runs in the background; allow its first HTTP round-trip.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(state.isAuthenticated, isTrue);
    expect(state.backendReady, isFalse);
    expect(state.backendStatus, 'unavailable');
    expect(state.backendMessage, contains('No eligible GitHub account available'));
    state.dispose();
  });

  testWidgets('Admin Panel opens GitHub Admin tab without a Codespace runner', (tester) async {
    final client = MockClient((request) async {
      if (request.url.path == '/api/v1/infra/github/config') {
        return http.Response(
          jsonEncode({'ok': true, 'config': {'configured': false}}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response(
        jsonEncode({'error': {'code': 'runner_unavailable', 'message': 'Backend runner unavailable'}}),
        503,
        headers: {'content-type': 'application/json'},
      );
    });
    final state = AppState(api: ApiClient(client: client, baseUrl: 'http://localhost:8000'));
    state.api.setAccessToken('supabase-user-jwt');
    if (!AppConfig.useBackendDiscovery) return;

    await tester.pumpWidget(
      AppScope(
        state: state,
        child: const MaterialApp(home: AdminScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Cloudflare control plane online. Backend-dependent admin tabs '
        'appear when a Codespace runner is ready.'), findsOneWidget);
    expect(find.text('GitHub Admin'), findsOneWidget);
    expect(find.text('Admin access'), findsNothing);
    state.dispose();
  });
}
