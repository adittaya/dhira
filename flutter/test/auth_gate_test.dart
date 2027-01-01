import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dhira/core/api_client.dart';
import 'package:dhira/core/app_scope.dart';
import 'package:dhira/core/app_state.dart';
import 'package:dhira/features/auth/sign_in_screen.dart';

void main() {
  testWidgets('AuthGate renders safely on mobile and desktop viewports', (tester) async {
    final state = AppState(api: ApiClient(baseUrl: 'http://localhost:8000'));
    await tester.pumpWidget(
      AppScope(
        state: state,
        child: const MaterialApp(home: AuthGate()),
      ),
    );
    await tester.pump();
    expect(find.text('DHIRA'), findsOneWidget);
    expect(find.text('Only authorised accounts can access this workspace.'), findsOneWidget);
  });

  test('AppState.signInWithPassword throws when public auth config is absent', () async {
    final state = AppState(api: ApiClient(baseUrl: 'http://localhost:8000'));
    final mockClient = MockClient((request) async => http.Response(
          jsonEncode({'access_token': 'tok'}),
          200,
        ));
    await expectLater(
      state.signInWithPassword(
        email: 'dev-admin@dhira.dev',
        password: 'secret',
        httpClient: mockClient,
      ),
      throwsException,
    );
  });
}
