import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/services/live2_mpd_import.dart';

Map<String, dynamic> entry(
  String id,
  String home,
  String away,
  String kickoff,
) => {
  'id': id,
  'kind': 'event',
  'event_meta': {'home_team': home, 'away_team': away, 'kickoff_at': kickoff},
};

void main() {
  group('isLive2MpdLine', () {
    test('accepts dash/mpd types and .mpd urls only', () {
      expect(
        isLive2MpdLine({'stream_type': 'dash', 'stream_url': 'https://x/a'}),
        isTrue,
      );
      expect(
        isLive2MpdLine({
          'stream_type': 'auto',
          'stream_url': 'https://x/a.mpd?sig=1',
        }),
        isTrue,
      );
      expect(
        isLive2MpdLine({'stream_type': 'hls', 'stream_url': 'https://x/a.mpd'}),
        isFalse,
      );
      expect(
        isLive2MpdLine({
          'stream_type': 'auto',
          'stream_url': 'https://x/a.m3u8',
        }),
        isFalse,
      );
      expect(
        isLive2MpdLine({
          'stream_type': 'dash',
          'stream_url': 'https://x/a.mpd',
          'use_webview': true,
        }),
        isFalse,
      );
    });
  });

  group('live2EntriesForMatch', () {
    final match = {
      'id': 'm1',
      'home_team': 'Aston Villa',
      'away_team': 'Leeds United',
      'kickoff_at': '2026-12-26T12:30:00Z',
    };
    test('matches exact teams within two hours, rejects others', () {
      final entries = [
        entry(
          'repo:match:aaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'Aston Villa',
          'Leeds United',
          '2026-12-26T12:30:00Z',
        ),
        entry(
          'repo:match:bbbbbbbbbbbbbbbbbbbbbbbbbbbb',
          'Leeds United',
          'Aston Villa',
          '2026-12-26T12:30:00Z',
        ),
        entry(
          'repo:match:cccccccccccccccccccccccccccc',
          'Aston Villa',
          'Leeds United',
          '2026-12-27T12:30:00Z',
        ),
        entry(
          'repo:match:dddddddddddddddddddddddddddd',
          'Aston Villa',
          'Leeds United',
          '',
        ),
      ];
      final found = live2EntriesForMatch(match, entries);
      expect(found.map((e) => e['id']), [
        'repo:match:aaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      ]);
    });
  });

  group('Live2MpdImporter', () {
    test('imports MPD only, dedupes, counts exactly', () async {
      final added = <Map<String, dynamic>>[];
      Future<Map<String, dynamic>> request(
        String action,
        Map<String, dynamic> fields,
      ) async {
        switch (action) {
          case 'catalog':
            expect(fields['kind'], 'event');
            return {
              'ok': true,
              'total': 1,
              'entries': [
                entry(
                  'repo:match:aaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                  'Aston Villa',
                  'Leeds United',
                  '2026-12-26T12:30:00Z',
                ),
              ],
            };
          case 'details':
            return {
              'ok': true,
              'entry': {
                'streams': [
                  {
                    'id': 'l1',
                    'stream_type': 'dash',
                    'stream_url': 'https://x/a.mpd',
                    'key_id': 'k1',
                    'key_data': 'd1',
                  },
                  {
                    'id': 'l2',
                    'stream_type': 'hls',
                    'stream_url': 'https://x/a.m3u8',
                  },
                  {
                    'id': 'l3',
                    'stream_type': 'dash',
                    'stream_url': 'https://x/b.mpd',
                  },
                ],
              },
            };
          case 'add_match':
            added.add(fields);
            return {
              'ok': true,
              'already_exists': fields['source_line_id'] == 'l3',
            };
          default:
            throw StateError(action);
        }
      }

      final result = await Live2MpdImporter(request: request).importForMatch({
        'id': 'm1',
        'home_team': 'Aston Villa',
        'away_team': 'Leeds United',
        'kickoff_at': '2026-12-26T12:30:00Z',
      });
      expect(added.map((f) => f['source_line_id']), ['l1', 'l3']);
      expect(result.checked, 1);
      expect(result.added, 1);
      expect(result.alreadyExisted, 1);
      expect(result.noMpdMatches, 0);
      expect(result.failed, 0);
    });

    test('all-matches fetches catalog once and summarises', () async {
      var catalogCalls = 0;
      Future<Map<String, dynamic>> request(
        String action,
        Map<String, dynamic> fields,
      ) async {
        switch (action) {
          case 'catalog':
            catalogCalls++;
            return {
              'ok': true,
              'total': 1,
              'entries': [
                entry(
                  'repo:match:aaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                  'Aston Villa',
                  'Leeds United',
                  '2026-12-26T12:30:00Z',
                ),
              ],
            };
          case 'details':
            return {
              'ok': true,
              'entry': {
                'streams': [
                  {
                    'id': 'l1',
                    'stream_type': 'dash',
                    'stream_url': 'https://x/a.mpd',
                  },
                ],
              },
            };
          case 'add_match':
            return {'ok': true, 'already_exists': false};
          default:
            throw StateError(action);
        }
      }

      final result = await Live2MpdImporter(request: request).importForMatches([
        {
          'id': 'm1',
          'home_team': 'Aston Villa',
          'away_team': 'Leeds United',
          'kickoff_at': '2026-12-26T12:30:00Z',
        },
        {
          'id': 'm2',
          'home_team': 'Everton',
          'away_team': 'Sunderland',
          'kickoff_at': '2026-12-26T15:00:00Z',
        },
      ]);
      expect(catalogCalls, 1);
      expect(result.checked, 2);
      expect(result.added, 1);
      expect(result.noMpdMatches, 1);
    });
  });
}
