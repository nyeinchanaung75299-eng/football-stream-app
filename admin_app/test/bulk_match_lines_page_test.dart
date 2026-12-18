import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/screens/bulk_match_lines_page.dart';

Future<void> openPage(WidgetTester tester) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(builder: (context) {
      return Scaffold(
        body: TextButton(
          onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => const BulkMatchLinesPage(
              matchId: 'test-match',
              rows: [
                {'id': 'test-line', 'label': 'Stadium feed', 'is_active': true},
              ],
            ),
          )),
          child: const Text('Open match'),
        ),
      );
    }),
  ));
  await tester.tap(find.text('Open match'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('going back asks before discarding line changes', (tester) async {
    await openPage(tester);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard unsaved changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.text('Open match'), findsOneWidget);
  });

  testWidgets('saving zero active lines requires confirmation', (tester) async {
    await openPage(tester);
    // Toggle the only line off directly; Disable all shows an Undo
    // SnackBar that overlays the Save button.
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save lines'));
    await tester.pumpAndSettle();
    expect(find.text('Save with no active lines?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.text('This match has no active lines.'), findsOneWidget);
  });
}
