import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/admin_settings.dart';
import 'package:football_admin/app_theme.dart';
import 'package:football_admin/widgets/admin_settings_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A3-36 screen tests: the full Admin settings screen at phone and wide
// widths, light/dark, and 1.3x text scale. Pixel goldens still need a
// Flutter-generated baseline (no SDK in the authoring environment);
// these assert layout/semantics/overflow, which is what regressed
// before (oversized controls, clipped rows). Generate goldens with
// `flutter test --update-goldens` on a machine with the pinned SDK and
// add matchesGoldenFile here; do not hand-write a baseline.
void main() {
  final settings = AdminSettings.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    settings.loadFailed.value = false;
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    required Size size,
    required ThemeData theme,
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(title: const Text('Admin settings')),
          body: ListView(
            children: [
              AdminSettingsSection(
                onSystemHealth: () {},
                onBackupRestore: () {},
                onNotifications: () {},
                clearCache: () {},
                versionLoader: () async => 'Version 2.5.60 (60)',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  for (final (name, size, theme, scale) in <(String, Size, ThemeData, double)>[
    ('phone light', const Size(360, 640), AppTheme.light(), 1.0),
    ('phone dark large text', const Size(360, 640), AppTheme.dark(), 1.3),
    ('wide light', const Size(1024, 768), AppTheme.light(), 1.0),
  ]) {
    testWidgets('settings screen fits: $name', (tester) async {
      await pumpSettings(tester, size: size, theme: theme, textScale: scale);
      expect(tester.takeException(), isNull);
      for (final label in [
        'Font size',
        'Theme',
        'Compact layout',
        'Detector default filter',
        'Copy format',
        'Kickoff time zone',
        'Reset',
        'Clear cache',
        'System health',
        'Viewer notifications',
        'Backup & restore',
      ]) {
        await tester.scrollUntilVisible(find.text(label).first, 120, scrollable: find.byType(Scrollable).first);
        expect(find.text(label), findsWidgets, reason: label);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('load failure banner shows and retry reloads', (tester) async {
    settings.loadFailed.value = true;
    await pumpSettings(
      tester,
      size: const Size(360, 640),
      theme: AppTheme.light(),
    );
    expect(find.text('Saved settings could not be read'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Retry').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry').first);
    await tester.pumpAndSettle();
    expect(settings.loadFailed.value, isFalse);
    expect(find.text('Saved settings could not be read'), findsNothing);
  });

  testWidgets('reset restores defaults after confirm', (tester) async {
    // runAsync: SharedPreferences channel replies are real async and
    // never land inside the testWidgets fake-async zone.
    await tester.runAsync(() async {
      await settings.setFontScale(1.16);
      await settings.setCompact(false);
      await settings.setDetectorFilter('hls');
      await settings.setCopyFormat('m3u');
      await settings.setTimeZone('utc');
    });
    await pumpSettings(
      tester,
      size: const Size(360, 640),
      theme: AppTheme.light(),
    );
    await tester.ensureVisible(find.text('Reset').first);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Reset').first);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Reset settings?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Reset settings'));
    // Bounded pumps: pumpAndSettle can hang on the confirmation
    // SnackBar/animation in this chunked coverage run.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(settings.fontScale.value, 1.0);
    expect(settings.compact.value, isTrue);
    expect(settings.detectorFilter.value, 'all');
    expect(settings.copyFormat.value, 'url');
    expect(settings.timeZone.value, 'mmt');
    // Persisted-key removal + reload is covered by the plain
    // 'settings persist and reload' test; the serialised write chain
    // cannot land inside this fake-async widget zone.
  });
}
