import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/app_theme.dart';

double ratio(Color foreground, Color background) {
  final a = foreground.computeLuminance();
  final b = background.computeLuminance();
  return (math.max(a, b) + .05) / (math.min(a, b) + .05);
}

void main() {
  test('light Viewer selected navigation and status text meets 4.5:1', () {
    final colors = AppTheme.light().colorScheme;
    final live = AppTheme.liveStatusText(Brightness.light);
    for (final background in [colors.surface, colors.surfaceContainerHighest]) {
      for (final opacity in [.08, .11, .13]) {
        final tint = Color.alphaBlend(colors.primary.withValues(alpha: opacity), background);
        expect(ratio(colors.primary, tint), greaterThanOrEqualTo(4.5));
      }
      final liveTint = Color.alphaBlend(live.withValues(alpha: .11), background);
      expect(ratio(live, liveTint), greaterThanOrEqualTo(4.5));
    }
  });

  test('premium dark and light text pairs meet AA 4.5:1', () {
    for (final theme in [AppTheme.dark(), AppTheme.light()]) {
      final c = theme.colorScheme;
      final pairs = <(Color, Color)>[
        (c.onSurface, c.surface),
        (c.onSurface, c.surfaceContainerHighest),
        (c.onSurfaceVariant, c.surface),
        (c.onSurfaceVariant, c.surfaceContainerHighest),
        (c.primary, c.surface),
        (c.onPrimary, c.primary),
        (c.onPrimaryContainer, c.primaryContainer),
        (c.secondary, c.surface),
        (c.onSecondary, c.secondary),
        (c.onSecondaryContainer, c.secondaryContainer),
        (c.tertiary, c.surface),
        (c.onTertiary, c.tertiary),
        (c.error, c.surface),
        (c.onError, c.error),
        (c.onErrorContainer, c.errorContainer),
        (c.onInverseSurface, c.inverseSurface),
      ];
      for (final (fg, bg) in pairs) {
        expect(ratio(fg, bg), greaterThanOrEqualTo(4.5),
            reason: '$fg on $bg in ${c.brightness}');
      }
    }
  });

  test('premium dark surfaces layer from near-black upward', () {
    final theme = AppTheme.dark();
    final c = theme.colorScheme;
    expect(theme.scaffoldBackgroundColor.computeLuminance(),
        lessThan(c.surface.computeLuminance()));
    expect(c.surface.computeLuminance(),
        lessThan(c.surfaceContainerHighest.computeLuminance()));
    // Myanmar body text keeps generous leading; sizes unchanged.
    expect(theme.textTheme.bodyMedium?.height, greaterThanOrEqualTo(1.45));
    expect(AppTheme.light().textTheme.bodyMedium?.height,
        greaterThanOrEqualTo(1.45));
  });
}
