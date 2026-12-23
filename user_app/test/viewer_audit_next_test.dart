import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/viewer_helpers.dart';
import 'package:football_viewer/viewer_tab_cache.dart';

void main() {
  test('V-18 share match id is query-encoded', () {
    final share = matchShareText(
      title: 'A vs B',
      matchId: 'a&b=c d',
      base: 'https://x/',
    );
    expect(share, contains('match=a%26b%3Dc+d'));
  });

  test('V2-29 ICS escapes text, folds long lines, uses match UID', () {
    final ics = matchIcs(
      title: 'A, B; C\\D\n${'မြန်မာ' * 30}',
      kickoffUtc: DateTime.utc(2026, 12, 22, 13),
      league: 'League, One; Two',
      matchId: 'match-42',
    );
    expect(ics, contains('UID:match-42@nca'));
    expect(ics, contains(r'SUMMARY:A\, B\; C\\D\n'));
    expect(ics, contains(r'DESCRIPTION:League\, One\; Two'));
    for (final line in ics.split('\r\n')) {
      expect(line.length, lessThanOrEqualTo(80));
    }
  });

  test('V2-4 fresh home matches are served within TTL', () {
    ViewerTabCache.rememberHomeMatches([
      {'id': 'one'},
    ]);
    expect(ViewerTabCache.freshHomeMatches, hasLength(1));
  });

  viewerPartialRemainderTests();
}

void viewerPartialRemainderTests() {
  test('V-19 realtime update merges locally, preserves stream_count', () {
    final rows = [
      {'id': 'a', 'home_team': 'A', 'stream_count': 3, 'is_featured': true},
      {'id': 'b', 'home_team': 'B', 'stream_count': 1, 'is_featured': true},
    ];
    final applied = applyRealtimeMatchUpdate(rows, {
      'id': 'a',
      'home_team': 'A2',
      'is_live': true,
      'is_featured': true,
      'publish_state': 'published',
    });
    expect(applied, hasLength(2));
    expect(applied![0]['home_team'], 'A2');
    expect(applied[0]['stream_count'], 3);
    // Unfeatured row is removed locally, no refresh needed.
    final removed = applyRealtimeMatchUpdate(rows, {
      'id': 'a',
      'is_featured': false,
    });
    expect(removed!.map((r) => r['id']), ['b']);
    // Unknown non-featured row: identical list, no refresh.
    expect(
      identical(
          applyRealtimeMatchUpdate(rows, {'id': 'z', 'is_featured': false}),
          rows),
      isTrue,
    );
    // Newly featured unknown row: caller must refresh.
    expect(
        applyRealtimeMatchUpdate(rows, {'id': 'z', 'is_featured': true}),
        isNull);
  });

  test('V-24 highlight resume clears on completion', () {
    expect(
        highlightResumeSeconds(positionSeconds: 120, durationSeconds: 600),
        120);
    expect(
        highlightResumeSeconds(positionSeconds: 590, durationSeconds: 600),
        isNull);
    expect(
        highlightResumeSeconds(positionSeconds: 575, durationSeconds: 600),
        isNull);
    expect(highlightResumeSeconds(positionSeconds: 5, durationSeconds: 600),
        isNull);
    expect(highlightResumeSeconds(positionSeconds: 120, durationSeconds: 0),
        120);
  });

  test('V-34 protected share line covers UA/key/token query', () {
    expect(isProtectedShareLine({}, 'https://cdn.example/live.m3u8'), isFalse);
    expect(
        isProtectedShareLine(
            {'userAgent': 'UA'}, 'https://cdn.example/live.m3u8'),
        isTrue);
    expect(
        isProtectedShareLine(
            {'keyId': 'abc'}, 'https://cdn.example/live.mpd'),
        isTrue);
    expect(
        isProtectedShareLine(
            {}, 'https://cdn.example/live.m3u8?token=secret'),
        isTrue);
    expect(isProtectedShareLine({}, 'https://cdn.example/p/tok/live.m3u8'),
        isTrue);
    expect(
        isProtectedShareLine(
            {}, 'https://user:pass@cdn.example/live.m3u8'),
        isTrue);
  });

  test('V-21 private IP bytes incl. DNS-rebinding answers', () {
    expect(isPrivateIpBytes([127, 0, 0, 1]), isTrue);
    expect(isPrivateIpBytes([192, 168, 1, 5]), isTrue);
    expect(isPrivateIpBytes([10, 0, 0, 9]), isTrue);
    expect(isPrivateIpBytes([8, 8, 8, 8]), isFalse);
    expect(isPrivateIpBytes([1, 1, 1, 1]), isFalse);
    // fd00::1 unique-local, fe80::1 link-local, ::1 loopback.
    expect(
        isPrivateIpBytes([0xfd, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        isTrue);
    expect(
        isPrivateIpBytes(
            [0xfe, 0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        isTrue);
    expect(
        isPrivateIpBytes([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        isTrue);
    // ::ffff:127.0.0.1 v4-mapped.
    expect(
        isPrivateIpBytes(
            [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 127, 0, 0, 1]),
        isTrue);
    // Public IPv6 (Cloudflare DNS 2606:4700:4700::1111).
    expect(
        isPrivateIpBytes([
          0x26, 0x06, 0x47, 0x00, 0x47, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 0x11, 0x11
        ]),
        isFalse);
  });
}
