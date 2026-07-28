import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

class ResetPasswordScreen extends StatefulWidget {
  const ResetPasswordScreen({super.key});
  @override
  State<ResetPasswordScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<ResetPasswordScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 500));

  final _tokenCtrl   = TextEditingController();
  final _pwCtrl      = TextEditingController();
  final _confirmCtrl = TextEditingController();

  bool    _obscurePw      = true;
  bool    _obscureConfirm = true;
  bool    _loading        = false;
  bool    _success        = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _ac.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is Map && args.containsKey('token') && _tokenCtrl.text.isEmpty) {
      _tokenCtrl.text = args['token'] as String;
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    _tokenCtrl.dispose();
    _pwCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _pasteToken() async {
    final data = await Clipboard.getData('text/plain');
    if (data?.text == null) return;
    var text = data!.text!.trim();
    final uri = Uri.tryParse(text);
    if (uri != null && uri.queryParameters.containsKey('token')) {
      text = uri.queryParameters['token']!;
    }
    setState(() { _tokenCtrl.text = text; _errorMsg = null; });
  }

  Future<void> _submit() async {
    final token   = _tokenCtrl.text.trim();
    final pw      = _pwCtrl.text;
    final confirm = _confirmCtrl.text;
    if (token.isEmpty) {
      setState(() => _errorMsg = 'Please paste the reset token from your email link.');
      return;
    }
    if (pw.isEmpty || confirm.isEmpty) {
      setState(() => _errorMsg = 'Please enter and confirm your new password.');
      return;
    }
    if (pw != confirm) {
      setState(() => _errorMsg = 'Passwords do not match.');
      return;
    }
    if (pw.length < 8) {
      setState(() => _errorMsg = 'Password must be at least 8 characters.');
      return;
    }
    setState(() { _loading = true; _errorMsg = null; });
    try {
      final result = await ApiService.resetPassword(
        token: token, password: pw, confirmPassword: confirm,
      );
      if (!mounted) return;
      final statusCode = result['_statusCode'] as int? ?? 0;
      if (statusCode == 200 && ApiService.isSuccess(result)) {
        setState(() { _loading = false; _success = true; });
        return;
      }
      if (statusCode == 429) {
        setState(() => _errorMsg = 'Too many attempts. Please wait and try again.');
        return;
      }
      final errors = result['errors'] as Map<String, dynamic>?;
      String? fieldError;
      if (errors != null && errors.isNotEmpty) {
        final first = errors.values.first;
        fieldError = first is List ? (first.first as String?) : first.toString();
      }
      setState(() => _errorMsg = fieldError
          ?? (result['message'] as String?)
          ?? 'This link has expired or is invalid. Please request a new one.');
    } on TimeoutException {
      if (mounted) {
        setState(() =>
          _errorMsg = 'Server is starting up — please wait and try again.');
      }
    } catch (e) {
      debugPrint('>>> resetPassword error: $e');
      if (mounted) {
        setState(() => _errorMsg =
          e.toString().contains('SocketException')
              ? 'No internet connection. Please check your network.'
              : 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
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
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 350),
              child: _success ? _buildSuccess() : _buildForm(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSuccess() {
    return Column(
      key: const ValueKey('success'),
      children: [
        const SizedBox(height: 80),
        Center(
          child: Container(
            width: 80, height: 80,
            decoration: BoxDecoration(
              color: AppColors.riskLow.withOpacity(0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check_circle_outline,
                size: 44, color: AppColors.riskLow),
          ),
        ),
        const SizedBox(height: 28),
        Text('Password Updated!',
            style: AppTextStyles.screenTitle.copyWith(fontSize: 22),
            textAlign: TextAlign.center),
        const SizedBox(height: 12),
        Text(
          'Your password has been reset successfully. '
          'You can now log in with your new password.',
          style: AppTextStyles.screenSubtitle.copyWith(height: 1.6),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 40),
        PrimaryButton(
          label: 'Go to Login',
          onPressed: () =>
              Navigator.pushReplacementNamed(context, AppRoutes.login),
        ),
        const SizedBox(height: 32),
      ],
    );
  }

  Widget _buildForm() {
    return Column(
      key: const ValueKey('form'),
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
          child: const Icon(Icons.lock_reset, size: 26, color: AppColors.primary),
        ),
        const SizedBox(height: 20),
        const Text('Set New Password', style: AppTextStyles.screenTitle),
        const SizedBox(height: 8),
        const Text(
          'Paste the token from your reset link, then choose a new password.',
          style: AppTextStyles.screenSubtitle,
        ),
        const SizedBox(height: 28),
        const Text('Reset Token', style: AppTextStyles.inputLabel),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _tokenCtrl,
              style: AppTextStyles.inputText,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                hintText: 'Paste token from reset link…',
                prefixIcon: Icon(Icons.key_outlined,
                    color: AppColors.textHint, size: 20),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: _pasteToken,
              child: Container(
                padding: const EdgeInsets.all(14),
                child: const Icon(Icons.content_paste_rounded,
                    color: AppColors.primary, size: 22),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.primary.withOpacity(0.05),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.info_outline, size: 16, color: AppColors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Open the reset link from your email in your browser, '
                'copy the token from the URL bar (after ?token=), '
                'then paste it above.',
                style: AppTextStyles.smallText.copyWith(height: 1.5),
              ),
            ),
          ]),
        ),
        const SizedBox(height: 24),
        const Text('New Password', style: AppTextStyles.inputLabel),
        const SizedBox(height: 8),
        TextField(
          controller: _pwCtrl,
          obscureText: _obscurePw,
          textInputAction: TextInputAction.next,
          style: AppTextStyles.inputText,
          decoration: InputDecoration(
            hintText: 'Min 8 characters',
            prefixIcon: const Icon(Icons.lock_outline,
                color: AppColors.textHint, size: 20),
            suffixIcon: GestureDetector(
              onTap: () => setState(() => _obscurePw = !_obscurePw),
              child: Icon(
                _obscurePw
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                color: AppColors.textHint, size: 20,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Text('Confirm New Password', style: AppTextStyles.inputLabel),
        const SizedBox(height: 8),
        TextField(
          controller: _confirmCtrl,
          obscureText: _obscureConfirm,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          style: AppTextStyles.inputText,
          decoration: InputDecoration(
            hintText: 'Re-enter new password',
            prefixIcon: const Icon(Icons.lock_outline,
                color: AppColors.textHint, size: 20),
            suffixIcon: GestureDetector(
              onTap: () => setState(() => _obscureConfirm = !_obscureConfirm),
              child: Icon(
                _obscureConfirm
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                color: AppColors.textHint, size: 20,
              ),
            ),
          ),
        ),
        if (_errorMsg != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.riskHigh.withOpacity(0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_errorMsg!,
                        style: const TextStyle(fontSize: 13, color: AppColors.riskHigh)),
                    if (_errorMsg!.toLowerCase().contains('expired') ||
                        _errorMsg!.toLowerCase().contains('invalid')) ...[
                      const SizedBox(height: 8),
                      GestureDetector(
                        onTap: () => Navigator.pushReplacementNamed(
                            context, AppRoutes.forgotPassword),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 7),
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text('Request a new reset link →',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ]),
          ),
        ],
        const SizedBox(height: 28),
        if (_loading)
          const Column(children: [
            Center(child: CircularProgressIndicator()),
            SizedBox(height: 12),
            Text('Updating password… please wait.',
                style: AppTextStyles.smallText, textAlign: TextAlign.center),
          ])
        else
          PrimaryButton(label: 'Reset Password', onPressed: _submit),
        const SizedBox(height: 24),
        Center(
          child: GestureDetector(
            onTap: () =>
                Navigator.pushReplacementNamed(context, AppRoutes.login),
            child: const Text('Back to Login', style: AppTextStyles.linkText),
          ),
        ),
        const SizedBox(height: 32),
      ],
    );
  }
}