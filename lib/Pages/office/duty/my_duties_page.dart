// lib/Pages/office/duty/my_duties_page.dart
//
// Office ERP look (2026-12-02): OfficeErpPage (no own title bar inside the
// executive shell), slim stat strip, dense checklist table. Colours from the
// theme only (context.comfort). Behaviour unchanged.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';

import '../../../services/finance_local_storage.dart';
import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';
import 'employee_duty_tab.dart' show DutyMiniTable;
import 'my_tasks_panel.dart' show MyTasksPanel;

/// Employee-facing "My Duties" screen where every logged-in user can:
/// - See the salary-deduction warning for unmarked tasks
/// - View today's active duties (permanent, temporary, one-day)
/// - See auto-calculated On-Time Arrival status from biometric attendance
/// - Mark their completed duties and submit
/// - View their performance %, % drop, current vs. potential next-year salary
///   side-by-side, and most missed / not-marked tasks.
class MyDutiesPage extends StatefulWidget {
  final Map<String, dynamic> userData;

  /// Inside the Tasks screen (user, 2026-12-08: My Duties and Duties &
  /// Increments are one screen): no page header of its own; the content as
  /// separate cards, with today's tasks in the shared My tasks panel.
  final bool embedded;

  const MyDutiesPage({super.key, required this.userData, this.embedded = false});

  @override
  State<MyDutiesPage> createState() => _MyDutiesPageState();
}

class _MyDutiesPageState extends State<MyDutiesPage> {
  String _selectedDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
  bool _loading = true;
  bool _saving = false;
  Map<String, dynamic>? _employee;
  DailyDutySheet? _sheet;
  YearPerformanceSummary? _summary;
  final Map<String, bool> _draftClaims = {};

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Map<String, dynamic>? _resolveEmployee() {
    final directId = widget.userData['employeeId']?.toString();
    if (directId != null && directId.isNotEmpty) {
      final emp = FinanceLocalStorage.getEmployee(directId);
      if (emp != null) return emp;
    }

    final uid = (widget.userData['uid'] ?? widget.userData['id'])?.toString().trim();
    final name = (widget.userData['name'] ?? widget.userData['displayName'])
        ?.toString()
        .trim()
        .toLowerCase();

    for (final v in FinanceLocalStorage.employeesBox.values) {
      if (v is! Map) continue;
      final m = Map<String, dynamic>.from(v);
      final empId = (m['id'] ?? m['localId'] ?? '').toString().trim();
      final empName = (m['name'] ?? '').toString().trim().toLowerCase();
      if (uid != null && uid.isNotEmpty && (empId == uid || m['userId']?.toString() == uid)) {
        return m;
      }
      if (name != null && name.isNotEmpty && empName == name) {
        return m;
      }
    }
    return null;
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    await DutyStorageService.ensureInitialized();

    final emp = _resolveEmployee();
    final empId = (emp?['id'] ??
            emp?['localId'] ??
            widget.userData['employeeId'] ??
            widget.userData['uid'] ??
            widget.userData['id'] ??
            'unknown')
        .toString();
    final branchId =
        (emp?['branchId'] ?? widget.userData['branchId'] ?? 'hq').toString();
    final jobTitle =
        (emp?['role'] ?? widget.userData['role'] ?? 'General').toString();

    final sheet = await DutyStorageService.getOrCreateDailySheet(
      employeeId: empId,
      branchId: branchId,
      date: _selectedDate,
      jobTitle: jobTitle,
    );

    final year = int.tryParse(_selectedDate.substring(0, 4)) ?? DateTime.now().year;
    final yearSheets =
        await DutyStorageService.getSheetsForEmployeeYear(empId, year);
    final double salary = (emp?['currentSalary'] as num?)?.toDouble() ?? 0.0;

    final now = DateTime.now();
    final yearEnd = DateTime(year, 12, 31);
    final int remainingDays =
        now.year == year ? yearEnd.difference(now).inDays.clamp(0, 365) : 0;

    final summary = DutyRules.evaluateYearPerformance(
      sheets: yearSheets,
      currentSalary: salary,
      remainingWorkingDaysInYear: remainingDays,
    );

    _draftClaims.clear();
    for (final t in sheet.tasks) {
      _draftClaims[t.dutyId] = t.claimedDone;
    }

    if (!mounted) return;
    setState(() {
      _employee = emp;
      _sheet = sheet;
      _summary = summary;
      _loading = false;
    });
  }

  /// Only today can be ticked by the person; a missed past day is added by a
  /// supervisor / management (user, 2026-12-08).
  bool get _isToday =>
      _selectedDate == DateFormat('yyyy-MM-dd').format(DateTime.now());

  Future<void> _submitSheet() async {
    final sheet = _sheet;
    if (sheet == null || _saving || !_isToday) return;
    setState(() => _saving = true);

    final actorId =
        (widget.userData['uid'] ?? widget.userData['id'] ?? sheet.employeeId)
            .toString();
    final actorRole = (widget.userData['role'] ?? 'staff').toString();

    var updated = sheet;
    for (final task in sheet.tasks) {
      if (task.isOnTimeArrival && task.enteredBy == 'biometric_auto') {
        continue;
      }
      final done = _draftClaims[task.dutyId] ?? false;
      if (done != task.claimedDone || task.claimedAt == null) {
        updated = DutyRules.claimTask(
          sheet: updated,
          dutyId: task.dutyId,
          done: done,
          actorId: actorId,
          actorRole: actorRole,
        );
      }
    }

    await DutyStorageService.saveDailySheet(updated);
    if (!mounted) return;
    setState(() {
      _sheet = updated;
      _saving = false;
    });
    toast.AppToast.fromSnackBar(
      const SnackBar(content: Text('Daily duties submitted for approval.')),
    );
  }

  Future<void> _pickDate() async {
    final init = DateTime.tryParse(_selectedDate) ?? DateTime.now();
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: init,
      firstDate: DateTime(2025, 1, 1),
      lastDate: DateTime.now(),
    );
    if (picked != null) {
      _selectedDate = DateFormat('yyyy-MM-dd').format(picked);
      await _loadData();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final empName = (_employee?['name'] ??
            widget.userData['name'] ??
            widget.userData['displayName'] ??
            'Staff Member')
        .toString();
    final jobTitle =
        (_employee?['role'] ?? widget.userData['role'] ?? 'Staff').toString();

    if (widget.embedded) return _buildEmbedded(c, empName, jobTitle);

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'My Daily Duties — روزانہ فرائض',
        subtitle: '$empName • $jobTitle',
        icon: GIcons.checklist,
        breadcrumbs: const ['Office'],
        actions: [
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(GIcons.calendar, size: 16),
            label: Text(_selectedDate),
          ),
        ],
        banner: _buildWarningBanner(),
        stats: (_loading || _summary == null) ? null : _buildStats(_summary!),
        child: _loading
            ? const GmwfLoading(message: 'Loading your duties…')
            : RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    if (_summary?.nextTier != null) ...[
                      Text(
                        'Next tier: Reach ${_summary!.nextTier!.requiredPercent.toStringAsFixed(0)}% for +${_summary!.nextTier!.incrementPercent.toStringAsFixed(0)}% increment'
                        '${_summary!.nextTier!.additionalPointsNeeded != null ? ' (need ${_summary!.nextTier!.additionalPointsNeeded!.toStringAsFixed(1)} more pts)' : ''}',
                        style: GText.caption(c.textSecondary),
                      ),
                      const SizedBox(height: Gsp.sp3),
                    ],
                    if (_sheet != null) _buildTodayChecklistCard(_sheet!),
                    const SizedBox(height: Gsp.sp4),
                    if (_summary != null && _summary!.missedTasks.isNotEmpty)
                      _buildMissedTasksCard(_summary!),
                  ],
                ),
              ),
      ),
    );
  }

  /// The Tasks screen's "My tasks" tab: reminder, year figures, today's tasks
  /// (tick to save, calendar, attendance) and the most missed tasks, each in
  /// its own card.
  Widget _buildEmbedded(GComfortColors c, String empName, String jobTitle) {
    final cards = <Widget>[
          _buildWarningBanner(),
          const SizedBox(height: Gsp.sp3),
          if (_loading)
            const SizedBox(height: 80, child: GmwfLoading(message: 'Loading your year…'))
          else if (_summary != null) ...[
            _buildStats(_summary!),
            if (_summary!.nextTier != null)
              Padding(
                padding: const EdgeInsets.only(top: Gsp.sp2),
                child: Text(
                  'Next step: reach ${_summary!.nextTier!.requiredPercent.toStringAsFixed(0)}% for a '
                  '+${_summary!.nextTier!.incrementPercent.toStringAsFixed(0)}% increment'
                  '${_summary!.nextTier!.additionalPointsNeeded != null ? ' (${_summary!.nextTier!.additionalPointsNeeded!.toStringAsFixed(1)} more points)' : ''}.',
                  style: GText.caption(c.textSecondary),
                ),
              ),
          ],
          const SizedBox(height: Gsp.sp3),
          OfficeErpCard(
            title: 'My tasks today',
            subtitle: '$empName · $jobTitle',
            expand: false,
            child: MyTasksPanel(userData: widget.userData),
          ),
          if (!_loading && _summary != null && _summary!.missedTasks.isNotEmpty) ...[
            const SizedBox(height: Gsp.sp3),
            _buildMissedTasksCard(_summary!),
          ],
          const SizedBox(height: Gsp.sp4),
    ];
    return RefreshIndicator(
      onRefresh: _loadData,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: cards.length,
        itemBuilder: (_, i) => cards[i],
      ),
    );
  }

  Widget _buildWarningBanner() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.10),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(GIcons.warning, color: c.warning, size: 18),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Important: Mark your completed tasks daily', style: GText.body2Bold(c.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  'Unmarked or missed duties reduce your yearly performance score and may result in a salary decrease or deduction. '
                  'اپنے مکمل شدہ کام روزانہ نشان زد کریں، بصورت دیگر تنخواہ میں کمی یا کٹوتی ہو سکتی ہے۔',
                  style: GText.caption(c.textSecondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Year Performance & Salary Projection as one slim strip.
  Widget _buildStats(YearPerformanceSummary s) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    final good = s.performancePercent >= 90;
    return OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Year Performance',
        value: '${s.performancePercent.toStringAsFixed(1)}%',
        caption: 'Drop: -${s.percentageDrop.toStringAsFixed(1)}%',
        icon: good ? GIcons.trendUp : GIcons.trendDown,
        color: good ? c.success : c.danger,
      ),
      OfficeErpStat(
        label: 'Current Salary',
        value: 'Rs. ${fmt.format(s.currentSalary)}',
        caption: '${s.approvedPoints.toStringAsFixed(1)} / ${s.possiblePoints.toStringAsFixed(1)} pts',
        icon: GIcons.salary,
      ),
      OfficeErpStat(
        label: 'Potential Next-Year Salary',
        value: 'Rs. ${fmt.format(s.potentialNextYearSalary)}',
        caption: '+${s.currentIncrementPercent.toStringAsFixed(0)}% increment at current pace',
        icon: GIcons.money,
        color: s.currentIncrementPercent > 0 ? c.success : null,
      ),
    ]);
  }

  Widget _buildTodayChecklistCard(DailyDutySheet sheet) {
    final c = context.comfort;
    return OfficeErpCard(
      title: 'Checklist for ${sheet.date}',
      expand: false,
      actions: [
        Text(
          'Attendance: ${sheet.attendanceStatus.toUpperCase()}'
          '${sheet.firstPunchTime != null ? ' (${sheet.firstPunchTime})' : ''}',
          style: GText.caption(c.textSecondary),
        ),
      ],
      footer: !_isToday
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
              child: Text(
                'Only today can be ticked. If a task of a past day was really done, ask your supervisor or management to add it.',
                style: GText.caption(c.textSecondary),
              ),
            )
          : sheet.isWorkingDay
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  onPressed: _saving ? null : _submitSheet,
                  icon: const Icon(GIcons.checkCircle, size: 18),
                  label: Text(_saving ? 'Saving...' : 'Submit Today\'s Duties'),
                ),
              ),
            )
          : null,
      child: !sheet.isWorkingDay
          ? Padding(
              padding: const EdgeInsets.all(Gsp.sp4),
              child: Text(
                'Non-working day (${sheet.attendanceStatus}) — excluded from possible points.',
                style: GText.body2(c.textSecondary),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, task) in sheet.tasks.indexed)
                  Builder(builder: (context) {
                    final bool isAutoArrival =
                        task.isOnTimeArrival && task.enteredBy == 'biometric_auto';
                    final bool checked = _draftClaims[task.dutyId] ?? task.claimedDone;
                    return DecoratedBox(
                      decoration: BoxDecoration(
                        border: i == 0 ? null : Border(top: BorderSide(color: c.border)),
                      ),
                      child: CheckboxListTile(
                        dense: true,
                        visualDensity: VisualDensity.compact,
                        value: checked,
                        onChanged: (isAutoArrival || !_isToday)
                            ? null
                            : (val) {
                                setState(() {
                                  _draftClaims[task.dutyId] = val ?? false;
                                });
                              },
                        controlAffinity: ListTileControlAffinity.leading,
                        title: Text(
                          '${task.dutyTitleEn}  •  ${task.dutyTitleUr}',
                          style: GText.body2Bold(c.textPrimary),
                        ),
                        subtitle: Text(
                          'Points: ${sheet.taskShare.toStringAsFixed(sheet.taskShare == sheet.taskShare.roundToDouble() ? 0 : 1)} • Status: ${task.status.name.toUpperCase()}'
                          '${task.status == DutyApprovalStatus.partial ? ' (${(task.approvedFraction * 100).toStringAsFixed(0)}% approved)' : ''}'
                          '${isAutoArrival ? ' • Auto from biometric punch' : ''}',
                          style: GText.caption(c.textSecondary),
                        ),
                      ),
                    );
                  }),
              ],
            ),
    );
  }

  Widget _buildMissedTasksCard(YearPerformanceSummary s) {
    final c = context.comfort;
    return DutyMiniTable(
      title: 'Most Missed / Not-Marked Tasks',
      columns: const [('Task', 4, false), ('Missed', 4, true)],
      rows: [
        for (final m in s.missedTasks.take(5))
          [
            Text('${m.titleEn} (${m.titleUr})',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary)),
            Text(
              '-${m.missedPoints.toStringAsFixed(1)} pts (${m.notMarkedCount} unmarked, ${m.rejectedOrPartialCount} partial/rej)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(c.danger).copyWith(fontWeight: FontWeight.w600),
            ),
          ],
      ],
    );
  }
}
