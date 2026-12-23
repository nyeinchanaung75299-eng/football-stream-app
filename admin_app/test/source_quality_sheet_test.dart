import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/widgets/source_quality_sheet.dart';

void main() {
  final lines = [
    for (var i = 0; i < 2; i++)
      {
        'label': 'HD source $i',
        'stream_type': 'hls',
        'url': 'https://cdn.example/$i/live.m3u8',
        'referer': 'https://publisher.example/'
      }
  ];
  for (final scale in [1.0, 2.0])
    testWidgets('source quality supports phone width and text scale $scale',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(
                  size: const Size(360, 800),
                  textScaler: TextScaler.linear(scale)),
              child: Scaffold(
                  body: SourceQualitySheet(
                      title: 'A long home team vs A long away team',
                      lines: lines,
                      onAdd: (_) async => null,
                      onRefresh: () {},
                      onTest: (_) async {},
                      onOpenMatch: (_) {})))));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.drag(
          find.byType(SingleChildScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  testWidgets(
      'batch failure retains selection, blocks double tap and successful retry stays open',
      (tester) async {
    final gate = Completer<Map<String, dynamic>?>();
    var calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SourceQualitySheet(
                title: 'Home vs Away',
                lines: lines,
                onAdd: (selected) {
                  calls++;
                  expect(selected.length, 2);
                  return calls == 1
                      ? gate.future
                      : Future.value({'match_id': 'saved'});
                },
                onRefresh: () {},
                onTest: (_) async {},
                onOpenMatch: (_) {}))));
    await tester.tap(find.text('Select all'));
    await tester.pump();
    await tester.ensureVisible(find.text('Add selected (2)'));
    await tester.tap(find.text('Add selected (2)'));
    await tester.pump();
    expect(
        tester
            .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Add selected (2)'))
            .onPressed,
        isNull);
    expect(calls, 1);
    gate.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text('Add selected (2)'), findsOneWidget);
    await tester.tap(find.text('Add selected (2)'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Select Stream Quality'), findsOneWidget);
    expect(find.text('Added ✓'), findsNWidgets(2));
    expect(find.text('Open match in Controls'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('line details copy menu includes Key ID and Key Data',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SourceQualitySheet(
                title: 'Home vs Away',
                lines: const [
                  {
                    'label': 'Roxie DASH',
                    'stream_type': 'dash',
                    'url': 'https://cdn.example/live.mpd',
                    'key_id': '0123456789abcdef0123456789abcdef',
                    'key_data': 'fedcba9876543210fedcba9876543210',
                  }
                ],
                onAdd: (_) async => null,
                onRefresh: () {},
                onTest: (_) async {},
                onOpenMatch: (_) {}))));
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Line details'), findsOneWidget);
    await tester.tap(find.byTooltip('Copy line'));
    await tester.pumpAndSettle();
    for (final label in [
      'Copy stream URL',
      'Copy all line details',
      'Share to Telegram',
      'Copy Key ID',
      'Copy Key Data',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
  });
}
