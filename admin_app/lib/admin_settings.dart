import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/error_logging.dart';

/// Admin-only display settings, persisted locally (no network cost).
///
/// Every setting here is wired to real behaviour:
/// - [fontScale] multiplies the middle-ground text scale in `main.dart`.
/// - [compact] switches theme density / nav height / card padding.
/// - [detectorFilter] is the Stream Detector's starting type filter.
/// - [copyFormat] is what the detector's one-tap Copy button copies.
/// - [timeZone] controls displayed kickoff times (Edit Live list,
///   match cards, destination picker). Editing forms stay in Myanmar
///   time so saved kickoffs never shift meaning.
class AdminSettings {
  AdminSettings._();
  static final AdminSettings instance = AdminSettings._();

  static const _fontKey = 'admin_font_scale';
  static const _compactKey = 'admin_compact_layout';
  static const _detectorKey = 'admin_detector_default_filter';
  static const _copyKey = 'admin_copy_format';
  static const _zoneKey = 'admin_time_zone';

  static const fontChoices = <(String, double)>[
    ('Small', 0.92),
    ('Medium', 1.0),
    ('Large', 1.08),
    ('Extra large', 1.16),
  ];

  /// (label, value) choices shown as single-row chips in Settings.
  static const detectorChoices = <(String, String)>[
    ('All', 'all'),
    ('DASH first', 'dash'),
    ('HLS', 'hls'),
  ];
  static const copyChoices = <(String, String)>[
    ('URL only', 'url'),
    ('App', 'app'),
    ('Telegram', 'telegram'),
    ('M3U', 'm3u'),
  ];
  static const zoneChoices = <(String, String)>[
    ('Myanmar', 'mmt'),
    ('Device', 'device'),
    ('UTC', 'utc'),
  ];

  final ValueNotifier<double> fontScale = ValueNotifier<double>(1.0);
  final ValueNotifier<bool> compact = ValueNotifier<bool>(true);
  final ValueNotifier<String> detectorFilter = ValueNotifier<String>('all');
  final ValueNotifier<String> copyFormat = ValueNotifier<String>('url');
  final ValueNotifier<String> timeZone = ValueNotifier<String>('mmt');

  /// True when saved settings could not be read; Settings shows a
  /// banner instead of silently running on defaults.
  final ValueNotifier<bool> loadFailed = ValueNotifier<bool>(false);

  static String _valid(String? value, List<(String, String)> choices,
      String fallback) {
    for (final (_, v) in choices) {
      if (v == value) return v;
    }
    return fallback;
  }

  Future<void> load() async {
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (error, stack) {
      logCaughtError('admin settings load', error, stack);
      loadFailed.value = true;
      return;
    }
    loadFailed.value = false;
    final saved = prefs.getDouble(_fontKey);
    if (saved != null) fontScale.value = saved.clamp(0.85, 1.25);
    compact.value = prefs.getBool(_compactKey) ?? true;
    detectorFilter.value =
        _valid(prefs.getString(_detectorKey), detectorChoices, 'all');
    copyFormat.value = _valid(prefs.getString(_copyKey), copyChoices, 'url');
    timeZone.value = _valid(prefs.getString(_zoneKey), zoneChoices, 'mmt');
  }

  Future<void> setFontScale(double value) async {
    fontScale.value = value.clamp(0.85, 1.25);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_fontKey, fontScale.value);
  }

  Future<void> setCompact(bool value) async {
    compact.value = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_compactKey, value);
  }

  Future<void> setDetectorFilter(String value) async {
    detectorFilter.value = _valid(value, detectorChoices, 'all');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_detectorKey, detectorFilter.value);
  }

  Future<void> setCopyFormat(String value) async {
    copyFormat.value = _valid(value, copyChoices, 'url');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_copyKey, copyFormat.value);
  }

  Future<void> setTimeZone(String value) async {
    timeZone.value = _valid(value, zoneChoices, 'mmt');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_zoneKey, timeZone.value);
  }

  /// Restore every setting above to its default and persist that.
  /// Theme/analytics are separate stores and are not touched.
  Future<void> resetToDefaults() async {
    fontScale.value = 1.0;
    compact.value = true;
    detectorFilter.value = 'all';
    copyFormat.value = 'url';
    timeZone.value = 'mmt';
    final prefs = await SharedPreferences.getInstance();
    for (final key in [_fontKey, _compactKey, _detectorKey, _copyKey, _zoneKey]) {
      await prefs.remove(key);
    }
  }

  /// Wall-clock fields for [instant] in [zone], ready for DateFormat.
  /// Myanmar is UTC+06:30 year-round (no DST).
  static DateTime displayTimeFor(String zone, DateTime instant) =>
      switch (zone) {
        'utc' => instant.toUtc(),
        'device' => instant.toLocal(),
        _ => instant.toUtc().add(const Duration(hours: 6, minutes: 30)),
      };

  /// Suffix shown after a displayed time; device time needs none.
  static String zoneSuffixFor(String zone) => switch (zone) {
        'utc' => ' UTC',
        'device' => '',
        _ => ' MMT',
      };

  DateTime displayTime(DateTime instant) =>
      displayTimeFor(timeZone.value, instant);
  String get zoneSuffix => zoneSuffixFor(timeZone.value);
}
