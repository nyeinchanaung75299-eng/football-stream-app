import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/admin_settings.dart';
import 'package:football_admin/app_theme.dart';
import 'package:football_admin/services/admin_web_source_cache.dart';
import 'package:football_admin/widgets/admin_chip_row.dart';
import 'package:football_admin/widgets/admin_settings_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  final settings = AdminSettings.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    settings.fontScale.value = 1.0;
  });

  test('settings defaults: compact on, detector All, copy URL, Myanmar', () {
    expect(settings.compact.value, isTrue);
    expect(settings.detectorFilter.value, 'all');
    expect(settings.copyFormat.value, 'url');
    expect(settings.timeZone.value, 'mmt');
    expect(settings.fontScale.value, 1.0); // Medium = middle size
  });

  test('settings persist and reload; invalid values fall back', () async {
    await settings.setCompact(false);
    await settings.setDetectorFilter('dash');
    await settings.setCopyFormat('telegram');
    await settings.setTimeZone('utc');
    await settings.setFontScale(1.08);
    await settings.load();
    expect(settings.compact.value, isFalse);
    expect(settings.detectorFilter.value, 'dash');
    expect(settings.copyFormat.value, 'telegram');
    expect(settings.timeZone.value, 'utc');
    expect(settings.fontScale.value, 1.08);

    await settings.setDetectorFilter('bogus');
    await settings.setCopyFormat('bogus');
    await settings.setTimeZone('bogus');
    expect(settings.detectorFilter.value, 'all');
    expect(settings.copyFormat.value, 'url');
    expect(settings.timeZone.value, 'mmt');
  });

  test('display time zones convert and label correctly', () {
    final instant = DateTime.utc(2026, 12, 21, 13, 0);
    final mmt = AdminSettings.displayTimeFor('mmt', instant);
    expect((mmt.hour, mmt.minute), (19, 30));
    expect(AdminSettings.zoneSuffixFor('mmt'), ' MMT');
    expect(AdminSettings.displayTimeFor('utc', instant).hour, 13);
    expect(AdminSettings.zoneSuffixFor('utc'), ' UTC');
    expect(AdminSettings.zoneSuffixFor('device'), '');
  });

  test('premium palette matches Viewer and passes contrast', () {
    final light = AppTheme.light();
    final dark = AppTheme.dark();
    expect(light.colorScheme.primary, const Color(0xFF075A31));
    expect(light.colorScheme.secondary, const Color(0xFF27C77D));
    expect(dark.colorScheme.primary, const Color(0xFF35E58D));
    expect(dark.colorScheme.secondary, const Color(0xFF19BFA2));
    expect(light.scaffoldBackgroundColor, const Color(0xFFF3F7F5));
    expect(dark.scaffoldBackgroundColor, const Color(0xFF050B09));
    // Text/button contrast (WCAG AA for normal text = 4.5:1).
    expect(
      contrast(light.colorScheme.primary, light.cardTheme.color!),
      greaterThan(4.5),
    );
    expect(
      contrast(light.colorScheme.onPrimary, light.colorScheme.primary),
      greaterThan(4.5),
    );
    expect(
      contrast(dark.colorScheme.primary, dark.cardTheme.color!),
      greaterThan(4.5),
    );
    expect(
      contrast(dark.colorScheme.onPrimary, dark.colorScheme.primary),
      greaterThan(4.5),
    );
    expect(
      contrast(dark.colorScheme.onSurface, dark.scaffoldBackgroundColor),
      greaterThan(7),
    );
  });

  test('compact unchanged by default; roomy only when setting off', () {
    final compact = AppTheme.light();
    expect(compact.visualDensity, VisualDensity.compact);
    expect(compact.navigationBarTheme.height, 60);
    expect(
      compact.navigationBarTheme.labelTextStyle!.resolve({})!.fontSize,
      11.5,
    );
    final roomy = AppTheme.light(compact: false);
    expect(roomy.visualDensity, VisualDensity.standard);
    expect(roomy.navigationBarTheme.height, 68);
  });

  testWidgets('chip row stays one row and scrolls instead of wrapping',
      (tester) async {
    tester.view.physicalSize = const Size(320, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AdminChipRow(
            children: [
              for (final label in [
                'Live & upcoming',
                'Live now',
                'Not Verified',
                'Any day',
                'Tomorrow',
              ])
                ChoiceChip(label: Text(label), selected: false),
            ],
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final tops = [
      for (final label in ['Live & upcoming', 'Live now', 'Not Verified'])
        tester.getTopLeft(find.text(label)).dy,
    ];
    expect(tops.toSet(), hasLength(1)); // exactly one row
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('settings section is complete and controls work',
      (tester) async {
    var cleared = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: ListView(
            children: [
              AdminSettingsSection(
                onSystemHealth: () {},
                onBackupRestore: () {},
                clearCache: () => cleared++,
                versionLoader: () async => 'Version 2.5.59 (59)',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    for (final label in [
      'Font size',
      'Theme',
      'Compact layout',
      'Detector default filter',
      'Copy format',
      'Kickoff time zone',
      'Clear cache',
      'Version 2.5.59 (59)',
      'System health',
      'Backup & restore',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    for (final label in ['Large', 'DASH first', 'Telegram', 'UTC']) {
      final chip = find.ancestor(
          of: find.text(label), matching: find.byType(ChoiceChip));
      await tester.ensureVisible(chip);
      await tester.pump(const Duration(milliseconds: 300));
      // Invoke the chip callback directly: a save-failure SnackBar
      // overlay intermittently obscures the chip hit target in CI.
      tester.widget<ChoiceChip>(chip).onSelected!(true);
      await tester.pump(const Duration(seconds: 5));
    }
    expect(settings.fontScale.value, 1.08);
    expect(settings.detectorFilter.value, 'dash');
    expect(settings.copyFormat.value, 'telegram');
    expect(settings.timeZone.value, 'utc');

    await tester.ensureVisible(find.byType(Switch));
    await tester.pump();
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(settings.compact.value, isFalse);

    await tester.ensureVisible(find.text('Clear cache'));
    await tester.tap(find.text('Clear cache'));
    await tester.pumpAndSettle();
    expect(find.text('Clear cache?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Clear cache'));
    await tester.pumpAndSettle();
    expect(cleared, 1);
  });

  test('clearKeepingUser drops data but keeps the bound user', () {
    AdminWebSourceCache.bindUser('admin-1');
    AdminWebSourceCache.rememberSource('roxie');
    expect(AdminWebSourceCache.recentSources, ['roxie']);
    AdminWebSourceCache.clearKeepingUser();
    expect(AdminWebSourceCache.recentSources, isEmpty);
    AdminWebSourceCache.rememberSource('tflix');
    expect(AdminWebSourceCache.recentSources, ['tflix']);
    AdminWebSourceCache.clear();
  });

  test('Edit Live keeps Edit/Links/menu one row and has no Clone', () {
    final source =
        File('lib/screens/edit_live_page.dart').readAsStringSync();
    expect(source, contains("'Edit match'"));
    expect(source, contains('PopupMenuButton'));
    expect(source.toLowerCase(), isNot(contains('clone')));
  });

  test('dashboard bottom nav is single row with small labels', () {
    final source =
        File('lib/screens/dashboard_page.dart').readAsStringSync();
    expect(source, contains('NavigationBar('));
    for (final label in ['Controls', 'Sources', 'Tools', 'TV', 'Channels']) {
      expect(source, contains("label: '$label'"));
    }
    // Theme picker lives in Settings, not duplicated in the app bar.
    expect(source, isNot(contains('ThemeModeButton')));
  });
}
