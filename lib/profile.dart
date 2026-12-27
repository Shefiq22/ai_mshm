import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';
import 'notification_provider.dart';
import 'reminder_service.dart';
import 'subscription_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// ProfileScreen  (P9)
//
// Two notification-related rows that are intentionally DIFFERENT:
//
//   ┌─ Dashboard bell (NotificationBadge) ─────────────────────────────────┐
//   │  → NotificationsScreen (inbox — list of in-app alerts, mark-as-read) │
//   └──────────────────────────────────────────────────────────────────────┘
//   ┌─ Profile → Notification Settings ────────────────────────────────────┐
//   │  → NotificationSettingsScreen (toggles: morning reminder, evening    │
//   │    reminder, weekly tools reminder, risk alert push)                 │
//   └──────────────────────────────────────────────────────────────────────┘
//
// Health Centre row → PhcSettingsScreen (/settings/health-centre)
// ══════════════════════════════════════════════════════════════════════════════

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});
  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _loadingProfile = true;
  String _fullName = '';
  String _email = '';
  String _role = 'patient';
  String? _userSex;

  // PHC / FMC loaded from onboarding profile
  String _hccName = '';
  String _hccLga = '';
  String _fmcName = '';
  Map<String, dynamic> _onboarding = {};
  bool _loadingHcc = true;
  bool _darkMode = AppColors.isDark;

  @override
  void initState() {
    super.initState();
    _loadSex();
    _loadUserProfile();
    _loadHcc();
  }

  Future<void> _toggleDarkMode(bool v) async {
    AppColors.setDarkMode(v);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('app_dark_mode', v);
    if (mounted) setState(() => _darkMode = v);
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  Future<void> _loadUserProfile() async {
    void applyProfile(Map<String, dynamic> data) {
      if (!mounted) return;
      setState(() {
        _fullName = (data['full_name'] as String?) ?? _fullName;
        _email = (data['email'] as String?) ?? _email;
        _role = (data['role'] as String?) ?? _role;
        _loadingProfile = false;
      });
    }

    final cached = await ApiService.getCached('/auth/me/');
    if (cached != null &&
        ApiService.isSuccess(cached) &&
        cached['data'] is Map) {
      applyProfile(Map<String, dynamic>.from(cached['data'] as Map));
    }
    try {
      final result = await ApiService.getMe();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        if (data.isNotEmpty) applyProfile(data);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingProfile = false);
    }
  }

  Future<void> _loadHcc() async {
    final cached = await ApiService.getCached('/onboarding/profile/');
    if (cached != null &&
        ApiService.isSuccess(cached) &&
        cached['data'] is Map) {
      _applyOnboardingProfile(Map<String, dynamic>.from(cached['data'] as Map));
    }
    try {
      final result = await ApiService.getOnboardingProfile();
      if (!mounted) return;
      if (ApiService.isSuccess(result) && result['data'] is Map) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        if (data.isNotEmpty) _applyOnboardingProfile(data);
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingHcc = false);
    }
  }

  void _applyOnboardingProfile(Map<String, dynamic> data) {
    if (!mounted || data.isEmpty) return;
    final hcc = data['registered_hcc_detail'] as Map<String, dynamic>?;
    final fmc = data['escalation_fmc_detail'] as Map<String, dynamic>?;
    setState(() {
      _onboarding = Map<String, dynamic>.from(data);
      _hccName = (hcc?['name'] as String?) ?? _hccName;
      _hccLga = (hcc?['lga'] as String?) ?? _hccLga;
      _fmcName = (fmc?['name'] as String?) ?? _fmcName;
      _loadingHcc = false;
    });
  }

  Future<void> _openDemographics() async {
    await Navigator.pushNamed(context, AppRoutes.demographics);
    if (mounted) await _loadHcc();
  }

  String _demographicValue(String key) {
    if (_loadingHcc && _onboarding.isEmpty) return 'Loading…';
    final value = _onboarding[key]?.toString().trim() ?? '';
    if (value.isEmpty) return 'Not set';
    if (key == 'blood_group' || key == 'genotype') return value.toUpperCase();
    const labels = {
      'african': 'Black African',
      'african_american': 'African American',
      'black': 'Black / African American',
      'white': 'White / Caucasian',
      'caucasian': 'White / Caucasian',
      'hispanic': 'Hispanic / Latino',
      'mixed': 'Mixed / Other',
      'prefer_not': 'Prefer not to say',
      'prefer_not_to_say': 'Prefer not to say',
      'ghanian': 'Ghanaian',
    };
    return labels[value.toLowerCase()] ?? value.replaceAll('_', ' ')
        .split(' ').map((word) => word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1)}').join(' ');
  }

  Widget _demographicsSummary() => Padding(
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final field in const {
        'ethnicity': 'Ethnicity',
        'nationality': 'Nationality',
        'blood_group': 'Blood Group',
        'genotype': 'Genotype',
      }.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(field.value, style: AppTextStyles.smallText),
            const SizedBox(height: 3),
            Text(_demographicValue(field.key), style: AppTextStyles.cardTitle),
          ]),
        ),
      TextButton(onPressed: _openDemographics, child: const Text('Edit demographics')),
    ]),
  );

  String get _initials {
    final parts = _fullName.trim().split(' ');
    if (parts.length >= 2) {
      return '${parts.first[0]}${parts.last[0]}'.toUpperCase();
    }
    if (_fullName.trim().isNotEmpty) return _fullName.trim()[0].toUpperCase();
    return 'U';
  }

  Future<void> _confirmLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Log out?',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
        content: const Text(
            'You will need to sign in again to access your health data.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child:
                Text('Cancel', style: TextStyle(color: AppColors.textMedium)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.riskHigh,
              // Keep this dialog action compact: it sits in an unbounded
              // actions row, so it must not inherit an infinite min width.
              minimumSize: const Size(0, 44),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            ),
            child: const Text('Log out',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      // ApiService.logout() blacklists the refresh token, unsubscribes this
      // device's push endpoint and clears local tokens + account-scoped prefs.
      await ApiService.logout();
      // Drop the previous account's plan state so the next sign-in on this
      // device doesn't inherit it.
      SubscriptionService.instance.clear();
      // Drop the previous account's notifications from memory so they can't
      // leak into the next sign-in on this device.
      NotificationsProvider.of(context).clearAll();
      // Stop reminders immediately — notifications must never arrive while
      // signed out.
      ReminderService.stop();
      await ReminderService.cancelAll();
      if (mounted) {
        Navigator.of(context)
            .pushNamedAndRemoveUntil(AppRoutes.login, (r) => false);
      }
    }
  }

  int _profileCompleteness() {
    final keys = [
      'age',
      'height_cm',
      'weight_kg',
      'bmi',
      'waist_circumference_cm',
      'blood_pressure_systolic',
      'blood_pressure_diastolic',
      'has_irregular_periods',
      'has_excess_hair',
      'has_acne',
      'has_weight_gain',
      'family_history_pcos',
      'family_history_diabetes',
    ];
    int present = 0;
    for (final k in keys) {
      var v = _onboarding[k];
      if ((v == null || v.toString().isEmpty) && k == 'bmi') {
        final h = double.tryParse(_onboarding['height_cm']?.toString() ?? '');
        final w = double.tryParse(_onboarding['weight_kg']?.toString() ?? '');
        if (h != null && w != null && h > 0) {
          v = w / ((h / 100) * (h / 100));
        }
      }
      if (v != null && v.toString().isNotEmpty) present++;
    }
    return ((present / keys.length) * 100).round();
  }

  Future<void> _editHealthProfile() async {
    final ageCtrl =
        TextEditingController(text: _onboarding['age']?.toString() ?? '');
    final heightCtrl =
        TextEditingController(text: _onboarding['height_cm']?.toString() ?? '');
    final weightCtrl =
        TextEditingController(text: _onboarding['weight_kg']?.toString() ?? '');
    final waistCtrl = TextEditingController(
        text: _onboarding['waist_circumference_cm']?.toString() ?? '');
    final sysCtrl = TextEditingController(
        text: _onboarding['blood_pressure_systolic']?.toString() ?? '');
    final diaCtrl = TextEditingController(
        text: _onboarding['blood_pressure_diastolic']?.toString() ?? '');
    bool irregular = _onboarding['has_irregular_periods'] == true;
    bool excessHair = _onboarding['has_excess_hair'] == true;
    bool acne = _onboarding['has_acne'] == true;
    bool weightGain = _onboarding['has_weight_gain'] == true;
    bool famPcos = _onboarding['family_history_pcos'] == true;
    bool famDiabetes = _onboarding['family_history_diabetes'] == true;
    bool saving = false;
    String? error;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => StatefulBuilder(
          builder: (ctx, setModal) => Padding(
                padding: EdgeInsets.fromLTRB(
                    24, 20, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
                child: SingleChildScrollView(
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                            child: Container(
                                width: 40,
                                height: 4,
                                decoration: BoxDecoration(
                                    color: AppColors.cardBorder,
                                    borderRadius: BorderRadius.circular(2)))),
                        const SizedBox(height: 16),
                        Text('Update Health Profile',
                            style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textDark)),
                        const SizedBox(height: 6),
                        Text(
                            'Updates are saved via PATCH /onboarding/profile/update/.',
                            style: TextStyle(
                                fontSize: 12, color: AppColors.textMedium)),
                        const SizedBox(height: 16),
                        TextField(
                            controller: ageCtrl,
                            keyboardType: TextInputType.number,
                            decoration:
                                const InputDecoration(labelText: 'Age')),
                        const SizedBox(height: 10),
                        TextField(
                            controller: heightCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                                labelText: 'Height (cm)')),
                        const SizedBox(height: 10),
                        TextField(
                            controller: weightCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                                labelText: 'Weight (kg)')),
                        const SizedBox(height: 10),
                        TextField(
                            controller: waistCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                                decimal: true),
                            decoration: const InputDecoration(
                                labelText: 'Waist circumference (cm)')),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(
                              child: TextField(
                                  controller: sysCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(
                                      labelText: 'BP systolic'))),
                          const SizedBox(width: 10),
                          Expanded(
                              child: TextField(
                                  controller: diaCtrl,
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(
                                      labelText: 'BP diastolic'))),
                        ]),
                        const SizedBox(height: 12),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Irregular periods'),
                            value: irregular,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => irregular = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Excess hair growth'),
                            value: excessHair,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => excessHair = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Acne'),
                            value: acne,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => acne = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Weight gain concern'),
                            value: weightGain,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => weightGain = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Family history of PCOS'),
                            value: famPcos,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => famPcos = v)),
                        SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Family history of diabetes'),
                            value: famDiabetes,
                            activeColor: AppColors.primary,
                            onChanged: (v) => setModal(() => famDiabetes = v)),
                        if (error != null) ...[
                          const SizedBox(height: 8),
                          Text(error!,
                              style: const TextStyle(
                                  color: AppColors.riskHigh, fontSize: 12))
                        ],
                        const SizedBox(height: 16),
                        SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              onPressed: saving
                                  ? null
                                  : () async {
                                      setModal(() => saving = true);
                                      final body = <String, dynamic>{
                                        'has_irregular_periods': irregular,
                                        'has_excess_hair': excessHair,
                                        'has_acne': acne,
                                        'has_weight_gain': weightGain,
                                        'family_history_pcos': famPcos,
                                        'family_history_diabetes': famDiabetes,
                                      };
                                      final age =
                                          int.tryParse(ageCtrl.text.trim());
                                      if (age != null) body['age'] = age;
                                      final h = double.tryParse(
                                          heightCtrl.text.trim());
                                      if (h != null) body['height_cm'] = h;
                                      final w = double.tryParse(
                                          weightCtrl.text.trim());
                                      if (w != null) body['weight_kg'] = w;
                                      final waist = double.tryParse(
                                          waistCtrl.text.trim());
                                      if (waist != null)
                                        body['waist_circumference_cm'] = waist;
                                      final sys =
                                          int.tryParse(sysCtrl.text.trim());
                                      if (sys != null)
                                        body['blood_pressure_systolic'] = sys;
                                      final dia =
                                          int.tryParse(diaCtrl.text.trim());
                                      if (dia != null)
                                        body['blood_pressure_diastolic'] = dia;
                                      try {
                                        final res = await ApiService
                                            .updateOnboardingProfile(body);
                                        if (!ctx.mounted) return;
                                        if (ApiService.isSuccess(res)) {
                                          Navigator.pop(ctx);
                                          await _loadHcc();
                                          if (mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(const SnackBar(
                                                    content: Text(
                                                        'Profile updated.')));
                                          }
                                        } else {
                                          setModal(() {
                                            saving = false;
                                            error =
                                                res['message']?.toString() ??
                                                    'Could not update profile.';
                                          });
                                        }
                                      } catch (_) {
                                        setModal(() {
                                          saving = false;
                                          error =
                                              'Network error. Please try again.';
                                        });
                                      }
                                    },
                              style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.primary,
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12))),
                              child: saving
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2, color: Colors.white))
                                  : const Text('Save',
                                      style: TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600)),
                            )),
                      ]),
                ),
              )),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        // ── Header with avatar ───────────────────────────────────────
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
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
              child: Column(children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Profile',
                        style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                    GestureDetector(
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.notifications),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Row(children: [
                          Icon(Icons.notifications_outlined,
                              color: Colors.white, size: 16),
                          SizedBox(width: 4),
                          Text('Inbox',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500)),
                        ]),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                // Avatar
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.25),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: Colors.white.withOpacity(0.5), width: 2),
                  ),
                  child: Center(
                    child: _loadingProfile
                        ? const SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : Text(_initials,
                            style: const TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                  ),
                ),
                const SizedBox(height: 10),
                if (_fullName.isNotEmpty)
                  Text(_fullName,
                      style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: Colors.white)),
                if (_email.isNotEmpty)
                  Text(_email,
                      style:
                          const TextStyle(fontSize: 13, color: Colors.white70)),
                if (_userSex != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_userSex == 'male' ? 'Male' : 'Female',
                        style: const TextStyle(
                            fontSize: 12, color: Colors.white60)),
                  ),
                const SizedBox(height: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _role == 'patient' ? 'Patient' : _role,
                    style: const TextStyle(
                        fontSize: 12,
                        color: Colors.white,
                        fontWeight: FontWeight.w500),
                  ),
                ),
              ]),
            ),
          ),
        ),

        // ── Scrollable sections ──────────────────────────────────────
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              // ── Health Centre summary ──────────────────────────────
              if (!_loadingHcc && (_hccName.isNotEmpty || _fmcName.isNotEmpty))
                _buildHccSummaryCard(),
              if (!_loadingHcc && (_hccName.isNotEmpty || _fmcName.isNotEmpty))
                const SizedBox(height: 16),

              // ── Account section ────────────────────────────────────
              _buildSection(
                title: 'Account',
                rows: [
                  _SettingsRow(
                    icon: Icons.person_outline,
                    iconBg: const Color(0xFFE8F4FD),
                    iconColor: const Color(0xFF1565C0),
                    label: 'Edit Profile',
                    subtitle: _fullName.isNotEmpty ? _fullName : null,
                    onTap: () => _showEditProfile(),
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.health_and_safety_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.primary,
                    label: 'Health Profile',
                    subtitle: _loadingHcc
                        ? 'Loading...'
                        : 'Completeness ${_profileCompleteness()}% • tap to update',
                    onTap: _editHealthProfile,
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.lock_outline,
                    iconBg: const Color(0xFFF3E5F5),
                    iconColor: const Color(0xFF7B1FA2),
                    label: 'Change Password',
                    onTap: () => _showChangePassword(),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // ── Health Data section ────────────────────────────────
              _buildSection(
                title: 'Health Data',
                rows: [
                  _SettingsRow(
                    icon: Icons.badge_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.primary,
                    label: 'Demographics',
                    subtitle: 'Personal and physical details',
                    onTap: _openDemographics,
                  ),
                  _demographicsSummary(),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.local_hospital_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.riskLow,
                    label: 'Health Centre',
                    subtitle: _hccName.isNotEmpty
                        ? _hccName
                        : 'Not set — tap to find your PHC',
                    subtitleColor:
                        _hccName.isEmpty ? AppColors.warningAmber : null,
                    onTap: () =>
                        Navigator.pushNamed(context, AppRoutes.phcSettings),
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  if (_userSex?.toLowerCase() == 'female')
                    _SettingsRow(
                      icon: Icons.calendar_today_outlined,
                      iconBg: const Color(0xFFF3E5F5),
                      iconColor: const Color(0xFF9C27B0),
                      label: 'Cycle History',
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.cycleCalendar),
                    ),
                  if (_userSex?.toLowerCase() == 'female')
                    Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.science_outlined,
                    iconBg: const Color(0xFFE3F2FD),
                    iconColor: const Color(0xFF1565C0),
                    label: 'Lab Uploads',
                    onTap: () =>
                        Navigator.pushNamed(context, AppRoutes.labUpload),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // ── Preferences section ────────────────────────────────
              _buildSection(
                title: 'Preferences',
                rows: [
                  _ToggleRow(
                    icon: Icons.dark_mode_outlined,
                    iconBg: const Color(0xFF1B2B2B),
                    iconColor: AppColors.primaryLight,
                    label: 'Dark Mode',
                    subtitle: 'Easy on the eyes in low light',
                    value: _darkMode,
                    onChanged: _toggleDarkMode,
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  // ← This is the SETTINGS row — toggles, NOT the inbox
                  _SettingsRow(
                    icon: Icons.notifications_active_outlined,
                    iconBg: const Color(0xFFFFF8E1),
                    iconColor: AppColors.warningAmber,
                    label: 'Notification Settings',
                    subtitle: 'Reminders & alert preferences',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const NotificationSettingsScreen()),
                    ),
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.privacy_tip_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.riskLow,
                    label: 'Privacy & Data',
                    onTap: () =>
                        Navigator.pushNamed(context, AppRoutes.privacy),
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.devices_outlined,
                    iconBg: const Color(0xFFE3F2FD),
                    iconColor: const Color(0xFF1976D2),
                    label: 'Connected Devices',
                    onTap: () =>
                        Navigator.pushNamed(context, AppRoutes.devices),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // ── Support section ────────────────────────────────────
              _buildSection(
                title: 'Support',
                rows: [
                  _SettingsRow(
                    icon: Icons.help_outline,
                    iconBg: AppColors.surfaceLight,
                    iconColor: AppColors.textMedium,
                    label: 'Help & FAQ',
                    onTap: _showHelpFaq,
                  ),
                  Divider(height: 1, color: AppColors.divider, indent: 60),
                  _SettingsRow(
                    icon: Icons.feedback_outlined,
                    iconBg: AppColors.surfaceLight,
                    iconColor: AppColors.textMedium,
                    label: 'Send Feedback',
                    onTap: _sendFeedback,
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // ── Log out ────────────────────────────────────────────
              GestureDetector(
                onTap: _confirmLogout,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  decoration: BoxDecoration(
                    color: AppColors.riskHigh.withOpacity(0.06),
                    borderRadius: BorderRadius.circular(14),
                    border:
                        Border.all(color: AppColors.riskHigh.withOpacity(0.2)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.logout, size: 18, color: AppColors.riskHigh),
                      SizedBox(width: 8),
                      Text('Log Out',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: AppColors.riskHigh)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ]),
          ),
        ),

        // ── Bottom nav ───────────────────────────────────────────────
        _BottomNav(context),
      ]),
    );
  }

  // ── Health centre summary card ─────────────────────────────────────────────
  Widget _buildHccSummaryCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('HEALTH CENTRE',
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.textLight,
                letterSpacing: 0.8)),
        const SizedBox(height: 10),
        if (_hccName.isNotEmpty)
          _HccRow(
            icon: Icons.local_hospital_outlined,
            label: 'Your PHC',
            value: '$_hccName${_hccLga.isNotEmpty ? ' · $_hccLga' : ''}',
            color: AppColors.riskLow,
          ),
        if (_hccName.isNotEmpty && _fmcName.isNotEmpty)
          const SizedBox(height: 8),
        if (_fmcName.isNotEmpty)
          _HccRow(
            icon: Icons.account_balance_outlined,
            label: 'Specialist Centre',
            value: _fmcName,
            color: AppColors.primary,
          ),
        const SizedBox(height: 10),
        GestureDetector(
          onTap: () => Navigator.pushNamed(context, AppRoutes.phcSettings),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Text('Manage health centre',
                style: AppTextStyles.linkText.copyWith(fontSize: 12)),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, size: 14, color: AppColors.primary),
          ]),
        ),
      ]),
    );
  }

  // ── Help & FAQ ─────────────────────────────────────────────────────────────
  void _showHelpFaq() {
    const faqs = <Map<String, String>>[
      {
        'q': 'What is AIMHER?',
        'a':
            'AIMHER is a clinical-grade health monitoring app that uses your check-ins, cycle data, and camera-based rPPG sensing to estimate health risks and give personalised insights.'
      },
      {
        'q': 'How do morning and evening check-ins work?',
        'a':
            'Morning check-in opens at 5 AM and evening check-in in the evening. Each guides you through a short questionnaire about symptoms, mood, sleep, and reproductive health. Your answers update your risk scores.'
      },
      {
        'q': 'What is rPPG heart-rate measurement?',
        'a':
            'rPPG (remote photoplethysmography) estimates heart rate and HRV from your face using the camera. Find it under Measure HRV / rPPG. Ensure good lighting and hold the phone steady for 2 minutes.'
      },
      {
        'q': 'How accurate are the risk scores?',
        'a':
            'Risk scores are AI estimates based on the data you provide — they are screening tools, not diagnoses. Always consult a healthcare provider for medical decisions.'
      },
      {
        'q': 'I forgot my password. What do I do?',
        'a':
            'Tap "Forgot Password?" on the login screen to receive a reset link by email.'
      },
      {
        'q': 'How do I delete my account or export my data?',
        'a':
            'Go to Profile → Privacy & Data to request a data export or delete your account.'
      },
    ];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.9,
        builder: (_, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
              child: Column(children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.cardBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 14),
                Text('Help & FAQ',
                    style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
              ]),
            ),
            Expanded(
              child: ListView.separated(
                controller: scrollCtrl,
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: faqs.length,
                separatorBuilder: (_, __) => const SizedBox(height: 12),
                itemBuilder: (_, i) => Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(faqs[i]['q']!,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const SizedBox(height: 6),
                      Text(faqs[i]['a']!,
                          style: AppTextStyles.smallText.copyWith(height: 1.4)),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Send Feedback ──────────────────────────────────────────────────────────
  Future<void> _sendFeedback() async {
    final ctrl = TextEditingController();
    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('Send Feedback',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
        content: TextField(
          controller: ctrl,
          maxLines: 4,
          maxLength: 1000,
          decoration: InputDecoration(
            hintText:
                'Tell us what worked, what didn\'t, or what you\'d like to see…',
            hintStyle:
                AppTextStyles.inputText.copyWith(color: AppColors.textHint),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send'),
          ),
        ],
      ),
    );
    if (sent != true) return;
    final message = ctrl.text.trim();
    if (message.isEmpty) return;

    final uri = Uri(
      scheme: 'mailto',
      path: 'support@devalyze.space',
      query: 'subject=${Uri.encodeComponent('AIMHER app feedback')}'
          '&body=${Uri.encodeComponent(message)}',
    );
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open email app.')),
        );
      }
    }
  }

  Widget _buildSection({required String title, required List<Widget> rows}) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Text(title.toUpperCase(),
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textLight,
                  letterSpacing: 0.8)),
        ),
        ...rows,
        const SizedBox(height: 4),
      ]),
    );
  }

  // ── Edit Profile sheet ─────────────────────────────────────────────────────
  void _showEditProfile() {
    final ctrl = TextEditingController(text: _fullName);
    bool saving = false;
    String? error;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: EdgeInsets.fromLTRB(
              24, 20, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.cardBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('Edit Profile',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
              const SizedBox(height: 20),
              Text('Full Name',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textMedium)),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                style: AppTextStyles.inputText,
                decoration: const InputDecoration(hintText: 'Your full name'),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(error!,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.riskHigh)),
              ],
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          setModal(() => saving = true);
                          try {
                            final result = await ApiService.updateProfile(
                                fullName: ctrl.text.trim());
                            if (!context.mounted) return;
                            if (ApiService.isSuccess(result)) {
                              setState(() => _fullName = ctrl.text.trim());
                              Navigator.pop(ctx);
                            } else {
                              setModal(() {
                                error = (result['message'] as String?) ??
                                    'Could not save.';
                                saving = false;
                              });
                            }
                          } catch (_) {
                            setModal(() {
                              error = 'Network error. Please try again.';
                              saving = false;
                            });
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.primary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Text('Save Changes',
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
    );
  }

  // ── Change Password sheet ──────────────────────────────────────────────────
  void _showChangePassword() {
    final oldCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    bool saving = false;
    String? error;
    bool success = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: EdgeInsets.fromLTRB(
              24, 20, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                        color: AppColors.cardBorder,
                        borderRadius: BorderRadius.circular(2))),
              ),
              const SizedBox(height: 16),
              Text('Change Password',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
              const SizedBox(height: 20),
              if (success) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.riskLow.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: AppColors.riskLow.withOpacity(0.3)),
                  ),
                  child: const Row(children: [
                    Icon(Icons.check_circle_outline,
                        size: 16, color: AppColors.riskLow),
                    SizedBox(width: 8),
                    Text('Password changed successfully.',
                        style: TextStyle(fontSize: 13)),
                  ]),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pop(ctx),
                    style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        padding: const EdgeInsets.symmetric(vertical: 14)),
                    child: const Text('Done',
                        style: TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w600)),
                  ),
                ),
              ] else ...[
                Text('Current Password',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textMedium)),
                const SizedBox(height: 8),
                TextField(
                  controller: oldCtrl,
                  obscureText: true,
                  style: AppTextStyles.inputText,
                  decoration: const InputDecoration(hintText: '••••••••'),
                ),
                const SizedBox(height: 14),
                Text('New Password',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textMedium)),
                const SizedBox(height: 8),
                TextField(
                  controller: newCtrl,
                  obscureText: true,
                  style: AppTextStyles.inputText,
                  decoration:
                      const InputDecoration(hintText: 'Minimum 8 characters'),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(error!,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.riskHigh)),
                ],
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: saving
                        ? null
                        : () async {
                            if (newCtrl.text.trim().length < 8) {
                              setModal(() => error =
                                  'Password must be at least 8 characters.');
                              return;
                            }
                            setModal(() => saving = true);
                            try {
                              final result = await ApiService.changePassword(
                                oldPassword: oldCtrl.text,
                                newPassword: newCtrl.text.trim(),
                              );
                              if (!context.mounted) return;
                              if (ApiService.isSuccess(result)) {
                                setModal(() {
                                  success = true;
                                  saving = false;
                                });
                              } else {
                                setModal(() {
                                  error = (result['message'] as String?) ??
                                      'Could not change password.';
                                  saving = false;
                                });
                              }
                            } catch (_) {
                              setModal(() {
                                error = 'Network error. Please try again.';
                                saving = false;
                              });
                            }
                          },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Text('Update Password',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15)),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _BottomNav(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          border: Border(top: BorderSide(color: AppColors.cardBorder))),
      child: Row(children: [
        _NavItem(
            icon: Icons.home_outlined,
            label: 'Home',
            onTap: () => Navigator.pushNamedAndRemoveUntil(
                context, AppRoutes.dashboard, (r) => false)),
        if (_userSex?.toLowerCase() == 'female')
          _NavItem(
              icon: Icons.calendar_month_outlined,
              label: 'Cycle',
              onTap: () =>
                  Navigator.pushNamed(context, AppRoutes.cycleCalendar)),
        _NavItem(
            icon: Icons.chat_outlined,
            label: 'Messages',
            onTap: () => Navigator.pushNamed(context, AppRoutes.chat)),
        _NavItem(
            icon: Icons.bar_chart_outlined,
            label: 'Results',
            onTap: () => Navigator.pushNamed(context, AppRoutes.riskScore)),
        _NavItem(
            icon: Icons.person_outline,
            label: 'Profile',
            active: true,
            onTap: () => Navigator.pushNamed(context, AppRoutes.profile)),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// NotificationSettingsScreen  ← Profile → Notification Settings
//
// This is what the "Notification Settings" row in Profile opens.
// Toggle switches for reminder PREFERENCES — completely different from the
// notification inbox. No API yet; state is local with sensible defaults.
// ══════════════════════════════════════════════════════════════════════════════

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key});
  @override
  State<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends State<NotificationSettingsScreen> {
  // Reminder toggles
  String? _userSex;
  bool _loading = true;
  bool _saving = false;
  bool _morningReminder = true;
  bool _eveningReminder = true;
  bool _weeklyReminder = true;
  bool _riskAlerts = true;
  bool _cycleReminders = true;
  bool _clinicianUpdates = true;

  // Quiet hours
  bool _quietHours = false;
  TimeOfDay _quietFrom = const TimeOfDay(hour: 22, minute: 0);
  TimeOfDay _quietTo = const TimeOfDay(hour: 7, minute: 0);

  bool _saved = false;

  void _onChanged() => setState(() => _saved = false);

  @override
  void initState() {
    super.initState();
    _loadSex();
    _loadSettings();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  TimeOfDay _parseTime(dynamic v, TimeOfDay fallback) {
    if (v is String && v.contains(':')) {
      final p = v.split(':');
      final h = int.tryParse(p[0]) ?? fallback.hour;
      final m = int.tryParse(p.length > 1 ? p[1] : '0') ?? fallback.minute;
      return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
    }
    return fallback;
  }

  String _fmt(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _loadSettings() async {
    setState(() => _loading = true);
    try {
      final res = await ApiService.getNotificationSettings();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        setState(() {
          _morningReminder = (d['morning_reminder'] ??
                  d['push_enabled'] ??
                  _morningReminder) ==
              true;
          _eveningReminder = (d['evening_reminder'] ??
                  d['push_enabled'] ??
                  _eveningReminder) ==
              true;
          _weeklyReminder = (d['weekly_summary'] ??
                  d['weekly_reminder'] ??
                  _weeklyReminder) ==
              true;
          _riskAlerts = (d['risk_alerts'] ?? _riskAlerts) == true;
          _cycleReminders = (d['cycle_reminders'] ??
                  d['period_reminders'] ??
                  _cycleReminders) ==
              true;
          _clinicianUpdates = (d['clinician_updates'] ??
                  d['email_enabled'] ??
                  _clinicianUpdates) ==
              true;
          _quietHours = d['dnd_start'] != null && d['dnd_end'] != null;
          _quietFrom = _parseTime(d['dnd_start'], _quietFrom);
          _quietTo = _parseTime(d['dnd_end'], _quietTo);
          _saved = true;
        });
      }
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickTime(bool isFrom) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isFrom ? _quietFrom : _quietTo,
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: const ColorScheme.light(primary: AppColors.primary),
        ),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        if (isFrom) {
          _quietFrom = picked;
        } else {
          _quietTo = picked;
        }
        _saved = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final pushEnabled = _morningReminder ||
          _eveningReminder ||
          _weeklyReminder ||
          _riskAlerts;
      final body = <String, dynamic>{
        'morning_reminder': _morningReminder,
        'evening_reminder': _eveningReminder,
        'weekly_summary': _weeklyReminder,
        'risk_alerts': _riskAlerts,
        'cycle_reminders': _cycleReminders,
        'clinician_updates': _clinicianUpdates,
        'push_enabled': pushEnabled,
        'dnd_start': _quietHours ? _fmt(_quietFrom) : null,
        'dnd_end': _quietHours ? _fmt(_quietTo) : null,
      };
      final res = await ApiService.updateNotificationSettings(body);
      // NOTE: /notifications/push-subscribe/ expects a Web Push subscription
      // (endpoint + p256dh + auth keys). This app has no FCM/APNs integration,
      // so there is no native push token to register — calling it would just
      // produce a guaranteed 400. Remote push delivery is a known gap; local
      // scheduled reminders (ReminderService) are the working channel.
      if (!mounted) return;
      final ok = ApiService.isSuccess(res);
      setState(() {
        _saved = ok;
        _saving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Notification preferences saved.'
            : (res['message']?.toString() ?? 'Could not save preferences.')),
        backgroundColor: ok ? AppColors.riskLow : AppColors.riskHigh,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 2),
      ));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Network error. Please try again.'),
        backgroundColor: AppColors.riskHigh,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: BackButton(color: AppColors.textDark),
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Notification Settings',
              style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
          Text('Reminders & alert preferences',
              style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
        ]),
        actions: [
          if (!_saved)
            TextButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'Saving...' : 'Save',
                  style: TextStyle(
                      color: AppColors.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700)),
            ),
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary))
          : SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                // ── Daily check-in reminders ────────────────────────────
                _buildSection(
                  title: 'Daily Check-ins',
                  description:
                      'Get reminded to complete your daily symptom logs.',
                  rows: [
                    _ToggleRow(
                      icon: Icons.wb_sunny_outlined,
                      iconBg: const Color(0xFFFFF3E0),
                      iconColor: Colors.orange,
                      label: 'Morning Reminder',
                      subtitle: 'Remind me to do my morning check-in',
                      value: _morningReminder,
                      onChanged: (v) {
                        setState(() => _morningReminder = v);
                        _onChanged();
                      },
                    ),
                    Divider(height: 1, color: AppColors.divider, indent: 60),
                    _ToggleRow(
                      icon: Icons.nightlight_round,
                      iconBg: const Color(0xFFE0F2F1),
                      iconColor: AppColors.primary,
                      label: 'Evening Reminder',
                      subtitle: 'Remind me to do my evening check-in',
                      value: _eveningReminder,
                      onChanged: (v) {
                        setState(() => _eveningReminder = v);
                        _onChanged();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // ── Weekly tools reminders ──────────────────────────────
                _buildSection(
                  title: 'Weekly Tools',
                  description:
                      'Get reminded when your weekly assessments are due.',
                  rows: [
                    _ToggleRow(
                      icon: Icons.assignment_outlined,
                      iconBg: const Color(0xFFE3F2FD),
                      iconColor: const Color(0xFF1565C0),
                      label: 'Weekly Tools Reminder',
                      subtitle: 'Remind me when mFG, PHQ-4, and others are due',
                      value: _weeklyReminder,
                      onChanged: (v) {
                        setState(() => _weeklyReminder = v);
                        _onChanged();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // ── Health alerts ───────────────────────────────────────
                _buildSection(
                  title: 'Health Alerts',
                  description:
                      'Critical notifications about your health status.',
                  rows: [
                    _ToggleRow(
                      icon: Icons.warning_amber_outlined,
                      iconBg: const Color(0xFFFFF3E0),
                      iconColor: AppColors.riskHigh,
                      label: 'Risk Score Alerts',
                      subtitle: _userSex == 'male'
                          ? 'Notify me when my metabolic risk score changes significantly'
                          : 'Notify me when my PMOS risk score changes significantly',
                      value: _riskAlerts,
                      onChanged: (v) {
                        setState(() => _riskAlerts = v);
                        _onChanged();
                      },
                    ),
                    if (_userSex?.toLowerCase() == 'female') ...[
                      Divider(height: 1, color: AppColors.divider, indent: 60),
                      _ToggleRow(
                        icon: Icons.calendar_today_outlined,
                        iconBg: const Color(0xFFF3E5F5),
                        iconColor: const Color(0xFF9C27B0),
                        label: 'Cycle Reminders',
                        subtitle:
                            'Notify me about upcoming period and fertile window',
                        value: _cycleReminders,
                        onChanged: (v) {
                          setState(() => _cycleReminders = v);
                          _onChanged();
                        },
                      ),
                    ],
                    Divider(height: 1, color: AppColors.divider, indent: 60),
                    _ToggleRow(
                      icon: Icons.medical_services_outlined,
                      iconBg: const Color(0xFFE8F5E9),
                      iconColor: AppColors.riskLow,
                      label: 'Clinician Updates',
                      subtitle: 'Notify me when a clinician updates my case',
                      value: _clinicianUpdates,
                      onChanged: (v) {
                        setState(() => _clinicianUpdates = v);
                        _onChanged();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // ── Quiet hours ─────────────────────────────────────────
                _buildSection(
                  title: 'Quiet Hours',
                  description:
                      'Mute all non-critical notifications during these hours.',
                  rows: [
                    _ToggleRow(
                      icon: Icons.do_not_disturb_outlined,
                      iconBg: AppColors.surfaceLight,
                      iconColor: AppColors.textMedium,
                      label: 'Enable Quiet Hours',
                      subtitle: 'No reminders during the selected time window',
                      value: _quietHours,
                      onChanged: (v) {
                        setState(() => _quietHours = v);
                        _onChanged();
                      },
                    ),
                    if (_quietHours) ...[
                      Divider(height: 1, color: AppColors.divider, indent: 60),
                      _TimeRow(
                        label: 'From',
                        time: _quietFrom,
                        onTap: () => _pickTime(true),
                      ),
                      Divider(height: 1, color: AppColors.divider, indent: 60),
                      _TimeRow(
                        label: 'To',
                        time: _quietTo,
                        onTap: () => _pickTime(false),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 24),

                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _save,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Save Preferences',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Your notification preferences are stored locally on this device.',
                  style: TextStyle(fontSize: 12, color: AppColors.textLight),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
              ]),
            ),
    );
  }

  Widget _buildSection({
    required String title,
    required String description,
    required List<Widget> rows,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title.toUpperCase(),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textLight,
                    letterSpacing: 0.8)),
            const SizedBox(height: 4),
            Text(description,
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        ...rows,
        const SizedBox(height: 4),
      ]),
    );
  }
}

// ── Shared small widgets ───────────────────────────────────────────────────────

class _SettingsRow extends StatelessWidget {
  final IconData icon;
  final Color iconBg, iconColor;
  final String label;
  final String? subtitle;
  final Color? subtitleColor;
  final VoidCallback onTap;

  const _SettingsRow({
    required this.icon,
    required this.iconBg,
    required this.iconColor,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.subtitleColor,
  });

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                  color: iconBg, borderRadius: BorderRadius.circular(10)),
              child: Icon(icon, color: iconColor, size: 18),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textDark)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(subtitle!,
                          style: TextStyle(
                              fontSize: 12,
                              color: subtitleColor ?? AppColors.textMedium),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1),
                    ],
                  ]),
            ),
            Icon(Icons.chevron_right, size: 18, color: AppColors.textMedium),
          ]),
        ),
      );
}

class _ToggleRow extends StatelessWidget {
  final IconData icon;
  final Color iconBg, iconColor;
  final String label, subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _ToggleRow({
    required this.icon,
    required this.iconBg,
    required this.iconColor,
    required this.label,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
                color: iconBg, borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, color: iconColor, size: 18),
          ),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textDark)),
              const SizedBox(height: 2),
              Text(subtitle,
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
            ]),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeColor: AppColors.primary,
          ),
        ]),
      );
}

class _TimeRow extends StatelessWidget {
  final String label;
  final TimeOfDay time;
  final VoidCallback onTap;

  const _TimeRow(
      {required this.label, required this.time, required this.onTap});

  String _fmt(TimeOfDay t) {
    final h = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final m = t.minute.toString().padLeft(2, '0');
    final period = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$h:$m $period';
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(Icons.access_time,
                  color: AppColors.textMedium, size: 18),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: AppColors.textDark)),
            ),
            Text(_fmt(time),
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.primary)),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 16, color: AppColors.textMedium),
          ]),
        ),
      );
}

class _HccRow extends StatelessWidget {
  final IconData icon;
  final String label, value;
  final Color color;

  const _HccRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) => Row(children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, color: color, size: 16),
        ),
        const SizedBox(width: 10),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: TextStyle(
                    fontSize: 11,
                    color: AppColors.textLight,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(value,
                style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textDark,
                    fontWeight: FontWeight.w500),
                overflow: TextOverflow.ellipsis),
          ]),
        ),
      ]);
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Icon(icon,
                  size: 22,
                  color: active ? AppColors.primary : AppColors.textMedium),
              const SizedBox(height: 3),
              Text(label,
                  style: TextStyle(
                      fontSize: 11,
                      color: active ? AppColors.primary : AppColors.textMedium,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400)),
            ]),
          ),
        ),
      );
}
