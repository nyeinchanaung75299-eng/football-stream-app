import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../admin_settings.dart';
import '../services/admin_web_source_cache.dart';
import '../services/diagnostics_service.dart';
import '../services/error_logging.dart';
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
    this.onCacheCleared,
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

  /// A-19: lets the dashboard remount retained tabs after a clear.
  final VoidCallback? onCacheCleared;

  @override
  State<AdminSettingsSection> createState() => _AdminSettingsSectionState();
}

class _AdminSettingsSectionState extends State<AdminSettingsSection> {
  late Future<String> _version = _loadVersion();
  Future<String> _loadVersion() => (widget.versionLoader ??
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
      DiagnosticsService.clearCache();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    }
    widget.onCacheCleared?.call();
    showAdminMessage(
      context,
      'Cache cleared. Lists will load fresh.',
    );
  }

  Future<void> _confirmClearCache(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Clear cache?'),
        content: const Text(
          'Saved source lists, TV guide, images and recent shortcuts '
          'are removed from this device. Matches and channels on the '
          'server are not changed.',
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

  /// Persist a setting; a storage failure must not look like success
  /// (the chip already moved). Log redacted + tell the operator.
  Future<bool> _save(
    BuildContext context,
    Future<Object?> Function() write,
  ) async {
    try {
      final result = await write();
      if (result == false) throw StateError('settings write failed');
      return true;
    } catch (error, stack) {
      logCaughtError('admin settings save', error, stack);
      if (context.mounted) {
        showAdminMessage(
          context,
          'Setting could not be saved on this device.',
        );
      }
      return false;
    }
  }

  Future<void> _confirmReset(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Reset settings?'),
        content: const Text(
          'Font size, compact layout, detector filter, copy format and '
          'time zone return to defaults. Theme and analytics are kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Reset settings'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      // A-14: only claim success when the write actually landed.
      final saved =
          await _save(context, AdminSettings.instance.resetToDefaults);
      if (saved && context.mounted) {
        showAdminMessage(context, 'Settings reset to defaults.');
      }
    }
  }

  Widget _label(String text) => Text(
        text,
        style: const TextStyle(fontWeight: FontWeight.w800),
      );

  Widget _choiceRow<T>(
    BuildContext context,
    ValueNotifier<T> setting,
    List<(String, T)> choices,
    Future<bool> Function(T) onPick,
  ) =>
      ValueListenableBuilder<T>(
        valueListenable: setting,
        builder: (_, current, __) => AdminChipRow(
          selectedIndex: choices.indexWhere((c) => c.$2 == current),
          children: [
            for (final (label, value) in choices)
              ChoiceChip(
                label: Text(label),
                selected: current == value,
                onSelected: (_) => _save(context, () => onPick(value)),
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
        ValueListenableBuilder<bool>(
          valueListenable: settings.loadFailed,
          builder: (_, failed, __) => failed
              ? Card(
                  child: ListTile(
                    leading: const Icon(Icons.warning_amber_rounded),
                    title: const Text('Saved settings could not be read'),
                    subtitle: const Text(
                      'Defaults are in use. Changing a setting below '
                      'saves it again.',
                    ),
                    trailing: TextButton(
                      onPressed: () => _save(context, settings.load),
                      child: const Text('Retry'),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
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
                    selectedIndex: AdminSettings.fontChoices
                        .indexWhere((c) => (scale - c.$2).abs() < 0.01),
                    children: [
                      for (final (label, value) in AdminSettings.fontChoices)
                        ChoiceChip(
                          label: Text(label),
                          selected: (scale - value).abs() < 0.01,
                          onSelected: (_) =>
                            _save(context, () => settings.setFontScale(value)),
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
                    selectedIndex: const [
                      ThemeMode.system,
                      ThemeMode.light,
                      ThemeMode.dark
                    ].indexOf(AppThemeController.instance.mode),
                    children: [
                      for (final (label, mode) in const [
                        ('System', ThemeMode.system),
                        ('Light', ThemeMode.light),
                        ('Dark', ThemeMode.dark),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: AppThemeController.instance.mode == mode,
                          onSelected: (_) => _save(
                              context,
                              () => AppThemeController.instance
                                  .setMode(mode)),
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
                    onChanged: (v) =>
                        _save(context, () => settings.setCompact(v)),
                  ),
                ),
                const SizedBox(height: 6),
                _label('Detector default filter'),
                const SizedBox(height: 6),
                _choiceRow(
                  context,
                  settings.detectorFilter,
                  AdminSettings.detectorChoices,
                  settings.setDetectorFilter,
                ),
                const SizedBox(height: 12),
                _label('Copy format'),
                const SizedBox(height: 6),
                _choiceRow(
                  context,
                  settings.copyFormat,
                  AdminSettings.copyChoices,
                  settings.setCopyFormat,
                ),
                const SizedBox(height: 12),
                _label('Kickoff time zone'),
                const Text(
                  'Applies to Edit Live, match cards, activity and '
                  'reports. Editing forms and TV guide stay in MMT.',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 6),
                _choiceRow(
                  context,
                  settings.timeZone,
                  AdminSettings.zoneChoices,
                  settings.setTimeZone,
                ),
                const SizedBox(height: 12),
                FutureBuilder<String>(
                  future: _version,
                  builder: (_, snapshot) {
                    final style = TextStyle(
                      color:
                          Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    );
                    if (snapshot.hasError) {
                      // A-26: never leave "Version …" forever.
                      return Row(children: [
                        Text('Version unavailable', style: style),
                        TextButton(
                          onPressed: () =>
                              setState(() => _version = _loadVersion()),
                          child: const Text('Retry'),
                        ),
                      ]);
                    }
                    return Text(snapshot.data ?? 'Version …', style: style);
                  },
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _confirmReset(context),
                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                      label: const Text('Reset'),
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
