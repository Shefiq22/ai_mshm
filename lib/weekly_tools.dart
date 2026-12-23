import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'disease_risk_calculator.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// Shared helpers
// ══════════════════════════════════════════════════════════════════════════════

class Ref<T> {
  T value;
  Ref(this.value);
}

/// Day-window cooldown (used by Hirsutism/weekly and Mental Wellness/Sleep
/// daily tools) — compares calendar days, not elapsed hours, so a tool
/// logged at 11:59pm still frees up right after midnight.
int? _daysLeftFromDate(String? dateStr, {int windowDays = 7}) {
  if (dateStr == null || dateStr.isEmpty) return null;
  final submitted = DateTime.tryParse(dateStr);
  if (submitted == null) return null;
  return _daysLeftFromDateTime(submitted, windowDays: windowDays);
}

/// Same as [_daysLeftFromDate] but takes an already-parsed [DateTime]
/// directly — used for the locally-persisted "last completed" timestamps
/// so the countdown can be recomputed live on every rebuild instead of
/// only once when the screen first loads.
int? _daysLeftFromDateTime(DateTime? submitted, {int windowDays = 7}) {
  if (submitted == null) return null;
  final today = DateTime.now();
  final dayKey = DateTime(today.year, today.month, today.day);
  final daySub = DateTime(submitted.year, submitted.month, submitted.day);
  final daysSince = dayKey.difference(daySub).inDays;
  if (daysSince >= windowDays) return null;
  return windowDays - daysSince;
}

/// Like [_daysLeftFromDateTime] but returns the exact Duration remaining
/// until the day-window resets (midnight, windowDays days after the day
/// the tool was completed) instead of a whole-day count. This lets the UI
/// show a real hours/minutes countdown that ticks down smoothly instead of
/// jumping straight from "1 day" to "Due" at midnight.
Duration? _timeLeftFromDateTime(DateTime? submitted, {int windowDays = 7}) {
  if (submitted == null) return null;
  final now = DateTime.now();
  final daySub = DateTime(submitted.year, submitted.month, submitted.day);
  final resetAt = daySub.add(Duration(days: windowDays));
  final remaining = resetAt.difference(now);
  if (remaining <= Duration.zero) return null;
  return remaining;
}

/// A field only counts as "logged" if the key exists AND its value is
/// non-null. Rows from /mood/history are one-per-day and get upserted as
/// the user completes each tool during the day, so every column key is
/// always present in the JSON — only the value tells us whether that
/// specific tool has actually been submitted. Using `containsKey` alone
/// (the old bug) meant logging ONE tool made all four look "Done."
bool _hasValue(Map<String, dynamic> entry, String snakeKey, String camelKey) {
  final v = entry.containsKey(snakeKey) ? entry[snakeKey] : entry[camelKey];
  return v != null;
}

/// Sub-day cadence tools (Mood Check / Focus & Memory) need real elapsed
/// time, not a calendar date — the backend's `log_date` field is day-only
/// and can't tell us "40 minutes ago" from "this morning." We track the
/// exact local submission timestamp instead. This resets on reinstall /
/// cleared storage, in which case we simply allow the check-in again
/// rather than risk a false lock.
Future<void> _persistLastCompletedAt(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
      'last_completed_at_$tool', DateTime.now().toIso8601String());
}

Future<DateTime?> _lastCompletedAt(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  final stored = prefs.getString('last_completed_at_$tool');
  if (stored == null) return null;
  return DateTime.tryParse(stored);
}

/// Merge server-side tool-log timestamps into the local cooldown prefs so
/// a check-in done on web (or another device) starts the cooldown here too.
/// Server tool names differ from local ones: 'affect' is stored locally as
/// 'mood'. Newest timestamp wins — a local write is never clobbered.
Future<void> syncToolLogsFromServer() async {
  try {
    final res = await ApiService.getMoodToolLogs();
    if (!ApiService.isSuccess(res)) return;
    final tools = (res['data'] as Map?)?['tools'];
    if (tools is! Map) return;
    const mapping = {'affect': 'mood', 'focus': 'focus'};
    final prefs = await SharedPreferences.getInstance();
    for (final e in mapping.entries) {
      final iso = tools[e.key];
      if (iso is! String) continue;
      final serverAt = DateTime.tryParse(iso);
      if (serverAt == null) continue;
      final key = 'last_completed_at_${e.value}';
      final local = DateTime.tryParse(prefs.getString(key) ?? '');
      if (local == null || serverAt.isAfter(local)) {
        await prefs.setString(key, serverAt.toIso8601String());
      }
    }
  } catch (_) {}
}

/// Persists the Mood Check's raw valence (1-9 scale) plus the exact
/// submission timestamp, so the dashboard's Today's Summary "Mood" tile
/// can read today's mood straight from the Daily Continuous Tools Mood
/// Check as its primary source.
Future<void> _persistMoodCheckToday(double valence, double arousal) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
      'mood_check_today',
      jsonEncode({
        'valence': valence,
        'arousal': arousal,
        'timestamp': DateTime.now().toIso8601String(),
      }));
}

Duration? _cooldownRemaining(DateTime? last, Duration cooldown) {
  if (last == null) return null;
  final elapsed = DateTime.now().difference(last);
  if (elapsed >= cooldown) return null;
  return cooldown - elapsed;
}

String _formatCooldown(Duration d) {
  if (d.inDays >= 1) {
    final days = d.inDays;
    final h = d.inHours % 24;
    return h > 0 ? '${days}d ${h}h' : '${days}d';
  }
  if (d.inHours >= 1) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return m > 0 ? '${h}h ${m}m' : '${h}h';
  }
  final m = d.inMinutes.clamp(1, 59);
  return '${m}m';
}

// ── day-window "done" cache (weekly + daily tools) ─────────────────────────
//
// FIX: the previous version of these helpers stored/read under the key
// 'weekly_tool_${_todayKey}_$tool', where `_todayKey` is *today's* date
// evaluated fresh every time it's read. That's fine the same day a tool is
// completed, but the moment the calendar date rolls over, `_loadDayDone`
// looks up a key for the *new* day — which was never written — so it
// always came back "not done," even though the real cooldown (7 days for
// mFG, 1 day for PHQ-4/Sleep) hadn't actually expired yet. That's what was
// flipping cards back to the orange "Due" state the very next day instead
// of staying ticked for the full window.
//
// The fix: use one stable key per tool (not date-suffixed) and store the
// completion *timestamp* as the value. Every read then computes "days
// since that timestamp" against `windowDays`, the same way the server-side
// date fields already do.
Future<void> _persistDayDone(String tool, [DateTime? at]) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
      'tool_done_$tool', (at ?? DateTime.now()).toIso8601String());
}

Future<void> _clearDayDone(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('tool_done_$tool');
}

/// Returns the raw persisted completion timestamp for [tool], or null if
/// never completed (or cleared). Exposed separately from [_loadDayDone] so
/// callers that need a live, ticking "days left" display can recompute it
/// on every rebuild from this fixed point in time, rather than only once
/// when the screen loads.
Future<DateTime?> _loadDayDoneAt(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  final stored = prefs.getString('tool_done_$tool');
  if (stored == null) return null;
  return DateTime.tryParse(stored);
}

Future<bool> _loadDayDone(String tool, {int windowDays = 7}) async {
  final at = await _loadDayDoneAt(tool);
  return _daysLeftFromDateTime(at, windowDays: windowDays) != null;
}

// ══════════════════════════════════════════════════════════════════════════════
// WeeklyToolsScreen — Hirsutism (mFG) ONLY. Everything else moved to
// DailyToolsScreen (once-a-day tools) or ContinuousToolsScreen (sub-day
// cadence tools).
// ══════════════════════════════════════════════════════════════════════════════

class WeeklyToolsScreen extends StatefulWidget {
  const WeeklyToolsScreen({super.key});
  @override
  State<WeeklyToolsScreen> createState() => _WeeklyToolsScreenState();
}

class _WeeklyToolsScreenState extends State<WeeklyToolsScreen> {
  bool _loadingMfg = true;
  // FIX: store the raw completion timestamp instead of a precomputed
  // "days left" int. A precomputed number never changes once set, so the
  // card would show the same "Available again in 6 days" forever until
  // the screen was fully reloaded. Storing the timestamp and recomputing
  // days-left inside build() (driven by the periodic _tickTimer below)
  // makes the countdown actually advance as time passes.
  DateTime? _mfgLastAt;
  int _mfgLastScore = 0;
  String _mfgLastSev = '';

  Timer? _tickTimer;

  bool get _mfgDone => _mfgTimeLeft != null;
  Duration? get _mfgTimeLeft =>
      _timeLeftFromDateTime(_mfgLastAt, windowDays: 7);

  @override
  void initState() {
    super.initState();
    _loadMfg();
    // Refreshes the on-screen countdown periodically so it visibly ticks
    // down rather than staying frozen at whatever value was true when the
    // screen first opened.
    _tickTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadMfg() async {
    setState(() => _loadingMfg = true);

    // FIX: local cache is now authoritative for "done" — it's written the
    // instant submission succeeds, so the card flips to ticked/green
    // immediately without waiting on a (possibly cold-starting) server
    // round trip, and a slow or empty server response can no longer
    // silently revoke a completion that really happened.
    final cachedAt = await _loadDayDoneAt('mfg');

    DateTime? serverAt;
    try {
      final res = await ApiService.getMfg();
      debugPrint('>>> WeeklyTools getMfg: ${jsonEncode(res)}');
      if (ApiService.isSuccess(res)) {
        final raw = res['data'];
        final Map<String, dynamic> data = raw is Map<String, dynamic>
            ? raw
            : (raw is List && raw.isNotEmpty && raw.first is Map)
                ? Map<String, dynamic>.from(raw.first as Map)
                : res;
        final dateStr = data['assessed_date'] as String? ??
            data['submitted_at'] as String? ??
            data['created_at'] as String?;
        final parsed = dateStr != null ? DateTime.tryParse(dateStr) : null;
        if (parsed != null &&
            _timeLeftFromDateTime(parsed, windowDays: 7) != null) {
          serverAt = parsed;
          _mfgLastScore = ((data['mfg_total_score'] as num?) ??
                  (data['total_score'] as num?) ??
                  (data['score'] as num?) ??
                  0)
              .toInt();
          _mfgLastSev = (data['mfg_severity'] as String?) ??
              (data['hirsutism_severity'] as String?) ??
              (data['severity'] as String?) ??
              '';
        }
      }
    } catch (e) {
      debugPrint('>>> WeeklyTools getMfg error: $e');
    }

    // Trust whichever timestamp is more recent / more complete — the local
    // cache if the server call failed or hasn't caught up yet, the server
    // value if it knows about a completion this device's cache doesn't
    // (e.g. logged in on a new device).
    final resolved = [cachedAt, serverAt].whereType<DateTime>().fold<DateTime?>(
        null, (best, dt) => best == null || dt.isAfter(best) ? dt : best);

    if (resolved != null && resolved != cachedAt) {
      await _persistDayDone('mfg', resolved);
    }

    if (mounted) {
      setState(() {
        _mfgLastAt = resolved;
        _loadingMfg = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back,
                      color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Weekly Tools',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700)),
                      Text('Your once-a-week health check-in',
                          style:
                              TextStyle(color: Colors.white70, fontSize: 13)),
                    ]),
              ]),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your Weekly Check-in',
                          style:
                              AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                      const SizedBox(height: 6),
                      Text(
                        'This one only needs doing once a week — it tracks '
                        'hair growth patterns linked to your hormonal health.',
                        style: AppTextStyles.cardSubtitle,
                      ),
                    ]),
              ),
              const SizedBox(height: 16),
              _loadingMfg
                  ? const _LoadingCard(title: 'Hirsutism Score')
                  : _mfgDone
                      ? _LockedCard(
                          icon: Icons.content_cut_outlined,
                          title: 'Hirsutism Score',
                          subtitle: 'Rate hair growth across different areas',
                          availabilityText:
                              'Available again in ${_formatCooldown(_mfgTimeLeft ?? Duration.zero)}',
                          lastScore: _mfgLastScore,
                          lastSeverity: _mfgLastSev,
                        )
                      : _AssessmentCard(
                          icon: Icons.content_cut_outlined,
                          iconBg: const Color(0xFF2AAFAA),
                          title: 'Hirsutism Score',
                          subtitle: 'Rate hair growth across different areas',
                          description:
                              'Score hair growth on 9 areas of your body. '
                              'Helps track changes linked to your hormonal health.',
                          frequency: 'Weekly',
                          lastDone: 'Not done this week',
                          isDue: true,
                          onTap: () async {
                            final saved = await Navigator.pushNamed(
                                context, AppRoutes.mfgScreen);
                            if (saved == true) {
                              // Flip to ticked immediately — don't wait on
                              // the network round trip in _loadMfg, which
                              // may be delayed by a cold-starting backend.
                              await _persistDayDone('mfg');
                              if (mounted)
                                setState(() => _mfgLastAt = DateTime.now());
                              await _loadMfg();
                            }
                          },
                        ),
              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.moodRiskResults),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// DailyToolsScreen — Mental Wellness (daily) and Sleep Quality (daily,
// preferably logged at night). Mood Check and Focus & Memory have moved to
// ContinuousToolsScreen since they run on a sub-day cadence, not once a day.
// ══════════════════════════════════════════════════════════════════════════════

class DailyToolsScreen extends StatefulWidget {
  const DailyToolsScreen({super.key});
  @override
  State<DailyToolsScreen> createState() => _DailyToolsScreenState();
}

class _DailyToolsScreenState extends State<DailyToolsScreen> {
  bool _loadingDaily = true;
  // FIX: same reasoning as WeeklyToolsScreen — store the raw completion
  // timestamp so "days left" (here, effectively "hours until midnight")
  // is recomputed live on every rebuild instead of frozen at load time.
  DateTime? _phq4LastAt;
  DateTime? _sleepLastAt;

  Timer? _tickTimer;

  bool get _phq4Done => _phq4TimeLeft != null;
  Duration? get _phq4TimeLeft =>
      _timeLeftFromDateTime(_phq4LastAt, windowDays: 1);
  bool get _sleepDone => _sleepTimeLeft != null;
  Duration? get _sleepTimeLeft =>
      _timeLeftFromDateTime(_sleepLastAt, windowDays: 1);

  @override
  void initState() {
    super.initState();
    _loadDaily();
    _tickTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  /// Mental Wellness (PHQ-4) + Sleep Quality: real once-a-day tools.
  ///
  /// FIX: this used to rely entirely on network calls (/mood/history and
  /// /checkin/summary/<date>/) with no local fallback, so a slow or
  /// cold-starting backend — or simple read-after-write lag right after
  /// submitting — would make a tool you just completed show as "Due"
  /// (orange) again until the server finally caught up. Now the locally
  /// persisted completion timestamp (written the instant submission
  /// succeeds) is folded in as well, so the card stays ticked from the
  /// moment you finish the tool, regardless of server latency.
  Future<void> _loadDaily() async {
    setState(() => _loadingDaily = true);

    final cachedPhq4At = await _loadDayDoneAt('phq4');
    final cachedSleepAt = await _loadDayDoneAt('sleep');

    DateTime? serverPhq4At;
    DateTime? serverSleepAt;

    void apply(Map<String, dynamic> entry, String dateStr) {
      final at = DateTime.tryParse(dateStr);
      if (at == null || _timeLeftFromDateTime(at, windowDays: 1) == null)
        return;
      if (_hasValue(entry, 'phq4_item1', 'phq4Item1')) {
        serverPhq4At = at;
      }
      if (_hasValue(entry, 'sleep_quality', 'sleepQuality') ||
          _hasValue(entry, 'sleep_satisfaction', 'sleepSatisfaction')) {
        serverSleepAt = at;
      }
    }

    try {
      final hist = await ApiService.getMoodHistory();
      debugPrint('>>> DailyTools moodHistory: ${jsonEncode(hist)}');
      if (ApiService.isSuccess(hist)) {
        final data = hist['data'];
        List logs = [];
        if (data is Map && data['logs'] is List) {
          logs = data['logs'] as List;
        } else if (data is List) {
          logs = data;
        } else if (data is Map) {
          logs = [data];
        }
        for (final e in logs) {
          if (e is! Map) continue;
          final entry = Map<String, dynamic>.from(e);
          final dateStr = entry['log_date'] as String? ??
              entry['logDate'] as String? ??
              entry['created_at'] as String? ??
              entry['createdAt'] as String? ??
              '';
          apply(entry, dateStr);
        }
      }
    } catch (e) {
      debugPrint('>>> DailyTools moodHistory error: $e');
    }

    if (serverPhq4At == null || serverSleepAt == null) {
      try {
        final res = await ApiService.getCheckinSummary(ApiService.todayIso);
        debugPrint('>>> DailyTools checkinSummary: ${jsonEncode(res)}');
        if (ApiService.isSuccess(res)) {
          final data = res['data'];
          if (data is Map<String, dynamic>) apply(data, ApiService.todayIso);
        }
      } catch (e) {
        debugPrint('>>> DailyTools checkinSummary error: $e');
      }
    }

    DateTime? later(DateTime? a, DateTime? b) {
      if (a == null) return b;
      if (b == null) return a;
      return a.isAfter(b) ? a : b;
    }

    final resolvedPhq4 = later(cachedPhq4At, serverPhq4At);
    final resolvedSleep = later(cachedSleepAt, serverSleepAt);

    if (resolvedPhq4 != null && resolvedPhq4 != cachedPhq4At) {
      await _persistDayDone('phq4', resolvedPhq4);
    }
    if (resolvedSleep != null && resolvedSleep != cachedSleepAt) {
      await _persistDayDone('sleep', resolvedSleep);
    }

    if (mounted) {
      setState(() {
        _phq4LastAt = resolvedPhq4;
        _sleepLastAt = resolvedSleep;
        _loadingDaily = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(children: [
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back,
                      color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Daily Tools',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700)),
                      Text('Once-a-day check-ins',
                          style:
                              TextStyle(color: Colors.white70, fontSize: 13)),
                    ]),
              ]),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your Daily Check-ins',
                          style:
                              AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                      const SizedBox(height: 6),
                      Text(
                        'Mental Wellness and Sleep Quality are once a day — '
                        'Sleep Quality is best logged at night, right before bed, '
                        'so it reflects the day you actually had.',
                        style: AppTextStyles.cardSubtitle,
                      ),
                    ]),
              ),
              const SizedBox(height: 16),

              // Mental Wellness (PHQ-4) — daily
              _loadingDaily
                  ? const _LoadingCard(title: 'Mental Wellness')
                  : _phq4Done
                      ? _LockedCard(
                          icon: Icons.psychology_outlined,
                          title: 'Mental Wellness',
                          subtitle: 'How have you been feeling emotionally?',
                          availabilityText:
                              'Available again in ${_formatCooldown(_phq4TimeLeft ?? Duration.zero)}',
                          lastScore: null,
                          lastSeverity: '',
                        )
                      : _AssessmentCard(
                          icon: Icons.psychology_outlined,
                          iconBg: const Color(0xFF2AAFAA),
                          title: 'Mental Wellness',
                          subtitle: 'How have you been feeling emotionally?',
                          description:
                              'Answer 4 quick questions about your mood and '
                              'anxiety over the past week.',
                          frequency: 'Daily',
                          lastDone: 'Not done today',
                          isDue: true,
                          onTap: () async {
                            final saved = await Navigator.pushNamed(
                                context, AppRoutes.phq4Screen);
                            if (saved == true) {
                              await _persistDayDone('phq4');
                              if (mounted)
                                setState(() => _phq4LastAt = DateTime.now());
                              await _loadDaily();
                            }
                          },
                        ),
              const SizedBox(height: 12),

              // Sleep Quality — daily, preferably logged at night
              _loadingDaily
                  ? const _LoadingCard(title: 'Sleep Quality')
                  : _sleepDone
                      ? _LockedCard(
                          icon: Icons.bedtime_outlined,
                          title: 'Sleep Quality',
                          subtitle: 'How well did you sleep last night?',
                          availabilityText:
                              'Available again in ${_formatCooldown(_sleepTimeLeft ?? Duration.zero)}',
                          lastScore: null,
                          lastSeverity: '',
                        )
                      : _AssessmentCard(
                          icon: Icons.bedtime_outlined,
                          iconBg: const Color(0xFF1A6B7A),
                          title: 'Sleep Quality',
                          subtitle: 'Preferably logged at night, before bed',
                          description:
                              'Rate how rested you feel and how many hours you '
                              'slept. For the most accurate read, log this in '
                              'the evening before you turn in, rather than '
                              'first thing in the morning.',
                          frequency: 'Daily · nightly',
                          lastDone: '',
                          isDue: true,
                          onTap: () async {
                            final saved = await Navigator.pushNamed(
                                context, AppRoutes.sleepSatisfactionScreen);
                            if (saved == true) {
                              await _persistDayDone('sleep');
                              if (mounted)
                                setState(() => _sleepLastAt = DateTime.now());
                              await _loadDaily();
                            }
                          },
                        ),

              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.moodRiskResults),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// ContinuousToolsScreen — Mood Check (every 4h) & Focus & Memory (hourly).
// Split out from Daily Tools since these run on a sub-day cadence, not once
// a day, and deserve their own home + their own "View Combined Results" link.
// ══════════════════════════════════════════════════════════════════════════════

class ContinuousToolsScreen extends StatefulWidget {
  const ContinuousToolsScreen({super.key});
  @override
  State<ContinuousToolsScreen> createState() => _ContinuousToolsScreenState();
}

class _ContinuousToolsScreenState extends State<ContinuousToolsScreen> {
  static const _moodCooldown = Duration(hours: 4);
  static const _focusCooldown = Duration(hours: 1);

  bool _loadingMood = true;
  // FIX: store the last-completed DateTime rather than a precomputed
  // Duration. A Duration snapshot never shrinks on its own — recomputing
  // "cooldown - elapsed" fresh on every rebuild (driven by _tickTimer) is
  // what actually makes "59m" count down to "58m", "57m", etc. instead of
  // staying frozen at whatever it was when the screen opened.
  DateTime? _moodLastCompleted;

  bool _loadingFocus = true;
  DateTime? _focusLastCompleted;

  Timer? _tickTimer;

  Duration? get _moodCooldownLeft =>
      _cooldownRemaining(_moodLastCompleted, _moodCooldown);
  Duration? get _focusCooldownLeft =>
      _cooldownRemaining(_focusLastCompleted, _focusCooldown);

  @override
  void initState() {
    super.initState();
    _loadAll();
    // Ticks once per second so the "Next check-in in Xh Ym" text visibly
    // counts down in real time rather than only updating when the screen
    // is reopened.
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    super.dispose();
  }

  Future<void> _loadAll() async {
    // Sync server timestamps first so the cooldown reads below see them.
    await syncToolLogsFromServer();
    await Future.wait([_loadMoodCooldown(), _loadFocusCooldown()]);
  }

  Future<void> _loadMoodCooldown() async {
    setState(() => _loadingMood = true);
    final last = await _lastCompletedAt('mood');
    if (mounted) {
      setState(() {
        _moodLastCompleted = last;
        _loadingMood = false;
      });
    }
  }

  Future<void> _loadFocusCooldown() async {
    setState(() => _loadingFocus = true);
    final last = await _lastCompletedAt('focus');
    if (mounted) {
      setState(() {
        _focusLastCompleted = last;
        _loadingFocus = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final moodCooldownLeft = _moodCooldownLeft;
    final focusCooldownLeft = _focusCooldownLeft;

    return Scaffold(
      body: Column(children: [
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back,
                      color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Continuous Tools',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700)),
                      Text('Quick pulse-checks through your day',
                          style:
                              TextStyle(color: Colors.white70, fontSize: 13)),
                    ]),
              ]),
            ),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Why these run continuously',
                          style:
                              AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                      const SizedBox(height: 6),
                      Text(
                        'Mood and focus shift within a single day, so these two '
                        'unlock repeatedly instead of once — Mood Check every 4 '
                        'hours, Focus & Memory every hour — to build an accurate, '
                        'time-of-day-aware picture rather than a single snapshot.',
                        style: AppTextStyles.cardSubtitle,
                      ),
                    ]),
              ),
              const SizedBox(height: 16),
              _loadingMood
                  ? const _LoadingCard(title: 'Mood Check')
                  : moodCooldownLeft != null
                      ? _LockedCard(
                          icon: Icons.grid_view_outlined,
                          title: 'Mood Check',
                          subtitle: 'How are you feeling right now?',
                          availabilityText:
                              'Next check-in in ${_formatCooldown(moodCooldownLeft)}',
                          lastScore: null,
                          lastSeverity: '',
                        )
                      : _AssessmentCard(
                          icon: Icons.grid_view_outlined,
                          iconBg: const Color(0xFF7B5EA7),
                          title: 'Mood Check',
                          subtitle: 'How are you feeling right now?',
                          description:
                              'A quick pulse-check on your mood and energy. '
                              'Unlocks again every 4 hours.',
                          frequency: 'Every 4 hours',
                          lastDone: '',
                          isDue: true,
                          onTap: () async {
                            final saved = await Navigator.pushNamed(
                                context, AppRoutes.affectGridScreen);
                            if (saved == true) {
                              await _persistLastCompletedAt('mood');
                              if (mounted)
                                setState(
                                    () => _moodLastCompleted = DateTime.now());
                            }
                          },
                        ),
              const SizedBox(height: 12),
              _loadingFocus
                  ? const _LoadingCard(title: 'Focus & Memory')
                  : focusCooldownLeft != null
                      ? _LockedCard(
                          icon: Icons.lightbulb_outline,
                          title: 'Focus & Memory',
                          subtitle: 'How sharp do you feel right now?',
                          availabilityText:
                              'Next check-in in ${_formatCooldown(focusCooldownLeft)}',
                          lastScore: null,
                          lastSeverity: '',
                        )
                      : _AssessmentCard(
                          icon: Icons.lightbulb_outline,
                          iconBg: const Color(0xFF3A7BD5),
                          title: 'Focus & Memory',
                          subtitle: 'How sharp do you feel right now?',
                          description:
                              'Rate your concentration and memory in the moment. '
                              'Unlocks again every hour.',
                          frequency: 'Hourly',
                          lastDone: '',
                          isDue: true,
                          onTap: () async {
                            final saved = await Navigator.pushNamed(
                                context, AppRoutes.cognitiveLoadScreen);
                            if (saved == true) {
                              await _persistLastCompletedAt('focus');
                              if (mounted)
                                setState(
                                    () => _focusLastCompleted = DateTime.now());
                            }
                          },
                        ),
              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.moodRiskResults),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

// ── Gradient CTA button for "View Combined Results" ───────────────────────────
class _ResultsButton extends StatelessWidget {
  final VoidCallback onTap;
  const _ResultsButton({required this.onTap});

  @override
  Widget build(BuildContext context) => Column(children: [
        _resultsTile(),
        const SizedBox(height: 12),
        const BackToDashboardButton(),
      ]);

  Widget _resultsTile() => GestureDetector(
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [AppColors.gradientStart, AppColors.gradientEnd],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: AppColors.gradientStart.withOpacity(0.25),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.insights_outlined,
                  color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Text(
                'View Combined Results',
                style: AppTextStyles.cardTitle.copyWith(
                  fontSize: 15,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.arrow_forward_rounded,
                  color: Colors.white70, size: 18),
            ],
          ),
        ),
      );
}

/// Returns to the dashboard from any tool screen (pops back to the existing
/// dashboard route so its completion state refreshes).
class BackToDashboardButton extends StatelessWidget {
  const BackToDashboardButton({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () {
            var found = false;
            Navigator.of(context).popUntil((r) {
              if (r.settings.name == AppRoutes.dashboard) found = true;
              return found || r.isFirst;
            });
            if (!found) {
              Navigator.of(context)
                  .pushNamedAndRemoveUntil(AppRoutes.dashboard, (_) => false);
            }
          },
          icon: const Icon(Icons.dashboard_outlined,
              size: 20, color: AppColors.primary),
          label: const Text('Back to Dashboard',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: AppColors.primary)),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 15),
            side: const BorderSide(color: AppColors.primary, width: 1.4),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// Shared card widgets
// ══════════════════════════════════════════════════════════════════════════════

/// Horizontal completion indicator shown at the bottom of every tool card.
/// Greyed out (0 of 1 done) when the tool hasn't been completed for its
/// current period; solid green (1 of 1 done) once it has. Kept as a single
/// segment since each of these tools is a simple done/not-done state per
/// cadence window, rather than a multi-step progress bar.
class _CompletionBar extends StatelessWidget {
  final bool done;
  const _CompletionBar({required this.done});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Container(
                height: 5,
                color: done ? AppColors.riskLow : AppColors.cardBorder,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            done ? '1/1 done' : '0/1 done',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: done ? AppColors.riskLow : AppColors.textMedium,
            ),
          ),
        ]),
      );
}

class _LoadingCard extends StatelessWidget {
  final String title;
  const _LoadingCard({required this.title});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Row(children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                minHeight: 4,
                backgroundColor: AppColors.cardBorder,
                valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
              ),
            ]),
          ),
        ]),
      );
}

/// Locked/"Done" state card. `availabilityText` is a preformatted string so
/// the same widget serves both day-based tools ("Available again in 3
/// days") and sub-day tools ("Next check-in in 47m"). Always shown
/// completed (green completion bar), since this card only renders once the
/// tool has actually been submitted for the current period.
class _LockedCard extends StatelessWidget {
  final IconData icon;
  final String title, subtitle, lastSeverity, availabilityText;
  final int? lastScore;

  const _LockedCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.availabilityText,
    required this.lastScore,
    required this.lastSeverity,
  });

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: AppColors.cardBorder,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: AppColors.textMedium, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                          child: Text(title,
                              style: AppTextStyles.cardTitle
                                  .copyWith(fontSize: 15))),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.riskLow.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.check_circle,
                                  size: 11, color: AppColors.riskLow),
                              SizedBox(width: 3),
                              Text('Done',
                                  style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: AppColors.riskLow)),
                            ]),
                      ),
                    ]),
                    const SizedBox(height: 2),
                    Text(subtitle, style: AppTextStyles.cardSubtitle),
                    if (lastScore != null && lastScore! > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        lastSeverity.isNotEmpty
                            ? 'Last score: $lastScore  •  $lastSeverity'
                            : 'Last score: $lastScore',
                        style: AppTextStyles.smallText.copyWith(
                            color: AppColors.textDark,
                            fontWeight: FontWeight.w700),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Row(children: [
                      Icon(Icons.lock_clock_outlined,
                          size: 12, color: AppColors.textMedium),
                      const SizedBox(width: 4),
                      Text(availabilityText,
                          style: AppTextStyles.smallText
                              .copyWith(color: AppColors.textMedium)),
                    ]),
                  ]),
            ),
          ]),
          const _CompletionBar(done: true),
        ]),
      );
}

class _AssessmentCard extends StatelessWidget {
  final IconData icon;
  final Color iconBg;
  final String title, subtitle, description, frequency, lastDone;
  final bool isDue;
  final VoidCallback onTap;

  const _AssessmentCard({
    required this.icon,
    required this.iconBg,
    required this.title,
    required this.subtitle,
    required this.description,
    required this.frequency,
    required this.lastDone,
    required this.isDue,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cardBorder),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Expanded(
                            child: Text(title,
                                style: AppTextStyles.cardTitle
                                    .copyWith(fontSize: 15))),
                        if (isDue)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.warningLight,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color:
                                      AppColors.warningAmber.withOpacity(0.4)),
                            ),
                            child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.access_time,
                                      size: 11, color: AppColors.warningAmber),
                                  SizedBox(width: 3),
                                  Text('Due',
                                      style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.warningAmber)),
                                ]),
                          ),
                      ]),
                      const SizedBox(height: 2),
                      Text(subtitle, style: AppTextStyles.cardSubtitle),
                      const SizedBox(height: 6),
                      Text(description,
                          style: AppTextStyles.cardSubtitle
                              .copyWith(color: AppColors.textMedium)),
                      const SizedBox(height: 8),
                      Row(children: [
                        Icon(Icons.access_time,
                            size: 12, color: AppColors.textMedium),
                        const SizedBox(width: 4),
                        Text(frequency,
                            style: AppTextStyles.smallText
                                .copyWith(color: AppColors.textMedium)),
                        if (lastDone.isNotEmpty) ...[
                          const SizedBox(width: 12),
                          Text(lastDone,
                              style: AppTextStyles.smallText
                                  .copyWith(color: AppColors.textMedium)),
                        ],
                      ]),
                    ]),
              ),
              Icon(Icons.chevron_right, size: 20, color: AppColors.textMedium),
            ]),
            const _CompletionBar(done: false),
          ]),
        ),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// MfgScreen — weekly Hirsutism assessment. Risk predictions now use the
// categorized (4-section) table so Cardiovascular & Neurological shows up
// here too, matching web.
// ══════════════════════════════════════════════════════════════════════════════

class _Zone {
  final String name, description, emoji, apiKey;
  const _Zone(this.name, this.description, this.emoji, this.apiKey);
}

class MfgScreen extends StatefulWidget {
  const MfgScreen({super.key});
  @override
  State<MfgScreen> createState() => _MfgScreenState();
}

class _MfgScreenState extends State<MfgScreen> {
  bool _showResults = false;
  bool _submitting = false;
  bool _submitted = false;
  bool _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;
  final Map<int, int> _scores = {};
  bool _isMale = false;
  String? _trendLabel;
  String _trendDetail = '';

  static const _zonesFemale = [
    _Zone('Upper Lip', 'Above the lip, below the nose', '👄', 'mfg_upper_lip'),
    _Zone('Chin', 'Chin and jawline area', '🫦', 'mfg_chin'),
    _Zone('Chest', 'Between and around the breasts', '🫁', 'mfg_chest'),
    _Zone('Upper Abdomen', 'Above the navel', '⬆️', 'mfg_upper_abdomen'),
    _Zone('Lower Abdomen', 'Below the navel', '🔽', 'mfg_lower_abdomen'),
    _Zone('Upper Arm', 'Shoulders to elbows', '💪', 'mfg_upper_arm'),
    _Zone('Thigh', 'Upper inner and outer thighs', '🦵', 'mfg_thigh'),
    _Zone('Upper Back', 'Upper back and shoulders', '🔙', 'mfg_upper_back'),
    _Zone('Lower Back', 'Lower back above buttocks', '🔃', 'mfg_lower_back'),
  ];
  static const _zonesMale = [
    _Zone('Upper Lip / Mustache', 'Above the lip, below the nose', '👄',
        'mfg_upper_lip'),
    _Zone('Chin / Beard', 'Chin, jawline and cheeks (full beard area)', '🫦',
        'mfg_chin'),
    _Zone(
        'Chest', 'Across the chest and around the nipples', '🫁', 'mfg_chest'),
    _Zone('Upper Abdomen', 'Above the navel', '⬆️', 'mfg_upper_abdomen'),
    _Zone('Lower Abdomen', 'Below the navel', '🔽', 'mfg_lower_abdomen'),
    _Zone('Upper Arm', 'Shoulders to elbows', '💪', 'mfg_upper_arm'),
    _Zone('Thigh', 'Upper inner and outer thighs', '🦵', 'mfg_thigh'),
    _Zone('Upper Back', 'Upper back and shoulders', '🔙', 'mfg_upper_back'),
    _Zone('Lower Back', 'Lower back and buttocks', '🔃', 'mfg_lower_back'),
  ];
  static const _addOnZones = [
    _Zone('Axillary (Armpit) Hair', 'Classic androgen-dependent site', '🧴',
        'hair_axillary'),
    _Zone('Pubic Hair', 'Classic androgen-dependent site', '🧴', 'hair_pubic'),
  ];
  static const _hamiltonStages = [
    'I — minimal',
    'II — small',
    'III — crown',
    'III-V — bridge',
    'IV-V — large',
    'VI — extensive',
    'VII — most severe',
  ];
  static const _scoreLabels = [
    'No terminal hair',
    'A few scattered hairs',
    'Mild',
    'Moderate coverage',
    'Dense, full coverage',
  ];
  final Map<String, int> _addOns = {};
  int? _hamilton;
  List<_Zone> get _zones => _isMale ? _zonesMale : _zonesFemale;

  int get _total => _scores.values.fold(0, (a, b) => a + b);
  String get _interpretation {
    if (_isMale) return _trendLabel ?? 'Building baseline';
    if (_total < 8) return 'Normal';
    if (_total < 15) return 'Mild';
    if (_total < 20) return 'Moderate';
    return 'Severe';
  }

  Color get _interpretationColor {
    if (_isMale) {
      if (_trendLabel == 'Decreasing') return const Color(0xFFE67E22);
      if (_trendLabel == 'Increasing') return const Color(0xFFE74C3C);
      if (_trendLabel == 'Stable') return const Color(0xFF27AE60);
      return AppColors.textLight;
    }
    if (_total < 8) return AppColors.riskLow;
    if (_total < 15) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _isMale = p.getString('user_sex') == 'male');
    });
  }

  Future<void> _computeMaleTrend() async {
    final prefs = await SharedPreferences.getInstance();
    List history = [];
    try {
      history = jsonDecode(prefs.getString('male_hair_pattern_history') ?? '[]')
          as List;
    } catch (_) {}
    final totals = history.map((e) => (e['total'] as num).toDouble()).toList();
    if (totals.length < 2) {
      _trendLabel = 'Building baseline';
      _trendDetail =
          'Week ${totals.length + 1} of your baseline. Changes are tracked against your own baseline.';
    } else {
      final baseList = totals.take(4).toList();
      final base = baseList.reduce((a, b) => a + b) / baseList.length;
      final change = base == 0 ? 0.0 : (_total - base) / base;
      final pct = (change * 100).round();
      if (change <= -0.2) {
        _trendLabel = 'Decreasing';
        _trendDetail =
            '$pct% vs your baseline of ${base.toStringAsFixed(1)}. A sustained drop in body or facial hair can accompany low testosterone, so consider sharing this with a clinician.';
      } else if (change >= 0.2) {
        _trendLabel = 'Increasing';
        _trendDetail = '+$pct% vs your baseline of ${base.toStringAsFixed(1)}.';
      } else {
        _trendLabel = 'Stable';
        _trendDetail =
            'Within 20% of your baseline of ${base.toStringAsFixed(1)}.';
      }
    }
    history.add({'date': ApiService.todayIso, 'total': _total});
    await prefs.setString('male_hair_pattern_history', jsonEncode(history));
  }

  void _openZoneSheet(int index) {
    int tempScore = _scores[index] ?? 0;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: EdgeInsets.fromLTRB(
              24, 20, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                    child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                            color: AppColors.cardBorder,
                            borderRadius: BorderRadius.circular(2)))),
                const SizedBox(height: 16),
                Text(_zones[index].name,
                    style: AppTextStyles.cardTitle.copyWith(fontSize: 17)),
                const SizedBox(height: 4),
                Text(_zones[index].description,
                    style: AppTextStyles.cardSubtitle),
                const SizedBox(height: 20),
                Text('Score this zone (0–4)', style: AppTextStyles.inputLabel),
                const SizedBox(height: 12),
                Row(
                    children: List.generate(
                        5,
                        (s) => Expanded(
                              child: Padding(
                                padding: EdgeInsets.only(right: s < 4 ? 8 : 0),
                                child: GestureDetector(
                                  onTap: () => setModal(() => tempScore = s),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 150),
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 12),
                                    decoration: BoxDecoration(
                                      color: tempScore == s
                                          ? AppColors.primary
                                          : AppColors.surfaceWhite,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                          color: tempScore == s
                                              ? AppColors.primary
                                              : AppColors.cardBorder),
                                    ),
                                    child: Text('$s',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 16,
                                            color: tempScore == s
                                                ? Colors.white
                                                : AppColors.textDark)),
                                  ),
                                ),
                              ),
                            ))),
                const SizedBox(height: 14),
                for (int a = 0; a <= 4; a++)
                  GestureDetector(
                    onTap: () => setModal(() => tempScore = a),
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 9),
                      decoration: BoxDecoration(
                        color: tempScore == a
                            ? AppColors.primary.withOpacity(0.10)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: tempScore == a
                                ? AppColors.primary
                                : AppColors.cardBorder.withOpacity(0.6)),
                      ),
                      child: Text('$a = ${_scoreLabels[a]}',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: tempScore == a
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: tempScore == a
                                  ? AppColors.primary
                                  : AppColors.textDark)),
                    ),
                  ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () {
                      setState(() => _scores[index] = tempScore);
                      Navigator.pop(context);
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Text('Save',
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15)),
                  ),
                ),
              ]),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final body = <String, dynamic>{
        'assessed_date': DateTime.now().toIso8601String().substring(0, 10),
      };
      for (int i = 0; i < _zones.length; i++) {
        // Guide §4.8: hair-pattern payload fields are `hair_*`, even though
        // the UI's internal zone keys are still named `mfg_*`.
        body[_zones[i].apiKey.replaceFirst('mfg_', 'hair_')] = _scores[i] ?? 0;
      }
      if (_isMale) {
        for (final z in _addOnZones) {
          body[z.apiKey] = _addOns[z.apiKey];
        }
        body['scalp_hamilton_norwood'] = _hamilton;
      }
      final ok = await ApiService.submitMfg(body);
      if (!mounted) return;

      if (ok) {
        if (_isMale) {
          await _computeMaleTrend();
          if (mounted) setState(() {});
        }
        setState(() {
          _submitted = true;
          _showResults = true;
          _loadingRisks = true;
        });

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted)
            setState(() {
              _categorizedRisks = risks;
              _loadingRisks = false;
            });
        }).catchError((_) {
          if (mounted) setState(() => _loadingRisks = false);
        });

        final hirsutismScore = _scores.values.fold<int>(0, (sum, s) => sum + s);
        final riskScore = (hirsutismScore / 48.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Hirsutism': {
            'risk_score': riskScore,
            'severity': riskScore > 0.6
                ? 'Severe'
                : riskScore > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        setState(() {
          _errorMsg = 'Could not save results.';
          _showResults = true;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _errorMsg = 'Server is starting up — please try again.';
          _showResults = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _errorMsg = 'Network error. Results shown were not saved.';
          _showResults = true;
        });
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surfaceWhite,
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context),
          ),
          titleSpacing: 0,
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_isMale ? 'Androgenic Hair Pattern' : 'Hirsutism Score',
                style: TextStyle(
                    color: AppColors.textDark,
                    fontSize: 17,
                    fontWeight: FontWeight.w700)),
            Text(
                _isMale
                    ? 'Androgenic Hair Pattern (mFG-style)'
                    : 'Modified Ferriman-Gallwey (mFG) Assessment',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showResults ? _buildResults() : _buildAssessment(),
      );

  Widget _runningTotalCard() => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('RUNNING TOTAL',
                        style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 1.0,
                            fontWeight: FontWeight.w700,
                            color: AppColors.textMedium)),
                    const SizedBox(height: 4),
                    Text.rich(TextSpan(children: [
                      TextSpan(
                          text: '$_total',
                          style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w800,
                              color: AppColors.textDark)),
                      TextSpan(
                          text: ' / 36',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textMedium)),
                    ])),
                  ]),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                  color: _interpretationColor.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(20)),
              child: Text(_interpretation,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: _interpretationColor)),
            ),
          ]),
          const SizedBox(height: 10),
          Text(
            _isMale
                ? 'Rate hair growth in each body zone from 0 (none) to 4 (dense) to track your '
                    'personal androgen-related hair pattern over time. Your baseline is built over '
                    'the first few weeks — a sustained drop can accompany low testosterone, so '
                    'share it with your clinician.'
                : 'Rate each body zone from 0 (no terminal hair) to 4 (dense/dark coverage). '
                    'A total score \u2265 8 suggests clinical hirsutism. Submittable once per week.',
            style: AppTextStyles.cardSubtitle.copyWith(height: 1.45),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFF00897B).withOpacity(0.07),
              borderRadius: BorderRadius.circular(12),
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Scoring anchors per zone',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.textDark)),
              const SizedBox(height: 6),
              for (int a = 0; a <= 4; a++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text('$a = ${_scoreLabels[a]}',
                      style:
                          TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ),
            ]),
          ),
        ]),
      );

  Widget _scoreChips(int value, ValueChanged<int> onChanged) => Row(
        children: [
          for (int v = 0; v <= 4; v++) ...[
            Expanded(
              child: GestureDetector(
                onTap: () => onChanged(v),
                child: Container(
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: value == v
                        ? const Color(0xFF00897B)
                        : AppColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: value == v
                            ? const Color(0xFF00897B)
                            : AppColors.cardBorder),
                  ),
                  child: Text('$v',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: value == v
                              ? Colors.white
                              : AppColors.textMedium)),
                ),
              ),
            ),
            if (v < 4) const SizedBox(width: 6),
          ],
        ],
      );

  List<Widget> _maleExtras() => [
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: Text('OPTIONAL ADD-ONS',
              style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 1.0,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textMedium)),
        ),
        const SizedBox(height: 8),
        for (final z in _addOnZones)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.cardBorder)),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text(z.emoji, style: const TextStyle(fontSize: 20)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(z.name,
                            style:
                                AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                        Text(z.description, style: AppTextStyles.cardSubtitle),
                      ]),
                ),
                Text('${_addOns[z.apiKey] ?? 0}',
                    style: AppTextStyles.cardTitle.copyWith(fontSize: 16)),
              ]),
              const SizedBox(height: 10),
              _scoreChips(_addOns[z.apiKey] ?? 0,
                  (v) => setState(() => _addOns[z.apiKey] = v)),
              const SizedBox(height: 6),
              Center(
                child: Text(_scoreLabels[_addOns[z.apiKey] ?? 0],
                    style:
                        TextStyle(fontSize: 12, color: AppColors.textMedium)),
              ),
            ]),
          ),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppColors.cardBorder)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Scalp — Hamilton-Norwood',
                style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
            const SizedBox(height: 2),
            Text('Male pattern hair loss stage (optional)',
                style: AppTextStyles.cardSubtitle),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (int i = 0; i < _hamiltonStages.length; i++)
                ChoiceChip(
                  label: Text(_hamiltonStages[i]),
                  selected: _hamilton == i + 1,
                  selectedColor: const Color(0xFF00897B),
                  labelStyle: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: _hamilton == i + 1
                          ? Colors.white
                          : AppColors.textDark),
                  onSelected: (sel) =>
                      setState(() => _hamilton = sel ? i + 1 : null),
                ),
            ]),
          ]),
        ),
      ];

  Widget _buildAssessment() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              _runningTotalCard(),
              const SizedBox(height: 14),
              ..._zones.asMap().entries.map((e) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: GestureDetector(
                      onTap: () => _openZoneSheet(e.key),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 14),
                        decoration: BoxDecoration(
                            color: AppColors.surfaceWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder)),
                        child: Row(children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                                color: AppColors.background,
                                borderRadius: BorderRadius.circular(10)),
                            child: Center(
                                child: Text(e.value.emoji,
                                    style: const TextStyle(fontSize: 20))),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(e.value.name,
                                    style: AppTextStyles.cardTitle
                                        .copyWith(fontSize: 14)),
                                const SizedBox(height: 2),
                                Text(e.value.description,
                                    style: AppTextStyles.cardSubtitle),
                                const SizedBox(height: 3),
                                Text(_scoreLabels[_scores[e.key] ?? 0],
                                    style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF00897B))),
                              ])),
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                                color: AppColors.background,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: AppColors.cardBorder)),
                            child: Center(
                                child: Text('${_scores[e.key] ?? 0}',
                                    style: AppTextStyles.cardTitle
                                        .copyWith(fontSize: 13))),
                          ),
                          const SizedBox(width: 6),
                          Icon(Icons.chevron_right,
                              size: 18, color: AppColors.textMedium),
                        ]),
                      ),
                    ),
                  )),
              if (_isMale) ..._maleExtras(),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: SizedBox(
            width: double.infinity,
            child: _submitting
                ? const Center(child: CircularProgressIndicator())
                : ElevatedButton(
                    onPressed: _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      disabledBackgroundColor: AppColors.progressBg,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('View Results',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600)),
                  ),
          ),
        ),
      ]);

  Widget _buildResults() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              if (_submitted)
                const _SuccessBanner(
                    message:
                        'Results saved. Next assessment available in 7 days.'),
              if (_errorMsg != null)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _WarningBanner(message: _errorMsg!)),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                    color: AppColors.surfaceWhite,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppColors.cardBorder)),
                child: Column(children: [
                  Text(_isMale ? 'Androgenic Hair Pattern' : 'mFG Score',
                      style: TextStyle(
                          fontSize: 13,
                          color: AppColors.textMedium,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text('$_total',
                      style: TextStyle(
                          fontSize: 56,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark,
                          height: 1.0)),
                  const SizedBox(height: 4),
                  Text(_isMale ? 'Total' : 'out of 36',
                      style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                        color: _interpretationColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(20)),
                    child: Text(_interpretation,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _interpretationColor)),
                  ),
                  if (_isMale && _trendDetail.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(_trendDetail,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            fontSize: 13,
                            color: AppColors.textMedium,
                            height: 1.5)),
                  ],
                  const SizedBox(height: 20),
                  ..._zones.asMap().entries.map((e) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Row(children: [
                          Expanded(
                              child: Text(e.value.name,
                                  style: AppTextStyles.cardSubtitle
                                      .copyWith(color: AppColors.textDark))),
                          SizedBox(
                            width: 120,
                            child: LinearProgressIndicator(
                              value: (_scores[e.key] ?? 0) / 4,
                              minHeight: 4,
                              backgroundColor: AppColors.cardBorder,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                  (_scores[e.key] ?? 0) == 0
                                      ? AppColors.cardBorder
                                      : AppColors.riskHigh),
                            ),
                          ),
                          const SizedBox(width: 10),
                          SizedBox(
                            width: 16,
                            child: Text('${_scores[e.key] ?? 0}',
                                style: AppTextStyles.cardTitle
                                    .copyWith(fontSize: 13),
                                textAlign: TextAlign.right),
                          ),
                        ]),
                      )),
                ]),
              ),
              const SizedBox(height: 20),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      const Icon(Icons.monitor_heart,
                          color: AppColors.primary, size: 20),
                      const SizedBox(width: 8),
                      Text('Health Conditions Risk Status',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const Spacer(),
                      if (_loadingRisks)
                        const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                    ]),
                    const SizedBox(height: 4),
                    Text('From your mood & mental health assessment',
                        style:
                            AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                    const SizedBox(height: 12),
                    if (_loadingRisks)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                            child: Text('Computing risk predictions...',
                                style: TextStyle(
                                    fontSize: 13,
                                    color: AppColors.textMedium))),
                      )
                    else if (_categorizedRisks != null)
                      CategorizedRiskTable(risks: _categorizedRisks!)
                    else
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Risk predictions require at least 3 days of mood log data. '
                          'Keep completing your daily check-ins to unlock predictions.',
                          style: AppTextStyles.cardSubtitle,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const BackToDashboardButton(),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() => _showResults = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit Scores',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Done',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
          ]),
        ),
      ]);
}

// ══════════════════════════════════════════════════════════════════════════════
// Phq4Screen — daily Mental Wellness assessment. Categorized risk table now
// used here too.
// ══════════════════════════════════════════════════════════════════════════════

class Phq4Screen extends StatefulWidget {
  const Phq4Screen({super.key});
  @override
  State<Phq4Screen> createState() => _Phq4ScreenState();
}

class _Phq4ScreenState extends State<Phq4Screen> {
  final List<int?> _answers = [null, null, null, null];
  bool _showResults = false;
  bool _showPreview = false;
  bool _submitted = false;
  bool _submitting = false;
  final bool _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  static const _gad2Questions = [
    'In the last week, how often have you felt nervous, anxious, or on edge?',
    'In the last week, how often have you been unable to stop or control worrying?',
  ];

  static const _phq2Questions = [
    'In the last week, how often have you had little interest or pleasure in doing things?',
    'In the last week, how often have you felt down, depressed, or hopeless?',
  ];

  static const _options = [
    '0  —  Not at all',
    '1  —  Several days',
    '2  —  More than half the days',
    '3  —  Nearly every day',
  ];

  int get _total => _answers.fold(0, (s, v) => s + (v ?? 0));
  int get _anxietyScore => (_answers[0] ?? 0) + (_answers[1] ?? 0);
  int get _depressionScore => (_answers[2] ?? 0) + (_answers[3] ?? 0);
  bool get _complete => _answers.every((a) => a != null);
  bool get _depressionFlag => _depressionScore >= 3;

  String get _interpretation {
    if (_total <= 2) return 'Normal';
    if (_total <= 5) return 'Mild';
    if (_total <= 8) return 'Moderate';
    return 'Severe';
  }

  Color get _interpretationColor {
    if (_total <= 2) return AppColors.riskLow;
    if (_total <= 5) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  String _subLabel(int score) {
    if (score <= 1) return 'Normal';
    if (score <= 2) return 'Mild';
    return 'Elevated';
  }

  Color _subColor(int score) {
    if (score <= 1) return AppColors.riskLow;
    if (score <= 2) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  void _togglePreview() => setState(() => _showPreview = !_showPreview);

  Future<void> _submit() async {
    if (!_complete) return;
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final result = await ApiService.logPHQ4(
        item1: _answers[0]!,
        item2: _answers[1]!,
        item3: _answers[2]!,
        item4: _answers[3]!,
        logDate: ApiService.todayIso,
      );
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted)
            setState(() {
              _categorizedRisks = risks;
            });
        }).catchError((_) {});
        final anxScore = ((_answers[0]! + _answers[1]!) / 6.0).clamp(0.0, 1.0);
        final depScore = ((_answers[2]! + _answers[3]!) / 6.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Anxiety': {
            'risk_score': anxScore,
            'severity': anxScore > 0.6
                ? 'Severe'
                : anxScore > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
          'Depression': {
            'risk_score': depScore,
            'severity': depScore > 0.6
                ? 'Severe'
                : depScore > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        setState(() {
          _errorMsg =
              (result['message'] as String?) ?? 'Could not save results.';
          _showResults = true;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _errorMsg = 'Server is starting up — please try again.';
          _showResults = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _errorMsg = 'Network error. Results shown were not saved.';
          _showResults = true;
        });
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [AppColors.gradientStart, AppColors.gradientEnd],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
                child: Row(children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back,
                        color: Colors.white, size: 22),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 4),
                  const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Mental Wellness',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700)),
                        Text('How have you been feeling this week?',
                            style:
                                TextStyle(color: Colors.white70, fontSize: 13)),
                      ]),
                ]),
              ),
            ),
          ),
          Expanded(
              child: _showResults
                  ? _buildResults()
                  : _showPreview
                      ? _buildPreview()
                      : _buildQuestions()),
        ]),
      );

  Widget _buildQuestions() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline,
                          size: 16, color: AppColors.primary),
                      SizedBox(width: 8),
                      Expanded(
                          child: Text(
                        'Over the last week, how often have you been bothered by the following problems?',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.textMedium),
                      )),
                    ]),
              ),
              const SizedBox(height: 20),
              const Text('GAD-2 — Anxiety',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF2A7FD4))),
              const SizedBox(height: 12),
              ...List.generate(
                  2,
                  (i) => Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _QuestionCard(
                          question: _gad2Questions[i],
                          options: _options,
                          selected: _answers[i],
                          onSelect: (v) => setState(() => _answers[i] = v),
                        ),
                      )),
              const SizedBox(height: 8),
              const Text('PHQ-2 — Depression',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF8B45C8))),
              const SizedBox(height: 12),
              ...List.generate(
                  2,
                  (i) => Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _QuestionCard(
                          question: _phq2Questions[i],
                          options: _options,
                          selected: _answers[i + 2],
                          onSelect: (v) => setState(() => _answers[i + 2] = v),
                        ),
                      )),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: SizedBox(
            width: double.infinity,
            child: _submitting
                ? const Center(child: CircularProgressIndicator())
                : ElevatedButton(
                    onPressed: _complete ? _togglePreview : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      disabledBackgroundColor: AppColors.progressBg,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text('Preview Results',
                        style: TextStyle(
                            color:
                                _complete ? Colors.white : AppColors.textMedium,
                            fontSize: 16,
                            fontWeight: FontWeight.w600)),
                  ),
          ),
        ),
      ]);

  Widget _buildPreview() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(children: [
                  Text('$_total',
                      style: TextStyle(
                          fontSize: 64,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark,
                          height: 1.0)),
                  const SizedBox(height: 4),
                  Text('out of 12', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: _interpretationColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(_interpretation,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _interpretationColor)),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                    child: _SubScoreCard(
                  label: 'GAD-2 Anxiety',
                  labelColor: const Color(0xFF2A7FD4),
                  score: _anxietyScore,
                  max: 6,
                  statusLabel: _subLabel(_anxietyScore),
                  statusColor: _subColor(_anxietyScore),
                )),
                const SizedBox(width: 12),
                Expanded(
                    child: _SubScoreCard(
                  label: 'PHQ-2 Depression',
                  labelColor: const Color(0xFF8B45C8),
                  score: _depressionScore,
                  max: 6,
                  statusLabel: _subLabel(_depressionScore),
                  statusColor: _subColor(_depressionScore),
                )),
              ]),
              if (_depressionFlag) ...[
                const SizedBox(height: 14),
                _depressionSupportCard(),
              ],
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() => _showPreview = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit Answers',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Text('Save & Get Risk Assessment',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 14)),
              ),
            ),
          ]),
        ),
      ]);

  Widget _buildResults() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              if (_submitted)
                const _SuccessBanner(
                    message:
                        'Results saved. Next assessment available in 7 days.'),
              if (_errorMsg != null)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _WarningBanner(message: _errorMsg!)),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(children: [
                  Text('$_total',
                      style: TextStyle(
                          fontSize: 64,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textDark,
                          height: 1.0)),
                  const SizedBox(height: 4),
                  Text('out of 12', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: _interpretationColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(_interpretation,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _interpretationColor)),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                    child: _SubScoreCard(
                  label: 'GAD-2 Anxiety',
                  labelColor: const Color(0xFF2A7FD4),
                  score: _anxietyScore,
                  max: 6,
                  statusLabel: _subLabel(_anxietyScore),
                  statusColor: _subColor(_anxietyScore),
                )),
                const SizedBox(width: 12),
                Expanded(
                    child: _SubScoreCard(
                  label: 'PHQ-2 Depression',
                  labelColor: const Color(0xFF8B45C8),
                  score: _depressionScore,
                  max: 6,
                  statusLabel: _subLabel(_depressionScore),
                  statusColor: _subColor(_depressionScore),
                )),
              ]),
              if (_depressionFlag) ...[
                const SizedBox(height: 14),
                _depressionSupportCard(),
              ],
              const SizedBox(height: 20),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      const Icon(Icons.monitor_heart,
                          color: AppColors.primary, size: 20),
                      const SizedBox(width: 8),
                      Text('Health Conditions Risk Status',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const Spacer(),
                      if (_loadingRisks)
                        const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                    ]),
                    const SizedBox(height: 4),
                    Text('From your mood & mental health assessment',
                        style:
                            AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                    const SizedBox(height: 12),
                    if (_loadingRisks)
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                            child: Text('Computing risk predictions...',
                                style: TextStyle(
                                    fontSize: 13,
                                    color: AppColors.textMedium))),
                      )
                    else if (_categorizedRisks != null)
                      CategorizedRiskTable(risks: _categorizedRisks!)
                    else
                      Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          'Risk predictions require at least 3 days of mood log data. '
                          'Keep completing your daily check-ins to unlock predictions.',
                          style: AppTextStyles.cardSubtitle,
                        ),
                      ),
                  ],
                ),
              ),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          child: Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() {
                  _showResults = false;
                  _showPreview = false;
                  for (int i = 0; i < 4; i++) {
                    _answers[i] = null;
                  }
                  _submitted = false;
                  _errorMsg = null;
                }),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit Answers',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Done',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
          ]),
        ),
      ]);

  Widget _depressionSupportCard() => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFF8B45C8).withOpacity(0.07),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0xFF8B45C8).withOpacity(0.3)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: const Color(0xFF8B45C8).withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.favorite_border,
                color: Color(0xFF8B45C8), size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Mental Health Support Recommended',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF8B45C8))),
              SizedBox(height: 4),
              Text(
                'Your depression subscale score is elevated (\u2265 3). '
                'Consider speaking with a mental health professional.',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium),
              ),
            ]),
          ),
        ]),
      );
}

// ── Question card ──────────────────────────────────────────────────────────────

class _QuestionCard extends StatelessWidget {
  final String question;
  final List<String> options;
  final int? selected;
  final ValueChanged<int> onSelect;

  const _QuestionCard(
      {required this.question,
      required this.options,
      required this.selected,
      required this.onSelect});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
              color: selected != null
                  ? AppColors.primary.withOpacity(0.3)
                  : AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(question, style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(
                child: _OptionTile(
                    label: options[0],
                    value: 0,
                    selected: selected,
                    onTap: onSelect)),
            const SizedBox(width: 8),
            Expanded(
                child: _OptionTile(
                    label: options[1],
                    value: 1,
                    selected: selected,
                    onTap: onSelect)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
                child: _OptionTile(
                    label: options[2],
                    value: 2,
                    selected: selected,
                    onTap: onSelect)),
            const SizedBox(width: 8),
            Expanded(
                child: _OptionTile(
                    label: options[3],
                    value: 3,
                    selected: selected,
                    onTap: onSelect)),
          ]),
        ]),
      );
}

class _OptionTile extends StatelessWidget {
  final String label;
  final int value;
  final int? selected;
  final ValueChanged<int> onTap;

  const _OptionTile(
      {required this.label,
      required this.value,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isSelected = selected == value;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.primary.withOpacity(0.08)
              : AppColors.background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: isSelected ? AppColors.primary : AppColors.cardBorder,
              width: isSelected ? 1.5 : 1),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 13,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                color: isSelected ? AppColors.primary : AppColors.textDark)),
      ),
    );
  }
}

class _SubScoreCard extends StatelessWidget {
  final String label, statusLabel;
  final Color labelColor, statusColor;
  final int score, max;

  const _SubScoreCard(
      {required this.label,
      required this.labelColor,
      required this.score,
      required this.max,
      required this.statusLabel,
      required this.statusColor});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(children: [
          Text(label,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w700, color: labelColor),
              textAlign: TextAlign.center),
          const SizedBox(height: 8),
          RichText(
              text: TextSpan(children: [
            TextSpan(
                text: '$score',
                style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textDark)),
            TextSpan(
                text: ' / $max',
                style: TextStyle(fontSize: 14, color: AppColors.textMedium)),
          ])),
          const SizedBox(height: 6),
          Text(statusLabel,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: statusColor)),
        ]),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// AffectGridScreen — Mood Check (Continuous Tools, every 4h). Records a
// local timestamp on success so ContinuousToolsScreen can enforce cadence.
// ══════════════════════════════════════════════════════════════════════════════

class AffectGridScreen extends StatefulWidget {
  const AffectGridScreen({super.key});
  @override
  State<AffectGridScreen> createState() => _AffectGridScreenState();
}

class _AffectGridScreenState extends State<AffectGridScreen> {
  double _valence = 5;
  double _arousal = 5;
  bool _submitting = false;
  final bool _submitted = false;
  bool _showPreview = false;
  final bool _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  String get _moodLabel {
    if (_valence >= 7 && _arousal >= 7) return 'Happy & Energized';
    if (_valence >= 7 && _arousal < 4) return 'Calm & Relaxed';
    if (_valence >= 7) return 'Positive';
    if (_valence < 4 && _arousal >= 7) return 'Anxious & Agitatated';
    if (_valence < 4 && _arousal < 4) return 'Deressed & Fatigued';
    if (_valence < 4) return 'Negative';
    return 'Neutral';
  }

  Color get _moodColor {
    if (_valence >= 7) return AppColors.riskLow;
    if (_valence < 4) return AppColors.riskHigh;
    return AppColors.warningAmber;
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final result = await ApiService.logAffect(
        valence: ((_valence / 9.0) * 2 + 1).round().clamp(1, 3),
        arousal: ((_arousal / 9.0) * 2 + 1).round().clamp(1, 3),
        logDate: ApiService.todayIso,
        moodCheckValence: _valence.round(),
      );
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        await _persistLastCompletedAt('mood');
        await _persistMoodCheckToday(_valence, _arousal);
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted)
            setState(() {
              _categorizedRisks = risks;
            });
        }).catchError((_) {});
        final moodRisk = ((10 - _valence) / 9.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Anxiety': {
            'risk_score': _arousal > 6 ? moodRisk : moodRisk * 0.6,
            'severity': moodRisk > 0.6
                ? 'Severe'
                : moodRisk > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
          'Depression': {
            'risk_score': _valence < 4 ? moodRisk : moodRisk * 0.5,
            'severity': moodRisk > 0.6
                ? 'Severe'
                : moodRisk > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        setState(() => _errorMsg = (result['message'] as String?) ??
            'Could not save mood. Please try again.');
      }
    } catch (_) {
      if (mounted)
        setState(() => _errorMsg = 'Network error. Please try again.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surfaceWhite,
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Mood Check',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            Text('How are you feeling right now?',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showPreview ? _buildPreview() : _buildForm(),
      );

  Widget _buildForm() => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_submitted) ...[
            const _SuccessBanner(message: 'Mood saved successfully.'),
            const SizedBox(height: 20),
          ],
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: _moodColor.withOpacity(0.06),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _moodColor.withOpacity(0.2)),
            ),
            child: Column(children: [
              Text(_moodLabel,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: _moodColor)),
              const SizedBox(height: 8),
              Text(
                  'Valence ${_valence.round()}  •  Arousal ${_arousal.round()}',
                  style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 28),
          Text('How positive do you feel?', style: AppTextStyles.inputLabel),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Very negative', style: AppTextStyles.smallText),
            Text('Very positive', style: AppTextStyles.smallText),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 6,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: AppColors.primary,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: AppColors.primary,
              overlayColor: AppColors.primary.withOpacity(0.12),
            ),
            child: Slider(
                value: _valence,
                min: 1,
                max: 9,
                divisions: 8,
                onChanged: (v) => setState(() => _valence = v)),
          ),
          const SizedBox(height: 20),
          Text('How energised do you feel?', style: AppTextStyles.inputLabel),
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Calm / sleepy', style: AppTextStyles.smallText),
            Text('Excited / alert', style: AppTextStyles.smallText),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 6,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: const Color(0xFF7B5EA7),
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: const Color(0xFF7B5EA7),
              overlayColor: const Color(0xFF7B5EA7).withOpacity(0.12),
            ),
            child: Slider(
                value: _arousal,
                min: 1,
                max: 9,
                divisions: 8,
                onChanged: (v) => setState(() => _arousal = v)),
          ),
          if (_errorMsg != null) ...[
            const SizedBox(height: 16),
            _ErrorBanner(message: _errorMsg!),
          ],
          const SizedBox(height: 32),
          SizedBox(
            width: double.infinity,
            child: _submitting
                ? const Center(child: CircularProgressIndicator())
                : ElevatedButton(
                    onPressed: _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Save',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600)),
                  ),
          ),
        ]),
      );

  Widget _buildPreview() => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          if (_submitted) ...[
            const _SuccessBanner(message: 'Mood saved successfully.'),
            const SizedBox(height: 20),
          ],
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: _moodColor.withOpacity(0.06),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _moodColor.withOpacity(0.2)),
            ),
            child: Column(children: [
              Text(_moodLabel,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: _moodColor)),
              const SizedBox(height: 8),
              Text(
                  'Valence ${_valence.round()}  •  Arousal ${_arousal.round()}',
                  style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Icon(Icons.monitor_heart,
                      color: AppColors.primary, size: 20),
                  const SizedBox(width: 8),
                  Text('Health Conditions Risk Status',
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textDark)),
                  const Spacer(),
                  if (_loadingRisks)
                    const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                ]),
                const SizedBox(height: 4),
                Text('From your mood assessment',
                    style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                const SizedBox(height: 12),
                if (_loadingRisks)
                  Center(
                      child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Computing predictions...',
                        style: TextStyle(
                            fontSize: 13, color: AppColors.textMedium)),
                  ))
                else if (_categorizedRisks != null)
                  CategorizedRiskTable(risks: _categorizedRisks!)
                else
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Risk predictions require at least 3 days of mood data. '
                      'Keep completing your daily check-ins.',
                      style: AppTextStyles.cardSubtitle,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() => _showPreview = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting
                    ? null
                    : (_submitted
                        ? () => Navigator.pop(context, true)
                        : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Mood',
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15)),
              ),
            ),
          ]),
        ]),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// CognitiveLoadScreen — Focus & Memory (Continuous Tools, hourly). Records a
// local timestamp on success so ContinuousToolsScreen can enforce cadence.
// ══════════════════════════════════════════════════════════════════════════════

class CognitiveLoadScreen extends StatefulWidget {
  const CognitiveLoadScreen({super.key});
  @override
  State<CognitiveLoadScreen> createState() => _CognitiveLoadScreenState();
}

class _CognitiveLoadScreenState extends State<CognitiveLoadScreen> {
  double _focusScore = 5;
  double _memoryScore = 5;
  double _mentalFatigue = 5;
  bool _submitting = false;
  final bool _submitted = false;
  bool _showPreview = false;
  final bool _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  Color _scoreColor(double v) => v <= 3
      ? AppColors.riskHigh
      : v <= 6
          ? AppColors.warningAmber
          : AppColors.riskLow;
  String _getScoreLabel(double score) => score <= 3
      ? 'Low'
      : score <= 6
          ? 'Moderate'
          : 'High';

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final focusScore = _focusScore.round();
      final memoryScore = _memoryScore.round();
      final mentalFatigue = _mentalFatigue.round();
      final logDate = ApiService.todayIso;
      debugPrint(
          '>>> logFocus payload: {focus_score: $focusScore, memory_score: $memoryScore, mental_fatigue: $mentalFatigue, log_date: $logDate}');
      final result = await ApiService.logFocus(
        focusScore: focusScore,
        memoryScore: memoryScore,
        mentalFatigue: mentalFatigue,
        logDate: logDate,
      );
      if (!mounted) return;
      debugPrint('>>> logFocus response: $result');

      if (ApiService.isSuccess(result)) {
        await _persistLastCompletedAt('focus');
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted)
            setState(() {
              _categorizedRisks = risks;
            });
        }).catchError((_) {});
        final fatigueRisk = (_mentalFatigue / 10.0).clamp(0.0, 1.0);
        final focusRisk = ((10 - _focusScore) / 10.0).clamp(0.0, 1.0);
        final combinedRisk = fatigueRisk * 0.6 + focusRisk * 0.4;
        ApiService.escalateMood({
          'ChronicStress': {
            'risk_score': combinedRisk,
            'severity': combinedRisk > 0.6
                ? 'Severe'
                : combinedRisk > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        String msg = (result['message'] as String?) ??
            'Could not save. Please try again.';
        final errors = result['errors'];
        if (errors is Map && errors.isNotEmpty) {
          final first = errors.values.first;
          msg += ' — ${first is List ? first.first : first}';
        } else if (errors is List && errors.isNotEmpty) {
          final first = errors.first;
          if (first is Map) {
            msg += ' — ${first['message'] ?? first['field']}';
          }
        }
        setState(() => _errorMsg = msg);
      }
    } catch (_) {
      if (mounted)
        setState(() => _errorMsg = 'Network error. Please try again.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surfaceWhite,
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Focus & Memory',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            Text('How sharp do you feel right now?',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showPreview
            ? _buildPreview()
            : Column(children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(children: [
                      if (_submitted) ...[
                        const _SuccessBanner(message: 'Saved successfully.'),
                        const SizedBox(height: 20),
                      ],
                      _buildSlider(
                          'Focus Score',
                          'How well were you able to concentrate?',
                          _focusScore,
                          'Very scattered',
                          'Laser-focused',
                          _scoreColor(_focusScore),
                          (v) => setState(() => _focusScore = v)),
                      const SizedBox(height: 24),
                      _buildSlider(
                          'Memory Score',
                          'How well were you able to remember things?',
                          _memoryScore,
                          'Very forgetful',
                          'Sharp recall',
                          _scoreColor(_memoryScore),
                          (v) => setState(() => _memoryScore = v)),
                      const SizedBox(height: 24),
                      _buildSlider(
                          'Mental Fatigue',
                          'How mentally drained do you feel?',
                          _mentalFatigue,
                          'Completely drained',
                          'Mentally fresh',
                          _scoreColor(_mentalFatigue),
                          (v) => setState(() => _mentalFatigue = v)),
                      if (_errorMsg != null) ...[
                        const SizedBox(height: 16),
                        _ErrorBanner(message: _errorMsg!),
                      ],
                    ]),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: SizedBox(
                    width: double.infinity,
                    child: _submitting
                        ? const Center(child: CircularProgressIndicator())
                        : ElevatedButton(
                            onPressed: _submit,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14)),
                            ),
                            child: const Text('Save',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600)),
                          ),
                  ),
                ),
              ]),
      );

  Widget _buildSlider(String label, String desc, double value, String minLabel,
          String maxLabel, Color color, ValueChanged<double> onChanged) =>
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(label,
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(desc, style: AppTextStyles.cardSubtitle),
                ])),
            RichText(
                text: TextSpan(children: [
              TextSpan(
                  text: '${value.round()}',
                  style: TextStyle(
                      fontSize: 24, fontWeight: FontWeight.w800, color: color)),
              TextSpan(
                  text: '/10',
                  style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
            ])),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: color,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color,
              overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(
                value: value,
                min: 1,
                max: 10,
                divisions: 9,
                onChanged: onChanged),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(minLabel, style: AppTextStyles.smallText),
            Text(maxLabel, style: AppTextStyles.smallText),
          ]),
        ]),
      );

  Widget _buildPreview() => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          if (_submitted) ...[
            const _SuccessBanner(message: 'Focus & Memory assessment saved.'),
            const SizedBox(height: 20),
          ],
          Row(children: [
            Expanded(
                child: _SubScoreCard(
              label: 'Focus Score',
              labelColor: AppColors.primary,
              score: _focusScore.round(),
              max: 10,
              statusLabel: _getScoreLabel(_focusScore),
              statusColor: _scoreColor(_focusScore),
            )),
            const SizedBox(width: 12),
            Expanded(
                child: _SubScoreCard(
              label: 'Memory Score',
              labelColor: AppColors.primary,
              score: _memoryScore.round(),
              max: 10,
              statusLabel: _getScoreLabel(_memoryScore),
              statusColor: _scoreColor(_memoryScore),
            )),
          ]),
          const SizedBox(height: 12),
          _SubScoreCard(
            label: 'Mental Fatigue',
            labelColor: const Color(0xFFE91E63),
            score: _mentalFatigue.round(),
            max: 10,
            statusLabel: _getScoreLabel(_mentalFatigue),
            statusColor: _scoreColor(_mentalFatigue),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.monitor_heart,
                    color: AppColors.primary, size: 20),
                const SizedBox(width: 8),
                Text('Health Conditions Risk Status',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
                const Spacer(),
                if (_loadingRisks)
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
              const SizedBox(height: 4),
              Text('From your cognitive assessment',
                  style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
              const SizedBox(height: 12),
              if (_loadingRisks)
                Center(
                    child: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Computing predictions...',
                      style:
                          TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ))
              else if (_categorizedRisks != null)
                CategorizedRiskTable(risks: _categorizedRisks!)
              else
                Text('Risk predictions require at least 3 days of mood data.',
                    style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 24),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() => _showPreview = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit Answers',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting
                    ? null
                    : (_submitted
                        ? () => Navigator.pop(context, true)
                        : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Assessment',
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15)),
              ),
            ),
          ]),
        ]),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// SleepSatisfactionScreen — Daily Tools, preferably logged at night.
// ══════════════════════════════════════════════════════════════════════════════

class SleepSatisfactionScreen extends StatefulWidget {
  const SleepSatisfactionScreen({super.key});
  @override
  State<SleepSatisfactionScreen> createState() =>
      _SleepSatisfactionScreenState();
}

class _SleepSatisfactionScreenState extends State<SleepSatisfactionScreen> {
  double _sleepQuality = 5;
  double _hoursSlept = 7;
  bool _submitting = false;
  final bool _submitted = false;
  bool _showPreview = false;
  final bool _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  Color get _qualityColor => _sleepQuality <= 3
      ? AppColors.riskHigh
      : _sleepQuality <= 6
          ? AppColors.warningAmber
          : AppColors.riskLow;
  String get _qualityLabel => _sleepQuality <= 3
      ? 'Poor'
      : _sleepQuality <= 6
          ? 'Fair'
          : _sleepQuality <= 8
              ? 'Good'
              : 'Excellent';

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _errorMsg = null;
    });
    try {
      final sleepSatisfaction =
          ((_sleepQuality / 10.0) * 4 + 1).round().clamp(1, 5);
      final hoursSlept = _hoursSlept;
      final logDate = ApiService.todayIso;
      debugPrint(
          '>>> logSleep payload: {sleep_satisfaction: $sleepSatisfaction, hours_slept: $hoursSlept, log_date: $logDate}');
      final result = await ApiService.logSleep(
        sleepSatisfaction: sleepSatisfaction,
        hoursSlept: hoursSlept,
        logDate: logDate,
      );
      if (!mounted) return;
      debugPrint('>>> logSleep response: $result');

      if (ApiService.isSuccess(result)) {
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted)
            setState(() {
              _categorizedRisks = risks;
            });
        }).catchError((_) {});
        final sleepRisk = ((10 - _sleepQuality) / 10.0).clamp(0.0, 1.0);
        final hoursRisk = _hoursSlept < 6 ? (6 - _hoursSlept) / 6.0 : 0.0;
        final combinedRisk =
            (sleepRisk * 0.6 + hoursRisk * 0.4).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Depression': {
            'risk_score': combinedRisk,
            'severity': combinedRisk > 0.6
                ? 'Severe'
                : combinedRisk > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
          'ChronicStress': {
            'risk_score': combinedRisk * 0.8,
            'severity': (combinedRisk * 0.8) > 0.6
                ? 'Severe'
                : (combinedRisk * 0.8) > 0.4
                    ? 'Moderate'
                    : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        String msg = (result['message'] as String?) ??
            'Could not save. Please try again.';
        final errors = result['errors'];
        if (errors is Map && errors.isNotEmpty) {
          final first = errors.values.first;
          msg += ' — ${first is List ? first.first : first}';
        } else if (errors is List && errors.isNotEmpty) {
          final first = errors.first;
          if (first is Map) {
            msg += ' — ${first['message'] ?? first['field']}';
          }
        }
        setState(() => _errorMsg = msg);
      }
    } catch (_) {
      if (mounted)
        setState(() => _errorMsg = 'Network error. Please try again.');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: AppColors.surfaceWhite,
          elevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Sleep Quality',
                style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            Text('Preferably logged at night, before bed',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showPreview
            ? _buildPreview()
            : Column(children: [
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(children: [
                      if (_submitted) ...[
                        const _SuccessBanner(message: 'Sleep data saved.'),
                        const SizedBox(height: 20),
                      ],
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: _qualityColor.withOpacity(0.06),
                          borderRadius: BorderRadius.circular(16),
                          border:
                              Border.all(color: _qualityColor.withOpacity(0.2)),
                        ),
                        child: Column(children: [
                          Text(_qualityLabel,
                              style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  color: _qualityColor)),
                          const SizedBox(height: 6),
                          Text(
                              '${_hoursSlept.toStringAsFixed(1)} hours  •  '
                              'Quality ${_sleepQuality.round()}/10',
                              style: AppTextStyles.cardSubtitle),
                        ]),
                      ),
                      const SizedBox(height: 24),
                      _buildSlider(
                          'Sleep Quality',
                          'How restful was your sleep last night?',
                          _sleepQuality,
                          'Very poor',
                          'Excellent',
                          _qualityColor,
                          (v) => setState(() => _sleepQuality = v)),
                      const SizedBox(height: 16),
                      _buildSlider(
                          'Hours Slept',
                          'How many hours did you sleep?',
                          _hoursSlept,
                          '0h',
                          '12h',
                          AppColors.primary,
                          (v) => setState(() => _hoursSlept = v),
                          min: 0,
                          max: 12,
                          divisions: 24,
                          valueDisplay: _hoursSlept.toStringAsFixed(1),
                          valueSuffix: 'h'),
                      if (_errorMsg != null) ...[
                        const SizedBox(height: 16),
                        _ErrorBanner(message: _errorMsg!),
                      ],
                    ]),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: SizedBox(
                    width: double.infinity,
                    child: _submitting
                        ? const Center(child: CircularProgressIndicator())
                        : ElevatedButton(
                            onPressed: _submit,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14)),
                            ),
                            child: const Text('Save',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600)),
                          ),
                  ),
                ),
              ]),
      );

  Widget _buildSlider(
    String label,
    String desc,
    double value,
    String minLabel,
    String maxLabel,
    Color color,
    ValueChanged<double> onChanged, {
    double min = 1,
    double max = 10,
    int divisions = 9,
    String? valueDisplay,
    String valueSuffix = '/10',
  }) =>
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(label,
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(desc, style: AppTextStyles.cardSubtitle),
                ])),
            RichText(
                text: TextSpan(children: [
              TextSpan(
                  text: valueDisplay ?? '${value.round()}',
                  style: TextStyle(
                      fontSize: 24, fontWeight: FontWeight.w800, color: color)),
              TextSpan(
                  text: valueSuffix,
                  style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
            ])),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: color,
              inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color,
              overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(minLabel, style: AppTextStyles.smallText),
            Text(maxLabel, style: AppTextStyles.smallText),
          ]),
        ]),
      );

  Widget _buildPreview() => SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(children: [
          if (_submitted) ...[
            const _SuccessBanner(message: 'Sleep data saved.'),
            const SizedBox(height: 20),
          ],
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: _qualityColor.withOpacity(0.06),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _qualityColor.withOpacity(0.2)),
            ),
            child: Column(children: [
              Text(_qualityLabel,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: _qualityColor)),
              const SizedBox(height: 6),
              Text(
                  '${_hoursSlept.toStringAsFixed(1)} hours  •  Quality ${_sleepQuality.round()}/10',
                  style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.cardBorder),
            ),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.monitor_heart,
                    color: AppColors.primary, size: 20),
                const SizedBox(width: 8),
                Text('Health Conditions Risk Status',
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
                const Spacer(),
                if (_loadingRisks)
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
              const SizedBox(height: 4),
              Text('From your sleep assessment',
                  style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
              const SizedBox(height: 12),
              if (_loadingRisks)
                Center(
                    child: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Computing predictions...',
                      style:
                          TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ))
              else if (_categorizedRisks != null)
                CategorizedRiskTable(risks: _categorizedRisks!)
              else
                Text('Risk predictions require at least 3 days of mood data.',
                    style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 24),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => setState(() => _showPreview = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('Edit',
                    style: TextStyle(
                        color: AppColors.textDark,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting
                    ? null
                    : (_submitted
                        ? () => Navigator.pop(context, true)
                        : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Sleep Data',
                        style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15)),
              ),
            ),
          ]),
        ]),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// Shared banner widgets
// ══════════════════════════════════════════════════════════════════════════════

class _SuccessBanner extends StatelessWidget {
  final String message;
  const _SuccessBanner({required this.message});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.riskLow.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.riskLow.withOpacity(0.3)),
        ),
        child: Row(children: [
          const Icon(Icons.check_circle_outline,
              size: 16, color: AppColors.riskLow),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.riskLow))),
        ]),
      );
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  const _ErrorBanner({required this.message});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.riskHigh.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.riskHigh))),
        ]),
      );
}

class _WarningBanner extends StatelessWidget {
  final String message;
  const _WarningBanner({required this.message});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.warningAmber.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.warningAmber.withOpacity(0.3)),
        ),
        child: Row(children: [
          const Icon(Icons.warning_amber_outlined,
              size: 16, color: AppColors.warningAmber),
          const SizedBox(width: 8),
          Expanded(
              child: Text(message,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppColors.warningAmber))),
        ]),
      );
}
