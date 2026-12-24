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
import 'demographics.dart';
import 'reminder_service.dart';
import 'rppg_sensor_screen.dart';
import 'subscription_screen.dart';
import 'subscription_gate.dart';
import 'subscription_service.dart';

final _notificationsNotifier = NotificationsNotifier();

/// Root navigator key — lets the global 402 interceptor show the
/// subscription paywall from anywhere in the app.
final GlobalKey<NavigatorState> appNavigatorKey =
    GlobalKey<NavigatorState>();

bool _paywallOpen = false;

/// Once the user dismisses the 402 paywall ("Not now"), every further gated
/// request would re-fire it — dialog spam. Suppress re-showing for the rest
/// of the session; the flag resets when the subscription becomes active
/// again (post-payment) or the session is cleared (logout).
bool _paywallSuppressed = false;
bool _sessionRedirectQueued = false;
SubscriptionStatus? _lastSubStatus;

void _handleSessionExpired() {
  if (_sessionRedirectQueued) return;
  _sessionRedirectQueued = true;
  unawaited(SubscriptionService.instance.clear());
  ReminderService.stop();
  unawaited(ReminderService.cancelAll());
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final navigator = appNavigatorKey.currentState;
    final context = appNavigatorKey.currentContext;
    if (navigator == null) {
      _sessionRedirectQueued = false;
      return;
    }
    if (context != null) {
      try {
        NotificationsProvider.of(context).clearAll();
      } catch (_) {}
    }
    navigator.pushNamedAndRemoveUntil(AppRoutes.login, (_) => false);
  });
}

void _onSubscriptionStatusChanged() {
  final s = SubscriptionService.instance.status;
  final becameActive = s != null && s.isActive && _lastSubStatus?.isActive != true;
  final cleared = s == null && _lastSubStatus != null;
  if (becameActive || cleared) _paywallSuppressed = false;
  _lastSubStatus = s;
}

/// HTTP 402 `subscription_inactive` handler: the server now enforces
/// subscriptions, so any gated endpoint can reject mid-session. Update the
/// cached status (gates react immediately) and show the paywall once.
void _handleSubscriptionInactive(Map<String, dynamic> body) {
  // _decode() can run mid-frame; defer so status listeners' setState and
  // the dialog push never land inside a build/layout phase.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final data = body['data'];
    if (data is Map) {
      SubscriptionService.instance
          .applyInactivePayload(Map<String, dynamic>.from(data));
    }
    if (_paywallOpen || _paywallSuppressed) return;
    final ctx = appNavigatorKey.currentContext;
    if (ctx == null) return;
    _paywallOpen = true;
    final message = body['message']?.toString();
    showDialog<void>(
      context: ctx,
      barrierDismissible: false,
      builder: (_) => SubscriptionPaywall(message: message),
    ).whenComplete(() {
      _paywallOpen = false;
      _paywallSuppressed = true;
    });
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  ApiService.onSubscriptionInactive = _handleSubscriptionInactive;
  ApiService.onSessionExpired = _handleSessionExpired;
  ApiService.onSessionRestored = () => _sessionRedirectQueued = false;
  SubscriptionService.instance.addListener(_onSubscriptionStatusChanged);
  // Restore the saved theme before first frame so there's no light flash.
  final prefs = await SharedPreferences.getInstance();
  AppColors.setDarkMode(prefs.getBool('app_dark_mode') ?? false);
  ApiService.wakeUp();
  // Restore the cached subscription status so gates can decide instantly on
  // cold start; the network refresh happens in the background afterwards.
  unawaited(SubscriptionService.instance.restoreCache());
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
        navigatorKey: appNavigatorKey,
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
          // HARD gate — core daily use requires an active trial/plan.
          AppRoutes.dashboard: (_) => const SubscriptionGate(
              hard: true, child: DashboardScreen()),
          AppRoutes.morningCheckin: (_) => const SubscriptionGate(
              hard: true, child: MorningCheckinScreen()),
          AppRoutes.eveningCheckin: (_) => const SubscriptionGate(
              hard: true, child: EveningCheckinScreen()),
          AppRoutes.periodLog: (_) => const SubscriptionGate(
              hard: true, child: PeriodLogScreen()),
          AppRoutes.cycleCalendar: (_) => const SubscriptionGate(
              hard: true, child: CycleCalendarScreen()),
          AppRoutes.sensor: (_) => const SubscriptionGate(
              hard: true, child: RppgSensorScreen()),
          // SOFT gate — premium features prompt an upgrade but allow going back.
          AppRoutes.weeklyTools: (_) => const SubscriptionGate(
              premium: true, child: WeeklyToolsScreen()),
          AppRoutes.moodRiskResults: (_) => const SubscriptionGate(
              premium: true, child: WeeklyToolsResultsScreen()),
          AppRoutes.mfgScreen: (_) => const SubscriptionGate(
              premium: true, child: MfgScreen()),
          AppRoutes.phq4Screen: (_) => const SubscriptionGate(
              premium: true, child: Phq4Screen()),
          AppRoutes.affectGridScreen: (_) => const SubscriptionGate(
              premium: true, child: AffectGridScreen()),
          AppRoutes.cognitiveLoadScreen: (_) => const SubscriptionGate(
              premium: true, child: CognitiveLoadScreen()),
          AppRoutes.sleepSatisfactionScreen: (_) => const SubscriptionGate(
              premium: true, child: SleepSatisfactionScreen()),
          AppRoutes.labUpload: (_) => const SubscriptionGate(
              premium: true, child: LabUploadScreen()),
          AppRoutes.ultrasoundUpload: (_) => const SubscriptionGate(
              premium: true, child: UltrasoundUploadScreen()),
          AppRoutes.clinicalStatus: (_) => const SubscriptionGate(
              premium: true, child: ClinicalStatusScreen()),
          AppRoutes.riskScore: (_) => const SubscriptionGate(
              premium: true, child: RiskScoreScreen()),
          AppRoutes.riskTrend: (_) => const SubscriptionGate(
              premium: true, child: RiskTrendScreen()),
          AppRoutes.shapDetail: (_) => const SubscriptionGate(
              premium: true, child: ShapDetailScreen()),
          AppRoutes.triageNoLabs: (_) => const SubscriptionGate(
              premium: true, child: TriageNoLabsScreen()),
          AppRoutes.healthConditionPrediction: (_) => const SubscriptionGate(
              premium: true, child: RiskScoreScreen()),
          AppRoutes.profile: (_) => const ProfileScreen(),
          AppRoutes.demographics: (_) => const DemographicsScreen(),
          AppRoutes.chat: (_) => const ConversationsListScreen(),
          AppRoutes.resetPassword: (_) => const ResetPasswordScreen(),
          AppRoutes.phcSettings: (_) => const PhcSettingsScreen(),
          AppRoutes.notifications: (_) =>
              const notifications.InboxNotificationsScreen(),
          AppRoutes.privacy: (_) => const DataPrivacyScreen(),
          AppRoutes.devices: (_) => const ConnectedDevicesScreen(),
          AppRoutes.subscription: (_) => const SubscriptionScreen(),

          // ── Stub screens (not yet implemented) ──────────────────────────────
          AppRoutes.dailyTools: (_) => const DailyToolsScreen(),
          AppRoutes.continuousTools: (_) => const ContinuousToolsScreen(),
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
