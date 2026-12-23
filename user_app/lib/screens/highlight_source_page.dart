import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../error_logging.dart';
import '../playback_routes.dart';
import '../analytics_service.dart';
import '../highlight_source_service.dart';
import '../native_player.dart';
import '../viewer_navigation.dart';
import '../viewer_language.dart';
import '../viewer_helpers.dart';
import '../viewer_preferences.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/hd_metered_guard.dart';
import '../viewer_connectivity.dart';
import '../widgets/premium_match_card.dart';
import '../widgets/source_match_filters.dart';
import 'channels_page.dart';
import 'source_browser_page.dart';

class HighlightsSourcePage extends StatefulWidget {
  const HighlightsSourcePage({
    super.key,
    this.service = const PublicHighlightsService(),
    this.onTabSelected,
    this.active = true,
  });
  final PublicHighlightsService service;
  final bool active;
  final ValueChanged<int>? onTabSelected;
  @override
  State<HighlightsSourcePage> createState() => _HighlightsSourcePageState();
}

class _HighlightsSourcePageState extends State<HighlightsSourcePage> {
  final _scroll = ScrollController();
  final _searchController = TextEditingController();
  final _items = <Map<String, dynamic>>[];
  String _query = '';
  String? _league;
  bool _todayOnly = false;
  bool _loading = false, _hasMore = true;
  // V26: per-card opening state instead of disabling every card.
  String? _openingId;
  bool _pendingReload = false;
  // Filter snapshot the current items were loaded with (V26 double-filter).
  String _appliedQuery = '';
  String? _appliedLeague;
  bool _appliedTodayOnly = false;
  bool _retryMore = false;
  // Viewer-32: true when the server applied search/filter (complete
  // results); false only on the pre-migration local-filter fallback.
  bool _serverFiltered = true;
  final _knownLeagues = <String>{};
  Timer? _filterDebounce;
  Timer? _retryTimer;
  int _autoRetriesUsed = 0;
  int _offset = 0, _epoch = 0;
  String? _error;
  DateTime? _lastLoadedAt;
  bool? _pendingRetryMore; // V-8 retry that fired while inactive
  @override
  void initState() {
    super.initState();
    _scroll.addListener(_nearEnd);
    unawaited(_restoreLastGood());
    _load();
  }

  @override
  void didUpdateWidget(covariant HighlightsSourcePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // V-8: returning to the tab runs a pending retry / stale refresh.
    if (widget.active && !oldWidget.active) {
      final pending = _pendingRetryMore;
      _pendingRetryMore = null;
      if (pending != null) {
        unawaited(_load(more: pending));
      } else if (_error != null ||
          _lastLoadedAt == null ||
          DateTime.now().difference(_lastLoadedAt!) >
              const Duration(minutes: 5)) {
        unawaited(_load());
      }
    }
  }

  @override
  void dispose() {
    _filterDebounce?.cancel();
    _retryTimer?.cancel();
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  int _lastAutoPaginateOffset = -1;

  void _nearEnd() {
    // V9: no auto-pagination while offstage, and never repeatedly for the
    // same offset on a short filtered list (post-frame callback loop).
    if (!widget.active || _offset == _lastAutoPaginateOffset) return;
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 300 &&
        _hasMore &&
        !_loading &&
        _error == null) {
      _lastAutoPaginateOffset = _offset;
      _load(more: true);
    }
  }

  // V7: v2 cache holds metadata only. The v1 cache persisted raw rows
  // including stream lines/keys/headers in plaintext; it is deleted.
  static const _cacheKey = 'viewer_highlights_cache_v2';
  static const _legacyCacheKey = 'viewer_highlights_cache_v1';
  static const _metadataFields = [
    'id', 'title', 'league', 'home_team', 'away_team', 'home_score',
    'away_score', 'kickoff_at', 'is_finished', 'home_logo_url',
    'away_logo_url', 'thumbnail_url',
  ];

  static Map<String, dynamic> _metadataOnly(Map<String, dynamic> row) => {
    for (final field in _metadataFields)
      if (row[field] != null) field: row[field],
  };

  /// Last-good fallback: paint the saved first page during an outage;
  /// the live request still replaces it when it succeeds.
  Future<void> _restoreLastGood() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_legacyCacheKey);
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['rows'] is! List) return;
      final saved = DateTime.tryParse(decoded['saved_at']?.toString() ?? '');
      if (saved == null ||
          saved.toUtc().isAfter(DateTime.now().toUtc()) ||
          DateTime.now().toUtc().difference(saved.toUtc()) >
              const Duration(hours: 12)) {
        return;
      }
      final rows = (decoded['rows'] as List)
          .whereType<Map>()
          .map((row) => _metadataOnly(Map<String, dynamic>.from(row)))
          .take(PublicHighlightsService.pageSize)
          .toList();
      if (!mounted || _items.isNotEmpty || rows.isEmpty) return;
      setState(() {
        _items.addAll(rows);
        // V2-18: restored rows are display-only; server pagination
        // still starts at offset 0 so no page is skipped.
        _offset = 0;
      });
    } catch (error, stack) {
      logCaughtError('highlight source', error, stack);
    }
  }

  String? _lastSavedEncoded;

  Future<void> _saveLastGood(List<Map<String, dynamic>> rows) async {
    try {
      // V32: cap to one page and skip unchanged writes.
      // Metadata only: never persist lines/stream_url/key/header data.
      final capped = rows
          .take(PublicHighlightsService.pageSize)
          .map(_metadataOnly)
          .toList();
      final contentKey = jsonEncode(capped);
      if (contentKey.length > 512 * 1024) return;
      final prefs = await SharedPreferences.getInstance();
      if (contentKey == _lastSavedEncoded) {
        // V-26: refresh saved_at (throttled) for unchanged content.
        final raw = prefs.getString(_cacheKey);
        final decoded = raw == null ? null : jsonDecode(raw);
        final saved = decoded is Map
            ? DateTime.tryParse(decoded['saved_at']?.toString() ?? '')
            : null;
        if (saved == null ||
            DateTime.now().toUtc().difference(saved.toUtc()) >
                const Duration(hours: 1)) {
          await prefs.setString(
            _cacheKey,
            jsonEncode({
              'saved_at': DateTime.now().toUtc().toIso8601String(),
              'rows': capped,
            }),
          );
        }
        return;
      }
      final written = await prefs.setString(
        _cacheKey,
        jsonEncode({
          'saved_at': DateTime.now().toUtc().toIso8601String(),
          'rows': capped,
        }),
      );
      if (written) _lastSavedEncoded = contentKey;
    } catch (error, stack) {
      logCaughtError('highlight source', error, stack);
    }
  }

  void _scheduleAutoRetry({required bool more}) {
    const delays = [Duration(seconds: 10), Duration(seconds: 25), Duration(seconds: 60)];
    if (_autoRetriesUsed >= delays.length) return;
    final delay = delays[_autoRetriesUsed++];
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (!mounted) return;
      if (widget.active) {
        _load(more: more);
      } else {
        _pendingRetryMore = more; // V-8: run on tab return
      }
    });
  }

  Future<void> _load({bool more = false, bool manual = false}) async {
    if (manual) {
      // V3-29: manual load cancels auto-retry and resets its budget.
      _retryTimer?.cancel();
      _autoRetriesUsed = 0;
    }
    if (_loading) {
      // V26: a filter change mid-load is queued, not lost; bumping the
      // epoch discards the stale in-flight result.
      if (!more) {
        _pendingReload = true;
        _epoch++;
      }
      return;
    }
    if (!more) _epoch++;
    final epoch = _epoch, offset = more ? _offset : 0;
    final loadQuery = _query, loadLeague = _league, loadToday = _todayOnly;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.service.search(offset,
          query: loadQuery, league: loadLeague, todayOnly: loadToday);
      final rows = page.rows;
      if (!mounted || epoch != _epoch) return;
      _lastLoadedAt = DateTime.now();
      _autoRetriesUsed = 0;
      _retryTimer?.cancel();
      if (!more && _query.isEmpty && _league == null && !_todayOnly) {
        unawaited(_saveLastGood(rows));
      }
      setState(() {
        _serverFiltered = page.serverFiltered;
        _appliedQuery = loadQuery;
        _appliedLeague = loadLeague;
        _appliedTodayOnly = loadToday;
        if (!more && loadQuery.isEmpty && loadLeague == null && !loadToday) {
          _knownLeagues.clear(); // V3-29: no unbounded accumulation
        }
        _knownLeagues.addAll(
            rows.map((row) => (row['league'] ?? 'Highlights').toString()));
        String rowKey(Map<String, dynamic> row) {
          final id = row['id']?.toString().trim() ?? '';
          // V2-19: null-id rows get a stable fallback key, not 'null'.
          return id.isNotEmpty && id != 'null'
              ? id
              : 'noid:${row['title']}|${row['kickoff_at']}|${row['home_team']}';
        }
        final before = _items.length;
        final map = <String, Map<String, dynamic>>{
          if (more)
            for (final row in _items) rowKey(row): row,
          for (final row in rows) rowKey(row): row,
        };
        _items
          ..clear()
          ..addAll(map.values);
        _offset = offset + rows.length;
        _hasMore = rows.length == PublicHighlightsService.pageSize;
        // V-24: a full page of duplicates (new item pushed list down)
        // advances to the next page instead of stalling pagination.
        if (more && _hasMore && _items.length == before) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && widget.active && !_loading) _load(more: true);
          });
        }
      });
    } catch (error, stack) {
      logCaughtError('highlight_source_page', error, stack);
      if (mounted && epoch == _epoch) {
        setState(() {
          _retryMore = more;
          _error = more ? 'Retry loading more highlights' : 'Retry loading highlights';
        });
        _scheduleAutoRetry(more: more);
      }
    } finally {
      if (mounted) {
        final reload = _pendingReload;
        _pendingReload = false;
        if (epoch == _epoch || reload) {
          setState(() => _loading = false);
        }
        if (reload) {
          unawaited(_load());
        } else if (epoch == _epoch) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _nearEnd();
          });
        }
      }
    }
  }

  // Viewer-32: re-query the server (debounced) instead of only filtering
  // loaded pages.
  void _scheduleFilterReload() {
    _epoch++; // V26: in-flight results for old filters are stale now.
    _filterDebounce?.cancel();
    _filterDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load();
    });
  }

  Future<List<Map>> _refetchLines(Map<String, dynamic> row) async {
    // V3-28: by-id fetch finds highlights beyond the first search page.
    try {
      final found = await widget.service.byId(
        row['id']?.toString() ?? '',
        query: (row['home_team'] ?? row['title'] ?? '').toString().trim(),
      );
      if (found != null) {
        row['lines'] = found['lines'];
        return (found['lines'] as List? ?? []).whereType<Map>().toList();
      }
    } catch (error) {
      debugPrint('[highlights] line refetch failed: $error');
    }
    return const [];
  }

  Future<void> _play(Map<String, dynamic> row) async {
    final rowId = row['id']?.toString() ?? 'opening';
    if (_openingId == rowId) return; // V-24: per-card, not all cards
    final watchTappedAtMs = DateTime.now().millisecondsSinceEpoch;
    setState(() => _openingId = row['id']?.toString() ?? 'opening');
    try {
      var lines = (row['lines'] as List? ?? []).whereType<Map>().toList();
      if (lines.isEmpty) {
        // V7: restored metadata carries no lines; refetch them on play.
        lines = await _refetchLines(row);
      }
      if (lines.isEmpty) throw StateError('No reachable video link');
      if (!mounted) return;
      final playerLines = playbackSources(<Map<String, dynamic>>[
          for (final line in lines)
            {
              'id': line['id'],
              'label': line['label']?.toString(),
              'url': line['stream_url'],
              'streamType': line['stream_type']?.toString(),
              'referer': line['referer'] ?? '',
              'origin': line['origin'] ?? '',
              'userAgent': line['user_agent'] ?? '',
              'keyId': (line['key_id'] ?? '').toString(),
              'keyData': (line['key_data'] ?? '').toString(),
              'hasClearKey': line['has_clearkey'] == true,
              'clearkeyLicenseUrl':
                  (line['clearkey_license_url'] ?? '').toString(),
              'viewerTab': 'hl',
              'resolution': (line['resolution'] ?? '').toString(),
              'healthStatus': (line['health_status'] ?? 'unknown').toString(),
            },
      ], preferResponseRoute: true);
      // V-24: rank before Recommended/auto-best (data-saver aware).
      final ranked = rankLines(playerLines,
          preferLowData: ViewerPreferences.instance.dataSaver ||
              (ViewerPreferences.instance.wifiOnlyHd &&
                  viewerConnectivityCached().metered));
      playerLines
        ..clear()
        ..addAll(ranked);
      unawaited(
        AnalyticsService.capture(
          'viewer lines resolved',
          properties: {
            'viewer_tab': 'hl',
            'line_count': playerLines.length,
            'resolution_ms':
                DateTime.now().millisecondsSinceEpoch - watchTappedAtMs,
          },
        ),
      );
      NativePlayer.prewarm(sources: playerLines);
      int? selected = 0;
      if (playerLines.length > 1 && !ViewerPreferences.instance.autoBestLine) {
        selected = await showModalBottomSheet<int>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => ListView(
            shrinkWrap: true,
            children: [
              for (var i = 0; i < playerLines.length; i++)
                ListTile(
                  minTileHeight: 48,
                  title: Text(
                    // V26: null/'null' labels and a recommended marker.
                    _lineLabel(playerLines[i]['label'], i),
                  ),
                  subtitle: Text(
                    (i == 0 ? 'Recommended • ' : '') +
                        _lineType(playerLines[i]['streamType']),
                  ),
                  trailing: i == 0
                      ? const Icon(Icons.star_rounded, size: 18)
                      : null,
                  onTap: () => Navigator.pop(sheet, i),
                ),
            ],
          ),
        );
      }
      if (!mounted || selected == null) return;
      // F1#32 resume from the saved position when the user agrees.
      var startPositionSeconds = 0;
      final savedPosition = ViewerPreferences
          .instance.highlightPositions[row['id']?.toString()];
      if (savedPosition != null && savedPosition > 10 && mounted) {
        final resume = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(viewerText(dialog, 'Resume highlight?',
                'အနှစ်ချုပ် ဆက်ကြည့်မလား။')),
            content: Text(viewerText(
                dialog,
                'Continue from ${savedPosition ~/ 60}:${(savedPosition % 60).toString().padLeft(2, '0')}?',
                '${savedPosition ~/ 60}:${(savedPosition % 60).toString().padLeft(2, '0')} မှ ဆက်ကြည့်မလား။')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: Text(viewerText(dialog, 'Start over', 'အစမှ'))),
              FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(viewerText(dialog, 'Resume', 'ဆက်ကြည့်မယ်'))),
            ],
          ),
        );
        if (resume == true) {
          startPositionSeconds = savedPosition;
        } else {
          // V-24: start-over clears the saved resume position.
          unawaited(ViewerPreferences.instance
              .clearHighlightPosition(row['id']?.toString() ?? ''));
        }
      }
      if (!mounted) return;
      if (!await confirmHdOnMetered(context,
              resolution: playerLines[selected]['resolution'] ?? playerLines[selected]['label']) ||
          !mounted) {
        return;
      }
      await NativePlayer.open(
        startPositionSeconds: startPositionSeconds,
        context: context,
        title: row['title']?.toString(),
        selectedIndex: selected,
        matchId: row['id']?.toString(),
        watchTappedAtMs: watchTappedAtMs,
        sources: playerLines,
      );
    } catch (error, stack) {
      logCaughtError('highlight_source_page', error, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context,
                'This highlight could not be opened. Refresh and retry.',
                'ဒီအနှစ်ချုပ် ဖွင့်မရပါ။ ပြန်စမ်းပါ။')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _openingId = null);
    }
  }

  static String _lineLabel(Object? label, int index) {
    final text = label?.toString().trim() ?? '';
    return text.isEmpty || text == 'null' ? 'Video ${index + 1}' : text;
  }

  static String _lineType(Object? type) {
    final text = type?.toString().trim() ?? '';
    return text.isEmpty || text == 'null' ? 'VIDEO' : text.toUpperCase();
  }

  void _navigate(int index) {
    if(index!=7 && widget.onTabSelected!=null){widget.onTabSelected!(index);return;}
    if (index == 7) {
      _load(manual: true);
      return;
    }
    if (index == 0) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => index == 6
            ? const ChannelsPage()
            : SourceBrowserPage(source: viewerSourceAt(index)),
      ),
    );
  }

  // Filters are local to already-loaded pages, with pagination preserved.
  List<Map<String, dynamic>> _visibleHighlights() {
    // V26: server-filtered results for the current filters are shown as
    // returned; re-filtering locally hid Burmese-query server hits.
    if (_serverFiltered &&
        _appliedQuery == _query &&
        _appliedLeague == _league &&
        _appliedTodayOnly == _todayOnly) {
      return List.of(_items);
    }
    final query = _query.trim().toLowerCase();
    final nowMmt = DateTime.now().toUtc().add(const Duration(hours: 6, minutes: 30));
    return _items.where((row) {
      final league = (row['league'] ?? 'Highlights').toString();
      if (_league != null && _league != league) return false;
      final lookup = [league, row['home_team'], row['away_team'], row['title']]
          .where((value) => value != null).join(' ').toLowerCase();
      if (query.isNotEmpty && !lookup.contains(query)) return false;
      if (!_todayOnly) return true;
      final kickoff = DateTime.tryParse(row['kickoff_at']?.toString() ?? '');
      if (kickoff == null) return false;
      final mmt = kickoff.toUtc().add(const Duration(hours: 6, minutes: 30));
      return mmt.year == nowMmt.year && mmt.month == nowMmt.month &&
          mmt.day == nowMmt.day;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleHighlights();
    final leagues = _knownLeagues.toList()..sort();
    return Scaffold(
    body: SafeArea(
      bottom: false,
      child: Column(
        children: [
          SourceMatchFilters(
            controller: _searchController,
            todayOnly: _todayOnly,
            leagues: leagues,
            league: _league,
            visibleCount: visible.length,
            onRefresh: () => _load(manual: true),
            onQueryChanged: (value) {
              setState(() => _query = value);
              _scheduleFilterReload();
            },
            onTodayChanged: (value) {
              setState(() => _todayOnly = value);
              _scheduleFilterReload();
            },
            onLeagueChanged: (value) {
              setState(() => _league = value);
              _scheduleFilterReload();
            },
          ),
          if (_loading || _openingId != null) const LinearProgressIndicator(),
          if (!_serverFiltered && _hasMore && (_query.trim().isNotEmpty || _league != null || _todayOnly))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Semantics(
                liveRegion: true,
                child: Text(_loading
                    ? viewerText(context, 'Searching more highlights…',
                        'အနှစ်ချုပ်များ ဆက်ရှာနေသည်…')
                    : viewerText(context,
                        'Search covers loaded highlights. Load more to search more results.',
                        'ဖွင့်ပြီးသော အနှစ်ချုပ်များတွင်သာ ရှာသည်။ ဆက်ဖွင့်ပါ။')),
              ),
            ),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline_rounded, size: 18),
                  const SizedBox(width: 6),
                  Flexible(child: Text(viewerText(context,
                      'Highlights could not load.',
                      'အနှစ်ချုပ်များ ဖွင့်မရပါ။'))),
                  TextButton(
                    onPressed: () => _load(more: _retryMore, manual: true),
                    child: Text(viewerText(context, 'Retry', 'ပြန်စမ်းမယ်')),
                  ),
                ],
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _load(manual: true),
              child: ListView.builder(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(12),
                itemCount: (visible.isEmpty ? 1 : visible.length) +
                    (_hasMore && _error == null ? 1 : 0),
                itemBuilder: (context, index) {
                  if (_items.isEmpty && _error != null) {
                    return const SizedBox.shrink();
                  }
                  if (visible.isEmpty && index == 0) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          _loading
                              ? viewerText(context, 'Loading highlights…',
                                  'အနှစ်ချုပ်များ ဖွင့်နေပါတယ်…')
                              : _serverFiltered &&
                                      (_query.trim().isNotEmpty ||
                                          _league != null ||
                                          _todayOnly)
                                  ? viewerText(context,
                                      'No highlights for these filters.',
                                      'ဒီ filter နှင့် ကိုက်ညီတာ မတွေ့ပါ။')
                                  : _items.isEmpty
                                  ? viewerText(context, 'No highlights found.',
                                      'အနှစ်ချုပ် မတွေ့ပါ။')
                                  : _hasMore
                                      ? viewerText(context,
                                          'No loaded highlights match. Load more to keep searching.',
                                          'ဖွင့်ပြီးသားတွင် မတွေ့ပါ။ ဆက်ဖွင့်ပြီး ရှာပါ။')
                                      : viewerText(context,
                                          'No highlights for these filters.',
                                          'ဒီ filter နှင့် ကိုက်ညီတာ မတွေ့ပါ။'),
                        ),
                      ),
                    );
                  }
                  if (index >= visible.length) {
                    return TextButton(
                      onPressed: _loading ? null : () => _load(more: true),
                      child: Text(_loading
                          ? viewerText(context, 'Loading more…', 'ဆက်ဖွင့်နေသည်…')
                          : viewerText(context, 'Load more highlights',
                              'အနှစ်ချုပ် ထပ်ပြမယ်')),
                    );
                  }
                  final row = visible[index];
                  final score =
                      row['home_score'] == null || row['away_score'] == null
                      ? null
                      : "${row['home_score']}–${row['away_score']}";
                  final date = DateTime.tryParse(
                    row['kickoff_at']?.toString() ?? '',
                  )?.toUtc().add(const Duration(hours: 6, minutes: 30));
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: PremiumMatchCard(
                      league: (row['league'] ?? 'Highlights').toString(),
                      homeName: (row['home_team'] ?? row['title'] ?? 'Highlights').toString(),
                      awayName: (row['away_team'] ?? 'Video').toString(),
                      homeLogo: (row['home_logo_url'] ?? row['thumbnail_url'])?.toString(),
                      awayLogo: row['away_logo_url']?.toString(),
                      kickoff: date,
                      timeZoneLabel: 'MMT',
                      isLive: false,
                      // Restored metadata rows (no lines key) refetch on
                      // tap (V7); authoritative empty lines stay not-ready.
                      canWatch: _openingId !=
                              (row['id']?.toString() ?? 'opening') &&
                          ((row['lines'] as List? ?? const []).isNotEmpty ||
                              !row.containsKey('lines')),
                      actionLabel: _openingId ==
                              (row['id']?.toString() ?? 'opening')
                          ? 'OPENING…'
                          : (row['lines'] as List? ?? const []).isEmpty &&
                                  row.containsKey('lines')
                              ? 'HIGHLIGHTS NOT READY'
                              : 'WATCH HIGHLIGHTS',
                      metaLabel: [
                        // F2#49 spoiler-free hides the result.
                        if (score != null &&
                            !ViewerPreferences.instance.spoilerFree)
                          score,
                        if (row['is_finished'] == true &&
                            !ViewerPreferences.instance.spoilerFree)
                          'FT',
                        // F2#50 duration/quality before opening.
                        if (durationLabel(row) != null) durationLabel(row)!,
                        if (ViewerPreferences.instance
                                .highlightPositions[row['id']?.toString()] !=
                            null)
                          viewerText(context, 'Resume available',
                              'ဆက်ကြည့်နိုင်သည်'),
                      ].join(' • '),
                      timeLabel: date == null ? 'HIGHLIGHTS' : null,
                      onWatch: () => _play(row),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    ),
    bottomNavigationBar: PremiumBottomNav(
      selectedIndex: 7,
      onSelected: _navigate,
    ),
   );
  }
}
