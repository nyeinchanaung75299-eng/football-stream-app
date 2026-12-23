import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/viewer_helpers.dart';

void main() {
  test('countdown and friendly kickoff', () {
    final now = DateTime(2026, 12, 21, 19, 0);
    expect(kickoffCountdown(DateTime(2026, 12, 21, 21, 15), now), '2h 15m');
    expect(
      kickoffCountdown(now.subtract(const Duration(minutes: 1)), now),
      isNull,
    );
    expect(
      friendlyKickoffLabel(DateTime(2026, 12, 21, 21, 30), now, burmese: false),
      'Today 9:30 PM',
    );
    expect(
      friendlyKickoffLabel(DateTime(2026, 12, 22, 9, 0), now, burmese: true),
      contains('မနက်ဖြန်'),
    );
    expect(myanmarWeekday(1), 'တနင်္လာ');
  });
  test('initials, tags, duration, score', () {
    expect(nameInitials('Manchester United'), 'MU');
    expect(nameInitials('Arsenal'), 'AR');
    expect(
      lineTags(label: 'English HD', resolution: '1080p', streamType: 'hls'),
      ['HD', 'EN', 'HLS'],
    );
    expect(durationLabel({'duration_seconds': 754}), '12 min');
    expect(scoreLabel({'home_score': 2, 'away_score': 1}), '2 - 1');
    expect(scoreLabel({}), isNull);
  });
  test('line ranking prefers healthy, low-data prefers SD', () {
    final lines = [
      {'healthStatus': 'slow', 'streamType': 'hls', 'resolution': '1080p'},
      {'healthStatus': 'healthy', 'streamType': 'hls', 'resolution': '1080p'},
      {'healthStatus': 'healthy', 'streamType': 'hls', 'resolution': '360p'},
    ];
    expect(rankLines(lines, preferLowData: false).first['resolution'], '1080p');
    expect(rankLines(lines, preferLowData: true).first['resolution'], '360p');
  });
  test('data estimate, quiet hours, share, ics', () {
    expect(estimateDataMb(seconds: 3600, height: 720), closeTo(1125, 1));
    expect(formatDataMb(2048), '2.00 GB');
    expect(inQuietHours(DateTime(2026, 1, 1, 23, 30), 23, 7), isTrue);
    expect(inQuietHours(DateTime(2026, 1, 1, 12), 23, 7), isFalse);
    final share = matchShareText(
      title: 'A vs B',
      matchId: 'abc',
      base: 'https://x/',
    );
    expect(share, contains('?match=abc'));
    expect(share, isNot(contains('token')));
    expect(
      matchIcs(title: 'A vs B', kickoffUtc: DateTime.utc(2026, 12, 21, 15)),
      contains('DTSTART:20261221T150000Z'),
    );
  });
}
