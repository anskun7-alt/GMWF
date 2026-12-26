// lib/Pages/office/duty/my_tasks_panel.dart
//
// "My tasks" (user, 2026-12-08): one pop-up every role can open from its menu.
// The person sees today's tasks (every day / this week / this month), who
// assigned each one, ticks what is done, and is told that approved tasks decide
// the yearly increment. Same sheets, points and approval as My Duties
// (DutyStorageService / DutyRules); a tick is saved at once.

import 'package:flutter/material.dart';
import 'package:gmwf/services/finance_local_storage.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart' show DateFormat;

import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';
import 'my_tasks_month_views.dart';

/// Entry points and small rules of the My tasks pop-up.
class MyTasks {
  MyTasks._();

  static String dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

  /// The account record for a signed-in user id (desk headers only know the id).
  static Map<String, dynamic> userDataForId(String? userId) {
    final id = (userId ?? '').trim();
    if (id.isEmpty) return const {};
    try {
      final u = LocalStorageService.getLocalUserByUid(id) ??
          LocalStorageService.getLocalUserByEmail(id);
      if (u != null) return {...u, 'uid': u['uid'] ?? u['id'] ?? id};
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#user');
    }
    return {'uid': id};
  }

  /// The staff record of this account: the hand-made link first, then the
  /// same matches My Duties uses (id, then exact name).
  static Map<String, dynamic>? employeeFor(Map<String, dynamic> userData) {
    try {
      for (final k in ['linkedEmployeeId', 'employeeId']) {
        final id = userData[k]?.toString() ?? '';
        if (id.isEmpty) continue;
        final emp = FinanceLocalStorage.getEmployee(id);
        if (emp != null) return emp;
      }
      final uid = (userData['uid'] ?? userData['id'])?.toString().trim() ?? '';
      final name = (userData['name'] ?? userData['displayName'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      for (final v in FinanceLocalStorage.employeesBox.values) {
        if (v is! Map) continue;
        final m = Map<String, dynamic>.from(v);
        final empId = (m['id'] ?? m['localId'] ?? '').toString().trim();
        if (uid.isNotEmpty && (empId == uid || m['userId']?.toString() == uid)) {
          return m;
        }
        if (name.isNotEmpty &&
            (m['name'] ?? '').toString().trim().toLowerCase() == name) {
          return m;
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#employee');
    }
    return null;
  }

  /// The staff record for SALARY and attendance: only a sure link (the link
  /// made in Users, or the same id). Never by name: two people can share one.
  static Map<String, dynamic>? linkedEmployeeFor(Map<String, dynamic> userData) {
    try {
      for (final k in ['linkedEmployeeId', 'employeeId']) {
        final id = userData[k]?.toString() ?? '';
        if (id.isEmpty) continue;
        final emp = FinanceLocalStorage.getEmployee(id);
        if (emp != null) return emp;
      }
      final uid = (userData['uid'] ?? userData['id'])?.toString().trim() ?? '';
      if (uid.isEmpty) return null;
      final direct = FinanceLocalStorage.getEmployee(uid);
      if (direct != null) return direct;
      for (final v in FinanceLocalStorage.employeesBox.values) {
        if (v is Map && v['userId']?.toString() == uid) {
          return Map<String, dynamic>.from(v);
        }
      }
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#linked');
    }
    return null;
  }

  /// The id tasks are kept under; null when the account cannot be told apart.
  static String? taskOwnerId(Map<String, dynamic> userData,
      [Map<String, dynamic>? employee]) {
    final emp = employee ?? employeeFor(userData);
    final id = (emp?['id'] ??
            emp?['localId'] ??
            userData['employeeId'] ??
            userData['uid'] ??
            userData['id'] ??
            '')
        .toString()
        .trim();
    return id.isEmpty ? null : id;
  }

  /// Who gave the task, in words.
  static String assignerLabel(DutyItem? item) {
    if (item == null) return 'Standard task for your job';
    final name = (item.assignedByName ?? '').trim();
    if (name.isNotEmpty) return 'Assigned by $name';
    final by = item.assignedBy.trim();
    if (by.isEmpty || by == 'system') return 'Standard task for your job';
    try {
      final u = LocalStorageService.getLocalUserByUid(by);
      final n = (u?['name'] ?? u?['displayName'] ?? '').toString().trim();
      if (n.isNotEmpty) return 'Assigned by $n';
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#assigner');
    }
    return 'Assigned by your supervisor';
  }

  /// Display name of an account id (used when a task is assigned).
  static String? nameOfUser(String userId) {
    try {
      final u = LocalStorageService.getLocalUserByUid(userId);
      final n = (u?['name'] ?? u?['displayName'] ?? '').toString().trim();
      return n.isEmpty ? null : n;
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#name');
      return null;
    }
  }

  static const List<String> weekdayNames = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
  ];

  /// "Every day", "Every Friday", "Every month on day 5", "One day only".
  static String repeatLabel(DutyItem item) {
    if (item.durationType == DutyDurationType.oneDay) return 'One day only';
    switch (item.frequency) {
      case DutyFrequency.daily:
        return 'Every day';
      case DutyFrequency.weekly:
        return 'Every ${weekdayNames[((item.dueWeekday ?? 1) - 1).clamp(0, 6)]}';
      case DutyFrequency.monthly:
        return 'Every month on day ${item.dueDayOfMonth ?? 1}';
    }
  }

  /// Tasks of today not ticked yet (reads only; never makes a sheet).
  static Future<int> openCount(Map<String, dynamic> userData) async {
    try {
      final emp = employeeFor(userData);
      if (DutyRules.isTaskFreeEmployee(emp, accountRole: userData['role'])) return 0;
      final id = taskOwnerId(userData, emp);
      if (id == null) return 0;
      await DutyStorageService.ensureInitialized();
      final today = dayKey(DateTime.now());
      final sheet = await DutyStorageService.getDailySheet(id, today);
      final duties = await DutyStorageService.getAssignedDutiesForEmployee(
        id,
        jobTitle: (emp?['role'] ?? userData['role'])?.toString(),
      );
      if (sheet == null) {
        return duties
            .where((d) => d.isActiveOnDate(today) && !d.isOnTimeArrival)
            .length;
      }
      if (!sheet.isWorkingDay) return 0;
      final open = sheet.tasks
          .where((t) => !t.isOnTimeArrival && !t.claimedDone)
          .length;
      return open + DutyRules.tasksMissingFromSheet(sheet, duties).length;
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#count');
      return 0;
    }
  }

  /// Opens the pop-up.
  static Future<void> show(
    BuildContext context, {
    required Map<String, dynamic> userData,
  }) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => GmwfDialog(
        icon: GIcons.checklist,
        title: 'My tasks',
        subtitle: DateFormat('EEEE, dd-MM-yyyy').format(DateTime.now()),
        maxWidth: 560,
        bodyPadding: EdgeInsets.zero,
        body: MyTasksPanel(userData: userData),
        actions: [
          GmwfPrimaryButton(
            label: 'Done',
            icon: GIcons.checkCircle,
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  /// [show] for the account signed in on this device.
  static Future<void> showForActiveUser(BuildContext context) => show(context,
      userData: Map<String, dynamic>.from(LocalStorageService.getActiveUserData()));

  /// [show] for screens that only know the signed-in user's id.
  static Future<void> showForUserId(BuildContext context, String? userId) =>
      show(context, userData: userDataForId(userId));
}

/// One row inside a menu: "My tasks" with the count still open today.
class MyTasksMenuRow extends StatefulWidget {
  const MyTasksMenuRow({super.key, required this.userData, this.label = 'My tasks'});
  final Map<String, dynamic> userData;
  final String label;

  @override
  State<MyTasksMenuRow> createState() => _MyTasksMenuRowState();
}

class _MyTasksMenuRowState extends State<MyTasksMenuRow> {
  int _open = 0;

  @override
  void initState() {
    super.initState();
    MyTasks.openCount(widget.userData).then((n) {
      if (mounted && n != _open) setState(() => _open = n);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(
      children: [
        Icon(GIcons.checklist, size: 18, color: c.brand),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            widget.label,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary),
          ),
        ),
        if (_open > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            decoration: BoxDecoration(
                color: c.warning, borderRadius: BorderRadius.circular(8)),
            child: Text('$_open to do',
                style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: c.onBrand)),
          ),
      ],
    );
  }
}

/// The content of the pop-up (also usable inside a page).
class MyTasksPanel extends StatefulWidget {
  const MyTasksPanel({super.key, required this.userData, this.now});
  final Map<String, dynamic> userData;

  /// Fixed "today" for tests.
  final DateTime? now;

  @override
  State<MyTasksPanel> createState() => _MyTasksPanelState();
}

class _MyTasksPanelState extends State<MyTasksPanel> {
  bool _loading = true;
  bool _taskFree = false; // the Chairman: never has tasks
  String? _ownerId;
  DailyDutySheet? _sheet;
  Map<String, DutyItem> _items = const {};
  List<DutyItem> _allItems = const [];
  YearPerformanceSummary? _year;
  DateTime? _savedAt;
  int _tab = 0; // 0 today, 1 calendar, 2 attendance & salary

  DateTime get _today => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      await DutyStorageService.ensureInitialized();
      // Desk logins do not open the loans box at start; the task figures read it, and without
      // it "My tasks" failed with "Box not found" and stayed empty (2026-12-24).
      await LocalStorageService.ensureBoxOpen(LocalStorageService.financeLoansBox);
      final emp = MyTasks.employeeFor(widget.userData);
      if (DutyRules.isTaskFreeEmployee(emp, accountRole: widget.userData['role'])) {
        if (mounted) {
          setState(() {
            _taskFree = true;
            _loading = false;
          });
        }
        return;
      }
      final id = MyTasks.taskOwnerId(widget.userData, emp);
      if (id == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }
      final jobTitle =
          (emp?['role'] ?? widget.userData['role'] ?? 'General').toString();
      final sheet = await DutyStorageService.getOrCreateDailySheet(
        employeeId: id,
        branchId:
            (emp?['branchId'] ?? widget.userData['branchId'] ?? 'hq').toString(),
        date: MyTasks.dayKey(_today),
        jobTitle: jobTitle,
      );
      final duties = await DutyStorageService.getAssignedDutiesForEmployee(id,
          jobTitle: jobTitle);
      final yearSheets =
          await DutyStorageService.getSheetsForEmployeeYear(id, _today.year);
      final left =
          DateTime(_today.year, 12, 31).difference(_today).inDays.clamp(0, 365);
      final year = DutyRules.evaluateYearPerformance(
        sheets: yearSheets,
        currentSalary: 0,
        remainingWorkingDaysInYear: left,
      );
      if (!mounted) return;
      setState(() {
        _ownerId = id;
        _sheet = sheet;
        _allItems = duties;
        _items = {for (final d in duties) d.id: d};
        _year = year;
        _loading = false;
      });
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#load');
      if (mounted) setState(() => _loading = false);
    }
  }

  bool _locked(DutyTaskClaim t) =>
      (t.isOnTimeArrival && t.enteredBy == 'biometric_auto') ||
      t.status == DutyApprovalStatus.approved ||
      t.status == DutyApprovalStatus.partial;

  Future<void> _toggle(DutyTaskClaim task, bool done) async {
    final sheet = _sheet;
    if (sheet == null || _locked(task)) return;
    final actorId = (widget.userData['uid'] ??
            widget.userData['id'] ??
            sheet.employeeId)
        .toString();
    final updated = DutyRules.claimTask(
      sheet: sheet,
      dutyId: task.dutyId,
      done: done,
      actorId: actorId,
      actorRole: (widget.userData['role'] ?? 'staff').toString(),
    );
    setState(() {
      _sheet = updated;
      _savedAt = DateTime.now();
    });
    try {
      await DutyStorageService.saveDailySheet(updated);
    } catch (e, st) {
      logQuiet(e, st, 'my_tasks#save');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_loading) {
      return const SizedBox(
          height: 220, child: GmwfLoading(message: 'Loading your tasks…'));
    }
    if (_taskFree) {
      return const Padding(
        padding: EdgeInsets.all(Gsp.sp4),
        child: GmwfEmptyState(
          illustration: GEmptyIllustrationKind.activity,
          title: 'No tasks for the Chairman',
          message: 'The Chairman is never given tasks. Staff tasks are in Tasks › Team today and Approvals.',
        ),
      );
    }
    final sheet = _sheet;
    if (_ownerId == null || sheet == null) {
      return const Padding(
        padding: EdgeInsets.all(Gsp.sp4),
        child: GmwfEmptyState(
          illustration: GEmptyIllustrationKind.activity,
          title: 'No tasks to show',
          message:
              'This account is not linked to a staff record yet. Ask your manager to link it.',
        ),
      );
    }

    final narrow = MediaQuery.sizeOf(context).width < 480;
    final tabs = Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, 0),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: [
            const ButtonSegment(value: 0, label: Text('Today')),
            const ButtonSegment(value: 1, label: Text('Calendar')),
            ButtonSegment(value: 2, label: Text(narrow ? 'Attendance' : 'Attendance & salary')),
          ],
          selected: {_tab},
          onSelectionChanged: (s) => setState(() => _tab = s.first),
        ),
      ),
    );
    if (_tab == 1) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          tabs,
          MyTasksCalendarView(
            // New key after a tick so the month shows it.
            key: ValueKey('cal-${_savedAt?.millisecondsSinceEpoch ?? 0}'),
            ownerId: _ownerId!,
            duties: _allItems,
            today: _today,
          ),
        ],
      );
    }
    if (_tab == 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          tabs,
          MyAttendanceSalaryView(
            employee: MyTasks.linkedEmployeeFor(widget.userData),
            today: _today,
          ),
        ],
      );
    }

    final daily = <DutyTaskClaim>[];
    final weekly = <DutyTaskClaim>[];
    final monthly = <DutyTaskClaim>[];
    for (final t in sheet.tasks) {
      final item = _items[t.dutyId];
      final oneDay = item?.durationType == DutyDurationType.oneDay;
      switch (oneDay ? DutyFrequency.daily : (item?.frequency ?? DutyFrequency.daily)) {
        case DutyFrequency.daily:
          daily.add(t);
        case DutyFrequency.weekly:
          weekly.add(t);
        case DutyFrequency.monthly:
          monthly.add(t);
      }
    }

    // Weekly / monthly tasks that are not due today: shown so nobody is surprised.
    final tomorrow = DateTime(_today.year, _today.month, _today.day + 1);
    final weekEnd = DateTime(_today.year, _today.month,
        _today.day + (DateTime.sunday - _today.weekday));
    final monthEnd = DateTime(_today.year, _today.month + 1, 0);
    final laterWeek = <(DutyItem, DateTime)>[];
    final laterMonth = <(DutyItem, DateTime)>[];
    for (final d in _allItems) {
      if (d.durationType == DutyDurationType.oneDay ||
          d.frequency == DutyFrequency.daily) {
        continue;
      }
      final due = d.nextDueOnOrAfter(tomorrow);
      if (due == null) continue;
      if (d.frequency == DutyFrequency.weekly && !due.isAfter(weekEnd)) {
        laterWeek.add((d, due));
      } else if (d.frequency == DutyFrequency.monthly && !due.isAfter(monthEnd)) {
        laterMonth.add((d, due));
      }
    }

    final markable = sheet.tasks.where((t) => !t.isOnTimeArrival).toList();
    final done = markable.where((t) => t.claimedDone).length;
    final working = sheet.isWorkingDay;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _notice(c),
        tabs,
        Padding(
          padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, 0),
          child: _progress(c, done, markable.length),
        ),
        if (!working)
          Padding(
            padding: const EdgeInsets.all(Gsp.sp4),
            child: Text(
              'Today is not a working day for you (${sheet.attendanceStatus}). Nothing is counted today.',
              style: GText.body2(c.textSecondary),
            ),
          )
        else if (sheet.tasks.isEmpty && laterWeek.isEmpty && laterMonth.isEmpty)
          const Padding(
            padding: EdgeInsets.all(Gsp.sp4),
            child: GmwfEmptyState(
              illustration: GEmptyIllustrationKind.activity,
              title: 'No tasks for today',
              message: 'Tasks your supervisor assigns will show here.',
            ),
          )
        else ...[
          if (daily.isNotEmpty) _group(c, 'Today', GIcons.checklist, daily),
          if (weekly.isNotEmpty || laterWeek.isNotEmpty)
            _group(c, 'This week', GIcons.calendar, weekly, later: laterWeek),
          if (monthly.isNotEmpty || laterMonth.isNotEmpty)
            _group(c, 'This month', GIcons.calendar, monthly, later: laterMonth),
        ],
        const SizedBox(height: Gsp.sp3),
      ],
    );
  }

  Widget _notice(GComfortColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
      color: c.infoBg,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(GIcons.info, size: 18, color: c.info),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'These are your tasks. Tick each one when it is done. '
                  'Your supervisor checks them, and the approved tasks decide your yearly increment.',
                  style: GText.caption(c.textPrimary),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Text(
                    'یہ آپ کے کام ہیں۔ جو کام مکمل ہو جائے اس پر نشان لگائیں۔ منظور شدہ کام آپ کے سالانہ اضافے کا فیصلہ کرتے ہیں۔',
                    textDirection: TextDirection.rtl,
                    style: GText.urdu(c.textSecondary, size: 13),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _progress(GComfortColors c, int done, int total) {
    final y = _year;
    final saved = _savedAt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                total == 0 ? 'Nothing to tick today' : '$done of $total ticked today',
                style: GText.body2Bold(c.textPrimary),
              ),
            ),
            if (saved != null)
              OfficeErpChip('Saved ${DateFormat('hh:mm a').format(saved)}',
                  color: c.success, icon: GIcons.checkCircle),
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: total == 0 ? 0 : done / total,
            minHeight: 6,
            backgroundColor: c.surfaceSunken,
            color: c.success,
          ),
        ),
        if (y != null && y.possiblePoints > 0) ...[
          const SizedBox(height: 6),
          Text(
            'This year so far: ${y.performancePercent.toStringAsFixed(1)}% approved'
            ' · increment at this pace: +${y.currentIncrementPercent.toStringAsFixed(0)}%',
            style: GText.caption(c.textSecondary),
          ),
        ],
      ],
    );
  }

  Widget _group(
    GComfortColors c,
    String title,
    IconData icon,
    List<DutyTaskClaim> tasks, {
    List<(DutyItem, DateTime)> later = const [],
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp4, Gsp.sp4, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: c.textMuted),
              const SizedBox(width: 6),
              Text(title.toUpperCase(),
                  style: GText.caption(c.textMuted)
                      .copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.6)),
              const SizedBox(width: 6),
              Text('${tasks.length + later.length}',
                  style: GText.caption(c.textMuted)),
            ],
          ),
          const SizedBox(height: Gsp.sp2),
          for (final t in tasks) _taskRow(c, t),
          for (final (d, due) in later) _laterRow(c, d, due),
        ],
      ),
    );
  }

  (String, Color) _status(GComfortColors c, DutyTaskClaim t) {
    switch (t.status) {
      case DutyApprovalStatus.approved:
        return ('Approved', c.success);
      case DutyApprovalStatus.partial:
        return ('Partly approved', c.warning);
      case DutyApprovalStatus.rejected:
        return ('Not accepted', c.danger);
      case DutyApprovalStatus.revoked:
        return ('Taken back', c.danger);
      case DutyApprovalStatus.pending:
        return t.claimedDone
            ? ('Waiting for review', c.info)
            : ('Not done yet', c.textSecondary);
    }
  }

  Widget _taskRow(GComfortColors c, DutyTaskClaim t) {
    final item = _items[t.dutyId];
    final auto = t.isOnTimeArrival && t.enteredBy == 'biometric_auto';
    final locked = _locked(t);
    final (label, tone) = _status(c, t);
    final hasUrdu = t.dutyTitleUr.trim().isNotEmpty && t.dutyTitleUr != t.dutyTitleEn;
    // Each task is an equal share of the day's 100 points.
    final share = _sheet?.taskShare ?? 0.0;
    final pts = share == share.roundToDouble() ? share.toStringAsFixed(0) : share.toStringAsFixed(1);
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp2),
      child: Material(
        color: t.claimedDone ? c.successBg : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: OfficeErp.radius,
          side: BorderSide(color: t.claimedDone ? c.success.withValues(alpha: 0.4) : c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: locked ? null : () => _toggle(t, !t.claimedDone),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp2),
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: locked
                        ? Icon(t.claimedDone ? GIcons.checkCircle : GIcons.lock,
                            color: t.claimedDone ? c.success : c.textMuted)
                        : Checkbox(
                            value: t.claimedDone,
                            onChanged: (v) => _toggle(t, v ?? false),
                          ),
                  ),
                  const SizedBox(width: Gsp.sp1),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(t.dutyTitleEn, style: GText.body2Bold(c.textPrimary)),
                        if (hasUrdu)
                          Text(t.dutyTitleUr,
                              textDirection: TextDirection.rtl,
                              style: GText.urdu(c.textSecondary, size: 13)),
                        const SizedBox(height: 2),
                        Text(
                          auto
                              ? 'Filled in from the attendance machine · $pts points'
                              : '${MyTasks.assignerLabel(item)} · $pts points'
                                  '${item != null && item.durationType == DutyDurationType.oneDay ? ' · today only' : ''}',
                          style: GText.caption(c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  OfficeErpChip(label, color: tone),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _laterRow(GComfortColors c, DutyItem d, DateTime due) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp2),
      child: Container(
        constraints: const BoxConstraints(minHeight: 48),
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: OfficeErp.radius,
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            Icon(GIcons.time, size: 18, color: c.textMuted),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(d.titleEn, style: GText.body2(c.textPrimary)),
                  Text(MyTasks.assignerLabel(d), style: GText.caption(c.textSecondary)),
                ],
              ),
            ),
            const SizedBox(width: Gsp.sp2),
            OfficeErpChip('Due ${DateFormat('EEE, dd-MM').format(due)}',
                color: c.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// A labelled "My tasks" button for headers and settings (signed-in account).
class MyTasksButton extends StatelessWidget {
  const MyTasksButton({super.key, this.label = 'My tasks'});
  final String label;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () => MyTasks.showForActiveUser(context),
      icon: const Icon(GIcons.checklist, size: 16),
      label: Text(label),
    );
  }
}