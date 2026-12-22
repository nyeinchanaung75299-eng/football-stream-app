import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'error_logging.dart';

/// Local-first Viewer preferences (B1/F1-F5). Everything is stored on
/// device only: no server, Vercel, or KV cost. Never stores stream
/// URLs, headers, keys, or tokens — only ids, names, and settings.
class ViewerPreferences extends ChangeNotifier {
  ViewerPreferences._();
  static final ViewerPreferences instance = ViewerPreferences._();

  static const _key = 'viewer_preferences_v1';
  bool _loaded = false;
  Future<void>? _loading;

  // B1#9/F3#60/#61 data, F3#62/#63 low-end, F2#49 spoiler, B1#3 auto line
  bool dataSaver = false;
  bool wifiOnlyHd = false;
  bool meteredWarning = true;
  bool lowEndMode = false;
  bool reducedMotion = false;
  bool spoilerFree = false;
  bool autoBestLine = false;
  // F1#37 background play, F1#45 stats, F3#66 route pill
  bool backgroundPlay = false;
  bool statsForNerds = false;
  bool showRoutePill = true;
  // B1#14 font scale multiplier (1.0 = system)
  double fontScale = 1.0;
  // B1#15 default sleep timer minutes (0 = off)
  int sleepTimerMinutes = 0;
  // F4#73 quiet hours
  bool quietHours = false;
  int quietStartHour = 23;
  int quietEndHour = 7;
  // F5#78 onboarding / F4#74 what's new
  bool onboardingSeen = false;
  String whatsNewSeenVersion = '';
  // B1#2 favorites (lowercase names)
  final Set<String> favoriteTeams = {};
  final Set<String> favoriteLeagues = {};
  // F2#54 search history, B1#6/F1#31 recent + last watched
  final List<String> searchHistory = [];
  final List<Map<String, String>> recentMatches = [];
  Map<String, String>? lastWatched;
  // F1#32 highlight resume seconds, F1#35 channel aspect (fit/fill)
  final Map<String, int> highlightPositions = {};
  final Map<String, String> channelAspect = {};
  // F3#59 estimated session data (MB), reset per app launch in memory
  double sessionDataMb = 0;
  // F5#75 local broken-line report queue (category + ids only)
  final List<Map<String, String>> reportQueue = [];

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        final map = jsonDecode(raw);
        if (map is Map) _apply(Map<String, dynamic>.from(map));
      }
    } catch (error, stack) {
      logCaughtError('viewer preferences load', error, stack);
    }
    _loaded = true;
    notifyListeners();
  }

  void _apply(Map<String, dynamic> m) {
    bool b(String k, bool d) => m[k] is bool ? m[k] as bool : d;
    dataSaver = b('dataSaver', dataSaver);
    wifiOnlyHd = b('wifiOnlyHd', wifiOnlyHd);
    meteredWarning = b('meteredWarning', meteredWarning);
    lowEndMode = b('lowEndMode', lowEndMode);
    reducedMotion = b('reducedMotion', reducedMotion);
    spoilerFree = b('spoilerFree', spoilerFree);
    autoBestLine = b('autoBestLine', autoBestLine);
    backgroundPlay = b('backgroundPlay', backgroundPlay);
    statsForNerds = b('statsForNerds', statsForNerds);
    showRoutePill = b('showRoutePill', showRoutePill);
    quietHours = b('quietHours', quietHours);
    onboardingSeen = b('onboardingSeen', onboardingSeen);
    // V2-1: field-wise type checks — one corrupt field must not abort
    // the whole load (which then overwrote good data with defaults).
    double numField(String k, double d, double lo, double hi) {
      final v = m[k];
      if (v is! num || !v.isFinite) return d;
      return v.toDouble().clamp(lo, hi);
    }
    int intField(String k, int d, int lo, int hi) {
      final v = m[k];
      if (v is! num || !v.isFinite) return d;
      return v.toInt().clamp(lo, hi);
    }
    fontScale = numField('fontScale', 1.0, 0.85, 1.4);
    sleepTimerMinutes = intField('sleepTimerMinutes', 0, 0, 720);
    quietStartHour = intField('quietStartHour', 23, 0, 23);
    quietEndHour = intField('quietEndHour', 7, 0, 23);
    whatsNewSeenVersion =
        m['whatsNewSeenVersion'] is String ? m['whatsNewSeenVersion'] as String : '';
    List<String> strings(String k) => [
      if (m[k] is List)
        for (final v in m[k] as List)
          if (v is String && v.trim().isNotEmpty) v,
    ];
    List<dynamic> listField(String k) => m[k] is List ? m[k] as List : const [];
    favoriteTeams.addAll(strings('favoriteTeams').take(50));
    favoriteLeagues.addAll(strings('favoriteLeagues').take(30));
    searchHistory.addAll(strings('searchHistory').take(12));
    for (final v in listField('recentMatches').take(20)) {
      if (v is Map) {
        recentMatches.add({
          for (final e in v.entries) e.key.toString(): e.value.toString(),
        });
      }
    }
    final last = m['lastWatched'];
    if (last is Map) {
      lastWatched = {
        for (final e in last.entries) e.key.toString(): e.value.toString(),
      };
    }
    final positions = m['highlightPositions'];
    if (positions is Map) {
      for (final e in positions.entries.take(100)) {
        final seconds = e.value is num ? (e.value as num).toInt() : null;
        if (seconds != null && seconds > 0) {
          highlightPositions[e.key.toString()] = seconds;
        }
      }
    }
    final aspects = m['channelAspect'];
    if (aspects is Map) {
      for (final e in aspects.entries.take(100)) {
        if (e.value == 'fit' || e.value == 'fill' || e.value == 'zoom') {
          channelAspect[e.key.toString()] = e.value.toString();
        }
      }
    }
    for (final v in listField('reportQueue').take(50)) {
      if (v is Map) {
        reportQueue.add({
          for (final e in v.entries) e.key.toString(): e.value.toString(),
        });
      }
    }
  }

  Map<String, dynamic> _toJson() => {
    'dataSaver': dataSaver,
    'wifiOnlyHd': wifiOnlyHd,
    'meteredWarning': meteredWarning,
    'lowEndMode': lowEndMode,
    'reducedMotion': reducedMotion,
    'spoilerFree': spoilerFree,
    'autoBestLine': autoBestLine,
    'backgroundPlay': backgroundPlay,
    'statsForNerds': statsForNerds,
    'showRoutePill': showRoutePill,
    'quietHours': quietHours,
    'onboardingSeen': onboardingSeen,
    'fontScale': fontScale,
    'sleepTimerMinutes': sleepTimerMinutes,
    'quietStartHour': quietStartHour,
    'quietEndHour': quietEndHour,
    'whatsNewSeenVersion': whatsNewSeenVersion,
    'favoriteTeams': favoriteTeams.toList(),
    'favoriteLeagues': favoriteLeagues.toList(),
    'searchHistory': searchHistory,
    'recentMatches': recentMatches,
    'lastWatched': lastWatched,
    'highlightPositions': highlightPositions,
    'channelAspect': channelAspect,
    'reportQueue': reportQueue,
  };

  Future<void> _save() async {
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(_toJson()));
    } catch (error, stack) {
      logCaughtError('viewer preferences save', error, stack);
    }
  }

  /// Generic setter used by the settings sheet.
  Future<void> update(void Function() change) async {
    await load();
    change();
    await _save();
  }

  bool get isLoaded => _loaded;

  bool isFavoriteMatch(Map<String, dynamic> row) {
    final home = (row['home_team'] ?? '').toString().trim().toLowerCase();
    final away = (row['away_team'] ?? '').toString().trim().toLowerCase();
    final league = (row['league'] ?? '').toString().trim().toLowerCase();
    return favoriteTeams.contains(home) ||
        favoriteTeams.contains(away) ||
        favoriteLeagues.contains(league);
  }

  Future<void> toggleFavoriteTeam(String name) => update(() {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return;
    if (!favoriteTeams.remove(key) && favoriteTeams.length < 50) {
      favoriteTeams.add(key);
    }
  });

  Future<void> toggleFavoriteLeague(String name) => update(() {
    final key = name.trim().toLowerCase();
    if (key.isEmpty) return;
    if (!favoriteLeagues.remove(key) && favoriteLeagues.length < 30) {
      favoriteLeagues.add(key);
    }
  });

  Future<void> recordSearch(String query) => update(() {
    final q = query.trim();
    if (q.length < 2) return;
    searchHistory.remove(q);
    searchHistory.insert(0, q);
    if (searchHistory.length > 12) {
      searchHistory.removeRange(12, searchHistory.length);
    }
  });

  Future<void> recordWatched({
    required String title,
    String? matchId,
    String? channelId,
  }) => update(() {
    final entry = {
      'title': title,
      if (matchId != null && matchId.isNotEmpty) 'matchId': matchId,
      if (channelId != null && channelId.isNotEmpty) 'channelId': channelId,
      'at': DateTime.now().toUtc().toIso8601String(),
    };
    lastWatched = entry;
    recentMatches.removeWhere(
      (e) =>
          e['matchId'] == entry['matchId'] &&
          e['channelId'] == entry['channelId'] &&
          entry['matchId'] != null,
    );
    recentMatches.insert(0, entry);
    if (recentMatches.length > 20) {
      recentMatches.removeRange(20, recentMatches.length);
    }
  });

  Future<void> saveHighlightPosition(String id, int seconds) => update(() {
    if (id.isEmpty) return;
    if (seconds < 10) {
      highlightPositions.remove(id);
    } else {
      highlightPositions.remove(id); // V2-2 LRU re-insert
      highlightPositions[id] = seconds;
      while (highlightPositions.length > 100) {
        highlightPositions.remove(highlightPositions.keys.first);
      }
    }
  });

  Future<void> clearHighlightPosition(String id) => update(() {
    highlightPositions.remove(id);
  });

  Future<void> saveChannelAspect(String id, String aspect) => update(() {
    if (id.isEmpty ||
        (aspect != 'fit' && aspect != 'fill' && aspect != 'zoom')) {
      return;
    }
    // V2-2: LRU — re-insert so eviction drops the least recent.
    channelAspect.remove(id);
    channelAspect[id] = aspect;
    while (channelAspect.length > 100) {
      channelAspect.remove(channelAspect.keys.first);
    }
  });

  Future<void> queueReport(Map<String, String> report) => update(() {
    reportQueue.insert(0, report);
    if (reportQueue.length > 50) {
      reportQueue.removeRange(50, reportQueue.length);
    }
  });

  /// Remove one delivered report (matched by category + timestamp).
  Future<void> removeReport(Map<String, String> report) => update(() {
    reportQueue.removeWhere((row) =>
        row['category'] == report['category'] && row['at'] == report['at']);
  });

  void addSessionDataMb(double mb) {
    if (mb <= 0) return;
    sessionDataMb += mb;
    notifyListeners();
  }
}
