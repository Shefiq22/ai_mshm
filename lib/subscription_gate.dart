import 'package:flutter/material.dart';

import 'api_service.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'reminder_service.dart';
import 'routes.dart';
import 'subscription_service.dart';

/// Route-level subscription gate, mirroring the web app's SubscriptionGate.
///
///  - [hard]: requires `is_active === true` (dashboard, check-ins, rPPG).
///    When blocked shows a full-screen "trial ended" page with
///    [View Plans] + [Sign out].
///  - [premium]: requires `has_premium_access === true` (risk, labs,
///    clinical, weekly tools). When blocked shows an upgrade dialog and
///    pops back.
///
/// While the status is unknown the child is shown (fail-open on network
/// errors so an outage can't lock users out); once the status resolves a
/// blocked user is gated. Trial activation is prompted once per session.
class SubscriptionGate extends StatefulWidget {
  final bool hard;
  final bool premium;
  final Widget child;

  const SubscriptionGate({
    super.key,
    this.hard = false,
    this.premium = false,
    required this.child,
  });

  @override
  State<SubscriptionGate> createState() => _SubscriptionGateState();
}

class _SubscriptionGateState extends State<SubscriptionGate> {
  /// Once-per-session guard so the trial modal isn't re-shown on every
  /// gated screen the user opens.
  static bool _trialPromptShown = false;

  bool _blocked = false;
  bool _canStartTrial = false;

  @override
  void initState() {
    super.initState();
    // React to status changes (402 interceptor, post-payment refresh) so a
    // hard-gated screen unblocks as soon as the subscription is active again.
    SubscriptionService.instance.addListener(_onStatusChanged);
    _check();
  }

  @override
  void dispose() {
    SubscriptionService.instance.removeListener(_onStatusChanged);
    super.dispose();
  }

  void _onStatusChanged() {
    if (!mounted || !widget.hard) return;
    final s = SubscriptionService.instance.status;
    setState(() {
      _blocked = s != null && !s.isActive;
      _canStartTrial = s != null && s.isTrial && !s.trialActivated;
    });
  }

  Future<void> _check() async {
    final status = await SubscriptionService.instance.ensureStatus();
    // Also kick a background refresh so a stale cache self-heals.
    SubscriptionService.instance.refreshNow();
    if (!mounted) return;

    if (status == null) {
      // No cache + fetch failed → fail open; child is already showing.
      return;
    }

    // Trial exists but was never activated → offer one-time activation.
    if (status.isTrial && !status.trialActivated && !_trialPromptShown) {
      _trialPromptShown = true;
      await _maybeActivateTrial();
      if (!mounted) return;
    }

    final s = SubscriptionService.instance.status;
    if (s == null) return;

    final blocked = widget.hard
        ? !s.isActive
        : widget.premium
            ? !s.hasPremiumAccess
            : false;
    if (blocked) {
      if (widget.hard) {
        setState(() {
          _blocked = true;
          // A user who never activated their trial isn't "expired" — offer
          // trial activation on the blocked screen instead of only plans.
          _canStartTrial = s.isTrial && !s.trialActivated;
        });
      } else {
        await _showUpgradeDialog();
        if (mounted) Navigator.of(context).maybePop();
      }
      return;
    }
  }

  Future<void> _maybeActivateTrial() async {
    final start = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Start your free trial',
            style: TextStyle(fontWeight: FontWeight.w700)),
        content: const Text(
            'Activate your free trial to unlock daily check-ins, cycle '
            'tracking and health tools.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Maybe later'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Start trial'),
          ),
        ],
      ),
    );
    if (start == true) {
      await SubscriptionService.instance.activateTrial();
    }
  }

  Future<void> _showUpgradeDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Premium feature',
            style: TextStyle(fontWeight: FontWeight.w700)),
        content: const Text(
            'This feature requires an active Basic or Premium plan. '
            'Upgrade to continue.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Not now'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.pushNamed(context, AppRoutes.subscription);
            },
            child: const Text('View plans'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_blocked) {
      return _TrialEndedScreen(
        canStartTrial: _canStartTrial,
        onTrialStarted: () => setState(() => _blocked = false),
      );
    }
    // Show the child immediately; the gate only swaps in blocking UI once
    // the status has resolved AND the user is actually blocked.
    return widget.child;
  }
}

/// Global paywall shown when the server returns HTTP 402
/// (`subscription_inactive`) on any gated endpoint — the backend now
/// enforces subscriptions, so this can fire mid-session at any time.
/// Mirrors the trial-ended screen: upgrade or sign out.
class SubscriptionPaywall extends StatelessWidget {
  final String? message;
  const SubscriptionPaywall({super.key, this.message});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: const Text('Subscription inactive',
          style: TextStyle(fontWeight: FontWeight.w700)),
      content: Text(
        message != null && message!.isNotEmpty
            ? message!
            : 'Your subscription is inactive. Choose a plan to keep using '
                'AIMHER Health.',
        style: AppTextStyles.bodyText
            .copyWith(color: AppColors.textMedium),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Not now'),
        ),
        TextButton(
          onPressed: () async {
            Navigator.pop(context);
            await ApiService.logout();
            SubscriptionService.instance.clear();
            ReminderService.stop();
            await ReminderService.cancelAll();
            if (context.mounted) {
              Navigator.of(context).pushNamedAndRemoveUntil(
                  AppRoutes.login, (r) => false);
            }
          },
          child: Text('Sign out',
              style: TextStyle(color: AppColors.textMedium)),
        ),
        ElevatedButton(
          onPressed: () {
            Navigator.pop(context);
            Navigator.pushNamed(context, AppRoutes.subscription);
          },
          child: const Text('View Plans'),
        ),
      ],
    );
  }
}

class _TrialEndedScreen extends StatefulWidget {
  final bool canStartTrial;
  final VoidCallback? onTrialStarted;
  const _TrialEndedScreen({this.canStartTrial = false, this.onTrialStarted});

  @override
  State<_TrialEndedScreen> createState() => _TrialEndedScreenState();
}

class _TrialEndedScreenState extends State<_TrialEndedScreen> {
  bool _startingTrial = false;

  Future<void> _startTrial() async {
    if (_startingTrial) return;
    setState(() => _startingTrial = true);
    final ok = await SubscriptionService.instance.activateTrial();
    if (!mounted) return;
    if (ok) {
      widget.onTrialStarted?.call();
    } else {
      setState(() => _startingTrial = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not start trial. Please try View Plans.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.1),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.lock_clock,
                      size: 36, color: AppColors.primary),
                ),
                const SizedBox(height: 20),
                Text('Your free trial has ended',
                    style: AppTextStyles.cardTitle
                        .copyWith(fontSize: 20),
                    textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                  'Your session and health data are safe. Choose a plan to '
                  'keep using AIMHER Health.',
                  style: AppTextStyles.bodyText
                      .copyWith(color: AppColors.textMedium),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 28),
                if (widget.canStartTrial) ...[
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _startingTrial ? null : _startTrial,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: _startingTrial
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Text('Start Free Trial',
                              style:
                                  TextStyle(fontWeight: FontWeight.w700)),
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () =>
                        Navigator.pushNamed(context, AppRoutes.subscription),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('View Plans',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: () async {
                      await ApiService.logout();
                      SubscriptionService.instance.clear();
                      ReminderService.stop();
                      await ReminderService.cancelAll();
                      if (context.mounted) {
                        Navigator.of(context).pushNamedAndRemoveUntil(
                            AppRoutes.login, (r) => false);
                      }
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.textMedium,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Sign out'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
