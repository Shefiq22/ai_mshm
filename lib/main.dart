import 'dart:async';
import 'package:ai_mshm/app_notifications.dart' as notifications;
import 'package:ai_mshm/conversion_list_screen.dart';
import 'package:ai_mshm/theme.dart';
import 'package:ai_mshm/notification_provider.dart';
import 'package:ai_mshm/reset_password.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_service.dart';
import 'app_theme.dart';
import 'routes.dart';
import 'splash.dart';
import 'update_gate.dart';
import 'welcome.dart';
import 'login.dart';
import 'signup.dart';
import 'auth.dart';
import 'email_verify.dart';
import 'onboard.dart';
import 'dashboard.dart';
import 'checkin.dart';
import 'cycle.dart';
import 'weekly_tools.dart';
import 'weekly_tools_results_screen.dart';
import 'clinical_screens.dart';
import 'risk_screens.dart';
import 'profile.dart';
import 'data_privacy.dart';
import 'connected_devices.dart';
import 'phc_settings.dart';
import 'reminder_service.dart';
import 'rppg_sensor_screen.dart';
import 'subscription_screen.dart';

final _notificationsNotifier = NotificationsNotifier();

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Restore the saved theme before first frame so there's no light flash.
  final prefs = await SharedPreferences.getInstance();
  AppColors.setDarkMode(prefs.getBool('app_dark_mode') ?? false);
  ApiService.wakeUp();
  runApp(
    NotificationsProvider(
      notifier: _notificationsNotifier,
      child: const MyApp(),
    ),
  );
  // ReminderService.init() does plugin setup, permission prompts AND network
  // calls (_checkPending → today-status/mfg). Awaiting it before runApp()
  // blocked the first frame for seconds on cold start — run it after.
  unawaited(ReminderService.init());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: AppColors.darkModeNotifier,
      builder: (context, dark, _) => MaterialApp(
        title: 'AIMHER Health',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        // Clamp OS text scaling so large accessibility fonts can't blow up
        // dashboard cards into RenderFlex overflows on small phones.
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(
              textScaler: mq.textScaler.clamp(
                minScaleFactor: 0.9,
                maxScaleFactor: 1.15,
              ),
            ),
            child: child ?? const SizedBox.shrink(),
          );
        },
        initialRoute: AppRoutes.splash,
        navigatorObservers: [appRouteObserver],
        routes: {
          AppRoutes.splash: (_) => const SplashScreen(),
          AppRoutes.updateGate: (_) => const UpdateGateScreen(),
          AppRoutes.welcome: (_) => const WelcomeScreen(),
          AppRoutes.login: (_) => const LoginScreen(),
          AppRoutes.signup: (_) => const SignupScreen(),
          AppRoutes.forgotPassword: (_) => const ForgotPasswordScreen(),
          AppRoutes.emailVerify: (_) => const EmailVerifyScreen(),
          AppRoutes.OnboardingFlow: (_) => const OnboardingFlow(),
          AppRoutes.dashboard: (_) => const DashboardScreen(),
          AppRoutes.morningCheckin: (_) => const MorningCheckinScreen(),
          AppRoutes.eveningCheckin: (_) => const EveningCheckinScreen(),
          AppRoutes.periodLog: (_) => const PeriodLogScreen(),
          AppRoutes.cycleCalendar: (_) => const CycleCalendarScreen(),
          AppRoutes.weeklyTools: (_) => const WeeklyToolsScreen(),
          AppRoutes.dailyTools: (_) => const DailyToolsScreen(),
          AppRoutes.continuousTools: (_) => const ContinuousToolsScreen(),
          AppRoutes.moodRiskResults: (_) => const WeeklyToolsResultsScreen(),
          AppRoutes.mfgScreen: (_) => const MfgScreen(),
          AppRoutes.phq4Screen: (_) => const Phq4Screen(),
          AppRoutes.affectGridScreen: (_) => const AffectGridScreen(),
          AppRoutes.cognitiveLoadScreen: (_) => const CognitiveLoadScreen(),
          AppRoutes.sleepSatisfactionScreen: (_) =>
              const SleepSatisfactionScreen(),
          AppRoutes.labUpload:               (_) => const LabUploadScreen(),
          AppRoutes.ultrasoundUpload: (_) => const UltrasoundUploadScreen(),
          AppRoutes.clinicalStatus: (_) => const ClinicalStatusScreen(),
          AppRoutes.riskScore: (_) => const RiskScoreScreen(),
          AppRoutes.riskTrend: (_) => const RiskTrendScreen(),
          AppRoutes.shapDetail: (_) => const ShapDetailScreen(),
          AppRoutes.triageNoLabs: (_) => const TriageNoLabsScreen(),
          AppRoutes.profile: (_) => const ProfileScreen(),
          AppRoutes.sensor: (_) => const RppgSensorScreen(),
          AppRoutes.chat: (_) => const ConversationsListScreen(),
          AppRoutes.resetPassword: (_) => const ResetPasswordScreen(),
          AppRoutes.phcSettings: (_) => const PhcSettingsScreen(),
          AppRoutes.notifications: (_) =>
              const notifications.InboxNotificationsScreen(),
          AppRoutes.privacy: (_) => const DataPrivacyScreen(),
          AppRoutes.devices: (_) => const ConnectedDevicesScreen(),
          AppRoutes.subscription: (_) => const SubscriptionScreen(),

          // ── Stub screens (not yet implemented) ──────────────────────────────
          AppRoutes.healthConditionPrediction: (_) => const RiskScoreScreen(),
          AppRoutes.clinicianLogin: (_) =>
              const _StubScreen(title: 'Clinician Login'),
          AppRoutes.clinicianPanel: (_) =>
              const _StubScreen(title: 'Clinician Panel'),
          AppRoutes.patientDetail: (_) =>
              const _StubScreen(title: 'Patient Detail'),
          AppRoutes.clinicianPdf: (_) =>
              const _StubScreen(title: 'Clinician PDF'),
          AppRoutes.patientTimeline: (_) =>
              const _StubScreen(title: 'Patient Timeline'),
        },
      ),
    );
  }
}

class _StubScreen extends StatelessWidget {
  final String title;
  const _StubScreen({required this.title});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(title),
          backgroundColor: AppColors.surfaceWhite,
          foregroundColor: AppColors.textDark,
          elevation: 0,
        ),
        body: Center(
          child: Text(
            '$title — coming soon',
            style: TextStyle(fontSize: 16, color: AppColors.textLight),
          ),
        ),
      );
}
