import 'package:ai_mshm/notification_provider.dart';
import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'disease_risk_calculator.dart';

/// Mobile equivalent of the web app's `/weekly-tools/results` page — pulls
/// the 9-healthCondition Mood & Cognitive model and renders it with the shared
/// CategorizedRiskTable widget (Mental Health / Metabolic Health /
/// Cardiovascular & Neurological / Reproductive Health), the same widget
/// now used by every individual assessment result screen too.
class WeeklyToolsResultsScreen extends StatefulWidget {
  const WeeklyToolsResultsScreen({super.key});
  @override
  State<WeeklyToolsResultsScreen> createState() => _WeeklyToolsResultsScreenState();
}

class _WeeklyToolsResultsScreenState extends State<WeeklyToolsResultsScreen> {
  bool _loading = true;
  CategorizedMoodRisks? _risks;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final risks = await DiseaseRiskCalculator.fetchCategorizedMoodPredictions();
    if (mounted) setState(() { _risks = risks; _loading = false; });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Mood & Cognitive Risk Analysis',
                      style: TextStyle(color: Colors.white, fontSize: 19,
                          fontWeight: FontWeight.w700)),
                  Text('Based on your mental health check-ins',
                      style: TextStyle(color: Colors.white70, fontSize: 13)),
                ]),
              ]),
            ),
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : (_risks == null || _risks!.isEmpty)
                  ? _emptyState()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.all(16),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          CategorizedRiskTable(risks: _risks!),
                          const SizedBox(height: 8),
                          Row(children: [
                            Expanded(
                              child: OutlinedButton(
                                onPressed: () => Navigator.pop(context),
                                style: OutlinedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 14),
                                  side: const BorderSide(color: AppColors.cardBorder),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14)),
                                ),
                                child: const Text('Back',
                                    style: TextStyle(color: AppColors.textDark,
                                        fontWeight: FontWeight.w700)),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: ElevatedButton(
                                onPressed: () => Navigator.pushNamedAndRemoveUntil(
                                    context, AppRoutes.dashboard, (r) => false),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  padding: const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14)),
                                ),
                                child: const Text('Back to Dashboard',
                                    style: TextStyle(color: Colors.white,
                                        fontWeight: FontWeight.w700)),
                              ),
                            ),
                          ]),
                        ]),
                      ),
                    ),
        ),
      ]),
    );
  }

  Widget _emptyState() => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            const SizedBox(height: 60),
            const Icon(Icons.insights, size: 44, color: AppColors.textMedium),
            const SizedBox(height: 16),
            Text('Not enough data yet', textAlign: TextAlign.center,
                style: AppTextStyles.cardTitle.copyWith(fontSize: 17)),
            const SizedBox(height: 8),
            const Text(
              'This analysis needs at least 3 days of Mental Wellness, Mood '
              'Check, Focus & Memory or Sleep Quality logs. Keep completing '
              'your Daily and Continuous Tools and check back here.',
              textAlign: TextAlign.center,
              style: AppTextStyles.cardSubtitle,
            ),
          ],
        ),
      );
}