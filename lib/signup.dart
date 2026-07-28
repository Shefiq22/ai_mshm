import 'dart:async';
import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

class SignupScreen extends StatefulWidget {
  const SignupScreen({super.key});
  @override
  State<SignupScreen> createState() => _SignupScreenState();
}

class _SignupScreenState extends State<SignupScreen>
    with SingleTickerProviderStateMixin {

  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 600));
  late final Animation<double> _fade =
      CurvedAnimation(parent: _ac, curve: Curves.easeOut);
  late final Animation<Offset> _slide =
      Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero)
          .animate(CurvedAnimation(parent: _ac, curve: Curves.easeOut));

  final _nameCtrl    = TextEditingController();
  final _emailCtrl   = TextEditingController();
  final _pwCtrl      = TextEditingController();
  final _confirmCtrl = TextEditingController();

  // Role is always 'patient' — no clinician option.
  bool    _obscurePw      = true;
  bool    _obscureConfirm = true;
  bool    _loading        = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _ac.forward();
  }

  @override
  void dispose() {
    _ac.dispose();
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _pwCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  // ── Register (Section 4.1) ─────────────────────────────────────────────────
  Future<void> _handleRegister() async {
    final name    = _nameCtrl.text.trim();
    final email   = _emailCtrl.text.trim();
    final pw      = _pwCtrl.text;
    final confirm = _confirmCtrl.text;

    if (name.isEmpty || email.isEmpty || pw.isEmpty || confirm.isEmpty) {
      setState(() => _errorMessage = 'Please fill in all fields.');
      return;
    }
    if (pw != confirm) {
      setState(() => _errorMessage = 'Passwords do not match.');
      return;
    }

    setState(() { _loading = true; _errorMessage = null; });

    try {
      final result = await ApiService.register(
        fullName:        name,
        email:           email,
        password:        pw,
        confirmPassword: confirm,
        role:            'patient',
      );
      if (!mounted) return;

      final statusCode = result['_statusCode'] as int? ?? 0;

      // 201 = account created (Section 4.1)
      if (statusCode == 201 || ApiService.isSuccess(result)) {
        Navigator.pushNamed(context, AppRoutes.emailVerify, arguments: email);
        return;
      }

      // 429 = rate limited
      if (statusCode == 429) {
        setState(() => _errorMessage =
            'Too many attempts. Please wait a moment and try again.');
        return;
      }

      // 400 = validation error — show first field-level error
      final errors = result['errors'] as Map<String, dynamic>?;
      if (errors != null && errors.isNotEmpty) {
        final first = errors.values.first;
        setState(() => _errorMessage = first is List
            ? (first.first as String?) ?? 'Registration failed.'
            : first.toString());
      } else {
        setState(() => _errorMessage =
            (result['message'] as String?) ?? 'Registration failed.');
      }
    } on TimeoutException {
      if (mounted) {
        setState(() => _errorMessage =
            'Server is starting up — please wait a moment and try again.');
      }
    } catch (e) {
      debugPrint('>>> signup error: $e');
      if (mounted) {
        setState(() => _errorMessage =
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
          opacity: _fade,
          child: SlideTransition(
            position: _slide,
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 20),
                  const BackRow(),
                  const SizedBox(height: 24),
                  const BrandBadge(),
                  const SizedBox(height: 14),
                  const Text('Create your account',
                      style: AppTextStyles.screenTitle),
                  const SizedBox(height: 6),
                  const Text('Start your personalised health journey',
                      style: AppTextStyles.screenSubtitle),
                  const SizedBox(height: 28),

                  const SizedBox(height: 24),

                  const Text('Full Name', style: AppTextStyles.inputLabel),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _nameCtrl,
                    textInputAction: TextInputAction.next,
                    style: AppTextStyles.inputText,
                    decoration: const InputDecoration(
                      hintText: 'Your full name',
                      prefixIcon: Icon(Icons.person_outline,
                          color: AppColors.textHint, size: 20),
                    ),
                  ),
                  const SizedBox(height: 18),

                  const Text('Email', style: AppTextStyles.inputLabel),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    style: AppTextStyles.inputText,
                    decoration: const InputDecoration(
                      hintText: 'you@example.com',
                      prefixIcon: Icon(Icons.mail_outline,
                          color: AppColors.textHint, size: 20),
                    ),
                  ),
                  const SizedBox(height: 18),

                  const Text('Password', style: AppTextStyles.inputLabel),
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
                        onTap: () =>
                            setState(() => _obscurePw = !_obscurePw),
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

                  const Text('Confirm Password', style: AppTextStyles.inputLabel),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _confirmCtrl,
                    obscureText: _obscureConfirm,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _handleRegister(),
                    style: AppTextStyles.inputText,
                    decoration: InputDecoration(
                      hintText: 'Re-enter password',
                      prefixIcon: const Icon(Icons.lock_outline,
                          color: AppColors.textHint, size: 20),
                      suffixIcon: GestureDetector(
                        onTap: () => setState(
                            () => _obscureConfirm = !_obscureConfirm),
                        child: Icon(
                          _obscureConfirm
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          color: AppColors.textHint, size: 20,
                        ),
                      ),
                    ),
                  ),

                  if (_errorMessage != null) ...[
                    const SizedBox(height: 12),
                    _ErrorBanner(_errorMessage!),
                  ],

                  const SizedBox(height: 28),

                  if (_loading)
                    _LoadingHint()
                  else
                    PrimaryButton(
                        label: 'Create Account',
                        onPressed: _handleRegister),

                  const SizedBox(height: 20),
                  Center(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Text('Already have an account? ',
                          style: AppTextStyles.smallText),
                      GestureDetector(
                        onTap: () => Navigator.pushReplacementNamed(
                            context, AppRoutes.login),
                        child: const Text('Log In',
                            style: AppTextStyles.linkText),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RoleTab extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  const _RoleTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });
  @override
  Widget build(BuildContext context) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(
              color: selected ? AppColors.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon,
                    size: 16,
                    color: selected ? Colors.white : AppColors.textMedium),
                const SizedBox(width: 6),
                Text(label,
                    style: TextStyle(
                      color:
                          selected ? Colors.white : AppColors.textMedium,
                      fontWeight: FontWeight.w500,
                    )),
              ],
            ),
          ),
        ),
      );
}

// ── Shared small widgets ──────────────────────────────────────────────────────
class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner(this.message);
  @override
  Widget build(BuildContext context) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.riskHigh.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border:
              Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message,
                style:
                    const TextStyle(fontSize: 13, color: AppColors.riskHigh)),
          ),
        ]),
      );
}

class _LoadingHint extends StatelessWidget {
  @override
  Widget build(BuildContext context) => const Column(children: [
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 12),
        Text(
          'Connecting… this may take up to 30 s on first load.',
          style: AppTextStyles.smallText,
          textAlign: TextAlign.center,
        ),
      ]);
}