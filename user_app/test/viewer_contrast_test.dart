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
}
