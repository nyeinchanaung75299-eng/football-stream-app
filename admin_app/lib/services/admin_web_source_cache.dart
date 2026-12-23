import 'dart:async';

import 'source_resolution_cache.dart';

/// Session-only, in-memory cache for authenticated Admin source catalogues.
/// Never persists private provider data or stream credentials to browser disk.
class AdminSourceUiState {
  const AdminSourceUiState({
    this.query = '',
    this.dayFilter = 'today',
    this.availableOnly = false,
    this.scrollOffset = 0,
  });

  final String query;
  final String dayFilter;
  final bool availableOnly;
  final double scrollOffset;
}

class _SourceSnapshot {
  _SourceSnapshot(this.rows, this.savedAt);
  final List<Map<String, dynamic>> rows;
  final DateTime savedAt;
}

class AdminWebSourceCache {
  AdminWebSourceCache._();

  static final recentSources = <String>[];
  static String? recentMatchId;
  static void rememberSource(String provider) {
    if (_userId == null) return;
    recentSources.remove(provider);
    recentSources.insert(0, provider);
    if (recentSources.length > 3) recentSources.removeLast();
  }

  static void rememberMatch(String id) {
    if (_userId != null) recentMatchId = id;
  }

  static const ttl = Duration(minutes: 5);
  static String? _userId;
  static int _sessionEpoch = 0;
  // Captured by mounted source widgets to reject post-logout responses and
  // avoid saving old form state into the next account's cache.
  static int get sessionGeneration => _sessionEpoch;
  static final Map<String, _SourceSnapshot> _entries = {};
  static final Map<String, Future<List<Map<String, dynamic>>>> _inFlight = {};
  static final Map<String, AdminSourceUiState> _ui = {};

  static void bindUser(String? userId) {
    if (_userId == userId) return;
    clear();
    _userId = userId;
  }

  /// Settings "Clear cache": drop cached data but keep the signed-in
  /// user bound, so recent-source remembering keeps working.
  static void clearKeepingUser() {
    final userId = _userId;
    clear();
    _userId = userId;
  }

  /// Also invalidates the generation captured by any still-running request.
  static void clear() {
    _sessionEpoch++;
    SourceResolutionCache.clear();
    _entries.clear();
    _inFlight.clear();
    _ui.clear();
    recentSources.clear();
    recentMatchId = null;
    _userId = null;
  }

  static List<Map<String, dynamic>>? rows(String provider) => _userId != null
      ? _entries[provider]
          ?.rows
          .map((row) => Map<String, dynamic>.from(row))
          .toList()
      : null;

  static bool fresh(String provider, {DateTime? at}) {
    if (_userId == null) return false;
    final entry = _entries[provider];
    return entry != null &&
        (at ?? DateTime.now()).difference(entry.savedAt) < ttl;
  }

  static AdminSourceUiState ui(String provider) => _userId != null
      ? _ui[provider] ?? const AdminSourceUiState()
      : const AdminSourceUiState();

  static void saveUi(String provider, AdminSourceUiState value) {
    if (_userId != null) _ui[provider] = value;
  }

  static void invalidate(String provider) {
    _entries.remove(provider);
    _ui.remove(provider);
  }

  /// Successful empty lists supersede older fixtures; errors retain last good.
  /// One provider network call survives opening/closing its widget.
  static Future<List<Map<String, dynamic>>> load(
    String provider,
    Future<List<Map<String, dynamic>>> Function() fetch, {
    bool force = false,
  }) {
    if (_userId == null) return fetch();
    if (!force && fresh(provider)) {
      return Future.value(_entries[provider]!.rows);
    }
    final inFlight = _inFlight[provider];
    // Share an in-flight load even when forced: it is already a fresh
    // network request, and duplicating it only burns provider quota.
    if (inFlight != null) return inFlight;

    final owner = _userId;
    final epoch = _sessionEpoch;
    final operation = Future<List<Map<String, dynamic>>>.sync(() async {
      final result = await fetch();
      if (_userId == owner && _sessionEpoch == epoch) {
        _entries[provider] = _SourceSnapshot(result, DateTime.now());
      }
      return result;
    });
    _inFlight[provider] = operation;
    unawaited(operation.then<void>((_) {
      if (identical(_inFlight[provider], operation)) _inFlight.remove(provider);
    }, onError: (Object _, StackTrace __) {
      if (identical(_inFlight[provider], operation)) _inFlight.remove(provider);
    }));
    return operation;
  }
}
