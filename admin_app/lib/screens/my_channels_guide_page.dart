import '../widgets/guide_clock.dart';
import 'package:flutter/material.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/resilient_logo.dart';
import 'package:intl/intl.dart';

import '../services/tv_schedule_service.dart';
import '../services/channel_group_order_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../widgets/football_match_guide_card.dart';
import 'epg_discrepancies_page.dart';

/// Compact, schedule-first view of the Admin's TV channel guide.
///
/// This tab is read-only. All catalog edits and deletes belong under
/// Controls -> Channel Management. Replay programmes are filtered.
class MyChannelsGuidePage extends StatefulWidget {
  const MyChannelsGuidePage(
      {super.key,
      this.embedded = false,
      this.active = true,
      this.initialChannelId});

  final bool embedded;
  final bool active;
  final String? initialChannelId;

  @override
  State<MyChannelsGuidePage> createState() => _MyChannelsGuidePageState();
}

class _MyChannelsGuidePageState extends State<MyChannelsGuidePage>
    with GuideClock<MyChannelsGuidePage> {
  @override
  bool get guideClockActive => widget.active;
  @override
  DateTime? nextGuideBoundary(DateTime now) =>
      _lastGuide?.nextProgrammeBoundary(now);
  Object? _contentKey;
  Widget? _retainedContent;
  static final _guideTheme = ThemeData.dark(useMaterial3: true).copyWith(
    colorScheme: ColorScheme.fromSeed(
        seedColor: FootballGuideColors.mint,
        brightness: Brightness.dark,
        surface: FootballGuideColors.background),
  );

  late Future<TvScheduleGuide> _guide = _load();
  TvScheduleGuide? _lastGuide = TvScheduleService.cachedGuide;
  bool _loadingGuide = true;
  DateTime? _lastSuccessfulAt;
  String selectedGroup = 'All';
  String epgFilter = 'all';
  String _channelQuery = '';
  final _channelSearch = TextEditingController();

  @override
  void dispose() {
    _channelSearch.dispose();
    super.dispose();
  }
  late String? _focusedChannel = widget.initialChannelId;
  DateTime _lastRefreshAt = DateTime.now();
  Map<String, int> groupPositions = const {};

  @override
  void initState() {
    super.initState();
    _loadGroupPositions();
    if (_lastGuide == null) {
      TvScheduleService().loadCatalog().then((catalog) async {
        // Avoid building two large lists when a warm guide arrives immediately.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (mounted && _lastGuide == null) setState(() => _lastGuide = catalog);
      }).catchError((Object _) {});
    }
  }

  Future<void> _loadGroupPositions() async {
    try {
      final positions =
          await ChannelGroupOrderService(Supabase.instance.client).positions();
      if (mounted) setState(() => groupPositions = positions);
    } catch (_) {
      // The TV guide continues with alphabetical groups while offline.
    }
  }

  Future<TvScheduleGuide> _load({bool refresh = false}) async {
    _loadingGuide = true;
    late TvScheduleGuide guide;
    try {
      guide = await TvScheduleService().load(refresh: refresh);
    } finally {
      _loadingGuide = false;
    }
    _lastGuide = guide; // The last success survives an offline refresh.
    refreshGuideClock();
    _lastSuccessfulAt = DateTime.now();
    return guide;
  }

  void _refresh({bool force = true}) {
    _lastRefreshAt = DateTime.now();
    setState(() => _guide = _load(refresh: force));
    _loadGroupPositions();
  }

  @override
  void didUpdateWidget(covariant MyChannelsGuidePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active &&
        !oldWidget.active &&
        DateTime.now().difference(_lastRefreshAt) >=
            const Duration(minutes: 2)) {
      _refresh(
          force:
              false); // Keep cached page visible while refreshing in the background.
    }
  }

  @override
  Widget build(BuildContext context) {
    // Ordinary tab switches retain the same subtree, not just its response.
    // Filters, refreshes, catalog arrival and clock changes rebuild it.
    final contentKey = (
      _guide,
      _lastGuide,
      _loadingGuide,
      selectedGroup,
      epgFilter,
      _channelQuery,
      _focusedChannel,
      groupPositions,
      widget.embedded,
      guideClockRevision,
      DateTime.now().millisecondsSinceEpoch ~/ 60000
    );
    if (_contentKey != contentKey) {
      _contentKey = contentKey;
      _retainedContent = FutureBuilder<TvScheduleGuide>(
        future: _guide,
        builder: (context, snapshot) {
          final guide = snapshot.data ?? _lastGuide;
          if (guide == null && snapshot.hasError) {
            return _GuideRetry(onRetry: _refresh);
          }
          if (guide == null) {
            return const Center(child: CircularProgressIndicator());
          }
          // Keep the last successful page while network refresh fails. A new
          // successful empty guide, however, replaces it authoritatively.
          String categoryOf(TvScheduleChannel channel) =>
              channel.category.trim().isEmpty
                  ? 'Other'
                  : channel.category.trim();
          final counts = <String, int>{};
          for (final channel in guide.channels) {
            final group = categoryOf(channel);
            counts[group] = (counts[group] ?? 0) + 1;
          }
          final allGroups = counts.keys.toList()
            ..sort((a, b) {
              final rank = (groupPositions[a] ?? 100000)
                  .compareTo(groupPositions[b] ?? 100000);
              return rank != 0 ? rank : a.compareTo(b);
            });
          final activeGroup =
              counts.containsKey(selectedGroup) ? selectedGroup : 'All';
          final now = DateTime.now().toUtc();
          final listingsByChannel = {
            for (final channel in guide.channels)
              channel.id: guide.liveAndUpcomingMatchListingsForChannel(channel,
                  now: now),
          };
          final coverage = {
            for (final channel in guide.channels)
              channel.id: channel.coverageAt(now)
          };
          final channelListings = guide.channels
              .where((channel) =>
                  _focusedChannel == null || channel.id == _focusedChannel)
              .where((channel) =>
                  channel.name.toLowerCase().contains(_channelQuery))
              .where((channel) =>
                  activeGroup == 'All' || categoryOf(channel) == activeGroup)
              .where((channel) =>
                  epgFilter == 'all' || coverage[channel.id] == epgFilter)
              .map(
                (channel) => _ChannelGuideItems(
                  channel: channel,
                  listings: listingsByChannel[channel.id]!,
                ),
              )
              .toList()
            ..sort((a, b) {
              final groupOrder = allGroups
                  .indexOf(categoryOf(a.channel))
                  .compareTo(allGroups.indexOf(categoryOf(b.channel)));
              return groupOrder != 0
                  ? groupOrder
                  : a.channel.name.compareTo(b.channel.name);
            });

          // This tab is CHANNEL-first. TV Schedule remains match-first.
          final epgChannels = guide.channels.where((c) => c.hasGuide).length;
          final footballChannels = guide.channels
              .where((c) => listingsByChannel[c.id]!.isNotEmpty)
              .length;

          return RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  sliver: SliverList.list(children: [
                    if (widget.embedded)
                      _GuideHeader(
                        onRefresh: _refresh,
                      ),
                    if (widget.embedded) const SizedBox(height: 10),
                    if (_loadingGuide)
                      const ListTile(
                        dense: true,
                        leading: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                        title: Text(
                            'Updating TV guide… Channels are ready to browse.'),
                      ),
                    if (snapshot.hasError && _lastGuide != null) ...[
                      Card(
                        color: Theme.of(context).colorScheme.errorContainer,
                        child: ListTile(
                          leading: const Icon(Icons.cloud_off_rounded),
                          title: const Text(
                              'Refresh failed — showing saved channel guide'),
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
                    DropdownButtonFormField<String>(
                      key: ValueKey('admin-guide-group-$activeGroup'),
                      value: activeGroup,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Channel group',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        DropdownMenuItem(
                          value: 'All',
                          child:
                              Text('All Channels (${guide.channels.length})'),
                        ),
                        for (final group in allGroups)
                          DropdownMenuItem(
                            value: group,
                            child: Text('$group (${counts[group]})'),
                          ),
                      ],
                      onChanged: (group) {
                        if (group != null)
                          setState(() => selectedGroup = group);
                      },
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                          child: Text(
                              '${guide.channels.where((c) => coverage[c.id] == "ready").length} EPG ready • ${guide.channels.where((c) => coverage[c.id] == "awaiting_guide").length} waiting • ${guide.channels.where((c) => coverage[c.id] == "not_linked").length} not linked',
                              style: const TextStyle(fontSize: 12))),
                      PopupMenuButton<String>(
                          tooltip: 'Filter EPG status',
                          icon: const Icon(Icons.filter_alt_outlined, size: 19),
                          onSelected: (value) =>
                              setState(() => epgFilter = value),
                          itemBuilder: (_) => const [
                                PopupMenuItem(
                                    value: 'all',
                                    child: Text('All EPG statuses')),
                                PopupMenuItem(
                                    value: 'ready', child: Text('EPG ready')),
                                PopupMenuItem(
                                    value: 'awaiting_guide',
                                    child: Text('Linked • awaiting guide')),
                                PopupMenuItem(
                                    value: 'not_linked',
                                    child: Text('Not linked')),
                              ]),
                    ]),
                    SizedBox(
                      height: 44,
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
                            if (group == 'All' || counts.containsKey(group))
                              Padding(
                                padding: const EdgeInsets.only(right: 7),
                                child: ChoiceChip(
                                  label: Text(group == 'All'
                                      ? 'All (${guide.channels.length})'
                                      : '$group (${counts[group]})'),
                                  selected: activeGroup == group,
                                  onSelected: (_) =>
                                      setState(() => selectedGroup = group),
                                ),
                              ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 9,
                      runSpacing: 9,
                      children: [
                        _GuideStat(
                            label: 'Your TV Channels',
                            value: '${guide.channels.length}',
                            color: FootballGuideColors.mint),
                        _GuideStat(
                            label: 'Channels with TV Guide',
                            value: '$epgChannels / ${guide.channels.length}',
                            color: const Color(0xFF93BAFF)),
                        _GuideStat(
                            label: 'Live / Next Football EPG',
                            value: '$footballChannels',
                            color: const Color(0xFFE2D8FF)),
                        _GuideStat(
                            label: 'TV Guide Feeds Online',
                            value:
                                '${guide.onlineSources}/${guide.totalSources}',
                            color: const Color(0xFFF5DB91)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'EPG coverage is live guide data, not a fixed 92-channel count. '
                      'Other sports, replays and highlights are excluded.',
                      style: const TextStyle(
                          color: FootballGuideColors.muted,
                          fontSize: 12,
                          height: 1.5),
                    ),
                    const SizedBox(height: 14),
                    if (_focusedChannel != null)
                      TextButton(
                          onPressed: () =>
                              setState(() => _focusedChannel = null),
                          child: const Text('Show all channels')),
                    if (_focusedChannel == null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: TextField(
                          key: const ValueKey('channel-guide-search'),
                          controller: _channelSearch,
                          autocorrect: false,
                          enableSuggestions: false,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: 'Search channels',
                            prefixIcon: const Icon(Icons.search),
                            suffixIcon: _channelQuery.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear search',
                                    icon: const Icon(Icons.close),
                                    onPressed: () => setState(() {
                                      _channelSearch.clear();
                                      _channelQuery = '';
                                    }),
                                  ),
                          ),
                          onChanged: (value) => setState(
                              () => _channelQuery = value.trim().toLowerCase()),
                        ),
                      ),
                    const Text('📺 YOUR CHANNELS • FOOTBALL EPG',
                        style: TextStyle(
                            color: FootballGuideColors.mint,
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                            letterSpacing: .6)),
                    const SizedBox(height: 9),
                    Text(
                      '${channelListings.length} CHANNEL${channelListings.length == 1 ? '' : 'S'} • LIVE & NEXT MATCHES',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        letterSpacing: .65,
                      ),
                    ),
                    const SizedBox(height: 7),
                    if (channelListings.isEmpty)
                      _NoChannelMatches(
                        onClearSearch: _channelQuery.isEmpty
                            ? null
                            : () => setState(() {
                                  _channelSearch.clear();
                                  _channelQuery = '';
                                }),
                      ),
                  ]),
                ),
                if (channelListings.isNotEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    sliver: SliverList.builder(
                      itemCount: channelListings.length,
                      itemBuilder: (context, index) {
                        final item = channelListings[index];
                        final group = categoryOf(item.channel);
                        final beginsGroup = index == 0 ||
                            group !=
                                categoryOf(channelListings[index - 1].channel);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (beginsGroup)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(3, 9, 3, 8),
                                child: Text(
                                  group,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: _ChannelScheduleCard(
                                channel: item.channel,
                                listings: item.listings,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          );
        },
      );
    }
    final content = _retainedContent!;

    if (widget.embedded) {
      // Both guide tabs use a dark guide canvas even when the Admin app is
      // in light mode. Scope text, icons and dropdown colors to that canvas
      // so black-on-black labels never disappear.
      return Theme(
        data: _guideTheme,
        child: ColoredBox(
          color: FootballGuideColors.background,
          child: content,
        ),
      );
    }
    return Scaffold(
      backgroundColor: FootballGuideColors.background,
      appBar: AppBar(
        title: const Text('My Channels'),
        actions: [
          IconButton(
            tooltip: 'Refresh channel guide',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: content,
    );
  }
}

class _GuideStat extends StatelessWidget {
  const _GuideStat(
      {required this.label, required this.value, required this.color});
  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(minWidth: 144),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: FootballGuideColors.surface,
          border: Border.all(color: FootballGuideColors.border),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: const TextStyle(
                  color: FootballGuideColors.muted, fontSize: 12)),
          const SizedBox(height: 6),
          Text(value,
              style: TextStyle(
                  color: color, fontSize: 20, fontWeight: FontWeight.w900)),
        ]),
      );
}

class _GuideHeader extends StatelessWidget {
  const _GuideHeader({required this.onRefresh});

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
                'My Channels',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w900,
                    ),
              ),
              const SizedBox(height: 2),
              Text(
                'Live and next match times only • MMT',
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Refresh channel guide',
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    );
  }
}

class _ChannelScheduleCard extends StatelessWidget {
  const _ChannelScheduleCard({required this.channel, required this.listings});
  final TvScheduleChannel channel;
  final List<TvScheduleListing> listings;

  void _allListings(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .72,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Text(channel.name, style: Theme.of(sheet).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text('${listings.length} football EPG matches • MMT',
                  style: const TextStyle(color: FootballGuideColors.muted)),
              const SizedBox(height: 12),
              for (final item in listings) ...[
                _ProgrammeRow(listing: item),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Card(
        color: FootballGuideColors.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: FootballGuideColors.border),
        ),
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(13),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              _ChannelImage(channel: channel),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(channel.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: FootballGuideColors.text,
                          fontWeight: FontWeight.w900,
                          fontSize: 15)),
                  const SizedBox(height: 3),
                  Text(
                      '${channel.category}${channel.region.isEmpty ? '' : ' • ${channel.region.toUpperCase()}'}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: FootballGuideColors.muted, fontSize: 12)),
                ],
              )),
              IconButton(
                tooltip: 'Report wrong EPG for ${channel.name}',
                icon: const Icon(Icons.report_problem_outlined, size: 20),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        EpgDiscrepanciesPage(initialChannelId: channel.id),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(channel.hasGuide ? '● EPG' : 'NO EPG',
                  style: TextStyle(
                      color: channel.hasGuide
                          ? FootballGuideColors.mint
                          : FootballGuideColors.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w900)),
            ]),
            const SizedBox(height: 13),
            if (listings.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: FootballGuideColors.surface,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                    channel.hasGuide
                        ? 'EPG connected • no live/next football match confirmed.'
                        : 'No TV guide matched to this channel yet.',
                    style: const TextStyle(
                        color: FootballGuideColors.muted, fontSize: 12)),
              )
            else ...[
              for (final item in listings.take(3)) ...[
                _ProgrammeRow(listing: item),
                const SizedBox(height: 9),
              ],
              if (listings.length > 3)
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: () => _allListings(context),
                    child: Text(
                        'View all ${listings.length} football listings  •  '
                        '+${listings.length - 3} more'),
                  ),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: Text('${listings.length} football listings',
                    style: const TextStyle(
                        color: FootballGuideColors.muted, fontSize: 12)),
              ),
            ],
          ]),
        ),
      );
}

class _ChannelGuideItems {
  const _ChannelGuideItems({required this.channel, required this.listings});

  final TvScheduleChannel channel;
  final List<TvScheduleListing> listings;
}

class _ChannelImage extends StatelessWidget {
  const _ChannelImage({required this.channel});

  final TvScheduleChannel channel;

  @override
  Widget build(BuildContext context) {
    final image = channel.imageUrl;
    final fallback = Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.tv_rounded,
        color: Theme.of(context).colorScheme.onPrimaryContainer,
        size: 21,
      ),
    );
    if (!image.startsWith('http')) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ResilientLogo(
        value: image,
        channelId: channel.id,
        width: 38,
        height: 38,
        fit: BoxFit.contain,
        fallback: fallback,
      ),
    );
  }
}

class _ProgrammeRow extends StatelessWidget {
  const _ProgrammeRow({required this.listing});
  final TvScheduleListing listing;

  @override
  Widget build(BuildContext context) {
    final programme = listing.programme;
    final title = _programmeTitle(programme);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: FootballGuideColors.surface,
        border: Border.all(color: FootballGuideColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_timeLabel(programme.start),
              style: const TextStyle(
                  color: FootballGuideColors.mint,
                  fontSize: 12,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 5),
          Text(title,
              style: const TextStyle(
                  color: FootballGuideColors.text,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  height: 1.35)),
          if (programme.description.trim().isNotEmpty &&
              programme.description.trim() != title) ...[
            const SizedBox(height: 4),
            Text(programme.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: FootballGuideColors.muted, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}

class _NoChannelMatches extends StatelessWidget {
  const _NoChannelMatches({this.onClearSearch});

  final VoidCallback? onClearSearch;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                onClearSearch == null
                    ? 'No live or upcoming TV matches are listed right now.'
                    : 'No channels match your search.',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              if (onClearSearch != null) ...[
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: onClearSearch,
                  child: const Text('Clear search'),
                ),
              ],
            ],
          ),
        ),
      );
}

class _GuideRetry extends StatelessWidget {
  const _GuideRetry({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => AdminErrorPanel(
        message: 'Could not load the TV guide. Check your connection and retry.',
        onRetry: onRetry,
        retryLabel: 'Retry loading TV guide',
      );
}

String _programmeTitle(TvScheduleProgramme programme) {
  final title = programme.title.trim();
  final subtitle = programme.subtitle.trim();
  if (RegExp(r'\b(?:vs|v|versus)\b', caseSensitive: false).hasMatch(title)) {
    return title;
  }
  if (RegExp(r'\b(?:vs|v|versus)\b', caseSensitive: false).hasMatch(subtitle)) {
    return subtitle;
  }
  return title.isEmpty ? subtitle : title;
}

String _timeLabel(DateTime value) {
  final time = value.toUtc().add(const Duration(hours: 6, minutes: 30));
  final today =
      DateTime.now().toUtc().add(const Duration(hours: 6, minutes: 30));
  final sameDay = time.year == today.year &&
      time.month == today.month &&
      time.day == today.day;
  final clock = DateFormat('h:mm a', 'en_US').format(time);
  if (sameDay) return '$clock MMT';
  return '${DateFormat('EEE', 'en_US').format(time)} $clock MMT';
}
