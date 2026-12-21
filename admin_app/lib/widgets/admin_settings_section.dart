import 'package:flutter/material.dart';

import '../admin_settings.dart';
import '../theme_controller.dart';
import 'dashboard_action_card.dart';

/// Font size + theme pickers and health/backup shortcuts for Admin settings.
class AdminSettingsSection extends StatelessWidget {
  const AdminSettingsSection({
    super.key,
    required this.onSystemHealth,
    required this.onBackupRestore,
  });

  final VoidCallback onSystemHealth;
  final VoidCallback onBackupRestore;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Font size',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                ValueListenableBuilder<double>(
                  valueListenable: AdminSettings.instance.fontScale,
                  builder: (_, scale, __) => Wrap(
                    spacing: 8,
                    children: [
                      for (final (label, value) in AdminSettings.fontChoices)
                        ChoiceChip(
                          label: Text(label),
                          selected: (scale - value).abs() < 0.01,
                          onSelected: (_) =>
                              AdminSettings.instance.setFontScale(value),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                const Text('Theme',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                AnimatedBuilder(
                  animation: AppThemeController.instance,
                  builder: (_, __) => Wrap(
                    spacing: 8,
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
          onTap: onSystemHealth,
        ),
        const SizedBox(height: 8),
        DashboardActionCard(
          icon: Icons.backup_outlined,
          title: 'Backup & restore',
          subtitle: 'Export or restore Admin data',
          iconColor: primary,
          onTap: onBackupRestore,
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
