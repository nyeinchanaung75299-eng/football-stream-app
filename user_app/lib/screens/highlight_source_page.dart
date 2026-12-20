import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../playback_routes.dart';
import '../analytics_service.dart';
import '../highlight_source_service.dart';
import '../native_player.dart';
import '../viewer_navigation.dart';
import '../viewer_language.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/premium_match_card.dart';
import '../widgets/source_match_filters.dart';
import 'channels_page.dart';
import 'source_browser_page.dart';

class HighlightsSourcePage extends StatefulWidget {
  const HighlightsSourcePage({
    super.key,
    this.service = const PublicHighlightsService(),
    this.onTabSelected,
  });
  final PublicHighlightsService service;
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
  bool _loading = false, _hasMore = true, _opening = false;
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
  @override
  void initState() {
    super.initState();
    _scroll.addListener(_nearEnd);
    unawaited(_restoreLastGood());
    _load();
  }

  @override
  void dispose() {
    _filterDebounce?.cancel();
    _retryTimer?.cancel();
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _nearEnd() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 300 &&
        _hasMore &&
        !_loading &&
        _error == null)
      _load(more: true);
  }

  static const _cacheKey = 'viewer_highlights_cache_v1';

  /// Last-good fallback: paint the saved first page during an outage;
  /// the live request still replaces it when it succeeds.
  Future<void> _restoreLastGood() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['rows'] is! List) return;
      final saved = DateTime.tryParse(decoded['saved_at']?.toString() ?? '');
      if (saved == null ||
          DateTime.now().toUtc().difference(saved.toUtc()) >
              const Duration(hours: 24)) {
        return;
      }
      final rows = (decoded['rows'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      if (!mounted || _items.isNotEmpty || rows.isEmpty) return;
      setState(() {
        _items.addAll(rows);
        _offset = rows.length;
      });
    } catch (_) {}
  }

  Future<void> _saveLastGood(List<Map<String, dynamic>> rows) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _cacheKey,
        jsonEncode({
          'saved_at': DateTime.now().toUtc().toIso8601String(),
          'rows': rows,
        }),
      );
    } catch (_) {}
  }

  void _scheduleAutoRetry({required bool more}) {
    const delays = [Duration(seconds: 10), Duration(seconds: 25), Duration(seconds: 60)];
    if (_autoRetriesUsed >= delays.length) return;
    final delay = delays[_autoRetriesUsed++];
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () {
      if (mounted) _load(more: more);
    });
  }

  Future<void> _load({bool more = false}) async {
    if (_loading) return;
    if (!more) _epoch++;
    final epoch = _epoch, offset = more ? _offset : 0;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.service.search(offset,
          query: _query, league: _league, todayOnly: _todayOnly);
      final rows = page.rows;
      if (!mounted || epoch != _epoch) return;
      _autoRetriesUsed = 0;
      _retryTimer?.cancel();
      if (!more && _query.isEmpty && _league == null && !_todayOnly) {
        unawaited(_saveLastGood(rows));
      }
      setState(() {
        _serverFiltered = page.serverFiltered;
        _knownLeagues.addAll(
            rows.map((row) => (row['league'] ?? 'Highlights').toString()));
        final map = <String, Map<String, dynamic>>{
          if (more)
            for (final row in _items) row['id'].toString(): row,
          for (final row in rows) row['id'].toString(): row,
        };
        _items
          ..clear()
          ..addAll(map.values);
        _offset = offset + rows.length;
        _hasMore = rows.length == PublicHighlightsService.pageSize;
      });
    } catch (_) {
      if (mounted && epoch == _epoch) {
        setState(() {
          _retryMore = more;
          _error = more ? 'Retry loading more highlights' : 'Retry loading highlights';
        });
        _scheduleAutoRetry(more: more);
      }
    } finally {
      if (mounted && epoch == _epoch) {
        setState(() => _loading = false);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _nearEnd();
        });
      }
    }
  }

  // Viewer-32: re-query the server (debounced) instead of only filtering
  // loaded pages.
  void _scheduleFilterReload() {
    _filterDebounce?.cancel();
    _filterDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load();
    });
  }

  Future<void> _play(Map<String, dynamic> row) async {
    if (_opening) return;
    final watchTappedAtMs = DateTime.now().millisecondsSinceEpoch;
    setState(() => _opening = true);
    try {
      final lines = (row['lines'] as List? ?? []).whereType<Map>().toList();
      if (lines.isEmpty) throw StateError('No reachable video link');
      if (!mounted) return;
      final playerLines = playbackSources(<Map<String, dynamic>>[
          for (final line in lines)
            {
              'id': line['id'],
              'label': line['label'],
              'url': line['stream_url'],
              'streamType': line['stream_type'],
              'referer': line['referer'] ?? '',
              'origin': line['origin'] ?? '',
              'userAgent': line['user_agent'] ?? '',
              'keyId': (line['key_id'] ?? '').toString(),
              'keyData': (line['key_data'] ?? '').toString(),
              'hasClearKey': line['has_clearkey'] == true,
              'clearkeyLicenseUrl':
                  (line['clearkey_license_url'] ?? '').toString(),
              'viewerTab': 'hl',
            },
      ], preferResponseRoute: true);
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
      if (playerLines.length > 1)
        selected = await showModalBottomSheet<int>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => ListView(
            shrinkWrap: true,
            children: [
              for (var i = 0; i < playerLines.length; i++)
                ListTile(
                  title: Text(
                    playerLines[i]['label']?.toString() ?? 'Video ${i + 1}',
                  ),
                  subtitle: Text(
                    playerLines[i]['streamType'].toString().toUpperCase(),
                  ),
                  onTap: () => Navigator.pop(sheet, i),
                ),
            ],
          ),
        );
      if (!mounted || selected == null) return;
      await NativePlayer.open(
        context: context,
        title: row['title']?.toString(),
        selectedIndex: selected,
        matchId: row['id']?.toString(),
        watchTappedAtMs: watchTappedAtMs,
        sources: playerLines,
      );
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'This highlight could not be opened. Refresh and retry.',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  void _navigate(int index) {
    if(index!=7 && widget.onTabSelected!=null){widget.onTabSelected!(index);return;}
    if (index == 7) {
      _load();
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
            onRefresh: () => _load(),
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
          if (_loading || _opening) const LinearProgressIndicator(),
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
                    onPressed: () => _load(more: _retryMore),
                    child: Text(viewerText(context, 'Retry', 'ပြန်စမ်းမယ်')),
                  ),
                ],
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _load(),
              child: ListView.builder(
                controller: _scroll,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(12),
                itemCount: (visible.isEmpty ? 1 : visible.length) +
                    (_hasMore && _error == null ? 1 : 0),
                itemBuilder: (context, index) {
                  if (_items.isEmpty && _error != null)
                    return const SizedBox.shrink();
                  if (visible.isEmpty && index == 0)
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
                  if (index >= visible.length)
                    return TextButton(
                      onPressed: _loading ? null : () => _load(more: true),
                      child: Text(
                        _loading ? 'Loading more…' : 'Load more highlights',
                      ),
                    );
                  final row = visible[index];
                  final lines = (row['lines'] as List? ?? []);
                  final score =
                      row['home_score'] == null || row['away_score'] == null
                      ? null
                      : "${row['home_score']}–${row['away_score']}";
                  final date = DateTime.tryParse(
                    row['kickoff_at']?.toString() ?? '',
                  )?.toUtc().add(const Duration(hours: 6, minutes: 30));
                  final hasLines = lines.isNotEmpty;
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
                      canWatch: hasLines && !_opening,
                      actionLabel: hasLines ? 'WATCH HIGHLIGHTS' : 'HIGHLIGHTS NOT READY',
                      metaLabel: [
                        if (score != null) score,
                        if (row['is_finished'] == true) 'FT',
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
