import 'epg_discrepancies_page.dart';
import '../services/error_logging.dart';
import '../services/match_paging.dart';
import '../widgets/guide_clock.dart';
import 'package:flutter/material.dart';
import '../widgets/admin_chip_row.dart';
import '../widgets/admin_feedback.dart';
import 'my_channels_guide_page.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../football_english.dart';
import '../services/tv_schedule_service.dart';
import '../widgets/football_match_guide_card.dart';

/// Compact match schedule for the Admin's own fixture list.
///
/// It is intentionally read-only: channel guide data is useful for seeing
/// live/next match times, but adding a stream line does not belong in a TV
/// schedule view.
class TvSchedulesPage extends StatefulWidget {
  const TvSchedulesPage({super.key, this.embedded = false, this.active = true});

  final bool embedded;
  final bool active;

  @override
  State<TvSchedulesPage> createState() => _TvSchedulesPageState();
}

class _TvSchedulesPageState extends State<TvSchedulesPage>
    with GuideClock<TvSchedulesPage> {
  @override
  bool get guideClockActive => widget.active;
  @override
  DateTime? nextGuideBoundary(DateTime now) =>
      _lastGuide?.guide?.nextProgrammeBoundary(now);
  Object? _contentKey;
  Widget? _retainedContent;
  static final _guideTheme = ThemeData.dark(useMaterial3: true).copyWith(
    colorScheme: ColorScheme.fromSeed(
        seedColor: FootballGuideColors.mint,
        brightness: Brightness.dark,
        surface: FootballGuideColors.background),
  );

  late Future<_ScheduleData> _schedule = _load();
  _ScheduleData? _lastSchedule;
  DateTime? _lastSuccessfulAt;
  late Future<_GuideResult> _guide = _loadGuide();
  _GuideResult? _lastGuide;
  String _view = 'upcoming';
  String _query = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }
  int? _day;
  int _guideLimit = 60;

  bool _includes(String text) =>
      _query.split(RegExp(r'\s+')).every(text.toLowerCase().contains);

  bool _onDay(DateTime? kickoff) {
    if (_day == null) return true;
    if (kickoff == null) return false;
    const offset = Duration(hours: 6, minutes: 30);
    final wanted = DateTime.now().toUtc().add(offset + Duration(days: _day!));
    final actual = kickoff.toUtc().add(offset);
    return actual.year == wanted.year &&
        actual.month == wanted.month &&
        actual.day == wanted.day;
  }

  DateTime _lastRefreshAt = DateTime.now();

  void _refresh({bool force = true}) => setState(() {
        _lastRefreshAt = DateTime.now();
        _schedule = _load();
        _guide = _loadGuide(refresh: force);
      });

  @override
  void didUpdateWidget(covariant TvSchedulesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active &&
        !oldWidget.active &&
        DateTime.now().difference(_lastRefreshAt) >=
            const Duration(minutes: 2)) {
      _refresh(
          force: false); // FutureBuilder holds last good rows while fetching.
    }
  }

  // Matches are essential; optional EPG must never block showing fixtures.
  Future<_ScheduleData> _load() async {
    final result = _ScheduleData(matches: await _loadMatches());
    _lastSchedule = result; // Keep last success on temporary network loss.
    _lastSuccessfulAt = DateTime.now();
    return result; // Including authoritative empty/deleted lists.
  }

  Future<_GuideResult> _loadGuide({bool refresh = false}) async {
    try {
      _lastGuide =
          _GuideResult(guide: await TvScheduleService().load(refresh: refresh));
      refreshGuideClock();
      return _lastGuide!;
    } catch (error, stack) {
      logCaughtError('tv schedules page', error, stack);
      return _GuideResult(
          guide: _lastGuide?.guide,
          error: 'TV guide refresh failed — showing last successful guide.');
    }
  }

  Future<List<Map<String, dynamic>>> _loadMatches() async {
    final data = await Supabase.instance.client
        .from('matches')
        .select(
          'id,league,home_team,away_team,kickoff_at,sort_order,is_live,'
          'is_active,is_featured,publish_state,deleted_at,source,is_finished,status_short',
        )
        .eq('is_active', true)
        .eq('publish_state', 'published')
        .isFilter('deleted_at', null)
        .or('is_live.eq.true,kickoff_at.gte.${DateTime.now().toUtc().subtract(const Duration(hours: 6)).toIso8601String()}')
        .order('kickoff_at')
        .limit(500)
        .timeout(const Duration(seconds: 10));
    final rows = List<Map<String, dynamic>>.from(data)
        .where((row) => row['deleted_at'] == null)
        .toList();
    rows.sort(_compareMatches);
    return rows;
  }

  int _compareMatches(Map<String, dynamic> a, Map<String, dynamic> b) {
    final aTime = DateTime.tryParse(a['kickoff_at']?.toString() ?? '');
    final bTime = DateTime.tryParse(b['kickoff_at']?.toString() ?? '');
    final byTime = (aTime ?? DateTime(9999)).compareTo(
      bTime ?? DateTime(9999),
    );
    if (byTime != 0) return byTime;
    final aOrder = (a['sort_order'] as num?)?.toInt() ?? 0;
    final bOrder = (b['sort_order'] as num?)?.toInt() ?? 0;
    return aOrder.compareTo(bOrder);
  }

  List<Map<String, dynamic>> _visibleMatches(
    List<Map<String, dynamic>> matches,
  ) {
    final now = DateTime.now().toUtc();
    return matches.where((match) {
      final label =
          '${match['league']} ${match['home_team']} ${match['away_team']}';
      // Schedule is football-only, never replay/highlight or other sports.
      if (RegExp(
              r'\b(replay|highlight|recap|cricket|tennis|basketball|formula 1|motorsport|rugby)\b',
              caseSensitive: false)
          .hasMatch(label)) return false;
      if (match['source'] == 'combat' ||
          adminMatchIsFinished(match) ||
          match['is_active'] == false ||
          (match['publish_state'] ?? 'published') != 'published') {
        return false;
      }
      if (_view == 'live') return match['is_live'] == true;
      final kickoff = DateTime.tryParse(match['kickoff_at']?.toString() ?? '');
      return match['is_live'] == true ||
          (kickoff != null && !kickoff.toUtc().isBefore(now));
    }).toList(growable: false);
  }

  Future<void> _openEpgReports() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      settings: const RouteSettings(name: '/admin/epg-discrepancies'),
      builder: (_) => const EpgDiscrepanciesPage(),
    ));
    if (mounted) _refresh(force: false);
  }

  Widget _epgReportsButton() => TextButton.icon(
        style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8)),
        onPressed: _openEpgReports,
        icon: const Icon(Icons.report_problem_outlined, size: 18),
        label: const Text('EPG mismatch reports'),
      );

  @override
  Widget build(BuildContext context) {
    // Ordinary tab switches retain the same subtree, not just its response.
    // Filters, refreshes, catalog arrival and clock changes rebuild it.
    final contentKey = (
      _schedule,
      _guide,
      _view,
      _query,
      _day,
      _guideLimit,
      widget.embedded,
      guideClockRevision,
      DateTime.now().millisecondsSinceEpoch ~/ 60000
    );
    if (_contentKey != contentKey) {
      _contentKey = contentKey;
      _retainedContent = FutureBuilder<_ScheduleData>(
        future: _schedule,
        builder: (context, snapshot) {
          final data = snapshot.data ?? _lastSchedule;
          if (data == null && snapshot.hasError) {
            return _RetryState(
              message:
                  'Could not load matches. Check the connection and retry.',
              onRetry: _refresh,
            );
          }
          if (data == null) {
            return const Center(child: CircularProgressIndicator());
          }
          // Keep the last success while revalidating; never replay deleted
          // fixtures after a successful (possibly empty) response.
          final scheduled = _visibleMatches(data.matches);
          return FutureBuilder<_GuideResult>(
            future: _guide,
            builder: (context, guideSnapshot) {
              final guide = guideSnapshot.data;
              // Some broadcasters have a verified guide fixture even when it
              // has not been separately published as an NCA match. Keep guide
              // metadata visible in TV Schedule without creating a fixture,
              // stream line, or claiming playback has been verified.
              final showPossible = _view == 'not_verified';
              final guideListings = showPossible
                  ? const <TvScheduleListing>[]
                  : guide?.guide?.liveAndUpcomingMatchListings(
                        days: TvScheduleService.guideDays,
                      ) ??
                      const <TvScheduleListing>[];
              // EPG programmes that already appear under a published
              // NCA match card must not be duplicated in the guide-only list.
              final publishedAirings = <(String, String, int)>{};
              final possibleAirings =
                  <(String, String, int), TvScheduleAiring>{};
              final guideData = guide?.guide;
              final matches = scheduled.where((match) {
                final kickoff = DateTime.tryParse('${match['kickoff_at']}');
                final label =
                    "${match['home_team']} ${match['away_team']} ${match['league']}";
                final channels = _query.isEmpty
                    ? ''
                    : (guideData
                            ?.airingsForMatch(match)
                            .map((row) => row.channel)
                            .join(' ') ??
                        '');
                return _onDay(kickoff) &&
                    (_view == 'not_verified' || _includes('$label $channels'));
              }).toList(growable: false);
              if (guideData != null) {
                for (final match in matches) {
                  final normalizedMatch = {
                    ...match,
                    'home_team': englishKnownFootballName(
                        match['home_team']?.toString() ?? ''),
                    'away_team': englishKnownFootballName(
                        match['away_team']?.toString() ?? ''),
                  };
                  for (final airing
                      in guideData.airingsForMatch(normalizedMatch)) {
                    publishedAirings.add(tvProgrammeIdentity(
                        airing.channel, airing.title, airing.when));
                  }
                  if (showPossible) {
                    for (final airing
                        in guideData.possibleAiringsForMatch(normalizedMatch)) {
                      final key = tvProgrammeIdentity(
                          airing.channel, airing.title, airing.when);
                      possibleAirings.putIfAbsent(key, () => airing);
                    }
                  }
                }
              }
              final unverified = possibleAirings.entries
                  .where((entry) => !publishedAirings.contains(entry.key))
                  .map((entry) => entry.value)
                  .where((airing) =>
                      _onDay(airing.when) &&
                      _includes('${airing.channel} ${airing.title}'))
                  .toList()
                ..sort((a, b) {
                  final time = a.when.compareTo(b.when);
                  return time != 0 ? time : a.channel.compareTo(b.channel);
                });
              // The set also consolidates duplicate programmes across guide feeds.
              final eligibleGuideListings = guideListings
                  .where((row) =>
                      (_view != 'live' || row.isLive) &&
                      _onDay(row.programme.start) &&
                      _includes('${row.channel.name} ${row.programme.title}') &&
                      publishedAirings.add(tvProgrammeIdentity(row.channel.name,
                          row.programme.title, row.programme.start)))
                  .toList(growable: false);
              final visibleGuideListings =
                  eligibleGuideListings.take(_guideLimit).toList(growable: false);
              final header = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.embedded)
                    _ScheduleHeader(
                      guideError: guide?.error,
                      onRefresh: _refresh,
                    ),
                  if (widget.embedded) const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: TextField(
                    key: const ValueKey('tv-schedule-search'),
                    controller: _search,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    onChanged: (value) =>
                        setState(() { _query = value.trim().toLowerCase(); _guideLimit = 60; }),
                    decoration: InputDecoration(
                      hintText: 'Search teams, leagues or channels',
                      prefixIcon: const Icon(Icons.search),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close),
                              onPressed: () => setState(() {
                                _search.clear();
                                _query = '';
                              }),
                            ),
                    ),
                    )),
                    _epgReportsButton(),
                  ]),
                  // Day + view filters in one scrollable row (no wrap).
                  AdminChipRow(children: [
                    for (final entry in const <int?, String>{
                      null: 'Any day',
                      0: 'Today',
                      1: 'Tomorrow'
                    }.entries)
                      ChoiceChip(
                          label: Text(entry.value),
                          selected: _day == entry.key,
                          onSelected: (_) => setState(() { _day = entry.key; _guideLimit = 60; })),
                    Container(
                      width: 1,
                      height: 24,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                    ChoiceChip(
                      label: const Text('Live & upcoming'),
                      selected: _view == 'upcoming',
                      onSelected: (_) => setState(() { _view = 'upcoming'; _guideLimit = 60; }),
                    ),
                    ChoiceChip(
                      label: const Text('Live now'),
                      selected: _view == 'live',
                      onSelected: (_) => setState(() { _view = 'live'; _guideLimit = 60; }),
                    ),
                    ChoiceChip(
                      label: const Text('Not Verified'),
                      selected: showPossible,
                      onSelected: (_) =>
                          setState(() { _view = 'not_verified'; _guideLimit = 60; }),
                    ),
                  ]),
                  if (snapshot.hasError && _lastSchedule != null) ...[
                    Card(
                      color: Theme.of(context).colorScheme.errorContainer,
                      child: ListTile(
                        leading: const Icon(Icons.cloud_off_rounded),
                        title: const Text(
                            'Match refresh failed — showing saved schedule'),
                        subtitle: Text(_lastSuccessfulAt == null
                            ? 'Last successful update unavailable'
                            : 'Last successful: ${DateFormat('dd MMM HH:mm').format(_lastSuccessfulAt!.toLocal())}'),
                        trailing: TextButton(
                          onPressed: _refresh,
                          child: const Text('Retry'),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  const SizedBox(height: 10),
                  Text(
                    showPossible
                        ? '${unverified.length} possible football airings'
                        : '${matches.length} NCA match${matches.length == 1 ? '' : 'es'}'
                            ' • ${visibleGuideListings.length} EPG listings',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .7,
                    ),
                  ),
                  const SizedBox(height: 7),
                ],
              );
              if (showPossible) {
                return RefreshIndicator(
                  onRefresh: () async => _refresh(),
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
                    itemCount: 2 + unverified.length,
                    itemBuilder: (context, index) {
                      if (index == 0) return header;
                      if (index == 1) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text(guideSnapshot.connectionState ==
                                  ConnectionState.waiting
                              ? 'Loading EPG…'
                              : unverified.isEmpty
                                  ? 'No possible football airings near the scheduled matches.'
                                  : 'EPG programmes near kickoff. Match coverage is unverified.'),
                        );
                      }
                      final airing = unverified[index - 2];
                      final start = DateFormat('EEE, MMM d • hh:mm a', 'en_US')
                          .format(airing.when
                              .toUtc()
                              .add(const Duration(hours: 6, minutes: 30)));
                      return ListTile(
                        leading: const Icon(Icons.tv_outlined),
                        title: Text(airing.channel),
                        subtitle: Text('${airing.title} • $start MMT'),
                      );
                    },
                  ),
                );
              }
              final empty = matches.isEmpty && visibleGuideListings.isEmpty;
              final moreGuide =
                  eligibleGuideListings.length > visibleGuideListings.length &&
                      _view != 'live';
              final count = 1 +
                  (empty ? 1 : matches.length) +
                  (visibleGuideListings.isEmpty
                      ? 0
                      : 1 + visibleGuideListings.length + (moreGuide ? 1 : 0));
              return RefreshIndicator(
                onRefresh: () async => _refresh(),
                child: ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
                  itemCount: count,
                  itemBuilder: (context, index) {
                    if (index == 0) return header;
                    var row = index - 1;
                    if (empty) return const _EmptySchedule();
                    if (row < matches.length)
                      return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _MatchScheduleCard(
                              match: matches[row], guide: guide?.guide));
                    row -= matches.length;
                    if (row == 0)
                      return Padding(
                          padding: const EdgeInsets.only(top: 12, bottom: 6),
                          child: Text('EPG match listings • guide only',
                              style: TextStyle(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: .7)));
                    row--;
                    if (row < visibleGuideListings.length)
                      return Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _EpgScheduleCard(
                              listing: visibleGuideListings[row]));
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () =>
                            setState(() => _guideLimit += 60),
                        child: Text(
                            'Show more guide programmes (${visibleGuideListings.length} of ${eligibleGuideListings.length})'),
                      ),
                    );
                  },
                ),
              );
            },
          );
        },
      );
    }
    final page = AdminMaxWidth(maxWidth: 1100, child: _retainedContent!);
    final dark = Theme.of(context).brightness == Brightness.dark;

    if (widget.embedded) {
      if (!dark) return page;
      return Theme(
        data: _guideTheme,
        child: ColoredBox(
          color: FootballGuideColors.background,
          child: page,
        ),
      );
    }
    return Scaffold(
      backgroundColor: dark ? FootballGuideColors.background : null,
      appBar: AppBar(
        title: const Text('TV Schedule'),
        actions: [
          IconButton(
            tooltip: 'Refresh TV schedule',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: page,
    );
  }
}

class _ScheduleData {
  const _ScheduleData({required this.matches});

  final List<Map<String, dynamic>> matches;
}

class _GuideResult {
  const _GuideResult({this.guide, this.error});

  final TvScheduleGuide? guide;
  final String? error;
}

class _ScheduleHeader extends StatelessWidget {
  const _ScheduleHeader({
    required this.guideError,
    required this.onRefresh,
  });

  final String? guideError;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'TV Schedule',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
              ),
              const SizedBox(height: 2),
              Text(
                guideError ?? 'Live and next match times only • MMT',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: guideError == null
                      ? colors.onSurfaceVariant
                      : colors.error,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Refresh TV schedule',
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    );
  }
}

class _MatchScheduleCard extends StatelessWidget {
  const _MatchScheduleCard({required this.match, required this.guide});
  final Map<String, dynamic> match;
  final TvScheduleGuide? guide;

  @override
  Widget build(BuildContext context) {
    final home = englishKnownFootballName(
      match['home_team']?.toString() ?? 'Home',
    );
    final away = englishKnownFootballName(
      match['away_team']?.toString() ?? 'Away',
    );
    final league = englishKnownFootballName(
      match['league']?.toString() ?? 'Football',
      kind: 'league',
    );
    final normalizedMatch = {
      ...match,
      'home_team': home,
      'away_team': away,
    };
    final airings =
        guide?.airingsForMatch(normalizedMatch) ?? const <TvScheduleAiring>[];
    return FootballMatchGuideCard(
      league: league,
      match: '$home vs $away',
      kickoff: DateTime.tryParse(match['kickoff_at']?.toString() ?? ''),
      live: match['is_live'] == true,
      airings: [
        for (final airing in airings)
          FootballGuideAiring(
            channel: airing.channel,
            when: airing.when,
            region: airing.region,
            title: airing.title,
            onOpenChannel: (airing.channelId ?? '').isEmpty
                ? null
                : () => _openGuideChannel(context, airing.channelId!),
          ),
      ],
    );
  }
}

void _openGuideChannel(BuildContext context, String id) {
  Navigator.of(context).push<void>(MaterialPageRoute(
    builder: (_) => MyChannelsGuidePage(initialChannelId: id),
  ));
}

/// A broadcaster programme listing is not an independently verified stream
/// and must not silently become a published NCA match.
class _EpgScheduleCard extends StatelessWidget {
  const _EpgScheduleCard({required this.listing});

  final TvScheduleListing listing;

  @override
  Widget build(BuildContext context) {
    final mmt = listing.programme.start.toUtc().add(
          const Duration(hours: 6, minutes: 30),
        );
    return Card(
      color: FootballGuideColors.card,
      child: ListTile(
        dense: true,
        onTap: listing.channel.id.isEmpty
            ? null
            : () => _openGuideChannel(context, listing.channel.id),
        title: Text(
          listing.programme.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: FootballGuideColors.text,
            fontWeight: FontWeight.w700,
          ),
        ),
        subtitle: Text(
          '${listing.channel.name} • ${DateFormat('dd MMM HH:mm').format(mmt)} MMT'
          '\nEPG schedule only • playback not verified',
          maxLines: 3,
          style: const TextStyle(color: FootballGuideColors.muted),
        ),
        trailing: Text(
          listing.isLive ? 'ON AIR\n(EPG)' : 'UPCOMING',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: FootballGuideColors.mint,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _EmptySchedule extends StatelessWidget {
  const _EmptySchedule();

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'No live or upcoming matches in this view.',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
}

class _RetryState extends StatelessWidget {
  const _RetryState({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => AdminErrorPanel(
        message: message,
        onRetry: onRetry,
        retryLabel: 'Retry loading schedule',
      );
}
