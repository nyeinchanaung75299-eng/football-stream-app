import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/widgets/admin_feedback.dart';

void main() {
  group('AdminSubPaging (Admin-29)', () {
    final backend = List.generate(100, (i) => i);

    test('maps display pages to backend pages', () {
      expect(AdminSubPaging.backendPage(0, 25, 100), 0);
      expect(AdminSubPaging.backendPage(3, 25, 100), 0);
      expect(AdminSubPaging.backendPage(4, 25, 100), 1);
      expect(AdminSubPaging.backendPage(9, 25, 100), 2);
      expect(AdminSubPaging.backendPage(2, 50, 50), 2);
    });

    test('slices the fetched backend page without extra requests', () {
      expect(
        AdminSubPaging.slice(backend, 1, 25, 100),
        List.generate(25, (i) => i + 25),
      );
      expect(
        AdminSubPaging.slice(backend, 4, 25, 100),
        List.generate(25, (i) => i),
      );
      expect(AdminSubPaging.slice(backend.sublist(0, 30), 1, 25, 100), [
        25,
        26,
        27,
        28,
        29,
      ]);
      expect(AdminSubPaging.slice(backend.sublist(0, 30), 2, 25, 100), isEmpty);
    });
  });

  testWidgets('AdminPagination offers page-size choice and jump', (
    tester,
  ) async {
    int? chosenSize;
    int? chosenPage;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AdminPagination(
            page: 0,
            pageSize: 25,
            total: 250,
            shown: 25,
            onPage: (value) => chosenPage = value,
            onPageSize: (value) => chosenSize = value,
          ),
        ),
      ),
    );
    expect(find.text('1–25 of 250 · Page 1/10'), findsOneWidget);
    await tester.tap(find.byTooltip('Last page'));
    expect(chosenPage, 9);
    await tester.tap(find.text('25/page'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('50/page').last);
    await tester.pumpAndSettle();
    expect(chosenSize, 50);
  });

  testWidgets('AdminTwoColumn stacks narrow and splits wide (Admin-23)', (
    tester,
  ) async {
    Future<Offset> secondOffset(double width) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: width,
              child: const AdminTwoColumn(
                first: SizedBox(height: 40, child: Text('First')),
                second: SizedBox(height: 40, child: Text('Second')),
              ),
            ),
          ),
        ),
      );
      return tester.getTopLeft(find.text('Second'));
    }

    final narrow = await secondOffset(400);
    expect(narrow.dx, 0);
    expect(narrow.dy, greaterThan(40));
    final wide = await secondOffset(800);
    expect(wide.dx, greaterThan(400));
    expect(wide.dy, 0);
  });
}
