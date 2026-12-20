import 'dart:async';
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
import '../public_guide_cache.dart';
import '../channel_match_search.dart';
import '../widgets/premium_bottom_nav.dart';
import 'home_page.dart';
import 'source_browser_page.dart';
import 'highlight_source_page.dart';
import '../viewer_navigation.dart';
import '../viewer_tab_cache.dart';
import '../viewer_language.dart';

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
  static final _edgeCatalogUrl = Uri.https(
    'nca-channels.go.altare.global',
    '/channels',
  );
  int _guideEpoch = 0;
  final search = TextEditingController();
  late Future<List<Map<String, dynamic>>> catalog;
  List<Map<String, dynamic>>? _lastChannels;
  DateTime? _catalogUpdatedAt;
  late final ScrollController _channelScroll;
  String? _openingChannel;
  String selectedGroup = 'All';
  Map<String, int> groupPositions = const {};
  Map<String, String> nextFootball = const {};
  Map<String, List<Map<String, dynamic>>> footballProgrammes = const {};
  List<Map<String, dynamic>> matchChoices = const [];
  String? selectedMatchId;
  Set<String> epgLinkedIds = const {};
  bool guideLoaded = false;
  final library = ChannelLibrary.instance;
  String libraryFilter = 'all';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final ui = ViewerTabCache.channelUi;
    selectedGroup = ui.group;
    selectedMatchId = ui.matchId;
    libraryFilter = ui.libraryFilter;
    search.text = ui.search;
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
        () => request('/tv-schedule?date=$date&days=3'),
        refresh: refresh,
      );
      if (!mounted || generation != _guideEpoch) return;
      _guideRows = data['channels'] as List? ?? const [];
      _rebuildGuide();
    } catch (_) {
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
      unawaited(_loadChannelEpg());
    }
  }

  void _rebuildGuide() {
    if (!mounted) return;
    final now = DateTime.now().toUtc();
    final result = <String, String>{};
    final football = <String, List<Map<String, dynamic>>>{};
    final linked = <String>{};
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
        final label = title.isNotEmpty ? title : extra;
        final live = !start.isAfter(now);
        result.putIfAbsent(id, () => '${live ? 'LIVE' : 'NEXT'} • $label');
        football.putIfAbsent(id, () => []).add(Map<String, dynamic>.from(item));
      }
    }
    setState(() {
      nextFootball = result;
      footballProgrammes = football;
      epgLinkedIds = linked;
      guideLoaded = true;
    });
    _guideClock?.cancel();
    var delay = const Duration(minutes: 1);
    for (final raw in _guideRows.whereType<Map>()) {
      for (final item
          in (raw['programmes'] as List? ?? const []).whereType<Map>()) {
        for (final key in ['start', 'end']) {
          final ms = item[key];
          if (ms is! num) continue;
          final until = DateTime.fromMillisecondsSinceEpoch(
            ms.toInt(),
            isUtc: true,
          ).difference(now);
          if (until > Duration.zero && until < delay) delay = until;
        }
      }
    }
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
      final data = await request('/matches');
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
      if (mounted)
        setState(() {
          matchChoices = matches;
          if (!matches.any((m) => m['id'].toString() == selectedMatchId))
            selectedMatchId = null;
        });
    } catch (_) {
      /* Channel and team search remain usable without fixtures. */
    }
  }

  Future<void> _loadGroupPositions({bool force = false}) async {
    if (!force && ViewerTabCache.channelGroupsFresh) {
      if (mounted)
        setState(() => groupPositions = ViewerTabCache.channelGroups);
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
    } catch (_) {
      // Keep default category order when its metadata can't be loaded.
    }
  }

  @override
  void dispose() {
    _guideClock?.cancel();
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
    final programmes =
        footballProgrammes[row['id'].toString()] ??
        const <Map<String, dynamic>>[];
    if (!channelMatchesProgrammeQuery(row, programmes, search.text))
      return false;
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
    final bases = viaVercel
        ? [vercelBackupBase]
        : VpnRoute.active != null
        ? publicApiBases()
        : [
            ...publicApiBases().where((base) => base != vercelBackupBase),
            if (expectedChannelList != null) vercelBackupBase,
          ];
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
            if (base != vercelBackupBase) rememberVerifiedPublicApiBase(base);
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
    final hedge = Timer.periodic(const Duration(milliseconds: 400), (timer) {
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

  Future<void> _saveChannelCatalog(List<Map<String, dynamic>> rows) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _savedCatalogKey,
        jsonEncode({
          'saved_at': DateTime.now().toUtc().toIso8601String(),
          // Persist public listing fields only: never store signed stream URLs,
          // authorization, DRM keys or other secrets in browser preferences.
          'channels': [
            for (final row in rows)
              {
                'id': row['id'],
                'name': row['name'],
                'category': row['category'],
                'image_url': row['image_url'],
              },
          ],
        }),
      );
    } catch (_) {
      // Cache is optional and must never block browsing or playback.
    }
  }

  Future<void> _restoreSavedCatalog() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_savedCatalogKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['channels'] is! List) return;
      final saved = DateTime.tryParse(decoded['saved_at']?.toString() ?? '');
      if (saved == null ||
          DateTime.now().toUtc().difference(saved.toUtc()) > _savedCatalogAge)
        return;
      final rows = (decoded['channels'] as List)
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList();
      if (!mounted || _lastChannels != null) return;
      ViewerTabCache.seedStaleChannelsIfMissing(rows);
      setState(() {
        _catalogUpdatedAt = saved;
        _lastChannels = rows;
      });
    } catch (_) {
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
        return Map<String, dynamic>.from(data);
      }
    } catch (_) {
      // Fall back to the regular catalog routes if the edge cache fails.
    }
    return null;
  }

  Future<List<Map<String, dynamic>>> load({
    bool force = false,
    bool bypassEdgeCache = false,
  }) async {
    final rows = await ViewerTabCache.loadChannels(() async {
      final cached = bypassEdgeCache ? null : await _loadEdgeCatalog();
      final data = cached ??
          await request(
            force ? '/channels?fresh=1' : '/channels',
            expectedChannelList: 'channels',
          );
      final fetched = (data['channels'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      _catalogUpdatedAt = DateTime.now();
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
    unawaited(_loadGroupPositions(force: !silent));
    unawaited(_loadChannelEpg(refresh: !silent));
    unawaited(_loadMatchChoices(force: !silent));
    try {
      await fresh;
    } catch (_) {
      if (!silent && mounted) {
        final hasSavedChannels = _lastChannels?.isNotEmpty ?? false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              hasSavedChannels
                  ? 'Network unavailable. Showing saved channel list.'
                  : 'Network unavailable.',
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
    if (_openingChannel != null) return;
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
                row['protected_proxy'] != true)
              return null;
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
            };
          })
          .whereType<Map<String, dynamic>>()
          .toList();
      if (!mounted) return;
      if (lines.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context, 'No active stream line for this channel.', 'ဒီချန်နယ်အတွက် လိုင်း မရှိပါ။')),
          ),
        );
        return;
      }
      final playerLines = playbackSources(
        lines,
        useVercel: viaVercel ? true : null,
        fallbackForDrmOnly: VpnRoute.active == null,
        preferResponseRoute: true,
        viewerTab: 'channels',
      );
      NativePlayer.prewarm(sources: playerLines);
      // Viewer-38b: record in Recently Watched only after the player
      // opens successfully, not before.
      await NativePlayer.open(
        context: context,
        sources: playerLines,
        selectedIndex: 0,
        title: channel['name']?.toString() ?? 'Channel',
        matchId: id,
        watchTappedAtMs: watchTappedAtMs,
      );
      unawaited(library.recordRecent(id).catchError((Object _) {}));
    } catch (_) {
      if (mounted) {
        // Do not expose upstream URLs, auth tokens or internal error strings.
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Channel connection failed. Check the network and retry.',
            ),
            action: SnackBarAction(
              label: viaVercel ? 'RETRY' : 'OTHER CONNECTION',
              onPressed: () => unawaited(watch(channel, viaVercel: true)),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _openingChannel = null);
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
    final id = channel['id'].toString();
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
        final opened = await launchUrl(
          Uri.https('t.me', '/NCAFootballViewer_bot', {'start': 'report_$id'}),
          mode: LaunchMode.externalApplication,
        );
        if (!opened) throw StateError('Telegram unavailable');
      }
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context, 'Could not complete this action. Please try again.', 'လုပ်ဆောင်မရပါ။ ပြန်စမ်းပါ။')),
          ),
        );
    }
  }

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
              onChanged: (_) => setState(() {}),
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: viewerText(context, 'Search channels, teams or matches', 'ချန်နယ်၊ အသင်း ရှာရန်'),
                prefixIcon: const Icon(Icons.search),
                suffixIcon: search.text.isEmpty
                    ? IconButton(
                        tooltip: viewerText(context, 'Refresh channels', 'ချန်နယ်များ ပြန်ဖွင့်မယ်'),
                        onPressed: refresh,
                        icon: const Icon(Icons.refresh_rounded),
                      )
                    : IconButton(
                        tooltip: viewerText(context, 'Clear search', 'ရှာဖွေမှု ရှင်းရန်'),
                        onPressed: () {
                          search.clear();
                          setState(() {});
                        },
                        icon: const Icon(Icons.close),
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
          return const Center(child: CircularProgressIndicator());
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

        final groupCounts = <String, int>{};
        for (final row in rows) {
          final group = groupOf(row);
          groupCounts[group] = (groupCounts[group] ?? 0) + 1;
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
        final availableGroups = groupCounts.keys.toList()
          ..sort((a, b) {
            final ai = groupPriority.indexOf(a);
            final bi = groupPriority.indexOf(b);
            final ar = groupPositions[a] ?? (ai < 0 ? 999 : ai);
            final br = groupPositions[b] ?? (bi < 0 ? 999 : bi);
            return ar.compareTo(br) != 0 ? ar.compareTo(br) : a.compareTo(b);
          });
        final activeGroup = groupCounts.containsKey(selectedGroup)
            ? selectedGroup
            : 'All';
        final groups = <String, List<Map<String, dynamic>>>{};
        for (final row in rows.where(matchesSearch)) {
          final id = row['id'].toString();
          if (libraryFilter == 'favorites' && !library.favorites.contains(id))
            continue;
          if (libraryFilter == 'recent' && !library.recent.contains(id))
            continue;
          final category = groupOf(row);
          if (activeGroup != 'All' && category != activeGroup) continue;
          groups
              .putIfAbsent(
                libraryFilter == 'recent' ? 'Recently watched' : category,
                () => [],
              )
              .add(row);
        }
        if (libraryFilter == 'recent') {
          for (final rows in groups.values) {
            rows.sort(
              (a, b) => library.recent
                  .indexOf(a['id'].toString())
                  .compareTo(library.recent.indexOf(b['id'].toString())),
            );
          }
        }
        final orderedEntries = groups.entries.toList()
          ..sort(
            (a, b) => availableGroups
                .indexOf(a.key)
                .compareTo(availableGroups.indexOf(b.key)),
          );
        return RefreshIndicator(
          onRefresh: refresh,
          child: CustomScrollView(
            controller: _channelScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (_catalogUpdatedAt case final updated?)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                    child: Text(
                      'Last updated ' +
                          MaterialLocalizations.of(context).formatShortDate(updated.toLocal()) +
                          ' · ' + MaterialLocalizations.of(context).formatTimeOfDay(
                            TimeOfDay.fromDateTime(updated.toLocal())),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              if (snapshot.hasError && _lastChannels != null)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(12, 6, 12, 2),
                    child: Text(
                      'Offline • showing the last available channel list',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 5),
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
                              value: activeGroup,
                              isExpanded: true,
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Channel group',
                                labelStyle: TextStyle(fontSize: 11),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 10,
                                ),
                              ),
                              items: [
                                const DropdownMenuItem(
                                  value: 'All',
                                  child: Text(
                                    'All Channels',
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
                            child: DropdownButtonFormField<String>(
                              key: ValueKey(
                                'viewer-match-${selectedMatchId ?? 'all'}',
                              ),
                              value:
                                  matchChoices.any(
                                    (match) =>
                                        match['id'].toString() ==
                                        selectedMatchId,
                                  )
                                  ? selectedMatchId
                                  : 'all',
                              isExpanded: true,
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                              decoration: const InputDecoration(
                                labelText: 'Match',
                                labelStyle: TextStyle(fontSize: 11),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 10,
                                ),
                              ),
                              items: [
                                const DropdownMenuItem(
                                  value: 'all',
                                  child: Text(
                                    'All matches',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                                for (final match in matchChoices)
                                  DropdownMenuItem(
                                    value: match['id'].toString(),
                                    child: Text(
                                      '${match['home_team']} vs ${match['away_team']}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                              ],
                              onChanged: matchChoices.isEmpty
                                  ? null
                                  : (value) {
                                      final prevSearch = search.text;
                                      final prevGroup = selectedGroup;
                                      final prevLibrary = libraryFilter;
                                      final hadFilters =
                                          prevSearch.isNotEmpty ||
                                              prevGroup != 'All' ||
                                              prevLibrary != 'all';
                                      setState(() {
                                        selectedMatchId = value == 'all'
                                            ? null
                                            : value;
                                        selectedGroup = 'All';
                                        libraryFilter = 'all';
                                        search.clear();
                                      });
                                      if (hadFilters && value != 'all') {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(SnackBar(
                                          content: Text(viewerText(context,
                                              'Filters cleared for this match.',
                                              'ဒီပွဲအတွက် filter များ ရှင်းလိုက်သည်။')),
                                          action: SnackBarAction(
                                            label: viewerText(
                                                context, 'Undo', 'ပြန်ထားမယ်'),
                                            onPressed: () => setState(() {
                                              search.text = prevSearch;
                                              selectedGroup = prevGroup;
                                              libraryFilter = prevLibrary;
                                              selectedMatchId = null;
                                            }),
                                          ),
                                        ));
                                      }
                                    },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (guideLoaded &&
                          (search.text.trim().isNotEmpty ||
                              selectedMatchId != null))
                        const Padding(
                          padding: EdgeInsets.only(bottom: 6),
                          child: Text(
                            'Team and match search uses verified football EPG. Channels without a guide can still be found by channel name.',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      SizedBox(
                        height: 45,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: [
                            for (final group in const [
                              'All',
                              'beIN Sports',
                              'TNT Sports',
                              'Fubo',
                              'FanCode',
                              'CazéTV',
                              'Arena Sports',
                              'FOX Sports',
                            ])
                              if (group == 'All' ||
                                  groupCounts.containsKey(group))
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: Text(
                                      group == 'All'
                                          ? 'All (${rows.length})'
                                          : '$group (${groupCounts[group]})',
                                    ),
                                    selected: activeGroup == group,
                                    onSelected: (_) =>
                                        setState(() => selectedGroup = group),
                                  ),
                                ),
                          ],
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final entry in const {
                            'favorites': 'Favorites',
                            'recent': 'Recently watched',
                          }.entries)
                            FilterChip(
                              label: Text(entry.value),
                              selected: libraryFilter == entry.key,
                              onSelected: (selected) => setState(() {
                                libraryFilter = selected ? entry.key : 'all';
                                selectedGroup = 'All';
                              }),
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
                              selectedGroup = 'All';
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
                                  .clamp(1.0, 1.6),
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
                          library.favorites.contains(channel['id'].toString());
                      return SizedBox(
                        width: 160,
                        child: Semantics(
                          button: true,
                          enabled: _openingChannel == null,
                          label: opening
                              ? 'Opening $title'
                              : 'Watch $title${isFavorite ? ', favorite' : ''}',
                          onTap: _openingChannel == null
                              ? () => watch(channel)
                              : null,
                          child: InkWell(
                          onTap: _openingChannel == null ? () => watch(channel) : null,
                          child: Column(
                            children: [
                              Expanded(
                                child: Card(
                                  clipBehavior: Clip.antiAlias,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Center(
                                        child: image.startsWith('https://')
                                            ? ResilientLogo(
                                                value: image,
                                                channelId: channel['id']
                                                    ?.toString(),
                                                fallback: const Icon(Icons.tv),
                                              )
                                            : const Icon(Icons.tv, size: 38),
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
                                    nextFootball[channel['id']!.toString()]!,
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
