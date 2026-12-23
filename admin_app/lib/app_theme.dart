import 'package:flutter/material.dart';

/// Admin theme in the Viewer palette (premium deep-green design):
/// seed #22D67B, light primary #075A31 / secondary #27C77D on a soft
/// green-white surface, dark primary #35E58D / secondary #19BFA2 on
/// near-black green. Contrast: primary text/icons are 8.3:1 (light)
/// and 11.1:1 (dark) on card surfaces; filled-button labels are
/// 8.4:1 / 10.3:1. Layout stays compact unless the user turns the
/// Compact setting off (see AdminSettings.compact).
class AppTheme {
  // Middle ground (user 2026-12-21: 2.5.57 too small, 2.5.58 too big):
  // +5% floor; user font-size setting multiplies on top (AdminSettings).
  static const minTextScale = 1.05;
  static const maxTextScale = 1.35;
  static const _seed = Color(0xFF22D67B); // Viewer seed

  /// Icon accents that stay readable on card surfaces in both themes
  /// (the bright Viewer secondary alone is only 2.2:1 on white).
  static Color accentTeal(Brightness brightness) =>
      brightness == Brightness.dark
          ? const Color(0xFF19BFA2)
          : const Color(0xFF0D9488);
  static Color accentLime(Brightness brightness) =>
      brightness == Brightness.dark
          ? const Color(0xFFA3E635)
          : const Color(0xFF4D7C0F);
  static Color accentGold(Brightness brightness) =>
      brightness == Brightness.dark
          ? const Color(0xFFFBBF24)
          : const Color(0xFFB45309);

  static ThemeData light({bool compact = true}) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.light,
      surface: const Color(0xFFF9FBFA),
    ).copyWith(
      primary: const Color(0xFF075A31),
      onPrimary: Colors.white,
      secondary: const Color(0xFF27C77D),
      onSecondary: const Color(0xFF04331B),
      surfaceContainerHighest: const Color(0xFFE7F0EB),
      outlineVariant: const Color(0xFFC9D8CF),
    );

    return _base(scheme, compact: compact).copyWith(
      scaffoldBackgroundColor: const Color(0xFFF3F7F5),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: const Color(0xFFFDFEFD),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .55),
          ),
        ),
      ),
    );
  }

  static ThemeData dark({bool compact = true}) {
    final scheme = ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.dark,
      surface: const Color(0xFF0A1210),
    ).copyWith(
      primary: const Color(0xFF35E58D),
      onPrimary: const Color(0xFF032117),
      secondary: const Color(0xFF19BFA2),
      onSecondary: const Color(0xFF032117),
      surfaceContainerHighest: const Color(0xFF17231F),
      outlineVariant: const Color(0xFF2A3A34),
    );

    return _base(scheme, compact: compact).copyWith(
      scaffoldBackgroundColor: const Color(0xFF050B09),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: const Color(0xFF0D1713),
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: .7),
          ),
        ),
      ),
    );
  }

  static ThemeData _base(ColorScheme scheme, {required bool compact}) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      // No bundled Roboto: use platform font (A-60).
      // Myanmar glyphs fall back with roomier line height (Admin-33).
      fontFamilyFallback: const ['Noto Sans Myanmar', 'Padauk', 'sans-serif'],
      visualDensity:
          compact ? VisualDensity.compact : VisualDensity.standard,
      textTheme: const TextTheme(
        headlineSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 24, height: 1.25),
        titleLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 20, height: 1.3),
        bodyLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 16.5, height: 1.35),
        bodyMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 15, height: 1.35),
        bodySmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 13.5, height: 1.3),
        titleMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 17, fontWeight: FontWeight.w700),
        titleSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 15, fontWeight: FontWeight.w700),
        labelLarge: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 15, fontWeight: FontWeight.w800),
        labelMedium: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 13.5, fontWeight: FontWeight.w700),
        labelSmall: TextStyle(fontFamilyFallback: ['Noto Sans Myanmar', 'Padauk', 'sans-serif'], fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        // Single-row bottom nav, small labels, premium green indicator.
        height: compact ? 60 : 68,
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primaryContainer.withValues(alpha: .8),
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: 22,
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            height: 1.15,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surface,
        indicatorColor: scheme.primaryContainer.withValues(alpha: .8),
        selectedIconTheme: IconThemeData(color: scheme.primary),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        selectedLabelTextStyle: TextStyle(
          color: scheme.primary,
          fontSize: 13,
          fontWeight: FontWeight.w800,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: scheme.onSurfaceVariant,
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: .45),
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withValues(alpha: .5),
        contentPadding: EdgeInsets.symmetric(
          horizontal: 14,
          vertical: compact ? 11 : 14,
        ),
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
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: Size(0, compact ? 46 : 50),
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
          foregroundColor: scheme.primary,
          minimumSize: Size(0, compact ? 46 : 50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: scheme.primary),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
        // Visible outline so unselected chips read in both themes (Admin-34);
        // selected chips use the Viewer-green container pair.
        side: BorderSide(color: scheme.outlineVariant),
        selectedColor: scheme.primaryContainer,
        checkmarkColor: scheme.onPrimaryContainer,
        labelStyle: TextStyle(
          color: scheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
        secondaryLabelStyle: TextStyle(
          color: scheme.onPrimaryContainer,
          fontWeight: FontWeight.w800,
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: scheme.primary,
        selectionColor: scheme.primary.withValues(alpha: .25),
        selectionHandleColor: scheme.primary,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: TextStyle(color: scheme.onInverseSurface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
    );
  }
}
