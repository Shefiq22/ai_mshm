import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';

/// Profile → Health data → Demographics.
///
/// Mirrors the web MyProfileScreen demographics block: view mode lists
/// age/gender/nationality/ethnicity/height/weight/BMI/blood group/genotype
/// from GET /onboarding/profile/; edit mode PATCHes only the fields the user
/// changed via /onboarding/profile/update/ (partial update, empties omitted).
class DemographicsScreen extends StatefulWidget {
  const DemographicsScreen({super.key});

  @override
  State<DemographicsScreen> createState() => _DemographicsScreenState();
}

class _DemographicsScreenState extends State<DemographicsScreen> {
  bool _loading = true;
  bool _editing = false;
  bool _saving = false;
  String? _error;
  Map<String, dynamic> _profile = {};

  // Edit controllers / selections — seeded from _profile on edit start.
  final _heightCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  final _dobCtrl = TextEditingController();
  String? _nationality;
  String? _ethnicity;
  String? _bloodGroup;
  String? _genotype;
  String? _gender;

  static const _nationalities = {
    'nigerian': 'Nigerian',
    'ghanian': 'Ghanaian',
    'kenyan': 'Kenyan',
    'ethiopian': 'Ethiopian',
    'south_african': 'South African',
    'cameroonian': 'Cameroonian',
    'senegalese': 'Senegalese',
    'togolese': 'Togolese',
    'beninese': 'Beninese',
    'ugandan': 'Ugandan',
    'tanzanian': 'Tanzanian',
    'american': 'American (USA)',
    'british': 'British (UK)',
    'canadian': 'Canadian',
    'indian': 'Indian',
    'chinese': 'Chinese',
    'other': 'Other',
    'prefer_not': 'Prefer not to say',
  };

  static const _ethnicities = {
    'african': 'Black African',
    'african_american': 'African American',
    'asian': 'Asian',
    'caucasian': 'White / Caucasian',
    'hispanic': 'Hispanic / Latino',
    'middle_eastern': 'Middle Eastern',
    'other': 'Other',
    'prefer_not_to_say': 'Prefer not to say',
  };

  static const _bloodGroups = [
    'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'
  ];
  static const _genotypes = ['AA', 'AS', 'AC', 'SS', 'SC'];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _heightCtrl.dispose();
    _weightCtrl.dispose();
    _dobCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ApiService.getOnboardingProfile();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final data = (res['data'] as Map<String, dynamic>?) ?? {};
        setState(() {
          _profile = Map<String, dynamic>.from(data);
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = (res['message'] as String?) ?? 'Could not load demographics.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Network error. Please try again.';
        });
      }
    }
  }

  // ── View helpers ──────────────────────────────────────────────────────────

  static String _notSet(String? v) =>
      (v == null || v.trim().isEmpty) ? 'Not set' : v;

  String? _str(String key) {
    final v = _profile[key];
    if (v == null) return null;
    final s = v.toString().trim();
    return s.isEmpty ? null : s;
  }

  String _ageLabel() {
    final age = _profile['age'];
    if (age is num) return '${age.toInt()} years';
    final s = _str('age');
    return s == null ? 'Not set' : '$s years';
  }

  String _genderLabel() {
    final g = _str('gender')?.toLowerCase();
    if (g == 'male') return 'Male';
    if (g == 'female') return 'Female';
    return 'Not set';
  }

  String _nationalityLabel() {
    final v = _str('nationality')?.toLowerCase();
    if (v == null) return 'Not set';
    return _nationalities[v] ?? _str('nationality')!;
  }

  String _ethnicityLabel() {
    final v = _str('ethnicity')?.toLowerCase();
    if (v == null) return 'Not set';
    return _ethnicities[v] ?? _str('ethnicity')!;
  }

  String _heightLabel() {
    final v = _profile['height_cm'];
    if (v is num) return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)} cm';
    final s = _str('height_cm');
    return s == null ? 'Not set' : '$s cm';
  }

  String _weightLabel() {
    final v = _profile['weight_kg'];
    if (v is num) return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)} kg';
    final s = _str('weight_kg');
    return s == null ? 'Not set' : '$s kg';
  }

  double? get _bmi {
    final v = _profile['bmi'];
    if (v is num) return v.toDouble();
    final h = double.tryParse(_str('height_cm') ?? '');
    final w = double.tryParse(_str('weight_kg') ?? '');
    if (h == null || w == null || h <= 0) return null;
    final bmi = w / ((h / 100) * (h / 100));
    return double.parse(bmi.toStringAsFixed(1));
  }

  (String, Color) _bmiStatus() {
    final bmi = _bmi;
    if (bmi == null) return ('Unknown', AppColors.textLight);
    if (bmi < 18.5) return ('Underweight', AppColors.warningAmber);
    if (bmi < 25) return ('Normal', AppColors.riskLow);
    if (bmi < 30) return ('Overweight', AppColors.warningAmber);
    return ('Obese', AppColors.riskHigh);
  }

  // ── Edit mode ─────────────────────────────────────────────────────────────

  void _startEdit() {
    _heightCtrl.text = _str('height_cm') ?? '';
    _weightCtrl.text = _str('weight_kg') ?? '';
    _dobCtrl.text = _str('date_of_birth') ?? '';
    _nationality = _str('nationality')?.toLowerCase();
    _ethnicity = _str('ethnicity')?.toLowerCase();
    _bloodGroup = _str('blood_group');
    _genotype = _str('genotype');
    final g = _str('gender')?.toLowerCase();
    _gender = (g == 'male' || g == 'female') ? g : null;
    setState(() {
      _editing = true;
      _error = null;
    });
  }

  void _cancelEdit() {
    setState(() => _editing = false);
  }

  Future<void> _pickDob() async {
    final current = DateTime.tryParse(_dobCtrl.text.trim());
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? DateTime(1995),
      firstDate: DateTime(1920),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      final iso =
          '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
      _dobCtrl.text = iso;
    }
  }

  /// Builds the PATCH body containing ONLY fields whose values changed and
  /// are non-empty — the backend treats this as a partial update.
  Map<String, dynamic> _changedFields() {
    final body = <String, dynamic>{};
    void putIfChanged(String key, String? newVal) {
      final old = _str(key)?.toLowerCase();
      final next = newVal?.trim().toLowerCase();
      if (next == null || next.isEmpty) return; // omit empties
      if (next != old) body[key] = newVal!.trim();
    }

    putIfChanged('nationality', _nationality);
    putIfChanged('ethnicity', _ethnicity);
    putIfChanged('blood_group', _bloodGroup);
    putIfChanged('genotype', _genotype);
    putIfChanged('gender', _gender);
    putIfChanged('date_of_birth', _dobCtrl.text);
    // Numeric fields: send a parsed number when possible so the backend
    // doesn't have to coerce strings.
    void putNumIfChanged(String key, String raw) {
      final next = raw.trim();
      if (next.isEmpty) return;
      final old = _str(key);
      if (next == old) return;
      body[key] = double.tryParse(next) ?? next;
    }

    putNumIfChanged('height_cm', _heightCtrl.text);
    putNumIfChanged('weight_kg', _weightCtrl.text);
    return body;
  }

  Future<void> _save() async {
    final body = _changedFields();
    if (body.isEmpty) {
      setState(() => _editing = false);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ApiService.updateOnboardingProfile(body);
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        // Keep the cached user_sex in sync so gender-filtered UI (dashboard,
        // risk screens) reflects the new value without waiting for a reload.
        if (body.containsKey('gender')) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('user_sex', _gender ?? '');
        }
        // Re-GET so server-computed fields (age, bmi) refresh the card.
        await _load();
        if (mounted) {
          setState(() => _editing = false);
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Demographics updated.'),
            backgroundColor: AppColors.riskLow,
            behavior: SnackBarBehavior.floating,
          ));
        }
      } else {
        setState(() {
          _saving = false;
          _error = (res['message'] as String?) ??
              'Could not save. Please try again.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Network error. Please try again.';
        });
      }
    }
  }

  // ── UI ────────────────────────────────────────────────────────────────────

  Widget _row(String label, String value, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(children: [
        Expanded(
          child: Text(label,
              style: AppTextStyles.smallText
                  .copyWith(color: AppColors.textMedium)),
        ),
        if (trailing != null) trailing,
        Text(value,
            style: AppTextStyles.cardSubtitle
                .copyWith(color: AppColors.textDark, fontWeight: FontWeight.w600)),
      ]),
    );
  }

  Widget _divider() => Divider(height: 1, color: AppColors.divider);

  Widget _dropdown(String label, String? value, Map<String, String> options,
      ValueChanged<String?> onChanged) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [
          const DropdownMenuItem<String>(
              value: null, child: Text('Not set')),
          ...options.entries.map((e) => DropdownMenuItem<String>(
              value: e.key, child: Text(e.value))),
        ],
        onChanged: onChanged,
      ),
    );
  }

  Widget _textField(String label, TextEditingController ctrl,
      {TextInputType? keyboard, bool readOnly = false, VoidCallback? onTap}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: ctrl,
        keyboardType: keyboard,
        readOnly: readOnly,
        onTap: onTap,
        inputFormatters: keyboard != null
            ? [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))]
            : null,
        decoration: InputDecoration(labelText: label),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        foregroundColor: AppColors.textDark,
        elevation: 0,
        title: const Text('Demographics',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        actions: [
          if (!_editing && !_loading)
            TextButton(onPressed: _startEdit, child: const Text('Edit')),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_error != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: AppColors.riskHigh.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: AppColors.riskHigh.withOpacity(0.3)),
                      ),
                      child: Text(_error!,
                          style: const TextStyle(
                              fontSize: 13, color: AppColors.riskHigh)),
                    ),
                  ],
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.cardBorder),
                    ),
                    child: _editing ? _buildEditForm() : _buildView(),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _buildView() {
    final (bmiStatus, bmiColor) = _bmiStatus();
    final bmi = _bmi;
    return Column(children: [
      _row('Age', _ageLabel()),
      _divider(),
      _row('Gender', _genderLabel()),
      _divider(),
      _row('Nationality', _nationalityLabel()),
      _divider(),
      _row('Ethnicity', _ethnicityLabel()),
      _divider(),
      _row('Height', _heightLabel()),
      _divider(),
      _row('Weight', _weightLabel()),
      _divider(),
      _row('BMI', bmi == null ? '—' : bmi.toStringAsFixed(1),
          trailing: bmi == null
              ? null
              : Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: bmiColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(bmiStatus,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: bmiColor)),
                )),
      _divider(),
      _row('Blood Group', _notSet(_str('blood_group'))),
      _divider(),
      _row('Genotype', _notSet(_str('genotype'))),
      _divider(),
      _row('Phone Number', _notSet(_str('phone_number'))),
      if ((_str('date_of_birth') ?? '').isNotEmpty) ...[
        _divider(),
        _row('Date of Birth', _str('date_of_birth')!),
      ],
    ]);
  }

  Widget _buildEditForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Edit demographics',
            style: AppTextStyles.cardTitle.copyWith(fontSize: 16)),
        const SizedBox(height: 4),
        Text('Only changed fields are saved.',
            style: AppTextStyles.smallText
                .copyWith(color: AppColors.textMedium)),
        const SizedBox(height: 16),
        _textField('Date of birth (YYYY-MM-DD)', _dobCtrl,
            readOnly: true, onTap: _pickDob),
        // Gender selector
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Gender',
                  style: AppTextStyles.smallText
                      .copyWith(color: AppColors.textMedium)),
              const SizedBox(height: 6),
              Row(children: [
                _genderChip('Male', 'male'),
                const SizedBox(width: 10),
                _genderChip('Female', 'female'),
              ]),
            ],
          ),
        ),
        _dropdown('Nationality', _nationality, _nationalities,
            (v) => setState(() => _nationality = v)),
        _dropdown('Ethnicity', _ethnicity, _ethnicities,
            (v) => setState(() => _ethnicity = v)),
        _dropdown('Blood Group', _bloodGroup,
            {for (final g in _bloodGroups) g: g},
            (v) => setState(() => _bloodGroup = v)),
        _dropdown('Genotype', _genotype,
            {for (final g in _genotypes) g: g},
            (v) => setState(() => _genotype = v)),
        Row(children: [
          Expanded(
            child: _textField('Height (cm)', _heightCtrl,
                keyboard: const TextInputType.numberWithOptions(decimal: true)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _textField('Weight (kg)', _weightCtrl,
                keyboard: const TextInputType.numberWithOptions(decimal: true)),
          ),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: _saving ? null : _cancelEdit,
              child: const Text('Cancel'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ElevatedButton(
              onPressed: _saving ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
              ),
              child: _saving
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Text('Save'),
            ),
          ),
        ]),
      ],
    );
  }

  Widget _genderChip(String label, String value) {
    final selected = _gender == value;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _gender = value),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.primary.withOpacity(0.12)
                : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
                color: selected ? AppColors.primary : AppColors.cardBorder),
          ),
          child: Text(label,
              textAlign: TextAlign.center,
              style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? AppColors.primary
                      : AppColors.textDark)),
        ),
      ),
    );
  }
}
