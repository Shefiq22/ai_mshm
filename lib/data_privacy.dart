import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'api_service.dart';
import 'reminder_service.dart';
import 'routes.dart';

class DataPrivacyScreen extends StatefulWidget {
  const DataPrivacyScreen({super.key});
  @override
  State<DataPrivacyScreen> createState() => _DataPrivacyScreenState();
}

class _DataPrivacyScreenState extends State<DataPrivacyScreen> {
  bool _loading = true;
  bool _saving = false;
  bool _working = false;
  String? _error;
  bool _dataSharingConsent = true;
  bool _researchConsent = false;
  bool _shareWithPhc = true;
  bool _shareWithFmc = true;
  bool _anonymizedData = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ApiService.getPrivacySettings();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final d = (res['data'] as Map<String, dynamic>?) ?? res;
        setState(() {
          _dataSharingConsent = d['data_sharing_consent'] == true;
          _researchConsent = d['research_consent'] == true;
          _shareWithPhc = d['share_with_phc'] == true;
          _shareWithFmc = d['share_with_fmc'] == true;
          _anonymizedData = d['anonymized_data'] == true;
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = res['message']?.toString();
        });
      }
    } catch (_) {
      if (mounted)
        setState(() {
          _loading = false;
          _error = 'Could not load privacy settings.';
        });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final res = await ApiService.updatePrivacySettings({
        'data_sharing_consent': _dataSharingConsent,
        'research_consent': _researchConsent,
        'share_with_phc': _shareWithPhc,
        'share_with_fmc': _shareWithFmc,
        'anonymized_data': _anonymizedData,
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ApiService.isSuccess(res)
            ? 'Privacy settings saved.'
            : (res['message']?.toString() ?? 'Could not save settings.')),
      ));
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _export() async {
    setState(() => _working = true);
    try {
      final res = await ApiService.exportData();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ApiService.isSuccess(res)
            ? (res['message']?.toString() ?? 'Data export requested.')
            : (res['message']?.toString() ?? 'Could not request export.')),
      ));
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _deleteAccount() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Delete account?'),
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                const Text(
                    'This is permanent. Enter your password to confirm deletion.'),
                const SizedBox(height: 12),
                TextField(
                    controller: ctrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'Password')),
              ]),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                ElevatedButton(
                    style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.riskHigh),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Delete',
                        style: TextStyle(color: Colors.white))),
              ],
            ));
    if (ok != true) return;
    setState(() => _working = true);
    try {
      final res = await ApiService.deleteAccount(password: ctrl.text);
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        await ApiService.clearTokens();
        ReminderService.stop();
        await ReminderService.cancelAll();
        if (mounted)
          Navigator.of(context)
              .pushNamedAndRemoveUntil(AppRoutes.login, (r) => false);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                res['message']?.toString() ?? 'Could not delete account.')));
      }
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Widget _toggle(
      String title, String subtitle, bool value, ValueChanged<bool> onChanged) {
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle,
          style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
      value: value,
      activeColor: AppColors.primary,
      onChanged: _saving ? null : onChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: BackButton(color: AppColors.textDark),
        title: Text('Privacy & Data',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
        actions: [
          TextButton(
              onPressed: (_loading || _saving) ? null : _save,
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save'))
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!,
                          style: const TextStyle(color: AppColors.riskHigh))),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                      color: AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.cardBorder)),
                  child: Column(children: [
                    _toggle(
                        'Data sharing consent',
                        'Allow use of your data for service delivery.',
                        _dataSharingConsent,
                        (v) => setState(() => _dataSharingConsent = v)),
                    const Divider(height: 1),
                    _toggle(
                        'Research consent',
                        'Allow anonymized data to be used for research.',
                        _researchConsent,
                        (v) => setState(() => _researchConsent = v)),
                    const Divider(height: 1),
                    _toggle(
                        'Share with PHC',
                        'Allow your assigned primary health centre to access relevant data.',
                        _shareWithPhc,
                        (v) => setState(() => _shareWithPhc = v)),
                    const Divider(height: 1),
                    _toggle(
                        'Share with FMC',
                        'Allow the escalation facility to access relevant data.',
                        _shareWithFmc,
                        (v) => setState(() => _shareWithFmc = v)),
                    const Divider(height: 1),
                    _toggle(
                        'Anonymized data',
                        'Prefer anonymized data where possible.',
                        _anonymizedData,
                        (v) => setState(() => _anonymizedData = v)),
                  ]),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                      color: AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppColors.cardBorder)),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Your data',
                            style: TextStyle(
                                fontSize: 16, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Text(
                            'Request a copy of your data or delete your account. Deletion is permanent and should only be done after backend confirmation.',
                            style: TextStyle(
                                fontSize: 13, color: AppColors.textMedium)),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                            onPressed: _working ? null : _export,
                            icon: const Icon(Icons.download_outlined),
                            label: const Text('Request data export')),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _working ? null : _deleteAccount,
                          icon: const Icon(Icons.delete_outline,
                              color: AppColors.riskHigh),
                          label: const Text('Delete account',
                              style: TextStyle(color: AppColors.riskHigh)),
                          style: OutlinedButton.styleFrom(
                              side:
                                  const BorderSide(color: AppColors.riskHigh)),
                        ),
                      ]),
                ),
                const SizedBox(height: 24),
                // Keep the informational policy text (shortened).
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                      color: AppColors.riskLow.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: AppColors.riskLow.withOpacity(0.25))),
                  child: Text(
                      'Your privacy matters. Data is used for health monitoring and care coordination according to your consent settings.',
                      style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textMedium,
                          height: 1.4)),
                ),
              ],
            ),
    );
  }
}
