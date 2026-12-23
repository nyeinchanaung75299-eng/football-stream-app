import '../live2_line_status.dart';
import '../myanmar_time.dart';
import '../source_route_policy.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../analytics_service.dart';
import '../network_endpoints.dart';
import '../playback_routes.dart';
import '../native_player.dart';
import 'channels_page.dart';
import 'highlight_source_page.dart';
import '../live_feed_controller.dart';
import '../player_loading.dart';
import '../source_line_loader.dart';
import '../source_schedule_cache.dart';
import '../widgets/compact_stream_line_title.dart';
import '../source_match_discovery.dart';
import '../football_english.dart';
import '../viewer_navigation.dart';
import '../viewer_tab_cache.dart';
import '../repository_logo.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/hd_metered_guard.dart';
import '../widgets/premium_match_card.dart';
import '../widgets/source_match_filters.dart';
import '../viewer_connectivity.dart';
import '../viewer_language.dart';
import '../viewer_helpers.dart';
import '../viewer_preferences.dart';
import '../error_logging.dart';

class SourceBrowserPage extends StatefulWidget {
  const SourceBrowserPage({super.key, required this.source, this.active = true, this.onTabSelected});
  final String source;
  final bool active;
  final ValueChanged<int>? onTabSelected;

  @override
  State<SourceBrowserPage> createState() => _SourceBrowserPageState();
}

class _SourceBrowserPageState extends State<SourceBrowserPage> {
  static const _primary = String.fromEnvironment(
    'PUBLIC_API_BASE',
    defaultValue: cloudflarePublicBase,
  );
  static const _supabaseFunction = '$supabaseDirectBase/functions/v1/soco-links';
  static const _sourceMirrorBase = '$githubPagesBase/sources';


  late LiveFeedController<List<Map<String, dynamic>>> _feed;
  late ScrollController _listScroll;
  Timer? _sourceRefreshTimer;
  DateTime? _lastSourcePoll;
  bool _openingPlayer = false;
  int _sourceGeneration = 0;
  SourceLineLoader? _sourceOperation;
  final _searchController = TextEditingController();
  String _query = '';
  Timer? _searchDebounce;
  int _visibleLimit = 100; // V3-4 lazy render
  Object? _memoData;
  String _memoKey = '';
  List<Map<String, dynamic>>? _memoMatches;
  List<String>? _memoLeagues;
  String? _league;
  bool _todayOnly = false;
  // YYZB is presented as its watchable football room catalogue, not as its
  // full score database. The state remains for the shared filter component,
  // but Viewer never exposes an all-schedule toggle for YYZB.

  String get source => widget.source.toLowerCase();
  // #39: shared Cola/Fawa/... display names (nca_shared).
  String get title => sourceDisplayName(source);
  int get navIndex => viewerSourceIndex(source);
  List<Future<List<Map<String, dynamic>>> Function()> _apiJobs(
    Future<List<Map<String, dynamic>>> Function(String) load,
  ) {
    var winnerRecorded = false;
    return publicApiRequests<List<Map<String, dynamic>>>(
      bases,
      load,
      onHealthy: (base) {
        if (!winnerRecorded) {
          winnerRecorded = true;
          rememberVerifiedPublicApiBase(base);
        }
      },
    );
  }

  List<String> get bases {
    final routes = publicApiBases(
      primary: _primary,
      // Keep the same Cloudflare-first ordering as the Live feed.
    );
    return routes;
  }

  @override
  void initState() {
    super.initState();
    // YYZB evening rooms can cross local midnight. Its website lists those
    // rooms together, so a local-calendar Today filter must not hide them.
    final ui = ViewerTabCache.sourceUi(source);
    _query = ui.query;
    _league = ui.league;
    _todayOnly = source == 'fawa' ? false : ui.todayOnly;
    _searchController.text = ui.query;
    _listScroll = ScrollController(initialScrollOffset: ui.scrollOffset);
    _feed = LiveFeedController(
      _loadRemembered,
      initialData: ViewerTabCache.sourceRows(source),
    )..setActive(widget.active);
    if (!ViewerTabCache.sourceFresh(source)) {
      unawaited(_feed.refresh());
    }
    if (ViewerTabCache.sourceRows(source) == null) {
      // Safari may evict its in-memory app while the tab is in background.
      // Restore its last verified public list without pausing revalidation.
      unawaited(_restoreLastGood(source, _feed));
    }
    viewerConnectivityCached(); // Warm the S3 poll-throttle state.
    _sourceRefreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (mounted && widget.active &&
          !_openingPlayer &&
          (state == null || state == AppLifecycleState.resumed) &&
          ModalRoute.of(context)?.isCurrent != false) {
        final live = _feed.data?.any(_live) ?? false;
        final now = DateTime.now();
        if (ViewerTabCache.sourceFresh(source)) return;
        // S3: no polls offline; slower polls on metered mobile data.
        final connectivity = viewerConnectivityCached();
        if (!shouldPollMetadata(
          now: now,
          lastPoll: _lastSourcePoll,
          live: live,
          offline: connectivity.offline,
          metered: connectivity.metered || ViewerPreferences.instance.dataSaver,
        )) {
          return;
        }
        _lastSourcePoll = now;
        unawaited(_refresh(silent: true));
      }
    });
  }

  @override
  void didUpdateWidget(covariant SourceBrowserPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _feed.setActive(widget.active);
    if (widget.active && !oldWidget.active && oldWidget.source == widget.source && !ViewerTabCache.sourceFresh(source)) {
      unawaited(_refresh(silent: true));
    }
    if (oldWidget.source != widget.source) {
      _rememberUi(oldWidget.source.toLowerCase());
      _lastSourcePoll = null;
      _cancelSourceOperation();
      final previousFeed = _feed;
      final ui = ViewerTabCache.sourceUi(source);
      _query = ui.query;
      _searchController.text = ui.query;
      _league = ui.league;
      _todayOnly = source == 'fawa' ? false : ui.todayOnly;
      _listScroll.dispose();
      _listScroll = ScrollController(initialScrollOffset: ui.scrollOffset);
      _feed = LiveFeedController(
        _loadRemembered,
        initialData: ViewerTabCache.sourceRows(source),
      )..setActive(widget.active);
      previousFeed.dispose();
      if (!ViewerTabCache.sourceFresh(source)) {
        unawaited(_feed.refresh());
      }
      if (ViewerTabCache.sourceRows(source) == null) {
        unawaited(_restoreLastGood(source, _feed));
      }
    }
  }

  void _rememberUi([String? tab]) {
    ViewerTabCache.saveSourceUi(
      tab ?? source,
      ViewerSourceUiState(
        query: _query,
        league: _league,
        todayOnly: _todayOnly,
        scrollOffset: _listScroll.hasClients
            ? _listScroll.offset
            : ViewerTabCache.sourceUi(tab ?? source).scrollOffset,
      ),
    );
  }

  bool _forceSourceRefresh = false;
  int _forceGeneration = 0;

  Future<List<Map<String, dynamic>>> _loadRemembered() {
    final requestedSource = source;
    final force = _forceSourceRefresh;
    return ViewerTabCache.loadSource(requestedSource, () async {
      final rows = await _loadMatches();
      if (source != requestedSource) {
        // A response from the old tab must never overwrite a new tab.
        throw StateError('Source tab was changed during refresh');
      }
      return rows;
    }, force: force);
  }

  void _cancelSourceOperation() {
    _sourceGeneration++;
    _sourceOperation?.cancel();
    _openingPlayer = false;
  }

  @override
  void dispose() {
    _rememberUi();
    _cancelSourceOperation();
    _listScroll.dispose();
    _searchController.dispose();
    _sourceRefreshTimer?.cancel();
    _searchDebounce?.cancel();
    _feed.dispose();
    super.dispose();
  }

  static const _staleAfter = Duration(hours: 4);

  DateTime? _kickoff(Map<String, dynamic> m) {
    final parsed = DateTime.tryParse(m['match_time']?.toString() ?? '');
    return parsed?.toUtc();
  }

  bool _stale(Map<String, dynamic> m) {
    // V6: repository rows get the same stale filter as other sources
    // (channel rows without a kickoff are never stale).
    final kickoff = _kickoff(m);
    if (kickoff == null) return false;
    return DateTime.now().toUtc().difference(kickoff) > _staleAfter;
  }

  Future<List<Map<String, dynamic>>> _authoritativeHedged(
    List<Future<List<Map<String, dynamic>>> Function()> jobs, {
    Duration hedgeDelay = const Duration(milliseconds: 1800),
  }) {
    final c = Completer<List<Map<String, dynamic>>>();
    var next = 0;
    var running = 0;
    Object? error;
    StackTrace? stack;
    Timer? timer;
    var sawEmpty = false;

    void finishIfDone() {
      if (c.isCompleted || next < jobs.length || running > 0) return;
      timer?.cancel();
      if (sawEmpty) {
        // Every route answered and the best answer was empty: that empty
        // is authoritative (do not resurrect rows from a stale mirror).
        c.complete(const <Map<String, dynamic>>[]);
      } else if (error != null) {
        c.completeError(error!, stack);
      } else {
        c.completeError(
          Exception('No authoritative source endpoint succeeded.'),
        );
      }
    }

    void start() {
      if (c.isCompleted || next >= jobs.length) {
        finishIfDone();
        return;
      }
      final job = jobs[next++];
      running++;
      job()
          .then((value) {
            running--;
            if (c.isCompleted) return;
            if (value.isEmpty) {
              // V34: an empty first answer may be a stale/empty mirror
              // hiding fresher rows on another route. Give the other
              // routes a short grace window before accepting empty.
              sawEmpty = true;
              if (next < jobs.length) start();
              // V-4: empty is authoritative only when no route is still
              // running; a slow fresh route must not lose to a fast empty.
              finishIfDone();
              return;
            }
            timer?.cancel();
                  c.complete(value);
          })
          .catchError((Object e, StackTrace s) {
            running--;
            error = e;
            stack = s;
            if (!c.isCompleted && next < jobs.length) start();
            finishIfDone();
          });
    }

    if (jobs.isEmpty) {
      return Future.error(
        Exception('No authoritative source endpoint configured.'),
      );
    }

    start();
    timer = Timer.periodic(hedgeDelay, (t) {
      if (c.isCompleted) {
        t.cancel();
        return;
      }
      if (next < jobs.length) start();
      if (next >= jobs.length) {
        t.cancel();
        finishIfDone();
      }
    });
    return c.future;
  }

  bool _live(Map<String, dynamic> m) {
    if (_stale(m) || viewerMatchIsFinished(m)) return false;
    if (m['is_live'] == true) return true;

    // Soco's numeric status/hot fields are availability/featured flags, not a
    // trustworthy match clock. Only explicit live-state text may mark a card
    // LIVE; otherwise show the provider kickoff time.
    for (final value in [m['match_status'], m['status']]) {
      final status = value?.toString().trim().toUpperCase() ?? '';
      if (const {
        'LIVE',
        'INPLAY',
        'IN_PLAY',
        '1H',
        '2H',
        'HT',
      }.contains(status)) {
        return true;
      }
    }
    return false;
  }

  void _sortRows(List<Map<String, dynamic>> rows) =>
      rows.sort((a, b) => compareSourceMatches(a, b, isLive: _live));

  void _onQueryChanged(String value) {
    // V3-21: debounce search rebuilds.
    _searchDebounce?.cancel();
    if (value.isEmpty) {
      setState(() {
        _query = '';
        _visibleLimit = 100;
      });
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        setState(() {
          _query = value;
          _visibleLimit = 100;
        });
      }
    });
  }

  void _clearFilters() => setState(() {
    _query = '';
    _searchController.clear();
    _league = null;
    _todayOnly = false;
    _visibleLimit = 100;
  });

  String _matchName(Map<String, dynamic> m) => m['kind'] == 'channel'
      ? (m['home_team'] ?? 'Sports channel').toString()
      : '${m['home_team'] ?? 'Home'} vs ${m['away_team'] ?? 'Away'}';

  Future<List<Map<String, dynamic>>> _loadFrom(String base) async {
    final requestedSource = source;
    final catalog = Uri.parse('$base/sources/$requestedSource/matches');
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    int? offset;
    // V6: bounded pagination (was up to 100 pages / offset 15000).
    var pages = 0;
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    do {
      if (pages > 0 && DateTime.now().isAfter(deadline)) break; // V3-4
      pages++;
      final params = requestedSource == 'repository'
          ? {'limit': '100', 'offset': (offset ?? 0).toString()}
          : const <String, String>{};
      final response = await http
          .get(catalog.replace(queryParameters: params),
              headers: publicApiHeaders(base))
          .timeout(const Duration(seconds: 9));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        rememberPublicApiFailure(base, response.statusCode);
        throw Exception('Source API HTTP ${response.statusCode}');
      }
      final decoded = jsonDecode(response.body);
      final raw = decoded is Map ? decoded['matches'] : null;
      if (raw is! List || decoded['ok'] == false) {
        throw const FormatException('Invalid or unavailable source matches.');
      }
      for (final row in raw.whereType<Map>()) {
        final id = row['source_id']?.toString();
        if (requestedSource == 'repository' && id != null && !seen.add(id)) {
          continue;
        }
        final match = englishSourceMatch(Map<String, dynamic>.from(row), requestedSource);
        if (!_stale(match)) rows.add(match);
      }
      final next = decoded['next_offset'];
      if (requestedSource != 'repository' || next == null) break;
      if (next is! int || next <= (offset ?? 0) || next > 15000) {
        throw const FormatException('Invalid Live 2 pagination cursor.');
      }
      // Row/page/deadline caps: keep what we have instead of fetching
      // an unbounded catalogue on a metered link.
      if (pages >= 6 || rows.length >= 600 || DateTime.now().isAfter(deadline)) {
        break;
      }
      offset = next;
    } while (true);
    _sortRows(rows);
    return rows;
  }

  Future<List<Map<String, dynamic>>> _loadFromMirror(
    String requestedSource, [
    String base = _sourceMirrorBase,
  ]) async {
    final response = await http
        .get(
          Uri.parse('$base/$requestedSource.json'),
          headers: const {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 18));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'GitHub source mirror HTTP ${response.statusCode}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (decoded is Map && decoded['ok'] == false) {
      // A failed Soco mirror sync must not masquerade as a successful empty
      // provider schedule. Allow other live routes and local last-good data.
      throw const FormatException('Source snapshot is unavailable.');
    }
    final raw = decoded is Map ? decoded['matches'] : null;
    if (raw is! List) {
      throw const FormatException('Invalid GitHub source mirror.');
    }
    final rows = raw
        .whereType<Map>()
        .map((x) => Map<String, dynamic>.from(x))
        .map((row) => englishSourceMatch(row, requestedSource))
        .where((row) => !_stale(row))
        .toList();
    _sortRows(rows);
    return rows;
  }

  Future<List<Map<String, dynamic>>> _loadFromSupabase(String requestedSource) async {
    final response = await http
        .get(
          Uri.parse(_supabaseFunction).replace(
            queryParameters: {
              'viewer_public': '1',
              'action': 'matches',
              'source': requestedSource,
            },
          ),
          headers: const {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 9));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        'Direct source fallback HTTP ${response.statusCode}',
      );
    }
    final decoded = jsonDecode(response.body);
    if (requestedSource == 'soco' && decoded is Map && decoded['ok'] == false) {
      // An unavailable provider is not an authoritative empty schedule.
      throw const FormatException('Soco source temporarily unavailable.');
    }
    final raw = decoded is Map ? decoded['matches'] : null;
    if (raw is! List) {
      throw const FormatException('Invalid direct source list.');
    }
    final rows = raw
        .whereType<Map>()
        .map((x) => Map<String, dynamic>.from(x))
        .map((row) => englishSourceMatch(row, requestedSource))
        .where((row) => !_stale(row))
        .toList();
    _sortRows(rows);
    return rows;
  }

  Future<void> _restoreLastGood(
    String requested,
    LiveFeedController<List<Map<String, dynamic>>> expectedFeed,
  ) async {
    final cached = await SourceScheduleCache.load(requested);
    if (cached == null ||
        !mounted ||
        source != requested ||
        !identical(_feed, expectedFeed)) {
      return;
    }
    ViewerTabCache.seedStaleSourceIfMissing(requested, cached);
    expectedFeed.seedIfMissing(cached);
  }

  Future<List<Map<String, dynamic>>> _loadMatches() async {
    final requestedSource = source;
    if (bases.isEmpty) {
      throw StateError('No live source API is configured.');
    }
    try {
      // V6: repository pagination is long, so its hedge delay is longer
      // (2.5s) to avoid duplicating pages across bases on a merely slow
      // link, while a hung Cloudflare still falls through to the
      // independent route. Vercel stays gated by publicApiRequests.
      final rows = await _authoritativeHedged(
        _apiJobs(_loadFrom),
        hedgeDelay: requestedSource == 'repository'
            ? const Duration(milliseconds: 4000)
            : const Duration(milliseconds: 1800),
      );
      unawaited(SourceScheduleCache.save(requestedSource, rows));
      return rows;
    } catch (error, stack) {
      // IMP-A7: non-Vercel fallbacks only after every gated live route
      // failed (direct Supabase, then the GitHub mirror, then last-good).
      for (final fallback in <Future<List<Map<String, dynamic>>> Function()>[() => _loadFromSupabase(requestedSource), () => _loadFromMirror(requestedSource)]) {
        try {
          final rows = await fallback();
          unawaited(SourceScheduleCache.save(requestedSource, rows));
          return rows;
        } catch (fallbackError, fallbackStack) {
          logCaughtError(
              'source fallback $requestedSource', fallbackError, fallbackStack);
        }
      }
      final cached = await SourceScheduleCache.load(requestedSource);
      if (cached != null) return cached;
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _refresh({bool silent = false}) async {
    if (!mounted) return;
    // V24: manual refresh forces both the feed and the tab cache; the
    // flag stays set until the (possibly queued) load has run.
    // V2-13: per-request generation; a silent refresh must not clear
    // a manual force flag, and vice versa.
    final generation = ++_forceGeneration;
    if (!silent) _forceSourceRefresh = true;
    try {
      await _feed.refresh(force: !silent);
    } finally {
      if (!silent && generation == _forceGeneration) {
        _forceSourceRefresh = false;
      }
    }
    if (!silent && mounted && _feed.hasData && _feed.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(viewerText(context, 'Could not refresh. Showing the previous results.', 'ပြန်ဖွင့်မရပါ။ ယခင်ရလဒ်များ ပြထားသည်။')),
        ),
      );
    }
  }

  List<Map<String, dynamic>> _anchors(Map<String, dynamic> m) =>
      sourceMatchAnchors(m, source);

  Future<List<Map<String, dynamic>>> _anchorFrom(
    String base,
    Map<String, dynamic> m,
    Map<String, dynamic> anchor, {
    String? sourceName,
  }) async {
    final response = await http
        .post(
          Uri.parse('$base/sources/${sourceName ?? source}/streams'),
          headers: publicApiHeaders(
            base,
            extra: const {'Content-Type': 'application/json'},
          ),
          body: jsonEncode({
            'skip_probe': true,
            'room_num':
                anchor['room_num'] ?? m['source_id'] ?? m['schedule_id'],
            'schedule_id': m['schedule_id'] ?? m['source_id'],
            'source_id': m['source_id'],
            'page_url': anchor['page_url'] ?? m['page_url'],
            if (anchor['player_url'] != null)
              'player_url': anchor['player_url'],
            'anchor_name':
                anchor['nick_name'] ?? anchor['name'] ?? anchor['room_num'],
          }),
        )
        .timeout(const Duration(seconds: 12));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      rememberPublicApiFailure(base, response.statusCode);
      throw Exception('Stream API HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    final raw = decoded is Map ? decoded['streams'] : null;
    if (raw is! List) throw const FormatException('Invalid source streams.');
    // An empty verified-source response is a source result, not a failed
    // network route. Retrying it on every alias repeats the same slow scan.
    return raw
        .whereType<Map>() // V3-23: non-map rows cannot crash extraction
        .toList()
        .asMap()
        .entries
        .map((entry) {
          final row = Map<String, dynamic>.from(entry.value);
          if ((sourceName ?? source) == 'yyzb') {
            row['label'] = englishStreamLabel(
              (row['label'] ?? row['resolution'] ?? 'Line ${entry.key + 1}')
                  .toString(),
              index: entry.key,
            );
          }
          return row;
        })
        .where((x) => (x['stream_url']?.toString() ?? '').trim().isNotEmpty)
        .toList();
  }

  Future<List<Map<String, dynamic>>> _anchor(
    Map<String, dynamic> m,
    Map<String, dynamic> anchor,
  ) => sourceRoutePolicy.read((base) => _anchorFrom(base, m, anchor));

  int _compareLines(Map<String, dynamic> a, Map<String, dynamic> b) {
    // V-6: same ranking as Home incl. data-saver / metered-HD preference.
    // Batch-local sort keeps append-only order for late backups (V-13).
    final prefs = ViewerPreferences.instance;
    final preferLowData = prefs.dataSaver ||
        (prefs.wifiOnlyHd && viewerConnectivityCached().metered);
    final ranked = compareLineQuality(a, b, preferLowData: preferLowData);
    if (ranked != 0) return ranked;
    int priority(Map<String, dynamic> x) =>
        x['priority'] is num ? (x['priority'] as num).toInt() : 100;
    return priority(a).compareTo(priority(b));
  }

  String _lineIdentity(Map<String, dynamic> x) =>
      '${x['id'] ?? ''}|${x['url'] ?? x['stream_url'] ?? ''}|${x['label'] ?? ''}'
      '|${x['referer'] ?? ''}|${x['origin'] ?? ''}|${x['userAgent'] ?? x['user_agent'] ?? ''}'
      '|${x['keyId'] ?? x['key_id'] ?? ''}|${x['clearkeyLicenseUrl'] ?? x['clearkey_license_url'] ?? ''}';

  SourceLineLoader _streams(Map<String, dynamic> match) => SourceLineLoader(
    anchors: _anchors(match)
        .map<Future<SourceLines> Function()>(
          (anchor) =>
              () => _anchor(match, anchor),
        )
        .toList(),
    compare: _compareLines,
  );

  List<Map<String, dynamic>> _playerSources(SourceLines rows) =>
      playbackSources(
        rows
            .map(
              (x) => <String, dynamic>{
                'id': x['id']?.toString(),
                'label': (x['label'] ?? x['resolution'] ?? 'Server').toString(),
                'streamType': (x['stream_type'] ?? 'auto').toString(),
                'url': (x['stream_url'] ?? '').toString(),
                'referer': (x['referer'] ?? '').toString(),
                'origin': (x['origin'] ?? '').toString(),
                'keyId': (x['key_id'] ?? '').toString(),
                'keyData': (x['key_data'] ?? '').toString(),
                'hasClearKey': x['has_clearkey'] == true,
                'clearkeyLicenseUrl':
                    (x['clearkey_license_url'] ?? '').toString(),
                'resolution': (x['resolution'] ?? '').toString(),
                'healthStatus': (x['health_status'] ?? 'unknown').toString(),
                'healthHttpStatus': x['health_http_status'],
                'playbackStatus': x['playback_status'],
                'priority': x['priority'] is num ? (x['priority'] as num).toInt() : 100,
                'userAgent': (x['user_agent'] ?? x['userAgent'] ?? '').toString(),
                'blockedReason': (x['blocked_reason'] ?? '').toString(),
              },
            )
            .toList(),
        preferResponseRoute: true,
        viewerTab: source == 'repository' ? 'live2' : source,
      );

  Future<void> _watch(Map<String, dynamic> m) async {
    if (_openingPlayer || !mounted) return;
    _cancelSourceOperation();
    _openingPlayer = true;
    final generation = _sourceGeneration;
    try {
      await _openSourcePlayer(m, DateTime.now().millisecondsSinceEpoch);
    } finally {
      if (generation == _sourceGeneration) _openingPlayer = false;
    }
  }

  // V24: never render raw upstream note text (null/URL/token) like Home.
  String _safeNoteText(Object? value, String fallback) {
    final text = value?.toString().trim() ?? '';
    if (text.isEmpty || text == 'null' || text.contains('http') ||
        text.length > 120) {
      return fallback;
    }
    return text;
  }

  Future<void> _openSourcePlayer(Map<String, dynamic> m, int watchTappedAtMs) async {
    final lineNotes = (m['source_line_notes'] as List? ?? const []).whereType<Map>().toList();
    if (_anchors(m).isEmpty || (source == 'repository' && (m['stream_count'] as num? ?? 0) == 0)) {
      if (lineNotes.isEmpty) {
        // V24: surface a message instead of silently doing nothing.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(viewerText(context,
                'No playable line for this match yet. Try again closer to kickoff.',
                'ဒီပွဲအတွက် လိုင်း မရသေးပါ။ ပွဲစခါနီး ပြန်စမ်းပါ။')),
          ));
        }
        return;
      }
      await showModalBottomSheet<void>(
        context: context, showDragHandle: true, useSafeArea: true,
        builder: (sheet) => ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(viewerText(sheet, 'Line notes', 'လိုင်း မှတ်ချက်')),
              trailing: IconButton(
                tooltip: viewerText(sheet, 'Close', 'ပိတ်မယ်'),
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(sheet),
              ),
            ),
            for (final note in lineNotes)
              ListTile(
                minTileHeight: 48,
                title: Text(_safeNoteText(note['label'], 'Line')),
                subtitle: Text(_safeNoteText(
                    note['reason'],
                    viewerText(sheet, 'This line is unavailable right now.',
                        'ဒီလိုင်း လောလောဆယ် မရပါ။'))),
              ),
          ],
        ),
      );
      return;
    }
    final generation = _sourceGeneration;
    final selectedSource = source;
    final operation = _streams(m);
    _sourceOperation = operation;
    final resolution = Stopwatch()..start();
    final sessionId = '$selectedSource-$generation-${UniqueKey()}';
    var playerOpened = false;
    var publishedCount = 0;

    bool current() =>
        mounted &&
        generation == _sourceGeneration &&
        identical(_sourceOperation, operation) &&
        !operation.cancelled;

    void publishBackups() {
      if (!current() ||
          !playerOpened ||
          operation.rows.length <= publishedCount) {
        return;
      }
      publishedCount = operation.rows.length;
      unawaited(
        NativePlayer.updateSources(
          sources: _playerSources(operation.rows),
          sessionId: sessionId,
        ).catchError((Object e, StackTrace s) { logCaughtError('publish backup lines', e, s); }),
      );
    }

    operation.addListener(publishBackups);
    try {
      final rows = await loadPlayerSources<SourceLines?>(
        context,
        () {
          operation.start();
          return operation.firstUsable;
        },
        onCancelled: operation.cancel,
        onFailure: null,
      );
      resolution.stop();
      if (rows == null || !current()) return;
      final providerMatchId = (m['source_id'] ?? m['schedule_id'] ?? '')
          .toString();
      final safeMatchId =
          RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(providerMatchId)
          ? providerMatchId
          : 'unknown';
      unawaited(
        AnalyticsService.capture(
          'stream sources loaded',
          properties: {
            'source': selectedSource,
            'viewer_tab': selectedSource == 'repository' ? 'live2' : selectedSource,
            'match_id': '$selectedSource:$safeMatchId',
            'resolution_ms': resolution.elapsedMilliseconds,
            'count': rows.length,
          },
        ),
      );
      if (rows.isEmpty && lineNotes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(
              context,
              '$title lists streamer rooms, but none returned a playable '
                  'video line right now. Try again closer to kickoff.',
              '$title တွင် အခန်းများ ရှိသော်လည်း လောလောဆယ် ကြည့်နိုင်သော လိုင်း မရပါ။ ပွဲစချိန်နီးမှ ပြန်စမ်းပါ။',
            )),
          ),
        );
        return;
      }

      NativePlayer.prewarm(sources: _playerSources(rows));

      // V24: one settled line and no notes opens directly, no chooser tap.
      // While anchors are still loading the chooser stays, so late lines
      // remain visible/selectable.
      final initialSources = _playerSources(rows);
      final initialVisible = List<int>.generate(initialSources.length, (i) => i);
      int? picked;
      final prefs = ViewerPreferences.instance;
      final unblocked = initialVisible.where((i) =>
          (initialSources[i]['blockedReason'] ?? '').toString().trim().isEmpty &&
          (initialSources[i]['healthStatus'] ?? '').toString() != 'failed').toList();
      if (lineNotes.isEmpty &&
          ((prefs.autoBestLine && unblocked.isNotEmpty) ||
              (!operation.loading && initialVisible.length == 1))) {
        // V-6: auto best line opens first ranked unblocked line directly.
        picked = unblocked.isNotEmpty ? unblocked.first : initialVisible.first;
      } else {
        final pickedKey = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheet) => AnimatedBuilder(
          animation: operation,
          builder: (_, __) {
            final allSources = _playerSources(operation.rows);
            final visibleIndices = List<int>.generate(allSources.length, (i) => i);
            final sources = [
              for (final index in visibleIndices) allSources[index],
            ];
            return DraggableScrollableSheet(
              expand: false,
              initialChildSize: sources.length <= 4 ? .52 : .72,
              minChildSize: .38,
              maxChildSize: .90,
              builder: (_, controller) => Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '$title • ${_matchName(m)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        Text(
                          '${sources.length + lineNotes.length} ${viewerText(sheet,
                                  operation.loading ? 'lines…' : 'lines',
                                  operation.loading ? 'လိုင်း…' : 'လိုင်း')}',
                          style: const TextStyle(fontWeight: FontWeight.w900),
                        ),
                        IconButton(
                          tooltip: viewerText(sheet, 'Close', 'ပိတ်မယ်'),
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.pop(sheet),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.separated(
                      controller: controller,
                      padding: const EdgeInsets.all(14),
                      itemCount: sources.length + lineNotes.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        if (i >= sources.length) {
                          final note = lineNotes[i - sources.length];
                          return ListTile(
                            enabled: false,
                            minTileHeight: 48,
                            leading: const Icon(Icons.info_outline),
                            title: Text(_safeNoteText(note['label'], 'Line')),
                            subtitle: Text(_safeNoteText(
                                note['reason'],
                                viewerText(sheet,
                                    'This line is unavailable right now.',
                                    'ဒီလိုင်း လောလောဆယ် မရပါ။'))),
                          );
                        }
                        final x = sources[i];
                        final label = compactStreamLineTitle(
                          label: (x['label'] ?? '').toString(),
                          resolution: (x['resolution'] ?? '').toString(),
                          streamType: (x['streamType'] ?? 'auto').toString(),
                          index: visibleIndices[i],
                        );
                        final statusLabel =
                            Live2LineStatus.fromSource(x).primaryLabel;
                        return ListTile(
                          minTileHeight: 48,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: Theme.of(sheet).colorScheme.outlineVariant,
                            ),
                          ),
                          leading: const Icon(Icons.live_tv_rounded, size: 20),
                          title: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle:
                              statusLabel == null ? null : Text(statusLabel),
                          onTap: () => Navigator.pop(sheet, _lineIdentity(x)),
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        );
        // V3-23: resolve the picked line by identity in the latest rows,
        // not by a stale index late anchors may have shifted.
        final latest = _playerSources(operation.rows);
        final found =
            latest.indexWhere((row) => _lineIdentity(row) == pickedKey);
        if (pickedKey != null && found < 0) {
          // V-5: never silently open index 0 when the picked line changed.
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(viewerText(context,
                  'That line changed. Please choose again.',
                  'ထိုလိုင်း ပြောင်းသွားသည်။ ပြန်ရွေးပါ။')),
            ));
          }
          return;
        }
        picked = pickedKey == null ? null : found;
      }
      if (!current()) return;
      if (picked == null) return;
      final openSources = _playerSources(operation.rows);
      if (!await confirmHdOnMetered(context,
              resolution: openSources[picked]['resolution'] ?? openSources[picked]['label']) ||
          !current()) {
        return;
      }
      publishedCount = operation.rows.length;
      await NativePlayer.open(
        context: context,
        sources: openSources,
        selectedIndex: picked,
        title: _matchName(m),
        matchId:
            '$selectedSource:${m['source_id'] ?? m['schedule_id'] ?? ''}',
        sessionId: sessionId,
        watchTappedAtMs: watchTappedAtMs,
      );
      playerOpened = true;
      publishBackups();
      if (generation == _sourceGeneration) _openingPlayer = false;
      // Opening returns immediately on Web/Android. Keep forwarding late
      // anchors until they settle; the player rejects a closed/stale session.
      await operation.settled;
      publishBackups();
    } finally {
      operation.removeListener(publishBackups);
      operation.dispose();
      if (identical(_sourceOperation, operation)) _sourceOperation = null;
    }
  }

  void _select(int index) {
    if(index!=navIndex && widget.onTabSelected!=null){_rememberUi();widget.onTabSelected!(index);return;}
    if(index==7){Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder:(_)=>const HighlightsSourcePage()));return;}
    _rememberUi();
    if (index == navIndex) {
      unawaited(_refresh());
      return;
    }
    if (index == 0) {
      Navigator.of(context).popUntil((route) => route.isFirst);
      return;
    }
    if (index == 6) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const ChannelsPage()),
      );
      return;
    }
    final next = viewerSourceAt(index);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(builder: (_) => SourceBrowserPage(source: next)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // Keep the source search/filter header below the Android status bar,
      // including when the app uses edge-to-edge system navigation.
      // The Channels tab already gets this inset from its AppBar.
      body: SafeArea(
        top: true,
        bottom: false,
        child: AnimatedBuilder(
          animation: _feed,
          builder: (_, _) {
            if (_feed.loading && !_feed.hasData) {
              return _SourceLoading(title: title);
            }
            if (_feed.error != null && !_feed.hasData) {
              return _StateView(
                title: viewerText(context, '$title unavailable', '$title ဖွင့်မရပါ'),
                text: source == 'fawa'
                    ? viewerText(context,
                        'Fawa website or source API is unreachable. Refresh later.',
                        'Fawa website/API ဖွင့်မရပါ။ နောက်မှ ပြန်စမ်းပါ။')
                    : viewerText(context,
                        'Network temporarily unavailable. Refresh to retry backup routes.',
                        'အင်တာနက် ယာယီ မရပါ။ ပြန်စမ်းပါ။'),
                onRefresh: _refresh,
                retryLabel: viewerText(context, 'Retry', 'ပြန်စမ်းမယ်'),
              );
            }

            // A failed refresh may retain the last visible feed. Do not show
            // fixtures that became stale while the source was unreachable.
            final allMatches = (_feed.data ?? const <Map<String, dynamic>>[])
                .where((row) => !_stale(row))
                .toList();
            if (allMatches.isEmpty) {
              final hasFilters = _query.trim().isNotEmpty || _league != null;
              // V3-22: filter header stays visible so a saved query can
              // always be cleared from the empty state.
              return Column(children: [
                SourceMatchFilters(
                  controller: _searchController,
                  todayOnly: _todayOnly,
                  league: _league,
                  leagues: const [],
                  visibleCount: 0,
                  showDateChoices: source != 'yyzb' && source != 'fawa',
                  onRefresh: _refresh,
                  onQueryChanged: _onQueryChanged,
                  onTodayChanged: (value) =>
                      setState(() => _todayOnly = value),
                  onLeagueChanged: (value) =>
                      setState(() => _league = value),
                ),
                if (hasFilters)
                  TextButton(
                    onPressed: _clearFilters,
                    child: Text(viewerText(
                        context, 'Clear filters', 'filter ရှင်းမယ်')),
                  ),
                Expanded(child: _StateView(
                title: viewerText(context, 'No $title matches', '$title ပွဲ မရှိပါ'),
                text: hasFilters
                    ? viewerText(context,
                        'This source returned no matches. Your search/filter is still saved and will apply when matches return.',
                        'ဒီ source မှ ပွဲမရပါ။ ရှာဖွေမှု သိမ်းထားပြီး ပွဲပြန်ရလျှင် အသုံးပြုမည်။')
                    : viewerText(context,
                        'No matches are available from this source right now.',
                        'လောလောဆယ် ဒီ source မှ ပွဲမရှိပါ။'),
                onRefresh: _refresh,
                )),
              ]);
            }

            // YYZB mirrors its website's own football-room catalogue:
            // an actual streamer room is mandatory and there is no score-only
            // fallback view.
            final availableMatches = source == 'yyzb'
                ? allMatches
                      .where(
                        (row) => sourceMatchAnchors(row, source).isNotEmpty,
                      )
                      .toList()
                : allMatches;
            // V3-21: memoise filter+leagues across rebuilds.
            final memoKey =
                '$source|$_query|$_league|$_todayOnly|${availableMatches.length}'
                '|${DateTime.now().millisecondsSinceEpoch ~/ 60000}'
                '|${availableMatches.firstOrNull?['id']}|${availableMatches.lastOrNull?['id']}';
            final List<Map<String, dynamic>> matches;
            final List<String> leagues;
            if (identical(_memoData, _feed.data) &&
                _memoKey == memoKey &&
                _memoMatches != null) {
              matches = _memoMatches!;
              leagues = _memoLeagues!;
            } else {
              matches = filterSourceMatches(
                availableMatches,
                source: source,
                todayOnly: source == 'fawa' ? false : _todayOnly,
                query: _query,
                league: _league,
              );
              leagues = sourceMatchLeagues(availableMatches);
              _memoData = _feed.data;
              _memoKey = memoKey;
              _memoMatches = matches;
              _memoLeagues = leagues;
            }
            return RefreshIndicator(
              onRefresh: _refresh,
              child: CustomScrollView(
                controller: _listScroll,
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (_feed.error != null && _feed.hasData)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 5, 12, 3),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(viewerText(context, 'Offline • showing last available results', 'အင်တာနက်မရ • နောက်ဆုံးရလဒ်များ ပြထားသည်'),
                              style: const TextStyle(fontSize: 11)),
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: SourceMatchFilters(
                      controller: _searchController,
                      todayOnly: _todayOnly,
                      league: _league,
                      leagues: leagues,
                      visibleCount: matches.length,
                      showDateChoices: source != 'yyzb' && source != 'fawa',
                      onRefresh: _refresh,
                      onQueryChanged: _onQueryChanged,
                      onTodayChanged: (value) => setState(() {
                        _todayOnly = value;
                        _visibleLimit = 100;
                      }),
                      onLeagueChanged: (value) => setState(() {
                        _league = value;
                        _visibleLimit = 100;
                      }),
                    ),
                  ),
                  if (matches.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                source == 'yyzb' &&
                                        availableMatches.isEmpty &&
                                        allMatches.isNotEmpty
                                    ? viewerText(context,
                                        'Matches are listed, but no streamer rooms are ready yet.',
                                        'ပွဲစာရင်း ရှိသော်လည်း streamer room မရသေးပါ။')
                                    : viewerText(context,
                                        'No matches for these filters',
                                        'ဒီ filter နှင့် ကိုက်ညီသောပွဲ မတွေ့ပါ'),
                                textAlign: TextAlign.center,
                              ),
                            ),
                            const SizedBox(height: 6),
                            if (!(source == 'yyzb' &&
                                availableMatches.isEmpty &&
                                allMatches.isNotEmpty))
                              TextButton(
                                onPressed: _clearFilters,
                                child: Text(viewerText(
                                    context, 'Clear filters', 'filter ရှင်းမယ်')),
                              ),
                          ],
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(10, 6, 10, 16),
                      sliver: SliverList.separated(
                        itemCount: matches.length > _visibleLimit
                            ? _visibleLimit + 1
                            : matches.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 8),
                        itemBuilder: (_, index) {
                          if (index >= _visibleLimit) {
                            return OutlinedButton(
                              onPressed: () =>
                                  setState(() => _visibleLimit += 100),
                              child: Text(viewerText(context,
                                  'Load more matches', 'ပွဲ ထပ်ပြမယ်')),
                            );
                          }
                          final m = matches[index];
                          final live = _live(m);
                          final anchors = _anchors(m);
                          final ready = anchors.isNotEmpty;
                          final hasLineNotes = (m['source_line_notes'] as List?)?.isNotEmpty == true;
                          final instant = sourceMatchKickoff(m);
                          final time = instant == null
                              ? null
                              : myanmarTime(instant);

                          final scheduleLabel = sourceMatchScheduleLabel(m, source);

                          return PremiumMatchCard(
                            league: (m['league'] ?? 'Football').toString(),
                            homeName: (m['home_team'] ?? 'Home').toString(),
                            awayName: (m['away_team'] ?? 'Away').toString(),
                            homeLogo: repositoryLogoUrl(
                              (m['home_logo'] ?? m['home_logo_url'] ?? '')
                                  .toString(),
                            ),
                            awayLogo: repositoryLogoUrl(
                              (m['away_logo'] ?? m['away_logo_url'] ?? '')
                                  .toString(),
                            ),
                            kickoff: time,
                            timeLabel: scheduleLabel,
                            metaLabel: source == 'repository' && scheduleLabel != null
                                ? viewerText(context, 'Source time · Timezone unverified', 'Source အချိန် · timezone မသေချာပါ')
                                : [
                                    if (scoreLabel(m) != null &&
                                        !ViewerPreferences.instance.spoilerFree)
                                      scoreLabel(m)!,
                                    if (instant != null && !live &&
                                        kickoffCountdown(instant, DateTime.now()) != null)
                                      viewerText(
                                          context,
                                          'in ${kickoffCountdown(instant, DateTime.now())}',
                                          '${kickoffCountdown(instant, DateTime.now())} ကျန်'),
                                  ].join(' · ').isEmpty
                                    ? null
                                    : [
                                        if (scoreLabel(m) != null &&
                                            !ViewerPreferences.instance.spoilerFree)
                                          scoreLabel(m)!,
                                        if (instant != null && !live &&
                                            kickoffCountdown(instant, DateTime.now()) != null)
                                          viewerText(
                                              context,
                                              'in ${kickoffCountdown(instant, DateTime.now())}',
                                              '${kickoffCountdown(instant, DateTime.now())} ကျန်'),
                                      ].join(' · '),
                            timeZoneLabel: time == null ? '' : 'MMT',
                            isLive: live,
                            canWatch: ready || hasLineNotes,
                            actionLabel: source == 'soco'
                                ? (ready
                                      ? 'CHECK  •  ${anchors.length} ROOMS'
                                      : 'NO STREAM ROOMS YET')
                                : hasLineNotes ? 'VIEW LINES'
                                : ready
                                ? (anchors.length > 1
                                      ? 'WATCH  •  ${anchors.length} SOURCES'
                                      : 'WATCH')
                                : 'NOT READY',
                            onWatch: () => _watch(m),
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: PremiumBottomNav(
        selectedIndex: navIndex,
        onSelected: _select,
      ),
    );
  }
}

class _SourceLoading extends StatelessWidget {
  const _SourceLoading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest.withValues(alpha: .55),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: colors.outlineVariant.withValues(alpha: .24),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: colors.primary,
              ),
            ),
            const SizedBox(width: 12),
            Text(
              viewerText(context, 'Loading $title…', '$title ဖွင့်နေပါတယ်…'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}

class _StateView extends StatelessWidget {
  const _StateView({
    required this.title,
    required this.text,
    required this.onRefresh,
    this.retryLabel = 'Refresh',
  });

  final String title;
  final String text;
  final Future<void> Function() onRefresh;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.fromLTRB(24, 26, 24, 22),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .28),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Icon(
                  Icons.sports_soccer_outlined,
                  size: 29,
                  color: colors.primary,
                ),
              ),
              const SizedBox(height: 16),
              Semantics(
                liveRegion: true,
                child: Text(
                title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
                ),
              ),
              const SizedBox(height: 7),
              Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant, height: 1.35),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => onRefresh(),
                icon: const Icon(Icons.refresh_rounded),
                label: Text(retryLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
