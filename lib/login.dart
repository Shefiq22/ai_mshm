import 'dart:async';
import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'widgets.dart';
import 'api_service.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen>
    with SingleTickerProviderStateMixin {

  late final AnimationController _ac =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 600));
  late final Animation<double> _fade =
      CurvedAnimation(parent: _ac, curve: Curves.easeOut);
  late final Animation<Offset> _slide =
      Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero)
          .animate(CurvedAnimation(parent: _ac, curve: Curves.easeOut));

  final _emailCtrl = TextEditingController();
  final _pwCtrl    = TextEditingController();

  bool    _obscure          = true;
  bool    _loading          = false;
  String? _errorMessage;
  bool    _showResendVerify = false;

  @override
  void initState() {
    super.initState();
    _ac.forward();
  }

  @override
  void dispose() {
    _ac.dispose();
    _emailCtrl.dispose();
    _pwCtrl.dispose();
    super.dispose();
  }

  // ── Section 8: post-login routing ─────────────────────────────────────────
  String _routeFor(Map<String, dynamic> user) {
    if (user['is_email_verified'] == false) return AppRoutes.emailVerify;
    if (user['onboarding_completed'] == false) return AppRoutes.OnboardingFlow;
    return AppRoutes.dashboard;
  }

  // ── Login (Section 4.2) ────────────────────────────────────────────────────
  Future<void> _handleLogin() async {
    final email    = _emailCtrl.text.trim();
    final password = _pwCtrl.text;

    if (email.isEmpty || password.isEmpty) {
      setState(() {
        _errorMessage     = 'Please enter your email (or patient ID) and password.';
        _showResendVerify = false;
      });
      return;
    }

    setState(() {
      _loading          = true;
      _errorMessage     = null;
      _showResendVerify = false;
    });

    try {
      final result = await ApiService.login(email: email, password: password);
      if (!mounted) return;

      final statusCode = result['_statusCode'] as int? ?? 0;

      // 200 = success
      if (statusCode == 200 && ApiService.isSuccess(result)) {
        final data  = result['data'] as Map<String, dynamic>;
        final user  = data['user']  as Map<String, dynamic>;
        final route = _routeFor(user);

        if (route == AppRoutes.OnboardingFlow) {
          final step = (user['onboarding_step'] as num?)?.toInt() ?? 0;
          Navigator.pushReplacementNamed(context, route,
              arguments: {'onboarding_step': step});
        } else if (route == AppRoutes.emailVerify) {
          Navigator.pushReplacementNamed(context, route,
              arguments: email);
        } else {
          Navigator.pushReplacementNamed(context, route);
        }
        return;
      }

      // 429 = rate limited
      if (statusCode == 429) {
        setState(() {
          _errorMessage     = 'Too many attempts. Please wait and try again.';
          _showResendVerify = false;
        });
        return;
      }

      // 400 = email_not_verified (Section 6.2)
      if (statusCode == 400) {
        final topCode   = result['code'] as String?;
        final errorsMap = result['errors'] as Map<String, dynamic>?;
        final code      = topCode ??
            errorsMap?['code'] as String? ??
            errorsMap?['non_field_errors']?.toString();

        if (code == 'email_not_verified' ||
            result['message']
                    ?.toString()
                    .toLowerCase()
                    .contains('verified') ==
                true) {
          setState(() {
            _errorMessage     = 'Your email has not been verified yet.';
            _showResendVerify = true;
          });
          return;
        }
      }

      // 401 = wrong credentials
      setState(() {
        _errorMessage = (result['message'] as String?) ??
            'Incorrect email/patient ID or password. Please try again.';
        _showResendVerify = false;
      });
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _errorMessage     =
              'Server is starting up — please wait a moment and try again.';
          _showResendVerify = false;
        });
      }
    } catch (e) {
      debugPrint('>>> login error: $e');
      if (mounted) {
        setState(() {
          _errorMessage = e.toString().contains('SocketException')
              ? 'No internet connection. Please check your network.'
              : 'Something went wrong. Please try again.';
          _showResendVerify = false;
        });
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
                child: Column(children: [
                  const SizedBox(height: 32),
                  Container(
                    width: 72, height: 72,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.09),
                          blurRadius: 12,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Image.asset('assets/images/landing.png',
                          fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text('AIM-HER Health',
                      style: TextStyle(fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1A1A1A),
                          letterSpacing: -0.5)),
                  const SizedBox(height: 24),

                  const Text('Welcome Back', style: AppTextStyles.screenTitle),
                  const SizedBox(height: 6),
                  const Text('Log in to continue tracking your health',
                      style: AppTextStyles.screenSubtitle),
                  const SizedBox(height: 28),

                  const Text('Email or Patient ID', style: AppTextStyles.inputLabel),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _emailCtrl,
                    textInputAction: TextInputAction.next,
                    style: AppTextStyles.inputText,
                    decoration: const InputDecoration(
                      hintText: 'you@example.com or MDC/xxxx/xxxxxx',
                      prefixIcon: Icon(Icons.mail_outline,
                          color: AppColors.textHint, size: 20),
                    ),
                  ),
                  const SizedBox(height: 18),

                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Password', style: AppTextStyles.inputLabel),
                      GestureDetector(
                        onTap: () => Navigator.pushNamed(
                            context, AppRoutes.forgotPassword),
                        child: const Text('Forgot Password?',
                            style: AppTextStyles.linkText),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _pwCtrl,
                    obscureText: _obscure,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _handleLogin(),
                    style: AppTextStyles.inputText,
                    decoration: InputDecoration(
                      hintText: 'Enter your password',
                      prefixIcon: const Icon(Icons.lock_outline,
                          color: AppColors.textHint, size: 20),
                      suffixIcon: GestureDetector(
                        onTap: () =>
                            setState(() => _obscure = !_obscure),
                        child: Icon(
                          _obscure
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          color: AppColors.textHint, size: 20,
                        ),
                      ),
                    ),
                  ),

                  if (_errorMessage != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: AppColors.riskHigh.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color:
                                AppColors.riskHigh.withOpacity(0.3)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            const Icon(Icons.error_outline,
                                size: 16, color: AppColors.riskHigh),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(_errorMessage!,
                                  style: const TextStyle(
                                      fontSize: 13,
                                      color: AppColors.riskHigh)),
                            ),
                          ]),
                          if (_showResendVerify) ...[
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: () => Navigator.pushNamed(
                                context, AppRoutes.emailVerify,
                                arguments: _emailCtrl.text.trim(),
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 7),
                                decoration: BoxDecoration(
                                  color: AppColors.primary,
                                  borderRadius:
                                      BorderRadius.circular(8),
                                ),
                                child: const Text(
                                    'Resend Verification Email →',
                                    style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight:
                                            FontWeight.w600)),
                              ),
                            ),
                          ],
                        ],
                      ),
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
                    PrimaryButton(
                        label: 'Log In', onPressed: _handleLogin),

                  const SizedBox(height: 32),
                  Center(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Text("Don't have an account? ",
                          style: AppTextStyles.smallText),
                      GestureDetector(
                        onTap: () => Navigator.pushNamed(
                            context, AppRoutes.signup),
                        child: const Text('Sign Up',
                            style: AppTextStyles.linkText),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}