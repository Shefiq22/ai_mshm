import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_service.dart';

class ReminderService {
  ReminderService._();
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  static Timer? _timer;

  static const _morningId = 1001;
  static const _eveningId = 1002;
  static const _channelId = 'tools_reminder_channel';
  static const _channelName = 'Check-in & Tools Reminders';

  static const AndroidNotificationChannel _channel = AndroidNotificationChannel(
    _channelId,
    _channelName,
    description: 'Alerts you when a check-in or tool is still pending.',
    importance: Importance.max,
    playSound: true,
    sound: RawResourceAndroidNotificationSound('alarm_sound'),
    enableVibration: true,
  );

  static const NotificationDetails _details = NotificationDetails(
    android: AndroidNotificationDetails(
      _channelId, _channelName,
      channelDescription: 'Alerts you when a check-in or tool is still pending.',
      importance: Importance.max,
      priority: Priority.high,
      sound: RawResourceAndroidNotificationSound('alarm_sound'),
      playSound: true,
      enableVibration: true,
      fullScreenIntent: true,
    ),
    iOS: DarwinNotificationDetails(
      sound: 'alarm_sound.caf',
      presentSound: true,
    ),
  );

  static Future<void> init() async {
    try {
      await _init();
    } catch (e) {
      debugPrint('>>> ReminderService.init error: $e');
    }
  }

  static Future<void> _init() async {
    tz.initializeTimeZones();

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );
    await _plugin.initialize(
      const InitializationSettings(android: androidInit, iOS: iosInit),
      onDidReceiveNotificationResponse: (_) {},
    );

    final androidImpl = _plugin.resolvePlatformSpecificImplementation
        <AndroidFlutterLocalNotificationsPlugin>();
    await androidImpl?.createNotificationChannel(_channel);

    // Notifications are only for signed-in users. When signed out (or after
    // the 3-day session expires) make sure any previously scheduled reminders
    // are cancelled and never prompt for permission. ensureSessionValid also
    // clears expired tokens so reminders can't outlive the session.
    if (!await ApiService.ensureSessionValid()) {
      _timer?.cancel();
      _timer = null;
      await cancelAll();
      return;
    }

    await androidImpl?.requestNotificationsPermission();
    await androidImpl?.requestExactAlarmsPermission();
    await Permission.notification.request();

    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 15), (_) => _checkPending());

    await _checkPending();
  }

  // ── Schedule 8 AM + 8 PM daily repeating notifications ─────────────────────
  static Future<void> _scheduleDailyReminders(List<String> missing) async {
    final now = tz.TZDateTime.now(tz.local);

    final morning = tz.TZDateTime(tz.local, now.year, now.month, now.day, 8, 0);
    final evening = tz.TZDateTime(tz.local, now.year, now.month, now.day, 20, 0);

    final morningSchedule = morning.isBefore(now)
        ? morning.add(const Duration(days: 1))
        : morning;
    final eveningSchedule = evening.isBefore(now)
        ? evening.add(const Duration(days: 1))
        : evening;

    final body = missing.join(' · ');

    await _plugin.zonedSchedule(
      _morningId,
      'Morning Check-In',
      'Time to complete your morning check-in.',
      morningSchedule,
      _details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
      // One-shot (no matchDateTimeComponents): repeating notifications would
      // keep firing after logout / session expiry even if the app never runs
      // again to cancel them. The 15-minute in-app check re-schedules the
      // next reminder while the user is signed in.
    );

    await _plugin.zonedSchedule(
      _eveningId,
      'Evening Check-In',
      "Time to complete your evening check-in.",
      eveningSchedule,
      _details,
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  }

  // ── Cancel the scheduled daily notifications ───────────────────────────────
  static Future<void> _cancelDailyReminders() async {
    await _plugin.cancel(_morningId);
    await _plugin.cancel(_eveningId);
  }

  // ── Check pending — runs every 15 min while app is open ────────────────────
  // If tools are pending → schedule 8 AM/8 PM + show immediate alert
  // If all done → cancel 8 AM/8 PM (no notification fires)
  static Future<void> _checkPending() async {
    try {
      if (!await ApiService.ensureSessionValid()) {
        await cancelAll();
        return;
      }

      final missing = <String>[];

      final today = await ApiService.getTodayStatus();
      final data = (today['data'] as Map<String, dynamic>?) ?? {};
      if ((data['morning_status'] ?? 'pending') == 'pending') missing.add('Morning check-in');
      if ((data['evening_status'] ?? 'pending') == 'pending') missing.add('Evening check-in');

      final mfg = await ApiService.getMfg();
      if (ApiService.isSuccess(mfg)) {
        final d = (mfg['data'] as Map<String, dynamic>?) ?? {};
        final dateStr = d['assessed_date'] ?? d['submitted_at'] ?? d['created_at'];
        final dt = dateStr is String ? DateTime.tryParse(dateStr) : null;
        if (dt == null || DateTime.now().difference(dt).inDays >= 7) {
          missing.add('Weekly Hirsutism score');
        }
      }

      final prefs = await SharedPreferences.getInstance();
      bool doneToday(String? s) {
        if (s == null) return false;
        final d = DateTime.tryParse(s);
        final now = DateTime.now();
        return d != null && d.year == now.year && d.month == now.month && d.day == now.day;
      }
      if (!doneToday(prefs.getString('last_completed_at_mood')) &&
          !doneToday(prefs.getString('last_completed_at_focus'))) {
        missing.add('Mood / Focus check-in');
      }

      if (missing.isNotEmpty) {
        await _scheduleDailyReminders(missing);
        await showNow(
          title: 'Pending health check-ins',
          body: missing.join(' · '),
        );
      } else {
        await _cancelDailyReminders();
      }
    } catch (_) {}
  }

  // ── Immediate notification (foreground dynamic alerts) ─────────────────────
  static Future<void> showNow({required String title, required String body}) {
    return _plugin.show(
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
      title, body, _details,
    );
  }

  static void stop() {
    _timer?.cancel();
    _timer = null;
  }

  static Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}
