import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nca_shared/nca_shared.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A3-36 screen/widget tests for the shared ThemeModeButton and
/// TabSwipeRegion (Q3-20: moved to nca_shared, one copy for both apps).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    await AppThemeController.instance.setMode(ThemeMode.system);
  });

  group('ThemeModeButton', () {
    testWidgets('icon form opens the menu and changes the mode',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ThemeModeButton())),
      );
      expect(find.byIcon(Icons.brightness_auto_rounded), findsOneWidget);
      await tester.tap(find.byType(ThemeModeButton));
      await tester.pumpAndSettle();
      expect(find.text('System'), findsOneWidget);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsOneWidget);
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(AppThemeController.instance.mode, ThemeMode.dark);
      expect(find.byIcon(Icons.dark_mode_rounded), findsOneWidget);
    });

    testWidgets('list-tile form shows localised labels and current mode',
        (tester) async {
      await AppThemeController.instance.setMode(ThemeMode.light);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ThemeModeButton(
              asListTile: true,
              systemLabel: 'စနစ်',
              lightLabel: 'အလင်း',
              darkLabel: 'အမှောင်',
              appearanceLabel: 'အသွင်အပြင်',
              tooltipPrefix: 'အသွင်အပြင်',
            ),
          ),
        ),
      );
      expect(find.text('အသွင်အပြင်'), findsOneWidget);
      expect(find.text('အလင်း'), findsOneWidget);
      await tester.tap(find.byType(ThemeModeButton));
      await tester.pumpAndSettle();
      expect(find.text('အမှောင်'), findsOneWidget);
      await tester.tap(find.text('အမှောင်'));
      await tester.pumpAndSettle();
      expect(AppThemeController.instance.mode, ThemeMode.dark);
    });
  });

  group('TabSwipeRegion (Viewer mode)', () {
    Future<List<int>> pumpRegion(WidgetTester tester,
        {bool edgeOrLong = false}) async {
      final selected = <int>[];
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TabSwipeRegion(
              index: 1,
              count: 4,
              labels: const ['A', 'B', 'C', 'D'],
              policy: edgeOrLong ? TabSwipePolicy.edgeOrLong : TabSwipePolicy.body,
              onSelected: selected.add,
              child: const SizedBox.expand(
                child: ColoredBox(color: Colors.white),
              ),
            ),
          ),
        ),
      );
      return selected;
    }

    testWidgets('deliberate horizontal swipe moves one tab', (tester) async {
      final selected = await pumpRegion(tester);
      await tester.drag(find.byType(TabSwipeRegion), const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(selected, [2]);
      await tester.drag(find.byType(TabSwipeRegion), const Offset(240, 0));
      await tester.pumpAndSettle();
      expect(selected, [2, 0]);
    });

    testWidgets('diagonal and chrome-start drags do not change tab',
        (tester) async {
      final selected = await pumpRegion(tester);
      await tester.drag(
          find.byType(TabSwipeRegion), const Offset(-240, -240));
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
      // Starting on the top chrome (app bar / search) is ignored.
      await tester.dragFrom(const Offset(400, 20), const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
    });

    testWidgets('Admin edge-or-long mode ignores a short centre swipe',
        (tester) async {
      final selected = await pumpRegion(tester, edgeOrLong: true);
      await tester.drag(find.byType(TabSwipeRegion), const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
      // A long deliberate swipe still works from the centre.
      await tester.drag(find.byType(TabSwipeRegion), const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(selected, [2]);
    });

    testWidgets('Admin edge-or-long mode accepts an edge-start swipe',
        (tester) async {
      final selected = await pumpRegion(tester, edgeOrLong: true);
      await tester.dragFrom(const Offset(10, 300), const Offset(-80, 0));
      await tester.pumpAndSettle();
      expect(selected, [2]);
    });
  });
}
