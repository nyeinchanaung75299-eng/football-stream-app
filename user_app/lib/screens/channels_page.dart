import 'dart:async';
import '../error_logging.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import '../widgets/resilient_logo.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../channel_library.dart';
import '../analytics_service.dart';

import '../native_player.dart';
import '../network_endpoints.dart';
import '../playback_routes.dart';
import '../telegram_links.dart';
import '../public_guide_cache.dart';
import '../channel_match_search.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/hd_metered_guard.dart';
import 'home_page.dart';
import 'source_browser_page.dart';
import 'highlight_source_page.dart';
import '../viewer_navigation.dart';
import '../live_feed_controller.dart';
import '../viewer_tab_cache.dart';
import '../viewer_language.dart';
import '../viewer_helpers.dart';
import '../viewer_preferences.dart';
import '../viewer_connectivity.dart';
import '../voice_search.dart';
import '../myanmar_time.dart';

class ChannelsPage extends StatefulWidget {
  const ChannelsPage({super.key, this.active = true, this.onTabSelected});
  final bool active;
  final ValueChanged<int>? onTabSelected;
  @override
  State<ChannelsPage> createState() => _ChannelsPageState();
}

class _ChannelsPageState extends State<ChannelsPage>
    with WidgetsBindingObserver {
  Timer? _guideClock;
  bool _foreground = true;
  List<dynamic> _guideRows = const [];
  static final PublicGuideCache<Map<String, dynamic>> _guideCache =
      PublicGuideCache<Map<String, dynamic>>();
  static const _savedCatalogKey = 'viewer_public_channel_catalog_v2';
  static const _savedCatalogAge = Duration(hours: 24);
  static final _edgeCatalogUrl = Uri.parse('$channelEdgeBase/channels');
  int _guideEpoch = 0;
  DateTime? _epgLoadedAt;
  int _watchGeneration = 0;
  final search = TextEditingController();
  late Future<List<Map<String, dynamic>>> catalog;
  List<Map<String, dynamic>>? _lastChannels;
  late final ScrollController _channelScroll;
  String? _openingChannel;
  String selectedGroup = '\u0000all'; // V2-15 sentinel, not a group name
  Map<String, int> groupPositions = const {};
  Map<String, String> nextFootball = const {};
  Map<String, List<Map<String, dynamic>>> footballProgrammes = const {};
  List<Map<String, dynamic>> matchChoices = const [];
  String? selectedMatchId;
  Set<String> epgLinkedIds = const {};
  bool guideLoaded = false;
  final library = ChannelLibrary.instance;
  String libraryFilter = 'all';
  String _sortMode = 'default'; // F2#52 default|az|recent
  // V25: debounced search + memoised per-channel search results.
  Timer? _searchDebounce;
  String _appliedSearch = '';
  final Map<String, bool> _searchMemo = {};
  // V25: memoised group counts/order for the current catalog identity.
  List<Map<String, dynamic>>? _groupMemoRows;
  Map<String, int> _groupMemoCounts = const {};
  List<String> _groupMemoOrder = const [];
  Map<String, int> _groupMemoPositions = const {};
  String _filteredMemoKey = '';
  List<MapEntry<String, List<Map<String, dynamic>>>>? _filteredMemo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final ui = ViewerTabCache.channelUi;
    selectedGroup = ui.group == 'All' ? '\u0000all' : ui.group;
    selectedMatchId = ui.matchId;
    libraryFilter = ui.libraryFilter;
    search.text = ui.search;
    _appliedSearch = ui.search;
    _channelScroll = ScrollController(initialScrollOffset: ui.scrollOffset);
    _lastChannels = ViewerTabCache.channelRows;
    groupPositions = ViewerTabCache.channelGroups;
    matchChoices = ViewerTabCache.channelMatches;
    // Show the last successful channel list immediately. A stale list stays
    // visible while a refresh races the same Cloudflare/Vercel routes.
    catalog = _lastChannels == null ? load() : Future.value(_lastChannels!);
    final refreshStale =
        _lastChannels != null && !ViewerTabCache.channelsFresh();
    if (refreshStale) {
      unawaited(refresh(silent: true));
    }
    if (_lastChannels == null) {
      // Safari may discard the Flutter app's in-memory cache on reload.
      // Paint a recent public catalogue while the live routes revalidate.
      unawaited(_restoreSavedCatalog());
    }
    // Channel logos are lazy Image widgets; fetch guide/fixture metadata
    // only after the first channel frame can paint, never on Viewer startup.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (refreshStale) return; // refresh() already started all three.
      if (!ViewerTabCache.channelGroupsFresh) unawaited(_loadGroupPositions());
      unawaited(_loadChannelEpg());
      if (!ViewerTabCache.channelMatchesFresh) unawaited(_loadMatchChoices());
    });
    library.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  /// Optional football-only EPG summary. Its failure never blocks channels.
  Future<void> _loadChannelEpg({bool refresh = false}) async {
    final generation = ++_guideEpoch;
    try {
      final now = DateTime.now().toUtc();
      final today = now.add(const Duration(hours: 6, minutes: 30));
      final date =
          '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
      final data = await _guideCache.load(
        date,
        () => request('/tv-schedule?date=$date&days=2'),
        refresh: refresh,
      );
      if (!mounted || generation != _guideEpoch) return;
      _guideRows = data['channels'] as List? ?? const [];
      _epgLoadedAt = DateTime.now();
      _guideEpoch++; // V-7: memo invalidates when EPG finishes loading
      _searchMemo.clear();
      _rebuildGuide();
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      // Keep channel grid interactive when guide or relay is offline.
    }
  }

  @override
  void didUpdateWidget(covariant ChannelsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) { _guideClock?.cancel(); }
    if (widget.active && !oldWidget.active) {
      _rebuildGuide();
      if (!ViewerTabCache.channelsFresh()) unawaited(refresh(silent: true));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _guideClock?.cancel();
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground && widget.active) {
      _rebuildGuide();
      // V3-27: resume refetches EPG only when stale.
      if (_epgLoadedAt == null ||
          DateTime.now().difference(_epgLoadedAt!) >
              const Duration(minutes: 10)) {
        unawaited(_loadChannelEpg());
      }
    }
  }

  void _rebuildGuide() {
    if (!mounted) return;
    final now = DateTime.now().toUtc();
    final result = <String, String>{};
    final football = <String, List<Map<String, dynamic>>>{};
    final linked = <String>{};
    var nextBoundary = const Duration(minutes: 1);
    for (final raw in _guideRows) {
      if (raw is! Map || raw['matchedEPG'] != true) continue;
      final id = raw['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      linked.add(id);
      for (final item in (raw['programmes'] as List? ?? const [])) {
        if (item is! Map) continue;
        final title = (item['title'] ?? item['subtitle'] ?? '').toString();
        final extra = (item['description'] ?? '').toString();
        if (!currentFootballProgramme(item, now: now)) continue;
        final ms = (item['start'] as num?)?.toInt();
        if (ms == null) continue;
        final start = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        if (start.isBefore(now.subtract(const Duration(hours: 3)))) continue;
        for (final key in ['start', 'end']) {
          final boundaryMs = (item[key] as num?)?.toInt();
          if (boundaryMs == null) continue;
          final until = DateTime.fromMillisecondsSinceEpoch(boundaryMs,
                  isUtc: true)
              .difference(now);
          if (until > Duration.zero && until < nextBoundary) {
            nextBoundary = until;
          }
        }
        final label = title.isNotEmpty ? title : extra;
        final live = !start.isAfter(now);
        result.putIfAbsent(id, () => '${live ? 'LIVE' : 'NEXT'} • $label');
        football.putIfAbsent(id, () => []).add(Map<String, dynamic>.from(item));
      }
    }
    // V25: skip the whole-grid setState when nothing visible changed.
    String signature(Map<String, List<Map<String, dynamic>>> map) => map.entries
        .map((e) => '${e.key}:${e.value.map((p) => '${p['start']}-${p['end']}-${p['title']}').join(',')}')
        .join('|');
    final unchanged = guideLoaded &&
        result.length == nextFootball.length &&
        linked.length == epgLinkedIds.length &&
        result.entries.every((e) => nextFootball[e.key] == e.value) &&
        signature(football) == signature(footballProgrammes);
    if (!unchanged) {
      _searchMemo.clear();
      setState(() {
        nextFootball = result;
        footballProgrammes = football;
        epgLinkedIds = linked;
        guideLoaded = true;
      });
    }
    _guideClock?.cancel();
    final delay = nextBoundary;
    if (!_foreground || !widget.active) return;
    _guideClock = Timer(
      delay + const Duration(milliseconds: 20),
      _rebuildGuide,
    );
  }

  Future<void> _loadMatchChoices({bool force = false}) async {
    if (!force && ViewerTabCache.channelMatchesFresh) {
      if (mounted) setState(() => matchChoices = ViewerTabCache.channelMatches);
      return;
    }
    try {
      // V12: reuse the Home feed's /matches result when fresh.
      final shared = force ? null : ViewerTabCache.freshHomeMatches;
      final data = shared != null
          ? <String, dynamic>{'matches': shared}
          : await request('/matches');
      final earliest = DateTime.now().toUtc().subtract(
        const Duration(hours: 4),
      );
      final matches =
          (data['matches'] as List? ?? const [])
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .where((m) {
                final time = DateTime.tryParse('${m['kickoff_at'] ?? ''}');
                return m['id'] != null &&
                    m['is_finished'] != true &&
                    time != null &&
                    !time.isBefore(earliest);
              })
              .toList()
            ..sort(
              (a, b) => '${a['kickoff_at']}'.compareTo('${b['kickoff_at']}'),
            );
      ViewerTabCache.rememberChannelMatches(matches);
      if (mounted) {
        setState(() {
          matchChoices = matches;
          if (!matches.any((m) => m['id'].toString() == selectedMatchId)) {
            selectedMatchId = null;
          }
        });
      }
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      /* Channel and team search remain usable without fixtures. */
    }
  }

  Future<void> _loadGroupPositions({bool force = false}) async {
    if (!force && ViewerTabCache.channelGroupsFresh) {
      if (mounted) {
        setState(() => groupPositions = ViewerTabCache.channelGroups);
      }
      return;
    }
    try {
      // Read public category metadata through the resolved Supabase relay.
      // If that relay is unavailable, the channel catalog still works.
      final rows = await Supabase.instance.client
          .from('channel_group_order')
          .select('category,position')
          .order('position')
          .timeout(const Duration(seconds: 7));
      final positions = {
        for (final row in rows)
          row['category'].toString(): (row['position'] as num).toInt(),
      };
      ViewerTabCache.rememberChannelGroups(positions);
      if (mounted) setState(() => groupPositions = positions);
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      // Keep default category order when its metadata can't be loaded.
    }
  }

  @override
  void dispose() {
    _guideClock?.cancel();
    _searchDebounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    ViewerTabCache.channelUi = ViewerChannelsUiState(
      search: search.text,
      group: selectedGroup,
      matchId: selectedMatchId,
      libraryFilter: libraryFilter,
      scrollOffset: _channelScroll.hasClients
          ? _channelScroll.offset
          : ViewerTabCache.channelUi.scrollOffset,
    );
    _channelScroll.dispose();
    search.dispose();
    super.dispose();
  }

  bool matchesSearch(Map<String, dynamic> row) {
    final memoKey =
        '${row['id']}\u0000$_appliedSearch\u0000${selectedMatchId ?? ''}';
    final memo = _searchMemo[memoKey];
    if (memo != null) return memo;
    final result = _matchesSearch(row);
    if (_searchMemo.length > 2000) _searchMemo.clear();
    _searchMemo[memoKey] = result;
    return result;
  }

  bool _matchesSearch(Map<String, dynamic> row) {
    final programmes =
        footballProgrammes[row['id']?.toString()] ??
        const <Map<String, dynamic>>[];
    if (!channelMatchesProgrammeQuery(row, programmes, _appliedSearch)) {
      return false;
    }
    if (selectedMatchId == null) return true;
    final match = matchChoices
        .where((m) => m['id'].toString() == selectedMatchId)
        .firstOrNull;
    return match != null &&
        programmes.any((p) => programmeCoversMatch(p, match));
  }

  Future<Map<String, dynamic>> request(
    String path, {
    Duration timeout = const Duration(seconds: 7),
    bool viaVercel = false,
    String? expectedChannelList,
  }) async {
    // V1: Cloudflare/independent first, Vercel gated last (and only for
    // catalog/stream lists). A recently verified Vercel route may lead.
    final ordered = publicApiBases();
    // IMP-A7: a retry must not jump straight to Vercel. Vercel stays
    // gated last behind every regular route (pending check below).
    final bases = viaVercel
        ? [
            ...ordered.where((base) => base != vercelBackupBase),
            vercelBackupBase,
          ]
        : expectedChannelList != null
        ? ordered
        : ordered.where((base) => base != vercelBackupBase).toList();
    final result = Completer<Map<String, dynamic>>();
    Object? lastError;
    var next = 0;
    var pending = 0;

    void startNext() {
      if (result.isCompleted || next >= bases.length) return;
      // Wait for all regular routes before using the relay for Channels.
      if (bases[next] == vercelBackupBase && pending != 0) return;
      final base = bases[next++];
      pending++;
      () async {
        try {
          final response = await http
              .get(Uri.parse('$base$path'), headers: publicApiHeaders(base))
              .timeout(timeout);
          if (response.statusCode != 200) {
            rememberPublicApiFailure(base, response.statusCode);
            throw StateError('HTTP ${response.statusCode}');
          }
          final decoded = jsonDecode(response.body);
          if (decoded is! Map ||
              decoded['ok'] != true ||
              (expectedChannelList != null &&
                  decoded[expectedChannelList] is! List)) {
            throw const FormatException('Invalid channel response');
          }
          if (!result.isCompleted) {
            rememberVerifiedPublicApiBase(base);
            result.complete(Map<String, dynamic>.from(decoded));
          }
        } catch (error) {
          lastError = error;
        } finally {
          pending--;
          if (!result.isCompleted) {
            // A failed route should not delay the next candidate.
            if (next < bases.length) startNext();
            if (next == bases.length && pending == 0) {
              result.completeError(
                StateError('Channel service unavailable: $lastError'),
              );
            }
          }
        }
      }();
    }

    startNext();
    final hedge = Timer.periodic(const Duration(milliseconds: 1800), (timer) { // V3-3
      if (result.isCompleted || next >= bases.length) {
        timer.cancel();
      } else {
        startNext();
      }
    });
    try {
      return await result.future;
    } finally {
      hedge.cancel();
    }
  }

  String? _lastCatalogEncoded;

  Future<void> _saveChannelCatalog(List<Map<String, dynamic>> rows) async {
    try {
      // V35: allowlisted fields with checked values only. A signed or
      // token-bearing image_url is never persisted.
      // V32: skip the write when the catalog content is unchanged.
      final channels = [
        for (final row in rows.take(2000))
          if (_validChannelId(row['id']))
            {
              'id': row['id'].toString(),
              'name': _boundedText(row['name'], 120),
              'category': _boundedText(row['category'], 80),
              'image_url': _persistableImageUrl(row['image_url']),
            },
      ];
      final contentKey = jsonEncode(channels);
      final prefs = await SharedPreferences.getInstance();
      if (contentKey == _lastCatalogEncoded) {
        // V-26: refresh saved_at (throttled) for unchanged content.
        final raw = prefs.getString(_savedCatalogKey);
        final decoded = raw == null ? null : jsonDecode(raw);
        final saved = decoded is Map
            ? DateTime.tryParse(decoded['saved_at']?.toString() ?? '')
            : null;
        if (saved == null ||
            DateTime.now().toUtc().difference(saved.toUtc()) >
                const Duration(hours: 1)) {
          await prefs.setString(
            _savedCatalogKey,
            jsonEncode({
              'saved_at': DateTime.now().toUtc().toIso8601String(),
              'channels': channels,
            }),
          );
        }
        return;
      }
      final written = await prefs.setString(
        _savedCatalogKey,
        jsonEncode({
          'saved_at': DateTime.now().toUtc().toIso8601String(),
          'channels': channels,
        }),
      );
      if (written) _lastCatalogEncoded = contentKey;
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      // Cache is optional and must never block browsing or playback.
    }
  }

  static bool _validChannelId(Object? id) =>
      id != null && RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id.toString());

  static String _boundedText(Object? value, int max) {
    final text = value?.toString().trim() ?? '';
    return text.length <= max ? text : text.substring(0, max);
  }

  static String? _persistableImageUrl(Object? value) {
    final uri = Uri.tryParse(value?.toString() ?? '');
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    // Signed/token URLs must not be written to disk.
    const tokenParams = {'token', 'signature', 'sig', 'expires', 'key', 'auth'};
    if (uri.queryParameters.keys
        .any((key) => tokenParams.contains(key.toLowerCase()))) {
      return null;
    }
    return uri.toString();
  }

  Future<void> _restoreSavedCatalog() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_savedCatalogKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['channels'] is! List) return;
      final saved = DateTime.tryParse(decoded['saved_at']?.toString() ?? '');
      // V35: reject future timestamps as well as expired snapshots.
      if (saved == null ||
          saved.toUtc().isAfter(DateTime.now().toUtc()) ||
          DateTime.now().toUtc().difference(saved.toUtc()) > _savedCatalogAge) {
        return;
      }
      final rows = (decoded['channels'] as List)
          .whereType<Map>()
          .where((item) => _validChannelId(item['id']))
          .take(2000)
          .map((item) => <String, dynamic>{
                'id': item['id'].toString(),
                'name': _boundedText(item['name'], 120),
                'category': _boundedText(item['category'], 80),
                'image_url': _persistableImageUrl(item['image_url']),
              })
          .toList();
      if (!mounted || _lastChannels != null) return;
      ViewerTabCache.seedStaleChannelsIfMissing(rows);
      setState(() {
        _lastChannels = rows;
      });
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      // Missing/corrupt or expired snapshots are treated as cache misses.
    }
  }

  Future<Map<String, dynamic>?> _loadEdgeCatalog() async {
    try {
      final response = await http
          .get(_edgeCatalogUrl, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(milliseconds: 1200));
      if (response.statusCode != 200) return null;
      final data = jsonDecode(response.body);
      if (data is Map && data['ok'] == true && data['channels'] is List) {
        // V12: empty edge list is never authoritative; stale stamp rejects.
        if ((data['channels'] as List).isEmpty) return null;
        final stamp = DateTime.tryParse(
            '${data['updated_at'] ?? data['generated_at'] ?? ''}');
        if (stamp != null &&
            DateTime.now().toUtc().difference(stamp.toUtc()) >
                const Duration(hours: 1)) {
          return null;
        }
        return Map<String, dynamic>.from(data);
      }
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      // Fall back to the regular catalog routes if the edge cache fails.
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> load({
    bool force = false,
    bool bypassEdgeCache = false,
  }) async {
    final rows = await ViewerTabCache.loadChannels(() async {
      // V12: no serial third-party wait. Edge gets a 400ms grace, then
      // regular routes race it; validated non-empty edge may still win.
      Map<String, dynamic>? data;
      if (!bypassEdgeCache) {
        final edge = _loadEdgeCatalog();
        final grace = Completer<Map<String, dynamic>?>();
        final graceTimer = Timer(const Duration(milliseconds: 400), () {
          if (!grace.isCompleted) grace.complete(null);
        });
        data = await Future.any<Map<String, dynamic>?>([edge, grace.future]);
        graceTimer.cancel();
        data ??= await firstSuccessOrNull<Map<String, dynamic>>([
            edge,
            request('/channels', expectedChannelList: 'channels')
                .then<Map<String, dynamic>?>((value) => value),
          ]);
      }
      data ??= await request(
        '/channels',
        expectedChannelList: 'channels',
      );
      final fetched = (data['channels'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
        unawaited(_saveChannelCatalog(fetched)); // Even [] replaces an older snapshot.
      return fetched;
    }, force: force);
    if (mounted && !identical(_lastChannels, rows)) {
      setState(() => _lastChannels = rows); // Includes successful empty [].
    }
    return rows;
  }

  Future<void> refresh({bool silent = false}) async {
    if (!mounted) return;
    if (silent && ViewerTabCache.channelsFresh()) return;
    final fresh = load(force: !silent, bypassEdgeCache: !silent);
    setState(() {
      catalog = fresh;
    });
    try {
      await fresh;
      // V3-7: secondary loads only after catalog success, and only when
      // stale (manual refresh does not force all four loads).
      if (!ViewerTabCache.channelGroupsFresh) {
        unawaited(_loadGroupPositions());
      }
      unawaited(_loadChannelEpg(refresh: !silent));
      if (!ViewerTabCache.channelMatchesFresh) {
        unawaited(_loadMatchChoices());
      }
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      if (!silent && mounted) {
        final hasSavedChannels = _lastChannels?.isNotEmpty ?? false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              hasSavedChannels
                  ? viewerText(context,
                      'Network unavailable. Showing saved channel list.',
                      'အင်တာနက်မရပါ။ သိမ်းထားသော စာရင်း ပြထားသည်။')
                  : viewerText(
                      context, 'Network unavailable.', 'အင်တာနက် မရပါ။'),
            ),
          ),
        );
      }
    }
  }

  Future<void> watch(
    Map<String, dynamic> channel, {
    bool viaVercel = false,
  }) async {
    // V3-26: a new tap supersedes (cancels) a pending open instead of
    // disabling every channel until the first request settles.
    final generation = ++_watchGeneration;
    final watchTappedAtMs = DateTime.now().millisecondsSinceEpoch;
    FocusManager.instance.primaryFocus?.unfocus();
    final id = channel['id']?.toString() ?? '';
    if (!RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
      // Viewer-9: never fail silently on an invalid/unavailable channel.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(viewerText(context,
              'This channel is unavailable right now.',
              'ဒီချန်နယ် လောလောဆယ် မရပါ။')),
        ));
      }
      return;
    }
    setState(() => _openingChannel = id);
    try {
      // A stream-link request often needs an upstream service after the
      // metadata API replies. Give each route a bounded extra window.
      final data = await request(
        '/channels/$id/streams',
        viaVercel: viaVercel,
        expectedChannelList: 'streams',
        timeout: const Duration(seconds: 12),
      );
      unawaited(AnalyticsService.capture('stream sources loaded', properties: {
        'viewer_tab': 'channels',
        'resolution_ms': DateTime.now().millisecondsSinceEpoch - watchTappedAtMs,
        'count': (data['streams'] as List).length,
      }));
      final lines = (data['streams'] as List)
          .whereType<Map>()
          .map((raw) {
            final row = Map<String, dynamic>.from(raw);
            final url = row['stream_url']?.toString() ?? '';
            final uri = Uri.tryParse(url);
            if (uri == null ||
                uri.scheme != 'https' ||
                uri.host.isEmpty ||
                row['protected_proxy'] != true) {
              return null;
            }
            return <String, dynamic>{
              'id': row['id']?.toString(),
              'label': row['label']?.toString() ?? 'Server',
              'url': url,
              'streamType': row['stream_type']?.toString() ?? 'auto',
              'keyId': row['key_id']?.toString() ?? '',
              'keyData': row['key_data']?.toString() ?? '',
              'hasClearKey': row['has_clearkey'] == true,
              'clearkeyLicenseUrl':
                  row['clearkey_license_url']?.toString() ?? '',
              'portraitStart': true,
              'healthStatus': row['health_status']?.toString() ?? 'unknown',
              'resolution': row['resolution']?.toString() ?? '',
            };
          })
          .whereType<Map<String, dynamic>>()
          .toList();
      // V25/B1#3: rank lines (healthy/HLS first, data-saver aware).
      final ranked = rankLines(lines,
          preferLowData: ViewerPreferences.instance.dataSaver ||
              (ViewerPreferences.instance.wifiOnlyHd &&
                  viewerConnectivityCached().metered));
      lines
        ..clear()
        ..addAll(ranked);
      // No second sort: Dart sort is unstable and would discard the
      // quality/data-saver ranking rankLines just computed.
      if (!mounted || generation != _watchGeneration) return;
      if (lines.isEmpty) {
        // V25: say so when lines exist but none is a protected proxy line,
        // instead of silently dropping them.
        final rawCount = (data['streams'] as List).length;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(rawCount > 0
                ? viewerText(context,
                    'Lines exist but none can play on this connection yet.',
                    'လိုင်းရှိသော်လည်း ဒီချိတ်ဆက်မှုဖြင့် မဖွင့်နိုင်သေးပါ။')
                : viewerText(context, 'No active stream line for this channel.', 'ဒီချန်နယ်အတွက် လိုင်း မရှိပါ။')),
          ),
        );
        return;
      }
      final playerLines = playbackSources(
        lines,
        useVercel: null, // IMP-A7: gated route choice, never forced Vercel
        // Non-DRM lines need no Vercel recovery route; DRM/ClearKey lines
        // keep it so no-VPN playback can still reach the license POST.
        fallbackForDrmOnly: true,
        preferResponseRoute: true,
        viewerTab: 'channels',
      );
      NativePlayer.prewarm(sources: playerLines);
      var selectedIndex = 0;
      if (playerLines.length > 1 && !ViewerPreferences.instance.autoBestLine) {
        // Loading is done; don't spin behind the chooser sheet.
        if (mounted) setState(() => _openingChannel = null);
        // V3-26: let the user pick when several lines exist.
        final picked = await showModalBottomSheet<int>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Text(
                    viewerText(sheet, 'Choose line', 'လိုင်း ရွေးပါ'),
                    style: const TextStyle(
                        fontSize: 17, fontWeight: FontWeight.w900),
                  ),
                ),
                for (var i = 0; i < playerLines.length; i++)
                  ListTile(
                    minTileHeight: 48,
                    leading: const Icon(Icons.live_tv_rounded, size: 20),
                    title: Text(
                        (playerLines[i]['label'] ?? 'Server').toString()),
                    subtitle: Text([
                      if (i == 0)
                        viewerText(sheet, 'Recommended', 'အကြံပြုထားသည်'),
                      ...lineTags(
                        label: (playerLines[i]['label'] ?? '').toString(),
                        resolution:
                            (playerLines[i]['resolution'] ?? '').toString(),
                        streamType:
                            (playerLines[i]['streamType'] ?? 'auto').toString(),
                      ),
                      if ((playerLines[i]['healthStatus'] ?? '')
                              .toString()
                              .isNotEmpty)
                        (playerLines[i]['healthStatus']).toString(),
                    ].join(' · ')),
                    onTap: () => Navigator.pop(sheet, i),
                  ),
              ],
            ),
          ),
        );
        if (picked == null || !mounted || generation != _watchGeneration) {
          return;
        }
        selectedIndex = picked;
      }
      if (!await confirmHdOnMetered(context,
              resolution: playerLines[selectedIndex]['resolution'] ?? playerLines[selectedIndex]['label']) ||
          !mounted ||
          generation != _watchGeneration) {
        return;
      }
      // Viewer-38b: record in Recently Watched only after the player
      // opens successfully, not before.
      await NativePlayer.open(
        context: context,
        sources: playerLines,
        selectedIndex: selectedIndex,
        title: channel['name']?.toString() ?? 'Channel',
        matchId: id,
        watchTappedAtMs: watchTappedAtMs,
      );
      unawaited(library.recordRecent(id).catchError((Object e, StackTrace s) { logCaughtError('record recent channel', e, s); }));
      unawaited(ViewerPreferences.instance.recordWatched(
          title: channel['name']?.toString() ?? 'Channel', channelId: id));
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      if (mounted && generation == _watchGeneration) {
        // Do not expose upstream URLs, auth tokens or internal error strings.
        // V25: retry target/label follow the route already used. When the
        // relay was already tried (or VPN is on, so Cloudflare is the
        // preferred route), retry the normal route instead of forcing
        // another Vercel request.
        final retryViaVercel = !viaVercel && VpnRoute.active != true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context,
                'Channel connection failed. Check the network and retry.',
                'ချိတ်ဆက်မှု မအောင်မြင်ပါ။ ပြန်စမ်းပါ။')),
            action: SnackBarAction(
              label: retryViaVercel
                  ? viewerText(context, 'OTHER CONNECTION', 'အခြား ချိတ်ဆက်မှု')
                  : viewerText(context, 'RETRY', 'ပြန်စမ်းမယ်'),
              onPressed: () =>
                  unawaited(watch(channel, viaVercel: retryViaVercel)),
            ),
          ),
        );
      }
    } finally {
      if (mounted && generation == _watchGeneration) {
        setState(() => _openingChannel = null);
      }
    }
  }

  String _matchChoiceLabel(Map<String, dynamic> match) {
    final kickoff = DateTime.tryParse('${match['kickoff_at'] ?? ''}');
    final league = (match['league'] ?? '').toString().trim();
    return [
      '${match['home_team']} vs ${match['away_team']}',
      if (league.isNotEmpty) league,
      if (kickoff != null) myanmarLabel(kickoff),
    ].join(' · ');
  }

  // V-23: searchable match picker with league + MMT time.
  Future<void> _pickMatch() async {
    var query = '';
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setSheetState) {
          final needle = query.trim().toLowerCase();
          final choices = matchChoices.where((m) =>
              needle.isEmpty ||
              _matchChoiceLabel(m).toLowerCase().contains(needle)).toList();
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(sheet).height * 0.7,
              child: Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: TextField(
                    autofocus: true,
                    decoration: InputDecoration(
                      hintText: viewerText(sheet, 'Search matches', 'ပွဲ ရှာရန်'),
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) => setSheetState(() => query = v),
                  ),
                ),
                Expanded(
                  child: ListView(children: [
                    ListTile(
                      minTileHeight: 48,
                      title: Text(viewerText(sheet, 'All matches', 'ပွဲ အားလုံး')),
                      onTap: () => Navigator.pop(sheet, 'all'),
                    ),
                    for (final match in choices)
                      ListTile(
                        minTileHeight: 48,
                        title: Text('${match['home_team']} vs ${match['away_team']}',
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(_matchChoiceLabel(match),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () =>
                            Navigator.pop(sheet, match['id'].toString()),
                      ),
                  ]),
                ),
              ]),
            ),
          );
        },
      ),
    );
    if (picked == null || !mounted) return;
    final prevSearch = search.text;
    final prevGroup = selectedGroup;
    final prevLibrary = libraryFilter;
    final hadFilters = prevSearch.isNotEmpty ||
        prevGroup != '\u0000all' ||
        prevLibrary != 'all';
    setState(() {
      selectedMatchId = picked == 'all' ? null : picked;
      selectedGroup = '\u0000all';
      libraryFilter = 'all';
      search.clear();
      _appliedSearch = '';
    });
    if (hadFilters && picked != 'all' && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(viewerText(context, 'Filters cleared for this match.',
            'ဒီပွဲအတွက် filter များ ရှင်းလိုက်သည်။')),
        action: SnackBarAction(
          label: viewerText(context, 'Undo', 'ပြန်ထားမယ်'),
          onPressed: () {
            if (!mounted) return;
            setState(() {
              search.text = prevSearch;
              _appliedSearch = prevSearch;
              selectedGroup = prevGroup;
              libraryFilter = prevLibrary;
              selectedMatchId = null;
            });
          },
        ),
      ));
    }
  }

  void navigate(int index) {
    if(index!=6 && widget.onTabSelected!=null){widget.onTabSelected!(index);return;}
    if(index==7){Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder:(_)=>const HighlightsSourcePage()));return;}
    ViewerTabCache.channelUi = ViewerChannelsUiState(
      search: search.text,
      group: selectedGroup,
      matchId: selectedMatchId,
      libraryFilter: libraryFilter,
      scrollOffset: _channelScroll.hasClients
          ? _channelScroll.offset
          : ViewerTabCache.channelUi.scrollOffset,
    );
    if (index == 6) {
      unawaited(refresh());
      return;
    }
    if (index == 0) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const HomePage()),
      );
      return;
    }
    final source = viewerSourceAt(index);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => SourceBrowserPage(source: source),
      ),
    );
  }

  Future<void> _channelAction(
    String action,
    Map<String, dynamic> channel,
  ) async {
    final id = channel['id']?.toString() ?? '';
    if (id.isEmpty || id == 'null') return;
    try {
      if (action == 'vercel') {
        await watch(channel, viaVercel: true);
        return;
      }
      if (action == 'favorite') {
        await library.toggleFavorite(id);
        if (mounted) setState(() {});
      } else if (action == 'remove_recent') {
        await library.removeRecent(id);
        if (mounted) setState(() {});
      } else if (action == 'clear_recent') {
        await library.clearRecent();
        if (mounted) setState(() {});
      } else {
        final reportUri = telegramReportUri(id);
        if (reportUri == null) throw StateError('Invalid report link');
        final opened = await launchUrl(
          reportUri,
          mode: LaunchMode.externalApplication,
        );
        if (!opened) throw StateError('Telegram unavailable');
      }
    } catch (error, stack) {
      logCaughtError('channels_page', error, stack);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context, 'Could not complete this action. Please try again.', 'လုပ်ဆောင်မရပါ။ ပြန်စမ်းပါ။')),
          ),
        );
      }
    }
  }

  Widget _initialsAvatar(String title) => CircleAvatar(
        radius: 26,
        child: Text(nameInitials(title),
            style: const TextStyle(fontWeight: FontWeight.w900)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    // Bottom navigation already identifies Channels; no duplicate title.
    appBar: AppBar(
      toolbarHeight: 0,
      automaticallyImplyLeading: false,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(62),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 5),
          child: SizedBox(
            height: 52,
            child: TextField(
              controller: search,
              onChanged: (value) {
                // V25: debounce; rebuilding the grid + programme scans on
                // every keystroke janks low-end phones.
                _searchDebounce?.cancel();
                _searchDebounce = Timer(
                  const Duration(milliseconds: 250),
                  () {
                    if (mounted) setState(() => _appliedSearch = value);
                  },
                );
              },
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.search,
              onSubmitted: (value) =>
                  ViewerPreferences.instance.recordSearch(value),
              decoration: InputDecoration(
                hintText: viewerText(context, 'Search channels, teams or matches', 'ချန်နယ်၊ အသင်း ရှာရန်'),
                prefixIcon: const Icon(Icons.search),
                // V3-24: suffix rebuilds alone, not the whole grid.
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: viewerText(
                          context, 'Voice search', 'အသံဖြင့် ရှာရန်'),
                      icon: const Icon(Icons.mic_rounded),
                      onPressed: () async {
                        final candidates = <String>{
                          for (final row in _lastChannels ??
                              const <Map<String, dynamic>>[]) ...[
                            '${row['name'] ?? ''}',
                            '${row['category'] ?? ''}',
                          ],
                          // Team names from the guide, so a misheard
                          // club resolves here too, not only channels.
                          for (final programmes
                              in footballProgrammes.values)
                            for (final programme in programmes.take(4))
                              '${programme['title'] ?? ''}',
                        };
                        final heard =
                            await VoiceSearch.recognizeQuery(candidates);
                        if (!context.mounted) return;
                        if (heard == null) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(
                            content: Text(VoiceSearch.failureMessage(
                                burmese: Localizations.localeOf(context)
                                        .languageCode ==
                                    'my')),
                          ));
                          return;
                        }
                        search.text = heard;
                        search.selection =
                            TextSelection.collapsed(offset: heard.length);
                        _searchDebounce?.cancel();
                        setState(() => _appliedSearch = heard);
                      },
                    ),
                    ValueListenableBuilder<TextEditingValue>(
                  valueListenable: search,
                  builder: (context, value, _) => value.text.isEmpty
                      ? IconButton(
                          tooltip: viewerText(context, 'Refresh channels',
                              'ချန်နယ်များ ပြန်ဖွင့်မယ်'),
                          onPressed: refresh,
                          icon: const Icon(Icons.refresh_rounded),
                        )
                      : IconButton(
                          tooltip: viewerText(
                              context, 'Clear search', 'ရှာဖွေမှု ရှင်းရန်'),
                          onPressed: () {
                            search.clear();
                            _searchDebounce?.cancel();
                            setState(() => _appliedSearch = '');
                          },
                          icon: const Icon(Icons.close),
                        ),
                    ),
                  ],
                ),
                isDense: true,
                filled: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: catalog,
      builder: (context, snapshot) {
        final rows = snapshot.hasData ? snapshot.data : _lastChannels;
        if (rows == null && !snapshot.hasError) {
          // F3#64 skeleton cards instead of a bare spinner.
          return Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              for (var i = 0; i < 4; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Container(
                    key: ValueKey('channel-skeleton-$i'),
                    height: 84,
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: .5),
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                ),
            ]),
          );
        }
        if (rows == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(viewerText(context,
                  'Channels could not load. Check your connection and retry.',
                  'ချန်နယ်များ ဖွင့်မရပါ။ အင်တာနက် စစ်ပြီး ပြန်စမ်းပါ။')),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: () => refresh(),
                  icon: const Icon(Icons.refresh),
                  label: Text(viewerText(context, 'Retry', 'ပြန်စမ်းမယ်')),
                ),
              ],
            ),
          );
        }
        String groupOf(Map<String, dynamic> row) {
          final value = row['category']?.toString().trim() ?? '';
          return value.isEmpty ? 'Other' : value;
        }

        // V25: memoise group counts/order per catalog identity instead of
        // recounting and re-sorting on every build (search keystrokes).
        if (!identical(_groupMemoRows, rows) ||
            !identical(_groupMemoPositions, groupPositions)) {
          final counts = <String, int>{};
          for (final row in rows) {
            final group = groupOf(row);
            counts[group] = (counts[group] ?? 0) + 1;
          }
          const groupPriority = <String>[
            'beIN Sports',
            'TNT Sports',
            'Fubo',
            'FanCode',
            'CazéTV',
            'Arena Sports',
            'FOX Sports',
            'D Sports',
            'TSN',
            'SporTV',
            'SPOTV',
            'Premiere',
            'Premier Sports',
          ];
          _groupMemoRows = rows;
          _groupMemoPositions = groupPositions;
          _groupMemoCounts = counts;
          _groupMemoOrder = counts.keys.toList()
            ..sort((a, b) {
              final ai = groupPriority.indexOf(a);
              final bi = groupPriority.indexOf(b);
              final ar = groupPositions[a] ?? (ai < 0 ? 999 : ai);
              final br = groupPositions[b] ?? (bi < 0 ? 999 : bi);
              return ar.compareTo(br) != 0 ? ar.compareTo(br) : a.compareTo(b);
            });
        }
        final groupCounts = _groupMemoCounts;
        final availableGroups = _groupMemoOrder;
        final activeGroup = selectedGroup == '\u0000all' ||
                groupCounts.containsKey(selectedGroup)
            ? selectedGroup
            : '\u0000all';
        // V3-24: memoise filtered/ordered groups across rebuilds.
        final filteredKey =
            '${identityHashCode(rows)}|$_appliedSearch|$activeGroup|'
            '$libraryFilter|$_sortMode|$selectedMatchId|$_guideEpoch|'
            '${library.favorites.join(',')}|${library.recent.join(',')}';
        final List<MapEntry<String, List<Map<String, dynamic>>>>
            orderedEntries;
        if (_filteredMemoKey == filteredKey && _filteredMemo != null) {
          orderedEntries = _filteredMemo!;
        } else {
          final groups = <String, List<Map<String, dynamic>>>{};
          for (final row in rows.where(matchesSearch)) {
            final id = row['id']?.toString() ?? '';
            if (libraryFilter == 'favorites' &&
                !library.favorites.contains(id)) {
              continue;
            }
            if (libraryFilter == 'recent' && !library.recent.contains(id)) {
              continue;
            }
            final category = groupOf(row);
            if (activeGroup != '\u0000all' && category != activeGroup) continue;
            groups
                .putIfAbsent(
                  libraryFilter == 'recent' ? 'Recently watched' : category,
                  () => [],
                )
                .add(row);
          }
          // F2#52 channel sort within each group.
          if (_sortMode == 'az') {
            for (final groupRows in groups.values) {
              groupRows.sort((a, b) => (a['name'] ?? '')
                  .toString()
                  .toLowerCase()
                  .compareTo((b['name'] ?? '').toString().toLowerCase()));
            }
          } else if (_sortMode == 'recent' || libraryFilter == 'recent') {
            final recentRank = <String, int>{
              for (var i = 0; i < library.recent.length; i++)
                library.recent[i]: i,
            };
            for (final groupRows in groups.values) {
              groupRows.sort(
                (a, b) => (recentRank[a['id']?.toString()] ?? 999)
                    .compareTo(recentRank[b['id']?.toString()] ?? 999),
              );
            }
          }
          final groupRank = <String, int>{
            for (var i = 0; i < availableGroups.length; i++)
              availableGroups[i]: i,
          };
          orderedEntries = groups.entries.toList()
            ..sort(
              (a, b) => (groupRank[a.key] ?? 999)
                  .compareTo(groupRank[b.key] ?? 999),
            );
          _filteredMemoKey = filteredKey;
          _filteredMemo = orderedEntries;
        }
        final groups = {
          for (final entry in orderedEntries) entry.key: entry.value,
        };
        return RefreshIndicator(
          onRefresh: refresh,
          child: CustomScrollView(
            controller: _channelScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (snapshot.hasError && _lastChannels != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                    child: Text(
                      viewerText(context,
                          'Offline • showing the last available channel list',
                          'အင်တာနက်မရ • နောက်ဆုံး စာရင်း ပြထားသည်'),
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 5),
                  child: Column(
                    children: [
                      // Compact channel and match filters share one row,
                      // rather than pushing the channel grid farther down.
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('viewer-group-$activeGroup'),
                              // V2-15: sentinel so a real group named
                              // 'All' cannot duplicate the All item value.
                              value: activeGroup,
                              isExpanded: true,
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                              decoration: InputDecoration(
                                labelText: viewerText(context, 'Channel group', 'ချန်နယ် အုပ်စု'),
                                labelStyle: TextStyle(fontSize: 11),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 10,
                                ),
                              ),
                              items: [
                                DropdownMenuItem(
                                  value: '\u0000all',
                                  child: Text(
                                    viewerText(context, 'All Channels', 'ချန်နယ် အားလုံး'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                                for (final group in availableGroups)
                                  DropdownMenuItem(
                                    value: group,
                                    child: Text(
                                      '$group (${groupCounts[group]})',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  setState(() => selectedGroup = value);
                                }
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: InkWell(
                              key: const ValueKey('viewer-match-picker'),
                              onTap: matchChoices.isEmpty ? null : _pickMatch,
                              child: InputDecorator(
                                decoration: InputDecoration(
                                  labelText: viewerText(context, 'Match', 'ပွဲ'),
                                  labelStyle: const TextStyle(fontSize: 11),
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 10,
                                  ),
                                  suffixIcon: const Icon(Icons.search, size: 18),
                                ),
                                child: Text(
                                  () {
                                    final match = matchChoices.where((m) =>
                                        m['id'].toString() == selectedMatchId).firstOrNull;
                                    if (match == null) {
                                      return viewerText(context, 'All matches', 'ပွဲ အားလုံး');
                                    }
                                    return _matchChoiceLabel(match);
                                  }(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (guideLoaded &&
                          (_appliedSearch.trim().isNotEmpty ||
                              selectedMatchId != null))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            viewerText(context,
                                'Team and match search uses verified football EPG. Channels without a guide can still be found by channel name.',
                                'အသင်း/ပွဲ ရှာဖွေမှုက EPG ကို သုံးသည်။ Guide မရှိသော ချန်နယ်ကို နာမည်ဖြင့် ရှာနိုင်သည်။'),
                            style: const TextStyle(fontSize: 11),
                          ),
                        ),
                      // V25: group choice lives in the dropdown above; the
                      // duplicate chip row only pushed the grid down.
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final entry in {
                            'favorites': viewerText(
                                context, 'Favorites', 'အကြိုက်ဆုံး'),
                            'recent': viewerText(context,
                                'Recently watched', 'မကြာသေးမီက ကြည့်ခဲ့သည်'),
                          }.entries)
                            FilterChip(
                              label: Text(entry.value),
                              selected: libraryFilter == entry.key,
                              onSelected: (selected) => setState(() {
                                libraryFilter = selected ? entry.key : 'all';
                                selectedGroup = '\u0000all';
                              }),
                            ),
                          FilterChip(
                            label: Text(viewerText(context, 'A-Z', 'A-Z')),
                            selected: _sortMode == 'az',
                            onSelected: (selected) => setState(
                                () => _sortMode = selected ? 'az' : 'default'),
                          ),
                          FilterChip(
                            label: Text(viewerText(
                                context, 'Recent first', 'မကြာသေးမီ အရင်')),
                            selected: _sortMode == 'recent',
                            onSelected: (selected) => setState(() =>
                                _sortMode = selected ? 'recent' : 'default'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (groups.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              rows.isEmpty
                                  ? viewerText(context,
                                      'No published channels yet.',
                                      'ချန်နယ်များ မရှိသေးပါ။')
                                  : libraryFilter == 'favorites'
                                      ? viewerText(context,
                                          'No favorites yet. Open a channel menu and choose Add favorite.',
                                          'အကြိုက်ဆုံး မရှိသေးပါ။ ချန်နယ် menu မှ Add favorite ရွေးပါ။')
                                      : libraryFilter == 'recent' &&
                                              library.recent.isEmpty
                                          ? viewerText(context,
                                              'Nothing watched yet. Channels you open will appear here.',
                                              'ကြည့်ထားတာ မရှိသေးပါ။ ဖွင့်သောချန်နယ်များ ဒီမှာ ပေါ်မည်။')
                                          : viewerText(context,
                                              'No matching channels.',
                                              'ကိုက်ညီသော ချန်နယ် မတွေ့ပါ။'),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: rows.isEmpty ? () => refresh() : () {
                            search.clear();
                            setState(() {
                              _appliedSearch = '';
                              selectedGroup = '\u0000all';
                              libraryFilter = 'all';
                              selectedMatchId = null;
                            });
                          },
                          child: Text(rows.isEmpty
                              ? viewerText(context, 'Refresh channels', 'ပြန်စမ်းမယ်')
                              : viewerText(context, 'Clear search and filters', 'ရှာဖွေမှုနှင့် filter ရှင်းမယ်')),
                        ),
                        if (libraryFilter == 'recent' &&
                            library.recent.isNotEmpty)
                          TextButton(
                            onPressed: () async {
                              await library.clearRecent();
                              if (mounted) setState(() {});
                            },
                            child: Text(viewerText(context,
                                'Clear watch history', 'ကြည့်မှတ်တမ်း ရှင်းမယ်')),
                          ),
                      ],
                    ),
                  ),
                ),
              for (final group in orderedEntries) ...[
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
                  sliver: SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        '${group.key} (${group.value.length})',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  sliver: SliverGrid.builder(
                    gridDelegate:
                        SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 220,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 12,
                          mainAxisExtent: 176 *
                              MediaQuery.textScalerOf(context)
                                  .scale(1)
                                  .clamp(1.0, 2.2),
                        ),
                    itemCount: group.value.length,
                    itemBuilder: (context, index) {
                      final channel = group.value[index];
                      final image = channel['image_url']?.toString() ?? '';
                      final title = channel['name']?.toString() ?? 'Channel';
                      final opening = _openingChannel != null &&
                          _openingChannel == channel['id']?.toString();
                      final colors = Theme.of(context).colorScheme;
                      final isFavorite =
                          library.favorites.contains(channel['id']?.toString());
                      return SizedBox(
                        width: 160,
                        child: Semantics(
                          button: true,
                          enabled: true,
                          label: opening
                              ? 'Opening $title'
                              : 'Watch $title${isFavorite ? ', favorite' : ''}',
                          onTap: () => watch(channel),
                          child: InkWell(
                          onTap: () => watch(channel),
                          child: Column(
                            children: [
                              Expanded(
                                child: Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      // Consistent padded logo box on every
                                      // card; contain fit, never stretched.
                                      // White-background logos get rounded
                                      // corners instead of a raw rectangle.
                                      Padding(
                                        padding: const EdgeInsets.all(14),
                                        child: LayoutBuilder(
                                          builder: (context, constraints) =>
                                              ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(12),
                                            child: image.startsWith('https://')
                                                ? ResilientLogo(
                                                    value: image,
                                                    channelId: channel['id']
                                                        ?.toString(),
                                                    width: constraints.maxWidth,
                                                    height:
                                                        constraints.maxHeight,
                                                    fit: BoxFit.contain,
                                                    fallback: Center(
                                                      child: _initialsAvatar(
                                                          title),
                                                    ),
                                                  )
                                                : Center(
                                                    child:
                                                        _initialsAvatar(title),
                                                  ),
                                          ),
                                        ),
                                      ),
                                      if (opening)
                                        ColoredBox(
                                          color: colors.surface.withValues(alpha: .92),
                                          child: const Center(child: CircularProgressIndicator(
                                            semanticsLabel: 'Opening channel',
                                          )),
                                        ),
                                      if (isFavorite)
                                        const Positioned(
                                          top: 6,
                                          left: 6,
                                          child: ExcludeSemantics(
                                            child: Icon(Icons.star_rounded,
                                                size: 18,
                                                color: Colors.amber),
                                          ),
                                        ),
                                      Positioned(
                                        top: 0,
                                        right: 0,
                                        child: PopupMenuButton<String>(
                                          tooltip: viewerText(context, 'Options for $title', '$title အတွက် ရွေးချယ်စရာများ'),
                                          icon: const Icon(
                                              Icons.more_vert_rounded),
                                          onSelected: (action) =>
                                              _channelAction(action, channel),
                                          itemBuilder: (_) => [
                                            PopupMenuItem(
                                              value: 'favorite',
                                              child: Text(
                                                library.favorites.contains(
                                                      channel['id'].toString(),
                                                    )
                                                    ? viewerText(context, 'Remove favorite', 'အကြိုက်ဆုံး ဖယ်မယ်')
                                                    : viewerText(context, 'Add favorite', 'အကြိုက်ဆုံး ထည့်မယ်'),
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'vercel',
                                              child: Text(viewerText(context,
                                                'Try another connection',
                                                'အခြားချိတ်ဆက်မှု စမ်းမယ်')),
                                            ),
                                            if (library.recent.contains(
                                                channel['id'].toString()))
                                              PopupMenuItem(
                                                value: 'remove_recent',
                                                child: Text(viewerText(context,
                                                    'Remove from Recently watched',
                                                    'မကြာသေးမီက ကြည့်ခဲ့သည်မှ ဖယ်မယ်')),
                                              ),
                                            PopupMenuItem(
                                              value: 'report',
                                              child: Text(viewerText(context, 'Report broken line', 'လိုင်းပျက် တိုင်ကြားမယ်')),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Text(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  height: 1.35,
                                ),
                              ),
                              if (guideLoaded &&
                                  epgLinkedIds.contains(
                                    channel['id']?.toString(),
                                  ))
                                Text(
                                  '● EPG',
                                  style: TextStyle(
                                    color: colors.primary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              if (nextFootball.containsKey(
                                channel['id']?.toString(),
                              ))
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                  ),
                                  child: Text(
                                    nextFootball[channel['id']?.toString()]!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: colors.primary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        );
      },
    ),
    bottomNavigationBar: PremiumBottomNav(
      selectedIndex: 6,
      onSelected: navigate,
    ),
  );
}
