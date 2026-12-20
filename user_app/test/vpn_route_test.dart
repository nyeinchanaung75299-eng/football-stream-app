import "package:football_viewer/playback_routes.dart";
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/network_endpoints.dart';
import 'package:football_viewer/source_route_policy.dart';

import 'package:football_viewer/screens/network_diagnostics_page.dart';

void main() {
  test('diagnostics prefer a current match over stale mirror data', () {
    final mirror = [
      {'id': 'old', 'stream_count': 2},
    ];
    expect(
      diagnosticMatchId([
        {'id': 'new', 'stream_count': 1},
      ], mirror),
      'new',
    );
    expect(diagnosticMatchId([], mirror), 'old');
    expect(
      diagnosticMatchId([
        {'id': '../unsafe', 'stream_count': 1},
      ], []),
      isNull,
    );
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  test('default network changes reorder reads and preserve recovery', () async {
    late MockStreamHandlerEventSink sink;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          const EventChannel('nca/default_vpn'),
          MockStreamHandler.inline(
            onListen: (_, events) {
              sink = events;
              sink.success(false);
            },
          ),
        );
    await VpnRoute.initialize();
    final policy = SourceRoutePolicy(knownPrimary: () => cloudflarePublicBase);
    for (final vpn in [false, true, false]) {
      sink.success(vpn);
      await Future<void>.delayed(Duration.zero);
      final first = vpn ? cloudflarePublicBase : vercelBackupBase;
      final next = vpn ? vercelBackupBase : cloudflarePublicBase;
      expect(publicApiBases().first, first);
      final calls = <String>[];
      expect(
        await policy.read((base) async {
          calls.add(base);
          if (base == first) throw StateError('offline');
          return base;
        }),
        next,
      );
      expect(calls, [first, next]);
      final lines = playbackSources([
        {
          'url': '$cloudflarePublicBase/p/token/file.mpd?x=1',
          'hasClearKey': true,
        },
        {'url': 'https://media.example/video.mp4'},
      ], preferResponseRoute: true);
      expect(lines.first['url'], '$first/p/token/file.mpd?x=1');
      expect(lines.first['routeFallbackUrl'], '$next/p/token/file.mpd?x=1');
      expect(lines.first['clearkeyLicenseUrl'], '$first/p/token/clearkey');
      expect(lines.first['routeFallbackLicenseUrl'], '$next/p/token/clearkey');
      expect(lines.last['url'], 'https://media.example/video.mp4');
      expect(lines.last.containsKey('routeFallbackUrl'), false);
    }
    sink.endOfStream();
  });
}
