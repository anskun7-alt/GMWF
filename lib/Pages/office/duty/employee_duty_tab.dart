// lib/Pages/office/duty/employee_duty_tab.dart
//
// Office ERP look (2026-12-02): slim stat strip + dense bordered tables, colours
// from the theme only (context.comfort). Behaviour unchanged.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';

import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';

/// Per-employee Duties & Increment tab mounted inside [EmployeeDetailPage].
class EmployeeDutyTab extends StatefulWidget {
  final Map<String, dynamic> employee;
  final String userRole;

  const EmployeeDutyTab({
    super.key,
    required this.employee,
    required this.userRole,
  });

  @override
  State<EmployeeDutyTab> createState() => _EmployeeDutyTabState();
}

class _EmployeeDutyTabState extends State<EmployeeDutyTab> {
  bool _loading = true;
  List<DutyItem> _duties = [];
  List<DailyDutySheet> _sheets = [];
  YearPerformanceSummary? _summary;
  IncrementRecord? _increment;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    await DutyStorageService.ensureInitialized();
    final empId =
        (widget.employee['id'] ?? widget.employee['localId'] ?? '').toString();
    final jobTitle = (widget.employee['role'] ?? 'General').toString();
    final salary = (widget.employee['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final year = DateTime.now().year;

    final duties = await DutyStorageService.getAssignedDutiesForEmployee(
      empId,
      jobTitle: jobTitle,
    );
    final sheets = await DutyStorageService.getSheetsForEmployeeYear(empId, year);
    final remainingDays =
        DateTime(year, 12, 31).difference(DateTime.now()).inDays.clamp(0, 365);
    final summary = DutyRules.evaluateYearPerformance(
      sheets: sheets,
      currentSalary: salary,
      remainingWorkingDaysInYear: remainingDays,
    );
    final inc = await DutyStorageService.getIncrementRecord(empId, year);

    if (!mounted) return;
    setState(() {
      _duties = duties;
      _sheets = sheets;
      _summary = summary;
      _increment = inc;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (_loading) {
      return const GmwfLoading(message: 'Loading duties…');
    }
    final s = _summary!;
    final fmt = NumberFormat('#,##0');
    final good = s.performancePercent >= 90;

    return ColoredBox(
      color: c.background,
      child: ListView(
        padding: const EdgeInsets.all(Gsp.sp4),
        children: [
          // Yearly performance & increment projection, as one slim strip.
          Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp2),
            child: Text('YEARLY PERFORMANCE & INCREMENT PROJECTION', style: GText.overline(c.textMuted)),
          ),
          OfficeErpStatStrip([
            OfficeErpStat(
              label: 'Performance',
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
              value: 'Rs. ${fmt.format(_increment?.newSalary ?? s.potentialNextYearSalary)}',
              caption:
                  '${(_increment?.finalIncrementPercent ?? s.currentIncrementPercent).toStringAsFixed(0)}% increment (${_increment?.action.name ?? 'projected'})',
              icon: GIcons.money,
            ),
          ]),
          if (s.nextTier != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(
              'Next tier: ${s.nextTier!.requiredPercent.toStringAsFixed(0)}% (+${s.nextTier!.incrementPercent.toStringAsFixed(0)}%)'
              '${s.nextTier!.additionalPointsNeeded != null ? ' • Needs ${s.nextTier!.additionalPointsNeeded!.toStringAsFixed(1)} more pts' : ''}',
              style: GText.caption(c.textSecondary),
            ),
          ],
          const SizedBox(height: Gsp.sp4),

          // Most missed tasks
          if (s.missedTasks.isNotEmpty) ...[
            DutyMiniTable(
              title: 'Most Not-Done / Not-Marked Tasks',
              columns: const [('Task', 4, false), ('Missed', 3, true)],
              rows: [
                for (final m in s.missedTasks.take(5))
                  [
                    Text('${m.titleEn} (${m.titleUr})',
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary)),
                    Text(
                      '-${m.missedPoints.toStringAsFixed(1)} pts (${m.notMarkedCount} unmarked)',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.caption(c.danger).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
              ],
            ),
            const SizedBox(height: Gsp.sp4),
          ],

          // Assigned duties
          DutyMiniTable(
            title: 'Assigned Duties (${_duties.length}) • Recorded Days (${_sheets.length})',
            // Points are an equal share of each day's 100 (user, 2026-12-08).
            columns: const [('Duty', 5, false), ('Type', 2, false)],
            rows: [
              for (final d in _duties)
                [
                  Text('${d.titleEn} • ${d.titleUr}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(c.textPrimary)),
                  OfficeErpCell.text(context, d.durationType.name.toUpperCase()),
                ],
            ],
          ),
        ],
      ),
    );
  }
}

/// A small bordered table that sizes to its rows (for use inside a scroll view).
/// Shared by the duty screens (My Duties, Duty hub, this tab).
class DutyMiniTable extends StatelessWidget {
  const DutyMiniTable({super.key, required this.title, required this.columns, required this.rows, this.actions = const [], this.footer, this.emptyText = 'Nothing to show'});

  final String title;

  /// (label, flex, numeric)
  final List<(String, int, bool)> columns;
  final List<List<Widget>> rows;
  final List<Widget> actions;
  final Widget? footer;
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    Widget cell((String, int, bool) col, Widget child) => Expanded(
          flex: col.$2,
          child: Align(alignment: col.$3 ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart, child: child),
        );
    return OfficeErpCard(
      title: title,
      actions: actions,
      footer: footer,
      expand: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          height: OfficeErp.headerHeight,
          color: c.surfaceSunken,
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
          child: Row(children: [
            for (final (i, col) in columns.indexed) ...[
              if (i > 0) const SizedBox(width: Gsp.sp3),
              cell(col, Text(col.$1.toUpperCase(), style: GText.overline(c.textMuted))),
            ],
          ]),
        ),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.all(Gsp.sp4),
            child: Text(emptyText, style: GText.body2(c.textMuted)),
          ),
        for (final r in rows)
          Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp1),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
            child: Row(children: [
              for (final (i, col) in columns.indexed) ...[
                if (i > 0) const SizedBox(width: Gsp.sp3),
                cell(col, i < r.length ? r[i] : const SizedBox.shrink()),
              ],
            ]),
          ),
      ]),
    );
  }
}
