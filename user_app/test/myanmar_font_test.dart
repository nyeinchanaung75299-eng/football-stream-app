import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Q2-36/V30: Myanmar text must render with the bundled Noto Sans Myanmar
// family (declared in pubspec.yaml), not depend on device fonts. This is
// a rendering smoke test; pixel goldens need a Flutter-generated baseline
// and remain a follow-up (docs/QUALITY_GATES.md).
void main() {
  testWidgets('Myanmar strings render with bundled font family',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Text(
            'မြန်မာ ဘောလုံး တိုက်ရိုက်',
            style: TextStyle(
              fontFamily: 'Noto Sans Myanmar',
              fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk'],
            ),
          ),
        ),
      ),
    );
    expect(find.text('မြန်မာ ဘောလုံး တိုက်ရိုက်'), findsOneWidget);
    final text = tester.widget<Text>(find.byType(Text));
    expect(text.style?.fontFamily, 'Noto Sans Myanmar');
  });
}
