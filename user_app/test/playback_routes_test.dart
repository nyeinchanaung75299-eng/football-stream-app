import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/playback_routes.dart';
import 'package:football_viewer/network_endpoints.dart';
import 'package:football_viewer/widgets/player_server_rail.dart';

void main() {
  test(
    'event lines start on Cloudflare while retaining an internal Vercel fallback',
    () {
      final original = {
        'id': 'one',
        'label': 'Sports',
        'url':
            'https://football-api.nyeinchanaung.us.ci/p/token/manifest.mpd?e=1',
        'headers': {'Referer': 'https://provider.example/'},
        'keyId': 'test-key-id',
        'keyData': 'test-key-data',
        'hasClearKey': true,
      };
      final result = playbackSources([original]);
      expect(result, hasLength(1));
      expect(
        result.single['url'],
        '$cloudflarePublicBase/p/token/manifest.mpd?e=1',
      );
      // V-27: Cloudflare alt first, gated Vercel last.
      expect(
        result.single['routeFallbackUrl'],
        '$cloudflarePublicBaseAlt/p/token/manifest.mpd?e=1',
      );
      expect(
        result.single['routeFallback2Url'],
        '$vercelBackupBase/p/token/manifest.mpd?e=1',
      );
      for (final field in ['id', 'label', 'headers']) {
        expect(result.single[field], original[field]);
      }
      // W-11: non-hex inline keys are dropped; the license URL path
      // carries ClearKey instead of retaining secrets in player state.
      expect(result.single['keyId'], '');
      expect(result.single['keyData'], '');
      expect(result.single['clearkeyLicenseUrl'],
          '$cloudflarePublicBase/p/token/clearkey');
      expect(
        original['url'],
        'https://football-api.nyeinchanaung.us.ci/p/token/manifest.mpd?e=1',
      );
      expect(result, hasLength(1));
    },
  );
  test('ordinary channel playback never adds or chooses a Vercel copy', () {
    final result = playbackSources([
      {'id': 'channel', 'stream_url': '$legacyVercelBase/p/session/index.m3u8'},
    ], useVercel: false);
    expect(result, hasLength(1));
    // Explicit no-Vercel: Cloudflare alt recovery only, never Vercel.
    expect(result.single['routeFallbackUrl'],
        '$cloudflarePublicBaseAlt/p/session/index.m3u8');
    expect(result.single.containsKey('routeFallback2Url'), false);
    expect(
      result.single['stream_url'],
      '$cloudflarePublicBase/p/session/index.m3u8',
    );
    expect(
      playbackSources(result, useVercel: true).single['stream_url'],
      '$vercelBackupBase/p/session/index.m3u8',
    );
  });
  test('a verified Vercel source starts on that route and recovers to Cloudflare', () {
    final rows = playbackSources([
      {'url': '$vercelBackupBase/p/token/index.m3u8?session=opaque'},
      {'url': '$cloudflarePublicBase/p/token/index.m3u8?session=opaque'},
    ], preferResponseRoute: true, viewerTab: 'live2');
    expect(rows.single['url'], '$vercelBackupBase/p/token/index.m3u8?session=opaque');
    expect(rows.single['routeFallbackUrl'], '$cloudflarePublicBase/p/token/index.m3u8?session=opaque');
    expect(rows.single['viewerTab'], 'live2');
  });
  test(
    'explicit Vercel channels stay single-route and events are idempotent',
    () {
      final events = playbackSources([
        {'url': '$vercelBackupBase/p/token/index.m3u8?session=opaque'},
      ]);
      expect(playbackSources(events), events);
      final explicit = playbackSources(events, useVercel: true).single;
      expect(
        explicit['url'],
        '$vercelBackupBase/p/token/index.m3u8?session=opaque',
      );
      // Explicit Vercel lead still recovers to Cloudflare.
      expect(explicit['routeFallbackUrl'],
          '$cloudflarePublicBase/p/token/index.m3u8?session=opaque');
      expect(explicit['routeFallback2Url'],
          '$cloudflarePublicBaseAlt/p/token/index.m3u8?session=opaque');
    },
  );
  test('untrusted fallback URLs cannot turn direct playback into a relay', () {
    for (final url in [
      'https://provider.example/live.m3u8',
      'https://attacker.example/p/token',
      '$cloudflarePublicBase/health',
    ]) {
      final row = playbackSources([
        {
          'url': url,
          'routeFallbackUrl': 'https://attacker.example/p/credential',
        },
      ]).single;
      expect(row['url'], url);
      expect(row.containsKey('routeFallbackUrl'), false);
    }
  });
  test('legacy aliases collapse without hiding different real streams', () {
    final result = playbackSources([
      {'id': 'main', 'label': 'Main', 'url': '$cloudflarePublicBase/p/token'},
      {'id': 'main-copy', 'url': '$legacyVercelBase/p/token'},
      {
        'id': 'main-cloudflare-alt',
        'transport': 'cloudflare-fallback',
        'url': 'https://football-api.nyeinchanaung.ccwu.cc/p/token',
      },
      {
        'id': 'second',
        'label': 'Second',
        'url': '$cloudflarePublicBase/p/other',
      },
    ]);
    expect(result, hasLength(2));
    expect(result, hasLength(2));
    expect(result.map((r) => r['label']), ['Main', 'Second']);
    expect(playbackSources(result), result);
  });
  test('saved fallback-only data migrates to one readable original line', () {
    final result = playbackSources([
      {
        'id': 'one-cloudflare-alt',
        'label': 'Sports • Network backup',
        'transport': 'cloudflare-fallback',
        'url': 'https://football-api.nyeinchanaung.ccwu.cc/p/token',
      },
    ]);
    expect(result.single['id'], 'one');
    expect(result.single['label'], 'Sports');
    expect(result.single.containsKey('transport'), false);
  });
  test('direct providers and unapproved URL hosts are not changed', () {
    for (final url in [
      'https://provider.example/video.m3u8',
      'https://attacker.example/p/token',
      'https://user@football-api.nyeinchanaung.us.ci/p/token',
    ]) {
      expect(
        playbackSources([
          {'url': url},
        ]).single['url'],
        url,
      );
    }
  });
  test('Backend-3 license URL follows the stream route and its fallback', () {
    final result = playbackSources([
      {
        'id': 'licensed',
        'label': 'Sports',
        'url': '$cloudflarePublicBase/p/session-token',
        'keyId': '00112233445566778899aabbccddeeff',
        'keyData': '',
        'hasClearKey': true,
        'clearkeyLicenseUrl': '$cloudflarePublicBase/p/session-token/clearkey',
      },
    ], fallbackForDrmOnly: true);
    final row = result.single;
    expect(row['hasClearKey'], true);
    expect(
      row['clearkeyLicenseUrl'],
      '$cloudflarePublicBase/p/session-token/clearkey',
    );
    expect(row['routeFallbackUrl'], '$cloudflarePublicBaseAlt/p/session-token');
    expect(
      row['routeFallbackLicenseUrl'],
      '$cloudflarePublicBaseAlt/p/session-token/clearkey',
    );
    expect(row['routeFallback2Url'], '$vercelBackupBase/p/session-token');
    expect(
      row['routeFallback2LicenseUrl'],
      '$vercelBackupBase/p/session-token/clearkey',
    );
    // Idempotent: re-running normalization changes nothing.
    expect(playbackSources(result, fallbackForDrmOnly: true), result);
  });
  test('Backend-3 snake_case fields normalize and license host is rewritten', () {
    final row = playbackSources([
      {
        'id': 'licensed',
        'stream_url': '$vercelBackupBase/p/session-token',
        'key_id': '00112233445566778899aabbccddeeff',
        'key_data': null,
        'has_clearkey': true,
        'clearkey_license_url': '$vercelBackupBase/p/session-token/clearkey',
      },
    ]).single;
    expect(row['url'] ?? row['stream_url'], '$cloudflarePublicBase/p/session-token');
    expect(
      row['clearkeyLicenseUrl'],
      '$cloudflarePublicBase/p/session-token/clearkey',
    );
    expect(row.containsKey('clearkey_license_url'), false);
    expect(row.containsKey('key_data'), false);
  });
  test('Backend-3 derives the license URL from the session token when flagged', () {
    final row = playbackSources([
      {
        'id': 'licensed',
        'url': '$cloudflarePublicBase/p/session-token/manifest.mpd',
        'has_clearkey': true,
      },
    ]).single;
    expect(row['hasClearKey'], true);
    expect(
      row['clearkeyLicenseUrl'],
      '$cloudflarePublicBase/p/session-token/clearkey',
    );
  });
  test('untrusted license URLs are dropped and never become a fallback', () {
    for (final license in [
      'https://attacker.example/p/session-token/clearkey',
      'http://football-api.nyeinchanaung.us.ci/p/session-token/clearkey',
      '$cloudflarePublicBase/p/session-token/license',
      '$cloudflarePublicBase/clearkey',
    ]) {
      final row = playbackSources([
        {
          'id': 'licensed',
          'url': '$cloudflarePublicBase/p/session-token',
          'clearkeyLicenseUrl': license,
          'routeFallbackLicenseUrl': license,
        },
      ], fallbackForDrmOnly: true).single;
      expect(row['hasClearKey'], false, reason: license);
      expect(row['clearkeyLicenseUrl'], '', reason: license);
      expect(row.containsKey('routeFallbackUrl'), false, reason: license);
      expect(row.containsKey('routeFallbackLicenseUrl'), false, reason: license);
    }
  });
  test('legacy inline ClearKey pair still counts as DRM for channel fallback', () {
    final row = playbackSources([
      {
        'id': 'legacy',
        'url': '$cloudflarePublicBase/p/session-token',
        'keyId': '00112233445566778899aabbccddeeff',
        'keyData': 'ffeeddccbbaa99887766554433221100',
      },
    ], fallbackForDrmOnly: true).single;
    expect(row['hasClearKey'], true);
    expect(row['clearkeyLicenseUrl'], '');
    expect(row['routeFallbackUrl'], '$cloudflarePublicBaseAlt/p/session-token');
    expect(row['routeFallback2Url'], '$vercelBackupBase/p/session-token');
    expect(row.containsKey('routeFallbackLicenseUrl'), false);
  });
  test(
    'display labels retain real choices without duplicate provider names',
    () {
      expect(
        playerServerLabel({'label': 'ColaTV · ColaTV · Main'}, 0),
        'ColaTV · Main',
      );
      expect(
        playerServerLabel({'label': 'ColaTV · Line 2'}, 1),
        'ColaTV · Line 2',
      );
    },
  );

  test('V3-1 verified ccwu alias is preserved, primary is recovery', () {
    resetRouteMemoryForTest();
    rememberVerifiedPublicApiBase(cloudflarePublicBaseAlt);
    final row = playbackSources([
      {'url': '$cloudflarePublicBase/p/token/index.m3u8'},
    ]).single;
    expect(row['url'], '$cloudflarePublicBaseAlt/p/token/index.m3u8');
    expect(row['routeFallbackUrl'], '$cloudflarePublicBase/p/token/index.m3u8');
    expect(row['routeFallback2Url'], '$vercelBackupBase/p/token/index.m3u8');
    resetRouteMemoryForTest();
  });
  test('V3-30 lines differing only by Referer are not collapsed', () {
    final rows = playbackSources([
      {'url': 'https://provider.example/live.m3u8', 'referer': 'https://a.example/'},
      {'url': 'https://provider.example/live.m3u8', 'referer': 'https://b.example/'},
    ]);
    expect(rows, hasLength(2));
  });
  test('V2-9 license token mismatch is dropped', () {
    final row = playbackSources([
      {
        'id': 'licensed',
        'url': '$cloudflarePublicBase/p/real-token/manifest.mpd',
        'hasClearKey': true,
        'clearkeyLicenseUrl': '$cloudflarePublicBase/p/other-token/clearkey',
      },
    ]).single;
    expect(row['clearkeyLicenseUrl'],
        '$cloudflarePublicBase/p/real-token/clearkey');
  });
  test('V-27 direct lines differing by UA or label are not collapsed', () {
    final rows = playbackSources([
      {'url': 'https://provider.example/live.m3u8', 'label': 'A',
        'userAgent': 'UA-1'},
      {'url': 'https://provider.example/live.m3u8', 'label': 'A',
        'userAgent': 'UA-2'},
      {'url': 'https://provider.example/live.m3u8', 'label': 'B',
        'userAgent': 'UA-1'},
    ]);
    expect(rows, hasLength(3));
  });
  test('V3-30 relay-only lines are all retained', () {
    final rows = playbackSources([
      {'url': '$cloudflarePublicBase/p/one', 'transport': 'cloudflare-fallback'},
      {'url': '$cloudflarePublicBase/p/two', 'transport': 'vercel-fallback'},
    ]);
    expect(rows, hasLength(2));
  });
}
