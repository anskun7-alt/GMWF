// lib/Pages/office/duty/my_tasks_month_views.dart
//
// My tasks › Calendar and My tasks › Attendance & salary (user, 2026-12-08).
// Read-only: only today's tasks can be ticked (the Today tab). A missed past
// day is added only by a supervisor / management from Duty Management.
// Salary uses the payroll figures (FinanceLocalStorage.getPayrollAttendanceSummary,
// day 1 to today) and is hidden until the person presses Show.

import 'package:flutter/material.dart';
import 'package:gmwf/services/finance_local_storage.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart' show GmwfIconTile;
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;

import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';

/// What one calendar day says about a person's tasks.
enum TaskDayKind { future, off, none, allDone, someLeft, notMarked }

class TaskDayState {
  const TaskDayState(this.kind, this.done, this.total);
  final TaskDayKind kind;
  final int done, total;
  int get left => total - done;
}

class MyTaskDays {
  MyTaskDays._();

  static String key(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  /// Done / remaining of [day]. A past day without a sheet counts the tasks
  /// that were due that day as not marked. Future days never show tasks.
  static TaskDayState stateOf({
    required DateTime day,
    required DateTime today,
    required DailyDutySheet? sheet,
    required List<DutyItem> duties,
  }) {
    final d = DateTime(day.year, day.month, day.day);
    final t = DateTime(today.year, today.month, today.day);
    if (d.isAfter(t)) return const TaskDayState(TaskDayKind.future, 0, 0);
    if (sheet != null) {
      if (!sheet.isWorkingDay) return const TaskDayState(TaskDayKind.off, 0, 0);
      final mark = sheet.tasks.where((x) => !x.isOnTimeArrival).toList();
      final done = mark.where((x) => x.claimedDone).length;
      return _kind(done, mark.length);
    }
    if (d.weekday == DateTime.sunday) {
      return const TaskDayState(TaskDayKind.off, 0, 0);
    }
    final k = key(d);
    final due = duties.where((x) {
      if (x.isOnTimeArrival) return false;
      // A task assigned later was not due on an earlier day.
      final a = x.assignedAt;
      if (d.isBefore(DateTime(a.year, a.month, a.day))) return false;
      return x.isActiveOnDate(k);
    }).length;
    return _kind(0, due);
  }

  static TaskDayState _kind(int done, int total) {
    if (total == 0) return const TaskDayState(TaskDayKind.none, 0, 0);
    if (done >= total) return TaskDayState(TaskDayKind.allDone, done, total);
    if (done == 0) return TaskDayState(TaskDayKind.notMarked, 0, total);
    return TaskDayState(TaskDayKind.someLeft, done, total);
  }
}

Widget _legend(GComfortColors c, String label, Color tone) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(color: tone, borderRadius: BorderRadius.circular(3)),
        ),
        const SizedBox(width: 5),
        Text(label, style: GText.caption(c.textSecondary)),
      ],
    );

// ── Calendar of tasks ────────────────────────────────────────────────────────

class MyTasksCalendarView extends StatefulWidget {
  const MyTasksCalendarView({
    super.key,
    required this.ownerId,
    required this.duties,
    required this.today,
  });
  final String ownerId;
  final List<DutyItem> duties;
  final DateTime today;

  @override
  State<MyTasksCalendarView> createState() => _MyTasksCalendarViewState();
}

class _MyTasksCalendarViewState extends State<MyTasksCalendarView> {
  late DateTime _month = DateTime(widget.today.year, widget.today.month);
  late DateTime _picked =
      DateTime(widget.today.year, widget.today.month, widget.today.day);
  final Map<String, DailyDutySheet> _sheets = {};
  final Set<int> _loadedYears = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadYear(_month.year);
  }

  Future<void> _loadYear(int year) async {
    if (_loadedYears.contains(year)) return;
    _loadedYears.add(year);
    try {
      final list =
          await DutyStorageService.getSheetsForEmployeeYear(widget.ownerId, year);
      for (final s in list) {
        _sheets[s.date] = s;
      }
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#calendar');
    }
    if (mounted) setState(() => _loading = false);
  }

  TaskDayState _state(DateTime d) => MyTaskDays.stateOf(
        day: d,
        today: widget.today,
        sheet: _sheets[MyTaskDays.key(d)],
        duties: widget.duties,
      );

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_loading) {
      return const SizedBox(
          height: 220, child: GmwfLoading(message: 'Loading your month…'));
    }
    var doneDays = 0, leftDays = 0;
    final last = DateTime(_month.year, _month.month + 1, 0).day;
    for (var d = 1; d <= last; d++) {
      final s = _state(DateTime(_month.year, _month.month, d));
      if (s.kind == TaskDayKind.allDone) doneDays++;
      if (s.kind == TaskDayKind.someLeft || s.kind == TaskDayKind.notMarked) {
        leftDays++;
      }
    }
    return Padding(
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(spacing: Gsp.sp2, runSpacing: 6, children: [
            OfficeErpChip('$doneDays days all done',
                color: c.success, icon: GIcons.checkCircle),
            OfficeErpChip('$leftDays days with tasks left',
                color: leftDays > 0 ? c.danger : c.textSecondary),
          ]),
          const SizedBox(height: Gsp.sp2),
          GmwfMonthGrid(
            month: _month,
            first: DateTime(widget.today.year - 1, 1, 1),
            last: DateTime(widget.today.year, widget.today.month + 1, 0),
            today: widget.today,
            start: _picked,
            maxCellHeight: 44,
            onMonth: (m) {
              setState(() => _month = DateTime(m.year, m.month));
              _loadYear(m.year);
            },
            onTap: (d) => setState(() => _picked = d),
            dayLook: (d) {
              final s = _state(d);
              switch (s.kind) {
                case TaskDayKind.allDone:
                  return GmwfDayLook(fill: c.successBg, dot: c.success, status: 'All done');
                case TaskDayKind.someLeft:
                  return GmwfDayLook(
                      fill: c.warningBg, dot: c.warning, status: '${s.left} left');
                case TaskDayKind.notMarked:
                  return GmwfDayLook(
                      fill: c.dangerBg, dot: c.danger, status: 'Not marked');
                case TaskDayKind.off:
                  return const GmwfDayLook(faded: true, status: 'Day off');
                case TaskDayKind.none:
                case TaskDayKind.future:
                  return null;
              }
            },
          ),
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: Gsp.sp3, runSpacing: 4, children: [
            _legend(c, 'All done', c.success),
            _legend(c, 'Some left', c.warning),
            _legend(c, 'Not marked', c.danger),
          ]),
          const SizedBox(height: Gsp.sp3),
          _dayCard(c),
        ],
      ),
    );
  }

  Widget _dayCard(GComfortColors c) {
    final s = _state(_picked);
    final sheet = _sheets[MyTaskDays.key(_picked)];
    final isToday = MyTaskDays.key(_picked) == MyTaskDays.key(widget.today);
    final title = DateFormat('EEEE, dd-MM-yyyy').format(_picked);

    final rows = <Widget>[];
    if (s.kind == TaskDayKind.future) {
      rows.add(Text('Future days cannot be marked. Tasks show on their own day.',
          style: GText.body2(c.textSecondary)));
    } else if (s.kind == TaskDayKind.off) {
      rows.add(Text('Day off / leave / holiday. Nothing is counted.',
          style: GText.body2(c.textSecondary)));
    } else if (s.kind == TaskDayKind.none) {
      rows.add(Text('No tasks were due on this day.',
          style: GText.body2(c.textSecondary)));
    } else if (sheet != null) {
      for (final t in sheet.tasks.where((x) => !x.isOnTimeArrival)) {
        final approved = t.status == DutyApprovalStatus.approved ||
            t.status == DutyApprovalStatus.partial;
        final rejected = t.status == DutyApprovalStatus.rejected ||
            t.status == DutyApprovalStatus.revoked;
        rows.add(_taskLine(
          c,
          t.dutyTitleEn,
          t.claimedDone,
          !t.claimedDone
              ? 'Not done'
              : approved
                  ? 'Done · approved'
                  : rejected
                      ? 'Done · not accepted'
                      : 'Done · waiting for review',
        ));
      }
    } else {
      final k = MyTaskDays.key(_picked);
      for (final d in widget.duties) {
        if (d.isOnTimeArrival || !d.isActiveOnDate(k)) continue;
        final a = d.assignedAt;
        if (_picked.isBefore(DateTime(a.year, a.month, a.day))) continue;
        rows.add(_taskLine(c, d.titleEn, false, 'Not marked'));
      }
    }

    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text(title, style: GText.body2Bold(c.textPrimary))),
            if (s.total > 0)
              OfficeErpChip('${s.done} done · ${s.left} left',
                  color: s.left == 0 ? c.success : c.warning),
          ]),
          const SizedBox(height: Gsp.sp2),
          ...rows,
          if (!isToday && s.left > 0) ...[
            const SizedBox(height: Gsp.sp2),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(GIcons.lock, size: 14, color: c.textMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'A past day cannot be ticked here. If a task was really done, ask your supervisor or management to add it.',
                  style: GText.caption(c.textSecondary),
                ),
              ),
            ]),
          ],
          if (isToday && s.left > 0) ...[
            const SizedBox(height: Gsp.sp2),
            Text('Tick today\'s tasks on the Today tab.',
                style: GText.caption(c.textSecondary)),
          ],
        ],
      ),
    );
  }

  Widget _taskLine(GComfortColors c, String title, bool done, String note) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Icon(done ? GIcons.checkCircle : GIcons.time,
              size: 16, color: done ? c.success : c.danger),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Text(title, style: GText.body2(c.textPrimary))),
          const SizedBox(width: Gsp.sp2),
          Text(note, style: GText.caption(done ? c.textSecondary : c.danger)),
        ]),
      );
}

// ── Attendance, leave and this month's salary ────────────────────────────────

class MyAttendanceSalaryView extends StatefulWidget {
  const MyAttendanceSalaryView({super.key, required this.employee, required this.today});
  final Map<String, dynamic>? employee;
  final DateTime today;

  @override
  State<MyAttendanceSalaryView> createState() => _MyAttendanceSalaryViewState();
}

class _MyAttendanceSalaryViewState extends State<MyAttendanceSalaryView> {
  late DateTime _month = DateTime(widget.today.year, widget.today.month);
  Map<String, dynamic>? _summary;
  YearPerformanceSummary? _year;
  bool _loading = true;
  bool _showSalary = false; // hidden until the person asks
  DateTime? _picked;

  String get _empId =>
      (widget.employee?['id'] ?? widget.employee?['localId'] ?? '').toString();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    await Future<void>.delayed(Duration.zero); // let the loader paint first
    Map<String, dynamic>? s;
    try {
      if (_empId.isNotEmpty) {
        s = FinanceLocalStorage.getPayrollAttendanceSummary(
            _empId, DateFormat('yyyy-MM').format(_month));
      }
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#attendance');
    }
    if (mounted) {
      setState(() {
        _summary = s;
        _loading = false;
      });
    }
    // This year's task score → the increment it would give (user, 2026-12-08:
    // "the potential increment will be based on the user's performance").
    // Read after the card shows, so the attendance never waits for it.
    if (_year == null && !_yearLoading) _loadYear();
  }

  bool _yearLoading = false;

  Future<void> _loadYear() async {
    if (_empId.isEmpty) return;
    _yearLoading = true;
    YearPerformanceSummary? year;
    try {
      final sheets = await DutyStorageService.getSheetsForEmployeeYear(_empId, widget.today.year);
      year = DutyRules.evaluateYearPerformance(sheets: sheets, currentSalary: _baseSalary());
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#year_score');
    }
    _yearLoading = false;
    if (mounted) setState(() => _year = year);
  }

  /// Base salary in force today (salary trail), 0 when none is saved.
  double _baseSalary() {
    try {
      final emp = widget.employee;
      if (emp != null) return FinanceLocalStorage.currentSalaryOf(Map<String, dynamic>.from(emp));
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#base_salary');
    }
    return 0.0;
  }

  Map<String, dynamic>? _day(DateTime d) {
    final ds = _summary?['dailyStatus'];
    if (ds is! Map || d.year != _month.year || d.month != _month.month) return null;
    final v = ds[d.day];
    return v is Map ? Map<String, dynamic>.from(v) : null;
  }

  /// Plain word and colour for one day.
  (String, Color)? _look(GComfortColors c, Map<String, dynamic>? day) {
    if (day == null || day['isFuture'] == true) return null;
    final status = (day['status'] ?? '').toString();
    final leave = (day['leaveType'] ?? '').toString();
    if (day['isHoliday'] == true && status != 'present' && status != 'late') {
      return ('Holiday', c.info);
    }
    switch (status) {
      case 'present':
      case 'overtime':
        return ('On time', c.success);
      case 'late':
        return ('Late', c.warning);
      case 'half_day':
      case 'half day':
        return ('Half day', c.warning);
      case 'absent':
        return ('Absent', c.danger);
      case 'leave':
        return leave == 'unpaid'
            ? ('Unpaid leave', c.danger)
            : ('Paid leave${leave.isEmpty ? '' : ' ($leave)'}', c.info);
      case 'holiday':
        return ('Holiday', c.info);
      case 'off':
        return ('Day off', c.textMuted);
      case 'unmarked':
        return ('Not marked', c.danger);
    }
    return (status, c.textSecondary);
  }

  String _n(num? v) {
    final d = (v ?? 0).toDouble();
    return d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (widget.employee == null || _empId.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(Gsp.sp4),
        child: Text(
          'Your staff record is not on this device, so attendance and salary cannot be shown here. Ask your manager to link your account to your staff record.',
          style: GText.body2(c.textSecondary),
        ),
      );
    }
    if (_loading) {
      return const SizedBox(
          height: 220, child: GmwfLoading(message: 'Loading your attendance…'));
    }
    final s = _summary ?? const {};
    final picked = _picked;
    final pickedLook = picked == null ? null : _look(c, _day(picked));
    final pickedDay = picked == null ? null : _day(picked);
    return Padding(
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(spacing: Gsp.sp2, runSpacing: 6, children: [
            OfficeErpChip('On time ${_n(s['presentDays'] as num?)}', color: c.success),
            OfficeErpChip('Late ${_n(s['lateDays'] as num?)}', color: c.warning),
            OfficeErpChip('Absent ${_n(s['absentDays'] as num?)}', color: c.danger),
            OfficeErpChip('Paid leave ${_n(s['paidLeaves'] as num?)}', color: c.info),
            OfficeErpChip('Unpaid leave ${_n(s['unpaidLeaves'] as num?)}', color: c.danger),
            OfficeErpChip('Holidays ${_n(s['holidayCount'] as num?)}', color: c.info),
            OfficeErpChip('Not marked ${_n(s['unmarkedDays'] as num?)}',
                color: ((s['unmarkedDays'] as num?) ?? 0) > 0 ? c.danger : c.textSecondary),
          ]),
          const SizedBox(height: Gsp.sp2),
          GmwfMonthGrid(
            month: _month,
            first: DateTime(widget.today.year - 1, 1, 1),
            last: DateTime(widget.today.year, widget.today.month + 1, 0),
            today: widget.today,
            start: picked,
            maxCellHeight: 44,
            onMonth: (m) {
              _month = DateTime(m.year, m.month);
              _picked = null;
              _load();
            },
            onTap: (d) => setState(() => _picked = d),
            dayLook: (d) {
              final l = _look(c, _day(d));
              if (l == null) return null;
              final (word, tone) = l;
              if (word == 'Day off') return const GmwfDayLook(faded: true, status: 'Day off');
              return GmwfDayLook(
                fill: tone.withValues(alpha: 0.12),
                dot: tone,
                status: word,
              );
            },
          ),
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: Gsp.sp3, runSpacing: 4, children: [
            _legend(c, 'On time', c.success),
            _legend(c, 'Late / half day', c.warning),
            _legend(c, 'Absent / unpaid / not marked', c.danger),
            _legend(c, 'Paid leave / holiday', c.info),
          ]),
          if (picked != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(
              '${DateFormat('EEEE, dd-MM-yyyy').format(picked)}: '
              '${pickedLook?.$1 ?? 'Nothing recorded'}'
              '${(pickedDay?['checkInTime'] ?? '').toString().isNotEmpty ? ' · in ${pickedDay!['checkInTime']}' : ''}'
              '${(pickedDay?['checkOutTime'] ?? '').toString().isNotEmpty ? ' · out ${pickedDay!['checkOutTime']}' : ''}',
              style: GText.body2(c.textPrimary),
            ),
          ],
          const SizedBox(height: Gsp.sp3),
          _salaryCard(c, s),
        ],
      ),
    );
  }

  /// Potential increment from this year's task score (same tiers as Year progress:
  /// 90–95% = 10% … 100% = 20%; below 90% = none; never a decrease).
  Widget _incrementBox(GComfortColors c, YearPerformanceSummary? y, double base, bool shown, NumberFormat fmt) {
    final has = y != null && y.hasData;
    final pct = has ? y.currentIncrementPercent : 0.0;
    final score = has ? y.performancePercent : 0.0;
    final add = base * pct / 100;
    final tone = !has ? c.textMuted : (pct > 0 ? c.success : c.warning);

    final String headline;
    if (y == null && _yearLoading) {
      headline = 'Working out your task score…';
    } else if (!has) {
      headline = 'No approved tasks yet this year';
    } else if (pct > 0) {
      headline = shown
          ? '+${pct.toStringAsFixed(0)}%  ·  +Rs ${fmt.format(add)} a month'
          : '+${pct.toStringAsFixed(0)}%  ·  +Rs •••••';
    } else {
      headline = 'No increment at this score';
    }
    final next = has ? y.nextTier : null;
    final detail = !has
        ? 'Tick your tasks every day; once they are approved, your score and increment show here.'
        : 'Your task score this year: ${score.toStringAsFixed(1)}%'
            '${next != null ? ' · reach ${next.requiredPercent.toStringAsFixed(0)}% for ${next.incrementPercent.toStringAsFixed(0)}%' : ' · highest step reached'}'
            '${shown && pct > 0 && base > 0 ? ' · new salary Rs ${fmt.format(base + add)}' : ''}';

    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.06),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: tone.withValues(alpha: 0.25)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GmwfIconTile(icon: GIcons.trendUp, tone: tone, size: 32),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('POTENTIAL INCREMENT · BASED ON YOUR PERFORMANCE', style: GText.overline(c.textMuted)),
            const SizedBox(height: 2),
            Text(headline, style: GText.body2Bold(has ? tone : c.textSecondary)),
            const SizedBox(height: 2),
            Text(detail, style: GText.caption(c.textSecondary)),
            if (has) ...[
              const SizedBox(height: Gsp.sp2),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: (score / 100).clamp(0.0, 1.0),
                  minHeight: 5,
                  backgroundColor: c.surfaceSunken,
                  valueColor: AlwaysStoppedAnimation(tone),
                ),
              ),
            ],
          ]),
        ),
      ]),
    );
  }

  Widget _salaryCard(GComfortColors c, Map<String, dynamic> s) {
    final fmt = NumberFormat('#,##0');
    double v(String k) => (s[k] as num?)?.toDouble() ?? 0.0;
    final earned = v('baseSalaryEarned');
    final deductions = v('absenceDeductions');
    final extra = v('holidayBonus') + v('sundayOvertimeBonus');
    final soFar = earned + extra - deductions;
    final isThisMonth =
        _month.year == widget.today.year && _month.month == widget.today.month;
    final lastDay = isThisMonth
        ? widget.today.day
        : DateTime(_month.year, _month.month + 1, 0).day;
    final range = '1 to $lastDay ${DateFormat('MMMM yyyy').format(_month)}';

    // Base salary in force today (salary trail; user, 2026-12-08: "show the base
    // salary they currently have").
    final base = _baseSalary();
    final shown = _showSalary;
    final year = _year;
    String money(double v) => shown ? 'Rs ${fmt.format(v)}' : 'Rs •••••';
    final progress = base > 0 ? (soFar / base).clamp(0.0, 1.0) : 0.0;

    Widget tile(String label, String value, String note, {Color? tone, bool hero = false}) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
            decoration: BoxDecoration(
              color: hero ? c.brand.withValues(alpha: 0.08) : c.surfaceSunken,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: hero ? c.brand.withValues(alpha: 0.25) : c.border),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(label.toUpperCase(), style: GText.overline(c.textMuted)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(value, style: GText.h3(shown ? (tone ?? c.textPrimary) : c.textMuted)),
              ),
              const SizedBox(height: 2),
              Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
            ]),
          ),
        );

    Widget line(String label, String value, {Color? tone}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(label, style: GText.body2(c.textSecondary))),
            Text(value, style: GText.body2Bold(tone ?? c.textPrimary)),
          ]),
        );

    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header: icon tile, title + days counted, Show / Hide.
          Row(children: [
            GmwfIconTile(icon: GIcons.salary, tone: c.brand, size: 36),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('My salary', style: GText.body2Bold(c.textPrimary)),
                Text(range, style: GText.caption(c.textSecondary)),
              ]),
            ),
            OutlinedButton.icon(
              onPressed: () => setState(() => _showSalary = !_showSalary),
              icon: Icon(shown ? GIcons.visibilityOff : GIcons.visibility, size: 16),
              label: Text(shown ? 'Hide' : 'Show'),
            ),
          ]),
          const SizedBox(height: Gsp.sp3),
          // Two figures side by side: the monthly base and what is earned so far.
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            tile('Base salary', base > 0 ? money(base) : 'Not saved', 'per month'),
            const SizedBox(width: Gsp.sp2),
            tile('So far this month', money(soFar),
                isThisMonth ? "from this month's attendance" : "from that month's attendance",
                tone: c.brand, hero: true),
          ]),
          const SizedBox(height: Gsp.sp2),
          _incrementBox(c, year, base, shown, fmt),
          if (shown && base > 0) ...[
            const SizedBox(height: Gsp.sp2),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 6,
                backgroundColor: c.surfaceSunken,
                valueColor: AlwaysStoppedAnimation(c.brand),
              ),
            ),
            const SizedBox(height: 4),
            Text('${(progress * 100).toStringAsFixed(0)}% of the base salary earned so far',
                style: GText.caption(c.textSecondary)),
          ],
          if (shown) ...[
            const SizedBox(height: Gsp.sp2),
            line('Earned for the days so far', 'Rs ${fmt.format(earned)}'),
            if (deductions > 0)
              line('Taken off (absent / unpaid leave / late)', '− Rs ${fmt.format(deductions)}', tone: c.danger),
            if (extra > 0)
              line('Extra (holiday or Sunday work)', '+ Rs ${fmt.format(extra)}', tone: c.success),
            const SizedBox(height: 4),
            Text(
              'Counted day by day from the 1st. Loan instalments and other month-end items are taken off at payroll.',
              style: GText.caption(c.textMuted),
            ),
          ],
          Divider(height: Gsp.sp4, color: c.border),
          // What each figure is based on (user, 2026-12-08).
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(GIcons.info, size: 14, color: c.textMuted),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(
                  "This month's salary is worked out from this month's attendance. "
                  'The increment is worked out from your performance: the tasks approved this year.',
                  style: GText.caption(c.textSecondary),
                ),
                const SizedBox(height: 2),
                Text(
                  'اس مہینے کی تنخواہ اس مہینے کی حاضری سے بنتی ہے۔ '
                  'سالانہ اضافہ آپ کی کارکردگی، یعنی اس سال منظور شدہ کاموں سے طے ہوتا ہے۔',
                  textDirection: TextDirection.rtl,
                  textAlign: TextAlign.right,
                  style: GText.urdu(c.textSecondary, size: 13),
                ),
              ]),
            ),
          ]),
          const SizedBox(height: Gsp.sp2),
          // Privacy note: English and Urdu on their own lines (the mixed line wrapped badly).
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(GIcons.lock, size: 14, color: c.textMuted),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('Only you and upper management can see your salary.',
                    style: GText.caption(c.textSecondary)),
                const SizedBox(height: 2),
                Text(
                  'آپ کی تنخواہ صرف آپ اور اعلیٰ انتظامیہ دیکھ سکتے ہیں۔',
                  textDirection: TextDirection.rtl,
                  textAlign: TextAlign.right,
                  style: GText.urdu(c.textSecondary, size: 13),
                ),
              ]),
            ),
          ]),
        ],
      ),
    );
  }
}
