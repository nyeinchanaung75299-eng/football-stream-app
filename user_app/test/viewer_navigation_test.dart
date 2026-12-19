import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/viewer_navigation.dart';
import 'package:football_viewer/widgets/premium_bottom_nav.dart';
import 'package:football_viewer/widgets/tab_swipe_region.dart';

void main() {
  for (final (width, scale) in [(320.0, 1.0), (320.0, 3.0), (1024.0, 1.0)]) {
    testWidgets('all Viewer tabs stay usable at width $width and scale $scale', (tester) async {
      tester.view.physicalSize = Size(width, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var selected = -1;
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          bottomNavigationBar: PremiumBottomNav(
            selectedIndex: 0,
            onSelected: (i) => selected = i,
          ),
        ),
      ));
      const labels = ['Live', 'Live 2', 'Soco', 'YYZB', 'ColaTV', 'Fawa', 'Channels', 'Highlights'];
      final rows = <int>{};
      for (var i = 0; i < labels.length; i++) {
        final button = find.byKey(ValueKey('premium-nav-$i'));
        final rect = tester.getRect(button);
        expect(rect.width, greaterThanOrEqualTo(48));
        expect(rect.height, greaterThanOrEqualTo(48));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        rows.add(rect.top.round());
        expect(find.text(labels[i]), findsOneWidget);
        await tester.tap(button);
        expect(selected, i);
        expect(viewerSourceIndex(viewerSourceAt(i)), i);
      }
      expect(rows.length, width >= 1024 ? 1 : greaterThan(1));
      expect(find.byType(FittedBox), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('horizontal swipe selects adjacent tabs and ignores vertical drags', (tester) async {
    int index = 0;
    await tester.pumpWidget(MaterialApp(home: StatefulBuilder(builder: (context, setState) =>
      Scaffold(body: TabSwipeRegion(index:index,count:8,
        onSelected:(i)=>setState(()=>index=i),child: const SizedBox.expand())))));
    await tester.drag(find.byType(TabSwipeRegion), const Offset(-240,0));
    await tester.pumpAndSettle();
    expect(index,1);
    await tester.drag(find.byType(TabSwipeRegion), const Offset(0,-240));
    await tester.pumpAndSettle();
    expect(index,1);
    await tester.drag(find.byType(TabSwipeRegion), const Offset(240,0));
    await tester.pumpAndSettle();
    expect(index,0);
  });
}
