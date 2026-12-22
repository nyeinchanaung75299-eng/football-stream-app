import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:football_viewer/highlight_source_service.dart';
import 'package:football_viewer/screens/highlight_source_page.dart';
import 'package:football_viewer/widgets/premium_match_card.dart';

class FakeHighlights extends PublicHighlightsService {
  @override
  Future<HighlightsPage> search(int offset,
          {String query = '', String? league, bool todayOnly = false,
          DateTime? deadlineOverride}) async =>
      (rows: await list(offset), serverFiltered: false);

  @override
  Future<List<Map<String, dynamic>>> list(int offset) async => [
    {
      'id': 'one',
      'home_team': 'Juventus',
      'away_team': 'Venezia',
      'home_score': 2,
      'away_score': 2,
      'is_finished': true,
      'lines': [],
    },
  ];
}

class PaginatedHighlights extends PublicHighlightsService {
  final offsets = <int>[];

  @override
  Future<HighlightsPage> search(int offset,
          {String query = '', String? league, bool todayOnly = false,
          DateTime? deadlineOverride}) async =>
      (rows: await list(offset), serverFiltered: false);

  @override
  Future<List<Map<String, dynamic>>> list(int offset) async {
    offsets.add(offset);
    if (offset == 0) {
      return List.generate(PublicHighlightsService.pageSize, (index) => {
        'id': '$index',
        'home_team': 'Juventus $index',
      });
    }
    if (offsets.where((o) => o == 25).length <= 2) {
      throw StateError('Connection lost');
    }
    return [{'id': 'later', 'home_team': 'Barcelona'}];
  }
}

void main() {
  test('uses the Vercel public RPC without a user session', () async {
    final service = PublicHighlightsService(
      client: MockClient((request) async {
        expect(request.url.host, 'nca25-live-relay.vercel.app');
        expect(request.url.path, '/rest/v1/rpc/viewer_highlight_matches');
        expect(request.url.queryParameters['p_offset'], '25');
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.headers.containsKey('cookie'), isFalse);
        return http.Response('[]', 200);
      }),
    );
    expect(await service.list(25), isEmpty);
  });

  test('Viewer-32 search RPC params; 404 falls back to unfiltered page',
      () async {
    final paths = <String>[];
    final service = PublicHighlightsService(
      client: MockClient((request) async {
        paths.add(request.url.path);
        if (request.url.path.endsWith('viewer_highlight_matches_search')) {
          expect(request.url.queryParameters['p_query'], 'Arsenal');
          expect(request.url.queryParameters['p_league'], 'Premier League');
          return http.Response('not found', 404);
        }
        return http.Response('[]', 200);
      }),
    );
    final page = await service.search(0,
        query: 'Arsenal', league: 'Premier League');
    expect(page.serverFiltered, isFalse);
    expect(page.rows, isEmpty);
    expect(paths.last, endsWith('viewer_highlight_matches'));
  });

  testWidgets('an archived match shows its score without a playback button', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(home: HighlightsSourcePage(service: FakeHighlights())),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(PremiumMatchCard), findsOneWidget);
    expect(find.text('2–2 • FT'), findsOneWidget);
    expect(find.text('HIGHLIGHTS NOT READY'), findsOneWidget);
    expect(find.text('WATCH HIGHLIGHTS'), findsNothing);
  });
  testWidgets('HL search filters the shared match-card list', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: HighlightsSourcePage(service: FakeHighlights())),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Barcelona');
    await tester.pumpAndSettle();
    expect(find.text('No highlights for these filters.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Juventus');
    await tester.pumpAndSettle();
    expect(find.byType(PremiumMatchCard), findsOneWidget);
  });

  testWidgets('filtered highlights retry the failed next page', (tester) async {
    final service = PaginatedHighlights();
    await tester.pumpWidget(
      MaterialApp(home: HighlightsSourcePage(service: service)),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Barcelona');
    await tester.pumpAndSettle();
    if (find.text('Load more highlights').evaluate().isNotEmpty) {
      await tester.tap(find.text('Load more highlights'));
      await tester.pumpAndSettle();
    }
    final retry = find.text('Retry');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    // Initial page, debounced server-search reload, failed next page, retry
    // of that same offset (loaded pages/scroll preserved).
    expect(service.offsets, [0, 25, 0, 25, 25]);
    expect(find.text('Barcelona'), findsWidgets);
    expect(find.byType(PremiumMatchCard), findsOneWidget);
  });
}
