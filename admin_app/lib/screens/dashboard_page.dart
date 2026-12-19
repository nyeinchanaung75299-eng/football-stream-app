import 'viewer_notifications_page.dart';
import 'active_viewers_page.dart';
import '../services/admin_identity.dart';
import 'highlight_matches_page.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import '../analytics_service.dart';
import '../admin_update_service.dart';
import '../widgets/theme_mode_button.dart';
import '../widgets/tab_swipe_region.dart';
import '../widgets/admin_version_dialog.dart';
import '../widgets/admin_feedback.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'channels_page.dart';
import 'connected_channels_page.dart';
import 'github_sources_page.dart';
import 'combat_sports_page.dart';
import 'channel_health_page.dart';
import 'edit_live_page.dart';
import 'fixture_import_page.dart';
import 'live_links_page.dart';
import 'live_upload_page.dart';
import 'my_channels_guide_page.dart';
import '../services/tv_schedule_service.dart';
import '../services/channel_reachability.dart';
import '../services/admin_web_source_cache.dart';
import 'stream_source_picker_page.dart';
import 'tv_schedules_page.dart';
import 'telegram_setup_page.dart';
import 'repository_matches_page.dart';
import 'stream_detector_page.dart';
import 'suppressed_source_lines_page.dart';
import 'system_health_page.dart';

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  int _tab = 0;
  // Tabs are mounted only when first visited, then retained for instant
  // re-entry. This dashboard is keyed to the verified Admin user/session.
  final Set<int> _visitedTabs = {0};
  int _guideRevision = 0;
  late Future<({int live, int noLines, int hiddenChannels, int failedChannels})> _counts =
      _loadCounts();

  /// One lightweight counts fetch when Controls opens and after returning
  /// from a tool. No polling; failures only hide the summary numbers.
  Future<({int live, int noLines, int hiddenChannels, int failedChannels})> _loadCounts() async {
    // Yield first so any synchronous setup failure (e.g. Supabase not yet
    // initialized) is delivered through the future to the FutureBuilder
    // instead of surfacing as an unhandled error on refresh.
    try {
    final db = Supabase.instance.client;
    final since =
        DateTime.now().toUtc().subtract(const Duration(hours: 12));
    final matches = await db
        .from('matches')
        .select('is_live,is_finished,stream_links(count)')
        .eq('is_active', true)
        .eq('publish_state', 'published')
        .isFilter('deleted_at', null)
        .gte('kickoff_at', since.toIso8601String())
        .order('kickoff_at')
        .limit(500)
        .timeout(const Duration(seconds: 8));
    // One query also carries each channel's line health, so the summary
    // can count failed channels with the same rule as Channel Health
    // (Admin-13). Still one fetch on entry/return/manual refresh only.
    final channels = await db
        .from('channels')
        .select(
            'is_active,channel_lines(is_active,health_status,last_checked_at,health_latency_ms)')
        .limit(1000)
        .timeout(const Duration(seconds: 8));
    var live = 0, noLines = 0;
    for (final row in matches) {
      if (row['is_live'] == true) live++;
      final counts = row['stream_links'];
      final count = counts is List && counts.isNotEmpty && counts.first is Map
          ? (counts.first as Map)['count']
          : null;
      if (row['is_finished'] != true && (count == null || count == 0)) {
        noLines++;
      }
    }
    var failedChannels = 0;
    for (final row in channels) {
      if (row['is_active'] != true) continue;
      final lines = (row['channel_lines'] as List? ?? const [])
          .whereType<Map>()
          .map((line) => Map<String, dynamic>.from(line));
      if (assessChannelReachability(lines).status == 'failed') {
        failedChannels++;
      }
    }
    return (
      live: live,
      noLines: noLines,
      hiddenChannels:
          channels.where((row) => row['is_active'] != true).length,
      failedChannels: failedChannels,
    );
    } catch (_) {
      // Sentinel: counts unavailable. Never let this future complete with
      // an error; refresh can happen while the summary is offstage.
      return (live: -1, noLines: 0, hiddenChannels: 0, failedChannels: 0);
    }
  }

  void _refreshCounts() {
    if (!mounted) return;
    final future = _loadCounts();
    setState(() {
      _counts = future;
    });
  }
  static const _mutatingSections = <String>{
    'manual-match',
    'stream-servers',
    'matches-scores',
    'upload-channels',
    'channel-management',
    'channel-health',
    'connected-channels',
    'livetv-sports',
    'deleted-source-lines',
    'stream-sources',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        // No background polling: once when Admin opens, plus the manual button.
        // An update still requires explicit confirmation to install.
        AdminUpdateService.check(context, automatic: true);
      }
    });
  }

  void open(BuildContext context, Widget page, String section) {
    AnalyticsService.capture(
      'admin section opened',
      properties: {'section': section},
    );
    unawaited(Navigator.of(context)
        .push<void>(
      MaterialPageRoute(
        settings: RouteSettings(name: '/admin/$section'),
        builder: (_) => page,
      ),
    )
        .then((_) {
      if (!mounted) return;
      _refreshCounts();
      if (!_mutatingSections.contains(section)) return;
      // Web has explicit success callbacks for the source picker. Do not
      // evict guides simply because an Admin previewed a provider.
      if (section == 'stream-sources') return;
      // The editing route may have changed fixtures or channels. Evict only
      // dependent guide screens, never hold a deleted row in an Admin cache.
      _invalidateGuidesAfterEdit();
    }));
  }

  void _invalidateGuidesAfterEdit() {
    if (!mounted) return;
    TvScheduleService.invalidateShared();
    setState(() {
      _guideRevision++;
      _visitedTabs.removeAll({3, 4});
    });
  }

  Widget _tabContent(int index, ColorScheme colors) => SafeArea(
        top: false,
        bottom: false,
        child: switch (index) {
          0 => _controls(context, colors),
          1 => StreamSourcePickerPage(
              embedded: true,
              onSourceMutated: _invalidateGuidesAfterEdit,
            ),
          2 => _tools(context, colors),
          3 => TvSchedulesPage(
              key: ValueKey('admin-tv-$_guideRevision'),
              embedded: true,
              active: _tab == 3,
            ),
          _ => MyChannelsGuidePage(
              key: ValueKey('admin-channels-$_guideRevision'),
              embedded: true,
              active: _tab == 4,
            ),
        },
      );

  void _selectTab(int index) {
    if (index < 0 || index >= 5 || index == _tab) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final section = switch (index) {
      0 => 'controls',
      1 => 'stream-sources',
      2 => 'tools',
      3 => 'tv-schedule',
      _ => 'my-channels',
    };
    AnalyticsService.capture(
      'admin section opened',
      properties: {'section': section, 'entry': 'bottom_navigation'},
    );
    setState(() {
      _tab = index;
      _visitedTabs.add(index);
    });
  }

  static const _tabTitles = [
    'NCA Admin',
    'Stream sources',
    'Tools',
    'TV Schedule',
    'My Channels',
  ];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final body = TabSwipeRegion(
      index: _tab, count: 5, onSelected: _selectTab,
      child: Stack(
      children: [
        for (final index in (_visitedTabs.toList()..sort()))
          Offstage(
            key: ValueKey('admin-tab-$index'),
            offstage: index != _tab,
            child: TickerMode(
              enabled: index == _tab,
              child: _tabContent(index, colors),
            ),
          ),
      ],
      ),
    );
    return Scaffold(
      // Persistent app bar on every tab (Admin-14).
      appBar: AppBar(
        title: Text(_tabTitles[_tab]),
        actions: [
          IconButton(
            tooltip: 'Admin settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _openAdminSettings(context),
          ),
          IconButton(
            tooltip: 'Check Admin APK update',
            icon: const Icon(Icons.system_update_alt_rounded),
            onPressed: () => AdminUpdateService.check(context),
          ),
          const ThemeModeButton(),
          IconButton(
            tooltip: 'Logout',
            onPressed: () async {
              final identity = AdminIdentity.userId;
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: const Text('Sign out of NCA Admin?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
                    FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Sign out')),
                  ],
                ),
              );
              if (!mounted || confirmed != true || AdminIdentity.userId != identity) return;
              await AnalyticsService.capture('admin logout');
              {
                AdminWebSourceCache.clear();
                TvScheduleService.invalidateShared();
              }
              await AdminIdentity.signOut();
              if (mounted)
                setState(() {
                  _visitedTabs.clear();
                  _tab = 0;
                });
            },
            icon: const Icon(Icons.logout_rounded),
          ),
          const SizedBox(width: 6),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: _selectTab,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.dashboard_outlined),
                  selectedIcon: Icon(Icons.dashboard_rounded),
                  label: 'Controls',
                ),
                NavigationDestination(
                  icon: Icon(Icons.podcasts_outlined),
                  selectedIcon: Icon(Icons.podcasts_rounded),
                  label: 'Sources',
                ),
                NavigationDestination(
                  icon: Icon(Icons.grid_view_outlined),
                  selectedIcon: Icon(Icons.grid_view_rounded),
                  label: 'Tools',
                ),
                NavigationDestination(
                  icon: Icon(Icons.calendar_month_outlined),
                  selectedIcon: Icon(Icons.calendar_month_rounded),
                  label: 'TV Schedule',
                ),
                NavigationDestination(
                  icon: Icon(Icons.tv_outlined),
                  selectedIcon: Icon(Icons.tv_rounded),
                  label: 'My Channels',
                ),
              ],
            ),
      // Lazy Offstage tabs are retained; wide screens get a rail (Admin-23).
      body: wide
          ? Row(
              children: [
                NavigationRail(
                  selectedIndex: _tab,
                  onDestinationSelected: _selectTab,
                  labelType: NavigationRailLabelType.all,
                  destinations: const [
                    NavigationRailDestination(
                      icon: Icon(Icons.dashboard_outlined),
                      selectedIcon: Icon(Icons.dashboard_rounded),
                      label: Text('Controls'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.podcasts_outlined),
                      selectedIcon: Icon(Icons.podcasts_rounded),
                      label: Text('Sources'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.grid_view_outlined),
                      selectedIcon: Icon(Icons.grid_view_rounded),
                      label: Text('Tools'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.calendar_month_outlined),
                      selectedIcon: Icon(Icons.calendar_month_rounded),
                      label: Text('TV Schedule'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.tv_outlined),
                      selectedIcon: Icon(Icons.tv_rounded),
                      label: Text('My Channels'),
                    ),
                  ],
                ),
                const VerticalDivider(width: 1),
                Expanded(child: body),
              ],
            )
          : body,
    );
  }

  Widget _summaryCard(ColorScheme colors) => FutureBuilder<
          ({int live, int noLines, int hiddenChannels, int failedChannels})>(
        future: _counts,
        builder: (context, snapshot) {
          final data = snapshot.data;
          final text = snapshot.hasError || (data != null && data.live < 0)
              ? 'Counts unavailable. Tap refresh to retry.'
              : data == null
                  ? 'Loading live counts…'
                  : '${data.live} live now · ${data.noLines} matches without lines · '
                      '${data.failedChannels} failed channels · '
                      '${data.hiddenChannels} hidden channels';
          return Card(
            child: ListTile(
              leading: Icon(Icons.monitor_heart_outlined, color: colors.primary),
              title: Semantics(liveRegion: true, child: Text(text)),
              subtitle: const Text('Updated when you open Controls or return from a tool.'),
              trailing: IconButton(
                tooltip: 'Refresh counts',
                onPressed: _refreshCounts,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ),
          );
        },
      );

  Widget _controls(BuildContext context, ColorScheme colors) => AdminMaxWidth(
      child: ListView(
        key: const PageStorageKey('admin-controls'),
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 22),
        children: [
          Text(
            'Live Management',
            style: Theme.of(context)
                .textTheme
                .headlineSmall
                ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -.4),
          ),
          const SizedBox(height: 12),
          _summaryCard(colors),
          const SizedBox(height: 12),
          _ActionCard(
            icon: Icons.star_rounded,
            title: 'Pick Big Matches',
            subtitle: 'Choose fixtures to publish for viewers',
            iconColor: const Color(0xFFF59E0B),
            onTap: () => open(
                context,
                FixtureImportPage(
                  onPublished: _invalidateGuidesAfterEdit,
                ),
                'pick-big-matches'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.add_circle_outline_rounded,
            title: 'Upload live match',
            subtitle: 'Create a match manually (teams, kickoff, logos)',
            iconColor: const Color(0xFF0EA5E9),
            onTap: () => open(context, const LiveUploadPage(), 'manual-match'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.link_rounded,
            title: 'Add live stream lines',
            subtitle: 'Add stream lines (servers) to a match',
            iconColor: const Color(0xFF7C3AED),
            onTap: () => open(context, const LiveLinksPage(), 'stream-servers'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.sports_score_rounded,
            title: 'Edit & Delete Live',
            subtitle: 'Fix match details, scores, or remove a match',
            iconColor: colors.primary,
            onTap: () => open(context, const EditLivePage(), 'matches-scores'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.video_library_outlined,
            title: 'Highlights edit & delete',
            subtitle: 'Highlights: edit or remove highlight matches and lines',
            iconColor: colors.primary,
            onTap: () => open(context, const HighlightMatchesPage(), 'highlight-matches'),
          ),
          const SizedBox(height: 12),
          Text(
            'Channel Management',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.live_tv_outlined,
            title: 'Upload Channels',
            subtitle: 'Add a new TV channel with its stream lines',
            iconColor: const Color(0xFF54E6C1),
            onTap: () =>
                open(context, const ChannelUploadPage(), 'upload-channels'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.edit_note_rounded,
            title: 'Edit & Delete Channels',
            subtitle: 'Change channel details, lines, or remove a channel',
            iconColor: const Color(0xFF6099FF),
            onTap: () =>
                open(context, const ChannelsPage(), 'channel-management'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.health_and_safety_outlined,
            title: 'Channel Health',
            subtitle: 'Check which channel lines are reachable',
            iconColor: const Color(0xFF10B981),
            onTap: () =>
                open(context, const ChannelHealthPage(), 'channel-health'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.restore_rounded,
            title: 'Deleted source lines · Allow again',
            subtitle: 'Restore source lines that were blocked before',
            iconColor: const Color(0xFF6099FF),
            onTap: () => open(context, const SuppressedSourceLinesPage(),
                'deleted-source-lines'),
          ),
        ],
      ));

  void _openAdminSettings(BuildContext context) {
    Navigator.of(context).push<void>(MaterialPageRoute(
      settings: const RouteSettings(name: '/admin/settings'),
      builder: (settingsContext) => Scaffold(
        appBar: AppBar(title: const Text('Admin settings')),
        body: AdminMaxWidth(child: ListView(padding: const EdgeInsets.all(12), children: [
          _ActionCard(
            icon: Icons.send_rounded,
            title: 'Connect Telegram Bots',
            subtitle: 'Set up Telegram bot alerts and controls',
            iconColor: Theme.of(settingsContext).colorScheme.primary,
            onTap: () => open(settingsContext, const TelegramSetupPage(), 'telegram-bots'),
          ),
          const Card(
            child: ExpansionTile(
              leading: Icon(Icons.menu_book_outlined),
              title: Text('What the words mean'),
              children: [
                ListTile(title: Text('Line / server'), subtitle: Text('One playable stream URL for a match or channel. “Server 1” is just its label.')),
                ListTile(title: Text('Live 2'), subtitle: Text('The second match list in the Viewer app, filled from source repositories.')),
                ListTile(title: Text('Highlights (HL)'), subtitle: Text('Short replay videos shown after a match finishes.')),
                ListTile(title: Text('Connected channels / Stream Hub'), subtitle: Text('Channels imported from connected source playlists; they can follow source updates.')),
                ListTile(title: Text('Soco / YYZB'), subtitle: Text('A fallback fixture and stream source used when the main source has no line.')),
                ListTile(title: Text('EPG'), subtitle: Text('TV programme guide data used to match channels to matches automatically.')),
                ListTile(title: Text('ClearKey ID / value'), subtitle: Text('The two DRM keys a protected DASH line needs. They stay hidden on screen.')),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.info_outline_rounded,
            title: 'App Version / About',
            subtitle: 'Installed Admin version and update info',
            iconColor: Theme.of(settingsContext).colorScheme.primary,
            onTap: () => showAdminVersionDialog(settingsContext),
          ),
        ])),
      ),
    ));
  }

  Widget _tools(BuildContext context, ColorScheme colors) => AdminMaxWidth(
      child: ListView(
        key: const PageStorageKey('admin-tools'),
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 22),
        children: [
          Text(
            'Tools',
            style: Theme.of(context)
                .textTheme
                .headlineSmall
                ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -.4),
          ),
          const SizedBox(height: 12),
          _ActionCard(
            icon: Icons.sports_soccer_rounded,
            title: 'Source repository matches',
            subtitle: 'Football fixtures from source repositories (Live 2 list)',
            iconColor: colors.primary,
            onTap: () => open(
              context,
              RepositoryMatchesPage(
                onMutated: _invalidateGuidesAfterEdit,
              ),
              'repository-matches',
            ),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.sports_martial_arts_rounded,
            title: 'Combat Sports',
            subtitle: 'UFC, MMA, boxing and ONE events from connected sources',
            iconColor: const Color(0xFF54E6C1),
            onTap: () => open(context,const CombatSportsPage(),'combat-sports'),
          ),
          const SizedBox(height:8),
          _ActionCard(
            icon: Icons.hub_outlined,
            title: 'Connected channels',
            subtitle: 'Connected source channels (Stream Hub) to import or link',
            iconColor: const Color(0xFF54E6C1),
            onTap: () => open(
              context, const ConnectedChannelsPage(), 'connected-channels'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.source_outlined,
            title: 'GitHub Sources',
            subtitle: 'Manage GitHub playlist repositories',
            iconColor: colors.primary,
            onTap: () =>
                open(context, const GithubSourcesPage(), 'github-sources'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.live_tv_rounded,
            title: 'Live TV Sports',
            subtitle: 'Sports TV channels only, from connected sources',
            iconColor: colors.primary,
            onTap: () => open(context,
                const ConnectedChannelsPage(sportsOnly: true), 'livetv-sports'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.link_rounded,
            title: 'Stream Detector',
            subtitle: 'Find a playable stream URL on a web page',
            iconColor: const Color(0xFF6099FF),
            onTap: () => open(context, const StreamDetectorPage(), 'stream-detector'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.groups_rounded,
            title: 'Active Viewers',
            subtitle: 'How many viewer devices were active recently',
            iconColor: colors.primary,
            onTap: () =>
                open(context, const ActiveViewersPage(), 'active-viewers'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.campaign_outlined,
            title: 'Viewer Notifications',
            subtitle: 'Send an announcement to viewer devices',
            iconColor: colors.primary,
            onTap: () => open(context, const ViewerNotificationsPage(), 'viewer-notifications'),
          ),
          const SizedBox(height: 8),
          _ActionCard(
            icon: Icons.monitor_heart_outlined,
            title: 'System Health',
            subtitle: 'Backend, source sync and delivery status',
            iconColor: colors.primary,
            onTap: () => open(context, Scaffold(appBar: AppBar(title: const Text('System Health')), body: const SafeArea(child: SystemHealthPage(active: true))),
                'system-health'),
          ),
        ],
      ));
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.iconColor,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: iconColor, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        height: 1.3,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.chevron_right_rounded, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}
