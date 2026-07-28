import 'package:flutter/material.dart';
import 'dart:math' as math;
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';

// ─── MAMH Risk Score Screen ───────────────────────────────────────────────────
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
  String? _userSex;
  List<_Factor> _factors = [];
  List<_Explanation> _explanations = [];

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
    setState(() => _loading = true);
    try {
      final result = await ApiService.getPcosRiskScore();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? result;
        _riskScore = (data['risk_score'] as num?)?.toDouble() ?? 0.0;
        _riskTier = (data['risk_tier'] as String?) ?? 'Pending';

        final shap = (data['shap_values'] as Map<String, dynamic>?) ??
            (data['feature_contributions'] as Map<String, dynamic>?) ??
            {};
        final features = (data['features'] as Map<String, dynamic>?) ?? {};
        final expls = (data['explanations'] as Map<String, dynamic>?) ??
            (data['descriptions'] as Map<String, dynamic>?) ??
            {};
        final rawFactors = (data['factors'] as List?) ??
            (data['contributing_factors'] as List?);

        if (rawFactors != null) {
          _factors = rawFactors.map((f) {
            final name = (f is Map ? (f['name'] as String?) ?? '' : f.toString());
            final featureVal = features[name] ?? shap[name];
            final val = (f is Map ? (f['value'] as num?)?.toDouble() : featureVal as num?)?.toDouble() ?? 0.0;
            final pos = val >= 0;
            return _Factor(name, val.abs(), pos);
          }).toList();
        } else {
          _factors = shap.entries
              .map((e) => _Factor(e.key, (e.value as num).toDouble().abs(), (e.value as num).toDouble() >= 0))
              .toList()
            ..sort((a, b) => b.value.compareTo(a.value));
        }

        _explanations = _factors.map((f) {
          final body = (expls[f.name] as String?) ?? _defaultExplanation(f.name);
          return _Explanation(f.name, body);
        }).toList();

        if (_riskScore > 0) _gauge.forward();
      } else {
        _error = 'Unable to load risk score. Complete check-ins to generate your assessment.';
      }
    } catch (_) {
      if (mounted) _error = 'Could not load risk data. Pull to refresh.';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _defaultExplanation(String name) {
    const defaults = {
      'LH/FSH Ratio': 'Elevated LH relative to FSH suggests hormonal imbalance',
      'Fasting Insulin': 'Higher insulin levels indicate insulin resistance',
      'CycleWithPeakorNot': 'Anovulatory cycles detected — no ovulation peak logged this cycle',
      'LengthofCycle': 'Irregular cycle length increases anovulatory risk in the model',
      'Ovarian Volume': 'Enlarged ovaries with multiple follicles detected',
      'LengthofLutealPhase': 'Luteal phase computed as cycle length minus estimated ovulation day',
      'BMI': 'Your BMI is within a healthy range, lowering risk',
      'TotalMensesScore': 'Heavy or irregular bleeding pattern contributes to risk score',
    };
    return defaults[name] ?? 'This factor contributes to your overall risk score.';
  }

  String _mlSubLabel(String name) {
    const map = {
      'CycleWithPeakorNot': 'anovulatory_rate',
      'LengthofCycle': 'mean_cycle_len · CLV',
      'LengthofLutealPhase': 'mean_luteal · luteal_std',
      'TotalMensesScore': 'mean_menses_score',
      'UnusualBleeding': 'unusual_bleed_rate',
      'LengthofMenses': 'mean_menses_len',
      'TotalDaysofFertility': 'mean_fertility_days',
    };
    return map[name] ?? '';
  }

  Color _tierColor(String tier) {
    switch (tier.toLowerCase()) {
      case 'low': return AppColors.riskLow;
      case 'moderate': return AppColors.warningAmber;
      case 'high': return AppColors.riskHigh;
      case 'critical': return AppColors.riskCritical;
      default: return AppColors.textMedium;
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
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_userSex == 'male' ? 'MAMH Risk Score' : 'PMOS Risk Score',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('AI-powered assessment', style: AppTextStyles.smallText),
        ]),
        actions: [
          IconButton(
              icon: const Icon(Icons.show_chart, color: AppColors.primary),
              onPressed: () =>
                  Navigator.pushNamed(context, AppRoutes.riskTrend)),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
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
                  border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
              child: Row(children: [
                const Icon(Icons.info_outline, size: 16, color: AppColors.warningAmber),
                const SizedBox(width: 8),
                Expanded(child: Text(_error!, style: AppTextStyles.smallText)),
              ]),
            ),
          Container(
            color: AppColors.surfaceWhite,
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 20),
            child: AnimatedBuilder(
                animation: _gauge,
                builder: (_, __) {
                  final displayScore = _riskScore.clamp(0.0, 1.0);
                  final v = displayScore *
                      CurvedAnimation(
                              parent: _gauge, curve: Curves.easeOutCubic)
                          .value;
                  final tc = _tierColor(_riskTier);
                  return Column(children: [
                    SizedBox(
                        width: 220,
                        height: 120,
                        child: CustomPaint(
                            painter:
                                _MultiColorGaugePainter(value: v))),
                    const SizedBox(height: 12),
                    Text(v.toStringAsFixed(2),
                        style: const TextStyle(
                            fontSize: 40,
                            fontWeight: FontWeight.w800,
                            color: AppColors.textDark)),
                    const SizedBox(height: 8),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 4),
                        decoration: BoxDecoration(
                            color: tc.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(20)),
                        child:
                            Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.shield_outlined,
                              size: 13, color: tc),
                          const SizedBox(width: 4),
                          Text('Risk Tier: $_riskTier',
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: tc)),
                        ])),
                    const SizedBox(height: 6),
                    const Text('Consult healthcare provider',
                        style: AppTextStyles.smallText),
                  ]);
                }),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Column(children: [
              Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                Text('CONTRIBUTING FACTORS',
                    style: AppTextStyles.smallText.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.8,
                        color: AppColors.textMedium)),
                GestureDetector(
                    onTap: () => Navigator.pushNamed(
                        context, AppRoutes.shapDetail),
                    child: Row(children: [
                      Text('Details',
                          style: AppTextStyles.linkText
                              .copyWith(fontSize: 13)),
                      const Icon(Icons.chevron_right,
                          size: 16, color: AppColors.primary),
                    ])),
              ]),
              const SizedBox(height: 12),
              Container(
                decoration: BoxDecoration(
                    color: AppColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.cardBorder)),
                child: Column(
                    children: _factors
                        .map((f) => Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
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
                                                Text(f.name,
                                                    style: AppTextStyles
                                                        .cardTitle
                                                        .copyWith(
                                                            fontSize: 14)),
                                                if (_mlSubLabel(f.name)
                                                    .isNotEmpty)
                                                  Text(
                                                      _mlSubLabel(f.name),
                                                      style: const TextStyle(
                                                          fontSize: 10,
                                                          color: AppColors
                                                              .textLight)),
                                              ],
                                            ),
                                          ),
                                          Text(
                                              '${f.positive ? '+' : ''}${f.value.toStringAsFixed(2)}',
                                              style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight:
                                                      FontWeight.w700,
                                                  color: f.positive
                                                      ? AppColors.riskHigh
                                                      : AppColors
                                                          .riskLow)),
                                        ]),
                                    const SizedBox(height: 6),
                                    ClipRRect(
                                      borderRadius:
                                          BorderRadius.circular(4),
                                      child: LinearProgressIndicator(
                                          value: f.value.abs() / 0.15,
                                          minHeight: 6,
                                          backgroundColor:
                                              const Color(0xFFEEEEEE),
                                          valueColor:
                                              AlwaysStoppedAnimation<
                                                  Color>(
                                                  f.positive
                                                      ? AppColors.riskHigh
                                                      : AppColors
                                                          .riskLow)),
                                    ),
                                  ]),
                            ))
                        .toList()),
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
                    color: AppColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.cardBorder)),
                child: Column(
                    children: _explanations.asMap().entries
                        .map((e) => Column(children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 14),
                                child: Row(children: [
                                  Container(
                                      width: 28,
                                      height: 28,
                                      decoration: BoxDecoration(
                                          color: AppColors.riskHigh
                                              .withOpacity(0.1),
                                          shape: BoxShape.circle),
                                      child: Center(
                                          child: Text('${e.key + 1}',
                                              style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight:
                                                      FontWeight.w700,
                                                  color:
                                                      AppColors.riskHigh)))),
                                  const SizedBox(width: 12),
                                  Expanded(
                                      child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                        Text(e.value.name,
                                            style: AppTextStyles.cardTitle
                                                .copyWith(fontSize: 14)),
                                        const SizedBox(height: 2),
                                        Text(e.value.body,
                                            style:
                                                AppTextStyles.cardSubtitle),
                                      ])),
                                ]),
                              ),
                              if (e.key < _explanations.length - 1)
                                const Divider(
                                    height: 1,
                                    indent: 14,
                                    endIndent: 14),
                            ]))
                        .toList()),
              ),
              const SizedBox(height: 16),
              Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                      color: const Color(0xFFF5F5F5),
                      borderRadius: BorderRadius.circular(10)),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline,
                            size: 14, color: AppColors.textMedium),
                        const SizedBox(width: 8),
                        Expanded(
                            child: Text(
                                'This is your ${_userSex == 'male' ? 'MAMH' : 'PMOS'} Risk Score that shows the overall health conditions. Always consult your healthcare provider for treatment decisions.',
                                style: AppTextStyles.smallText)),
                      ])),
              const SizedBox(height: 20),
              Row(children: [
                Expanded(
                    child: OutlinedButton(
                        onPressed: () => Navigator.pushNamed(
                            context, AppRoutes.riskTrend),
                        style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                                vertical: 14),
                            side: const BorderSide(
                                color: AppColors.primary),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12))),
                        child: const Text('View Trend',
                            style: AppTextStyles.linkText))),
                const SizedBox(width: 10),
                Expanded(
                    child: ElevatedButton(
                        onPressed: () => Navigator.pushNamed(
                            context, AppRoutes.shapDetail),
                        style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primary,
                            padding: const EdgeInsets.symmetric(
                                vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12))),
                        child: const Text('Full Breakdown',
                            style: AppTextStyles.buttonText))),
              ]),
              const SizedBox(height: 10),
              SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                      onPressed: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (_) =>
                                  const ClinicalReferralScreen())),
                      style: OutlinedButton.styleFrom(
                          padding:
                              const EdgeInsets.symmetric(vertical: 14),
                          side: const BorderSide(
                              color: AppColors.warningAmber),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12))),
                      child: Text(
                          'View Clinical Referral Recommendation',
                          style: AppTextStyles.linkText.copyWith(
                              color: AppColors.warningAmber)))),
              const SizedBox(height: 24),
            ]),
          ),
        ]),
      ),
    ),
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
    setState(() => _loading = true);
    try {
      final result = await ApiService.getPredictionHistory();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as List?) ?? [];
        final scored = <_WeekEntry>[];
        for (int i = 0; i < data.length; i++) {
          final item = data[i] as Map<String, dynamic>;
          final score = (item['risk_score'] as num?)?.toDouble() ?? 0.0;
          final week = (item['week'] as String?) ?? 'W${i + 1}';
          final date = (item['date'] as String?) ?? '';
          final prevScore = i > 0 ? (data[i - 1] as Map<String, dynamic>)['risk_score'] as num? : null;
          final delta = prevScore != null ? score - prevScore.toDouble() : 0.0;
          scored.add(_WeekEntry(week, date, score, delta));
        }
        if (scored.isNotEmpty) {
          _weeklyData = scored;
          _chartAnim.forward();
        } else {
          _error = 'No prediction history available yet.';
        }
      } else {
        _error = 'Unable to load trend data.';
      }
    } catch (_) {
      if (mounted) _error = 'Could not load trend data.';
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
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Risk Trend',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('8-week history', style: AppTextStyles.smallText),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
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
                  border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
              child: Row(children: [
                const Icon(Icons.info_outline, size: 14, color: AppColors.warningAmber),
                const SizedBox(width: 8),
                Expanded(child: Text(_error!, style: AppTextStyles.smallText)),
              ]),
            ),
          if (_weeklyData.isNotEmpty) ...[
            Row(children: [
              Expanded(
                  child: _TrendStatBox(
                      label: 'Current',
                      value: _weeklyData.last.score.toStringAsFixed(2),
                      valueColor: AppColors.textDark)),
              const SizedBox(width: 10),
              Expanded(
                  child: _TrendStatBox(
                      label: 'vs Last Week',
                      value: _weeklyData.length >= 2
                          ? _weeklyData.last.delta >= 0
                              ? '+${_weeklyData.last.delta.toStringAsFixed(2)}'
                              : _weeklyData.last.delta.toStringAsFixed(2)
                          : '—',
                      valueColor: _weeklyData.length >= 2 && _weeklyData.last.delta >= 0
                          ? AppColors.riskHigh : AppColors.riskLow,
                      isUp: _weeklyData.length >= 2 && _weeklyData.last.delta >= 0)),
              const SizedBox(width: 10),
              Expanded(
                  child: _TrendStatBox(
                      label: 'Overall Δ',
                      value: _weeklyData.length >= 2
                          ? (_weeklyData.last.score - _weeklyData.first.score) >= 0
                              ? '+${(_weeklyData.last.score - _weeklyData.first.score).toStringAsFixed(2)}'
                              : (_weeklyData.last.score - _weeklyData.first.score).toStringAsFixed(2)
                          : '—',
                      valueColor: _weeklyData.length >= 2 && (_weeklyData.last.score - _weeklyData.first.score) >= 0
                          ? AppColors.riskHigh : AppColors.riskLow,
                      isUp: _weeklyData.length >= 2 && (_weeklyData.last.score - _weeklyData.first.score) >= 0)),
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
                      scores: _weeklyData.map((w) => w.score).toList(),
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
                    border: Border.all(color: AppColors.cardBorder)),
                child: Row(children: [
                  Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                          color: const Color(0xFFE8F5F2),
                          borderRadius: BorderRadius.circular(10)),
                      child: Center(
                          child: Text(w.week,
                              style: AppTextStyles.smallText.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.primary,
                                  fontSize: 12)))),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text(w.date,
                            style: AppTextStyles.cardTitle
                                .copyWith(fontSize: 14)),
                        Text('Score: ${w.score.toStringAsFixed(2)}',
                            style: AppTextStyles.cardSubtitle),
                      ])),
                  Row(children: [
                    Icon(
                        w.delta >= 0
                            ? Icons.north_east
                            : Icons.south_east,
                        size: 13,
                        color: w.delta >= 0
                            ? AppColors.riskHigh
                            : AppColors.riskLow),
                    const SizedBox(width: 3),
                    Text(
                        '${w.delta >= 0 ? '+' : ''}${w.delta.toStringAsFixed(2)}',
                        style: AppTextStyles.cardTitle.copyWith(
                            fontSize: 14,
                            color: w.delta >= 0
                                ? AppColors.riskHigh
                                : AppColors.riskLow)),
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
class ShapDetailScreen extends StatefulWidget {
  const ShapDetailScreen({super.key});
  @override
  State<ShapDetailScreen> createState() => _ShapDetailState();
}

class _ShapDetailState extends State<ShapDetailScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _bars = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));

  bool _loading = true;
  String? _error;
  List<_BreakdownItem> _items = [];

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

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      final pcosResult = await ApiService.getPcosRiskScore();

      if (ApiService.isSuccess(pcosResult)) {
        final data = (pcosResult['data'] as Map<String, dynamic>?) ?? pcosResult;
        final shap = (data['shap_values'] as Map<String, dynamic>?) ??
            (data['feature_contributions'] as Map<String, dynamic>?) ?? {};
        final features = (data['features'] as Map<String, dynamic>?) ?? {};
        final rawVals = (data['raw_values'] as Map<String, dynamic>?) ??
            (data['feature_values'] as Map<String, dynamic>?) ??
            features;
        final vsLast = (data['vs_last_week'] as Map<String, dynamic>?) ??
            (data['week_over_week'] as Map<String, dynamic>?) ?? {};

        if (shap.isNotEmpty) {
          _items = shap.entries.map((e) {
            final name = e.key;
            final shapVal = (e.value as num).toDouble();
            final rawVal = (rawVals[name]?.toString()) ?? '—';
            final shapStr = shapVal.abs().toStringAsFixed(2);
            final deltaStr = vsLast.containsKey(name)
                ? '${shapVal >= 0 ? '+' : ''}${shapVal.toStringAsFixed(2)} vs last wk'
                : '—';
            return _BreakdownItem(name, rawVal, shapStr, deltaStr, shapVal >= 0);
          }).toList()
            ..sort((a, b) => double.parse(b.shap).compareTo(double.parse(a.shap)));
        } else {
          _error = 'No SHAP breakdown available yet.';
        }

        if (_items.isNotEmpty) _bars.forward();
      } else {
        _error = 'Unable to load score breakdown.';
      }
    } catch (_) {
      if (mounted) _error = 'Could not load breakdown data.';
    }
    if (mounted) setState(() => _loading = false);
  }

  String _mlSubLabel(String name) {
    const map = {
      'CycleWithPeakorNot': 'anovulatory_rate',
      'LengthofCycle': 'mean_cycle_len',
      'LengthofLutealPhase': 'mean_luteal · luteal_std',
      'TotalMensesScore': 'mean_menses_score',
      'CLV': 'cycle variability SD',
      'n_cycles': 'logged cycles',
    };
    return map[name] ?? '';
  }

  String _descriptionFor(String name) {
    const defaults = {
      'LH/FSH Ratio': 'Elevated LH ratio contributes to hormonal imbalance risk.',
      'Fasting Insulin': 'Higher insulin levels indicate insulin resistance, a key PMOS driver.',
      'CycleWithPeakorNot': 'Anovulatory cycles detected — no ovulation peak logged this cycle.',
      'LengthofCycle': 'Irregular cycle length (oligomenorrhea) confirms irregular cycles.',
      'Ovarian Volume': 'Enlarged ovaries with multiple follicles detected.',
      'LengthofLutealPhase': 'Luteal phase computed from cycle length minus estimated ovulation day.',
      'BMI': 'Your BMI is within a healthy range, lowering overall risk.',
      'TotalMensesScore': 'Bleeding intensity score derived from daily flow logs.',
      'Hirsutism Score': 'Modified Ferriman-Gallwey score indicates hair growth level.',
      'PHQ-4 Score': 'Psychological distress score from daily mood check-ins.',
      'HbA1c': 'HbA1c reflects average blood glucose over the past 3 months.',
      'Acne Severity': 'Acne severity logged from evening check-ins.',
      'CLV': 'Cycle Length Variability — SD of cycle lengths exceeding normal threshold.',
      'n_cycles': 'Number of logged cycles — more cycles improve model confidence.',
    };
    return defaults[name] ?? 'This feature contributes to your overall risk assessment.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Score Breakdown',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('SHAP feature contributions',
              style: AppTextStyles.smallText),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.primary))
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
                      color: AppColors.warningAmber.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.warningAmber.withOpacity(0.3))),
                  child: Row(children: [
                    const Icon(Icons.info_outline, size: 14, color: AppColors.warningAmber),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_error!, style: AppTextStyles.smallText)),
                  ]),
                ),
              // Cycle variables info banner
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: AppColors.primary.withOpacity(0.15)),
                ),
                child: const Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Icon(Icons.info_outline,
                      size: 13, color: AppColors.primary),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Cycle variables (CycleWithPeakorNot, LengthofCycle, LengthofLutealPhase, '
                      'TotalMensesScore, CLV) are logged via Period Tracking and contribute directly to the risk model.',
                      style: TextStyle(
                          fontSize: 11, color: AppColors.textMedium),
                    ),
                  ),
                ]),
              ),

              ..._items.map((item) => Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                    color: (item.positive
                                            ? AppColors.riskHigh
                                            : AppColors.riskLow)
                                        .withOpacity(0.1),
                                    borderRadius:
                                        BorderRadius.circular(8)),
                                child: Icon(
                                    item.positive
                                        ? Icons.north_east
                                        : Icons.south_east,
                                    size: 15,
                                    color: item.positive
                                        ? AppColors.riskHigh
                                        : AppColors.riskLow)),
                            const SizedBox(width: 10),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text(item.name,
                                      style: AppTextStyles.cardTitle
                                          .copyWith(fontSize: 14)),
                                  Row(children: [
                                    Text(item.rawValue,
                                        style:
                                            AppTextStyles.cardSubtitle),
                                    if (_mlSubLabel(item.name)
                                        .isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets
                                            .symmetric(
                                            horizontal: 6, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: AppColors.primary
                                              .withOpacity(0.08),
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: Text(
                                            _mlSubLabel(item.name),
                                            style: const TextStyle(
                                                fontSize: 9,
                                                color: AppColors.primary,
                                                fontWeight:
                                                    FontWeight.w600)),
                                      ),
                                    ],
                                  ]),
                                ])),
                            Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.end,
                                children: [
                                  Text(
                                      '${item.positive ? '+' : '-'}${item.shap}',
                                      style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: item.positive
                                              ? AppColors.riskHigh
                                              : AppColors.riskLow)),
                                  Text(item.vsLastWk,
                                      style: AppTextStyles.smallText
                                          .copyWith(fontSize: 10)),
                                ]),
                          ]),
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                                value:
                                    double.parse(item.shap) / 0.15 * p,
                                minHeight: 6,
                                backgroundColor: const Color(0xFFEEEEEE),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                    item.positive
                                        ? AppColors.riskHigh
                                        : AppColors.riskLow)),
                          ),
                          const SizedBox(height: 8),
                          Text(_descriptionFor(item.name),
                              style: AppTextStyles.cardSubtitle),
                        ]),
                  )),

              Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                      color: const Color(0xFFF5F5F5),
                      borderRadius: BorderRadius.circular(10)),
                  child: const Row(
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
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Symptom-Based Assessment',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('Fallback mode', style: AppTextStyles.smallText),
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
                border: Border.all(
                    color: AppColors.warningAmber.withOpacity(0.4))),
            child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              const Icon(Icons.warning_amber_rounded,
                  color: AppColors.warningAmber, size: 20),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                Text('Fallback Mode — Symptom Data Only',
                    style:
                        AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                const SizedBox(height: 4),
                const Text(
                    'Clinical lab results are not yet available. Add lab results to improve accuracy.',
                    style: AppTextStyles.cardSubtitle),
              ])),
            ]),
          ),
          const SizedBox(height: 20),
          SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                  onPressed: () {},
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding:
                          const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: const Text('Upload Lab Results',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600)))),
        ]),
      ),
    );
  }
}

// ─── Clinical Referral Screen ─────────────────────────────────────────────────
class ClinicalReferralScreen extends StatelessWidget {
  const ClinicalReferralScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return const _ReferralMainScreen();
  }
}

class _ReferralMainScreen extends StatelessWidget {
  const _ReferralMainScreen();

  static const _evaluations = [
    'Complete hormone panel (FSH, LH, testosterone, DHEA-S)',
    'Pelvic ultrasound to assess ovarian morphology',
    'Fasting glucose and insulin levels',
    'Lipid profile assessment',
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Clinical Referral',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('Specialist recommendation', style: AppTextStyles.smallText),
        ]),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.warningAmber.withOpacity(0.08),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: AppColors.warningAmber.withOpacity(0.35)),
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
                      child: const Text('Urgent',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: Colors.white))),
                  const SizedBox(width: 8),
                  Text('Risk Score: 0.78',
                      style: AppTextStyles.cardSubtitle
                          .copyWith(fontSize: 12)),
                ]),
                const SizedBox(height: 6),
                Text('High Risk Detected',
                    style:
                        AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                const SizedBox(height: 2),
                const Text('Recommend consultation within 2 weeks',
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
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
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
                  const Text('Based on your clinical profile',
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
                      'Elevated androgen levels and irregular cycles suggest PMOS requiring specialist evaluation',
                      style: AppTextStyles.cardSubtitle
                          .copyWith(color: AppColors.textDark, fontSize: 13))),
            ]),
          ),

          const SizedBox(height: 20),
          const _CRSectionLabel('KEY CLINICAL FINDINGS'),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child: const Column(children: [
              Row(children: [
                Expanded(
                    child: _FindingCell(
                        label: 'LH/FSH Ratio',
                        value: '2.8',
                        badge: 'elevated',
                        badgeColor: AppColors.riskHigh,
                        hasBorderRight: true,
                        hasBorderBottom: true)),
                Expanded(
                    child: _FindingCell(
                        label: 'Free Testosterone',
                        value: '48 pg/mL',
                        badge: 'elevated',
                        badgeColor: AppColors.riskHigh,
                        hasBorderBottom: true)),
              ]),
              Row(children: [
                Expanded(
                    child: _FindingCell(
                        label: 'LengthofCycle',
                        value: '45+ days',
                        badge: 'irregular',
                        badgeColor: AppColors.warningAmber,
                        hasBorderRight: true,
                        hasBorderBottom: true)),
                Expanded(
                    child: _FindingCell(
                        label: 'CycleWithPeakorNot',
                        value: 'No peak',
                        badge: 'anovulatory',
                        badgeColor: AppColors.riskHigh,
                        hasBorderBottom: true)),
              ]),
              Row(children: [
                Expanded(
                    child: _FindingCell(
                        label: 'CLV (variability)',
                        value: '±8.2 days',
                        badge: 'high',
                        badgeColor: AppColors.riskHigh,
                        hasBorderRight: true)),
                Expanded(
                    child: _FindingCell(
                        label: 'mFG Score',
                        value: '12',
                        badge: 'elevated',
                        badgeColor: AppColors.riskHigh)),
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
                children: _evaluations.asMap().entries
                    .map((e) => _EvalItem(
                          num: e.key + 1,
                          text: e.value,
                          isLast: e.key == _evaluations.length - 1,
                        ))
                    .toList()),
          ),

          const SizedBox(height: 20),
          const _CRSectionLabel('NEARBY SPECIALISTS'),
          const SizedBox(height: 10),
          const _DoctorCard(
            name: 'Dr. Sarah Chen, MD',
            specialty: 'Reproductive Endocrinology',
            clinic: 'Women\'s Health Specialists',
            address: '123 Medical Center Dr, Suite 400',
            nextAvail: 'Next available: March 15, 2024',
            distance: '2.3 miles',
            phone: '(555) 123-4567',
          ),
          const SizedBox(height: 10),
          const _DoctorCard(
            name: 'Dr. Michael Torres, MD',
            specialty: 'OB/GYN, PMOS Specialist',
            clinic: 'Metro Women\'s Care',
            address: '456 Healthcare Blvd, Floor 2',
            nextAvail: 'Next available: March 18, 2024',
            distance: '4.1 miles',
            phone: '(555) 987-6543',
          ),

          const SizedBox(height: 20),
          Row(children: [
            Expanded(
              child: GestureDetector(
                onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const _ClinicalSummaryPage())),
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
                onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                        builder: (_) => const _ClinicalSummaryPage())),
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(12)),
                  child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                    Icon(Icons.download_outlined,
                        size: 16, color: Colors.white),
                    SizedBox(width: 8),
                    Text('Download PDF',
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
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
                color: const Color(0xFFF5F5F5),
                borderRadius: BorderRadius.circular(8)),
            child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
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
  const _ClinicalSummaryPage();
  @override
  State<_ClinicalSummaryPage> createState() => _ClinicalSummaryState();
}

class _ClinicalSummaryState extends State<_ClinicalSummaryPage> {
  bool _riskOpen = true;
  bool _clinicalOpen = false;
  bool _referralOpen = false;
  String? _userSex;

  @override
  void initState() {
    super.initState();
    _loadSex();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: IconButton(
            icon: const Icon(Icons.arrow_back,
                size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Clinical Summary',
              style: AppTextStyles.cardTitle
                  .copyWith(fontSize: 16, fontWeight: FontWeight.w700)),
          const Text('PDF Preview', style: AppTextStyles.smallText),
        ]),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: GestureDetector(
              onTap: () {},
              child: Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(8)),
                child: const Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.download_outlined,
                      size: 14, color: Colors.white),
                  SizedBox(width: 4),
                  Text('PDF',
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
              Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                  Text('AIM-HER Health Clinical Report',
                      style:
                          AppTextStyles.cardTitle.copyWith(fontSize: 16)),
                  const SizedBox(height: 2),
                  Text('${_userSex == 'male' ? 'MAMH (Metabolic Associated Men Hypogonadism)' : 'PMOS'} Risk Assessment Summary',
                      style: AppTextStyles.cardSubtitle),
                ])),
                const SizedBox(width: 8),
                const Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('Generated: March 10, 2024',
                      style: AppTextStyles.smallText),
                  SizedBox(height: 2),
                  Text('ID: PT-2024-0892',
                      style: AppTextStyles.smallText),
                ]),
              ]),
              const SizedBox(height: 14),
              const Divider(height: 1, color: Color(0xFFF2F4F7)),
              const SizedBox(height: 14),
              const Row(children: [
                Flexible(
                    child: _SummaryInfoCell(
                        icon: Icons.person_outline,
                        label: 'Patient',
                        value: 'Sarah Johnson')),
                Flexible(
                    child: _SummaryInfoCell(
                        icon: Icons.calendar_today_outlined,
                        label: 'Age',
                        value: '28 years')),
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
              Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  const Text('Current Risk Score',
                      style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 4),
                  Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                    Text('0.68',
                        style: AppTextStyles.cardTitle
                            .copyWith(fontSize: 32)),
                    const SizedBox(width: 10),
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 3),
                        decoration: BoxDecoration(
                            color: AppColors.riskHigh.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(20)),
                        child: const Text('High Risk',
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.riskHigh))),
                  ]),
                ]),
                const Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                  Text('vs Previous', style: AppTextStyles.smallText),
                  SizedBox(height: 4),
                  Row(children: [
                    Icon(Icons.north_east,
                        size: 14, color: AppColors.riskHigh),
                    SizedBox(width: 4),
                    Text('+0.16',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: AppColors.riskHigh)),
                  ]),
                ]),
              ]),
              const SizedBox(height: 12),
              const Row(children: [
                Icon(Icons.shield_outlined,
                    size: 14, color: AppColors.textMedium),
                SizedBox(width: 6),
                Text('Model confidence: 89%',
                    style: AppTextStyles.cardSubtitle),
              ]),
              const SizedBox(height: 16),
              const _CRSectionLabel('Risk Drivers (SHAP Analysis)'),
              const SizedBox(height: 12),
              const _SummaryShapBar(
                  label: 'LH/FSH Ratio',
                  value: '2.8',
                  shap: '+0.14',
                  fill: 1.0,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'Fasting Insulin',
                  value: '18 mIU/L',
                  shap: '+0.11',
                  fill: 0.78,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'CycleWithPeakorNot',
                  value: 'No peak',
                  shap: '+0.10',
                  fill: 0.71,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'LengthofCycle',
                  value: '45 days',
                  shap: '+0.09',
                  fill: 0.64,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'Ovarian Volume',
                  value: '12.4 mL',
                  shap: '+0.07',
                  fill: 0.50,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'CLV',
                  value: '±8.2 days',
                  shap: '+0.04',
                  fill: 0.29,
                  color: AppColors.riskHigh),
              const _SummaryShapBar(
                  label: 'BMI',
                  value: '22.8',
                  shap: '-0.04',
                  fill: 0.29,
                  color: AppColors.riskLow),
            ]),
          ),

          const SizedBox(height: 12),
          _CRExpandableSection(
            icon: Icons.description_outlined,
            title: 'Clinical Data',
            isOpen: _clinicalOpen,
            onToggle: () =>
                setState(() => _clinicalOpen = !_clinicalOpen),
            child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              _CRSectionLabel('HORMONES'),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'LH',
                        value: '14.2 mIU/mL',
                        flag: 'HIGH')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(label: 'FSH', value: '5.1 mIU/mL')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'Total Testosterone',
                        value: '68 ng/dL',
                        flag: 'HIGH')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(
                        label: 'Free Testosterone',
                        value: '48 pg/mL',
                        flag: 'HIGH')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child:
                        _LabCell(label: 'DHEA-S', value: '320 μg/dL')),
                Flexible(child: SizedBox.shrink()),
              ]),
              SizedBox(height: 16),
              _CRSectionLabel('METABOLIC'),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'Fasting Glucose', value: '98 mg/dL')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(
                        label: 'Fasting Insulin',
                        value: '18 mIU/L',
                        flag: 'HIGH')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'HOMA-IR',
                        value: '4.4',
                        flag: 'HIGH')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(label: 'HbA1c', value: '5.4%')),
              ]),
              SizedBox(height: 16),

              // ── CYCLE VARIABLES SECTION ────────────────────────────
              _CRSectionLabel('CYCLE VARIABLES'),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'LengthofCycle',
                        value: '45 days',
                        flag: 'HIGH')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(
                        label: 'LengthofMenses', value: '6 days')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'LengthofLutealPhase', value: '11 days')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(
                        label: 'TotalDaysofFertility', value: '5 days')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'CycleWithPeakorNot',
                        value: 'No peak',
                        flag: 'ANOV')),
                SizedBox(width: 10),
                Flexible(
                    child: _LabCell(
                        label: 'CLV (variability)',
                        value: '±8.2 SD',
                        flag: 'HIGH')),
              ]),
              SizedBox(height: 10),
              Row(children: [
                Flexible(
                    child: _LabCell(
                        label: 'TotalMensesScore', value: '2.4 / 3')),
                SizedBox(width: 10),
                Flexible(
                    child:
                        _LabCell(label: 'n_cycles', value: '4 logged')),
              ]),
            ]),
          ),

          const SizedBox(height: 12),
          _CRExpandableSection(
            icon: Icons.warning_amber_rounded,
            title: 'Referral Template',
            isOpen: _referralOpen,
            onToggle: () =>
                setState(() => _referralOpen = !_referralOpen),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                  color: const Color(0xFFFAFAFA),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.cardBorder)),
              child: const Text(
                'CLINICAL REFERRAL REQUEST\n\n'
                'Patient: Sarah Johnson\nDOB: March 15, 1996\nMRN: PT-2024-0892\n\n'
                'Referring Diagnosis: Suspected Polycystic Ovary Syndrome (PMOS)\n\n'
                'Clinical Indication:\nPatient presents with irregular menstrual cycles '
                '(LengthofCycle: 45+ days), anovulatory cycles '
                '(CycleWithPeakorNot: No peak detected), clinical signs of '
                'hyperandrogenism (mFG score: 12), and biochemical evidence of '
                'elevated androgens.\n\n'
                'Key Cycle Findings:\n'
                '- LengthofCycle: 45+ days (oligomenorrhea)\n'
                '- CycleWithPeakorNot: No peak (anovulatory_rate flagged)\n'
                '- CLV (cycle variability): ±8.2 SD (threshold: <5)\n'
                '- LengthofLutealPhase: 11 days\n'
                '- TotalMensesScore: 2.4 / 3\n\n'
                'Key Biochemical Findings:\n'
                '- LH/FSH ratio: 2.8 (elevated)\n'
                '- Free testosterone: 48 pg/mL (elevated)\n'
                '- Evidence of insulin resistance (HOMA-IR: 4.4)\n'
                '- Ovarian volume: 12.4 mL on imaging\n\n'
                'Urgency: Within 2 weeks recommended.',
                style: TextStyle(
                    fontSize: 13,
                    height: 1.6,
                    fontFamily: 'monospace',
                    color: Color(0xFF344054)),
              ),
            ),
          ),

          const SizedBox(height: 16),
          Row(children: [
            Flexible(
                child: _SummaryActionBtn(
                    icon: Icons.download_outlined,
                    label: 'Download',
                    onTap: () {})),
            const SizedBox(width: 10),
            Flexible(
                child: _SummaryActionBtn(
                    icon: Icons.share_outlined,
                    label: 'Share',
                    onTap: () {})),
            const SizedBox(width: 10),
            Flexible(
                child: _SummaryActionBtn(
                    icon: Icons.print_outlined,
                    label: 'Print',
                    onTap: () {})),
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
      child:
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
                      style: AppTextStyles.cardTitle
                          .copyWith(fontSize: 15))),
              Icon(
                  isOpen
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  color: AppColors.textMedium),
            ]),
          ),
        ),
        if (isOpen) ...[
          const Divider(height: 1, color: Color(0xFFF2F4F7)),
          Padding(
              padding: const EdgeInsets.all(16), child: child),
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
        padding:
            const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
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
                    ? const BorderSide(color: AppColors.cardBorder)
                    : BorderSide.none,
                bottom: hasBorderBottom
                    ? const BorderSide(color: AppColors.cardBorder)
                    : BorderSide.none)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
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
                padding: const EdgeInsets.symmetric(
                    horizontal: 6, vertical: 2),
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
  const _EvalItem(
      {required this.num, required this.text, this.isLast = false});
  @override
  Widget build(BuildContext context) => Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(
              horizontal: 14, vertical: 14),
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
        if (!isLast)
          const Divider(height: 1, indent: 50, endIndent: 14),
      ]);
}

class _DoctorCard extends StatelessWidget {
  final String name, specialty, clinic, address, nextAvail, distance, phone;
  const _DoctorCard(
      {required this.name,
      required this.specialty,
      required this.clinic,
      required this.address,
      required this.nextAvail,
      required this.distance,
      required this.phone});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
          Row(children: [
            Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: const Color(0xFFE8F5F2),
                    borderRadius: BorderRadius.circular(20)),
                child: const Icon(Icons.person_outline,
                    color: AppColors.primary, size: 22)),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
              Text(name,
                  style:
                      AppTextStyles.cardTitle.copyWith(fontSize: 15)),
              Text(specialty, style: AppTextStyles.cardSubtitle),
            ])),
            Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(20)),
                child: Text(distance,
                    style: AppTextStyles.smallText.copyWith(
                        color: AppColors.primary,
                        fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 10),
          _DoctorRow(icon: Icons.business_outlined, text: clinic),
          const SizedBox(height: 4),
          _DoctorRow(icon: Icons.location_on_outlined, text: address),
          const SizedBox(height: 4),
          _DoctorRow(
              icon: Icons.calendar_today_outlined, text: nextAvail),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: Container(
                    padding:
                        const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                        border: Border.all(color: AppColors.cardBorder),
                        borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(10),
                            bottomLeft: Radius.circular(10))),
                    child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                      const Icon(Icons.phone_outlined,
                          size: 16, color: AppColors.textMedium),
                      const SizedBox(width: 8),
                      Text(phone,
                          style: AppTextStyles.cardSubtitle),
                    ]))),
            Container(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                decoration: const BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.only(
                        topRight: Radius.circular(10),
                        bottomRight: Radius.circular(10))),
                child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  Text('Book',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14)),
                  SizedBox(width: 4),
                  Icon(Icons.open_in_new,
                      color: Colors.white, size: 14),
                ])),
          ]),
        ]),
      );
}

class _DoctorRow extends StatelessWidget {
  final IconData icon;
  final String text;
  const _DoctorRow({required this.icon, required this.text});
  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(icon, size: 14, color: AppColors.textMedium),
        const SizedBox(width: 6),
        Expanded(
            child: Text(text, style: AppTextStyles.cardSubtitle)),
      ]);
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
          Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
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
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: color)),
            ]),
          ]),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
                value: fill,
                minHeight: 6,
                backgroundColor: const Color(0xFFEEEEEE),
                valueColor: AlwaysStoppedAnimation<Color>(color)),
          ),
        ]),
      );
}

class _LabCell extends StatelessWidget {
  final String label, value;
  final String? flag;
  const _LabCell(
      {required this.label, required this.value, this.flag});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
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
                  padding: const EdgeInsets.symmetric(
                      horizontal: 6, vertical: 2),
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
          Text(label,
              style: AppTextStyles.smallText.copyWith(fontSize: 11)),
          Text(value,
              style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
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
            Text(label,
                style: AppTextStyles.smallText.copyWith(fontSize: 12)),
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
          ..color = const Color(0xFFEEEEEE)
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
          ..color = const Color(0xFF222222)
          ..strokeWidth = 2.5
          ..strokeCap = StrokeCap.round);
    canvas.drawCircle(
        Offset(cx, cy), 5, Paint()..color = const Color(0xFF222222));
  }

  @override
  bool shouldRepaint(_MultiColorGaugePainter o) => o.value != value;
}

class _TrendLinePainter extends CustomPainter {
  final double progress;
  final List<double> scores;
  final List<String> dates;
  const _TrendLinePainter(
      {required this.progress,
      required this.scores,
      required this.dates});
  @override
  void paint(Canvas canvas, Size size) {
    if (scores.isEmpty) return;
    final w = size.width;
    final h = size.height - 20;
    const minY = 0.0;
    const maxY = 1.0;
    final gridPaint = Paint()
      ..color = const Color(0xFFEEEEEE)
      ..strokeWidth = 1;
    for (final v in [0.0, 0.25, 0.5, 0.75, 1.0]) {
      final y = h - (v - minY) / (maxY - minY) * h;
      canvas.drawLine(Offset(0, y), Offset(w, y), gridPaint);
      if (v == 0.75) {
        _drawDashedLine(canvas, Offset(0, y), Offset(w, y),
            const Color(0xFFE53935));
        _drawLabel(canvas, 'High', Offset(w - 28, y - 8),
            const Color(0xFFE53935));
      }
      if (v == 0.5) {
        _drawDashedLine(canvas, Offset(0, y), Offset(w, y),
            const Color(0xFFFFCA28));
        _drawLabel(canvas, 'Moderate', Offset(w - 52, y - 8),
            const Color(0xFFFFCA28));
      }
      final tp = TextPainter(
          text: TextSpan(
              text: v.toStringAsFixed(2),
              style: const TextStyle(
                  color: Color(0xFF9E9E9E), fontSize: 9)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, Offset(0, y - 10));
    }
    final n = scores.length;
    Offset pt(int i) => Offset(i / (n - 1) * w,
        h - (scores[i] - minY) / (maxY - minY) * h);
    final fill = Path()..moveTo(pt(0).dx, h);
    for (int i = 0; i < n; i++) {
      if (i / (n - 1) > progress) break;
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
      if (i / (n - 1) > progress) break;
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
      if (i / (n - 1) > progress) break;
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
              style: const TextStyle(
                  color: Color(0xFF9E9E9E), fontSize: 9)),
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

  void _drawLabel(
      Canvas c, String text, Offset pos, Color color) {
    TextPainter(
        text: TextSpan(
            text: text,
            style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w600)),
        textDirection: TextDirection.ltr)
      ..layout()
      ..paint(c, pos);
  }

  @override
  bool shouldRepaint(_TrendLinePainter o) => o.progress != progress;
}

// ─── Data models ──────────────────────────────────────────────────────────────
class _Factor {
  final String name;
  final double value;
  final bool positive;
  const _Factor(this.name, this.value, this.positive);
}

class _Explanation {
  final String name, body;
  const _Explanation(this.name, this.body);
}

class _WeekEntry {
  final String week, date;
  final double score, delta;
  const _WeekEntry(this.week, this.date, this.score, this.delta);
}

class _BreakdownItem {
  final String name, rawValue, shap, vsLastWk;
  final bool positive;
  const _BreakdownItem(
      this.name, this.rawValue, this.shap, this.vsLastWk, this.positive);
}