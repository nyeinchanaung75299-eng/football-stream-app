import 'package:flutter/material.dart';

import '../disabled_sources_bridge.dart';
import '../viewer_language.dart';
import '../viewer_navigation.dart';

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

typedef _NavItem = ({
  IconData icon,
  IconData selected,
  String label,
  String burmese,
  // Full name for screen readers when the visible label is abbreviated
  // to fit the single compact row (V29 owner decision: keep one row).
  String semantic,
  String semanticBurmese,
});

const _navItems = <_NavItem>[
  (icon: Icons.live_tv_outlined, selected: Icons.live_tv, label: 'Live', burmese: 'တိုက်ရိုက်', semantic: 'Live', semanticBurmese: 'တိုက်ရိုက်'),
  (icon: Icons.play_circle_outline, selected: Icons.play_circle, label: 'Live 2', burmese: 'Live 2', semantic: 'Live 2', semanticBurmese: 'Live 2'),
  (icon: Icons.sports_soccer_outlined, selected: Icons.sports_soccer, label: 'Soco', burmese: 'Soco', semantic: 'Soco', semanticBurmese: 'Soco'),
  (icon: Icons.sensors_outlined, selected: Icons.sensors, label: 'YYZB', burmese: 'YYZB', semantic: 'YYZB', semanticBurmese: 'YYZB'),
  (icon: Icons.tv_outlined, selected: Icons.tv, label: 'ColaTV', burmese: 'ColaTV', semantic: 'ColaTV', semanticBurmese: 'ColaTV'),
  (icon: Icons.language_outlined, selected: Icons.language, label: 'Fawa', burmese: 'Fawa', semantic: 'Fawa', semanticBurmese: 'Fawa'),
  (icon: Icons.tv_outlined, selected: Icons.tv, label: 'Channels', burmese: 'ချန်နယ်များ', semantic: 'Channels', semanticBurmese: 'ချန်နယ်များ'),
  (icon: Icons.video_library_outlined, selected: Icons.video_library, label: 'HL', burmese: 'HL', semantic: 'Highlights', semanticBurmese: 'အထူးအသားပေးများ'),
];

/// Localised destination names (full 'Highlights', not the compact 'HL'
/// visual label) for announcements/semantics.
List<String> viewerTabLabels(BuildContext context) => [
      for (final item in _navItems)
        viewerText(
          context,
          item.label == 'HL' ? 'Highlights' : item.label,
          item.burmese == 'HL' ? 'အနှစ်ချုပ်' : item.burmese,
        ),
    ];

/// All eight routes remain visible in one row at every supported width
/// (owner preference, 2026-12-19: the two-row Wrap took too much space;
/// re-confirmed as the V29 owner decision, 2026-12-21 — see
/// docs/AUDIT2_OWNER_DECISIONS.md). Accepted trade-off: tap width is
/// screenWidth/8 (<48dp below 384dp). Mitigations inside the row: short
/// labels, full semantic names (HL -> Highlights), and height that grows
/// with the system text scale instead of shrinking labels further.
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
    // V-36: kill-switched source tabs are hidden (Live always stays).
    return ValueListenableBuilder<Set<String>>(
      valueListenable: disabledSources,
      builder: (context, disabled, _) {
        final enabled = [
          for (var i = 0; i < _navItems.length; i++)
            if (i == 0 || !disabled.contains(viewerSourceTabs[i])) i,
        ];
        return _buildNav(context, colors, enabled);
      },
    );
  }

  Widget _buildNav(BuildContext context, ColorScheme colors,
      List<int> enabled) {
    // Grow with large text instead of clipping/shrinking labels (V29).
    final textScale = MediaQuery.textScalerOf(context).scale(11) / 11;
    final navHeight = (64 * textScale.clamp(1.0, 1.35)).toDouble();
    return Material(
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: navHeight,
          child: Row(
            children: List.generate(enabled.length, (position) {
              final index = enabled[position];
              final item = _navItems[index];
              final selected = selectedIndex == index;
              final color =
                  selected ? colors.primary : colors.onSurfaceVariant;
              final label = viewerText(context, item.label, item.burmese);
              final semanticLabel =
                  viewerText(context, item.semantic, item.semanticBurmese);
              void select() => onSelected(index);
              return Expanded(
                key: ValueKey('premium-nav-$index'),
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: semanticLabel,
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
    return ValueListenableBuilder<Set<String>>(
      valueListenable: disabledSources,
      builder: (context, disabled, _) {
        final enabled = [
          for (var i = 0; i < _navItems.length; i++)
            if (i == 0 || !disabled.contains(viewerSourceTabs[i])) i,
        ];
        final selectedPosition = enabled.indexOf(selectedIndex);
        return NavigationRail(
          selectedIndex: selectedPosition < 0 ? 0 : selectedPosition,
          onDestinationSelected: (position) =>
              onSelected(enabled[position]),
          labelType: NavigationRailLabelType.all,
          destinations: [
            for (final i in enabled)
          NavigationRailDestination(
            icon: Icon(_navItems[i].icon),
            selectedIcon: Icon(_navItems[i].selected),
            label: Semantics(
              label: viewerText(context, _navItems[i].semantic,
                  _navItems[i].semanticBurmese),
              child: Text(viewerText(
                  context, _navItems[i].label, _navItems[i].burmese)),
            ),
          ),
          ],
        );
      },
    );
  }
}
