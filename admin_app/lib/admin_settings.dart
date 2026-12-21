import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Admin-only display settings, persisted locally (no network cost).
class AdminSettings {
  AdminSettings._();
  static final AdminSettings instance = AdminSettings._();

  static const _fontKey = 'admin_font_scale';
  static const fontChoices = <(String, double)>[
    ('Small', 0.92),
    ('Medium', 1.0),
    ('Large', 1.08),
    ('Extra large', 1.16),
  ];

  final ValueNotifier<double> fontScale = ValueNotifier<double>(1.0);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getDouble(_fontKey);
    if (saved != null) fontScale.value = saved.clamp(0.85, 1.25);
  }

  Future<void> setFontScale(double value) async {
    fontScale.value = value.clamp(0.85, 1.25);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_fontKey, fontScale.value);
  }
}
