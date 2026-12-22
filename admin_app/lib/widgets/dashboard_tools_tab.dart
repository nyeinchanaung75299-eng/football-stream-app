import 'package:flutter/material.dart';

import '../app_theme.dart';

import '../screens/active_viewers_page.dart';
import '../screens/admin_activity_page.dart';
import '../screens/backup_restore_page.dart';
import '../screens/channel_reports_page.dart';
import '../screens/combat_sports_page.dart';
import '../screens/connected_channels_page.dart';
import '../screens/github_sources_page.dart';
import '../screens/repository_matches_page.dart';
import '../screens/source_sync_health_page.dart';
import '../screens/stream_detector_page.dart'
    if (dart.library.html) '../screens/stream_detector_page_web.dart';
import '../screens/system_health_page.dart';
import '../screens/viewer_notifications_page.dart';
import 'admin_feedback.dart';
import 'dashboard_action_card.dart';

typedef DashboardOpen = void Function(
    BuildContext context, Widget page, String section);

/// Tools tab, extracted from the dashboard to keep that file under the
/// giant-file ratchet.
class DashboardToolsTab extends StatelessWidget {
  const DashboardToolsTab(
      {super.key, required this.open, required this.onMutated});
  final DashboardOpen open;
  final VoidCallback onMutated;

@override
Widget build(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  return AdminMaxWidth(
    child: ListView(
      key: const PageStorageKey('admin-tools'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 22),
      children: [
        DashboardSectionHeading(
          title: 'Tools',
          cardTitles: const [
            'Source repository matches',
            'Combat Sports',
            'Connected channels',
            'GitHub Sources',
            'Live TV Sports',
            'Stream Detector',
            'Active Viewers',
            'Viewer Notifications',
            'System Health',
            'Viewer line reports',
            'Source status',
            'Admin activity',
            'Backup / Restore',
          ],
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -.4),
        ),
        const SizedBox(height: 8),
        const DashboardCardSearch(),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.sports_soccer_rounded,
          title: 'Source repository matches',
          subtitle: 'Football fixtures from source repositories (Live 2 list)',
          iconColor: colors.primary,
          onTap: () => open(
            context,
          RepositoryMatchesPage(onMutated: onMutated),
            'repository-matches',
          ),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.sports_martial_arts_rounded,
          title: 'Combat Sports',
          subtitle: 'UFC, MMA, boxing and ONE events from connected sources',
          iconColor: AppTheme.accentTeal(Theme.of(context).brightness),
          onTap: () => open(context,const CombatSportsPage(),'combat-sports'),
        ),
        const SizedBox(height:8),
        DashboardActionCard(
          icon: Icons.hub_outlined,
          title: 'Connected channels',
          subtitle: 'Connected source channels (Stream Hub) to import or link',
          iconColor: AppTheme.accentTeal(Theme.of(context).brightness),
          onTap: () => open(
          context,
          const ConnectedChannelsPage(),
          'connected-channels',
        ),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.source_outlined,
          title: 'GitHub Sources',
          subtitle: 'Manage GitHub playlist repositories',
          iconColor: colors.primary,
          onTap: () =>
              open(context, const GithubSourcesPage(), 'github-sources'),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.live_tv_rounded,
          title: 'Live TV Sports',
          subtitle: 'Sports TV channels only, from connected sources',
          iconColor: colors.primary,
        onTap: () => open(
          context,
          const ConnectedChannelsPage(sportsOnly: true),
          'livetv-sports',
        ),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.link_rounded,
          title: 'Stream Detector',
          subtitle: 'Find a playable stream URL on a web page',
          iconColor: AppTheme.accentLime(Theme.of(context).brightness),
        onTap: () =>
            open(context, const StreamDetectorPage(), 'stream-detector'),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.groups_rounded,
          title: 'Active Viewers',
          subtitle: 'How many viewer devices were active recently',
          iconColor: colors.primary,
          onTap: () =>
              open(context, const ActiveViewersPage(), 'active-viewers'),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.campaign_outlined,
          title: 'Viewer Notifications',
          subtitle: 'Send an announcement to viewer devices',
          iconColor: colors.primary,
        onTap: () => open(
          context,
          const ViewerNotificationsPage(),
          'viewer-notifications',
        ),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.monitor_heart_outlined,
          title: 'System Health',
          subtitle: 'Backend, source sync and delivery status',
          iconColor: colors.primary,
        onTap: () => open(
          context,
          Scaffold(
            appBar: AppBar(title: const Text('System Health')),
            body: const SafeArea(child: SystemHealthPage(active: true)),
          ),
          'system-health',
        ),
      ),
      const SizedBox(height: 8),
      DashboardActionCard(
        icon: Icons.flag_outlined,
        title: 'Viewer line reports',
        subtitle: 'Most-reported broken lines first',
        iconColor: colors.primary,
        onTap: () =>
            open(context, const ChannelReportsPage(), 'line-reports'),
      ),
      const SizedBox(height: 8),
      DashboardActionCard(
        icon: Icons.sync_problem_outlined,
        title: 'Source status',
        subtitle: 'Which sources are OK, partial or down',
        iconColor: colors.primary,
        onTap: () =>
            open(context, const SourceSyncHealthPage(), 'source-status'),
      ),
      const SizedBox(height: 8),
      DashboardActionCard(
        icon: Icons.history_rounded,
        title: 'Admin activity',
        subtitle: 'Who changed what, most recent first',
        iconColor: colors.primary,
        onTap: () =>
            open(context, const AdminActivityPage(), 'admin-activity'),
      ),
      const SizedBox(height: 8),
      DashboardActionCard(
        icon: Icons.backup_outlined,
        title: 'Backup / Restore',
        subtitle: 'Export channels & matches, restore as drafts',
        iconColor: colors.primary,
        onTap: () =>
            open(context, const BackupRestorePage(), 'backup-restore'),
        ),
      ],
  ),
);
}
}
