import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nca_shared/nca_shared.dart';

void main() {
  group('redactedErrorText', () {
    test('redacts emails, query tokens and key fields', () {
      final out = redactedErrorText(
        'fail user@example.com https://x.test/?token=abc123 key_id=deadbeef',
      );
      expect(out, isNot(contains('user@example.com')));
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('deadbeef')));
    });

    test('keeps short readable text', () {
      expect(redactedErrorText('timeout'), 'timeout');
    });

    test('redacts JWTs and URL userinfo', () {
      final jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature';
      final out = redactedErrorText(
        'auth $jwt via http://user:pass@host.example/path',
      );
      expect(out, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(out, isNot(contains('user:pass')));
      expect(out, contains('host.example'));
    });

    test('logCaughtError does not throw', () {
      logCaughtError('test', Exception('boom token=abc123'));
      logCaughtError('test', 'plain', StackTrace.current);
    });

    test('logCaughtError survives location-less stack frames', () {
      // CI frames can lack source locations ("#7 GatewayRequest.run ()");
      // debugPrintStack asserts parsing those, which used to escape the
      // caller's catch block and fail 9 Admin tests in the publish build.
      final stack = StackTrace.fromString(
        '#7      GatewayRequest.run ()\n'
        '#13     _UnsavedChangesGuardState.user ()\n',
      );
      logCaughtError('gateway request', Exception('Unavailable'), stack);
    });
  });

  group('VpnRoute', () {
    tearDown(() async {
      VpnRoute.setForTest(null);
      await VpnRoute.disposeForTest();
    });

    test('test seam applies immediately', () async {
      VpnRoute.setForTest(false);
      expect(VpnRoute.active, isFalse);
      expect(VpnRoute.preferRelay, isTrue);
    });

    test('generation bumps and changes stream fires on real change',
        () async {
      VpnRoute.setForTest(false);
      final before = VpnRoute.generation;
      final seen = <bool?>[];
      final sub = VpnRoute.changes.listen(seen.add);
      VpnRoute.debugSetActive(true);
      VpnRoute.debugSetActive(true);
      await Future<void>.delayed(Duration.zero);
      expect(VpnRoute.generation, before + 1);
      expect(seen, [true]);
      expect(VpnRoute.preferRelay, isFalse);
      await sub.cancel();
    });

    test('ready resolves without initialize', () async {
      await VpnRoute.ready;
    });
  });

  group('myanmar_time (Q3-20 shared)', () {
    test('offset, wall round-trip and label', () {
      final instant = DateTime.utc(2026, 12, 21, 13, 0);
      expect(myanmarTime(instant), DateTime.utc(2026, 12, 21, 19, 30));
      expect(myanmarWallToUtc(myanmarTime(instant)), instant);
      expect(myanmarLabel(instant), '21 Dec, 7:30 PM MMT');
    });
  });

  group('apk_action (Q3-20 shared)', () {
    test('cancellation signal completes once', () async {
      final cancellation = ApkDownloadCancellation();
      expect(cancellation.isCancelled, isFalse);
      cancellation.cancel();
      cancellation.cancel();
      await cancellation.signal;
      expect(cancellation.isCancelled, isTrue);
    });
  });

  group('AppThemeController (Q3-20 shared)', () {
    test('load and setMode persist through SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({'theme_mode': 'dark'});
      final controller = AppThemeController.instance;
      await controller.load();
      expect(controller.mode, ThemeMode.dark);
      await controller.setMode(ThemeMode.light);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('theme_mode'), 'light');
      expect(controller.loadFailed, isFalse);
    });
  });

  group('network_endpoints (#39 shared)', () {
    test('iOS/Vercel hosts are the single shared literals', () {
      expect(vercelBackupHost, 'nca25-live-relay.vercel.app');
      expect(legacyVercelHost, 'nca-network-backup-test.vercel.app');
      expect(vercelBackupBase.endsWith(vercelBackupHost), isTrue);
    });

    test('Cola/Fawa display names shared by both apps', () {
      expect(sourceDisplayName('cola'), 'ColaTV');
      expect(sourceDisplayName('FAWA'), 'Fawa');
      expect(sourceDisplayName('repository'), 'Live 2');
      expect(sourceDisplayName('unknown'), 'Soco');
    });

    test('publicApiHeaders only keys the independent gateway', () {
      expect(publicApiHeaders(independentPublicBase)['apikey'],
          viewerPublicApiKey);
      expect(publicApiHeaders(cloudflarePublicBase),
          isNot(contains('apikey')));
    });
  });

  group('TabSwipeRegion shared policies', () {
    Future<int> pumpSwipe(
      WidgetTester tester, {
      required TabSwipePolicy policy,
      required Offset drag,
    }) async {
      var index = 1;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: TabSwipeRegion(
                index: index,
                count: 3,
                policy: policy,
                labels: const ['One', 'Two', 'Three'],
                onSelected: (i) => setState(() => index = i),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(TabSwipeRegion), drag);
      await tester.pumpAndSettle();
      return index;
    }

    testWidgets('body policy: deliberate swipe changes tab', (tester) async {
      expect(
        await pumpSwipe(
          tester,
          policy: TabSwipePolicy.body,
          drag: const Offset(-240, 0),
        ),
        2,
      );
    });

    testWidgets('body policy: vertical drag ignored', (tester) async {
      expect(
        await pumpSwipe(
          tester,
          policy: TabSwipePolicy.body,
          drag: const Offset(0, -240),
        ),
        1,
      );
    });

    testWidgets('edgeOrLong: long centre swipe changes tab', (tester) async {
      expect(
        await pumpSwipe(
          tester,
          policy: TabSwipePolicy.edgeOrLong,
          drag: const Offset(-240, 0),
        ),
        2,
      );
    });

    testWidgets('edgeOrLong: short centre swipe ignored', (tester) async {
      expect(
        await pumpSwipe(
          tester,
          policy: TabSwipePolicy.edgeOrLong,
          drag: const Offset(-50, 0),
        ),
        1,
      );
    });
  });

  group('ThemeModeButton shared labels', () {
    testWidgets('defaults are Admin English, list tile uses labels',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await AppThemeController.instance.load();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: ThemeModeButton(asListTile: true)),
        ),
      );
      expect(find.text('Appearance'), findsOneWidget);
      await tester.tap(find.byType(ThemeModeButton));
      await tester.pumpAndSettle();
      expect(find.text('System'), findsWidgets);
      expect(find.text('Dark'), findsOneWidget);
    });
  });
}
