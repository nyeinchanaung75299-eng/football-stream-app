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

  // A2-34: writes are serialised so rapid chip taps cannot persist
  // out of order; each setter returns whether the write landed.
  Future<bool> _writeChain = Future<bool>.value(true);
  Future<bool> _persist(Future<void> Function(SharedPreferences) write) {
    final next = _writeChain.then((_) async {
      try {
        await write(await SharedPreferences.getInstance());
        return true;
      } catch (error, stack) {
        logCaughtError('admin settings save', error, stack);
        return false;
      }
    });
    _writeChain = next;
    return next;
  }

  Future<void> load() async {
    // A-14: a wrong-typed stored value throws on read; that must set
    // loadFailed too, not escape to main with no banner.
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_fontKey);
      if (saved != null) fontScale.value = saved.clamp(0.85, 1.25);
      compact.value = prefs.getBool(_compactKey) ?? true;
      detectorFilter.value =
          _valid(prefs.getString(_detectorKey), detectorChoices, 'all');
      copyFormat.value =
          _valid(prefs.getString(_copyKey), copyChoices, 'url');
      timeZone.value = _valid(prefs.getString(_zoneKey), zoneChoices, 'mmt');
      loadFailed.value = false;
    } catch (error, stack) {
      logCaughtError('admin settings load', error, stack);
      loadFailed.value = true;
    }
  }

  Future<bool> setFontScale(double value) {
    fontScale.value = value.clamp(0.85, 1.25);
    final v = fontScale.value;
    return _persist((prefs) => prefs.setDouble(_fontKey, v));
  }

  Future<bool> setCompact(bool value) {
    compact.value = value;
    return _persist((prefs) => prefs.setBool(_compactKey, value));
  }

  Future<bool> setDetectorFilter(String value) {
    detectorFilter.value = _valid(value, detectorChoices, 'all');
    final v = detectorFilter.value;
    return _persist((prefs) => prefs.setString(_detectorKey, v));
  }

  Future<bool> setCopyFormat(String value) {
    copyFormat.value = _valid(value, copyChoices, 'url');
    final v = copyFormat.value;
    return _persist((prefs) => prefs.setString(_copyKey, v));
  }

  Future<bool> setTimeZone(String value) {
    timeZone.value = _valid(value, zoneChoices, 'mmt');
    final v = timeZone.value;
    return _persist((prefs) => prefs.setString(_zoneKey, v));
  }

  /// Restore every setting above to its default and persist that.
  /// Theme/analytics are separate stores and are not touched.
  Future<bool> resetToDefaults() {
    fontScale.value = 1.0;
    compact.value = true;
    detectorFilter.value = 'all';
    copyFormat.value = 'url';
    timeZone.value = 'mmt';
    return _persist((prefs) async {
      for (final key in [
        _fontKey,
        _compactKey,
        _detectorKey,
        _copyKey,
        _zoneKey
      ]) {
        await prefs.remove(key);
      }
    });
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
