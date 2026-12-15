import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

class AppColors {
  AppColors._();

  // ── Brand & semantic accents — identical in both themes ──────────────────
  static const Color primary        = Color(0xFF2AAFAA);
  static const Color primaryDark    = Color(0xFF1E8A86);
  static const Color primaryLight   = Color(0xFF4ECDC9);
  static const Color gradientStart  = Color(0xFF2AAFAA);
  static const Color gradientEnd    = Color(0xFF1A7A77);
  static const Color riskLow        = Color(0xFF2E9E3F); // deeper green
  static const Color riskModerate   = Color(0xFFB8860B); // golden amber — distinct from riskHigh's orange
  static const Color riskHigh       = Color(0xFFE85A2A); // deeper orange
  static const Color riskCritical   = Color(0xFFD32F2F); // deeper red
  static const Color progressFill   = Color(0xFF2AAFAA);
  static const Color inputFocus     = Color(0xFF2AAFAA);
  static const Color warningAmber   = Color(0xFFE0900A);
  static const Color navActive      = Color(0xFF2AAFAA);
  static const Color splashAccent   = Color(0xFF2AAFAA);
  static const Color periodRed      = Color(0xFFFF6B6B);
  static const Color ovulationBlue  = Color(0xFF4A90D9);
  static const Color fertileBlue    = Color(0xFFADD8F7);
  static const Color predictedPink  = Color(0xFFFFB3C1);

  // ── Theme-aware palette ───────────────────────────────────────────────────
  // These are NOT const so they can be swapped at runtime. Light values are
  // the defaults; AppColors.setDarkMode(true) swaps in the dark palette —
  // a deep desaturated teal (not pure black) that stays in the app's family.
  static final ValueNotifier<bool> darkModeNotifier = ValueNotifier(false);
  static bool get isDark => darkModeNotifier.value;

  // Surfaces
  static Color background   = const Color(0xFFF0F4F5);
  static Color surfaceWhite = const Color(0xFFFFFFFF);
  static Color surfaceLight = const Color(0xFFF8FAFB);
  static Color checkinBg    = const Color(0xFFE8F5F5);

  // Text — BOLDER values for light mode; softened-but-legible on dark.
  static Color textDark   = const Color(0xFF0B1717); // near-black
  static Color textMedium = const Color(0xFF2C4444); // darker slate
  static Color textLight  = const Color(0xFF5E7A7A); // still legible
  static Color textHint   = const Color(0xFFAEC8C8);
  static Color brandLabel = const Color(0xFF1E8A86);

  // Lines & fills
  static Color progressBg  = const Color(0xFFE0EEEE);
  static Color cardBorder  = const Color(0xFFE8F0F0);
  static Color inputBorder = const Color(0xFFD8E8E8);
  static Color divider     = const Color(0xFFECF3F3);
  static Color warningLight = const Color(0xFFFFF8ED);
  static Color iconBg      = const Color(0xFFE0F5F5);
  static Color navInactive = const Color(0xFF5E7A7A);

  static const _darkBackground   = Color(0xFF0E1C1C);
  static const _darkSurfaceWhite = Color(0xFF1B2B2B);
  static const _darkSurfaceLight = Color(0xFF24393A);
  static const _darkCheckinBg    = Color(0xFF14302E);
  static const _darkTextDark     = Color(0xFFEAF6F6);
  static const _darkTextMedium   = Color(0xFFB9D2D2);
  static const _darkTextLight    = Color(0xFF8FB3B3);
  static const _darkTextHint     = Color(0xFF6D9090);
  static const _darkBrandLabel   = Color(0xFF5ECDC9);
  static const _darkProgressBg   = Color(0xFF2B4646);
  static const _darkCardBorder   = Color(0xFF2E4A4A);
  static const _darkInputBorder  = Color(0xFF3B5757);
  static const _darkDivider      = Color(0xFF26403F);
  static const _darkWarningLight = Color(0xFF3A2F14);
  static const _darkIconBg       = Color(0xFF1F3B39);
  static const _darkNavInactive  = Color(0xFF8FB3B3);

  /// Swaps the whole themeable palette and notifies listeners (MaterialApp
  /// rebuilds, every screen re-reads the new colors on next build).
  static void setDarkMode(bool dark) {
    darkModeNotifier.value = dark;
    if (dark) {
      background   = _darkBackground;
      surfaceWhite = _darkSurfaceWhite;
      surfaceLight = _darkSurfaceLight;
      checkinBg    = _darkCheckinBg;
      textDark     = _darkTextDark;
      textMedium   = _darkTextMedium;
      textLight    = _darkTextLight;
      textHint     = _darkTextHint;
      brandLabel   = _darkBrandLabel;
      progressBg   = _darkProgressBg;
      cardBorder   = _darkCardBorder;
      inputBorder  = _darkInputBorder;
      divider      = _darkDivider;
      warningLight = _darkWarningLight;
      iconBg       = _darkIconBg;
      navInactive  = _darkNavInactive;
    } else {
      background   = const Color(0xFFF0F4F5);
      surfaceWhite = const Color(0xFFFFFFFF);
      surfaceLight = const Color(0xFFF8FAFB);
      checkinBg    = const Color(0xFFE8F5F5);
      textDark     = const Color(0xFF0B1717);
      textMedium   = const Color(0xFF2C4444);
      textLight    = const Color(0xFF5E7A7A);
      textHint     = const Color(0xFFAEC8C8);
      brandLabel   = const Color(0xFF1E8A86);
      progressBg   = const Color(0xFFE0EEEE);
      cardBorder   = const Color(0xFFE8F0F0);
      inputBorder  = const Color(0xFFD8E8E8);
      divider      = const Color(0xFFECF3F3);
      warningLight = const Color(0xFFFFF8ED);
      iconBg       = const Color(0xFFE0F5F5);
      navInactive  = const Color(0xFF5E7A7A);
    }
  }

  static var scaffoldBg;
}
