import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:football_viewer/viewer_tab_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:football_viewer/network_endpoints.dart';
import 'package:football_viewer/screens/channels_page.dart';

void main() {
  setUp(() {
    resetRouteMemoryForTest();
    ViewerTabCache.clearForTesting();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Altare serves the catalog and manual refresh reads the origin', (
    tester,
  ) async {
    const edgeHost = 'nca-channels.go.altare.global';
    final catalogRequests = <Uri>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
      await tester.pumpAndSettle();
      expect(find.text('Cached Sports'), findsOneWidget);
      expect(catalogRequests.map((url) => url.host), [edgeHost]);

      await tester.tap(find.byTooltip('Refresh channels'));
      await tester.pumpAndSettle();
      expect(find.text('Live Sports'), findsOneWidget);
      expect(catalogRequests.last.host, isNot(edgeHost));
      expect(catalogRequests.last.queryParameters['fresh'], isNull); // V3-7
      await tester.pumpWidget(const SizedBox.shrink());
    }, () => MockClient((request) async {
      final channels = <Map<String, String>>[];
      if (request.url.path.endsWith('/channels')) {
        catalogRequests.add(request.url);
        channels.add({
          'id': '00000000-0000-0000-0000-000000000001',
          'name': request.url.host == edgeHost ? 'Cached Sports' : 'Live Sports',
        });
      }
      return http.Response(
        jsonEncode({'ok': true, 'channels': channels, 'matches': []}),
        200,
      );
    }));
  });

  testWidgets(
    'search finds channels beyond the initial viewport without refetching',
    (tester) async {
      var reads = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
          await tester.pumpAndSettle();
          expect(find.text('Channel 200'), findsNothing);
          await tester.enterText(find.byType(TextField), 'channel200');
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          expect(find.text('Channel 200'), findsOneWidget);
          expect(find.text('Channel 1'), findsNothing);
          expect(reads, 1);
          await tester.enterText(find.byType(TextField), 'no such channel');
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          expect(find.text('No matching channels.'), findsOneWidget);
          await tester.tap(find.byTooltip('Clear search'));
          await tester.pumpAndSettle();
          expect(find.text('Channel 1'), findsOneWidget);
          expect(find.text('Channel 200'), findsNothing);
          expect(reads, 1);
        },
        () => MockClient((request) async {
          // EPG is loaded once independently; searching does not re-fetch catalog.
          if (request.url.path.endsWith('/tv-schedule')) {
            return http.Response(jsonEncode({'ok': true, 'channels': []}), 200);
          }
          if (request.url.path.endsWith('/matches')) {
            return http.Response(jsonEncode({'ok': true, 'matches': []}), 200);
          }
          reads++;
          return http.Response(
            jsonEncode({
              'ok': true,
              'channels': List.generate(
                200,
                (i) => {
                  'id': 'id-$i',
                  'name': 'Channel ${i + 1}',
                  'category': 'Sport',
                },
              ),
            }),
            200,
          );
        }),
      );
    },
  );

  testWidgets('cached Channels catalog survives Safari reload and API outage',
      (tester) async {
    const title = 'beIN Sports Test';
    const channelId = '00000000-0000-0000-0000-000000000011';
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      final snapshot = prefs.getString('viewer_public_channel_catalog_v2');
      expect(snapshot, isNotNull);
      expect(snapshot, contains(title));
      expect(snapshot, isNot(contains('private-key')));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }, () => MockClient((request) async {
      if (request.url.path == '/channels') {
        return http.Response(jsonEncode({
          'ok': true,
          'channels': [{
            'id': channelId,
            'name': title,
            'category': 'Sport',
            'image_url': '',
            'key_data': 'private-key',
          }],
        }), 200);
      }
      return http.Response(jsonEncode({'ok': true, 'channels': [],
        'matches': []}), 200);
    }));

    ViewerTabCache.clearForTesting(); // Memory lost; disk survives.
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text(title), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }, () => MockClient((_) async => http.Response('{}', 503)));
  });

  testWidgets(
    'a slow healthy channel catalog never sends a relay request',
    (tester) async {
      const relay = 'nca25-live-relay.vercel.app';
      final regular = Completer<http.Response>();
      var relayReads = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
          await tester.pump(const Duration(seconds: 2));
          expect(relayReads, 0);
          regular.complete(http.Response(
            '{"ok":true,"channels":[{"id":"direct","name":"Direct Channel"}]}',
            200,
          ));
          await tester.pumpAndSettle();
          expect(find.text('Direct Channel'), findsOneWidget);
          expect(relayReads, 0);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        () => MockClient((request) async {
          if (request.url.path.endsWith('/channels')) {
            if (request.url.host != relay) return regular.future;
            relayReads++;
          }
          return http.Response('{"ok":true,"channels":[],"matches":[]}', 200);
        }),
      );
    },
  );

  testWidgets(
    'an empty cache uses the relay when no direct catalog response is valid',
    (tester) async {
      const relay = 'nca25-live-relay.vercel.app';
      final catalogReads = <Uri>[];
      await http.runWithClient(
        () async {
          await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
          await tester.pumpAndSettle();
          expect(find.text('Relay Channel'), findsOneWidget);
          expect(catalogReads.last.host, relay);
          await tester.tap(find.byTooltip('Refresh channels'));
          await tester.pumpAndSettle();
          expect(catalogReads.last.host, relay);
          expect(catalogReads.last.queryParameters['fresh'], isNull); // V3-7
          expect(find.text('Relay Channel'), findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        () => MockClient((request) async {
          if (request.url.path.endsWith('/channels')) {
            catalogReads.add(request.url);
            if (request.url.host != relay) {
              return http.Response('{"ok":true}', 200);
            }
            return http.Response(
              '{"ok":true,"channels":[{"id":"relay","name":"Relay Channel"}]}',
              200,
            );
          }
          return http.Response('{"ok":true,"channels":[],"matches":[]}', 200);
        }),
      );
    },
  );

  testWidgets('channel stream metadata uses the relay automatically and allows a manual retry',
      (tester) async {
    const channelId = '00000000-0000-0000-0000-000000000012';
    var vercelReads = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Offline Channel'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Channel connection failed'), findsOneWidget);
      expect(vercelReads, 1);
      expect(find.text('OTHER CONNECTION'), findsOneWidget);
      await tester.tap(find.text('OTHER CONNECTION'));
      await tester.pumpAndSettle();
      expect(vercelReads, 2);
      expect(find.text('RETRY'), findsOneWidget);
      expect(find.textContaining('Channel service unavailable'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }, () => MockClient((request) async {
      if (request.url.path.endsWith('/streams')) {
        if (request.url.host == 'nca25-live-relay.vercel.app') vercelReads++;
        return http.Response('private-server-token', 503);
      }
      if (request.url.path == '/channels') {
        return http.Response(jsonEncode({'ok': true, 'channels': [{
          'id': channelId, 'name': 'Offline Channel', 'category': 'Sport',
        }]}), 200);
      }
      return http.Response(jsonEncode({
        'ok': true, 'channels': [], 'matches': [],
      }), 200);
    }));
  });

  testWidgets(
    'channel opens directly in portrait with a backup for configured DRM',
    (tester) async {
      Map? opened;
      const bridge = MethodChannel('football_stream/native_player');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(bridge, (call) async {
            if (call.method == 'openPlayer') opened = call.arguments as Map;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(bridge, null),
      );
      await http.runWithClient(
        () async {
          await tester.pumpWidget(const MaterialApp(home: ChannelsPage()));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'channel');
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pumpAndSettle();
          expect(tester.testTextInput.isVisible, isTrue);
          await tester.tap(find.text('Channel'));
          await tester.pumpAndSettle();
          // V3-26: multiple lines show a chooser; pick the ranked first.
          expect(find.byType(BottomSheet), findsOneWidget);
          await tester.tap(find.text('Server 2'));
          await tester.pumpAndSettle();
          // Sources are written to a session file (real IO, V3-35).
          for (var i = 0; i < 10 && opened == null; i++) {
            await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 100)));
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(tester.testTextInput.isVisible, isFalse);
          expect(opened, isNotNull);
          final lines = jsonDecode(
              File(opened!['sourcesFile'] as String).readAsStringSync()) as List;
          // V25: healthy HLS ranks first; the DRM line keeps its gated
          // Vercel fallback + license URL, inline keys dropped (W-11).
          expect(lines.first['portraitStart'], true);
          expect(
            lines.first['url'],
            'https://football-api.nyeinchanaung.us.ci/p/hls-token',
          );
          expect(lines.first.containsKey('routeFallbackUrl'), false);
          expect(
            lines[1]['url'],
            'https://football-api.nyeinchanaung.us.ci/p/drm-token',
          );
          expect(
            lines[1]['routeFallbackUrl'],
            'https://football-api.nyeinchanaung.ccwu.cc/p/drm-token',
          );
          expect(
            lines[1]['routeFallback2Url'],
            'https://nca25-live-relay.vercel.app/p/drm-token',
          );
          expect(lines[1]['keyId'], '');
          expect(lines[1]['keyData'], '');
          expect(lines[1]['clearkeyLicenseUrl'],
              'https://football-api.nyeinchanaung.us.ci/p/drm-token/clearkey');
          expect(lines[2].containsKey('routeFallbackUrl'), false);
          expect(opened!['selectedIndex'], 0);
          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text('Server 1'), findsNothing);
        },
        () => MockClient(
          (request) async => http.Response(
            jsonEncode(
              request.url.path.endsWith('/streams')
                  ? {
                      'ok': true,
                      'streams': [
                        {
                          'id': 'one',
                          'stream_url':
                              'https://football-api.nyeinchanaung.us.ci/p/drm-token',
                          'protected_proxy': true,
                          'stream_type': 'dash',
                          'key_id': 'test-key-id',
                          'key_data': 'test-key-data',
                          'has_clearkey': true,
                          'label': 'Server 1',
                        },
                        {
                          'id': 'two',
                          'stream_url':
                              'https://football-api.nyeinchanaung.us.ci/p/hls-token',
                          'protected_proxy': true,
                          'stream_type': 'hls',
                          'label': 'Server 2',
                        },
                        {
                          'id': 'three',
                          'stream_url':
                              'https://football-api.nyeinchanaung.us.ci/p/incomplete-token',
                          'protected_proxy': true,
                          'stream_type': 'dash',
                          'key_id': 'test-key-id',
                          'label': 'Server 3',
                        },
                      ],
                    }
                  : {
                      'ok': true,
                      'channels': [
                        {
                          'id': '00000000-0000-0000-0000-000000000001',
                          'name': 'Channel',
                          'category': 'Sport',
                        },
                      ],
                    },
            ),
            200,
          ),
        ),
      );
    },
  );

  testWidgets('four channels wrap at phone width and fit one row on desktop', (
    tester,
  ) async {
    for (final width in [390.0, 1100.0]) {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(key: ValueKey(width), home: const ChannelsPage()),
          );
          await tester.pumpAndSettle();
          final a = tester.getRect(find.text('Channel 1'));
          final b = tester.getRect(find.text('Channel 2'));
          final c = tester.getRect(find.text('Channel 3'));
          final d = tester.getRect(find.text('Channel 4'));
          expect(a.top, b.top);
          expect(c.top, d.top);
          if (width < 600) {
            expect(c.top, greaterThan(a.top));
            expect(c.left, a.left);
          } else {
            // Viewer-18: desktop grid fits all four in one row.
            expect(c.top, a.top);
            expect(c.left, greaterThan(b.left));
          }
          expect(b.left, greaterThan(a.left));
          expect(tester.takeException(), isNull);
        },
        () => MockClient(
          (_) async => http.Response(
            jsonEncode({
              'ok': true,
              'channels': List.generate(
                4,
                (i) => {
                  'id': 'id-$i',
                  'name': 'Channel ${i + 1}',
                  'category': 'Sport',
                },
              ),
            }),
            200,
          ),
        ),
      );
    }
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}
