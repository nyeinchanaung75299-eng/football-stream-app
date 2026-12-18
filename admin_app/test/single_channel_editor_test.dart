import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:football_admin/screens/channels_page.dart';

void main() {
  final channelUpdates = <Map<String, dynamic>>[];
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://fixture.example',
        publishableKey: 'test-public',
        httpClient: MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/rpc/save_channel_editor')) {
            channelUpdates.add((jsonDecode(request.body)
                as Map<String, dynamic>)['p_fields'] as Map<String, dynamic>);
          }
          final rows = request.url.path.endsWith('/channels')
              ? [
                  {
                    'id': 'channel',
                    'name': 'TV',
                    'category': 'Sport',
                    'is_active': true
                  }
                ]
              : [
                  {
                    'id': 'line',
                    'label': 'Server 1',
                    'stream_url': 'https://media.example/live.m3u8'
                  }
                ];
          return http.Response(jsonEncode(rows), 200,
              headers: {'content-type': 'application/json'}, request: request);
        }),
        authOptions: const FlutterAuthClientOptions(
            persistSession: false,
            autoRefreshToken: false,
            detectSessionInUri: false));
  });
  testWidgets('advanced line controls add, label and remove a draft line', (tester) async {
    tester.view.physicalSize = const Size(800, 1460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage lines'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add line'));
    await tester.pumpAndSettle();
    Finder lineLabel(String value) => find.byWidgetPredicate(
      (widget) => widget is TextField && widget.decoration?.labelText == 'Line label *' &&
          widget.controller?.text == value,
    );
    expect(lineLabel('Server 1'), findsOneWidget);
    expect(lineLabel('Server 2'), findsOneWidget);
    final newLine = find.ancestor(of: lineLabel('Server 2'), matching: find.byType(ListTile));
    await tester.ensureVisible(newLine);
    await tester.tap(find.descendant(of: newLine, matching: find.byTooltip('Remove line')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove line'));
    await tester.pumpAndSettle();
    expect(lineLabel('Server 2'), findsNothing);
  });
  tearDownAll(() async => Supabase.instance.dispose());
  setUp(channelUpdates.clear);
  testWidgets(
      'editing a channel exposes one stream without server or add-line controls',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TV'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Channel'), findsOneWidget);
    expect(find.text('Line label *'), findsNothing);
    expect(find.text('ADD LINE'), findsNothing);
    expect(find.text('Line 1'), findsNothing);
    expect(find.widgetWithText(TextField, 'Stream URL (M3U8 / MPD / MP4) *'),
        findsOneWidget);
  });
  for (final changeLogo in [false, true]) {
    testWidgets(
        'saving channel ${changeLogo ? "protects an edited logo" : "keeps source logo sync when unchanged"}',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('TV'));
      await tester.pumpAndSettle();
      if (changeLogo) {
        await tester.enterText(
            find.widgetWithText(TextField, 'Image URL (HTTPS)'),
            'https://example.org/verified-logo.png');
      }
      final form = find.ancestor(
          of: find.widgetWithText(TextField, 'Channel name *'),
          matching: find.byType(ListView));
      await tester.scrollUntilVisible(find.text('Save channel'), 400,
          scrollable: find
              .descendant(of: form, matching: find.byType(Scrollable))
              .first);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save channel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save channel'));
      await tester.pumpAndSettle();
      expect(channelUpdates, hasLength(1));
      if (changeLogo) {
        expect(channelUpdates.single['image_locked'], true);
      } else {
        expect(channelUpdates.single.containsKey('image_locked'), false);
      }
    });
  }
}
