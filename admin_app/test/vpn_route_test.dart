import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/network_endpoints.dart';
import 'package:football_admin/source_route_policy.dart';

import 'package:football_admin/services/channel_playback_document.dart';

void main() {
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
      expect(channelPreviewRoutes('$cloudflarePublicBase/p/token/index.m3u8'), [
        '$first/p/token/index.m3u8',
        '$next/p/token/index.m3u8',
      ]);
      expect(channelPreviewRoutes('https://example.org/p/token/test'), [
        'https://example.org/p/token/test',
      ]);
      expect(publicDataApiBases().first, first);
      expect(publicApiBases(followVpn: false).first, cloudflarePublicBase);
    }
    sink.endOfStream();
  });
}
