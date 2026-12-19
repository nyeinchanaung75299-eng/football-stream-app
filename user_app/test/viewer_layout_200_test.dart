import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/widgets/premium_bottom_nav.dart';
import 'package:football_viewer/widgets/premium_match_card.dart';
import 'package:football_viewer/widgets/source_match_filters.dart';
import 'package:football_viewer/widgets/tab_swipe_region.dart';

Widget _app(
  Widget child, {
  double textScale = 2,
  Size size = const Size(320, 640),
}) {
  return MaterialApp(
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
      ),
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  // Viewer-22: layout must survive 200% text at narrow widths.
  testWidgets('bottom nav at 200% text, 320dp wide', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        Align(
          alignment: Alignment.bottomCenter,
          child: PremiumBottomNav(selectedIndex: 0, onSelected: (_) {}),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('premium-nav-7')), findsOneWidget);
  });

  testWidgets('match card at 200% text with long Burmese names', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        SingleChildScrollView(
          child: PremiumMatchCard(
            league: 'ပရီးမီးယားလိဂ် အင်္ဂလန်',
            homeName: 'အာဆင်နယ် အသင်းကြီး',
            awayName: 'မန်ချက်စတာ စီးတီး အသင်း',
            kickoff: DateTime(2026, 12, 19, 19, 30),
            timeZoneLabel: 'MMT',
            isLive: true,
            canWatch: true,
            actionLabel: 'WATCH LIVE  •  3 LINES',
            onWatch: () {},
          ),
        ),
        size: const Size(320, 800),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('source filters at 200% text', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        SingleChildScrollView(
          child: SourceMatchFilters(
            controller: TextEditingController(),
            todayOnly: true,
            leagues: const ['Premier League'],
            league: null,
            visibleCount: 3,
            showStreamRoomFilter: true,
            onQueryChanged: (_) {},
            onTodayChanged: (_) {},
            onLeagueChanged: (_) {},
            onRefresh: () {},
          ),
        ),
        size: const Size(320, 800),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  // Viewer-18: rail on wide, bottom nav hidden only inside rail scope.
  testWidgets('navigation rail destinations; bottom nav hides in scope', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var selected = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: ViewerRailScope(
          child: Scaffold(
            body: Row(
              children: [
                PremiumNavigationRail(
                  selectedIndex: 0,
                  onSelected: (i) => selected = i,
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
            bottomNavigationBar: PremiumBottomNav(
              selectedIndex: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byKey(const ValueKey('premium-nav-0')), findsNothing);
    await tester.tap(find.text('Channels'));
    expect(selected, 6);
  });

  // Viewer-14: swipe starting on bottom-nav zone does not switch tabs;
  // a deliberate body swipe does.
  testWidgets('tab swipe is body-only', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var index = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: TabSwipeRegion(
              index: index,
              count: 3,
              onSelected: (i) => setState(() => index = i),
              child: const SizedBox.expand(child: Text('body')),
            ),
          ),
        ),
      ),
    );
    // Start in the bottom navigation zone.
    await tester.dragFrom(const Offset(320, 760), const Offset(-160, 0));
    await tester.pump();
    expect(index, 0);
    // Start in the app-bar zone.
    await tester.dragFrom(const Offset(320, 40), const Offset(-160, 0));
    await tester.pump();
    expect(index, 0);
    // Deliberate body swipe.
    await tester.dragFrom(const Offset(320, 400), const Offset(-160, 0));
    await tester.pump();
    expect(index, 1);
  });
}
