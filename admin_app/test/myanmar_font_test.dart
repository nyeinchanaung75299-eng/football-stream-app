import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/app_theme.dart';

// Q3-33: Admin bundles Noto Sans Myanmar (pubspec fonts) and the theme
// lists it first in fontFamilyFallback. This guards Myanmar rendering
// at the larger Admin font sizes (2.5.58) against clip/overflow in a
// compact row. Pixel goldens still need a Flutter-generated baseline
// (docs/QUALITY_GATES.md); overflow exceptions fail this test today.
void main() {
  testWidgets('Myanmar text renders without overflow at large scale',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
          child: Scaffold(
            body: ListView(
              children: const [
                ListTile(
                  title: Text('မြန်မာ ဘောလုံး တိုက်ရိုက် ထုတ်လွှင့်မှု'),
                  subtitle: Text('ပွဲစဉ်များ စီမံခန့်ခွဲရန် နှိပ်ပါ'),
                ),
                Text(
                  'အသင်းနှစ်သင်း၏ ပွဲစဉ်ကို ယနေ့ည မြန်မာစံတော်ချိန် '
                  'ကိုးနာရီခွဲတွင် တိုက်ရိုက်ကြည့်ရှုနိုင်ပါသည်',
                  style: TextStyle(fontFamily: 'Noto Sans Myanmar'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('မြန်မာ ဘောလုံး တိုက်ရိုက် ထုတ်လွှင့်မှု'),
        findsOneWidget);
    final tile = tester.widget<ListTile>(find.byType(ListTile));
    expect(tile.title, isA<Text>());
  });
}
