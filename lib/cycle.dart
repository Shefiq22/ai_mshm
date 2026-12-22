import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'disease_risk_calculator.dart';
import 'api_service.dart';

// ══════════════════════════════════════════════════════════════════════════════
// CycleCalendarScreen
// ══════════════════════════════════════════════════════════════════════════════

class _PeriodEntry {
  final String   id;
  final DateTime startDate;
  final DateTime endDate;
  final int      mensesLength;
  final int?     cycleLength;
  final int?     cycleNumber;
  final bool     hasOvulationPeak;
  final List<int> bleedingScores;
  final bool     unusualBleeding;
  final int?     rppgOvulationDay;

  const _PeriodEntry({
    required this.id,
    required this.startDate,
    required this.endDate,
    required this.mensesLength,
    this.cycleLength,
    this.cycleNumber,
    required this.hasOvulationPeak,
    this.bleedingScores = const [],
    this.unusualBleeding = false,
    this.rppgOvulationDay,
  });
}

class CycleCalendarScreen extends StatefulWidget {
  const CycleCalendarScreen({super.key});
  @override
  State<CycleCalendarScreen> createState() => _CycleCalendarScreenState();
}

class _CycleCalendarScreenState extends State<CycleCalendarScreen> {
  DateTime _focusedMonth =
      DateTime(DateTime.now().year, DateTime.now().month);

  List<_PeriodEntry> _periods = [];

  // All of these come from the SAME /menstrual/history response's
  // `aggregates` block. Nothing here is hardcoded — every number below is
  // read straight from the API response.
  int    _avgCycleLength  = 0;
  double _avgPeriodLength = 0;
  int    _nCycles         = 0;
  double _clv             = 0;
  int    _lutealPhase     = 0;
  bool   _hasAggregates   = false;

  // Irregularity flags — also straight from the aggregates block
  // (anovulatory_rate, unusual_bleed_rate). Drives the green/amber banner
  // that mirrors web's "No Cycle Irregularity Detected" card.
  double? _anovulatoryRate;
  double? _unusualBleedRate;

  // Predicted next period / fertile window / ovulation are computed locally
  // from the person's own logged data — never from a fixed constant.
  DateTime? _nextPeriodStart;
  DateTime? _nextPeriodEnd;
  DateTime? _fertileStart;
  DateTime? _fertileEnd;
  DateTime? _ovulationDay;

  bool _loading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    setState(() { _loading = true; _loadError = null; });
    try {
      final result = await ApiService.getMenstrualHistory();
      if (!mounted) return;
      debugPrint('>>> [CycleCalendar] getMenstrualHistory status: '
          '${result['_statusCode']}  success: ${ApiService.isSuccess(result)}');

      if (!ApiService.isSuccess(result)) {
        setState(() {
          _periods = [];
          _hasAggregates = false;
          _loadError = _nCycles == 0 ? null : 'Could not load cycle data.';
        });
        return;
      }

      final data = (result['data'] as Map<String, dynamic>?) ?? {};
      final raw  = data['cycles'];

      final parsed = <_PeriodEntry>[];
      if (raw is List) {
        for (final e in raw) {
          if (e is! Map) continue;
          final p = Map<String, dynamic>.from(e);
          final sStr = p['periodStartDate'] as String?;
          final eStr = p['periodEndDate'] as String?;
          if (sStr == null || eStr == null) continue;
          final s  = ApiService.parseApiDateOnly(sStr);
          final e2 = ApiService.parseApiDateOnly(eStr);
          if (s == null || e2 == null) continue;

          final mensesLength = (p['mensesLength'] as num?)?.toInt()
              ?? (e2.difference(s).inDays + 1);

          parsed.add(_PeriodEntry(
            id: p['id'] as String? ?? '',
            startDate: s,
            endDate: e2,
            mensesLength: mensesLength,
            cycleLength: (p['cycleLength'] as num?)?.toInt(),
            cycleNumber: (p['cycleNumber'] as num?)?.toInt(),
            hasOvulationPeak: p['hasOvulationPeak'] == true,
            bleedingScores: (p['bleedingScores'] as List?)
                    ?.whereType<num>()
                    .map((e) => e.toInt())
                    .toList() ??
                const [],
            unusualBleeding: p['unusualBleeding'] == true,
            rppgOvulationDay: (p['rppgOvulationDay'] as num?)?.toInt(),
          ));
        }
      }
      parsed.sort((a, b) => b.startDate.compareTo(a.startDate));

      // Fill in any cycleLength the backend didn't send by measuring the
      // gap between consecutive period start dates (newest → older). Only
      // the oldest entry has no later period to measure against and keeps
      // its cycle length null — nothing here is a hardcoded constant.
      for (int i = 0; i < parsed.length; i++) {
        final entry = parsed[i];
        if (entry.cycleLength != null) continue;
        final prevStart = i + 1 < parsed.length ? parsed[i + 1].startDate : null;
        if (prevStart == null) continue;
        parsed[i] = _PeriodEntry(
          id: entry.id,
          startDate: entry.startDate,
          endDate: entry.endDate,
          mensesLength: entry.mensesLength,
          cycleLength: entry.startDate.difference(prevStart).inDays,
          cycleNumber: entry.cycleNumber,
          hasOvulationPeak: entry.hasOvulationPeak,
          bleedingScores: entry.bleedingScores,
          unusualBleeding: entry.unusualBleeding,
          rppgOvulationDay: entry.rppgOvulationDay,
        );
      }

      final agg = data['aggregates'] as Map<String, dynamic>?;

      int    avgCycleLength  = _avgCycleLength;
      double avgPeriodLength = _avgPeriodLength;
      int    nCycles         = parsed.length;
      double clv             = _clv;
      int    lutealPhase     = _lutealPhase;
      bool   hasAggregates   = false;
      double? anovulatoryRate = _anovulatoryRate;
      double? unusualBleedRate = _unusualBleedRate;

      if (agg != null) {
        hasAggregates = true;
        avgCycleLength  = (agg['mean_cycle_len']  as num?)?.round() ?? avgCycleLength;
        avgPeriodLength = (agg['mean_menses_len']  as num?)?.toDouble() ?? avgPeriodLength;
        nCycles         = (agg['n_cycles']         as num?)?.toInt() ?? nCycles;
        clv             = (agg['CLV']              as num?)?.toDouble() ?? clv;
        lutealPhase     = (agg['mean_luteal']       as num?)?.round() ?? lutealPhase;
        anovulatoryRate  = (agg['anovulatory_rate']  as num?)?.toDouble();
        unusualBleedRate = (agg['unusual_bleed_rate'] as num?)?.toDouble();
      }

      DateTime? nextStart, nextEnd, fertStart, fertEnd, ovulation;
      if (parsed.isNotEmpty && avgCycleLength > 0) {
        final mostRecent = parsed.first;
        nextStart = mostRecent.startDate.add(Duration(days: avgCycleLength));
        final periodLenForPrediction =
            avgPeriodLength > 0 ? avgPeriodLength.round() : mostRecent.mensesLength;
        nextEnd = nextStart.add(Duration(days: periodLenForPrediction - 1));

        if (lutealPhase > 0) {
          ovulation  = nextStart.subtract(Duration(days: lutealPhase));
          fertStart  = ovulation.subtract(const Duration(days: 4));
          fertEnd    = ovulation;
        }
      }

      setState(() {
        _periods         = parsed;
        _avgCycleLength  = avgCycleLength;
        _avgPeriodLength = avgPeriodLength;
        _nCycles         = nCycles;
        _clv             = clv;
        _lutealPhase     = lutealPhase;
        _hasAggregates   = hasAggregates;
        _anovulatoryRate = anovulatoryRate;
        _unusualBleedRate = unusualBleedRate;
        _nextPeriodStart = nextStart;
        _nextPeriodEnd   = nextEnd;
        _fertileStart    = fertStart;
        _fertileEnd      = fertEnd;
        _ovulationDay    = ovulation;
      });
    } catch (e, st) {
      debugPrint('>>> [CycleCalendar] _loadAll EXCEPTION: $e');
      debugPrint('>>> [CycleCalendar] stack: $st');
      if (mounted) setState(() => _loadError = 'Could not load cycle data.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _isPeriodDay(DateTime d) {
    for (final r in _periods) {
      if (!d.isBefore(r.startDate) && !d.isAfter(r.endDate)) return true;
    }
    if (_nextPeriodStart != null && _nextPeriodEnd != null) {
      if (!d.isBefore(_nextPeriodStart!) && !d.isAfter(_nextPeriodEnd!)) return true;
    }
    return false;
  }

  bool _isPredictedPeriod(DateTime d) {
    if (_nextPeriodStart == null || _nextPeriodEnd == null) return false;
    return !d.isBefore(_nextPeriodStart!) && !d.isAfter(_nextPeriodEnd!);
  }

  bool _isFertile(DateTime d) {
    if (_fertileStart == null || _fertileEnd == null) return false;
    return !d.isBefore(_fertileStart!) && !d.isAfter(_fertileEnd!);
  }

  bool _isOvulation(DateTime d) {
    if (_ovulationDay == null) return false;
    return d.year == _ovulationDay!.year &&
        d.month == _ovulationDay!.month &&
        d.day == _ovulationDay!.day;
  }

  bool _isToday(DateTime d) {
    final now = DateTime.now();
    return d.year == now.year && d.month == now.month && d.day == now.day;
  }

  List<DateTime?> _buildGrid() {
    final first = DateTime(_focusedMonth.year, _focusedMonth.month, 1);
    final daysInMonth =
        DateUtils.getDaysInMonth(_focusedMonth.year, _focusedMonth.month);
    final leadingBlanks = (first.weekday - 1) % 7;
    final cells = <DateTime?>[];
    for (int i = 0; i < leadingBlanks; i++) {
      cells.add(null);
    }
    for (int d = 1; d <= daysInMonth; d++) {
      cells.add(DateTime(_focusedMonth.year, _focusedMonth.month, d));
    }
    while (cells.length % 7 != 0) {
      cells.add(null);
    }
    return cells;
  }

  void _prevMonth() => setState(() {
        _focusedMonth = DateTime(_focusedMonth.year, _focusedMonth.month - 1);
      });

  void _nextMonth() => setState(() {
        _focusedMonth = DateTime(_focusedMonth.year, _focusedMonth.month + 1);
      });

  String _monthLabel() {
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June',
      'July', 'August', 'September', 'October', 'November', 'December'
    ];
    return '${months[_focusedMonth.month - 1]} ${_focusedMonth.year}';
  }

  int get _daysUntilNext {
    if (_nextPeriodStart == null) return -1;
    return _nextPeriodStart!.difference(DateTime.now()).inDays;
  }

  int? get _fertileWindowDays {
    if (_fertileStart == null || _fertileEnd == null) return null;
    return _fertileEnd!.difference(_fertileStart!).inDays + 1;
  }

  /// True only when the API's own aggregate flags say so — never assumed.
  bool? get _noIrregularityDetected {
    if (_anovulatoryRate == null && _unusualBleedRate == null) return null;
    final anov = _anovulatoryRate ?? 0;
    final bleed = _unusualBleedRate ?? 0;
    return anov <= 0 && bleed <= 0;
  }

  Future<void> _openLogPeriod() async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const PeriodLogScreen()),
    );
    if (saved == true && mounted) _loadAll();
  }

  Future<void> _openEditPeriod(_PeriodEntry entry) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => PeriodLogScreen(editing: entry)),
    );
    if (saved == true && mounted) _loadAll();
  }

  Future<void> _confirmDeletePeriod(_PeriodEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete period?'),
        content: const Text(
            'This will remove the logged period and update your cycle statistics.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final res = await ApiService.deleteMenstrualCycle(entry.id);
    if (!mounted) return;
    if (ApiService.isSuccess(res)) {
      _loadAll();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Could not delete period. Please try again.')));
    }
  }

  String _formatRange(DateTime s, DateTime e) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[s.month-1]} ${s.day} – ${months[e.month-1]} ${e.day}';
  }

  String _formatSingle(DateTime d) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[d.month-1]} ${d.day}, ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final grid = _buildGrid();
    final irregularity = _noIrregularityDetected;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight,
              colors: [Color(0xFF2E8B9A), Color(0xFF1A6B7A)],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 20, 20),
              child: Row(children: [
                GestureDetector(
                  onTap: () => Navigator.pop(context),
                  child: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
                ),
                const SizedBox(width: 14),
                const Expanded(child: Text('Cycle History',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700,
                        color: Colors.white))),
                GestureDetector(
                  onTap: _openLogPeriod,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                        color: Colors.white.withOpacity(0.2),
                        borderRadius: BorderRadius.circular(20)),
                    child: const Row(children: [
                      Icon(Icons.add, color: Colors.white, size: 16),
                      SizedBox(width: 4),
                      Text('Log Period', style: TextStyle(color: Colors.white,
                          fontSize: 13, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ),

        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadAll,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              child: Column(children: [
                if (_loadError != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.warningAmber.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.warningAmber.withOpacity(0.3)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.warning_amber_outlined, size: 16, color: AppColors.warningAmber),
                      const SizedBox(width: 8),
                      Text(_loadError!, style: const TextStyle(fontSize: 13, color: AppColors.warningAmber)),
                    ]),
                  ),

                // ── 4 live stat cards — matches web's Cycles Logged /
                // Avg. Cycle Length / Avg. Period Length / Cycle Variability
                // row exactly. Every value is read straight from state set
                // in _loadAll() above; nothing here is a literal number.
                Row(children: [
                  Expanded(child: _StatTile(
                      value: '$_nCycles', label: 'Cycles\nLogged')),
                  const SizedBox(width: 8),
                  Expanded(child: _StatTile(
                      value: _avgCycleLength > 0 ? '$_avgCycleLength' : '—',
                      label: 'Avg. Cycle\nLength')),
                  const SizedBox(width: 8),
                  Expanded(child: _StatTile(
                      value: _avgPeriodLength > 0
                          ? _avgPeriodLength.toStringAsFixed(1) : '—',
                      label: 'Avg. Period\nLength')),
                  const SizedBox(width: 8),
                  Expanded(child: _StatTile(
                      value: _nCycles >= 3 ? _clv.toStringAsFixed(1) : '—',
                      label: 'Cycle\nVariability\n(CLV)')),
                ]),
                const SizedBox(height: 14),

                // ── Irregularity banner — computed live from the
                // aggregates' anovulatory_rate / unusual_bleed_rate flags.
                // If the API hasn't sent those fields yet, we show nothing
                // rather than guessing.
                if (irregularity != null)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: (irregularity ? AppColors.riskLow : AppColors.warningAmber)
                          .withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border(left: BorderSide(
                          color: irregularity ? AppColors.riskLow : AppColors.warningAmber,
                          width: 4)),
                    ),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(irregularity ? Icons.check_circle : Icons.warning_amber_outlined,
                          size: 20,
                          color: irregularity ? AppColors.riskLow : AppColors.warningAmber),
                      const SizedBox(width: 10),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                          irregularity ? 'No Cycle Irregularity Detected' : 'Cycle Irregularity Detected',
                          style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800,
                              color: irregularity ? AppColors.riskLow : AppColors.warningAmber),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          irregularity
                              ? 'No menstrual irregularity flags detected'
                              : [
                                  if ((_anovulatoryRate ?? 0) > 0) 'Anovulatory cycles detected',
                                  if ((_unusualBleedRate ?? 0) > 0) 'Unusual bleeding pattern detected',
                                ].join(' · '),
                          style: TextStyle(fontSize: 12.5, color: AppColors.textMedium),
                        ),
                      ])),
                    ]),
                  ),

                // Calendar card
                Container(
                  decoration: BoxDecoration(
                      color: AppColors.surfaceWhite,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.cardBorder)),
                  child: Column(children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
                      child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                        Text(_monthLabel(), style: TextStyle(fontSize: 15,
                            fontWeight: FontWeight.w700, color: AppColors.textDark)),
                        Row(children: [
                          IconButton(
                            icon: Icon(Icons.chevron_left, size: 20, color: AppColors.textMedium),
                            onPressed: _prevMonth, visualDensity: VisualDensity.compact,
                          ),
                          IconButton(
                            icon: Icon(Icons.chevron_right, size: 20, color: AppColors.textMedium),
                            onPressed: _nextMonth, visualDensity: VisualDensity.compact,
                          ),
                        ]),
                      ]),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: ['M','T','W','T','F','S','S'].map((d) => Expanded(
                          child: Center(child: Text(d, style: TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w600,
                              color: AppColors.textMedium))),
                        )).toList(),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                      child: GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 7, mainAxisSpacing: 4,
                          crossAxisSpacing: 2, childAspectRatio: 1,
                        ),
                        itemCount: grid.length,
                        itemBuilder: (_, i) {
                          final d = grid[i];
                          if (d == null) return const SizedBox();
                          return _CalendarCell(
                            date: d,
                            isPeriod: _isPeriodDay(d),
                            isPredicted: _isPredictedPeriod(d),
                            isFertile: _isFertile(d),
                            isOvulation: _isOvulation(d),
                            isToday: _isToday(d),
                          );
                        },
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 0, 16, 14),
                      child: Wrap(spacing: 12, runSpacing: 8, children: [
                        _LegendDot(color: Color(0xFFFF6B6B), label: 'Period'),
                        _LegendDot(color: Color(0xFFFFB347), label: 'Predicted', dashed: true),
                        _LegendDot(color: Color(0xFF4CAF9A), label: 'Fertile'),
                        _LegendDot(color: Color(0xFF9C27B0), label: 'Ovulation'),
                      ]),
                    ),
                  ]),
                ),

                const SizedBox(height: 16),

                // Upcoming
                if (_nextPeriodStart != null)
                  _SectionCard(title: 'Upcoming', children: [
                    _EventRow(
                      color: const Color(0xFFFFB347),
                      icon: Icons.water_drop_outlined,
                      title: 'Next Period',
                      subtitle: _formatRange(_nextPeriodStart!, _nextPeriodEnd!),
                      tag: _daysUntilNext <= 0 ? 'Due now' : 'In $_daysUntilNext days',
                      tagColor: const Color(0xFFFFB347),
                    ),
                    if (_fertileStart != null) ...[
                      Divider(height: 20, color: AppColors.divider),
                      _EventRow(
                        color: const Color(0xFF4CAF9A),
                        icon: Icons.favorite_border,
                        title: 'Fertile Window',
                        subtitle: _formatRange(_fertileStart!, _fertileEnd!),
                        tag: _fertileWindowDays != null ? '$_fertileWindowDays days' : '',
                        tagColor: const Color(0xFF4CAF9A),
                      ),
                    ],
                    if (_ovulationDay != null) ...[
                      Divider(height: 20, color: AppColors.divider),
                      _EventRow(
                        color: const Color(0xFF9C27B0),
                        icon: Icons.stars_outlined,
                        title: 'Ovulation',
                        subtitle: _formatSingle(_ovulationDay!),
                        tag: 'Peak', tagColor: const Color(0xFF9C27B0),
                      ),
                    ],
                  ]),

                const SizedBox(height: 16),

                // ── Recent Periods — restyled as individual white cards
                // matching web's "Recent Periods" list: date range + "N
                // days · Cycle N" tag, a proportional intensity bar, and a
                // "Cycle: N days" chip. NOTE: the API's GET /menstrual/history
                // does not return day-by-day bleeding intensity (only the
                // aggregate mensesLength), so the bar reflects the real
                // logged period LENGTH proportionally — it cannot show the
                // real per-day Spotting/Light/Medium/Heavy colors web shows
                // unless the backend starts returning that array.
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text('Recent Periods', style: AppTextStyles.sectionTitle),
                ),
                const SizedBox(height: 12),
                if (_periods.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Text('No periods logged yet. Tap "Log Period" to get started.',
                        style: TextStyle(fontSize: 13, color: AppColors.textMedium),
                        textAlign: TextAlign.center),
                  )
                else
                  ..._periods.map((p) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _RecentPeriodCard(
                          entry: p,
                          onEdit: p.id.isEmpty ? null : () => _openEditPeriod(p),
                          onDelete: p.id.isEmpty ? null : () => _confirmDeletePeriod(p),
                        ),
                      )),

                const SizedBox(height: 8),
              ]),
            ),
          ),
        ),

        // Bottom nav
        Container(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
          decoration: BoxDecoration(
              color: AppColors.surfaceWhite,
              border: Border(top: BorderSide(color: AppColors.cardBorder))),
          child: Row(children: [
            _NavItem(icon: Icons.home_outlined, label: 'Home',
                onTap: () => Navigator.pushNamedAndRemoveUntil(
                    context, AppRoutes.dashboard, (r) => false)),
            _NavItem(icon: Icons.calendar_month_outlined, label: 'Cycle',
                active: true, onTap: () {}),
            _NavItem(icon: Icons.chat_outlined, label: 'Messages',
                onTap: () => Navigator.pushNamed(context, AppRoutes.chat)),
            _NavItem(icon: Icons.bar_chart_outlined, label: 'Results',
                onTap: () => Navigator.pushNamed(context, AppRoutes.riskScore)),
            _NavItem(icon: Icons.person_outline, label: 'Profile',
                onTap: () => Navigator.pushNamed(context, AppRoutes.profile)),
          ]),
        ),
      ]),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// PeriodLogScreen  (unchanged from prior version)
// ══════════════════════════════════════════════════════════════════════════════
class PeriodLogScreen extends StatefulWidget {
  final _PeriodEntry? editing;
  const PeriodLogScreen({super.key, this.editing});
  @override
  State<PeriodLogScreen> createState() => _PeriodLogScreenState();
}

class _PeriodLogScreenState extends State<PeriodLogScreen> {
  int _step = 0;

  @override
  void initState() {
    super.initState();
    final e = widget.editing;
    if (e != null) {
      _startDate = e.startDate;
      _endDate = e.endDate;
      _unusualBleeding = e.unusualBleeding;
      final days = _days;
      for (var i = 0; i < days.length && i < e.bleedingScores.length; i++) {
        _intensity[days[i]] = (e.bleedingScores[i] - 1).clamp(0, 3);
      }
    }
    _guardSex();
  }

  Future<void> _guardSex() async {
    final sex = (await SharedPreferences.getInstance()).getString('user_sex');
    if (sex == 'male' && mounted) {
      Navigator.of(context).pushNamedAndRemoveUntil(
          AppRoutes.dashboard, (route) => false);
    }
  }

  DateTime? _startDate;
  DateTime? _endDate;
  bool    _submitting   = false;
  bool    _loadingRisks = false;
  String? _submitError;

  List<DiseaseRisk> _diseaseRisks = [];

  final Map<DateTime, int> _intensity     = {};
  bool    _unusualBleeding                = false;
  String? _unusualBleedingDesc;
  String? _cycleRegularity;

  List<DateTime> get _days {
    if (_startDate == null || _endDate == null) return [];
    final list = <DateTime>[];
    var d = _startDate!;
    while (!d.isAfter(_endDate!)) {
      list.add(d);
      d = d.add(const Duration(days: 1));
    }
    return list;
  }

  int get _lengthOfMenses =>
      _startDate != null && _endDate != null
          ? _endDate!.difference(_startDate!).inDays + 1
          : 0;

  double get _totalMensesScore {
    if (_intensity.isEmpty) return 0;
    return _intensity.values.reduce((a, b) => a + b) / _intensity.length;
  }

  bool get _canContinue => _startDate != null && _endDate != null;

  Future<void> _save() async {
    if (_startDate == null || _endDate == null) return;
    setState(() { _submitting = true; _submitError = null; });

    try {
      String fmt(DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';

      // API bleeding_scores are 1–4 (Spotting=1 … Heavy=4); the local
      // _intensity map is 0–3, so shift up by one before sending.
      final List<int> bleedingScores =
          _days.map((d) => (_intensity[d] ?? 2) + 1).toList();

      if (widget.editing != null) {
        final editResult = await ApiService.updateMenstrualCycle(
          cycleId: widget.editing!.id,
          periodStartDate: fmt(_startDate!),
          periodEndDate: fmt(_endDate!),
          bleedingScores: bleedingScores,
          hasOvulationPeak: widget.editing!.hasOvulationPeak,
          unusualBleeding: _unusualBleeding,
          rppgOvulationDay: widget.editing!.rppgOvulationDay,
        );
        if (!mounted) return;
        final editCode = editResult['_statusCode'] as int? ?? 0;
        final editSaved = editCode == 200 || ApiService.isSuccess(editResult);
        if (!editSaved) {
          setState(() {
            _submitError = (editResult['message'] as String?)
                ?? 'Could not update period. Please try again.';
            _submitting = false;
          });
          return;
        }
        Navigator.pop(context, true);
        return;
      }

      final logResult = await ApiService.logMenstrualCycle(
        periodStartDate: fmt(_startDate!),
        periodEndDate:   fmt(_endDate!),
        bleedingScores:  bleedingScores,
        hasOvulationPeak: false,
        unusualBleeding: _unusualBleeding,
        rppgOvulationDay: null,
      );

      if (!mounted) return;

      final code  = logResult['_statusCode'] as int? ?? 0;
      final saved = code == 200 || code == 201 || ApiService.isSuccess(logResult);

      if (!saved) {
        setState(() {
          _submitError = (logResult['message'] as String?)
              ?? (logResult['errors'] != null
                  ? _extractErrors(logResult['errors'])
                  : 'Could not save period. Please try again.');
          _submitting = false;
        });
        return;
      }

      setState(() { _submitting = false; _loadingRisks = true; _step = 3; });

      try {
        final predictResult = await ApiService.runMenstrualPrediction()
            .timeout(const Duration(seconds: 30));

        if (ApiService.isSuccess(predictResult)) {
          final data  = (predictResult['data'] as Map<String, dynamic>?) ?? predictResult;
          final preds = (data['predictions'] as Map<String, dynamic>?) ?? {};
          final flags = (data['criterion_flags'] as Map<String, dynamic>?) ?? {};
          final criterionFlags = flags.map((k, v) => MapEntry(k, v == true));
          try {
            await ApiService.escalateMenstrual(preds, criterionFlags);
          } catch (_) { /* non-fatal */ }
        }

        final risks = await DiseaseRiskCalculator
            .fetchMenstrualPredictions()
            .timeout(const Duration(seconds: 30));

        if (mounted) {
          setState(() {
          _diseaseRisks = risks;
          _loadingRisks = false;
        });
        }

        ApiService.triggerComprehensivePrediction();

      } catch (e) {
        debugPrint('>>> prediction fetch error (non-blocking): $e');
        if (mounted) setState(() => _loadingRisks = false);
      }

    } on TimeoutException {
      if (mounted) {
        setState(() {
        _submitError = 'Server is starting up — please wait and try again.';
        _submitting  = false;
      });
      }
    } catch (e) {
      debugPrint('>>> _save error: $e');
      if (mounted) {
        setState(() {
        _submitError = 'Network error. Please try again.';
        _submitting  = false;
      });
      }
    }
  }

  String _extractErrors(dynamic errors) {
    if (errors is List) {
      return errors.map((e) {
        if (e is Map) return '${e['field']}: ${e['message']}';
        return e.toString();
      }).join('\n');
    }
    return errors.toString();
  }

  Future<void> _pickDate(bool isStart) async {
    final now = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
    DateTime initial;
    if (isStart) {
      initial = _startDate ?? now;
    } else {
      final candidate = _endDate ?? (_startDate ?? now).add(const Duration(days: 5));
      initial = candidate.isAfter(now) ? now : candidate;
    }
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 2),
      lastDate: now,
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: const ColorScheme.light(
            primary: AppColors.primary,
            onPrimary: Colors.white,
            surface: Colors.white,
          ),
        ),
        child: child!,
      ),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startDate = picked;
        if (_endDate != null && _endDate!.isBefore(picked)) _endDate = null;
      } else {
        _endDate = picked;
      }
      for (final d in _days) {
        _intensity.putIfAbsent(d, () => 2);
      }
    });
  }

  String _fmtLong(DateTime d) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    final suffix = _daySuffix(d.day);
    return '${months[d.month-1]} ${d.day}$suffix, ${d.year}';
  }

  String _fmtShort(DateTime d) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${months[d.month-1]} ${d.day}, ${d.year}';
  }

  String _fmtDayHeader(DateTime d) {
    const days   = ['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    return '${days[(d.weekday-1)%7]}, ${months[d.month-1]} ${d.day}';
  }

  String _daySuffix(int day) {
    if (day >= 11 && day <= 13) return 'th';
    switch (day % 10) {
      case 1:  return 'st';
      case 2:  return 'nd';
      case 3:  return 'rd';
      default: return 'th';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Column(children: [
        _PLHeader(title: widget.editing != null ? 'Edit Period' : 'Log Period'),
        Padding(
          padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
          child: _PLStepper(current: _step),
        ),
        Expanded(child: _step == 0
            ? _buildStep0()
            : _step == 1
                ? _buildStep1()
                : _step == 2
                    ? _buildStep2()
                    : _buildResults()),
      ]),
    );
  }

  Widget _buildStep0() {
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Period Dates', style: TextStyle(fontSize: 20,
                fontWeight: FontWeight.w700, color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text('Select when your period started and ended.',
                style: TextStyle(fontSize: 14, color: AppColors.textLight)),
            const SizedBox(height: 28),
            _PLDateCard(
              label: 'Start Date', placeholder: 'Select start date',
              value: _startDate != null ? _fmtLong(_startDate!) : null,
              onTap: () => _pickDate(true),
            ),
            const SizedBox(height: 16),
            _PLDateCard(
              label: 'End Date', placeholder: 'Select end date',
              value: _endDate != null ? _fmtLong(_endDate!) : null,
              onTap: () => _pickDate(false),
            ),
            if (_startDate != null && _endDate != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.primary.withOpacity(0.06),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.primary.withOpacity(0.2)),
                ),
                child: Row(children: [
                  const Icon(Icons.straighten, size: 16, color: AppColors.primary),
                  const SizedBox(width: 10),
                  Text('Period length: $_lengthOfMenses days',
                      style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
                ]),
              ),
            ],
          ]),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(24, 8, 24, MediaQuery.of(context).padding.bottom + 20),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: _canContinue
                ? () {
                    for (final d in _days) {
                      _intensity.putIfAbsent(d, () => 2);
                    }
                    setState(() => _step = 1);
                  }
                : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              disabledBackgroundColor: AppColors.primary.withOpacity(0.5),
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
            child: const Text('Continue', style: TextStyle(color: Colors.white,
                fontSize: 16, fontWeight: FontWeight.w600)),
          ),
        ),
      ),
    ]);
  }

  Widget _buildStep1() {
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Bleeding & Cycle Details', style: TextStyle(fontSize: 20,
                fontWeight: FontWeight.w700, color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text('Rate your flow and tell us about your cycle.',
                style: TextStyle(fontSize: 14, color: AppColors.textLight)),
            const SizedBox(height: 20),
            _buildRegularitySection(),
            const SizedBox(height: 16),
            Text('Bleeding Intensity', style: TextStyle(fontSize: 16,
                fontWeight: FontWeight.w600, color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text('Set the flow for each day of your period.',
                style: TextStyle(fontSize: 14, color: AppColors.textLight)),
            const SizedBox(height: 12),
            ..._days.map((d) => _buildDayIntensityCard(d)),
            const SizedBox(height: 8),
            _buildUnusualBleedingSection(),
          ]),
        ),
      ),
      _PLTwoButtons(
        leftLabel: 'Back', rightLabel: 'Review',
        onLeft: () => setState(() => _step = 0),
        onRight: () => setState(() => _step = 2),
      ),
    ]);
  }

  Widget _buildRegularitySection() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cycleRegularity != null
            ? AppColors.primary.withOpacity(0.03) : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _cycleRegularity != null
              ? AppColors.primary.withOpacity(0.35) : AppColors.divider,
          width: _cycleRegularity != null ? 1.5 : 1,
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Are your periods regular or irregular?',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
        const SizedBox(height: 4),
        Text('Regular means your period comes around the same time each month.',
            style: TextStyle(fontSize: 13, color: AppColors.textLight)),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _RegularityOption(label: 'Regular',
              selected: _cycleRegularity == 'Regular',
              onTap: () => setState(() => _cycleRegularity = 'Regular'))),
          const SizedBox(width: 10),
          Expanded(child: _RegularityOption(label: 'Irregular',
              selected: _cycleRegularity == 'Irregular',
              onTap: () => setState(() => _cycleRegularity = 'Irregular'))),
        ]),
      ]),
    );
  }

  static const _intensityLabels = ['Spotting', 'Light', 'Medium', 'Heavy'];

  String _dropIcons(int level) {
    switch (level) {
      case 0: return '◎'; case 1: return '◎◎';
      case 2: return '◎◎◎'; case 3: return '◎◎◎◎';
      default: return '◎';
    }
  }

  Widget _buildDayIntensityCard(DateTime d) {
    final sel = _intensity[d] ?? 2;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.divider)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_fmtDayHeader(d), style: TextStyle(fontSize: 14,
            fontWeight: FontWeight.w600, color: AppColors.textDark)),
        const SizedBox(height: 12),
        Row(children: List.generate(4, (i) {
          final active = sel == i;
          return Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _intensity[d] = i),
              child: Container(
                margin: EdgeInsets.only(right: i < 3 ? 8 : 0),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: active ? AppColors.primary.withOpacity(0.08) : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: active ? AppColors.primary : AppColors.divider,
                    width: active ? 1.5 : 1,
                  ),
                ),
                child: Column(children: [
                  Text(_dropIcons(i), style: TextStyle(fontSize: 11,
                      color: active ? AppColors.primary : const Color(0xFFE57373))),
                  const SizedBox(height: 4),
                  Text(_intensityLabels[i], style: TextStyle(fontSize: 11,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? AppColors.primary : AppColors.textLight)),
                ]),
              ),
            ),
          );
        })),
      ]),
    );
  }

  Widget _buildUnusualBleedingSection() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _unusualBleeding
              ? AppColors.riskHigh.withOpacity(0.3) : AppColors.divider,
          width: _unusualBleeding ? 1.5 : 1,
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(
              color: AppColors.riskHigh.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.warning_amber_outlined, color: AppColors.riskHigh, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Any unusual bleeding?', style: TextStyle(fontSize: 14,
                fontWeight: FontWeight.w700, color: AppColors.textDark)),
            SizedBox(height: 2),
            Text('Bleeding outside your normal period window',
                style: TextStyle(fontSize: 12, color: AppColors.textLight)),
          ])),
          Switch(
            value: _unusualBleeding,
            onChanged: (v) => setState(() => _unusualBleeding = v),
            activeColor: AppColors.riskHigh,
          ),
        ]),
        if (_unusualBleeding) ...[
          const SizedBox(height: 12),
          Divider(height: 1, color: AppColors.divider),
          const SizedBox(height: 12),
          Text('What best describes it? (optional)',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500,
                  color: AppColors.textMedium)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8, runSpacing: 8,
            children: ['Spotting mid-cycle', 'After intercourse', 'Post-exercise',
                'Between periods', 'Heavier than usual'].map((tag) {
              final sel = _unusualBleedingDesc == tag;
              return GestureDetector(
                onTap: () => setState(() => _unusualBleedingDesc = tag),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: sel ? AppColors.riskHigh.withOpacity(0.08) : AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: sel ? AppColors.riskHigh : AppColors.divider,
                      width: sel ? 1.5 : 1,
                    ),
                  ),
                  child: Text(tag, style: TextStyle(fontSize: 12,
                      fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                      color: sel ? AppColors.riskHigh : AppColors.textMedium)),
                ),
              );
            }).toList(),
          ),
        ],
      ]),
    );
  }

  Widget _buildStep2() {
    final flowLabel = _totalMensesScore < 0.5 ? 'Spotting'
        : _totalMensesScore < 1.5 ? 'Light'
        : _totalMensesScore < 2.5 ? 'Medium' : 'Heavy';

    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Review & Save', style: TextStyle(fontSize: 20,
                fontWeight: FontWeight.w700, color: AppColors.textDark)),
            const SizedBox(height: 4),
            Text('Check your details before saving.',
                style: TextStyle(fontSize: 14, color: AppColors.textLight)),
            const SizedBox(height: 24),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.divider)),
              child: Column(children: [
                _PLReviewRow(label: 'Period length', value: '$_lengthOfMenses days', bold: true),
                Divider(height: 20, color: AppColors.divider),
                _PLReviewRow(label: 'Start date', value: _fmtShort(_startDate!), bold: true),
                Divider(height: 20, color: AppColors.divider),
                _PLReviewRow(label: 'End date', value: _fmtShort(_endDate!), bold: true),
                Divider(height: 20, color: AppColors.divider),
                _PLReviewRow(label: 'Average flow', value: flowLabel, bold: true),
                Divider(height: 20, color: AppColors.divider),
                _PLReviewRow(
                  label: 'Cycle regularity',
                  value: _cycleRegularity ?? 'Not set',
                  bold: true,
                  valueColor: _cycleRegularity == null
                      ? AppColors.textLight
                      : _cycleRegularity == 'Regular'
                          ? AppColors.riskLow : AppColors.riskHigh,
                ),
                Divider(height: 20, color: AppColors.divider),
                _PLReviewRow(
                  label: 'Unusual bleeding',
                  value: _unusualBleeding ? 'Yes' : 'No',
                  bold: true,
                  valueColor: _unusualBleeding ? AppColors.riskHigh : null,
                ),
              ]),
            ),

            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.06),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.primary.withOpacity(0.2)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.cloud_upload_outlined, size: 16, color: AppColors.primary),
                SizedBox(width: 10),
                Expanded(child: Text(
                  'Saving will store your cycle data and update your risk scores.',
                  style: TextStyle(fontSize: 12, color: AppColors.textMedium),
                )),
              ]),
            ),

            if (_submitError != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.riskHigh.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.riskHigh.withOpacity(0.3)),
                ),
                child: Row(children: [
                  const Icon(Icons.error_outline, size: 16, color: AppColors.riskHigh),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_submitError!,
                      style: const TextStyle(fontSize: 13, color: AppColors.riskHigh))),
                ]),
              ),
            ],
          ]),
        ),
      ),
      _PLTwoButtons(
        leftLabel: 'Back', rightLabel: 'Save Period',
        onLeft: () => setState(() => _step = 1),
        onRight: _submitting ? null : _save,
        loading: _submitting,
      ),
    ]);
  }

  Widget _buildResults() {
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.riskLow.withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.riskLow.withOpacity(0.3)),
              ),
              child: const Row(children: [
                Icon(Icons.check_circle_outline, size: 18, color: AppColors.riskLow),
                SizedBox(width: 10),
                Expanded(child: Text('Period saved successfully!',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600,
                        color: AppColors.riskLow))),
              ]),
            ),
            const SizedBox(height: 20),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.divider),
              ),
              child: Column(children: [
                _PLReviewRow(label: 'Period', value: _fmtShort(_startDate!), bold: true),
                Divider(height: 16, color: AppColors.divider),
                _PLReviewRow(label: 'Duration', value: '$_lengthOfMenses days', bold: true),
                Divider(height: 16, color: AppColors.divider),
                _PLReviewRow(
                  label: 'Unusual bleeding',
                  value: _unusualBleeding ? 'Yes' : 'No',
                  bold: true,
                  valueColor: _unusualBleeding ? AppColors.riskHigh : null,
                ),
              ]),
            ),
            const SizedBox(height: 24),

            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.surfaceWhite,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    const Icon(Icons.monitor_heart, color: AppColors.primary, size: 20),
                    const SizedBox(width: 8),
                    Text('Health Conditions Risk Status',
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700,
                            color: AppColors.textDark)),
                    const Spacer(),
                    if (_loadingRisks)
                      const SizedBox(width: 18, height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                  ]),
                  const SizedBox(height: 4),
                  Text(
                    _loadingRisks
                        ? 'Updating your cycle insights...'
                        : 'Based on your cycle and check-ins',
                    style: AppTextStyles.cardSubtitle.copyWith(fontSize: 11),
                  ),
                  const SizedBox(height: 14),

                  if (_loadingRisks)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(child: Column(children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Computing your risk predictions...',
                            style: TextStyle(fontSize: 13, color: AppColors.textMedium)),
                      ])),
                    )
                  else if (_diseaseRisks.isEmpty)
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Column(children: [
                        Icon(Icons.info_outline, size: 32, color: AppColors.textLight),
                        SizedBox(height: 8),
                        Text(
                          'Prediction accuracy improves with more cycles. '
                          'Log at least 1 completed cycle to get predictions.',
                          style: AppTextStyles.cardSubtitle,
                          textAlign: TextAlign.center,
                        ),
                      ]),
                    )
                  else ...[
                    RiskSummaryBanner(risks: _diseaseRisks),
                    const SizedBox(height: 12),
                    ..._diseaseRisks.map((risk) => DiseaseRiskCard(risk: risk)),
                  ],
                ],
              ),
            ),
          ]),
        ),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(24, 8, 24, MediaQuery.of(context).padding.bottom + 16),
        child: SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              elevation: 0,
            ),
            child: const Text('Done — View Calendar',
                style: TextStyle(color: Colors.white, fontSize: 16,
                    fontWeight: FontWeight.w600)),
          ),
        ),
      ),
    ]);
  }
}

// ══════════════════════════════════════════════════════════════════════════════
// Shared small components
// ══════════════════════════════════════════════════════════════════════════════

class _PLHeader extends StatelessWidget {
  final String title;
  const _PLHeader({this.title = 'Log Period'});
  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color(0xFF2E8B9A), Color(0xFF1A6B7A)],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Row(children: [
              GestureDetector(
                onTap: () => Navigator.pop(context),
                child: const Icon(Icons.arrow_back, color: Colors.white, size: 22),
              ),
              const SizedBox(width: 14),
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: TextStyle(fontSize: 20,
                    fontWeight: FontWeight.w700, color: Colors.white)),
                SizedBox(height: 2),
                Text('Track your menstrual cycle',
                    style: TextStyle(fontSize: 13, color: Colors.white70)),
              ]),
            ]),
          ),
        ),
      );
}

class _PLStepper extends StatelessWidget {
  final int current;
  const _PLStepper({required this.current});
  @override
  Widget build(BuildContext context) => Row(
        children: List.generate(7, (i) {
          if (i.isOdd) {
            final lineIndex = i ~/ 2;
            final active = current > lineIndex;
            return Expanded(child: Container(height: 1.5,
                color: active ? AppColors.primary : AppColors.cardBorder));
          }
          final step  = i ~/ 2;
          final done   = current > step;
          final active = current == step;
          return _PLStepCircle(step: step + 1, done: done, active: active);
        }),
      );
}

class _PLStepCircle extends StatelessWidget {
  final int step;
  final bool done, active;
  const _PLStepCircle({required this.step, required this.done, required this.active});
  @override
  Widget build(BuildContext context) {
    final bg = (done || active) ? AppColors.primary : AppColors.divider;
    final fg = (done || active) ? Colors.white : AppColors.textHint;
    return Container(
      width: 30, height: 30,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Center(child: done
          ? const Icon(Icons.check, size: 14, color: Colors.white)
          : Text('$step', style: TextStyle(fontSize: 12,
              fontWeight: FontWeight.w600, color: fg))),
    );
  }
}

class _PLDateCard extends StatelessWidget {
  final String label, placeholder;
  final String? value;
  final VoidCallback onTap;
  const _PLDateCard({required this.label, required this.placeholder,
      required this.value, required this.onTap});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.divider)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(fontSize: 13,
              fontWeight: FontWeight.w500, color: AppColors.textMedium)),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              decoration: BoxDecoration(
                  color: AppColors.surfaceWhite,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.cardBorder)),
              child: Row(children: [
                Icon(Icons.calendar_today_outlined, size: 16,
                    color: AppColors.textLight),
                const SizedBox(width: 10),
                Text(value ?? placeholder, style: TextStyle(fontSize: 14,
                    color: value != null
                        ? AppColors.textDark : AppColors.textHint)),
              ]),
            ),
          ),
        ]),
      );
}

class _RegularityOption extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _RegularityOption({required this.label, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            color: selected ? AppColors.primary.withOpacity(0.08) : AppColors.surfaceLight,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.divider,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Center(child: Text(label, style: TextStyle(fontSize: 14,
              fontWeight: FontWeight.w600,
              color: selected ? AppColors.primary : AppColors.textMedium))),
        ),
      );
}

class _PLReviewRow extends StatelessWidget {
  final String label, value;
  final bool bold;
  final Color? valueColor;
  const _PLReviewRow({required this.label, required this.value,
      this.bold = false, this.valueColor});
  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label, style: TextStyle(
              fontSize: 13, color: AppColors.textLight))),
          const SizedBox(width: 8),
          Text(value, style: TextStyle(fontSize: 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
              color: valueColor ?? AppColors.textDark)),
        ],
      );
}

class _PLTwoButtons extends StatelessWidget {
  final String leftLabel, rightLabel;
  final VoidCallback? onLeft, onRight;
  final bool loading;
  const _PLTwoButtons({required this.leftLabel, required this.rightLabel,
      required this.onLeft, required this.onRight, this.loading = false});
  @override
  Widget build(BuildContext context) => Container(
        padding: EdgeInsets.fromLTRB(16, 12, 16, MediaQuery.of(context).padding.bottom + 12),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            border: Border(top: BorderSide(color: AppColors.divider))),
        child: Row(children: [
          Expanded(
            child: OutlinedButton(
              onPressed: onLeft,
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 15),
                side: BorderSide(color: AppColors.cardBorder),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: Text(leftLabel, style: TextStyle(fontSize: 15,
                  fontWeight: FontWeight.w600, color: AppColors.textMedium)),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: ElevatedButton(
              onPressed: loading ? null : onRight,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                padding: const EdgeInsets.symmetric(vertical: 15),
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              child: loading
                  ? const SizedBox(width: 18, height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Text(rightLabel, style: const TextStyle(fontSize: 15,
                      fontWeight: FontWeight.w600, color: Colors.white)),
            ),
          ),
        ]),
      );
}

// ══════════════════════════════════════════════════════════════════════════════
// Calendar display widgets
// ══════════════════════════════════════════════════════════════════════════════

class _CalendarCell extends StatelessWidget {
  final DateTime date;
  final bool isPeriod, isPredicted, isFertile, isOvulation, isToday;

  const _CalendarCell({required this.date, required this.isPeriod,
      required this.isPredicted, required this.isFertile,
      required this.isOvulation, required this.isToday});

  @override
  Widget build(BuildContext context) {
    Color? bg;
    Color textColor = AppColors.textDark;
    bool hasDot = false;
    Color dotColor = Colors.transparent;

    if (isOvulation) {
      bg = const Color(0xFF9C27B0); textColor = Colors.white;
    } else if (isPeriod && !isPredicted) {
      bg = const Color(0xFFFF6B6B); textColor = Colors.white;
    } else if (isPredicted) {
      bg = const Color(0xFFFFB347).withOpacity(0.25);
      textColor = const Color(0xFFFF8C00);
      hasDot = true; dotColor = const Color(0xFFFFB347);
    } else if (isFertile) {
      bg = const Color(0xFF4CAF9A).withOpacity(0.15);
      textColor = const Color(0xFF2E8B7A);
    }

    return Container(
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: isToday ? Border.all(color: AppColors.primary, width: 1.5) : null,
      ),
      child: Stack(alignment: Alignment.center, children: [
        Text('${date.day}', style: TextStyle(fontSize: 12,
            fontWeight: isToday ? FontWeight.w700 : FontWeight.w400,
            color: textColor)),
        if (hasDot)
          Positioned(bottom: 3, child: Container(
            width: 4, height: 4,
            decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
          )),
      ]),
    );
  }
}

/// One of the 4 top stat cards (Cycles Logged / Avg. Cycle Length /
/// Avg. Period Length / Cycle Variability) — plain white card matching web.
class _StatTile extends StatelessWidget {
  final String value, label;
  const _StatTile({required this.value, required this.label});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(children: [
          Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800,
              color: AppColors.textDark)),
          const SizedBox(height: 4),
          Text(label, textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: AppColors.textMedium,
                  fontWeight: FontWeight.w600, height: 1.2)),
        ]),
      );
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  final bool dashed;
  const _LegendDot({required this.color, required this.label, this.dashed = false});

  @override
  Widget build(BuildContext context) =>
      Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 10, height: 10,
          decoration: BoxDecoration(
              color: dashed ? color.withOpacity(0.3) : color,
              shape: BoxShape.circle,
              border: dashed ? Border.all(color: color, width: 1.5) : null),
        ),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 11, color: AppColors.textMedium)),
      ]);
}

class _SectionCard extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const _SectionCard({required this.title, required this.children});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
            color: AppColors.surfaceWhite,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cardBorder)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700,
              color: AppColors.textDark)),
          const SizedBox(height: 14),
          ...children,
        ]),
      );
}

class _EventRow extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String title, subtitle, tag;
  final Color tagColor;

  const _EventRow({required this.color, required this.icon, required this.title,
      required this.subtitle, required this.tag, required this.tagColor});

  @override
  Widget build(BuildContext context) => Row(children: [
        Container(
          width: 36, height: 36,
          decoration: BoxDecoration(
              color: color.withOpacity(0.12), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: color, size: 18),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700,
              color: AppColors.textDark)),
          const SizedBox(height: 2),
          Text(subtitle, style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
        ])),
        if (tag.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
                color: tagColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(20)),
            child: Text(tag, style: TextStyle(fontSize: 11,
                fontWeight: FontWeight.w600, color: tagColor)),
          ),
      ]);
}

/// Recent-period card matching web's "Recent Periods" list: date range,
/// "N days · Cycle N" tag, a proportional bar sized to the real logged
/// mensesLength (there is no per-day intensity array in the history GET
/// response, so the bar is a single-color proportional fill rather than
/// fabricated per-day colors), and a "Cycle: N days" chip.
class _RecentPeriodCard extends StatelessWidget {
  final _PeriodEntry entry;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  const _RecentPeriodCard({required this.entry, this.onEdit, this.onDelete});

  @override
  Widget build(BuildContext context) {
    const months = ['Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'];
    final s = entry.startDate, e = entry.endDate;
    final label =
        '${months[s.month-1]} ${s.day} – ${months[e.month-1]} ${e.day}, ${e.year}';
    final tag = entry.cycleNumber != null
        ? '${entry.mensesLength} days · Cycle ${entry.cycleNumber}'
        : '${entry.mensesLength} days';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
          color: AppColors.surfaceWhite,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Expanded(child: Text(label, style: TextStyle(fontSize: 14.5,
              fontWeight: FontWeight.w800, color: AppColors.textDark))),
          Text(tag, style: TextStyle(fontSize: 12, color: AppColors.textMedium)),
          if (onEdit != null || onDelete != null)
            PopupMenuButton<String>(
              icon: Icon(Icons.more_vert, size: 20, color: AppColors.textMedium),
              padding: EdgeInsets.zero,
              onSelected: (v) {
                if (v == 'edit') onEdit?.call();
                if (v == 'delete') onDelete?.call();
              },
              itemBuilder: (_) => [
                if (onEdit != null)
                  const PopupMenuItem(value: 'edit', child: Text('Edit')),
                if (onDelete != null)
                  const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
        ]),
        const SizedBox(height: 12),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: SizedBox(
            height: 8,
            child: Row(children: List.generate(
              entry.mensesLength.clamp(1, 10),
              (i) => Expanded(
                child: Container(
                  margin: EdgeInsets.only(right: i < entry.mensesLength - 1 ? 2 : 0),
                  color: const Color(0xFFE0468B),
                ),
              ),
            )),
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
              color: AppColors.surfaceLight, borderRadius: BorderRadius.circular(20)),
          child: Text('Cycle: ${entry.cycleLength ?? entry.mensesLength} days',
              style: TextStyle(fontSize: 11.5, color: AppColors.textMedium,
                  fontWeight: FontWeight.w600)),
        ),
        if (entry.hasOvulationPeak) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.riskLow.withOpacity(0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Text('Ovulation Detected',
                style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600,
                    color: AppColors.riskLow)),
          ),
        ],
      ]),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _NavItem({required this.icon, required this.label,
      required this.onTap, this.active = false});
  @override
  Widget build(BuildContext context) => Expanded(
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Icon(icon, size: 22,
                  color: active ? AppColors.primary : AppColors.textMedium),
              const SizedBox(height: 3),
              Text(label, style: TextStyle(fontSize: 11,
                  color: active ? AppColors.primary : AppColors.textMedium,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400)),
            ]),
          ),
        ),
      );
}