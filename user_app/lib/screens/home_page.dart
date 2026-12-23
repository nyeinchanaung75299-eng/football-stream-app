import '../source_route_policy.dart';
import '../source_match_discovery.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../analytics_service.dart';
import '../backend_endpoint.dart';
import '../network_endpoints.dart';
import '../playback_routes.dart';
import '../telegram_links.dart';
import '../native_player.dart';
import 'source_browser_page.dart';
import '../viewer_navigation.dart';
import 'channels_page.dart';
import 'highlight_source_page.dart';
import 'network_diagnostics_page.dart';
import '../widgets/theme_mode_button.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/premium_match_card.dart';
import '../widgets/compact_stream_line_title.dart';
import '../app_update_service.dart';
import '../live_feed_controller.dart';
import '../myanmar_time.dart';
import '../viewer_connectivity.dart';
import '../viewer_language.dart';
import '../viewer_tab_cache.dart';
import '../viewer_notifications.dart';
import '../player_loading.dart';
import '../football_english.dart';
import '../error_logging.dart';
import '../viewer_helpers.dart';
import '../viewer_preferences.dart';
import '../home_widget_bridge.dart';
import '../line_report_service.dart';
import '../voice_search.dart';
import '../search_fuzzy.dart';
import '../widgets/viewer_settings_section.dart';
import 'package:share_plus/share_plus.dart';

class _StreamCacheEntry {
  const _StreamCacheEntry(this.rows, this.fetchedAt);

  final List<Map<String, dynamic>> rows;
  final DateTime fetchedAt;
}

class _PersistedMatchCache {
  const _PersistedMatchCache(this.rows, this.fetchedAt);

  final List<Map<String, dynamic>> rows;
  final DateTime fetchedAt;
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, this.backendReady, this.initialMatchId, this.active = true, this.onTabSelected, this.combatOnly = false, this.sharedMatches});

  final Future<void>? backendReady;
  final String? initialMatchId;
  final bool active;
  final ValueChanged<int>? onTabSelected;
  final bool combatOnly;
  final List<Map<String, dynamic>>? sharedMatches; // V3-17

  @override
  State<HomePage> createState() => _HomePageState();
}

int _safeInt(Object? v, [int fallback = 0]) =>
    v is num && v.isFinite ? v.toInt() : int.tryParse('${v ?? ''}') ?? fallback;

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  String? _widgetMatchId;
  String? get _initialMatchId => _widgetMatchId ?? widget.initialMatchId;
  late final LiveFeedController<List<Map<String, dynamic>>> _feed;
  RealtimeChannel? _channel;
  Timer? _debounce;
  Timer? _feedRefresh;
  Timer? _updateCheckTimer;
  Timer? _rationaleTimer;
  Timer? _onboardingTimer;
  DateTime? _lastBackgroundPoll;
  DateTime? _lastLiveSuccess;
  bool get _liveNeedsRefresh =>
      _lastLiveSuccess == null ||
      DateTime.now().difference(_lastLiveSuccess!) >=
          const Duration(seconds: 60);
  bool _openingPlayer = false;
  late final Future<String> _versionLabel = _loadVersionLabel();
  late final Future<String> _updateVersionLabel = AppUpdateService.versionSummary();
  final Map<String, _StreamCacheEntry> _streamLinkCache = {};
  final Expando<({int count, int fallback})> _displayCountCache =
      Expando(); // V3-15
  final Map<String, Future<List<Map<String, dynamic>>>> _streamLinkInflight =
      {};
  // V33: scheduled kickoff reminders (persisted ids) for state/cancel.
  final Set<String> _reminderIds = {};
  final Map<String, int> _reminderKickoffs = {};
  bool _remindersLoaded = false;
  bool _resumeDismissed = false;

  static const _publicApiBase = String.fromEnvironment(
    'PUBLIC_API_BASE',
    defaultValue: cloudflarePublicBase,
  );
  List<String> get _publicApiBases {
    final bases = publicApiBases(
      primary: _publicApiBase,
      // Prefer Cloudflare and keep the operator backup for blocked networks.
    );
    return bases;
  }

  static const _mirrorBase = '$rawFeedBase/matches.json'; // V3-53
  static const _mirrorStatusBase = '$rawFeedBase/status.json';
  static const _authoritativeCacheKey = 'viewer_authoritative_matches_v1';
  static const _authoritativeCacheFetchedAtKey =
      'viewer_authoritative_matches_fetched_at_v1';


  // On GitHub Pages, use the mirrored files deployed beside the app.
  // They may include safe non-keyed direct backup lines for restricted networks.
  Uri _mirrorMatchesUri() =>
      kIsWeb ? Uri.base.resolve('matches.json') : Uri.parse(_mirrorBase);
  Uri _mirrorStatusUri() =>
      kIsWeb ? Uri.base.resolve('status.json') : Uri.parse(_mirrorStatusBase);

  SupabaseClient? _supabaseClientOrNull() {
    try {
      return Supabase.instance.client;
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      return null;
    }
  }

  Future<T> _hedged<T>(
    List<Future<T> Function()> attempts, {
    Duration delay = const Duration(milliseconds: 1800), // V3-3
  }) {
    if (attempts.isEmpty) {
      return Future<T>.error(StateError('No fallback source is configured.'));
    }

    final completer = Completer<T>();
    var nextIndex = 0;
    var running = 0;
    Object? lastError;
    StackTrace? lastStack;
    Timer? timer;

    void startNext() {
      if (completer.isCompleted || nextIndex >= attempts.length) return;

      final run = attempts[nextIndex++];
      running += 1;

      run()
          .then((value) {
            if (!completer.isCompleted) {
              timer?.cancel();
              completer.complete(value);
            }
          })
          .catchError((Object error, StackTrace stackTrace) {
            running -= 1;
            lastError = error;
            lastStack = stackTrace;

            if (!completer.isCompleted && nextIndex < attempts.length) {
              startNext();
            } else if (!completer.isCompleted &&
                nextIndex >= attempts.length &&
                running == 0) {
              timer?.cancel();
              completer.completeError(
                lastError ?? StateError('All fallback sources failed.'),
                lastStack ?? StackTrace.current,
              );
            }
          });
    }

    startNext();

    if (attempts.length > 1) {
      timer = Timer.periodic(delay, (value) {
        if (completer.isCompleted || nextIndex >= attempts.length) {
          value.cancel();
          return;
        }
        startNext();
      });
    }

    return completer.future;
  }

  List<Future<T> Function()> _apiJobs<T>(Future<T> Function(String) load) {
    var winnerRecorded = false;
    return publicApiRequests<T>(
      _publicApiBases,
      load,
      onHealthy: (base) {
        if (!winnerRecorded) {
          winnerRecorded = true;
          rememberVerifiedPublicApiBase(base);
        }
      },
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(flushLineReports()); // V-9: flush on app start
    _feed = LiveFeedController(_loadAndRememberMatches,
        initialData: widget.sharedMatches)
      ..setActive(widget.active);
    unawaited(_loadReminderIds());
    if (!widget.combatOnly) {
      HomeWidgetBridge.pendingMatchId.addListener(_onWidgetMatch);
      unawaited(HomeWidgetBridge.init());
    }
    // The saved public match list paints before a slow VPN/DNS connection
    // finishes; the real authoritative response then replaces it, even [].
    unawaited(_restoreSavedLive());
    // V3-17: combat reuses the already-loaded Home feed when it already
    // contains combat rows; only fetch when it does not.
    final sharedHasCombat =
        widget.sharedMatches?.any(_combatMatch) ?? false;
    if (!(widget.combatOnly && sharedHasCombat)) {
      unawaited(_feed.refresh());
    } else {
      _lastLiveSuccess = DateTime.now();
    }
    // S5: cached feed renders first; defer the update check past startup.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateCheckTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) AppUpdateService.check(context);
      });
      // Viewer-34: pre-permission rationale at a calm moment, never cold.
      // F5#78 onboarding once; F4#74 what's-new once per version.
      _onboardingTimer = Timer(const Duration(seconds: 2), () async {
        if (!mounted || widget.combatOnly) return;
        final prefs = ViewerPreferences.instance;
        await prefs.load();
        if (!mounted) return;
        if (!prefs.onboardingSeen) {
          await showOnboarding(context);
        } else {
          final info = await PackageInfo.fromPlatform();
          if (mounted &&
              prefs.whatsNewSeenVersion.isNotEmpty &&
              prefs.whatsNewSeenVersion != info.version) {
            await showWhatsNew(context);
          }
          await prefs.update(
              () => prefs.whatsNewSeenVersion = info.version);
        }
      });
      _rationaleTimer = Timer(const Duration(seconds: 6), () async {
        if (!mounted ||
            !ViewerNotifications.instance.rationalePending.value) {
          return;
        }
        final allow = await showModalBottomSheet<bool>(
          context: context,
          showDragHandle: true,
          builder: (sheet) => Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  viewerText(sheet, 'Match and update alerts',
                      'ပွဲနှင့် update အသိပေးချက်များ'),
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                Text(viewerText(sheet,
                    'Get a notification when big matches start and when an app update is ready. Only a few per week; you can turn this off anytime in Android settings.',
                    'ပွဲကြီးများ စတင်ချိန်နှင့် update ရချိန်တွင် အသိပေးမည်။ တစ်ပတ်လျှင် အနည်းငယ်သာ။ Android settings တွင် အချိန်မရွေး ပိတ်နိုင်သည်။')),
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(sheet, false),
                      child: Text(
                          viewerText(sheet, 'Not now', 'အခု မလုပ်သေးပါ')),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(sheet, true),
                      child: Text(viewerText(sheet, 'Allow', 'ခွင့်ပြုမယ်')),
                    ),
                  ),
                ]),
              ],
            ),
          ),
        );
        if (allow == true) {
          await ViewerNotifications.instance.requestPermissionFromRationale();
        } else {
          await ViewerNotifications.instance.dismissRationale();
        }
      });
    });
    final backendReady = widget.backendReady;
    if (backendReady == null) {
      _subscribeToUpdates();
    } else {
      unawaited(
        backendReady.then((_) {
          if (mounted) _subscribeToUpdates();
        }),
      );
    }

    // Keep metadata fresh even when Realtime is unavailable.
    viewerConnectivityCached(); // Warm the S3 poll-throttle state.
    _feedRefresh = Timer.periodic(const Duration(seconds: 60), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (mounted && widget.active &&
          !_openingPlayer &&
          (state == null || state == AppLifecycleState.resumed) &&
          ModalRoute.of(context)?.isCurrent != false) {
        final live =
            _feed.data?.any(_matchLive) ?? false;
        final now = DateTime.now();
        // S3: no polls offline; slower polls on metered mobile data.
        // Keep live matches fresh; avoid repeating unchanged off-air
        // catalog requests every minute when no match is in progress.
        final connectivity = viewerConnectivityCached();
        if (!shouldPollMetadata(
          now: now,
          lastPoll: _lastBackgroundPoll,
          live: live,
          offline: connectivity.offline,
          metered: connectivity.metered || ViewerPreferences.instance.dataSaver,
        )) {
          return;
        }
        _lastBackgroundPoll = now;
        unawaited(refresh(silent: true));
      }
    });
  }

  void _onWidgetMatch() {
    final id = HomeWidgetBridge.pendingMatchId.value;
    if (!mounted || id == null || id == _widgetMatchId) return;
    setState(() => _widgetMatchId = id);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(flushLineReports()); // V-9: flush on resume/reconnect
    }
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _feed.setActive(widget.active);
    if (widget.active && !oldWidget.active && _liveNeedsRefresh) {
      unawaited(refresh(silent: true));
    }
  }

  void _subscribeToUpdates() {
    // The HTTP backup cannot relay WebSockets; the existing 60-second poll
    // keeps matches and stream metadata fresh on this route.
    if (usesVercelBackend || _channel != null || !mounted) return;
    final supabase = _supabaseClientOrNull();
    if (supabase != null) {
      var pendingEvents = 0;
      void scheduleRefresh() {
        pendingEvents++;
        _debounce?.cancel();
        _debounce = Timer(
            Duration(milliseconds: pendingEvents > 3 ? 2000 : 350), () {
          pendingEvents = 0;
          // V9: a pushed Combat route covers Home; do not double-refresh.
          if (mounted &&
              widget.active &&
              ModalRoute.of(context)?.isCurrent != false) {
            refresh(silent: true);
          }
        });
      }

      // V-19 (partial remainder): a realtime change no longer refetches
      // the whole featured feed. Match UPDATE/DELETE rows merge/remove
      // locally; stream_links changes only invalidate that match's line
      // cache (WATCH re-resolves fresh; the 60s poll reconciles counts).
      // Only a change we cannot apply locally (newly featured row, or a
      // first line appearing on a line-less card) schedules the old
      // debounced refresh. Bulk Admin edits therefore cost no feed
      // reloads on Viewer devices.
      void onMatchChange(PostgresChangePayload payload) {
        if (!mounted) return;
        final newRecord = payload.newRecord;
        final oldRecord = payload.oldRecord;
        if (newRecord.isEmpty) {
          final id = oldRecord['id']?.toString() ?? '';
          if (id.isEmpty) {
            scheduleRefresh();
            return;
          }
          _streamLinkCache.remove(id);
          _feed.updateData((rows) =>
              rows.where((row) => row['id']?.toString() != id).toList());
          return;
        }
        final current = _feed.data;
        if (current == null) {
          scheduleRefresh();
          return;
        }
        final applied = applyRealtimeMatchUpdate(
            current, Map<String, dynamic>.from(newRecord));
        if (applied == null) {
          scheduleRefresh();
        } else if (!identical(applied, current)) {
          _feed.updateData((_) => applied);
        }
      }

      void onStreamLinkChange(PostgresChangePayload payload) {
        if (!mounted) return;
        final affected = (payload.newRecord['match_id'] ??
                payload.oldRecord['match_id'])
            ?.toString();
        if (affected == null || affected.isEmpty) {
          _streamLinkCache.clear();
          return;
        }
        _streamLinkCache.remove(affected);
        // First line on a card that showed none: refresh so WATCH
        // appears promptly instead of waiting for the 60s poll.
        final isInsert = payload.oldRecord.isEmpty &&
            payload.newRecord.isNotEmpty;
        if (isInsert) {
          final row = _feed.data
              ?.where((r) => r['id']?.toString() == affected)
              .firstOrNull;
          if (row != null && _safeInt(row['stream_count']) <= 0) {
            scheduleRefresh();
          }
        }
      }

      _channel = supabase
          .channel('v7-pro-featured')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'matches',
            callback: onMatchChange,
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'stream_links',
            callback: onStreamLinkChange,
          )
          .subscribe();
    }
  }

  Future<void> _loadReminderIds() async {
    // V2-5: bounded retry; a load failure must not disable the toggle
    // forever (native schedule/cancel remains authoritative).
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final ids = prefs.getStringList('nca_kickoff_reminders_v1') ?? const [];
        final rawKickoffs = prefs.getString('nca_kickoff_reminder_times_v1');
        if (rawKickoffs != null) {
          final decoded = jsonDecode(rawKickoffs);
          if (decoded is Map) {
            decoded.forEach((k, v) {
              if (v is num) _reminderKickoffs[k.toString()] = v.toInt();
            });
          }
        }
        if (mounted) {
          setState(() {
            _reminderIds.addAll(ids);
            _remindersLoaded = true;
          });
        }
        return;
      } catch (error, stack) {
        logCaughtError('reminder ids load', error, stack);
        if (attempt < 2) {
          await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
        }
      }
    }
    if (mounted) setState(() => _remindersLoaded = true);
  }

  Future<void> _nativeReminder(String method, Map<String, Object?> args) async {
    try {
      await const MethodChannel('football_stream/reminders')
          .invokeMethod<String>(method, args);
    } catch (error, stack) {
      logCaughtError('reminder $method', error, stack);
    }
  }

  Map<String, Object?> _quietReminderArgs() {
    final prefs = ViewerPreferences.instance;
    return {
      'quietHours': prefs.quietHours,
      'quietStartHour': prefs.quietStartHour,
      'quietEndHour': prefs.quietEndHour,
    };
  }

  Future<void> _persistReminderIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        'nca_kickoff_reminders_v1',
        _reminderIds.take(100).toList(),
      );
      await prefs.setString(
          'nca_kickoff_reminder_times_v1', jsonEncode(_reminderKickoffs));
    } catch (error, stack) {
      logCaughtError('reminder ids save', error, stack);
    }
  }

  Future<String> _loadVersionLabel() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim().isEmpty
          ? '9.8.0'
          : info.version.trim();
      final build = info.buildNumber.trim();
      return build.isEmpty
          ? 'V$version • Live streams'
          : 'V$version • build $build • Live streams';
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      return 'V9.8 • Live streams';
    }
  }

  List<Map<String, dynamic>> _sortMatchesChronologically(
    List<Map<String, dynamic>> rows,
  ) {
    rows.sort((a, b) {
      final aText = a['kickoff_at']?.toString();
      final bText = b['kickoff_at']?.toString();

      final aTime = aText == null ? null : DateTime.tryParse(aText);
      final bTime = bText == null ? null : DateTime.tryParse(bText);

      if (aTime == null && bTime == null) {
        final aOrder = _safeInt(a['sort_order']);
        final bOrder = _safeInt(b['sort_order']);
        return aOrder.compareTo(bOrder);
      }
      if (aTime == null) return 1;
      if (bTime == null) return -1;

      final timeCompare = aTime.compareTo(bTime);
      if (timeCompare != 0) return timeCompare;

      final aOrder = _safeInt(a['sort_order']);
      final bOrder = _safeInt(b['sort_order']);
      return aOrder.compareTo(bOrder);
    });

    return rows;
  }

  List<Map<String, dynamic>> _mergeAvailability(
    List<Map<String, dynamic>> primary,
    List<Map<String, dynamic>> secondary,
  ) {
    final secondaryById = <String, Map<String, dynamic>>{
      for (final row in secondary)
        if ((row['id']?.toString() ?? '').isNotEmpty) row['id'].toString(): row,
    };

    for (final row in primary) {
      final id = row['id']?.toString() ?? '';
      final other = secondaryById[id];
      if (other == null) continue;

      final a = _safeInt(row['stream_count']);
      final b = _safeInt(other['stream_count']);
      if (b > a) row['stream_count'] = b;
    }

    return primary;
  }

  List<Map<String, dynamic>> _decodeMatches(String body) =>
      _decodeMatchesDecoded(jsonDecode(body));

  List<Map<String, dynamic>> _decodeMatchesDecoded(Object? decoded) {
    final raw = decoded is Map<String, dynamic> ? decoded['matches'] : decoded;

    if (raw is! List) {
      throw const FormatException('Match feed is invalid.');
    }

    // Admin owns Viewer visibility; sorting never auto-hides featured games.
    // V22: one malformed row must not crash the whole feed; skip non-maps.
    return _sortMatchesChronologically(
      raw
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList(),
    );
  }

  Future<List<Map<String, dynamic>>> _loadPublicApiFrom(String base) async {
    // V4: no ms cache-buster / no-cache; let CDN TTL+ETag serve repeats.
    final response = await http
        .get(Uri.parse('$base/matches'), headers: publicApiHeaders(base))
        .timeout(const Duration(seconds: 5));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      rememberPublicApiFailure(base, response.statusCode);
      throw Exception('Public API returned HTTP ${response.statusCode}');
    }

    final decoded = jsonDecode(response.body);
    if (decoded is Map && decoded['source']?.toString() == 'github') {
      // Do not let the Worker's emergency GitHub mirror beat a fresher direct
      // database response. The mirror is still used explicitly as last resort.
      throw const FormatException('Public API is using the backup mirror.');
    }

    return _decodeMatchesDecoded(decoded); // V3-60: no double jsonDecode
  }

  Future<List<Map<String, dynamic>>> _loadPublicApi() {
    // These are aliases of the live API. DNS failures should not strand the
    // Viewer on one hostname, even when mirror fallbacks are disabled.
    // V4: hedge only after a realistic Myanmar-link delay, not 400ms.
    // V3-3: verified route -> single-flight feel (late hedge); otherwise
    // hedge after 1.8s so slow Myanmar links do not duplicate requests.
    return _hedged(
      _apiJobs(_loadPublicApiFrom),
      delay: Duration(
          milliseconds: lastVerifiedPublicApiBase != null ? 3000 : 1800),
    );
  }

  Future<List<Map<String, dynamic>>> _loadPublicApiStreamsFrom(
    String base,
    String matchId,
  ) async {
    final uri = Uri.parse(
      '$base/matches/${Uri.encodeComponent(matchId)}/streams',
    );
    final response = await http
        .get(uri, headers: publicApiHeaders(base))
        .timeout(const Duration(seconds: 12));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      rememberPublicApiFailure(base, response.statusCode);
      throw Exception('Public stream API returned HTTP ${response.statusCode}');
    }

    final decoded = jsonDecode(response.body);
    final raw = decoded is Map<String, dynamic> ? decoded['streams'] : decoded;
    if (raw is! List) {
      throw const FormatException('Stream response is invalid.');
    }

    final rows = raw
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();

    if (decoded is Map<String, dynamic> && decoded['blocked_streams'] is List) {
      final blocked = (decoded['blocked_streams'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .map(
            (row) => <String, dynamic>{
              ...row,
              // A local non-playable sentinel keeps the option visible in
              // the chooser without exposing an upstream URL or key.
              'stream_url': 'blocked://keyed-dash',
            },
          );
      rows.addAll(blocked);
    }

    // HTTP 200 + an empty stream list is authoritative: Admin may have
    // removed/disabled the final line. Treat it as success, not an API error.
    return rows;
  }

  Future<List<Map<String, dynamic>>> _loadPublicApiStreams(String matchId) {
    return sourceRoutePolicy.read(
      (base) => _loadPublicApiStreamsFrom(base, matchId),
    );
  }

  Future<List<Map<String, dynamic>>> _resolveLinks(
    Map<String, dynamic> match,
  ) async {
    final matchId = match['id']?.toString().trim() ?? '';
    if (matchId.isEmpty) return const [];

    final cached = _streamLinkCache[matchId];
    final cachedRows = cached?.rows ?? const <Map<String, dynamic>>[];
    final cacheIsFresh =
        cached != null &&
        DateTime.now().difference(cached.fetchedAt) <
            const Duration(seconds: 25);
    // V33: cache by match with a TTL regardless of advertised-count delta.
    // Blocked-stream counts may never match the playable count, and the old
    // equality check refetched streams on every tap (extra Vercel/API load).
    // V3-16: negative-cache empty results briefly so repeated taps on a
    // line-less match do not refetch (and spend Vercel) every time.
    if (cacheIsFresh &&
        (cachedRows.isNotEmpty ||
            DateTime.now().difference(cached.fetchedAt) <
                const Duration(seconds: 20))) {
      return cachedRows;
    }

    final existing = _streamLinkInflight[matchId];
    if (existing != null) return existing;

    final request = () async {
      try {
        final rows = playableLinks(await _loadPublicApiStreams(matchId));
        _streamLinkCache[matchId] = _StreamCacheEntry(rows, DateTime.now());
        return rows;
      } catch (error) {
        // V-2: transport failure only — mirror backup links already in
        // the row are the last resort. Authoritative empty (success)
        // never reaches here, so deleted lines stay deleted.
        final advertised = _safeInt(match['stream_count']);
        final backup = playableLinks(match['stream_links']);
        if (advertised > 0 && backup.isNotEmpty) return backup;
        rethrow;
      } finally {
        _streamLinkInflight.remove(matchId);
      }
    }();

    _streamLinkInflight[matchId] = request;
    return request;
  }

  String? _lastAuthoritativeEncoded;

  Future<void> _saveAuthoritativeCache(List<Map<String, dynamic>> rows) async {
    try {
      // V32: cap + skip unchanged snapshot writes.
      final snapshot = rows
          .take(500)
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final encoded = jsonEncode(snapshot);
      if (encoded.length > 1024 * 1024) return;
      final prefs = await SharedPreferences.getInstance();
      if (encoded == _lastAuthoritativeEncoded) {
        // V-26: refresh fetched_at (throttled) so unchanged content
        // does not let the last-good cache expire in a long session.
        final fetchedText = prefs.getString(_authoritativeCacheFetchedAtKey);
        final fetchedAt =
            fetchedText == null ? null : DateTime.tryParse(fetchedText);
        if (fetchedAt == null ||
            DateTime.now().toUtc().difference(fetchedAt.toUtc()) >
                const Duration(hours: 1)) {
          await prefs.setString(_authoritativeCacheFetchedAtKey,
              DateTime.now().toUtc().toIso8601String());
        }
        return;
      }
      final written = await prefs.setString(_authoritativeCacheKey, encoded);
      if (!written) return; // marker only after successful write
      _lastAuthoritativeEncoded = encoded;
      await prefs.setString(
        _authoritativeCacheFetchedAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      // Disk cache is only a resilience layer; never block the live feed.
    }
  }

  Future<_PersistedMatchCache?> _loadAuthoritativeCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_authoritativeCacheKey);
      final fetchedText = prefs.getString(_authoritativeCacheFetchedAtKey);
      final fetchedAt = fetchedText == null
          ? null
          : DateTime.tryParse(fetchedText)?.toUtc();
      if (raw == null || raw.isEmpty || fetchedAt == null) return null;

      // A sports feed must not survive indefinitely just because all remote
      // transports are blocked. Six hours is enough to bridge VPN/network
      // changes without resurrecting yesterday's LIVE matches.
      if (fetchedAt.isAfter(DateTime.now().toUtc()) ||
          DateTime.now().toUtc().difference(fetchedAt) >
              const Duration(hours: 6)) {
        return null;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      final rows = decoded
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final visible = _sortMatchesChronologically(rows);
      // A successful authoritative [] must survive fallback/network loss too.
      // Otherwise an older GitHub mirror can resurrect deleted fixtures.
      // Missing/malformed snapshots still return null above.
      return _PersistedMatchCache(visible, fetchedAt);
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      return null;
    }
  }

  Future<DateTime?> _loadMirrorUpdatedAt() async {
    final bucket = DateTime.now().millisecondsSinceEpoch ~/ 15000;
    final uri = _mirrorStatusUri().replace(
      queryParameters: {'v': bucket.toString()},
    );

    try {
      final response = await http
          .get(
            uri,
            headers: const {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 3));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return null;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return null;
      final text = decoded['updated_at']?.toString();
      return text == null ? null : DateTime.tryParse(text)?.toUtc();
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _loadMirror() async {
    // GitHub Pages is the reliable transport on restricted networks. Use a
    // short cache bucket so a VPN toggle/refresh cannot keep an old snapshot
    // around for a full browser cache lifetime.
    final bucket = DateTime.now().millisecondsSinceEpoch ~/ 15000;
    final uri = _mirrorMatchesUri().replace(
      queryParameters: {'v': bucket.toString()},
    );

    final response = await http
        .get(
          uri,
          headers: const {'Accept': 'application/json'},
        )
        .timeout(const Duration(seconds: 8));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('Mirror returned HTTP ${response.statusCode}');
    }

    final rows = _decodeMatches(response.body);
    // The mirror may contain safe non-keyed direct backup lines. Protected
    // Cloudflare playback remains first choice; these are used only when that
    // API is unreachable on restricted networks.
    return rows;
  }

  Future<List<Map<String, dynamic>>> _loadSupabaseMatches() async {
    final client = _supabaseClientOrNull();
    if (client == null) {
      throw StateError('Supabase is unavailable on this network.');
    }

    // Complete this fallback only when its safe availability counts are ready.
    // If either query fails, another hedged source can still return a full feed.
    // The count view exposes no upstream URLs, headers, or playback keys.
    // V3-11: bounded window + limit; counts filtered to those match ids.
    final nowUtc = DateTime.now().toUtc();
    final matchRows = await client
        .from('matches')
        .select('''
            id,league,home_team,away_team,home_logo_url,away_logo_url,
            kickoff_at,is_live,is_finished,status_short,source,sort_order,
            is_featured,publish_state,updated_at
          ''')
        .eq('is_active', true)
        .eq('publish_state', 'published')
        .eq('is_featured', true)
        .gte('kickoff_at',
            nowUtc.subtract(const Duration(days: 1)).toIso8601String())
        .lte('kickoff_at',
            nowUtc.add(const Duration(days: 7)).toIso8601String())
        .order('kickoff_at')
        .order('sort_order')
        .limit(200)
        .timeout(const Duration(seconds: 5));
    final ids = [
      for (final row in matchRows)
        if (row['id'] != null) row['id'],
    ];
    final data = await Future.wait<List<Map<String, dynamic>>>([
      Future.value(List<Map<String, dynamic>>.from(matchRows)),
      if (ids.isEmpty)
        Future.value(const <Map<String, dynamic>>[])
      else
        client
            .from('match_stream_counts')
            .select('match_id,stream_count')
            .inFilter('match_id', ids)
            .limit(200)
            .timeout(const Duration(seconds: 5)),
      if (widget.combatOnly)
        client.rpc('get_viewer_combat_schedule').then((value) =>
            List<Map<String, dynamic>>.from(value as List))
            .timeout(const Duration(seconds: 5)),
    ]);

    final rows = List<Map<String, dynamic>>.from(data[0]);
    for (final row in rows) {
      row['stream_count'] = 0;
      row['stream_links'] = const <Map<String, dynamic>>[];
    }
    final counts = data[1]
        .map(
          (row) => <String, dynamic>{
            'id': row['match_id'],
            'stream_count': _safeInt(row['stream_count']),
          },
        )
        .toList();
    return _sortMatchesChronologically([..._mergeAvailability(rows, counts), if (widget.combatOnly) ...data[2]]);
  }

  List<Map<String, dynamic>> _mergeMirrorBackupsIntoMatches(
    List<Map<String, dynamic>> authoritative,
    List<Map<String, dynamic>> mirror,
  ) {
    final mirrorById = <String, Map<String, dynamic>>{
      for (final row in mirror)
        if ((row['id']?.toString().trim().isNotEmpty ?? false))
          row['id'].toString(): row,
    };

    return authoritative.map((row) {
      final id = row['id']?.toString().trim() ?? '';
      if (id.isEmpty) return row;

      final backup = mirrorById[id];
      if (backup == null) return row;

      final existingLinks = playableLinks(row['stream_links']);
      final backupLinks = playableLinks(backup['stream_links']);

      final seenLinks = <String>{};
      final mergedLinks = <Map<String, dynamic>>[];

      String linkKey(Map<String, dynamic> link) {
        final id = link['id']?.toString().trim() ?? '';
        if (id.isNotEmpty) return 'id:$id';
        final url = link['stream_url']?.toString().trim() ?? '';
        return 'url:$url';
      }

      for (final link in [...existingLinks, ...backupLinks]) {
        final key = linkKey(link);
        if (key == 'url:' || !seenLinks.add(key)) continue;
        mergedLinks.add(link);
      }

      if (mergedLinks.isNotEmpty) {
        row['stream_links'] = mergedLinks;
        row['public_stream_count'] = mergedLinks.length;
      }

      // The authoritative feed owns stream_count, including zero. Never
      // resurrect a deleted final line from an older mirror count.

      return row;
    }).toList();
  }

  Future<void> _restoreSavedLive() async {
    final cached = await _loadAuthoritativeCache();
    if (mounted && cached != null) {
      _feed.seedIfMissing(cached.rows);
    }
  }

  Future<List<Map<String, dynamic>>> _loadAndRememberMatches() async {
    final rows = await loadMatches();
    _lastLiveSuccess = DateTime.now();
    // V-3: prune/reschedule native alarms too, not only Dart ids.
    if (_remindersLoaded && _reminderIds.isNotEmpty) {
      final now = DateTime.now();
      final byId = <String, Map<String, dynamic>>{
        for (final row in rows)
          if ((_matchKickoff(row)?.isAfter(now) ?? false))
            (row['id']?.toString() ?? ''): row,
      };
      final removed = _reminderIds.where((id) => !byId.containsKey(id)).toList();
      for (final id in removed) {
        _reminderIds.remove(id);
        _reminderKickoffs.remove(id);
        unawaited(_nativeReminder('cancel', {'id': id}));
      }
      for (final id in _reminderIds.toList()) {
        final row = byId[id];
        final kickoff = row == null ? null : _matchKickoff(row);
        if (row == null || kickoff == null) continue;
        final known = _reminderKickoffs[id];
        if (known != null && known != kickoff.millisecondsSinceEpoch) {
          _reminderKickoffs[id] = kickoff.millisecondsSinceEpoch;
          unawaited(_nativeReminder('cancel', {'id': id}).then((_) =>
              _nativeReminder('schedule', {
                'id': id,
                'title': _matchTitle(row),
                'kickoff': kickoff.millisecondsSinceEpoch,
                'language': 'my',
                ..._quietReminderArgs(),
              })));
        } else if (known == null) {
          _reminderKickoffs[id] = kickoff.millisecondsSinceEpoch;
        }
      }
      if (removed.isNotEmpty) unawaited(_persistReminderIds());
    }
    ViewerTabCache.rememberHomeMatches(rows);
    if (!widget.combatOnly) {
      unawaited(HomeWidgetBridge.updateFromMatches(rows));
    }
    return rows;
  }

  Future<List<Map<String, dynamic>>> loadMatches() async {
    final started = DateTime.now();

    List<Map<String, dynamic>> rows;
    var sourceLabel = 'VPN live API';
    try {
      rows = await _loadPublicApi();
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      // V22: public routes failed. Fall back to the independent Supabase
      // direct path, then the GitHub mirror (timestamp-compared with the
      // saved feed) — never extra Vercel. The persisted cache seed is
      // already on screen; if everything fails, rethrow so the stale
      // banner and bounded auto-retry still apply.
      try {
        rows = await _loadSupabaseMatches();
        sourceLabel = 'Direct database fallback';
      } catch (error, stack) {
        logCaughtError('home supabase fallback', error, stack);
        final cached = await _loadAuthoritativeCache();
        final mirrorUpdatedAt = await _loadMirrorUpdatedAt();
        final mirror = await _loadMirror();
        final cacheIsNewer = cached != null &&
            (mirrorUpdatedAt == null ||
                cached.fetchedAt.isAfter(
                  mirrorUpdatedAt.add(const Duration(minutes: 1)),
                ));
        rows = cacheIsNewer
            ? _mergeMirrorBackupsIntoMatches(cached.rows, mirror)
            : mirror;
        sourceLabel = 'Backup feed fallback';
      }
    }
    // V23: /matches only includes combat rows when its source is
    // Supabase; on the mirror source Combat would be empty. Merge the
    // combat RPC (Supabase direct, combat tab only) when none arrived.
    if (widget.combatOnly && !rows.any(_combatMatch)) {
      final client = _supabaseClientOrNull();
      if (client != null) {
        try {
          final combat = await client
              .rpc('get_viewer_combat_schedule')
              .timeout(const Duration(seconds: 5));
          if (combat is List) {
            final seen = rows.map((row) => row['id']?.toString()).toSet();
            rows = _sortMatchesChronologically([
              ...rows,
              for (final row in combat.whereType<Map>())
                if (!seen.contains(row['id']?.toString()))
                  Map<String, dynamic>.from(row),
            ]);
          }
        } catch (error, stack) {
          // Combat merge is best-effort; the feed itself already loaded.
          logCaughtError('combat merge', error, stack);
        }
      }
    }
    unawaited(
      AnalyticsService.capture(
        'match feed loaded',
        properties: {
          'source': sourceLabel,
          'match_count': rows.length,
          'latency_ms': DateTime.now().difference(started).inMilliseconds,
        },
      ),
    );
    if (sourceLabel == 'VPN live API') {
      unawaited(_saveAuthoritativeCache(rows)); // Empty [] is authoritative.
    }
    return rows;
  }

  String _staleLabel(BuildContext context) {
    final at = _feed.lastSuccessAt ?? _lastLiveSuccess;
    final base = viewerText(context,
        'Showing saved matches. Live status may have changed.',
        'သိမ်းထားသော ပွဲများ ပြနေသည်။ အခြေအနေ ပြောင်းနိုင်သည်။');
    if (at == null) return base;
    final mmt = myanmarTime(at);
    final hh = mmt.hour.toString().padLeft(2, '0');
    final mm = mmt.minute.toString().padLeft(2, '0');
    return '$base ${viewerText(context, 'Updated', 'နောက်ဆုံး')} $hh:$mm MMT';
  }

  Future<void> refresh({bool silent = false}) async {
    await _feed.refresh(force: !silent);
    if (!silent && mounted && _feed.hasData && _feed.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(viewerText(context, 'Could not refresh. Showing the previous results.', 'ပြန်ဖွင့်မရပါ။ ယခင်ရလဒ်များ ပြထားသည်။')),
        ),
      );
    }
  }

  List<Map<String, dynamic>> playableLinks(dynamic raw) {
    final now = DateTime.now();
    // V22: malformed rows/dates must not crash link resolution.
    final rows = raw is List
        ? raw
              .whereType<Map>()
              .map((row) => Map<String, dynamic>.from(row))
              .toList()
        : const <Map<String, dynamic>>[];
    final filtered = rows.where((row) {
      if (row['is_active'] != true) return false;
      final from = DateTime.tryParse(row['available_from']?.toString() ?? '');
      final expiry = DateTime.tryParse(row['expires_at']?.toString() ?? '');
      if (from != null && now.isBefore(from.toLocal())) return false;
      if (expiry != null && !now.isBefore(expiry.toLocal())) return false;
      final useWeb = row['use_webview'] == true;
      final url = useWeb
          ? (row['webview_url']?.toString() ?? '')
          : (row['stream_url']?.toString() ?? '');
      return url.trim().isNotEmpty;
    }).toList();

    int healthRank(Map<String, dynamic> row) {
      switch ((row['health_status'] ?? 'unknown').toString()) {
        case 'healthy':
          return 0;
        case 'unknown':
          return 1;
        case 'slow':
          return 2;
        default:
          return 3;
      }
    }

    int formatRank(Map<String, dynamic> row) {
      if (row['use_webview'] == true) return 9;
      final type = (row['stream_type'] ?? 'auto').toString().toLowerCase();
      final url = (row['stream_url'] ?? '').toString().toLowerCase();

      if (type == 'hls' || type == 'm3u8' || url.contains('.m3u8')) return 0;

      // On Web, especially iPhone WebKit, current mpegts.js can play healthy
      // FLV via ManagedMediaSource while ClearKey DASH is not supported by
      // Safari. Put FLV ahead of DASH in the chooser so the first tap has the
      // best chance of actually starting.
      if (kIsWeb && (type == 'flv' || url.contains('.flv'))) return 1;
      if (type == 'mp4' || url.contains('.mp4')) return 2;
      if (type == 'dash' || type == 'mpd' || url.contains('.mpd')) return 3;
      if (type == 'auto') return 4;
      if (type == 'flv' || url.contains('.flv')) return 5;
      return 6;
    }

    filtered.sort((a, b) {
      final h = healthRank(a).compareTo(healthRank(b));
      if (h != 0) return h;

      // HLS first gives Android, iPhone and browser clients the most portable
      // source before falling back to DASH/direct/FLV.
      final f = formatRank(a).compareTo(formatRank(b));
      if (f != 0) return f;

      final ap = _safeInt(a['priority'], 100);
      final bp = _safeInt(b['priority'], 100);
      return ap.compareTo(bp);
    });
    return filtered;
  }

  String _normalizedWebReferer(
    Map<String, dynamic> link,
    Map<String, dynamic> match,
  ) {
    final referer = (link['referer'] ?? '').toString().trim();
    if (!kIsWeb || referer.isEmpty) return referer;

    Uri? uri;
    try {
      uri = Uri.parse(referer);
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      return referer;
    }

    final host = uri.host.toLowerCase();
    final isFawa =
        host == 'fawanews.sc' ||
        host == 'www.fawanews.sc' ||
        host.endsWith('.fawanews.sc');
    if (!isFawa) return referer;

    final path = uri.path.trim();
    if (path.isNotEmpty && path != '/') return referer;

    final home = (match['home_team'] ?? '').toString().trim();
    final away = (match['away_team'] ?? '').toString().trim();
    if (home.isEmpty || away.isEmpty) return referer;

    final slug = Uri.encodeComponent('$home vs $away');
    return 'http://www.fawanews.sc/$slug.html';
  }

  Future<void> openPlayer(Map<String, dynamic> match) async {
    if (_openingPlayer || !mounted) return;
    _openingPlayer = true;
    try {
      await _openPlayer(match);
    } finally {
      _openingPlayer = false;
    }
  }

  String _matchTitle(Map<String, dynamic> match) =>
      '${englishKnownFootballName((match['home_team'] ?? 'Home').toString())}'
      ' vs ${englishKnownFootballName((match['away_team'] ?? 'Away').toString())}';

  String _streamDisplayLabel(Map<String, dynamic> row, int index) {
    final raw = shortMatchLineLabel(
      (row['label'] ?? row['resolution'] ?? 'Server').toString(),
    );
    return RegExp(r'^YYZB\b', caseSensitive: false).hasMatch(raw)
        ? englishStreamLabel(raw, index: index)
        : raw;
  }

  Future<void> _openPlayer(Map<String, dynamic> match) async {
    final matchId = match['id']?.toString() ?? '';
    final watchTappedAtMs = DateTime.now().millisecondsSinceEpoch;
    final watchToSourcesClock = Stopwatch()..start();
    unawaited(
      AnalyticsService.capture(
        'watch tapped',
        properties: {
          'match_id': matchId,
          'league': (match['league'] ?? '').toString(),
          'is_live': _matchLive(match),
          'advertised_lines': _safeInt(match['stream_count']),
        },
      ),
    );

    final advertisedBefore = _safeInt(match['stream_count']);
    final links = await loadPlayerSources(context, () => _resolveLinks(match));
    watchToSourcesClock.stop();
    if (links == null || !mounted) return;
    // Playback startup_ms starts only after the player opens. This separate
    // phase shows the time users spend waiting for protected line metadata.
    // Emit only counts and durations; never a stream URL, key, or token.
    unawaited(
      AnalyticsService.capture(
        'stream sources loaded',
        properties: {
          'source': 'featured',
          'viewer_tab': widget.combatOnly ? 'combat' : 'live',
          'match_id': matchId,
          'resolution_ms': watchToSourcesClock.elapsedMilliseconds,
          'count': links.length,
        },
      ),
    );

    // Keep the visible count synchronized after link resolution. The protected
    // API path now replaces stale mirror rows, so this can correct both added
    // and removed Admin servers.
    final currentCount = _safeInt(match['stream_count']);
    if (links.length != currentCount) {
      match['stream_count'] = links.length;
      match['stream_links'] = links;
      match['public_stream_count'] = links.length;
      if (mounted) setState(() {});
    }

    if (links.isEmpty) {
      await AnalyticsService.capture(
        'stream unavailable',
        properties: {
          'match_id': matchId,
          'reason': 'protected_api_returned_no_lines',
          'advertised_lines': advertisedBefore,
        },
      );
      if (!mounted) return;
      final advertised = advertisedBefore;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            advertised > 0
                ? viewerText(
                    context,
                    'Could not load the $advertised configured line(s). '
                        'Please tap WATCH again in a moment.',
                    'လိုင်း $advertised ခု ဖွင့်မရပါ။ ခဏနေပြီး WATCH ကို ပြန်နှိပ်ပါ။')
                : viewerText(context, 'Stream is not available yet.',
                    'လိုင်း မရသေးပါ။'),
          ),
        ),
      );
      return;
    }

    final nativeSources = playbackSources(
      links
          .where((x) => x['use_webview'] != true)
          .toList()
          .asMap()
          .entries
          .map((entry) {
            final x = entry.value;
            return <String, dynamic>{
              'id': x['id']?.toString(),
              'label': _streamDisplayLabel(x, entry.key),
              'streamType': (x['stream_type'] ?? 'auto').toString(),
              'url': (x['stream_url'] ?? '').toString(),
              'referer': _normalizedWebReferer(x, match),
              'origin': (x['origin'] ?? '').toString(),
              'keyId': (x['key_id'] ?? '').toString(),
              'keyData': (x['key_data'] ?? '').toString(),
              // Backend-3: key_data is no longer sent; the license URL
              // inside the encrypted session is used at play time.
              'hasClearKey': x['has_clearkey'] == true,
              'clearkeyLicenseUrl':
                  (x['clearkey_license_url'] ?? '').toString(),
              'resolution': (x['resolution'] ?? '').toString(),
              'healthStatus': (x['health_status'] ?? 'unknown').toString(),
              'priority': _safeInt(x['priority'], 100),
              'blockedReason': (x['blocked_reason'] ?? '').toString(),
              'viewerMessage': (x['viewer_message'] ?? '').toString(),
            };
          })
          .where((x) => (x['url'] as String).trim().isNotEmpty)
          .toList(),
      preferResponseRoute: true,
      viewerTab: widget.combatOnly ? 'combat' : 'live',
    );

    // B1#3/F3#60: rank lines locally (no probing traffic). Data saver
    // or Wi-Fi-only-HD on a metered link prefers lower resolution.
    final prefs = ViewerPreferences.instance;
    final connectivity = viewerConnectivityCached();
    final preferLowData = prefs.dataSaver ||
        (prefs.wifiOnlyHd && connectivity.metered);
    final rankedSources = rankLines(nativeSources, preferLowData: preferLowData);
    nativeSources
      ..clear()
      ..addAll(rankedSources);
    final visibleIndices = List<int>.generate(nativeSources.length, (i) => i);
    if (nativeSources.isEmpty) {
      await AnalyticsService.capture(
        'stream unavailable',
        properties: {
          'match_id': matchId,
          'reason': 'no_native_sources',
          'resolved_lines': links.length,
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(viewerText(context, 'This match currently has no native stream.', 'ဒီပွဲအတွက် လိုင်း မရှိသေးပါ။')),
        ),
      );
      return;
    }

    var selectedIndex = 0;
    var chooserDurationMs = 0;
    // Viewer-19: a single unblocked line opens directly, no extra tap.
    final unblockedVisible = visibleIndices.where((i) =>
        (nativeSources[i]['blockedReason'] ?? '').toString().trim().isEmpty).toList();
    final skipChooser = (visibleIndices.length == 1 &&
            unblockedVisible.length == 1) ||
        (prefs.autoBestLine && unblockedVisible.isNotEmpty);

    // Web downloads its player engine while the user is choosing a line,
    // removing that network wait from the first-frame startup measurement.
    // Android and iOS implement this as a no-op because their engines ship in
    // the app.
    NativePlayer.prewarm(sources: nativeSources);

    if (skipChooser) {
      selectedIndex = unblockedVisible.first; // V-1: never blocked first line
    } else {
      final chooserClock = Stopwatch()..start();
      final picked = await showModalBottomSheet<int>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) {
          final colors = Theme.of(sheetContext).colorScheme;

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: nativeSources.length <= 4 ? .52 : .72,
            minChildSize: .38,
            maxChildSize: .90,
            builder: (context, scrollController) {
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                viewerText(sheetContext, 'Choose line', 'လိုင်း ရွေးပါ'),
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                viewerText(sheetContext, 'Best available lines are shown first', 'အကောင်းဆုံး လိုင်းများ အရင် ပြထားသည်'),
                                style: TextStyle(
                                  color: colors.primary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _matchTitle(match),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: viewerText(sheetContext, 'Close', 'ပိတ်မယ်'),
                          onPressed: () => Navigator.pop(sheetContext),
                          icon: const Icon(Icons.close_rounded),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: colors.primaryContainer,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            viewerText(sheetContext, '${visibleIndices.length} lines', 'လိုင်း ${visibleIndices.length} ခု'),
                            style: TextStyle(
                              color: colors.onPrimaryContainer,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.separated(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(14, 10, 14, 22),
                      itemCount: visibleIndices.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final sourceIndex = visibleIndices[index];
                        final source = nativeSources[sourceIndex];
                        final blocked = (source['blockedReason'] ?? '')
                            .toString()
                            .trim()
                            .isNotEmpty;
                        final lineName = compactStreamLineTitle(
                          label: (source['label'] ?? '').toString(),
                          resolution: (source['resolution'] ?? '').toString(),
                          streamType: (source['streamType'] ?? 'auto')
                              .toString(),
                          index: sourceIndex,
                        );
                        final blockedText = blocked
                            ? ((source['viewerMessage'] ?? '').toString().trim().isNotEmpty
                                ? (source['viewerMessage']).toString().trim()
                                : (source['blockedReason']).toString().trim())
                            : '';
                        // Never render URLs/tokens from upstream reasons.
                        final safeBlocked = blockedText.contains('http') ||
                                blockedText.length > 120
                            ? viewerText(context,
                                'This line is unavailable right now.',
                                'ဒီလိုင်း လောလောဆယ် မရပါ။')
                            : blockedText;
                        final recommended = !blocked &&
                            index == visibleIndices.indexWhere((i) =>
                                (nativeSources[i]['blockedReason'] ?? '')
                                    .toString().trim().isEmpty);
                        return Material(
                          color: colors.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: colors.outlineVariant.withValues(
                                alpha: .55,
                              ),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            minTileHeight: 48,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            onTap: blocked
                                ? null
                                : () =>
                                      Navigator.pop(sheetContext, sourceIndex),
                            leading: Icon(
                              blocked
                                  ? Icons.lock_outline_rounded
                                  : Icons.live_tv_rounded,
                              size: 20,
                            ),
                            title: Text(
                              lineName,
                              maxLines: 2,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: blocked
                                ? Text(safeBlocked,
                                    style: const TextStyle(height: 1.35))
                                : Text([
                                    if (recommended)
                                      viewerText(context, 'Recommended',
                                          'အကြံပြုထားသည်'),
                                    ...lineTags(
                                      label: (source['label'] ?? '').toString(),
                                      resolution:
                                          (source['resolution'] ?? '').toString(),
                                      streamType:
                                          (source['streamType'] ?? 'auto').toString(),
                                    ),
                                  ].join(' · ')),
                            trailing: recommended
                                ? const Icon(Icons.star_rounded, size: 18)
                                : null,
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      );

      chooserClock.stop();
      if (picked == null) return;
      selectedIndex = picked;
      // Included in the stream-selected event below; user choice time must
      // not be mistaken for network or video buffering latency.
      chooserDurationMs = chooserClock.elapsedMilliseconds;
    }

    final selectedSource = nativeSources[selectedIndex];
    unawaited(
      AnalyticsService.capture(
        'stream selected',
        properties: {
          'match_id': matchId,
          'line_count': nativeSources.length,
          'selected_index': selectedIndex,
          'chooser_ms': chooserDurationMs,
          'stream_type': (selectedSource['streamType'] ?? 'auto').toString(),
          'resolution': (selectedSource['resolution'] ?? '').toString(),
          'health_status': (selectedSource['healthStatus'] ?? 'unknown')
              .toString(),
        },
      ),
    );

    // F3#61: warn before HD on mobile data (can be turned off).
    final selectedHeight = int.tryParse(RegExp(r'(\d{3,4})')
            .firstMatch((selectedSource['resolution'] ?? '').toString())
            ?.group(1) ??
        '') ??
        0;
    if (prefs.meteredWarning &&
        connectivity.metered &&
        selectedHeight >= 720 &&
        mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(viewerText(dialog, 'Mobile data', 'Mobile data')),
          content: Text(viewerText(dialog,
              'This HD line may use a lot of mobile data. Continue?',
              'ဒီ HD line က mobile data အများကြီး ကုန်နိုင်သည်။ ဆက်ဖွင့်မလား။')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(viewerText(dialog, 'Cancel', 'မဖွင့်တော့ပါ'))),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(viewerText(dialog, 'Watch', 'ကြည့်မယ်'))),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }
    try {
      if (!mounted) return;
      await NativePlayer.open(
        context: context,
        sources: nativeSources,
        selectedIndex: selectedIndex,
        title: _matchTitle(match),
        matchId: matchId,
        watchTappedAtMs: watchTappedAtMs,
        scoreLabel: prefs.spoilerFree ? null : scoreLabel(match),
      );
      unawaited(prefs.recordWatched(
          title: _matchTitle(match), matchId: matchId));
      await AnalyticsService.capture(
        'player opened',
        properties: {
          'match_id': matchId,
          'stream_type': (selectedSource['streamType'] ?? 'auto').toString(),
        },
      );
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      await AnalyticsService.capture(
        'player open failed',
        properties: {
          'match_id': matchId,
          'stream_type': (selectedSource['streamType'] ?? 'auto').toString(),
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(viewerText(context, 'Player could not be opened.', 'Player ဖွင့်မရပါ။'))),
      );
    }
  }

  Future<void> _openTelegramContact() async {
    try {
      final contactUri = telegramContactUri();
      if (contactUri == null) return;
      final opened = await launchUrl(contactUri,
          mode: LaunchMode.externalApplication);
      if (opened) return;
    } catch (error, stack) {
      logCaughtError('home_page', error, stack);
      // Keep the Viewer usable when the platform cannot open the link.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(viewerText(context, 'Could not open Telegram.', 'Telegram ဖွင့်မရပါ။'))),
      );
    }
  }

  String? _cardMeta(BuildContext context, Map<String, dynamic> m, DateTime? kickoff) {
    final parts = <String>[];
    final prefs = ViewerPreferences.instance;
    // B1#10 score (only when feed carries it) + F2#49 spoiler-free.
    final score = scoreLabel(m);
    if (score != null && !prefs.spoilerFree) parts.add(score);
    // F2#56 venue/round from existing data only.
    final venue = (m['venue'] ?? m['stadium'] ?? '').toString().trim();
    if (venue.isNotEmpty && venue != 'null') parts.add(venue);
    final round = (m['round'] ?? '').toString().trim();
    if (round.isNotEmpty && round != 'null') parts.add(round);
    // B1#11 countdown + F2#47 friendly MMT label for upcoming matches.
    if (kickoff != null && !_matchLive(m)) {
      final countdown = kickoffCountdown(kickoff, DateTime.now());
      if (countdown != null) {
        parts.add(viewerText(context, 'in $countdown', '$countdown ကျန်'));
      }
      final burmese = Localizations.localeOf(context).languageCode == 'my';
      parts.add(friendlyKickoffLabel(
          myanmarTime(kickoff), myanmarTime(DateTime.now()),
          burmese: burmese));
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Future<void> _addToCalendar(BuildContext context, String title,
      DateTime kickoff, Map<String, dynamic> m) async {
    // F2#57: share an .ics; the OS calendar owns the reminder.
    final ics = matchIcs(
      title: title,
      kickoffUtc: kickoff.toUtc(),
      league: (m['league'] ?? '').toString(),
      matchId: m['id']?.toString(),
    );
    try {
      await SharePlus.instance.share(ShareParams(
        files: [
          XFile.fromData(Uint8List.fromList(utf8.encode(ics)),
              name: 'match.ics', mimeType: 'text/calendar'),
        ],
        title: title,
      ));
    } catch (error, stack) {
      logCaughtError('add to calendar', error, stack);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(viewerText(context,
              'Calendar is unavailable on this device.',
              'ဒီဖုန်းတွင် Calendar မရပါ။')),
        ));
      }
    }
  }

  /// B1#7/F2#54 search in its own page (Live tab stays clutter-free),
  /// over matches already loaded (no extra network/Vercel).
  Future<void> _openMatchSearch() async {
    final rows = _feed.data ?? const <Map<String, dynamic>>[];
    final picked = await showSearch<Map<String, dynamic>?>(
      context: context,
      delegate: _MatchSearchDelegate(rows),
    );
    if (picked != null && mounted) await openPlayer(picked);
  }

  Future<void> _openAppMenu() async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) {
        final colors = Theme.of(sheetContext).colorScheme;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: .12),
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: Icon(
                      Icons.sports_soccer_rounded,
                      color: colors.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'NCA',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        FutureBuilder<String>(
                          future: _versionLabel,
                          builder: (context, snapshot) => Text(
                            snapshot.data ?? 'V9.8 • Live streams',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.sports_mma_outlined),
                title: Text(viewerText(sheetContext, 'Combat Sports', 'ကိုယ်ခံပညာ အားကစား'),
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => HomePage(combatOnly: true, sharedMatches: _feed.data),
                  ));
                },
              ),
              ThemeModeButton(
                asListTile: true,
                systemLabel: viewerText(sheetContext, 'System', 'စနစ်'),
                lightLabel: viewerText(sheetContext, 'Light', 'အလင်း'),
                darkLabel: viewerText(sheetContext, 'Dark', 'အမှောင်'),
                appearanceLabel:
                    viewerText(sheetContext, 'Appearance', 'အသွင်အပြင်'),
                tooltipPrefix:
                    viewerText(sheetContext, 'Theme', 'အသွင်အပြင်'),
              ),
              // Viewer-3: manual language override.
              AnimatedBuilder(
                animation: ViewerLanguageController.instance,
                builder: (context, _) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.language_rounded),
                  title: Text(viewerText(context, 'Language', 'ဘာသာစကား'),
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: Wrap(spacing: 8, children: [
                    for (final (value, label) in [
                      ('system', viewerText(context, 'System', 'စနစ်')),
                      ('en', 'English'),
                      ('my', 'မြန်မာ'),
                    ])
                      ChoiceChip(
                        label: Text(label),
                        selected:
                            ViewerLanguageController.instance.choice == value,
                        onSelected: (_) => ViewerLanguageController.instance
                            .setChoice(value),
                      ),
                  ]),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.monitor_heart_outlined),
                title: Text(
                  viewerText(sheetContext, 'Connection diagnostics', 'ချိတ်ဆက်မှု စစ်ဆေးခြင်း'),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: Text(viewerText(sheetContext, 'Check API and fallback connectivity', 'API နှင့် အရန် ချိတ်ဆက်မှု စစ်ရန်')),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const NetworkDiagnosticsPage(),
                    ),
                  );
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.system_update_alt_rounded),
                title: Text(
                  viewerText(sheetContext, 'Check for updates', 'Update စစ်ရန်'),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: FutureBuilder<String>(
                  future: _updateVersionLabel,
                  builder: (context, snapshot) => Text(
                    snapshot.data ?? 'Check and install the latest NCA APK',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  AppUpdateService.check(context, force: true);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notifications_outlined),
                title: Text(
                    viewerText(context, 'Notifications', 'အသိပေးချက်များ'),
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: Text(viewerText(context,
                    'Match alerts and update notices (Android settings)',
                    'ပွဲအသိပေးချက်များ (Android settings)')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  ViewerNotifications.instance.openNotificationSettings();
                },
              ),
              // V16: analytics opt-out.
              StatefulBuilder(
                builder: (context, setSheetState) => SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.analytics_outlined),
                  title: Text(
                    viewerText(sheetContext, 'Usage analytics', 'အသုံးပြုမှု စာရင်း'),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(viewerText(sheetContext,
                      'Anonymous usage events only. No stream URLs or hostnames.',
                      'အမည်မဖော်သော အသုံးပြုမှုသာ။ stream URL မပါပါ။')),
                  value: !AnalyticsService.optedOut,
                  onChanged: (enabled) async {
                    await AnalyticsService.setOptedOut(!enabled);
                    setSheetState(() {});
                  },
                ),
              ),
              const ViewerSettingsSection(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.send_outlined),
                title: Text(viewerText(sheetContext, 'Contact Telegram', 'Telegram ဆက်သွယ်ရန်'),
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                subtitle: const Text('@$telegramContactHandle'),
                trailing: const Icon(Icons.open_in_new_rounded),
                onTap: _openTelegramContact,
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HomeWidgetBridge.pendingMatchId.removeListener(_onWidgetMatch);
    _feed.dispose();
    _debounce?.cancel();
    _feedRefresh?.cancel();
    _updateCheckTimer?.cancel();
    _rationaleTimer?.cancel();
    _onboardingTimer?.cancel();
    final c = _channel;
    final supabase = _supabaseClientOrNull();
    if (c != null && supabase != null) supabase.removeChannel(c);
    super.dispose();
  }

  bool _combatMatch(Map<String, dynamic> row) => row['source'] == 'combat' ||
      (row['source'] == null &&
          RegExp(r'\b(?:combat sports|mma|ufc|boxing|one championship|one friday fights|one fight night)\b',
                  caseSensitive: false)
              .hasMatch(row['league']?.toString() ?? ''));

  bool _matchLive(Map<String, dynamic> row) =>
      row['is_live'] == true && !viewerMatchIsFinished(row);

  DateTime? _matchKickoff(Map<String, dynamic> row) =>
      DateTime.tryParse(row['kickoff_at']?.toString() ?? '');

  String _combatGroup(Map<String, dynamic> row, DateTime now) {
    if (_matchLive(row)) return 'Live Now';
    return _matchKickoff(row)?.isAfter(now) == true ? 'Upcoming' : 'Scheduled';
  }

  String _matchGroup(Map<String, dynamic> row, DateTime now) {
    if (widget.combatOnly) return _combatGroup(row, now);
    if (_matchLive(row)) return 'Live Now';
    if (viewerMatchIsFinished(row)) return 'Finished';
    return _matchKickoff(row)?.isAfter(now) == true ? 'Upcoming' : 'Scheduled';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 52,
        titleSpacing: 14,
        title: Text(
          widget.combatOnly
              ? viewerText(context, 'Combat Sports', 'ကိုယ်ခံပညာ အားကစား')
              : viewerText(context, 'Live', 'တိုက်ရိုက်'),
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w900,
            letterSpacing: -.25,
          ),
        ),
        actions: [
          if (!widget.combatOnly) IconButton(
            tooltip: viewerText(context, 'Search matches', 'ပွဲ ရှာရန်'),
            icon: const Icon(Icons.search_rounded),
            onPressed: _openMatchSearch,
          ),
          if (!widget.combatOnly) IconButton(
            tooltip: viewerText(context, 'Highlights', 'အနှစ်ချုပ်'),
            icon: const Icon(Icons.movie_outlined),
            onPressed: () {
              if (widget.onTabSelected != null) { widget.onTabSelected!(7); return; }
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const HighlightsSourcePage()));
            },
          ),
          AnimatedBuilder(
            animation: _feed,
            builder: (context, _) => IconButton(
              tooltip: viewerText(context, 'Refresh', 'ပြန်စမ်းမယ်'),
              onPressed: _feed.loading ? null : () => refresh(),
              icon: _feed.loading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2))
                  : const Icon(Icons.refresh_rounded),
            ),
          ),
          if (!widget.combatOnly) IconButton(
            tooltip: viewerText(context, 'Settings', 'ဆက်တင်များ'),
            onPressed: _openAppMenu,
            icon: const Icon(Icons.tune_rounded),
          ),
          const SizedBox(width: 3),
        ],
      ),
      body: AnimatedBuilder(
        animation: _feed,
        builder: (context, _) {
          if (_feed.loading && !_feed.hasData) {
            return const _PremiumLoading();
          }
          if (_feed.error != null && !_feed.hasData) {
            return _StateMessage(
              icon: Icons.cloud_off_outlined,
              title: viewerText(context, 'Live feed unavailable', 'ပွဲစာရင်း ဖွင့်မရပါ'),
              subtitle: viewerText(context,
                  "Couldn't load matches. Check your connection and try again.",
                  'အင်တာနက်ချိတ်ဆက်မှုကို စစ်ပြီး ပြန်စမ်းပါ။'),
              onPressed: refresh,
              onSecondary: widget.onTabSelected == null
                  ? null
                  : () => widget.onTabSelected!(6),
            );
          }
          final stale = _feed.hasData && (_feed.error != null || _lastLiveSuccess == null);

          final now = DateTime.now();
          final recentKickoff = now.subtract(const Duration(hours: 6));
          final matches = (_feed.data ?? const <Map<String, dynamic>>[])
              .where((row) {
            if (_combatMatch(row) != widget.combatOnly) return false;
            if (!widget.combatOnly) return true;
            return !viewerMatchIsFinished(row) &&
                (_matchLive(row) || _matchKickoff(row)?.isAfter(recentKickoff) == true ||
                (_matchKickoff(row) == null && (row['source_civil_date']?.toString() ?? '')
                    .compareTo(now.toUtc().toIso8601String().substring(0, 10)) >= 0));
          }).toList();
          if (widget.combatOnly) {
            String order(Map<String, dynamic> row) {
              final group = _combatGroup(row, now);
              final time = _matchKickoff(row)?.toUtc().toIso8601String() ?? row['source_civil_date'] ?? '';
              return "${group == 'Live Now' ? 0 : group == 'Upcoming' ? 1 : 2} $time ${row['id']}";
            }
            matches.sort((a, b) => order(a).compareTo(order(b)));
          }
          final linkedIndex = matches.indexWhere(
            (m) => m['id']?.toString() == _initialMatchId,
          );
          if (matches.isEmpty) {
            return _StateMessage(
              icon: Icons.sports_soccer_outlined,
              title: widget.combatOnly
                  ? viewerText(context, 'No combat events now', 'ပွဲများ မရှိသေးပါ')
                  : viewerText(context, 'No matches now', 'ပွဲများ မရှိသေးပါ'),
              subtitle: stale
                  ? viewerText(context,
                      'The saved feed is empty. Refresh to check the current schedule.',
                      'သိမ်းထားသော စာရင်း ဗလာဖြစ်နေသည်။ ပြန်စမ်းပါ။')
                  : viewerText(context,
                      'New matches will appear here automatically. Channels and Highlights may already have content.',
                      'ပွဲအသစ်များ အလိုအလျောက် ပေါ်လာမည်။ Channels နှင့် Highlights ကို ကြည့်ပါ။'),
              onPressed: refresh,
              onSecondary: widget.onTabSelected == null || widget.combatOnly
                  ? null
                  : () => widget.onTabSelected!(6),
            );
          }

          final groups = <String, List<Map<String, dynamic>>>{
            'Live Now': [],
            'Upcoming': [],
            'Scheduled': [],
            'Finished': [],
          };
          for (final match in matches) {
            groups[_matchGroup(match, now)]!.add(match);
          }
          // V-17: favorites pin within their group only (live group
          // stays above upcoming), same order phone and wide.
          final prefs = ViewerPreferences.instance;
          if (prefs.favoriteTeams.isNotEmpty ||
              prefs.favoriteLeagues.isNotEmpty) {
            for (final key in groups.keys.toList()) {
              final group = groups[key]!;
              groups[key] = [
                ...group.where(prefs.isFavoriteMatch),
                ...group.where((m) => !prefs.isFavoriteMatch(m)),
              ];
            }
          }
          var visible = groups.values.expand((group) => group).toList();
          // V3-14: linked match pinned above group ordering.
          if (_initialMatchId != null) {
            final pin = visible.indexWhere(
                (m) => m['id']?.toString() == _initialMatchId);
            if (pin > 0) visible.insert(0, visible.removeAt(pin));
          }

          // Viewer-18: one card builder shared by the phone list and the
          // wide two-column layout (natural heights, no fixed extent).
          Widget matchCardFor(Map<String, dynamic> match) {
          final m = match;
          // V3-15: compute once per row object, not per card build.
          final fallbackCount = _safeInt(m['stream_count']);
          final cachedCount = _displayCountCache[m];
          final int displayCount;
          if (cachedCount != null && cachedCount.fallback == fallbackCount) {
            displayCount = cachedCount.count;
          } else {
            final links = playableLinks(m['stream_links']);
            final nativeLinkCount = links.where((x) {
              if (x['use_webview'] == true) return false;
              return (x['stream_url']?.toString() ?? '').trim().isNotEmpty;
            }).length;
            displayCount = nativeLinkCount > fallbackCount
                ? nativeLinkCount
                : fallbackCount;
            _displayCountCache[m] =
                (count: displayCount, fallback: fallbackCount);
          }
          final kickoff = DateTime.tryParse(
            m['kickoff_at']?.toString() ?? '',
          )?.toLocal();
          final canWatch = displayCount > 0;

          final matchCard = PremiumMatchCard(
            eventTitle: widget.combatOnly ? m['event_title']?.toString() : null,
            metaLabel: widget.combatOnly && kickoff == null && m['source_civil_date'] != null
                ? "Source date · ${m['source_civil_date']}"
                : _cardMeta(context, m, kickoff),
            league: englishKnownFootballName(
              (m['league'] ?? 'Football').toString(),
              kind: 'league',
            ),
            homeName: englishKnownFootballName(
              (m['home_team'] ?? 'Home').toString(),
            ),
            awayName: englishKnownFootballName(
              (m['away_team'] ?? 'Away').toString(),
            ),
            homeLogo: m['home_logo_url']?.toString(),
            awayLogo: m['away_logo_url']?.toString(),
            kickoff: kickoff == null ? null : myanmarTime(kickoff),
            timeZoneLabel: 'MMT',
            isLive: _matchLive(m),
            canWatch: canWatch,
            // V33: label by match state; upcoming/finished are not LIVE.
            actionLabel: canWatch
                ? ((_matchLive(m) ? 'WATCH LIVE' : 'WATCH') +
                      (displayCount > 1
                          ? '  •  $displayCount LINES'
                          : ''))
                : 'NOT READY',
            onWatch: () => openPlayer(m),
          );
          final title = widget.combatOnly && m['event_title'] != null
              ? m['event_title'].toString()
              : "${m['home_team'] ?? 'Home'} vs ${m['away_team'] ?? 'Away'}";
          final canRemind = !kIsWeb &&
              defaultTargetPlatform == TargetPlatform.android &&
              m['id'] != null &&
              m['is_finished'] != true &&
              kickoff != null &&
              kickoff.isAfter(now);
          final linked = _initialMatchId != null &&
              m['id']?.toString() == _initialMatchId;
          final highlightedCard = linked
              ? Semantics(
                  label: viewerText(context, 'Shared match', 'မျှဝေထားသော ပွဲ'),
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2),
                    ),
                    child: matchCard,
                  ),
                )
              : matchCard;
          final reminderSet = _reminderIds.contains(m['id']?.toString());
          final isFavorite = ViewerPreferences.instance.isFavoriteMatch(m);
          // Compact action row (B1#2/#16, F2#57, F5#75): 36dp, icons only
          // plus the existing reminder affordance when upcoming.
          final card = Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            highlightedCard,
            SizedBox(
              height: 36,
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: viewerText(context, 'Favorite team', 'ကြိုက်သောအသင်း'),
                  icon: Icon(isFavorite ? Icons.star_rounded : Icons.star_border_rounded, size: 19),
                  onPressed: () async {
                    final prefs = ViewerPreferences.instance;
                    final home = (m['home_team'] ?? '').toString().trim().toLowerCase();
                    final away = (m['away_team'] ?? '').toString().trim().toLowerCase();
                    final league = (m['league'] ?? '').toString().trim().toLowerCase();
                    final teamFav = prefs.favoriteTeams.contains(home) ||
                        prefs.favoriteTeams.contains(away);
                    if (isFavorite && !teamFav) {
                      // League-only favorite: star turns the league off.
                      await prefs.toggleFavoriteLeague(league);
                    } else {
                      await prefs.update(() {
                        if (teamFav) {
                          prefs.favoriteTeams.remove(home);
                          prefs.favoriteTeams.remove(away);
                        } else {
                          for (final team in [home, away]) {
                            if (team.isNotEmpty &&
                                prefs.favoriteTeams.length < 50) {
                              prefs.favoriteTeams.add(team);
                            }
                          }
                        }
                      });
                    }
                    if (mounted) setState(() {});
                  },
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: viewerText(context, 'Share match', 'ပွဲ share ရန်'),
                  icon: const Icon(Icons.share_outlined, size: 18),
                  onPressed: () => shareMatch(context, title: title, matchId: m['id']?.toString()),
                ),
                if (kickoff != null && kickoff.isAfter(now))
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: viewerText(context, 'Add to calendar', 'Calendar ထည့်ရန်'),
                    icon: const Icon(Icons.event_outlined, size: 18),
                    onPressed: () => _addToCalendar(context, title, kickoff, m),
                  ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: viewerText(context, 'Report line', 'Line တိုင်ကြားရန်'),
                  icon: const Icon(Icons.flag_outlined, size: 18),
                  onPressed: () => showReportBrokenLine(context, matchId: m['id']?.toString()),
                ),
                if (canRemind)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: !_remindersLoaded
                        ? null
                        : () async {
                            final id = m['id'].toString();
                            final done = reminderSet
                                ? await _cancelKickoffReminder(context, id)
                                : await _scheduleKickoffReminder(context, id, title, kickoff);
                            if (!done || !mounted) return;
                            setState(() {
                              if (reminderSet) {
                                _reminderIds.remove(id);
                                _reminderKickoffs.remove(id);
                              } else {
                                _reminderIds.add(id);
                                _reminderKickoffs[id] =
                                    kickoff.millisecondsSinceEpoch;
                              }
                            });
                            unawaited(_persistReminderIds());
                          },
                    icon: Icon(
                      reminderSet ? Icons.notifications_active_rounded : Icons.notifications_none,
                      size: 18,
                    ),
                    label: Text(
                      reminderSet
                          ? viewerText(context, 'Reminder set', 'သတိပေးရန် ထားပြီး')
                          : viewerText(context, 'Remind me', 'သတိပေးပါ'),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
              ]),
            ),
          ]);
            return card;
          }

          // Viewer-18: cap content width on tablet/desktop/web.
          final wideHome = MediaQuery.sizeOf(context).width >= 900;
          return Center(child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wideHome ? 1120 : 760),
            child: Column(children: [
            if (_initialMatchId != null && linkedIndex < 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text(viewerText(context,
                      'The shared match is not in the current list.',
                      'မျှဝေထားသော ပွဲကို လက်ရှိ စာရင်းတွင် မတွေ့ပါ။')),
                ),
              ),
            if (_feed.loading) const LinearProgressIndicator(),
            if (stale)
              Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                  child: Row(children: [
                    Expanded(child: Text(_staleLabel(context))),
                    TextButton(onPressed: () => refresh(), child: Text(viewerText(context, 'Retry', 'ပြန်စမ်းမယ်'))),
                  ]),
                ),
              ),
            if (ViewerPreferences.instance.showRoutePill &&
                lastVerifiedPublicApiBase != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.route_outlined, size: 16),
                    label: Text(
                      lastVerifiedPublicApiBase == vercelBackupBase
                          ? viewerText(context,
                              'Backup connection (no VPN route)',
                              'အရန် ချိတ်ဆက်မှု သုံးနေသည် (VPN မပါသော လမ်းကြောင်း)')
                          : viewerText(context, 'Direct connection',
                              'တိုက်ရိုက် ချိတ်ဆက်မှု'),
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ),
              ),
            if (!_resumeDismissed &&
                ViewerPreferences.instance.lastWatched != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                child: Row(children: [
                  const Icon(Icons.play_circle_outline, size: 18),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      viewerText(
                          context,
                          'Last watched: ${ViewerPreferences.instance.lastWatched!['title'] ?? ''}',
                          'နောက်ဆုံးကြည့်ခဲ့တာ: ${ViewerPreferences.instance.lastWatched!['title'] ?? ''}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: viewerText(context, 'Dismiss', 'ပိတ်မယ်'),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(() => _resumeDismissed = true),
                  ),
                ]),
              ),
            Expanded(child: LayoutBuilder(builder: (context, constraints) {
              // Viewer-18: two columns on wide layouts; pairs keep natural
              // card heights so 200% text cannot overflow a fixed extent.
              if (constraints.maxWidth >= 720 && visible.isNotEmpty) {
                final entries = <Object>[];
                final linkedRow = _initialMatchId == null
                    ? null
                    : visible
                        .where((m) =>
                            m['id']?.toString() == _initialMatchId)
                        .firstOrNull;
                if (linkedRow != null) entries.add([linkedRow]);
                for (final group in groups.entries) {
                  final rows = group.value
                      .where((m) => !identical(m, linkedRow))
                      .toList();
                  for (var i = 0; i < rows.length; i += 2) {
                    entries.add(
                        rows.sublist(i, (i + 2).clamp(0, rows.length)));
                  }
                }
                return RefreshIndicator(
                  onRefresh: refresh,
                  child: ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 16),
                    itemCount: entries.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final pair = entry as List<Map<String, dynamic>>;
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: matchCardFor(pair[0])),
                          const SizedBox(width: 8),
                          Expanded(
                            child: pair.length > 1
                                ? matchCardFor(pair[1])
                                : const SizedBox.shrink(),
                          ),
                        ],
                      );
                    },
                  ),
                );
              }
              return RefreshIndicator(
              onRefresh: refresh,
              child: ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 16),
                itemCount: visible.isEmpty ? 1 : visible.length,
                separatorBuilder: (_, __) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  if (visible.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(viewerText(context, 'No matches right now', 'ပွဲများ မရှိသေးပါ')),
                    );
                  }
                  // Previous layout (owner 2026-12-19): match cards
                  // directly under the header, no group headings.
                  return matchCardFor(visible[index]);
                },
              ),

              );
            })),
            ]),
          ));
        },
      ),
      bottomNavigationBar: widget.combatOnly ? null : PremiumBottomNav(
        selectedIndex: 0,
        onSelected: (index) async {
          if(index!=0 && widget.onTabSelected!=null){widget.onTabSelected!(index);return;}
          if(index==7){await Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>const HighlightsSourcePage()));return;}
          if (index == 0) {
            await refresh(silent: true);
            return;
          }
          if (index == 6) {
            await Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const ChannelsPage()),
            );
            if (mounted && _liveNeedsRefresh) {
              await refresh(silent: true);
            }
            return;
          }
          final source = viewerSourceAt(index);
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => SourceBrowserPage(source: source),
            ),
          );
          if (mounted && _liveNeedsRefresh) {
            await refresh(silent: true);
          }
        },
      ),
    );
  }
}

class _PremiumLoading extends StatefulWidget {
  const _PremiumLoading();

  @override
  State<_PremiumLoading> createState() => _PremiumLoadingState();
}

class _PremiumLoadingState extends State<_PremiumLoading> {
  bool _slow = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    // Viewer-15: after ~8s explain the wait instead of a silent spinner.
    _timer = Timer(const Duration(seconds: 8), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest.withValues(alpha: .8),
        borderRadius: BorderRadius.circular(8),
      ),
    );
    // Viewer-15: skeleton match cards (static placeholders, no shimmer
    // cost) under the status pill, instead of a lone spinner. Scrollable
    // so landscape / 200% text cannot overflow.
    return Semantics(
      liveRegion: true,
      label: _slow
          ? 'Still loading. Check your connection.'
          : 'Loading live feed',
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceContainerHighest.withValues(
                        alpha: .55,
                      ),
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
                        Flexible(
                          child: Text(
                            _slow
                                ? viewerText(
                                    context,
                                    'Still loading — check your connection…',
                                    'ဆက်လက် ဖွင့်နေဆဲ — အင်တာနက် စစ်ပါ…',
                                  )
                                : viewerText(
                                    context,
                                    'Loading live feed…',
                                    'ပွဲစာရင်း ဖွင့်နေပါတယ်…',
                                  ),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                ExcludeSemantics(
                  child: Column(
                    children: [
                      for (var i = 0; i < 3; i++) ...[
                        Container(
                          key: ValueKey('home-skeleton-$i'),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: colors.outlineVariant.withValues(
                                alpha: .28,
                              ),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              bar(110, 14),
                              const SizedBox(height: 14),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  bar(46, 46),
                                  bar(64, 16),
                                  bar(46, 46),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [bar(90, 14), bar(90, 14)],
                              ),
                              const SizedBox(height: 14),
                              bar(double.infinity, 48),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StateMessage extends StatelessWidget {
  const _StateMessage({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
    this.onSecondary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Future<void> Function() onPressed;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    // Viewer-16: pull-to-refreshable, live-region announced.
    return RefreshIndicator(
      onRefresh: onPressed,
      child: LayoutBuilder(builder: (context, constraints) {
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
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
                child: Icon(icon, size: 29, color: colors.primary),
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
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.onSurfaceVariant, height: 1.35),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => onPressed(),
                icon: const Icon(Icons.refresh_rounded),
                label: Text(viewerText(context, 'REFRESH', 'ပြန်စမ်းမယ်')),
              ),
              if (onSecondary != null) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: onSecondary,
                  icon: const Icon(Icons.tv_outlined),
                  label: Text(viewerText(
                      context, 'Browse Channels', 'Channels ကြည့်မယ်')),
                ),
              ],
            ],
          ),
        ),
      ),
            ),
          ),
        );
      }),
    );
  }
}

Future<bool> _scheduleKickoffReminder(
  BuildContext context, String id, String title, DateTime kickoff,
) async {
  String? status;
  try {
    status = await const MethodChannel('football_stream/reminders')
        .invokeMethod<String>('schedule', {
          'id': id,
          'title': title,
          'kickoff': kickoff.millisecondsSinceEpoch,
          'language': Localizations.localeOf(context).languageCode,
          'quietHours': ViewerPreferences.instance.quietHours,
          'quietStartHour': ViewerPreferences.instance.quietStartHour,
          'quietEndHour': ViewerPreferences.instance.quietEndHour,
        });
  } on PlatformException {
    status = null;
  } on MissingPluginException {
    status = null;
  }
  if (!context.mounted) return status == 'scheduled';
  // V33: localised outcome instead of English-only snackbar.
  final message = switch (status) {
    'scheduled' => viewerText(context, 'Reminder scheduled for near kickoff.', 'ပွဲစခါနီး သတိပေးမည်။'),
    'permission' => viewerText(context, 'Allow notifications, then tap Remind me again.', 'အသိပေးချက် ခွင့်ပြုပြီး ပြန်နှိပ်ပါ။'),
    'disabled' => viewerText(context, 'Enable notifications in Android settings to use reminders.', 'Android settings တွင် အသိပေးချက် ဖွင့်ပါ။'),
    'invalid' => viewerText(context, 'A reminder is unavailable for this kickoff time.', 'ဒီအချိန်အတွက် သတိပေးရန် မရပါ။'),
    _ => viewerText(context, 'Could not schedule the reminder.', 'သတိပေးရန် ထားမရပါ။'),
  };
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  return status == 'scheduled';
}

Future<bool> _cancelKickoffReminder(BuildContext context, String id) async {
  String? status;
  try {
    status = await const MethodChannel('football_stream/reminders')
        .invokeMethod<String>('cancel', {'id': id});
  } on PlatformException {
    status = null;
  } on MissingPluginException {
    status = null;
  }
  if (!context.mounted) return status == 'cancelled';
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
    content: Text(status == 'cancelled'
        ? viewerText(context, 'Reminder cancelled.', 'သတိပေးရန် ဖျက်ပြီး။')
        : viewerText(context, 'Could not cancel the reminder.', 'ဖျက်မရပါ။')),
  ));
  return status == 'cancelled';
}

/// B1#7/F2#54: instant search over already-loaded matches, with local
/// search history. No network request is made for searching.
class _MatchSearchDelegate extends SearchDelegate<Map<String, dynamic>?> {
  _MatchSearchDelegate(this.rows);
  final List<Map<String, dynamic>> rows;

  String _title(Map<String, dynamic> m) =>
      '${m['home_team'] ?? ''} vs ${m['away_team'] ?? ''}';

  List<Map<String, dynamic>> _results(String q) {
    final needle = expandVoiceAliases(q);
    if (needle.isEmpty) return const [];
    final exact = rows.where((m) {
      final haystack =
          '${m['home_team']} ${m['away_team']} ${m['league']}'.toLowerCase();
      return haystack.contains(needle);
    }).take(30).toList();
    if (exact.isNotEmpty) return exact;
    // Voice mishearings / typos: nearest team or league first instead
    // of an empty list ("chao sea" still finds Chelsea).
    final scored = <(double, Map<String, dynamic>)>[];
    for (final m in rows) {
      var best = 0.0;
      for (final name in [m['home_team'], m['away_team'], m['league']]) {
        final score = fuzzySearchScore(needle, '${name ?? ''}');
        if (score > best) best = score;
      }
      if (best >= fuzzySearchThreshold) scored.add((best, m));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return scored.take(30).map((e) => e.$2).toList();
  }

  @override
  List<Widget> buildActions(BuildContext context) => [
        IconButton(
          tooltip: viewerText(context, 'Voice search', 'အသံဖြင့် ရှာရန်'),
          icon: const Icon(Icons.mic_rounded),
          onPressed: () async {
            final candidates = <String>{
              for (final m in rows) ...[
                '${m['home_team'] ?? ''}',
                '${m['away_team'] ?? ''}',
                '${m['league'] ?? ''}',
              ],
            };
            final heard = await VoiceSearch.recognizeQuery(candidates);
            if (!context.mounted) return;
            if (heard == null) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text(VoiceSearch.failureMessage(
                    burmese:
                        Localizations.localeOf(context).languageCode ==
                            'my')),
              ));
              return;
            }
            query = heard;
            showResults(context);
          },
        ),
        if (query.isNotEmpty)
          IconButton(
            icon: const Icon(Icons.clear_rounded),
            onPressed: () => query = '',
          ),
      ];

  @override
  Widget buildLeading(BuildContext context) => IconButton(
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: () => close(context, null),
      );

  @override
  Widget buildResults(BuildContext context) => _list(context);

  @override
  Widget buildSuggestions(BuildContext context) {
    if (query.trim().isEmpty) {
      final history = ViewerPreferences.instance.searchHistory;
      final recent = ViewerPreferences.instance.recentMatches;
      if (history.isEmpty && recent.isEmpty) {
        return Center(
          child: Text(viewerText(context, 'Search team or league',
              'အသင်း သို့မဟုတ် league ရှာပါ')),
        );
      }
      return ListView(children: [
        for (final entry in recent.take(5))
          ListTile(
            minTileHeight: 48,
            leading: const Icon(Icons.play_circle_outline_rounded),
            title: Text(entry['title'] ?? ''),
            subtitle: Text(viewerText(context, 'Recently watched', 'မကြာသေးမီ ကြည့်ခဲ့တာ')),
            onTap: () {
              final match = rows.where(
                  (m) => m['id']?.toString() == entry['matchId']).firstOrNull;
              if (match != null) close(context, match);
            },
          ),
        for (final item in history)
          ListTile(
            minTileHeight: 48,
            leading: const Icon(Icons.history_rounded),
            title: Text(item),
            onTap: () => query = item,
          ),
      ]);
    }
    return _list(context);
  }

  Widget _list(BuildContext context) {
    final results = _results(query);
    if (results.isEmpty) {
      return Center(
        child: Text(viewerText(
            context, 'No matches found', 'ပွဲ မတွေ့ပါ')),
      );
    }
    return ListView.builder(
      itemCount: results.length,
      itemBuilder: (context, index) {
        final match = results[index];
        return ListTile(
          minTileHeight: 48,
          leading: const Icon(Icons.sports_soccer_outlined),
          title: Text(_title(match)),
          subtitle: Text((match['league'] ?? '').toString()),
          onTap: () {
            unawaited(ViewerPreferences.instance.recordSearch(query));
            close(context, match);
          },
        );
      },
    );
  }
}
