import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Charcoal/orange tokens from DHIRA_BLUEPRINT/design/DESIGN_SYSTEM.md.
abstract final class AppColors {
  static const canvas = Color(0xFF111111);
  static const surface = Color(0xFF1C1C1C);
  static const elevated = Color(0xFF282828);
  static const border = Color(0xFF3B3B3B);
  static const text = Color(0xFFF4F4F4);
  static const muted = Color(0xFFB2B2B2);
  static const quiet = Color(0xFF858585);
  static const accent = Color(0xFFFF873F);
  static const danger = Color(0xFFE9A0A0);
  static const success = Color(0xFF9BD8B2);

  // Light counterparts retain the orange accent and AA body contrast.
  static const lightCanvas = Color(0xFFF7F6F4);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightElevated = Color(0xFFF0EEEB);
  static const lightBorder = Color(0xFFD8D4CF);
  static const lightText = Color(0xFF1C1B1A);
}

abstract final class AppTheme {
  static const spacing = 16.0;
  static const radius = 20.0;

  static ThemeData get dark => _base(Brightness.dark, AppColors.canvas, AppColors.surface,
      AppColors.elevated, AppColors.border, AppColors.text);

  static ThemeData get light => _base(Brightness.light, AppColors.lightCanvas, AppColors.lightSurface,
      AppColors.lightElevated, AppColors.lightBorder, AppColors.lightText);

  static ThemeData _base(
    Brightness brightness,
    Color canvas,
    Color surface,
    Color elevated,
    Color border,
    Color text,
  ) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: AppColors.accent,
      onPrimary: canvas,
      secondary: AppColors.accent.withOpacity(0.18),
      onSecondary: text,
      tertiary: AppColors.success,
      onTertiary: canvas,
      error: brightness == Brightness.dark ? AppColors.danger : const Color(0xFF9B2C2C),
      onError: brightness == Brightness.dark ? canvas : Colors.white,
      surface: surface,
      onSurface: text,
      onSurfaceVariant: brightness == Brightness.dark ? AppColors.muted : const Color(0xFF57534E),
      outline: border,
      outlineVariant: border.withOpacity(0.5),
      shadow: Colors.black26,
      scrim: Colors.black54,
      inverseSurface: text,
      onInverseSurface: surface,
      inversePrimary: AppColors.accent,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: canvas,
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      visualDensity: VisualDensity.adaptivePlatformDensity,
      textTheme: brightness == Brightness.dark
          ? Typography.material2021(colorScheme: scheme).white
          : Typography.material2021(colorScheme: scheme).black,
      appBarTheme: AppBarTheme(
        backgroundColor: canvas,
        foregroundColor: text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: text),
      ),
      cardTheme: CardThemeData(
        color: surface,
        margin: EdgeInsets.zero,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: border),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: elevated,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        hintStyle: TextStyle(color: brightness == Brightness.dark ? AppColors.quiet : const Color(0xFF78716C)),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: AppColors.accent, width: 2),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.accent,
          foregroundColor: canvas,
          minimumSize: const Size(64, 44),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: text,
          side: BorderSide(color: border),
          minimumSize: const Size(64, 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: border),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(64, 40),
          tapTargetSize: MaterialTapTargetSize.padded,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: surface,
        indicatorColor: AppColors.accent.withOpacity(0.20),
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
              fontSize: 12,
              color: states.contains(WidgetState.selected)
                  ? AppColors.accent
                  : (brightness == Brightness.dark ? AppColors.muted : const Color(0xFF57534E)),
            )),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: canvas,
        selectedIconTheme: const IconThemeData(color: AppColors.accent),
        selectedLabelTextStyle: const TextStyle(color: AppColors.accent, fontSize: 12),
        unselectedLabelTextStyle: TextStyle(
          color: brightness == Brightness.dark ? AppColors.muted : const Color(0xFF57534E),
          fontSize: 12,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: elevated,
        side: BorderSide(color: border),
        labelStyle: TextStyle(color: text, fontSize: 12),
        secondaryLabelStyle: TextStyle(color: text),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: elevated,
        contentTextStyle: TextStyle(color: text),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      dividerTheme: DividerThemeData(color: border, space: 1),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: AppColors.accent),
      tooltipTheme: TooltipThemeData(decoration: BoxDecoration(
        color: elevated,
        borderRadius: BorderRadius.circular(8),
      )),
    );
  }
}
