import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/football_english.dart';
import 'package:football_viewer/source_match_discovery.dart';

void main() {
  test('10 Nov YYZB screenshot aliases display in English without changing IDs', () {
    final row = englishSourceMatch({
      'source_id': 'mgl-42',
      'league': '蒙古超',
      'home_team': '德仁FC',
      'away_team': '乌兰巴托FC',
      'anchors': [{'room_num': 'source-room-7'}],
    }, 'yyzb');
    expect(row['league'], 'Mongolian Premier League');
    expect(row['home_team'], 'Deren FC');
    expect(row['away_team'], 'Ulaanbaatar FC');
    expect(row['source_id'], 'mgl-42');
    expect((row['anchors'] as List).first['room_num'], 'source-room-7');
    expect(englishKnownFootballName('葡U23', kind: 'league'),
        'Portugal U23 League');
  });

  test('YYZB 2026-12-22 screenshot names display in English', () {
    expect(englishKnownFootballName('越南联', kind: 'league'),
        'Vietnam V.League 1');
    expect(englishKnownFootballName('黄安嘉莱'), 'Hoang Anh Gia Lai');
    expect(englishKnownFootballName('河静红林'), 'Hong Linh Ha Tinh');
    expect(englishKnownFootballName('伊朗甲', kind: 'league'),
        'Iran Azadegan League');
    expect(englishKnownFootballName('克尔曼'), 'Mes Kerman');
    expect(englishKnownFootballName('帕尔斯布什尔'),
        'Pars Jonoubi Jam Bushehr');
    expect(englishKnownFootballName('阿曼联', kind: 'league'),
        'Oman Professional League');
  });

  test('screenshot clubs and common leagues have verified English labels', () {
    expect(englishKnownFootballName('帕德博恩'), 'SC Paderborn 07');
    expect(englishKnownFootballName('斯图加特'), 'VfB Stuttgart');
    expect(englishKnownFootballName('柏林联合'), '1. FC Union Berlin');
    expect(englishKnownFootballName('埃弗斯堡'), 'SV 07 Elversberg');
    expect(
      englishKnownFootballName('英超', kind: 'league'),
      'English Premier League',
    );
    expect(englishKnownFootballName('德甲', kind: 'league'), 'Bundesliga');
    expect(
      englishKnownFootballName('德青联', kind: 'league'),
      'German Youth League',
    );
    expect(englishKnownFootballName('帕德博恩U19'), 'SC Paderborn 07 U19');
  });

  test(
    'real English fields beat raw aliases and blank or invalid English fields',
    () {
      final row = englishSourceMatch({
        'source_id': 'fixture-42',
        'home_team_en': 'Paderborn English feed name',
        'home_team': '帕德博恩',
        'away_team_en': '  ',
        'away_team': {'name_en': 'VfB Stuttgart', 'name': '斯图加特'},
        'league_en': '德甲',
        'league': 'German provider fallback',
      }, 'yyzb');
      expect(row['home_team'], 'Paderborn English feed name');
      expect(row['away_team'], 'VfB Stuttgart');
      expect(row['league'], 'Bundesliga');
    },
  );

  test(
    'unknown YYZB names retain real source identities without placeholder labels',
    () {
      final original = <String, dynamic>{
        'source_id': 'fixture-42',
        'schedule_id': 42,
        'home_team': '未知球队',
        'away_team': 'ทีมทดสอบ',
        'league': 'မသိလိဂ်',
        'league_id': 'league-9',
        'match_time': '2026-10-10T12:30:00Z',
        'hot': true,
        'anchors': [
          {'room_num': 'room-7', 'nick_name': '老白聊球'},
          {'room_num': 'room-8', 'nick_name': '斯姐開波(粵語)'},
        ],
      };
      final translated = englishSourceMatch(original, 'yyzb');
      expect(translated['home_team'], 'Weizhi Team');
      expect(translated['away_team'], 'ทีมทดสอบ');
      expect(translated['league'], 'မသိလိဂ်');
      expect(translated['original_home_team'], '未知球队');
      expect(translated['source_id'], original['source_id']);
      expect(translated['schedule_id'], original['schedule_id']);
      expect(translated['match_time'], original['match_time']);
      expect(translated['hot'], true);
      expect(sourceMatchAnchors(translated, 'yyzb')[0]['room_num'], 'room-7');
      expect(
        sourceMatchAnchors(translated, 'yyzb')[0]['nick_name'],
        'Streamer 1',
      );
      expect(
        sourceMatchAnchors(translated, 'yyzb')[1]['nick_name'],
        'Streamer 2 (Cantonese)',
      );
      expect((original['anchors'] as List)[0]['nick_name'], '老白聊球');
      expect(original['home_team'], '未知球队');
      expect(englishSourceMatch(translated, 'yyzb'), translated);
    },
  );

  test('new unknown Chinese YYZB names auto-translate, curated names win', () {
    expect(englishKnownFootballName('斯莫尔'), 'Simoer');
    expect(englishKnownFootballName('迪拜祈祷'), 'Dubai Qidao');
    expect(englishKnownFootballName('茨普帕'), 'Chippa United');
    expect(englishKnownFootballName('黄安嘉莱'), 'Hoang Anh Gia Lai');
    expect(englishKnownFootballName('未知联赛', kind: 'league'), 'Weizhi League');
    expect(englishKnownFootballName('某国超', kind: 'league'),
        'Mouguo Premier League');
    expect(englishKnownFootballName('ရန်ကုန်'), 'ရန်ကုန်');
  });

  test('Myanmar YYZB team names survive stale cache placeholders', () {
    final row = englishSourceMatch({
      'source_id': 'legacy-42',
      'home_team': 'Home team (legacy-42)',
      'original_home_team': 'ရန်ကုန် ယူနိုက်တက်',
      'homeName': 'Yangon reserve feed label',
      'away_team_en': 'Shan United',
      'original_away_team': 'ရှမ်း ယူနိုက်တက်',
      'league': 'မြန်မာ နေရှင်နယ်လိဂ်',
    }, 'yyzb');

    expect(row['home_team'], 'ရန်ကုန် ယူနိုက်တက်');
    expect(row['away_team'], 'Shan United');
    expect(row['league'], 'မြန်မာ နေရှင်နယ်လိဂ်');
    expect(row['source_id'], 'legacy-42');
    expect(englishSourceAnchorName({'nick_name': 'စမ်းသပ်သူ'}, 0), 'Streamer 1');
  });

  test('English search finds canonical names from legacy mirror rows', () {
    final translated = englishSourceMatch({
      'source_id': 'mirror-42',
      'home_team': '帕德博恩',
      'away_team': '斯图加特',
      'league': '德甲',
    }, 'yyzb');
    expect(
      filterSourceMatches(
        [translated],
        todayOnly: false,
        query: 'paderborn bundesliga',
      ),
      [translated],
    );
  });

  test('manual names and other sources keep unknown Unicode text intact', () {
    final row = <String, dynamic>{'home_team': '未知球队足球', 'league': 'မသိလိဂ်'};
    expect(englishKnownFootballName('未知球队足球'), 'Weizhi Team Football');
    expect(englishKnownFootballName('FC Köln'), 'FC Köln');
    // Every source gets alias + auto-translate fallback on a copy;
    // Myanmar league text stays byte-identical.
    expect(englishSourceMatch(row, 'soco')['home_team'], 'Weizhi Team Football');
    expect(englishSourceMatch(row, 'live')['league'], 'မသိလိဂ်');
  });

  test(
    'known audio language survives English streamer and legacy line labels',
    () {
      expect(
        englishSourceAnchorName({'nick_name': '达达（粤语）'}, 2),
        'Streamer 3 (Cantonese)',
      );
      expect(
        englishSourceAnchorName({'nick_name': '球哥(普通话)'}, 0),
        'Streamer 1 (Mandarin)',
      );
      expect(englishSourceAnchorName({'nick_name': '曼联'}, 0), 'Streamer 1');
      expect(
        englishSourceAnchorName({
          'nick_name_en': 'Match Radio',
          'original_nick_name': '球哥(国语)',
        }, 0),
        'Match Radio (Mandarin)',
      );
      expect(
        englishStreamLabel('YYZB • 老白聊球 • HD (1080p) • HLS', index: 1),
        'YYZB • Streamer 2 • HD (1080p) • HLS',
      );
      expect(
        englishStreamLabel('钰儿 (粤语) • SD (720p) • FLV', index: 3),
        'Streamer 4 (Cantonese) • SD (720p) • FLV',
      );
      expect(
        englishStreamLabel('中文 1080p HLS', index: 0),
        'Streamer 1 • 1080p HLS',
      );
      expect(
        englishStreamLabel('Radio One • 1080p • DASH'),
        'Radio One • 1080p • DASH',
      );
    },
  );

  test('Viewer-7 unknown names are logged once for curation; Myanmar is not', () {
    UnknownFootballNames.resetForTest();
    expect(englishKnownFootballName('未知球队'), 'Weizhi Team');
    expect(englishKnownFootballName('未知球队'), 'Weizhi Team');
    expect(englishKnownFootballName('ရန်ကုန်'), 'ရန်ကုန်');
    expect(UnknownFootballNames.entries, ['team: 未知球队']);
    UnknownFootballNames.resetForTest();
  });

  test('V27 known aliases translate on non-YYZB sources, unknown stay', () {
    final row = englishSourceMatch({
      'league': '英超',
      'home_team': '阿仙奴',
      'away_team': 'Unknown Rovers',
    }, 'soco');
    expect(row['league'], 'English Premier League');
    expect(row['home_team'], 'Arsenal');
    expect(row['away_team'], 'Unknown Rovers');
  });

  test('V27/V34 source search shares Burmese aliases and wider fields', () {
    final rows = [
      {
        'league': 'Premier League',
        'home_team': 'Arsenal',
        'away_team': 'Chelsea',
        'event_title': 'London derby',
      },
    ];
    expect(
      filterSourceMatches(rows, todayOnly: false, query: 'အာဆင်နယ်').length,
      1,
    );
    expect(
      filterSourceMatches(rows, todayOnly: false, query: 'derby').length,
      1,
    );
    expect(
      filterSourceMatches(rows, todayOnly: false, query: 'လီဗာပူး'),
      isEmpty,
    );
  });

}
