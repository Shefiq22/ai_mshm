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

String get _todayKey => DateTime.now().toIso8601String().substring(0, 10);

/// Day-window cooldown (used by Hirsutism/weekly and Mental Wellness/Sleep
/// daily tools) — compares calendar days, not elapsed hours, so a tool
/// logged at 11:59pm still frees up right after midnight.
int? _daysLeftFromDate(String? dateStr, {int windowDays = 7}) {
  if (dateStr == null || dateStr.isEmpty) return null;
  final submitted = DateTime.tryParse(dateStr);
  if (submitted == null) return null;
  final today    = DateTime.now();
  final dayKey   = DateTime(today.year, today.month, today.day);
  final daySub   = DateTime(submitted.year, submitted.month, submitted.day);
  final daysSince = dayKey.difference(daySub).inDays;
  if (daysSince >= windowDays) return null;
  return windowDays - daysSince;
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
  await prefs.setString('last_completed_at_$tool', DateTime.now().toIso8601String());
}

Future<DateTime?> _lastCompletedAt(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  final stored = prefs.getString('last_completed_at_$tool');
  if (stored == null) return null;
  return DateTime.tryParse(stored);
}

Duration? _cooldownRemaining(DateTime? last, Duration cooldown) {
  if (last == null) return null;
  final elapsed = DateTime.now().difference(last);
  if (elapsed >= cooldown) return null;
  return cooldown - elapsed;
}

String _formatCooldown(Duration d) {
  if (d.inHours >= 1) {
    final h = d.inHours;
    final m = d.inMinutes % 60;
    return m > 0 ? '${h}h ${m}m' : '${h}h';
  }
  final m = d.inMinutes.clamp(1, 59);
  return '${m}m';
}

Future<void> _persistDayDone(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString('weekly_tool_${_todayKey}_$tool', DateTime.now().toIso8601String());
}

Future<void> _clearDayDone(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.remove('weekly_tool_${_todayKey}_$tool');
}

Future<bool> _loadDayDone(String tool) async {
  final prefs = await SharedPreferences.getInstance();
  final stored = prefs.getString('weekly_tool_${_todayKey}_$tool');
  if (stored == null) return false;
  final dt = DateTime.tryParse(stored);
  if (dt == null) return false;
  return DateTime.now().difference(dt).inDays < 7;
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
  bool   _loadingMfg   = true;
  bool   _mfgDone      = false;
  int    _mfgDaysLeft  = 0;
  int    _mfgLastScore = 0;
  String _mfgLastSev   = '';

  @override
  void initState() {
    super.initState();
    _loadMfg();
  }

  Future<void> _loadMfg() async {
    setState(() => _loadingMfg = true);

    // Fast local paint only — corrected by the server call below.
    final cached = await _loadDayDone('mfg');
    if (mounted) setState(() => _mfgDone = cached);

    bool serverDone = false;
    int  daysLeft   = 0;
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
        final dateStr = data['assessed_date'] as String?
            ?? data['submitted_at']            as String?
            ?? data['created_at']              as String?;
        final left = _daysLeftFromDate(dateStr); // weekly = default 7-day window
        if (left != null) {
          serverDone = true;
          daysLeft   = left;
          _mfgLastScore = ((data['mfg_total_score'] as num?)
              ?? (data['total_score'] as num?)
              ?? (data['score'] as num?)
              ?? 0).toInt();
          _mfgLastSev = (data['mfg_severity'] as String?)
              ?? (data['severity'] as String?) ?? '';
        }
      }
    } catch (e) {
      debugPrint('>>> WeeklyTools getMfg error: $e');
    }

    // Server wins — overwrite local cache to match reality.
    serverDone ? await _persistDayDone('mfg') : await _clearDayDone('mfg');

    if (mounted) {
      setState(() {
        _mfgDone     = serverDone;
        _mfgDaysLeft = daysLeft;
        _loadingMfg  = false;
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
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Weekly Tools',
                      style: TextStyle(color: Colors.white, fontSize: 20,
                          fontWeight: FontWeight.w700)),
                  Text('Your once-a-week health check-in',
                      style: TextStyle(color: Colors.white70, fontSize: 13)),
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
                child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('Your Weekly Check-in',
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                  const SizedBox(height: 6),
                  const Text(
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
                              'Available again in $_mfgDaysLeft day${_mfgDaysLeft == 1 ? '' : 's'}',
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
                            final saved = await Navigator.pushNamed(context, AppRoutes.mfgScreen);
                            if (saved == true) {
                              await _persistDayDone('mfg');
                              await _loadMfg();
                            }
                          },
                        ),

              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () => Navigator.pushNamed(context, AppRoutes.moodRiskResults),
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
  bool _phq4Done     = false;
  int  _phq4DaysLeft = 0;
  bool _sleepDone     = false;
  int  _sleepDaysLeft = 0;

  @override
  void initState() {
    super.initState();
    _loadDaily();
  }

  /// Mental Wellness (PHQ-4) + Sleep Quality: real once-a-day tools,
  /// reconciled against the server via /mood/history and
  /// /checkin/summary/<date>/, using the value-not-just-key check above.
  Future<void> _loadDaily() async {
    setState(() => _loadingDaily = true);

    bool phq4 = false, sleep = false;
    int  phq4Days = 0, sleepDays = 0;

    void apply(Map<String, dynamic> entry, String dateStr) {
      final daysLeft = _daysLeftFromDate(dateStr, windowDays: 1);
      if (daysLeft == null) return;
      if (_hasValue(entry, 'phq4_item1', 'phq4Item1')) {
        phq4 = true; phq4Days = daysLeft;
      }
      if (_hasValue(entry, 'sleep_quality', 'sleepQuality') ||
          _hasValue(entry, 'sleep_satisfaction', 'sleepSatisfaction')) {
        sleep = true; sleepDays = daysLeft;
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
          final dateStr = entry['log_date'] as String?
              ?? entry['logDate'] as String?
              ?? entry['created_at'] as String?
              ?? entry['createdAt'] as String? ?? '';
          apply(entry, dateStr);
        }
      }
    } catch (e) {
      debugPrint('>>> DailyTools moodHistory error: $e');
    }

    if (!phq4 || !sleep) {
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

    if (mounted) {
      setState(() {
        _phq4Done = phq4; _phq4DaysLeft = phq4Days;
        _sleepDone = sleep; _sleepDaysLeft = sleepDays;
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
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Daily Tools',
                      style: TextStyle(color: Colors.white, fontSize: 20,
                          fontWeight: FontWeight.w700)),
                  Text('Once-a-day check-ins',
                      style: TextStyle(color: Colors.white70, fontSize: 13)),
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
                child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text('Your Daily Check-ins',
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                  const SizedBox(height: 6),
                  const Text(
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
                              'Available again in $_phq4DaysLeft day${_phq4DaysLeft == 1 ? '' : 's'}',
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
                            final saved = await Navigator.pushNamed(context, AppRoutes.phq4Screen);
                            if (saved == true) {
                              await _persistDayDone('phq4');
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
                              'Available again in $_sleepDaysLeft day${_sleepDaysLeft == 1 ? '' : 's'}',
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
                            final saved = await Navigator.pushNamed(context, AppRoutes.sleepSatisfactionScreen);
                            if (saved == true) {
                              await _persistDayDone('sleep');
                              await _loadDaily();
                            }
                          },
                        ),

              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () => Navigator.pushNamed(context, AppRoutes.moodRiskResults),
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
  static const _moodCooldown  = Duration(hours: 4);
  static const _focusCooldown = Duration(hours: 1);

  bool      _loadingMood = true;
  Duration? _moodCooldownLeft;

  bool      _loadingFocus = true;
  Duration? _focusCooldownLeft;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() => Future.wait([_loadMoodCooldown(), _loadFocusCooldown()]);

  Future<void> _loadMoodCooldown() async {
    setState(() => _loadingMood = true);
    final last = await _lastCompletedAt('mood');
    if (mounted) {
      setState(() {
        _moodCooldownLeft = _cooldownRemaining(last, _moodCooldown);
        _loadingMood = false;
      });
    }
  }

  Future<void> _loadFocusCooldown() async {
    setState(() => _loadingFocus = true);
    final last = await _lastCompletedAt('focus');
    if (mounted) {
      setState(() {
        _focusCooldownLeft = _cooldownRemaining(last, _focusCooldown);
        _loadingFocus = false;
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
              begin: Alignment.topLeft, end: Alignment.bottomRight,
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(width: 4),
                const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Continuous Tools',
                      style: TextStyle(color: Colors.white, fontSize: 20,
                          fontWeight: FontWeight.w700)),
                  Text('Quick pulse-checks through your day',
                      style: TextStyle(color: Colors.white70, fontSize: 13)),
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
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Why these run continuously',
                      style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
                  const SizedBox(height: 6),
                  const Text(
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
                  : _moodCooldownLeft != null
                      ? _LockedCard(
                          icon: Icons.grid_view_outlined,
                          title: 'Mood Check',
                          subtitle: 'How are you feeling right now?',
                          availabilityText:
                              'Next check-in in ${_formatCooldown(_moodCooldownLeft!)}',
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
                            final saved = await Navigator.pushNamed(context, AppRoutes.affectGridScreen);
                            if (saved == true) {
                              await _persistLastCompletedAt('mood');
                              await _loadMoodCooldown();
                            }
                          },
                        ),
              const SizedBox(height: 12),

              _loadingFocus
                  ? const _LoadingCard(title: 'Focus & Memory')
                  : _focusCooldownLeft != null
                      ? _LockedCard(
                          icon: Icons.lightbulb_outline,
                          title: 'Focus & Memory',
                          subtitle: 'How sharp do you feel right now?',
                          availabilityText:
                              'Next check-in in ${_formatCooldown(_focusCooldownLeft!)}',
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
                            final saved = await Navigator.pushNamed(context, AppRoutes.cognitiveLoadScreen);
                            if (saved == true) {
                              await _persistLastCompletedAt('focus');
                              await _loadFocusCooldown();
                            }
                          },
                        ),

              const SizedBox(height: 20),
              _ResultsButton(
                onTap: () => Navigator.pushNamed(context, AppRoutes.moodRiskResults),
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
  Widget build(BuildContext context) => GestureDetector(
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
              const Icon(Icons.insights_outlined, color: Colors.white, size: 20),
              const SizedBox(width: 10),
              Text(
                'View Combined Results',
                style: AppTextStyles.cardTitle.copyWith(
                  fontSize: 15,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.arrow_forward_rounded, color: Colors.white70, size: 18),
            ],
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
                color: done
                    ? AppColors.riskLow
                    : AppColors.cardBorder,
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
            width: 48, height: 48,
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
              const SizedBox(height: 8),
              const LinearProgressIndicator(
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
  final String   title, subtitle, lastSeverity, availabilityText;
  final int?     lastScore;

  const _LockedCard({
    required this.icon, required this.title, required this.subtitle,
    required this.availabilityText, required this.lastScore, required this.lastSeverity,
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
              width: 48, height: 48,
              decoration: BoxDecoration(
                color: AppColors.cardBorder,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: AppColors.textMedium, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(title, style: AppTextStyles.cardTitle.copyWith(fontSize: 15))),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.riskLow.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.check_circle, size: 11, color: AppColors.riskLow),
                      SizedBox(width: 3),
                      Text('Done', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800,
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
                        color: AppColors.textDark, fontWeight: FontWeight.w700),
                  ),
                ],
                const SizedBox(height: 6),
                Row(children: [
                  const Icon(Icons.lock_clock_outlined, size: 12, color: AppColors.textMedium),
                  const SizedBox(width: 4),
                  Text(availabilityText,
                      style: AppTextStyles.smallText.copyWith(color: AppColors.textMedium)),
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
  final Color    iconBg;
  final String   title, subtitle, description, frequency, lastDone;
  final bool     isDue;
  final VoidCallback onTap;

  const _AssessmentCard({
    required this.icon, required this.iconBg, required this.title,
    required this.subtitle, required this.description, required this.frequency,
    required this.lastDone, required this.isDue, required this.onTap,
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
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 48, height: 48,
                decoration: BoxDecoration(
                  color: iconBg, borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: Colors.white, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(title, style: AppTextStyles.cardTitle.copyWith(fontSize: 15))),
                    if (isDue)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.warningLight,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: AppColors.warningAmber.withOpacity(0.4)),
                        ),
                        child: const Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.access_time, size: 11, color: AppColors.warningAmber),
                          SizedBox(width: 3),
                          Text('Due', style: TextStyle(fontSize: 11,
                              fontWeight: FontWeight.w800, color: AppColors.warningAmber)),
                        ]),
                      ),
                  ]),
                  const SizedBox(height: 2),
                  Text(subtitle, style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 6),
                  Text(description, style: AppTextStyles.cardSubtitle.copyWith(color: AppColors.textMedium)),
                  const SizedBox(height: 8),
                  Row(children: [
                    const Icon(Icons.access_time, size: 12, color: AppColors.textMedium),
                    const SizedBox(width: 4),
                    Text(frequency, style: AppTextStyles.smallText.copyWith(color: AppColors.textMedium)),
                    if (lastDone.isNotEmpty) ...[
                      const SizedBox(width: 12),
                      Text(lastDone, style: AppTextStyles.smallText.copyWith(color: AppColors.textMedium)),
                    ],
                  ]),
                ]),
              ),
              const Icon(Icons.chevron_right, size: 20, color: AppColors.textMedium),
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
  bool    _showResults  = false;
  bool    _submitting   = false;
  bool    _submitted    = false;
  bool    _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;
  final Map<int, int> _scores = {};

  static const _zones = [
    _Zone('Upper Lip',     'Above the lip, below the nose',      '👄', 'mfg_upper_lip'),
    _Zone('Chin',          'Chin and jawline area',               '👄', 'mfg_chin'),
    _Zone('Chest',         'Between and around the breasts',      '🫁', 'mfg_chest'),
    _Zone('Upper Back',    'Upper back and shoulders',            '🔙', 'mfg_upper_back'),
    _Zone('Lower Back',    'Lower back above buttocks',           '⬇️', 'mfg_lower_back'),
    _Zone('Upper Abdomen', 'Above the navel',                     '⬆️', 'mfg_upper_abdomen'),
    _Zone('Lower Abdomen', 'Below the navel',                     '⬇️', 'mfg_lower_abdomen'),
    _Zone('Upper Arm',     'Shoulders to elbows',                 '💪', 'mfg_upper_arm'),
    _Zone('Thigh',         'Upper inner and outer thighs',        '🦵', 'mfg_thigh'),
  ];

  int    get _total => _scores.values.fold(0, (a, b) => a + b);
  String get _interpretation {
    if (_total < 8)  return 'Normal';
    if (_total < 15) return 'Mild';
    if (_total < 20) return 'Moderate';
    return 'Severe';
  }
  Color get _interpretationColor {
    if (_total < 8)  return AppColors.riskLow;
    if (_total < 15) return AppColors.warningAmber;
    return AppColors.riskHigh;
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
          padding: EdgeInsets.fromLTRB(24, 20, 24, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Center(child: Container(width: 40, height: 4,
                decoration: BoxDecoration(color: AppColors.cardBorder, borderRadius: BorderRadius.circular(2)))),
            const SizedBox(height: 16),
            Text(_zones[index].name, style: AppTextStyles.cardTitle.copyWith(fontSize: 17)),
            const SizedBox(height: 4),
            Text(_zones[index].description, style: AppTextStyles.cardSubtitle),
            const SizedBox(height: 20),
            const Text('Score (0 = no hair, 4 = dense coverage)', style: AppTextStyles.inputLabel),
            const SizedBox(height: 12),
            Row(children: List.generate(5, (s) => Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: s < 4 ? 8 : 0),
                child: GestureDetector(
                  onTap: () => setModal(() => tempScore = s),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: tempScore == s ? AppColors.primary : AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tempScore == s ? AppColors.primary : AppColors.cardBorder),
                    ),
                    child: Text('$s', textAlign: TextAlign.center,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16,
                            color: tempScore == s ? Colors.white : AppColors.textDark)),
                  ),
                ),
              ),
            ))),
            const SizedBox(height: 20),
            SizedBox(width: double.infinity,
              child: ElevatedButton(
                onPressed: () {
                  setState(() => _scores[index] = tempScore);
                  Navigator.pop(context);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Save', style: TextStyle(color: Colors.white,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    setState(() { _submitting = true; _errorMsg = null; });
    try {
      final body = <String, dynamic>{
        'assessed_date': DateTime.now().toIso8601String().substring(0, 10),
      };
      for (int i = 0; i < _zones.length; i++) {
        body[_zones[i].apiKey] = _scores[i] ?? 0;
      }
      final ok = await ApiService.submitMfg(body);
      if (!mounted) return;

      if (ok) {
        setState(() { _submitted = true; _showResults = true; _loadingRisks = true; });

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted) setState(() { _categorizedRisks = risks; _loadingRisks = false; });
        }).catchError((_) {
          if (mounted) setState(() => _loadingRisks = false);
        });

        final hirsutismScore = _scores.values.fold<int>(0, (sum, s) => sum + s);
        final riskScore = (hirsutismScore / 48.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Hirsutism': {
            'risk_score': riskScore,
            'severity': riskScore > 0.6 ? 'Severe' : riskScore > 0.4 ? 'Moderate' : 'Mild',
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
            icon: const Icon(Icons.arrow_back, size: 20, color: AppColors.textDark),
            onPressed: () => Navigator.pop(context),
          ),
          titleSpacing: 0,
          title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Hirsutism Score',
                style: TextStyle(color: AppColors.textDark, fontSize: 17,
                    fontWeight: FontWeight.w700)),
            Text('Modified Ferriman-Gallwey (mFG) Assessment',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showResults ? _buildResults() : _buildAssessment(),
      );

  Widget _buildAssessment() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: AppColors.primary.withOpacity(0.07),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.primary.withOpacity(0.15))),
                child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.info_outline, size: 16, color: AppColors.primary),
                  SizedBox(width: 8),
                  Expanded(child: Text(
                    'Rate each body zone from 0 (no terminal hair) to 4 '
                    '(dense/dark coverage). A total score \u2265 8 suggests clinical hirsutism. '
                    'Submittable once per week.',
                    style: AppTextStyles.cardSubtitle)),
                ]),
              ),
              const SizedBox(height: 12),
              ..._zones.asMap().entries.map((e) => Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: GestureDetector(
                      onTap: () => _openZoneSheet(e.key),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                        decoration: BoxDecoration(
                            color: AppColors.surfaceWhite,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.cardBorder)),
                        child: Row(children: [
                          Container(
                            width: 40, height: 40,
                            decoration: BoxDecoration(
                                color: AppColors.background,
                                borderRadius: BorderRadius.circular(10)),
                            child: Center(
                                child: Text(e.value.emoji,
                                    style: const TextStyle(fontSize: 20))),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(e.value.name,
                                    style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
                                const SizedBox(height: 2),
                                Text(e.value.description,
                                    style: AppTextStyles.cardSubtitle),
                              ])),
                          Container(
                            width: 32, height: 32,
                            decoration: BoxDecoration(
                                color: AppColors.background,
                                shape: BoxShape.circle,
                                border: Border.all(color: AppColors.cardBorder)),
                            child: Center(
                                child: Text('${_scores[e.key] ?? 0}',
                                    style: AppTextStyles.cardTitle.copyWith(fontSize: 13))),
                          ),
                          const SizedBox(width: 6),
                          const Icon(Icons.chevron_right,
                              size: 18, color: AppColors.textMedium),
                        ]),
                      ),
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
                    onPressed: _scores.values.any((s) => s > 0) ? _submit : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      disabledBackgroundColor: AppColors.progressBg,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text('Submit & View Results',
                        style: TextStyle(
                            color: _scores.values.any((s) => s > 0)
                                ? Colors.white : AppColors.textMedium,
                            fontSize: 16, fontWeight: FontWeight.w600)),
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
                const _SuccessBanner(message: 'Results saved. Next assessment available in 7 days.'),
              if (_errorMsg != null)
                Padding(padding: const EdgeInsets.only(top: 12),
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
                  Text('$_total',
                      style: const TextStyle(fontSize: 56, fontWeight: FontWeight.w800,
                          color: AppColors.textDark, height: 1.0)),
                  const SizedBox(height: 4),
                  const Text('out of 36', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                        color: _interpretationColor.withOpacity(0.1),
                        borderRadius: BorderRadius.circular(20)),
                    child: Text(_interpretation,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
                            color: _interpretationColor)),
                  ),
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
                                style: AppTextStyles.cardTitle.copyWith(fontSize: 13),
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
                      const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                      const SizedBox(width: 8),
                      const Text('Disease Risk Predictions',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const Spacer(),
                      if (_loadingRisks)
                        const SizedBox(width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                    ]),
                    const SizedBox(height: 4),
                    Text('From your mood & mental health assessment',
                        style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                    const SizedBox(height: 12),
                    if (_loadingRisks)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: Text('Computing risk predictions...',
                            style: TextStyle(fontSize: 13, color: AppColors.textMedium))),
                      )
                    else if (_categorizedRisks != null)
                      CategorizedRiskTable(risks: _categorizedRisks!)
                    else
                      const Padding(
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
                onPressed: () => setState(() => _showResults = false),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit Scores', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Done', style: TextStyle(color: Colors.white,
                    fontWeight: FontWeight.w600, fontSize: 15)),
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
  bool _showResults  = false;
  bool _showPreview  = false;
  bool _submitted    = false;
  bool _submitting   = false;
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

  int    get _total           => _answers.fold(0, (s, v) => s + (v ?? 0));
  int    get _anxietyScore    => (_answers[0] ?? 0) + (_answers[1] ?? 0);
  int    get _depressionScore => (_answers[2] ?? 0) + (_answers[3] ?? 0);
  bool   get _complete        => _answers.every((a) => a != null);
  bool   get _depressionFlag  => _depressionScore >= 3;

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
    setState(() { _submitting = true; _errorMsg = null; });
    try {
      final result = await ApiService.logPHQ4(
        item1: _answers[0]!, item2: _answers[1]!,
        item3: _answers[2]!, item4: _answers[3]!,
        logDate: ApiService.todayIso,
      );
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted) setState(() { _categorizedRisks = risks; });
        }).catchError((_) {});
        final anxScore = ((_answers[0]! + _answers[1]!) / 6.0).clamp(0.0, 1.0);
        final depScore = ((_answers[2]! + _answers[3]!) / 6.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Anxiety': {
            'risk_score': anxScore,
            'severity': anxScore > 0.6 ? 'Severe' : anxScore > 0.4 ? 'Moderate' : 'Mild',
          },
          'Depression': {
            'risk_score': depScore,
            'severity': depScore > 0.6 ? 'Severe' : depScore > 0.4 ? 'Moderate' : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        setState(() {
          _errorMsg = (result['message'] as String?) ?? 'Could not save results.';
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
                begin: Alignment.topLeft, end: Alignment.bottomRight,
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 16, 20),
                child: Row(children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 4),
                  const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('Mental Wellness', style: TextStyle(color: Colors.white, fontSize: 20,
                        fontWeight: FontWeight.w700)),
                    Text('How have you been feeling this week?',
                        style: TextStyle(color: Colors.white70, fontSize: 13)),
                  ]),
                ]),
              ),
            ),
          ),
          Expanded(child: _showResults
              ? _buildResults()
              : _showPreview ? _buildPreview() : _buildQuestions()),
        ]),
      );

  Widget _buildQuestions() => Column(children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.cardBorder),
                ),
                child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.info_outline, size: 16, color: AppColors.primary),
                  SizedBox(width: 8),
                  Expanded(child: Text(
                    'Over the last week, how often have you been bothered by the following problems?',
                    style: TextStyle(fontSize: 13, color: AppColors.textMedium),
                  )),
                ]),
              ),
              const SizedBox(height: 20),
              const Text('GAD-2 — Anxiety', style: TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w700, color: Color(0xFF2A7FD4))),
              const SizedBox(height: 12),
              ...List.generate(2, (i) => Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: _QuestionCard(
                      question: _gad2Questions[i], options: _options,
                      selected: _answers[i],
                      onSelect: (v) => setState(() => _answers[i] = v),
                    ),
                  )),
              const SizedBox(height: 8),
              const Text('PHQ-2 — Depression', style: TextStyle(fontSize: 14,
                  fontWeight: FontWeight.w700, color: Color(0xFF8B45C8))),
              const SizedBox(height: 12),
              ...List.generate(2, (i) => Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: _QuestionCard(
                      question: _phq2Questions[i], options: _options,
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
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: Text('Preview Results',
                        style: TextStyle(
                            color: _complete ? Colors.white : AppColors.textMedium,
                            fontSize: 16, fontWeight: FontWeight.w600)),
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
                  Text('$_total', style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w800,
                      color: AppColors.textDark, height: 1.0)),
                  const SizedBox(height: 4),
                  const Text('out of 12', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: _interpretationColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(_interpretation, style: TextStyle(fontSize: 14,
                        fontWeight: FontWeight.w700, color: _interpretationColor)),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(child: _SubScoreCard(
                  label: 'GAD-2 Anxiety', labelColor: const Color(0xFF2A7FD4),
                  score: _anxietyScore, max: 6,
                  statusLabel: _subLabel(_anxietyScore), statusColor: _subColor(_anxietyScore),
                )),
                const SizedBox(width: 12),
                Expanded(child: _SubScoreCard(
                  label: 'PHQ-2 Depression', labelColor: const Color(0xFF8B45C8),
                  score: _depressionScore, max: 6,
                  statusLabel: _subLabel(_depressionScore), statusColor: _subColor(_depressionScore),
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
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit Answers', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting ? null : _submit,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Save & Get Risk Assessment',
                        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14)),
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
                const _SuccessBanner(message: 'Results saved. Next assessment available in 7 days.'),
              if (_errorMsg != null)
                Padding(padding: const EdgeInsets.only(top: 12),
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
                  Text('$_total', style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w800,
                      color: AppColors.textDark, height: 1.0)),
                  const SizedBox(height: 4),
                  const Text('out of 12', style: AppTextStyles.cardSubtitle),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: _interpretationColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(_interpretation, style: TextStyle(fontSize: 14,
                        fontWeight: FontWeight.w700, color: _interpretationColor)),
                  ),
                ]),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Expanded(child: _SubScoreCard(
                  label: 'GAD-2 Anxiety', labelColor: const Color(0xFF2A7FD4),
                  score: _anxietyScore, max: 6,
                  statusLabel: _subLabel(_anxietyScore), statusColor: _subColor(_anxietyScore),
                )),
                const SizedBox(width: 12),
                Expanded(child: _SubScoreCard(
                  label: 'PHQ-2 Depression', labelColor: const Color(0xFF8B45C8),
                  score: _depressionScore, max: 6,
                  statusLabel: _subLabel(_depressionScore), statusColor: _subColor(_depressionScore),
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
                      const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                      const SizedBox(width: 8),
                      const Text('Disease Risk Predictions',
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                      const Spacer(),
                      if (_loadingRisks)
                        const SizedBox(width: 16, height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2)),
                    ]),
                    const SizedBox(height: 4),
                    Text('From your mood & mental health assessment',
                        style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                    const SizedBox(height: 12),
                    if (_loadingRisks)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: Text('Computing risk predictions...',
                            style: TextStyle(fontSize: 13, color: AppColors.textMedium))),
                      )
                    else if (_categorizedRisks != null)
                      CategorizedRiskTable(risks: _categorizedRisks!)
                    else
                      const Padding(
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
                  _showResults = false; _showPreview = false;
                  for (int i = 0; i < 4; i++) {
                    _answers[i] = null;
                  }
                  _submitted = false; _errorMsg = null;
                }),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit Answers', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: () => Navigator.pop(context),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Done', style: TextStyle(color: Colors.white,
                    fontWeight: FontWeight.w600, fontSize: 15)),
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
            width: 36, height: 36,
            decoration: BoxDecoration(
              color: const Color(0xFF8B45C8).withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.favorite_border, color: Color(0xFF8B45C8), size: 18),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Mental Health Support Recommended',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700,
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

  const _QuestionCard({required this.question, required this.options,
      required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected != null
              ? AppColors.primary.withOpacity(0.3) : AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(question, style: AppTextStyles.cardTitle.copyWith(fontSize: 14)),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: _OptionTile(label: options[0], value: 0, selected: selected, onTap: onSelect)),
            const SizedBox(width: 8),
            Expanded(child: _OptionTile(label: options[1], value: 1, selected: selected, onTap: onSelect)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: _OptionTile(label: options[2], value: 2, selected: selected, onTap: onSelect)),
            const SizedBox(width: 8),
            Expanded(child: _OptionTile(label: options[3], value: 3, selected: selected, onTap: onSelect)),
          ]),
        ]),
      );
}

class _OptionTile extends StatelessWidget {
  final String label;
  final int value;
  final int? selected;
  final ValueChanged<int> onTap;

  const _OptionTile({required this.label, required this.value,
      required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final isSelected = selected == value;
    return GestureDetector(
      onTap: () => onTap(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary.withOpacity(0.08) : AppColors.background,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: isSelected ? AppColors.primary : AppColors.cardBorder,
              width: isSelected ? 1.5 : 1),
        ),
        child: Text(label, style: TextStyle(fontSize: 13,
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

  const _SubScoreCard({required this.label, required this.labelColor,
      required this.score, required this.max,
      required this.statusLabel, required this.statusColor});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(children: [
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
              color: labelColor), textAlign: TextAlign.center),
          const SizedBox(height: 8),
          RichText(text: TextSpan(children: [
            TextSpan(text: '$score', style: const TextStyle(fontSize: 32,
                fontWeight: FontWeight.w800, color: AppColors.textDark)),
            TextSpan(text: ' / $max',
                style: const TextStyle(fontSize: 14, color: AppColors.textMedium)),
          ])),
          const SizedBox(height: 6),
          Text(statusLabel, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600,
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
  double  _valence     = 5;
  double  _arousal     = 5;
  bool    _submitting  = false;
  final bool    _submitted   = false;
  bool    _showPreview = false;
  final bool    _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  String get _moodLabel {
    if (_valence >= 7 && _arousal >= 7) return 'Happy & Energized';
    if (_valence >= 7 && _arousal < 4)  return 'Calm & Relaxed';
    if (_valence >= 7)                  return 'Positive';
    if (_valence < 4 && _arousal >= 7)  return 'Anxious & Agitatated';
    if (_valence < 4 && _arousal < 4)   return 'Deressed & Fatigued';
    if (_valence < 4)                   return 'Negative';
    return 'Neutral';
  }

  Color get _moodColor {
    if (_valence >= 7) return AppColors.riskLow;
    if (_valence < 4)  return AppColors.riskHigh;
    return AppColors.warningAmber;
  }

  Future<void> _submit() async {
    setState(() { _submitting = true; _errorMsg = null; });
    try {
      final result = await ApiService.logAffect(
        valence: ((_valence / 9.0) * 2 + 1).round().clamp(1, 3),
        arousal: ((_arousal / 9.0) * 2 + 1).round().clamp(1, 3),
        logDate: ApiService.todayIso,
      );
      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        await _persistLastCompletedAt('mood');
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted) setState(() { _categorizedRisks = risks; });
        }).catchError((_) {});
        final moodRisk = ((10 - _valence) / 9.0).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Anxiety': {
            'risk_score': _arousal > 6 ? moodRisk : moodRisk * 0.6,
            'severity': moodRisk > 0.6 ? 'Severe' : moodRisk > 0.4 ? 'Moderate' : 'Mild',
          },
          'Depression': {
            'risk_score': _valence < 4 ? moodRisk : moodRisk * 0.5,
            'severity': moodRisk > 0.6 ? 'Severe' : moodRisk > 0.4 ? 'Moderate' : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        setState(() => _errorMsg =
            (result['message'] as String?) ?? 'Could not save mood. Please try again.');
      }
    } catch (_) {
      if (mounted) setState(() => _errorMsg = 'Network error. Please try again.');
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
            icon: const Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Mood Check', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700,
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
              Text(_moodLabel, style: TextStyle(fontSize: 22,
                  fontWeight: FontWeight.w800, color: _moodColor)),
              const SizedBox(height: 8),
              Text('Valence ${_valence.round()}  •  Arousal ${_arousal.round()}',
                  style: AppTextStyles.cardSubtitle),
            ]),
          ),
          const SizedBox(height: 28),
          const Text('How positive do you feel?', style: AppTextStyles.inputLabel),
          const SizedBox(height: 4),
          const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Very negative', style: AppTextStyles.smallText),
            Text('Very positive',  style: AppTextStyles.smallText),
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
            child: Slider(value: _valence, min: 1, max: 9, divisions: 8,
                onChanged: (v) => setState(() => _valence = v)),
          ),
          const SizedBox(height: 20),
          const Text('How energised do you feel?', style: AppTextStyles.inputLabel),
          const SizedBox(height: 4),
          const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('Calm / sleepy',   style: AppTextStyles.smallText),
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
            child: Slider(value: _arousal, min: 1, max: 9, divisions: 8,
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
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: const Text('Save',
                        style: TextStyle(color: Colors.white, fontSize: 16,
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
              Text(_moodLabel, style: TextStyle(fontSize: 22,
                  fontWeight: FontWeight.w800, color: _moodColor)),
              const SizedBox(height: 8),
              Text('Valence ${_valence.round()}  •  Arousal ${_arousal.round()}',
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
                  const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                  const SizedBox(width: 8),
                  const Text('Disease Risk Predictions',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                          color: AppColors.textDark)),
                  const Spacer(),
                  if (_loadingRisks)
                    const SizedBox(width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                ]),
                const SizedBox(height: 4),
                Text('From your mood assessment',
                    style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
                const SizedBox(height: 12),
                if (_loadingRisks)
                  const Center(child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Computing predictions...',
                        style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
                  ))
                else if (_categorizedRisks != null)
                  CategorizedRiskTable(risks: _categorizedRisks!)
                else
                  const Padding(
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
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting ? null : (_submitted ? () => Navigator.pop(context, true) : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Mood',
                        style: const TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w600, fontSize: 15)),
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
  double  _focusScore    = 5;
  double  _memoryScore   = 5;
  double  _mentalFatigue = 5;
  bool    _submitting    = false;
  final bool    _submitted     = false;
  bool    _showPreview   = false;
  final bool    _loadingRisks  = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  Color  _scoreColor(double v) => v <= 3 ? AppColors.riskHigh : v <= 6 ? AppColors.warningAmber : AppColors.riskLow;
  String _getScoreLabel(double score) => score <= 3 ? 'Low' : score <= 6 ? 'Moderate' : 'High';

  Future<void> _submit() async {
    setState(() { _submitting = true; _errorMsg = null; });
    try {
      final focusScore    = _focusScore.round();
      final memoryScore   = _memoryScore.round();
      final mentalFatigue = _mentalFatigue.round();
      final logDate       = ApiService.todayIso;
      debugPrint('>>> logFocus payload: {focus_score: $focusScore, memory_score: $memoryScore, mental_fatigue: $mentalFatigue, log_date: $logDate, cognitive_load_score: ${((20 - focusScore - memoryScore) / 4.0).round().clamp(1, 5)}}');
      final result = await ApiService.logFocus(
        focusScore:    focusScore,
        memoryScore:   memoryScore,
        mentalFatigue: mentalFatigue,
        logDate: logDate,
      );
      if (!mounted) return;
      debugPrint('>>> logFocus response: $result');

      if (ApiService.isSuccess(result)) {
        await _persistLastCompletedAt('focus');
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted) setState(() { _categorizedRisks = risks; });
        }).catchError((_) {});
        final fatigueRisk  = (_mentalFatigue / 10.0).clamp(0.0, 1.0);
        final focusRisk    = ((10 - _focusScore) / 10.0).clamp(0.0, 1.0);
        final combinedRisk = fatigueRisk * 0.6 + focusRisk * 0.4;
        ApiService.escalateMood({
          'ChronicStress': {
            'risk_score': combinedRisk,
            'severity': combinedRisk > 0.6 ? 'Severe'
                : combinedRisk > 0.4 ? 'Moderate' : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        String msg = (result['message'] as String?) ?? 'Could not save. Please try again.';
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
      if (mounted) setState(() => _errorMsg = 'Network error. Please try again.');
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
            icon: const Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Focus & Memory', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
            Text('How sharp do you feel right now?',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showPreview ? _buildPreview() : Column(children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                if (_submitted) ...[
                  const _SuccessBanner(message: 'Saved successfully.'),
                  const SizedBox(height: 20),
                ],
                _buildSlider('Focus Score', 'How well were you able to concentrate?',
                    _focusScore, 'Very scattered', 'Laser-focused',
                    _scoreColor(_focusScore), (v) => setState(() => _focusScore = v)),
                const SizedBox(height: 24),
                _buildSlider('Memory Score', 'How well were you able to remember things?',
                    _memoryScore, 'Very forgetful', 'Sharp recall',
                    _scoreColor(_memoryScore), (v) => setState(() => _memoryScore = v)),
                const SizedBox(height: 24),
                _buildSlider('Mental Fatigue', 'How mentally drained do you feel?',
                    _mentalFatigue, 'Completely drained', 'Mentally fresh',
                    _scoreColor(_mentalFatigue), (v) => setState(() => _mentalFatigue = v)),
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
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Save',
                          style: TextStyle(color: Colors.white, fontSize: 16,
                              fontWeight: FontWeight.w600)),
                    ),
            ),
          ),
        ]),
      );

  Widget _buildSlider(String label, String desc, double value,
      String minLabel, String maxLabel, Color color, ValueChanged<double> onChanged) =>
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.cardBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
              const SizedBox(height: 2),
              Text(desc, style: AppTextStyles.cardSubtitle),
            ])),
            RichText(text: TextSpan(children: [
              TextSpan(text: '${value.round()}', style: TextStyle(fontSize: 24,
                  fontWeight: FontWeight.w800, color: color)),
              const TextSpan(text: '/10',
                  style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
            ])),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: color, inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color, overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(value: value, min: 1, max: 10, divisions: 9, onChanged: onChanged),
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
            Expanded(child: _SubScoreCard(
              label: 'Focus Score', labelColor: AppColors.primary,
              score: _focusScore.round(), max: 10,
              statusLabel: _getScoreLabel(_focusScore), statusColor: _scoreColor(_focusScore),
            )),
            const SizedBox(width: 12),
            Expanded(child: _SubScoreCard(
              label: 'Memory Score', labelColor: AppColors.primary,
              score: _memoryScore.round(), max: 10,
              statusLabel: _getScoreLabel(_memoryScore), statusColor: _scoreColor(_memoryScore),
            )),
          ]),
          const SizedBox(height: 12),
          _SubScoreCard(
            label: 'Mental Fatigue', labelColor: const Color(0xFFE91E63),
            score: _mentalFatigue.round(), max: 10,
            statusLabel: _getScoreLabel(_mentalFatigue), statusColor: _scoreColor(_mentalFatigue),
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
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                const SizedBox(width: 8),
                const Text('Disease Risk Predictions',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
                const Spacer(),
                if (_loadingRisks)
                  const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
              const SizedBox(height: 4),
              Text('From your cognitive assessment',
                  style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
              const SizedBox(height: 12),
              if (_loadingRisks)
                const Center(child: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Computing predictions...',
                      style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ))
              else if (_categorizedRisks != null)
                CategorizedRiskTable(risks: _categorizedRisks!)
              else
                const Text('Risk predictions require at least 3 days of mood data.',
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
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit Answers', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting ? null : (_submitted ? () => Navigator.pop(context, true) : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Assessment',
                        style: const TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w600, fontSize: 15)),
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
  State<SleepSatisfactionScreen> createState() => _SleepSatisfactionScreenState();
}

class _SleepSatisfactionScreenState extends State<SleepSatisfactionScreen> {
  double  _sleepQuality = 5;
  double  _hoursSlept   = 7;
  bool    _submitting   = false;
  final bool    _submitted    = false;
  bool    _showPreview  = false;
  final bool    _loadingRisks = false;
  String? _errorMsg;
  CategorizedMoodRisks? _categorizedRisks;

  Color  get _qualityColor => _sleepQuality <= 3 ? AppColors.riskHigh
      : _sleepQuality <= 6 ? AppColors.warningAmber : AppColors.riskLow;
  String get _qualityLabel => _sleepQuality <= 3 ? 'Poor'
      : _sleepQuality <= 6 ? 'Fair' : _sleepQuality <= 8 ? 'Good' : 'Excellent';

  Future<void> _submit() async {
    setState(() { _submitting = true; _errorMsg = null; });
    try {
      final sleepQuality = ((_sleepQuality / 10.0) * 4 + 1).round().clamp(1, 5);
      final hoursSlept = _hoursSlept;
      final logDate = ApiService.todayIso;
      debugPrint('>>> logSleep payload: {sleep_quality: $sleepQuality, hours_slept: $hoursSlept, log_date: $logDate}');
      final result = await ApiService.logSleep(
        sleepQuality: sleepQuality,
        hoursSlept:   hoursSlept,
        logDate: logDate,
      );
      if (!mounted) return;
      debugPrint('>>> logSleep response: $result');

      if (ApiService.isSuccess(result)) {
        if (mounted) Navigator.pop(context, true);

        DiseaseRiskCalculator.fetchCategorizedMoodPredictions().then((risks) {
          if (mounted) setState(() { _categorizedRisks = risks; });
        }).catchError((_) {});
        final sleepRisk    = ((10 - _sleepQuality) / 10.0).clamp(0.0, 1.0);
        final hoursRisk    = _hoursSlept < 6 ? (6 - _hoursSlept) / 6.0 : 0.0;
        final combinedRisk = (sleepRisk * 0.6 + hoursRisk * 0.4).clamp(0.0, 1.0);
        ApiService.escalateMood({
          'Depression': {
            'risk_score': combinedRisk,
            'severity': combinedRisk > 0.6 ? 'Severe'
                : combinedRisk > 0.4 ? 'Moderate' : 'Mild',
          },
          'ChronicStress': {
            'risk_score': combinedRisk * 0.8,
            'severity': (combinedRisk * 0.8) > 0.6 ? 'Severe'
                : (combinedRisk * 0.8) > 0.4 ? 'Moderate' : 'Mild',
          },
        }).catchError((_) => <String, dynamic>{});
        ApiService.triggerComprehensivePrediction();
      } else {
        String msg = (result['message'] as String?) ?? 'Could not save. Please try again.';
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
      if (mounted) setState(() => _errorMsg = 'Network error. Please try again.');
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
            icon: const Icon(Icons.arrow_back, color: AppColors.textDark, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
          title: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Sleep Quality', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
            Text('Preferably logged at night, before bed',
                style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          ]),
        ),
        body: _showPreview ? _buildPreview() : Column(children: [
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
                    border: Border.all(color: _qualityColor.withOpacity(0.2)),
                  ),
                  child: Column(children: [
                    Text(_qualityLabel, style: TextStyle(fontSize: 22,
                        fontWeight: FontWeight.w800, color: _qualityColor)),
                    const SizedBox(height: 6),
                    Text('${_hoursSlept.toStringAsFixed(1)} hours  •  '
                        'Quality ${_sleepQuality.round()}/10',
                        style: AppTextStyles.cardSubtitle),
                  ]),
                ),
                const SizedBox(height: 24),
                _buildSlider('Sleep Quality', 'How restful was your sleep last night?',
                    _sleepQuality, 'Very poor', 'Excellent',
                    _qualityColor, (v) => setState(() => _sleepQuality = v)),
                const SizedBox(height: 16),
                _buildSlider('Hours Slept', 'How many hours did you sleep?',
                    _hoursSlept, '0h', '12h', AppColors.primary,
                    (v) => setState(() => _hoursSlept = v),
                    min: 0, max: 12, divisions: 24,
                    valueDisplay: _hoursSlept.toStringAsFixed(1), valueSuffix: 'h'),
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
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: const Text('Save',
                          style: TextStyle(color: Colors.white, fontSize: 16,
                              fontWeight: FontWeight.w600)),
                    ),
            ),
          ),
        ]),
      );

  Widget _buildSlider(
    String label, String desc, double value, String minLabel, String maxLabel,
    Color color, ValueChanged<double> onChanged, {
    double min = 1, double max = 10, int divisions = 9,
    String? valueDisplay, String valueSuffix = '/10',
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
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: AppTextStyles.cardTitle.copyWith(fontSize: 15)),
              const SizedBox(height: 2),
              Text(desc, style: AppTextStyles.cardSubtitle),
            ])),
            RichText(text: TextSpan(children: [
              TextSpan(text: valueDisplay ?? '${value.round()}',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color)),
              TextSpan(text: valueSuffix,
                  style: const TextStyle(fontSize: 13, color: AppColors.textMedium)),
            ])),
          ]),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10),
              activeTrackColor: color, inactiveTrackColor: AppColors.cardBorder,
              thumbColor: color, overlayColor: color.withOpacity(0.12),
            ),
            child: Slider(value: value, min: min, max: max, divisions: divisions,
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
              Text(_qualityLabel, style: TextStyle(fontSize: 22,
                  fontWeight: FontWeight.w800, color: _qualityColor)),
              const SizedBox(height: 6),
              Text('${_hoursSlept.toStringAsFixed(1)} hours  •  Quality ${_sleepQuality.round()}/10',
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
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                const SizedBox(width: 8),
                const Text('Disease Risk Predictions',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                        color: AppColors.textDark)),
                const Spacer(),
                if (_loadingRisks)
                  const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
              const SizedBox(height: 4),
              Text('From your sleep assessment',
                  style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11)),
              const SizedBox(height: 12),
              if (_loadingRisks)
                const Center(child: Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Computing predictions...',
                      style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ))
              else if (_categorizedRisks != null)
                CategorizedRiskTable(risks: _categorizedRisks!)
              else
                const Text('Risk predictions require at least 3 days of mood data.',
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
                  side: const BorderSide(color: AppColors.cardBorder),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Edit', style: TextStyle(color: AppColors.textDark,
                    fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _submitting ? null : (_submitted ? () => Navigator.pop(context, true) : _submit),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: _submitting
                    ? const SizedBox(width: 18, height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(_submitted ? 'Done' : 'Save Sleep Data',
                        style: const TextStyle(color: Colors.white,
                            fontWeight: FontWeight.w600, fontSize: 15)),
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
          const Icon(Icons.check_circle_outline, size: 16, color: AppColors.riskLow),
          const SizedBox(width: 8),
          Expanded(child: Text(message, style: const TextStyle(fontSize: 13,
              fontWeight: FontWeight.w700, color: AppColors.riskLow))),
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
          Expanded(child: Text(message, style: const TextStyle(fontSize: 13,
              fontWeight: FontWeight.w700, color: AppColors.riskHigh))),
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
          const Icon(Icons.warning_amber_outlined, size: 16, color: AppColors.warningAmber),
          const SizedBox(width: 8),
          Expanded(child: Text(message,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
                  color: AppColors.warningAmber))),
        ]),
      );
}