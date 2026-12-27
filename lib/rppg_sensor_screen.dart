import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'api_service.dart';
import 'hrv_history.dart';
import 'rppg_capture_screen.dart';

class RppgSensorScreen extends StatefulWidget {
  const RppgSensorScreen({super.key});
  @override
  State<RppgSensorScreen> createState() => _RppgSensorScreenState();
}

class _RppgSensorScreenState extends State<RppgSensorScreen> {
  bool _loading = true;
  String? _error;

  Map<String, dynamic>? _latestSession;
  Map<String, dynamic>? _regressionScores;
  String? _moodLabel;
  double? _moodConfidence;
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _hrvHistory = [];
  int _nSessions = 0;
  String? _userSex;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final sex = prefs.getString('user_sex');
      if (sex != null && sex.isNotEmpty && mounted) {
        setState(() => _userSex = sex);
      }
    });
    // _load() kicks off _loadHrvHistory() first, so local history still shows
    // immediately while the Render backend is cold-starting.
    _load();
  }

  /// Loads HRV sessions from the local store and merges in the server-side
  /// /rppg/sessions and /rppg-v8/sessions lists when they are reachable.
  ///
  /// The legacy endpoint omits heart rate, while v8 carries it (plus signal
  /// quality). v8 rows are listed first so they win de-duplication when the
  /// same session exists in both stores.
  Future<void> _loadHrvHistory() async {
    final local = await HrvHistoryStore.load();
    if (mounted) {
      setState(() => _hrvHistory = HrvHistoryStore.merge(local, const []));
    }

    List<Map<String, dynamic>> server = [];
    try {
      Future<Map<String, dynamic>> safe(Future<Map<String, dynamic>> f) async {
        try {
          return await f;
        } catch (_) {
          return const {};
        }
      }

      final res = await Future.wait([
        safe(ApiService.getRppgSessions()),
        safe(ApiService.getRppgV8Sessions()),
      ]);
      server = [
        ..._serverHrvSessions(res[1]),
        ..._serverHrvSessions(res[0]),
      ];
    } catch (_) {}

    if (mounted) {
      setState(() => _hrvHistory = HrvHistoryStore.merge(local, server));
    }
  }

  /// Normalises a session list from either `/rppg/sessions` (snake_case) or
  /// `/rppg-v8/sessions` (camelCase) into the shape [HrvHistoryStore] and the
  /// history card expect.
  List<Map<String, dynamic>> _serverHrvSessions(Map<String, dynamic> res) {
    if (!ApiService.isSuccess(res)) return const [];
    final data = res['data'];
    final raw = data is List
        ? data
        : (data is Map && data['sessions'] is List
            ? data['sessions'] as List
            : const []);
    return raw.whereType<Map>().map((e) {
      final s = Map<String, dynamic>.from(e);
      return <String, dynamic>{
        'at': s['capturedAt'] ??
            s['captured_at'] ??
            s['created_at'] ??
            s['recorded_at'] ??
            s['timestamp'],
        'rmssd': s['rmssd'],
        'hr': s['heartRate'] ?? s['heart_rate'] ?? s['hr'],
        'quality': s['sessionQuality'] ?? s['session_quality'],
        'source': 'server',
      };
    }).toList();
  }

  Future<void> _load() async {
    _loadHrvHistory();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await ApiService.getPassiveSensingSummary();
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        final rawSessions = data['sessions'];
        final sessions = rawSessions is List ? rawSessions : <dynamic>[];
        final regression = data['regression'] as Map<String, dynamic>?;
        final mood = data['mood_check'] as Map<String, dynamic>?;

        Map<String, dynamic>? latest;
        if (sessions.isNotEmpty) {
          latest = Map<String, dynamic>.from(sessions.first as Map);
        }
        // The predict payload can carry a richer latest-session object
        // (feature vector). Merge it underneath the session row so fields
        // the sessions list omits still render.
        final latestMetrics =
            data['latest_session_metrics'] as Map<String, dynamic>?;
        if (latestMetrics != null) {
          latest = {...latestMetrics, ...?latest};
        }

        // Parse mood from best_prediction format
        String? moodLabel;
        double? moodConfidence;
        if (mood != null) {
          final best = mood['best_prediction'] as Map<String, dynamic>?;
          moodLabel =
              best?['label'] as String? ?? mood['mood_class'] as String?;
          moodConfidence = (best?['confidence'] as num?)?.toDouble() ??
              (mood['confidence'] as num?)?.toDouble();
        }

        if (mounted)
          setState(() {
            _latestSession = latest;
            _regressionScores = regression;
            _moodLabel = moodLabel;
            _moodConfidence = moodConfidence;
            _nSessions = data['nSessions'] as int? ?? sessions.length;
            _sessions = sessions
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList();
          });

        debugPrint('>>> Sensing regression keys: ${regression?.keys.toList()}');
        debugPrint(
            '>>> Sensing regression values: ${regression?.entries.map((e) => "${e.key}: ${e.value.runtimeType} = ${e.value}").toList()}');
        debugPrint('>>> Sensing mood: $mood');
        debugPrint('>>> Sensing latest session keys: ${latest?.keys.toList()}');
      } else {
        if (mounted)
          setState(() => _error =
              'Sensing data not available yet. Start a capture to begin tracking.');
      }
    } catch (e) {
      debugPrint('>>> Sensing screen load error: $e');
      if (mounted)
        setState(() => _error =
            'Sensing data not available yet. Start a capture to begin tracking.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openCapture() async {
    await Navigator.push<Map<String, dynamic>>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            const RppgCaptureScreen(isOnboarding: false, passiveSensing: true),
      ),
    );
    // Refresh even when the user presses back without saving, so a successful
    // save is never missed.
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.primary,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Passive Sensing',
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: Colors.white)),
              Text('rPPG V8 — Autonomic health monitoring',
                  style: TextStyle(fontSize: 12, color: Colors.white70)),
            ]),
      ),
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: _load,
          child: _loading && _hrvHistory.isEmpty
              ? const Center(
                  child: CircularProgressIndicator(color: AppColors.primary))
              : ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (_error != null) _errorBanner(),
                    _captureStatusCard(),
                    const SizedBox(height: 16),
                    if (_hrvHistory.isNotEmpty) ...[
                      _hrvHistoryCard(),
                      const SizedBox(height: 16),
                    ],
                    if (_latestSession != null) ...[
                      _latestSessionCard(),
                      const SizedBox(height: 16),
                    ],
                    if (_regressionScores != null &&
                        _regressionScores!.isNotEmpty) ...[
                      _regressionScoresCard(),
                      const SizedBox(height: 16),
                    ],
                    if (_moodLabel != null) ...[
                      _moodCheckCard(),
                      const SizedBox(height: 16),
                    ],
                    if (_sessions.isNotEmpty)
                      _sessionHistoryCard()
                    else
                      _emptyStateCard(),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _errorBanner() => Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppColors.warningAmber.withOpacity(0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
        child: Row(children: [
          const Icon(Icons.info_outline,
              size: 16, color: AppColors.warningAmber),
          const SizedBox(width: 8),
          Expanded(
              child: Text(_error!,
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.warningAmber))),
        ]),
      );

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cardBorder)),
        child: child,
      );

  Widget _captureStatusCard() => _card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Row(children: [
              Icon(Icons.access_time, size: 18, color: AppColors.primary),
              SizedBox(width: 8),
              Text('Capture Status', style: AppTextStyles.cardTitle),
            ]),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                  color: AppColors.riskLow.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20)),
              child: const Text('Ready',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppColors.riskLow)),
            ),
          ]),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _openCapture,
                icon: const Icon(Icons.camera_alt_outlined,
                    color: Colors.white, size: 18),
                label: const Text('Start Capture'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.show_chart,
                  size: 18, color: AppColors.primary),
              label: const Text('Refresh',
                  style: TextStyle(color: AppColors.primary)),
              style: OutlinedButton.styleFrom(
                // Explicit finite width: the global theme used to force
                // Size(double.infinity, 56), which made this button
                // inside a Row request infinite width and crash the
                // screen (the "empty Passive Sensing" bug).
                minimumSize: const Size(0, 48),
                padding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 14),
                side: const BorderSide(color: AppColors.primary),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ]),
        ]),
      );

  Widget _latestSessionCard() {
    final ts = _sessionValue([
          'recorded_at',
          'capturedAt',
          'captured_at',
          'created_at',
          'timestamp'
        ]) ??
        '';
    String metric(List<String> keys, {String suffix = ''}) {
      final v = _sessionValue(keys);
      if (v == null) return '—';
      if (v is num) {
        return '${v.toStringAsFixed(v.abs() < 10 ? 3 : 2)}$suffix';
      }
      return '$v$suffix';
    }

    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.auto_awesome, size: 18, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
              child:
                  Text('Latest Session — $ts', style: AppTextStyles.cardTitle)),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          _metricPill('ASI', metric(['asi'])),
          _metricPill('AC', metric(['ac'])),
          _metricPill('DC', metric(['dc'])),
          _metricPill('AC/DC', metric(['acDcRatio', 'ac_dc_ratio'])),
          _metricPill(
              'Pulse Amp', metric(['pulseAmplitude', 'pulse_amplitude'])),
          _metricPill('Quality',
              metric(['signalQuality', 'signal_quality'], suffix: '%')),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
              child: Text(
                  'HR Trend: ${_trendDisplay([
                        'hrTrend',
                        'hr_trend'
                      ], [
                        'heartRate',
                        'heart_rate',
                        'hr'
                      ])}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
          Expanded(
              child: Text(
                  'RMSSD Trend: ${_trendDisplay([
                        'rmssdTrend',
                        'rmssd_trend'
                      ], [
                        'rmssd'
                      ])}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: Text(
                  'HR: ${metric([
                        'heartRate',
                        'heart_rate',
                        'hr'
                      ], suffix: ' bpm')}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
          Expanded(
              child: Text('RMSSD: ${metric(['rmssd'], suffix: ' ms')}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
        ]),
        const SizedBox(height: 4),
        Row(children: [
          Expanded(
              child: Text(
                  'SpO₂: ${metric([
                        'estimatedSpO2',
                        'estimated_spo2',
                        'spo2'
                      ], suffix: '%')}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
          Expanded(
              child: Text(
                  'Resp Rate: ${metric([
                        'respiratoryRate',
                        'respiratory_rate',
                        'resp_rate'
                      ], suffix: ' /min')}',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium))),
        ]),
      ]),
    );
  }

  /// Reads the first non-null value across key aliases — the V8 API returns
  /// camelCase for some builds and snake_case for others.
  dynamic _sessionValue(List<String> keys) {
    final s = _latestSession;
    if (s == null) return null;
    for (final k in keys) {
      final v = s[k];
      if (v != null) return v;
    }
    return null;
  }

  /// Stored trend value if the backend recorded one; otherwise computes the
  /// change vs the mean of the previous sessions so the row is never a
  /// bare dash when history exists.
  String _trendDisplay(List<String> trendKeys, List<String> valueKeys) {
    final stored = _sessionValue(trendKeys);
    if (stored != null) {
      if (stored is num) {
        final pct = stored.abs() <= 1 ? stored * 100 : stored;
        final arrow = pct >= 0 ? '↑' : '↓';
        return '$arrow ${pct.abs().toStringAsFixed(1)}%';
      }
      return '$stored';
    }
    final cur = _sessionValue(valueKeys);
    if (cur is! num) return '—';
    final prev = <double>[];
    // sessions are newest-first; skip index 0 (the latest session itself).
    for (var i = 1; i < _sessions.length && prev.length < 5; i++) {
      final s = _sessions[i];
      for (final k in valueKeys) {
        final v = s[k];
        if (v is num) {
          prev.add(v.toDouble());
          break;
        }
      }
    }
    if (prev.isEmpty) return '—';
    final avg = prev.reduce((a, b) => a + b) / prev.length;
    if (avg == 0) return '—';
    final pct = (cur.toDouble() - avg) / avg * 100;
    if (pct.abs() < 3) return '→ stable';
    return '${pct > 0 ? '↑' : '↓'} ${pct.abs().toStringAsFixed(1)}%';
  }

  Widget _metricPill(String label, String value) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(8)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: TextStyle(fontSize: 10, color: AppColors.textMedium)),
          Text(value,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textDark)),
        ]),
      );

  static const Map<String, String> _regressionLabels = {
    'Sleep_Quality': 'Sleep Quality',
    'Focus_Memory': 'Focus & Memory',
    'Mental_Wellness': 'Mental Wellness',
    'Mood_Score': 'Mood Score',
    'Metabolic_Syndrome_Risk': 'Metabolic Syndrome Risk',
    'T2D_Metabolic_Risk_Index': 'T2D Metabolic Risk Index',
    'Cardiovascular_Risk_Score': 'Cardiovascular Risk Score',
    'Heart_Failure_Alert_Score': 'Heart Failure Alert Score',
    'Chronic_Stress_Severity': 'Chronic Stress Severity',
    'Infertility_Reproductive_Risk': 'Infertility Reproductive Risk',
  };

  String _regressionLabel(String key) {
    if (key == 'Infertility_Reproductive_Risk' && _userSex == 'male') {
      return 'Male Subfertility';
    }
    return _regressionLabels[key] ?? key;
  }

  double _extractScore(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is Map) {
      if (v['ensemble'] is num) return (v['ensemble'] as num).toDouble();
      if (v['score'] is num) return (v['score'] as num).toDouble();
      if (v['value'] is num) return (v['value'] as num).toDouble();
    }
    return 0;
  }

  String _extractLabel(dynamic v) {
    if (v is Map) {
      return (v['label'] ?? v['risk_level'] ?? '')?.toString() ?? '';
    }
    return '';
  }

  Widget _regressionScoresCard() {
    final entries = _regressionScores!.entries
        .where((e) => _extractScore(e.value) > 0)
        .toList();
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.bar_chart, size: 18, color: AppColors.primary),
          SizedBox(width: 8),
          Text('Downstream Health Outcomes', style: AppTextStyles.cardTitle),
        ]),
        const SizedBox(height: 4),
        Text('Based on $_nSessions session${_nSessions == 1 ? '' : 's'}',
            style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
        const SizedBox(height: 8),
        for (final entry in entries) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(_regressionLabel(entry.key),
                            style: TextStyle(
                                fontSize: 14, color: AppColors.textDark)),
                        Text(
                            _scoreDescription(
                                entry.key, _extractScore(entry.value)),
                            style: TextStyle(
                                fontSize: 11, color: AppColors.textMedium)),
                      ]),
                ),
                const SizedBox(width: 8),
                Text('${_extractScore(entry.value).toStringAsFixed(1)}%',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: _scoreColor(_extractScore(entry.value)))),
              ]),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: (_extractScore(entry.value) / 100).clamp(0.0, 1.0),
                  minHeight: 4,
                  backgroundColor:
                      _scoreColor(_extractScore(entry.value)).withOpacity(0.15),
                  valueColor: AlwaysStoppedAnimation<Color>(
                      _scoreColor(_extractScore(entry.value))),
                ),
              ),
            ]),
          ),
        ],
      ]),
    );
  }

  Color _scoreColor(double pct) => AppColors.riskLow;

  String _scoreDescription(String key, double score) {
    final isRisk = key.contains('Risk') || key.contains('Severity');
    if (isRisk) {
      if (score < 25) return 'Low risk — well managed';
      if (score < 50) return 'Moderate risk — monitor closely';
      if (score < 75) return 'Elevated risk — consult provider';
      return 'High risk — seek care';
    }
    if (score >= 80) return 'Excellent';
    if (score >= 60) return 'Good';
    if (score >= 40) return 'Fair';
    return 'Needs attention';
  }

  Widget _moodCheckCard() => _card(
        child: Column(children: [
          Row(children: [
            Icon(Icons.psychology_outlined, size: 18, color: AppColors.primary),
            SizedBox(width: 8),
            Text('Mood Check', style: AppTextStyles.cardTitle),
          ]),
          const SizedBox(height: 14),
          Text(_moodLabel ?? '—',
              style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textDark)),
          const SizedBox(height: 4),
          if (_moodConfidence != null)
            Text('Confidence: ${(_moodConfidence! * 100).toStringAsFixed(0)}%',
                style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
        ]),
      );

  // FIX: the rppg-v8/sessions payload is proxied straight from the Node.js
  // service and uses camelCase keys (capturedAt), not the Django-style
  // snake_case (created_at / recorded_at / etc.) this was originally
  // written for. Checking 'capturedAt' first is what actually matches the
  // real response — previously this always fell through to '—'.
  String _fmtSessionDate(Map<String, dynamic> s) {
    final raw = s['at'] ??
        s['capturedAt'] ??
        s['created_at'] ??
        s['timestamp'] ??
        s['recorded_at'] ??
        s['captured_at'] ??
        s['date'] ??
        s['log_date'];
    if (raw is! String) return '—';
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt == null) return raw;
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final ampm = dt.hour < 12 ? 'AM' : 'PM';
    final min = dt.minute.toString().padLeft(2, '0');
    return '${months[dt.month - 1]} ${dt.day}, $h:$min $ampm';
  }

  // FIX: same camelCase mismatch — real keys are 'sessionQuality' and
  // 'signalQuality', not 'session_quality' / 'signal_quality'.
  ({String label, Color color}) _sessionQualityOf(Map<String, dynamic> s) {
    final q = (s['sessionQuality'] ?? s['session_quality'] ?? s['quality'])
        as String?;
    if (q != null && q.isNotEmpty) {
      switch (q.toLowerCase()) {
        case 'good':
          return (label: 'Good', color: AppColors.riskLow);
        case 'poor':
          return (label: 'Poor', color: AppColors.riskHigh);
        case 'motion_artifact':
          return (label: 'Motion', color: AppColors.warningAmber);
        default:
          return (label: q, color: AppColors.textMedium);
      }
    }
    final sq = s['signalQuality'] ?? s['signal_quality'];
    if (sq is num) {
      final v = sq.toDouble();
      if (v >= 70) return (label: 'Good', color: AppColors.riskLow);
      if (v >= 40) return (label: 'Fair', color: AppColors.warningAmber);
      return (label: 'Poor', color: AppColors.riskHigh);
    }
    return (label: '—', color: AppColors.textLight);
  }

  Widget _hrvHistoryCard() => _card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.history, size: 18, color: AppColors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text('HRV History (${_hrvHistory.length})',
                  style: AppTextStyles.cardTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 8),
          for (final s in _hrvHistory.take(15))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(children: [
                Expanded(
                  child: Text(_fmtSessionDate(s),
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      'RMSSD ${s['rmssd'] is num ? (s['rmssd'] as num).toStringAsFixed(1) : '—'}  '
                      'HR ${s['hr'] is num ? (s['hr'] as num).round() : '—'}',
                      style:
                          TextStyle(fontSize: 12, color: AppColors.textMedium),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Builder(builder: (_) {
                  final good = '${s['quality']}'.toLowerCase() == 'good';
                  final c = good ? AppColors.riskLow : AppColors.warningAmber;
                  return Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                        color: c.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(20)),
                    child: Text(good ? 'Good' : 'Poor',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: c)),
                  );
                }),
              ]),
            ),
        ]),
      );

  String _historyMetric(dynamic value, String unit) {
    final number = value is num ? value.toDouble() : double.tryParse('$value');
    if (number == null || !number.isFinite) return '—';
    return '${number.round()} $unit';
  }

  Widget _sessionHistoryCard() => _card(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.show_chart, size: 18, color: AppColors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text('Session History ($_nSessions)',
                  style: AppTextStyles.cardTitle),
            ),
          ]),
          const SizedBox(height: 8),
          for (final s in _sessions.take(10))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_fmtSessionDate(s),
                          style: TextStyle(
                              fontSize: 12,
                              color: AppColors.textDark,
                              fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'HR ${_historyMetric(s['heartRate'] ?? s['heart_rate'] ?? s['hr'], 'bpm')}',
                          style: TextStyle(fontSize: 12, color: AppColors.textMedium),
                        ),
                        Text(
                          'RMSSD ${_historyMetric(s['rmssd'], 'ms')}',
                          style: TextStyle(fontSize: 12, color: AppColors.textMedium),
                        ),
                    Builder(builder: (context) {
                      final q = _sessionQualityOf(s);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                            color: q.color.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20)),
                        child: Text(q.label,
                            style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: q.color)),
                      );
                    }),
                      ],
                    ),
                  ]),
            ),
        ]),
      );

  Widget _emptyStateCard() => _card(
        child: Column(children: [
          const SizedBox(height: 8),
          Icon(Icons.sensors_outlined,
              size: 48, color: AppColors.primary.withOpacity(0.3)),
          const SizedBox(height: 12),
          Text('No sessions yet',
              style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
          const SizedBox(height: 6),
          Text(
            'Start a camera capture to measure your heart rate, '
            'stress level, and autonomic health metrics.',
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 13, color: AppColors.textMedium, height: 1.4),
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: _openCapture,
            icon: const Icon(Icons.camera_alt_outlined,
                color: Colors.white, size: 18),
            label: const Text('Start First Capture'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 24),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
          const SizedBox(height: 8),
        ]),
      );
}
