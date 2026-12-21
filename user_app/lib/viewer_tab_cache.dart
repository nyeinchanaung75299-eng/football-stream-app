import 'dart:async';

/// In-memory public Viewer tab cache. Stores successful responses (including
/// authoritative empty lists) and preserves per-tab UI state across the
/// existing pushReplacement navigation. No stream credentials are persisted.
class ViewerSourceUiState {
  const ViewerSourceUiState({
    this.query = '',
    this.league,
    this.todayOnly = false,
    this.scrollOffset = 0,
  });

  final String query;
  final String? league;
  final bool todayOnly;
  final double scrollOffset;
}

class ViewerChannelsUiState {
  const ViewerChannelsUiState({
    this.search = '',
    this.group = 'All',
    this.matchId,
    this.libraryFilter = 'all',
    this.scrollOffset = 0,
  });

  final String search;
  final String group;
  final String? matchId;
  final String libraryFilter;
  final double scrollOffset;
}

class _TabResult {
  const _TabResult(this.rows, this.fetchedAt);
  final List<Map<String, dynamic>> rows;
  final DateTime fetchedAt;
}

class ViewerTabCache {
  ViewerTabCache._();

  // Source schedules change regularly; keep successful tab results for a short
  // window, without forcing a spinner when an older list needs revalidation.
  static const sourceTtl = Duration(minutes: 5);
  // Channel catalogue changes less often than live programmes/EPG. Keep EPG
  // in its independent, shorter-lived cache.
  static const channelTtl = Duration(minutes: 10);

  static final Map<String, _TabResult> _sources = {};
  static final Map<String, Future<List<Map<String, dynamic>>>> _sourceInFlight = {};
  static final Map<String, Future<List<Map<String, dynamic>>>> _sourceForceQueued = {};
  static final Map<String, ViewerSourceUiState> _sourceUi = {};

  static _TabResult? _channels;
  static Future<List<Map<String, dynamic>>>? _channelsInFlight;
  static Future<List<Map<String, dynamic>>>? _channelsForceQueued;
  static ViewerChannelsUiState channelUi = const ViewerChannelsUiState();
  static DateTime? _groupFetchedAt;
  static Map<String, int> _channelGroups = const {};
  static DateTime? _matchesFetchedAt;
  static List<Map<String, dynamic>> _channelMatches = const [];

  static Map<String, int> get channelGroups => _channelGroups;
  static List<Map<String, dynamic>> get channelMatches => _channelMatches;
  static bool _fresh(DateTime? at, Duration ttl, {DateTime? now}) {
    if (at == null) return false;
    final age = (now ?? DateTime.now()).difference(at);
    // V32: a future timestamp is never fresh.
    return !age.isNegative && age < ttl;
  }

  static bool get channelGroupsFresh => _fresh(_groupFetchedAt, channelTtl);
  static bool get channelMatchesFresh =>
      _fresh(_matchesFetchedAt, sourceTtl);
  static void rememberChannelGroups(Map<String, int> groups) {
    _channelGroups = groups;
    _groupFetchedAt = DateTime.now();
  }
  static void rememberChannelMatches(List<Map<String, dynamic>> matches) {
    _channelMatches = matches;
    _matchesFetchedAt = DateTime.now();
  }

  // V12: Home feed rows shared so Channels does not re-fetch /matches.
  static _TabResult? _homeMatches;
  static void rememberHomeMatches(List<Map<String, dynamic>> rows) {
    _homeMatches = _TabResult(rows, DateTime.now());
  }

  static List<Map<String, dynamic>>? get freshHomeMatches {
    final entry = _homeMatches;
    if (entry == null ||
        DateTime.now().difference(entry.fetchedAt) >= sourceTtl) {
      return null;
    }
    return entry.rows;
  }

  static List<Map<String, dynamic>>? sourceRows(String source) =>
      _sources[source]?.rows;

  /// Seed only after a verified, recent on-device snapshot has been loaded.
  /// Mark restored rows stale so the app still checks the authoritative API;
  /// meanwhile revisits can paint immediately even on a poor connection.
  static void seedStaleSourceIfMissing(
    String source,
    List<Map<String, dynamic>> rows,
  ) {
    if (_sources.containsKey(source)) return;
    _sources[source] = _TabResult(
      rows,
      DateTime.now().subtract(sourceTtl + const Duration(seconds: 1)),
    );
  }

  static bool sourceFresh(String source, {DateTime? now}) {
    final entry = _sources[source];
    if (entry == null) return false;
    // V3-20: live scores go stale fast; 60s TTL when any row is live.
    final hasLive = entry.rows.any((row) => row['is_live'] == true);
    return _fresh(entry.fetchedAt,
        hasLive ? const Duration(seconds: 60) : sourceTtl,
        now: now);
  }

  static ViewerSourceUiState sourceUi(String source) =>
      _sourceUi[source] ?? const ViewerSourceUiState();

  static void saveSourceUi(String source, ViewerSourceUiState ui) =>
      _sourceUi[source] = ui;

  /// A refresh in flight is shared, including when the user changes tabs and
  /// returns quickly. A successful [] replaces previous rows; failures do not.
  static Future<List<Map<String, dynamic>>> loadSource(
    String source,
    Future<List<Map<String, dynamic>>> Function() fetch, {
    bool force = false,
  }) {
    final previous = _sources[source];
    if (!force && sourceFresh(source) && previous != null) {
      return Future.value(previous.rows);
    }
    final pending = _sourceInFlight[source];
    if (pending != null) {
      // V24: a forced (manual) refresh queues a fresh fetch after the
      // pending silent one instead of silently coalescing into it.
      if (!force) return pending;
      // V3-20: cap the forced-refresh queue at one per source.
      return _sourceForceQueued[source] ??= pending.then(
        (_) {
          _sourceForceQueued.remove(source);
          return loadSource(source, fetch, force: true);
        },
        onError: (Object _, StackTrace __) {
          _sourceForceQueued.remove(source);
          return loadSource(source, fetch, force: true);
        },
      );
    }
    final operation = Future<List<Map<String, dynamic>>>.sync(() async {
      final next = await fetch();
      _sources[source] = _TabResult(next, DateTime.now());
      return next;
    });
    _sourceInFlight[source] = operation;
    unawaited(operation.then<void>((_) {
      if (identical(_sourceInFlight[source], operation)) {
        _sourceInFlight.remove(source);
      }
    }, onError: (Object _, StackTrace __) {
      if (identical(_sourceInFlight[source], operation)) {
        _sourceInFlight.remove(source);
      }
    }));
    return operation;
  }

  static List<Map<String, dynamic>>? get channelRows => _channels?.rows;

  /// Preserve a last-known public channel catalogue across Safari reloads,
  /// but never prevent the current server from authoritatively replacing it.
  static void seedStaleChannelsIfMissing(List<Map<String, dynamic>> rows) {
    if (_channels != null) return;
    _channels = _TabResult(rows, DateTime.now().subtract(channelTtl + const Duration(seconds: 1)));
  }

  static bool channelsFresh({DateTime? now}) =>
      _fresh(_channels?.fetchedAt, channelTtl, now: now);

  static Future<List<Map<String, dynamic>>> loadChannels(
    Future<List<Map<String, dynamic>>> Function() fetch, {
    bool force = false,
  }) {
    if (!force && channelsFresh() && _channels != null) {
      return Future.value(_channels!.rows);
    }
    final pending = _channelsInFlight;
    if (pending != null) {
      if (!force) return pending;
      return _channelsForceQueued ??= pending.then(
        (_) {
          _channelsForceQueued = null;
          return loadChannels(fetch, force: true);
        },
        onError: (Object _, StackTrace __) {
          _channelsForceQueued = null;
          return loadChannels(fetch, force: true);
        },
      );
    }
    final operation = Future<List<Map<String, dynamic>>>.sync(() async {
      final next = await fetch();
      _channels = _TabResult(next, DateTime.now());
      return next;
    });
    _channelsInFlight = operation;
    unawaited(operation.then<void>((_) {
      if (identical(_channelsInFlight, operation)) _channelsInFlight = null;
    }, onError: (Object _, StackTrace __) {
      if (identical(_channelsInFlight, operation)) _channelsInFlight = null;
    }));
    return operation;
  }

  /// Test isolation only: HTTP mock fixtures from one test must not be
  /// incorrectly treated as cached responses in a later widget test.
  /// Production never calls this during tab navigation.
  static void clearForTesting() {
    _sources.clear();
    _sourceInFlight.clear();
    _sourceUi.clear();
    _channels = null;
    _channelsInFlight = null;
    channelUi = const ViewerChannelsUiState();
    _channelGroups = const {};
    _groupFetchedAt = null;
    _channelMatches = const [];
    _matchesFetchedAt = null;
    _homeMatches = null; // V3-52
    _sourceForceQueued.clear();
    _channelsForceQueued = null;
  }

}
