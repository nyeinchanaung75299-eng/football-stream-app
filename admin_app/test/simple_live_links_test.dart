import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:football_admin/screens/live_links_page.dart';
import 'package:football_admin/screens/edit_live_page.dart';

void main() {
  late MockClient client;
  Map<String, dynamic>? saved;
  final deletionCalls = <String>[];
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    client = MockClient((request) async {
      Object data = [];
      if (request.url.path.endsWith('/matches')) {
        data = [
          {
            'id': 'match-1',
            'home_team': 'Home',
            'away_team': 'Away',
            'league': 'League',
            'kickoff_at': '2026-10-29T12:00:00Z',
            'is_active': true,
            'is_featured': true,
            'publish_state': 'published'
          }
        ];
      } else if (request.url.path.contains('/rpc/')) {
        deletionCalls.add(request.url.pathSegments.last);
        data = {'deleted': true};
      } else if (request.method == 'POST') {
        saved = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
      }
      return http.Response(jsonEncode(data), 200,
          headers: {'content-type': 'application/json'}, request: request);
    });
    await Supabase.initialize(
        url: 'https://fixture.example',
        publishableKey: 'test-public',
        httpClient: client,
        authOptions: const FlutterAuthClientOptions(
            persistSession: false,
            autoRefreshToken: false,
            detectSessionInUri: false));
  });
  tearDownAll(() async => Supabase.instance.dispose());

  testWidgets('cancel, Delete match and Move to Highlights use distinct actions',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EditLivePage()));
    await tester.pumpAndSettle();
    for (final choice in ['Cancel', 'Delete match', 'Move to Highlights']) {
      await tester.tap(find.byTooltip('Remove match or links'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove match'));
      await tester.pumpAndSettle();
      expect(find.text('Remove match from Live?'), findsOneWidget);
      await tester.tap(find.text(choice));
      await tester.pumpAndSettle();
      if (choice == 'Cancel') expect(deletionCalls, isEmpty);
    }
    expect(deletionCalls, [
      'permanently_delete_match',
      'move_live_match_to_highlights',
    ]);
  });

  testWidgets('tap a match opens simple form and saves stream metadata',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: LiveLinksPage()));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('|'));
    expect(find.text('Resolution'), findsNothing);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Live Links Upload'), findsOneWidget);
    expect(find.text('Advanced options'), findsNothing);
    // A-20: one compact stream-type selector (auto-detect default).
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    expect(find.text('Stream type'), findsOneWidget);
    final linkField =
        tester.widget<TextField>(find.widgetWithText(TextField, 'Stream URL *'));
    expect(linkField.keyboardType, TextInputType.text);
    expect(linkField.enableSuggestions, isTrue,
        reason:
            'false adds Android VISIBLE_PASSWORD and forces some secure IMEs');
    expect(linkField.autocorrect, isFalse);
    Future<void> fill(String label, String value) async {
      final field = find.widgetWithText(TextField, label);
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
    }

    await fill('Line label *', '1080p');
    await fill('Stream URL *', 'https://media.example/live.mpd');
    await fill('Referer (optional)', 'https://player.example');
    await fill('Origin (optional)', 'https://player.example');
    await fill('ClearKey ID (optional)', '00112233445566778899aabbccddeeff');
    await fill('ClearKey value (optional)', 'ffeeddccbbaa99887766554433221100');
    tester.testTextInput.hide();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Save line'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save line'));
    await tester.pumpAndSettle();
    expect(saved?['match_id'], 'match-1');
    expect(saved?['stream_type'], 'dash');
    expect(saved?['resolution'], '1080p');
    expect(saved?['referer'], 'https://player.example');
    expect(saved?['key_id'], '00112233445566778899aabbccddeeff');
    expect(find.text('Line added.'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('|'));
  });
}
