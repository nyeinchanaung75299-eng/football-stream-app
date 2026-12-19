import 'package:flutter/material.dart';

import '../viewer_language.dart';

/// Viewer-18: set by the tab shell when it renders a NavigationRail on
/// wide layouts, so pages hide their bottom nav only in that case (a
/// standalone pushed page on a wide screen keeps its bottom nav).
class ViewerRailScope extends InheritedWidget {
  const ViewerRailScope({super.key, required super.child});
  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ViewerRailScope>() != null;
  @override
  bool updateShouldNotify(ViewerRailScope oldWidget) => false;
}

typedef _NavItem = ({IconData icon, IconData selected, String label, String burmese});

const _navItems = <_NavItem>[
  (icon: Icons.live_tv_outlined, selected: Icons.live_tv, label: 'Live', burmese: 'တိုက်ရိုက်'),
  (icon: Icons.play_circle_outline, selected: Icons.play_circle, label: 'Live 2', burmese: 'Live 2'),
  (icon: Icons.sports_soccer_outlined, selected: Icons.sports_soccer, label: 'Soco', burmese: 'Soco'),
  (icon: Icons.sensors_outlined, selected: Icons.sensors, label: 'YYZB', burmese: 'YYZB'),
  (icon: Icons.tv_outlined, selected: Icons.tv, label: 'ColaTV', burmese: 'ColaTV'),
  (icon: Icons.language_outlined, selected: Icons.language, label: 'Fawa', burmese: 'Fawa'),
  (icon: Icons.tv_outlined, selected: Icons.tv, label: 'Channels', burmese: 'ချန်နယ်များ'),
  (icon: Icons.video_library_outlined, selected: Icons.video_library, label: 'Highlights', burmese: 'အနှစ်ချုပ်'),
];

/// All eight routes remain visible in one row at every supported width
/// (owner preference, 2026-12-19: the two-row Wrap took too much space).
class PremiumBottomNav extends StatelessWidget {
  const PremiumBottomNav({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    // Viewer-18: the shell's NavigationRail replaces this on wide layouts.
    if (ViewerRailScope.of(context) &&
        MediaQuery.sizeOf(context).width >= 900) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 64,
          child: Row(
            children: List.generate(_navItems.length, (index) {
              final item = _navItems[index];
              final selected = selectedIndex == index;
              final color =
                  selected ? colors.primary : colors.onSurfaceVariant;
              final label = viewerText(context, item.label, item.burmese);
              void select() => onSelected(index);
              return Expanded(
                key: ValueKey('premium-nav-$index'),
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: label,
                  onTap: select,
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: select,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 1, vertical: 4),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        decoration: BoxDecoration(
                          color: selected
                              ? colors.primary.withValues(alpha: .13)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(selected ? item.selected : item.icon,
                                size: 21, color: color),
                            const SizedBox(height: 4),
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 2),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.35,
                                    color: color,
                                    fontWeight: selected
                                        ? FontWeight.w800
                                        : FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}


/// Viewer-18: wide-layout navigation rail (same destinations/labels as the
/// bottom nav). Labels always shown; destinations keep >=48dp targets via
/// NavigationRail defaults.
class PremiumNavigationRail extends StatelessWidget {
  const PremiumNavigationRail({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
  });
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return NavigationRail(
      selectedIndex: selectedIndex,
      onDestinationSelected: onSelected,
      labelType: NavigationRailLabelType.all,
      destinations: [
        for (var i = 0; i < _navItems.length; i++)
          NavigationRailDestination(
            icon: Icon(_navItems[i].icon),
            selectedIcon: Icon(_navItems[i].selected),
            label: Text(viewerText(
                context, _navItems[i].label, _navItems[i].burmese)),
          ),
      ],
    );
  }
}
