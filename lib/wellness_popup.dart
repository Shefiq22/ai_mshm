import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'wellness_tips.dart';

/// Shows a gentle in-app wellness tip popup roughly once per hour while the
/// app is open on the dashboard, capped per time-of-day window:
///   • morning check-in window (5 AM–12 PM): 2 messages/day, morning tips
///   • afternoon window (12–5 PM):            2 messages/day, general tips
///   • evening check-in window (5 PM–12 AM): 2 messages/day, evening tips
///   • night (12–5 AM):                       no popups
/// A global 1-hour minimum gap applies across windows.
class WellnessTipPopup {
  WellnessTipPopup._();

  static const _kCheckInterval = Duration(minutes: 30);
  static const _kMinGap = Duration(hours: 1);
  static const _kDayKey = 'wellness_tip_day';
  static const _kLastShownKey = 'wellness_tip_last_shown';
  static const _kCountPrefix = 'wellness_tip_count_';

  static Timer? _timer;
  static Timer? _firstTimer;
  static final Map<TipWindow, int> _rotation = {
    for (final w in TipWindow.values) w: 0,
  };

  static void start(BuildContext context) {
    _timer?.cancel();
    _firstTimer?.cancel();
    // Give the dashboard a moment to settle before the first possible popup.
    _timer = Timer.periodic(_kCheckInterval, (_) => _maybeShow(context));
    _firstTimer = Timer(const Duration(minutes: 5), () => _maybeShow(context));
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
    _firstTimer?.cancel();
    _firstTimer = null;
  }

  static String _countKey(TipWindow w) => '$_kCountPrefix${w.name}';

  static Future<void> _maybeShow(BuildContext context) async {
    try {
      if (!context.mounted) return;
      final now = DateTime.now();
      final window = tipWindowForHour(now.hour);
      final cap = tipCapForWindow(window);
      if (cap == 0) return; // night-time — nobody wants a popup at 2 AM

      final prefs = await SharedPreferences.getInstance();
      final today = '${now.year}-${now.month}-${now.day}';

      // Daily reset for every window counter.
      if (prefs.getString(_kDayKey) != today) {
        await prefs.setString(_kDayKey, today);
        for (final w in TipWindow.values) {
          await prefs.remove(_countKey(w));
        }
      }
      final shownInWindow = prefs.getInt(_countKey(window)) ?? 0;
      if (shownInWindow >= cap) return;

      // Global minimum gap between popups.
      final lastMs = prefs.getInt(_kLastShownKey) ?? 0;
      if (now.millisecondsSinceEpoch - lastMs < _kMinGap.inMilliseconds) {
        return;
      }

      final gender = prefs.getString('user_sex');
      final pool = tipsForHour(now.hour, gender: gender);
      if (pool.isEmpty) return;
      final tip = pool[_rotation[window]! % pool.length];
      _rotation[window] = _rotation[window]! + 1;

      await prefs.setInt(_kLastShownKey, now.millisecondsSinceEpoch);
      await prefs.setInt(_countKey(window), shownInWindow + 1);

      // Never push an overlay route from inside a frame. On the emulator a
      // slow build/layout pass can still be running when this timer fires,
      // and pushing the sheet mid-frame corrupts the navigator's element
      // tree (the dashboard then renders an ErrorWidget). Wait for the
      // current frame to finish first.
      await SchedulerBinding.instance.endOfFrame;
      if (!context.mounted) return;

      // Only show while the dashboard route is actually on top — otherwise
      // the sheet can be presented over (or fight with) another route and
      // trigger framework lifecycle assertions.
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 36),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: _TipSheet(tip: tip, window: window),
          ),
        ),
      );
    } catch (_) {}
  }
}

class _TipSheet extends StatelessWidget {
  final String tip;
  final TipWindow window;
  const _TipSheet({required this.tip, required this.window});

  @override
  Widget build(BuildContext context) {
    final isEvening = window == TipWindow.evening;
    final isMorning = window == TipWindow.morning;
    final accent = isEvening
        ? const Color(0xFF7C3AED)
        : isMorning
            ? const Color(0xFF2F855A)
            : AppColors.primary;
    final title = switch (window) {
      TipWindow.morning => 'Morning wellness',
      TipWindow.afternoon => 'Afternoon wellness',
      TipWindow.evening => 'Evening wellness',
      TipWindow.night => 'Wellness',
    };
    final icon = switch (window) {
      TipWindow.morning => Icons.wb_sunny_outlined,
      TipWindow.afternoon => Icons.wb_twilight,
      TipWindow.evening => Icons.nightlight_round,
      TipWindow.night => Icons.favorite_outline,
    };
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: accent.withOpacity(0.35)),
        boxShadow: const [
          BoxShadow(
              color: Colors.black12,
              blurRadius: 16,
              offset: Offset(0, 6)),
        ],
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(icon, color: accent, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: AppTextStyles.cardTitle.copyWith(color: accent),
            ),
          ),
        ]),
        const SizedBox(height: 14),
        Text(
          tip,
          style: AppTextStyles.bodyText.copyWith(
            fontSize: 15,
            height: 1.45,
            color: AppColors.textDark,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: accent,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            child: const Text('Got it',
                style: TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w600)),
          ),
        ),
      ]),
    );
  }
}
