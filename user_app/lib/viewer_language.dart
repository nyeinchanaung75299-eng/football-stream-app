import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

String viewerText(BuildContext context, String english, String burmese) =>
    Localizations.localeOf(context).languageCode == 'my' ? burmese : english;

/// Viewer-3: manual language override (System / English / မြန်မာ), persisted.
/// Null locale means follow the device locale.
class ViewerLanguageController extends ChangeNotifier {
  ViewerLanguageController._();
  static final ViewerLanguageController instance =
      ViewerLanguageController._();
  static const _key = 'viewer_language_v1';
  Locale? _locale;
  Locale? get locale => _locale;
  String get choice => _locale?.languageCode ?? 'system';

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_key);
      _locale = switch (saved) {
        'en' => const Locale('en'),
        'my' => const Locale('my', 'MM'),
        _ => null,
      };
      notifyListeners();
    } catch (_) {}
  }

  Future<void> setChoice(String choice) async {
    _locale = switch (choice) {
      'en' => const Locale('en'),
      'my' => const Locale('my', 'MM'),
      _ => null,
    };
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, choice);
    } catch (_) {}
  }
}
