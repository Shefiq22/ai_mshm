import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:math' as math;
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';

// ── Window helpers ─────────────────────────────────────────────────────────────
class _Window {
  static int get _h => DateTime.now().hour;
  static bool get isMorningOpen => _h >= 5 && _h < 12;
  // Backend _checkin_window_error is authoritative: evening is 12:00–23:59
  // server-local. The old `_h < 5` clause showed the form as openable late
  // night, but every write was rejected with 403 anyway.
  static bool get isEveningOpen => _h >= 12;

  static String morningLockReason(String status) {
    if (status == 'complete') {
      return 'Morning check-in complete! See you this evening.';
    }
    if (status == 'missed') {
      return 'Morning window closed. You missed today\'s morning check-in.';
    }
    if (_h >= 12) {
      return 'Morning check-in is closed (opens 5 AM). Evening check-in is now open.';
    }
    if (_h >= 0 && _h < 5) {
      return 'Morning check-in opens at 5:00 AM.';
    }
    return 'Morning check-in opens at 5:00 AM.';
  }

  static String eveningLockReason(String status) {
    if (status == 'complete') {
      return 'Evening check-in complete! Great job today 🎉';
    }
    if (status == 'missed') {
      return 'Evening window has closed. Keep going tomorrow!';
    }
    if (_h < 12) {
      return 'Evening check-in opens at 12:00 PM (noon).';
    }
    return 'Evening check-in has closed for today.';
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// CheckinSummaryScreen — shown after successful checkin + HRV capture
// ══════════════════════════════════════════════════════════════════════════════
class CheckinSummaryScreen extends StatefulWidget {
  final String checkinType; // 'morning' or 'evening'
  final Map<String, dynamic>? hrvResult;

  const CheckinSummaryScreen({
    super.key,
    required this.checkinType,
    this.hrvResult,
  });

  @override
  State<CheckinSummaryScreen> createState() => _CheckinSummaryScreenState();
}

class _CheckinSummaryScreenState extends State<CheckinSummaryScreen> {
  bool _loadingPredictions = true;
  Map<String, dynamic> _menstrualScores = {};
  Map<String, dynamic> _moodScores = {};
  String? _predError;
  String? _userSex;

  @override
  void initState() {
    super.initState();
    // Load sex first: the prediction lists must be filtered before they are
    // rendered, otherwise female-only conditions (PMDD etc.) can flash up in
    // the male experience.
    _init();
  }

  Future<void> _init() async {
    await _loadSex();
    if (!mounted) return;
    await _loadPredictions();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  Future<void> _loadPredictions() async {
    try {
      final results = await Future.wait([
        ApiService.runMenstrualPrediction(),
        ApiService.predictMentalHealth(),
      ]);
      if (!mounted) return;

      final menstrual = results[0];
      final mood = results[1];

      final menstrualPreds = <String, dynamic>{};
      if (ApiService.isSuccess(menstrual)) {
        final data = (menstrual['data'] as Map<String, dynamic>?) ?? menstrual;
        final preds = (data['predictions'] as Map<String, dynamic>?) ?? {};
        final keys = ['Infertility', 'Dysmenorrhea', 'PMDD', 'T2D', 'CVD'];
        final isMale = _userSex == 'male';
        for (final k in keys) {
          if (isMale &&
              const {'Infertility', 'Dysmenorrhea', 'PMDD'}.contains(k)) {
            continue;
          }
          if (preds[k] != null) {
            menstrualPreds[k] = _extractPct(preds[k]);
          }
        }
      }

      final moodPreds = <String, dynamic>{};
      if (ApiService.isSuccess(mood)) {
        final data = (mood['data'] as Map<String, dynamic>?) ?? mood;
        final scores = (data['risk_scores'] as Map<String, dynamic>?) ?? {};
        final keys = [
          'Anxiety',
          'Depression',
          'PMDD',
          'ChronicStress',
          'Dysmenorrhea',
        ];
        final isMale = _userSex == 'male';
        for (final k in keys) {
          if (isMale && const {'PMDD', 'Dysmenorrhea'}.contains(k)) continue;
          if (scores[k] != null) {
            moodPreds[k] = _extractPct(scores[k]);
          }
        }
      }

      setState(() {
        _menstrualScores = menstrualPreds;
        _moodScores = moodPreds;
        _loadingPredictions = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _predError =
              'Could not load predictions. They will be ready on your dashboard.';
          _loadingPredictions = false;
        });
      }
    }
  }

  int _extractPct(dynamic raw) {
    double score = 0;
    if (raw is num) {
      score = raw.toDouble();
    } else if (raw is Map) {
      final s = raw['risk_score'] ??
          raw['risk_prob'] ??
          raw['probability'] ??
          raw['score'];
      score = (s as num?)?.toDouble() ?? 0.0;
    }
    return (score * 100).round();
  }

  Color _pctColor(int pct) {
    if (pct < 20) return AppColors.riskLow;
    if (pct < 40) return AppColors.riskLow;
    if (pct < 60) return AppColors.warningAmber;
    if (pct < 80) return AppColors.riskHigh;
    return AppColors.riskCritical;
  }

  @override
  Widget build(BuildContext context) {
    final isMorning = widget.checkinType == 'morning';
    final hrv = widget.hrvResult;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            // ── Header ──────────────────────────────────────────────────
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              decoration: const BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(24),
                  bottomRight: Radius.circular(24),
                ),
              ),
              child: Column(
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.2),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isMorning ? Icons.wb_sunny : Icons.nightlight_round,
                      color: Colors.white,
                      size: 32,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    isMorning
                        ? 'Morning Check-In Complete!'
                        : 'Evening Check-In Complete!',
                    style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: Colors.white),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Your health data has been saved and your AI risk scores have been updated.',
                    style: TextStyle(
                        fontSize: 13,
                        color: Colors.white.withOpacity(0.85),
                        height: 1.4),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),

            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ── HRV Results ──────────────────────────────────────
                    if (hrv != null) ...[
                      _buildSectionTitle('HRV / rPPG Results'),
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceWhite,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                _HrvBox(
                                    label: 'RMSSD',
                                    value:
                                        '${(hrv['RMSSD'] as double? ?? 0).toStringAsFixed(1)}ms'),
                                _HrvBox(
                                    label: 'SDNN',
                                    value:
                                        '${(hrv['SDNN'] as double? ?? 0).toStringAsFixed(1)}ms'),
                                _HrvBox(
                                    label: 'HR',
                                    value:
                                        '${(hrv['heart_rate'] as double? ?? 0).toStringAsFixed(0)}bpm'),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                _HrvBox(
                                    label: 'LF/HF',
                                    value: (hrv['LF_HF'] as double? ?? 0)
                                        .toStringAsFixed(2)),
                                _HrvBox(
                                    label: 'Stress',
                                    value: (hrv['Autonomic_Stress_Index']
                                                as double? ??
                                            0)
                                        .toStringAsFixed(3)),
                                _HrvBox(
                                    label: 'Quality',
                                    value:
                                        '${hrv['session_quality'] ?? 'N/A'}'),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],

                    // ── Health Condition predictions ──────────────────────────────
                    _buildSectionTitle('Updated Risk Scores'),
                    const SizedBox(height: 4),
                    Text(
                      'Based on your latest check-in answers',
                      style:
                          TextStyle(fontSize: 11, color: AppColors.textMedium),
                    ),
                    const SizedBox(height: 10),

                    if (_loadingPredictions)
                      Container(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceWhite,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: Center(
                          child: Column(children: [
                            CircularProgressIndicator(color: AppColors.primary),
                            SizedBox(height: 12),
                            Text(
                              'Updating your risk scores...',
                              style: TextStyle(
                                  fontSize: 13, color: AppColors.textMedium),
                            ),
                          ]),
                        ),
                      )
                    else if (_predError != null)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.warningAmber.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppColors.warningAmber.withOpacity(0.3)),
                        ),
                        child: Row(children: [
                          const Icon(Icons.info_outline,
                              size: 16, color: AppColors.warningAmber),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _predError!,
                              style: const TextStyle(
                                  fontSize: 13, color: AppColors.warningAmber),
                            ),
                          ),
                        ]),
                      )
                    else ...[
                      if (_userSex != 'male' &&
                          _menstrualScores.isNotEmpty) ...[
                        Text(
                          'Menstrual Health',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMedium),
                        ),
                        const SizedBox(height: 8),
                        _buildScoreGrid(_menstrualScores),
                        const SizedBox(height: 14),
                      ],
                      if (_moodScores.isNotEmpty) ...[
                        Text(
                          'Mood & Mental Health',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMedium),
                        ),
                        const SizedBox(height: 8),
                        _buildScoreGrid(_moodScores),
                      ],
                      if ((_userSex == 'male'
                          ? _moodScores.isEmpty
                          : (_menstrualScores.isEmpty && _moodScores.isEmpty)))
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            'No predictions available yet. Log more cycles and check-ins to unlock risk scores.',
                            style: TextStyle(
                                fontSize: 13, color: AppColors.textMedium),
                          ),
                        ),
                    ],

                    const SizedBox(height: 28),

                    // ── CTA buttons ──────────────────────────────────────
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () => Navigator.pushNamedAndRemoveUntil(
                            context, AppRoutes.dashboard, (_) => false),
                        icon: const Icon(Icons.home_outlined,
                            color: Colors.white, size: 18),
                        label: const Text(
                          'Go to Dashboard',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.pushNamed(
                            context, AppRoutes.healthConditionPrediction),
                        icon: const Icon(Icons.bar_chart_outlined,
                            size: 18, color: AppColors.primary),
                        label: const Text(
                          'View Full Risk Analysis',
                          style: TextStyle(
                              color: AppColors.primary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          side: const BorderSide(color: AppColors.primary),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title) => Text(
        title,
        style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: AppColors.textDark),
      );

  Widget _buildScoreGrid(Map<String, dynamic> scores) {
    final entries = scores.entries.toList();
    final rows = <Widget>[];
    for (int i = 0; i < entries.length; i += 3) {
      final chunk = entries.sublist(i, math.min(i + 3, entries.length));
      rows.add(Row(
        children: [
          for (int j = 0; j < chunk.length; j++) ...[
            Expanded(
              child: _ScoreCell(
                label: chunk[j].key,
                pct: chunk[j].value as int,
                color: _pctColor(chunk[j].value as int),
              ),
            ),
            if (j < chunk.length - 1) const SizedBox(width: 8),
          ],
          for (int k = chunk.length; k < 3; k++) ...[
            const SizedBox(width: 8),
            const Expanded(child: SizedBox()),
          ],
        ],
      ));
      if (i + 3 < entries.length) rows.add(const SizedBox(height: 8));
    }
    return Column(children: rows);
  }
}

class _HrvBox extends StatelessWidget {
  final String label, value;
  const _HrvBox({required this.label, required this.value});

  @override
  Widget build(BuildContext context) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          margin: const EdgeInsets.symmetric(horizontal: 3),
          decoration: BoxDecoration(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            children: [
              Text(
                value,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: AppColors.primary),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: TextStyle(fontSize: 10, color: AppColors.textMedium),
              ),
            ],
          ),
        ),
      );
}

class _ScoreCell extends StatelessWidget {
  final String label;
  final int pct;
  final Color color;
  const _ScoreCell(
      {required this.label, required this.pct, required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withOpacity(0.2)),
        ),
        child: Column(
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 10, color: AppColors.textMedium),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              '$pct%',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, color: color),
            ),
          ],
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// MorningCheckinScreen
// ══════════════════════════════════════════════════════════════════════════════
class MorningCheckinScreen extends StatefulWidget {
  const MorningCheckinScreen({super.key});
  @override
  State<MorningCheckinScreen> createState() => _MorningCheckinState();
}

class _MorningCheckinState extends State<MorningCheckinScreen> {
  bool _loading = true;
  String _status = 'pending';
  bool _canOpen = false;
  String? _sessionId;
  String? _errorMsg;
  bool _submitting = false;

  bool _isMale = false;
  double _fatigue = 0;
  double _pelvicPressure = 0;
  double _skinSensitivity = 0;
  double _musclePressurePain = 0;
  double _bodyTenderness = 0;
  double _genital = 0, _urinary = 0, _backHip = 0;
  int _nocturia = 0;
  double _erection = 5, _libido = 5, _drive = 5; // vitality: higher = better

  double get _hyperalgesiaIndex =>
      (_skinSensitivity + _musclePressurePain + _bodyTenderness) / 3;

  String get _hyperalgesiaLabel {
    if (_hyperalgesiaIndex <= 2) return 'Normal';
    if (_hyperalgesiaIndex <= 4) return 'Mild';
    if (_hyperalgesiaIndex <= 6) return 'Moderate';
    return 'Severe';
  }

  Color get _hyperalgesiaColor {
    if (_hyperalgesiaIndex <= 2) return AppColors.riskLow;
    if (_hyperalgesiaIndex <= 4) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  Color _scoreColor(double v) {
    if (v <= 2) return AppColors.riskLow;
    if (v <= 5) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  @override
  void initState() {
    super.initState();
    _init();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _isMale = p.getString('user_sex') == 'male');
    });
  }

  Future<void> _init() async {
    setState(() => _loading = true);
    try {
      final today = await ApiService.getTodayStatus();
      final data = (today['data'] as Map<String, dynamic>?) ?? today;
      final status = data['morning_status'] as String? ?? 'pending';
      final existingSessionId = data['morning_session_id'] as String?;

      if (status == 'complete' || status == 'missed') {
        setState(() {
          _status = status;
          _canOpen = false;
          _loading = false;
        });
        return;
      }

      if (!_Window.isMorningOpen) {
        setState(() {
          _status = status;
          _canOpen = false;
          _loading = false;
        });
        return;
      }

      String sid = existingSessionId ?? '';
      if (sid.isEmpty) {
        // Use the server's canonical "today" (returned by /checkin/today/)
        // rather than the device-local date: for timezones ahead of UTC the
        // local date can be a day ahead of the server's, which would attach
        // the session to a date the status endpoint never tracks.
        final res = await ApiService.startCheckinSession(
          period: 'morning',
          checkinDate: data['date'] as String?,
        );
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        // FIX: POST /checkin/session/start/ returns the session's id under
        // the key "id" (see API doc §3.2), not "session_id". Reading only
        // d['session_id'] always returned null on first entry, so sid
        // stayed empty, _canOpen was forced false, and the screen showed
        // the locked/"come back later" state even though a session had
        // just been created successfully on the backend. Going back to the
        // dashboard and re-entering worked only because getTodayStatus()
        // (which DOES use the correct key, morning_session_id) then found
        // that same session and populated existingSessionId above. Reading
        // 'id' first (falling back to 'session_id' for safety) fixes the
        // very first attempt too.
        sid = (d['id'] ?? d['session_id']) as String? ?? '';
      }

      // If resuming an existing session, prefill saved morning values (guide: GET /checkin/morning/{session_id}/).
      if (sid.isNotEmpty) {
        try {
          final existing = await ApiService.getMorningCheckinData(sid);
          if (ApiService.isSuccess(existing)) {
            final m = (existing['data'] as Map<String, dynamic>?) ?? existing;
            double dv(dynamic v, double fallback) =>
                (v as num?)?.toDouble() ?? fallback;
            _fatigue = dv(m['fatigue_vas'], _fatigue);
            _pelvicPressure = dv(m['pelvic_pressure_vas'], _pelvicPressure);
            _skinSensitivity = dv(m['psq_skin_sensitivity'], _skinSensitivity);
            _musclePressurePain =
                dv(m['psq_muscle_pressure_pain'], _musclePressurePain);
            _bodyTenderness = dv(m['psq_body_tenderness'], _bodyTenderness);
            _genital = dv(m['genital_discomfort_vas'], _genital);
            _urinary = dv(m['urinary_symptoms_vas'], _urinary);
            _backHip = dv(m['lower_back_hip_pain_vas'], _backHip);
            _nocturia = (m['nocturia_count'] as num?)?.toInt() ?? _nocturia;
            _erection = dv(m['vitality_morning_erection'], _erection);
            _libido = dv(m['vitality_libido'], _libido);
          }
        } catch (_) {}
      }

      setState(() {
        _sessionId = sid;
        _status = status;
        _canOpen = sid.isNotEmpty;
        _loading = false;
      });
    } catch (_) {
      // /checkin/today/ can fail while the backend cold-starts (common for
      // the first request of the day, e.g. a 5 AM open). Try to open a
      // session directly — omitting checkin_date lets the server use its
      // own today — so the form isn't left unusable.
      String sid = '';
      try {
        final res = await ApiService.startCheckinSession(period: 'morning');
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        sid = (d['id'] ?? d['session_id']) as String? ?? '';
      } catch (_) {}
      if (mounted) {
        setState(() {
          _sessionId = sid.isEmpty ? null : sid;
          _canOpen = _Window.isMorningOpen && sid.isNotEmpty;
          _loading = false;
        });
      }
    }
  }

  Timer? _autosaveTimer;

  void _scheduleAutosave() {
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(seconds: 3), () {
      if (_sessionId != null) {
        ApiService.autosaveSession(_sessionId!);
      }
    });
  }

  @override
  void dispose() {
    _autosaveTimer?.cancel();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_sessionId == null) return;
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });

    try {
      // Step 1: Log mood data derived from symptom scores
      await _logMoodData();

      // Step 2: Save morning symptom data
      await ApiService.saveMorningCheckinData(_sessionId!, {
        'fatigue_vas': _fatigue,
        'pelvic_pressure_vas': _pelvicPressure,
        'psq_skin_sensitivity': _skinSensitivity,
        'psq_muscle_pressure_pain': _musclePressurePain,
        'psq_body_tenderness': _bodyTenderness,
        if (_isMale) ...{
          'genital_discomfort_vas': _genital,
          'urinary_symptoms_vas': _urinary,
          'lower_back_hip_pain_vas': _backHip,
          'nocturia_count': _nocturia,
          'vitality_morning_erection': _erection,
          'vitality_libido': _libido,
          'vitality_mental_drive': _drive,
        },
      });

      // HRV now lives on its own dashboard card — always mark skipped here.
      // Backend rejects explicit nulls ("may not be null") — when skipping,
      // omit the HRV fields entirely.
      await ApiService.submitHrvData({
        'session_id': _sessionId,
        'skipped': true,
      });

      // Step 3: Submit session → marks complete → triggers backend ML
      await ApiService.submitCheckinSession(_sessionId!);

      // Step 4: Trigger comprehensive prediction update (fire and forget)
      ApiService.triggerComprehensivePrediction();

      // Step 5: Navigate to summary
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => const CheckinSummaryScreen(
              checkinType: 'morning', hrvResult: null),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _errorMsg = 'Could not save data. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _logMoodData() async {
    try {
      final anxietyScore = (_fatigue / 10 * 3).round().clamp(0, 3);
      final depressionScore = (_fatigue / 10 * 3).round().clamp(0, 3);
      await ApiService.logCompleteMood(
        phq4Item1: anxietyScore,
        phq4Item2: anxietyScore,
        phq4Item3: depressionScore,
        phq4Item4: depressionScore,
        affectValence: _fatigue > 5 ? 1 : 2,
        affectArousal: _fatigue > 5 ? 1 : 2,
        focusScore: (10 - _fatigue).round(),
        memoryScore: (10 - _fatigue).round(),
        mentalFatigue: (10 - _fatigue).round(),
        sleepSatisfaction: 5,
        hoursSlept: 8.0,
        logDate: ApiService.todayIso,
      );
    } catch (e) {
      debugPrint('Mood logging failed (non-fatal): $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (!_canOpen || _status == 'complete' || _status == 'missed') {
      return _LockedScreen(
        label: 'Morning Check-In',
        labelColor: Colors.orange,
        icon: Icons.wb_sunny_outlined,
        isComplete: _status == 'complete',
        reason: _Window.morningLockReason(_status),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          _buildHeader(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(14)),
                        child: const Icon(Icons.wb_sunny_outlined,
                            color: Colors.white, size: 24),
                      ),
                      const SizedBox(width: 14),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Symptom Intensity Logging',
                            style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textDark),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'How are you feeling this morning?',
                            style: TextStyle(
                                fontSize: 13, color: AppColors.textMedium),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),
                  _CheckinSlider(
                    title: 'Physical Fatigue',
                    subtitle: 'How tired or physically drained do you feel?',
                    value: _fatigue,
                    min: 0,
                    max: 10,
                    minLabel: 'Energized',
                    maxLabel: 'Exhausted',
                    scoreColor: _scoreColor(_fatigue),
                    onChanged: (v) {
                      setState(() => _fatigue = v);
                      _scheduleAutosave();
                    },
                  ),
                  const SizedBox(height: 28),
                  _CheckinSlider(
                    title: _isMale
                        ? 'Pelvic / Perineal Pressure'
                        : 'Pelvic Pressure',
                    subtitle: _isMale
                        ? 'Any pressure, heaviness or discomfort between the scrotum and anus, or in the lower abdomen?'
                        : 'Any lower abdominal pressure or discomfort?',
                    value: _pelvicPressure,
                    min: 0,
                    max: 10,
                    minLabel: 'No pressure',
                    maxLabel: 'Intense',
                    scoreColor: _scoreColor(_pelvicPressure),
                    onChanged: (v) {
                      setState(() => _pelvicPressure = v);
                      _scheduleAutosave();
                    },
                  ),
                  if (_isMale) ...[
                    const SizedBox(height: 28),
                    _CheckinSlider(
                        title: 'Genital / Testicular Discomfort',
                        subtitle:
                            'How is your genital area or testicles feeling — any pain or aching in the testicles, penis or groin?',
                        value: _genital,
                        min: 0,
                        max: 10,
                        minLabel: 'No pain',
                        maxLabel: 'Severe',
                        scoreColor: _scoreColor(_genital),
                        onChanged: (v) {
                          setState(() => _genital = v);
                          _scheduleAutosave();
                        }),
                    const SizedBox(height: 28),
                    _CheckinSlider(
                        title: 'Urinary Symptoms',
                        subtitle:
                            'How is your urine flow this morning — any burning, urgency or weak stream?',
                        value: _urinary,
                        min: 0,
                        max: 10,
                        minLabel: 'None',
                        maxLabel: 'Severe',
                        scoreColor: _scoreColor(_urinary),
                        onChanged: (v) {
                          setState(() => _urinary = v);
                          _scheduleAutosave();
                        }),
                    const SizedBox(height: 28),
                    _CheckinSlider(
                        title: 'Lower Back / Hip Pain',
                        subtitle:
                            'How does your lower back or hips feel this morning — stiff or painful on waking?',
                        value: _backHip,
                        min: 0,
                        max: 10,
                        minLabel: 'No pain',
                        maxLabel: 'Severe',
                        scoreColor: _scoreColor(_backHip),
                        onChanged: (v) {
                          setState(() => _backHip = v);
                          _scheduleAutosave();
                        }),
                    const SizedBox(height: 20),
                    Row(children: [
                      Expanded(
                          child: Text(
                              'How many times did you wake to urinate last night?',
                              style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textDark))),
                      IconButton(
                          onPressed: _nocturia > 0
                              ? () => setState(() => _nocturia--)
                              : null,
                          icon: const Icon(Icons.remove_circle_outline)),
                      Text('$_nocturia',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w800)),
                      IconButton(
                          onPressed: _nocturia < 10
                              ? () => setState(() => _nocturia++)
                              : null,
                          icon: const Icon(Icons.add_circle_outline)),
                    ]),
                  ],
                  const SizedBox(height: 28),
                  _HyperalgesiaCard(
                    skinSensitivity: _skinSensitivity,
                    musclePressurePain: _musclePressurePain,
                    bodyTenderness: _bodyTenderness,
                    index: _hyperalgesiaIndex,
                    label: _hyperalgesiaLabel,
                    labelColor: _hyperalgesiaColor,
                    onSkinChanged: (v) {
                      setState(() => _skinSensitivity = v);
                      _scheduleAutosave();
                    },
                    onMuscleChanged: (v) {
                      setState(() => _musclePressurePain = v);
                      _scheduleAutosave();
                    },
                    onTendernessChanged: (v) {
                      setState(() => _bodyTenderness = v);
                      _scheduleAutosave();
                    },
                  ),
                  if (_isMale) ...[
                    const SizedBox(height: 28),
                    const Text('Vitality (higher = better)',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary)),
                    const SizedBox(height: 14),
                    _CheckinSlider(
                        title: 'Morning Erection Quality',
                        subtitle:
                            'How firm and noticeable were your erections when you woke up?',
                        value: _erection,
                        min: 0,
                        max: 10,
                        minLabel: 'None',
                        maxLabel: 'Strong',
                        scoreColor: _scoreColor(10 - _erection),
                        onChanged: (v) {
                          setState(() => _erection = v);
                          _scheduleAutosave();
                        }),
                    const SizedBox(height: 24),
                    _CheckinSlider(
                        title: 'Libido / Drive',
                        subtitle:
                            'How strong is your interest in intimacy today?',
                        value: _libido,
                        min: 0,
                        max: 10,
                        minLabel: 'None',
                        maxLabel: 'High',
                        scoreColor: _scoreColor(10 - _libido),
                        onChanged: (v) {
                          setState(() => _libido = v);
                          _scheduleAutosave();
                        }),
                    const SizedBox(height: 24),
                    _CheckinSlider(
                        title: 'Mental Drive / Mood',
                        subtitle:
                            'How motivated and positive do you feel this morning?',
                        value: _drive,
                        min: 0,
                        max: 10,
                        minLabel: 'Low',
                        maxLabel: 'High',
                        scoreColor: _scoreColor(10 - _drive),
                        onChanged: (v) {
                          setState(() => _drive = v);
                          _scheduleAutosave();
                        }),
                  ],
                  if (_errorMsg != null) ...[
                    const SizedBox(height: 14),
                    _errorBanner(_errorMsg!),
                  ],
                  const SizedBox(height: 36),
                ],
              ),
            ),
          ),
          _buildSubmitButton(),
        ],
      ),
    );
  }

  Widget _buildHeader() => SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              TextButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.arrow_back_ios_new,
                    size: 14, color: AppColors.textDark),
                label: Text('Back',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontSize: 14,
                        fontWeight: FontWeight.w500)),
              ),
              Row(
                children: [
                  Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                          color: Colors.orange, shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  Text('Morning Check-In',
                      style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textMedium,
                          fontWeight: FontWeight.w500)),
                ],
              ),
            ],
          ),
        ),
      );

  Widget _buildSubmitButton() => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 8, 20, MediaQuery.of(context).padding.bottom + 16),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: _submitting ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(vertical: 18),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: _submitting
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white))
                : const Text(
                    'Complete Morning Check-In',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700),
                  ),
          ),
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// EveningCheckinScreen
// ══════════════════════════════════════════════════════════════════════════════
class EveningCheckinScreen extends StatefulWidget {
  const EveningCheckinScreen({super.key});
  @override
  State<EveningCheckinScreen> createState() => _EveningCheckinState();
}

class _EveningCheckinState extends State<EveningCheckinScreen> {
  bool _loading = true;
  String _status = 'pending';
  bool _canOpen = false;
  String? _sessionId;
  String? _errorMsg;
  bool _submitting = false;

  bool _isMale = false;
  // Evening check-in is split into one page per section group. Each page is
  // a tab, and the form is only submitted from the last tab.
  int _eveningPage = 0;
  final ScrollController _eveningScroll = ScrollController();

  void _goToEveningPage(int page) {
    setState(() => _eveningPage = page);
    if (_eveningScroll.hasClients) _eveningScroll.jumpTo(0);
  }

  // chest
  double _chestL = 0, _chestR = 0, _nipple = 0;
  String? _chestLocation, _chestQuality;
  // testicular / pelvic
  double _testL = 0, _testR = 0, _pelvicAche = 0;
  String? _testQuality;
  // oily skin, urinary, sexual/energy/mood
  double _oily = 0;
  double _urgency = 0, _weakStream = 0, _incomplete = 0, _straining = 0;
  int _voids = 6;
  double _libido = 5,
      _ehs = 2,
      _energy = 5,
      _strength = 5,
      _lowMood = 0,
      _flushIntensity = 0;
  bool _ehsNotAttempted = false, _drowsy = false;
  int _flushCount = 0;
  // red flags
  bool _rfBlood = false,
      _rfTesticular = false,
      _rfRetention = false,
      _rfPriapism = false;

  double _breastLeft = 0;
  double _breastRight = 0;
  String? _mastalgiaSide;
  String? _mastalgiaQuality;
  double _acneForehead = 0;
  double _acneRightCheek = 0;
  double _acneLeftCheek = 0;
  double _acneNose = 0;
  double _acneChin = 0;
  double _acneChestBack = 0;
  final TextEditingController _bloatingCtrl = TextEditingController();
  bool _unusualBleeding = false;

  int get _gagsScore => (_acneForehead +
          _acneRightCheek +
          _acneLeftCheek +
          _acneNose +
          _acneChin +
          _acneChestBack)
      .round();

  String get _gagsSeverity {
    if (_gagsScore == 0) return 'None';
    if (_gagsScore <= 9) return 'Mild';
    if (_gagsScore <= 18) return 'Moderate';
    return 'Severe';
  }

  Color get _gagsColor {
    if (_gagsScore == 0) return AppColors.textLight;
    if (_gagsScore <= 9) return AppColors.riskLow;
    if (_gagsScore <= 18) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  double get _breastPainAvg => (_breastLeft + _breastRight) / 2;

  String get _mastalgiaSeverity {
    if (_breastPainAvg == 0) return 'None';
    if (_breastPainAvg <= 3.5) return 'Mild';
    if (_breastPainAvg <= 7.0) return 'Moderate';
    return 'Severe';
  }

  Color get _mastalgiaColor {
    if (_breastPainAvg == 0) return AppColors.textLight;
    if (_breastPainAvg <= 3.5) return AppColors.riskLow;
    if (_breastPainAvg <= 7.0) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  double get _chestScore => _chestL > _chestR ? _chestL : _chestR;
  double get _testScore =>
      [_testL, _testR, _pelvicAche].reduce((a, b) => a > b ? a : b);

  // Male GAGS: weighted (forehead×2, cheeks×2 each, nose×1, chin×1, chest/back×3) = 0–44
  int get _gagsMale => (_acneForehead * 2 +
          _acneRightCheek * 2 +
          _acneLeftCheek * 2 +
          _acneNose +
          _acneChin +
          _acneChestBack * 3)
      .round();
  String get _gagsMaleSeverity {
    if (_gagsMale == 0) return 'None';
    if (_gagsMale <= 18) return 'Mild';
    if (_gagsMale <= 30) return 'Moderate';
    if (_gagsMale <= 38) return 'Severe';
    return 'Very severe';
  }

  int get _freqItem {
    if (_voids <= 4) return 0;
    if (_voids <= 6) return 1;
    if (_voids <= 8) return 2;
    if (_voids <= 10) return 3;
    if (_voids <= 12) return 4;
    return 5;
  }

  int get _urinaryScore =>
      (_urgency + _weakStream + _incomplete + _straining).round() + _freqItem;
  String get _urinarySeverity {
    if (_urinaryScore <= 4) return 'Minimal';
    if (_urinaryScore <= 12) return 'Mild';
    if (_urinaryScore <= 19) return 'Moderate';
    return 'Severe';
  }

  bool get _anyRedFlag =>
      _rfBlood || _rfTesticular || _rfRetention || _rfPriapism;

  int get _ndbpWeight {
    if (_breastPainAvg == 0) return 0;
    if (_breastPainAvg > 7.0) return 2;
    return 1;
  }

  double get _cyclicMastalgiaScore => _breastPainAvg * _ndbpWeight;

  @override
  void initState() {
    super.initState();
    _init();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _isMale = p.getString('user_sex') == 'male');
    });
  }

  @override
  void dispose() {
    _eveningScroll.dispose();
    _autosaveTimer?.cancel();
    _bloatingCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    setState(() => _loading = true);
    try {
      final today = await ApiService.getTodayStatus();
      final data = (today['data'] as Map<String, dynamic>?) ?? today;
      final status = data['evening_status'] as String? ?? 'pending';
      final existingSessionId = data['evening_session_id'] as String?;

      if (status == 'complete' || status == 'missed') {
        setState(() {
          _status = status;
          _canOpen = false;
          _loading = false;
        });
        return;
      }
      if (!_Window.isEveningOpen) {
        setState(() {
          _status = status;
          _canOpen = false;
          _loading = false;
        });
        return;
      }

      String sid = existingSessionId ?? '';
      if (sid.isEmpty) {
        // Server's canonical "today" — see morning screen note.
        final res = await ApiService.startCheckinSession(
          period: 'evening',
          checkinDate: data['date'] as String?,
        );
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        // FIX: same bug as the morning screen — POST
        // /checkin/session/start/ returns the id under "id", not
        // "session_id". Reading 'id' first (falling back to
        // 'session_id') so the very first entry into the evening
        // check-in opens correctly instead of showing the locked state.
        sid = (d['id'] ?? d['session_id']) as String? ?? '';
      }

      setState(() {
        _sessionId = sid;
        _status = status;
        _canOpen = sid.isNotEmpty;
        _loading = false;
      });
    } catch (_) {
      // Same cold-start fallback as the morning screen.
      String sid = '';
      try {
        final res = await ApiService.startCheckinSession(period: 'evening');
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        sid = (d['id'] ?? d['session_id']) as String? ?? '';
      } catch (_) {}
      if (mounted) {
        setState(() {
          _sessionId = sid.isEmpty ? null : sid;
          _canOpen = _Window.isEveningOpen && sid.isNotEmpty;
          _loading = false;
        });
      }
    }
  }

  Timer? _autosaveTimer;

  void _scheduleAutosave() {
    _autosaveTimer?.cancel();
    _autosaveTimer = Timer(const Duration(seconds: 3), () {
      if (_sessionId != null) {
        ApiService.autosaveSession(_sessionId!);
      }
    });
  }

  Future<void> _submit() async {
    if (_sessionId == null) return;
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      // Step 1: Save evening symptom data
      final body = <String, dynamic>{
        if (!_isMale) ...{
          'breast_left_vas': _breastLeft,
          'breast_right_vas': _breastRight,
          'unusual_bleeding': _unusualBleeding,
        },
        'acne_forehead': _acneForehead.round(),
        'acne_right_cheek': _acneRightCheek.round(),
        'acne_left_cheek': _acneLeftCheek.round(),
        'acne_nose': _acneNose.round(),
        'acne_chin': _acneChin.round(),
        'acne_chest_back': _acneChestBack.round(),
        'bloating_delta_cm': double.tryParse(_bloatingCtrl.text.trim()) ?? 0.0,
      };
      if (!_isMale && _mastalgiaSide != null) {
        body['mastalgia_side'] = _mastalgiaSide;
      }
      if (!_isMale && _mastalgiaQuality != null) {
        body['mastalgia_quality'] = _mastalgiaQuality;
      }
      if (_isMale) body.addAll(_EveningExt(this)._maleEveningBody());

      await ApiService.saveEveningCheckinData(_sessionId!, body);

      // HRV now lives on its own dashboard card — always mark skipped here.
      // Backend rejects explicit nulls ("may not be null") — when skipping,
      // omit the HRV fields entirely.
      await ApiService.submitHrvData({
        'session_id': _sessionId,
        'skipped': true,
      });

      // Step 2: Submit session → marks complete → triggers backend ML
      await ApiService.submitCheckinSession(_sessionId!);

      // Step 3: Trigger comprehensive prediction update (fire and forget)
      ApiService.triggerComprehensivePrediction();

      if (_isMale && _anyRedFlag) {
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            icon: const Icon(Icons.warning_amber_rounded,
                color: AppColors.riskHigh, size: 36),
            title: const Text('Seek medical care now'),
            content: const Text(
                'You reported a symptom that needs prompt medical attention. '
                'Please contact a clinician or go to the nearest emergency department. '
                'Your check-in has been saved.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('I understand'))
            ],
          ),
        );
        if (!mounted) return;
      }

      // Step 4: Navigate to summary
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => const CheckinSummaryScreen(
              checkinType: 'evening', hrvResult: null),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _errorMsg = 'Could not save data. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Color _scoreColor(double v, {double max = 10}) {
    final r = v / max;
    if (r <= 0.3) return AppColors.riskLow;
    if (r <= 0.6) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  /// Bridge so the `_EveningExt` extension can trigger rebuilds. Extensions
  /// cannot call the protected `State.setState` directly.
  void _extSetState(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_canOpen || _status == 'complete' || _status == 'missed') {
      return _LockedScreen(
        label: 'Evening Check-In',
        labelColor: AppColors.primary,
        icon: Icons.nightlight_round,
        isComplete: _status == 'complete',
        reason: _Window.eveningLockReason(_status),
      );
    }

    final pageTitles = _EveningExt(this)._eveningPageTitles();
    final pageIndex = _eveningPage.clamp(0, pageTitles.length - 1);
    final isLastPage = pageIndex == pageTitles.length - 1;

    return PopScope(
      canPop: pageIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && pageIndex > 0) _goToEveningPage(pageIndex - 1);
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () => pageIndex > 0
                          ? _goToEveningPage(pageIndex - 1)
                          : Navigator.pop(context),
                      icon: Icon(Icons.arrow_back_ios_new,
                          size: 14, color: AppColors.textDark),
                      label: Text('Back',
                          style: TextStyle(
                              color: AppColors.textDark,
                              fontSize: 14,
                              fontWeight: FontWeight.w500)),
                    ),
                    Row(
                      children: [
                        Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                                color: AppColors.primary,
                                shape: BoxShape.circle)),
                        const SizedBox(width: 6),
                        Text('Evening Check-In',
                            style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textMedium,
                                fontWeight: FontWeight.w500)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                controller: _eveningScroll,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                              color: const Color(0xFF1A7A8A),
                              borderRadius: BorderRadius.circular(14)),
                          child: const Icon(Icons.nightlight_round,
                              color: Colors.white, size: 24),
                        ),
                        const SizedBox(width: 14),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Symptom Intensity Logging',
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.textDark),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'End of day review',
                              style: TextStyle(
                                  fontSize: 13, color: AppColors.textMedium),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 28),

                    // Section-group tabs. Each tab is a page; the user can
                    // switch freely and the form state is preserved because it
                    // all lives in this State object.
                    _EveningExt(this)._eveningTabBar(
                      pageTitles,
                      pageIndex,
                      _goToEveningPage,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Page ${pageIndex + 1} of ${pageTitles.length} · ${pageTitles[pageIndex]}',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textMedium),
                    ),
                    const SizedBox(height: 6),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: (pageIndex + 1) / pageTitles.length,
                        minHeight: 5,
                        backgroundColor: AppColors.cardBorder,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                            AppColors.primary),
                      ),
                    ),
                    const SizedBox(height: 20),

                    if (_isMale)
                      ..._EveningExt(this)._maleEveningPageWidgets(pageIndex)
                    else if (pageIndex == 0) ...[
                      // Breast soreness
                      const Text('Breast Soreness',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppColors.primary)),
                      const SizedBox(height: 14),
                      _sectionCard(
                        titleWidget: const Text('Cyclic Mastalgia',
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary)),
                        subtitle:
                            'Rate the tenderness or pain for each side (0–10).',
                        children: [
                          _breastSideSlider('Left', _breastLeft, (v) {
                            setState(() => _breastLeft = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 16),
                          _breastSideSlider('Right', _breastRight, (v) {
                            setState(() => _breastRight = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 14),
                          Divider(color: AppColors.divider),
                          const SizedBox(height: 12),
                          _mastalgiaScoreRow(),
                          if (_breastLeft > 0 || _breastRight > 0) ...[
                            const SizedBox(height: 18),
                            Divider(color: AppColors.divider),
                            const SizedBox(height: 14),
                            _mastalgiaQualityRow(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 24),
                    ] else if (pageIndex == 1) ...[
                      // Acne
                      _sectionCard(
                        title: 'Acne Severity',
                        subtitle:
                            'For each area, pick what best describes what you see.',
                        children: [
                          const _GagsRegionLabel(label: 'FACE'),
                          const SizedBox(height: 10),
                          _acneAreaSlider('Forehead', _acneForehead, (v) {
                            setState(() => _acneForehead = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 12),
                          _acneAreaSlider('Right Cheek', _acneRightCheek, (v) {
                            setState(() => _acneRightCheek = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 12),
                          _acneAreaSlider('Left Cheek', _acneLeftCheek, (v) {
                            setState(() => _acneLeftCheek = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 12),
                          _acneAreaSlider('Nose', _acneNose, (v) {
                            setState(() => _acneNose = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 12),
                          _acneAreaSlider('Chin', _acneChin, (v) {
                            setState(() => _acneChin = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 16),
                          Divider(color: AppColors.divider),
                          const SizedBox(height: 12),
                          const _GagsRegionLabel(label: 'CHEST & BACK'),
                          const SizedBox(height: 10),
                          _acneAreaSlider('Chest & Upper Back', _acneChestBack,
                              (v) {
                            setState(() => _acneChestBack = v);
                            _scheduleAutosave();
                          }),
                          const SizedBox(height: 16),
                          Divider(color: AppColors.divider),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                                color: _gagsColor.withOpacity(0.06),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                    color: _gagsColor.withOpacity(0.2))),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text('Acne Score (GAGS)',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: AppColors.textMedium)),
                                Row(children: [
                                  Text('$_gagsScore',
                                      style: TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.w800,
                                          color: _gagsColor)),
                                  Text(' / 24',
                                      style: TextStyle(
                                          fontSize: 13,
                                          color: AppColors.textMedium)),
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 5),
                                    decoration: BoxDecoration(
                                        color: _gagsColor.withOpacity(0.12),
                                        borderRadius:
                                            BorderRadius.circular(20)),
                                    child: Text(_gagsSeverity,
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: _gagsColor)),
                                  ),
                                ]),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                    ] else if (pageIndex == 2) ...[
                      // Bloating
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                            color: AppColors.surfaceWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Bloating Circumference Change',
                                style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textDark)),
                            const SizedBox(height: 4),
                            Text(
                                'Abdominal circumference change in cm. Leave blank if not measured.',
                                style: TextStyle(
                                    fontSize: 13, color: AppColors.textMedium)),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _bloatingCtrl,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      signed: true, decimal: true),
                              inputFormatters: [
                                FilteringTextInputFormatter.allow(
                                    RegExp(r'^[+-]?\d*\.?\d*')),
                              ],
                              decoration: InputDecoration(
                                hintText: 'e.g. +2.5',
                                hintStyle: TextStyle(
                                    color: AppColors.textHint, fontSize: 14),
                                filled: true,
                                fillColor: AppColors.surfaceWhite,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 16, vertical: 14),
                                border: OutlineInputBorder(
                                  borderRadius:
                                      BorderRadius.all(Radius.circular(10)),
                                  borderSide: BorderSide(
                                      color: AppColors.inputBorder, width: 1.5),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius:
                                      BorderRadius.all(Radius.circular(10)),
                                  borderSide: BorderSide(
                                      color: AppColors.inputBorder, width: 1.5),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius:
                                      BorderRadius.all(Radius.circular(10)),
                                  borderSide: BorderSide(
                                      color: AppColors.primary, width: 2),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),

                      // Unusual bleeding
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: AppColors.surfaceWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder)),
                        child: Row(
                          children: [
                            Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                    color: AppColors.riskHigh.withOpacity(0.08),
                                    borderRadius: BorderRadius.circular(10)),
                                child: const Icon(Icons.warning_amber_outlined,
                                    color: AppColors.riskHigh, size: 18)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('Unusual Bleeding',
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.textDark)),
                                  SizedBox(height: 2),
                                  Text(
                                      'Any bleeding outside your normal period window today?',
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: AppColors.textMedium)),
                                ],
                              ),
                            ),
                            Switch(
                              value: _unusualBleeding,
                              onChanged: (v) =>
                                  setState(() => _unusualBleeding = v),
                              activeColor: AppColors.riskHigh,
                            ),
                          ],
                        ),
                      ),
                    ],

                    if (_errorMsg != null) ...[
                      const SizedBox(height: 14),
                      _errorBanner(_errorMsg!),
                    ],
                    const SizedBox(height: 16),
                  ],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                  20, 8, 20, MediaQuery.of(context).padding.bottom + 16),
              child: Row(
                children: [
                  if (pageIndex > 0) ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _submitting
                            ? null
                            : () => _goToEveningPage(pageIndex - 1),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          side: const BorderSide(color: AppColors.primary),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16)),
                        ),
                        child: const Text(
                          'Back',
                          style: TextStyle(
                              color: AppColors.primary,
                              fontSize: 16,
                              fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    flex: pageIndex > 0 ? 2 : 1,
                    child: ElevatedButton(
                      onPressed: _submitting
                          ? null
                          : (isLastPage
                              ? _submit
                              : () => _goToEveningPage(pageIndex + 1)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16)),
                      ),
                      child: _submitting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : Text(
                              isLastPage ? 'Complete Evening Check-In' : 'Next',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mastalgiaScoreRow() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: _mastalgiaColor.withOpacity(0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _mastalgiaColor.withOpacity(0.2))),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Cyclic Mastalgia Score',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.primary)),
            Row(children: [
              RichText(
                  text: TextSpan(children: [
                TextSpan(
                    text: _cyclicMastalgiaScore.toStringAsFixed(1),
                    style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: _mastalgiaColor)),
                TextSpan(
                    text: ' / 20',
                    style:
                        TextStyle(fontSize: 12, color: AppColors.textMedium)),
              ])),
              const SizedBox(width: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                    color: _mastalgiaColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(_mastalgiaSeverity,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _mastalgiaColor)),
              ),
            ]),
          ],
        ),
      );

  Widget _mastalgiaQualityRow() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Location',
              style: AppTextStyles.cardSubtitle.copyWith(
                  color: AppColors.primary, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: _toggleBtn('Unilateral', _mastalgiaSide == 'Unilateral',
                    () => setState(() => _mastalgiaSide = 'Unilateral'))),
            const SizedBox(width: 10),
            Expanded(
                child: _toggleBtn('Bilateral', _mastalgiaSide == 'Bilateral',
                    () => setState(() => _mastalgiaSide = 'Bilateral'))),
          ]),
          const SizedBox(height: 16),
          Text('Quality',
              style: AppTextStyles.cardSubtitle.copyWith(
                  color: AppColors.primary, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: _toggleBtn('Sharp', _mastalgiaQuality == 'Sharp',
                    () => setState(() => _mastalgiaQuality = 'Sharp'))),
            const SizedBox(width: 8),
            Expanded(
                child: _toggleBtn('Dull', _mastalgiaQuality == 'Dull',
                    () => setState(() => _mastalgiaQuality = 'Dull'))),
            const SizedBox(width: 8),
            Expanded(
                child: _toggleBtn('Pressure', _mastalgiaQuality == 'Pressure',
                    () => setState(() => _mastalgiaQuality = 'Pressure'))),
          ]),
        ],
      );

  Widget _toggleBtn(String label, bool selected, VoidCallback onTap) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.primary.withOpacity(0.08)
                : AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: selected ? AppColors.primary : AppColors.cardBorder,
                width: selected ? 1.5 : 1),
          ),
          child: Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? AppColors.primary : AppColors.textDark)),
        ),
      );

  Widget _breastSideSlider(
      String side, double value, ValueChanged<double> onChanged) {
    final color = _scoreColor(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('$side breast',
                style: AppTextStyles.cardSubtitle.copyWith(
                    fontWeight: FontWeight.w600, color: AppColors.textDark)),
            RichText(
                text: TextSpan(children: [
              TextSpan(
                  text: value.toStringAsFixed(1),
                  style: TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800, color: color)),
              TextSpan(
                  text: '/10',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
            ])),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            activeTrackColor: color,
            inactiveTrackColor: AppColors.cardBorder,
            thumbColor: color,
            overlayColor: color.withOpacity(0.12),
          ),
          child: Slider(value: value, min: 0, max: 10, onChanged: onChanged),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('No pain', style: AppTextStyles.smallText),
            Text('Worst pain', style: AppTextStyles.smallText),
          ],
        ),
      ],
    );
  }

  Widget _acneAreaSlider(
      String area, double value, ValueChanged<double> onChanged) {
    final color = _scoreColor(value, max: 4);
    final labels = [
      'No spots',
      'Blackheads only',
      'Small red bumps',
      'Pus-filled bumps',
      'Large painful lumps'
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(area,
                style: AppTextStyles.cardSubtitle.copyWith(
                    fontWeight: FontWeight.w600, color: AppColors.textDark)),
            Text('(${value.round()}/4)',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ],
        ),
        const SizedBox(height: 4),
        Text(labels[value.round()],
            style: TextStyle(
                fontSize: 12, fontWeight: FontWeight.w500, color: color)),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            activeTrackColor: color,
            inactiveTrackColor: AppColors.cardBorder,
            thumbColor: color,
            overlayColor: color.withOpacity(0.12),
          ),
          child: Slider(
              value: value, min: 0, max: 4, divisions: 4, onChanged: onChanged),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('No spots', style: AppTextStyles.smallText),
            Text('Large lumps', style: AppTextStyles.smallText),
          ],
        ),
      ],
    );
  }

  Widget _sectionCard({
    String title = '',
    String subtitle = '',
    Widget? titleWidget,
    required List<Widget> children,
  }) =>
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (titleWidget != null)
              titleWidget
            else if (title.isNotEmpty)
              Text(title.toUpperCase(),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textLight,
                      letterSpacing: 0.8)),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(subtitle, style: AppTextStyles.cardSubtitle),
            ],
            const SizedBox(height: 14),
            ...children,
          ],
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// _LockedScreen
// ══════════════════════════════════════════════════════════════════════════════
class _LockedScreen extends StatelessWidget {
  final String label, reason;
  final Color labelColor;
  final IconData icon;
  final bool isComplete;

  const _LockedScreen({
    required this.label,
    required this.labelColor,
    required this.icon,
    required this.isComplete,
    required this.reason,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.background,
        body: Column(
          children: [
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(Icons.arrow_back_ios_new,
                          size: 14, color: AppColors.textDark),
                      label: Text('Back',
                          style: TextStyle(
                              color: AppColors.textDark,
                              fontSize: 14,
                              fontWeight: FontWeight.w500)),
                    ),
                    Row(children: [
                      Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                              color: labelColor, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      Text(label,
                          style: TextStyle(
                              fontSize: 13,
                              color: AppColors.textMedium,
                              fontWeight: FontWeight.w500)),
                    ]),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 36),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 80,
                        height: 80,
                        decoration: BoxDecoration(
                            color: isComplete
                                ? AppColors.riskLow.withOpacity(0.12)
                                : AppColors.surfaceLight,
                            shape: BoxShape.circle),
                        child: Icon(
                          isComplete
                              ? Icons.check_circle_outline
                              : Icons.lock_clock,
                          size: 38,
                          color: isComplete
                              ? AppColors.riskLow
                              : AppColors.textMedium,
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        isComplete ? 'All done!' : label,
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        reason,
                        style: TextStyle(
                            fontSize: 14,
                            color: AppColors.textMedium,
                            height: 1.6),
                        textAlign: TextAlign.center,
                      ),
                      if (!isComplete) ...[
                        const SizedBox(height: 28),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                              color: AppColors.primary.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: AppColors.primary.withOpacity(0.2))),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline,
                                  size: 16, color: AppColors.primary),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Morning check-in: 5:00 AM – 12:00 PM\nEvening check-in: 12:00 PM – 11:59 PM',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: AppColors.textMedium,
                                      height: 1.5),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: () => Navigator.pushNamedAndRemoveUntil(
                              context, AppRoutes.dashboard, (_) => false),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Go to Dashboard',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 15)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// Shared slider / card widgets
// ══════════════════════════════════════════════════════════════════════════════

Widget _errorBanner(String msg) => Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppColors.riskHigh.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.riskHigh.withOpacity(0.3))),
      child: Row(children: [
        const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
        const SizedBox(width: 8),
        Expanded(
            child: Text(msg,
                style:
                    const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
      ]),
    );

class _CheckinSlider extends StatelessWidget {
  final String title, subtitle, minLabel, maxLabel;
  final double value, min, max;
  final int? divisions;
  final Color scoreColor;
  final ValueChanged<double> onChanged;

  const _CheckinSlider({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.minLabel,
    required this.maxLabel,
    required this.scoreColor,
    required this.onChanged,
    this.divisions,
  });

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                    const SizedBox(height: 3),
                    Text(subtitle, style: AppTextStyles.cardSubtitle),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              RichText(
                  text: TextSpan(children: [
                TextSpan(
                    text: divisions == null
                        ? value.toStringAsFixed(1)
                        : '${value.round()}',
                    style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: scoreColor)),
                TextSpan(
                    text: '/${max.round()}',
                    style:
                        TextStyle(fontSize: 13, color: AppColors.textMedium)),
              ])),
            ],
          ),
          const SizedBox(height: 10),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
              activeTrackColor: AppColors.primary,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: AppColors.primary,
              overlayColor: AppColors.primary.withOpacity(0.12),
            ),
            child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(minLabel, style: AppTextStyles.smallText),
              Text(maxLabel, style: AppTextStyles.smallText),
            ],
          ),
        ],
      );
}

class _HyperalgesiaCard extends StatelessWidget {
  final double skinSensitivity, musclePressurePain, bodyTenderness, index;
  final String label;
  final Color labelColor;
  final ValueChanged<double> onSkinChanged,
      onMuscleChanged,
      onTendernessChanged;

  const _HyperalgesiaCard({
    required this.skinSensitivity,
    required this.musclePressurePain,
    required this.bodyTenderness,
    required this.index,
    required this.label,
    required this.labelColor,
    required this.onSkinChanged,
    required this.onMuscleChanged,
    required this.onTendernessChanged,
  });

  Color _sliderColor(double v) {
    if (v <= 2) return AppColors.riskLow;
    if (v <= 5) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                      color: AppColors.primary.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(10)),
                  child: const Icon(Icons.touch_app_outlined,
                      color: AppColors.primary, size: 18)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Painful Touch / Hyperalgesia',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark)),
                    SizedBox(height: 2),
                    Text('Pain Sensitivity Questionnaire (PSQ-3)',
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textMedium)),
                  ],
                ),
              ),
            ]),
            const SizedBox(height: 20),
            Divider(color: AppColors.divider),
            const SizedBox(height: 16),
            _PSQSlider(
                question: 'Q1 — Skin Sensitivity',
                description: 'How sensitive is your skin to light touch today?',
                value: skinSensitivity,
                color: _sliderColor(skinSensitivity),
                onChanged: onSkinChanged),
            const SizedBox(height: 20),
            _PSQSlider(
                question: 'Q2 — Muscle Pressure Pain',
                description:
                    'Does pressure on your muscles feel painful today?',
                value: musclePressurePain,
                color: _sliderColor(musclePressurePain),
                onChanged: onMuscleChanged),
            const SizedBox(height: 20),
            _PSQSlider(
                question: 'Q3 — Overall Body Tenderness',
                description: 'How would you rate your overall body tenderness?',
                value: bodyTenderness,
                color: _sliderColor(bodyTenderness),
                onChanged: onTendernessChanged),
            const SizedBox(height: 20),
            Divider(color: AppColors.divider),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: labelColor.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: labelColor.withOpacity(0.2))),
              child: Row(children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Hyperalgesia Index',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textMedium)),
                    const SizedBox(height: 4),
                    RichText(
                        text: TextSpan(children: [
                      TextSpan(
                          text: index.toStringAsFixed(1),
                          style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                              color: labelColor)),
                      TextSpan(
                          text: ' / 10',
                          style: TextStyle(
                              fontSize: 13, color: AppColors.textMedium)),
                    ])),
                  ],
                ),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                      color: labelColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20)),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: labelColor)),
                ),
              ]),
            ),
          ],
        ),
      );
}

class _PSQSlider extends StatelessWidget {
  final String question, description;
  final double value;
  final Color color;
  final ValueChanged<double> onChanged;

  const _PSQSlider({
    required this.question,
    required this.description,
    required this.value,
    required this.color,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(question,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark)),
                    const SizedBox(height: 2),
                    Text(description,
                        style: TextStyle(
                            fontSize: 12, color: AppColors.textMedium)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              RichText(
                  text: TextSpan(children: [
                TextSpan(
                    text: value.toStringAsFixed(1),
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: color)),
                TextSpan(
                    text: '/10',
                    style:
                        TextStyle(fontSize: 11, color: AppColors.textMedium)),
              ])),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              activeTrackColor: color,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color,
              overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(value: value, min: 0, max: 10, onChanged: onChanged),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('No pain',
                  style: TextStyle(fontSize: 11, color: AppColors.textLight)),
              Text('Severe',
                  style: TextStyle(fontSize: 11, color: AppColors.textLight)),
            ],
          ),
        ],
      );
}

class _GagsRegionLabel extends StatelessWidget {
  final String label;
  const _GagsRegionLabel({required this.label});
  @override
  Widget build(BuildContext context) => Text(label,
      style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: AppColors.textLight,
          letterSpacing: 0.8));
}

extension _EveningExt on _EveningCheckinState {
  /// Tab titles for the current user. Male users never see a female-only
  /// section (and vice versa).
  List<String> _eveningPageTitles() => _isMale
      ? const [
          'Chest & Pelvic',
          'Skin & Girth',
          'Urinary',
          'Vitality & Mood',
          'Red Flags',
        ]
      : const ['Breast', 'Acne', 'Bloating & Bleeding'];

  /// Splits the flat male section list into per-page groups. The flat list
  /// alternates `section, SizedBox(24)` so the indices below are stable.
  List<Widget> _maleEveningPageWidgets(int page) {
    final s = _maleEveningSections();
    switch (page) {
      case 0:
        return s.sublist(0, 3); // chest + pelvic
      case 1:
        return s.sublist(4, 7); // acne + girth
      case 2:
        return s.sublist(8, 9); // urinary
      case 3:
        return s.sublist(10, 11); // sexual function, energy & mood
      default:
        return s.sublist(12); // red flags
    }
  }

  Widget _eveningTabBar(
    List<String> titles,
    int current,
    ValueChanged<int> onTap,
  ) =>
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (int i = 0; i < titles.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () => onTap(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      color: current == i
                          ? AppColors.primary
                          : AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: current == i
                              ? AppColors.primary
                              : AppColors.cardBorder),
                    ),
                    child: Text(
                      titles[i],
                      style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: current == i
                              ? Colors.white
                              : AppColors.textMedium),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );

  Widget _mSlider(String t, String sub, double v, ValueChanged<double> cb,
          {double max = 10,
          int? div,
          String lo = 'No pain',
          String hi = 'Worst pain',
          bool better = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: _CheckinSlider(
          title: t,
          subtitle: sub,
          value: v,
          min: 0,
          max: max,
          divisions: div,
          minLabel: lo,
          maxLabel: hi,
          scoreColor: _scoreColor(better ? max - v : v, max: max),
          onChanged: (x) {
            _extSetState(() => cb(x));
            _scheduleAutosave();
          },
        ),
      );

  Widget _chips(List<String> opts, String? sel, void Function(String) cb) =>
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: opts
            .map((o) => _toggleBtn(o, sel == o, () {
                  (this as dynamic)._extSetState(() => cb(o));
                  try {
                    (this as dynamic)._scheduleAutosave();
                  } catch (_) {}
                }))
            .toList(),
      );

  Widget _scoreBox(
          String label, String value, String suffix, String badge, Color c) =>
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: c.withOpacity(0.06),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.withOpacity(0.2))),
        child:
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Flexible(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textMedium))),
          Row(children: [
            Text(value,
                style: TextStyle(
                    fontSize: 26, fontWeight: FontWeight.w800, color: c)),
            Text(' $suffix',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                  color: c.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20)),
              child: Text(badge,
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: c)),
            ),
          ]),
        ]),
      );

  Widget _rf(String label, bool v, ValueChanged<bool> cb) => CheckboxListTile(
        value: v,
        contentPadding: EdgeInsets.zero,
        activeColor: AppColors.riskHigh,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(label,
            style: TextStyle(fontSize: 14, color: AppColors.textDark)),
        onChanged: (x) {
          _extSetState(() => cb(x ?? false));
          _scheduleAutosave();
        },
      );

  Widget _maleAcne(String area, double v, int weight, ValueChanged<double> cb) {
    const labels = [
      'No spots',
      'Blackheads only',
      'Small red bumps',
      'Pus-filled bumps',
      'Large painful lumps'
    ];
    return _mSlider('$area  (×$weight)', labels[v.round()], v, cb,
        max: 4, div: 4, lo: 'No spots', hi: 'Large lumps');
  }

  List<Widget> _maleEveningSections() => [
        // 1. Chest / breast tenderness
        _sectionCard(
          titleWidget: const Text('Chest / Breast Tenderness',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary)),
          subtitle: 'Rate the tenderness or pain for each side (0–10).',
          children: [
            _mSlider('Left chest', 'How does your left chest feel today?',
                _chestL, (x) => _chestL = x),
            _mSlider('Right chest', 'How does your right chest feel today?',
                _chestR, (x) => _chestR = x),
            _mSlider(
                'Nipple sensitivity (optional)',
                'How sensitive is your nipple to touch today?',
                _nipple,
                (x) => _nipple = x,
                lo: 'None',
                hi: 'Severe'),
            _scoreBox(
                'Chest Tenderness Score',
                _chestScore.toStringAsFixed(1),
                '/ 10',
                _chestScore == 0
                    ? 'None'
                    : _chestScore <= 3.5
                        ? 'Mild'
                        : _chestScore <= 7
                            ? 'Moderate'
                            : 'Severe',
                _scoreColor(_chestScore)),
            if (_chestL > 0 || _chestR > 0) ...[
              const SizedBox(height: 14),
              Text('Location',
                  style: AppTextStyles.cardSubtitle.copyWith(
                      color: AppColors.primary, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              _chips(['Unilateral', 'Bilateral'], _chestLocation,
                  (o) => _chestLocation = o),
              const SizedBox(height: 14),
              Text('Quality',
                  style: AppTextStyles.cardSubtitle.copyWith(
                      color: AppColors.primary, fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              _chips(['Sharp', 'Dull', 'Pressure'], _chestQuality,
                  (o) => _chestQuality = o),
            ],
          ],
        ),
        const SizedBox(height: 24),

        // 2. Testicular & pelvic discomfort
        _sectionCard(
          title: 'Testicular & Pelvic Discomfort',
          subtitle: 'Score is the highest of the three (0–10).',
          children: [
            _mSlider(
                'Left testicle',
                'How is your left testicle feeling today?',
                _testL,
                (x) => _testL = x),
            _mSlider(
                'Right testicle',
                'How is your right testicle feeling today?',
                _testR,
                (x) => _testR = x),
            _mSlider(
                'Pelvic / perineal / lower-abdominal ache',
                'Any ache, pressure or discomfort in your pelvis, perineum or lower abdomen?',
                _pelvicAche,
                (x) => _pelvicAche = x),
            _scoreBox(
                'Testicular & Pelvic Score',
                _testScore.toStringAsFixed(1),
                '/ 10',
                _testScore == 0
                    ? 'None'
                    : _testScore <= 3.5
                        ? 'Mild'
                        : _testScore <= 7
                            ? 'Moderate'
                            : 'Severe',
                _scoreColor(_testScore)),
            if (_testScore > 0) ...[
              const SizedBox(height: 14),
              _chips(['Sharp', 'Dull', 'Pressure', 'Heaviness'], _testQuality,
                  (o) => _testQuality = o),
            ],
          ],
        ),
        const SizedBox(height: 24),

        // 3. Acne & oily skin
        _sectionCard(
          title: 'Acne & Oily Skin (GAGS)',
          subtitle: 'For each area, pick what best describes what you see.',
          children: [
            const _GagsRegionLabel(label: 'FACE'),
            const SizedBox(height: 10),
            _maleAcne('Forehead', _acneForehead, 2, (x) => _acneForehead = x),
            _maleAcne(
                'Right Cheek', _acneRightCheek, 2, (x) => _acneRightCheek = x),
            _maleAcne(
                'Left Cheek', _acneLeftCheek, 2, (x) => _acneLeftCheek = x),
            _maleAcne('Nose', _acneNose, 1, (x) => _acneNose = x),
            _maleAcne('Chin', _acneChin, 1, (x) => _acneChin = x),
            const _GagsRegionLabel(label: 'CHEST & BACK'),
            const SizedBox(height: 10),
            _maleAcne('Chest & Upper Back', _acneChestBack, 3,
                (x) => _acneChestBack = x),
            _mSlider('Oily skin (optional)',
                'How oily does your skin feel today?', _oily, (x) => _oily = x,
                lo: 'Not oily', hi: 'Very oily'),
            _scoreBox('Acne Score (GAGS)', '$_gagsMale', '/ 44',
                _gagsMaleSeverity, _scoreColor(_gagsMale.toDouble(), max: 44)),
          ],
        ),
        const SizedBox(height: 24),

        // 4. Abdominal girth change
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Abdominal Girth Change',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text(
                "Change in cm from this morning's baseline. Leave blank if not measured.",
                style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
            const SizedBox(height: 12),
            TextFormField(
              controller: _bloatingCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                  signed: true, decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'^[+-]?\d*\.?\d*'))
              ],
              decoration: InputDecoration(
                  hintText: 'e.g. +1.5',
                  filled: true,
                  fillColor: AppColors.surfaceWhite,
                  border: OutlineInputBorder()),
            ),
          ]),
        ),
        const SizedBox(height: 24),

        // 5. Urinary symptoms
        _sectionCard(
          title: 'Urinary Symptoms',
          subtitle:
              "Today's symptoms, each 0–5. Night-time voiding is asked in the morning check-in.",
          children: [
            _mSlider('Urgency', 'Sudden need to urinate that is hard to delay',
                _urgency, (x) => _urgency = x,
                max: 5, div: 5, lo: 'None', hi: 'Severe'),
            _mSlider('Weak stream', 'How strong is your urine stream today?',
                _weakStream, (x) => _weakStream = x,
                max: 5, div: 5, lo: 'None', hi: 'Severe'),
            _mSlider(
                'Incomplete emptying',
                'Do you feel like your bladder did not fully empty?',
                _incomplete,
                (x) => _incomplete = x,
                max: 5,
                div: 5,
                lo: 'None',
                hi: 'Severe'),
            _mSlider(
                'Straining to start',
                'Do you need to strain or push to start urinating?',
                _straining,
                (x) => _straining = x,
                max: 5,
                div: 5,
                lo: 'None',
                hi: 'Severe'),
            Row(children: [
              Expanded(
                  child: Text('How many times did you urinate today?',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark))),
              IconButton(
                  onPressed:
                      _voids > 0 ? () => _extSetState(() => _voids--) : null,
                  icon: const Icon(Icons.remove_circle_outline)),
              Text('$_voids',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800)),
              IconButton(
                  onPressed:
                      _voids < 30 ? () => _extSetState(() => _voids++) : null,
                  icon: const Icon(Icons.add_circle_outline)),
            ]),
            _scoreBox(
                'Urinary Score (frequency item $_freqItem/5)',
                '$_urinaryScore',
                '/ 25',
                _urinarySeverity,
                _scoreColor(_urinaryScore.toDouble(), max: 25)),
          ],
        ),
        const SizedBox(height: 24),

        // 6. Sexual function, energy & mood
        _sectionCard(
          title: 'Sexual Function, Energy & Mood',
          subtitle: '',
          children: [
            _mSlider(
                'Libido today',
                'How would you rate your interest in intimacy today?',
                _libido,
                (x) => _libido = x,
                lo: 'None',
                hi: 'High',
                better: true),
            Row(children: [
              Expanded(
                  child: Text('Erection Hardness Score (0–4)',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark))),
              Flexible(
                  child: Text('Not attempted',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12, color: AppColors.textMedium))),
              Switch(
                  value: _ehsNotAttempted,
                  onChanged: (v) => _extSetState(() => _ehsNotAttempted = v)),
            ]),
            if (!_ehsNotAttempted)
              _mSlider(
                  'EHS',
                  'How hard can you get — 0 = not enlarged … 4 = completely hard and fully rigid?',
                  _ehs,
                  (x) => _ehs = x,
                  max: 4,
                  div: 4,
                  lo: '0',
                  hi: '4',
                  better: true),
            _mSlider(
                'Evening energy',
                'How energetic do you feel this evening?',
                _energy,
                (x) => _energy = x,
                lo: 'Exhausted',
                hi: 'Energized',
                better: true),
            _mSlider(
                'Strength & stamina',
                'How is your physical strength and stamina today?',
                _strength,
                (x) => _strength = x,
                lo: 'Very weak',
                hi: 'Strong',
                better: true),
            _mSlider(
                'Low mood or irritability',
                'How low or irritable has your mood been today?',
                _lowMood,
                (x) => _lowMood = x,
                lo: 'None',
                hi: 'Severe'),
            Row(children: [
              Expanded(
                  child: Text(
                      'How many hot flushes or night sweats did you have today?',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark))),
              IconButton(
                  onPressed: _flushCount > 0
                      ? () => _extSetState(() => _flushCount--)
                      : null,
                  icon: const Icon(Icons.remove_circle_outline)),
              Text('$_flushCount',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.w800)),
              IconButton(
                  onPressed: _flushCount < 20
                      ? () => _extSetState(() => _flushCount++)
                      : null,
                  icon: const Icon(Icons.add_circle_outline)),
            ]),
            if (_flushCount > 0)
              _mSlider(
                  'Flush intensity',
                  'How intense are the hot flushes or night sweats?',
                  _flushIntensity,
                  (x) => _flushIntensity = x,
                  lo: 'None',
                  hi: 'Severe'),
            Row(children: [
              Expanded(
                  child: Text('Drowsy after dinner? (optional)',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textDark))),
              Switch(
                  value: _drowsy,
                  onChanged: (v) => _extSetState(() => _drowsy = v)),
            ]),
          ],
        ),
        const SizedBox(height: 24),

        // 7. Red-flag checkboxes
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color:
                      _anyRedFlag ? AppColors.riskHigh : AppColors.cardBorder)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Red-Flag Symptoms',
                style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppColors.riskHigh)),
            const SizedBox(height: 4),
            Text('Tick any that apply today.',
                style: AppTextStyles.cardSubtitle),
            _rf('Blood in urine or semen', _rfBlood, (v) => _rfBlood = v),
            _rf('Sudden severe testicular pain or swelling', _rfTesticular,
                (v) => _rfTesticular = v),
            _rf('Unable to pass urine', _rfRetention, (v) => _rfRetention = v),
            _rf('Painful erection lasting more than 4 hours', _rfPriapism,
                (v) => _rfPriapism = v),
            if (_anyRedFlag)
              _errorBanner(
                  "Please seek medical care promptly. Don't wait for your next check-in."),
          ]),
        ),
      ];

  // Field names follow the backend evening serializer (API guide §4.2).
  // Computed read-only scores are not sent.
  Map<String, dynamic> _maleEveningBody() => {
        'chest_left_vas': _chestL,
        'chest_right_vas': _chestR,
        'nipple_sensitivity_vas': _nipple,
        if (_chestLocation != null) 'chest_side': _chestLocation,
        if (_chestQuality != null) 'chest_quality': _chestQuality,
        'testicle_left_vas': _testL,
        'testicle_right_vas': _testR,
        'pelvic_ache_vas': _pelvicAche,
        if (_testQuality != null) 'pelvic_quality': _testQuality,
        'oily_skin_vas': _oily,
        'urinary_urgency': _urgency.round(),
        'urinary_weak_stream': _weakStream.round(),
        'urinary_incomplete_emptying': _incomplete.round(),
        'urinary_straining': _straining.round(),
        'urinary_daytime_frequency': _freqItem,
        'daytime_voids_count': _voids.round().clamp(1, 20),
        'libido_vas': _libido,
        'erection_hardness':
            _ehsNotAttempted ? 'Not_Attempted' : '${_ehs.round()}',
        'evening_energy_vas': _energy,
        'strength_stamina_vas': _strength,
        'low_mood_vas': _lowMood,
        'hot_flush_count': _flushCount,
        'hot_flush_intensity_vas': _flushIntensity,
        'drowsiness_after_dinner': _drowsy,
        'red_flag_blood_urine_semen': _rfBlood,
        'red_flag_severe_testicular_pain': _rfTesticular,
        'red_flag_unable_pass_urine': _rfRetention,
        'red_flag_prolonged_erection': _rfPriapism,
      };
}
