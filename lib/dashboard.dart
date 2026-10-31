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

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {

  // ── today status ──────────────────────────────────────────────────────────
  bool   _loadingToday    = true;
  String _morningStatus   = 'pending';
  String _eveningStatus   = 'pending';
  int    _streak          = 0;
  String _userName        = '';
  String _uniqueId        = '';
  String? _userSex;
  int    _completeness    = 0;
  bool   _missedYesterday = false;
  // FIX: surfaces failures from _loadTodayStatus (e.g. the backend's
  // Render free-tier cold-start TLS handshake errors) instead of silently
  // leaving completeness/streak/status stuck at stale values with no
  // indication anything went wrong.
  String? _todayStatusError;

  // ── GET /predictions/comprehensive/ (fallback /predictions/pcos/) ─────────
  bool   _loadingComprehensive = false;
  double _finalRiskScore       = 0.0;
  double _pcosSpecificScore    = 0.0;
  String _riskTier             = 'pending';
  Map<String, double> _perDiseaseScores  = {};
  int    _dataCompletenessPct  = 0;
  List<String> _clinicalRulesTriggered = [];
  String? _comprehensiveError;
  DateTime? _comprehensiveLastUpdated;

  // ── per-model live panels ──────────────────────────────────────────────────
  bool _loadingPredictions = false;

  Map<String, dynamic>? _symptomIntensity;      // GET /predictions/latest/
  Map<String, dynamic>? _menstrualPredictions;  // POST /menstrual/predict
  Map<String, dynamic>? _rppgMetabolic;         // POST /rppg/predict/metabolic-cardio
  int?    _rppgMetabolicSessionCount;

  bool    _rppgMetabolicUnavailable = false;
  Map<String, dynamic>? _rppgStress;            // POST /rppg/predict/stress-reproductive
  int?    _rppgStressSessionCount;

  bool    _rppgStressUnavailable = false;
  Map<String, dynamic>? _moodPredictions;       // POST /mood/predict/mental-health
  bool    _moodUnavailable = false;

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

  double?   _latestRmssd;
  DateTime? _latestRmssdAt;

  // ── tool completion flags ────────────────────────────────────────────────
  bool _mfgDone = false;
  bool _phq4Done = false;
  bool _sleepDone = false;
  bool _moodDone = false;
  bool _focusDone = false;
  double? _moodCheckValence;

  // ── helpers ───────────────────────────────────────────────────────────────
  static int    get _hour      => DateTime.now().hour;
  static bool   get _isMorning => _hour >= 5 && _hour < 12;
  static String get _greeting {
    final h = _hour;
    if (h >= 5  && h < 12) return 'Good morning';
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
  bool get _checkinDone => _isMorning
      ? _morningStatus == 'complete'
      : _eveningStatus == 'complete';

  String get _riskScoreFullName => _userSex == 'male'
      ? 'Metabolic-Associated Male Hypogonadism'
      : 'Polyendocrine Metabolic Ovarian Syndrome';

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
      case 'low':      return AppColors.riskLow;
      case 'moderate': return AppColors.warningAmber;
      case 'high':     return AppColors.riskHigh;
      case 'critical': return AppColors.riskCritical;
      default:         return AppColors.textLight;
    }
  }

  @override
  void initState() {
    super.initState();
    // FIX: the backend runs on Render's free tier, which spins the service
    // down after ~15 minutes of inactivity. Cold starts take 30-60+
    // seconds, and the burst of requests fired below (today-status,
    // predictions, summary, etc.) landing mid-restart is what was causing
    // the intermittent TLS handshake failures (BAD_DECRYPT,
    // TLSV1_ALERT_UNRECOGNIZED_NAME) seen in logcat. Firing a lightweight
    // wake-up call first — and not awaiting it — gives Render a head start
    // warming up before the real requests go out.
    ApiService.wakeUp();
    _loadSex();
    _loadTodayStatus();
    _loadUserProfile();
    _loadComprehensivePrediction();
    _loadAllPredictions();
    _loadTodaySummary();
    _loadLatestRmssd();
    _loadToolsCompletion();
    _loadMoodCheckToday();
    _loadPassiveSensing();
    // Load notifications so the dashboard bell badge shows the unread count
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) NotificationsProvider.of(context).loadNotifications();
    });
  }

  Future<void> _loadSex() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('user_sex');
    if (mounted && cached != null) setState(() => _userSex = cached);
  }

  // ── loaders (unchanged data-fetching logic) ────────────────────────────────

  Future<void> _loadUserProfile() async {
    try {
      final result = await ApiService.getMe();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        final gender = data['gender'] as String?;
        if (gender != null && gender.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('user_sex', gender);
          if (mounted) setState(() => _userSex = gender);
        }
        setState(() {
          _userName = (data['full_name'] as String?) ?? '';
          _uniqueId = (data['unique_id'] as String?) ?? '';
        });
      }
    } catch (_) {}
  }

  Future<void> _loadTodayStatus() async {
    setState(() => _loadingToday = true);
    try {
      final result = await ApiService.getTodayStatus();
      if (!mounted) return;
      final data   = (result['data'] as Map<String, dynamic>?) ?? {};
      final missed = data['missed_yesterday'];
      setState(() {
        _morningStatus   = data['morning_status'] as String? ?? 'pending';
        _eveningStatus   = data['evening_status'] as String? ?? 'pending';
        _streak          = (data['streak_days'] as num?)?.toInt() ?? 0;
        _completeness    = (data['completeness_pct'] as num?)?.toInt() ?? 0;
        _missedYesterday = missed == true || (missed is List && missed.isNotEmpty);
        _todayStatusError = null;
      });
      if (_morningStatus == 'complete' && _eveningStatus == 'complete') {
        _triggerMLPipeline();
      }
    } catch (e) {
      debugPrint('>>> _loadTodayStatus error: $e');
      if (mounted) {
        setState(() =>
            _todayStatusError = 'Could not refresh check-in status. Pull down to retry.');
      }
    }
    finally { if (mounted) setState(() => _loadingToday = false); }
  }

  Future<void> _loadTodaySummary() async {
    setState(() => _loadingSummary = true);
    try {
      final results = await Future.wait([
        ApiService.getCheckinSummary(ApiService.todayIso),
        ApiService.getMoodHistory(),
        ApiService.getLatestMoodPredictions(),
      ]);
      if (!mounted) return;

      final summaryResult = results[0];
      final historyResult = results[1];
      final moodPredResult = results[2];

      setState(() {
        _checkinSummary = ApiService.isSuccess(summaryResult)
            ? ((summaryResult['data'] as Map<String, dynamic>?) ?? {})
            : null;

        _moodToday = null;
        if (ApiService.isSuccess(historyResult)) {
          final data = historyResult['data'];
          List logs = [];
          if (data is Map && data['logs'] is List) {
            logs = data['logs'] as List;
          } else if (data is List) {
            logs = data;
          }
          final today = DateTime.now();
          for (final e in logs) {
            if (e is! Map) continue;
            final entry = Map<String, dynamic>.from(e);
            final dateStr = entry['log_date'] as String? ?? entry['logDate'] as String?;
            if (dateStr == null) continue;
            final d = DateTime.tryParse(dateStr);
            if (d != null && d.year == today.year && d.month == today.month
                && d.day == today.day) {
              _moodToday = entry;
              break;
            }
          }
        }

        _moodSeverity = null;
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

  Future<void> _loadLatestRmssd() async {
    try {
      final res = await ApiService.getRppgSessions();
      if (!ApiService.isSuccess(res)) return;

      final data = res['data'];
      List sessions = [];
      if (data is List) {
        sessions = data;
      } else if (data is Map && data['sessions'] is List) {
        sessions = data['sessions'] as List;
      }
      if (sessions.isEmpty) return;

      Map<String, dynamic>? latest;
      DateTime? latestAt;
      for (final s in sessions) {
        if (s is! Map) continue;
        final entry = Map<String, dynamic>.from(s);
        final tsStr = entry['created_at'] as String?
            ?? entry['createdAt'] as String?
            ?? entry['recorded_at'] as String?
            ?? entry['timestamp'] as String?;
        final ts = tsStr != null ? DateTime.tryParse(tsStr) : null;
        if (latest == null || (ts != null && (latestAt == null || ts.isAfter(latestAt)))) {
          latest = entry;
          latestAt = ts;
        }
      }
      final rmssd = (latest?['rmssd'] as num?)?.toDouble();
      if (mounted) {
        setState(() { _latestRmssd = rmssd; _latestRmssdAt = latestAt; });
      }
    } catch (e) {
      debugPrint('>>> _loadLatestRmssd error: $e');
    }
  }

  Future<void> _loadToolsCompletion() async {
    try {
      final res = await ApiService.getMfg();
      if (ApiService.isSuccess(res)) {
        final raw = res['data'];
        final data = raw is Map<String, dynamic> ? raw : <String, dynamic>{};
        final dateStr = data['assessed_date'] as String?
            ?? data['submitted_at'] as String?
            ?? data['created_at'] as String?;
        final d = dateStr != null ? DateTime.tryParse(dateStr) : null;
        if (mounted) setState(() {
          _mfgDone = d != null && DateTime.now().difference(d).inDays < 7;
        });
      }
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      bool isToday(DateTime? d) =>
          d != null && d.year == now.year && d.month == now.month && d.day == now.day;

      // Local source of truth first — the Daily Tools screen persists the
      // exact completion timestamp here, so the dashboard matches what the
      // tools screen shows.
      bool phq4  = isToday(DateTime.tryParse(prefs.getString('tool_done_phq4') ?? ''));
      bool sleep = isToday(DateTime.tryParse(prefs.getString('tool_done_sleep') ?? ''));

      if (!phq4 || !sleep) {
        final res = await ApiService.getCheckinSummary(ApiService.todayIso);
        if (ApiService.isSuccess(res)) {
          final d = (res['data'] as Map<String, dynamic>?) ?? {};
          phq4  = phq4  || d['phq4_item1'] != null;
          sleep = sleep || d['sleep_quality'] != null || d['sleep_satisfaction'] != null;
        }
      }
      if (!phq4 || !sleep) {
        final hist = await ApiService.getMoodHistory();
        if (ApiService.isSuccess(hist)) {
          final data = hist['data'];
          final logs = data is Map && data['logs'] is List ? data['logs'] as List
              : (data is List ? data : []);
          for (final e in logs) {
            if (e is! Map) continue;
            final entry = Map<String, dynamic>.from(e);
            final dateStr = entry['log_date'] ?? entry['logDate'];
            final d = dateStr is String ? DateTime.tryParse(dateStr) : null;
            if (d != null && d.year == now.year && d.month == now.month && d.day == now.day) {
              phq4  = phq4  || entry['phq4_item1'] != null;
              sleep = sleep || entry['sleep_quality'] != null || entry['sleep_satisfaction'] != null;
            }
          }
        }
      }
      if (mounted) setState(() {
        _phq4Done  = phq4;
        _sleepDone = sleep;
      });
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final moodTs  = prefs.getString('last_completed_at_mood');
      final focusTs = prefs.getString('last_completed_at_focus');
      bool isToday(String? s) {
        if (s == null) return false;
        final d = DateTime.tryParse(s);
        final now = DateTime.now();
        return d != null && d.year == now.year && d.month == now.month && d.day == now.day;
      }
      if (mounted) setState(() {
        _moodDone  = isToday(moodTs);
        _focusDone = isToday(focusTs);
      });
    } catch (_) {}
  }

  Future<void> _loadMoodCheckToday() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('mood_check_today');
      if (raw == null) {
        if (mounted) setState(() => _moodCheckValence = null);
        return;
      }
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final ts = DateTime.tryParse(data['timestamp'] as String? ?? '');
      final now = DateTime.now();
      final isToday = ts != null && ts.year == now.year
          && ts.month == now.month && ts.day == now.day;
      if (mounted) {
        setState(() {
          _moodCheckValence = isToday ? (data['valence'] as num?)?.toDouble() : null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _moodCheckValence = null);
    }
  }

  Future<void> _openHrvCapture() async {
    final result = await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(builder: (_) => const RppgCaptureScreen(isOnboarding: false)),
    );
    if (result != null) {
      _loadLatestRmssd();
      _loadTodaySummary();
      _loadComprehensivePrediction();
      _loadAllPredictions();
    }
  }

  Future<void> _loadComprehensivePrediction() async {
    setState(() { _loadingComprehensive = true; _comprehensiveError = null; });
    try {
      final results = await Future.wait([
        ApiService.getComprehensivePrediction(),
        ApiService.getPcosRiskScore(),
      ]);

      final comprehensiveResult = results[0];
      final pcosResult          = results[1];
      if (!mounted) return;

      if (ApiService.isSuccess(comprehensiveResult)) {
        final data       = (comprehensiveResult['data'] as Map<String, dynamic>?) ?? {};
        final perDisease = (data['per_disease_scores'] as Map<String, dynamic>?) ?? {};
        final rules      = (data['clinical_rules_triggered'] as List?) ?? [];

        double finalScore = (data['final_risk_score'] as num?)?.toDouble() ?? 0.0;
        final  pcosSpecific = (data['pcos_specific_score'] as num?)?.toDouble() ?? 0.0;
        if (finalScore == 0.0 && pcosSpecific > 0.0) finalScore = pcosSpecific;

        DateTime? lastUpdated;
        final createdAt = data['created_at'] as String? ?? data['updatedAt'] as String?;
        if (createdAt != null) lastUpdated = DateTime.tryParse(createdAt);

        setState(() {
          _finalRiskScore        = finalScore;
          _pcosSpecificScore     = pcosSpecific;
          _riskTier              = (data['risk_tier'] as String?) ?? 'pending';
          _dataCompletenessPct   = (data['data_completeness_pct'] as num?)?.toInt() ?? 0;
          _perDiseaseScores      = perDisease.map((k, v) {
            if (v is num) return MapEntry(k, v.toDouble());
            if (v is Map) {
              final score = (v['unified_score'] as num?)?.toDouble()
                         ?? (v['score'] as num?)?.toDouble()
                         ?? 0.0;
              return MapEntry(k, score);
            }
            return MapEntry(k, 0.0);
          });
          _clinicalRulesTriggered = rules.cast<String>();
          _comprehensiveLastUpdated = lastUpdated ?? DateTime.now();
        });
      } else if (ApiService.isSuccess(pcosResult)) {
        final pcosData = (pcosResult['data'] as Map<String, dynamic>?) ?? {};
        setState(() {
          _finalRiskScore      = (pcosData['risk_score'] as num?)?.toDouble() ?? 0.0;
          _riskTier            = (pcosData['risk_tier']  as String?) ?? 'pending';
          _dataCompletenessPct = (pcosData['data_completeness_pct'] as num?)?.toInt() ?? 0;
        });
      } else {
        setState(() => _comprehensiveError =
            'Score not yet available. Complete check-ins to generate your risk score.');
      }
    } catch (e) {
      debugPrint('>>> _loadComprehensivePrediction error: $e');
      if (mounted) {
        setState(() =>
          _comprehensiveError = 'Could not load risk score. Pull to refresh.');
      }
    }
    finally { if (mounted) setState(() => _loadingComprehensive = false); }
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
      if (_moodPredictions != null && _symptomIntensity != null) {
        if (!_moodPredictions!.containsKey('Dysmenorrhea')
            && _symptomIntensity!.containsKey('Dysmenorrhea')) {
          _moodPredictions!['Dysmenorrhea'] = _symptomIntensity!['Dysmenorrhea'];
        }
      }
    } catch (_) {}
    finally { if (mounted) setState(() => _loadingPredictions = false); }
  }

  Future<void> _loadSymptomIntensity() async {
    try {
      final result = await ApiService.getLatestPrediction();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        const keyMap = {
          'infertility':  'Infertility',
          'dysmenorrhea': 'Dysmenorrhea',
          'pmdd':         'PMDD',
          'endometrial':  'Endometrial',
          't2d':          'T2D',
          'cvd':          'CVD',
        };
        final si = <String, dynamic>{};
        for (final e in keyMap.entries) {
          final v = data[e.key];
          if (v is Map && v['score'] != null) si[e.value] = v;
        }
        setState(() => _symptomIntensity = si.isEmpty ? null : si);
      } else {
        setState(() => _symptomIntensity = null);
      }
    } catch (_) {
      if (mounted) setState(() => _symptomIntensity = null);
    }
  }

  Future<void> _loadMenstrualPredictions() async {
    try {
      final result = await ApiService.runMenstrualPrediction();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data  = (result['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() => _menstrualPredictions = (preds != null && preds.isNotEmpty) ? preds : null);
      } else {
        setState(() => _menstrualPredictions = null);
      }
    } catch (_) {
      if (mounted) setState(() => _menstrualPredictions = null);
    }
  }

  Future<void> _loadRppgPredictions() async {
    try {
      final results = await Future.wait([
        ApiService.predictRppgMetabolicCardio(),
        ApiService.predictRppgStressReproductive(),
      ]);
      if (!mounted) return;

      final metaResult   = results[0];
      final stressResult = results[1];

      if (ApiService.isSuccess(metaResult)) {
        final data = (metaResult['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() {
          _rppgMetabolic = (preds != null && preds.isNotEmpty) ? preds : null;
          _rppgMetabolicSessionCount = (data['session_count'] as num?)?.toInt();
          _rppgMetabolicUnavailable  = false;
        });
      } else {
        setState(() {
          _rppgMetabolic = null;
          _rppgMetabolicUnavailable = true;
        });
      }

      if (ApiService.isSuccess(stressResult)) {
        final data = (stressResult['data'] as Map<String, dynamic>?) ?? {};
        final preds = data['predictions'] as Map<String, dynamic>?;
        setState(() {
          _rppgStress = (preds != null && preds.isNotEmpty) ? preds : null;
          _rppgStressSessionCount = (data['session_count'] as num?)?.toInt();
          _rppgStressUnavailable  = false;
        });
      } else {
        setState(() {
          _rppgStress = null;
          _rppgStressUnavailable = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _rppgMetabolic = null;
          _rppgStress = null;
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
        final data   = (result['data'] as Map<String, dynamic>?) ?? {};
        final scores = data['predictions'] as Map<String, dynamic>?;
        setState(() {
          _moodPredictions = (scores != null && scores.isNotEmpty) ? scores : null;
          _moodUnavailable = false;
        });
      } else {
        setState(() {
          _moodPredictions = null;
          _moodUnavailable = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() { _moodPredictions = null; _moodUnavailable = true; });
    }
  }

  Future<void> _loadPassiveSensing() async {
    try {
      final res = await ApiService.getPassiveSensingSummary();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final data = res['data'] as Map<String, dynamic>?;
        debugPrint('>>> _loadPassiveSensing regression: ${data?['regression']}');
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
        ApiService.runMenstrualPrediction(),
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
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_greeting,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600,
                              color: AppColors.textDark)),
                      Text(_displayName,
                          style: const TextStyle(fontSize: 28,
                              fontWeight: FontWeight.w800, color: AppColors.textDark)),
                      if (_uniqueId.isNotEmpty)
                        Text(_uniqueId,
                            style: const TextStyle(fontSize: 12,
                                color: AppColors.primary, letterSpacing: 0.3, fontWeight: FontWeight.w600)),
                    ]),
                    Row(children: [
                      NotificationBadge(
                          onTap: () =>
                              Navigator.pushNamed(context, AppRoutes.notifications)),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: () => Navigator.pushNamed(context, AppRoutes.profile),
                        child: CircleAvatar(
                          radius: 18,
                          backgroundColor: AppColors.primary,
                          child: Text(
                            _displayName.isNotEmpty ? _displayName[0].toUpperCase() : 'U',
                            style: const TextStyle(
                                color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),

              Expanded(
                child: RefreshIndicator(
                  onRefresh: () async {
                    await Future.wait([
                      _loadTodayStatus(),
                      _loadComprehensivePrediction(),
                      _loadAllPredictions(),
                      _loadTodaySummary(),
                      _loadLatestRmssd(),
                      _loadToolsCompletion(),
                      _loadMoodCheckToday(),
                      _loadPassiveSensing(),
                    ]);
                  },
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                    // ── WEB ORDER: Gauge → Downstream Health Conditions Risk Status
                    // (categorized) → collapsible per-source breakdown → Data
                    // Completeness + Check-in Streak → Quick Actions (plain
                    // list) → Today's Summary.
                    child: Column(children: [
                      if (_missedYesterday) _missedBanner(),
                      if (_todayStatusError != null) _todayStatusErrorBanner(),

                      _buildComprehensiveGaugeCard(),
                      const SizedBox(height: 16),

                      _buildDownstreamDiseasesCard(),
                      const SizedBox(height: 16),

                      Row(children: [
                        Expanded(child: _StatCard(
                            label: 'Data\nCompleteness',
                            value: '$_completeness%',
                            sub:   _completeness < 100 ? 'incomplete' : 'All data complete ✓',
                            isCircle: true,
                            percent:  _completeness / 100)),
                        const SizedBox(width: 12),
                        Expanded(child: _StatCard(
                            label: 'Check-in Streak',
                            value: '$_streak/30',
                            sub:   '',
                            streak: _streak)),
                      ]),
                      const SizedBox(height: 24),

                      const Align(alignment: Alignment.centerLeft,
                          child: Text('Quick Actions', style: AppTextStyles.sectionTitle)),
                      const SizedBox(height: 12),
                      _buildQuickActionsCard(context),
                      const SizedBox(height: 20),

                      const Align(alignment: Alignment.centerLeft,
                          child: Text("Today's Summary", style: AppTextStyles.sectionTitle)),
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
                        latestRmssd: _latestRmssd,
                        latestRmssdAt: _latestRmssdAt,
                        moodPredictions: _moodPredictions,
                        rppgMetabolic: _rppgMetabolic,
                        rppgStress: _rppgStress,
                        perDiseaseScores: Map<String, dynamic>.from(
                            _perDiseaseScores.map((k, v) => MapEntry(k, v as dynamic))),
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
        child: const Center(child: Column(children: [
          CircularProgressIndicator(color: AppColors.primary),
          SizedBox(height: 12),
          Text('Loading risk score…',
              style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ])),
      );
    }

    final displayScore = _finalRiskScore.clamp(0.0, 1.0);
    final tierColor    = _tierColor(_riskTier);
    final isPending    = _riskTier.toLowerCase() == 'pending' || displayScore == 0.0;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(
            child: Text(_riskScoreFullName,
                style: AppTextStyles.cardTitle.copyWith(fontSize: 16),
                maxLines: 2),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(20)),
            child: Text(
              isPending ? '—' : 'Updated ${_relativeTime(_comprehensiveLastUpdated)}',
              style: const TextStyle(
                  fontSize: 10,
                  color: AppColors.textMedium,
                  fontWeight: FontWeight.w700),
            ),
          ),
        ]),

        if (_comprehensiveError != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.warningAmber.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.warningAmber.withOpacity(0.25))),
            child: Row(children: [
              const Icon(Icons.info_outline, size: 14, color: AppColors.warningAmber),
              const SizedBox(width: 8),
              Expanded(child: Text(_comprehensiveError!,
                  style: const TextStyle(fontSize: 12, color: AppColors.warningAmber))),
            ]),
          ),
        ],

        const SizedBox(height: 12),
        SizedBox(
          height: 110, width: double.infinity,
          child: CustomPaint(painter: _GaugePainter(value: displayScore)),
        ),
        const SizedBox(height: 4),

        isPending
            ? const Text('—',
                style: TextStyle(fontSize: 36, fontWeight: FontWeight.w800,
                    color: AppColors.textDark))
            : Text.rich(
                TextSpan(children: [
                  TextSpan(
                    text: displayScore.toStringAsFixed(2),
                    style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800,
                        color: AppColors.textDark),
                  ),
                  const TextSpan(
                    text: ' / 1.00',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600,
                        color: AppColors.textMedium),
                  ),
                ]),
              ),
        const SizedBox(height: 4),

        Text(
          isPending ? 'Complete check-ins to generate score' : 'Risk Tier: $_riskTier',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
              color: isPending ? AppColors.textMedium : tierColor),
        ),

        if (!isPending && _riskInterpretation(_riskTier).isNotEmpty) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              _riskInterpretation(_riskTier),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, color: AppColors.textMedium, height: 1.4),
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
                border: Border.all(color: AppColors.warningAmber.withOpacity(0.25))),
            child: Row(children: [
              const Icon(Icons.warning_amber_outlined,
                  size: 14, color: AppColors.warningAmber),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Clinical rules triggered: ${_clinicalRulesTriggered.join(', ')}',
                  style: const TextStyle(fontSize: 11,
                      color: AppColors.warningAmber, fontWeight: FontWeight.w600),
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
  // and progress bar — sourced from the same per-disease comprehensive
  // scores as web's unified_disease_scores. Below the four sections sits the
  // "Click to check Downstream Health Conditions Breakdown" toggle that reveals the
  // per-source (Symptom Intensity / Menstrual Health / rPPG-HRV / Mood
  // Analysis) numbers web shows underneath.
  Widget _buildDownstreamDiseasesCard() {
    final categories = _diseaseCategoriesFromComprehensive();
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
          const Expanded(
            child: Text('Downstream Health Conditions Risk Status',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800,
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
            child: const Text(
              'Complete more check-ins to unlock your health conditions risk breakdown.',
              style: AppTextStyles.smallText, textAlign: TextAlign.center,
            ),
          )
        else
          for (final cat in categories.entries) ...[
            if (cat.value.isNotEmpty) ...[
              Text(cat.key,
                  style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800,
                      color: AppColors.textMedium, letterSpacing: 0.6)),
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
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700,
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

  /// Buckets the comprehensive per-disease unified scores into the same
  /// four category headers web uses. Only health conditions this app actually has a
  /// unified score for are shown — nothing is invented. The rPPG wellness
  /// domains (Sleep Quality / Focus & Memory / Mental Wellness / Mood
  /// Check) are part of the web's MENTAL HEALTH group, so when the latest
  /// passive-sensing regression has them they are included too.
  Map<String, List<MapEntry<String, double>>> _diseaseCategoriesFromComprehensive() {
    List<MapEntry<String, double>> pick(List<String> keys) => keys
        .where((k) => _perDiseaseScores.containsKey(k))
        .map((k) => MapEntry(k, _perDiseaseScores[k]!))
        .toList();

    List<MapEntry<String, double>> wellness() {
      final regression = (_passiveSensing?['regression'] as Map<String, dynamic>?) ?? {};
      final out = <MapEntry<String, double>>[];
      for (final k in _rppgV8DomainOrder.where(_rppgV8WellnessDomains.contains)) {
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

    return {
      'MENTAL HEALTH': _userSex == 'male' ? [...wellness(), ...pick(['ChronicStress'])] : [...wellness(), ...pick(['ChronicStress', 'PMDD'])],
      'METABOLIC HEALTH': pick(['T2D', 'Metabolic']),
      'CARDIOVASCULAR & NEUROLOGICAL HEALTH': pick(['CVD', 'Stroke', 'HeartFailure']),
      'REPRODUCTIVE HEALTH': _userSex == 'male' ? <String>[] : pick(['Infertility', 'Endometrial', 'Dysmenorrhea']),
    };
  }

  static const Map<String, String> _diseaseDisplayNames = {
    'ChronicStress': 'Chronic Stress',
    'PMDD': 'PMDD',
    'T2D': 'Type 2 Diabetes',
    'Metabolic': 'Metabolic Syndrome',
    'CVD': 'Cardiovascular Disease',
    'Stroke': 'Stroke',
    'HeartFailure': 'Heart Failure',
    'Infertility': 'Infertility',
    'Endometrial': 'Endometrial Cancer',
    'Dysmenorrhea': 'Dysmenorrhea',
    'Sleep_Quality': 'Sleep Quality',
    'Focus_Memory': 'Focus & Memory',
    'Mental_Wellness': 'Mental Wellness',
    'Mood_Score': 'Mood Check',
  };

  // ── rPPG V8 "regression" domain rendering — matches the web dashboard's
  // "rPPG / HRV Passive Sensing" card exactly. CONFIRMED against a real
  // POST /rppg-v8/predict response: there is NO "risk" key in the payload
  // (data keys are: regression, mood_check, feature_vector, nSessions).
  // All 10 web card values come straight out of `regression[key].ensemble`,
  // already on a 0-100 scale — verified value-for-value against the web
  // screenshots (e.g. Mood_Score ensemble 72.84 == "Mood Check 72.84%").
  static const List<String> _rppgV8DomainOrder = [
    'Mood_Score', 'Infertility_Reproductive_Risk',
    'Focus_Memory', 'Heart_Failure_Alert_Score',
    'Sleep_Quality', 'Chronic_Stress_Severity',
    'Mental_Wellness', 'T2D_Metabolic_Risk_Index',
    'Metabolic_Syndrome_Risk', 'Cardiovascular_Risk_Score',
  ];

  static const Set<String> _rppgV8WellnessDomains = {
    'Mood_Score', 'Focus_Memory', 'Sleep_Quality', 'Mental_Wellness',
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
    'Cardiovascular_Risk_Score': 'Cardiovascular Disease',
  };

  // Wellness-domain scores are "the higher the better" (Mood/Focus/Sleep/
  // Mental Wellness), so they need their own label scale distinct from the
  // disease-severity scale (Minimal/Mild/Moderate/Severe/Extreme) used for
  // the other 6 domains.
  static String _wellnessLabel(double score) {
    if (score >= 80) return 'Excellent';
    if (score >= 60) return 'Good';
    if (score >= 40) return 'Fair';
    if (score >= 20) return 'Low';
    return 'Poor';
  }

  // 4 cards per row (was 3) — matches the web layout. Any partial trailing
  // row is padded out with empty Expanded slots so the last row's cards
  // stay the same width as a full row instead of stretching wider.
  Widget _diseaseCardGrid(List<MapEntry<String, double>> entries) {
    final rows = <Widget>[];
    for (int i = 0; i < entries.length; i += 4) {
      final chunk = entries.sublist(i, math.min(i + 4, entries.length));
      rows.add(IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (int j = 0; j < chunk.length; j++) ...[
            Expanded(child: _DiseaseScoreCard(
                label: _diseaseDisplayNames[chunk[j].key] ?? chunk[j].key,
                score: chunk[j].value,
                wellness: _rppgV8WellnessDomains.contains(chunk[j].key))),
            if (j < chunk.length - 1) const SizedBox(width: 6),
          ],
          for (int k = chunk.length; k < 4; k++) ...[
            const SizedBox(width: 6),
            const Expanded(child: SizedBox()),
          ],
        ]),
      ));
      if (i + 4 < entries.length) rows.add(const SizedBox(height: 8));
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
    final regressionMap = (_passiveSensing?['regression'] as Map<String, dynamic>?) ?? {};
    final nSessions = _passiveSensing?['nSessions'] as int? ?? 0;

    // Only render domains the backend actually scored — nothing invented.
    final available = _rppgV8DomainOrder.where((k) {
      final v = regressionMap[k];
      return v is Map && (v['ensemble'] != null || v['predictions'] != null);
    }).toList();
    if (available.isEmpty) return const SizedBox.shrink();

    const wellnessColor = Color(0xFF3A7BD5);
    const diseaseColor  = Color(0xFFB8860B);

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
      final color = isWellness ? wellnessColor : diseaseColor;
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
          decoration: BoxDecoration(
              color: color.withOpacity(isWellness ? 0.08 : 0.10),
              borderRadius: BorderRadius.circular(10)),
          child: Column(children: [
            Text(_rppgV8DisplayNames[key] ?? key,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                    color: AppColors.textDark),
                textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 6),
            Text('$pctText%',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
          ]),
        ),
      );
    }

    final rows = <Widget>[];
    for (int i = 0; i < available.length; i += 2) {
      final a = available[i];
      final b = i + 1 < available.length ? available[i + 1] : null;
      rows.add(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        cell(a),
        const SizedBox(width: 8),
        if (b != null) cell(b) else const Expanded(child: SizedBox()),
      ]));
      if (i + 2 < available.length) rows.add(const SizedBox(height: 8));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.camera_alt_outlined, size: 16, color: Color(0xFF3A7BD5)),
          const SizedBox(width: 8),
          Expanded(
            child: Text('rPPG / HRV Passive Sensing',
                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800,
                    color: AppColors.textDark),
                maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Text('$nSessions sessions',
              style: const TextStyle(fontSize: 11.5, color: AppColors.primary,
                  fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 10),
        ...rows,
      ]),
    );
  }

  Widget _buildSourceBreakdown() {
    if (_loadingPredictions &&
        _symptomIntensity == null && _menstrualPredictions == null &&
        _rppgMetabolic == null && _rppgStress == null && _moodPredictions == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 20),
        child: Center(child: CircularProgressIndicator(color: AppColors.primary)),
      );
    }

    Widget section(String title, IconData icon, Color color, Map<String, dynamic>? source,
        {String scoreKey = 'score'}) {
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
          final pct = score > 1 ? score.round().clamp(0, 100) : (score * 100).round().clamp(0, 100);
          return Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
              decoration: BoxDecoration(
                  color: color.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10)),
              child: Column(children: [
                Text(_diseaseDisplayNames[e.key] ?? e.key,
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600,
                        color: AppColors.textDark),
                    textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 6),
                Text('$pct%',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color)),
              ]),
            ),
          );
        }
        rows.add(Row(children: [
          cell(a),
          const SizedBox(width: 8),
          if (b != null) cell(b) else const Expanded(child: SizedBox()),
        ]));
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
                  style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800,
                      color: AppColors.textDark),
                  maxLines: 2, overflow: TextOverflow.ellipsis),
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
          const Color(0xFF2E8B7A), _symptomIntensity),
      section('Menstrual Health', Icons.favorite_outline,
          const Color(0xFF7B5EA7), _menstrualPredictions, scoreKey: 'risk_score'),
      section('rPPG / Heart Rate Variability — Metabolic & Cardio', Icons.camera_alt_outlined,
          const Color(0xFF3A7BD5), _rppgMetabolic, scoreKey: 'risk_score'),
      section('rPPG / Heart Rate Variability — Stress & Reproductive', Icons.camera_alt_outlined,
          const Color(0xFF3A7BD5), _rppgStress, scoreKey: 'risk_score'),
      section('Mood Analysis', Icons.psychology_alt_outlined,
          const Color(0xFF9C6ADE), _moodPredictions, scoreKey: 'risk_score'),
    ];
    final visible = children.where((w) => w is! SizedBox).toList();

    if (visible.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(10)),
        child: const Text(
          'No source data yet. Complete check-ins, log a cycle, or capture HRV to see the breakdown.',
          style: AppTextStyles.smallText, textAlign: TextAlign.center,
        ),
      );
    }
    return Column(children: children);
  }

  // ── quick actions — plain list card matching web exactly ──────────────────

  Widget _buildQuickActionsCard(BuildContext context) {
    final rows = <Widget>[
      _QuickActionRow(
        icon: Icons.wb_sunny_outlined,
        iconColor: AppColors.riskLow,
        title: _morningStatus == 'complete' ? 'Morning done ✓' : 'Morning Check-In',
        subtitle: _morningStatus == 'complete'
            ? 'See you this evening'
            : 'Rate fatigue & pelvic pressure',
        highlighted: _morningStatus == 'complete',
        onTap: () async {
          await Navigator.pushNamed(context, AppRoutes.morningCheckin);
          _loadTodayStatus();
          _loadComprehensivePrediction();
          _loadTodaySummary();
        },
      ),
      if (_eveningStatus != 'complete')
        _QuickActionRow(
          icon: Icons.nightlight_round,
          iconColor: AppColors.primary,
          title: 'Evening Check-In',
          subtitle: 'Rate breast soreness & acne',
          onTap: () async {
            await Navigator.pushNamed(context, AppRoutes.eveningCheckin);
            _loadTodayStatus();
            _loadComprehensivePrediction();
            _loadTodaySummary();
          },
        ),
      if (_userSex != 'male')
        _QuickActionRow(
          icon: Icons.calendar_today_outlined,
          iconColor: const Color(0xFF1565C0),
          title: 'Period Tracking',
          subtitle: 'Cycle Length · CLV · No irregularity detected',
          onTap: () => Navigator.pushNamed(context, AppRoutes.periodLog),
        ),
      _QuickActionRow(
        icon: Icons.bolt_outlined,
        iconColor: const Color(0xFF7B5EA7),
        title: 'Daily Continuous check-in',
        subtitle: _moodDone && _focusDone
            ? 'All continuous check-ins done'
            : 'Hourly tracking & 4-hourly tracking',
        done: _moodDone && _focusDone,
        onTap: () async {
          await Navigator.pushNamed(context, AppRoutes.continuousTools);
          _loadToolsCompletion();
          _loadMoodCheckToday();
        },
      ),
      _QuickActionRow(
        icon: Icons.build_outlined,
        iconColor: const Color(0xFF1565C0),
        title: 'Daily Tools check-in',
        subtitle: _phq4Done && _sleepDone
            ? 'All daily tools done for today'
            : 'Mood, sleep, focus and mental wellness',
        done: _phq4Done && _sleepDone,
        onTap: () async {
          await Navigator.pushNamed(context, AppRoutes.dailyTools);
          _loadToolsCompletion();
        },
      ),
      _QuickActionRow(
        icon: Icons.assignment_turned_in_outlined,
        iconColor: const Color(0xFF2E8B7A),
        title: _userSex == 'male' ? 'Androgenic Hair Pattern' : 'Weekly Tools',
        subtitle: _userSex == 'male'
            ? (_mfgDone ? 'Androgenic hair pattern done for this week' : 'Track hair pattern & PHQ-4 due')
            : (_mfgDone ? 'mFG done for this week' : 'mFG & PHQ-4 due'),
        done: _mfgDone,
        onTap: () async {
          await Navigator.pushNamed(context, AppRoutes.weeklyTools);
          _loadToolsCompletion();
        },
      ),
      _QuickActionRow(
        icon: Icons.show_chart,
        iconColor: const Color(0xFF2E8B7A),
        title: 'Measure rPPG HRV',
        subtitle: 'rPPG Passive Sensing (Capture Raw rPPG Signals — More than 18 physiological metrics)',
        onTap: () => Navigator.pushNamed(context, AppRoutes.sensor),
      ),
      _QuickActionRow(
        icon: Icons.camera_alt_outlined,
        iconColor: const Color(0xFF3A7BD5),
        title: 'Measure HRV',
        subtitle: 'Capture heart rate variability',
        onTap: _openHrvCapture,
      ),
      _QuickActionRow(
        icon: Icons.bar_chart_outlined,
        iconColor: const Color(0xFF3A7BD5),
        title: 'Risk Trends',
        subtitle: 'View your history',
        onTap: () => Navigator.pushNamed(context, AppRoutes.riskTrend),
      ),
    ];

    return Column(children: [
      for (var i = 0; i < rows.length; i++) ...[
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.cardBorder)),
          clipBehavior: Clip.antiAlias,
          child: rows[i],
        ),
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
          Icon(Icons.warning_amber_outlined, size: 16, color: AppColors.warningAmber),
          SizedBox(width: 8),
          Expanded(child: Text(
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
          const Icon(Icons.wifi_off_outlined, size: 16, color: AppColors.riskHigh),
          const SizedBox(width: 8),
          Expanded(child: Text(
            _todayStatusError!,
            style: const TextStyle(fontSize: 13, color: AppColors.riskHigh),
          )),
          TextButton(
            onPressed: _loadTodayStatus,
            style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            child: const Text('Retry',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                    color: AppColors.riskHigh)),
          ),
        ]),
      );

  Widget _buildBottomNav(BuildContext context) => SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
              color: AppColors.surfaceWhite,
              border: Border(top: BorderSide(color: AppColors.cardBorder))),
          child: Row(children: [
            _NavItem(icon: Icons.home_outlined, label: 'Home', active: true, onTap: () {}),
            if (_userSex != 'male')
              _NavItem(icon: Icons.calendar_month_outlined, label: 'Cycle',
                  onTap: () => Navigator.pushNamed(context, AppRoutes.cycleCalendar)),
            _NavItem(icon: Icons.chat_outlined, label: 'Messages',
                onTap: () => Navigator.push(context,
                    MaterialPageRoute(builder: (_) => const ConversationsListScreen()))),
            _NavItem(icon: Icons.bar_chart_outlined, label: 'Results',
                onTap: () => Navigator.pushNamed(context, AppRoutes.riskScore)),
            _NavItem(icon: Icons.person_outline, label: 'Profile',
                onTap: () => Navigator.pushNamed(context, AppRoutes.profile)),
          ]),
        ),
      );
}

// ─── Disease score card (left-color-border + badge + % + bar) ─────────────────
// Sized to fit 4-across without overflow: tighter padding, smaller fonts,
// badge wrapped in FittedBox, and the progress bar moved below the percent
// instead of sitting beside it.

class _DiseaseScoreCard extends StatelessWidget {
  final String label;
  final double score;
  final bool wellness;
  const _DiseaseScoreCard(
      {required this.label, required this.score, this.wellness = false});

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
    if (wellness) {
      switch (_severity) {
        case 'Excellent': return AppColors.riskLow;
        case 'Good':     return const Color(0xFF3A7BD5);
        case 'Fair':     return AppColors.warningAmber;
        case 'Low':      return const Color(0xFFE85A2A);
        default:         return AppColors.riskCritical;
      }
    }
    switch (_severity) {
      case 'Minimal':  return AppColors.riskLow;
      case 'Mild':     return const Color(0xFF3A7BD5);
      case 'Moderate': return AppColors.warningAmber;
      case 'Severe':   return AppColors.riskHigh;
      default:         return AppColors.riskCritical;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pct = (score * 100).round().clamp(0, 100);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        color: _color.withOpacity(0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: _color, width: 3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700,
                color: AppColors.textDark),
            maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
                color: _color.withOpacity(0.18), borderRadius: BorderRadius.circular(20)),
            child: Text(_severity,
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: _color)),
          ),
        ),
        const SizedBox(height: 6),
        Text('$pct%',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _color)),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: score.clamp(0.0, 1.0),
            minHeight: 4,
            backgroundColor: _color.withOpacity(0.15),
            valueColor: AlwaysStoppedAnimation<Color>(_color),
          ),
        ),
      ]),
    );
  }
}

// ─── Quick action list row (plain, web-style) ──────────────────────────────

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
          color: highlighted ? AppColors.riskLow.withOpacity(0.06) : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            Container(
              width: 42, height: 42,
              decoration: BoxDecoration(
                  color: iconColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Flexible(
                    child: Text(title,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700,
                            color: AppColors.textDark),
                        overflow: TextOverflow.ellipsis),
                  ),
                  if (done == false) ...[
                    const SizedBox(width: 6),
                    Container(width: 7, height: 7,
                        decoration: const BoxDecoration(
                            color: AppColors.warningAmber, shape: BoxShape.circle)),
                  ] else if (done == true) ...[
                    const SizedBox(width: 6),
                    const Icon(Icons.check_circle, size: 15, color: AppColors.riskLow),
                  ],
                ]),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(fontSize: 12.5, color: AppColors.textMedium),
                    maxLines: 2, overflow: TextOverflow.ellipsis),
              ]),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, size: 20, color: AppColors.textLight),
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
        math.pi, math.pi, false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFFE8F5E9));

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
          math.pi + start * math.pi, z.$1 * math.pi, false,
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
    canvas.drawLine(Offset(cx, cy), Offset(nx, ny),
        Paint()
          ..color = AppColors.textDark
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round);
    canvas.drawCircle(Offset(cx, cy), 5, Paint()..color = AppColors.textDark);
  }

  @override
  bool shouldRepaint(_GaugePainter old) => old.value != value;
}

class _StatCard extends StatelessWidget {
  final String label, value, sub;
  final bool   isCircle;
  final double percent;
  final int    streak;
  const _StatCard({required this.label, required this.value, required this.sub,
      this.isCircle = false, this.percent = 0, this.streak = 0});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: isCircle
            ? Row(children: [
                SizedBox(width: 44, height: 44,
                    child: CustomPaint(painter: _CirclePainter(percent: percent))),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(label, style: AppTextStyles.smallText.copyWith(
                      color: AppColors.textDark, fontWeight: FontWeight.w700),
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(sub, style: AppTextStyles.smallText.copyWith(
                      color: AppColors.textMedium), overflow: TextOverflow.ellipsis),
                ])),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Builder(builder: (_) {
                    final s = streak;
                    Color c;
                    if (s <= 10) {
                      c = Colors.orange;
                    } else if (s <= 20) {
                      c = const Color(0xFFC6B400);
                    } else if (s <= 30) {
                      c = AppColors.riskLow;
                    } else {
                      c = AppColors.textDark;
                    }
                    return Text.rich(TextSpan(children: [
                      TextSpan(text: '$s', style: TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w800, color: c)),
                      const TextSpan(text: '/30', style: TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w800, color: AppColors.textDark)),
                    ]));
                  }),
                  const SizedBox(width: 4),
                  Padding(padding: const EdgeInsets.only(bottom: 4),
                      child: Text(sub, style: AppTextStyles.cardSubtitle)),
                ]),
                const SizedBox(height: 4),
                Text(label, style: AppTextStyles.cardSubtitle.copyWith(
                    color: AppColors.textDark, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Column(children: [
                  Row(children: List.generate(8, (i) => Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: i < 7 ? 3 : 0),
                      height: 6,
                      decoration: BoxDecoration(
                          color: i < streak.clamp(0, 30)
                              ? AppColors.primary : AppColors.progressBg,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ))),
                  const SizedBox(height: 3),
                  Row(children: List.generate(8, (i) => Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: i < 7 ? 3 : 0),
                      height: 6,
                      decoration: BoxDecoration(
                          color: (8 + i) < streak.clamp(0, 30)
                              ? AppColors.primary : AppColors.progressBg,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ))),
                  const SizedBox(height: 3),
                  Row(children: List.generate(8, (i) => Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: i < 7 ? 3 : 0),
                      height: 6,
                      decoration: BoxDecoration(
                          color: (16 + i) < streak.clamp(0, 30)
                              ? AppColors.primary : AppColors.progressBg,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ))),
                  const SizedBox(height: 3),
                  Row(children: List.generate(6, (i) => Expanded(
                    child: Container(
                      margin: EdgeInsets.only(right: i < 5 ? 3 : 0),
                      height: 6,
                      decoration: BoxDecoration(
                          color: (24 + i) < streak.clamp(0, 30)
                              ? AppColors.primary : AppColors.progressBg,
                          borderRadius: BorderRadius.circular(2)),
                    ),
                  ))),
                ]),
                if (streak > 30) ...[
                  const SizedBox(height: 4),
                  Text('+${streak - 30} more beyond 30 days',
                      style: AppTextStyles.smallText.copyWith(
                          color: AppColors.primary, fontWeight: FontWeight.w700)),
                ],
              ]),
      );
}

class _CirclePainter extends CustomPainter {
  final double percent;
  const _CirclePainter({required this.percent});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2 - 3;
    canvas.drawCircle(c, r,
        Paint()..style = PaintingStyle.stroke..strokeWidth = 4..color = AppColors.cardBorder);
    canvas.drawArc(Rect.fromCircle(center: c, radius: r),
        -math.pi / 2, 2 * math.pi * percent, false,
        Paint()
          ..style = PaintingStyle.stroke..strokeWidth = 4
          ..strokeCap = StrokeCap.round..color = AppColors.primary);
    final tp = TextPainter(
        text: TextSpan(text: '${(percent * 100).round()}%',
            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w800,
                color: AppColors.textDark)),
        textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(_CirclePainter old) => old.percent != percent;
}

// ══════════════════════════════════════════════════════════════════════════════
// Today's Summary — WEB-STYLE 4×2 GRID
// Row 1: HRV, Mood, Fatigue, Type 2 Diabetes
// Row 2: Cardiovascular, Chronic Stress, Infertility, Depression
// Each tile: icon on top, big bold number, colored severity word, disease
// label underneath — matching the web card exactly (image reference).
// Morning/Evening "Done" pills sit below the grid, also matching web.
// ══════════════════════════════════════════════════════════════════════════════
class _TodaySummaryCard extends StatelessWidget {
  final String morningStatus, eveningStatus;
  final bool   loading;
  final bool   loadingSummary;
  final Map<String, dynamic>? summary;
  final Map<String, dynamic>? moodToday;
  final String? moodSeverity;
  final double? moodCheckValence;
  final double?   latestRmssd;
  final DateTime? latestRmssdAt;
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
    this.latestRmssd,
    this.latestRmssdAt,
    this.moodPredictions,
    this.rppgMetabolic,
    this.rppgStress,
    this.perDiseaseScores,
  });

  static const Map<String, String> _diseaseLabels = <String, String>{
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

  String _fatigueMeaning(double f) => f <= 3 ? 'Good · lots of energy' : f <= 6 ? 'Tired · mid-day feeling' : 'Exhausted · low energy';
  Color  _fatigueColor(double f)   =>
      f <= 3 ? AppColors.riskLow : f <= 6 ? AppColors.warningAmber : AppColors.riskHigh;

  _MetricData _diseaseMetricFromComprehensive(String label) {
    if (perDiseaseScores == null) return const _MetricData.unavailable();
    for (final entry in perDiseaseScores!.entries) {
      final normalizedKey = entry.key.toString().toLowerCase();
      final match = _diseaseLabels[normalizedKey] == label ||
          entry.key.toString() == label;
      if (!match) continue;
      final score = entry.value;
      if (score is! num || score <= 0) continue;
      final pct = (score.toDouble() * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(score.toDouble());
      return _MetricData(
          value: '$pct%', meaning: severity, color: ApiService.getSeverityColor(severity));
    }
    return const _MetricData.unavailable();
  }

  _MetricData _diseaseMetricByKey(String key) {
    if (perDiseaseScores == null) return const _MetricData.unavailable();
    final v = perDiseaseScores![key];
    if (v is num && v > 0) {
      final pct = (v * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(v.toDouble());
      return _MetricData(
          value: '$pct%', meaning: severity, color: ApiService.getSeverityColor(severity));
    }
    return const _MetricData.unavailable();
  }

  _MetricData _diseaseMetricFromMood(String key) {
    final val = moodPredictions?[key];
    if (val is Map && val['risk_score'] != null) {
      final score = (val['risk_score'] as num).toDouble();
      final pct = (score * 100).round().clamp(0, 100);
      final severity = ApiService.getSeverityLevel(score);
      return _MetricData(
          value: '$pct%', meaning: severity, color: ApiService.getSeverityColor(severity));
    }
    return const _MetricData.unavailable();
  }

  _MetricData _infertilityMetric() {
    final byComprehensive = _diseaseMetricByKey('Infertility');
    if (byComprehensive.available) return byComprehensive;
    final inf = rppgStress?['Infertility'];
    if (inf is Map) {
      final insufficient = inf['insufficient_trend_data'] == true;
      if (!insufficient && inf['risk_score'] != null) {
        final score = (inf['risk_score'] as num).toDouble();
        final pct = (score * 100).round().clamp(0, 100);
        final severity = ApiService.getSeverityLevel(score);
        return _MetricData(
            value: '$pct%', meaning: severity, color: ApiService.getSeverityColor(severity));
      }
    }
    return const _MetricData.unavailable();
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: const Center(child: SizedBox(height: 20, width: 20,
            child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final bothDone       = morningStatus == 'complete' && eveningStatus == 'complete';
    final neitherStarted = morningStatus == 'pending'  && eveningStatus == 'pending';

    if (neitherStarted) {
      return Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: const Row(children: [
          Icon(Icons.info_outline, size: 15, color: AppColors.textMedium),
          SizedBox(width: 6),
          Expanded(child: Text('Complete your check-ins to see today\'s summary',
              style: AppTextStyles.cardSubtitle)),
        ]),
      );
    }

    final hrvRmssdToday = (summary?['hrv_rmssd_ms'] as num?)?.toDouble();
    final fatigue        = (summary?['fatigue_mfi5_vas'] as num?)?.toDouble();
    final rmssd          = hrvRmssdToday ?? latestRmssd;

    final hrvMetric = rmssd != null
        ? _MetricData(
            value: rmssd.toStringAsFixed(0),
            meaning: _hrvMeaning(rmssd),
            color: ApiService.getRmssdColor(rmssd))
        : const _MetricData.unavailable();

    // HYBRID: Mood Check (Daily Continuous Tools, 1-9 valence) is the
    // primary source since it's the most specific "how do you feel right
    // now" reading. If it hasn't been logged today, fall back to the old
    // sources (PHQ-4 total, then affect_valence, then severity label) so
    // the tile isn't left blank just because Mood Check was skipped.
    _MetricData moodMetric;
    if (moodCheckValence != null) {
      final v = moodCheckValence!;
      final label = v >= 7 ? 'Positive' : v >= 4 ? 'Neutral' : 'Negative';
      final color = v >= 7
          ? AppColors.riskLow
          : v >= 4 ? AppColors.warningAmber : AppColors.riskHigh;
      moodMetric = _MetricData(value: '${v.round()}', meaning: label, color: color);
    } else {
      final phq4Total = _phq4TotalToday();
      if (phq4Total != null) {
        final normalized = (phq4Total / 12).clamp(0.0, 1.0);
        final severity = ApiService.getSeverityLevel(normalized);
        moodMetric = _MetricData(
            value: '$phq4Total', meaning: severity, color: ApiService.getSeverityColor(severity));
      } else {
        final valence = moodToday?['affect_valence'] ?? moodToday?['affectValence'];
        if (valence is num) {
          final v = valence.round();
          const valenceLabels = {1: 'Negative', 2: 'Neutral', 3: 'Positive'};
          moodMetric = _MetricData(
              value: '$v', meaning: valenceLabels[v] ?? '—', color: AppColors.textMedium);
        } else if (moodSeverity != null && moodSeverity!.isNotEmpty) {
          moodMetric = _MetricData(
              value: moodSeverity!, meaning: '', color: ApiService.getSeverityColor(moodSeverity!));
        } else {
          moodMetric = const _MetricData.unavailable();
        }
      }
    }

    final fatigueMetric = fatigue != null
        ? _MetricData(
            value: fatigue.round().toString(),
            meaning: _fatigueMeaning(fatigue),
            color: _fatigueColor(fatigue))
        : const _MetricData.unavailable();

    final cvdMetric         = _diseaseMetricByKey('CVD');
    final infertilityMetric = _infertilityMetric();
    final t2dMetric         = _diseaseMetricByKey('T2D');
    final stressMetric      = () {
      final byComprehensive = _diseaseMetricByKey('ChronicStress');
      return byComprehensive.available ? byComprehensive : _diseaseMetricFromMood('ChronicStress');
    }();
    final depressionMetric  = _diseaseMetricFromMood('Depression');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: bothDone
                  ? AppColors.riskLow.withOpacity(0.3)
                  : AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // Row 1: HRV, Mood, Fatigue, Type 2 Diabetes
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _WebMetricTile(icon: Icons.favorite_border, label: 'HRV', data: hrvMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.wb_sunny_outlined, label: 'Mood', data: moodMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.trending_up, label: 'Fatigue', data: fatigueMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.opacity, label: 'Type 2 Diabetes', data: t2dMetric)),
        ]),
        const SizedBox(height: 10),

        // Row 2: Cardiovascular, Chronic Stress, Infertility, Depression
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _WebMetricTile(icon: Icons.favorite, label: 'Cardiovascular', data: cvdMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.psychology_alt_outlined, label: 'Chronic Stress', data: stressMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.gps_fixed, label: 'Infertility', data: infertilityMetric)),
          const SizedBox(width: 6),
          Expanded(child: _WebMetricTile(icon: Icons.sentiment_dissatisfied_outlined, label: 'Depression', data: depressionMetric)),
        ]),

        const SizedBox(height: 14),
        Row(children: [
          _StatusPill(label: 'Morning', status: morningStatus),
          const SizedBox(width: 10),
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
  const _MetricData.unavailable()
      : value = '—',
        meaning = 'Not available',
        color = AppColors.textMedium,
        available = false;
}

/// Web-style tile: icon on top (no background circle), big bold number,
/// colored severity word beneath it, disease/metric name label at the very
/// bottom — sized to fit 4-across without overflow. FittedBox wraps every
/// text element so a tight column width scales the text down instead of
/// throwing a RenderFlex overflow.
class _WebMetricTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final _MetricData data;
  const _WebMetricTile({required this.icon, required this.label, required this.data});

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
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AppColors.textDark),
                maxLines: 1,
              ),
            ),
            const SizedBox(height: 2),
            if (data.meaning.isNotEmpty)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  data.meaning,
                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: data.color),
                  maxLines: 1,
                ),
              ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: const TextStyle(fontSize: 9.5, color: AppColors.textMedium, fontWeight: FontWeight.w500),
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
      case 'complete': return AppColors.riskLow;
      case 'partial':  return AppColors.warningAmber;
      case 'missed':   return AppColors.riskHigh;
      default:         return AppColors.textLight;
    }
  }

  String get _statusLabel {
    switch (status) {
      case 'complete': return 'Done';
      case 'partial':  return 'Partial';
      case 'missed':   return 'Missed';
      default:         return 'Pending';
    }
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
            color: _color.withOpacity(0.10),
            borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 7, height: 7,
              decoration: BoxDecoration(color: _color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text('$label: $_statusLabel',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _color)),
        ]),
      );
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String   label;
  final bool     active;
  final VoidCallback onTap;
  const _NavItem({
    required this.icon, required this.label, required this.onTap, this.active = false,
  });

  @override
  Widget build(BuildContext context) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Icon(icon, size: 22,
                  color: active ? AppColors.primary : AppColors.textMedium),
              const SizedBox(height: 3),
              Text(label,
                  style: TextStyle(fontSize: 11,
                      color: active ? AppColors.primary : AppColors.textMedium,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600)),
            ]),
          ),
        ),
      );
}