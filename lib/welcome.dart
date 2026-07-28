import 'package:flutter/material.dart';
import 'dart:async';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';

class _OnboardingSlide {
  final IconData icon;
  final String headline;
  final String subtitle;
  final String cardTitle;
  final String cardBody;
  const _OnboardingSlide({
    required this.icon,
    required this.headline,
    required this.subtitle,
    required this.cardTitle,
    required this.cardBody,
  });
}

const List<_OnboardingSlide> _slides = [
  _OnboardingSlide(
    icon: Icons.psychology_outlined,
    headline: 'Take Control of Your\nReproductive Health',
    subtitle: 'AI-powered PMOS risk assessment using multi-signal health monitoring.',
    cardTitle: 'AI-Powered Insights',
    cardBody:
        'Advanced machine learning analyses your data continuously '
        'to give you an accurate, personalised PMOS risk score.',
  ),
  _OnboardingSlide(
    icon: Icons.calendar_month_outlined,
    headline: 'Take Control of Your\nMetabolic Health',
    subtitle: 'Your cycle reveals your metabolic story. Stay ahead before imbalances escalate.',
    cardTitle: 'Effortless Cycle Tracking',
    cardBody:
        'Log your period, predict your next cycle, and spot '
        'irregularities that might need a doctor\'s attention.',
  ),
  _OnboardingSlide(
    icon: Icons.shield_outlined,
    headline: 'Take Control of Your\nHormonal Health',
    subtitle: 'Understand your hormones, take control, and feel your best every day.',
    cardTitle: 'Privacy First',
    cardBody:
        'Your health data is end-to-end encrypted and you '
        'control precisely who sees it, always.',
  ),
  _OnboardingSlide(
    icon: Icons.people_outline,
    headline: 'Take Control of Your\nHealth Implications',
    subtitle: 'Better outcomes happen when patients and clinicians share the same data.',
    cardTitle: 'Clinician Integration',
    cardBody:
        'Share a comprehensive health report directly with your '
        'healthcare provider with a single tap.',
  ),
];

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});
  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen>
    with TickerProviderStateMixin {

  final PageController _pageCtrl = PageController();
  int _currentPage = 0;
  Timer? _autoTimer;

  late final AnimationController _pulseCtrl = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 1200),
  )..repeat();

  late final AnimationController _screenFade = AnimationController(
    vsync: this, duration: const Duration(milliseconds: 600),
  );

  @override
  void initState() {
    super.initState();
    _screenFade.forward();
    _autoTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      _pageCtrl.animateToPage(
        (_currentPage + 1) % _slides.length,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOut,
      );
    });
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    _autoTimer?.cancel();
    _pulseCtrl.dispose();
    _screenFade.dispose();
    super.dispose();
  }

  void _onPageChanged(int page) => setState(() => _currentPage = page);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: FadeTransition(
        opacity: CurvedAnimation(parent: _screenFade, curve: Curves.easeOut),
        child: SafeArea(
          child: Column(
            children: [
              const SizedBox(height: 28),

              // Static pulsing brand header
              _PulsingBrandHeader(pulseCtrl: _pulseCtrl),

              const SizedBox(height: 20),

              // Carousel — headline + subtitle + card all move together
              Expanded(
                child: PageView.builder(
                  controller: _pageCtrl,
                  onPageChanged: _onPageChanged,
                  itemCount: _slides.length,
                  itemBuilder: (context, index) =>
                      _SlideView(slide: _slides[index]),
                ),
              ),

              const SizedBox(height: 12),

              // Dot indicators
              _DotRow(
                count: _slides.length,
                current: _currentPage,
                onTap: (i) {
                  _autoTimer?.cancel();
                  _pageCtrl.animateToPage(i,
                      duration: const Duration(milliseconds: 500),
                      curve: Curves.easeInOut);
                },
              ),

              const SizedBox(height: 20),

              // CTA buttons
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  children: [
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: ElevatedButton(
                        onPressed: () =>
                            Navigator.pushNamed(context, AppRoutes.signup),
                        child: const Text('Get Started →'),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: OutlinedButton(
                        onPressed: () =>
                            Navigator.pushNamed(context, AppRoutes.login),
                        style: OutlinedButton.styleFrom(
                          side: const BorderSide(color: AppColors.primary),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                        ),
                        child: const Text('I Already Have an Account',
                            style: AppTextStyles.linkText),
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'By continuing, you agree to our Terms of Service and Privacy Policy',
                      style: AppTextStyles.smallText,
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
}

class _SlideView extends StatelessWidget {
  final _OnboardingSlide slide;
  const _SlideView({required this.slide});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
                    
          // Headline
          Text(
            slide.headline,
            style: AppTextStyles.splashTitle.copyWith(fontSize: 23, height: 1.25),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
                    
          // Brief subtitle
          Text(
            slide.subtitle,
            style: AppTextStyles.cardSubtitle.copyWith(fontSize: 13, height: 1.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 70),
          
          // Feature card
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: AppColors.cardBorder),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.05),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48, height: 48,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(slide.icon, color: AppColors.primary, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(slide.cardTitle,
                          style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                      const SizedBox(height: 6),
                      Text(slide.cardBody,
                          style: AppTextStyles.cardSubtitle
                              .copyWith(fontSize: 13, height: 1.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PulsingBrandHeader extends StatelessWidget {
  final AnimationController pulseCtrl;
  const _PulsingBrandHeader({required this.pulseCtrl});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        SizedBox(
          width: 72, height: 72,
          child: Stack(
            alignment: Alignment.center,
            children: [
              AnimatedBuilder(
                animation: pulseCtrl,
                builder: (_, __) {
                  final v = pulseCtrl.value;
                  return Opacity(
                    opacity: (1.0 - v).clamp(0.0, 1.0) * 0.35,
                    child: Container(
                      width: 44 + 28 * v, height: 44 + 28 * v,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.primary.withOpacity(0.25),
                      ),
                    ),
                  );
                },
              ),
              AnimatedBuilder(
                animation: pulseCtrl,
                builder: (_, __) {
                  final v = (pulseCtrl.value + 0.5) % 1.0;
                  return Opacity(
                    opacity: (1.0 - v).clamp(0.0, 1.0) * 0.2,
                    child: Container(
                      width: 44 + 20 * v, height: 44 + 20 * v,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.primary.withOpacity(0.2),
                      ),
                    ),
                  );
                },
              ),
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withOpacity(0.35),
                      blurRadius: 14, spreadRadius: 1,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.asset('assets/icon/fav.png', width: 22, height: 22, fit: BoxFit.cover),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('AIM-HER Health',
                style: AppTextStyles.splashTitle.copyWith(fontSize: 20)),
            Text('Multi-Signal Health Monitor',
                style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
          ],
        ),
      ],
    );
  }
}

class _DotRow extends StatelessWidget {
  final int count;
  final int current;
  final ValueChanged<int> onTap;
  const _DotRow({required this.count, required this.current, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List.generate(count, (i) {
        final isActive = i == current;
        return GestureDetector(
          onTap: () => onTap(i),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: isActive ? 24 : 8,
            height: 8,
            decoration: BoxDecoration(
              color: isActive ? AppColors.primary : AppColors.cardBorder,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        );
      }),
    );
  }
}