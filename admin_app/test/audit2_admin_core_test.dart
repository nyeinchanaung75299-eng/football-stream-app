import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:football_admin/network_endpoints.dart';
import 'package:football_admin/services/fixture_badge_enrichment.dart';
import 'package:football_admin/services/gateway_request.dart';
import 'package:football_admin/services/manual_source_url.dart';
import 'package:football_admin/services/source_resolution_cache.dart';
import 'package:football_admin/services/stream_preview_diagnostics.dart';
import 'package:football_admin/widgets/admin_feedback.dart';

void main() {
  test('A-15 gateway retry allowlist excludes writes; idempotent scan '
      'actions fail over (396 stale fix)', () {
    expect(GatewayRequest.canRetry('stream-health', {'action': 'job_status'}),
        isTrue);
    expect(GatewayRequest.canRetry('stream-health', {'action': 'preview'}),
        isTrue);
    // start/pause/resume are idempotent server-side (start returns the
    // existing active job); excluding them meant a blocked Cloudflare
    // route never failed over and the scan never started.
    for (final action in ['start_job', 'pause_job', 'resume_job']) {
      expect(GatewayRequest.canRetry('stream-health', {'action': action}),
          isTrue, reason: action);
    }
    for (final action in ['cancel_job', 'record_playback']) {
      expect(GatewayRequest.canRetry('stream-health', {'action': action}),
          isFalse, reason: action);
    }
    expect(GatewayRequest.canRetry('stream-health', {'channel_id': 'x'}),
        isFalse);
    expect(GatewayRequest.canRetry('soco-links', {'action': 'streams'}),
        isFalse);
    expect(GatewayRequest.canRetry('source-match-list', {'action': 'catalog'}),
        isTrue);
    expect(GatewayRequest.canRetry('viewer-notify', {'title': 'x'}), isFalse);
    // Audience preview is read-only and must fail over; sends must not.
    expect(
        GatewayRequest.canRetry(
            'viewer-notify', {'action': 'preview_audience'}),
        isTrue);
    expect(
        GatewayRequest.canRetry(
            'viewer-notify', {'action': 'refresh_delivery'}),
        isFalse);
    expect(GatewayRequest.canRetry('auto-match-channels', {'match_id': 'x'}),
        isFalse);
  });

  test('A-16 write 404 does not fail over or go direct', () async {
    var calls = 0;
    var direct = 0;
    final request = GatewayRequest(
      bases: const ['https://first.test', 'https://second.test'],
      send: (_, __, ___) async {
        calls++;
        return http.Response('not found', 404);
      },
      refresh: () async => null,
      direct: () async {
        direct++;
        return {};
      },
    ).run('system-monitor', 'token', body: {'action': 'connect'});
    await expectLater(request, throwsA(isA<StateError>()));
    expect(calls, 1);
    expect(direct, 0);
  });

  test('A-29 redaction hides email, JWT and URL secrets', () {
    final text = redactedErrorDetails(
        'user a@b.com eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature '
        'https://user:pass@host.example/x.m3u8?token=abc123&ok=1 key_data: deadbeef');
    expect(text, isNot(contains('a@b.com')));
    expect(text, isNot(contains('eyJ')));
    expect(text, isNot(contains('pass@')));
    expect(text, isNot(contains('abc123')));
    expect(text, isNot(contains('deadbeef')));
  });

  test('A-35 private badge/manual/source hosts are rejected', () {
    expect(verifiedBadgeUrl('https://172.16.0.5/logo.png'), isNull);
    expect(verifiedBadgeUrl('https://100.64.0.5/logo.png'), isNull);
    expect(verifiedBadgeUrl('https://cdn.example/logo.png'), isNotNull);
    expect(isValidManualStreamUrl('https://192.168.1.2/live.m3u8'), isFalse);
    expect(sourcePlayerPage('http://example.com/watch'), isNull);
    expect(sourcePlayerPage('https://127.0.0.1/watch'), isNull);
    expect(sourcePlayerPage('https://example.com/watch'), isNotNull);
    expect(previewUrlForDisplay('https://user:pass@host.example/x?token=1'),
        isNot(contains('pass')));
  });

  test('A-14 resolution cache canonical key, force and copies', () async {
    SourceResolutionCache.clear();
    var calls = 0;
    Future<Map<String, dynamic>> fetch() async {
      calls++;
      return {
        'lines': [
          {'url': 'https://cdn.example/$calls.m3u8'}
        ]
      };
    }

    final first = await SourceResolutionCache.load(
        'soco', {'a': 1, 'b': 2}, fetch);
    first['lines'] = [];
    final second = await SourceResolutionCache.load(
        'soco', {'b': 2, 'a': 1}, fetch);
    expect(calls, 1);
    expect((second['lines'] as List).length, 1);
    await SourceResolutionCache.load('soco', {'a': 1, 'b': 2}, fetch,
        force: true);
    expect(calls, 2);
  });

  test('A-03 public data bases keep Vercel last', () {
    final bases = publicDataApiBases(preferVercel: true);
    expect(bases.last, vercelBackupBase);
    expect(bases.first, isNot(vercelBackupBase));
  });
}

