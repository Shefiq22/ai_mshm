import 'package:ai_mshm/app_colors.dart';
import 'package:ai_mshm/app_textstyles.dart';
import 'package:ai_mshm/widgets.dart';
import 'package:file_picker/file_picker.dart';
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
  late final TabController _tabs = TabController(length: 3, vsync: this);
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
    'Progesterone (ng/mL)': TextEditingController(),
    'Prolactin (ng/mL)': TextEditingController(),
    'Oestradiol (pg/mL)': TextEditingController(),
  };

  // API field key mapping: display label → snake_case backend key
  // (must match the /direct/lab-results supported keys exactly).
  static const Map<String, String> _apiKeys = {
    'LH (IU/L)': 'lh',
    'FSH (IU/L)': 'fsh',
    'AMH (ng/mL)': 'amh',
    'Free Testosterone (pg/mL)': 'testosterone',
    'DHEAS (μg/dL)': 'dheas',
    'Fasting Glucose (mg/dL)': 'glucose',
    'Fasting Insulin (μIU/mL)': 'fasting_insulin',
    'HbA1c (%)': 'hba1c',
    'TSH (mIU/L)': 'tsh',
    'Progesterone (ng/mL)': 'progesterone',
    'Prolactin (ng/mL)': 'prolactin',
    'Oestradiol (pg/mL)': 'estradiol',
  };
  static final Map<String, String> _labelsByApiKey = {
    for (final e in _apiKeys.entries) e.value: e.key,
  };

  bool _uploading = false;
  bool _saving = false;
  bool _isFemale = false;
  String? _saveError;
  DateTime? _resultDate;

  // Optional per-test clinical context (sent as `context` to the API).
  final _cycleDayCtrl = TextEditingController();
  String? _fasting; // 'yes' | 'no'
  String? _pregnant;
  String? _contraception;
  String? _metformin;
  final Set<String> _symptoms = {};

  static const _symptomOptions = {
    'acne': 'Acne',
    'hirsutism': 'Excess hair growth',
    'hair_loss': 'Hair loss',
    'weight_gain': 'Weight gain',
    'missed_periods': 'Missed periods',
  };

  // Upload flow state: the document id links saved values back to the
  // uploaded report (POST /direct/lab-results document_id).
  String? _documentId;
  String? _uploadedFileName;
  String? _extractionStatus;

  // Saved-results history (GET /direct/lab-results/).
  List<Map<String, dynamic>> _history = [];
  bool _loadingHistory = false;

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
  void initState() {
    super.initState();
    _loadHistory();
    _loadPatientGender();
  }

  Future<void> _loadPatientGender() async {
    try {
      final response = await ApiService.getMe();
      if (!mounted || !ApiService.isSuccess(response)) return;
      final data = response['data'];
      final gender = data is Map ? data['gender'] : null;
      setState(() => _isFemale = '$gender'.trim().toLowerCase() == 'female');
    } catch (_) {
      // Female-specific context stays hidden until the profile is confirmed.
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _cycleDayCtrl.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// Builds the optional `context` payload for POST /direct/lab-results/.
  /// Only non-empty values are sent; the backend fills the rest from the
  /// user's profile.
  Map<String, dynamic> _buildContext() {
    final ctx = <String, dynamic>{};
    final day = int.tryParse(_cycleDayCtrl.text.trim());
    if (_isFemale && day != null && day >= 1 && day <= 45) ctx['cycle_day'] = day;
    if (_fasting != null) ctx['fasting_confirmed'] = _fasting == 'yes';
    if (_isFemale && _pregnant != null) ctx['pregnant'] = _pregnant == 'yes';
    if (_isFemale && _contraception != null) {
      ctx['hormonal_contraception'] = _contraception == 'yes';
    }
    if (_metformin != null) ctx['metformin'] = _metformin == 'yes';
    final symptoms = _symptoms.where((s) => _isFemale || s != 'missed_periods').toList();
    if (symptoms.isNotEmpty) ctx['symptoms'] = symptoms;
    return ctx;
  }

  Future<void> _loadHistory() async {
    setState(() => _loadingHistory = true);
    try {
      final res = await ApiService.getLabResults();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final data = res['data'];
        setState(() {
          _history = data is List
              ? data.whereType<Map<String, dynamic>>().toList()
              : const [];
        });
      }
    } catch (_) {
      // History is best-effort — the entry form still works offline of it.
    } finally {
      if (mounted) setState(() => _loadingHistory = false);
    }
  }

  /// Collects only the filled fields as {api_key: value} for the API.
  Map<String, double> _collectValues() {
    final values = <String, double>{};
    for (final entry in _fields.entries) {
      final val = double.tryParse(entry.value.text.trim());
      final apiKey = _apiKeys[entry.key];
      if (val != null && apiKey != null && val >= 0) {
        values[apiKey] = val;
      }
    }
    return values;
  }

  Future<void> _saveLabResults() async {
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final values = _collectValues();
      if (values.isEmpty) {
        setState(() {
          _saveError = 'Please enter at least one lab value before saving.';
          _saving = false;
        });
        return;
      }

      // POST /direct/lab-results/ — values nested under "values"; the
      // document_id links entries saved from an uploaded report.
      final res = await ApiService.saveLabResults(
        values: values,
        resultDate: _resultDate == null
            ? null
            : '${_resultDate!.year}-${_resultDate!.month.toString().padLeft(2, '0')}-${_resultDate!.day.toString().padLeft(2, '0')}',
        documentId: _documentId,
        context: _buildContext(),
      );
      if (!mounted) return;
      if (!ApiService.isSuccess(res)) {
        final msg = res['message'] ?? res['detail'] ?? res['error'];
        setState(() {
          _saveError = msg is String && msg.isNotEmpty
              ? msg
              : 'Could not save lab results. Please try again.';
          _saving = false;
        });
        return;
      }

      setState(() {
        _saving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Lab results saved ✓'),
        backgroundColor: AppColors.primary,
      ));
      _loadHistory();
      Navigator.pop(context);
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

  /// Picks a PDF/JPG/PNG (≤10 MB), uploads it to /direct/lab-documents/ and
  /// prefills the entry form with the extracted candidate values for review.
  Future<void> _pickAndUpload() async {
    if (_uploading) return;
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
    );
    final picked = result?.files.single;
    final path = picked?.path;
    if (picked == null || path == null || !mounted) return;

    // Client-side guard matching the API limit (10 MB).
    if (picked.size > 10 * 1024 * 1024) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('File is over 10 MB. Please choose a smaller file.')));
      return;
    }

    setState(() {
      _uploading = true;
      _saveError = null;
    });
    try {
      final res = await ApiService.uploadLabDocument(path);
      if (!mounted) return;
      if (!ApiService.isSuccess(res)) {
        final msg = res['message'] ?? res['detail'] ?? res['error'];
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(msg is String && msg.isNotEmpty
                ? msg
                : 'Upload failed. Please try again.')));
        return;
      }
      final data = res['data'];
      if (data is! Map) return;
      final doc = Map<String, dynamic>.from(data);
      _documentId = doc['id']?.toString();
      _uploadedFileName = doc['original_filename']?.toString() ??
          picked.name;
      _extractionStatus = doc['extraction_status']?.toString();

      // Prefill the form with extracted candidate values — the patient must
      // review/edit before saving (API treats them as suggestions).
      final extracted = doc['extracted_values'];
      if (extracted is Map) {
        for (final e in extracted.entries) {
          final label = _labelsByApiKey[e.key.toString()];
          final controller = label == null ? null : _fields[label];
          if (controller != null) {
            controller.text = e.value?.toString() ?? '';
          }
        }
      }
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_extractionStatus == 'review'
            ? 'Values extracted — review and save below.'
            : 'Report uploaded — enter values manually below.'),
        backgroundColor: AppColors.primary,
      ));
      // Jump to the manual tab so the patient reviews the prefilled values.
      _tabs.animateTo(0);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Upload failed. Check your connection and retry.')));
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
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
          tabs: const [
            Tab(text: 'Manual Entry'),
            Tab(text: 'Upload Report'),
            Tab(text: 'History'),
          ],
        ),
      ),
      body: TabBarView(controller: _tabs, children: [
        // ── Manual Entry ────────────────────────────────────────────────
        SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Test date — optional, sent as result_date.
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _resultDate ?? DateTime.now(),
                    firstDate: DateTime(2000),
                    lastDate: DateTime.now(),
                  );
                  if (picked != null && mounted) {
                    setState(() => _resultDate = picked);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 12),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.inputBorder),
                  ),
                  child: Row(children: [
                    const Icon(Icons.calendar_today_outlined,
                        size: 18, color: AppColors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _resultDate == null
                            ? 'Test date (optional)'
                            : 'Test date: ${_resultDate!.year}-${_resultDate!.month.toString().padLeft(2, '0')}-${_resultDate!.day.toString().padLeft(2, '0')}',
                        style: AppTextStyles.inputText,
                      ),
                    ),
                    if (_resultDate != null)
                      GestureDetector(
                        onTap: () => setState(() => _resultDate = null),
                        child: Icon(Icons.close,
                            size: 16, color: AppColors.textLight),
                      ),
                  ]),
                ),
              ),
            ),

            // Test context (optional) — improves server-side interpretation.
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.cardBorder),
              ),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Test context (optional)',
                        style: AppTextStyles.cardTitle
                            .copyWith(fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(
                        'Helps interpretation account for timing and medications.',
                        style: AppTextStyles.smallText),
                    const SizedBox(height: 12),
                    if (_isFemale) TextField(
                      controller: _cycleDayCtrl,
                      keyboardType: TextInputType.number,
                      style: AppTextStyles.inputText,
                      decoration: const InputDecoration(
                        labelText: 'Cycle day (1–45)',
                        hintText: 'e.g. 3',
                      ),
                    ),
                    const SizedBox(height: 10),
                    _contextToggle('Fasting sample', _fasting,
                        (v) => setState(() => _fasting = v)),
                    if (_isFemale) _contextToggle('Currently pregnant', _pregnant,
                        (v) => setState(() => _pregnant = v)),
                    if (_isFemale) _contextToggle('On hormonal contraception',
                        _contraception,
                        (v) => setState(() => _contraception = v)),
                    _contextToggle('Taking metformin', _metformin,
                        (v) => setState(() => _metformin = v)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _symptomOptions.entries.where((e) => _isFemale || e.key != 'missed_periods').map((e) {
                        final selected = _symptoms.contains(e.key);
                        return FilterChip(
                          label: Text(e.value,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: selected
                                      ? Colors.white
                                      : AppColors.textDark)),
                          selected: selected,
                          onSelected: (on) => setState(() => on
                              ? _symptoms.add(e.key)
                              : _symptoms.remove(e.key)),
                          selectedColor: AppColors.primary,
                          backgroundColor: AppColors.background,
                          side: BorderSide(
                              color: selected
                                  ? AppColors.primary
                                  : AppColors.cardBorder),
                          showCheckmark: false,
                        );
                      }).toList(),
                    ),
                  ]),
            ),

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

        // ── Upload Report tab — PDF/JPG/PNG → /direct/lab-documents/ ──
        SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            const SizedBox(height: 20),
            GestureDetector(
              onTap: _pickAndUpload,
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
                          Text('Uploading & extracting values...',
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
                          Text('Values are extracted for your review',
                              style: AppTextStyles.cardSubtitle),
                        ],
                      ),
              ),
            ),
            if (_uploadedFileName != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: AppColors.primary.withOpacity(0.25)),
                ),
                child: Row(children: [
                  const Icon(Icons.description_outlined,
                      size: 18, color: AppColors.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$_uploadedFileName'
                      '${_extractionStatus == 'review' ? ' — values extracted, review on Manual Entry tab' : ''}',
                      style: AppTextStyles.smallText,
                    ),
                  ),
                ]),
              ),
            ],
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
                    'Extracted values are suggestions only — review and edit '
                    'them on the Manual Entry tab before saving.',
                    style: AppTextStyles.smallText
                        .copyWith(color: AppColors.warningAmber),
                  ),
                ),
              ]),
            ),
          ]),
        ),

        // ── History tab — GET /direct/lab-results/ ──
        _loadingHistory
            ? const Center(child: CircularProgressIndicator())
            : _history.isEmpty
                ? Center(
                    child: Text('No saved lab results yet.',
                        style: AppTextStyles.cardSubtitle))
                : ListView.separated(
                    padding: const EdgeInsets.all(20),
                    itemCount: _history.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (_, i) {
                      final item = _history[i];
                      final values = item['values'];
                      final chips = values is Map
                          ? values.entries
                              .map((e) =>
                                  '${e.key}: ${e.value}')
                              .join('  ·  ')
                          : '';
                      return Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.surfaceWhite,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: AppColors.cardBorder),
                        ),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item['result_date']?.toString() ??
                                    (item['created_at']?.toString() ?? ''),
                                style: AppTextStyles.cardTitle
                                    .copyWith(fontSize: 14),
                              ),
                              if (chips.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(chips, style: AppTextStyles.smallText),
                              ],
                              if (item['interpretation'] is Map) ...[
                                const SizedBox(height: 8),
                                _LabInterpretationView(
                                  interp: Map<String, dynamic>.from(
                                      item['interpretation'] as Map),
                                ),
                              ],
                            ]),
                      );
                    },
                  ),
      ]),
    );
  }

  Widget _yesNoChip(String label, bool selected, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppColors.primary : AppColors.background,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
              color: selected ? AppColors.primary : AppColors.cardBorder),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : AppColors.textMedium)),
      ),
    );
  }

  Widget _contextToggle(
      String label, String? value, ValueChanged<String?> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Expanded(
            child: Text(label,
                style: AppTextStyles.smallText.copyWith(
                    fontSize: 13, color: AppColors.textDark))),
        _yesNoChip('Yes', value == 'yes',
            () => onChanged(value == 'yes' ? null : 'yes')),
        const SizedBox(width: 6),
        _yesNoChip('No', value == 'no',
            () => onChanged(value == 'no' ? null : 'no')),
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
    // The backend has no ultrasound upload endpoint yet (guide: UI-only).
    // Show an honest unavailable state instead of calling a dead endpoint.
    setState(() {
      _status = 4;
      _uploadError =
          'Ultrasound upload is not available yet. Please share scans with '
          'your care team at your clinic for now.';
    });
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
  // Biomarker display list — values populated from the latest saved panel
  // (GET /direct/lab-results/ → values map keyed by API biomarker names).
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
    {
      'name': 'Progesterone',
      'value': null,
      'unit': 'ng/mL',
      'date': null,
      'ok': false
    },
    {
      'name': 'Prolactin',
      'value': null,
      'unit': 'ng/mL',
      'date': null,
      'ok': false
    },
    {
      'name': 'Oestradiol',
      'value': null,
      'unit': 'pg/mL',
      'date': null,
      'ok': false
    },
  ];

  bool _loading = true;
  Map<String, dynamic>? _interpretation;

  @override
  void initState() {
    super.initState();
    _loadClinicalData();
  }

  Future<void> _loadClinicalData() async {
    try {
      // GET /direct/lab-results/ — saved panels store biomarkers under
      // `values` with the supported API keys (lh, fsh, amh, testosterone,
      // dheas, glucose, fasting_insulin, hba1c, tsh, progesterone,
      // prolactin, estradiol).
      final result = await ApiService.getLabResults();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = result['data'];
        if (data is! List || data.isEmpty) return;
        final latest = data.first;
        if (latest is! Map) return;
        final latestMap = Map<String, dynamic>.from(latest);
        final values = latestMap['values'];
        if (latestMap['interpretation'] is Map) {
          _interpretation = Map<String, dynamic>.from(
              latestMap['interpretation'] as Map);
        }
        if (values is! Map) return;
        final rawDate =
            (latest['result_date'] ?? latest['created_at'])?.toString();
        final date = rawDate == null
            ? null
            : rawDate.substring(0, rawDate.length >= 10 ? 10 : rawDate.length);

        // Display name → stored API key.
        const keyMap = {
          'LH': 'lh',
          'FSH': 'fsh',
          'AMH': 'amh',
          'Free Testosterone': 'testosterone',
          'DHEAS': 'dheas',
          'Fasting Glucose': 'glucose',
          'Fasting Insulin': 'fasting_insulin',
          'HbA1c': 'hba1c',
          'TSH': 'tsh',
          'Progesterone': 'progesterone',
          'Prolactin': 'prolactin',
          'Oestradiol': 'estradiol',
        };
        setState(() {
          for (final m in _biomarkers) {
            final apiKey = keyMap[m['name'] as String];
            final raw = apiKey == null ? null : values[apiKey];
            if (raw is num) {
              m['value'] = raw == raw.roundToDouble()
                  ? raw.toStringAsFixed(0)
                  : raw.toStringAsFixed(1);
              m['date'] = date;
              m['ok'] = true;
            }
          }
        });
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

                    if (_interpretation != null) ...[
                      const SizedBox(height: 20),
                      Text('Interpretation', style: AppTextStyles.sectionHeader),
                      const SizedBox(height: 12),
                      _LabInterpretationView(interp: _interpretation!),
                    ],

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

/// Compact renderer for the server-computed `interpretation` payload on a
/// saved lab result (GET/POST /direct/lab-results/). All wording and
/// thresholds come from the backend — this only displays them.
class _LabInterpretationView extends StatelessWidget {
  final Map<String, dynamic> interp;
  const _LabInterpretationView({required this.interp});

  static const _flagLabels = {
    'LOW': 'Low',
    'NORMAL': 'Normal',
    'HIGH': 'High',
    'VERY_HIGH': 'Very high',
    'VERY_LOW': 'Very low',
    'CRITICAL_LOW': 'Critically low',
    'PREDIABETES_RANGE': 'Prediabetes range',
    'DIABETES_RANGE': 'Diabetes range',
    'BORDERLINE': 'Borderline',
    'ELEVATED': 'Elevated',
  };

  static const _pcosTiers = {
    'no_strong_pattern': 'No strong PCOS pattern',
    'some_features': 'Some features consistent with PCOS',
    'consistent': 'Pattern consistent with PCOS',
  };

  Color _flagColor(String? flag) {
    switch (flag) {
      case 'NORMAL':
        return AppColors.riskLow;
      case 'LOW':
      case 'VERY_LOW':
      case 'CRITICAL_LOW':
      case 'DIABETES_RANGE':
      case 'VERY_HIGH':
        return AppColors.riskHigh;
      default:
        return AppColors.warningAmber;
    }
  }

  Widget _flagChip(String? flag) {
    if (flag == null) return const SizedBox.shrink();
    final label = _flagLabels[flag] ?? flag;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: _flagColor(flag).withOpacity(0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _flagColor(flag).withOpacity(0.4)),
      ),
      child: Text(label,
          style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: _flagColor(flag))),
    );
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Text(text.toUpperCase(),
            style: AppTextStyles.smallText.copyWith(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: AppColors.textLight,
                letterSpacing: 0.6)),
      );

  @override
  Widget build(BuildContext context) {
    final alerts = (interp['critical_alerts'] as List?) ?? const [];
    final allPatterns = ((interp['patterns'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final patterns =
        allPatterns.where((p) => p['suppressed'] != true).toList();
    final suppressed =
        allPatterns.where((p) => p['suppressed'] == true).toList();
    final notes = (interp['context_notes'] as List?) ?? const [];
    final suggested = (interp['suggested_tests'] as List?) ?? const [];
    final disclaimer = interp['disclaimer']?.toString() ?? '';
    final pcos = interp['pcos_pattern'];
    final parameters =
        (interp['parameters'] as Map?)?.cast<String, dynamic>() ?? const {};
    final derived =
        (interp['derived'] as Map?)?.cast<String, dynamic>() ?? const {};

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.primary.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.primary.withOpacity(0.2)),
      ),
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.science_outlined,
              size: 16, color: AppColors.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Result interpretation',
                style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
          ),
        ]),
        const SizedBox(height: 8),
        for (final a in alerts)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(
                  a['severity'] == 'urgent'
                      ? Icons.error_outline
                      : Icons.warning_amber_rounded,
                  size: 14,
                  color: AppColors.riskHigh),
              const SizedBox(width: 6),
              Expanded(
                  child: Text(a['message']?.toString() ?? '',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.riskHigh))),
            ]),
          ),
        if (pcos is Map)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.primary.withOpacity(0.3)),
            ),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('PCOS pattern score',
                            style: AppTextStyles.smallText.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textDark)),
                        Text('${pcos['score'] ?? 0}/6',
                            style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary)),
                      ]),
                  Text(
                      _pcosTiers[pcos['tier']] ?? pcos['tier']?.toString() ?? '',
                      style: AppTextStyles.smallText.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: AppColors.primary)),
                  if (pcos['message'] != null)
                    Text(pcos['message'].toString(),
                        style: AppTextStyles.smallText.copyWith(fontSize: 11)),
                ]),
          ),
        if (parameters.isNotEmpty || derived.isNotEmpty) ...[
          _sectionLabel('Your values'),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: Column(children: [
              for (final e in parameters.entries)
                Builder(builder: (_) {
                  final p = Map<String, dynamic>.from(e.value as Map);
                  return Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      border: Border(
                          bottom: BorderSide(
                              color: AppColors.cardBorder, width: 0.5)),
                    ),
                    child: Row(children: [
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(p['label']?.toString() ?? e.key,
                                  style: AppTextStyles.smallText.copyWith(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textDark)),
                              Text(
                                  '${p['value']} ${p['unit']} · ref ${p['reference']}',
                                  style: AppTextStyles.smallText.copyWith(
                                      fontSize: 10,
                                      color: AppColors.textLight)),
                              if (p['flag'] == null &&
                                  p['flag_meaning'] != null)
                                Text('no flag — ranges not validated for this profile',
                                    style: AppTextStyles.smallText.copyWith(
                                        fontSize: 10,
                                        color: AppColors.warningAmber)),
                            ]),
                      ),
                      _flagChip(p['flag'] as String?),
                    ]),
                  );
                }),
              for (final e in derived.entries)
                Builder(builder: (_) {
                  final d = Map<String, dynamic>.from(e.value as Map);
                  final label = e.key == 'homa_ir'
                      ? 'HOMA-IR (insulin resistance index)'
                      : 'LH:FSH ratio';
                  return Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 8),
                    color: AppColors.surfaceLight.withOpacity(0.5),
                    child: Row(children: [
                      Expanded(
                        child: Text(label,
                            style: AppTextStyles.smallText.copyWith(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.textDark)),
                      ),
                      Text('${d['value']}',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const SizedBox(width: 6),
                      _flagChip(d['flag'] as String?),
                    ]),
                  );
                }),
            ]),
          ),
        ],
        for (final p in patterns)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text('${p['name']} — ${p['confidence']}',
                          style: AppTextStyles.smallText.copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                    ),
                  ]),
                  Text(p['message']?.toString() ?? '',
                      style: AppTextStyles.smallText.copyWith(fontSize: 11)),
                  if (p['reason'] != null &&
                      (p['reason'] as String).isNotEmpty)
                    Text(p['reason'].toString(),
                        style: AppTextStyles.smallText.copyWith(
                            fontSize: 10, color: AppColors.textLight)),
                  if (p['missing_inputs'] is List &&
                      (p['missing_inputs'] as List).isNotEmpty)
                    Text(
                        'To improve this result, add: ${(p['missing_inputs'] as List).join(', ')}.',
                        style: AppTextStyles.smallText.copyWith(
                            fontSize: 10, color: AppColors.textLight)),
                  if (p['next_steps'] is List &&
                      (p['next_steps'] as List).isNotEmpty)
                    Text(
                        'Next step: ${(p['next_steps'] as List).join(' · ')}',
                        style: AppTextStyles.smallText.copyWith(
                            fontSize: 10, color: AppColors.textLight)),
                ]),
          ),
        if (suppressed.isNotEmpty) ...[
          _sectionLabel('Not evaluated'),
          for (final p in suppressed)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(p['name']?.toString() ?? '',
                        style: AppTextStyles.smallText.copyWith(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textLight)),
                    Text(
                        p['suppression_note']?.toString() ??
                            'Not evaluated with the information provided.',
                        style: AppTextStyles.smallText.copyWith(
                            fontSize: 10, color: AppColors.textLight)),
                  ]),
            ),
        ],
        if (patterns.isEmpty && alerts.isEmpty)
          Text('No strong patterns stood out in these results.',
              style: AppTextStyles.smallText.copyWith(fontSize: 12)),
        if (notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              notes.map((n) => '• $n').join('\n'),
              style: AppTextStyles.smallText.copyWith(
                  fontSize: 10, color: AppColors.textLight, height: 1.4),
            ),
          ),
        if (suggested.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Tests that could add confidence: ${suggested.join(', ')}.',
              style: AppTextStyles.smallText.copyWith(
                  fontSize: 10, color: AppColors.textLight, height: 1.4),
            ),
          ),
        if (disclaimer.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(disclaimer,
                style: AppTextStyles.smallText.copyWith(
                    fontSize: 10, color: AppColors.textLight)),
          ),
      ]),
    );
  }
}
