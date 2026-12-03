import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/services/repository_fixture_groups.dart';

Map<String, dynamic> fixture(
  String id, {
  String? kickoff,
  String? sourceTime,
  String? sourceDate,
  String home = 'Leverkusen',
  String away = 'Leipzig',
  String league = 'DFB Pokal',
}) =>
    {
      'repository_entry_ids': [id],
      'repository_entry': {'stream_count': 2},
      'league_name': league,
      'home_name': home,
      'away_name': away,
      'home_logo': 'home.png',
      'away_logo': 'away.png',
      'kickoff_at': kickoff,
      'source_time': sourceTime,
      'source_civil_date': sourceDate,
    };

void main() {
  test('one pending Leverkusen card keeps all six original source entries', () {
    final entries = [
      for (var i = 1; i <= 6; i++)
        fixture('$i', sourceTime: '02/12/2026 17:00:00'),
    ];
    final group = groupRepositoryFixtures([...entries, entries.last]).single;
    expect(group['repository_entry_ids'], ['1', '2', '3', '4', '5', '6']);
    expect(group['repository_entry']['stream_count'], 12);
    expect(group['kickoff_at'], isNull);
    expect(group['source_time'], '02/12/2026 17:00:00');
    expect(group['home_logo'], 'home.png');
  });

  test('conflicting schedule, division and team order remain separate', () {
    expect(
      groupRepositoryFixtures([
        fixture('a', kickoff: '2026-12-03T17:00:00Z'),
        fixture('b', kickoff: '2026-12-04T17:00:00Z'),
        fixture('c', sourceTime: '4:00 PM', sourceDate: '2026-12-03'),
        fixture('d', sourceTime: '5:00 PM', sourceDate: '2026-12-03'),
        fixture('e', sourceTime: '4:00 PM', sourceDate: '2026-12-04'),
        fixture('f', home: 'Leverkusen U19'),
        fixture('g', home: 'Leipzig', away: 'Leverkusen'),
        fixture('h', league: 'Bundesliga'),
        fixture('i', league: 'Football'),
        fixture('j', league: 'Football'),
        fixture('k'),
      ]),
      hasLength(11),
    );
  });

  test('confirmed equivalent instants share a card', () {
    final group = groupRepositoryFixtures([
      fixture('a', kickoff: '2026-12-03T17:00:00Z'),
      fixture('b', kickoff: '2026-12-03T18:00:00+01:00'),
    ]).single;
    expect(group['repository_entry_ids'], ['a', 'b']);
  });
}
