import 'package:flutter/material.dart';

class AppColors {
  AppColors._();

  static const Color primary        = Color(0xFF2AAFAA);
  static const Color primaryDark    = Color(0xFF1E8A86);
  static const Color primaryLight   = Color(0xFF4ECDC9);
  static const Color gradientStart  = Color(0xFF2AAFAA);
  static const Color gradientEnd    = Color(0xFF1A7A77);
  static const Color background     = Color(0xFFF0F4F5);
  static const Color surfaceWhite   = Color(0xFFFFFFFF);
  static const Color surfaceLight   = Color(0xFFF8FAFB);
  static const Color checkinBg      = Color(0xFFE8F5F5);

  // ── BOLDER TEXT COLORS ──────────────────────────────────────────────────
  // Previous values (1A2B2B / 4A6060 / 8AACAC) read as faint, especially at
  // small sizes on subtitles/labels throughout the app. These are darker /
  // higher-contrast while staying in the same teal-grey family.
  static const Color textDark       = Color(0xFF0B1717); // near-black
  static const Color textMedium     = Color(0xFF2C4444); // darker slate
  static const Color textLight      = Color(0xFF5E7A7A); // still legible
  static const Color textHint       = Color(0xFFAEC8C8);

  static const Color brandLabel     = Color(0xFF1E8A86);
  static const Color riskLow        = Color(0xFF2E9E3F); // deeper green
  static const Color riskModerate   = Color(0xFFB8860B); // golden amber — distinct from riskHigh's orange
  static const Color riskHigh       = Color(0xFFE85A2A); // deeper orange
  static const Color riskCritical   = Color(0xFFD32F2F); // deeper red
  static const Color progressFill   = Color(0xFF2AAFAA);
  static const Color progressBg     = Color(0xFFE0EEEE);
  static const Color cardBorder     = Color(0xFFE8F0F0);
  static const Color inputBorder    = Color(0xFFD8E8E8);
  static const Color inputFocus     = Color(0xFF2AAFAA);
  static const Color warningAmber   = Color(0xFFE0900A);
  static const Color warningLight   = Color(0xFFFFF8ED);
  static const Color navActive      = Color(0xFF2AAFAA);
  static const Color navInactive    = Color(0xFF5E7A7A);
  static const Color iconBg         = Color(0xFFE0F5F5);
  static const Color splashAccent   = Color(0xFF2AAFAA);
  static const Color divider        = Color(0xFFECF3F3);
  static const Color periodRed      = Color(0xFFFF6B6B);
  static const Color ovulationBlue  = Color(0xFF4A90D9);
  static const Color fertileBlue    = Color(0xFFADD8F7);
  static const Color predictedPink  = Color(0xFFFFB3C1);

  static var scaffoldBg;
}