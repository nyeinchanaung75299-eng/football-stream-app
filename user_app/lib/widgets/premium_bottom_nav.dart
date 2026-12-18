import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../viewer_language.dart';

/// Keep every route directly available without shrinking labels or tap targets.
class PremiumBottomNav extends StatelessWidget {
  const PremiumBottomNav({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;

  // Viewer-3: spell out abbreviations; Burmese labels where the source
  // name itself is not a proper noun.
  static const _items =
      <({IconData icon, IconData selected, String label, String burmese})>[
    (icon: Icons.live_tv_outlined, selected: Icons.live_tv, label: 'Live', burmese: 'တိုက်ရိုက်'),
    (icon: Icons.play_circle_outline, selected: Icons.play_circle, label: 'Live 2', burmese: 'Live 2'),
    (icon: Icons.sports_soccer_outlined, selected: Icons.sports_soccer, label: 'Soco', burmese: 'Soco'),
    (icon: Icons.sensors_outlined, selected: Icons.sensors, label: 'YYZB', burmese: 'YYZB'),
    (icon: Icons.tv_outlined, selected: Icons.tv, label: 'ColaTV', burmese: 'ColaTV'),
    (icon: Icons.language_outlined, selected: Icons.language, label: 'Fawa', burmese: 'Fawa'),
    (icon: Icons.tv_outlined, selected: Icons.tv, label: 'Channels', burmese: 'ချန်နယ်များ'),
    (icon: Icons.video_library_outlined, selected: Icons.video_library, label: 'Highlights', burmese: 'အနှစ်ချုပ်'),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const labelStyle = TextStyle(
      fontSize: 11,
      height: 1.35,
      fontWeight: FontWeight.w800,
    );
    final measuredStyle = DefaultTextStyle.of(context).style.merge(labelStyle);
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    String labelOf(({IconData icon, IconData selected, String label, String burmese}) item) =>
        viewerText(context, item.label, item.burmese);
    var minimumWidth = 48.0;
    for (final item in _items) {
      painter.text = TextSpan(text: labelOf(item), style: measuredStyle);
      painter.layout();
      minimumWidth = math.max(minimumWidth, painter.width.ceilToDouble() + 12);
    }
    painter.dispose();
    return Material(
      color: colors.surface,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final fitting = math.max(1, (constraints.maxWidth / minimumWidth).floor());
            final rows = (_items.length / fitting).ceil();
            final columns = (_items.length / rows).ceil();
            final width = (constraints.maxWidth / columns).floorToDouble();
            return Wrap(
              alignment: WrapAlignment.center,
              children: List.generate(_items.length, (index) {
                final item = _items[index];
                final selected = selectedIndex == index;
                final color = selected ? colors.primary : colors.onSurfaceVariant;
                void select() => onSelected(index);
                return SizedBox(
                  key: ValueKey('premium-nav-$index'),
                  width: width,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Semantics(
                      button: true,
                      selected: selected,
                      label: labelOf(item),
                      onTap: select,
                      excludeSemantics: true,
                      child: InkWell(
                        onTap: select,
                        borderRadius: BorderRadius.circular(12),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
                          decoration: BoxDecoration(
                            color: selected
                                ? colors.primary.withValues(alpha: .13)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(selected ? item.selected : item.icon, size: 21, color: color),
                              const SizedBox(height: 4),
                              Text(
                                labelOf(item),
                                textAlign: TextAlign.center,
                                style: labelStyle.copyWith(
                                  color: color,
                                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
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
            );
          },
        ),
          ),
        ),
      ),
    );
  }
}
