import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/myanmar_time.dart';
import 'package:football_viewer/widgets/premium_match_card.dart';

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
}
