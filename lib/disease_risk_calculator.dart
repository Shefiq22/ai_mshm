import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// DiseaseRisk model
// ══════════════════════════════════════════════════════════════════════════════

class DiseaseRisk {
  final String name;
  final String source;
  final double score;
  final String severity;
  final bool flag;

  const DiseaseRisk({
    required this.name,
    required this.source,
    required this.score,
    required this.severity,
    required this.flag,
  });
}

/// Groups the 9-healthCondition Mood & Cognitive model output into the same 4
/// categories shown on the web app's "/weekly-tools/results" page.
class CategorizedMoodRisks {
  final List<DiseaseRisk> mentalHealth;
  final List<DiseaseRisk> metabolicHealth;
  final List<DiseaseRisk> cardioNeuro;
  final List<DiseaseRisk> reproductive;
  final int daysLogged;

  const CategorizedMoodRisks({
    required this.mentalHealth,
    required this.metabolicHealth,
    required this.cardioNeuro,
    required this.reproductive,
    required this.daysLogged,
  });

  List<DiseaseRisk> get all =>
      [...mentalHealth, ...metabolicHealth, ...cardioNeuro, ...reproductive];

  bool get isEmpty => all.isEmpty;

  /// Best-effort match to the web page's amber "Elevated risk detected"
  /// banner: the highest-scoring *flagged* item in Mental Health (this is
  /// framed as a mood/cognitive results page), falling back to the
  /// highest-scoring flagged item anywhere, then null if nothing is flagged.
  DiseaseRisk? get headlineRisk {
    final flaggedMental = mentalHealth.where((r) => r.flag).toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    if (flaggedMental.isNotEmpty) return flaggedMental.first;

    final flaggedAny = all.where((r) => r.flag).toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    if (flaggedAny.isNotEmpty) return flaggedAny.first;

    return null;
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// DiseaseRiskCalculator
// ══════════════════════════════════════════════════════════════════════════════

class DiseaseRiskCalculator {
  DiseaseRiskCalculator._();

  static double _extractScore(dynamic raw) {
    if (raw is num) return raw.toDouble();
    if (raw is Map) {
      final s = raw['risk_score'] ??
          raw['risk_prob'] ??
          raw['probability'] ??
          raw['score'];
      return (s as num?)?.toDouble() ?? 0.0;
    }
    return 0.0;
  }

  static String _extractSeverity(
      dynamic raw, double score) {
    if (raw is Map) {
      final s = raw['severity'] as String?;
      if (s != null && s.isNotEmpty) return s;
    }
    return _severityFromScore(score);
  }

  static bool _extractFlag(dynamic raw) {
    if (raw is Map) {
      final f = raw['flag'] ?? raw['risk_flag'];
      if (f is bool) return f;
      if (f is num) return f == 1;
    }
    return false;
  }

  static String _severityFromScore(double score) {
    if (score < 0.20) return 'Minimal';
    if (score < 0.40) return 'Mild';
    if (score < 0.60) return 'Moderate';
    if (score < 0.80) return 'Severe';
    return 'Extreme';
  }

  // ── Male filtering ────────────────────────────────────────────────────────
  // Female-only conditions must never be returned for a male account. Each
  // fetch method checks the stored sex and drops these keys before building
  // DiseaseRisk rows, so no downstream screen can display them by accident.
  static const Set<String> _femaleOnlyMoodKeys = {
    'PMDD', 'Infertility_Mood', 'Dysmenorrhea',
  };
  static const Set<String> _femaleOnlyMenstrualKeys = {
    'Infertility', 'Dysmenorrhea', 'PMDD',
    'Endometrial', 'Endometrial_Cancer',
  };
  static const Set<String> _femaleOnlyComprehensiveKeys = {
    'PMOS', 'Infertility', 'Dysmenorrhea', 'Endometrial',
  };

  static Future<bool> _isMaleUser() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('user_sex') == 'male';
    } catch (_) {
      return false;
    }
  }

  /// Fetches mood-based healthConditions risk status.
  /// Calls POST /mood/predict/mental-health and parses results.
  static Future<List<DiseaseRisk>>
      fetchMoodPredictions() async {
    final result = await ApiService.predictMentalHealth();
    if (!ApiService.isSuccess(result)) return [];
    final isMale = await _isMaleUser();

    final data =
        (result['data'] as Map<String, dynamic>?) ??
            result;
    final scores =
        (data['predictions'] as Map<String, dynamic>?) ??
        (data['risk_scores'] as Map<String, dynamic>?) ??
        {};

    final moodKeys = {
      'Anxiety': 'Anxiety Disorder',
      'Depression': 'Depression',
      'PMDD': 'PMDD',
      'ChronicStress': 'Chronic Stress',
      'CVD_Mood': 'Cardiovascular (Mood)',
      'T2D_Mood': 'Type 2 Diabetes (Mood)',
      'Infertility_Mood': 'Infertility (Mood)',
      'Stroke_Mood': 'Stroke Risk (Mood)',
      'MetSyn_Mood': 'Metabolic Syndrome (Mood)',
      'Dysmenorrhea': 'Dysmenorrhea',
    };

    final rows = <DiseaseRisk>[];
    for (final entry in moodKeys.entries) {
      if (isMale && _femaleOnlyMoodKeys.contains(entry.key)) continue;
      final raw = scores[entry.key];
      if (raw == null) continue;
      final score = _extractScore(raw);
      rows.add(DiseaseRisk(
        name: entry.value,
        source: 'Mood',
        score: score,
        severity: _extractSeverity(raw, score),
        flag: _extractFlag(raw),
      ));
    }

    rows.sort((a, b) => b.score.compareTo(a.score));
    return rows;
  }

  static const Map<String, String> _moodHealthConditionNames = {
    'anxiety': 'Anxiety Disorder',
    'depression': 'Depression',
    'pmdd': 'PMDD',
    'stress': 'Chronic Stress',
    't2d': 'Type 2 Diabetes',
    'metsyn': 'Metabolic Syndrome',
    'cvd': 'Cardiovascular Health Condition',
    'stroke': 'Stroke Risk',
    'infertility': 'Infertility Risk',
    'dysmenorrhea': 'Dysmenorrhea',
  };

  /// GET /mood/predict — the full 9-healthCondition Mood & Cognitive model, grouped
  /// into the same 4 categories as the web app's "/weekly-tools/results"
  /// page (Mental Health / Metabolic Health / Cardiovascular & Neurological
  /// / Reproductive Health). Requires >=3 days of mood log data — mirrors
  /// the backend's own guardrail, same as the rest of the mood endpoints.
  ///
  /// IMPORTANT: the live backend does NOT return the nested
  /// `{Anxiety: {...}, Depression: {...}}` shape the API reference
  /// documents. It returns `predictions` as a LIST of per-group objects
  /// (group: "metabolic" / "mental-health" / "cardio-neuro" / "reproductive"),
  /// each with flat camelCase keys like `anxietyRiskScore`,
  /// `t2dRiskScore`, `t2dSeverity`, etc. — only the healthConditions belonging to
  /// that group are non-null on each entry. We merge across every group
  /// entry into one flat healthCondition->score map. The old nested-Map shape is
  /// still supported as a fallback in case the backend changes back.
  ///
  /// DYSMENORRHEA FIX: Dysmenorrhea is NOT one of the mood model's own 9
  /// healthConditions (the model covers Anxiety, Depression, PMDD, ChronicStress,
  /// CVD, T2D, Infertility, Stroke, MetSyn — see API doc §6.6). Because of
  /// that, `mergeGroup()` below can never find a `dysmenorrheaRiskScore`
  /// key and Dysmenorrhea was silently missing from the Reproductive
  /// Health category on every screen that uses this method (including the
  /// Weekly Tools results screen). We now pull it in from the
  /// symptom-intensity model (GET /predictions/latest/) instead — the same
  /// source the dashboard's own Mood panel already merges in for its
  /// local-only fix — so every screen gets it consistently from one place.
  static Future<CategorizedMoodRisks> fetchCategorizedMoodPredictions() async {
    final result = await ApiService.getMoodPredictions();
    debugPrint('>>> fetchCategorizedMoodPredictions raw: $result');
    if (!ApiService.isSuccess(result)) {
      return const CategorizedMoodRisks(
        mentalHealth: [], metabolicHealth: [], cardioNeuro: [],
        reproductive: [], daysLogged: 0,
      );
    }
    final isMale = await _isMaleUser();

    final data = (result['data'] as Map<String, dynamic>?) ?? result;
    final rawPredictions = data['predictions'];

    final Map<String, Map<String, dynamic>> flat = {};
    int daysLogged = 0;

    void mergeGroup(Map<String, dynamic> group) {
      final n = (group['nLogsUsed'] as num?)?.toInt()
          ?? (group['n_logs_used'] as num?)?.toInt();
      if (n != null && n > daysLogged) daysLogged = n;

      for (final d in _moodHealthConditionNames.keys) {
        final score = group['${d}RiskScore'] ?? group['${d}_risk_score'];
        if (score == null) continue; // this group doesn't cover this healthCondition
        flat[d] = {
          'risk_score': score,
          'risk_prob': group['${d}RiskProb'] ?? group['${d}_risk_prob'],
          'risk_flag': group['${d}RiskFlag'] ?? group['${d}_risk_flag'],
          'severity':  group['${d}Severity']  ?? group['${d}_severity'],
        };
      }
    }

    if (rawPredictions is List) {
      // Live shape: list of per-group objects.
      for (final g in rawPredictions) {
        if (g is Map) mergeGroup(Map<String, dynamic>.from(g));
      }
    } else if (rawPredictions is Map) {
      // Documented fallback shape: {Anxiety: {...}, Depression: {...}, ...}
      final map = Map<String, dynamic>.from(rawPredictions);
      const legacyKeys = {
        'Anxiety': 'anxiety', 'Depression': 'depression', 'PMDD': 'pmdd',
        'ChronicStress': 'stress', 'CVD_Mood': 'cvd', 'T2D_Mood': 't2d',
        'Infertility_Mood': 'infertility', 'Stroke_Mood': 'stroke',
        'MetSyn_Mood': 'metsyn', 'Dysmenorrhea_Mood': 'dysmenorrhea',
      };
      for (final e in legacyKeys.entries) {
        final v = map[e.key];
        if (v is Map) flat[e.value] = Map<String, dynamic>.from(v);
      }
      daysLogged = (map['days_logged'] as num?)?.toInt()
          ?? (data['days_logged'] as num?)?.toInt() ?? 0;
    }

    // Dysmenorrhea is not part of the mood model — pull it in from
    // symptom-intensity (GET /predictions/latest/) if it wasn't already
    // present via the legacy fallback shape above. Never for male accounts.
    if (!isMale && !flat.containsKey('dysmenorrhea')) {
      try {
        final symptomResult = await ApiService.getLatestPrediction();
        if (ApiService.isSuccess(symptomResult)) {
          final symptomData =
              (symptomResult['data'] as Map<String, dynamic>?) ?? {};
          final dys = symptomData['dysmenorrhea'];
          if (dys is Map) {
            flat['dysmenorrhea'] = {
              'risk_score': dys['score'],
              'risk_prob': dys['risk_prob'],
              'risk_flag': dys['flag'],
              'severity': dys['severity'],
            };
          }
        }
      } catch (e) {
        debugPrint('>>> fetchCategorizedMoodPredictions dysmenorrhea fetch error: $e');
        // Non-fatal — Dysmenorrhea simply won't appear in Reproductive
        // Health if the symptom-intensity call fails.
      }
    }

    DiseaseRisk? build(String key) {
      final raw = flat[key];
      if (raw == null) return null;
      final score = _extractScore(raw);
      return DiseaseRisk(
        name: _moodHealthConditionNames[key]!,
        source: 'Mood',
        score: score,
        severity: _extractSeverity(raw, score),
        flag: _extractFlag(raw),
      );
    }

    List<DiseaseRisk> collect(List<String> keys) {
      final rows = <DiseaseRisk>[];
      for (final k in keys) {
        final r = build(k);
        if (r != null) rows.add(r);
      }
      rows.sort((a, b) => b.score.compareTo(a.score));
      return rows;
    }

    return CategorizedMoodRisks(
      mentalHealth:    collect([
        'depression', 'stress', 'anxiety',
        if (!isMale) 'pmdd',
      ]),
      metabolicHealth: collect(['t2d', 'metsyn']),
      cardioNeuro:     collect(['cvd', 'stroke']),
      reproductive:    collect([
        if (!isMale) 'infertility',
        if (!isMale) 'dysmenorrhea',
      ]),
      daysLogged: daysLogged,
    );
  }

  /// Fetches menstrual-based healthConditions risk status.
  /// Calls POST /menstrual/predict and parses results.
  static Future<List<DiseaseRisk>>
      fetchMenstrualPredictions() async {
    final result =
        await ApiService.runMenstrualPrediction();
    if (!ApiService.isSuccess(result)) return [];
    final isMale = await _isMaleUser();

    final data =
        (result['data'] as Map<String, dynamic>?) ??
            result;
    final preds =
        (data['predictions'] as Map<String, dynamic>?) ??
            {};

    final menstrualKeys = {
      'Infertility': 'Infertility / Anovulation',
      'Dysmenorrhea': 'Dysmenorrhea',
      'PMDD': 'PMDD',
      'Endometrial': 'Endometrial Cancer Risk',
      'Endometrial_Cancer': 'Endometrial Cancer Risk',
      'T2D': 'Type 2 Diabetes',
      'CVD': 'Cardiovascular Health Condition',
    };

    final rows = <DiseaseRisk>[];
    final seen = <String>{};
    for (final entry in menstrualKeys.entries) {
      if (isMale && _femaleOnlyMenstrualKeys.contains(entry.key)) continue;
      final raw = preds[entry.key];
      if (raw == null) continue;
      if (seen.contains(entry.value)) continue;
      seen.add(entry.value);
      final score = _extractScore(raw);
      rows.add(DiseaseRisk(
        name: entry.value,
        source: 'Menstrual',
        score: score,
        severity: _extractSeverity(raw, score),
        flag: _extractFlag(raw),
      ));
    }

    rows.sort((a, b) => b.score.compareTo(a.score));
    return rows;
  }

  /// Fetches comprehensive predictions (all data sources).
  /// Calls GET /predictions/comprehensive/ and parses per-healthCondition scores.
  static Future<List<DiseaseRisk>>
      fetchComprehensivePredictions() async {
    final result =
        await ApiService.getComprehensivePrediction();
    debugPrint('>>> fetchComprehensivePredictions raw: $result');
    if (!ApiService.isSuccess(result)) {
      debugPrint('>>> fetchComprehensivePredictions NOT success');
      return [];
    }
    final isMale = await _isMaleUser();

    final data =
        (result['data'] as Map<String, dynamic>?) ?? result;
    debugPrint('>>> fetchComprehensivePredictions data keys: ${data.keys}');
    final scores =
        (data['per_disease_scores'] as Map<String, dynamic>?) ??
        (data['all_predictions']  as Map<String, dynamic>?) ??
        {};
    debugPrint('>>> fetchComprehensivePredictions scores keys: ${scores.keys}');

    final healthConditionKeys = {
      'PMOS': 'PMOS Risk',
      'CVD': 'Cardiovascular Health Condition',
      'T2D': 'Type 2 Diabetes',
      'Infertility': 'Infertility / Anovulation',
      'Dysmenorrhea': 'Dysmenorrhea',
      'Metabolic': 'Metabolic Syndrome',
      'MentalHealth': 'Mental Health',
      'Stroke': 'Stroke Risk',
      'Endometrial': 'Endometrial Cancer Risk',
    };

    final rows = <DiseaseRisk>[];
    final seen = <String>{};
    for (final entry in healthConditionKeys.entries) {
      if (isMale && _femaleOnlyComprehensiveKeys.contains(entry.key)) continue;
      final raw = scores[entry.key];
      if (raw == null) continue;
      if (seen.contains(entry.value)) continue;
      seen.add(entry.value);
      final score = _extractScore(raw);
      rows.add(DiseaseRisk(
        name: entry.value,
        source: 'Comprehensive',
        score: score,
        severity: _extractSeverity(raw, score),
        flag: _extractFlag(raw),
      ));
    }

    rows.sort((a, b) => b.score.compareTo(a.score));
    return rows;
  }

  static Color getColor(double score) {
    if (score < 0.20) return AppColors.riskLow;
    if (score < 0.40) return AppColors.riskLow;
    if (score < 0.60) return AppColors.warningAmber;
    if (score < 0.80) return AppColors.riskHigh;
    return AppColors.riskCritical;
  }

  // ── Severity colors — matched to the web app's badge palette (see
  // weekly-tools/results screenshot): Minimal=green, Mild/Moderate=amber,
  // Severe/Extreme=red. Every screen that calls this (dashboard grids,
  // DiseaseRiskCard, CategorizedRiskTable, risk_screens.dart) inherits the
  // same mapping automatically.
  static Color getSeverityColor(String severity) {
    switch (severity) {
      case 'Minimal':
        return AppColors.riskLow;
      case 'Mild':
        return AppColors.warningAmber;
      case 'Moderate':
        return AppColors.riskModerate;
      case 'Severe':
        return AppColors.riskHigh;
      case 'Extreme':
        return AppColors.riskCritical;
      default:
        return AppColors.textMedium;
    }
  }

  static String getRecommendation(
      String name, String severity) {
    if (severity == 'Minimal' || severity == 'Mild') {
      return 'Low risk. Continue monitoring with regular check-ins.';
    }
    if (name.contains('Infertility')) {
      return 'Moderate-high infertility risk detected. Consider scheduling a consultation with your OB/GYN.';
    }
    if (name.contains('Cardiovascular') ||
        name.contains('CVD')) {
      return 'Elevated cardiovascular risk. Monitor blood pressure and consider a cardiology review.';
    }
    if (name.contains('Diabetes') ||
        name.contains('T2D')) {
      return 'Elevated diabetes risk. Blood glucose monitoring and lifestyle review recommended.';
    }
    if (name.contains('Anxiety') ||
        name.contains('Depression')) {
      return 'Elevated mental health risk. Consider speaking with a mental health professional.';
    }
    if (name.contains('PMDD')) {
      return 'PMDD pattern detected. Track symptoms across your next cycle and consult your provider.';
    }
    if (name.contains('Endometrial')) {
      return 'Elevated endometrial risk. Comprehensive screening recommended.';
    }
    if (name.contains('Dysmenorrhea')) {
      return 'Elevated dysmenorrhea risk. Pain management strategies and gynaecological review recommended.';
    }
    return '$severity risk detected. A medical review is recommended.';
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// DiseaseRiskCard widget — used across multiple screens
// ══════════════════════════════════════════════════════════════════════════════

class DiseaseRiskCard extends StatelessWidget {
  final DiseaseRisk risk;
  const DiseaseRiskCard({super.key, required this.risk});

  @override
  Widget build(BuildContext context) {
    final color =
        DiseaseRiskCalculator.getColor(risk.score);
    final severityColor =
        DiseaseRiskCalculator.getSeverityColor(
            risk.severity);
    final pct = (risk.score * 100).round();

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: risk.flag
              ? color.withOpacity(0.4)
              : AppColors.cardBorder,
          width: risk.flag ? 1.5 : 1,
        ),
      ),
      child: Column(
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
                        Text(
                          risk.name,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: color),
                        ),
                        const SizedBox(height: 2),
                        Container(
                          padding:
                              const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLight,
                            borderRadius:
                                BorderRadius.circular(8),
                          ),
                          child: Text(
                            risk.source,
                            style: const TextStyle(
                                fontSize: 10,
                                color:
                                    AppColors.textMedium,
                                fontWeight:
                                    FontWeight.w600),
                          ),
                        ),
                      ]),
                ),
                const SizedBox(width: 8),
                Column(
                    crossAxisAlignment:
                        CrossAxisAlignment.end,
                    children: [
                      Text(
                        '$pct%',
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: color),
                      ),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3),
                        decoration: BoxDecoration(
                          color: severityColor
                              .withOpacity(0.14),
                          borderRadius:
                              BorderRadius.circular(12),
                        ),
                        child: Text(
                          risk.severity,
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: severityColor),
                        ),
                      ),
                    ]),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: risk.score.clamp(0.0, 1.0),
                minHeight: 6,
                backgroundColor:
                    color.withOpacity(0.12),
                valueColor:
                    AlwaysStoppedAnimation<Color>(color),
              ),
            ),
            if (risk.flag) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: color.withOpacity(0.06),
                  borderRadius:
                      BorderRadius.circular(8),
                  border: Border(
                      left: BorderSide(
                          color: color, width: 3)),
                ),
                child: Row(
                    crossAxisAlignment:
                        CrossAxisAlignment.start,
                    children: [
                      Icon(
                          Icons
                              .medical_services_outlined,
                          size: 13,
                          color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          DiseaseRiskCalculator
                              .getRecommendation(
                                  risk.name,
                                  risk.severity),
                          style: TextStyle(
                              fontSize: 12,
                              color: color,
                              height: 1.4),
                        ),
                      ),
                    ]),
              ),
            ],
          ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// RiskSummaryBanner widget — used in cycle.dart, weekly_tools.dart
// ══════════════════════════════════════════════════════════════════════════════

class RiskSummaryBanner extends StatelessWidget {
  final List<DiseaseRisk> risks;
  const RiskSummaryBanner({super.key, required this.risks});

  @override
  Widget build(BuildContext context) {
    if (risks.isEmpty) return const SizedBox.shrink();

    final flagged = risks.where((r) => r.flag).length;
    final highest = risks.first;
    final color =
        DiseaseRiskCalculator.getColor(highest.score);
    final severityColor =
        DiseaseRiskCalculator.getSeverityColor(
            highest.severity);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withOpacity(0.07),
        borderRadius: BorderRadius.circular(12),
        border:
            Border.all(color: color.withOpacity(0.25)),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.monitor_heart,
                  color: color, size: 18),
              const SizedBox(width: 8),
              Text('Risk Summary',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: color)),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: flagged > 0
                      ? AppColors.riskHigh
                          .withOpacity(0.14)
                      : AppColors.riskLow
                          .withOpacity(0.14),
                  borderRadius:
                      BorderRadius.circular(20),
                ),
                child: Text(
                  '$flagged flagged',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: flagged > 0
                          ? AppColors.riskHigh
                          : AppColors.riskLow),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            Text('Highest risk: ${highest.name}',
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textMedium)),
            const SizedBox(height: 4),
            Row(children: [
              Text(
                '${(highest.score * 100).round()}%',
                style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.w800,
                    color: color),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color:
                      severityColor.withOpacity(0.14),
                  borderRadius:
                      BorderRadius.circular(20),
                ),
                child: Text(
                  highest.severity,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: severityColor),
                ),
              ),
            ]),
          ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// CategorizedRiskTable — shared 4-category breakdown (Mental Health /
// Metabolic Health / Cardiovascular & Neurological / Reproductive Health).
//
// Extracted so every screen that shows mood/cognitive predictions — the
// combined "Weekly Tools Results" screen AND every individual assessment's
// own results view (Hirsutism, Mental Wellness, Mood Check, Focus & Memory,
// Sleep Quality) — renders the SAME grouped table, including the
// Cardiovascular & Neurological section (Cardiovascular Health Condition + Stroke
// Risk), which the individual screens previously omitted entirely.
// ══════════════════════════════════════════════════════════════════════════════

class CategorizedRiskTable extends StatelessWidget {
  final CategorizedMoodRisks risks;
  const CategorizedRiskTable({super.key, required this.risks});

  @override
  Widget build(BuildContext context) {
    if (risks.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'Risk predictions require at least 3 days of mood log data. '
          'Keep completing your daily check-ins to unlock predictions.',
          style: AppTextStyles.cardSubtitle,
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (risks.headlineRisk != null) ...[
        _headlineBanner(risks.headlineRisk!),
        const SizedBox(height: 16),
      ],
      if (risks.mentalHealth.isNotEmpty)
        _categoryTable('Mental Health', risks.mentalHealth),
      if (risks.metabolicHealth.isNotEmpty)
        _categoryTable('Metabolic Health', risks.metabolicHealth),
      if (risks.cardioNeuro.isNotEmpty)
        _categoryTable('Cardiovascular & Neurological', risks.cardioNeuro),
      if (risks.reproductive.isNotEmpty)
        _categoryTable('Reproductive Health', risks.reproductive),
    ]);
  }

  Widget _headlineBanner(DiseaseRisk risk) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.warningAmber.withOpacity(0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.warningAmber.withOpacity(0.4)),
        ),
        child: Row(children: [
          const Icon(Icons.warning_amber_rounded,
              color: AppColors.warningAmber, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Elevated risk detected: ${risk.name} — ${risk.severity}',
              style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: AppColors.warningAmber),
            ),
          ),
        ]),
      );

  Widget _categoryTable(String title, List<DiseaseRisk> categoryRisks) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Text(title,
                style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              Expanded(
                  flex: 3,
                  child: Text('Health Condition',
                      style: AppTextStyles.smallText.copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark))),
              Expanded(
                  flex: 2,
                  child: Text('Risk Score',
                      style: AppTextStyles.smallText.copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark))),
              Expanded(
                  flex: 2,
                  child: Text('Severity',
                      textAlign: TextAlign.end,
                      style: AppTextStyles.smallText.copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark))),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Divider(height: 16, color: Color(0xFFF2F4F7)),
          ),
          ...categoryRisks.asMap().entries.map(
              (e) => _healthConditionRow(e.value, e.key == categoryRisks.length - 1)),
          const SizedBox(height: 8),
        ]),
      );

  Widget _healthConditionRow(DiseaseRisk risk, bool isLast) {
    final color = DiseaseRiskCalculator.getSeverityColor(risk.severity);
    final pct = (risk.score * 100).toStringAsFixed(1);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: risk.flag ? color.withOpacity(0.06) : null,
        border: isLast
            ? null
            : const Border(bottom: BorderSide(color: Color(0xFFF2F4F7))),
      ),
      child: Row(children: [
        Expanded(
          flex: 3,
          child: Row(children: [
            if (risk.flag) ...[
              Icon(Icons.play_arrow, size: 12, color: color),
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Text(risk.name,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          risk.flag ? FontWeight.w800 : FontWeight.w600,
                      color: risk.flag ? color : AppColors.textDark),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1),
            ),
          ]),
        ),
        Expanded(
          flex: 2,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$pct%',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textDark)),
                const SizedBox(height: 3),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: risk.score.clamp(0.0, 1.0),
                    minHeight: 4,
                    backgroundColor: AppColors.cardBorder,
                    valueColor: AlwaysStoppedAnimation<Color>(color),
                  ),
                ),
              ]),
        ),
        Expanded(
          flex: 2,
          child: Align(
            alignment: Alignment.centerRight,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: color.withOpacity(0.16),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(risk.severity,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: color),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1),
            ),
          ),
        ),
      ]),
    );
  }
}