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
  test('VPN state never reorders routes to Vercel-first (V1/V2/V40)',
      () async {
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
    for (final vpn in [false, true, false]) {
      sink.success(vpn);
      // Debounced state update (V2).
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(VpnRoute.active, vpn);
      resetRouteMemoryForTest();
      // Known-no-VPN and known-VPN both order Cloudflare/independent
      // first and Vercel gated last.
      final bases = publicApiBases();
      expect(bases.first, cloudflarePublicBase, reason: 'vpn=$vpn');
      expect(bases.last, vercelBackupBase, reason: 'vpn=$vpn');
      expect(bases, contains(independentPublicBase));
      // Source extraction probes Cloudflare first, Vercel only on failure.
      final policy =
          SourceRoutePolicy(knownPrimary: () => cloudflarePublicBase);
      final calls = <String>[];
      expect(
        await policy.read((base) async {
          calls.add(base);
          if (base != vercelBackupBase) {
            throw StateError('connection offline');
          }
          return base;
        }),
        vercelBackupBase,
      );
      expect(calls, [cloudflarePublicBase, cloudflarePublicBaseAlt, vercelBackupBase]);
      // Playback: Cloudflare primary, Vercel gated recovery, ClearKey
      // license follows each route (no-VPN DASH via Vercel POST kept).
      resetRouteMemoryForTest();
      final lines = playbackSources([
        {
          'url': '$cloudflarePublicBase/p/token/file.mpd?x=1',
          'hasClearKey': true,
        },
        {'url': 'https://media.example/video.mp4'},
      ], preferResponseRoute: true);
      expect(lines.first['url'], '$cloudflarePublicBase/p/token/file.mpd?x=1');
      expect(lines.first['routeFallbackUrl'],
          '$cloudflarePublicBaseAlt/p/token/file.mpd?x=1');
      expect(lines.first['routeFallback2Url'],
          '$vercelBackupBase/p/token/file.mpd?x=1');
      expect(lines.first['clearkeyLicenseUrl'],
          '$cloudflarePublicBase/p/token/clearkey');
      expect(lines.first['routeFallbackLicenseUrl'],
          '$cloudflarePublicBaseAlt/p/token/clearkey');
      expect(lines.first['routeFallback2LicenseUrl'],
          '$vercelBackupBase/p/token/clearkey');
      expect(lines.last['url'], 'https://media.example/video.mp4');
      expect(lines.last.containsKey('routeFallbackUrl'), false);
    }
    sink.endOfStream();
  });

  test('verified Vercel metadata route leads playback; blocked route '
      'fallback is omitted (V8)', () {
    resetRouteMemoryForTest();
    rememberVerifiedPublicApiBase(vercelBackupBase);
    rememberRouteFailure(cloudflarePublicBase);
    final lines = playbackSources([
      {'url': '$cloudflarePublicBase/p/token/file.mpd', 'hasClearKey': true},
    ], preferResponseRoute: true);
    expect(lines.single['url'], '$vercelBackupBase/p/token/file.mpd');
    expect(lines.single['clearkeyLicenseUrl'],
        '$vercelBackupBase/p/token/clearkey');
    // Primary Cloudflare is known-blocked: fallback is the alt alias,
    // never a watchdog retry on the blocked primary.
    expect(lines.single['routeFallbackUrl'],
        '$cloudflarePublicBaseAlt/p/token/file.mpd');
    rememberRouteFailure(cloudflarePublicBaseAlt);
    final blocked = playbackSources([
      {'url': '$cloudflarePublicBase/p/token/file.mpd', 'hasClearKey': true},
    ], preferResponseRoute: true);
    expect(blocked.single.containsKey('routeFallbackUrl'), false);
    resetRouteMemoryForTest();
  });

  test('V39 diagnostic text strips URLs, hosts and tokens', () {
    final clean = sanitiseDiagnosticText(
      'Failed https://secret.example.com/path?token=abc123 '
      'host relay.vercel.app key abcdefghijklmnopqrstuvwxyz012345',
    );
    expect(clean, isNot(contains('secret.example.com')));
    expect(clean, isNot(contains('vercel.app')));
    expect(clean, isNot(contains('abcdefghijklmnopqrstuvwxyz')));
    expect(clean, contains('[link]'));
  });
}
