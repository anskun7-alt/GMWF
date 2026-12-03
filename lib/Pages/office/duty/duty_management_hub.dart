// lib/Pages/office/duty/duty_management_hub.dart
//
// Office ERP look (2026-12-02): OfficeErpPage with tabs + counts (no own title
// bar inside the executive shell), slim stat strip, dense tables with a
// right-hand record panel, dialogs on the offboard_dialog shell. Colours from
// the theme only (context.comfort). Duty / increment rules unchanged.

import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../services/finance_local_storage.dart';
import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';

const _uuid = Uuid();

/// Management hub for Supervisors (Branch Manager, Principal, School Principal),
/// HQ Manager, and Chairman.
///
/// Sub-tabs:
/// 1. Approvals Inbox (approve/partial/reject, mark on behalf of staff)
/// 2. Assign Duties (permanent, temporary date-range, one-day)
/// 3. Year Progress & Increments (side-by-side salaries, % drop, missed tasks,
///    Chairman manual overrides, HQ Manager change requests)
/// 4. Change Requests (HQ Manager -> Chairman approval queue)
class DutyManagementHub extends StatefulWidget {
  final String branchId;
  final String userRole;
  final String userId;

  const DutyManagementHub({
    super.key,
    required this.branchId,
    required this.userRole,
    this.userId = 'system',
  });

  @override
  State<DutyManagementHub> createState() => _DutyManagementHubState();
}

class _DutyManagementHubState extends State<DutyManagementHub> {
  int _tab = 0;
  bool _loading = true;
  List<Map<String, dynamic>> _employees = [];
  List<DailyDutySheet> _pendingSheets = [];
  List<DutyChangeRequest> _requests = [];
  final Map<String, YearPerformanceSummary> _summaries = {};
  final Map<String, IncrementRecord> _increments = {};
  final int _year = DateTime.now().year;

  // View state only (selection, search, show / hide filters).
  String? _selectedSheetId;
  String? _selectedRequestId;
  final TextEditingController _incSearch = TextEditingController();
  String _incQuery = '';
  late Set<String> _hiddenIncRoles = OfficeErpPickFilter.loadHidden('duty_hub_inc_roles');
  late Set<String> _hiddenReqStatus = OfficeErpPickFilter.loadHidden('duty_hub_req_status');

  /// Bumped after every reload so an open bottom-sheet panel redraws.
  final ValueNotifier<int> _rev = ValueNotifier<int>(0);

  String get _normRole => widget.userRole.trim().toLowerCase();
  bool get _isChairman => _normRole == 'chairman' || _normRole == 'ceo' || _normRole == 'admin';
  bool get _isHqManager =>
      _normRole == 'hq_manager' || _normRole == 'hq manager' || _normRole == 'hq' || _normRole == 'manager';

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _incSearch.dispose();
    _rev.dispose();
    super.dispose();
  }

  bool _canManageEmployee(Map<String, dynamic> emp) {
    if (_isChairman) return true;
    final sup = (emp['supervisorRole'] ?? '').toString().trim().toLowerCase();
    if (_isHqManager) {
      return sup != SupervisorRoles.chairman; // HQ manager does not approve themselves
    }
    if (_normRole == 'branch manager' || _normRole == 'branch_manager') {
      return emp['branchId']?.toString() == widget.branchId;
    }
    if (_normRole.contains('school')) {
      return sup == SupervisorRoles.schoolPrincipal;
    }
    if (_normRole.contains('principal')) {
      return sup == SupervisorRoles.principal;
    }
    return false;
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    await DutyStorageService.ensureInitialized();

    final allEmps = FinanceLocalStorage.getEmployees(widget.branchId)
        .where((e) => e['isActive'] != false)
        .where(_canManageEmployee)
        .toList();

    final pending = await DutyStorageService.getAllSheets(
      branchId: _isChairman ? null : widget.branchId,
      pendingOnly: true,
    );
    final requests = await DutyStorageService.getChangeRequests(
      branchId: _isChairman ? null : widget.branchId,
    );

    final now = DateTime.now();
    final remainingDays =
        DateTime(_year, 12, 31).difference(now).inDays.clamp(0, 365);

    _summaries.clear();
    _increments.clear();
    for (final emp in allEmps) {
      final empId = (emp['id'] ?? emp['localId'] ?? '').toString();
      if (empId.isEmpty) continue;
      final sheets = await DutyStorageService.getSheetsForEmployeeYear(empId, _year);
      final salary = (emp['currentSalary'] as num?)?.toDouble() ?? 0.0;
      final summary = DutyRules.evaluateYearPerformance(
        sheets: sheets,
        currentSalary: salary,
        remainingWorkingDaysInYear: remainingDays,
      );
      _summaries[empId] = summary;

      final existingInc = await DutyStorageService.getIncrementRecord(empId, _year);
      _increments[empId] = existingInc ??
          IncrementRecord(
            id: '${empId}_$_year',
            employeeId: empId,
            branchId: (emp['branchId'] ?? widget.branchId).toString(),
            year: _year,
            currentSalary: salary,
            performancePercent: summary.performancePercent,
            proposedIncrementPercent: summary.currentIncrementPercent,
            finalIncrementPercent: summary.currentIncrementPercent,
          );
    }

    if (!mounted) return;
    setState(() {
      _employees = allEmps;
      _pendingSheets = pending;
      _requests = requests;
      _loading = false;
    });
    _rev.value++;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final pendingRequests = _requests.where((r) => r.status == ChangeRequestStatus.pending).length;

    final Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = switch (_tab) {
        0 => _buildApprovalsTab(),
        1 => _buildAssignTab(),
        2 => _buildIncrementsTab(),
        _ => _buildRequestsTab(),
      };
    }

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'Duties & Performance Increments',
        subtitle: 'Approvals, duty assignment, yearly increments',
        icon: GIcons.checklist,
        breadcrumbs: const ['Office'],
        actions: [
          IconButton(
            onPressed: _loadAll,
            icon: const Icon(GIcons.refresh),
            tooltip: 'Refresh',
          ),
        ],
        tabs: OfficeErpTabs(
          labels: const ['Approvals', 'Assign Duties', 'Year Progress & Increments', 'Requests'],
          icons: const [GIcons.checkCircle, GIcons.add, GIcons.trendUp, GIcons.send],
          counts: [_pendingSheets.length, null, _employees.length, pendingRequests],
          selected: _tab,
          onChanged: (i) => setState(() => _tab = i),
        ),
        stats: _loading
            ? null
            : OfficeErpStatStrip([
                OfficeErpStat(
                  label: 'Sheets to approve',
                  value: '${_pendingSheets.length}',
                  icon: GIcons.checklist,
                  color: _pendingSheets.isEmpty ? null : c.warning,
                  onTap: () => setState(() => _tab = 0),
                ),
                OfficeErpStat(
                  label: 'Staff in scope',
                  value: '${_employees.length}',
                  icon: GIcons.users,
                  onTap: () => setState(() => _tab = 2),
                ),
                OfficeErpStat(
                  label: 'Pending requests',
                  value: '$pendingRequests',
                  caption: 'of ${_requests.length}',
                  icon: GIcons.send,
                  color: pendingRequests == 0 ? null : c.info,
                  onTap: () => setState(() => _tab = 3),
                ),
                OfficeErpStat(label: 'Year', value: '$_year', icon: GIcons.calendar),
              ]),
        child: body,
      ),
    );
  }

  // ── 1. Approvals Inbox ─────────────────────────────────────────────────────

  Future<void> _approveClaimed(DailyDutySheet sheet) async {
    var updated = sheet;
    for (final task in sheet.tasks) {
      if (task.status == DutyApprovalStatus.pending) {
        updated = DutyRules.reviewTask(
          sheet: updated,
          dutyId: task.dutyId,
          decision: task.claimedDone
              ? DutyApprovalStatus.approved
              : DutyApprovalStatus.rejected,
          actorId: widget.userId,
          actorRole: widget.userRole,
          reason: task.claimedDone ? 'Approved' : 'Not marked done',
        );
      }
    }
    await DutyStorageService.saveDailySheet(updated);
    await _loadAll();
  }

  Future<void> _approveTask(DailyDutySheet sheet, DutyTaskClaim task) async {
    final updated = DutyRules.reviewTask(
      sheet: sheet,
      dutyId: task.dutyId,
      decision: DutyApprovalStatus.approved,
      actorId: widget.userId,
      actorRole: widget.userRole,
    );
    await DutyStorageService.saveDailySheet(updated);
    await _loadAll();
  }

  Future<void> _rejectTask(DailyDutySheet sheet, DutyTaskClaim task) async {
    final updated = DutyRules.reviewTask(
      sheet: sheet,
      dutyId: task.dutyId,
      decision: DutyApprovalStatus.rejected,
      actorId: widget.userId,
      actorRole: widget.userRole,
      reason: 'Rejected by supervisor',
    );
    await DutyStorageService.saveDailySheet(updated);
    await _loadAll();
  }

  String _empNameOf(String employeeId) {
    final emp = FinanceLocalStorage.getEmployee(employeeId);
    return (emp?['name'] ?? employeeId).toString();
  }

  Widget _buildApprovalsTab() {
    if (_pendingSheets.isEmpty) {
      return const AppEmptyState(
        icon: GIcons.checkCircle,
        title: 'No pending duty sheets to approve.',
        compact: true,
      );
    }
    final wide = OfficeErp.wide(context);
    DailyDutySheet? selected;
    for (final s in _pendingSheets) {
      if (s.id == _selectedSheetId) selected = s;
    }
    final names = {for (final s in _pendingSheets) s.employeeId: _empNameOf(s.employeeId)};

    final table = OfficeErpTable<DailyDutySheet>(
      rows: _pendingSheets,
      rowKey: (s) => s.id,
      selectedKey: selected?.id,
      minWidth: 620,
      onRowTap: (s) {
        if (wide) {
          setState(() => _selectedSheetId = s.id == _selectedSheetId ? null : s.id);
        } else {
          _selectedSheetId = s.id;
          OfficeErp.showDetail(
            context,
            (sheetCtx) => ValueListenableBuilder<int>(
              valueListenable: _rev,
              builder: (_, _, _) {
                DailyDutySheet? fresh;
                for (final x in _pendingSheets) {
                  if (x.id == s.id) fresh = x;
                }
                if (fresh == null) {
                  return const AppEmptyState(icon: GIcons.checkCircle, title: 'This sheet is no longer pending.', compact: true);
                }
                return _sheetPanel(fresh, onClose: () => Navigator.pop(sheetCtx));
              },
            ),
          );
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 4,
          sortValue: (s) => (names[s.employeeId] ?? '').toLowerCase(),
          cell: (s) => OfficeErpCell.primary(context, names[s.employeeId] ?? s.employeeId),
        ),
        OfficeErpColumn(
          label: 'Date',
          flex: 2,
          sortValue: (s) => s.date,
          cell: (s) => OfficeErpCell.mono(context, s.date),
        ),
        OfficeErpColumn(
          label: 'Claimed',
          flex: 2,
          numeric: true,
          sortValue: (s) => s.claimedPoints,
          cell: (s) => OfficeErpCell.mono(
              context, '${s.claimedPoints.toStringAsFixed(1)} / ${s.possiblePoints.toStringAsFixed(1)} pts'),
        ),
        OfficeErpColumn(
          label: 'Tasks',
          width: 70,
          numeric: true,
          hideBelow: 760,
          sortValue: (s) => s.tasks.length,
          cell: (s) => OfficeErpCell.mono(context, '${s.tasks.length}'),
        ),
        OfficeErpColumn(
          label: 'Attendance',
          flex: 2,
          hideBelow: 900,
          sortValue: (s) => s.attendanceStatus,
          cell: (s) => OfficeErpCell.text(context, s.attendanceStatus.toUpperCase()),
        ),
      ],
    );

    return OfficeErpMasterDetail(
      master: OfficeErpCard(child: table),
      detail: (wide && selected != null)
          ? _sheetPanel(selected, onClose: () => setState(() => _selectedSheetId = null))
          : null,
    );
  }

  Widget _sheetPanel(DailyDutySheet sheet, {VoidCallback? onClose}) {
    final c = context.comfort;
    final empName = _empNameOf(sheet.employeeId);
    return OfficeErpDetailPanel(
      title: '$empName • ${sheet.date}',
      subtitle: 'Claimed: ${sheet.claimedPoints.toStringAsFixed(1)} / ${sheet.possiblePoints.toStringAsFixed(1)} pts',
      onClose: onClose,
      actions: [
        FilledButton.icon(
          onPressed: () => _approveClaimed(sheet),
          icon: const Icon(GIcons.checkCircle, size: 16),
          label: const Text('Approve Claimed'),
        ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('TASKS', style: GText.overline(c.textMuted)),
        ),
        Container(
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(children: [
            for (final (i, task) in sheet.tasks.indexed)
              Container(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp1, Gsp.sp2),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${task.dutyTitleEn} (${task.dutyTitleUr})', style: GText.body2(c.textPrimary)),
                      Text(
                        'Max: ${task.maxPoints} • Claimed: ${task.claimedDone ? 'YES' : 'NO'} • Status: ${task.status.name}',
                        style: GText.caption(c.textSecondary),
                      ),
                    ]),
                  ),
                  IconButton(
                    tooltip: 'Approve full',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(GIcons.checkCircle, color: c.success, size: 20),
                    onPressed: () => _approveTask(sheet, task),
                  ),
                  IconButton(
                    tooltip: 'Reject',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(GIcons.cancel, color: c.danger, size: 20),
                    onPressed: () => _rejectTask(sheet, task),
                  ),
                ]),
              ),
          ]),
        ),
      ],
    );
  }

  // ── 2. Assign Duties (Permanent / Temporary / One-day) ─────────────────────

  Widget _buildAssignTab() {
    String? selectedEmpId = _employees.isNotEmpty
        ? (_employees.first['id'] ?? _employees.first['localId'])?.toString()
        : null;
    final enCtrl = TextEditingController();
    final urCtrl = TextEditingController();
    final ptsCtrl = TextEditingController(text: '1.0');
    DutyDurationType duration = DutyDurationType.permanent;
    String date1 = DateFormat('yyyy-MM-dd').format(DateTime.now());
    String date2 = DateFormat('yyyy-MM-dd')
        .format(DateTime.now().add(const Duration(days: 7)));

    return StatefulBuilder(
      builder: (ctx, setLocal) {
        return ListView(
          children: [
            Align(
              alignment: AlignmentDirectional.topStart,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: OfficeErpCard(
                  title: 'Assign New Duty',
                  subtitle: 'Permanent (daily), temporary (date range) or one-day duty',
                  expand: false,
                  padding: const EdgeInsets.all(Gsp.sp4),
                  footer: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: FilledButton.icon(
                        onPressed: selectedEmpId == null
                            ? null
                            : () async {
                                if (enCtrl.text.trim().isEmpty) return;
                                final item = DutyItem(
                                  id: 'duty_${_uuid.v4()}',
                                  titleEn: enCtrl.text.trim(),
                                  titleUr: urCtrl.text.trim().isEmpty
                                      ? enCtrl.text.trim()
                                      : urCtrl.text.trim(),
                                  points:
                                      double.tryParse(ptsCtrl.text.trim()) ?? 1.0,
                                  durationType: duration,
                                  startDate: duration == DutyDurationType.temporary
                                      ? date1
                                      : null,
                                  endDate: duration == DutyDurationType.temporary
                                      ? date2
                                      : null,
                                  singleDate: duration == DutyDurationType.oneDay
                                      ? date1
                                      : null,
                                  assignedBy: widget.userId,
                                  assignedAt: DateTime.now(),
                                );
                                await DutyStorageService.assignDutyToEmployee(
                                  selectedEmpId!,
                                  item,
                                );
                                if (!ctx.mounted) return;
                                toast.AppToast.fromSnackBar(
                                  const SnackBar(
                                      content: Text('Duty assigned successfully.')),
                                );
                                enCtrl.clear();
                                urCtrl.clear();
                              },
                        icon: const Icon(GIcons.add, size: 18),
                        label: const Text('Assign Duty'),
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<String>(
                        initialValue: selectedEmpId,
                        isDense: true,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Employee',
                          isDense: true,
                        ),
                        items: _employees.map((e) {
                          final id = (e['id'] ?? e['localId']).toString();
                          return DropdownMenuItem(
                            value: id,
                            child: Text('${e['name']} (${e['role'] ?? 'Staff'})', overflow: TextOverflow.ellipsis),
                          );
                        }).toList(),
                        onChanged: (v) => setLocal(() => selectedEmpId = v),
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: enCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Duty Title (English)',
                                isDense: true,
                              ),
                            ),
                          ),
                          const SizedBox(width: Gsp.sp3),
                          Expanded(
                            child: TextField(
                              controller: urCtrl,
                              decoration: const InputDecoration(
                                labelText: 'Duty Title (Urdu)',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Row(
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<DutyDurationType>(
                              initialValue: duration,
                              isDense: true,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Duration Type',
                                isDense: true,
                              ),
                              items: const [
                                DropdownMenuItem(
                                    value: DutyDurationType.permanent,
                                    child: Text('Permanent (Daily)')),
                                DropdownMenuItem(
                                    value: DutyDurationType.temporary,
                                    child: Text('Temporary (Date Range)')),
                                DropdownMenuItem(
                                    value: DutyDurationType.oneDay,
                                    child: Text('One-Day Duty')),
                              ],
                              onChanged: (v) {
                                if (v != null) setLocal(() => duration = v);
                              },
                            ),
                          ),
                          const SizedBox(width: Gsp.sp3),
                          SizedBox(
                            width: 120,
                            child: TextField(
                              controller: ptsCtrl,
                              keyboardType: const TextInputType.numberWithOptions(
                                  decimal: true),
                              decoration: const InputDecoration(
                                labelText: 'Points',
                                isDense: true,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  // ── 3. Year Progress & Increments ──────────────────────────────────────────

  Widget _buildIncrementsTab() {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');

    // Same rows as before: employees with a summary and an increment record.
    final all = <Map<String, dynamic>>[
      for (final emp in _employees)
        if (_summaries[(emp['id'] ?? emp['localId']).toString()] != null &&
            _increments[(emp['id'] ?? emp['localId']).toString()] != null)
          emp,
    ];
    String idOf(Map<String, dynamic> e) => (e['id'] ?? e['localId']).toString();
    String roleOf(Map<String, dynamic> e) => (e['role'] ?? 'Staff').toString();

    final roleCounts = <String, int>{};
    for (final e in all) {
      roleCounts[roleOf(e)] = (roleCounts[roleOf(e)] ?? 0) + 1;
    }
    final rows = all.where((e) {
      if (_hiddenIncRoles.contains(roleOf(e))) return false;
      if (_incQuery.isEmpty) return true;
      return (e['name'] ?? '').toString().toLowerCase().contains(_incQuery);
    }).toList();

    final showActions = _isChairman || _isHqManager;

    final table = OfficeErpTable<Map<String, dynamic>>(
      rows: rows,
      rowKey: idOf,
      minWidth: 860,
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 4,
          sortValue: (e) => (e['name'] ?? '').toString().toLowerCase(),
          cell: (e) => OfficeErpCell.primary(context, '${e['name']}', sub: roleOf(e)),
        ),
        OfficeErpColumn(
          label: 'Score',
          width: 80,
          numeric: true,
          sortValue: (e) => _summaries[idOf(e)]!.performancePercent,
          cell: (e) {
            final s = _summaries[idOf(e)]!;
            return OfficeErpCell.mono(context, '${s.performancePercent.toStringAsFixed(1)}%');
          },
        ),
        OfficeErpColumn(
          label: 'Drop',
          width: 80,
          numeric: true,
          sortValue: (e) => _summaries[idOf(e)]!.percentageDrop,
          cell: (e) => OfficeErpCell.mono(context, '-${_summaries[idOf(e)]!.percentageDrop.toStringAsFixed(1)}%'),
        ),
        OfficeErpColumn(
          label: 'Most missed',
          flex: 3,
          hideBelow: 1000,
          cell: (e) => OfficeErpCell.text(
              context, _summaries[idOf(e)]!.missedTasks.take(2).map((m) => m.titleEn).join(', '),
              muted: true),
        ),
        OfficeErpColumn(
          label: 'Salary',
          flex: 4,
          numeric: true,
          sortValue: (e) => _increments[idOf(e)]!.newSalary,
          cell: (e) {
            final inc = _increments[idOf(e)]!;
            return OfficeErpCell.mono(
              context,
              'Rs. ${fmt.format(inc.currentSalary)}  →  Rs. ${fmt.format(inc.newSalary)} (+${inc.finalIncrementPercent.toStringAsFixed(0)}%)',
              color: c.success,
            );
          },
        ),
        if (showActions)
          OfficeErpColumn(
            label: '',
            width: 140,
            numeric: true,
            cell: (e) {
              final inc = _increments[idOf(e)]!;
              if (_isChairman) {
                return PopupMenuButton<IncrementOverrideAction>(
                  tooltip: 'Chairman Override',
                  icon: Icon(GIcons.more, size: 18, color: c.textSecondary),
                  onSelected: (action) => _handleChairmanOverride(inc, action),
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                        height: 36,
                        value: IncrementOverrideAction.approved,
                        child: Text('Approve & Apply to Payroll')),
                    PopupMenuItem(
                        height: 36,
                        value: IncrementOverrideAction.increased,
                        child: Text('Increase Manually')),
                    PopupMenuItem(
                        height: 36,
                        value: IncrementOverrideAction.decreased,
                        child: Text('Decrease Manually')),
                    PopupMenuItem(
                        height: 36,
                        value: IncrementOverrideAction.blocked,
                        child: Text('Block Increment (0%)')),
                    PopupMenuItem(
                        height: 36,
                        value: IncrementOverrideAction.reverted,
                        child: Text('Revert Increment')),
                  ],
                );
              }
              return OutlinedButton(
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 30)),
                onPressed: () => _openHqChangeRequestDialog(inc),
                child: const Text('Request Change'),
              );
            },
          ),
      ],
    );

    return OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _incSearch,
        searchHint: 'Search employee',
        onSearch: (v) => setState(() => _incQuery = v.trim().toLowerCase()),
        filters: [
          if (roleCounts.length > 1)
            OfficeErpPickFilter(
              label: 'Roles',
              options: {for (final r in (roleCounts.keys.toList()..sort())) r: r},
              counts: roleCounts,
              hidden: _hiddenIncRoles,
              storageKey: 'duty_hub_inc_roles',
              onChanged: (h) => setState(() => _hiddenIncRoles = h),
            ),
        ],
      ),
      child: table,
    );
  }

  /// Dialog shell shared by the duty dialogs (same frame as offboard_dialog.dart).
  Widget _dutyDialog(
    BuildContext ctx, {
    required IconData icon,
    required Color tone,
    required String title,
    String? subtitle,
    required Widget body,
    required List<Widget> actions,
  }) {
    final c = ctx.comfort;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Icon(icon, color: tone, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, style: GText.h3(c.textPrimary)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(subtitle, style: GText.caption(c.textSecondary)),
                      ],
                    ]),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(ctx, false),
                    icon: Icon(GIcons.close, color: c.textSecondary),
                  ),
                ],
              ),
            ),
            Flexible(child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: body)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                for (final (i, a) in actions.indexed) ...[if (i > 0) const SizedBox(width: 8), a],
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleChairmanOverride(
    IncrementRecord inc,
    IncrementOverrideAction action,
  ) async {
    double? manualPct;
    if (action == IncrementOverrideAction.increased ||
        action == IncrementOverrideAction.decreased) {
      final ctrl = TextEditingController(
          text: inc.finalIncrementPercent.toStringAsFixed(0));
      final ok = await showDialog<bool>(
        context: context,
        builder: (dCtx) => _dutyDialog(
          dCtx,
          icon: action == IncrementOverrideAction.increased ? GIcons.trendUp : GIcons.trendDown,
          tone: dCtx.comfort.brand,
          title: '${action.name.toUpperCase()} Increment %',
          subtitle: _empNameOf(inc.employeeId),
          body: TextField(
            controller: ctrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'New Increment %', isDense: true),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dCtx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dCtx, true),
                child: const Text('Apply')),
          ],
        ),
      );
      if (ok != true) return;
      manualPct = double.tryParse(ctrl.text.trim());
    }

    final updated = DutyRules.applyChairmanIncrementOverride(
      record: inc,
      action: action,
      chairmanId: widget.userId,
      manualIncrementPercent: manualPct,
      reason: 'Chairman action: ${action.name}',
    );
    await DutyStorageService.saveIncrementRecord(updated);
    if (action == IncrementOverrideAction.approved ||
        action == IncrementOverrideAction.increased ||
        action == IncrementOverrideAction.decreased) {
      await DutyStorageService.applyIncrementToSalaryHistory(
        record: updated,
        approvedBy: widget.userId,
      );
    }
    await _loadAll();
  }

  Future<void> _openHqChangeRequestDialog(IncrementRecord inc) async {
    final pctCtrl =
        TextEditingController(text: inc.finalIncrementPercent.toStringAsFixed(0));
    final reasonCtrl = TextEditingController();
    ChangeRequestAction reqAction = ChangeRequestAction.increase;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (c, setDlg) => _dutyDialog(
          dCtx,
          icon: GIcons.send,
          tone: dCtx.comfort.info,
          title: 'Request Increment Change (to Chairman)',
          subtitle: _empNameOf(inc.employeeId),
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<ChangeRequestAction>(
                initialValue: reqAction,
                isDense: true,
                decoration: const InputDecoration(labelText: 'Action', isDense: true),
                items: const [
                  DropdownMenuItem(
                      value: ChangeRequestAction.increase, child: Text('Increase')),
                  DropdownMenuItem(
                      value: ChangeRequestAction.decrease, child: Text('Decrease')),
                  DropdownMenuItem(
                      value: ChangeRequestAction.revert, child: Text('Revert')),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => reqAction = v);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pctCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Requested %', isDense: true),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonCtrl,
                decoration: const InputDecoration(labelText: 'Reason', isDense: true),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dCtx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dCtx, true),
                child: const Text('Send Request')),
          ],
        ),
      ),
    );
    if (ok != true) return;

    final req = DutyChangeRequest(
      id: 'req_${_uuid.v4()}',
      branchId: inc.branchId,
      employeeId: inc.employeeId,
      year: inc.year,
      targetType: 'increment',
      targetId: inc.id,
      requestedAction: reqAction,
      requestedValue: double.tryParse(pctCtrl.text.trim()),
      reason: reasonCtrl.text.trim(),
      requestedBy: widget.userId,
      requestedAt: DateTime.now(),
    );
    await DutyStorageService.saveChangeRequest(req);
    await _loadAll();
  }

  // ── 4. Requests Queue (HQ Manager -> Chairman) ─────────────────────────────

  Color _requestTone(ChangeRequestStatus s) {
    final c = context.comfort;
    return switch (s) {
      ChangeRequestStatus.pending => c.warning,
      ChangeRequestStatus.approved => c.success,
      ChangeRequestStatus.denied => c.danger,
    };
  }

  Widget _buildRequestsTab() {
    if (_requests.isEmpty) {
      return const AppEmptyState(icon: GIcons.inbox, title: 'No change requests.', compact: true);
    }
    final wide = OfficeErp.wide(context);
    final statusCounts = <String, int>{};
    for (final r in _requests) {
      statusCounts[r.status.name] = (statusCounts[r.status.name] ?? 0) + 1;
    }
    final rows = _requests.where((r) => !_hiddenReqStatus.contains(r.status.name)).toList();
    DutyChangeRequest? selected;
    for (final r in rows) {
      if (r.id == _selectedRequestId) selected = r;
    }
    final names = {for (final r in _requests) r.employeeId: _empNameOf(r.employeeId)};

    final table = OfficeErpTable<DutyChangeRequest>(
      rows: rows,
      rowKey: (r) => r.id,
      selectedKey: selected?.id,
      minWidth: 700,
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedRequestId = r.id == _selectedRequestId ? null : r.id);
        } else {
          OfficeErp.showDetail(
            context,
            (sheetCtx) => ValueListenableBuilder<int>(
              valueListenable: _rev,
              builder: (_, _, _) {
                DutyChangeRequest? fresh;
                for (final x in _requests) {
                  if (x.id == r.id) fresh = x;
                }
                if (fresh == null) return const SizedBox.shrink();
                return _requestPanel(fresh, onClose: () => Navigator.pop(sheetCtx));
              },
            ),
          );
        }
      },
      empty: const AppEmptyState(icon: GIcons.searchOff, title: 'No requests with these statuses', compact: true),
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 3,
          sortValue: (r) => (names[r.employeeId] ?? '').toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, names[r.employeeId] ?? r.employeeId),
        ),
        OfficeErpColumn(
          label: 'Request',
          flex: 2,
          sortValue: (r) => r.requestedAction.name,
          cell: (r) => OfficeErpCell.text(context, '${r.requestedAction.name.toUpperCase()} (${r.requestedValue ?? '-'}%)'),
        ),
        OfficeErpColumn(
          label: 'Reason',
          flex: 4,
          hideBelow: 820,
          cell: (r) => OfficeErpCell.text(context, r.reason, muted: true),
        ),
        OfficeErpColumn(
          label: 'Requested',
          flex: 2,
          hideBelow: 1000,
          sortValue: (r) => r.requestedAt.toIso8601String(),
          cell: (r) => OfficeErpCell.mono(context, DateFormat('yyyy-MM-dd').format(r.requestedAt)),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.status.index,
          cell: (r) => OfficeErpChip(r.status.name.toUpperCase(), color: _requestTone(r.status)),
        ),
      ],
    );

    return OfficeErpMasterDetail(
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(filters: [
          OfficeErpPickFilter(
            label: 'Status',
            options: {for (final s in ChangeRequestStatus.values) s.name: s.name.toUpperCase()},
            counts: statusCounts,
            hidden: _hiddenReqStatus,
            storageKey: 'duty_hub_req_status',
            onChanged: (h) => setState(() => _hiddenReqStatus = h),
          ),
        ]),
        child: table,
      ),
      detail: (wide && selected != null)
          ? _requestPanel(selected, onClose: () => setState(() => _selectedRequestId = null))
          : null,
    );
  }

  Widget _requestPanel(DutyChangeRequest r, {VoidCallback? onClose}) {
    final empName = _empNameOf(r.employeeId);
    return OfficeErpDetailPanel(
      title: empName,
      subtitle: '${r.requestedAction.name.toUpperCase()} (${r.requestedValue ?? '-'}%)',
      chips: [OfficeErpChip(r.status.name.toUpperCase(), color: _requestTone(r.status))],
      onClose: onClose,
      actions: [
        if (_isChairman && r.status == ChangeRequestStatus.pending) ...[
          TextButton(
            onPressed: () => _decideRequest(r, false),
            child: const Text('Deny'),
          ),
          FilledButton(
            onPressed: () => _decideRequest(r, true),
            child: const Text('Approve'),
          ),
        ],
      ],
      children: [
        OfficeErpFacts(title: 'Request', facts: [
          ('Reason', r.reason),
          ('Status', r.status.name.toUpperCase()),
          ('Year', '${r.year}'),
          ('Requested by', r.requestedBy),
          ('Requested at', DateFormat('yyyy-MM-dd HH:mm').format(r.requestedAt)),
          if (r.decidedBy != null) ('Decided by', r.decidedBy!),
          if (r.decisionReason != null) ('Decision', r.decisionReason!),
        ]),
      ],
    );
  }

  Future<void> _decideRequest(DutyChangeRequest req, bool approve) async {
    final inc = _increments[req.employeeId];
    if (inc == null) return;
    final res = DutyRules.decideIncrementChangeRequest(
      request: req,
      incrementRecord: inc,
      approve: approve,
      chairmanId: widget.userId,
      decisionReason: approve ? 'Approved by Chairman' : 'Denied by Chairman',
    );
    await DutyStorageService.saveChangeRequest(res.request);
    if (res.updatedIncrement != null) {
      await DutyStorageService.saveIncrementRecord(res.updatedIncrement!);
      await DutyStorageService.applyIncrementToSalaryHistory(
        record: res.updatedIncrement!,
        approvedBy: widget.userId,
      );
    }
    await _loadAll();
  }
}
