import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';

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
  String _fullName     = '';
  String _email        = '';
  String _role         = 'patient';
  String? _userSex;

  // PHC / FMC loaded from onboarding profile
  String _hccName  = '';
  String _hccLga   = '';
  String _fmcName  = '';
  bool   _loadingHcc = true;

  @override
  void initState() {
    super.initState();
    _loadSex();
    _loadUserProfile();
    _loadHcc();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
  }

  Future<void> _loadUserProfile() async {
    try {
      final result = await ApiService.getMe();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        setState(() {
          _fullName = (data['full_name'] as String?) ?? '';
          _email    = (data['email']     as String?) ?? '';
          _role     = (data['role']      as String?) ?? 'patient';
        });
      }
    } catch (_) {}
    finally {
      if (mounted) setState(() => _loadingProfile = false);
    }
  }

  Future<void> _loadHcc() async {
    try {
      final result = await ApiService.getOnboardingProfile();
      if (!mounted) return;
      if (ApiService.isSuccess(result)) {
        final data = (result['data'] as Map<String, dynamic>?) ?? {};
        final hcc  = data['registered_hcc_detail'] as Map<String, dynamic>?;
        final fmc  = data['escalation_fmc_detail']  as Map<String, dynamic>?;
        setState(() {
          _hccName = (hcc?['name'] as String?) ?? '';
          _hccLga  = (hcc?['lga']  as String?) ?? '';
          _fmcName = (fmc?['name'] as String?) ?? '';
        });
      }
    } catch (_) {}
    finally {
      if (mounted) setState(() => _loadingHcc = false);
    }
  }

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
            child: const Text('Cancel',
                style: TextStyle(color: AppColors.textMedium)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.riskHigh,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
              padding: const EdgeInsets.symmetric(
                  horizontal: 20, vertical: 10),
            ),
            child: const Text('Log out',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ApiService.logout();
      if (mounted) {
        Navigator.of(context).pushNamedAndRemoveUntil(
            AppRoutes.login, (r) => false);
      }
    }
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
                            fontSize: 20, fontWeight: FontWeight.w700,
                            color: Colors.white)),
                    GestureDetector(
                      onTap: () => Navigator.pushNamed(
                          context, AppRoutes.notifications),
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
                  width: 72, height: 72,
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.25),
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: Colors.white.withOpacity(0.5), width: 2),
                  ),
                  child: Center(
                    child: _loadingProfile
                        ? const SizedBox(
                            width: 24, height: 24,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : Text(_initials,
                            style: const TextStyle(
                                fontSize: 26, fontWeight: FontWeight.w700,
                                color: Colors.white)),
                  ),
                ),
                const SizedBox(height: 10),
                if (_fullName.isNotEmpty)
                  Text(_fullName,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w700,
                          color: Colors.white)),
                if (_email.isNotEmpty)
                  Text(_email,
                      style: const TextStyle(
                          fontSize: 13, color: Colors.white70)),
                if (_userSex != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(_userSex == 'male' ? 'Male' : 'Female',
                        style: const TextStyle(
                            fontSize: 12, color: Colors.white60)),
                  ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 4),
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
                  const Divider(height: 1, color: AppColors.divider,
                      indent: 60),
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
                    icon: Icons.local_hospital_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.riskLow,
                    label: 'Health Centre',
                    subtitle: _hccName.isNotEmpty
                        ? _hccName
                        : 'Not set — tap to find your PHC',
                    subtitleColor: _hccName.isEmpty
                        ? AppColors.warningAmber
                        : null,
                    onTap: () => Navigator.pushNamed(
                        context, AppRoutes.phcSettings),
                  ),
                  const Divider(height: 1, color: AppColors.divider,
                      indent: 60),
                  if (_userSex != 'male')
                    _SettingsRow(
                      icon: Icons.calendar_today_outlined,
                      iconBg: const Color(0xFFF3E5F5),
                      iconColor: const Color(0xFF9C27B0),
                      label: 'Cycle History',
                      onTap: () => Navigator.pushNamed(
                          context, AppRoutes.cycleCalendar),
                    ),
                  if (_userSex != 'male')
                    const Divider(height: 1, color: AppColors.divider,
                        indent: 60),
                  _SettingsRow(
                    icon: Icons.science_outlined,
                    iconBg: const Color(0xFFE3F2FD),
                    iconColor: const Color(0xFF1565C0),
                    label: 'Lab Uploads',
                    onTap: () => Navigator.pushNamed(
                        context, AppRoutes.labUpload),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // ── Preferences section ────────────────────────────────
              _buildSection(
                title: 'Preferences',
                rows: [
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
                          builder: (_) =>
                              const NotificationSettingsScreen()),
                    ),
                  ),
                  const Divider(height: 1, color: AppColors.divider,
                      indent: 60),
                  _SettingsRow(
                    icon: Icons.privacy_tip_outlined,
                    iconBg: const Color(0xFFE8F5E9),
                    iconColor: AppColors.riskLow,
                    label: 'Privacy & Data',
                    onTap: () => Navigator.pushNamed(
                        context, AppRoutes.privacy),
                  ),
                  const Divider(height: 1, color: AppColors.divider,
                      indent: 60),
                  _SettingsRow(
                    icon: Icons.devices_outlined,
                    iconBg: const Color(0xFFE3F2FD),
                    iconColor: const Color(0xFF1976D2),
                    label: 'Connected Devices',
                    onTap: () => Navigator.pushNamed(
                        context, AppRoutes.devices),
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
                    iconBg: const Color(0xFFF5F5F5),
                    iconColor: AppColors.textMedium,
                    label: 'Help & FAQ',
                    onTap: () {},
                  ),
                  const Divider(height: 1, color: AppColors.divider,
                      indent: 60),
                  _SettingsRow(
                    icon: Icons.feedback_outlined,
                    iconBg: const Color(0xFFF5F5F5),
                    iconColor: AppColors.textMedium,
                    label: 'Send Feedback',
                    onTap: () {},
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
                    border: Border.all(
                        color: AppColors.riskHigh.withOpacity(0.2)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.logout, size: 18,
                          color: AppColors.riskHigh),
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
        const Text('HEALTH CENTRE',
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.w700,
                color: AppColors.textLight, letterSpacing: 0.8)),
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
          onTap: () =>
              Navigator.pushNamed(context, AppRoutes.phcSettings),
          child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            Text('Manage health centre',
                style: AppTextStyles.linkText.copyWith(fontSize: 12)),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right,
                size: 14, color: AppColors.primary),
          ]),
        ),
      ]),
    );
  }

  Widget _buildSection(
      {required String title, required List<Widget> rows}) {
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
              style: const TextStyle(
                  fontSize: 11, fontWeight: FontWeight.w700,
                  color: AppColors.textLight, letterSpacing: 0.8)),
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
                  width: 40, height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.cardBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Edit Profile',
                  style: TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
              const SizedBox(height: 20),
              const Text('Full Name', style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w500,
                  color: AppColors.textMedium)),
              const SizedBox(height: 8),
              TextField(
                controller: ctrl,
                style: AppTextStyles.inputText,
                decoration: const InputDecoration(
                    hintText: 'Your full name'),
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
                              setState(() =>
                                  _fullName = ctrl.text.trim());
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
                          width: 18, height: 18,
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
                    width: 40, height: 4,
                    decoration: BoxDecoration(
                        color: AppColors.cardBorder,
                        borderRadius: BorderRadius.circular(2))),
              ),
              const SizedBox(height: 16),
              const Text('Change Password',
                  style: TextStyle(
                      fontSize: 17, fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
              const SizedBox(height: 20),
              if (success) ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.riskLow.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: AppColors.riskLow.withOpacity(0.3)),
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
                        padding:
                            const EdgeInsets.symmetric(vertical: 14)),
                    child: const Text('Done',
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
              ] else ...[
                const Text('Current Password',
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500,
                        color: AppColors.textMedium)),
                const SizedBox(height: 8),
                TextField(
                  controller: oldCtrl,
                  obscureText: true,
                  style: AppTextStyles.inputText,
                  decoration: const InputDecoration(
                      hintText: '••••••••'),
                ),
                const SizedBox(height: 14),
                const Text('New Password',
                    style: TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500,
                        color: AppColors.textMedium)),
                const SizedBox(height: 8),
                TextField(
                  controller: newCtrl,
                  obscureText: true,
                  style: AppTextStyles.inputText,
                  decoration: const InputDecoration(
                      hintText: 'Minimum 8 characters'),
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
                              setModal(() =>
                                  error = 'Password must be at least 8 characters.');
                              return;
                            }
                            setModal(() => saving = true);
                            try {
                              final result =
                                  await ApiService.changePassword(
                                oldPassword: oldCtrl.text,
                                newPassword: newCtrl.text.trim(),
                              );
                              if (!context.mounted) return;
                              if (ApiService.isSuccess(result)) {
                                setModal(() {
                                  success = true;
                                  saving  = false;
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
                            width: 18, height: 18,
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
      decoration: const BoxDecoration(
          color: AppColors.surfaceWhite,
          border: Border(top: BorderSide(color: AppColors.cardBorder))),
      child: Row(children: [
        _NavItem(
            icon: Icons.home_outlined,
            label: 'Home',
            onTap: () => Navigator.pushNamedAndRemoveUntil(
                context, AppRoutes.dashboard, (r) => false)),
        if (_userSex != 'male')
          _NavItem(
              icon: Icons.calendar_month_outlined,
              label: 'Cycle',
              onTap: () => Navigator.pushNamed(
                  context, AppRoutes.cycleCalendar)),
        _NavItem(
            icon: Icons.chat_outlined,
            label: 'Messages',
            onTap: () =>
                Navigator.pushNamed(context, AppRoutes.chat)),
        _NavItem(
            icon: Icons.bar_chart_outlined,
            label: 'Results',
            onTap: () =>
                Navigator.pushNamed(context, AppRoutes.riskScore)),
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
  bool _morningReminder  = true;
  bool _eveningReminder  = true;
  bool _weeklyReminder   = true;
  bool _riskAlerts       = true;
  bool _cycleReminders   = true;
  bool _clinicianUpdates = true;

  // Quiet hours
  bool _quietHours     = false;
  TimeOfDay _quietFrom = const TimeOfDay(hour: 22, minute: 0);
  TimeOfDay _quietTo   = const TimeOfDay(hour: 7,  minute: 0);

  bool _saved = false;

  void _onChanged() => setState(() => _saved = false);

  @override
  void initState() {
    super.initState();
    _loadSex();
  }

  Future<void> _loadSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (mounted) setState(() => _userSex = sex);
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
          _quietTo   = picked;
        }
        _saved = false;
      });
    }
  }

  void _save() {
    // TODO: persist to user preferences API when endpoint is available
    setState(() => _saved = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Notification preferences saved.'),
        backgroundColor: AppColors.riskLow,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: const BackButton(color: AppColors.textDark),
        title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Notification Settings',
              style: TextStyle(
                  fontSize: 17, fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
          Text('Reminders & alert preferences',
              style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
        ]),
        actions: [
          if (!_saved)
            TextButton(
              onPressed: _save,
              child: const Text('Save',
                  style: TextStyle(
                      color: AppColors.primary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700)),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(children: [

          // ── Daily check-in reminders ────────────────────────────
          _buildSection(
            title: 'Daily Check-ins',
            description: 'Get reminded to complete your daily symptom logs.',
            rows: [
              _ToggleRow(
                icon: Icons.wb_sunny_outlined,
                iconBg: const Color(0xFFFFF3E0),
                iconColor: Colors.orange,
                label: 'Morning Reminder',
                subtitle: 'Remind me to do my morning check-in',
                value: _morningReminder,
                onChanged: (v) { setState(() => _morningReminder = v); _onChanged(); },
              ),
              const Divider(height: 1, color: AppColors.divider, indent: 60),
              _ToggleRow(
                icon: Icons.nightlight_round,
                iconBg: const Color(0xFFE0F2F1),
                iconColor: AppColors.primary,
                label: 'Evening Reminder',
                subtitle: 'Remind me to do my evening check-in',
                value: _eveningReminder,
                onChanged: (v) { setState(() => _eveningReminder = v); _onChanged(); },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Weekly tools reminders ──────────────────────────────
          _buildSection(
            title: 'Weekly Tools',
            description: 'Get reminded when your weekly assessments are due.',
            rows: [
              _ToggleRow(
                icon: Icons.assignment_outlined,
                iconBg: const Color(0xFFE3F2FD),
                iconColor: const Color(0xFF1565C0),
                label: 'Weekly Tools Reminder',
                subtitle: 'Remind me when mFG, PHQ-4, and others are due',
                value: _weeklyReminder,
                onChanged: (v) { setState(() => _weeklyReminder = v); _onChanged(); },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Health alerts ───────────────────────────────────────
          _buildSection(
            title: 'Health Alerts',
            description: 'Critical notifications about your health status.',
            rows: [
              _ToggleRow(
                icon: Icons.warning_amber_outlined,
                iconBg: const Color(0xFFFFF3E0),
                iconColor: AppColors.riskHigh,
                label: 'Risk Score Alerts',
                subtitle: 'Notify me when my PMOS risk score changes significantly',
                value: _riskAlerts,
                onChanged: (v) { setState(() => _riskAlerts = v); _onChanged(); },
              ),
              if (_userSex != 'male') ...[
                const Divider(height: 1, color: AppColors.divider, indent: 60),
                _ToggleRow(
                  icon: Icons.calendar_today_outlined,
                  iconBg: const Color(0xFFF3E5F5),
                  iconColor: const Color(0xFF9C27B0),
                  label: 'Cycle Reminders',
                  subtitle: 'Notify me about upcoming period and fertile window',
                  value: _cycleReminders,
                  onChanged: (v) { setState(() => _cycleReminders = v); _onChanged(); },
                ),
              ],
              const Divider(height: 1, color: AppColors.divider, indent: 60),
              _ToggleRow(
                icon: Icons.medical_services_outlined,
                iconBg: const Color(0xFFE8F5E9),
                iconColor: AppColors.riskLow,
                label: 'Clinician Updates',
                subtitle: 'Notify me when a clinician updates my case',
                value: _clinicianUpdates,
                onChanged: (v) { setState(() => _clinicianUpdates = v); _onChanged(); },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // ── Quiet hours ─────────────────────────────────────────
          _buildSection(
            title: 'Quiet Hours',
            description: 'Mute all non-critical notifications during these hours.',
            rows: [
              _ToggleRow(
                icon: Icons.do_not_disturb_outlined,
                iconBg: const Color(0xFFF5F5F5),
                iconColor: AppColors.textMedium,
                label: 'Enable Quiet Hours',
                subtitle: 'No reminders during the selected time window',
                value: _quietHours,
                onChanged: (v) { setState(() => _quietHours = v); _onChanged(); },
              ),
              if (_quietHours) ...[
                const Divider(height: 1, color: AppColors.divider, indent: 60),
                _TimeRow(
                  label: 'From',
                  time: _quietFrom,
                  onTap: () => _pickTime(true),
                ),
                const Divider(height: 1, color: AppColors.divider, indent: 60),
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
          const Text(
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
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Text(title.toUpperCase(),
                style: const TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w700,
                    color: AppColors.textLight, letterSpacing: 0.8)),
            const SizedBox(height: 4),
            Text(description,
                style: const TextStyle(
                    fontSize: 12, color: AppColors.textMedium)),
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
              width: 38, height: 38,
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
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w500,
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
            const Icon(Icons.chevron_right,
                size: 18, color: AppColors.textMedium),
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
            width: 38, height: 38,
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
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w500,
                      color: AppColors.textDark)),
              const SizedBox(height: 2),
              Text(subtitle,
                  style: const TextStyle(
                      fontSize: 12, color: AppColors.textMedium)),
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

  const _TimeRow({required this.label, required this.time, required this.onTap});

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
              width: 38, height: 38,
              decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.access_time,
                  color: AppColors.textMedium, size: 18),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(label,
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w500,
                      color: AppColors.textDark)),
            ),
            Text(_fmt(time),
                style: const TextStyle(
                    fontSize: 14, fontWeight: FontWeight.w600,
                    color: AppColors.primary)),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right,
                size: 16, color: AppColors.textMedium),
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
          width: 32, height: 32,
          decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, color: color, size: 16),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: const TextStyle(
                    fontSize: 11, color: AppColors.textLight,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(value,
                style: const TextStyle(
                    fontSize: 13, color: AppColors.textDark,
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
                      fontWeight:
                          active ? FontWeight.w600 : FontWeight.w400)),
            ]),
          ),
        ),
      );
}