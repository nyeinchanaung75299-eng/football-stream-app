import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:football_admin/screens/dashboard_page.dart';
import 'package:football_admin/screens/connected_channels_page.dart';
import 'package:football_admin/widgets/tab_swipe_region.dart';
import 'package:football_admin/screens/highlights_page.dart';
import 'package:football_admin/services/diagnostics_service.dart';

void main() {
  testWidgets('Bottom tabs keep controls usable and never scan automatically',
      (tester) async {
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var requests = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(const MaterialApp(home: DashboardPage()));
      expect(find.byType(NavigationDestination), findsNWidgets(5));
      final destinations = tester
          .widgetList<NavigationDestination>(
            find.byType(NavigationDestination),
          )
          .toList();
      expect(
        destinations.map((destination) => destination.label),
        ['Controls', 'Sources', 'Tools', 'TV', 'Channels'],
      );
      expect(find.text('Stream Detector'), findsNothing);
      expect(find.text('Pick Big Matches'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Edit & Delete Live'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Edit & Delete Live'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Highlights edit & delete'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Highlights edit & delete'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Channel Management'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Channel Management'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Pick Big Matches'),
        -160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Stream Source Picker'), findsNothing);
      expect(find.text('Channels'), findsWidgets);
      expect(find.text('TV'), findsWidgets);
      expect(find.text('Refresh monitor'), findsNothing);
      await tester.drag(find.byType(TabSwipeRegion), const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(find.text('Stream Sources'), findsOneWidget);
      expect(find.text('Soco'), findsOneWidget);
      expect(find.text('Manual HLS'), findsOneWidget); // A3-30 reachable manual source
      expect(requests, 0);
      await tester.tap(find.text('Controls'));
      await tester.pumpAndSettle();
      expect(find.text('Pick Big Matches'), findsOneWidget);
      for (final label in [
        'Upload live match',
        'Add live stream lines',
        'Edit & Delete Live',
        'Upload Channels',
        'Edit & Delete Channels',
      ]) {
        await tester.scrollUntilVisible(
          find.text(label),
          160,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(label), findsOneWidget);
      }
      await tester.scrollUntilVisible(
        find.text('Channel Health'),
        160,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Channel Health'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Deleted source lines · Allow again'),
        140,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Deleted source lines · Allow again'), findsOneWidget);
      expect(find.text('Connect Telegram Bots'), findsNothing);
      await tester.tap(find.byTooltip('Admin settings'));
      await tester.pumpAndSettle();
      expect(find.text('Font size'), findsOneWidget);
      // Target the settings list itself: its chip rows are horizontal
      // Scrollables, so find.byType(Scrollable).last drags a chip row
      // sideways and never reveals the cards below.
      await tester.scrollUntilVisible(
        find.text('App Version / About'),
        160,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('admin-settings-list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Connect Telegram Bots'), findsOneWidget);
      expect(find.text('App Version / About'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Tools').last);
      await tester.pumpAndSettle();
      // In on-screen order: scrollUntilVisible only drags downwards, so a
      // label listed after one below it (Stream Detector now sits under
      // GitHub Sources / Live TV Sports) would never be revealed.
      for (final label in [
        'Source repository matches',
        'Connected channels',
        'GitHub Sources',
        'Live TV Sports',
        'Stream Detector',
      ]) {
        await tester.scrollUntilVisible(
          find.text(label),
          140,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.text(label), findsOneWidget);
      }
      await tester.scrollUntilVisible(
        find.text('Active Viewers'),
        140,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Active Viewers'), findsOneWidget);
      expect(find.text('Connect Telegram Bots'), findsNothing);
      expect(find.text('EPG mismatch reports'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Connected channels'),
        -140,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('Connected channels'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Connected channels'));
      await tester.pumpAndSettle();
      expect(find.byType(ConnectedChannelsPage), findsOneWidget);
      expect(find.text('Source catalogues'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Channel Health'), findsNothing);
      // Tools should only rearrange navigation, not invoke any network sync.
      expect(requests, 0);
      expect(find.byType(HighlightsPage), findsNothing);
      await tester.tap(find.text('Sources').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Highlights'), 180,
          scrollable: find.byType(Scrollable).first);
      await tester.ensureVisible(find.text('Highlights'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Highlights').last);
      await tester.pumpAndSettle();
      expect(find.byType(HighlightsPage), findsOneWidget);
      expect(find.text('Search teams or highlights'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Controls').last);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Pick Big Matches'), -160,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('Pick Big Matches'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
        () => MockClient((_) async {
              requests++;
              return http.Response('{}', 200);
            }));
  });

  test(
      'Service reachability is not reported as a Google Drive connection; reports omit playback credentials',
      () async {
    final methods = <String>[];
    final service = DiagnosticsService(client: MockClient((request) async {
      methods.add(request.method);
      expect(request.headers.containsKey('cache-control'), isFalse);
      if (request.url.host == 'raw.githubusercontent.com') {
        expect(request.url.queryParameters.containsKey('_check'), isTrue);
      }
      final path = request.url.path;
      if (path == '/service-health') {
        return http.Response('''{"results":[
          {"service":"viewer-web","http":200,"reachable":true},
          {"service":"admin-web","http":200,"reachable":true},
          {"service":"google-drive","http":401,"reachable":true},
          {"service":"posthog","http":405,"reachable":true}
        ]}''', 200);
      }
      if (path.endsWith('/streams')) {
        return http.Response(
            '{"streams":[{"stream_url":"https://private.invalid/p/secret-playback-token","drm_key":"fixture-secret-key"}]}',
            200);
      }
      if (path.endsWith('/health')) return http.Response('{"ok":true}', 200);
      if (path == '/matches') {
        return http.Response('[{"id":"fixture-match","stream_count":1}]', 200);
      }
      return http.Response('[]', 200);
    }));
    addTearDown(service.close);
    final results = await service.run(onResult: (_) {});
    expect(results.singleWhere((r) => r.id == 'google-drive').status,
        CheckStatus.notConfigured);
    expect(results.singleWhere((r) => r.id == 'supabase').status,
        CheckStatus.failed); // No session must never look like Admin access.
    expect(results.singleWhere((r) => r.id == 'viewer-feed').status,
        CheckStatus.ok);
    final report = results.map((r) => r.toJson()).toString();
    expect(report.contains('secret-playback-token'), isFalse);
    expect(report.contains('fixture-secret-key'), isFalse);
    expect(methods.every((method) => method == 'GET'), isTrue);
  });
}
