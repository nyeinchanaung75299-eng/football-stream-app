import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/screens/github_sources_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://database.fixture.test',
      publishableKey: 'fixture-public',
      authOptions: const FlutterAuthClientOptions(
        persistSession: false,
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': 'fixture-session',
      'refresh_token': 'fixture-refresh',
      'token_type': 'bearer',
      'user': {
        'id': '00000000-0000-4000-8000-000000000001',
        'app_metadata': {},
        'user_metadata': {},
        'aud': 'authenticated',
        'created_at': '2026-10-01T00:00:00Z',
      },
    }));
  });
  tearDownAll(() async => Supabase.instance.dispose());

  testWidgets('a saved custom source can preview and save a new JSON mapping',
      (tester) async {
    const repository = 'example-owner/fixtures';
    var saved = 'events.json';
    final actions = <String>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: GithubSourcesPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Source actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit JSON mapping'));
      await tester.pumpAndSettle();
      expect(find.text('events.json'), findsOneWidget);
      final url =
          find.widgetWithText(TextField, 'Public GitHub repository URL *');
      expect(tester.widget<TextField>(url).enabled, isFalse);
      expect(find.text('Save mapping'), findsNothing);
      await tester.enterText(
        find.widgetWithText(TextField, 'JSON file path *'),
        'fixtures.json',
      );
      await tester.tap(find.text('Preview'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save mapping'));
      await tester.pumpAndSettle();
      expect(saved, 'fixtures.json');
      expect(actions, [
        'github_sources',
        'github_mapping',
        'github_preview',
        'github_update_mapping',
        'github_sources',
      ]);
      expect(tester.takeException(), isNull);
    },
        () => MockClient((request) async {
              final body = jsonDecode(request.body) as Map;
              final action = body['action'].toString();
              actions.add(action);
              final data = switch (action) {
                'github_sources' => {
                    'entries': [
                      {
                        'repository': repository,
                        'enabled': true,
                        'built_in': false,
                        'entries': 2
                      },
                    ],
                  },
                'github_mapping' => {
                    'mapping': {
                      'path': saved,
                      'rows': 'events',
                      'home': 'home',
                      'away': 'away'
                    },
                  },
                'github_preview' => {
                    'count': 2,
                    'files': ['fixtures.json'],
                    'sample': [],
                  },
                'github_update_mapping' => <String, Object?>{},
                _ => throw StateError(action),
              };
              if (action == 'github_preview' ||
                  action == 'github_update_mapping') {
                expect(body['url'], 'https://github.com/$repository');
                expect(body['mapping']['path'], 'fixtures.json');
              }
              if (action == 'github_update_mapping')
                saved = body['mapping']['path'].toString();
              return http.Response(jsonEncode({'ok': true, ...data}), 200,
                  headers: {'content-type': 'application/json'});
            }));
  });
}
