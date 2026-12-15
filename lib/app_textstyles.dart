import 'package:flutter/material.dart';
import 'app_colors.dart';

// Styles that reference theme-aware AppColors are getters (not const) so they
// pick up the active light/dark palette at build time.
class AppTextStyles {
  AppTextStyles._();

  static TextStyle get splashBrand => const TextStyle(
    fontSize: 13, fontWeight: FontWeight.w700,
    letterSpacing: 3.0,
  ).copyWith(color: AppColors.brandLabel);
  static TextStyle get splashTitle => const TextStyle(
    fontSize: 28, fontWeight: FontWeight.w800,
    letterSpacing: 1.5,
  ).copyWith(color: AppColors.textDark);
  static TextStyle get splashSubtitle => const TextStyle(
    fontSize: 13, fontWeight: FontWeight.w400,
    letterSpacing: 0.5,
  ).copyWith(color: AppColors.textMedium);
  static TextStyle get welcomeHeadline => const TextStyle(
    fontSize: 28, fontWeight: FontWeight.w800, height: 1.2,
  ).copyWith(color: AppColors.textDark);
  static const TextStyle welcomeAccent = TextStyle(
    fontSize: 28, fontWeight: FontWeight.w800,
    color: AppColors.primary, height: 1.2,
  );
  static TextStyle get welcomeBody => const TextStyle(
    fontSize: 15, fontWeight: FontWeight.w400, height: 1.6,
  ).copyWith(color: AppColors.textMedium);
  static TextStyle get screenTitle => TextStyle(
    fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.textDark,
  );
  static TextStyle get screenSubtitle => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w400,
    color: AppColors.textMedium, height: 1.5,
  );
  static TextStyle get brandSmall => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w800,
    letterSpacing: 2.0, color: AppColors.brandLabel,
  );
  static TextStyle get backArrow => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w500, color: AppColors.textMedium,
  );
  static TextStyle get inputLabel => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textDark,
  );
  static TextStyle get inputText => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w500, color: AppColors.textDark,
  );
  static const TextStyle linkText = TextStyle(
    fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.primary,
  );
  static TextStyle get smallText => TextStyle(
    fontSize: 13, fontWeight: FontWeight.w400, color: AppColors.textMedium,
  );
  static const TextStyle buttonText = TextStyle(
    fontSize: 16, fontWeight: FontWeight.w700,
    color: Colors.white, letterSpacing: 0.3,
  );
  static TextStyle get featureTitle => TextStyle(
    fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.textDark,
  );
  static TextStyle get featureSubtitle => TextStyle(
    fontSize: 13, fontWeight: FontWeight.w400, color: AppColors.textMedium,
  );
  static TextStyle get greeting => TextStyle(
    fontSize: 13, fontWeight: FontWeight.w400, color: AppColors.textMedium,
  );
  static TextStyle get greetingName => TextStyle(
    fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.textDark,
  );
  static TextStyle get cardTitle => TextStyle(
    fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.textDark,
  );
  static TextStyle get cardSubtitle => TextStyle(
    fontSize: 13, fontWeight: FontWeight.w400, color: AppColors.textMedium,
  );
  static const TextStyle riskScore = TextStyle(
    fontSize: 32, fontWeight: FontWeight.w900, color: AppColors.riskModerate,
  );
  static const TextStyle riskLabel = TextStyle(
    fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.riskModerate,
  );
  static TextStyle get percentage => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textMedium,
  );
  static const TextStyle percentagePrimary = TextStyle(
    fontSize: 15, fontWeight: FontWeight.w700, color: AppColors.primary,
  );
  static TextStyle get sectionLabel => TextStyle(
    fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.textMedium,
  );
  static const TextStyle detailsLink = TextStyle(
    fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.primary,
  );
  static TextStyle get activityTitle => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.textDark,
  );
  static TextStyle get activityTime => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w400, color: AppColors.textLight,
  );
  static TextStyle get sectionHeader => TextStyle(
    fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textDark,
  );
  // Alias so DashboardScreen compiles without changes
  static TextStyle get sectionTitle => TextStyle(
    fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.textDark,
  );
  static TextStyle get bodyText => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w400,
    color: AppColors.textMedium, height: 1.6,
  );
  static const TextStyle tabLabel = TextStyle(
    fontSize: 13, fontWeight: FontWeight.w600,
  );
  static TextStyle get stepLabel => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textLight,
  );
  static TextStyle get biomarkerValue => TextStyle(
    fontSize: 20, fontWeight: FontWeight.w800, color: AppColors.textDark,
  );
  static TextStyle get biomarkerUnit => TextStyle(
    fontSize: 12, fontWeight: FontWeight.w400, color: AppColors.textMedium,
  );
  static const TextStyle badgeText = TextStyle(
    fontSize: 11, fontWeight: FontWeight.w700,
    color: Colors.white, letterSpacing: 0.3,
  );
  static TextStyle get inputHint => TextStyle(
    fontSize: 14, fontWeight: FontWeight.w400, color: AppColors.textHint,
  );
}
