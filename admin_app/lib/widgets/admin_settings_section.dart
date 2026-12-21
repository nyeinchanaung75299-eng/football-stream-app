import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../admin_settings.dart';
import '../services/admin_web_source_cache.dart';
import '../services/tv_schedule_service.dart';
import '../theme_controller.dart';
import 'admin_chip_row.dart';
import 'admin_feedback.dart';
import 'dashboard_action_card.dart';

/// Complete Admin settings: font size, theme, compact layout, detector
/// default filter, copy format, time zone, cache clear and version,
/// plus health/backup shortcuts. Every control is wired to behaviour
/// (see AdminSettings); chips stay in one scrollable row.
class AdminSettingsSection extends StatefulWidget {
  const AdminSettingsSection({
    super.key,
    required this.onSystemHealth,
    required this.onBackupRestore,
    this.onNotifications,
    this.clearCache,
    this.versionLoader,
  });

  final VoidCallback onSystemHealth;
  final VoidCallback onBackupRestore;

  /// Checklist 64: Notification entry inside Settings (optional so
  /// existing embeds/tests keep working).
  final VoidCallback? onNotifications;

  /// Injectable for tests; defaults to clearing in-memory Admin caches.
  final VoidCallback? clearCache;

  /// Injectable for tests; defaults to the installed package version.
  final Future<String> Function()? versionLoader;

  @override
  State<AdminSettingsSection> createState() => _AdminSettingsSectionState();
}

class _AdminSettingsSectionState extends State<AdminSettingsSection> {
  late final Future<String> _version = (widget.versionLoader ??
      () async {
        final info = await PackageInfo.fromPlatform();
        return 'Version ${info.version} (${info.buildNumber})';
      })();

  void _clearCaches(BuildContext context) {
    if (widget.clearCache != null) {
      widget.clearCache!();
    } else {
      AdminWebSourceCache.clearKeepingUser();
      TvScheduleService.invalidateShared();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
    showAdminMessage(
      context,
      'Cache cleared. Lists will load fresh next time.',
    );
  }

  Future<void> _confirmClearCache(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Clear cache?'),
        content: const Text(
          'Saved source lists, TV guide and images are removed from '
          'this device. Matches and channels on the server are not changed.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Clear cache'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) _clearCaches(context);
  }

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.w800),
      );

  Widget _choiceRow<T>(
    ValueNotifier<T> setting,
    List<(String, T)> choices,
    Future<void> Function(T) onPick,
  ) =>
      ValueListenableBuilder<T>(
        valueListenable: setting,
        builder: (_, current, __) => AdminChipRow(
          children: [
            for (final (label, value) in choices)
              ChoiceChip(
                label: Text(label),
                selected: current == value,
                onSelected: (_) => onPick(value),
              ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final settings = AdminSettings.instance;
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _label('Font size'),
                const SizedBox(height: 6),
                ValueListenableBuilder<double>(
                  valueListenable: settings.fontScale,
                  builder: (_, scale, __) => AdminChipRow(
                    children: [
                      for (final (label, value) in AdminSettings.fontChoices)
                        ChoiceChip(
                          label: Text(label),
                          selected: (scale - value).abs() < 0.01,
                          onSelected: (_) => settings.setFontScale(value),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _label('Theme'),
                const SizedBox(height: 6),
                AnimatedBuilder(
                  animation: AppThemeController.instance,
                  builder: (_, __) => AdminChipRow(
                    children: [
                      for (final (label, mode) in const [
                        ('System', ThemeMode.system),
                        ('Light', ThemeMode.light),
                        ('Dark', ThemeMode.dark),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: AppThemeController.instance.mode == mode,
                          onSelected: (_) =>
                              AppThemeController.instance.setMode(mode),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                ValueListenableBuilder<bool>(
                  valueListenable: settings.compact,
                  builder: (_, compact, __) => SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: _label('Compact layout'),
                    subtitle: const Text(
                      'Smaller bars, cards and spacing',
                    ),
                    value: compact,
                    onChanged: settings.setCompact,
                  ),
                ),
                const SizedBox(height: 6),
                _label('Detector default filter'),
                const SizedBox(height: 6),
                _choiceRow(
                  settings.detectorFilter,
                  AdminSettings.detectorChoices,
                  settings.setDetectorFilter,
                ),
                const SizedBox(height: 12),
                _label('Copy format'),
                const SizedBox(height: 6),
                _choiceRow(
                  settings.copyFormat,
                  AdminSettings.copyChoices,
                  settings.setCopyFormat,
                ),
                const SizedBox(height: 12),
                _label('Kickoff time zone'),
                const SizedBox(height: 6),
                _choiceRow(
                  settings.timeZone,
                  AdminSettings.zoneChoices,
                  settings.setTimeZone,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: FutureBuilder<String>(
                        future: _version,
                        builder: (_, snapshot) => Text(
                          snapshot.data ?? 'Version …',
                          style: TextStyle(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _confirmClearCache(context),
                      icon: const Icon(Icons.cleaning_services_outlined,
                          size: 18),
                      label: const Text('Clear cache'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.monitor_heart_outlined,
          title: 'System health',
          subtitle: 'Backend, sources and quota status',
          iconColor: primary,
          onTap: widget.onSystemHealth,
        ),
        if (widget.onNotifications != null) ...[
          const SizedBox(height: 8),
          DashboardActionCard(
            icon: Icons.campaign_outlined,
            title: 'Viewer notifications',
            subtitle: 'Send an announcement or a test to your device',
            iconColor: primary,
            onTap: widget.onNotifications!,
          ),
        ],
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.backup_outlined,
          title: 'Backup & restore',
          subtitle: 'Export or restore Admin data',
          iconColor: primary,
          onTap: widget.onBackupRestore,
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
