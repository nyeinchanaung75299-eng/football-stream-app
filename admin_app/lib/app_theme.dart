import 'package:flutter/material.dart';

class AppTheme {
  // Noticeably larger fonts (user report 2026-12-21, Admin 2.5.57 still
  // looked small): +15% floor on every text style, including explicit
  // fontSize values, capped so compact layouts do not overflow.
  static const minTextScale = 1.15;
  static const maxTextScale = 1.45;
  static const _green = Color(0xFF16A34A);

  static ThemeData light() {
    final scheme = ColorScheme.fromSeed(
      seedColor: _green,
      brightness: Brightness.light,
      surface: const Color(0xFFFFFFFF),
    );

    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFFF4F7F5),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: _green,
      brightness: Brightness.dark,
      surface: const Color(0xFF111815),
    );

    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFF09110E),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Color(0xFF111A16),
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData _base(ColorScheme scheme) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      // No bundled Roboto: use platform font (A-60).
      // Myanmar glyphs fall back with roomier line height (Admin-33).
      fontFamilyFallback: const ['Noto Sans Myanmar', 'Padauk', 'sans-serif'],
      visualDensity: VisualDensity.compact,
      textTheme: const TextTheme(
        headlineSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 26, height: 1.25),
        titleLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 22, height: 1.3),
        bodyLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 17.5, height: 1.35),
        bodyMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 16, height: 1.35),
        bodySmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 14, height: 1.3),
        titleMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 18, fontWeight: FontWeight.w700),
        titleSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 16, fontWeight: FontWeight.w700),
        labelLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 16, fontWeight: FontWeight.w800),
        labelMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 14, fontWeight: FontWeight.w700),
        labelSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 86,
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(
            color: scheme.onSurface,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            height: 1.15,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        selectedLabelTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 14,
          fontWeight: FontWeight.w800,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: .55),
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: .5),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        hintStyle: TextStyle(
          color: scheme.onSurfaceVariant.withValues(alpha: .92),
        ),
        prefixIconColor: scheme.onSurfaceVariant,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .7),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          textStyle: const TextStyle(
            fontWeight: FontWeight.w800,
            letterSpacing: .2,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
        // Visible outline so unselected chips read in both themes (Admin-34).
        side: BorderSide(color: scheme.outlineVariant),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
    );
  }
}
