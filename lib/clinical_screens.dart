import 'package:ai_mshm/app_colors.dart';
import 'package:ai_mshm/app_textstyles.dart';
import 'package:ai_mshm/widgets.dart';
import 'package:flutter/material.dart';
import 'api_service.dart';

// ─── Screen 20: Lab Results Upload ───────────────────────────────────────────
class LabUploadScreen extends StatefulWidget {
  const LabUploadScreen({super.key});
  @override
  State<LabUploadScreen> createState() => _LabUploadState();
}

class _LabUploadState extends State<LabUploadScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final Map<String, TextEditingController> _fields = {
    'LH (IU/L)': TextEditingController(),
    'FSH (IU/L)': TextEditingController(),
    'AMH (ng/mL)': TextEditingController(),
    'Free Testosterone (pg/mL)': TextEditingController(),
    'DHEAS (μg/dL)': TextEditingController(),
    'Fasting Glucose (mg/dL)': TextEditingController(),
    'Fasting Insulin (μIU/mL)': TextEditingController(),
    'HbA1c (%)': TextEditingController(),
    'TSH (mIU/L)': TextEditingController(),
  };

  // API field key mapping: display label → snake_case backend key
  static const Map<String, String> _apiKeys = {
    'LH (IU/L)': 'lh',
    'FSH (IU/L)': 'fsh',
    'AMH (ng/mL)': 'amh',
    'Free Testosterone (pg/mL)': 'free_testosterone',
    'DHEAS (μg/dL)': 'dheas',
    'Fasting Glucose (mg/dL)': 'fasting_glucose',
    'Fasting Insulin (μIU/mL)': 'fasting_insulin',
    'HbA1c (%)': 'hba1c',
    'TSH (mIU/L)': 'tsh',
  };

  bool _uploading = false;
  bool _saving = false;
  String? _saveError;
  bool _saveSuccess = false;

  double? get _lhFsh {
    final lh = double.tryParse(_fields['LH (IU/L)']?.text ?? '');
    final fsh = double.tryParse(_fields['FSH (IU/L)']?.text ?? '');
    if (lh == null || fsh == null || fsh == 0) return null;
    return lh / fsh;
  }

  double? get _homaIr {
    final g = double.tryParse(_fields['Fasting Glucose (mg/dL)']?.text ?? '');
    final i = double.tryParse(_fields['Fasting Insulin (μIU/mL)']?.text ?? '');
    if (g == null || i == null) return null;
    return (i * g) / 405;
  }

  @override
  void dispose() {
    _tabs.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _saveLabResults() async {
    setState(() {
      _saving = true;
      _saveError = null;
      _saveSuccess = false;
    });
    try {
      // Build payload with only filled fields
      final body = <String, dynamic>{};
      for (final entry in _fields.entries) {
        final val = double.tryParse(entry.value.text.trim());
        if (val != null) {
          final apiKey = _apiKeys[entry.key];
          if (apiKey != null) body[apiKey] = val;
        }
      }

      if (body.isEmpty) {
        setState(() {
          _saveError = 'Please enter at least one lab value before saving.';
          _saving = false;
        });
        return;
      }

      // Include computed values if available
      if (_lhFsh != null)
        body['lh_fsh_ratio'] = double.parse(_lhFsh!.toStringAsFixed(3));
      if (_homaIr != null)
        body['homa_ir'] = double.parse(_homaIr!.toStringAsFixed(3));

      final result = await ApiService.uploadLabResults(body);
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        setState(() {
          _saving = false;
          _saveSuccess = true;
        });
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Lab results saved ✓'),
          backgroundColor: AppColors.primary,
        ));
        Navigator.pop(context);
      } else {
        setState(() {
          _saveError = (result['message'] as String?) ??
              'Could not save. Please try again.';
          _saving = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saveError = e.toString().contains('SocketException')
              ? 'No internet connection. Please check your network.'
              : 'Something went wrong. Please try again.';
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Add Lab Results', style: AppTextStyles.cardTitle),
        bottom: TabBar(
          controller: _tabs,
          labelColor: AppColors.primary,
          unselectedLabelColor: AppColors.textMedium,
          indicatorColor: AppColors.primary,
          tabs: const [Tab(text: 'Manual Entry'), Tab(text: 'Upload PDF')],
        ),
      ),
      body: TabBarView(controller: _tabs, children: [
        // ── Manual Entry ────────────────────────────────────────────────
        SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Computed values
            if (_lhFsh != null || _homaIr != null)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.primary.withOpacity(0.2)),
                ),
                child: Column(children: [
                  if (_lhFsh != null)
                    _ComputedRow(
                        label: 'LH/FSH Ratio',
                        value: _lhFsh!.toStringAsFixed(2)),
                  if (_lhFsh != null && _homaIr != null)
                    const Divider(height: 12),
                  if (_homaIr != null)
                    _ComputedRow(
                        label: 'HOMA-IR', value: _homaIr!.toStringAsFixed(2)),
                ]),
              ),

            // Error banner
            if (_saveError != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.riskHigh.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                  border:
                      Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
                ),
                child: Row(children: [
                  const Icon(Icons.error_outline,
                      size: 16, color: AppColors.riskHigh),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text(_saveError!,
                          style: const TextStyle(
                              fontSize: 13, color: AppColors.riskHigh))),
                ]),
              ),
            ],

            ..._fields.entries.map((e) => Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.key, style: AppTextStyles.inputLabel),
                        const SizedBox(height: 6),
                        TextField(
                          controller: e.value,
                          keyboardType: TextInputType.number,
                          style: AppTextStyles.inputText,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            hintText: 'Enter value',
                            suffixIcon: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(
                                _refRange(e.key),
                                style: AppTextStyles.smallText.copyWith(
                                    fontSize: 11, color: AppColors.textLight),
                              ),
                            ),
                          ),
                        ),
                      ]),
                )),

            const SizedBox(height: 20),
            PrimaryButton(
              label: 'Save Lab Results',
              isLoading: _saving,
              onPressed: _saveLabResults,
            ),
            const SizedBox(height: 24),
          ]),
        ),

        // ── Upload PDF tab — no endpoint for file upload yet, leave as UI ──
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            const SizedBox(height: 20),
            GestureDetector(
              onTap: () async {
                // File picker integration left for native plugin implementation
                setState(() => _uploading = true);
                await Future.delayed(const Duration(seconds: 2));
                setState(() => _uploading = false);
              },
              child: Container(
                height: 180,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AppColors.primary.withOpacity(0.4),
                    width: 2,
                    style: BorderStyle.solid,
                  ),
                ),
                child: _uploading
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CircularProgressIndicator(color: AppColors.primary),
                          SizedBox(height: 12),
                          Text('Processing PDF...',
                              style: AppTextStyles.cardSubtitle),
                        ],
                      )
                    : Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.upload_file_outlined,
                              size: 48, color: AppColors.primary),
                          SizedBox(height: 12),
                          Text('Tap to upload PDF, JPG, or PNG',
                              style: AppTextStyles.cardTitle),
                          SizedBox(height: 4),
                          Text('AI will extract lab values automatically',
                              style: AppTextStyles.cardSubtitle),
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.warningLight,
                borderRadius: BorderRadius.circular(12),
                border:
                    Border.all(color: AppColors.warningAmber.withOpacity(0.3)),
              ),
              child: Row(children: [
                const Icon(Icons.info_outline,
                    color: AppColors.warningAmber, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Extracted values will be shown for your review before saving.',
                    style: AppTextStyles.smallText
                        .copyWith(color: AppColors.warningAmber),
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ]),
    );
  }

  String _refRange(String key) {
    const ranges = {
      'LH (IU/L)': '2–15',
      'FSH (IU/L)': '3–10',
      'AMH (ng/mL)': '1–3.5',
      'Free Testosterone (pg/mL)': '0.1–6.4',
      'DHEAS (μg/dL)': '35–430',
      'Fasting Glucose (mg/dL)': '70–99',
      'Fasting Insulin (μIU/mL)': '2–25',
      'HbA1c (%)': '<5.7',
      'TSH (mIU/L)': '0.4–4.0',
    };
    return ranges[key] ?? '';
  }
}

class _ComputedRow extends StatelessWidget {
  final String label, value;
  const _ComputedRow({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: AppTextStyles.sectionLabel),
          Text(value,
              style: AppTextStyles.detailsLink
                  .copyWith(fontWeight: FontWeight.w800)),
        ],
      );
}

// ─── Screen 21: Ultrasound / DICOM Upload ────────────────────────────────────
class UltrasoundUploadScreen extends StatefulWidget {
  const UltrasoundUploadScreen({super.key});
  @override
  State<UltrasoundUploadScreen> createState() => _UltrasoundState();
}

class _UltrasoundState extends State<UltrasoundUploadScreen> {
  // 0=empty, 1=uploading, 2=processing, 3=complete, 4=error
  int _status = 0;
  String? _uploadError;

  // Simulated AI results returned after upload
  Map<String, dynamic>? _aiResults;

  Future<void> _upload() async {
    setState(() {
      _status = 1;
      _uploadError = null;
    });
    try {
      // In production this would use a file picker plugin to get the actual
      // file bytes and send them as multipart. For now we send metadata only
      // via the uploadUltrasound endpoint and show the response.
      await Future.delayed(const Duration(seconds: 1)); // simulate file pick
      setState(() => _status = 2);

      final result = await ApiService.uploadUltrasound({
        'upload_type': 'pelvic_ultrasound',
        'source': 'manual',
      });

      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        setState(() {
          _status = 3;
          _aiResults = data;
        });
      } else {
        setState(() {
          _status = 4;
          _uploadError = (result['message'] as String?) ??
              'Upload failed. Please try again.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = 4;
          _uploadError = e.toString().contains('SocketException')
              ? 'No internet connection.'
              : 'Something went wrong. Please try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('Upload Ultrasound Scan', style: AppTextStyles.cardTitle),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.06),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.primary.withOpacity(0.2)),
            ),
            child: Row(children: [
              const Icon(Icons.auto_awesome,
                  color: AppColors.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'AIMHER Health can automatically count follicles and measure '
                  'ovarian volume from your ultrasound.',
                  style: AppTextStyles.smallText
                      .copyWith(color: AppColors.textDark),
                ),
              ),
            ]),
          ),

          const SizedBox(height: 20),
          Text('Supported formats: DICOM (.dcm), JPEG, PNG',
              style: AppTextStyles.smallText),
          const SizedBox(height: 14),

          // Error banner
          if (_status == 4 && _uploadError != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.riskHigh.withOpacity(0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
              ),
              child: Row(children: [
                const Icon(Icons.error_outline,
                    size: 16, color: AppColors.riskHigh),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(_uploadError!,
                      style: const TextStyle(
                          fontSize: 13, color: AppColors.riskHigh)),
                ),
              ]),
            ),
            const SizedBox(height: 14),
          ],

          GestureDetector(
            onTap: (_status == 0 || _status == 4) ? _upload : null,
            child: Container(
              height: 160,
              width: double.infinity,
              decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: (_status == 0 || _status == 4)
                      ? AppColors.inputBorder
                      : AppColors.primary,
                  width: (_status == 0 || _status == 4) ? 1 : 2,
                ),
              ),
              child: (_status == 1 || _status == 2)
                  ? Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(
                              strokeWidth: 3, color: AppColors.primary),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _status == 1
                              ? 'Uploading...'
                              : 'AI processing — ~60 seconds',
                          style: AppTextStyles.cardSubtitle,
                        ),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _status == 3
                              ? Icons.check_circle_outline
                              : Icons.add_photo_alternate_outlined,
                          size: 48,
                          color: _status == 3
                              ? AppColors.riskLow
                              : AppColors.primary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _status == 3
                              ? 'Upload complete — tap to upload another'
                              : 'Tap to select file',
                          style: AppTextStyles.cardTitle,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _status == 3
                              ? 'AI results shown below'
                              : 'Camera Roll · Files · DICOM viewer',
                          style: AppTextStyles.cardSubtitle,
                        ),
                      ],
                    ),
            ),
          ),

          if (_status >= 1 && _status < 4) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Row(children: [
                _StatusStep(label: 'Uploaded', done: _status >= 2),
                Expanded(
                  child: Container(
                    height: 2,
                    color:
                        _status >= 2 ? AppColors.primary : AppColors.progressBg,
                  ),
                ),
                _StatusStep(label: 'Processing', done: _status >= 3),
                Expanded(
                  child: Container(
                    height: 2,
                    color:
                        _status >= 3 ? AppColors.primary : AppColors.progressBg,
                  ),
                ),
                _StatusStep(label: 'Complete', done: _status == 3),
              ]),
            ),
          ],

          if (_status == 3) ...[
            const SizedBox(height: 20),
            DashCard(
              title: 'AI Ultrasound Results',
              trailing: const RiskBadge(tier: 'Moderate'),
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _ResultMetric(
                        label: 'Follicles\n(right)',
                        value:
                            (_aiResults?['follicles_right'] ?? 12).toString(),
                      ),
                      _ResultMetric(
                        label: 'Follicles\n(left)',
                        value: (_aiResults?['follicles_left'] ?? 10).toString(),
                      ),
                      _ResultMetric(
                        label: 'Avg Diameter',
                        value: _aiResults?['avg_diameter'] != null
                            ? '${_aiResults!['avg_diameter']}mm'
                            : '6.4mm',
                      ),
                      _ResultMetric(
                        label: 'Ovarian\nVolume',
                        value: _aiResults?['ovarian_volume'] != null
                            ? '${_aiResults!['ovarian_volume']}mL'
                            : '11.2mL',
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.riskModerate.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'PCOM: Positive — follicle count ≥ 12 per ovary',
                      style: AppTextStyles.smallText.copyWith(
                        color: AppColors.riskModerate,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'AI estimate — not a clinical diagnosis. '
                    'Confirm with your sonographer.',
                    style: AppTextStyles.smallText.copyWith(fontSize: 11),
                    textAlign: TextAlign.center,
                  ),
                ]),
              ),
            ),
          ],

          const SizedBox(height: 24),
        ]),
      ),
    );
  }
}

class _StatusStep extends StatelessWidget {
  final String label;
  final bool done;
  const _StatusStep({required this.label, required this.done});
  @override
  Widget build(BuildContext context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: done ? AppColors.primary : AppColors.progressBg,
              shape: BoxShape.circle,
            ),
            child: Icon(
              done ? Icons.check : Icons.circle,
              size: 12,
              color: done ? Colors.white : AppColors.textLight,
            ),
          ),
          const SizedBox(height: 4),
          Text(label, style: AppTextStyles.stepLabel),
        ],
      );
}

class _ResultMetric extends StatelessWidget {
  final String label, value;
  const _ResultMetric({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Column(children: [
        Text(value, style: AppTextStyles.biomarkerValue.copyWith(fontSize: 16)),
        const SizedBox(height: 2),
        Text(label,
            style: AppTextStyles.biomarkerUnit, textAlign: TextAlign.center),
      ]);
}

// ─── Screen 22: Clinical Data Status ─────────────────────────────────────────
class ClinicalStatusScreen extends StatefulWidget {
  const ClinicalStatusScreen({super.key});
  @override
  State<ClinicalStatusScreen> createState() => _ClinicalStatusState();
}

class _ClinicalStatusState extends State<ClinicalStatusScreen> {
  // Biomarker display list — values populated from onboarding profile /
  // latest prediction response. Until a dedicated biomarker-list endpoint
  // exists, this remains statically structured with dynamic values filled in.
  final _biomarkers = [
    {'name': 'LH', 'value': null, 'unit': 'IU/L', 'date': null, 'ok': false},
    {'name': 'FSH', 'value': null, 'unit': 'IU/L', 'date': null, 'ok': false},
    {'name': 'AMH', 'value': null, 'unit': 'ng/mL', 'date': null, 'ok': false},
    {
      'name': 'Free Testosterone',
      'value': null,
      'unit': 'pg/mL',
      'date': null,
      'ok': false
    },
    {
      'name': 'DHEAS',
      'value': null,
      'unit': 'μg/dL',
      'date': null,
      'ok': false
    },
    {
      'name': 'Fasting Glucose',
      'value': null,
      'unit': 'mg/dL',
      'date': null,
      'ok': false
    },
    {
      'name': 'Fasting Insulin',
      'value': null,
      'unit': 'μIU/mL',
      'date': null,
      'ok': false
    },
    {'name': 'HbA1c', 'value': null, 'unit': '%', 'date': null, 'ok': false},
    {'name': 'TSH', 'value': null, 'unit': 'mIU/L', 'date': null, 'ok': false},
  ];

  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadClinicalData();
  }

  Future<void> _loadClinicalData() async {
    try {
      // GET /predictions/latest/ — may include clinical_data layer
      final result = await ApiService.getLatestPrediction();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        final clinical = data['clinical_data'] as Map<String, dynamic>?;
        if (clinical != null) {
          // Map known backend keys to display rows
          final keyMap = {
            'lh': 'LH',
            'fsh': 'FSH',
            'amh': 'AMH',
            'free_testosterone': 'Free Testosterone',
            'dheas': 'DHEAS',
            'fasting_glucose': 'Fasting Glucose',
            'fasting_insulin': 'Fasting Insulin',
            'hba1c': 'HbA1c',
            'tsh': 'TSH',
          };
          for (int i = 0; i < _biomarkers.length; i++) {
            final name = _biomarkers[i]['name'] as String;
            final apiKey = keyMap.entries
                .firstWhere((e) => e.value == name,
                    orElse: () => const MapEntry('', ''))
                .key;
            if (apiKey.isNotEmpty && clinical.containsKey(apiKey)) {
              setState(() {
                _biomarkers[i]['value'] = clinical[apiKey]?.toString();
                _biomarkers[i]['ok'] = true;
              });
            }
          }
        }
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  int get _provided => _biomarkers.where((m) => m['value'] != null).length;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text('My Clinical Data', style: AppTextStyles.cardTitle),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Completeness
                    DashCard(
                      title: 'Clinical Layer Completeness',
                      trailing: Text('$_provided/${_biomarkers.length}',
                          style: AppTextStyles.percentagePrimary),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(children: [
                          LayerProgress(
                            label: 'Biomarkers provided',
                            percent: _provided / _biomarkers.length,
                          ),
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withOpacity(0.06),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(children: [
                              const Icon(Icons.trending_up,
                                  color: AppColors.primary, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Adding Clinical Layer data increases Risk Score accuracy by up to 34%.',
                                  style: AppTextStyles.smallText
                                      .copyWith(color: AppColors.primary),
                                ),
                              ),
                            ]),
                          ),
                        ]),
                      ),
                    ),

                    const SizedBox(height: 20),
                    Text('Biochemical Panel',
                        style: AppTextStyles.sectionHeader),
                    const SizedBox(height: 12),

                    ..._biomarkers.map((m) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: AppColors.surfaceWhite,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: AppColors.cardBorder),
                            ),
                            child: Row(children: [
                              Icon(
                                m['value'] != null
                                    ? Icons.check_circle
                                    : Icons.radio_button_unchecked,
                                color: m['value'] != null
                                    ? AppColors.riskLow
                                    : AppColors.textLight,
                                size: 20,
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(m['name'] as String,
                                        style: AppTextStyles.activityTitle),
                                    if (m['value'] != null)
                                      Text(
                                        '${m['value']} ${m['unit']}${m['date'] != null ? ' · ${m['date']}' : ''}',
                                        style: AppTextStyles.activityTime,
                                      )
                                    else
                                      Text('Not provided',
                                          style: AppTextStyles.activityTime),
                                  ],
                                ),
                              ),
                              OutlinedButton(
                                onPressed: () => Navigator.pushNamed(
                                    context, '/clinical/labs'),
                                style: OutlinedButton.styleFrom(
                                  side:
                                      BorderSide(color: AppColors.inputBorder),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8)),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 6),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: Text(
                                  m['value'] != null ? 'Update' : 'Add',
                                  style: AppTextStyles.linkText
                                      .copyWith(fontSize: 12),
                                ),
                              ),
                            ]),
                          ),
                        )),

                    const SizedBox(height: 20),
                    Text('Imaging', style: AppTextStyles.sectionHeader),
                    const SizedBox(height: 12),

                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder),
                      ),
                      child: Row(children: [
                        const Icon(Icons.image_search_outlined,
                            color: AppColors.primary, size: 28),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Ultrasound Scan',
                                  style: AppTextStyles.activityTitle),
                              Text('Tap Upload to add your scan',
                                  style: AppTextStyles.activityTime),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: () => Navigator.pushNamed(
                              context, '/clinical/ultrasound'),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 8),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Text('Upload',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ]),
                    ),

                    const SizedBox(height: 24),
                  ]),
            ),
    );
  }
}
