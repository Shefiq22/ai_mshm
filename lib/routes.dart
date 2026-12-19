import 'package:flutter/widgets.dart';

/// Shared route observer so screens can refresh when a pushed route pops.
final appRouteObserver = RouteObserver<ModalRoute<void>>();

class AppRoutes {
  AppRoutes._();

  static const String splash = '/';
  static const String updateGate = '/update-gate';
  static const String welcome = '/welcome';
  static const String login = '/login';
  static const String signup = '/signup';
  static const String clinicianLogin = '/clinician-login';
  static const String forgotPassword = '/forgot-password';
  static const String emailVerify = '/email-verify';
  static const String OnboardingFlow = '/onboard';
  static const String onboardingDone = '/onboarding/done';
  static const String dashboard = '/dashboard';
  static const String morningCheckin = '/checkin/morning';
  static const String eveningCheckin = '/checkin/evening';
  static const String periodLog = '/cycle/log';
  static const String cycleCalendar = '/cycle/calendar';
  static const String weeklyTools = '/tools';
  static const String dailyTools = '/tools/daily';
  static const String continuousTools = '/tools/continuous';
  static const String moodRiskResults = '/tools/mood-risk-results';
  static const String mfgScreen = '/tools/mfg';
  static const String phq4Screen = '/tools/phq4';
  static const String affectGridScreen = '/tools/affect-grid';
  static const String cognitiveLoadScreen = '/tools/cognitive-load';
  static const String sleepSatisfactionScreen = '/tools/sleep-satisfaction';
  static const String labUpload               = '/clinical/labs';
  static const String ultrasoundUpload = '/clinical/ultrasound';
  static const String clinicalStatus = '/clinical/status';
  static const String riskScore = '/risk/score';
  static const String riskTrend = '/risk/trend';
  static const String shapDetail = '/risk/shap';
  static const String triageNoLabs = '/risk/triage';
  static const String profile = '/profile';
  static const String demographics = '/profile/demographics';
  static const String notifications = '/settings/notifications';
  static const String privacy = '/settings/privacy';
  static const String devices = '/settings/devices';
  static const String sensor = '/sensor';
  static const String chat = '/chat';
  static const String phcSettings = '/settings/phc';
  static const String healthConditionPrediction =
      '/checkin/healthCondition-prediction';
  static const String clinicianPanel = '/clinician/panel';
  static const String patientDetail = '/clinician/patient';
  static const String clinicianPdf = '/clinician/pdf';
  static const String patientTimeline = '/clinician/timeline';
  static const String resetPassword = '/reset-password';
  static const String subscription = '/subscription';
}
