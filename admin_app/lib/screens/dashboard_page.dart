import '../theme_controller.dart';
import 'viewer_notifications_page.dart';
import '../services/admin_identity.dart';
import 'highlight_matches_page.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import '../analytics_service.dart';
import '../app_theme.dart';
import '../widgets/admin_settings_section.dart';
import '../services/error_logging.dart';
import '../widgets/dashboard_action_card.dart';
import '../widgets/dashboard_tools_tab.dart';
import '../admin_update_service.dart';
import '../widgets/tab_swipe_region.dart';
import '../widgets/admin_version_dialog.dart';
import '../widgets/admin_feedback.dart';
import 'channels_page.dart';
import 'channel_health_page.dart';
import 'edit_live_page.dart';
import 'fixture_import_page.dart';
import 'live_links_page.dart';
import 'live_upload_page.dart';
import 'my_channels_guide_page.dart';
import '../services/tv_schedule_service.dart';
import '../services/admin_web_source_cache.dart';
import 'stream_source_picker_page.dart';
import 'tv_schedules_page.dart';
import 'telegram_setup_page.dart';
import 'suppressed_source_lines_page.dart';
import 'system_health_page.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/admin_improvements.dart';
import '../services/myanmar_time.dart';
import 'backup_restore_page.dart';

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
  String? _summaryLine; // #24 compact one-line summary (not a Counts card)
  // A2-9: every section that can mutate fixtures/channels/guides,
  // so returning from it invalidates the retained guide tabs.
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
    'pick-big-matches',
    'highlight-matches',
    'repository-matches',
    'combat-sports',
    'github-sources',
    'backup-restore',
    'viewer-notifications',
    'telegram-bots',
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        // No background polling: once when Admin opens, plus the manual button.
        // An update still requires explicit confirmation to install.
        AdminUpdateService.check(context, automatic: true);
        _loadSummary();
        if (AppThemeController.instance.loadFailed) {
          AppThemeController.instance.loadFailed = false;
          showAdminMessage(
            context,
            'Saved theme could not be loaded. Using system theme.',
          );
        }
      }
    });
  }

  // #24: one quiet line — today / live / broken lines. Loaded once,
  // no polling; hidden entirely if the read fails.
  Future<void> _loadSummary() async {
    try {
      final db = Supabase.instance.client;
      final nowMmt = myanmarTime(DateTime.now());
      final dayStartUtc = myanmarWallToUtc(
        DateTime(nowMmt.year, nowMmt.month, nowMmt.day),
      );
      Future<int> count(Future<dynamic> query) async =>
          ((await query.timeout(const Duration(seconds: 10))) as dynamic).count
              as int? ??
          0;
      final results = await Future.wait([
        count(
          db
              .from('matches')
              .select('id')
              .gte('kickoff_at', dayStartUtc.toIso8601String())
              .lt(
                'kickoff_at',
                dayStartUtc.add(const Duration(days: 1)).toIso8601String(),
              )
              .isFilter('deleted_at', null)
              .limit(1)
              .count(CountOption.exact),
        ),
        count(
          db
              .from('matches')
              .select('id')
              .eq('is_live', true)
              .isFilter('deleted_at', null)
              .limit(1)
              .count(CountOption.exact),
        ),
        count(
          db
              .from('channel_lines')
              .select('id')
              .eq('health_status', 'failed')
              .eq('is_active', true)
              .limit(1)
              .count(CountOption.exact),
        ),
      ]);
      if (mounted) {
        setState(
          () => _summaryLine = dashboardSummaryLine(
            todayMatches: results[0],
            liveMatches: results[1],
            brokenLines: results[2],
          ),
        );
      }
    } catch (error, stack) {
      // Summary is decoration; never block Controls on it.
      logCaughtError('dashboard summary', error, stack);
    }
  }

  bool _pushing = false;
  bool _pushingNested = false;
  void open(BuildContext context, Widget page, String section,
      {bool allowNested = false}) {
    // A-1: Settings is itself pushed under _pushing; its cards must
    // still open, guarded by their own flag so double-taps are safe.
    if (allowNested) {
      if (_pushingNested) return;
      _pushingNested = true;
    } else {
      if (_pushing) return; // double-tap guard (A-39)
      _pushing = true;
    }
    AnalyticsService.capture(
      'admin section opened',
      properties: {'section': section},
    );
    unawaited(
      Navigator.of(context)
        .push<void>(
      MaterialPageRoute(
        settings: RouteSettings(name: '/admin/$section'),
        builder: (_) => page,
      ),
    )
        .then((_) {
      if (!mounted) return;
      // A-6: summary counts may have changed on any pushed page.
      _loadSummary();
      if (!_mutatingSections.contains(section)) return;
      // Web has explicit success callbacks for the source picker. Do not
      // evict guides simply because an Admin previewed a provider.
      if (section == 'stream-sources') return;
      // The editing route may have changed fixtures or channels. Evict only
      // dependent guide screens, never hold a deleted row in an Admin cache.
      _invalidateGuidesAfterEdit();
          })
        // A-28: a failed push must not leave navigation locked.
        .catchError((Object error, StackTrace stack) {
          logCaughtError('dashboard navigation', error, stack);
        })
        .whenComplete(() {
          if (allowNested) {
            _pushingNested = false;
          } else {
            _pushing = false;
          }
        }),
    );
  }

  void _invalidateGuidesAfterEdit() {
    if (!mounted) return;
    TvScheduleService.invalidateShared(mutated: true);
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
              key: ValueKey('admin-sources-$_guideRevision'),
              embedded: true,
              onSourceMutated: _invalidateGuidesAfterEdit,
            ),
          2 => DashboardToolsTab(open: open, onMutated: _invalidateGuidesAfterEdit),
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
    if (index == 0) _loadSummary(); // A-6: fresh counts, no polling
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
      index: _tab,
      count: 5,
      policy: TabSwipePolicy.edgeOrLong,
      onSelected: _selectTab,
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
          IconButton(
            tooltip: 'Logout',
            onPressed: () async {
              final identity = AdminIdentity.userId;
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                  title: const Text('Sign out of NCA Admin?'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Sign out'),
                    ),
                  ],
                ),
              );
              if (!mounted ||
                  confirmed != true ||
                  AdminIdentity.userId != identity)
                return;
              await AnalyticsService.capture('admin logout');
              {
                AdminWebSourceCache.clear();
                TvScheduleService.invalidateShared();
              }
              try {
                await AdminIdentity.signOut();
              } catch (error) {
                // A-28: surface the failure instead of a dead tap.
                if (mounted) {
                  showAdminError(
                      context, 'Sign out failed. Please retry.', error);
                }
                return;
              }
              if (mounted)
                setState(() {
                  _visitedTabs.clear();
                  _visitedTabs.add(0);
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
                  label: 'TV',
                ),
                NavigationDestination(
                  icon: Icon(Icons.tv_outlined),
                  selectedIcon: Icon(Icons.tv_rounded),
                  label: 'Channels',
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


  Widget _controls(BuildContext context, ColorScheme colors) => AdminMaxWidth(
      child: ListView(
        key: const PageStorageKey('admin-controls'),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 22),
        children: [
          DashboardSectionHeading(
            title: 'Live Management',
            cardTitles: const [
              'Pick Big Matches',
              'Upload live match',
              'Add live stream lines',
              'Edit & Delete Live',
              'Highlights edit & delete',
            ],
            style: Theme.of(context).textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -.4),
          ),
        if (_summaryLine != null) ...[
          const SizedBox(height: 4),
          // Checklist 71: tap the broken-lines summary for detail.
          InkWell(
            onTap: () => open(context, const ChannelHealthPage(), 'channel-health'),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(_summaryLine!, style: TextStyle(
                  color: colors.onSurfaceVariant, fontWeight: FontWeight.w700))),
              Icon(Icons.chevron_right_rounded, size: 18, color: colors.onSurfaceVariant),
            ]),
          ),
        ],
          const SizedBox(height: 8),
          const DashboardCardSearch(),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.star_rounded,
            title: 'Pick Big Matches',
            subtitle: 'Choose fixtures to publish for viewers',
            iconColor: AppTheme.accentGold(Theme.of(context).brightness),
            onTap: () => open(
                context,
            FixtureImportPage(onPublished: _invalidateGuidesAfterEdit),
            'pick-big-matches',
                ),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.add_circle_outline_rounded,
            title: 'Upload live match',
            subtitle: 'Create a match manually (teams, kickoff, logos)',
            iconColor: AppTheme.accentTeal(Theme.of(context).brightness),
            onTap: () => open(context, const LiveUploadPage(), 'manual-match'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.link_rounded,
            title: 'Add live stream lines',
            subtitle: 'Add stream lines (servers) to a match',
            iconColor: colors.primary,
            onTap: () => open(context, const LiveLinksPage(), 'stream-servers'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.sports_score_rounded,
            title: 'Edit & Delete Live',
            subtitle: 'Fix match details, scores, or remove a match',
            iconColor: colors.primary,
            onTap: () => open(context, const EditLivePage(), 'matches-scores'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.video_library_outlined,
            title: 'Highlights edit & delete',
            subtitle: 'Edit or remove highlight matches and lines',
            iconColor: colors.primary,
          onTap: () =>
              open(context, const HighlightMatchesPage(), 'highlight-matches'),
          ),
          const SizedBox(height: 12),
          Text(
            'Channel Management',
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.live_tv_outlined,
            title: 'Upload Channels',
            subtitle: 'Add a new TV channel with its stream lines',
            iconColor: AppTheme.accentTeal(Theme.of(context).brightness),
            onTap: () =>
                open(context, const ChannelUploadPage(), 'upload-channels'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.edit_note_rounded,
            title: 'Edit & Delete Channels',
            subtitle: 'Change channel details, lines, or remove a channel',
            iconColor: AppTheme.accentLime(Theme.of(context).brightness),
            onTap: () =>
                open(context, const ChannelsPage(), 'channel-management'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.health_and_safety_outlined,
            title: 'Channel Health',
            subtitle: 'Check which channel lines are reachable',
            iconColor: colors.primary,
            onTap: () =>
                open(context, const ChannelHealthPage(), 'channel-health'),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.restore_rounded,
            title: 'Deleted source lines · Allow again',
            subtitle: 'Restore source lines that were blocked before',
            iconColor: AppTheme.accentLime(Theme.of(context).brightness),
          onTap: () => open(
            context,
            const SuppressedSourceLinesPage(),
            'deleted-source-lines',
          ),
          ),
          const DashboardNoResults(cardTitles: [
            'Pick Big Matches',
            'Upload live match',
            'Add live stream lines',
            'Edit & Delete Live',
            'Highlights edit & delete',
            'Upload Channels',
            'Edit & Delete Channels',
            'Channel Health',
            'Deleted source lines · Allow again',
          ]),
        ],
    ),
  );

  void _openAdminSettings(BuildContext context) {
    if (_pushing) return; // A3-22 double-tap guard
    dashboardCardQuery.value = '';
    _pushing = true;
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute(
      settings: const RouteSettings(name: '/admin/settings'),
      builder: (settingsContext) => Scaffold(
        appBar: AppBar(title: const Text('Admin settings')),
              body: AdminMaxWidth(
                child: ListView(
                  key: const ValueKey('admin-settings-list'),
                  padding: const EdgeInsets.all(12),
                  children: [
          AdminSettingsSection(
            onCacheCleared: () {
              // A-19: remount retained tabs so they load fresh.
              if (mounted) setState(() => _guideRevision++);
            },
            onSystemHealth: () => open(
              settingsContext,
              const SystemHealthPage(active: true),
              'system-health',
              allowNested: true,
            ),
            onBackupRestore: () => open(
              settingsContext,
              const BackupRestorePage(),
              'backup-restore',
              allowNested: true,
            ),
            onNotifications: () => open(
              settingsContext,
              const ViewerNotificationsPage(),
              'viewer-notifications',
              allowNested: true,
            ),
          ),
          DashboardActionCard(
            icon: Icons.send_rounded,
            title: 'Connect Telegram Bots',
            subtitle: 'Set up Telegram bot alerts and controls',
            iconColor: Theme.of(settingsContext).colorScheme.primary,
                      onTap: () => open(
                        settingsContext,
                        const TelegramSetupPage(),
                        'telegram-bots',
                        allowNested: true,
                      ),
          ),
          const Card(
            child: ExpansionTile(
              leading: Icon(Icons.menu_book_outlined),
              title: Text('What the words mean'),
              children: [
                          ListTile(
                            title: Text('Line / server'),
                            subtitle: Text(
                              'One playable stream URL for a match or channel. “Server 1” is just its label.',
                            ),
                          ),
                          ListTile(
                            title: Text('Live 2'),
                            subtitle: Text(
                              'The second match list in the Viewer app, filled from source repositories.',
                            ),
                          ),
                          ListTile(
                            title: Text('Highlights (HL)'),
                            subtitle: Text(
                              'Short replay videos shown after a match finishes.',
                            ),
                          ),
                          ListTile(
                            title: Text('Connected channels / Stream Hub'),
                            subtitle: Text(
                              'Channels imported from connected source playlists; they can follow source updates.',
                            ),
                          ),
                          ListTile(
                            title: Text('Soco / YYZB'),
                            subtitle: Text(
                              'A fallback fixture and stream source used when the main source has no line.',
                            ),
                          ),
                          ListTile(
                            title: Text('EPG'),
                            subtitle: Text(
                              'TV programme guide data used to match channels to matches automatically.',
                            ),
                          ),
                          ListTile(
                            title: Text('ClearKey ID / value'),
                            subtitle: Text(
                              'The two DRM keys a protected DASH line needs. They stay hidden on screen.',
                            ),
                          ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.info_outline_rounded,
            title: 'App Version / About',
            subtitle: 'Installed Admin version and update info',
            iconColor: Theme.of(settingsContext).colorScheme.primary,
            onTap: () => showAdminVersionDialog(settingsContext),
          ),
          ValueListenableBuilder<bool>(
            valueListenable: AnalyticsService.optedOutListenable,
                      builder: (_, optedOut, __) => Card(
                        child: SwitchListTile(
              dense: true,
              title: const Text('Analytics'),
                          subtitle: const Text(
                            'Share anonymous usage analytics',
                          ),
              value: !optedOut,
              onChanged: (v) => AnalyticsService.setOptedOut(!v),
          ),
      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        )
        .catchError((Object error, StackTrace stack) {
          logCaughtError('dashboard settings navigation', error, stack);
        })
        .whenComplete(() => _pushing = false);
  }

}
