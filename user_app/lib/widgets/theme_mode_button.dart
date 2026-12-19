import 'package:flutter/material.dart';
import '../theme_controller.dart';
import '../viewer_language.dart';

class ThemeModeButton extends StatelessWidget {
  const ThemeModeButton({super.key, this.asListTile = false});

  final bool asListTile;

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
          ThemeMode.system => viewerText(context, 'System', 'စနစ်'),
          ThemeMode.light => viewerText(context, 'Light', 'အလင်း'),
          ThemeMode.dark => viewerText(context, 'Dark', 'အမှောင်'),
        };

        return PopupMenuButton<ThemeMode>(
          tooltip: viewerText(context, 'Theme · $current', 'အသွင်အပြင် · $current'),
          icon: asListTile ? null : Icon(icon),
          child: asListTile ? ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.palette_outlined),
            title: Text(viewerText(context, 'Appearance', 'အသွင်အပြင်'), style: const TextStyle(fontWeight: FontWeight.w800)),
            subtitle: Text(current),
            trailing: Icon(icon),
          ) : null,
          onSelected: controller.setMode,
          itemBuilder: (_) => [
            _item(
              ThemeMode.system,
              Icons.brightness_auto_rounded,
              viewerText(context, 'System', 'စနစ်'),
              controller.mode,
            ),
            _item(
              ThemeMode.light,
              Icons.light_mode_rounded,
              viewerText(context, 'Light', 'အလင်း'),
              controller.mode,
            ),
            _item(
              ThemeMode.dark,
              Icons.dark_mode_rounded,
              viewerText(context, 'Dark', 'အမှောင်'),
              controller.mode,
            ),
          ],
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
