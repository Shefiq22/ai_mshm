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
  static bool get isEveningOpen => _h >= 12 || _h < 5;
  static bool get isLateNight => _h >= 0 && _h < 5;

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
    if (_h >= 0 && _h < 5) {
      return 'Late night: Complete yesterday\'s evening check-in.';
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
  State<CheckinSummaryScreen> createState() =>
      _CheckinSummaryScreenState();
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
    _loadSex();
    _loadPredictions();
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
        final data =
            (menstrual['data'] as Map<String, dynamic>?) ??
                menstrual;
        final preds =
            (data['predictions'] as Map<String, dynamic>?) ?? {};
        final keys = [
          'Infertility',
          'Dysmenorrhea',
          'PMDD',
          'T2D',
          'CVD'
        ];
        for (final k in keys) {
          if (preds[k] != null) {
            menstrualPreds[k] = _extractPct(preds[k]);
          }
        }
      }

      final moodPreds = <String, dynamic>{};
      if (ApiService.isSuccess(mood)) {
        final data =
            (mood['data'] as Map<String, dynamic>?) ?? mood;
        final scores =
            (data['risk_scores'] as Map<String, dynamic>?) ?? {};
        final keys = [
          'Anxiety',
          'Depression',
          'PMDD',
          'ChronicStress',
          'Dysmenorrhea',
        ];
        for (final k in keys) {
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
                      isMorning
                          ? Icons.wb_sunny
                          : Icons.nightlight_round,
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
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                              color: AppColors.cardBorder),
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
                                    value:
                                        (hrv['LF_HF'] as double? ?? 0).toStringAsFixed(2)),
                                _HrvBox(
                                    label: 'Stress',
                                    value:
                                        (hrv['Autonomic_Stress_Index'] as double? ?? 0).toStringAsFixed(3)),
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

                    // ── Disease predictions ──────────────────────────────
                    _buildSectionTitle('Updated Risk Scores'),
                    const SizedBox(height: 4),
                    const Text(
                      'From your backend ML models',
                      style: TextStyle(
                          fontSize: 11,
                          color: AppColors.textMedium),
                    ),
                    const SizedBox(height: 10),

                    if (_loadingPredictions)
                      Container(
                        padding:
                            const EdgeInsets.symmetric(vertical: 24),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppColors.cardBorder),
                        ),
                        child: const Center(
                          child: Column(children: [
                            CircularProgressIndicator(
                                color: AppColors.primary),
                            SizedBox(height: 12),
                            Text(
                              'Running AI predictions...',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: AppColors.textMedium),
                            ),
                          ]),
                        ),
                      )
                    else if (_predError != null)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color:
                              AppColors.warningAmber.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppColors.warningAmber
                                  .withOpacity(0.3)),
                        ),
                        child: Row(children: [
                          const Icon(Icons.info_outline,
                              size: 16,
                              color: AppColors.warningAmber),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _predError!,
                              style: const TextStyle(
                                  fontSize: 13,
                                  color: AppColors.warningAmber),
                            ),
                          ),
                        ]),
                      )
                    else ...[
                      if (_userSex != 'male' && _menstrualScores.isNotEmpty) ...[
                        const Text(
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
                        const Text(
                          'Mood & Mental Health',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMedium),
                        ),
                        const SizedBox(height: 8),
                        _buildScoreGrid(_moodScores),
                      ],
                      if ((_userSex == 'male' ? _moodScores.isEmpty : (_menstrualScores.isEmpty && _moodScores.isEmpty)))
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            'No predictions available yet. Log more cycles and check-ins to unlock risk scores.',
                            style: TextStyle(
                                fontSize: 13,
                                color: AppColors.textMedium),
                          ),
                        ),
                    ],

                    const SizedBox(height: 28),

                    // ── CTA buttons ──────────────────────────────────────
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        onPressed: () =>
                            Navigator.pushNamedAndRemoveUntil(
                                context,
                                AppRoutes.dashboard,
                                (_) => false),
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
                          padding: const EdgeInsets.symmetric(
                              vertical: 14),
                          shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.pushNamed(
                            context,
                            AppRoutes.diseasePrediction),
                        icon: const Icon(
                            Icons.bar_chart_outlined,
                            size: 18,
                            color: AppColors.primary),
                        label: const Text(
                          'View Full Risk Analysis',
                          style: TextStyle(
                              color: AppColors.primary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                              vertical: 14),
                          side: const BorderSide(
                              color: AppColors.primary),
                          shape: RoundedRectangleBorder(
                              borderRadius:
                                  BorderRadius.circular(12)),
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
        style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            color: AppColors.textDark),
      );

  Widget _buildScoreGrid(Map<String, dynamic> scores) {
    final entries = scores.entries.toList();
    final rows = <Widget>[];
    for (int i = 0; i < entries.length; i += 3) {
      final chunk =
          entries.sublist(i, math.min(i + 3, entries.length));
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
          padding: const EdgeInsets.symmetric(
              horizontal: 8, vertical: 10),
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
                style: const TextStyle(
                    fontSize: 10, color: AppColors.textMedium),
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
      {required this.label,
      required this.pct,
      required this.color});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(
            horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withOpacity(0.2)),
        ),
        child: Column(
          children: [
            Text(
              label,
              style: const TextStyle(
                  fontSize: 10, color: AppColors.textMedium),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              '$pct%',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: color),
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
  State<MorningCheckinScreen> createState() =>
      _MorningCheckinState();
}

class _MorningCheckinState extends State<MorningCheckinScreen> {
  bool _loading = true;
  String _status = 'pending';
  bool _canOpen = false;
  String? _sessionId;
  String? _errorMsg;
  bool _submitting = false;

  double _fatigue = 0;
  double _pelvicPressure = 0;
  double _skinSensitivity = 0;
  double _musclePressurePain = 0;
  double _bodyTenderness = 0;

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
  }

  Future<void> _init() async {
    setState(() => _loading = true);
    try {
      final today = await ApiService.getTodayStatus();
      final data =
          (today['data'] as Map<String, dynamic>?) ?? today;
      final status =
          data['morning_status'] as String? ?? 'pending';
      final existingSessionId =
          data['morning_session_id'] as String?;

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
        final res = await ApiService.startCheckinSession(
          period: 'morning',
          checkinDate:
              DateTime.now().toIso8601String().substring(0, 10),
        );
        final d =
            (res['data'] as Map<String, dynamic>?) ?? res;
        sid = d['session_id'] as String? ?? '';
      }

      setState(() {
        _sessionId = sid;
        _status = status;
        _canOpen = sid.isNotEmpty;
        _loading = false;
      });
    } catch (_) {
      setState(() {
        _canOpen = _Window.isMorningOpen;
        _loading = false;
      });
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
        'fatigue_vas':              _fatigue,
        'pelvic_pressure_vas':      _pelvicPressure,
        'psq_skin_sensitivity':     _skinSensitivity,
        'psq_muscle_pressure_pain': _musclePressurePain,
        'psq_body_tenderness':      _bodyTenderness,
      });

      // HRV now lives on its own dashboard card — always mark skipped here.
      await ApiService.submitHrvData({
        'session_id':   _sessionId,
        'hrv_sdnn_ms':  null,
        'hrv_rmssd_ms': null,
        'skipped':      true,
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
          builder: (_) => const CheckinSummaryScreen(checkinType: 'morning', hrvResult: null),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() =>
            _errorMsg = 'Could not save data. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _logMoodData() async {
    try {
      final anxietyScore =
          (_fatigue / 10 * 3).round().clamp(0, 3);
      final depressionScore =
          (_fatigue / 10 * 3).round().clamp(0, 3);
      await ApiService.logCompleteMood(
        phq4Item1: anxietyScore,
        phq4Item2: anxietyScore,
        phq4Item3: depressionScore,
        phq4Item4: depressionScore,
        affectValence: _fatigue > 5 ? 1 : 2,
        affectArousal: _fatigue > 5 ? 1 : 2,
        focusScore: (10 - _fatigue).round(),
        memoryScore: (10 - _fatigue).round(),
        mentalFatigue: _fatigue.round(),
        sleepSatisfaction: 0,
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
      return const Scaffold(
          body: Center(child: CircularProgressIndicator()));
    }

    if (!_canOpen ||
        _status == 'complete' ||
        _status == 'missed') {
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
              padding:
                  const EdgeInsets.fromLTRB(20, 0, 20, 24),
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
                            borderRadius:
                                BorderRadius.circular(14)),
                        child: const Icon(
                            Icons.wb_sunny_outlined,
                            color: Colors.white,
                            size: 24),
                      ),
                      const SizedBox(width: 14),
                      const Column(
                        crossAxisAlignment:
                            CrossAxisAlignment.start,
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
                                fontSize: 13,
                                color: AppColors.textMedium),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),
                  _CheckinSlider(
                    title: 'Physical Fatigue',
                    subtitle:
                        'How tired or physically drained do you feel?',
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
                    title: 'Pelvic Pressure',
                    subtitle:
                        'Any lower abdominal pressure or discomfort?',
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
                      setState(
                          () => _musclePressurePain = v);
                      _scheduleAutosave();
                    },
                    onTendernessChanged: (v) {
                      setState(() => _bodyTenderness = v);
                      _scheduleAutosave();
                    },
                  ),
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
          padding:
              const EdgeInsets.fromLTRB(4, 8, 16, 12),
          child: Row(
            mainAxisAlignment:
                MainAxisAlignment.spaceBetween,
            children: [
              TextButton.icon(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.arrow_back_ios_new,
                    size: 14, color: AppColors.textDark),
                label: const Text('Back',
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
                          color: Colors.orange,
                          shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                  const Text('Morning Check-In',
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
            20,
            8,
            20,
            MediaQuery.of(context).padding.bottom + 16),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: _submitting ? null : _submit,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding:
                  const EdgeInsets.symmetric(vertical: 18),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: _submitting
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white))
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
  State<EveningCheckinScreen> createState() =>
      _EveningCheckinState();
}

class _EveningCheckinState extends State<EveningCheckinScreen> {
  bool _loading = true;
  String _status = 'pending';
  bool _canOpen = false;
  String? _sessionId;
  String? _errorMsg;
  bool _submitting = false;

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
  final TextEditingController _bloatingCtrl =
      TextEditingController();
  bool _unusualBleeding = false;

  int get _gagsScore =>
      (_acneForehead + _acneRightCheek + _acneLeftCheek +
              _acneNose + _acneChin + _acneChestBack)
          .round();

  String get _gagsSeverity {
    if (_gagsScore == 0) return 'None';
    if (_gagsScore <= 9)  return 'Mild';
    if (_gagsScore <= 18) return 'Moderate';
    return 'Severe';
  }

  Color get _gagsColor {
    if (_gagsScore == 0) return AppColors.textLight;
    if (_gagsScore <= 9)  return AppColors.riskLow;
    if (_gagsScore <= 18) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  double get _breastPainAvg =>
      (_breastLeft + _breastRight) / 2;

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

  int get _ndbpWeight {
    if (_breastPainAvg == 0) return 0;
    if (_breastPainAvg > 7.0) return 2;
    return 1;
  }

  double get _cyclicMastalgiaScore =>
      _breastPainAvg * _ndbpWeight;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _autosaveTimer?.cancel();
    _bloatingCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    setState(() => _loading = true);
    try {
      final today = await ApiService.getTodayStatus();
      final data =
          (today['data'] as Map<String, dynamic>?) ?? today;
      final status =
          data['evening_status'] as String? ?? 'pending';
      final existingSessionId =
          data['evening_session_id'] as String?;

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
        final res = await ApiService.startCheckinSession(
          period: 'evening',
          checkinDate:
              DateTime.now().toIso8601String().substring(0, 10),
        );
        final d =
            (res['data'] as Map<String, dynamic>?) ?? res;
        sid = d['session_id'] as String? ?? '';
      }

      setState(() {
        _sessionId = sid;
        _status = status;
        _canOpen = sid.isNotEmpty;
        _loading = false;
      });
    } catch (_) {
      setState(() {
        _canOpen = _Window.isEveningOpen;
        _loading = false;
      });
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
        'breast_left_vas':  _breastLeft,
        'breast_right_vas': _breastRight,
        'acne_forehead':    _acneForehead.round(),
        'acne_right_cheek': _acneRightCheek.round(),
        'acne_left_cheek':  _acneLeftCheek.round(),
        'acne_nose':        _acneNose.round(),
        'acne_chin':        _acneChin.round(),
        'acne_chest_back':  _acneChestBack.round(),
        'unusual_bleeding': _unusualBleeding,
        'bloating_delta_cm':
            double.tryParse(_bloatingCtrl.text.trim()) ?? 0.0,
      };
      if (_mastalgiaSide != null) {
        body['mastalgia_side'] = _mastalgiaSide;
      }
      if (_mastalgiaQuality != null) {
        body['mastalgia_quality'] = _mastalgiaQuality;
      }

      await ApiService.saveEveningCheckinData(_sessionId!, body);

      // HRV now lives on its own dashboard card — always mark skipped here.
      await ApiService.submitHrvData({
        'session_id':   _sessionId,
        'hrv_sdnn_ms':  null,
        'hrv_rmssd_ms': null,
        'skipped':      true,
      });

      // Step 2: Submit session → marks complete → triggers backend ML
      await ApiService.submitCheckinSession(_sessionId!);

      // Step 3: Trigger comprehensive prediction update (fire and forget)
      ApiService.triggerComprehensivePrediction();

      // Step 4: Navigate to summary
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => const CheckinSummaryScreen(checkinType: 'evening', hrvResult: null),
        ),
      );
    } catch (_) {
      if (mounted) {
        setState(() =>
            _errorMsg = 'Could not save data. Please try again.');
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

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
          body: Center(child: CircularProgressIndicator()));
    }
    if (!_canOpen ||
        _status == 'complete' ||
        _status == 'missed') {
      return _LockedScreen(
        label: 'Evening Check-In',
        labelColor: AppColors.primary,
        icon: Icons.nightlight_round,
        isComplete: _status == 'complete',
        reason: _Window.eveningLockReason(_status),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: Padding(
              padding:
                  const EdgeInsets.fromLTRB(4, 8, 16, 12),
              child: Row(
                mainAxisAlignment:
                    MainAxisAlignment.spaceBetween,
                children: [
                  TextButton.icon(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                        Icons.arrow_back_ios_new,
                        size: 14,
                        color: AppColors.textDark),
                    label: const Text('Back',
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
                      const Text('Evening Check-In',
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
              padding:
                  const EdgeInsets.fromLTRB(20, 0, 20, 24),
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
                            borderRadius:
                                BorderRadius.circular(14)),
                        child: const Icon(
                            Icons.nightlight_round,
                            color: Colors.white,
                            size: 24),
                      ),
                      const SizedBox(width: 14),
                      const Column(
                        crossAxisAlignment:
                            CrossAxisAlignment.start,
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
                                fontSize: 13,
                                color: AppColors.textMedium),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 28),

                  // Breast soreness
                  const Text('Breast Soreness',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary)),
                  const SizedBox(height: 14),
                  _sectionCard(
                    titleWidget: const Text(
                        'Cyclic Mastalgia',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary)),
                    subtitle:
                        'Rate the tenderness or pain for each side (0–10).',
                    children: [
                      _breastSideSlider(
                          'Left',
                          _breastLeft,
                          (v) {
                            setState(
                                () => _breastLeft = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 16),
                      _breastSideSlider(
                          'Right',
                          _breastRight,
                          (v) {
                            setState(
                                () => _breastRight = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 14),
                      const Divider(
                          color: AppColors.divider),
                      const SizedBox(height: 12),
                      _mastalgiaScoreRow(),
                      if (_breastLeft > 0 ||
                          _breastRight > 0) ...[
                        const SizedBox(height: 18),
                        const Divider(
                            color: AppColors.divider),
                        const SizedBox(height: 14),
                        _mastalgiaQualityRow(),
                      ],
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Acne
                  _sectionCard(
                    title: 'Acne Severity',
                    subtitle:
                        'For each area, pick what best describes what you see.',
                    children: [
                      const _GagsRegionLabel(label: 'FACE'),
                      const SizedBox(height: 10),
                      _acneAreaSlider(
                          'Forehead',
                          _acneForehead,
                          (v) {
                            setState(
                                () => _acneForehead = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 12),
                      _acneAreaSlider(
                          'Right Cheek',
                          _acneRightCheek,
                          (v) {
                            setState(
                                () => _acneRightCheek = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 12),
                      _acneAreaSlider(
                          'Left Cheek',
                          _acneLeftCheek,
                          (v) {
                            setState(
                                () => _acneLeftCheek = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 12),
                      _acneAreaSlider(
                          'Nose', _acneNose, (v) {
                        setState(() => _acneNose = v);
                        _scheduleAutosave();
                      }),
                      const SizedBox(height: 12),
                      _acneAreaSlider(
                          'Chin', _acneChin, (v) {
                        setState(() => _acneChin = v);
                        _scheduleAutosave();
                      }),
                      const SizedBox(height: 16),
                      const Divider(
                          color: AppColors.divider),
                      const SizedBox(height: 12),
                      const _GagsRegionLabel(
                          label: 'CHEST & BACK'),
                      const SizedBox(height: 10),
                      _acneAreaSlider(
                          'Chest & Upper Back',
                          _acneChestBack,
                          (v) {
                            setState(
                                () => _acneChestBack = v);
                            _scheduleAutosave();
                          }),
                      const SizedBox(height: 16),
                      const Divider(
                          color: AppColors.divider),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                            color: _gagsColor
                                .withOpacity(0.06),
                            borderRadius:
                                BorderRadius.circular(12),
                            border: Border.all(
                                color: _gagsColor
                                    .withOpacity(0.2))),
                        child: Row(
                          mainAxisAlignment:
                              MainAxisAlignment
                                  .spaceBetween,
                          children: [
                            const Text('Acne Score (GAGS)',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight:
                                        FontWeight.w600,
                                    color: AppColors
                                        .textMedium)),
                            Row(children: [
                              Text('$_gagsScore',
                                  style: TextStyle(
                                      fontSize: 28,
                                      fontWeight:
                                          FontWeight.w800,
                                      color: _gagsColor)),
                              const Text(' / 24',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: AppColors
                                          .textMedium)),
                              const SizedBox(width: 10),
                              Container(
                                padding:
                                    const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 5),
                                decoration: BoxDecoration(
                                    color: _gagsColor
                                        .withOpacity(0.12),
                                    borderRadius:
                                        BorderRadius.circular(
                                            20)),
                                child: Text(_gagsSeverity,
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight:
                                            FontWeight.w700,
                                        color: _gagsColor)),
                              ),
                            ]),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Bloating
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius:
                            BorderRadius.circular(14),
                        border: Border.all(
                            color: AppColors.cardBorder)),
                    child: Column(
                      crossAxisAlignment:
                          CrossAxisAlignment.start,
                      children: [
                        const Text(
                            'Bloating Circumference Change',
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textDark)),
                        const SizedBox(height: 4),
                        const Text(
                            'Abdominal circumference change in cm. Leave blank if not measured.',
                            style: TextStyle(
                                fontSize: 13,
                                color:
                                    AppColors.textMedium)),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: _bloatingCtrl,
                          keyboardType:
                              const TextInputType
                                  .numberWithOptions(
                                  signed: true,
                                  decimal: true),
                          inputFormatters: [
                            FilteringTextInputFormatter
                                .allow(RegExp(
                                    r'^[+-]?\d*\.?\d*')),
                          ],
                          decoration: const InputDecoration(
                            hintText: 'e.g. +2.5',
                            hintStyle: TextStyle(
                                color: AppColors.textHint,
                                fontSize: 14),
                            filled: true,
                            fillColor:
                                AppColors.surfaceWhite,
                            contentPadding:
                                EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 14),
                            border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(
                                      Radius.circular(10)),
                              borderSide: BorderSide(
                                  color:
                                      AppColors.inputBorder,
                                  width: 1.5),
                            ),
                            enabledBorder:
                                OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(
                                      Radius.circular(10)),
                              borderSide: BorderSide(
                                  color:
                                      AppColors.inputBorder,
                                  width: 1.5),
                            ),
                            focusedBorder:
                                OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.all(
                                      Radius.circular(10)),
                              borderSide: BorderSide(
                                  color: AppColors.primary,
                                  width: 2),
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
                        borderRadius:
                            BorderRadius.circular(14),
                        border: Border.all(
                            color: AppColors.cardBorder)),
                    child: Row(
                      children: [
                        Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                                color: AppColors.riskHigh
                                    .withOpacity(0.08),
                                borderRadius:
                                    BorderRadius.circular(
                                        10)),
                            child: const Icon(
                                Icons
                                    .warning_amber_outlined,
                                color: AppColors.riskHigh,
                                size: 18)),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment:
                                CrossAxisAlignment.start,
                            children: [
                              Text('Unusual Bleeding',
                                  style: TextStyle(
                                      fontSize: 14,
                                      fontWeight:
                                          FontWeight.w700,
                                      color: AppColors
                                          .textDark)),
                              SizedBox(height: 2),
                              Text(
                                  'Any bleeding outside your normal period window today?',
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: AppColors
                                          .textMedium)),
                            ],
                          ),
                        ),
                        Switch(
                          value: _unusualBleeding,
                          onChanged: (v) => setState(
                              () => _unusualBleeding = v),
                          activeColor: AppColors.riskHigh,
                        ),
                      ],
                    ),
                  ),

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
                20,
                8,
                20,
                MediaQuery.of(context).padding.bottom +
                    16),
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(
                      vertical: 18),
                  shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(16)),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white))
                    : const Text(
                        'Complete Evening Check-In',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _mastalgiaScoreRow() => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: _mastalgiaColor.withOpacity(0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: _mastalgiaColor.withOpacity(0.2))),
        child: Row(
          mainAxisAlignment:
              MainAxisAlignment.spaceBetween,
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
                    text: _cyclicMastalgiaScore
                        .toStringAsFixed(1),
                    style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: _mastalgiaColor)),
                const TextSpan(
                    text: ' / 20',
                    style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMedium)),
              ])),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                    color:
                        _mastalgiaColor.withOpacity(0.12),
                    borderRadius:
                        BorderRadius.circular(20)),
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
                  color: AppColors.primary,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: _toggleBtn(
                    'Unilateral',
                    _mastalgiaSide == 'Unilateral',
                    () => setState(
                        () => _mastalgiaSide =
                            'Unilateral'))),
            const SizedBox(width: 10),
            Expanded(
                child: _toggleBtn(
                    'Bilateral',
                    _mastalgiaSide == 'Bilateral',
                    () => setState(
                        () =>
                            _mastalgiaSide = 'Bilateral'))),
          ]),
          const SizedBox(height: 16),
          Text('Quality',
              style: AppTextStyles.cardSubtitle.copyWith(
                  color: AppColors.primary,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: _toggleBtn(
                    'Sharp',
                    _mastalgiaQuality == 'Sharp',
                    () => setState(
                        () =>
                            _mastalgiaQuality = 'Sharp'))),
            const SizedBox(width: 8),
            Expanded(
                child: _toggleBtn(
                    'Dull',
                    _mastalgiaQuality == 'Dull',
                    () => setState(
                        () =>
                            _mastalgiaQuality = 'Dull'))),
            const SizedBox(width: 8),
            Expanded(
                child: _toggleBtn(
                    'Pressure',
                    _mastalgiaQuality == 'Pressure',
                    () => setState(() =>
                        _mastalgiaQuality = 'Pressure'))),
          ]),
        ],
      );

  Widget _toggleBtn(
          String label, bool selected, VoidCallback onTap) =>
      GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.primary.withOpacity(0.08)
                : AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: selected
                    ? AppColors.primary
                    : AppColors.cardBorder,
                width: selected ? 1.5 : 1),
          ),
          child: Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected
                      ? FontWeight.w600
                      : FontWeight.w400,
                  color: selected
                      ? AppColors.primary
                      : AppColors.textDark)),
        ),
      );

  Widget _breastSideSlider(String side, double value,
      ValueChanged<double> onChanged) {
    final color = _scoreColor(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment:
              MainAxisAlignment.spaceBetween,
          children: [
            Text('$side breast',
                style: AppTextStyles.cardSubtitle
                    .copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark)),
            RichText(
                text: TextSpan(children: [
              TextSpan(
                  text: value.toStringAsFixed(1),
                  style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: color)),
              const TextSpan(
                  text: '/10',
                  style: TextStyle(
                      fontSize: 12,
                      color: AppColors.textMedium)),
            ])),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape:
                const RoundSliderThumbShape(
                    enabledThumbRadius: 9),
            overlayShape:
                const RoundSliderOverlayShape(
                    overlayRadius: 16),
            activeTrackColor: color,
            inactiveTrackColor: AppColors.cardBorder,
            thumbColor: color,
            overlayColor: color.withOpacity(0.12),
          ),
          child: Slider(
              value: value,
              min: 0,
              max: 10,
              onChanged: onChanged),
        ),
        const Row(
          mainAxisAlignment:
              MainAxisAlignment.spaceBetween,
          children: [
            Text('No pain', style: AppTextStyles.smallText),
            Text('Worst pain',
                style: AppTextStyles.smallText),
          ],
        ),
      ],
    );
  }

  Widget _acneAreaSlider(String area, double value,
      ValueChanged<double> onChanged) {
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
          mainAxisAlignment:
              MainAxisAlignment.spaceBetween,
          children: [
            Text(area,
                style: AppTextStyles.cardSubtitle
                    .copyWith(
                        fontWeight: FontWeight.w600,
                        color: AppColors.textDark)),
            Text('(${value.round()}/4)',
                style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textMedium)),
          ],
        ),
        const SizedBox(height: 4),
        Text(labels[value.round()],
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: color)),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            thumbShape:
                const RoundSliderThumbShape(
                    enabledThumbRadius: 9),
            overlayShape:
                const RoundSliderOverlayShape(
                    overlayRadius: 16),
            activeTrackColor: color,
            inactiveTrackColor: AppColors.cardBorder,
            thumbColor: color,
            overlayColor: color.withOpacity(0.12),
          ),
          child: Slider(
              value: value,
              min: 0,
              max: 4,
              divisions: 4,
              onChanged: onChanged),
        ),
        const Row(
          mainAxisAlignment:
              MainAxisAlignment.spaceBetween,
          children: [
            Text('No spots', style: AppTextStyles.smallText),
            Text('Large lumps',
                style: AppTextStyles.smallText),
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
            border:
                Border.all(color: AppColors.cardBorder)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (titleWidget != null)
              titleWidget
            else if (title.isNotEmpty)
              Text(title.toUpperCase(),
                  style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textLight,
                      letterSpacing: 0.8)),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(subtitle,
                  style: AppTextStyles.cardSubtitle),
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
                padding:
                    const EdgeInsets.fromLTRB(4, 8, 16, 12),
                child: Row(
                  mainAxisAlignment:
                      MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton.icon(
                      onPressed: () =>
                          Navigator.pop(context),
                      icon: const Icon(
                          Icons.arrow_back_ios_new,
                          size: 14,
                          color: AppColors.textDark),
                      label: const Text('Back',
                          style: TextStyle(
                              color: AppColors.textDark,
                              fontSize: 14,
                              fontWeight:
                                  FontWeight.w500)),
                    ),
                    Row(children: [
                      Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                              color: labelColor,
                              shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      Text(label,
                          style: const TextStyle(
                              fontSize: 13,
                              color: AppColors.textMedium,
                              fontWeight:
                                  FontWeight.w500)),
                    ]),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 36),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 80,
                        height: 80,
                        decoration: BoxDecoration(
                            color: isComplete
                                ? AppColors.riskLow
                                    .withOpacity(0.12)
                                : AppColors.surfaceLight,
                            shape: BoxShape.circle),
                        child: Icon(
                          isComplete
                              ? Icons
                                  .check_circle_outline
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
                        style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        reason,
                        style: const TextStyle(
                            fontSize: 14,
                            color: AppColors.textMedium,
                            height: 1.6),
                        textAlign: TextAlign.center,
                      ),
                      if (!isComplete) ...[
                        const SizedBox(height: 28),
                        Container(
                          padding:
                              const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                              color: AppColors.primary
                                  .withOpacity(0.06),
                              borderRadius:
                                  BorderRadius.circular(
                                      12),
                              border: Border.all(
                                  color: AppColors.primary
                                      .withOpacity(0.2))),
                          child: const Row(
                            crossAxisAlignment:
                                CrossAxisAlignment.start,
                            children: [
                              Icon(
                                  Icons.info_outline,
                                  size: 16,
                                  color:
                                      AppColors.primary),
                              SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Morning check-in: 5:00 AM – 12:00 PM\nEvening check-in: 12:00 PM – 11:59 PM',
                                  style: TextStyle(
                                      fontSize: 13,
                                      color: AppColors
                                          .textMedium,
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
                          onPressed: () =>
                              Navigator
                                  .pushNamedAndRemoveUntil(
                                      context,
                                      AppRoutes.dashboard,
                                      (_) => false),
                          style:
                              ElevatedButton.styleFrom(
                            backgroundColor:
                                AppColors.primary,
                            padding:
                                const EdgeInsets.symmetric(
                                    vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.circular(
                                        12)),
                          ),
                          child: const Text(
                              'Go to Dashboard',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight:
                                      FontWeight.w600,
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
          border: Border.all(
              color: AppColors.riskHigh.withOpacity(0.3))),
      child: Row(children: [
        const Icon(Icons.error_outline,
            size: 16, color: AppColors.riskHigh),
        const SizedBox(width: 8),
        Expanded(
            child: Text(msg,
                style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.riskHigh))),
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
            mainAxisAlignment:
                MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: AppTextStyles.cardTitle
                            .copyWith(fontSize: 15)),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style:
                            AppTextStyles.cardSubtitle),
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
                    style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textMedium)),
              ])),
            ],
          ),
          const SizedBox(height: 10),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape:
                  const RoundSliderThumbShape(
                      enabledThumbRadius: 10),
              overlayShape:
                  const RoundSliderOverlayShape(
                      overlayRadius: 18),
              activeTrackColor: AppColors.primary,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: AppColors.primary,
              overlayColor:
                  AppColors.primary.withOpacity(0.12),
            ),
            child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged),
          ),
          Row(
            mainAxisAlignment:
                MainAxisAlignment.spaceBetween,
            children: [
              Text(minLabel,
                  style: AppTextStyles.smallText),
              Text(maxLabel,
                  style: AppTextStyles.smallText),
            ],
          ),
        ],
      );
}

class _HyperalgesiaCard extends StatelessWidget {
  final double skinSensitivity,
      musclePressurePain,
      bodyTenderness,
      index;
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
            border:
                Border.all(color: AppColors.cardBorder)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                      color: AppColors.primary
                          .withOpacity(0.1),
                      borderRadius:
                          BorderRadius.circular(10)),
                  child: const Icon(
                      Icons.touch_app_outlined,
                      color: AppColors.primary,
                      size: 18)),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    Text('Painful Touch / Hyperalgesia',
                        style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark)),
                    SizedBox(height: 2),
                    Text(
                        'Pain Sensitivity Questionnaire (PSQ-3)',
                        style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textMedium)),
                  ],
                ),
              ),
            ]),
            const SizedBox(height: 20),
            const Divider(color: AppColors.divider),
            const SizedBox(height: 16),
            _PSQSlider(
                question: 'Q1 — Skin Sensitivity',
                description:
                    'How sensitive is your skin to light touch today?',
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
                description:
                    'How would you rate your overall body tenderness?',
                value: bodyTenderness,
                color: _sliderColor(bodyTenderness),
                onChanged: onTendernessChanged),
            const SizedBox(height: 20),
            const Divider(color: AppColors.divider),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: labelColor.withOpacity(0.08),
                  borderRadius:
                      BorderRadius.circular(12),
                  border: Border.all(
                      color:
                          labelColor.withOpacity(0.2))),
              child: Row(children: [
                Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    const Text('Hyperalgesia Index',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color:
                                AppColors.textMedium)),
                    const SizedBox(height: 4),
                    RichText(
                        text: TextSpan(children: [
                      TextSpan(
                          text:
                              index.toStringAsFixed(1),
                          style: TextStyle(
                              fontSize: 28,
                              fontWeight:
                                  FontWeight.w800,
                              color: labelColor)),
                      const TextSpan(
                          text: ' / 10',
                          style: TextStyle(
                              fontSize: 13,
                              color: AppColors
                                  .textMedium)),
                    ])),
                  ],
                ),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                      color:
                          labelColor.withOpacity(0.12),
                      borderRadius:
                          BorderRadius.circular(20)),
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
            mainAxisAlignment:
                MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment:
                      CrossAxisAlignment.start,
                  children: [
                    Text(question,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textDark)),
                    const SizedBox(height: 2),
                    Text(description,
                        style: const TextStyle(
                            fontSize: 12,
                            color:
                                AppColors.textMedium)),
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
                const TextSpan(
                    text: '/10',
                    style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textMedium)),
              ])),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              thumbShape:
                  const RoundSliderThumbShape(
                      enabledThumbRadius: 9),
              overlayShape:
                  const RoundSliderOverlayShape(
                      overlayRadius: 16),
              activeTrackColor: color,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color,
              overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(
                value: value,
                min: 0,
                max: 10,
                onChanged: onChanged),
          ),
          const Row(
            mainAxisAlignment:
                MainAxisAlignment.spaceBetween,
            children: [
              Text('No pain',
                  style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textLight)),
              Text('Severe',
                  style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textLight)),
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
      style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: AppColors.textLight,
          letterSpacing: 0.8));
}