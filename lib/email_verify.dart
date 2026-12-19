import 'dart:async';
import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

class EmailVerifyScreen extends StatefulWidget {
  const EmailVerifyScreen({super.key});
  @override
  State<EmailVerifyScreen> createState() => _EmailVerifyScreenState();
}

class _EmailVerifyScreenState extends State<EmailVerifyScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 500));

  String  _email     = '';
  int     _cooldown  = 60;
  Timer?  _timer;

  bool    _resending  = false;
  bool    _resentOk   = false;
  String? _resendError;

  @override
  void initState() {
    super.initState();
    _ac.forward();
    _startCooldown();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_email.isEmpty) {
      final args = ModalRoute.of(context)?.settings.arguments;
      if (args is String) {
        _email = args;
      } else if (args is Map) _email = (args['email'] as String?) ?? '';
    }
  }

  @override
  void dispose() {
    _ac.dispose();
    _timer?.cancel();
    super.dispose();
  }

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _cooldown = 60);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() => _cooldown--);
      if (_cooldown <= 0) t.cancel();
    });
  }

  Future<void> _resend() async {
    if (_cooldown > 0 || _resending || _email.isEmpty) return;
    setState(() { _resending = true; _resendError = null; _resentOk = false; });
    try {
      final result = await ApiService.resendVerification(_email);
      if (!mounted) return;
      final statusCode = result['_statusCode'] as int? ?? 200;
      if (statusCode == 429) {
        setState(() => _resendError = 'Too many attempts. Please wait a few minutes.');
      } else {
        setState(() => _resentOk = true);
        _startCooldown();
      }
    } on TimeoutException {
      if (mounted) {
        setState(() =>
          _resendError = 'Server is starting up — please try again shortly.');
      }
    } catch (e) {
      debugPrint('>>> resend error: $e');
      if (mounted) {
        setState(() => _resendError =
          e.toString().contains('SocketException')
              ? 'No internet connection.'
              : 'Something went wrong. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _resending = false);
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
                const SizedBox(height: 40),
                Center(
                  child: Container(
                    width: 80, height: 80,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withOpacity(0.10),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.mark_email_unread_outlined,
                        size: 38, color: AppColors.primary),
                  ),
                ),
                const SizedBox(height: 28),
                Center(
                  child: Text('Check Your Email',
                      style: AppTextStyles.screenTitle.copyWith(fontSize: 22)),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    _email.isNotEmpty
                        ? 'We sent a verification link to\n$_email'
                        : 'We sent a verification link to your email.',
                    style: AppTextStyles.screenSubtitle.copyWith(height: 1.6),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 32),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                        color: AppColors.primary.withOpacity(0.18)),
                  ),
                  child: const Column(children: [
                    _Step('1', 'Open the email from AIMHER Health in your inbox.'),
                    SizedBox(height: 14),
                    _Step('2',
                        'Tap the verification link — it will open in your browser.'),
                    SizedBox(height: 14),
                    _Step('3',
                        'Once verified on the website, come back here and tap the button below to log in.'),
                  ]),
                ),
                const SizedBox(height: 10),
                Center(
                  child: Text(
                    'Check your spam/junk folder if you don\'t see it.',
                    style: AppTextStyles.smallText,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton(
                    onPressed: () => Navigator.pushReplacementNamed(
                        context, AppRoutes.login),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text(
                      'I\'ve Verified — Go to Login',
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 15),
                    ),
                  ),
                ),
                const SizedBox(height: 28),
                Row(children: [
                  Expanded(child: Divider()),
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: Text('Didn\'t get the email?',
                        style: AppTextStyles.smallText),
                  ),
                  Expanded(child: Divider()),
                ]),
                const SizedBox(height: 16),
                if (_resentOk) ...[
                  const _Banner(
                    color: AppColors.riskLow,
                    icon: Icons.check_circle_outline,
                    message: 'A new verification link has been sent.',
                  ),
                  const SizedBox(height: 12),
                ],
                if (_resendError != null) ...[
                  _Banner(
                    color: AppColors.riskHigh,
                    icon: Icons.error_outline,
                    message: _resendError!,
                  ),
                  const SizedBox(height: 12),
                ],
                if (_resending)
                  const Center(child: CircularProgressIndicator())
                else if (_cooldown > 0)
                  Center(
                    child: Text('Resend link in ${_cooldown}s',
                        style: AppTextStyles.smallText),
                  )
                else
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: OutlinedButton(
                      onPressed: _resend,
                      style: OutlinedButton.styleFrom(
                        side: const BorderSide(color: AppColors.primary),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Resend Verification Email',
                          style: AppTextStyles.linkText),
                    ),
                  ),
                const SizedBox(height: 20),
                Center(
                  child: GestureDetector(
                    // Registration does not issue tokens, so the dashboard
                    // would open with no session — every API call would 401.
                    // Send the user to log in instead (the backend decides
                    // whether unverified accounts may sign in).
                    onTap: () => Navigator.pushReplacementNamed(
                        context, AppRoutes.login),
                    child: Text(
                      'Skip for now — go to sign in',
                      style: AppTextStyles.smallText
                          .copyWith(decoration: TextDecoration.underline),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: GestureDetector(
                    onTap: () => Navigator.pushReplacementNamed(
                        context, AppRoutes.signup),
                    child: Text(
                      'Wrong email? Go back to sign up',
                      style: AppTextStyles.smallText
                          .copyWith(decoration: TextDecoration.underline),
                    ),
                  ),
                ),
                const SizedBox(height: 36),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final String number, text;
  const _Step(this.number, this.text);
  @override
  Widget build(BuildContext context) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 26, height: 26,
            decoration: const BoxDecoration(
                color: AppColors.primary, shape: BoxShape.circle),
            child: Center(
              child: Text(number,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text,
                style: AppTextStyles.cardSubtitle.copyWith(height: 1.5)),
          ),
        ],
      );
}

class _Banner extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String message;
  const _Banner(
      {required this.color, required this.icon, required this.message});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color.withOpacity(0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(0.3)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message,
                style: TextStyle(fontSize: 13, color: color, height: 1.5)),
          ),
        ]),
      );
}