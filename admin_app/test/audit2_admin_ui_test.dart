import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/app_theme.dart';
import 'package:football_admin/big_match_source_policy.dart';
import 'package:football_admin/connected_channel_providers.dart';
import 'package:football_admin/services/line_share_payload.dart';
import 'package:football_admin/services/match_paging.dart';
import 'package:football_admin/services/myanmar_time.dart';
import 'package:football_admin/theme_controller.dart';
import 'package:football_admin/widgets/admin_feedback.dart';
import 'package:football_admin/widgets/channel_search_field.dart';
import 'package:football_admin/widgets/playback_key_field.dart';
import 'package:football_admin/widgets/theme_mode_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('A-60 compact theme density', () {
    final theme = AppTheme.light();
    expect(theme.visualDensity, VisualDensity.compact);
    expect(theme.filledButtonTheme.style?.minimumSize?.resolve({})?.height,
        46);
    // A-60: no bundled Roboto declaration; Myanmar fallback chain only.
    expect(theme.textTheme.bodyMedium?.fontFamilyFallback,
        contains('Noto Sans Myanmar'));
  });

  test('A-89/A-90/A-93 helpers', () {
    expect(myanmarLabel(DateTime.utc(2026, 12, 21, 13)),
        '21 Dec, 7:30 PM MMT');
    expect(connectedChannelProviderName(999), 'Unknown provider');
    expect(visibleConnectedChannelProviders.containsKey(12), isFalse);
    expect(connectedChannelProviderName(12), 'DudeTV');
    expect(bigMatchProvidersFrom(null), pickBigMatchProviders);
    expect(bigMatchProvidersFrom({'new': 'New Provider'}),
        {'new': 'New Provider'});
    expect(bigMatchProvidersFrom({'': ''}), pickBigMatchProviders);
  });

  test('A-75 match paging finished detection', () {
    expect(adminMatchIsFinished({'is_finished': true}), isTrue);
    expect(adminMatchIsFinished({'status_short': 'ft'}), isTrue);
    expect(adminMatchIsFinished({'status_short': 'NS'}), isFalse);
  });

  test('A-84 share payload filtering', () {
    final payload = LineSharePayload('Match', [
      {
        'label': 'Line',
        'stream_url': 'https://cdn.example/a.m3u8',
        'referer': 'https://example.com/',
        'key_id': 'id',
        'key_data': 'secret',
      }
    ]);
    expect(payload.hasKeys, isTrue);
    final filtered = payload.filtered(includeKeys: false);
    expect(filtered.text, isNot(contains('secret')));
    expect(filtered.text, contains('Referer'));
    expect(payload.filtered(includeHeaders: false).text,
        isNot(contains('Referer')));
  });

  testWidgets('A-64 pagination clamps page beyond last', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: AdminPagination(
          page: 9,
          pageSize: 25,
          total: 30,
          shown: 5,
          onPage: _noop,
          onPageSize: _noop,
        ),
      ),
    ));
    expect(find.textContaining('26–30 of 30'), findsOneWidget);
    expect(find.textContaining('Page 2/2'), findsOneWidget);
  });

  testWidgets('A-80 theme button + controller round-trip', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppThemeController.instance.setMode(ThemeMode.dark);
    expect(AppThemeController.instance.mode, ThemeMode.dark);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: ThemeModeButton())));
    expect(find.byTooltip('Theme'), findsOneWidget);
    await AppThemeController.instance.setMode(ThemeMode.system);
  });

  testWidgets('A-83 search clear and key reveal/re-hide toggle',
      (tester) async {
    final search = TextEditingController(text: 'abc');
    final key = TextEditingController(text: 'secret');
    var changed = '';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          ChannelSearchField(
              controller: search, onChanged: (v) => changed = v),
          PlaybackKeyField(controller: key, label: 'Key data'),
        ]),
      ),
    ));
    await tester.tap(find.byTooltip('Clear search'));
    expect(search.text, isEmpty);
    expect(changed, '');
    TextField field() => tester.widget(find.byType(TextField).last);
    expect(field().obscureText, isTrue);
    await tester.tap(find.byTooltip('Show Key data'));
    await tester.pump();
    expect(field().obscureText, isFalse);
    await tester.tap(find.byTooltip('Hide Key data'));
    await tester.pump();
    expect(field().obscureText, isTrue);
  });
}

void _noop(int _) {}
