import 'package:flutter/material.dart';

class AppTheme {
  static Color liveStatusText(Brightness brightness) =>
      brightness == Brightness.dark ? Colors.redAccent : const Color(0xFF941B1B);

  static ThemeData? _light;
  static ThemeData? _dark;

  static ThemeData light() => _light ??= _buildLight();

  // Premium palette: deep ink-teal surfaces, emerald accent, restrained
  // gold secondary. Explicit schemes (not seed-derived) so every text
  // pair is AA-checked in viewer_contrast_test.dart.
  static ThemeData _buildLight() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: Color(0xFF0B6B45),
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: Color(0xFFD3F2E2),
      onPrimaryContainer: Color(0xFF063D27),
      secondary: Color(0xFF7A5A12),
      onSecondary: Color(0xFFFFFFFF),
      secondaryContainer: Color(0xFFF7E8C3),
      onSecondaryContainer: Color(0xFF3D2C05),
      tertiary: Color(0xFF0E6B5E),
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFFC9EFE7),
      onTertiaryContainer: Color(0xFF06332C),
      error: Color(0xFFB3261E),
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFF9DEDC),
      onErrorContainer: Color(0xFF410E0B),
      surface: Color(0xFFFBFCFB),
      onSurface: Color(0xFF14201B),
      onSurfaceVariant: Color(0xFF43544C),
      surfaceContainerLowest: Color(0xFFFFFFFF),
      surfaceContainerLow: Color(0xFFF4F8F6),
      surfaceContainer: Color(0xFFEFF4F1),
      surfaceContainerHigh: Color(0xFFEAF1ED),
      surfaceContainerHighest: Color(0xFFEDF3F0),
      outline: Color(0xFF6B7D74),
      outlineVariant: Color(0xFFC9D6CF),
      inverseSurface: Color(0xFF14201B),
      onInverseSurface: Color(0xFFE8F0EC),
      inversePrimary: Color(0xFF2EE59D),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFFF2F6F4),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Color(0xFFFFFFFF),
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData dark() => _dark ??= _buildDark();

  static ThemeData _buildDark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF2EE59D),
      onPrimary: Color(0xFF04241A),
      primaryContainer: Color(0xFF0B3D2A),
      onPrimaryContainer: Color(0xFFB9F4DA),
      secondary: Color(0xFFE8C476),
      onSecondary: Color(0xFF2A1E05),
      secondaryContainer: Color(0xFF3A2E12),
      onSecondaryContainer: Color(0xFFF5E3B8),
      tertiary: Color(0xFF4FD8C4),
      onTertiary: Color(0xFF03211C),
      tertiaryContainer: Color(0xFF0A3A33),
      onTertiaryContainer: Color(0xFFB5F2E7),
      error: Color(0xFFFF8A80),
      onError: Color(0xFF3D0A06),
      errorContainer: Color(0xFF5C1A14),
      onErrorContainer: Color(0xFFFFDAD4),
      surface: Color(0xFF0B1114),
      onSurface: Color(0xFFE8F0EC),
      onSurfaceVariant: Color(0xFFA9BDB4),
      surfaceContainerLowest: Color(0xFF06090B),
      surfaceContainerLow: Color(0xFF0E1518),
      surfaceContainer: Color(0xFF121B1F),
      surfaceContainerHigh: Color(0xFF182329),
      surfaceContainerHighest: Color(0xFF1F2C33),
      outline: Color(0xFF3A4A44),
      outlineVariant: Color(0xFF24322C),
      inverseSurface: Color(0xFFE8F0EC),
      onInverseSurface: Color(0xFF0B1114),
      inversePrimary: Color(0xFF0B6B45),
      shadow: Color(0xFF000000),
      scrim: Color(0xFF000000),
    );
    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFF06090B),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Color(0xFF0E1518),
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData _base(ColorScheme scheme) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      fontFamily: 'Roboto',
      // Viewer-3: Myanmar glyphs must not rely on inconsistent device
      // fallback or clip at tight line-heights.
      fontFamilyFallback: const ['Noto Sans Myanmar', 'Padauk', 'Roboto'],
      textTheme: const TextTheme(
        // Myanmar stacked glyphs need the extra leading; font sizes and
        // all compact control sizes are unchanged.
        bodyLarge: TextStyle(height: 1.45),
        bodyMedium: TextStyle(height: 1.45),
        bodySmall: TextStyle(height: 1.45),
        labelLarge: TextStyle(height: 1.35),
        labelMedium: TextStyle(height: 1.35),
        labelSmall: TextStyle(height: 1.35),
        titleLarge: TextStyle(height: 1.3),
        titleMedium: TextStyle(height: 1.35),
        titleSmall: TextStyle(height: 1.35),
      ),
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 21,
          fontWeight: FontWeight.w900,
          letterSpacing: -.35,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: .35),
        thickness: 1,
        space: 1,
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
        side: BorderSide.none,
        labelStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w900,
            letterSpacing: .1,
          ),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48), // V3-60: 48dp hit area
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        elevation: 8,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
    );
  }
}
