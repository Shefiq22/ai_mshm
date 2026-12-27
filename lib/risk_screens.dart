import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';

// ─── Metabolic Hypogonadism Risk Score Screen ─────────────────────────────────
class RiskScoreScreen extends StatefulWidget {
  const RiskScoreScreen({super.key});
  @override
  State<RiskScoreScreen> createState() => _RiskScoreState();
}

class _RiskScoreState extends State<RiskScoreScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _gauge = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1200));

  bool _loading = true;
  String? _error;
  double _riskScore = 0.0;
  String _riskTier = 'Pending';
  int _dataCompletenessPct = 0;
  Set<String> _receivedDataSources = {};
  String? _userSex;
  Map<String, double> _perDiseaseScores = {};
  Map<String, dynamic>? _passiveSensing;
  List<FeatureDriver> _drivers = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _gauge.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
      _receivedDataSources = {};
    });
    try {
      var sex = (await SharedPreferences.getInstance()).getString('user_sex');
      if (sex == null || sex.isEmpty) {
        try {
          final me = await ApiService.getMe();
          if (ApiService.isSuccess(me)) {
            sex = ((me['data'] as Map<String, dynamic>?)?['gender']
                as String?);
            if (sex != null && sex.isNotEmpty) {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString('user_sex', sex);
            }
          }
        } catch (_) {}
      }
      _userSex = sex?.trim().toLowerCase();

      final results = await Future.wait([
        ApiService.getComprehensivePrediction(),
        ApiService.getPcosRiskScore(),
        ApiService.getPassiveSensingSummary(),
      ]);
      if (!mounted) return;

      final comp = results[0];
      final pcos = results[1];
      final passive = results[2];

      if (ApiService.isSuccess(passive)) {
        _passiveSensing = (passive['data'] as Map<String, dynamic>?) ?? {};
      }

      if (ApiService.isSuccess(comp)) {
        final data = (comp['data'] as Map<String, dynamic>?) ?? {};
        _receivedDataSources = _parseReceivedDataSources(data);
        double finalScore =
            (data['final_risk_score'] as num?)?.toDouble() ?? 0.0;
        final pcosSpecific =
            (data['pcos_specific_score'] as num?)?.toDouble() ?? 0.0;
        if (finalScore == 0.0 && pcosSpecific > 0.0) finalScore = pcosSpecific;
        _riskScore = finalScore;
        _riskTier = (data['risk_tier'] as String?) ?? 'Pending';
        _dataCompletenessPct =
            (data['data_completeness_pct'] as num?)?.toInt() ?? 0;

        final perDiseaseScores =
            (data['per_disease_scores'] as Map<String, dynamic>?) ?? {};
        _perDiseaseScores = perDiseaseScores.map((k, v) {
          if (v is num) return MapEntry(k, v.toDouble());
          if (v is Map) {
            final s = (v['unified_score'] as num?)?.toDouble() ??
                (v['score'] as num?)?.toDouble() ??
                0.0;
            return MapEntry(k, s);
          }
          return MapEntry(k, 0.0);
        });
        _drivers = _parseDrivers(data['shap_drivers']);
      } else if (ApiService.isSuccess(pcos)) {
        final pData = (pcos['data'] as Map<String, dynamic>?) ?? pcos;
        _receivedDataSources = _parseReceivedDataSources(pData);
        _riskScore = (pData['risk_score'] as num?)?.toDouble() ?? 0.0;
        _riskTier = (pData['risk_tier'] as String?) ?? 'Pending';
        _dataCompletenessPct =
            (pData['data_completeness_pct'] as num?)?.toInt() ?? 0;
        _drivers = _driversFromPcos(pData);
      } else {
        _error =
            'Score not yet available. Complete check-ins to generate your risk score.';
      }
      if (_riskScore > 0) _gauge.forward(from: 0);
    } catch (_) {
      if (mounted) _error = 'Could not load risk data. Pull to refresh.';
    }
    if (mounted) setState(() => _loading = false);
  }

  List<FeatureDriver> _parseDrivers(dynamic raw) {
    if (raw is! List || raw.isEmpty) return [];
    final list = raw
        .whereType<Map>()
        .map((e) => FeatureDriver.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    list.sort((a, b) => b.shapValue.abs().compareTo(a.shapValue.abs()));
    return list;
  }

  List<FeatureDriver> _driversFromPcos(Map<String, dynamic> data) {
    final shap = (data['shap_values'] as Map<String, dynamic>?) ??
        (data['feature_contributions'] as Map<String, dynamic>?) ??
        {};
    final list = shap.entries.map((e) {
      final v = (e.value is num) ? (e.value as num).toDouble() : 0.0;
      return FeatureDriver(
        featureKey: e.key,
        displayName: e.key,
        value: 0.0,
        unit: '',
        shapValue: v,
        direction: v >= 0 ? 'increases_risk' : 'decreases_risk',
        barPct: null,
        explanation: _defaultExplanation(e.key),
        vsLastWeek: null,
      );
    }).toList();
    list.sort((a, b) => b.shapValue.abs().compareTo(a.shapValue.abs()));
    return list;
  }

  String _defaultExplanation(String name) {
    const defaults = {
      'LH/FSH Ratio': 'Elevated LH relative to FSH suggests hormonal imbalance',
      'Fasting Insulin': 'Higher insulin levels indicate insulin resistance',
      'CycleWithPeakorNot':
          'Anovulatory cycles detected — no ovulation peak logged this cycle',
      'LengthofCycle':
          'Irregular cycle length increases anovulatory risk in the model',
      'Ovarian Volume': 'Enlarged ovaries with multiple follicles detected',
      'LengthofLutealPhase':
          'Luteal phase computed as cycle length minus estimated ovulation day',
      'BMI': 'Your BMI is within a healthy range, lowering risk',
      'TotalMensesScore':
          'Heavy or irregular bleeding pattern contributes to risk score',
    };
    return defaults[name] ??
        'This factor contributes to your overall risk score.';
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
        return AppColors.textMedium;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
              _userSex == 'male'
                  ? 'Metabolic Hypogonadism Risk Score'
                  : 'PMOS Risk Score',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('AI-powered assessment', style: AppTextStyles.smallText),
        ]),
        actions: [
          IconButton(
              icon: const Icon(Icons.show_chart, color: AppColors.primary),
              onPressed: () =>
                  Navigator.pushNamed(context, AppRoutes.riskTrend)),
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary))
          : RefreshIndicator(
              onRefresh: _loadData,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                child: Column(children: [
                  if (_error != null)
                    Container(
                      margin: const EdgeInsets.all(16),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                          color: AppColors.warningAmber.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                              color: AppColors.warningAmber.withOpacity(0.3))),
                      child: Row(children: [
                        const Icon(Icons.info_outline,
                            size: 16, color: AppColors.warningAmber),
                        const SizedBox(width: 8),
                        Expanded(
                            child:
                                Text(_error!, style: AppTextStyles.smallText)),
                      ]),
                    ),
                  _buildDataSourcesCard(),
                  const SizedBox(height: 16),
                  _buildGaugeCard(),
                  const SizedBox(height: 16),
                  _buildDownstreamDiseasesCard(),
                  const SizedBox(height: 16),
                  _buildScoreCalculationCard(),
                  const SizedBox(height: 20),
                ]),
              ),
            ),
    );
  }

  // ── Data Sources ──────────────────────────────────────────────────────────
  Set<String> _parseReceivedDataSources(Map<String, dynamic> data) {
    final received = <String>{};
    final layers = data['data_layers_used'];
    if (layers is List) received.addAll(layers.whereType<String>());
    final sources = data['data_sources'];
    if (sources is List) {
      for (final source in sources.whereType<Map>()) {
        final layer = source['layer'];
        if (layer is! String) continue;
        if (source['active'] == true) {
          received.add(layer);
        } else if (source['active'] == false) {
          received.remove(layer);
        }
      }
    }
    return received;
  }

  static const List<(String, String, String)> _dataSources = [
    ('symptom', '📝', 'Symptom Check-ins'),
    ('menstrual', '🩸', 'Menstrual Tracking'),
    ('rppg', '❤️', 'rPPG / HRV'),
    ('rppg_v8', '📷', 'rPPG V8'),
    ('mood', '😊', 'Mood Tracking'),
    ('lab', '🧪', 'Lab Uploads'),
  ];

  Widget _buildDataSourcesCard() {
    final complete = _dataCompletenessPct >= 100;
    final statusColor = complete ? AppColors.riskLow : AppColors.warningAmber;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.storage_outlined,
              color: AppColors.primary, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Data Sources',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
                color: statusColor.withOpacity(0.12),
                borderRadius: BorderRadius.circular(20)),
            child: Text(
                complete ? '100% complete' : '$_dataCompletenessPct% complete',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: statusColor)),
          ),
        ]),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (_dataCompletenessPct / 100).clamp(0.0, 1.0),
            minHeight: 6,
            backgroundColor: AppColors.progressBg,
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
        const SizedBox(height: 12),
        for (final s in _dataSources.where((source) =>
            source.$1 != 'menstrual' || _userSex == 'female')) ...[
          Row(children: [
            Text(s.$2, style: const TextStyle(fontSize: 16)),
            const SizedBox(width: 10),
            Expanded(
                child: Text(s.$3,
                    style: AppTextStyles.cardTitle.copyWith(fontSize: 13.5))),
            Semantics(
              label: _receivedDataSources.contains(s.$1)
                  ? '${s.$3}: data received'
                  : '${s.$3}: data not available in this assessment',
              child: Icon(
                _receivedDataSources.contains(s.$1)
                    ? Icons.check_circle
                    : Icons.circle_outlined,
                size: 18,
                color: _receivedDataSources.contains(s.$1)
                    ? AppColors.riskLow
                    : AppColors.textLight,
              ),
            ),
          ]),
          const SizedBox(height: 8),
        ],
      ]),
    );
  }

  // ── Risk gauge ────────────────────────────────────────────────────────────
  Widget _buildGaugeCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 20),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: AnimatedBuilder(
          animation: _gauge,
          builder: (_, __) {
            final displayScore = _riskScore.clamp(0.0, 1.0);
            final v = displayScore *
                CurvedAnimation(parent: _gauge, curve: Curves.easeOutCubic)
                    .value;
            final tc = _tierColor(_riskTier);
            return Column(children: [
              SizedBox(
                  width: 220,
                  height: 120,
                  child:
                      CustomPaint(painter: _MultiColorGaugePainter(value: v))),
              const SizedBox(height: 12),
              Text('${v.toStringAsFixed(2)} / 1.00',
                  style: TextStyle(
                      fontSize: 36,
                      fontWeight: FontWeight.w800,
                      color: AppColors.textDark)),
              const SizedBox(height: 8),
              Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                      color: tc.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.shield_outlined, size: 13, color: tc),
                    const SizedBox(width: 4),
                    Text(_tierLabel,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: tc)),
                  ])),
              const SizedBox(height: 6),
              Text('Consult healthcare provider',
                  style: AppTextStyles.smallText),
            ]);
          }),
    );
  }

  String get _tierLabel {
    final t = _riskTier.toLowerCase();
    if (t == 'pending') return 'Pending';
    return '${t[0].toUpperCase()}${t.substring(1)} Risk';
  }

  // ── Downstream healthConditions ───────────────────────────────────────────────────
  static const List<String> _wellnessOrder = [
    'Mood_Score',
    'Focus_Memory',
    'Sleep_Quality',
    'Mental_Wellness',
  ];

  static const Set<String> _wellnessDomains = {
    'Mood_Score',
    'Focus_Memory',
    'Sleep_Quality',
    'Mental_Wellness',
  };

  static const Map<String, String> _healthConditionDisplayNames = {
    'ChronicStress': 'Chronic Stress',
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
  };

  Map<String, List<MapEntry<String, double>>> _healthConditionCategories() {
    List<MapEntry<String, double>> pick(List<String> keys) => keys
        .where((k) => _perDiseaseScores.containsKey(k))
        .map((k) => MapEntry(k, _perDiseaseScores[k]!))
        .toList();

    List<MapEntry<String, double>> wellness() {
      final regression =
          (_passiveSensing?['regression'] as Map<String, dynamic>?) ?? {};
      final out = <MapEntry<String, double>>[];
      for (final k in _wellnessOrder) {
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
      'MENTAL HEALTH': _userSex == 'male'
          ? [
              ...wellness(),
              ...pick(['ChronicStress'])
            ]
          : [
              ...wellness(),
              ...pick(['ChronicStress', 'PMDD'])
            ],
      'METABOLIC HEALTH': pick(['T2D', 'Metabolic']),
      'CARDIOVASCULAR & NEUROLOGICAL HEALTH':
          pick(['CVD', 'Stroke', 'HeartFailure']),
      'REPRODUCTIVE HEALTH': _userSex == 'male'
          ? <MapEntry<String, double>>[]
          : pick(['Infertility', 'Endometrial', 'Dysmenorrhea']),
    };
  }

  String _severityFor(String key, double score) {
    if (_wellnessDomains.contains(key)) {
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

  Color _severityColor(String key, String severity) {
    if (_wellnessDomains.contains(key)) {
      switch (severity) {
        case 'Excellent':
          return AppColors.riskLow;
        case 'Good':
          return const Color(0xFF3A7BD5);
        case 'Fair':
          return AppColors.warningAmber;
        case 'Low':
          return const Color(0xFFE85A2A);
        default:
          return AppColors.riskCritical;
      }
    }
    switch (severity) {
      case 'Minimal':
        return AppColors.riskLow;
      case 'Mild':
        return const Color(0xFF3A7BD5);
      case 'Moderate':
        return AppColors.warningAmber;
      case 'Severe':
        return AppColors.riskHigh;
      default:
        return AppColors.riskCritical;
    }
  }

  Widget _buildDownstreamDiseasesCard() {
    final categories = _healthConditionCategories();
    final anyData = categories.values.any((l) => l.isNotEmpty);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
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
              _healthConditionCardGrid(cat.value),
              const SizedBox(height: 16),
            ],
          ],
      ]),
    );
  }

  Widget _healthConditionCardGrid(List<MapEntry<String, double>> entries) {
    final rows = <Widget>[];
    for (int i = 0; i < entries.length; i += 2) {
      final chunk = entries.sublist(i, math.min(i + 2, entries.length));
      rows.add(IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (int j = 0; j < chunk.length; j++) ...[
            Expanded(child: _healthConditionTile(chunk[j])),
            if (j < chunk.length - 1) const SizedBox(width: 8),
          ],
          for (int k = chunk.length; k < 2; k++) ...[
            const SizedBox(width: 8),
            const Expanded(child: SizedBox()),
          ],
        ]),
      ));
      if (i + 2 < entries.length) rows.add(const SizedBox(height: 8));
    }
    return Column(children: rows);
  }

  Widget _healthConditionTile(MapEntry<String, double> e) {
    final key = e.key;
    final score = e.value;
    final wellness = _wellnessDomains.contains(key);
    final severity = _severityFor(key, score);
    final color = _severityColor(key, severity);
    final pct = (score * 100).round().clamp(0, 100);
    final label = _healthConditionDisplayNames[key] ?? key;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
          color: color.withOpacity(0.07),
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: color, width: 3))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
        const SizedBox(height: 6),
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
                color: color.withOpacity(0.18),
                borderRadius: BorderRadius.circular(20)),
            child: Text(severity,
                style: TextStyle(
                    fontSize: 9, fontWeight: FontWeight.w800, color: color)),
          ),
          const SizedBox(width: 6),
          Text('$pct%',
              style: TextStyle(
                  fontSize: 12, fontWeight: FontWeight.w800, color: color)),
          const Spacer(),
          if (wellness)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(20)),
              child: const Text('Health Index',
                  style: TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.w800,
                      color: AppColors.primary)),
            ),
        ]),
      ]),
    );
  }

  // ── How was this score calculated? ────────────────────────────────────────
  List<_Explanation> get _explanations {
    if (_drivers.isEmpty) return [];
    return _drivers
        .map((f) => _Explanation(
            f.displayName,
            f.explanation.isEmpty
                ? _defaultExplanation(f.featureKey)
                : f.explanation))
        .toList();
  }

  Widget _driverRow(FeatureDriver f) {
    final color = f.increasesRisk ? AppColors.riskHigh : AppColors.riskLow;
    final barFraction =
        ((f.barPct ?? (f.shapValue.abs() * 500)).clamp(0.0, 100.0)) / 100.0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(
              child: Text(f.displayName,
                  style: AppTextStyles.cardTitle.copyWith(fontSize: 14))),
          Text('${f.increasesRisk ? '+' : ''}${f.shapValue.toStringAsFixed(2)}',
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w700, color: color)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
              value: barFraction,
              minHeight: 6,
              backgroundColor: AppColors.progressBg,
              valueColor: AlwaysStoppedAnimation<Color>(color)),
        ),
        if (f.explanation.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(f.explanation, style: AppTextStyles.cardSubtitle),
        ],
      ]),
    );
  }

  Widget _buildScoreCalculationCard() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('How was this score calculated?',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: AppColors.textDark)),
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('CONTRIBUTING FACTORS',
              style: AppTextStyles.smallText.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: AppColors.textMedium)),
          GestureDetector(
              onTap: () => Navigator.pushNamed(context, AppRoutes.shapDetail),
              child: Row(children: [
                Text('Details',
                    style: AppTextStyles.linkText.copyWith(fontSize: 13)),
                const Icon(Icons.chevron_right,
                    size: 16, color: AppColors.primary),
              ])),
        ]),
        const SizedBox(height: 12),
        if (_drivers.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(10)),
            child: Text('Contributing factor details not yet available.',
                style: AppTextStyles.smallText, textAlign: TextAlign.center),
          )
        else
          Container(
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child:
                Column(children: _drivers.map((f) => _driverRow(f)).toList()),
          ),
        const SizedBox(height: 20),
        Align(
            alignment: Alignment.centerLeft,
            child: Text('WHAT THIS MEANS',
                style: AppTextStyles.smallText.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: AppColors.textMedium))),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder)),
          child: Column(
              children: _explanations.asMap().entries.map((e) {
            return Column(children: [
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                child: Row(children: [
                  Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                          color: AppColors.riskHigh.withOpacity(0.1),
                          shape: BoxShape.circle),
                      child: Center(
                          child: Text('${e.key + 1}',
                              style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.riskHigh)))),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(e.value.name,
                            style:
                                AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                        const SizedBox(height: 2),
                        Text(e.value.body, style: AppTextStyles.cardSubtitle),
                      ])),
                ]),
              ),
              if (e.key < _explanations.length - 1)
                const Divider(height: 1, indent: 14, endIndent: 14),
            ]);
          }).toList()),
        ),
        const SizedBox(height: 16),
        Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(10)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline, size: 14, color: AppColors.textMedium),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      'This is your ${_userSex == 'male' ? 'Metabolic Hypogonadism' : 'PMOS'} Risk Score that shows the overall healthConditions. Always consult your healthcare provider for treatment decisions.',
                      style: AppTextStyles.smallText)),
            ])),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(
              child: OutlinedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, AppRoutes.riskTrend),
                  style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      side: const BorderSide(color: AppColors.primary),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child:
                      const Text('View Trend', style: AppTextStyles.linkText))),
          const SizedBox(width: 10),
          Expanded(
              child: ElevatedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, AppRoutes.shapDetail),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: const Text('Full Breakdown',
                      style: AppTextStyles.buttonText))),
        ]),
        if (const {'moderate', 'high', 'critical'}
            .contains(_riskTier.toLowerCase())) ...[
          const SizedBox(height: 12),
          SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                  onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => ClinicalReferralScreen(
                              riskScore: _riskScore,
                              riskTier: _riskTier))),
                  icon: const Icon(Icons.medical_services_outlined,
                      size: 18, color: AppColors.primary),
                  label: const Text('Refer to a Specialist',
                      style: AppTextStyles.linkText),
                  style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      side: const BorderSide(color: AppColors.primary),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))))),
        ],
        const SizedBox(height: 24),
      ]),
    );
  }
}

// ─── Risk Trend Screen ────────────────────────────────────────────────────────
class RiskTrendScreen extends StatefulWidget {
  const RiskTrendScreen({super.key});
  @override
  State<RiskTrendScreen> createState() => _RiskTrendState();
}

class _RiskTrendState extends State<RiskTrendScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _chartAnim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));

  bool _loading = true;
  String? _error;
  List<_WeekEntry> _weeklyData = [];

  @override
  void initState() {
    super.initState();
    _loadTrend();
  }

  @override
  void dispose() {
    _chartAnim.dispose();
    super.dispose();
  }

  Future<void> _loadTrend() async {
    setState(() {
      _loading = true;
    });

    // Fire-and-forget background mood triggers — never block the screen,
    // never let a failure here affect the trend load.
    unawaited(Future.wait([
      ApiService.predictMentalHealth(),
      ApiService.predictMetabolic(),
      ApiService.predictCardioNeuro(),
      ApiService.predictReproductive(),
    ]).catchError((_) => <Map<String, dynamic>>[]));

    try {
      final historyResult =
          await ApiService.getComprehensiveHistory(page: 1, pageSize: 100);
      if (!mounted) return;

      if ((historyResult['_statusCode'] as int?) == 401) {
        await ApiService.clearTokens();
        if (mounted) {
          Navigator.pushNamedAndRemoveUntil(
              context, AppRoutes.login, (r) => false);
        }
        return;
      }

      List rawEntries = [];
      bool historyHasMore = false;
      if (ApiService.isSuccess(historyResult)) {
        final data = historyResult['data'];
        if (data is List) {
          rawEntries = data;
          historyHasMore = data.length >= 100;
        } else if (data is Map) {
          rawEntries = (data['results'] as List?) ?? [];
          historyHasMore = data['next'] != null;
        }
      }

      final parsed = <_WeekEntry>[];
      for (final e in rawEntries) {
        if (e is! Map) continue;
        final item = Map<String, dynamic>.from(e);
        final score = (item['final_risk_score'] as num?)?.toDouble() ?? 0.0;
        final dateStr = item['computed_at'] as String?;
        final d = dateStr != null ? DateTime.tryParse(dateStr) : null;
        parsed.add(_WeekEntry('',
            d != null ? _fmtShortDate(d) : (dateStr ?? '—'), score, null, d));
      }

      // Sort ascending by computed_at — oldest → newest.
      parsed.sort((a, b) {
        if (a.rawDate == null || b.rawDate == null) return 0;
        return a.rawDate!.compareTo(b.rawDate!);
      });

      // Wn = latest. delta = null on the first (oldest) record → "Baseline".
      final withDeltas = <_WeekEntry>[];
      for (int i = 0; i < parsed.length; i++) {
        final delta = i > 0 ? parsed[i].score - parsed[i - 1].score : null;
        withDeltas.add(_WeekEntry('W${i + 1}', parsed[i].date, parsed[i].score,
            delta, parsed[i].rawDate));
      }

      if (withDeltas.isNotEmpty) {
        setState(() {
          _weeklyData = withDeltas;
          _error = null;
        });
        _chartAnim.forward(from: 0);
      } else {
        setState(() {
          _weeklyData = [];
          _error = 'Not enough data yet.';
        });
      }
    } catch (e) {
      debugPrint('>>> RiskTrend _loadTrend error: $e');
      if (mounted) setState(() => _error = 'Could not load trend data.');
    }
    if (mounted) setState(() => _loading = false);
  }

  String _fmtShortDate(DateTime d) {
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
    return '${months[d.month - 1]} ${d.day}';
  }

  static const _kTeal = Color(0xFF00897B);
  static const _kRed = Color(0xFFE74C3C);
  static Color get _kGray => AppColors.textHint;

  ({String text, Color color, IconData? icon}) _fmtDelta(double? d) {
    if (d == null) return (text: '—', color: _kGray, icon: null);
    if (d.abs() < 0.005) return (text: '+0.00', color: _kGray, icon: null);
    if (d > 0)
      return (
        text: '+${d.toStringAsFixed(2)}',
        color: _kRed,
        icon: Icons.north_east
      );
    return (text: d.toStringAsFixed(2), color: _kTeal, icon: Icons.south_east);
  }

  @override
  Widget build(BuildContext context) {
    final vsLastWeek = _weeklyData.length >= 2 ? _weeklyData.last.delta : null;
    final eightWkDelta = _weeklyData.length >= 2
        ? _weeklyData.last.score - _weeklyData.first.score
        : null;
    final cur = _fmtDelta(vsLastWeek);
    final wk8 = _fmtDelta(eightWkDelta);
    return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surfaceWhite,
          elevation: 0,
          leading: IconButton(
              icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
              onPressed: () => Navigator.pop(context)),
          titleSpacing: 0,
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Risk Trend',
                style: AppTextStyles.cardTitle
                    .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
            Text('8-week history', style: AppTextStyles.smallText),
          ]),
        ),
        body: _loading
            ? const Center(
                child: CircularProgressIndicator(color: AppColors.primary))
            : RefreshIndicator(
                onRefresh: _loadTrend,
                child: SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  child: Column(children: [
                    if (_error != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                            color: AppColors.warningAmber.withOpacity(0.08),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color:
                                    AppColors.warningAmber.withOpacity(0.3))),
                        child: Row(children: [
                          const Icon(Icons.info_outline,
                              size: 14, color: AppColors.warningAmber),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(_error!,
                                  style: AppTextStyles.smallText)),
                        ]),
                      ),
                    if (_weeklyData.isNotEmpty) ...[
                      Row(children: [
                        Expanded(
                            child: _TrendStatBox(
                                label: 'Current',
                                value:
                                    _weeklyData.last.score.toStringAsFixed(2),
                                valueColor: AppColors.textDark)),
                        const SizedBox(width: 10),
                        Expanded(
                            child: _TrendStatBox(
                                label: 'vs Last Week',
                                value: cur.text,
                                valueColor: cur.color,
                                isUp: cur.icon == Icons.north_east)),
                        const SizedBox(width: 10),
                        Expanded(
                            child: _TrendStatBox(
                                label: '8-wk Δ',
                                value: wk8.text,
                                valueColor: wk8.color,
                                isUp: wk8.icon == Icons.north_east)),
                      ]),
                      const SizedBox(height: 14),
                      Container(
                        height: 230,
                        decoration: BoxDecoration(
                            color: AppColors.surfaceWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder)),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                          child: AnimatedBuilder(
                            animation: _chartAnim,
                            builder: (_, __) => CustomPaint(
                              painter: _TrendLinePainter(
                                progress: CurvedAnimation(
                                        parent: _chartAnim,
                                        curve: Curves.easeOutCubic)
                                    .value,
                                scores:
                                    _weeklyData.map((w) => w.score).toList(),
                                dates: _weeklyData.map((w) => w.date).toList(),
                              ),
                              size: Size.infinite,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Align(
                          alignment: Alignment.centerLeft,
                          child: Text('WEEKLY CHANGES',
                              style: AppTextStyles.smallText.copyWith(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                  color: AppColors.textMedium))),
                      const SizedBox(height: 10),
                      ..._weeklyData.reversed.map((w) => Container(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 13),
                            decoration: BoxDecoration(
                                color: AppColors.surfaceWhite,
                                borderRadius: BorderRadius.circular(12),
                                border:
                                    Border.all(color: AppColors.cardBorder)),
                            child: Row(children: [
                              Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                      color: const Color(0xFFE8F5F2),
                                      borderRadius: BorderRadius.circular(10)),
                                  child: Center(
                                      child: Text(w.week,
                                          style: AppTextStyles.smallText
                                              .copyWith(
                                                  fontWeight: FontWeight.w700,
                                                  color: AppColors.primary,
                                                  fontSize: 12)))),
                              const SizedBox(width: 12),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Text(w.date,
                                        style: AppTextStyles.cardTitle
                                            .copyWith(fontSize: 14)),
                                    Text('Score: ${w.score.toStringAsFixed(2)}',
                                        style: AppTextStyles.cardSubtitle),
                                  ])),
                              Row(children: [
                                if (w.delta == null)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                        color: _kGray.withOpacity(0.15),
                                        borderRadius:
                                            BorderRadius.circular(20)),
                                    child: Text('Baseline',
                                        style: AppTextStyles.smallText.copyWith(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w700,
                                            color: _kGray)),
                                  )
                                else ...[
                                  Icon(
                                      w.delta! >= 0
                                          ? Icons.north_east
                                          : Icons.south_east,
                                      size: 13,
                                      color: w.delta! >= 0
                                          ? AppColors.riskHigh
                                          : AppColors.riskLow),
                                  const SizedBox(width: 3),
                                  Text(
                                      '${w.delta! >= 0 ? '+' : ''}${w.delta!.toStringAsFixed(2)}',
                                      style: AppTextStyles.cardTitle.copyWith(
                                          fontSize: 14,
                                          color: w.delta! >= 0
                                              ? AppColors.riskHigh
                                              : AppColors.riskLow)),
                                ],
                              ]),
                            ]),
                          )),
                      const SizedBox(height: 8),
                    ],
                  ]),
                ),
              ));
  }
}

// ─── SHAP Score Breakdown Screen ──────────────────────────────────────────────
// Implements the fetch order from §4 of the Score Breakdown spec:
//   1. stored prediction id -> GET /predictions/{id}/features/
//   2. if that's empty/404 -> GET /predictions/comprehensive/ -> save its id
//      -> either use its shap_drivers directly, or re-fetch features/{id}
//   3. still nothing -> empty state (§6.5)
class ShapDetailScreen extends StatefulWidget {
  const ShapDetailScreen({super.key});
  @override
  State<ShapDetailScreen> createState() => _ShapDetailState();
}

class _ShapDetailState extends State<ShapDetailScreen>
    with SingleTickerProviderStateMixin {
  static const _kStoredPredictionId = 'latest_prediction_id';

  late final AnimationController _bars = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));

  bool _loading = true;
  String? _error;
  List<FeatureDriver> _drivers = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _bars.dispose();
    super.dispose();
  }

  List<FeatureDriver>? _parseFeatures(dynamic raw) {
    if (raw is! List || raw.isEmpty) return null;
    return raw
        .whereType<Map>()
        .map((e) => FeatureDriver.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    List<FeatureDriver>? drivers;

    try {
      final prefs = await SharedPreferences.getInstance();
      final storedId = prefs.getString(_kStoredPredictionId);

      // Step 2: try the stored prediction id first.
      if (storedId != null) {
        try {
          final res = await ApiService.getPredictionFeatures(storedId);
          if (ApiService.isSuccess(res)) {
            final data = (res['data'] as Map<String, dynamic>?) ?? {};
            drivers = _parseFeatures(data['features']);
          }
          // 404 or empty features -> fall through to step 3 below.
        } catch (e) {
          debugPrint('>>> ShapDetail features/$storedId error: $e');
        }
      }

      // Step 3: fall back to the latest comprehensive prediction.
      if (drivers == null) {
        try {
          final compRes = await ApiService.getComprehensivePrediction();
          if (ApiService.isSuccess(compRes)) {
            final data = (compRes['data'] as Map<String, dynamic>?) ?? {};
            final id = data['id'] as String?;
            if (id != null) await prefs.setString(_kStoredPredictionId, id);

            // Prefer shap_drivers straight off the comprehensive payload
            // if present, to save a round trip.
            drivers = _parseFeatures(data['shap_drivers']);

            if (drivers == null && id != null) {
              final featRes = await ApiService.getPredictionFeatures(id);
              if (ApiService.isSuccess(featRes)) {
                final fData = (featRes['data'] as Map<String, dynamic>?) ?? {};
                drivers = _parseFeatures(fData['features']);
              }
            }
          }
        } catch (e) {
          debugPrint('>>> ShapDetail comprehensive fallback error: $e');
        }
      }

      if (drivers != null && drivers.isNotEmpty) {
        // §6.1 — sort by descending |shap_value|.
        drivers.sort((a, b) => b.shapValue.abs().compareTo(a.shapValue.abs()));
        _drivers = drivers;
        _bars.forward(from: 0);
      } else {
        _drivers = [];
      }
    } catch (e) {
      debugPrint('>>> ShapDetail _loadData error: $e');
      _error = 'Could not load breakdown data.';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Score Breakdown',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('SHAP feature contributions', style: AppTextStyles.smallText),
        ]),
      ),
      body: _loading
          ? _buildLoadingSkeleton()
          : _drivers.isEmpty
              ? _buildEmptyState()
              : RefreshIndicator(
                  onRefresh: _loadData,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    child: AnimatedBuilder(
                      animation: _bars,
                      builder: (_, __) {
                        final p = CurvedAnimation(
                                parent: _bars, curve: Curves.easeOutCubic)
                            .value;
                        return Column(children: [
                          if (_error != null)
                            Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                  color:
                                      AppColors.warningAmber.withOpacity(0.08),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: AppColors.warningAmber
                                          .withOpacity(0.3))),
                              child: Row(children: [
                                const Icon(Icons.info_outline,
                                    size: 14, color: AppColors.warningAmber),
                                const SizedBox(width: 8),
                                Expanded(
                                    child: Text(_error!,
                                        style: AppTextStyles.smallText)),
                              ]),
                            ),
                          _buildLegend(),
                          const SizedBox(height: 14),
                          ..._drivers.map((f) => _driverCard(f, p)),
                          Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 10),
                              decoration: BoxDecoration(
                                  color: AppColors.surfaceLight,
                                  borderRadius: BorderRadius.circular(10)),
                              child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.info_outline,
                                        size: 14, color: AppColors.textMedium),
                                    SizedBox(width: 8),
                                    Expanded(
                                        child: Text(
                                            'SHAP values show how each feature pushes the score up or down from a baseline. Larger bars = stronger contribution. Week-over-week changes highlight what shifted since your last assessment.',
                                            style: AppTextStyles.smallText)),
                                  ])),
                          const SizedBox(height: 16),
                        ]);
                      },
                    ),
                  ),
                ),
    );
  }

  // §6.2 legend: ↗ increases risk (red), ↘ decreases risk (teal).
  Widget _buildLegend() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.cardBorder)),
        child: Row(children: [
          const Icon(Icons.north_east, size: 14, color: Color(0xFFE74C3C)),
          const SizedBox(width: 4),
          const Text('Increases risk',
              style: TextStyle(
                  fontSize: 12,
                  color: Color(0xFFE74C3C),
                  fontWeight: FontWeight.w600)),
          const SizedBox(width: 16),
          const Icon(Icons.south_east, size: 14, color: Color(0xFF00897B)),
          const SizedBox(width: 4),
          const Text('Decreases risk',
              style: TextStyle(
                  fontSize: 12,
                  color: Color(0xFF00897B),
                  fontWeight: FontWeight.w600)),
        ]),
      );

  // §6.2 per-driver card.
  Widget _driverCard(FeatureDriver f, double progress) {
    const increaseColor = Color(0xFFE74C3C);
    const decreaseColor = Color(0xFF00897B);
    final color = f.increasesRisk ? increaseColor : decreaseColor;

    // Bar width: server-provided bar_pct if present, else
    // min(|shap_value| * 500, 100)% per §6.2.
    final barFraction =
        ((f.barPct ?? (f.shapValue.abs() * 500)).clamp(0.0, 100.0)) / 100.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                  color: color.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8)),
              child: Icon(f.increasesRisk ? Icons.north_east : Icons.south_east,
                  size: 15, color: color)),
          const SizedBox(width: 10),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(f.displayName,
                    style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                const SizedBox(height: 2),
                Text(formatDriverValue(f), style: AppTextStyles.cardSubtitle),
              ])),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(
                '${f.increasesRisk ? '+' : ''}${f.shapValue.toStringAsFixed(2)}',
                style: TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w700, color: color)),
            const SizedBox(height: 2),
            _vsLastWeekText(f.vsLastWeek),
          ]),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
              value: barFraction * progress,
              minHeight: 6,
              backgroundColor: AppColors.progressBg,
              valueColor: AlwaysStoppedAnimation<Color>(color)),
        ),
        if (f.explanation.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(f.explanation, style: AppTextStyles.cardSubtitle),
        ],
      ]),
    );
  }

  // §6.4 week-over-week delta text.
  Widget _vsLastWeekText(VsLastWeek? vs) {
    if (vs == null) {
      return Text('—',
          style: TextStyle(fontSize: 10, color: AppColors.textLight));
    }
    if (vs.direction == 'stable') {
      return Text('No change',
          style: TextStyle(fontSize: 10, color: AppColors.textLight));
    }
    final color = vs.direction == 'up'
        ? const Color(0xFFE74C3C)
        : const Color(0xFF00897B);
    final icon = vs.direction == 'up' ? Icons.north_east : Icons.south_east;
    final label = vs.label.isNotEmpty
        ? vs.label
        : '${vs.delta >= 0 ? '+' : ''}${vs.delta.toStringAsFixed(2)} vs last wk';
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 10, color: color),
      const SizedBox(width: 2),
      Text(label, style: TextStyle(fontSize: 10, color: color)),
    ]);
  }

  // §6.5 loading skeleton — 4 placeholder cards.
  Widget _buildLoadingSkeleton() => ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: 4,
        itemBuilder: (_, __) => Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                      color: AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(8))),
              const SizedBox(width: 10),
              Expanded(
                child: Container(height: 14, color: AppColors.surfaceLight),
              ),
            ]),
            const SizedBox(height: 12),
            Container(height: 6, color: AppColors.surfaceLight),
          ]),
        ),
      );

  // §6.5 empty state.
  Widget _buildEmptyState() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('📋', style: TextStyle(fontSize: 48)),
            const SizedBox(height: 16),
            Text('No Feature Breakdown Yet',
                style: AppTextStyles.cardTitle.copyWith(fontSize: 17),
                textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              'Run a new assessment to generate a fresh breakdown of what\'s '
              'driving your risk score.',
              style: AppTextStyles.cardSubtitle,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12))),
                child: const Text('Back to Results',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
          ]),
        ),
      );
}

// ─── TriageNoLabsScreen ───────────────────────────────────────────────────────
class TriageNoLabsScreen extends StatelessWidget {
  const TriageNoLabsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Symptom-Based Assessment',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('Fallback mode', style: AppTextStyles.smallText),
        ]),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: AppColors.warningAmber.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: AppColors.warningAmber.withOpacity(0.4))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.warning_amber_rounded,
                  color: AppColors.warningAmber, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Text('Fallback Mode — Symptom Data Only',
                        style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                    const SizedBox(height: 4),
                    Text(
                        'Clinical lab results are not yet available. Add lab results to improve accuracy.',
                        style: AppTextStyles.cardSubtitle),
                  ])),
            ]),
          ),
          const SizedBox(height: 20),
          SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                  onPressed: () =>
                      Navigator.pushNamed(context, AppRoutes.labUpload),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: const Text('Upload Lab Results',
                      style: TextStyle(
                          color: Colors.white, fontWeight: FontWeight.w600)))),
        ]),
      ),
    );
  }
}

// ─── Clinical Referral Screen ─────────────────────────────────────────────────
class ClinicalReferralScreen extends StatelessWidget {
  final double riskScore;
  final String riskTier;
  const ClinicalReferralScreen(
      {super.key, required this.riskScore, required this.riskTier});
  @override
  Widget build(BuildContext context) =>
      _ReferralMainScreen(riskScore: riskScore, riskTier: riskTier);
}

class _ReferralMainScreen extends StatefulWidget {
  final double riskScore;
  final String riskTier;
  const _ReferralMainScreen({required this.riskScore, required this.riskTier});
  @override
  State<_ReferralMainScreen> createState() => _ReferralMainScreenState();
}

class _ReferralMainScreenState extends State<_ReferralMainScreen> {
  Map<String, dynamic> _labs = {};
  String? _labsDate;
  Map<String, dynamic>? _agg;
  String? _userSex;
  String _patientName = '';
  String _patientId = '';
  int? _patientAge;
  String _state = '';
  String _lga = '';
  List<Map<String, dynamic>> _centers = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final results = await Future.wait([
        ApiService.getLabResults(),
        ApiService.getMenstrualHistory(),
        ApiService.getMe(),
        ApiService.getOnboardingProfile(),
      ]);
      if (!mounted) return;

      Map<String, dynamic> labs = {};
      String? labsDate;
      final labsRes = results[0];
      if (ApiService.isSuccess(labsRes)) {
        final d = labsRes['data'];
        if (d is List && d.isNotEmpty && d.first is Map) {
          final first = Map<String, dynamic>.from(d.first as Map);
          final vals = first['values'];
          if (vals is Map) {
            labs = vals.map((k, v) =>
                MapEntry(k.toString(), (v as num?)?.toDouble()));
          }
          labsDate = first['result_date']?.toString();
        }
      }

      Map<String, dynamic>? agg;
      final menRes = results[1];
      if (ApiService.isSuccess(menRes)) {
        final d = menRes['data'];
        if (d is Map && d['aggregates'] is Map) {
          agg = Map<String, dynamic>.from(d['aggregates'] as Map);
        }
      }

      String name = '', patientId = '', state = '', lga = '';
      String? sex;
      int? age;
      final meRes = results[2];
      if (ApiService.isSuccess(meRes)) {
        final d =
            (meRes['data'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        name = (d['full_name'] as String?) ?? '';
        patientId = (d['unique_id'] as String?) ?? '';
        state = (d['state_name'] as String?) ?? '';
        lga = (d['lga_name'] as String?) ?? '';
        sex = d['gender'] as String?;
      }
      final profRes = results[3];
      if (ApiService.isSuccess(profRes)) {
        final d =
            (profRes['data'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        if (name.isEmpty) name = (d['full_name'] as String?) ?? '';
        age = (d['age'] as num?)?.toInt();
        sex ??= d['gender'] as String?;
        if (state.isEmpty) state = (d['state'] as String?) ?? '';
        if (lga.isEmpty) lga = (d['lga'] as String?) ?? '';
      }

      setState(() {
        _labs = labs;
        _labsDate = labsDate;
        _agg = agg;
        _userSex = sex;
        _patientName = name;
        _patientId = patientId;
        _patientAge = age;
        _state = state;
        _lga = lga;
        _loading = false;
      });

      if (state.isNotEmpty) unawaited(_loadCenters(state));
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadCenters(String state) async {
    try {
      final res = await ApiService.getPhcList(state: state, lga: _lga);
      if (!mounted || !ApiService.isSuccess(res)) return;
      final d = res['data'];
      if (d is! List) return;
      setState(() {
        _centers = d
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .take(3)
            .toList();
      });
    } catch (_) {}
  }

  // ── Derived lab values ──────────────────────────────────────────────────
  double? _lab(String key) => _labs[key];

  double? get _lhFshRatio {
    final lh = _lab('lh'), fsh = _lab('fsh');
    if (lh == null || fsh == null || fsh == 0) return null;
    return lh / fsh;
  }

  double? get _homaIr {
    final g = _lab('glucose'), i = _lab('fasting_insulin');
    if (g == null || i == null) return null;
    return (g * i) / 405;
  }

  String _fmt(double? v, String unit, [int digits = 1]) =>
      v == null ? '—' : '${v.toStringAsFixed(digits)} $unit';

  /// (badge, color) for a value against an app reference range.
  (String, Color) _rangeBadge(double? v, double low, double high,
      {double? veryHigh}) {
    if (v == null) return ('—', AppColors.textMedium);
    if (v < low) return ('low', AppColors.riskHigh);
    if (veryHigh != null && v > veryHigh) return ('very high', AppColors.riskCritical);
    if (v > high) return ('high', AppColors.riskHigh);
    return ('in range', AppColors.riskLow);
  }

  /// Clinical-finding cells built only from data the patient actually has.
  List<(String, String, String, Color)> get _findingCells {
    final out = <(String, String, String, Color)>[];

    final lhFsh = _lhFshRatio;
    if (lhFsh != null) {
      out.add((
        'LH/FSH Ratio',
        lhFsh.toStringAsFixed(2),
        lhFsh > 2 ? 'elevated' : 'normal',
        lhFsh > 2 ? AppColors.riskHigh : AppColors.riskLow,
      ));
    }
    final ft = _lab('testosterone');
    if (ft != null) {
      final b = _rangeBadge(ft, 0.1, 6.4);
      out.add(('Free Testosterone', _fmt(ft, 'pg/mL'), b.$1, b.$2));
    }
    final amh = _lab('amh');
    if (amh != null) {
      final b = _rangeBadge(amh, 1.0, 3.5);
      out.add(('AMH', _fmt(amh, 'ng/mL'), b.$1, b.$2));
    }
    final dheas = _lab('dheas');
    if (dheas != null) {
      final b = _rangeBadge(dheas, 35, 430, veryHigh: 700);
      out.add(('DHEAS', _fmt(dheas, 'µg/dL', 0), b.$1, b.$2));
    }
    final lh = _lab('lh');
    if (lh != null) {
      final b = _rangeBadge(lh, 2, 15);
      out.add(('LH', _fmt(lh, 'IU/L', 0), b.$1, b.$2));
    }
    final fsh = _lab('fsh');
    if (fsh != null) {
      final b = _rangeBadge(fsh, 3, 10, veryHigh: 25);
      out.add(('FSH', _fmt(fsh, 'IU/L', 0), b.$1, b.$2));
    }
    final glu = _lab('glucose');
    if (glu != null) {
      final b = glu < 70
          ? ('low', AppColors.riskHigh)
          : glu >= 126
              ? ('diabetes range', AppColors.riskCritical)
              : glu >= 100
                  ? ('prediabetes', AppColors.warningAmber)
                  : ('in range', AppColors.riskLow);
      out.add(('Fasting Glucose', _fmt(glu, 'mg/dL', 0), b.$1, b.$2));
    }
    final homa = _homaIr;
    if (homa != null) {
      out.add((
        'HOMA-IR',
        homa.toStringAsFixed(1),
        homa > 2.5
            ? 'elevated'
            : homa >= 1.9
                ? 'borderline'
                : 'normal',
        homa > 2.5 ? AppColors.riskHigh : AppColors.riskLow,
      ));
    }
    final tsh = _lab('tsh');
    if (tsh != null) {
      final b = _rangeBadge(tsh, 0.4, 4.0, veryHigh: 10);
      out.add(('TSH', _fmt(tsh, 'mIU/L'), b.$1, b.$2));
    }
    final prog = _lab('progesterone');
    if (prog != null) {
      final b = _rangeBadge(prog, 1.0, 15);
      out.add(('Progesterone', _fmt(prog, 'ng/mL'), b.$1, b.$2));
    }
    final pro = _lab('prolactin');
    if (pro != null) {
      final b = _rangeBadge(pro, 1.0, 13, veryHigh: 100);
      out.add(('Prolactin', _fmt(pro, 'ng/mL'), b.$1, b.$2));
    }
    final e2 = _lab('estradiol');
    if (e2 != null) {
      final b = _rangeBadge(e2, 50, 140);
      out.add(('Oestradiol', _fmt(e2, 'pg/mL', 0), b.$1, b.$2));
    }

    final loc = (_agg?['mean_cycle_len'] as num?)?.toDouble();
    if (loc != null) {
      final irregular = loc > 35 || loc < 21;
      out.add((
        'Avg cycle length',
        '${loc.toStringAsFixed(0)} days',
        irregular ? 'irregular' : 'regular',
        irregular ? AppColors.warningAmber : AppColors.riskLow,
      ));
    }
    final clv = (_agg?['CLV'] as num?)?.toDouble();
    if (clv != null) {
      out.add((
        'Cycle variability',
        '±${clv.toStringAsFixed(1)}',
        clv > 5 ? 'high' : 'stable',
        clv > 5 ? AppColors.riskHigh : AppColors.riskLow,
      ));
    }
    final anov = (_agg?['anovulatory_rate'] as num?)?.toDouble();
    if (anov != null) {
      out.add((
        'Anovulatory cycles',
        '${(anov * 100).toStringAsFixed(0)}%',
        anov > 0.2 ? 'elevated' : 'low',
        anov > 0.2 ? AppColors.riskHigh : AppColors.riskLow,
      ));
    }
    final ncyc = (_agg?['n_cycles'] as num?)?.toInt();
    if (ncyc != null) {
      out.add(('Cycles logged', '$ncyc', '—', AppColors.textMedium));
    }

    return out.take(6).toList();
  }

  String get riskTier => widget.riskTier;
  double get riskScore => widget.riskScore;

  static const _evalFemale = [
    'Complete hormone panel (FSH, LH, testosterone, DHEA-S)',
    'Pelvic ultrasound to assess ovarian morphology',
    'Fasting glucose and insulin levels',
    'Lipid profile assessment',
  ];

  static const _evalMale = [
    'Hormone panel (total & free testosterone, LH, FSH, DHEA-S)',
    'Metabolic labs (glucose, insulin, HbA1c, lipids)',
    'Blood pressure and BMI assessment',
    'Discussion of symptoms and fertility goals',
  ];

  List<String> get _evaluations =>
      _userSex == 'male' ? _evalMale : _evalFemale;

  String get _referralText {
    final b = StringBuffer()
      ..writeln('AIMHER Health — Clinical Referral Summary')
      ..writeln('Generated: ${DateTime.now().toIso8601String().substring(0, 10)}')
      ..writeln();
    if (_patientName.isNotEmpty) b.writeln('Patient: $_patientName');
    if (_patientAge != null) b.writeln('Age: $_patientAge years');
    if (_patientId.isNotEmpty) b.writeln('ID: $_patientId');
    b.writeln(
        'Risk: ${widget.riskTier} (${widget.riskScore.toStringAsFixed(2)}/1.00)');
    if (_labsDate != null) b.writeln('Labs dated: $_labsDate');
    b.writeln();
    for (final c in _findingCells) {
      b.writeln('- ${c.$1}: ${c.$2} (${c.$3})');
    }
    b.writeln();
    b.writeln(
        'This summary is generated by AIMHER Health and is not a diagnosis. '
        'Please discuss these findings with your healthcare provider.');
    return b.toString();
  }

  Future<void> _copyReferral() async {
    await Clipboard.setData(ClipboardData(text: _referralText));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Referral summary copied to clipboard.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Clinical Referral',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('Specialist recommendation', style: AppTextStyles.smallText),
        ]),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.warningAmber.withOpacity(0.08),
              borderRadius: BorderRadius.circular(14),
              border:
                  Border.all(color: AppColors.warningAmber.withOpacity(0.35)),
            ),
            child: Row(children: [
              Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                      color: AppColors.warningAmber.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10)),
                  child: const Icon(Icons.warning_amber_rounded,
                      color: AppColors.warningAmber, size: 22)),
              const SizedBox(width: 12),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    Row(children: [
                      Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                              color: AppColors.warningAmber,
                              borderRadius: BorderRadius.circular(20)),
                          child: Text(
                              riskTier.toLowerCase() == 'critical' ||
                                      riskTier.toLowerCase() == 'high'
                                  ? 'Urgent'
                                  : 'Routine',
                              style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white))),
                      const SizedBox(width: 8),
                      Text('Risk Score: ${riskScore.toStringAsFixed(2)}',
                          style: AppTextStyles.cardSubtitle
                              .copyWith(fontSize: 12)),
                    ]),
                    const SizedBox(height: 6),
                    Text('$riskTier Risk Detected',
                        style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                    const SizedBox(height: 2),
                    Text('Recommend consultation within 2 weeks',
                        style: AppTextStyles.cardSubtitle),
                  ])),
            ]),
          ),
          const SizedBox(height: 20),
          const _CRSectionLabel('RECOMMENDED SPECIALIST'),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                        color: AppColors.primary.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12)),
                    child: const Icon(Icons.medical_services_outlined,
                        color: AppColors.primary, size: 22)),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Reproductive Endocrinologist',
                          style:
                              AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                      Text('Based on your clinical profile',
                          style: AppTextStyles.cardSubtitle),
                    ])),
              ]),
              const SizedBox(height: 12),
              Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                      color: AppColors.background,
                      borderRadius: BorderRadius.circular(10)),
                  child: Text(
                      _userSex == 'male'
                          ? 'Hormonal and metabolic markers from your latest check-ins may warrant specialist evaluation.'
                          : 'Cycle and hormonal markers from your latest check-ins may warrant specialist evaluation.',
                      style: AppTextStyles.cardSubtitle
                          .copyWith(color: AppColors.textDark, fontSize: 13))),
            ]),
          ),
          const SizedBox(height: 20),
          const _CRSectionLabel('KEY CLINICAL FINDINGS'),
          const SizedBox(height: 10),
          if (_findingCells.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder)),
              child: Text(
                  'No clinical findings yet — add lab results and log cycles '
                  'to populate this section.',
                  style: AppTextStyles.cardSubtitle),
            )
          else
            Container(
              decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder)),
              child: Column(children: [
                for (var r = 0; r < (_findingCells.length + 1) ~/ 2; r++)
                  Row(children: [
                    Expanded(
                        child: _FindingCell(
                            label: _findingCells[r * 2].$1,
                            value: _findingCells[r * 2].$2,
                            badge: _findingCells[r * 2].$3,
                            badgeColor: _findingCells[r * 2].$4,
                            hasBorderRight: r * 2 + 1 < _findingCells.length,
                            hasBorderBottom:
                                r * 2 + 2 < _findingCells.length)),
                    if (r * 2 + 1 < _findingCells.length)
                      Expanded(
                          child: _FindingCell(
                              label: _findingCells[r * 2 + 1].$1,
                              value: _findingCells[r * 2 + 1].$2,
                              badge: _findingCells[r * 2 + 1].$3,
                              badgeColor: _findingCells[r * 2 + 1].$4,
                              hasBorderBottom:
                                  r * 2 + 2 < _findingCells.length)),
                  ]),
              ]),
            ),
          const SizedBox(height: 20),
          const _CRSectionLabel('RECOMMENDED EVALUATIONS'),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child: Column(
                children: _evaluations
                    .asMap()
                    .entries
                    .map((e) => _EvalItem(
                          num: e.key + 1,
                          text: e.value,
                          isLast: e.key == _evaluations.length - 1,
                        ))
                    .toList()),
          ),
          const SizedBox(height: 20),
          const _CRSectionLabel('PARTNER HEALTH CENTRES'),
          const SizedBox(height: 10),
          if (_centers.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder)),
              child: Text(
                  _state.isEmpty
                      ? 'Set your state in your profile to see partner health centres.'
                      : 'No partner health centres found for $_state yet.',
                  style: AppTextStyles.cardSubtitle),
            )
          else
            ..._centers.map((c) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _CenterCard(
                    name: (c['name'] as String?) ?? 'Health Centre',
                    lga: (c['lga'] as String?) ?? '',
                    state: (c['state'] as String?) ?? _state,
                  ),
                )),
          const SizedBox(height: 8),
          Text('Contact a centre directly to book an appointment.',
              style: AppTextStyles.smallText),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(
              child: GestureDetector(
                onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => _ClinicalSummaryPage(
                            riskScore: riskScore, riskTier: riskTier))),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                      border: Border.all(color: AppColors.primary),
                      borderRadius: BorderRadius.circular(12)),
                  child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.description_outlined,
                            size: 16, color: AppColors.primary),
                        SizedBox(width: 8),
                        Text('View Summary', style: AppTextStyles.linkText),
                      ]),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: GestureDetector(
                onTap: _copyReferral,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(12)),
                  child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.copy_outlined,
                            size: 16, color: Colors.white),
                        SizedBox(width: 8),
                        Text('Copy Summary',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600)),
                      ]),
                ),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(8)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.shield_outlined,
                  size: 14, color: AppColors.textMedium),
              SizedBox(width: 8),
              Expanded(
                  child: Text(
                      'This referral recommendation is based on AI analysis and should be discussed with your healthcare provider.',
                      style: AppTextStyles.smallText)),
            ]),
          ),
          const SizedBox(height: 24),
        ]),
      ),
    );
  }
}

// ── Clinical Summary / PDF Preview ────────────────────────────────────────────
class _ClinicalSummaryPage extends StatefulWidget {
  final double riskScore;
  final String riskTier;
  final double? previousScore;
  const _ClinicalSummaryPage(
      {required this.riskScore, required this.riskTier, this.previousScore});
  @override
  State<_ClinicalSummaryPage> createState() => _ClinicalSummaryState();
}

class _ClinicalSummaryState extends State<_ClinicalSummaryPage> {
  bool _riskOpen = true;
  bool _clinicalOpen = false;
  bool _referralOpen = false;
  bool _loading = true;
  String? _userSex;
  String _patientName = '';
  String _patientId = '';
  String? _dob;
  int? _patientAge;
  Map<String, dynamic> _labs = {};
  String? _labsDate;
  Map<String, dynamic>? _agg;
  Map<String, dynamic>? _labInterp;
  List<FeatureDriver> _drivers = [];
  double _score = 0;
  String _tier = '';
  int _completeness = 0;
  String? _computedAt;

  static const _monthNames = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  String _formatDate(DateTime d) =>
      '${_monthNames[d.month - 1]} ${d.day}, ${d.year}';

  String _formatDelta(double delta) =>
      (delta >= 0 ? '+' : '') + delta.toStringAsFixed(2);

  @override
  void initState() {
    super.initState();
    _loadSex();
    _loadData();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  List<FeatureDriver> _parseDrivers(dynamic raw) {
    if (raw is! List || raw.isEmpty) return [];
    final list = raw
        .whereType<Map>()
        .map((e) => FeatureDriver.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    list.sort((a, b) => b.shapValue.abs().compareTo(a.shapValue.abs()));
    return list;
  }

  Future<void> _loadData() async {
    try {
      final results = await Future.wait([
        ApiService.getMe(),
        ApiService.getOnboardingProfile(),
        ApiService.getComprehensivePrediction(),
        ApiService.getLabResults(),
        ApiService.getMenstrualHistory(),
      ]);
      if (!mounted) return;

      String name = '', patientId = '';
      String? sex;
      int? age;
      String? dob;
      final meRes = results[0];
      if (ApiService.isSuccess(meRes)) {
        final d =
            (meRes['data'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        name = (d['full_name'] as String?) ?? '';
        patientId = (d['unique_id'] as String?) ?? '';
        sex = d['gender'] as String?;
      }
      final profRes = results[1];
      if (ApiService.isSuccess(profRes)) {
        final d =
            (profRes['data'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        if (name.isEmpty) name = (d['full_name'] as String?) ?? '';
        age = (d['age'] as num?)?.toInt();
        dob = d['date_of_birth']?.toString();
        sex ??= d['gender'] as String?;
      }

      Map<String, dynamic>? comp;
      List<FeatureDriver> drivers = [];
      double score = widget.riskScore;
      String tier = widget.riskTier;
      int completeness = 0;
      String? computedAt;
      final compRes = results[2];
      if (ApiService.isSuccess(compRes)) {
        final d = compRes['data'];
        if (d is Map) {
          comp = Map<String, dynamic>.from(d);
          score = (d['final_risk_score'] as num?)?.toDouble() ??
              (d['pcos_specific_score'] as num?)?.toDouble() ??
              score;
          tier = (d['risk_tier'] as String?) ?? tier;
          completeness =
              (d['data_completeness_pct'] as num?)?.toInt() ?? 0;
          computedAt = (d['computed_at'] ?? d['created_at'])?.toString();
          drivers = _parseDrivers(d['shap_drivers']);
        }
      }

      Map<String, dynamic> labs = {};
      String? labsDate;
      Map<String, dynamic>? labInterp;
      final labsRes = results[3];
      if (ApiService.isSuccess(labsRes)) {
        final d = labsRes['data'];
        if (d is List && d.isNotEmpty && d.first is Map) {
          final first = Map<String, dynamic>.from(d.first as Map);
          final vals = first['values'];
          if (vals is Map) {
            labs = vals.map((k, v) =>
                MapEntry(k.toString(), (v as num?)?.toDouble()));
          }
          labsDate = first['result_date']?.toString();
          if (first['interpretation'] is Map) {
            labInterp = Map<String, dynamic>.from(
                first['interpretation'] as Map);
          }
        }
      }

      Map<String, dynamic>? agg;
      final menRes = results[4];
      if (ApiService.isSuccess(menRes)) {
        final d = menRes['data'];
        if (d is Map && d['aggregates'] is Map) {
          agg = Map<String, dynamic>.from(d['aggregates'] as Map);
        }
      }

      setState(() {
        _patientName = name;
        _patientId = patientId;
        _patientAge = age;
        _dob = dob;
        _userSex ??= sex;
        _drivers = drivers;
        _score = score;
        _tier = tier;
        _completeness = completeness;
        _computedAt = computedAt;
        _labs = labs;
        _labsDate = labsDate;
        _agg = agg;
        _labInterp = labInterp;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Lab / cycle helpers ─────────────────────────────────────────────────
  double? _lab(String key) => _labs[key];

  double? get _homaIr {
    final g = _lab('glucose'), i = _lab('fasting_insulin');
    if (g == null || i == null) return null;
    return (g * i) / 405;
  }

  double? get _lhFsh {
    final lh = _lab('lh'), fsh = _lab('fsh');
    if (lh == null || fsh == null || fsh == 0) return null;
    return lh / fsh;
  }

  /// (flag, isAbnormal) against the app's reference ranges.
  (String?, bool) _flagFor(double? v, double low, double high) {
    if (v == null) return (null, false);
    if (v < low) return ('LOW', true);
    if (v > high) return ('HIGH', true);
    return (null, false);
  }

  String _labValue(double? v, String unit, [int digits = 1]) =>
      v == null ? 'Not provided' : '${v.toStringAsFixed(digits)} $unit';

  /// One (label, value, flag) triple per lab row cell.
  (String, String, String?) _labCell(
      String label, double? v, String unit, double lo, double hi,
      [int digits = 1]) {
    final f = _flagFor(v, lo, hi);
    return (label, _labValue(v, unit, digits), f.$1);
  }

  /// Lays out lab cells two-per-row like the original static grid.
  List<Widget> _labRows(List<(String, String, String?)> cells) {
    final rows = <Widget>[];
    for (var i = 0; i < cells.length; i += 2) {
      final left = cells[i];
      final right = i + 1 < cells.length ? cells[i + 1] : null;
      rows.add(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          Flexible(
              child: _LabCell(
                  label: left.$1, value: left.$2, flag: left.$3)),
          const SizedBox(width: 10),
          Flexible(
              child: right != null
                  ? _LabCell(
                      label: right.$1, value: right.$2, flag: right.$3)
                  : const SizedBox.shrink()),
        ]),
      ));
    }
    return rows;
  }

  List<Widget> _clinicalDataBody() {
    final hormoneCells = <(String, String, String?)>[
      _labCell('LH', _lab('lh'), 'IU/L', 2, 15, 0),
      _labCell('FSH', _lab('fsh'), 'IU/L', 3, 10, 0),
      _labCell('AMH', _lab('amh'), 'ng/mL', 1.0, 3.5),
      _labCell('Free Testosterone', _lab('testosterone'), 'pg/mL', 0.1, 6.4),
      _labCell('DHEAS', _lab('dheas'), 'µg/dL', 35, 430, 0),
      _labCell('TSH', _lab('tsh'), 'mIU/L', 0.4, 4.0),
      _labCell('Progesterone', _lab('progesterone'), 'ng/mL', 1.0, 15),
      _labCell('Prolactin', _lab('prolactin'), 'ng/mL', 1.0, 13),
      _labCell('Oestradiol', _lab('estradiol'), 'pg/mL', 50, 140, 0),
    ];
    final lhFsh = _lhFsh;
    if (lhFsh != null) {
      hormoneCells.insert(
          0,
          (
            'LH/FSH Ratio',
            lhFsh.toStringAsFixed(2),
            lhFsh > 2 ? 'HIGH' : null,
          ));
    }

    final metabolicCells = <(String, String, String?)>[
      _labCell('Fasting Glucose', _lab('glucose'), 'mg/dL', 70, 99, 0),
      _labCell('Fasting Insulin', _lab('fasting_insulin'), 'µIU/mL', 2, 25, 0),
      (
        'HOMA-IR',
        _homaIr == null ? 'Not provided' : _homaIr!.toStringAsFixed(1),
        _homaIr != null && _homaIr! > 2.5 ? 'HIGH' : null,
      ),
      _labCell('HbA1c', _lab('hba1c'), '%', 0, 5.7),
    ];

    final cycleCells = <(String, String, String?)>[];
    double? num_(String k) => (_agg?[k] as num?)?.toDouble();
    int? int_(String k) => (_agg?[k] as num?)?.toInt();
    final loc = num_('mean_cycle_len');
    if (loc != null) {
      cycleCells.add((
        'Avg cycle length',
        '${loc.toStringAsFixed(0)} days',
        loc > 35 || loc < 21 ? 'IRREGULAR' : null,
      ));
    }
    final menses = num_('mean_menses_len');
    if (menses != null) {
      cycleCells.add(('Avg period length', '${menses.toStringAsFixed(0)} days', null));
    }
    final luteal = num_('mean_luteal');
    if (luteal != null) {
      cycleCells.add(('Avg luteal phase', '${luteal.toStringAsFixed(0)} days', null));
    }
    final clv = num_('CLV');
    if (clv != null) {
      cycleCells.add((
        'Cycle variability (CLV)',
        '±${clv.toStringAsFixed(1)}',
        clv > 5 ? 'HIGH' : null,
      ));
    }
    final anov = num_('anovulatory_rate');
    if (anov != null) {
      cycleCells.add((
        'Anovulatory cycles',
        '${(anov * 100).toStringAsFixed(0)}%',
        anov > 0.2 ? 'ELEVATED' : null,
      ));
    }
    final ncyc = int_('n_cycles');
    if (ncyc != null) {
      cycleCells.add(('Cycles logged', '$ncyc', null));
    }

    final alerts = (_labInterp?['critical_alerts'] as List?) ?? const [];
    return [
      for (final a in alerts)
        if (a is Map)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: AppColors.riskHigh.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: AppColors.riskHigh.withOpacity(0.3))),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline,
                      size: 16, color: AppColors.riskHigh),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(a['message']?.toString() ?? '',
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.riskHigh))),
                ]),
          ),
      if (_labs.isNotEmpty) ...[
        if (_labsDate != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text('Latest result: $_labsDate',
                style: AppTextStyles.smallText),
          ),
        const _CRSectionLabel('HORMONES'),
        const SizedBox(height: 10),
        ..._labRows(hormoneCells),
        const SizedBox(height: 6),
        const _CRSectionLabel('METABOLIC'),
        const SizedBox(height: 10),
        ..._labRows(metabolicCells),
      ],
      if (_labs.isNotEmpty && cycleCells.isNotEmpty)
        const SizedBox(height: 6),
      if (cycleCells.isNotEmpty) ...[
        const _CRSectionLabel('CYCLE VARIABLES'),
        const SizedBox(height: 10),
        ..._labRows(cycleCells),
      ],
    ];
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
        return AppColors.textMedium;
    }
  }

  String get _reportDate {
    final raw = _computedAt;
    final parsed = raw != null ? DateTime.tryParse(raw) : null;
    return _formatDate(parsed ?? DateTime.now());
  }

  String get _referralText {
    final b = StringBuffer()
      ..writeln('AIMHER Health Clinical Report')
      ..writeln('Generated: $_reportDate')
      ..writeln('ID: ${_patientId.isEmpty ? '—' : _patientId}')
      ..writeln();
    if (_patientName.isNotEmpty) b.writeln('Patient: $_patientName');
    if (_dob != null && _dob!.isNotEmpty) {
      b.writeln('DOB: ${_dob!.substring(0, _dob!.length >= 10 ? 10 : _dob!.length)}');
    } else if (_patientAge != null) {
      b.writeln('Age: $_patientAge years');
    }
    b.writeln(
        'Risk: ${_tier.isEmpty ? widget.riskTier : _tier} '
        '(${_score.toStringAsFixed(2)}/1.00)');
    if (_labsDate != null) b.writeln('Labs dated: $_labsDate');
    b.writeln();
    if (_drivers.isNotEmpty) {
      b.writeln('Top risk drivers:');
      for (final d in _drivers.take(5)) {
        b.writeln(
            '- ${d.displayName}: ${formatDriverValue(d)} (${d.shapValue >= 0 ? '+' : ''}${d.shapValue.toStringAsFixed(2)})');
      }
      b.writeln();
    }
    final abnormal = <String>[];
    void check(String label, double? v, double lo, double hi) {
      final f = _flagFor(v, lo, hi);
      if (f.$1 != null && v != null) abnormal.add('$label $v — ${f.$1}');
    }

    check('LH', _lab('lh'), 2, 15);
    check('FSH', _lab('fsh'), 3, 10);
    check('AMH', _lab('amh'), 1.0, 3.5);
    check('Free testosterone', _lab('testosterone'), 0.1, 6.4);
    check('DHEAS', _lab('dheas'), 35, 430);
    check('Glucose', _lab('glucose'), 70, 99);
    check('Insulin', _lab('fasting_insulin'), 2, 25);
    check('HbA1c', _lab('hba1c'), 0, 5.7);
    check('TSH', _lab('tsh'), 0.4, 4.0);
    final homa = _homaIr;
    if (homa != null && homa > 2.5) abnormal.add('HOMA-IR ${homa.toStringAsFixed(1)} — HIGH');
    final lhFsh = _lhFsh;
    if (lhFsh != null && lhFsh > 2) {
      abnormal.add('LH/FSH ratio ${lhFsh.toStringAsFixed(2)} — elevated');
    }
    if (abnormal.isNotEmpty) {
      b.writeln('Abnormal findings:');
      for (final a in abnormal) {
        b.writeln('- $a');
      }
      b.writeln();
    }
    b.writeln(
        'This summary is generated by AIMHER Health and is not a diagnosis. '
        'Please discuss these findings with your healthcare provider.');
    return b.toString();
  }

  Future<void> _copySummary() async {
    await Clipboard.setData(ClipboardData(text: _referralText));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Clinical summary copied to clipboard.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: Center(
            child: CircularProgressIndicator(color: AppColors.primary)),
      );
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Clinical Summary',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          Text('Live summary (from latest prediction/profile)',
              style: AppTextStyles.smallText),
        ]),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: GestureDetector(
              onTap: _copySummary,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(8)),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.copy_outlined, size: 14, color: Colors.white),
                  SizedBox(width: 4),
                  Text('Copy',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child: Column(children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('AIMHER Health Clinical Report',
                          style:
                              AppTextStyles.cardTitle.copyWith(fontSize: 16)),
                      const SizedBox(height: 2),
                      Text(
                          '${_userSex == 'male' ? 'Metabolic Hypogonadism' : 'PMOS'} Risk Assessment Summary',
                          style: AppTextStyles.cardSubtitle),
                    ])),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('Generated: $_reportDate',
                      style: AppTextStyles.smallText),
                  const SizedBox(height: 2),
                  Text('ID: ${_patientId.isEmpty ? '—' : _patientId}',
                      style: AppTextStyles.smallText),
                ]),
              ]),
              const SizedBox(height: 14),
              Divider(height: 1, color: AppColors.divider),
              const SizedBox(height: 14),
              Row(children: [
                Flexible(
                    child: _SummaryInfoCell(
                        icon: Icons.person_outline,
                        label: 'Patient',
                        value: _patientName.isEmpty ? '—' : _patientName)),
                Flexible(
                    child: _SummaryInfoCell(
                        icon: Icons.calendar_today_outlined,
                        label: 'Age',
                        value: _patientAge != null
                            ? '${_patientAge} years'
                            : '—')),
              ]),
            ]),
          ),
          const SizedBox(height: 12),
          _CRExpandableSection(
            icon: Icons.show_chart,
            title: 'Risk Assessment',
            isOpen: _riskOpen,
            onToggle: () => setState(() => _riskOpen = !_riskOpen),
            child: Column(children: [
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Current Risk Score', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 4),
                  Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                    Text(_score.toStringAsFixed(2) + ' / 1.00',
                        style: AppTextStyles.cardTitle.copyWith(fontSize: 32)),
                    const SizedBox(width: 10),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(
                            color: _tierColor(
                                    _tier.isEmpty ? widget.riskTier : _tier)
                                .withOpacity(0.12),
                            borderRadius: BorderRadius.circular(20)),
                        child: Text(
                            (_tier.isEmpty ? widget.riskTier : _tier)
                                .toUpperCase(),
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _tierColor(
                                    _tier.isEmpty
                                        ? widget.riskTier
                                        : _tier)))),
                  ]),
                ]),
                if (widget.previousScore != null)
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text('vs Previous', style: AppTextStyles.smallText),
                    SizedBox(height: 4),
                    Row(children: [
                      Icon(Icons.north_east,
                          size: 14, color: AppColors.riskHigh),
                      SizedBox(width: 4),
                      Text(
                          _formatDelta(
                              _score - widget.previousScore!),
                          style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppColors.riskHigh)),
                    ]),
                  ]),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Icon(Icons.shield_outlined,
                    size: 14, color: AppColors.textMedium),
                SizedBox(width: 6),
                Expanded(
                    child: Text(
                        'Data completeness: $_completeness%'
                        '${_computedAt != null ? ' · updated ${_reportDate}' : ''}',
                        style: AppTextStyles.cardSubtitle)),
              ]),
              const SizedBox(height: 16),
              const _CRSectionLabel('Risk Drivers (SHAP Analysis)'),
              const SizedBox(height: 12),
              if (_drivers.isEmpty)
                Text(
                    'No risk drivers available yet — complete more check-ins '
                    'and add lab results to improve this analysis.',
                    style: AppTextStyles.cardSubtitle)
              else
                Builder(builder: (_) {
                  final maxAbs = _drivers
                          .map((d) => d.shapValue.abs())
                          .fold<double>(0, (a, b) => a > b ? a : b)
                      .clamp(0.0001, double.infinity);
                  return Column(
                      children: _drivers.take(7).map((d) {
                    final fill =
                        (d.shapValue.abs() / maxAbs).clamp(0.05, 1.0);
                    final color = d.increasesRisk
                        ? AppColors.riskHigh
                        : AppColors.riskLow;
                    return _SummaryShapBar(
                        label: d.displayName,
                        value: formatDriverValue(d),
                        shap:
                            '${d.shapValue >= 0 ? '+' : ''}${d.shapValue.toStringAsFixed(2)}',
                        fill: fill,
                        color: color);
                  }).toList());
                }),
            ]),
          ),
          const SizedBox(height: 12),
          _CRExpandableSection(
            icon: Icons.description_outlined,
            title: 'Clinical Data',
            isOpen: _clinicalOpen,
            onToggle: () => setState(() => _clinicalOpen = !_clinicalOpen),
            child: _labs.isEmpty && _agg == null
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          'No clinical data yet. Add lab results and log '
                          'cycles to populate this section.',
                          style: AppTextStyles.cardSubtitle),
                      const SizedBox(height: 12),
                      OutlinedButton(
                        onPressed: () =>
                            Navigator.pushNamed(context, '/clinical/labs'),
                        child: const Text('Add lab results'),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: _clinicalDataBody()),
          ),
          const SizedBox(height: 12),
          _CRExpandableSection(
            icon: Icons.warning_amber_rounded,
            title: 'Referral Template',
            isOpen: _referralOpen,
            onToggle: () => setState(() => _referralOpen = !_referralOpen),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.cardBorder)),
              child: SelectableText(
                _referralText,
                style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    fontFamily: 'monospace',
                    color: AppColors.textMedium),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(children: [
            Flexible(
                child: _SummaryActionBtn(
                    icon: Icons.copy_outlined,
                    label: 'Copy',
                    onTap: _copySummary)),
            const SizedBox(width: 10),
            Flexible(
                child: _SummaryActionBtn(
                    icon: Icons.science_outlined,
                    label: 'Add Labs',
                    onTap: () => Navigator.pushNamed(
                        context, '/clinical/labs'))),
          ]),
          const SizedBox(height: 24),
        ]),
      ),
    );
  }
}

// ── Shared helper widgets ──────────────────────────────────────────────────────
class _CRSectionLabel extends StatelessWidget {
  final String text;
  const _CRSectionLabel(this.text);
  @override
  Widget build(BuildContext context) => Text(text,
      style: AppTextStyles.smallText.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0.8,
          color: AppColors.textMedium));
}

class _CRExpandableSection extends StatelessWidget {
  final IconData icon;
  final String title;
  final bool isOpen;
  final VoidCallback onToggle;
  final Widget child;
  const _CRExpandableSection(
      {required this.icon,
      required this.title,
      required this.isOpen,
      required this.onToggle,
      required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        GestureDetector(
          onTap: onToggle,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Icon(icon, size: 18, color: AppColors.primary),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(title,
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15))),
              Icon(isOpen ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  color: AppColors.textMedium),
            ]),
          ),
        ),
        if (isOpen) ...[
          Divider(height: 1, color: AppColors.divider),
          Padding(padding: const EdgeInsets.all(16), child: child),
        ],
      ]),
    );
  }
}

class _TrendStatBox extends StatelessWidget {
  final String label, value;
  final Color valueColor;
  final bool isUp;
  const _TrendStatBox(
      {required this.label,
      required this.value,
      required this.valueColor,
      this.isUp = false});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(children: [
          Text(label,
              style: AppTextStyles.smallText.copyWith(fontSize: 11),
              textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (isUp) Icon(Icons.north_east, size: 13, color: valueColor),
            Text(value,
                style: AppTextStyles.cardTitle
                    .copyWith(fontSize: 18, color: valueColor)),
          ]),
        ]),
      );
}

class _FindingCell extends StatelessWidget {
  final String label, value, badge;
  final Color badgeColor;
  final bool hasBorderRight, hasBorderBottom;
  const _FindingCell(
      {required this.label,
      required this.value,
      required this.badge,
      required this.badgeColor,
      this.hasBorderRight = false,
      this.hasBorderBottom = false});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            border: Border(
                right: hasBorderRight
                    ? BorderSide(color: AppColors.cardBorder)
                    : BorderSide.none,
                bottom: hasBorderBottom
                    ? BorderSide(color: AppColors.cardBorder)
                    : BorderSide.none)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: AppTextStyles.cardSubtitle.copyWith(fontSize: 12),
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Row(children: [
            Flexible(
              child: Text(value,
                  style: AppTextStyles.cardTitle.copyWith(fontSize: 15),
                  overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 4),
            Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                    color: badgeColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(badge,
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: badgeColor))),
          ]),
        ]),
      );
}

class _EvalItem extends StatelessWidget {
  final int num;
  final String text;
  final bool isLast;
  const _EvalItem({required this.num, required this.text, this.isLast = false});
  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(children: [
            Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.12),
                    shape: BoxShape.circle),
                child: Center(
                    child: Text('$num',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: AppColors.primary)))),
            const SizedBox(width: 12),
            Expanded(
                child: Text(text,
                    style: AppTextStyles.cardSubtitle
                        .copyWith(color: AppColors.textDark))),
          ]),
        ),
        if (!isLast) const Divider(height: 1, indent: 50, endIndent: 14),
      ]);
}

/// Real partner health centre card — populated from GET /centers/phc/.
/// The public serializer only exposes name/code/state/lga, so no phone,
/// address or booking affordance is shown (none exists in the data).
class _CenterCard extends StatelessWidget {
  final String name, lga, state;
  const _CenterCard(
      {required this.name, required this.lga, required this.state});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Row(children: [
          Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: const Color(0xFFE8F5F2),
                  borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.local_hospital_outlined,
                  color: AppColors.primary, size: 22)),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name,
                    style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                Text('Primary Health Centre',
                    style: AppTextStyles.cardSubtitle),
                if (lga.isNotEmpty || state.isNotEmpty)
                  Text(
                      [lga, state].where((s) => s.isNotEmpty).join(', '),
                      style: AppTextStyles.smallText),
              ])),
        ]),
      );
}

class _SummaryShapBar extends StatelessWidget {
  final String label, value, shap;
  final double fill;
  final Color color;
  const _SummaryShapBar(
      {required this.label,
      required this.value,
      required this.shap,
      required this.fill,
      required this.color});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(
              child: Text(label,
                  style: AppTextStyles.cardSubtitle
                      .copyWith(color: AppColors.textDark, fontSize: 13),
                  overflow: TextOverflow.ellipsis),
            ),
            Row(children: [
              Text(value, style: AppTextStyles.smallText),
              const SizedBox(width: 8),
              Text(shap,
                  style: TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700, color: color)),
            ]),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
                value: fill,
                minHeight: 6,
                backgroundColor: AppColors.progressBg,
                valueColor: AlwaysStoppedAnimation<Color>(color)),
          ),
        ]),
      );
}

class _LabCell extends StatelessWidget {
  final String label, value;
  final String? flag;
  const _LabCell({required this.label, required this.value, this.flag});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: AppTextStyles.smallText.copyWith(fontSize: 11),
              overflow: TextOverflow.ellipsis),
          const SizedBox(height: 4),
          Row(children: [
            Flexible(
              child: Text(value,
                  style: AppTextStyles.cardTitle.copyWith(fontSize: 16),
                  overflow: TextOverflow.ellipsis),
            ),
            if (flag != null) ...[
              const SizedBox(width: 6),
              Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                      color: AppColors.warningAmber.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(20)),
                  child: Text(flag!,
                      style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: AppColors.warningAmber))),
            ],
          ]),
        ]),
      );
}

class _SummaryInfoCell extends StatelessWidget {
  final IconData icon;
  final String label, value;
  const _SummaryInfoCell(
      {required this.icon, required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(icon, size: 16, color: AppColors.textMedium),
        const SizedBox(width: 8),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppTextStyles.smallText.copyWith(fontSize: 11)),
          Text(value, style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
        ]),
      ]);
}

class _SummaryActionBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _SummaryActionBtn(
      {required this.icon, required this.label, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cardBorder)),
          child: Column(children: [
            Icon(icon, size: 20, color: AppColors.textMedium),
            const SizedBox(height: 4),
            Text(label, style: AppTextStyles.smallText.copyWith(fontSize: 12)),
          ]),
        ),
      );
}

// ─── Painters ──────────────────────────────────────────────────────────────────
class _MultiColorGaugePainter extends CustomPainter {
  final double value;
  const _MultiColorGaugePainter({required this.value});
  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height * 0.75;
    final r = size.width * 0.42;
    const start = math.pi;
    const sweep = math.pi;
    final rect = Rect.fromCircle(center: Offset(cx, cy), radius: r);
    canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = AppColors.progressBg
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.round);
    final segments = [
      (0.0, 0.33, const Color(0xFF26A69A)),
      (0.33, 0.6, const Color(0xFFFFCA28)),
      (0.6, 0.8, const Color(0xFFFF7043)),
      (0.8, 1.0, const Color(0xFFE53935)),
    ];
    for (final s in segments) {
      if (value <= s.$1) continue;
      final end = math.min(value, s.$2);
      canvas.drawArc(
          rect,
          start + sweep * s.$1,
          sweep * (end - s.$1),
          false,
          Paint()
            ..color = s.$3
            ..style = PaintingStyle.stroke
            ..strokeWidth = 16
            ..strokeCap = StrokeCap.round);
    }
    final na = math.pi + (math.pi * value);
    final nx = cx + (r - 8) * math.cos(na);
    final ny = cy + (r - 8) * math.sin(na);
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
  bool shouldRepaint(_MultiColorGaugePainter o) => o.value != value;
}

class _TrendLinePainter extends CustomPainter {
  final double progress;
  final List<double> scores;
  final List<String> dates;
  const _TrendLinePainter(
      {required this.progress, required this.scores, required this.dates});
  @override
  void paint(Canvas canvas, Size size) {
    if (scores.isEmpty) return;
    final w = size.width;
    final h = size.height - 20;
    const minY = 0.0;
    const maxY = 1.0;
    final gridPaint = Paint()
      ..color = AppColors.progressBg
      ..strokeWidth = 1;
    for (final v in [0.0, 0.25, 0.5, 0.75, 1.0]) {
      final y = h - (v - minY) / (maxY - minY) * h;
      canvas.drawLine(Offset(0, y), Offset(w, y), gridPaint);
      if (v == 0.75) {
        _drawDashedLine(
            canvas, Offset(0, y), Offset(w, y), const Color(0xFFE53935));
        _drawLabel(
            canvas, 'High', Offset(w - 28, y - 8), const Color(0xFFE53935));
      }
      if (v == 0.5) {
        _drawDashedLine(
            canvas, Offset(0, y), Offset(w, y), const Color(0xFFFFCA28));
        _drawLabel(
            canvas, 'Moderate', Offset(w - 52, y - 8), const Color(0xFFFFCA28));
      }
      final tp = TextPainter(
          text: TextSpan(
              text: v.toStringAsFixed(2),
              style: TextStyle(color: AppColors.textHint, fontSize: 9)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, Offset(0, y - 10));
    }
    final n = scores.length;
    // FIX: guard against n == 1 (division by zero → NaN offsets → canvas
    // silently draws nothing). This is what made the mobile graph render
    // completely blank whenever only a single data point (e.g. just
    // "today") made it through, which was the case while the history
    // parsing bug above was still active. With n <= 1 we just center the
    // single point instead of dividing by (n - 1) == 0.
    Offset pt(int i) => Offset(n <= 1 ? w / 2 : i / (n - 1) * w,
        h - (scores[i] - minY) / (maxY - minY) * h);
    final fill = Path()..moveTo(pt(0).dx, h);
    for (int i = 0; i < n; i++) {
      if (i / math.max(n - 1, 1) > progress) break;
      fill.lineTo(pt(i).dx, pt(i).dy);
    }
    fill.lineTo(pt(0).dx, h);
    fill.close();
    canvas.drawPath(
        fill,
        Paint()
          ..color = AppColors.primary.withOpacity(0.06)
          ..style = PaintingStyle.fill);
    final path = Path();
    bool started = false;
    for (int i = 0; i < n; i++) {
      if (i / math.max(n - 1, 1) > progress) break;
      if (!started) {
        path.moveTo(pt(i).dx, pt(i).dy);
        started = true;
      } else {
        path.lineTo(pt(i).dx, pt(i).dy);
      }
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = AppColors.primary
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round);
    for (int i = 0; i < n; i++) {
      if (i / math.max(n - 1, 1) > progress) break;
      if (n > 6 && i % 2 != 0) continue;
      final p = pt(i);
      canvas.drawCircle(p, 4, Paint()..color = AppColors.primary);
      canvas.drawCircle(
          p,
          4,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
      final tp = TextPainter(
          text: TextSpan(
              text: dates[i],
              style: TextStyle(color: AppColors.textHint, fontSize: 9)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, Offset(p.dx - tp.width / 2, h + 4));
    }
  }

  void _drawDashedLine(Canvas c, Offset p1, Offset p2, Color color) {
    final paint = Paint()
      ..color = color.withOpacity(0.5)
      ..strokeWidth = 1;
    double x = p1.dx;
    while (x < p2.dx) {
      c.drawLine(Offset(x, p1.dy), Offset(x + 6, p1.dy), paint);
      x += 10;
    }
  }

  void _drawLabel(Canvas c, String text, Offset pos, Color color) {
    TextPainter(
        text: TextSpan(
            text: text,
            style: TextStyle(
                color: color, fontSize: 9, fontWeight: FontWeight.w600)),
        textDirection: TextDirection.ltr)
      ..layout()
      ..paint(c, pos);
  }

  @override
  bool shouldRepaint(_TrendLinePainter o) => o.progress != progress;
}

// ─── Data models ──────────────────────────────────────────────────────────────
class _Explanation {
  final String name, body;
  const _Explanation(this.name, this.body);
}

class _WeekEntry {
  final String week, date;
  final double score;
  final double? delta; // null => this is the baseline (oldest) entry
  final DateTime? rawDate;
  const _WeekEntry(this.week, this.date, this.score, this.delta,
      [this.rawDate]);
}

/// Week-over-week delta for a single feature driver (§5 of spec).
class VsLastWeek {
  final double delta;
  final String direction; // "up" | "down" | "stable"
  final String label;
  const VsLastWeek(
      {required this.delta, required this.direction, required this.label});

  factory VsLastWeek.fromJson(Map<String, dynamic> j) => VsLastWeek(
        delta: (j['delta'] as num?)?.toDouble() ?? 0.0,
        direction: (j['direction'] as String?) ?? 'stable',
        label: (j['label'] as String?) ?? '',
      );
}

/// One SHAP-style contribution driver, as returned by
/// GET /predictions/{id}/features/ (or /predictions/comprehensive/'s
/// shap_drivers field). Matches §5 of the Score Breakdown spec.
class FeatureDriver {
  final String featureKey;
  final String displayName;
  final double value;
  final String unit;
  final double shapValue; // signed; positive = increases risk
  final String direction; // "increases_risk" | "decreases_risk"
  final double? barPct;
  final String explanation;
  final VsLastWeek? vsLastWeek;

  const FeatureDriver({
    required this.featureKey,
    required this.displayName,
    required this.value,
    required this.unit,
    required this.shapValue,
    required this.direction,
    required this.barPct,
    required this.explanation,
    required this.vsLastWeek,
  });

  bool get increasesRisk => direction == 'increases_risk';

  factory FeatureDriver.fromJson(Map<String, dynamic> j) {
    final shap = (j['shap_value'] as num?)?.toDouble() ?? 0.0;
    return FeatureDriver(
      featureKey: (j['feature_key'] as String?) ?? '',
      displayName: (j['display_name'] as String?) ??
          (j['feature_key'] as String?) ??
          'Unknown factor',
      value: (j['value'] as num?)?.toDouble() ?? 0.0,
      unit: (j['unit'] as String?) ?? '',
      shapValue: shap,
      direction: (j['direction'] as String?) ??
          (shap >= 0 ? 'increases_risk' : 'decreases_risk'),
      barPct: (j['bar_pct'] as num?)?.toDouble(),
      explanation: (j['explanation'] as String?) ?? '',
      vsLastWeek: j['vs_last_week'] is Map
          ? VsLastWeek.fromJson(
              Map<String, dynamic>.from(j['vs_last_week'] as Map))
          : null,
    );
  }
}

/// Formats a driver's raw value using its unit, per §6.3 of the spec.
String formatDriverValue(FeatureDriver f) {
  final v = f.value;
  final vStr =
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
  switch (f.unit) {
    case '/36':
    case '/12':
    case '/10':
      return '$vStr${f.unit}';
    case 'kg/m²':
      return '$vStr kg/m²';
    case 'µIU/mL':
      return '$vStr µIU/mL';
    case '%':
      return '$vStr%';
    default:
      if (f.unit.isNotEmpty) return '$vStr ${f.unit}';
      return vStr;
  }
}
