import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/myanmar_time.dart';
import 'package:football_viewer/widgets/premium_match_card.dart';
import 'package:football_viewer/widgets/resilient_logo.dart';

void main() {
  testWidgets('kickoff shows the Myanmar weekday across a UTC date boundary',
      (tester) async {
    final kickoff = myanmarTime(DateTime.utc(2026, 12, 17, 20));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PremiumMatchCard(
          league: 'Test league',
          homeName: 'Home',
          awayName: 'Away',
          kickoff: kickoff,
          timeZoneLabel: 'MMT',
          isLive: false,
          canWatch: false,
          actionLabel: 'Not ready',
          onWatch: () {},
        ),
      ),
    ));

    expect(find.text('2:30 AM MMT'), findsOneWidget);
    expect(find.text('Fri\n18 Dec'), findsOneWidget);
  });

  testWidgets('V42 Burmese locale localises the action label', (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      locale: const Locale('my', 'MM'),
      supportedLocales: const [Locale('en'), Locale('my', 'MM')],
      home: Scaffold(
        body: PremiumMatchCard(
          league: 'Test league',
          homeName: 'Home',
          awayName: 'Away',
          kickoff: null,
          isLive: true,
          canWatch: true,
          actionLabel: 'WATCH LIVE  •  3 LINES',
          onWatch: () {},
        ),
      ),
    ));
    expect(find.textContaining('တိုက်ရိုက်'), findsOneWidget);
    expect(find.textContaining('WATCH LIVE'), findsNothing);
  });

  // Screenshot/golden verify (remain-viewer): compact card + logo box.
  testWidgets('compact live card with logo fallbacks (golden)', (tester) async {
    tester.view.physicalSize = const Size(400, 220);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(12),
            child: PremiumMatchCard(
              league: 'Premier League',
              homeName: 'Arsenal',
              awayName: 'Chelsea',
              kickoff: null,
              isLive: true,
              canWatch: true,
              actionLabel: 'WATCH LIVE  •  3 LINES',
              onWatch: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(PremiumMatchCard),
      matchesGoldenFile('goldens/compact_live_card.png'),
    );
  });

  testWidgets('logo fallback stays inside its compact box', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: ResilientLogo(
              value: '',
              width: 44,
              height: 44,
              fallback: SizedBox(
                width: 44,
                height: 44,
                child: Icon(Icons.shield_outlined, size: 28),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.getSize(find.byType(ResilientLogo)),
        const Size(44, 44));
    await expectLater(
      find.byType(ResilientLogo),
      matchesGoldenFile('goldens/logo_fallback_44.png'),
    );
  });
}
