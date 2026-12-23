import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/services/admin_improvements.dart';
import 'package:football_admin/services/line_share_payload.dart';
import 'package:football_admin/source_match_search.dart';
import 'package:football_admin/services/diagnostics_service.dart';
import 'package:football_admin/widgets/admin_chip_row.dart';
import 'package:football_admin/widgets/admin_feedback.dart';
import 'package:football_admin/admin_settings.dart';
import 'package:football_admin/services/stream_detector_service.dart';
import 'package:football_admin/widgets/dashboard_tools_tab.dart';
import 'package:football_admin/widgets/detector_copy.dart';
import 'package:football_admin/widgets/secret_text.dart';
import 'package:football_admin/screens/telegram_setup_page.dart';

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

  group('secret text + chip row + diagnostics cache (coverage)', () {
    test('lineHasSecret and maskedUrlLabel', () {
      expect(lineHasSecret({'key_data': 'x'}), isTrue);
      expect(lineHasSecret({'cookie': 'a=b'}), isTrue);
      expect(lineHasSecret({'label': 'x'}), isFalse);
      expect(maskedUrlLabel('https://cdn.example/live/a.m3u8?token=t'),
          'cdn.example/live/…');
      expect(maskedUrlLabel('not a url'), 'URL saved (hidden)');
      expect(maskedUrlLabel(null), 'URL saved (hidden)');
    });

    testWidgets('SecretText masks, reveals, re-hides', (tester) async {
      await tester.pumpWidget(const MaterialApp(
          home: Scaffold(body: SecretText(label: 'Key', value: 'abc123'))));
      expect(find.text('Key: saved (hidden)'), findsOneWidget);
      await tester.tap(find.byTooltip('Show Key'));
      await tester.pump();
      expect(find.text('Key: abc123'), findsOneWidget);
      await tester.pump(const Duration(seconds: 16));
      expect(find.text('Key: saved (hidden)'), findsOneWidget);
      await tester.tap(find.byTooltip('Show Key'));
      await tester.pump();
      await tester.tap(find.byTooltip('Hide Key'));
      await tester.pump();
      expect(find.text('Key: saved (hidden)'), findsOneWidget);
    });

    testWidgets('confirmSecretCopy cancel and continue', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(MaterialApp(
          home: Builder(builder: (context) {
        ctx = context;
        return const SizedBox();
      })));
      final cancelled = confirmSecretCopy(ctx);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await cancelled, isFalse);
      final continued = confirmSecretCopy(ctx);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(await continued, isTrue);
    });

    testWidgets('AdminChipRow reveals selected chip', (tester) async {
      Widget row(int selected) => MaterialApp(
              home: Scaffold(
                  body: AdminChipRow(selectedIndex: selected, children: [
            for (var i = 0; i < 8; i++)
              ChoiceChip(label: Text('Chip $i'), selected: i == selected)
          ])));
      await tester.pumpWidget(row(0));
      await tester.pumpAndSettle();
      await tester.pumpWidget(row(7));
      await tester.pumpAndSettle();
      expect(find.text('Chip 7'), findsOneWidget);
    });

    test('diagnostics cache clear', () {
      DiagnosticsService.clearCache();
      expect(DiagnosticsService.hasFreshCache, isFalse);
      expect(DiagnosticsService.cachedAt, isNull);
    });

    testWidgets('DashboardToolsTab cards open sections', (tester) async {
      tester.view.physicalSize = const Size(390, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final opened = <String>[];
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: DashboardToolsTab(
                  open: (context, page, section) => opened.add(section),
                  onMutated: () {}))));
      await tester.pump();
      for (final title in [
        'Source repository matches',
        'Combat Sports',
        'Connected channels',
        'GitHub Sources',
        'Live TV Sports',
        'Stream Detector',
        'Active Viewers',
        'Viewer Notifications',
        'System Health',
        'Viewer line reports',
        'Source status',
        'Admin activity',
        'Backup / Restore',
      ]) {
        final finder = find.text(title).last;
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
        await tester.pump();
      }
      expect(opened.length, 13);
      expect(opened.toSet().length, 13);
    });

    test('detector copy label and presets', () {
      const item = DetectedStream(
          url: 'https://cdn.example/live.m3u8',
          type: 'hls',
          referer: 'https://ref.example/',
          origin: 'https://ref.example');
      expect(detectorLabelFor(item), 'cdn.example HLS');
      expect(
          detectorLabelFor(const DetectedStream(url: 'x', type: 'mp4')),
          'MP4 line');
      expect(item.copyDetails, contains('Referer:'));
      for (final format in ['url', 'app', 'telegram', 'm3u']) {
        AdminSettings.instance.copyFormat.value = format;
        final text = detectorCopyText(item);
        expect(text, contains('https://cdn.example/live.m3u8'));
        if (format == 'm3u') expect(text, contains('#EXTVLCOPT'));
        if (format == 'app') expect(text, contains('Label:'));
      }
      AdminSettings.instance.copyFormat.value = 'url';
      expect(formatCopyPreset(CopyPreset.telegram,
          label: '', url: 'https://x.example/a.m3u8'), contains('Stream'));
    });


    test('admin improvement helpers', () {
      expect(kickoffZoneLabel(DateTime.utc(2026, 12, 22, 12)),
          contains('18:30 MMT'));
      final now = DateTime.utc(2026, 12, 22, 20);
      expect(
          isStaleLive(
              isLive: true,
              isFinished: false,
              kickoff: DateTime.utc(2026, 12, 22, 12),
              now: now),
          isTrue);
      expect(
          isStaleLive(
              isLive: true, isFinished: true, kickoff: null, now: now),
          isFalse);
      expect(logoProblem(''), isNull);
      expect(logoProblem('http://x.example/a.png'), 'Logo is not HTTPS');
      expect(logoProblem('not a url'), 'Invalid logo URL');
      expect(logoProblem('https://x.example/a.png'), isNull);
      expect(quotaLevel(95, 100), QuotaLevel.critical);
      expect(quotaLevel(75, 100), QuotaLevel.warn);
      expect(quotaLevel(10, 100), QuotaLevel.ok);
      expect(quotaLevel(10, 0), QuotaLevel.ok);
      expect(sourceBadgeLabel('healthy'), 'OK');
      expect(sourceBadgeLabel('stale'), 'Partial');
      expect(sourceBadgeLabel('failed'), 'Down');
      expect(sourceBadgeLabel(null), 'Unknown');
      expect(
          dashboardSummaryLine(
              todayMatches: 3, liveMatches: 1, brokenLines: 2),
          contains('Today 3'));
      final backup = buildBackupJson(
        channels: [
          {'id': 'c1', 'name': 'One', 'key_data': 'topsecretvalue'}
        ],
        matches: const [],
        exportedAt: DateTime.utc(2026, 12, 22),
      );
      expect(backup, isNot(contains('topsecretvalue')));
      final parsed = parseBackupJson(backup);
      expect(parsed, isNotNull);
      expect(parsed!.channels.single['name'], 'One');
      expect(parseBackupJson('{}'), isNull);
      expect(parseBackupJson('not json'), isNull);
    });

    test('duplicate match, stream type, quality and rank helpers', () {
      expect(normalizeTeamName('Arsenal FC'), 'arsenal');
      expect(normalizeTeamName('Real-Madrid CF'), 'real madrid');
      final kickoff = DateTime.utc(2026, 12, 22, 20);
      final existing = [
        {
          'home_team': 'Arsenal',
          'away_team': 'Chelsea FC',
          'kickoff_at': '2026-12-22T21:00:00Z'
        },
        {
          'home_team': 'Liverpool',
          'away_team': 'Everton',
          'kickoff_at': '2026-12-22T20:00:00Z'
        },
      ];
      expect(
          isDuplicateMatch(
              home: 'Chelsea',
              away: 'Arsenal FC',
              kickoff: kickoff,
              existing: existing),
          isTrue);
      expect(
          isDuplicateMatch(
              home: 'Arsenal',
              away: 'Everton',
              kickoff: kickoff,
              existing: existing),
          isFalse);
      expect(
          isDuplicateMatch(
              home: '', away: 'Chelsea', kickoff: kickoff, existing: existing),
          isFalse);
      expect(streamTypeOf('https://x.example/a.m3u8?t=1'), 'hls');
      expect(streamTypeOf('https://x.example/a.mpd'), 'dash');
      expect(streamTypeOf('https://x.example/a.mp4'), 'mp4');
      expect(streamTypeOf('https://x.example/a.flv'), 'flv');
      expect(streamTypeOf('https://x.example/watch'), 'auto');
      expect(qualityHint('1080p'), greaterThan(qualityHint('720p')));
      expect(detectorRank('hls', 'https://x.example/a.m3u8'),
          isA<int>());
      final sorted = sortDetected<String>(['b', 'a'],
          typeOf: (s) => s == 'a' ? 'hls' : 'mp4',
          urlOf: (s) => 'https://x.example/$s');
      expect(sorted, hasLength(2));
    });
  });

  group('telegram setup status (A2-17)', () {
    testWidgets('auto-loads read-only status, no stale no-check text',
        (tester) async {
      await tester.pumpWidget(const MaterialApp(home: TelegramSetupPage()));
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pump();
      expect(find.textContaining('there is no read-only check'), findsNothing);
      expect(
          find.textContaining('loads automatically when this page opens'),
          findsOneWidget);
      // No Supabase session in tests: the auto-load must surface its
      // failure instead of leaving a blank, overwrite-inviting page.
      expect(find.textContaining('Could not check status'), findsOneWidget);
    });
  });
}
