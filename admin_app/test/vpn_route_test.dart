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
      // Shared VpnRoute debounces flapping for 500ms (Viewer V2).
      await Future<void>.delayed(const Duration(milliseconds: 550));
      // A3-1: CF first regardless of VPN; Vercel gated fallback.
      final first = cloudflarePublicBase;
      final next = vercelBackupBase;
      expect(publicApiBases().first, first);
      policy.invalidate();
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
      // A-45: preview never rides Vercel, regardless of VPN state.
      expect(channelPreviewRoutes('$cloudflarePublicBase/p/token/index.m3u8'), [
        '$cloudflarePublicBase/p/token/index.m3u8',
        '$cloudflarePublicBaseAlt/p/token/index.m3u8',
      ]);
      expect(channelPreviewRoutes('https://example.org/p/token/test'), [
        'https://example.org/p/token/test',
      ]);
      // A-03: public data independent/CF first, Vercel last.
      expect(publicDataApiBases().first,
          vpn ? cloudflarePublicBase : independentPublicBase);
      expect(publicDataApiBases().last, vercelBackupBase);
      expect(publicApiBases(followVpn: false).first, cloudflarePublicBase);
    }
    sink.endOfStream();
  });
}
