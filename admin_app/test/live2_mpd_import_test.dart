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

    test('accepts .mpd with query/fragment, rejects fake .mpd in query', () {
      for (final url in [
        'https://x/stream.mpd?token=abc',
        'https://x/STREAM.MPD?token=abc&exp=1',
        'https://x/stream.mpd#t=10',
        'https://x/stream.mpd?token=abc#frag',
      ]) {
        expect(
          isLive2MpdLine({'stream_type': 'auto', 'stream_url': url}),
          isTrue,
          reason: url,
        );
        expect(isLive2MpdLine({'stream_url': url}), isTrue, reason: url);
      }
      // DASH type field wins even without .mpd in the URL.
      expect(
        isLive2MpdLine({
          'stream_type': 'application/dash+xml',
          'stream_url': 'https://x/play?token=abc',
        }),
        isTrue,
      );
      for (final url in [
        'https://x/stream.m3u8?token=abc',
        'https://x/stream.m3u8?next=a.mpd',
        'https://x/play?file=a.mpd',
      ]) {
        expect(
          isLive2MpdLine({'stream_type': 'auto', 'stream_url': url}),
          isFalse,
          reason: url,
        );
      }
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

    test(
      'matches Hull/Liverpool FC to Hull City/Liverpool at midnight MMT',
      () {
        // Regression 2026-12-26: Live match "Hull vs Liverpool FC"
        // 27 Dec 12:00 AM MMT (= 2026-12-26T17:30:00Z), Live 2 entry
        // "Hull City vs Liverpool" with 2 DASH lines showed no MPD.
        final hullMatch = {
          'id': 'm-hull',
          'home_team': 'Hull',
          'away_team': 'Liverpool FC',
          'kickoff_at': '2026-12-26T17:30:00+00:00',
        };
        final found = live2EntriesForMatch(hullMatch, [
          entry(
            'repo:match:hull',
            'Hull City',
            'Liverpool',
            '2026-12-26T17:30:00.000Z',
          ),
          entry(
            'repo:match:other-day',
            'Hull City',
            'Liverpool',
            '2026-12-27T17:30:00.000Z',
          ),
        ]);
        expect(found.map((e) => e['id']), ['repo:match:hull']);
      },
    );

    test('matches Tottenham/Bournemouth name variants, no City collision', () {
      final spursMatch = {
        'id': 'm-spurs',
        'home_team': 'Tottenham Hotspur',
        'away_team': 'Bournemouth',
        'kickoff_at': '2026-12-26T15:00:00+00:00',
      };
      expect(
        live2EntriesForMatch(spursMatch, [
          entry(
            'repo:match:spurs',
            'Tottenham',
            'AFC Bournemouth',
            '2026-12-26T15:00:00.000Z',
          ),
        ]).map((e) => e['id']),
        ['repo:match:spurs'],
      );
      // Manchester City must never alias-collide with Manchester United.
      final cityMatch = {
        'id': 'm-city',
        'home_team': 'Newcastle',
        'away_team': 'Manchester City',
        'kickoff_at': '2026-12-26T20:00:00+00:00',
      };
      expect(
        live2EntriesForMatch(cityMatch, [
          entry(
            'repo:match:united',
            'Newcastle United',
            'Manchester United',
            '2026-12-26T20:00:00.000Z',
          ),
        ]),
        isEmpty,
      );
      expect(
        live2EntriesForMatch(cityMatch, [
          entry(
            'repo:match:city',
            'Newcastle United',
            'Man City',
            '2026-12-26T20:00:00.000Z',
          ),
        ]).map((e) => e['id']),
        ['repo:match:city'],
      );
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

    test('Hull vs Liverpool FC imports the 2 Live 2 DASH lines', () async {
      Future<Map<String, dynamic>> request(
        String action,
        Map<String, dynamic> fields,
      ) async {
        switch (action) {
          case 'catalog':
            return {
              'ok': true,
              'total': 1,
              'entries': [
                entry(
                  'repo:match:hull',
                  'Hull City',
                  'Liverpool',
                  '2026-12-26T17:30:00.000Z',
                ),
              ],
            };
          case 'details':
            return {
              'ok': true,
              'entry': {
                'streams': [
                  {
                    'id': 'h1',
                    'stream_type': 'hls',
                    'stream_url': 'https://x/a.m3u8',
                  },
                  {
                    'id': 'd1',
                    'stream_type': 'dash',
                    'stream_url': 'https://x/sky.mpd',
                    'key_id': 'k1',
                    'key_data': 'v1',
                  },
                  {
                    'id': 'd2',
                    'stream_type': 'dash',
                    'stream_url': 'https://x/fubo.mpd',
                    'key_id': 'k2',
                    'key_data': 'v2',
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

      final result = await Live2MpdImporter(request: request).importForMatch({
        'id': 'm-hull',
        'home_team': 'Hull',
        'away_team': 'Liverpool FC',
        'kickoff_at': '2026-12-26T17:30:00+00:00',
      });
      expect(result.added, 2);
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
