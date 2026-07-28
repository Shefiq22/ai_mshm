import 'dart:async';
import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// ForgotPasswordScreen  (Section 4.7)
//
// POST /api/v1/auth/forgot-password/ → always 200 (security: never confirms
// whether the email exists). Show success state unconditionally on non-error.
// ══════════════════════════════════════════════════════════════════════════════
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({super.key});
  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen>
    with SingleTickerProviderStateMixin {

  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 500));

  final _emailCtrl = TextEditingController();
  bool    _loading  = false;
  bool    _sent     = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _ac.forward();
  }

  @override
  void dispose() {
    _ac.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _emailCtrl.text.trim();
    if (email.isEmpty) {
      setState(() => _errorMsg = 'Please enter your email address.');
      return;
    }
    setState(() { _loading = true; _errorMsg = null; });
    try {
      final result = await ApiService.forgotPassword(email);
      if (!mounted) return;
      final statusCode = result['_statusCode'] as int? ?? 200;
      if (statusCode == 429) {
        setState(() {
          _loading  = false;
          _errorMsg = 'Too many attempts. Please wait and try again.';
        });
        return;
      }
      // 200 always — show confirmation regardless
      setState(() { _loading = false; _sent = true; });
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _loading  = false;
        _errorMsg = 'Server is starting up — please wait a moment and try again.';
      });
    } catch (e) {
      debugPrint('>>> forgotPassword error: $e');
      if (!mounted) return;
      setState(() {
        _loading  = false;
        _errorMsg = e.toString().contains('SocketException')
            ? 'No internet connection. Please check your network.'
            : 'Something went wrong. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: FadeTransition(
          opacity: CurvedAnimation(parent: _ac, curve: Curves.easeOut),
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 20),
                const BackRow(),
                const SizedBox(height: 32),
                Container(
                  width: 52, height: 52,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.lock_reset,
                      size: 26, color: AppColors.primary),
                ),
                const SizedBox(height: 20),
                const Text('Reset Your Password',
                    style: AppTextStyles.screenTitle),
                const SizedBox(height: 8),
                const Text(
                  'Enter your account email and we\'ll send a reset link.',
                  style: AppTextStyles.screenSubtitle,
                ),
                const SizedBox(height: 32),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 300),
                  child: _sent ? _buildConfirmation() : _buildForm(),
                ),
                const SizedBox(height: 24),
                Center(
                  child: GestureDetector(
                    onTap: () => Navigator.pushReplacementNamed(
                        context, AppRoutes.login),
                    child: const Text('Back to Login',
                        style: AppTextStyles.linkText),
                  ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildForm() {
    return Column(
      key: const ValueKey('form'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Email Address', style: AppTextStyles.inputLabel),
        const SizedBox(height: 8),
        TextField(
          controller: _emailCtrl,
          keyboardType: TextInputType.emailAddress,
          style: AppTextStyles.inputText,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            hintText: 'you@example.com',
            prefixIcon: Icon(Icons.mail_outline,
                color: AppColors.textHint, size: 20),
          ),
        ),
        if (_errorMsg != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.riskHigh.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: AppColors.riskHigh.withOpacity(0.3)),
            ),
            child: Row(children: [
              const Icon(Icons.error_outline,
                  size: 16, color: AppColors.riskHigh),
              const SizedBox(width: 8),
              Expanded(
                child: Text(_errorMsg!,
                    style: const TextStyle(
                        fontSize: 13, color: AppColors.riskHigh)),
              ),
            ]),
          ),
        ],
        const SizedBox(height: 28),
        if (_loading)
          const Column(children: [
            Center(child: CircularProgressIndicator()),
            SizedBox(height: 12),
            Text(
              'Connecting… this may take up to 30 s on first load.',
              style: AppTextStyles.smallText,
              textAlign: TextAlign.center,
            ),
          ])
        else
          PrimaryButton(label: 'Send Reset Link', onPressed: _submit),
      ],
    );
  }

 Widget _buildConfirmation() {
    return Column(
      key: const ValueKey('confirmation'),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppColors.primary.withOpacity(0.06),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.primary.withOpacity(0.2)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36, height: 36,
                decoration: BoxDecoration(
                  color: AppColors.riskLow.withOpacity(0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(Icons.check_circle_outline,
                    color: AppColors.riskLow, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Check Your Inbox', style: AppTextStyles.featureTitle),
                    const SizedBox(height: 6),
                    Text(
                      'If ${_emailCtrl.text.trim()} is registered, '
                      'a reset link will arrive shortly. '
                      'Check your spam folder if you don\'t see it.',
                      style: AppTextStyles.cardSubtitle,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        GestureDetector(
          onTap: () => Navigator.pushNamed(context, AppRoutes.resetPassword),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.06),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.primary.withOpacity(0.25)),
            ),
            child: Row(children: [
              const Icon(Icons.key_outlined, size: 18, color: AppColors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Already have the reset token?\nTap here to set your new password.',
                  style: AppTextStyles.cardSubtitle.copyWith(
                    color: AppColors.primary,
                    fontWeight: FontWeight.w500,
                    height: 1.5,
                  ),
                ),
              ),
              const Icon(Icons.arrow_forward_ios,
                  size: 14, color: AppColors.primary),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        GestureDetector(
          onTap: () => setState(() { _sent = false; _errorMsg = null; }),
          child: Text('Try a different email address',
              style: AppTextStyles.linkText.copyWith(fontSize: 13)),
        ),
      ],
    );
 }
  }