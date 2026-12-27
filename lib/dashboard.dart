import 'package:ai_mshm/conversion_list_screen.dart';
import 'package:flutter/material.dart';
import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';
import 'app_notifications.dart';
import 'notification_provider.dart';
import 'tool_card.dart';
import 'rppg_capture_screen.dart';
import 'wellness_popup.dart';
import 'subscription_service.dart';
import 'weekly_tools.dart' show syncToolLogsFromServer;

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  // ── today status ──────────────────────────────────────────────────────────
  bool _loadingToday = true;
  bool _todayStatusLoaded = false;
  Future<void>? _todayStatusInFlight;
  Future<void>? _dashboardRefresh;
  String? _pipelineTriggeredDate;
  String _morningStatus = 'pending';
  String _eveningStatus = 'pending';
  int _streak = 0;
  String _userName = '';
  String _uniqueId = '';
  String? _userSex;
  int _completeness = 0;
  bool _missedYesterday = false;
  // FIX: surfaces failures from _loadTodayStatus (e.g. the backend's
  // Render free-tier cold-start TLS handshake errors) instead of silently
  // leaving completeness/streak/status stuck at stale values with no
  // indication anything went wrong.
  String? _todayStatusError;

  // ── GET /predictions/comprehensive/ (fallback /predictions/pcos/) ─────────
  bool _loadingComprehensive = false;
  double _finalRiskScore = 0.0;
  double _pcosSpecificScore = 0.0;
  String _riskTier = 'pending';
  Map<String, double> _perDiseaseScores = {};
  Map<String, int> _perDiseaseModels = {};
  Map<String, dynamic>? _compSymptomIntensity;
  Map<String, dynamic>? _compRppgRisks;
  Map<String, dynamic>? _allPredictions;
  Map<String, dynamic>? _rppgStatus;
  Timer? _comprehensivePoll;
  int _dataCompletenessPct = 0;
  List<String> _clinicalRulesTriggered = [];
  String? _comprehensiveError;
  DateTime? _comprehensiveLastUpdated;

  // ── per-model live panels ──────────────────────────────────────────────────
  bool _loadingPredictions = false;

  Map<String, dynamic>? _symptomIntensity; // GET /predictions/latest/
  Map<String, dynamic>? _menstrualPredictions; // POST /menstrual/predict
  Map<String, dynamic>? _rppgMetabolic; // POST /rppg/predict/metabolic-cardio
  int? _rppgMetabolicSessionCount;

  bool _rppgMetabolicUnavailable = false;
  Map<String, dynamic>? _rppgStress; // POST /rppg/predict/stress-reproductive
  int? _rppgStressSessionCount;

  bool _rppgStressUnavailable = false;
  Map<String, dynamic>? _moodPredictions; // POST /mood/predict/mental-health
  bool _moodUnavailable = false;

  // GET /rppg-v8/sessions + /rppg-v8/predict (latest session metrics).
  Map<String, dynamic>? _passiveSensing;

  static const int _kMetabolicCardioRequiredDays = 30;
  static const int _kStressReproductiveRequiredDays = 7;

  // Whether the "Downstream Health Conditions Breakdown" (per-source) section is expanded.
  bool _breakdownExpanded = false;

  // ── today's summary (SDNN/HRV, RMSSD, fatigue, mood) ──────────────────────
  bool _loadingSummary = false;
  Map<String, dynamic>? _checkinSummary;
  Map<String, dynamic>? _moodToday;
  String? _moodSeverity;
  double? _moodChronicStress;
  double? _todayHrvRmssd;

  double? _latestRmssd;
  DateTime? _latestRmssdAt;
  // Measure HRV "done" state — mirrors web DashboardScreen: done when
  // today-summary's rppg block has a captured_at (i.e. a session today),
  // not merely any session in the last 24h.
  bool _hrvDoneToday = false;

  // ── tool completion flags ────────────────────────────────────────────────
  bool _mfgDone = false;
  bool _phq4Done = false;
  bool _sleepDone = false;
  bool _moodDone = false;
  bool _focusDone = false;
  DateTime? _mfgLastDate;
  DateTime? _moodLastAt;
  DateTime? _focusLastAt;
  Timer? _toolTicker;
  double? _moodCheckValence;

  // ── subscription / trial ─────────────────────────────────────────────────
  Map<String, dynamic>? _subscription;
  bool _startingTrial = false;

  // ── helpers ───────────────────────────────────────────────────────────────
  static int get _hour => DateTime.now().hour;
  static bool get _isMorning => _hour >= 5 && _hour < 12;
  static String get _greeting {
    final h = _hour;
    if (h >= 5 && h < 12) return 'Good morning';
    if (h >= 12 && h < 17) return 'Good afternoon';
    return 'Good evening';
  }

  static String _relativeTime(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.isNegative) return 'just now';
    if (diff.inSeconds < 60) return '${diff.inSeconds} seconds ago';
    if (diff.inMinutes < 60) {
      final m = diff.inMinutes;
      final s = diff.inSeconds % 60;
      if (s > 0) return '$m min $s sec ago';
      return '$m minute${m == 1 ? '' : 's'} ago';
    }
    if (diff.inHours < 24) {
      final h = diff.inHours;
      final m = diff.inMinutes % 60;
      if (m > 0) return '$h hour${h == 1 ? '' : 's'} $m min ago';
      return '$h hour${h == 1 ? '' : 's'} ago';
    }
    final d = diff.inDays;
    return '$d day${d == 1 ? '' : 's'} ago';
  }

  String get _displayName => _userName.isNotEmpty ? _userName : 'User';
  bool get _checkinDone =>
      _isMorning ? _morningStatus == 'complete' : _eveningStatus == 'complete';

  String get _riskScoreFullName => _userSex == 'male'
      ? 'Metabolic Associated Male Hypogonadism'
      : 'Polyendocrine Metabolic Ovarian Syndrome';

  String get _riskConditionAbbr => _userSex == 'male' ? 'MAMH' : 'PMOS';

  String _riskInterpretation(String tier) {
    final condition = _userSex == 'male' ? 'MAMH' : 'PMOS';
    switch (tier.toLowerCase()) {
      case 'low':
        return 'Your current data shows few indicators associated with $condition. Keep up your check-ins.';
      case 'moderate':
        return 'Some indicators associated with $condition are present. Continue monitoring and discuss with a clinician if symptoms persist.';
      case 'high':
        return 'Multiple indicators associated with $condition are present. Consider discussing these results with a healthcare provider.';
      case 'critical':
        return 'A strong pattern of indicators associated with $condition has been detected. We recommend consulting a healthcare provider soon.';
      default:
        return '';
    }
  }

  Color _tierColor(String tier) {
    switch (tier.toLowerCase()) {
      case 'low':
        return AppColors.riskLow;
      case 'moderate':
        return AppColors.warningAmber;
      case 'high':
        return AppColors.riskHigh;
      case 'critical':
        return AppColors.riskCritical;
      default:
        return AppColors.textLight;
    }
  }

  @override
  void dispose() {
    _toolTicker?.cancel();
    _comprehensivePoll?.cancel();
    WellnessTipPopup.stop();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Users rarely pull-to-refresh manually — reload the dashboard data
    // automatically whenever the app returns to the foreground so scores,
    // check-in status and tool "Due" states are never stale.
    if (state == AppLifecycleState.resumed && mounted) {
      // Plan status may have changed while away (trial expiry, payment) —
      // refresh the cached subscription so gates stay accurate.
      SubscriptionService.instance.refreshNow();
      unawaited(_refreshDashboard());
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Keep recurring tool cooldowns accurate while the dashboard stays open.
    _toolTicker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    // FIX: the backend runs on Render's free tier, which spins the service
    // down after ~15 minutes of inactivity. Cold starts take 30-60+
    // seconds, and the burst of requests fired below (today-status,
    // predictions, summary, etc.) landing mid-restart is what was causing
    // the intermittent TLS handshake failures (BAD_DECRYPT,
    // TLSV1_ALERT_UNRECOGNIZED_NAME) seen in logcat. Firing a lightweight
    // wake-up call first — and not awaiting it — gives Render a head start
    // warming up before the real requests go out.
    ApiService.wakeUp();
    ApiService.connectSocket();
    unawaited(_initializeDashboard());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      WellnessTipPopup.start(context);
    });
    // Load notifications so the dashboard bell badge shows the unread count.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) NotificationsProvider.of(context).loadNotifications();
    });
  }

  Future<void> _initializeDashboard() async {
    try {
      await _restoreCachedDashboard();
    } catch (_) {
      debugPrint('>>> dashboard cache restore skipped');
    }
    if (!mounted) return;
    _loadSex();
    _loadTodayStatus();
    _loadUserProfile();
    _loadSubscription();
    _loadComprehensivePrediction(revalidate: false);
    _loadMoodCheckToday();
    // Prediction breakdowns, rPPG history, tool completion and passive
    // sensing are all below-the-fold sections whose loaders fan out to the
    // Node ML service — stagger them so the critical cards paint first and
    // the single-worker backend isn't hit with a ~15-request burst.
    _loadDeferredSections();
  }

  Future<void> _refreshDashboard() {
    final pending = _dashboardRefresh;
    if (pending != null) return pending;
    final refresh = Future.wait([
      _loadUserProfile(),
      _loadTodayStatus(),
      _loadComprehensivePrediction(),
      _loadAllPredictions(),
      _loadTodaySummary(),
      _loadLatestRmssd(),
      _loadToolsCompletion(),
      _loadMoodCheckToday(),
      _loadPassiveSensing(),
    ]).then<void>((_) {});
    _dashboardRefresh = refresh;
    if (mounted) setState(() {});
    return refresh.whenComplete(() {
      _dashboardRefresh = null;
      if (mounted) setState(() {});
    });
  }

  Future<void> _loadDeferredSections() async {
    await Future.delayed(const Duration(milliseconds: 800));
    if (!mounted) return;
    await Future.wait([
      _loadTodaySummary(),
      _loadAllPredictions(),
      _loadLatestRmssd(),
      _loadToolsCompletion(),
      _loadPassiveSensing(),
    ]);
  }

  Future<void> _loadSex() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('user_sex');
    if (mounted && cached != null) setState(() => _userSex = cached);
  }

  /// Female-only conditions must never be rendered in the male experience.
  /// Filtering here (as well as at the source loaders) guarantees that a
  /// late-arriving `user_sex` value cannot leak PMDD / Dysmenorrhea /
  /// Infertility into the dashboard.
  static const Set<String> _femaleOnlyKeys = {
    'PMDD',
    'Dysmenorrhea',
    'Infertility',
    'Infertility_Mood',
    'Infertility_Reproductive_Risk',
    'Endometrial',
    'Endometrial_Cancer',
    'PMOS',
    'PMOS_Risk',
  };

  Map<String, dynamic>? _maleFilter(Map<String, dynamic>? m) {
    if (m == null || _userSex != 'male') return m;
    final out = Map<String, dynamic>.from(m)
      ..removeWhere((k, _) => _femaleOnlyKeys.contains(k));
    return out.isEmpty ? null : out;
  }

  // ── loaders (unchanged data-fetching logic) ────────────────────────────────

  Future<void> _loadUserProfile() async {
    final cached = await ApiService.getCached('/auth/me/');
    if (cached != null &&
        ApiService.isSuccess(cached) &&
        cached['data'] is Map) {
      _applyUserProfile(Map<String, dynamic>.from(cached['data'] as Map));
    }
    try {
      final result = await ApiService.getMe();
      if (!mounted) return;
      if (ApiService.isSuccess(result) && result['data'] is Map) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        _applyUserProfile(data);
      }
    } catch (_) {}
  }

  /// Restore encrypted last-known-good account data immediately, then let
  /// the existing network loaders reconcile it in the background.
  Future<void> _restoreCachedDashboard() async {
    final cached = await Future.wait([
      ApiService.getCached('/auth/me/'),
      ApiService.getCached('/checkin/today/'),
      ApiService.getCached('/dashboard/today-summary/'),
      ApiService.getCached('/predictions/comprehensive/'),
    ]);
    if (!mounted) return;

    final me = cached[0];
    if (_userName.isEmpty &&
        me != null &&
        ApiService.isSuccess(me) &&
        me['data'] is Map) {
      _applyUserProfile(Map<String, dynamic>.from(me['data'] as Map));
    }

    final status = cached[1];
    if (!_todayStatusLoaded &&
        status != null &&
        ApiService.isSuccess(status) &&
        status['data'] is Map) {
      final data = Map<String, dynamic>.from(status['data'] as Map);
      if (data.isNotEmpty) {
        final missed = data['missed_yesterday'];
        setState(() {
          _morningStatus = data['morning_status'] as String? ?? _morningStatus;
          _eveningStatus = data['evening_status'] as String? ?? _eveningStatus;
          _streak = (data['streak_days'] as num?)?.toInt() ?? _streak;
          _completeness =
              (data['completeness_pct'] as num?)?.toInt() ?? _completeness;
          _missedYesterday =
              missed == true || (missed is List && missed.isNotEmpty);
          _loadingToday = false;
        });
      }
    }

    final summary = cached[2];
    if (summary != null &&
        ApiService.isSuccess(summary) &&
        summary['data'] is Map) {
      final data = Map<String, dynamic>.from(summary['data'] as Map);
      final checkin = data['checkin'];
      final mood = data['mood'];
      final rppg = data['rppg'];
      final hrv = data['hrv'];
      setState(() {
        if (_checkinSummary == null && checkin is Map && checkin.isNotEmpty) {
          _checkinSummary = Map<String, dynamic>.from(checkin);
        }
        if (_moodToday == null && mood is Map && mood.isNotEmpty) {
          _moodToday = Map<String, dynamic>.from(mood);
        }
        if (_todayHrvRmssd == null && hrv is Map) {
          _todayHrvRmssd = _numFrom(hrv['rmssd']);
        }
        if (rppg is Map && rppg['captured_at'] != null) {
          _hrvDoneToday = true;
        }
        _moodCheckValence ??= _numFrom(mood is Map
            ? (mood['moodCheckValence'] ?? mood['mood_check_valence'])
            : null);
        _moodChronicStress ??= _numFrom(data['mood_chronic_stress']);
      });
    }

    final prediction = cached[3];
    if (_riskTier == 'pending' &&
        prediction != null &&
        ApiService.isSuccess(prediction) &&
        prediction['data'] is Map) {
      final data = Map<String, dynamic>.from(prediction['data'] as Map);
      final rawScores =
          data['unified_disease_scores'] ?? data['per_disease_scores'];
      if (data.isNotEmpty) {
        setState(() {
          _finalRiskScore =
              (data['final_risk_score'] as num?)?.toDouble() ?? _finalRiskScore;
          _pcosSpecificScore =
              (data['pcos_specific_score'] as num?)?.toDouble() ??
                  _pcosSpecificScore;
          _riskTier = data['risk_tier'] as String? ?? _riskTier;
          _dataCompletenessPct =
              (data['data_completeness_pct'] as num?)?.toInt() ??
                  _dataCompletenessPct;
          if (rawScores is Map && rawScores.isNotEmpty) {
            _perDiseaseScores = rawScores.map((key, value) {
              final score = value is num
                  ? value.toDouble()
                  : value is Map
                      ? ((value['unified_score'] as num?)?.toDouble() ??
                          (value['score'] as num?)?.toDouble() ??
                          0.0)
                      : 0.0;
              return MapEntry(key.toString(), score);
            });
          }
          _comprehensiveLastUpdated = DateTime.tryParse(
              (data['computed_at'] ?? data['created_at'])?.toString() ?? '');
          _loadingComprehensive = false;
        });
      }
    }
  }

  void _applyUserProfile(Map<String, dynamic> data) {
    if (!mounted || data.isEmpty) return;
    final gender = data['gender'] as String?;
    if (gender != null && gender.isNotEmpty) {
      _userSex = gender;
      unawaited(SharedPreferences.getInstance().then(
        (prefs) => prefs.setString('user_sex', gender),
      ));
    }
    setState(() {
      final name = data['full_name'] as String?;
      final uniqueId = data['unique_id'] as String?;
      if (name != null && name.trim().isNotEmpty) _userName = name;
      if (uniqueId != null && uniqueId.isNotEmpty) _uniqueId = uniqueId;
    });
  }

  Future<void> _loadTodayStatus() {
    final pending = _todayStatusInFlight;
    if (pending != null) return pending;
    final request = _fetchTodayStatus();
    _todayStatusInFlight = request;
    return request.whenComplete(() => _todayStatusInFlight = null);
  }

  Future<void> _fetchTodayStatus() async {
    if (!_todayStatusLoaded) setState(() => _loadingToday = true);
    try {
      final result = await ApiService.getTodayStatus();
      if (!mounted) return;
      if (!ApiService.isSuccess(result) || result['data'] is! Map) {
        debugPrint('>>> check-in status rejected: HTTP ${result['_statusCode']}');
        setState(() => _todayStatusError =
            'Could not refresh check-in status. Pull down to retry.');
        return;
      }
      final data = (result['data'] as Map<String, dynamic>?) ?? {};
      if (data.isEmpty) {
        setState(() => _todayStatusError =
            'Check-in status was unavailable. Tap Retry to refresh.');
        return;
      }
      final fromCache = result['_fromCache'] == true;
      final missed = data['missed_yesterday'];
      setState(() {
        _todayStatusLoaded = !fromCache;
        _morningStatus = data['morning_status'] as String? ?? 'pending';
        _eveningStatus = data['evening_status'] as String? ?? 'pending';
        _streak = (data['streak_days'] as num?)?.toInt() ?? 0;
        _completeness = (data['completeness_pct'] as num?)?.toInt() ?? 0;
        _missedYesterday =
            missed == true || (missed is List && missed.isNotEmpty);
        _todayStatusError = fromCache
            ? 'Showing saved check-in status. Tap Retry to refresh.'
            : null;
      });
      if (!fromCache &&
          _morningStatus == 'complete' &&
          _eveningStatus == 'complete' &&
          _pipelineTriggeredDate != ApiService.todayIso) {
        _pipelineTriggeredDate = ApiService.todayIso;
        unawaited(_triggerMLPipeline());
      }
    } catch (e) {
      debugPrint('>>> _loadTodayStatus error: $e');
      if (mounted) {
        setState(() => _todayStatusError =
            'Could not refresh check-in status. Pull down to retry.');
      }
    } finally {
      if (mounted) setState(() => _loadingToday = false);
    }
  }

  Future<void> _loadTodaySummary() async {
    setState(() => _loadingSummary = true);
    try {
      // API guide §2.3/§8: GET /dashboard/today-summary/ is the single source
      // for the eight Today's Summary cards. The older per-endpoint calls are
      // fallbacks — fetch them only for blocks the aggregate didn't return
      // instead of paying for all of them on every load.
      final todayResult = await ApiService.getDashboardTodaySummary();
      if (!mounted) return;

      final todayData = ApiService.isSuccess(todayResult)
          ? (todayResult['data'] as Map<String, dynamic>?)
          : null;
      final todayCheckin = todayData?['checkin'];
      final todayMood = todayData?['mood'];
      final todayRppg = todayData?['rppg'];

      final needCheckin = todayCheckin is! Map || todayCheckin.isEmpty;
      final needMood = todayMood is! Map || todayMood.isEmpty;

      final fallbackResults = await Future.wait([
        needCheckin
            ? ApiService.getCheckinSummary(ApiService.todayIso)
            : Future.value(<String, dynamic>{}),
        needMood
            ? ApiService.getMoodHistory()
            : Future.value(<String, dynamic>{}),
        ApiService.getLatestMoodPredictions(),
      ]);
      if (!mounted) return;

      final summaryResult = fallbackResults[0];
      final historyResult = fallbackResults[1];
      final moodPredResult = fallbackResults[2];

      setState(() {
        final checkin = (todayCheckin is Map && todayCheckin.isNotEmpty)
            ? Map<String, dynamic>.from(todayCheckin)
            : (ApiService.isSuccess(summaryResult)
                ? ((summaryResult['data'] as Map<String, dynamic>?) ?? {})
                : <String, dynamic>{});
        // checkin.hrv_rmssd falls back to the latest rPPG session server-side;
        // mirror that locally when only the rppg block is present.
        if ((checkin['hrv_rmssd'] == null && checkin['hrv_rmssd_ms'] == null) &&
            todayRppg is Map &&
            todayRppg['rmssd'] != null) {
          checkin['hrv_rmssd'] = todayRppg['rmssd'];
        }
        if (checkin.isNotEmpty) _checkinSummary = checkin;

        final previousMood = _moodToday;
        _moodToday = null;
        if (todayMood is Map && todayMood.isNotEmpty) {
          _moodToday = Map<String, dynamic>.from(todayMood);
        } else if (ApiService.isSuccess(historyResult)) {
          final data = historyResult['data'];
          List logs = [];
          if (data is Map && data['logs'] is List) {
            logs = data['logs'] as List;
          } else if (data is List) {
            logs = data;
          }
          final today = DateTime.now();
          Map<String, dynamic>? latest;
          DateTime? latestDate;
          for (final e in logs) {
            if (e is! Map) continue;
            final entry = Map<String, dynamic>.from(e);
            final dateStr =
                entry['log_date'] as String? ?? entry['logDate'] as String?;
            if (dateStr == null) continue;
            final d = DateTime.tryParse(dateStr);
            if (d == null) continue;
            if (d.year == today.year &&
                d.month == today.month &&
                d.day == today.day) {
              _moodToday = entry;
              break;
            }
            // Today's Summary carries the most recent day's mood data
            // forward until the user checks in again — the tiles keep
            // showing real scores instead of "Not available".
            if (latestDate == null || d.isAfter(latestDate)) {
              latestDate = d;
              latest = entry;
            }
          }
          _moodToday ??= latest;
        }
        // A failed or empty fallback must not erase the last usable mood
        // values already on screen.
        _moodToday ??= previousMood;

        // Only explicit Mood Check fields contain the 1–9 valence scale.
        // `mood_valence` is ambiguous in older API responses (it could be a
        // PHQ-4 or legacy affect value), so use the selected summary/history
        // record and let the tile handle PHQ-4 and affect fallbacks separately.
        final moodValence = _numFrom(_moodToday?['moodCheckValence']) ??
            _numFrom(_moodToday?['mood_check_valence']);
        if (moodValence != null) _moodCheckValence = moodValence;

        // Chronic Stress card falls back to todaySummary.mood_chronic_stress.
        _moodChronicStress = _numFrom(todayData?['mood_chronic_stress']) ??
            _numFrom(todayMood?['ChronicStress']) ??
            _moodChronicStress;

        // HRV card: todaySummary.hrv.rmssd is the server's quality-weighted
        // average across all of today's rPPG sessions (legacy + v8) — same
        // priority the web dashboard uses before falling back to rppg/checkin.
        final hrvBlock = todayData?['hrv'];
        _todayHrvRmssd =
            (hrvBlock is Map ? _numFrom(hrvBlock['rmssd']) : null) ??
                _todayHrvRmssd;
        if (todayData != null) {
          _hrvDoneToday = todayRppg is Map && todayRppg['captured_at'] != null;
        }

        if (ApiService.isSuccess(moodPredResult)) {
          final data = moodPredResult['data'];
          if (data is Map) {
            _moodSeverity = data['severity'] as String?;
          }
        }
      });
    } catch (e) {
      debugPrint('>>> _loadTodaySummary error: $e');
    } finally {
      if (mounted) setState(() => _loadingSummary = false);
    }
  }

  static double? _numFrom(dynamic v) => v is num ? v.toDouble() : null;

  Future<void> _loadSubscription() async {
    try {
      final res = await ApiService.getSubscriptionStatus();
      if (!mounted) return;
      final data = res['data'];
      setState(() {
        _subscription = data is Map<String, dynamic> ? data : null;
      });
    } catch (_) {}
  }

  Future<void> _startTrial() async {
    if (_startingTrial) return;
    setState(() => _startingTrial = true);
    try {
      await ApiService.startTrial();
      await _loadSubscription();
    } catch (_) {}
    if (mounted) setState(() => _startingTrial = false);
  }

  void _openSubscription() async {
    await Navigator.pushNamed(context, AppRoutes.subscription);
    _loadSubscription();
  }

  /// Trial / upgrade banner shown at the top of the dashboard. Returns an
  /// empty box for active paid plans so nothing is displayed.
  Widget _subscriptionBanner() {
    final sub = _subscription;
    if (sub == null) return const SizedBox.shrink();

    final plan = sub['plan']?.toString() ?? '';
    final status = sub['status']?.toString() ?? '';
    final isActive = sub['is_active'] == true ||
        (status == 'active' && sub['is_trial'] != true);
    final isTrialPlan = sub['is_trial'] == true || plan == 'trial';
    final trialActivated = sub['trial_activated'] == true;
    final days = (sub['days_remaining'] as num?)?.toInt();
    final paidActive = isActive && !isTrialPlan;

    String title;
    String subtitle;
    String cta;
    VoidCallback? onCta;
    IconData icon;
    Color accent;

    if (paidActive) {
      return const SizedBox.shrink();
    } else if (isTrialPlan && !trialActivated) {
      title = 'Start your free trial';
      subtitle = 'Unlock daily check-ins, cycle tracking and your dashboard.';
      cta = 'Start free trial';
      icon = Icons.card_giftcard;
      accent = AppColors.primary;
      onCta = _startTrial;
    } else if (isTrialPlan) {
      final expired =
          !isActive || status == 'expired' || (days != null && days <= 0);
      if (!expired) {
        // Only nudge the user to upgrade during the final 10 days of the
        // trial; stay quiet while there is more than 10 days remaining.
        if (days == null || days > 10) return const SizedBox.shrink();
        title = '$days day${days == 1 ? '' : 's'} left in your free trial';
        subtitle = 'Upgrade before your trial ends to keep full access.';
      } else {
        title = 'Your free trial has ended';
        subtitle = 'Subscribe to keep full access to all features.';
      }
      cta = 'Upgrade';
      icon = Icons.workspace_premium_outlined;
      accent = expired ? AppColors.riskHigh : AppColors.primary;
      onCta = _openSubscription;
    } else {
      // Inactive paid plan (expired/cancelled).
      title = 'Your subscription has ended';
      subtitle = 'Renew to restore full access.';
      cta = 'Renew';
      icon = Icons.workspace_premium_outlined;
      accent = AppColors.riskHigh;
      onCta = _openSubscription;
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withOpacity(0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withOpacity(0.3)),
      ),
      child: Row(children: [
        Icon(icon, color: accent, size: 26),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w800, color: accent)),
            const SizedBox(height: 2),
            Text(subtitle,
                style: TextStyle(fontSize: 11.5, color: AppColors.textMedium)),
          ]),
        ),
        const SizedBox(width: 8),
        ElevatedButton(
          onPressed: _startingTrial ? null : onCta,
          style: ElevatedButton.styleFrom(
            backgroundColor: accent,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            // Compact CTA inside the banner Row: an infinite/full-width min
            // size here would blow up layout (and surface the ErrorWidget).
            minimumSize: const Size(0, 40),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            elevation: 0,
          ),
          child: _startingTrial
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white))
              : Text(cta,
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 13)),
        ),
      ]),
    );
  }

  Future<void> _loadLatestRmssd() async {
    try {
      // Passive Sensing saves to /rppg-v8/session while Measure HRV uses the
      // legacy /rppg/session — merge both history lists so the latest RMSSD
      // is found regardless of which endpoint (or the web app) recorded it.
      final results = await Future.wait([
        ApiService.getRppgSessions(),
        ApiService.getRppgV8Sessions(),
      ]);
      final sessions = <dynamic>[];
      for (final res in results) {
        if (!ApiService.isSuccess(res)) continue;
        final data = res['data'];
        if (data is List) {
          sessions.addAll(data);
        } else if (data is Map && data['sessions'] is List) {
          sessions.addAll(data['sessions'] as List);
        }
      }
      if (sessions.isEmpty) return;

      Map<String, dynamic>? latest;
      DateTime? latestAt;
      for (final s in sessions) {
        if (s is! Map) continue;
        final entry = Map<String, dynamic>.from(s);
        final tsStr = entry['created_at'] as String? ??
            entry['createdAt'] as String? ??
            entry['recorded_at'] as String? ??
            entry['capturedAt'] as String? ??
            entry['captured_at'] as String? ??
            entry['timestamp'] as String?;
        final ts = tsStr != null ? DateTime.tryParse(tsStr) : null;
        if (latest == null ||
            (ts != null && (latestAt == null || ts.isAfter(latestAt)))) {
          latest = entry;
          latestAt = ts;
        }
      }
      final rmssd = (latest?['rmssd'] as num?)?.toDouble() ??
          (latest?['rmssd_ms'] as num?)?.toDouble();
      if (mounted) {
        setState(() {
          _latestRmssd = rmssd;
          _latestRmssdAt = latestAt;
        });
      }
    } catch (e) {
      debugPrint('>>> _loadLatestRmssd error: $e');
    }
  }

  Future<void> _loadToolsCompletion() async {
    await syncToolLogsFromServer();
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();

    // Local completion timestamps are authoritative — the tools screens
    // persist them the instant a submission succeeds, so the dashboard
    // agrees immediately instead of flashing "Due" while the server catches
    // up (or if its response shape differs).
    DateTime? localMfg =
        DateTime.tryParse(prefs.getString('tool_done_mfg') ?? '');
    bool mfgDone = localMfg != null && now.difference(localMfg).inDays < 7;
    DateTime? mfgDate = mfgDone ? localMfg : null;

    try {
      final res = await ApiService.getMfg();
      if (ApiService.isSuccess(res)) {
        final raw = res['data'];
        final data = raw is Map<String, dynamic>
            ? raw
            : (raw is List && raw.isNotEmpty && raw.first is Map)
                ? Map<String, dynamic>.from(raw.first as Map)
                : <String, dynamic>{};
        final dateStr = data['assessed_date'] as String? ??
            data['submitted_at'] as String? ??
            data['created_at'] as String?;
        final d = dateStr != null ? DateTime.tryParse(dateStr) : null;
        final serverDone = d != null && now.difference(d).inDays < 7;
        if (serverDone && (mfgDate == null || d!.isAfter(mfgDate))) {
          mfgDate = d;
          mfgDone = true;
          await prefs.setString('tool_done_mfg', d.toIso8601String());
        }
      }
    } catch (_) {}

    if (mounted)
      setState(() {
        _mfgLastDate = mfgDate;
        _mfgDone = mfgDone;
      });

    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      bool isToday(DateTime? d) =>
          d != null &&
          d.year == now.year &&
          d.month == now.month &&
          d.day == now.day;

      // Local source of truth first — the Daily Tools screen persists the
      // exact completion timestamp here, so the dashboard matches what the
      // tools screen shows.
      bool phq4 =
          isToday(DateTime.tryParse(prefs.getString('tool_done_phq4') ?? ''));
      bool sleep =
          isToday(DateTime.tryParse(prefs.getString('tool_done_sleep') ?? ''));

      if (!phq4 || !sleep) {
        final res = await ApiService.getCheckinSummary(ApiService.todayIso);
        if (ApiService.isSuccess(res)) {
          final d = (res['data'] as Map<String, dynamic>?) ?? {};
          phq4 = phq4 || d['phq4_item1'] != null;
          sleep = sleep ||
              d['sleep_quality'] != null ||
              d['sleep_satisfaction'] != null;
        }
      }
      if (!phq4 || !sleep) {
        final hist = await ApiService.getMoodHistory();
        if (ApiService.isSuccess(hist)) {
          final data = hist['data'];
          final logs = data is Map && data['logs'] is List
              ? data['logs'] as List
              : (data is List ? data : []);
          for (final e in logs) {
            if (e is! Map) continue;
            final entry = Map<String, dynamic>.from(e);
            final dateStr = entry['log_date'] ?? entry['logDate'];
            final d = dateStr is String ? DateTime.tryParse(dateStr) : null;
            if (d != null &&
                d.year == now.year &&
                d.month == now.month &&
                d.day == now.day) {
              phq4 = phq4 || entry['phq4_item1'] != null;
              sleep = sleep ||
                  entry['sleep_quality'] != null ||
                  entry['sleep_satisfaction'] != null;
            }
          }
        }
      }
      if (phq4 &&
          !isToday(
              DateTime.tryParse(prefs.getString('tool_done_phq4') ?? ''))) {
        await prefs.setString('tool_done_phq4', now.toIso8601String());
      }
      if (sleep &&
          !isToday(
              DateTime.tryParse(prefs.getString('tool_done_sleep') ?? ''))) {
        await prefs.setString('tool_done_sleep', now.toIso8601String());
      }
      if (mounted)
        setState(() {
          _phq4Done = phq4;
          _sleepDone = sleep;
        });
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final moodTs = prefs.getString('last_completed_at_mood');
      final focusTs = prefs.getString('last_completed_at_focus');
      bool isToday(String? s) {
        if (s == null) return false;
        final d = DateTime.tryParse(s);
        final now = DateTime.now();
        return d != null &&
            d.year == now.year &&
            d.month == now.month &&
            d.day == now.day;
      }

      if (mounted)
        setState(() {
          _moodDone = isToday(moodTs);
          _focusDone = isToday(focusTs);
          _moodLastAt = moodTs == null ? null : DateTime.tryParse(moodTs);
          _focusLastAt = focusTs == null ? null : DateTime.tryParse(focusTs);
        });
    } catch (_) {}
  }

  Future<void> _loadMoodCheckToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('mood_check_today');
      if (raw == null) {
        // Keep any server-supplied mood_valence from
        // GET /dashboard/today-summary/ (guide §8 priority).
        return;
      }
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final ts = DateTime.tryParse(data['timestamp'] as String? ?? '');
      final now = DateTime.now();
      final isToday = ts != null &&
          ts.year == now.year &&
          ts.month == now.month &&
          ts.day == now.day;
      if (mounted && _moodCheckValence == null) {
        setState(() {
          if (isToday) {
            _moodCheckValence = (data['valence'] as num?)?.toDouble();
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _openHrvCapture() async {
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
          builder: (_) => const RppgCaptureScreen(isOnboarding: false)),
    );
    if (result != null) {
      _loadLatestRmssd();
      _loadTodaySummary();
      _loadComprehensivePrediction();
      _loadAllPredictions();
    }
  }

  void _startComprehensivePoll() {
    _comprehensivePoll?.cancel();
    var ticks = 0;
    _comprehensivePoll = Timer.periodic(const Duration(seconds: 15), (t) {
      ticks++;
      if (!mounted || ticks > 4) {
        t.cancel();
        return;
      }
      _loadComprehensivePrediction(revalidate: false, silent: true);
    });
  }

  /// API guide §2.2: POST queues a fresh inference and returns the latest
  /// stored result straight away (stale-while-revalidate); the fresh result
  /// is then picked up by polling GET for ~60 s.
  Future<void> _loadComprehensivePrediction(
      {bool revalidate = true, bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loadingComprehensive = _comprehensiveLastUpdated == null &&
            _riskTier == 'pending' &&
            _perDiseaseScores.isEmpty;
        _comprehensiveError = null;
      });
    } else {
      _comprehensiveError = null;
    }
    try {
      Map<String, dynamic> comprehensiveResult = revalidate
          ? await ApiService.triggerComprehensivePrediction()
          : await ApiService.getComprehensivePrediction();
      if (!ApiService.isSuccess(comprehensiveResult) ||
          comprehensiveResult['data'] is! Map) {
        comprehensiveResult = await ApiService.getComprehensivePrediction();
      }
      final pcosResult = ApiService.isSuccess(comprehensiveResult)
          ? const <String, dynamic>{}
          : await ApiService.getPcosRiskScore();
      if (!mounted) return;
      if (revalidate) _startComprehensivePoll();

      if (ApiService.isSuccess(comprehensiveResult) &&
          comprehensiveResult['data'] is Map) {
        final data =
            Map<String, dynamic>.from(comprehensiveResult['data'] as Map);
        final unifiedRaw = data['unified_disease_scores'];
        final perDiseaseScores = unifiedRaw is Map && unifiedRaw.isNotEmpty
            ? Map<String, dynamic>.from(unifiedRaw)
            : ((data['per_disease_scores'] as Map<String, dynamic>?) ?? {});
        final rules = (data['clinical_rules_triggered'] as List?) ?? [];

        double finalScore =
            (data['final_risk_score'] as num?)?.toDouble() ?? _finalRiskScore;
        final pcosSpecific =
            (data['pcos_specific_score'] as num?)?.toDouble() ??
                _pcosSpecificScore;
        if (finalScore == 0.0 && pcosSpecific > 0.0) finalScore = pcosSpecific;

        DateTime? lastUpdated;
        final createdAt = data['computed_at'] as String? ??
            data['created_at'] as String? ??
            data['updatedAt'] as String?;
        if (createdAt != null) lastUpdated = DateTime.tryParse(createdAt);

        setState(() {
          _finalRiskScore = finalScore;
          _pcosSpecificScore = pcosSpecific;
          _riskTier = (data['risk_tier'] as String?) ?? _riskTier;
          _dataCompletenessPct =
              (data['data_completeness_pct'] as num?)?.toInt() ??
                  _dataCompletenessPct;
          if (perDiseaseScores.isNotEmpty)
            _perDiseaseScores = perDiseaseScores.map((k, v) {
              if (v is num) return MapEntry(k, v.toDouble());
              if (v is Map) {
                final score = (v['unified_score'] as num?)?.toDouble() ??
                    (v['score'] as num?)?.toDouble() ??
                    0.0;
                return MapEntry(k, score);
              }
              return MapEntry(k, 0.0);
            });
          final unified = data['unified_disease_scores'];
          _perDiseaseModels = {
            if (unified is Map)
              for (final e in unified.entries)
                if (e.value is Map &&
                    (e.value as Map)['contributing_models'] is num)
                  e.key.toString():
                      ((e.value as Map)['contributing_models'] as num).toInt(),
            for (final e in perDiseaseScores.entries)
              if (e.value is Map &&
                  (e.value as Map)['contributing_models'] is num)
                e.key: ((e.value as Map)['contributing_models'] as num).toInt()
          };
          final si = data['symptom_intensity_risks'];
          if (si is Map && si.isNotEmpty) {
            _compSymptomIntensity = Map<String, dynamic>.from(si);
          }
          final ap = data['all_predictions'];
          if (ap is Map && ap.isNotEmpty) {
            _allPredictions = Map<String, dynamic>.from(ap);
          }
          final rs = data['rppg_status'];
          if (rs is Map) _rppgStatus = Map<String, dynamic>.from(rs);
          final rr = data['rppg_risks'];
          if (rr is Map && rr.isNotEmpty) {
            _compRppgRisks = Map<String, dynamic>.from(rr);
          }
          _clinicalRulesTriggered = rules.cast<String>();
          _comprehensiveLastUpdated = lastUpdated ?? DateTime.now();
        });
      } else if (ApiService.isSuccess(pcosResult)) {
        final pcosData = (pcosResult['data'] as Map<String, dynamic>?) ?? {};
        setState(() {
          _finalRiskScore =
              (pcosData['risk_score'] as num?)?.toDouble() ?? _finalRiskScore;
          _riskTier = (pcosData['risk_tier'] as String?) ?? _riskTier;
          _dataCompletenessPct =
              (pcosData['data_completeness_pct'] as num?)?.toInt() ??
                  _dataCompletenessPct;
        });
      } else {
        if (_comprehensiveLastUpdated == null && _perDiseaseScores.isEmpty) {
          setState(() => _comprehensiveError =
              'Score not yet available. Complete check-ins to generate your risk score.');
        }
      }
    } catch (e) {
      debugPrint('>>> _loadComprehensivePrediction error: $e');
      if (mounted) {
        if (_comprehensiveLastUpdated == null && _perDiseaseScores.isEmpty) {
          setState(() => _comprehensiveError =
              'Could not load risk score. Pull to refresh.');
        }
      }
    } finally {
      if (mounted) setState(() => _loadingComprehensive = false);
    }
  }

  Future<void> _loadAllPredictions() async {
    if (_loadingPredictions) return;
    setState(() => _loadingPredictions = true);
    try {
      await Future.wait([
        _loadSymptomIntensity(),
        _loadMenstrualPredictions(),
        _loadRppgPredictions(),
        _loadMoodPredictions(),
      ]);
      if (_userSex != 'male' &&
          _moodPredictions != null &&
          _symptomIntensity != null) {
        if (!_moodPredictions!.containsKey('Dysmenorrhea') &&
            _symptomIntensity!.containsKey('Dysmenorrhea')) {
          _moodPredictions!['Dysmenorrhea'] =
              _symptomIntensity!['Dysmenorrhea'];
        }
      }
      if (mounted) {
        setState(() {
          // Mood predictions are filtered at render time instead (see
          // `_moodAnalysisSource`) so a late/stale `_userSex` can't wipe the
          // female-only mood scores before the section is built.
          _symptomIntensity = _maleFilter(_symptomIntensity);
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingPredictions = false);
    }
  }

  Future<void> _loadSymptomIntensity() async {
    try {
      final result = await ApiService.getLatestPrediction();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        const keyMap = {
          'infertility': 'Infertility',
          'dysmenorrhea': 'Dysmenorrhea',
          'pmdd': 'PMDD',
          'endometrial': 'Endometrial',
          't2d': 'T2D',
          'cvd': 'CVD',
        };
        final si = <String, dynamic>{};
        for (final e in keyMap.entries) {
          final v = data[e.key];
          if (v is Map && v['score'] != null) si[e.value] = v;
        }
        setState(() => _symptomIntensity = _maleFilter(si.isEmpty ? null : si));
      }
    } catch (_) {}
  }

  Future<void> _loadMenstrualPredictions() async {
    try {
      final result = await ApiService.runMenstrualPrediction();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() => _menstrualPredictions =
            _maleFilter((preds != null && preds.isNotEmpty) ? preds : null));
      }
    } catch (_) {}
  }

  Future<void> _loadRppgPredictions() async {
    try {
      final results = await Future.wait([
        ApiService.predictRppgMetabolicCardio(),
        ApiService.predictRppgStressReproductive(),
      ]);
      if (!mounted) return;

      final metaResult = results[0];
      final stressResult = results[1];

      if (ApiService.isSuccess(metaResult)) {
        final data = (metaResult['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() {
          _rppgMetabolic = (preds != null && preds.isNotEmpty) ? preds : null;
          _rppgMetabolicSessionCount = (data['session_count'] as num?)?.toInt();
          _rppgMetabolicUnavailable = false;
        });
      } else {
        setState(() {
          _rppgMetabolicUnavailable = true;
        });
      }

      if (ApiService.isSuccess(stressResult)) {
        final data = (stressResult['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() {
          _rppgStress = (preds != null && preds.isNotEmpty) ? preds : null;
          _rppgStressSessionCount = (data['session_count'] as num?)?.toInt();
          _rppgStressUnavailable = false;
        });
      } else {
        setState(() {
          _rppgStressUnavailable = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _rppgMetabolicUnavailable = true;
          _rppgStressUnavailable = true;
        });
      }
    }
  }

  Future<void> _loadMoodPredictions() async {
    try {
      final result = await ApiService.predictMentalHealth();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final raw = result['data'];
        final data = (raw is Map<String, dynamic>) ? raw : result;
        // The live backend has returned both `predictions` and `risk_scores`
        // for this endpoint (checkin.dart reads risk_scores); accept either.
        final scores = (data['predictions'] as Map?) ??
            (data['risk_scores'] as Map?) ??
            const {};
        // The breakdown grid only renders Map values — wrap bare numeric
        // scores so the Mood Analysis section isn't silently dropped.
        final normalized = <String, dynamic>{
          for (final e in scores.entries)
            e.key.toString(): e.value is Map
                ? Map<String, dynamic>.from(e.value as Map)
                : {'score': (e.value as num?)?.toDouble() ?? 0.0},
        };
        setState(() {
          // Keep the raw payload here. Sex filtering happens at render time
          // (`_moodAnalysisSource`) because `_userSex` may still be null (or
          // stale) while this request is in flight — filtering now could
          // silently drop a female user's PMDD / Dysmenorrhea / Infertility
          // scores and leave the Mood Analysis section empty.
          _moodPredictions = normalized.isNotEmpty ? normalized : null;
          _moodUnavailable = false;
        });
      } else {
        setState(() {
          _moodUnavailable = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _moodUnavailable = true);
    }
  }

  Future<void> _loadPassiveSensing() async {
    try {
      final res = await ApiService.getPassiveSensingSummary();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final data = res['data'] as Map<String, dynamic>?;
        setState(() => _passiveSensing = data);
      } else {
        debugPrint('>>> _loadPassiveSensing FAILED isSuccess check');
      }
    } catch (e, st) {
      debugPrint('>>> _loadPassiveSensing error: $e\n$st');
    }
  }

  Future<void> _triggerMLPipeline() async {
    try {
      await Future.wait([
        if (_userSex == 'female') ApiService.runMenstrualPrediction(),
        ApiService.predictMentalHealth(),
        ApiService.predictMetabolic(),
        ApiService.predictCardioNeuro(),
        ApiService.predictRppgMetabolicCardio(),
        ApiService.predictRppgStressReproductive(),
        ApiService.triggerComprehensivePrediction(),
      ]);
      await Future.wait([
        _loadComprehensivePrediction(),
        _loadAllPredictions(),
        _loadTodaySummary(),
      ]);
    } catch (_) {}
  }

  // ── build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        Expanded(
          child: SafeArea(
            bottom: false,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 16, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_greeting,
                                style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textDark),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(_displayName,
                                  style: TextStyle(
                                      fontSize: 28,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.textDark),
                                  maxLines: 1),
                            ),
                            if (_uniqueId.isNotEmpty)
                              Text(_uniqueId,
                                  style: const TextStyle(
                                      fontSize: 12,
                                      color: AppColors.primary,
                                      letterSpacing: 0.3,
                                      fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                          ]),
                    ),
                    const SizedBox(width: 8),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      NotificationBadge(
                          onTap: () => Navigator.pushNamed(
                              context, AppRoutes.notifications)),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () =>
                            Navigator.pushNamed(context, AppRoutes.profile),
                        child: CircleAvatar(
                          radius: 18,
                          backgroundColor: AppColors.primary,
                          child: Text(
                            _displayName.isNotEmpty
                                ? _displayName[0].toUpperCase()
                                : 'U',
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _refreshDashboard,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                    // ── Usual dashboard order: Gauge → Data Completeness +
                    // Check-in Streak → check-in / tool rows → predictions →
                    // Today's Summary.
                    child: Column(children: [
                      if (_missedYesterday) _missedBanner(),
                      if (_todayStatusError != null) _todayStatusErrorBanner(),
                      _subscriptionBanner(),
                      _buildComprehensiveGaugeCard(),
                      const SizedBox(height: 16),
                      SizedBox(
                          width: double.infinity,
                          child: _StatCard(
                              label: 'Data Completeness',
                              value: '$_completeness%',
                              sub: _completeness < 100
                                  ? 'incomplete'
                                  : 'All done!',
                              isCircle: true,
                              percent: _completeness / 100)),
                      const SizedBox(height: 12),
                      SizedBox(
                          width: double.infinity,
                          child: _StatCard(
                              label: 'Check-in Streak',
                              value: '$_streak/30',
                              sub: '',
                              streak: _streak)),
                      const SizedBox(height: 20),
                      _buildQuickActionsCard(context),
                      const SizedBox(height: 24),
                      _buildDownstreamDiseasesCard(),
                      const SizedBox(height: 20),
                      Align(
                          alignment: Alignment.centerLeft,
                          child: Text("Today's Summary",
                              style: AppTextStyles.sectionTitle)),
                      const SizedBox(height: 12),
                      _TodaySummaryCard(
                        morningStatus: _morningStatus,
                        eveningStatus: _eveningStatus,
                        loading: _loadingToday,
                        loadingSummary: _loadingSummary,
                        summary: _checkinSummary,
                        moodToday: _moodToday,
                        moodSeverity: _moodSeverity,
                        moodCheckValence: _moodCheckValence,
                        moodChronicStress: _moodChronicStress,
                        todayHrvRmssd: _todayHrvRmssd,
                        latestRmssd: _latestRmssd,
                        latestRmssdAt: _latestRmssdAt,
                        isMale: _userSex == 'male',
                        moodPredictions: _maleFilter(_moodPredictions),
                        rppgMetabolic: _rppgMetabolic,
                        rppgStress: _userSex == 'male' ? null : _rppgStress,
                        perDiseaseScores: Map<String, dynamic>.from(
                            (_maleFilter(Map<String, dynamic>.from(
                                    _perDiseaseScores.map((k, v) =>
                                        MapEntry(k, v as dynamic)))) ??
                                <String, dynamic>{})),
                      ),
                    ]),
                  ),
                ),
              ),
            ]),
          ),
        ),
        _buildBottomNav(context),
      ]),
    );
  }

  // ── gauge card ──────────────────────────────────────────────────────────

  Widget _buildComprehensiveGaugeCard() {
    if (_loadingComprehensive) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cardBorder)),
        child: Center(
            child: Column(children: [
          CircularProgressIndicator(color: AppColors.primary),
          SizedBox(height: 12),
          Text('Loading risk score…',
              style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ])),
      );
    }

    final displayScore = _finalRiskScore.clamp(0.0, 1.0);
    final tierColor = _tierColor(_riskTier);
    final isPending =
        _riskTier.toLowerCase() == 'pending' || displayScore == 0.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(children: [
        // Timer first, then the condition name on a single line.
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                decoration: BoxDecoration(
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.schedule, size: 14, color: AppColors.textMedium),
                  const SizedBox(width: 5),
                  Text(
                    isPending
                        ? '—'
                        : 'Updated ${_relativeTime(_comprehensiveLastUpdated)}',
                    style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMedium,
                        fontWeight: FontWeight.w700),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            // Scale the full condition name down instead of wrapping so it
            // always stays on a single line, even for long names like
            // "Polyendocrine Metabolic Ovarian Syndrome (PMOS)".
            SizedBox(
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  '${_riskScoreFullName} (${_riskConditionAbbr})',
                  style: AppTextStyles.cardTitle
                      .copyWith(fontSize: 17, height: 1.25),
                  maxLines: 1,
                  softWrap: false,
                ),
              ),
            ),
          ],
        ),
        if (_comprehensiveError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.warningAmber.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: AppColors.warningAmber.withOpacity(0.25))),
            child: Row(children: [
              const Icon(Icons.info_outline,
                  size: 14, color: AppColors.warningAmber),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(_comprehensiveError!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.warningAmber))),
            ]),
          ),
        ],
        const SizedBox(height: 12),
        SizedBox(
          height: 110,
          width: double.infinity,
          child: CustomPaint(painter: _GaugePainter(value: displayScore)),
        ),
        const SizedBox(height: 4),
        isPending
            ? Text('—',
                style: TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark))
            : Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: displayScore.toStringAsFixed(2),
                    style: TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textDark),
                  ),
                  TextSpan(
                    text: ' / 1.00',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textMedium),
                  ),
                ]),
              ),
        const SizedBox(height: 4),
        isPending
            ? Text('Complete check-ins to generate score',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textMedium))
            : Text.rich(TextSpan(children: [
                TextSpan(
                    text: 'Risk Tier: ',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
                TextSpan(
                    text: _riskTier,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: tierColor)),
              ])),
        if (!isPending && _riskInterpretation(_riskTier).isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              _riskInterpretation(_riskTier),
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 11.5, color: AppColors.textMedium, height: 1.4),
            ),
          ),
        ],
        if (_clinicalRulesTriggered.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
                color: AppColors.warningAmber.withOpacity(0.07),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: AppColors.warningAmber.withOpacity(0.25))),
            child: Row(children: [
              const Icon(Icons.warning_amber_outlined,
                  size: 14, color: AppColors.warningAmber),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Clinical rules triggered: ${_clinicalRulesTriggered.join(', ')}',
                  style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.warningAmber,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ]),
          ),
        ],
      ]),
    );
  }

  // ── Downstream Health Conditions Risk Status — categorized unified scores ──────
  //
  // Matches the web card exactly: one card, "Downstream Health Conditions Risk Status" header, then MENTAL HEALTH / METABOLIC HEALTH /
  // CARDIOVASCULAR & NEUROLOGICAL HEALTH / REPRODUCTIVE HEALTH sections,
  // each a grid of colored left-border cards with a severity badge, percent
  // and progress bar — sourced from the same per-healthCondition comprehensive
  // scores as web's unified_healthCondition_scores. Below the four sections sits the
  // "Click to check Downstream Health Conditions Breakdown" toggle that reveals the
  // per-source (Symptom Intensity / Menstrual Health / rPPG-HRV / Mood
  // Analysis) numbers web shows underneath.
  Widget _buildDownstreamDiseasesCard() {
    final categories = _healthConditionCategoriesFromComprehensive();
    final anyData = _perDiseaseScores.isNotEmpty;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.error_outline, color: AppColors.primary, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Downstream Health Conditions Risk Status',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark)),
          ),
        ]),
        const SizedBox(height: 14),

        if (!anyData)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(10)),
            child: Text(
              'Complete more check-ins to unlock your healthConditions risk breakdown.',
              style: AppTextStyles.smallText,
              textAlign: TextAlign.center,
            ),
          )
        else
          for (final cat in categories.entries) ...[
            if (cat.value.isNotEmpty) ...[
              Text(cat.key,
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textMedium,
                      letterSpacing: 0.6)),
              const SizedBox(height: 8),
              _diseaseCardGrid(cat.value),
              const SizedBox(height: 16),
            ],
          ],

        // Toggle → per-source breakdown (Symptom Intensity / Menstrual
        // Health / rPPG-HRV / Mood Analysis), matching web's "Click to check
        // Downstream Health Conditions Breakdown" expander.
        GestureDetector(
          onTap: () => setState(() => _breakdownExpanded = !_breakdownExpanded),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(30)),
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(_breakdownExpanded ? Icons.expand_less : Icons.expand_more,
                  color: Colors.white, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  _breakdownExpanded
                      ? 'Hide Downstream Health Conditions Breakdown'
                      : 'Click to check Downstream Health Conditions Breakdown',
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5),
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 2,
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.info_outline, color: Colors.white70, size: 14),
            ]),
          ),
        ),

        if (_breakdownExpanded) ...[
          const SizedBox(height: 16),
          _buildSourceBreakdown(),
        ],
      ]),
    );
  }

  /// Buckets the comprehensive per-healthCondition unified scores into the same
  /// four category headers web uses. Only healthConditions this app actually has a
  /// unified score for are shown — nothing is invented. The rPPG wellness
  /// domains (Sleep Quality / Focus & Memory / Mental Wellness / Mood
  /// Check) are part of the web's MENTAL HEALTH group, so when the latest
  /// passive-sensing regression has them they are included too.
  Map<String, List<MapEntry<String, double>>>
      _healthConditionCategoriesFromComprehensive() {
    List<MapEntry<String, double>> pick(List<String> keys) => keys
        .where((k) => _perDiseaseScores.containsKey(k))
        .map((k) => MapEntry(k, _perDiseaseScores[k]!))
        .toList();

    List<MapEntry<String, double>> wellness() {
      final v8 = _allPredictions?['rppg_v8'];
      if (v8 is Map) {
        final out = <MapEntry<String, double>>[];
        for (final k
            in _rppgV8DomainOrder.where(_rppgV8WellnessDomains.contains)) {
          final v = v8[k];
          final raw = v is Map ? (v['raw_score'] ?? v['score']) : v;
          if (raw is num) {
            final d = raw.toDouble();
            out.add(MapEntry(k, (d > 1 ? d / 100 : d).clamp(0.0, 1.0)));
          }
        }
        if (out.isNotEmpty) return out;
      }
      final regression =
          (_passiveSensing?['regression'] as Map<String, dynamic>?) ?? {};
      final out = <MapEntry<String, double>>[];
      for (final k
          in _rppgV8DomainOrder.where(_rppgV8WellnessDomains.contains)) {
        final v = regression[k];
        if (v is! Map) continue;
        double? raw;
        final ensemble = v['ensemble'];
        if (ensemble is num) raw = ensemble.toDouble();
        final preds = v['predictions'];
        if (raw == null && preds is Map && preds.isNotEmpty) {
          final first = preds.values.first;
          if (first is num) raw = first.toDouble();
        }
        if (raw == null) continue;
        out.add(MapEntry(k, (raw / 100).clamp(0.0, 1.0)));
      }
      return out;
    }

    List<MapEntry<String, double>> moodFallback(List<String> keys) {
      final out = <MapEntry<String, double>>[];
      for (final k in keys) {
        if (_perDiseaseScores.containsKey(k)) continue;
        final v = _moodPredictions?[k];
        num? raw;
        if (v is num) raw = v;
        if (v is Map) raw = (v['risk_score'] ?? v['score']) as num?;
        if (raw == null) continue;
        final d = raw.toDouble();
        out.add(MapEntry(k, (d > 1 ? d / 100 : d).clamp(0.0, 1.0)));
      }
      return out;
    }

    return {
      'MENTAL HEALTH': [
        ...wellness(),
        ...pick(['Anxiety', 'Depression']),
        ...moodFallback(['Anxiety', 'Depression']),
        ...pick(_userSex == 'male'
            ? ['ChronicStress', 'Stress']
            : ['ChronicStress', 'Stress', 'PMDD']),
      ],
      'METABOLIC HEALTH': pick(['T2D', 'Metabolic']),
      'CARDIOVASCULAR & NEUROLOGICAL HEALTH':
          pick(['CVD', 'Stroke', 'HeartFailure']),
      if (_userSex == 'male')
        'MALE ENDOCRINE-METABOLIC SYNDROME (MEMS)': pick([
          'PCOS',
          'Hypogonadism',
          'MAMH',
          'SexualDysfunction',
          'ProstateCancer',
          'Infertility',
        ])
      else
        // PCOS is a documented female unified_disease_scores key (API guide
        // §3.2) — it was missing here, so the card never rendered for women.
        'REPRODUCTIVE HEALTH':
            pick(['PCOS', 'Infertility', 'Endometrial', 'Dysmenorrhea']),
    };
  }

  static const Map<String, String> _healthConditionDisplayNames = {
    'ChronicStress': 'Chronic Stress',
    'Stress': 'Stress',
    'Anxiety': 'Anxiety',
    'Depression': 'Depression',
    'PMDD': 'PMDD',
    'T2D': 'Type 2 Diabetes',
    'Metabolic': 'Metabolic Syndrome',
    'CVD': 'Cardiovascular Health Condition',
    'Stroke': 'Stroke',
    'HeartFailure': 'Heart Failure',
    'Infertility': 'Infertility',
    'Endometrial': 'Endometrial Cancer',
    'Dysmenorrhea': 'Dysmenorrhea',
    'Sleep_Quality': 'Sleep Quality',
    'Focus_Memory': 'Focus & Memory',
    'Mental_Wellness': 'Mental Wellness',
    'Mood_Score': 'Mood Check',
    'Hypogonadism': 'Functional Hypogonadism',
    'MAMH': 'Metabolic Associated Male Hypogonadism',
    'SexualDysfunction': 'Sexual Dysfunction',
    'ProstateCancer': 'Prostate Condition',
  };

  String _conditionName(String key) {
    if (_userSex == 'male') {
      if (key == 'PCOS') return 'Metabolic Phenotype';
      if (key == 'Infertility') return 'Male Subfertility';
    } else if (key == 'PCOS') {
      return 'PCOS';
    }
    return _healthConditionDisplayNames[key] ?? key;
  }

  // ── rPPG V8 "regression" domain rendering — matches the web dashboard's
  // "rPPG / HRV Passive Sensing" card exactly. CONFIRMED against a real
  // POST /rppg-v8/predict response: there is NO "risk" key in the payload
  // (data keys are: regression, mood_check, feature_vector, nSessions).
  // All 10 web card values come straight out of `regression[key].ensemble`,
  // already on a 0-100 scale — verified value-for-value against the web
  // screenshots (e.g. Mood_Score ensemble 72.84 == "Mood Check 72.84%").
  static const List<String> _rppgV8DomainOrder = [
    'Mood_Score',
    'Infertility_Reproductive_Risk',
    'Focus_Memory',
    'Heart_Failure_Alert_Score',
    'Sleep_Quality',
    'Chronic_Stress_Severity',
    'Mental_Wellness',
    'T2D_Metabolic_Risk_Index',
    'Metabolic_Syndrome_Risk',
    'Cardiovascular_Risk_Score',
  ];

  static const Set<String> _rppgV8WellnessDomains = {
    'Mood_Score',
    'Focus_Memory',
    'Sleep_Quality',
    'Mental_Wellness',
  };

  static const Map<String, String> _rppgV8DisplayNames = {
    'Mood_Score': 'Mood Check',
    'Focus_Memory': 'Focus & Memory',
    'Sleep_Quality': 'Sleep Quality',
    'Mental_Wellness': 'Mental Wellness',
    'Infertility_Reproductive_Risk': 'Infertility',
    'Heart_Failure_Alert_Score': 'Heart Failure',
    'Chronic_Stress_Severity': 'Chronic Stress',
    'T2D_Metabolic_Risk_Index': 'Type 2 Diabetes',
    'Metabolic_Syndrome_Risk': 'Metabolic Syndrome',
    'Cardiovascular_Risk_Score': 'Cardiovascular Health Condition',
  };

  String _rppgV8DisplayName(String key) {
    if (key == 'Infertility_Reproductive_Risk' && _userSex == 'male') {
      return 'Male Subfertility';
    }
    return _rppgV8DisplayNames[key] ?? key;
  }

  // Wellness-domain scores are "the higher the better" (Mood/Focus/Sleep/
  // Mental Wellness), so they need their own label scale distinct from the
  // healthCondition-severity scale (Minimal/Mild/Moderate/Severe/Extreme) used for
  // the other 6 domains.
  static String _wellnessLabel(double score) {
    if (score >= 80) return 'Excellent';
    if (score >= 60) return 'Good';
    if (score >= 40) return 'Fair';
    if (score >= 20) return 'Low';
    return 'Poor';
  }

  // 2 cards per row so labels and numbers stay large enough to read on
  // every screen size.
  Widget _diseaseCardGrid(List<MapEntry<String, double>> entries) {
    const perRow = 2;
    final rows = <Widget>[];
    for (int i = 0; i < entries.length; i += perRow) {
      final chunk = entries.sublist(i, math.min(i + perRow, entries.length));
      rows.add(IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (int j = 0; j < chunk.length; j++) ...[
            Expanded(
              child: _DiseaseScoreCard(
                label: _conditionName(chunk[j].key),
                score: chunk[j].value,
                wellness: _rppgV8WellnessDomains.contains(chunk[j].key),
                healthIndices: _perDiseaseModels[chunk[j].key] ?? 1,
              ),
            ),
            if (j < chunk.length - 1) const SizedBox(width: 10),
          ],
          for (int k = chunk.length; k < perRow; k++) ...[
            const SizedBox(width: 10),
            const Expanded(child: SizedBox()),
          ],
        ]),
      ));
      if (i + perRow < entries.length) rows.add(const SizedBox(height: 10));
    }
    return Column(children: rows);
  }

  // ── per-source breakdown (Symptom Intensity / Menstrual Health / rPPG /
  // Mood Analysis) — the same live data the old panel used, now styled as
  // plain percentage cards (no bars) grouped under source headers, matching
  // web's expanded "Downstream Health Conditions Breakdown" section.
  // The rPPG / HRV Passive Sensing block renders the latest V8 session
  // metrics (flat key → percentage map) straight from getPassiveSensingSummary().
  Widget _passiveSensingSection() {
    final regressionMap =
        (_passiveSensing?['regression'] as Map<String, dynamic>?) ?? {};
    final nSessions = _passiveSensing?['nSessions'] as int? ?? 0;

    // Only render domains the backend actually scored — nothing invented.
    final available = _rppgV8DomainOrder.where((k) {
      final v = regressionMap[k];
      return v is Map && (v['ensemble'] != null || v['predictions'] != null);
    }).toList();
    if (available.isEmpty) return const SizedBox.shrink();

    const wellnessColor = Color(0xFF3A7BD5);
    const healthConditionColor = Color(0xFFB8860B);

    double? valueFor(Map m) {
      final ensemble = m['ensemble'];
      if (ensemble is num) return ensemble.toDouble();
      final preds = m['predictions'];
      if (preds is Map && preds.isNotEmpty) {
        final first = preds.values.first;
        if (first is num) return first.toDouble();
      }
      return null;
    }

    Widget cell(String key) {
      final m = regressionMap[key] as Map;
      final score = valueFor(m) ?? 0.0;
      // Keep the backend's precision instead of rounding — matches the
      // web card exactly (e.g. "72.84%", not "73%").
      final pctText = score.clamp(0, 100).toStringAsFixed(2);
      final isWellness = _rppgV8WellnessDomains.contains(key);
      final label = isWellness
          ? _wellnessLabel(score)
          : ApiService.getSeverityLevel((score / 100).clamp(0.0, 1.0));
      // Health-condition cards take the severity colour; wellness domains
      // keep their own accent.
      final accent =
          isWellness ? wellnessColor : ApiService.getSeverityColor(label);
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
          decoration: BoxDecoration(
              color: accent.withOpacity(isWellness ? 0.08 : 0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: accent.withOpacity(0.25))),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(_rppgV8DisplayName(key),
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textDark),
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            const SizedBox(height: 6),
            Text('$pctText%',
                style: TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w800, color: accent)),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w600, color: accent)),
          ]),
        ),
      );
    }

    final rows = <Widget>[];
    for (int i = 0; i < available.length; i += 2) {
      final a = available[i];
      final b = i + 1 < available.length ? available[i + 1] : null;
      rows.add(IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          cell(a),
          const SizedBox(width: 8),
          if (b != null) cell(b) else const Expanded(child: SizedBox()),
        ]),
      ));
      if (i + 2 < available.length) rows.add(const SizedBox(height: 8));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.camera_alt_outlined,
              size: 16, color: Color(0xFF3A7BD5)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('HRV Passive Sensing',
                style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Text('$nSessions sessions',
              style: const TextStyle(
                  fontSize: 11.5,
                  color: AppColors.primary,
                  fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 10),
        ...rows,
      ]),
    );
  }

  /// Symptom Intensity from the latest prediction, falling back to the
  /// comprehensive endpoint's `symptom_intensity_risks` (T2D, CVD) — the
  /// same source the web breakdown uses.
  Map<String, dynamic>? _symptomIntensitySource() {
    final out = <String, dynamic>{...?_symptomIntensity};
    _compSymptomIntensity?.forEach((k, v) {
      final key = k == 'Type2Diabetes' ? 'T2D' : k;
      if (out.containsKey(key)) return;
      if (v is num) out[key] = {'score': v.toDouble()};
      if (v is Map) out[key] = Map<String, dynamic>.from(v);
    });
    return out.isEmpty ? null : _maleFilter(out);
  }

  /// One model layer from `all_predictions` (API guide §3.6), without `_meta`.
  Map<String, dynamic>? _ap(String layer, [String? sub]) {
    dynamic v = _allPredictions?[layer];
    if (sub != null) v = v is Map ? v[sub] : null;
    if (v is! Map) return null;
    final out = Map<String, dynamic>.from(v)
      ..removeWhere((k, val) => k.startsWith('_') || val is! Map);
    return out.isEmpty ? null : _maleFilter(out);
  }

  Map<String, dynamic>? _hrvReproductive() {
    final rep = _ap('rppg', 'reproductive');
    final flatInf = _ap('rppg')?['Infertility'];
    final out = <String, dynamic>{
      ...?rep,
      if (rep == null && flatInf is Map) 'Infertility': flatInf,
      if (rep == null && flatInf is! Map && _rppgStress != null)
        ..._rppgStress!,
    }..remove('Stress');
    return out.isEmpty ? null : out;
  }

  /// Mood Analysis source — merges the comprehensive `mood` layer with
  /// POST /mood/predict/mental-health, normalizes bare numeric scores into
  /// maps, and applies sex filtering at render time. Female users keep PMDD /
  /// Dysmenorrhea / Infertility_Mood (with the symptom-intensity Dysmenorrhea
  /// score folded in), while male users never see female-only keys.
  ///
  /// Filtering here rather than at load time is what keeps the female
  /// dashboard's Mood Analysis section populated: `_userSex` may still be
  /// null when the prediction request completes.
  Map<String, dynamic>? _moodAnalysisSource() {
    final out = <String, dynamic>{};

    void add(String key, dynamic value) {
      if (out.containsKey(key)) return;
      if (value is Map) {
        out[key] = Map<String, dynamic>.from(value);
      } else if (value is num) {
        out[key] = {'risk_score': value.toDouble()};
      }
    }

    // Read the comprehensive mood layer raw (not via `_ap`, which drops
    // numeric values) so bare scores are normalized by `add` instead of
    // silently disappearing.
    final comprehensiveMood = _allPredictions?['mood'];
    if (comprehensiveMood is Map) {
      comprehensiveMood.forEach((k, v) {
        final key = k.toString();
        if (!key.startsWith('_')) add(key, v);
      });
    }
    _moodPredictions?.forEach(add);
    if (_userSex != 'male') {
      final rawSymptom = _allPredictions?['symptom'];
      final rawDys = rawSymptom is Map ? rawSymptom['Dysmenorrhea'] : null;
      final dys = _symptomIntensity?['Dysmenorrhea'] ?? rawDys;
      if (dys != null) add('Dysmenorrhea', dys);
    }

    // Core mental-health scores first, then the female-specific ones.
    const order = [
      'Anxiety',
      'Depression',
      'ChronicStress',
      'PMDD',
      'Dysmenorrhea',
      'Infertility_Mood',
    ];
    final ordered = <String, dynamic>{};
    for (final k in order) {
      if (out.containsKey(k)) ordered[k] = out[k];
    }
    // Any additional keys the backend returns still render.
    for (final e in out.entries) {
      if (!ordered.containsKey(e.key)) ordered[e.key] = e.value;
    }
    return _maleFilter(ordered.isEmpty ? null : ordered);
  }

  String? _rppgPendingText(String statusKey) {
    final st = _rppgStatus?[statusKey];
    if (st is! Map || st['status'] != 'pending') return null;
    final cur = st['current_span_days'], req = st['required_span_days'];
    if (cur is num && req is num) return '${cur.toInt()}/${req.toInt()} days';
    return st['message']?.toString() ?? 'Pending';
  }

  /// HRV metabolic & cardio predictions with Stress added alongside them.
  Map<String, dynamic>? _hrvMetabolicWithStress() {
    // all_predictions.rppg is nested ({metabolic, reproductive}) per the
    // guide, but the live backend currently returns it flat.
    final apMet = _ap('rppg', 'metabolic') ?? _ap('rppg');
    if (apMet != null) {
      final out = <String, dynamic>{
        for (final k in const ['CVD', 'T2D', 'Metabolic', 'HeartFailure'])
          if (apMet[k] is Map) k: apMet[k],
      };
      final st = (_ap('rppg', 'reproductive') ?? apMet)['Stress'];
      if (st is Map) out['Stress'] = st;
      if (out.isNotEmpty) return out;
    }
    final out = <String, dynamic>{...?_rppgMetabolic};
    if (out.isEmpty) {
      final m = _compRppgRisks?['metabolic'];
      if (m is Map) {
        m.forEach((k, v) {
          if (v is num) out[k.toString()] = {'risk_score': v.toDouble()};
        });
      }
    }
    dynamic stress = _rppgStress?['Stress'];
    stress ??= (_compRppgRisks?['reproductive'] is Map)
        ? (_compRppgRisks!['reproductive'] as Map)['Stress']
        : null;
    if (stress is num) stress = {'risk_score': stress.toDouble()};
    if (stress is Map) out['Stress'] = stress;
    return out.isEmpty ? null : out;
  }

  Widget _buildSourceBreakdown() {
    if (_loadingPredictions &&
        _symptomIntensity == null &&
        _menstrualPredictions == null &&
        _rppgMetabolic == null &&
        _rppgStress == null &&
        _moodPredictions == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child:
            Center(child: CircularProgressIndicator(color: AppColors.primary)),
      );
    }

    Widget section(
        String title, IconData icon, Color color, Map<String, dynamic>? source,
        {String scoreKey = 'score', String? pending}) {
      if ((source == null || source.isEmpty) && pending != null) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark)),
            ),
            Text('Pending · $pending',
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w700, color: color)),
          ]),
        );
      }
      if (source == null || source.isEmpty) return const SizedBox.shrink();
      final entries = source.entries.where((e) => e.value is Map).toList();
      if (entries.isEmpty) return const SizedBox.shrink();

      final rows = <Widget>[];
      for (int i = 0; i < entries.length; i += 2) {
        final a = entries[i];
        final b = i + 1 < entries.length ? entries[i + 1] : null;
        Widget cell(MapEntry<String, dynamic> e) {
          final m = e.value as Map;
          final raw = (m[scoreKey] ?? m['risk_score'] ?? m['score']);
          final score = (raw is num) ? raw.toDouble() : 0.0;
          final pct = score > 1
              ? score.round().clamp(0, 100)
              : (score * 100).round().clamp(0, 100);
          final sev = ApiService.getSeverityLevel((pct / 100).clamp(0.0, 1.0));
          final accent = ApiService.getSeverityColor(sev);
          return Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
              decoration: BoxDecoration(
                  color: accent.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: accent.withOpacity(0.25))),
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(_conditionName(e.key),
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textDark),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 6),
                    Text('$pct%',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: accent)),
                    const SizedBox(height: 2),
                    Text(sev,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: accent)),
                  ]),
            ),
          );
        }

        rows.add(IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            cell(a),
            const SizedBox(width: 8),
            if (b != null) cell(b) else const Expanded(child: SizedBox()),
          ]),
        ));
        if (i + 2 < entries.length) rows.add(const SizedBox(height: 8));
      }

      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 10),
          ...rows,
        ]),
      );
    }

    final children = <Widget>[
      _passiveSensingSection(),
      section('Symptom Intensity', Icons.assignment_turned_in_outlined,
          const Color(0xFF2E8B7A), _ap('symptom') ?? _symptomIntensitySource(),
          scoreKey: 'risk_score'),
      if (_userSex != 'male')
        section(
            'Menstrual Health',
            Icons.favorite_outline,
            const Color(0xFF7B5EA7),
            _ap('menstrual') ?? _maleFilter(_menstrualPredictions),
            scoreKey: 'risk_score'),
      section(
          'Heart Rate Variability — Metabolic, Cardio & Stress',
          Icons.monitor_heart_outlined,
          const Color(0xFF3A7BD5),
          _hrvMetabolicWithStress(),
          scoreKey: 'risk_score',
          pending: _rppgPendingText('metabolic_cardio')),
      if (_userSex != 'male')
        section(
            'Heart Rate Variability — Reproductive',
            Icons.monitor_heart_outlined,
            const Color(0xFF3A7BD5),
            _hrvReproductive(),
            scoreKey: 'risk_score',
            pending: _rppgPendingText('stress_reproductive')),
      section('Mood Analysis', Icons.psychology_alt_outlined,
          const Color(0xFF9C6ADE), _moodAnalysisSource(),
          scoreKey: 'risk_score', pending: 'Log mood for 3+ days'),
      section('Lab Uploads', Icons.science_outlined, const Color(0xFF0E8A6D),
          _ap('lab'),
          scoreKey: 'risk_score'),
    ];
    final visible = children.where((w) => w is! SizedBox).toList();

    if (visible.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10)),
        child: Text(
          'No source data yet. Complete check-ins, log a cycle, or capture HRV to see the breakdown.',
          style: AppTextStyles.smallText,
          textAlign: TextAlign.center,
        ),
      );
    }
    return Column(children: children);
  }

  // ── quick actions — plain list card matching web exactly ──────────────────

  static String _fmtLeft(Duration d) {
    if (d.isNegative) d = Duration.zero;
    if (d.inDays >= 1) return '${d.inDays}d ${d.inHours % 24}h';
    if (d.inHours >= 1) return '${d.inHours}h ${d.inMinutes % 60}m';
    return '${math.max(1, d.inMinutes)}m';
  }

  Duration get _untilMidnight {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + 1).difference(now);
  }

  String get _weeklyTimer {
    if (_mfgDone && _mfgLastDate != null) {
      final next = _mfgLastDate!.add(const Duration(days: 7));
      return 'Done · next in ${_fmtLeft(next.difference(DateTime.now()))}';
    }
    return 'Due now';
  }

  String get _dailyTimer => (_phq4Done && _sleepDone)
      ? 'Done · resets in ${_fmtLeft(_untilMidnight)}'
      : 'Due · closes in ${_fmtLeft(_untilMidnight)}';

  String get _continuousTimer {
    final now = DateTime.now();
    Duration? left(DateTime? last, Duration cd) {
      if (last == null) return null;
      final r = last.add(cd).difference(now);
      return r.isNegative ? null : r;
    }

    final mood = left(_moodLastAt, const Duration(hours: 4));
    final focus = left(_focusLastAt, const Duration(hours: 1));
    if (mood == null || focus == null) {
      return 'Due now';
    }
    final next = mood < focus ? mood : focus;
    return 'Done · next due in ${_fmtLeft(next)}';
  }

  Widget _buildQuickActionsCard(BuildContext context) {
    Widget row({
      required IconData icon,
      required Color iconColor,
      required String label,
      required String subtitle,
      required bool done,
      required VoidCallback onTap,
      bool highlight = false,
      String? status,
    }) =>
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: highlight
                ? AppColors.primary.withOpacity(0.07)
                : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: highlight
                    ? AppColors.primary.withOpacity(0.3)
                    : AppColors.cardBorder),
          ),
          child: ToolStatusRow(
            icon: icon,
            iconColor: iconColor,
            label: label,
            subtitle: subtitle,
            done: done,
            onTap: onTap,
            status: status,
          ),
        );

    final rows = <Widget>[
      row(
        icon: Icons.wb_sunny_outlined,
        iconColor: Colors.orange,
        label: 'Morning Check-In',
        subtitle: _morningStatus == 'complete'
            ? 'Done · Opens 5:00 AM – closes 12:00 PM'
            : 'Opens 5:00 AM – closes 12:00 PM',
        done: _morningStatus == 'complete',
        onTap: () => Navigator.pushNamed(context, AppRoutes.morningCheckin),
      ),
      // Evening Check-In stays visible even after it is completed so it can
      // always be found again (it previously disappeared).
      row(
        icon: Icons.nightlight_round,
        iconColor: AppColors.primary,
        label: 'Evening Check-In',
        subtitle: _eveningStatus == 'complete'
            ? 'Done · Opens 12:00 PM – closes 11:59 PM'
            : 'Opens 12:00 PM – closes 11:59 PM',
        done: _eveningStatus == 'complete',
        onTap: () => Navigator.pushNamed(context, AppRoutes.eveningCheckin),
      ),
      if (_userSex?.toLowerCase() == 'female')
        row(
          icon: Icons.calendar_today_outlined,
          iconColor: const Color(0xFF9C27B0),
          label: 'Period Tracking',
          subtitle: 'Length of cycle · CLV · Total Menses Score',
          done: false,
          onTap: () => Navigator.pushNamed(context, AppRoutes.periodLog),
        ),
      row(
        icon: Icons.checklist_rtl_outlined,
        iconColor: const Color(0xFFEF6C00),
        label: 'Daily Check-In',
        subtitle: 'Daily · Mental Wellness · Sleep Quality',
        done: _phq4Done && _sleepDone,
        status: _dailyTimer,
        onTap: () => Navigator.pushNamed(context, AppRoutes.dailyTools),
      ),
      row(
        icon: Icons.bolt_outlined,
        iconColor: const Color(0xFF7B5EA7),
        label: 'Daily Continuous Check-In',
        subtitle: 'Hourly & 4-hourly tracking',
        done: _continuousTimer.startsWith('Done'),
        status: _continuousTimer,
        onTap: () => Navigator.pushNamed(context, AppRoutes.continuousTools),
      ),
      row(
        icon: Icons.content_cut_outlined,
        iconColor: const Color(0xFF1565C0),
        label: _userSex == 'male' ? 'Androgenic Hair Pattern' : 'Weekly Tools',
        subtitle: _userSex == 'male'
            ? 'Weekly · Hair pattern & PHQ-4'
            : 'Weekly · Hirsutism (mFG) & PHQ-4',
        done: _mfgDone,
        status: _weeklyTimer,
        onTap: () => Navigator.pushNamed(context, AppRoutes.weeklyTools),
      ),
      row(
        icon: Icons.sensors,
        iconColor: const Color(0xFFE53E7A),
        label: 'Measure HRV Passive Sensing',
        subtitle:
            'rPPG Passive Sensing (Capture Raw rPPG Signals - More than 18 physiological metrics)',
        done: false,
        highlight: true,
        onTap: () => Navigator.pushNamed(context, AppRoutes.sensor),
      ),
      row(
        icon: Icons.favorite_border,
        iconColor: const Color(0xFFE53E7A),
        label: 'Measure HRV',
        subtitle: _latestRmssd != null
            ? 'Last RMSSD ${_latestRmssd!.toStringAsFixed(0)} ms'
            : 'Capture heart rate variability',
        done: _hrvDoneToday,
        onTap: _openHrvCapture,
      ),
      row(
        icon: Icons.show_chart,
        iconColor: AppColors.riskLow,
        label: 'Risk Trends',
        subtitle: 'View your history',
        done: false,
        onTap: () => Navigator.pushNamed(context, AppRoutes.riskTrend),
      ),
    ];

    return Column(children: [
      for (var i = 0; i < rows.length; i++) ...[
        rows[i],
        if (i < rows.length - 1) const SizedBox(height: 10),
      ],
    ]);
  }

  // ── misc widgets ──────────────────────────────────────────────────────────

  Widget _missedBanner() => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppColors.warningAmber.withOpacity(0.10),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
        child: const Row(children: [
          Icon(Icons.warning_amber_outlined,
              size: 16, color: AppColors.warningAmber),
          SizedBox(width: 8),
          Expanded(
              child: Text(
            'You missed a check-in yesterday. Keep your streak going today!',
            style: TextStyle(fontSize: 13, color: AppColors.warningAmber),
          )),
        ]),
      );

  // FIX: new banner — surfaces the case where _loadTodayStatus threw
  // (typically the Render cold-start TLS handshake errors) instead of
  // leaving completeness/streak silently stuck with no explanation.
  Widget _todayStatusErrorBanner() => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppColors.riskHigh.withOpacity(0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.riskHigh.withOpacity(0.3))),
        child: Row(children: [
          const Icon(Icons.wifi_off_outlined,
              size: 16, color: AppColors.riskHigh),
          const SizedBox(width: 8),
          Expanded(
              child: Text(
            _todayStatusError!,
            style: const TextStyle(fontSize: 13, color: AppColors.riskHigh),
          )),
          TextButton(
            onPressed: _dashboardRefresh == null ? _refreshDashboard : null,
            style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            child: Text(_dashboardRefresh == null ? 'Retry' : 'Refreshing…',
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.riskHigh)),
          ),
        ]),
      );

  Widget _buildBottomNav(BuildContext context) => SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              border: Border(top: BorderSide(color: AppColors.cardBorder))),
          child: Row(children: [
            _NavItem(
                icon: Icons.home_outlined,
                label: 'Home',
                active: true,
                onTap: () {}),
            if (_userSex?.toLowerCase() == 'female')
              _NavItem(
                  icon: Icons.calendar_month_outlined,
                  label: 'Cycle',
                  onTap: () =>
                      Navigator.pushNamed(context, AppRoutes.cycleCalendar)),
            _NavItem(
                icon: Icons.chat_outlined,
                label: 'Messages',
                onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const ConversationsListScreen()))),
            _NavItem(
                icon: Icons.bar_chart_outlined,
                label: 'Results',
                onTap: () => Navigator.pushNamed(context, AppRoutes.riskScore)),
            _NavItem(
                icon: Icons.person_outline,
                label: 'Profile',
                onTap: () => Navigator.pushNamed(context, AppRoutes.profile)),
          ]),
        ),
      );
}

// ─── Health Condition score card (left-color-border + badge + % + bar) ─────────────────
// Sized to fit 4-across without overflow: tighter padding, smaller fonts,
// badge wrapped in FittedBox, and the progress bar moved below the percent
// instead of sitting beside it.

class _DiseaseScoreCard extends StatelessWidget {
  final String label;
  final double score;
  final bool wellness;
  final int healthIndices;
  const _DiseaseScoreCard(
      {required this.label,
      required this.score,
      this.wellness = false,
      this.healthIndices = 1});

  static const _green = Color(0xFF2E7D32);
  static const _blue = Color(0xFF1E6FD9);
  static const _orange = Color(0xFFEF6C00);
  static const _red = Color(0xFFD32F2F);
  static const _darkRed = Color(0xFF8E1B1B);

  String get _severity {
    if (wellness) {
      if (score >= 0.80) return 'Excellent';
      if (score >= 0.60) return 'Good';
      if (score >= 0.40) return 'Fair';
      if (score >= 0.20) return 'Low';
      return 'Poor';
    }
    if (score < 0.20) return 'Minimal';
    if (score < 0.40) return 'Mild';
    if (score < 0.60) return 'Moderate';
    if (score < 0.80) return 'Severe';
    return 'Extreme';
  }

  Color get _color {
    switch (_severity) {
      case 'Excellent':
      case 'Good':
      case 'Minimal':
        return _green;
      case 'Mild':
        return _blue;
      case 'Fair':
      case 'Moderate':
        return _orange;
      case 'Low':
      case 'Severe':
        return _red;
      default:
        return _darkRed;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pct = (score * 100).round().clamp(0, 100);
    final c = _color;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: c.withOpacity(0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: c, width: 4)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark,
                height: 1.2),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
        const SizedBox(height: 6),
        Row(children: [
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: c, borderRadius: BorderRadius.circular(20)),
                child: Text(_severity,
                    style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('$pct%',
              style: TextStyle(
                  fontSize: 18, fontWeight: FontWeight.w800, color: c)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: score.clamp(0.0, 1.0),
            minHeight: 5,
            backgroundColor: c.withOpacity(0.15),
            valueColor: AlwaysStoppedAnimation<Color>(c),
          ),
        ),
        const SizedBox(height: 6),
        Text('$healthIndices-HIndices',
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textMedium)),
      ]),
    );
  }
}

class _QuickActionRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title, subtitle;
  final bool highlighted;
  // null   → no status indicator at all (e.g. Measure HRV, Risk Trends)
  // false  → orange "due" dot (tool group not yet fully completed)
  // true   → green check (tool group fully completed for its window)
  final bool? done;
  final VoidCallback onTap;
  const _QuickActionRow({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.highlighted = false,
    this.done,
  });

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          color: highlighted
              ? AppColors.riskLow.withOpacity(0.06)
              : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                  color: iconColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(title,
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textDark),
                            overflow: TextOverflow.ellipsis),
                      ),
                      if (done == false) ...[
                        const SizedBox(width: 6),
                        Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                                color: AppColors.warningAmber,
                                shape: BoxShape.circle)),
                      ] else if (done == true) ...[
                        const SizedBox(width: 6),
                        const Icon(Icons.check_circle,
                            size: 15, color: AppColors.riskLow),
                      ],
                    ]),
                    const SizedBox(height: 2),
                    Text(subtitle,
                        style: TextStyle(
                            fontSize: 12.5, color: AppColors.textMedium),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis),
                  ]),
            ),
            const SizedBox(width: 8),
            Icon(Icons.chevron_right, size: 20, color: AppColors.textLight),
          ]),
        ),
      );
}

// ─── Gauge painter / stat cards ─────────────────────────────────────────────

class _GaugePainter extends CustomPainter {
  final double value;
  const _GaugePainter({required this.value});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2, cy = size.height - 10;
    const r = 90.0, stroke = 14.0;

    canvas.drawArc(
        Rect.fromCircle(center: Offset(cx, cy), radius: r),
        math.pi,
        math.pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = AppColors.progressBg);

    final zones = [
      (0.25, const Color(0xFF4CAF50)),
      (0.25, const Color(0xFFFFC107)),
      (0.25, const Color(0xFFFF7043)),
      (0.25, const Color(0xFFF44336)),
    ];
    double start = 0;
    for (final z in zones) {
      canvas.drawArc(
          Rect.fromCircle(center: Offset(cx, cy), radius: r),
          math.pi + start * math.pi,
          z.$1 * math.pi,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.butt
            ..color = z.$2);
      start += z.$1;
    }

    final na = math.pi + value.clamp(0.0, 1.0) * math.pi;
    final nx = cx + (r - 4) * math.cos(na);
    final ny = cy + (r - 4) * math.sin(na);
    canvas.drawLine(
        Offset(cx, cy),
        Offset(nx, ny),
        Paint()
          ..color = const Color(0xFF1F2A2A)
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round);
    canvas.drawLine(
        Offset(cx, cy),
        Offset(nx, ny),
        Paint()
          ..color = Colors.white
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round);
    canvas.drawCircle(
        Offset(cx, cy), 6, Paint()..color = const Color(0xFF1F2A2A));
    canvas.drawCircle(Offset(cx, cy), 4, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_GaugePainter old) => old.value != value;
}

class _StatCard extends StatelessWidget {
  final String label, value, sub;
  final bool isCircle;
  final double percent;
  final int streak;
  const _StatCard(
      {required this.label,
      required this.value,
      required this.sub,
      this.isCircle = false,
      this.percent = 0,
      this.streak = 0});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: isCircle
            ? Row(children: [
                SizedBox(
                    width: 44,
                    height: 44,
                    child:
                        CustomPaint(painter: _CirclePainter(percent: percent))),
                SizedBox(width: 10),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(label,
                          style: AppTextStyles.smallText.copyWith(
                              color: AppColors.textDark,
                              fontWeight: FontWeight.w700),
                          overflow: TextOverflow.ellipsis),
                      SizedBox(height: 2),
                      Text(value,
                          style: AppTextStyles.smallText.copyWith(
                              color: AppColors.textDark,
                              fontWeight: FontWeight.w800)),
                      SizedBox(height: 2),
                      Text(sub,
                          style: AppTextStyles.smallText
                              .copyWith(color: AppColors.textMedium),
                          overflow: TextOverflow.ellipsis),
                    ])),
              ])
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(label,
                      style: AppTextStyles.smallText.copyWith(
                          color: AppColors.textDark,
                          fontWeight: FontWeight.w700),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  SizedBox(height: 2),
                  Text.rich(TextSpan(children: [
                    TextSpan(
                        text: '$streak',
                        style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: _streakColor)),
                    TextSpan(
                        text: '/30',
                        style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textDark)),
                  ])),
                  SizedBox(height: 6),
                  _streakBar(),
                ],
              ),
      );

  Color get _streakColor {
    if (streak <= 10) return Colors.orange;
    if (streak <= 20) return Color(0xFFC6B400);
    if (streak <= 30) return AppColors.riskLow;
    return AppColors.textDark;
  }

  // Two rows of 15 segments each keeps the streak card compact on every
  // screen width.
  Widget _streakBar() => Column(
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) SizedBox(height: 3),
            Row(
              children: List.generate(15, (j) {
                final i = row * 15 + j;
                final filled = i < streak.clamp(0, 30);
                return Expanded(
                  child: Container(
                    margin: EdgeInsets.only(right: j < 14 ? 2 : 0),
                    height: 6,
                    decoration: BoxDecoration(
                        color:
                            filled ? AppColors.primary : AppColors.progressBg,
                        borderRadius: BorderRadius.circular(2)),
                  ),
                );
              }),
            ),
          ],
        ],
      );
}

class _CirclePainter extends CustomPainter {
  final double percent;
  const _CirclePainter({required this.percent});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 3;
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..color = AppColors.cardBorder);
    canvas.drawArc(
        Rect.fromCircle(center: c, radius: r),
        -math.pi / 2,
        2 * math.pi * percent,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..color = AppColors.primary);
    final tp = TextPainter(
        text: TextSpan(
            text: '${(percent * 100).round()}%',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: AppColors.textDark)),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(_CirclePainter old) => old.percent != percent;
}

// ══════════════════════════════════════════════════════════════════════════════
// Today's Summary — WEB-STYLE 4×2 GRID
// Row 1: HRV, Mood, Fatigue, Type 2 Diabetes
// Row 2: Cardiovascular, Chronic Stress, Infertility, Depression
// Each tile: icon on top, big bold number, colored severity word, healthCondition
// label underneath — matching the web card exactly (image reference).
// Morning/Evening "Done" pills sit below the grid, also matching web.
// ══════════════════════════════════════════════════════════════════════════════
class _TodaySummaryCard extends StatelessWidget {
  final String morningStatus, eveningStatus;
  final bool loading;
  final bool loadingSummary;
  final Map<String, dynamic>? summary;
  final Map<String, dynamic>? moodToday;
  final String? moodSeverity;
  final double? moodCheckValence;
  final double? moodChronicStress;
  final double? todayHrvRmssd;
  final double? latestRmssd;
  final DateTime? latestRmssdAt;
  final bool isMale;
  final Map<String, dynamic>? moodPredictions;
  final Map<String, dynamic>? rppgMetabolic;
  final Map<String, dynamic>? rppgStress;
  final Map<String, dynamic>? perDiseaseScores;

  const _TodaySummaryCard({
    required this.morningStatus,
    required this.eveningStatus,
    required this.loading,
    this.loadingSummary = false,
    this.summary,
    this.moodToday,
    this.moodSeverity,
    this.moodCheckValence,
    this.moodChronicStress,
    this.todayHrvRmssd,
    this.latestRmssd,
    this.latestRmssdAt,
    this.isMale = false,
    this.moodPredictions,
    this.rppgMetabolic,
    this.rppgStress,
    this.perDiseaseScores,
  });

  static Map<String, String> _healthConditionLabels = <String, String>{
    'cvd': 'Cardiovascular',
    'cardiovascular': 'Cardiovascular',
    't2d': 'Type 2 Diabetes',
    'type2diabetes': 'Type 2 Diabetes',
    'chronicstress': 'Chronic Stress',
    'depression': 'Depression',
    'infertility': 'Infertility',
  };

  int? _phq4TotalToday() {
    final raw = moodToday?['phq4_total'] ?? moodToday?['phq4Total'];
    if (raw is num) return raw.round();
    // Fall back to summing the individual PHQ-4 items when the backend
    // only persisted per-item answers.
    final items = <num>[];
    for (var i = 1; i <= 4; i++) {
      final v = moodToday?['phq4Item$i'] ?? moodToday?['phq4_item_$i'];
      if (v is num) items.add(v);
    }
    if (items.length == 4) {
      return items.reduce((a, b) => a + b).round();
    }
    return null;
  }

  String _hrvMeaning(double r) {
    if (r >= 50) return 'Excellent';
    if (r >= 40) return 'Very Good';
    if (r >= 30) return 'Good';
    if (r >= 20) return 'Low';
    if (r >= 10) return 'Very Low';
    return 'Extremely Low';
  }

  String _fatigueMeaning(double f) => f <= 3
      ? 'Good · lots of energy'
      : f <= 6
          ? 'Tired · mid-day feeling'
          : 'Exhausted · low energy';
  Color _fatigueColor(double f) => f <= 3
      ? AppColors.riskLow
      : f <= 6
          ? AppColors.warningAmber
          : AppColors.riskHigh;

  _MetricData _healthConditionMetricFromComprehensive(String label) {
    if (perDiseaseScores == null) return _MetricData.unavailable();
    for (final entry in perDiseaseScores!.entries) {
      final normalizedKey = entry.key.toString().toLowerCase();
      final match = _healthConditionLabels[normalizedKey] == label ||
          entry.key.toString() == label;
      if (!match) continue;
      final score = entry.value;
      if (score is! num || score <= 0) continue;
      final pct = (score.toDouble() * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(score.toDouble());
      return _MetricData(
          value: '$pct%',
          meaning: severity,
          color: ApiService.getSeverityColor(severity));
    }
    return _MetricData.unavailable();
  }

  _MetricData _healthConditionMetricByKey(String key) {
    if (perDiseaseScores == null) return _MetricData.unavailable();
    final v = perDiseaseScores![key];
    if (v is num && v > 0) {
      final pct = (v * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(v.toDouble());
      return _MetricData(
          value: '$pct%',
          meaning: severity,
          color: ApiService.getSeverityColor(severity));
    }
    return _MetricData.unavailable();
  }

  _MetricData _healthConditionMetricFromMood(String key) {
    final val = moodPredictions?[key];
    if (val is Map && val['risk_score'] != null) {
      final score = (val['risk_score'] as num).toDouble();
      final pct = (score * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(score);
      return _MetricData(
          value: '$pct%',
          meaning: severity,
          color: ApiService.getSeverityColor(severity));
    }
    return _MetricData.unavailable();
  }

  _MetricData _infertilityMetric() {
    final byComprehensive = _healthConditionMetricByKey('Infertility');
    if (byComprehensive.available) return byComprehensive;
    final inf = rppgStress?['Infertility'];
    if (inf is Map) {
      final insufficient = inf['insufficient_trend_data'] == true;
      if (!insufficient && inf['risk_score'] != null) {
        final score = (inf['risk_score'] as num).toDouble();
        final pct = (score * 100).round().clamp(0, 100);
        final severity = ApiService.getSeverityLevel(score);
        return _MetricData(
            value: '$pct%',
            meaning: severity,
            color: ApiService.getSeverityColor(severity));
      }
    }
    return _MetricData.unavailable();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return Container(
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Center(
            child: SizedBox(
                height: 20,
                width: 20,
                child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final bothDone = morningStatus == 'complete' && eveningStatus == 'complete';
    final neitherStarted =
        morningStatus == 'pending' && eveningStatus == 'pending';

    // Previous scores carry forward until the user checks in again, so the
    // "complete your check-ins" placeholder only appears when there is no
    // data at all — not just because today happens to be empty.
    final hasAnyData = summary != null ||
        moodToday != null ||
        moodSeverity != null ||
        moodCheckValence != null ||
        latestRmssd != null ||
        (perDiseaseScores?.isNotEmpty ?? false) ||
        (moodPredictions?.isNotEmpty ?? false) ||
        (rppgMetabolic?.isNotEmpty ?? false) ||
        (rppgStress?.isNotEmpty ?? false);

    if (neitherStarted && !hasAnyData) {
      return Container(
        padding: EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Row(children: [
          Icon(Icons.info_outline, size: 15, color: AppColors.textMedium),
          SizedBox(width: 6),
          Expanded(
              child: Text('Complete your check-ins to see today\'s summary',
                  style: AppTextStyles.cardSubtitle)),
        ]),
      );
    }

    double? _numFrom(dynamic v) => v is num ? v.toDouble() : null;

    final hrvRmssdToday = _numFrom(summary?['hrv_rmssd_ms']) ??
        _numFrom(summary?['hrv_rmssd']) ??
        _numFrom(summary?['rmssd']);
    // Fatigue has been persisted under different keys across check-in
    // versions (fatigue_mfi5_vas / fatigue_vas / mental_fatigue). Read them
    // all so the tile is populated whenever any fatigue answer exists today.
    final fatigue = _numFrom(summary?['fatigue_mfi5_vas']) ??
        _numFrom(summary?['fatigue_vas']) ??
        _numFrom(summary?['fatigue']) ??
        _numFrom(moodToday?['mental_fatigue']) ??
        _numFrom(moodToday?['mentalFatigue']);
    // Priority mirrors web: quality-weighted hrv.rmssd → checkin/rppg
    // fallback → latest session RMSSD.
    final rmssd = todayHrvRmssd ?? hrvRmssdToday ?? latestRmssd;

    final hrvMetric = rmssd != null
        ? _MetricData(
            value: rmssd.toStringAsFixed(0),
            meaning: _hrvMeaning(rmssd),
            color: ApiService.getRmssdColor(rmssd))
        : _MetricData.unavailable();

    // HYBRID: Mood Check (Daily Continuous Tools, 1-9 valence) is the
    // primary source since it's the most specific "how do you feel right
    // now" reading. If it hasn't been logged today, fall back to the old
    // sources (PHQ-4 total, then affect_valence, then severity label) so
    // the tile isn't left blank just because Mood Check was skipped.
    _MetricData moodMetric;
    if (moodCheckValence != null) {
      final v = moodCheckValence!;
      final label = v >= 7
          ? 'Positive'
          : v >= 4
              ? 'Neutral'
              : 'Negative';
      final color = v >= 7
          ? AppColors.riskLow
          : v >= 4
              ? AppColors.warningAmber
              : AppColors.riskHigh;
      moodMetric =
          _MetricData(value: '${v.round()}', meaning: label, color: color);
    } else {
      final phq4Total = _phq4TotalToday();
      if (phq4Total != null) {
        final normalized = (phq4Total / 12).clamp(0.0, 1.0);
        final severity = ApiService.getSeverityLevel(normalized);
        moodMetric = _MetricData(
            value: '$phq4Total',
            meaning: severity,
            color: ApiService.getSeverityColor(severity));
      } else {
        final valence =
            moodToday?['affect_valence'] ?? moodToday?['affectValence'];
        if (valence is num) {
          final v = valence.round();
          const valenceLabels = {1: 'Negative', 2: 'Neutral', 3: 'Positive'};
          moodMetric = _MetricData(
              value: '$v',
              meaning: valenceLabels[v] ?? '—',
              color: AppColors.textMedium);
        } else if (moodSeverity != null && moodSeverity!.isNotEmpty) {
          moodMetric = _MetricData(
              value: moodSeverity!,
              meaning: '',
              color: ApiService.getSeverityColor(moodSeverity!));
        } else {
          moodMetric = _MetricData.unavailable();
        }
      }
    }

    final fatigueMetric = fatigue != null
        ? _MetricData(
            value: fatigue.round().toString(),
            meaning: _fatigueMeaning(fatigue),
            color: _fatigueColor(fatigue))
        : _MetricData.unavailable();

    final cvdMetric = _healthConditionMetricByKey('CVD');
    final infertilityMetric = _infertilityMetric();
    final t2dMetric = _healthConditionMetricByKey('T2D');
    final stressMetric = () {
      final byComprehensive = _healthConditionMetricByKey('ChronicStress');
      if (byComprehensive.available) return byComprehensive;
      final byMood = _healthConditionMetricFromMood('ChronicStress');
      if (byMood.available) return byMood;
      // Guide §8: fallback to todaySummary.mood_chronic_stress.
      final fallback = moodChronicStress;
      if (fallback != null && fallback > 0) {
        final pct = (fallback * 100).round().clamp(0, 100);
        final severity = ApiService.getSeverityLevel(fallback);
        return _MetricData(
            value: '$pct%',
            meaning: severity,
            color: ApiService.getSeverityColor(severity));
      }
      return _MetricData.unavailable();
    }();
    // Depression follows the same chain as Chronic Stress: unified
    // ensemble score first, mood-model prediction as fallback — matching
    // the web dashboard's tile priority.
    final depressionMetric = () {
      final byComprehensive = _healthConditionMetricByKey('Depression');
      if (byComprehensive.available) return byComprehensive;
      return _healthConditionMetricFromMood('Depression');
    }();

    final heartFailureMetric = _healthConditionMetricByKey('HeartFailure');

    // Each tile keeps the web order, but on narrow phones the grid drops
    // from 4 columns to 2 so nothing is squeezed or clipped (the old fixed
    // 4-across Row was the source of overflow with large system fonts).
    final tiles = <Widget>[
      _WebMetricTile(
          icon: Icons.favorite_border, label: 'HRV', data: hrvMetric),
      _WebMetricTile(
          icon: Icons.wb_sunny_outlined, label: 'Mood', data: moodMetric),
      _WebMetricTile(
          icon: Icons.trending_up, label: 'Fatigue', data: fatigueMetric),
      _WebMetricTile(
          icon: Icons.opacity, label: 'Type 2 Diabetes', data: t2dMetric),
      _WebMetricTile(
          icon: Icons.favorite, label: 'Cardiovascular', data: cvdMetric),
      _WebMetricTile(
          icon: Icons.psychology_alt_outlined,
          label: 'Chronic Stress',
          data: stressMetric),
      if (isMale)
        _WebMetricTile(
            icon: Icons.monitor_heart_outlined,
            label: 'Heart Failure',
            data: heartFailureMetric)
      else
        _WebMetricTile(
            icon: Icons.gps_fixed,
            label: 'Infertility',
            data: infertilityMetric),
      _WebMetricTile(
          icon: Icons.sentiment_dissatisfied_outlined,
          label: 'Depression',
          data: depressionMetric),
    ];

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: bothDone
                  ? AppColors.riskLow.withOpacity(0.3)
                  : AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          for (int i = 0; i < tiles.length; i += 4) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (int j = 0; j < 4; j++) ...[
                Expanded(
                    child: i + j < tiles.length ? tiles[i + j] : SizedBox()),
                if (j < 3) SizedBox(width: 6),
              ],
            ]),
            if (i + 4 < tiles.length) SizedBox(height: 10),
          ],
        ]),
        SizedBox(height: 14),
        Wrap(spacing: 10, runSpacing: 8, children: [
          _StatusPill(label: 'Morning', status: morningStatus),
          _StatusPill(label: 'Evening', status: eveningStatus),
        ]),
      ]),
    );
  }
}

/// Value bundle for one Today's Summary tile.
class _MetricData {
  final String value;
  final String meaning;
  final Color color;
  final bool available;
  const _MetricData({
    required this.value,
    required this.meaning,
    required this.color,
    this.available = true,
  });
  _MetricData.unavailable()
      : value = '—',
        meaning = 'Not available',
        color = AppColors.textMedium,
        available = false;
}

/// Web-style tile: icon on top (no background circle), big bold number,
/// colored severity word beneath it, healthCondition/metric name label at the very
/// bottom — sized to fit 4-across without overflow. FittedBox wraps every
/// text element so a tight column width scales the text down instead of
/// throwing a RenderFlex overflow.
class _WebMetricTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final _MetricData data;
  const _WebMetricTile(
      {required this.icon, required this.label, required this.data});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        decoration: BoxDecoration(
          color: data.color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: data.color),
            const SizedBox(height: 5),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                data.value,
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark),
                maxLines: 1,
              ),
            ),
            const SizedBox(height: 2),
            if (data.meaning.isNotEmpty)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  data.meaning,
                  style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: data.color),
                  maxLines: 1,
                ),
              ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                    fontSize: 9.5,
                    color: AppColors.textMedium,
                    fontWeight: FontWeight.w500),
                maxLines: 1,
              ),
            ),
          ],
        ),
      );
}

class _StatusPill extends StatelessWidget {
  final String label, status;
  const _StatusPill({required this.label, required this.status});

  Color get _color {
    switch (status) {
      case 'complete':
        return AppColors.riskLow;
      case 'partial':
        return AppColors.warningAmber;
      case 'missed':
        return AppColors.riskHigh;
      default:
        return AppColors.textLight;
    }
  }

  String get _statusLabel {
    switch (status) {
      case 'complete':
        return 'Done';
      case 'partial':
        return 'Partial';
      case 'missed':
        return 'Missed';
      default:
        return 'Pending';
    }
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
            color: _color.withOpacity(0.10),
            borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: _color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text('$label: $_statusLabel',
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w700, color: _color)),
        ]),
      );
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Icon(icon,
                  size: 22,
                  color: active ? AppColors.primary : AppColors.textMedium),
              const SizedBox(height: 3),
              Text(label,
                  style: TextStyle(
                      fontSize: 11,
                      color: active ? AppColors.primary : AppColors.textMedium,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600)),
            ]),
          ),
        ),
      );
}
