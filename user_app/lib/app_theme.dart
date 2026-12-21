import 'package:flutter/material.dart';

class AppTheme {
  static const _green = Color(0xFF22D67B);

  static Color liveStatusText(Brightness brightness) =>
      brightness == Brightness.dark ? Colors.redAccent : const Color(0xFF941B1B);

  static ThemeData? _light;
  static ThemeData? _dark;

  static ThemeData light() => _light ??= _buildLight();

  static ThemeData _buildLight() {
    final scheme = ColorScheme.fromSeed(
      seedColor: _green,
      brightness: Brightness.light,
      surface: const Color(0xFFF9FBFA),
    ).copyWith(
      primary: const Color(0xFF075A31),
      secondary: const Color(0xFF27C77D),
    );

    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFFF3F7F5),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Color(0xFFFDFEFD),
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData dark() => _dark ??= _buildDark();

  static ThemeData _buildDark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: _green,
      brightness: Brightness.dark,
      surface: const Color(0xFF0A1210),
    ).copyWith(
      primary: const Color(0xFF35E58D),
      secondary: const Color(0xFF19BFA2),
      surfaceContainerHighest: const Color(0xFF17231F),
      outlineVariant: const Color(0xFF2A3A34),
    );

    return _base(scheme).copyWith(
      scaffoldBackgroundColor: const Color(0xFF050B09),
      cardTheme: const CardThemeData(
        elevation: 0,
        margin: EdgeInsets.zero,
        color: Color(0xFF0D1713),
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
        bodyLarge: TextStyle(height: 1.4),
        bodyMedium: TextStyle(height: 1.4),
        bodySmall: TextStyle(height: 1.4),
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
