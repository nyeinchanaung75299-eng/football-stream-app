import 'package:flutter/material.dart';

import 'theme_controller.dart';

/// Shared theme picker (was diverged per app). Labels default to the
/// Admin English strings; the Viewer passes its localised strings and
/// [asListTile] for its settings sheet. Tooltip shows the current mode
/// only when [tooltipPrefix] is given (Viewer behaviour); Admin keeps
/// the plain 'Theme' tooltip.
class ThemeModeButton extends StatelessWidget {
  const ThemeModeButton({
    super.key,
    this.asListTile = false,
    this.systemLabel = 'System',
    this.lightLabel = 'Light',
    this.darkLabel = 'Dark',
    this.appearanceLabel = 'Appearance',
    this.tooltipPrefix,
  });

  final bool asListTile;
  final String systemLabel;
  final String lightLabel;
  final String darkLabel;
  final String appearanceLabel;

  /// When non-null, tooltip is '<prefix> · <current mode label>'.
  final String? tooltipPrefix;

  @override
  Widget build(BuildContext context) {
    final controller = AppThemeController.instance;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final icon = switch (controller.mode) {
          ThemeMode.light => Icons.light_mode_rounded,
          ThemeMode.dark => Icons.dark_mode_rounded,
          ThemeMode.system => Icons.brightness_auto_rounded,
        };
        final current = switch (controller.mode) {
          ThemeMode.system => systemLabel,
          ThemeMode.light => lightLabel,
          ThemeMode.dark => darkLabel,
        };
        return PopupMenuButton<ThemeMode>(
          tooltip: tooltipPrefix == null
              ? 'Theme'
              : '$tooltipPrefix · $current',
          icon: asListTile ? null : Icon(icon),
          onSelected: controller.setMode,
          itemBuilder: (_) => [
            _item(
              ThemeMode.system,
              Icons.brightness_auto_rounded,
              systemLabel,
              controller.mode,
            ),
            _item(
              ThemeMode.light,
              Icons.light_mode_rounded,
              lightLabel,
              controller.mode,
            ),
            _item(
              ThemeMode.dark,
              Icons.dark_mode_rounded,
              darkLabel,
              controller.mode,
            ),
          ],
          child: asListTile
              ? ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.palette_outlined),
                  title: Text(
                    appearanceLabel,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(current),
                  trailing: Icon(icon),
                )
              : null,
        );
      },
    );
  }

  PopupMenuItem<ThemeMode> _item(
    ThemeMode value,
    IconData icon,
    String label,
    ThemeMode current,
  ) {
    return PopupMenuItem(
      value: value,
      child: Row(
        children: [
          Icon(icon, size: 20),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
          if (current == value) const Icon(Icons.check_rounded, size: 20),
        ],
      ),
    );
  }
}
