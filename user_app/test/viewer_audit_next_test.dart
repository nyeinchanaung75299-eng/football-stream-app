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
}
