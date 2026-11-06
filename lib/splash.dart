import 'package:flutter/material.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'routes.dart';
import 'api_service.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _progressController;
  late Animation<double> _progressAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<double> _scaleAnimation;
  UpdateStatus? _updateStatus;

  @override
  void initState() {
    super.initState();

    // Non-blocking update check (runs alongside the splash animation).
    if (ShorebirdUpdater().isAvailable) {
      ShorebirdUpdater().checkForUpdate().then((status) {
        _updateStatus = status;
      }, onError: (Object _) {});
    }

    _progressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );

    _progressAnimation = Tween<double>(begin: 0.0, end: 0.82).animate(
      CurvedAnimation(parent: _progressController, curve: Curves.easeInOut),
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _progressController,
        curve: const Interval(0.0, 0.4, curve: Curves.easeIn),
      ),
    );

    _scaleAnimation = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(
        parent: _progressController,
        curve: const Interval(0.0, 0.4, curve: Curves.easeOutBack),
      ),
    );

    _progressController.forward();
    ApiService.wakeUp();

    Future.delayed(const Duration(milliseconds: 2800), () async {
      if (!mounted) return;

      // Give a slow update check a short extra window before deciding.
      var status = _updateStatus;
      if (status == null && ShorebirdUpdater().isAvailable) {
        try {
          status = await ShorebirdUpdater()
              .checkForUpdate()
              .timeout(const Duration(seconds: 4));
        } catch (_) {
          status = UpdateStatus.unavailable;
        }
      }
      if (!mounted) return;

      final needsUpdate = status == UpdateStatus.outdated ||
          status == UpdateStatus.restartRequired;
      Navigator.pushReplacementNamed(
          context, needsUpdate ? AppRoutes.updateGate : AppRoutes.welcome);
    });
  }

  @override
  void dispose() {
    _progressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFECEEF2),
      body: Center(
        child: AnimatedBuilder(
          animation: _progressController,
          builder: (context, _) {
            return FadeTransition(
              opacity: _fadeAnimation,
              child: ScaleTransition(
                scale: _scaleAnimation,
                child: Container(
                  width: 340,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 40, vertical: 48),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF5F6FA),
                    borderRadius: BorderRadius.circular(28),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.07),
                        blurRadius: 32,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // App icon using landing.png
                      Container(
                        width: 88,
                        height: 88,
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
                          child: Image.asset(
                            'assets/images/landing.png',
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),

                      // App name
                      const Text(
                        'AIMHER Health',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1A1A1A),
                          letterSpacing: -0.5,
                        ),
                      ),
                      const SizedBox(height: 6),

                      // Subtitle
                      const Text(
                        'Metabolic & Syndromic Health Monitor',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: Color(0xFF888888),
                          fontWeight: FontWeight.w400,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),

                      // Tagline — PMOS corrected
                      const Text(
                        'Clinical-grade PMOS detection with explainable AI',
                        style: TextStyle(
                          fontSize: 15,
                          color: Color(0xFF333333),
                          fontStyle: FontStyle.italic,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 28),

                      // Progress label
                      const Text(
                        'PREPARING YOUR EXPERIENCE',
                        style: TextStyle(
                          fontSize: 10,
                          letterSpacing: 2.5,
                          color: Color(0xFFAAAAAA),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Gradient progress bar
                      AnimatedBuilder(
                        animation: _progressAnimation,
                        builder: (context, _) => GradientProgressBar(
                          value: _progressAnimation.value,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// ── Gradient progress bar ──────────────────────────────────────────────────

class GradientProgressBar extends StatelessWidget {
  final double value;
  const GradientProgressBar({super.key, required this.value});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(99),
      child: SizedBox(
        height: 5,
        child: CustomPaint(
          painter: _GradientProgressPainter(value),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _GradientProgressPainter extends CustomPainter {
  final double value;
  _GradientProgressPainter(this.value);

  @override
  void paint(Canvas canvas, Size size) {
    // Track
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size.width, size.height),
        const Radius.circular(99),
      ),
      Paint()..color = const Color(0xFFDDDDDD),
    );

    // Gradient fill
    if (value > 0) {
      final fillWidth = size.width * value;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, fillWidth, size.height),
          const Radius.circular(99),
        ),
        Paint()
          ..shader = const LinearGradient(
            colors: [
              Color(0xFFA78BFA), // purple
              Color(0xFFF472B6), // pink
              Color(0xFFF87171), // red
            ],
          ).createShader(Rect.fromLTWH(0, 0, fillWidth, size.height)),
      );
    }
  }

  @override
  bool shouldRepaint(_GradientProgressPainter old) => old.value != value;
}
