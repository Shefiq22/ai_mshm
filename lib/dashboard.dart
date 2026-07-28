import 'package:ai_mshm/conversion_list_screen.dart';
import 'package:flutter/material.dart';
import 'dart:math' as math;
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';
import 'app_notifications.dart';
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

  // ── GET /predictions/comprehensive/ (fallback /predictions/pcos/) ─────────
  // NOTE: this block feeds ONLY the top risk gauge (final score / tier /
  // per-disease mini-grid). It is a distinct, intentionally-composite
  // feature and is never used to populate the four live model panels below
  // — that was the source of the mobile/web mismatch and has been removed.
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
  // Each of these is populated from exactly ONE documented live endpoint —
  // the same ones the web dashboard calls. If an endpoint doesn't return a
  // given disease (or fails / guardrails out), that disease simply does not
  // appear. Nothing here is ever backfilled from another model's data or
  // from the cached comprehensive/pcos snapshot.
  bool _loadingPredictions = false;

  Map<String, dynamic>? _symptomIntensity;      // GET /predictions/latest/
  Map<String, dynamic>? _menstrualPredictions;  // POST /menstrual/predict
  Map<String, dynamic>? _rppgMetabolic;         // POST /rppg/predict/metabolic-cardio
  int?    _rppgMetabolicSessionCount;

  bool    _rppgMetabolicUnavailable = false;    // guardrail / call failed outright
  Map<String, dynamic>? _rppgStress;            // POST /rppg/predict/stress-reproductive
  int?    _rppgStressSessionCount;

  bool    _rppgStressUnavailable = false;
  Map<String, dynamic>? _moodPredictions;       // POST /mood/predict/mental-health
  bool    _moodUnavailable = false;             // 422 insufficient data (<3 days)

  static const int _kMetabolicCardioRequiredDays = 30;
  static const int _kStressReproductiveRequiredDays = 7;

  // ── today's summary (SDNN/HRV, RMSSD, fatigue, mood) ──────────────────────
  // GET /checkin/summary/<date>/ (documented §3.12) + GET /mood/history
  // (documented §5.8), reading today's entry out of it. The previously-tried
  // GET /mood/summary/today/ is not in the API reference at all and has been
  // removed — it was just 404ing silently.
  bool _loadingSummary = false;
  Map<String, dynamic>? _checkinSummary;
  Map<String, dynamic>? _moodToday;

  // Latest mood prediction severity from GET /mood/predictions/latest
  String? _moodSeverity;

  // Fallback HRV/RMSSD source (GET /rppg/sessions) used when today's checkin
  // summary doesn't carry hrv_rmssd_ms — e.g. HRV capture was skipped
  // during check-in. Shown labelled as "last capture" rather than hidden.
  double?   _latestRmssd;
  DateTime? _latestRmssdAt;

  // ── tool completion flags ────────────────────────────────────────────────
  bool _mfgDone = false;
  bool _phq4Done = false;
  bool _sleepDone = false;
  bool _moodDone = false;
  bool _focusDone = false;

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
    _loadSex();
    _loadTodayStatus();
    _loadUserProfile();
    _loadComprehensivePrediction();
    _loadAllPredictions();
    _loadTodaySummary();
    _loadLatestRmssd();
    _loadToolsCompletion();
  }

  Future<void> _loadSex() async {
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString('user_sex');
    if (mounted && cached != null) setState(() => _userSex = cached);
  }

  // ── loaders ───────────────────────────────────────────────────────────────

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
      });
      if (_morningStatus == 'complete' && _eveningStatus == 'complete') {
        _triggerMLPipeline();
      }
    } catch (_) {}
    finally { if (mounted) setState(() => _loadingToday = false); }
  }

  /// GET /checkin/summary/<today>/ + GET /mood/history (today's entry only).
  /// Checks both snake_case and camelCase field names — the merged daily
  /// mood row can come back either way depending on which endpoint served
  /// it, and matching only snake_case silently hid the Mood chip.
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

  /// GET /rppg/sessions — fallback HRV/RMSSD source for Today's Summary when
  /// the checkin summary itself has no hrv_rmssd_ms for today (e.g. HRV
  /// capture was skipped). Rather than hiding the metric, we show the most
  /// recent capture and label it as such.
  Future<void> _loadLatestRmssd() async {
    try {
      final res = await ApiService.getRppgSessions();
      debugPrint('>>> _loadLatestRmssd raw: $res');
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
    // Weekly (mFG) — done if assessed within the last 7 days.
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

    // Daily (PHQ-4 + Sleep) — track each individually.
    try {
      final res = await ApiService.getCheckinSummary(ApiService.todayIso);
      final hist = await ApiService.getMoodHistory();
      bool phq4 = false, sleep = false;
      if (ApiService.isSuccess(res)) {
        final d = (res['data'] as Map<String, dynamic>?) ?? {};
        phq4  = d['phq4_item1'] != null;
        sleep = d['sleep_quality'] != null || d['sleep_satisfaction'] != null;
      }
      if (!phq4 || !sleep) {
        if (ApiService.isSuccess(hist)) {
          final data = hist['data'];
          final logs = data is Map && data['logs'] is List ? data['logs'] as List
              : (data is List ? data : []);
          final today = DateTime.now();
          for (final e in logs) {
            if (e is! Map) continue;
            final entry = Map<String, dynamic>.from(e);
            final dateStr = entry['log_date'] ?? entry['logDate'];
            final d = dateStr is String ? DateTime.tryParse(dateStr) : null;
            if (d != null && d.year == today.year && d.month == today.month && d.day == today.day) {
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

    // Continuous (Mood Check / Focus & Memory) — track each individually.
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

  /// GET /predictions/comprehensive/ (falls back to /predictions/pcos/) —
  /// feeds ONLY the top gauge card + per-disease mini-grid underneath it.
  /// Does NOT feed the four live model panels (Symptom Intensity, Menstrual
  /// Health, rPPG/HRV, Mood) — those are loaded independently below.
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

        // Try to extract last-updated timestamp from the response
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
        debugPrint('>>> Comprehensive perDisease keys: ${perDisease.keys.toList()}');
        debugPrint('>>> Comprehensive perDisease values: ${perDisease.entries.map((e) => "${e.key}: ${e.value.runtimeType} = ${e.value}").toList()}');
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
      // Merge Dysmenorrhea from symptom intensity into mood predictions
      // so the Mood Analysis panel can show it
      if (_moodPredictions != null && _symptomIntensity != null) {
        if (!_moodPredictions!.containsKey('Dysmenorrhea')
            && _symptomIntensity!.containsKey('Dysmenorrhea')) {
          _moodPredictions!['Dysmenorrhea'] = _symptomIntensity!['Dysmenorrhea'];
        }
      }
    } catch (_) {}
    finally { if (mounted) setState(() => _loadingPredictions = false); }
  }

  // GET /predictions/latest/ — the single, correct source for the
  // "Symptom Intensity" panel. Each disease is a separate lowercase
  // top-level key with a `score` field. A disease only renders if its key
  // is actually present in the response.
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

  // POST /menstrual/predict — sole source for "Menstrual Health".
  // A 404/empty result (no cycles logged yet) leaves this null, which
  // renders the panel's empty state rather than any fallback numbers.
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

  // POST /rppg/predict/metabolic-cardio + POST /rppg/predict/stress-reproductive
  // — sole source for "rPPG/HRV". Per-disease `insufficient_trend_data`
  // flags (documented in the sample response) drive the "X/30 days · No
  // result yet" state, matching web exactly instead of showing a stale
  // percentage.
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

  // POST /mood/predict/mental-health — sole source for "Mood Analysis".
  // Only Anxiety / Depression / Chronic Stress are read, matching web
  // exactly (PMDD already appears under Symptom Intensity and Menstrual
  // Health — showing it a third time here was mobile-only and is removed).
  // A 422 (insufficient data, <3 days logged) leaves this null.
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
                    ]);
                  },
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                    child: Column(children: [
                      if (_missedYesterday) _missedBanner(),

                      _buildComprehensiveGaugeCard(),
                      const SizedBox(height: 16),

                      Row(children: [
                        Expanded(child: _StatCard(
                            label: 'Data\nCompleteness',
                            value: '$_completeness%',
                            sub:   _completeness < 100 ? 'incomplete' : 'All done!',
                            isCircle: true,
                            percent:  _completeness / 100)),
                        const SizedBox(width: 12),
                        Expanded(child: _StatCard(
                            label: 'Check-in Streak',
                            value: '$_streak/30',
                            sub:   '',
                            streak: _streak)),
                      ]),
                      const SizedBox(height: 20),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.wb_sunny_outlined,
                          iconColor: Colors.orange,
                          label: 'Morning Check-In',
                          subtitle: _morningStatus == 'complete'
                              ? 'Done'
                              : 'Rate fatigue & pelvic pressure',
                          done: _morningStatus == 'complete',
                          onTap: () async {
                            await Navigator.pushNamed(context, AppRoutes.morningCheckin);
                            _loadTodayStatus();
                            _loadComprehensivePrediction();
                            _loadTodaySummary();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.nightlight_round,
                          iconColor: AppColors.primary,
                          label: 'Evening Check-In',
                          subtitle: _eveningStatus == 'complete'
                              ? 'Done'
                              : 'Rate breast soreness & acne',
                          done: _eveningStatus == 'complete',
                          onTap: () async {
                            await Navigator.pushNamed(context, AppRoutes.eveningCheckin);
                            _loadTodayStatus();
                            _loadComprehensivePrediction();
                            _loadTodaySummary();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              const Color(0xFFE53E7A).withOpacity(0.08),
                              AppColors.primary.withOpacity(0.06),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                              color: const Color(0xFFE53E7A).withOpacity(0.3)),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.sensors,
                          iconColor: const Color(0xFFE53E7A),
                          label: 'Measure rPPG HRV',
                          subtitle: 'rPPG Passive Sensing (Capture Raw rPPG Signals — 18+ Physiological Metrics)',
                          done: false,
                          onTap: () =>
                              Navigator.pushNamed(context, AppRoutes.sensor),
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.favorite_border,
                          iconColor: const Color(0xFFE53E7A),
                          label: 'HRV Capture',
                          subtitle: _latestRmssd != null
                              ? 'Last RMSSD ${_latestRmssd!.toStringAsFixed(0)} ms'
                              : 'Capture your heart rate variability',
                          done: _latestRmssd != null &&
                              _latestRmssdAt != null &&
                              DateTime.now().difference(_latestRmssdAt!).inHours < 24,
                          onTap: _openHrvCapture,
                        ),
                      ),
                      const SizedBox(height: 10),

                      if (_userSex != 'male') ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLight,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder),
                          ),
                          child: ToolStatusRow(
                            icon: Icons.calendar_today_outlined,
                            iconColor: const Color(0xFF9C27B0),
                            label: 'Period Tracking',
                            subtitle: 'LengthofCycle · CLV · TotalMensesScore',
                            done: false,
                            onTap: () => Navigator.pushNamed(context, AppRoutes.periodLog),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.content_cut_outlined,
                          iconColor: const Color(0xFF1565C0),
                          label: 'Weekly Tools',
                          subtitle: _mfgDone ? 'Done' : 'Hirsutism (mFG) score',
                          done: _mfgDone,
                          onTap: () async {
                            await Navigator.pushNamed(context, AppRoutes.weeklyTools);
                            _loadToolsCompletion();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.checklist_rtl_outlined,
                          iconColor: const Color(0xFFEF6C00),
                          label: 'Daily Check-In',
                          subtitle: (_phq4Done && _sleepDone) ? 'Done' : 'Mental Wellness · Sleep Quality',
                          done: _phq4Done && _sleepDone,
                          onTap: () async {
                            await Navigator.pushNamed(context, AppRoutes.dailyTools);
                            _loadToolsCompletion();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.bolt_outlined,
                          iconColor: const Color(0xFF7B5EA7),
                          label: 'Daily Continuous Check-In',
                          subtitle: (_moodDone && _focusDone) ? 'Done' : 'Hourly & 4-hourly tracking',
                          done: _moodDone && _focusDone,
                          onTap: () async {
                            await Navigator.pushNamed(context, AppRoutes.continuousTools);
                            _loadToolsCompletion();
                          },
                        ),
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceLight,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: ToolStatusRow(
                          icon: Icons.show_chart,
                          iconColor: AppColors.riskLow,
                          label: 'Risk Trends',
                          subtitle: 'View your history',
                          done: false,
                          onTap: () => Navigator.pushNamed(context, AppRoutes.riskTrend),
                        ),
                      ),
                      const SizedBox(height: 24),

                      _buildPredictionsPanel(),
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

  // ── comprehensive gauge card (unchanged from prior behavior) ──────────────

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
    final pcosScore    = _pcosSpecificScore.clamp(0.0, 1.0);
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
          Text(_userSex == 'male' ? 'MAMH Risk Score' : 'PMOS Risk Score',
              style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
          Row(children: [
            if (_dataCompletenessPct > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(20)),
                child: Text('$_dataCompletenessPct% data',
                    style: const TextStyle(fontSize: 10,
                        color: AppColors.primary, fontWeight: FontWeight.w700)),
              ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: _loadComprehensivePrediction,
              child: const Icon(Icons.refresh, size: 18, color: AppColors.textMedium),
            ),
          ]),
        ]),
        const SizedBox(height: 2),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(_riskScoreFullName,
              style: const TextStyle(fontSize: 11, color: AppColors.textMedium)),
        ),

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

        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          decoration: BoxDecoration(
              color: tierColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(20)),
          child: Text(
            isPending
                ? 'Complete check-ins to generate score'
                : 'Risk Tier: $_riskTier',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                color: isPending ? AppColors.textMedium : tierColor),
          ),
        ),

        if (!isPending && _comprehensiveLastUpdated != null) ...[
          const SizedBox(height: 6),
          Text(
            'Last updated: ${_relativeTime(_comprehensiveLastUpdated)}',
            style: const TextStyle(fontSize: 11, color: AppColors.textLight),
          ),
        ],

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

        if (!isPending && pcosScore > 0) ...[
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                  color: _tierColor(_pcosSpecificRiskTier(pcosScore)).withOpacity(0.10),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                      color: _tierColor(_pcosSpecificRiskTier(pcosScore)).withOpacity(0.3))),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.circle, size: 8, color: AppColors.primary),
                const SizedBox(width: 6),
                Text(
                  '${_userSex == 'male' ? 'MAMH' : 'PMOS'}-specific: ${pcosScore.toStringAsFixed(2)} / 1.00  '
                  '(${_pcosSpecificRiskTier(pcosScore)})',
                  style: const TextStyle(fontSize: 11,
                      color: AppColors.textMedium, fontWeight: FontWeight.w600),
                ),
              ]),
            ),
          ]),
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

        if (_perDiseaseScores.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Divider(height: 1, color: AppColors.cardBorder),
          const SizedBox(height: 12),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Per-Disease Breakdown',
                style: AppTextStyles.smallText.copyWith(
                    fontWeight: FontWeight.w800,
                    color: AppColors.textMedium,
                    letterSpacing: 0.5)),
            GestureDetector(
              onTap: () => Navigator.pushNamed(context, AppRoutes.riskScore),
              child: Text('Full analysis →',
                  style: AppTextStyles.smallText.copyWith(
                      color: AppColors.primary, fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 8),
          _buildPerDiseaseGrid(),
        ],
      ]),
    );
  }

  String _pcosSpecificRiskTier(double score) {
    if (score < 0.25) return 'Low';
    if (score < 0.50) return 'Moderate';
    if (score < 0.75) return 'High';
    return 'Critical';
  }

  Widget _buildPerDiseaseGrid() {
    final entries = _perDiseaseScores.entries.toList();
    final rows    = <Widget>[];
    for (int i = 0; i < entries.length; i += 3) {
      final chunk = entries.sublist(i, math.min(i + 3, entries.length));
      rows.add(Row(children: [
        for (int j = 0; j < chunk.length; j++) ...[
          Expanded(child: _DiseaseMiniCell(
              label: chunk[j].key, score: chunk[j].value)),
          if (j < chunk.length - 1) const SizedBox(width: 6),
        ],
        for (int k = chunk.length; k < 3; k++) ...[
          const SizedBox(width: 6),
          const Expanded(child: SizedBox()),
        ],
      ]));
      if (i + 3 < entries.length) rows.add(const SizedBox(height: 6));
    }
    return Column(children: rows);
  }

  // ── per-model predictions panel ───────────────────────────────────────────

  Widget _buildPredictionsPanel() {
    final anyLoading = _loadingPredictions &&
        _symptomIntensity == null && _menstrualPredictions == null &&
        _rppgMetabolic == null && _rppgStress == null && _moodPredictions == null;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          child: Row(children: [
            const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('Downstream Disease Risk Prediction',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
            ),
            if (_loadingPredictions)
              const SizedBox(width: 16, height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
            else
              GestureDetector(
                onTap: _loadAllPredictions,
                child: const Icon(Icons.refresh, size: 18, color: AppColors.textMedium),
              ),
          ]),
        ),
        const SizedBox(height: 4),
        const Divider(height: 20, indent: 16, endIndent: 16),

        if (anyLoading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator(color: AppColors.primary)),
          )
        else ...[
          _PredictionSection(
            icon: '📝', label: 'Symptom Intensity',
            subtitle: 'From check-in symptom data',
            data: _symptomIntensityData(),
            loading: _loadingPredictions && _symptomIntensity == null,
            emptyMessage: 'Complete daily check-ins to see symptom risk scores.',
          ),
          if (_userSex != 'male') ...[
            const Divider(height: 1, indent: 16, endIndent: 16),
            _PredictionSection(
              icon: '🩺', label: 'Menstrual Health',
              subtitle: 'From period cycle logs',
              data: _menstrualData(),
              loading: _loadingPredictions && _menstrualPredictions == null,
              emptyMessage: 'Log at least 1 period cycle to see menstrual risk scores.',
            ),
          ],
          const Divider(height: 1, indent: 16, endIndent: 16),
          _PredictionSection(
            icon: '📷', label: 'rPPG/HRV',
            subtitle: 'From HRV capture',
            data: _rppgData(),
            loading: _loadingPredictions &&
                _rppgMetabolic == null && _rppgStress == null &&
                !_rppgMetabolicUnavailable && !_rppgStressUnavailable,
            emptyMessage:
                'Complete an HRV capture during check-in to see rPPG predictions.',
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          _PredictionSection(
            icon: '🧠', label: 'Mood Analysis',
            subtitle: 'From PHQ-4 & affect logs',
            data: _moodData(),
            loading: _loadingPredictions && _moodPredictions == null && !_moodUnavailable,
            emptyMessage: 'Log mood data for 3+ days to unlock mood predictions.',
          ),
        ],
        const SizedBox(height: 4),
      ]),
    );
  }

  // ── data extractors — each reads from exactly one live source, and only
  //    emits a row when that source actually contains the disease. Nothing
  //    is ever defaulted to 0 or filled in from a different model. ─────────

  List<_PredRow> _symptomIntensityData() {
    final source = _symptomIntensity;
    if (source == null) return [];
    final order = ['Infertility', 'Dysmenorrhea', 'PMDD', 'Endometrial', 'T2D', 'CVD'];
    final rows = <_PredRow>[];
    for (final label in order) {
      final val = source[label];
      if (val is Map && val['score'] != null) {
        rows.add(_PredRow(label: label, pct: _toPct(val['score'])));
      }
    }
    return rows;
  }

  List<_PredRow> _menstrualData() {
    final source = _menstrualPredictions;
    if (source == null) return [];
    final order = ['Infertility', 'Dysmenorrhea', 'PMDD', 'Endometrial', 'T2D', 'CVD'];
    final rows = <_PredRow>[];
    for (final label in order) {
      final val = source[label];
      if (val is Map && val['risk_score'] != null) {
        rows.add(_PredRow(label: label, pct: _toPct(val['risk_score'])));
      }
    }
    return rows;
  }

  // FIXED: previously any disease whose entry was present but had neither
  // insufficient_trend_data==true NOR a non-null risk_score (e.g. a
  // reliability_warning-only entry, or a key genuinely missing from one of
  // the two rPPG endpoints) was silently dropped — this is how Type 2
  // Diabetes disappeared from the panel. addRow() below now always renders
  // *something* for every key that is actually present in the response,
  // instead of requiring one of exactly two shapes to match.
  List<_PredRow> _rppgData() {
    final rows = <_PredRow>[];

    void addRow(Map<String, dynamic>? source, String key, String label,
        int? sessionCount, int requiredDays) {
      final val = source?[key];
      if (val is! Map) return; // key genuinely absent from this response
      final insufficient = val['insufficient_trend_data'] == true;
      final score = val['risk_score'];
      if (!insufficient && score != null) {
        rows.add(_PredRow(label: label, pct: _toPct(score)));
      } else if (insufficient) {
        rows.add(_PredRow(
          label: label, pct: 0,
          displayText: '${sessionCount ?? 0}/$requiredDays days · No result yet',
        ));
      } else {
        rows.add(_PredRow(
          label: label, pct: 0,
          displayText: (val['reliability_warning'] as String?) ?? 'No result yet',
        ));
      }
    }

    if (_rppgMetabolic != null) {
      addRow(_rppgMetabolic, 'CVD', 'Cardiovascular Disease',
          _rppgMetabolicSessionCount, _kMetabolicCardioRequiredDays);
      addRow(_rppgMetabolic, 'T2D', 'Type 2 Diabetes',
          _rppgMetabolicSessionCount, _kMetabolicCardioRequiredDays);
      addRow(_rppgMetabolic, 'HeartFailure', 'Heart Failure',
          _rppgMetabolicSessionCount, _kMetabolicCardioRequiredDays);
      addRow(_rppgMetabolic, 'Metabolic', 'Metabolic Syndrome',
          _rppgMetabolicSessionCount, _kMetabolicCardioRequiredDays);
    } else if (_rppgMetabolicUnavailable) {
      rows.add(const _PredRow(
        label: 'Cardiovascular Disease', pct: 0,
        displayText: 'Not enough HRV sessions yet',
      ));
      rows.add(const _PredRow(
        label: 'Type 2 Diabetes', pct: 0,
        displayText: 'Not enough HRV sessions yet',
      ));
    }

    if (_rppgStress != null) {
      addRow(_rppgStress, 'Stress', 'Stress',
          _rppgStressSessionCount, _kStressReproductiveRequiredDays);
      addRow(_rppgStress, 'Infertility', 'Infertility',
          _rppgStressSessionCount, _kStressReproductiveRequiredDays);
    }

    return rows;
  }

  List<_PredRow> _moodData() {
    final source = _moodPredictions;
    if (source == null) return [];
    final order = {
      'Anxiety': 'Anxiety',
      'Depression': 'Depress.',
      'ChronicStress': 'ChroStress',
      'Dysmenorrhea': 'Dysmenorrhea',
    };
    final rows = <_PredRow>[];
    for (final e in order.entries) {
      final val = source[e.key];
      if (val is Map && val['risk_score'] != null) {
        rows.add(_PredRow(label: e.value, pct: _toPct(val['risk_score'])));
      }
    }
    return rows;
  }

  int _toPct(dynamic val) {
    double score = 0;
    if (val is num) { score = val.toDouble(); }
    else if (val is Map) {
      final s = val['risk_score'] ?? val['score'];
      score = (s as num?)?.toDouble() ?? 0.0;
    }
    if (score > 1.0) return score.round().clamp(0, 100);
    return (score * 100).round().clamp(0, 100);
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
            _NavItem(icon: Icons.person_outline, label: 'Profile',
                onTap: () => Navigator.pushNamed(context, AppRoutes.profile)),
          ]),
        ),
      );
}

// ─── Per-disease mini cell (gauge card's grid — unchanged) ────────────────────

class _DiseaseMiniCell extends StatelessWidget {
  final String label;
  final double score;
  const _DiseaseMiniCell({required this.label, required this.score});

  Color get _color {
    if (score < 0.25) return AppColors.riskLow;
    if (score < 0.50) return AppColors.warningAmber;
    if (score < 0.75) return AppColors.riskHigh;
    return AppColors.riskCritical;
  }

  @override
  Widget build(BuildContext context) {
    final pct = (score * 100).round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
          color: _color.withOpacity(0.09),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: _color.withOpacity(0.25))),
      child: Column(children: [
        Text(label,
            style: const TextStyle(fontSize: 10, color: AppColors.textDark,
                fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis),
        const SizedBox(height: 3),
        Text('$pct%',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: _color)),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: score.clamp(0.0, 1.0),
            minHeight: 3,
            backgroundColor: _color.withOpacity(0.15),
            valueColor: AlwaysStoppedAnimation<Color>(_color),
          ),
        ),
      ]),
    );
  }
}

// ─── Downstream risk prediction section widgets ───────────────────────────────

class _PredRow {
  final String label;
  final int    pct;
  /// When set, this text is shown instead of "$pct%" — used for the
  /// rPPG "X/30 days · No result yet" guardrail state.
  final String? displayText;
  const _PredRow({required this.label, required this.pct, this.displayText});
}

class _PredictionSection extends StatelessWidget {
  final String         icon, label, subtitle, emptyMessage;
  final List<_PredRow> data;
  final bool           loading;

  const _PredictionSection({
    required this.icon, required this.label, required this.subtitle,
    required this.data, required this.loading, required this.emptyMessage,
  });

  Color _pctColor(int pct) {
    if (pct < 40) return AppColors.riskLow;
    if (pct < 60) return AppColors.warningAmber;
    if (pct < 80) return AppColors.riskHigh;
    return AppColors.riskCritical;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(icon, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800,
                      color: AppColors.textDark)),
              Text(subtitle,
                  style: const TextStyle(fontSize: 11, color: AppColors.textMedium)),
            ]),
          ]),
          const SizedBox(height: 10),
          if (loading)
            const Center(child: Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(width: 20, height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.primary)),
            ))
          else if (data.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(8)),
              child: Row(children: [
                const Icon(Icons.info_outline, size: 14, color: AppColors.textMedium),
                const SizedBox(width: 8),
                Expanded(child: Text(emptyMessage, style: AppTextStyles.smallText)),
              ]),
            )
          else
            _buildGrid(),
        ]),
      );

  Widget _buildGrid() {
    final rows = <Widget>[];
    for (int i = 0; i < data.length; i += 3) {
      final chunk = data.sublist(i, math.min(i + 3, data.length));
      rows.add(Row(children: [
        for (int j = 0; j < chunk.length; j++) ...[
          Expanded(child: _PredCell(
              row: chunk[j],
              color: chunk[j].displayText != null
                  ? AppColors.textMedium
                  : _pctColor(chunk[j].pct))),
          if (j < chunk.length - 1) const SizedBox(width: 6),
        ],
        for (int k = chunk.length; k < 3; k++) ...[
          const SizedBox(width: 6),
          const Expanded(child: SizedBox()),
        ],
      ]));
      if (i + 3 < data.length) rows.add(const SizedBox(height: 6));
    }
    return Column(children: rows);
  }
}

class _PredCell extends StatelessWidget {
  final _PredRow row;
  final Color    color;
  const _PredCell({required this.row, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        decoration: BoxDecoration(
            color: color.withOpacity(0.09),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withOpacity(0.25))),
        child: Column(children: [
          Text(row.label,
              style: const TextStyle(fontSize: 11, color: AppColors.textDark,
                  fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Text(
            row.displayText ?? '${row.pct}%',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: row.displayText != null ? 10 : 14,
                fontWeight: FontWeight.w800, color: color),
          ),
        ]),
      );
}

// ─── Gauge painter / stat cards (unchanged) ────────────────────────────────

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
                // 30-day streak track — 4 rows of bars instead of 1 cramped line.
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

// ── Today's Summary card — HRV (SDNN) and RMSSD are shown as SEPARATE
//    metrics (they are not the same measurement): SDNN is the general "HRV"
//    figure, RMSSD reflects short-term parasympathetic tone and gets its own
//    interpreted status (Low / Moderate / Healthy) and color via
//    ApiService.getRmssdStatus/getRmssdColor. Fatigue and Mood chips are
//    always shown (with an explicit "not captured/logged yet" state) so it's
//    obvious when it's a data gap rather than a UI bug. ─────────────────────
class _TodaySummaryCard extends StatelessWidget {
  final String morningStatus, eveningStatus;
  final bool   loading;
  final bool   loadingSummary;
  final Map<String, dynamic>? summary;
  final Map<String, dynamic>? moodToday;
  final String? moodSeverity;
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
    this.latestRmssd,
    this.latestRmssdAt,
    this.moodPredictions,
    this.rppgMetabolic,
    this.rppgStress,
    this.perDiseaseScores,
  });

  int _riskPct(dynamic val) {
    if (val is num) return (val.toDouble() * 100).round().clamp(0, 100);
    if (val is Map) {
      final s = val['risk_score'] ?? val['score'];
      if (s is num) return (s.toDouble() * 100).round().clamp(0, 100);
    }
    return 0;
  }

  static String _diseaseLabel(String key) {
    const labels = <String, String>{
      'cardiovascular_disease': 'Cardiovascular',
      'cardiovascular_risk': 'Cardiovascular',
      'cardiovascular_risk_score': 'Cardiovascular',
      'type_2_diabetes': 'Type 2 Diabetes',
      't2d_risk': 'Type 2 Diabetes',
      't2d_metabolic_risk_index': 'Type 2 Diabetes',
      'chronic_stress': 'Chronic Stress',
      'chronic_stress_severity': 'Chronic Stress',
      'depression': 'Depression',
      'infertility': 'Infertility',
      'infertility_reproductive_risk': 'Infertility',
      'heart_failure': 'Heart Failure',
      'heart_failure_alert_score': 'Heart Failure',
      'metabolic_syndrome': 'Metabolic Syndrome',
      'metabolic_syndrome_risk': 'Metabolic Syndrome',
      'dysmenorrhea': 'Dysmenorrhea',
      'pmdd': 'PMDD',
      'endometrial': 'Endometrial',
      'sleep_quality': 'Sleep Quality',
      'focus_memory': 'Focus & Memory',
      'mental_wellness': 'Mental Wellness',
      'mood_score': 'Mood Score',
    };
    return labels[key.toLowerCase()] ?? key;
  }

  List<Widget> _buildRiskChips() {
    final chips = <MapEntry<String, int>>[];

    // T2D + CVD from comprehensive per-disease scores
    if (perDiseaseScores != null && perDiseaseScores!.isNotEmpty) {
      for (final entry in perDiseaseScores!.entries) {
        if (entry.value <= 0) continue;
        final label = _diseaseLabel(entry.key);
        if (label == 'Type 2 Diabetes' || label == 'Cardiovascular') {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        }
      }
    }

    // Chronic Stress + Depression from mood predictions
    if (moodPredictions != null) {
      final cs = moodPredictions!['ChronicStress'];
      if (cs is Map && cs['risk_score'] != null) {
        chips.add(MapEntry('Chronic Stress', _riskPct(cs['risk_score'])));
      }
      final dep = moodPredictions!['Depression'];
      if (dep is Map && dep['risk_score'] != null) {
        chips.add(MapEntry('Depression', _riskPct(dep['risk_score'])));
      }
    }

    // Infertility from rPPG stress
    if (rppgStress != null) {
      final inf = rppgStress!['Infertility'];
      if (inf is Map) {
        final insufficient = inf['insufficient_trend_data'] == true;
        if (!insufficient && inf['risk_score'] != null) {
          chips.add(MapEntry('Infertility', _riskPct(inf['risk_score'])));
        } else {
          chips.add(MapEntry('Infertility', -1));
        }
      }
    }

    // Fallback: try perDiseaseScores for any missing ones
    if (perDiseaseScores != null && perDiseaseScores!.isNotEmpty) {
      final hasT2D = chips.any((e) => e.key == 'Type 2 Diabetes');
      final hasCVD = chips.any((e) => e.key == 'Cardiovascular');
      final hasChronic = chips.any((e) => e.key == 'Chronic Stress');
      final hasDepression = chips.any((e) => e.key == 'Depression');
      final hasInfertility = chips.any((e) => e.key == 'Infertility');
      for (final entry in perDiseaseScores!.entries) {
        if (entry.value <= 0) continue;
        final label = _diseaseLabel(entry.key);
        if (label == 'Type 2 Diabetes' && !hasT2D) {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        } else if (label == 'Cardiovascular' && !hasCVD) {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        } else if (label == 'Chronic Stress' && !hasChronic) {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        } else if (label == 'Depression' && !hasDepression) {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        } else if (label == 'Infertility' && !hasInfertility) {
          chips.add(MapEntry(label, (entry.value * 100).round().clamp(0, 100)));
        }
      }
    }

    if (chips.isEmpty) return [];

    // Group into rows of 4
    final rows = <Widget>[];
    for (int i = 0; i < chips.length; i += 4) {
      final chunk = chips.sublist(i, (i + 4 < chips.length) ? i + 4 : chips.length);
      rows.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: chunk.map((e) {
            final isUnavailable = e.value == -1;
            final c = isUnavailable
                ? AppColors.textMedium
                : e.value < 30
                    ? AppColors.riskLow
                    : e.value < 60
                        ? AppColors.warningAmber
                        : AppColors.riskHigh;
            return _MetricChip(
              icon: Icons.monitor_heart,
              label: e.key,
              value: isUnavailable ? 'Pending' : '${e.value}%',
              color: c,
            );
          }).toList(),
        ),
      ));
    }
    return rows;
  }

  // Shows the mood as a meaningful label. Priority:
  // 1. Mood prediction severity from GET /mood/predictions/latest (e.g. "Minimal", "Mild", "Moderate")
  // 2. Affect valence mapped to human-readable label (1→Low, 2→Neutral, 3→Positive)
  // 3. PHQ-4 total mapped to wellness level
  String? _moodValue() {
    // Priority 1: affect_valence from today's mood log (matches web app)
    final valence = moodToday?['affect_valence'] ?? moodToday?['affectValence'];
    if (valence is num) {
      final v = valence.round();
      if (v == 1) return 'Low';
      if (v == 2) return 'Neutral';
      if (v == 3) return 'Positive';
      return '$v';
    }

    // Priority 2: severity from mood predictions (e.g. "Minimal", "Mild", "Moderate")
    if (moodSeverity != null && moodSeverity!.isNotEmpty) return moodSeverity;

    // Priority 3: PHQ-4 total from today's mood log
    final phq4Total = moodToday?['phq4_total'];
    if (phq4Total is num) {
      final t = phq4Total.round();
      if (t <= 2) return 'Well';
      if (t <= 5) return 'Mild concern';
      if (t <= 9) return 'Moderate';
      return 'Elevated';
    }

    return null;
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

    final hrvRmssdToday  = (summary?['hrv_rmssd_ms'] as num?)?.toDouble();
    final fatigue        = (summary?['fatigue_mfi5_vas'] as num?)?.toDouble();
    final moodValue       = _moodValue();

    // Prefer today's own RMSSD capture; fall back to the most recent rPPG
    // session rather than hiding it entirely.
    final rmssd            = hrvRmssdToday ?? latestRmssd;
    final rmssdIsFallback   = hrvRmssdToday == null && latestRmssd != null;

    final hasAnyData = rmssd != null || fatigue != null || moodValue != null;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: bothDone
                  ? AppColors.riskLow.withOpacity(0.3)
                  : AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          _StatusDot(label: 'Morning', status: morningStatus),
          const SizedBox(width: 20),
          _StatusDot(label: 'Evening', status: eveningStatus),
        ]),
        if (bothDone) ...[
          const SizedBox(height: 10),
          const Row(children: [
            Icon(Icons.check_circle, size: 14, color: AppColors.riskLow),
            SizedBox(width: 6),
            Text('Both complete — Downstream risk predictions running',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700,
                    color: AppColors.riskLow)),
          ]),
        ],

        if (loadingSummary && !hasAnyData) ...[
          const SizedBox(height: 12),
          const Center(child: SizedBox(height: 18, width: 18,
              child: CircularProgressIndicator(strokeWidth: 2))),
        ] else ...[
          const SizedBox(height: 14),
          const Divider(height: 1, color: Color(0xFFF2F4F7)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            _MetricChip(
              icon: Icons.favorite_border,
              label: 'HRV',
              value: rmssd != null
                  ? '${rmssd.toStringAsFixed(0)} ms'
                      '${rmssdIsFallback ? ' · last capture' : ''}'
                      '  •  ${ApiService.getRmssdStatus(rmssd)}'
                  : 'Not captured yet',
              color: rmssd != null ? ApiService.getRmssdColor(rmssd) : const Color(0xFF3A7BD5),
            ),
            _MetricChip(
              icon: Icons.battery_2_bar_outlined,
              label: 'Fatigue',
              value: fatigue != null ? '${fatigue.toStringAsFixed(1)}/10' : 'Not logged yet',
              color: const Color(0xFFFFB347),
            ),
            _MetricChip(
              icon: Icons.mood_outlined,
              label: 'Mood',
              value: moodValue ?? 'Not logged yet',
              color: const Color(0xFF4CAF9A),
            ),
          ]),
          if (rmssd != null) ...[
            const SizedBox(height: 8),
            Text(
              ApiService.getRmssdDescription(rmssd),
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                  color: ApiService.getRmssdColor(rmssd)),
            ),
          ],
          // ── downstream risk chips ─────────────────────────────────────────
          ..._buildRiskChips(),
        ],
      ]),
    );
  }
}

class _MetricChip extends StatelessWidget {
  final IconData icon;
  final String   label, value;
  final Color    color;
  const _MetricChip({
    required this.icon, required this.label, required this.value, required this.color,
  });

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
            color: color.withOpacity(0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: color.withOpacity(0.3))),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700,
                  color: AppColors.textMedium),
                  overflow: TextOverflow.ellipsis, maxLines: 1),
              Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800,
                  color: AppColors.textDark),
                  overflow: TextOverflow.ellipsis, maxLines: 1),
            ]),
          ),
        ]),
      );
}

class _StatusDot extends StatelessWidget {
  final String label, status;
  const _StatusDot({required this.label, required this.status});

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
  Widget build(BuildContext context) => Row(children: [
        Container(width: 8, height: 8,
            decoration: BoxDecoration(color: _color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text('$label: $_statusLabel',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _color)),
      ]);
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