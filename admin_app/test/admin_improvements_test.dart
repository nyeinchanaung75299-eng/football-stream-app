import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/app_theme.dart';
import 'package:football_admin/services/admin_improvements.dart';
import 'package:football_admin/services/gateway_request.dart';

void main() {
  group('duplicate match (#23)', () {
    final kickoff = DateTime.utc(2026, 12, 21, 14);
    test('name variants and swapped sides within 3h match', () {
      expect(
        isDuplicateMatch(
          home: 'Arsenal FC',
          away: 'Chelsea',
          kickoff: kickoff,
          existing: [
            {
              'home_team': 'chelsea',
              'away_team': 'Arsenal',
              'kickoff_at': kickoff
                  .add(const Duration(hours: 1))
                  .toIso8601String(),
            },
          ],
        ),
        isTrue,
      );
    });
    test('different day is not a duplicate', () {
      expect(
        isDuplicateMatch(
          home: 'Arsenal',
          away: 'Chelsea',
          kickoff: kickoff,
          existing: [
            {
              'home_team': 'Arsenal',
              'away_team': 'Chelsea',
              'kickoff_at': kickoff
                  .add(const Duration(days: 7))
                  .toIso8601String(),
            },
          ],
        ),
        isFalse,
      );
    });
  });

  group('bulk import (#22)', () {
    test('parses label|url, bare, M3U and dedupes', () {
      final result = parseBulkLines(
        'Server 1 | https://a.example/x.m3u8\n'
        'https://b.example/y.mpd\n'
        '#EXTM3U\n#EXTINF:-1,Chan C\nhttps://c.example/z.m3u8\n'
        'https://a.example/x.m3u8\n'
        'not a url',
        existingUrls: ['https://b.example/y.mpd'],
      );
      expect(result.lines.map((l) => l.label), ['Server 1', 'Chan C']);
      expect(result.lines.first.type, 'hls');
      expect(result.skipped, 3);
    });
  });

  test('detector sort puts DASH + quality first (#79)', () {
    final sorted = sortDetected(
      [
        ('hls', 'https://a/720.m3u8'),
        ('dash', 'https://a/480.mpd'),
        ('hls', 'https://a/1080.m3u8'),
      ],
      typeOf: (e) => e.$1,
      urlOf: (e) => e.$2,
    );
    expect(sorted.first.$1, 'dash');
    expect(sorted[1].$2, contains('1080'));
  });

  test('copy presets (#80)', () {
    expect(
      formatCopyPreset(CopyPreset.m3u, label: 'A', url: 'https://a/x.m3u8'),
      contains('#EXTINF:-1,A'),
    );
    expect(
      formatCopyPreset(
        CopyPreset.telegram,
        label: 'A',
        url: 'https://a/x.m3u8',
      ),
      contains('https://a/x.m3u8'),
    );
  });

  test('timezone label shows MMT and UTC (#85)', () {
    expect(
      kickoffZoneLabel(DateTime.utc(2026, 12, 21, 14)),
      '2026-12-21 20:30 MMT  ·  2026-12-21 14:00 UTC',
    );
  });

  test('stale live is display-only flag (#81)', () {
    expect(
      isStaleLive(
        isLive: true,
        isFinished: false,
        kickoff: DateTime.utc(2026, 12, 15),
        now: DateTime.utc(2026, 12, 21),
      ),
      isTrue,
    );
    expect(
      isStaleLive(
        isLive: true,
        isFinished: false,
        kickoff: DateTime.utc(2026, 12, 21, 13),
        now: DateTime.utc(2026, 12, 21, 14),
      ),
      isFalse,
    );
  });

  test('logo problem, quota, sparkline, badge (#87/#90/#91/#25)', () {
    expect(logoProblem(''), 'No logo');
    expect(logoProblem('http://a/logo.png'), 'Logo is not HTTPS');
    expect(logoProblem('https://a/logo.png'), isNull);
    expect(quotaLevel(950, 1000), QuotaLevel.critical);
    expect(quotaLevel(750, 1000), QuotaLevel.warn);
    expect(quotaLevel(10, 1000), QuotaLevel.ok);
    expect(sparklineBars([0, 5, 10]), [0.0, 0.5, 1.0]);
    expect(sourceBadgeLabel('ok'), 'OK');
    expect(sourceBadgeLabel('unavailable'), 'Down');
  });

  test('backup round-trip excludes secrets by default (#94)', () {
    final json = buildBackupJson(
      channels: [
        {'name': 'A', 'stream_url': 'https://secret/x', 'key_data': 'k'},
      ],
      matches: [
        {'home_team': 'H', 'away_team': 'A'},
      ],
      exportedAt: DateTime.utc(2026, 12, 21),
    );
    expect(json, isNot(contains('https://secret')));
    expect(json, isNot(contains('key_data')));
    final parsed = parseBackupJson(json);
    expect(parsed?.channels.single['name'], 'A');
    expect(parseBackupJson('{}'), isNull);
  });

  test('dashboard summary is one compact line (#24)', () {
    expect(
      dashboardSummaryLine(todayMatches: 3, liveMatches: 1, brokenLines: 2),
      'Today 3 · Live 1 · Broken lines 2',
    );
  });

  test('channel health scan actions fail over routes (396 stale fix)', () {
    for (final action in [
      'start_job',
      'pause_job',
      'resume_job',
      'job_status',
    ]) {
      expect(
        GatewayRequest.canRetry('stream-health', {'action': action}),
        isTrue,
        reason: action,
      );
    }
    expect(
      GatewayRequest.canRetry('stream-health', {'action': 'cancel_job'}),
      isFalse,
    );
  });

  // A2/#19 font verify + A3-36 screen test: larger fonts, no overflow
  // on a narrow phone with the bottom-nav labels.
  testWidgets('admin fonts noticeably larger, nav fits 360px', (tester) async {
    expect(AppTheme.minTextScale, greaterThanOrEqualTo(1.15));
    final theme = AppTheme.light();
    expect(theme.textTheme.bodyMedium!.fontSize, greaterThanOrEqualTo(16));
    expect(
      theme.navigationBarTheme.labelTextStyle!.resolve({})!.fontSize,
      greaterThanOrEqualTo(13),
    );
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(AppTheme.minTextScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('NCA Admin')),
          body: ListView(
            children: const [
              ListTile(
                title: Text('Pick Big Matches'),
                subtitle: Text('Choose fixtures to publish for viewers'),
              ),
              ListTile(
                title: Text('Deleted source lines · Allow again'),
                subtitle: Text('Restore source lines that were blocked before'),
              ),
            ],
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: 0,
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.dashboard),
                label: 'Controls',
              ),
              NavigationDestination(
                icon: Icon(Icons.podcasts),
                label: 'Sources',
              ),
              NavigationDestination(
                icon: Icon(Icons.grid_view),
                label: 'Tools',
              ),
              NavigationDestination(
                icon: Icon(Icons.calendar_month),
                label: 'TV Schedule',
              ),
              NavigationDestination(icon: Icon(Icons.tv), label: 'My Channels'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
