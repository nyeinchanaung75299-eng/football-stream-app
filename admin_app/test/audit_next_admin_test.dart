import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/services/admin_improvements.dart';
import 'package:football_admin/services/line_share_payload.dart';
import 'package:football_admin/source_match_search.dart';
import 'package:football_admin/widgets/admin_feedback.dart';

void main() {
  group('bulk parser (A-12/A-22/A-30)', () {
    test('EXTVLCOPT headers attach to next URL', () {
      final result = parseBulkLines('''
#EXTM3U
#EXTINF:-1,Channel One
#EXTVLCOPT:http-referrer=https://ref.example/
#EXTVLCOPT:http-origin=https://origin.example
#EXTVLCOPT:http-user-agent=TestAgent/1.0
https://cdn.example/one.m3u8
''');
      expect(result.lines, hasLength(1));
      expect(result.lines.single.label, 'Channel One');
      expect(result.lines.single.referer, 'https://ref.example/');
      expect(result.lines.single.origin, 'https://origin.example');
      expect(result.lines.single.userAgent, 'TestAgent/1.0');
    });

    test('pending label does not leak past another directive', () {
      final result = parseBulkLines('''
#EXTINF:-1,Stale Label
#EXT-X-VERSION:3
https://cdn.example/two.m3u8
''');
      expect(result.lines.single.label, isNot('Stale Label'));
    });

    test('dedupe folds host case but not path/token case', () {
      expect(bulkUrlKey('HTTPS://CDN.Example/Path?Token=AbC'),
          'https://cdn.example/Path?Token=AbC');
      final result = parseBulkLines('''
https://cdn.example/a.m3u8?token=AbC
https://CDN.example/a.m3u8?token=AbC
https://cdn.example/a.m3u8?token=abc
''');
      expect(result.lines, hasLength(2));
      expect(result.duplicates, 1);
    });

    test('Copy for App block round-trips with headers after URL', () {
      final text = formatCopyPreset(CopyPreset.app,
          label: 'Match Line',
          url: 'https://cdn.example/match.m3u8',
          referer: 'https://ref.example/',
          origin: 'https://origin.example');
      final result = parseBulkLines(text);
      expect(result.lines, hasLength(1));
      expect(result.lines.single.label, 'Match Line');
      expect(result.lines.single.referer, 'https://ref.example/');
      expect(result.lines.single.origin, 'https://origin.example');
    });

    test('cap/invalid counts are broken down', () {
      final result = parseBulkLines(
        'https://a.example/1.m3u8\nnot-a-url\nhttps://a.example/2.m3u8\n',
        cap: 1,
      );
      expect(result.lines, hasLength(1));
      expect(result.invalid, 1);
      expect(result.capped, 1);
      expect(result.skipped, 2);
    });
  });

  group('detector sort (A-21)', () {
    test('quality hint needs a standalone token', () {
      expect(qualityHint('https://x.example/a7201234b/stream.m3u8'), 0);
      expect(qualityHint('https://x.example/720p/stream.m3u8'), 720);
      expect(qualityHint('https://x.example/live_1080.m3u8'), 1080);
    });

    test('sort is stable for equal ranks', () {
      final sorted = sortDetected(['b', 'a', 'c'],
          typeOf: (_) => 'hls', urlOf: (v) => 'https://x.example/$v.m3u8');
      expect(sorted, ['b', 'a', 'c']);
    });
  });

  group('backup (A-2/A-4)', () {
    test('secrets flag only when line rows included', () {
      final metadataOnly = buildBackupJson(
        channels: [
          {'name': 'A'}
        ],
        matches: const [],
        exportedAt: DateTime.utc(2026, 12, 22),
        includeSecrets: true,
      );
      expect(metadataOnly, contains('"secrets_included": false'));
      final full = buildBackupJson(
        channels: [
          {'name': 'A'}
        ],
        matches: const [],
        channelLines: [
          {'label': 'L', 'stream_url': 'https://cdn.example/x.m3u8'}
        ],
        exportedAt: DateTime.utc(2026, 12, 22),
        includeSecrets: true,
      );
      expect(full, contains('"secrets_included": true'));
      expect(parseBackupJson(full)?.channelLines, hasLength(1));
    });

    test('parse rejects wrong version and wrong-typed fields', () {
      expect(
          parseBackupJson(
              '{"format":"nca-admin-backup","version":9,"channels":[],"matches":[]}'),
          isNull);
      final parsed = parseBackupJson(
          '{"format":"nca-admin-backup","version":2,'
          '"channels":[{"name":123},{"name":"Good"}],'
          '"matches":[{"home_team":"H","away_team":"A","is_live":"yes"}]}');
      expect(parsed?.channels.map((c) => c['name']), ['Good']);
    });
  });

  group('secret definitions (A2-25/A2-34)', () {
    test('headers alone count as secrets', () {
      final payload = LineSharePayload('Match', [
        {
          'label': 'L',
          'stream_url': 'https://cdn.example/x.m3u8',
          'referer': 'https://ref.example/',
        }
      ]);
      expect(payload.hasSecrets, isTrue);
      expect(payload.containsSecrets, isTrue);
      expect(payload.telegramUri, isNull);
    });

    test('redaction covers bearer/cookie/api-key/clearkey', () {
      final text = redactedErrorDetails(
          'Authorization: Bearer abcdefghijklmnop cookie=sessionvalue123 '
          'x-api-key: testvalue key_data=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa');
      expect(text, isNot(contains('abcdefghijklmnop')));
      expect(text, isNot(contains('sessionvalue123')));
      expect(text, isNot(contains('testvalue')));
      expect(text, isNot(contains('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')));
    });
  });

  group('Myanmar alias search (A2-39)', () {
    test('expanded aliases and zero-width normalisation', () {
      final match = {
        'home_team': 'Newcastle United',
        'away_team': 'Real Madrid',
        'league': 'Champions League',
      };
      expect(sourceMatchMatchesQuery(match, 'နယူးကာဆယ်'), isTrue);
      expect(sourceMatchMatchesQuery(match, 'ရီးယဲလ်'), isTrue);
      expect(sourceMatchMatchesQuery(match, 'newcastle\u200b'), isTrue);
      expect(sourceMatchMatchesQuery(match, 'အာဆင်နယ်'), isFalse);
    });
  });
}
