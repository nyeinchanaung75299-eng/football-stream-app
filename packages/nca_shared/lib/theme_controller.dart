import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'error_logging.dart';

/// Shared Admin/Viewer theme controller (Q3-20): one copy in
/// nca_shared instead of diverged per-app files. Merges the Admin
/// load-failure surfacing with the Viewer serialised persist chain.
class AppThemeController extends ChangeNotifier {
  AppThemeController._();

  static final AppThemeController instance = AppThemeController._();

  static const _storageKey = 'theme_mode';
  ThemeMode _mode = ThemeMode.system;
  int _modeVersion = 0;
  Future<void> _persistChain = Future<void>.value();

  ThemeMode get mode => _mode;

  /// Set when the saved theme could not be read; surfaced once in UI.
  bool loadFailed = false;

  Future<void> load() async {
    final version = _modeVersion;
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (error, stack) {
      logCaughtError('theme load', error, stack);
      loadFailed = true;
      notifyListeners();
      return;
    }
    if (version != _modeVersion) return;
    final saved = prefs.getString(_storageKey);
    _mode = switch (saved) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    notifyListeners();
  }

  Future<void> setMode(ThemeMode mode) async {
    _modeVersion += 1;
    if (_mode != mode) {
      _mode = mode;
      notifyListeners();
    }

    // Serialise writes so rapid changes cannot persist out of order;
    // a superseded write is skipped entirely.
    final version = _modeVersion;
    _persistChain = _persistChain
        .catchError((Object e, StackTrace s) =>
            logCaughtError('theme persist', e, s))
        .then((_) async {
      if (version != _modeVersion) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey,
        switch (mode) {
          ThemeMode.light => 'light',
          ThemeMode.dark => 'dark',
          ThemeMode.system => 'system',
        },
      );
    });
    await _persistChain;
  }
}
