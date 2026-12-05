// lib/pages/office/employee_management_tab.dart
//
// Employees + daily attendance (Finance tabs 1 and 2). Rebuilt 2026-12-02 on
// the Office ERP kit (lib/widgets/erp/office_erp.dart): slim action row
// (hosted by finance_page.dart, which draws the title) · Active / Offboarded
// tabs · stat strip · toolbar (date, search, show/hide filters for department,
// designation and attendance status) · dense sortable roster table · record
// panel on the right (bottom sheet on narrow screens). The month calendar
// stays a grid. Styling only: the roster is built by the same code as before
// and every attendance edit still goes through _saveRecordInstantly →
// FinanceLocalStorage.saveAttendanceRecord. Colours come from context.comfort.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../theme/role_theme_provider.dart';
import '../../services/finance_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/camp_session_service.dart';
import '../../services/zkteco_network_service.dart';
import '../../services/sync_service.dart';
import 'bulk_attendance_dialog.dart';
import 'holiday_manager_dialog.dart';
import 'employee_detail_page.dart';
import 'offboard_dialog.dart';
import '../../widgets/gmwf_pickers.dart';
import 'finance_report_helper.dart';

/// One roster line: the attendance record of the day plus the fields the
/// table shows (worked out once per build, not once per cell).
class _RosterRow {
  _RosterRow(this.record, this.empId, this.name, this.role, this.dept, this.pin);
  final Map<String, dynamic> record;
  final String empId;
  final String name;
  final String role;
  final String dept;
  final String pin;

  String get status => (record['status']?.toString() ?? 'absent').toLowerCase();
}

/// One offboarded employee line.
class _OffRow {
  _OffRow(this.emp, this.empId, this.name, this.role, this.dept, this.pin, this.reason, this.detailedReason, this.offboardedAt, this.advance);
  final Map<String, dynamic> emp;
  final String empId;
  final String name;
  final String role;
  final String dept;
  final String pin;
  final String reason;
  final String detailedReason;
  final DateTime? offboardedAt;
  final double advance;

  String get offboardedLabel => offboardedAt == null ? 'Archived' : GmwfDates.dmy(offboardedAt!);
}

class EmployeeManagementTab extends StatefulWidget {
  final String branchId;
  final String userRole;
  final DateTime date;
  final ValueChanged<DateTime> onDateChanged;
  final VoidCallback onAddEmployee;
  final Function(BuildContext context, String? employeeId)? onEditEmployee;
  final String departmentFilter;
  final List<Map<String, dynamic>> branches;

  const EmployeeManagementTab({
    super.key,
    required this.branchId,
    this.userRole = 'Admin',
    required this.date,
    required this.onDateChanged,
    required this.onAddEmployee,
    this.onEditEmployee,
    this.departmentFilter = 'all',
    this.branches = const [],
  });

  @override
  State<EmployeeManagementTab> createState() => _EmployeeManagementTabState();
}

class _EmployeeManagementTabState extends State<EmployeeManagementTab> {
  final Map<String, Map<String, dynamic>> _draftRecords = {};
  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedDeptFilter = 'all';
  String _searchQuery = '';
  bool _isViewingOffboarded = false;
  StreamSubscription? _punchSubscription;

  // Show / hide filters (OfficeErpPickFilter). Departments and designations are
  // remembered on this PC; the attendance status filter resets like before.
  late Set<String> _hiddenDepts = OfficeErpPickFilter.loadHidden('emp_mgmt_departments');
  late Set<String> _hiddenRoles = OfficeErpPickFilter.loadHidden('emp_mgmt_designations');
  Set<String> _hiddenStatuses = <String>{};

  // Record panel: selected row (wide) or the row open in the bottom sheet.
  String? _selectedKey;
  String? _sheetKey;
  // Ticked rows for bulk marking.
  final Set<String> _checked = <String>{};
  bool _bulkBusy = false;
  final ValueNotifier<int> _panelTick = ValueNotifier<int>(0);
  Map<String, _RosterRow> _lastRows = {};
  Map<String, _OffRow> _lastOffRows = {};

  // Month figures per employee, worked out at most once per build.
  final Map<String, Map<String, dynamic>> _statsCache = {};

  // Calendar filter state
  bool _isSyncing = false;

  static const _statusOrder = ['present', 'late', 'leave', 'absent', 'holiday', 'off'];

  @override
  void initState() {
    super.initState();
    _selectedDeptFilter = widget.departmentFilter;

    // Realtime punch listener
    _punchSubscription = ZkTecoNetworkService.punchStream.listen((punch) {
      if (mounted) setState(() {});
    });

    // Ensure all finance & employee Hive boxes are open before reading/rendering
    FinanceLocalStorage.ensureBoxesOpen().then((_) {
      if (mounted) setState(() {});
    });

    // Auto-sync hardware punches & firestore
    _syncPunches(widget.date);
  }

  @override
  void didUpdateWidget(covariant EmployeeManagementTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _selectedDeptFilter = 'all';
      _syncPunches(widget.date);
    } else if (oldWidget.date != widget.date) {
      _syncPunches(widget.date);
    }
    if (oldWidget.departmentFilter != widget.departmentFilter) {
      _selectedDeptFilter = widget.departmentFilter;
    }
  }

  @override
  void dispose() {
    _punchSubscription?.cancel();
    _searchCtrl.dispose();
    _panelTick.dispose();
    super.dispose();
  }

  Future<void> _syncPunches([DateTime? targetDate, bool force = false]) async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);
    try {
      final d = targetDate ?? widget.date;
      final dateStr = DateFormat('yyyy-MM-dd').format(d);
      if (force) {
        await FinanceLocalStorage.downloadEmployees(widget.branchId, force: true);
        await FinanceLocalStorage.deduplicateEmployeeRecords();
        await FinanceLocalStorage.downloadAttendance(widget.branchId, specificDateStr: dateStr, force: true);
      } else {
        // Fetch cloud attendance for target date and ensure employees box is populated
        await FinanceLocalStorage.downloadAttendance(widget.branchId, specificDateStr: dateStr);
        unawaited(FinanceLocalStorage.downloadEmployees(widget.branchId));
      }
      await ZkTecoNetworkService.processPendingUnmappedPunches();
      if (mounted) setState(() {});

      unawaited(Future(() async {
        try {
          await ZkTecoNetworkService.syncAllDevices();
          await ZkTecoNetworkService.syncAllRecordedAttendanceToFirestore();
          if (mounted) setState(() {});
        } catch (_) {}
      }));
    } catch (e) {
      debugPrint('[EmployeeManagementTab] _syncPunches error: $e');
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  Future<void> _saveRecordInstantly(String empId, Map<String, dynamic> record) async {
    _draftRecords[empId] = record;
    setState(() {});
    try {
      await FinanceLocalStorage.saveAttendanceRecord(
        branchId: widget.branchId,
        data: record,
        performedBy: LocalStorageService.getActiveUsername(),
      );
    } catch (e) {
      debugPrint('[EmployeeManagementTab] saveRecord error: $e');
    }
  }

  // ── Shared dialog shell (same look as offboard_dialog.dart) ────────────────
  Widget _dialogShell(
    BuildContext ctx, {
    required IconData icon,
    Color? tone,
    required String title,
    String? subtitle,
    required Widget body,
    List<Widget> actions = const [],
    List<Widget> headerActions = const [],
    double maxWidth = 480,
    double maxHeight = 720,
    bool scrollBody = true,
    VoidCallback? onClose,
  }) {
    final c = ctx.comfort;
    final t = tone ?? c.brand;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: t.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Icon(icon, color: t, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(title, style: GText.body1Bold(c.textPrimary)),
                        if (subtitle != null && subtitle.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(subtitle, style: GText.caption(c.textSecondary)),
                        ],
                      ],
                    ),
                  ),
                  ...headerActions,
                  IconButton(
                    tooltip: 'Close',
                    onPressed: onClose ?? () => Navigator.pop(ctx),
                    icon: Icon(GIcons.close, color: c.textSecondary),
                  ),
                ],
              ),
            ),
            Flexible(
              child: scrollBody
                  ? SingleChildScrollView(padding: const EdgeInsets.all(20), child: body)
                  : Padding(padding: const EdgeInsets.all(20), child: body),
            ),
            if (actions.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 12,
                  runSpacing: 8,
                  children: actions,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Slim tinted notice used for the holiday / cross-branch / unmapped banners.
  Widget _notice({required IconData icon, required Color tone, required Widget content, List<Widget> trailing = const []}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.10),
          borderRadius: OfficeErp.radius,
          border: Border.all(color: tone.withValues(alpha: 0.35)),
        ),
        child: Row(children: [
          Icon(icon, size: 16, color: tone),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: DefaultTextStyle.merge(style: GText.caption(c.textPrimary), child: content)),
          ...trailing,
        ]),
      ),
    );
  }

  // ── Employee Removal Helper (Local & Firestore Queue) ──────────────────────
  // ignore: unused_element
  Future<void> _confirmWipeAllEmployees() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _dialogShell(
          ctx,
          icon: GIcons.warning,
          tone: c.danger,
          title: 'Wipe All Employees?',
          onClose: () => Navigator.pop(ctx, false),
          body: Text(
            'This will delete all employees from local storage and enqueue deletion requests for Firestore sync when connected.\n\nAre you sure you want to proceed?',
            style: GText.body2(c.textSecondary).copyWith(height: 1.4),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              child: const Text('Delete All Staff'),
            ),
          ],
        );
      },
    );

    if (ok == true) {
      final removed = await FinanceLocalStorage.deleteAllEmployeesAndEnqueue(
        performedBy: LocalStorageService.getActiveUsername(),
      );
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(content: Text('✅ Removed $removed employees from local storage & enqueued cloud deletes.')),
        );
        setState(() {});
      }
    }
  }

  // ── Month Metrics & Attendance % Helper ────────────────────────────────────
  Map<String, dynamic> _computeEmployeeMonthStats(String empId, String monthKey, {String? pin, String? name}) {
    try {
      var resolvedId = empId;
      if (resolvedId.isEmpty && pin != null && pin.isNotEmpty) {
        final found = FinanceLocalStorage.getEmployee(pin);
        if (found != null) {
          resolvedId = (found['localId'] ?? found['id'] ?? '').toString();
        }
      }
      if (resolvedId.isEmpty && name != null && name.isNotEmpty) {
        final found = FinanceLocalStorage.getEmployee(name);
        if (found != null) {
          resolvedId = (found['localId'] ?? found['id'] ?? '').toString();
        }
      }
      final summary = FinanceLocalStorage.getPayrollAttendanceSummary(resolvedId, monthKey);
      final totalDays = (summary['totalDays'] as num?)?.toInt() ?? 30;
      final workingDays = (summary['workingDays'] as num?)?.toDouble() ?? 0.0;
      final totalEmployed = (summary['totalEmployedDays'] as num?)?.toInt() ?? totalDays;

      // Calculate attendance percentage
      double pct = 0.0;
      if (totalEmployed > 0) {
        pct = ((workingDays / totalEmployed) * 100).clamp(0.0, 100.0);
      }

      return {
        'totalDays': totalDays,
        'workingDays': workingDays.round(),
        'employedDays': totalEmployed,
        'percentage': pct,
        'summary': summary,
      };
    } catch (_) {
      return {'totalDays': 30, 'workingDays': 0, 'employedDays': 30, 'percentage': 0.0, 'summary': null};
    }
  }

  /// Same figures as [_computeEmployeeMonthStats], kept for the rest of this build
  /// so the table cell, the sort and the panel do not each recompute them.
  Map<String, dynamic> _statsFor(_RosterRow r, String monthKey) {
    return _statsCache.putIfAbsent('${r.empId}|${r.pin}|${r.name}|$monthKey',
        () => _computeEmployeeMonthStats(r.empId, monthKey, pin: r.pin, name: r.name));
  }

  // ── Look-ups for the show / hide filters ──────────────────────────────────
  String _deptKey(Object? raw) {
    final s = (raw ?? '').toString().trim();
    return FinanceLocalStorage.normalizeDepartment(s.isEmpty ? 'Office' : s);
  }

  String _roleKey(Object? raw) {
    final s = (raw ?? '').toString().trim();
    return (s.isEmpty ? 'Staff' : s).toLowerCase();
  }

  /// Label + tone + icon for an attendance status (semantic tokens only).
  (String, Color, IconData) _statusLook(String status) {
    final c = context.comfort;
    switch (status) {
      case 'present':
        return ('Present', c.success, GIcons.checkCircle);
      case 'late':
        return ('Late', c.warning, GIcons.time);
      case 'leave':
        return ('On leave', c.info, Icons.beach_access_rounded);
      case 'holiday':
        return ('Holiday', c.accent, GIcons.event);
      case 'off':
        return ('Off day', c.textMuted, GIcons.calendar);
      case 'absent':
      default:
        return ('Absent', c.danger, GIcons.cancel);
    }
  }

  Color _pctTone(double pct) {
    final c = context.comfort;
    return pct >= 85 ? c.success : (pct >= 60 ? c.warning : c.danger);
  }

  Widget _initialsAvatar(String name, {double size = 28, Color? tone}) {
    final c = context.comfort;
    final t = tone ?? c.brand;
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: t.withValues(alpha: 0.12),
      child: Text(
        name.isNotEmpty ? name[0].toUpperCase() : '?',
        style: GText.caption(t).copyWith(fontWeight: FontWeight.w700, fontSize: size * 0.42),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final dateStr = DateFormat('yyyy-MM-dd').format(widget.date);
    final monthKey = DateFormat('yyyy-MM').format(widget.date);

    if (!Hive.isBoxOpen(LocalStorageService.employeesBox) || !Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
      return Scaffold(
        backgroundColor: c.background,
        body: Center(
          child: CircularProgressIndicator(color: c.brand),
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: ValueListenableBuilder(
        valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.employeesBox),
        builder: (ctx, Box empBox, _) {
          return ValueListenableBuilder(
            valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.attendanceBox),
            builder: (ctx, Box attBox, _) {
              _statsCache.clear();

              // 1. Fetch active employees
              final allEmployees = FinanceLocalStorage.getEmployees(widget.branchId).where((e) {
                final isActive = e['isActive'] as bool? ?? true;
                if (!isActive) return false;
                if (e['isDeleted'] == true || e['deleted'] == true) return false;
                final status = (e['status'] ?? e['employeeStatus'] ?? '').toString().trim().toLowerCase();
                if (status.contains('left') ||
                    status.contains('offboard') ||
                    status.contains('kick') ||
                    status.contains('terminat') ||
                    status.contains('archived') ||
                    status.contains('inactive')) {
                  return false;
                }
                return true;
              }).toList();

              // Department filter
              final filteredByDept = allEmployees.where((e) {
                if (_selectedDeptFilter != 'all') {
                  final dept = FinanceLocalStorage.normalizeDepartment(e['department']?.toString() ?? 'Other');
                  final target = FinanceLocalStorage.normalizeDepartment(_selectedDeptFilter);
                  if (dept.toLowerCase() != target.toLowerCase()) return false;
                }
                return true;
              }).toList();

              // 2. Attendance database records for date
              final dbRecords = FinanceLocalStorage.getAttendanceForDate(widget.branchId, dateStr);
              final isSunday = widget.date.weekday == DateTime.sunday;

              final records = filteredByDept.map((emp) {
                var empId = (emp['localId'] ?? emp['id'] ?? emp['employeeId'] ?? '').toString();
                if (empId.isEmpty) {
                  for (final key in FinanceLocalStorage.employeesBox.keys) {
                    final val = FinanceLocalStorage.employeesBox.get(key);
                    if (val == emp || (val is Map && val['name'] == emp['name'])) {
                      empId = key.toString();
                      emp['localId'] = empId;
                      emp['id'] = empId;
                      FinanceLocalStorage.employeesBox.put(key, emp);
                      break;
                    }
                  }
                }
                final altId = (emp['id'] ?? emp['localId'] ?? emp['remoteId'] ?? '').toString();
                final empDept = (emp['department'] ?? 'Office').toString();

                final cred = ZkTecoNetworkService.getCredentialByEntityId(empId);
                final pin = cred?.biometricPin.isNotEmpty == true
                    ? cred!.biometricPin.trim()
                    : (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();

                final matchingDbRecs = dbRecords.where((r) {
                  final rEmpId = r['employeeId']?.toString();
                  if (rEmpId == empId || (altId.isNotEmpty && rEmpId == altId)) return true;
                  if (pin.isNotEmpty && (r['pin']?.toString() == pin || r['biometricPin']?.toString() == pin || r['employeeId']?.toString() == pin)) {
                    // Exclusivity: if attendance explicitly belongs to another existing employee, don't cross-claim
                    if (rEmpId != null && rEmpId.isNotEmpty && rEmpId != empId && rEmpId != altId) {
                      final other = FinanceLocalStorage.getEmployee(rEmpId);
                      if (other != null) return false;
                    }
                    return true;
                  }
                  return false;
                }).toList();

                Map<String, dynamic>? mergedDbRec;
                for (final m in matchingDbRecs) {
                  mergedDbRec = FinanceLocalStorage.mergeAttendanceRecordMaps(mergedDbRec, m);
                }

                final empRole = (emp['role'] ?? emp['designation'] ?? '').toString();
                final holInfo = FinanceLocalStorage.getHolidayForDate(
                  branchId: widget.branchId,
                  dateStr: dateStr,
                  employeeId: empId,
                  department: empDept,
                  role: empRole,
                );
                final bool isHoliday = holInfo != null && holInfo['isHoliday'] == true;
                final bool isOnDuty = holInfo != null && holInfo['isOnDuty'] == true;
                final String? holName = holInfo != null ? holInfo['name']?.toString() : null;

                final Map<String, dynamic> defaultRec = {
                  'employeeId': empId,
                  'date': dateStr,
                  'status': isSunday ? 'off' : (isHoliday ? 'holiday' : 'absent'),
                  'leaveType': null,
                  'checkInTime': null,
                  'arrivalTime': null,
                  'checkOutTime': null,
                  'departureTime': null,
                  'note': isHoliday ? (holName ?? 'Public Holiday') : (isOnDuty ? 'Holiday Duty' : null),
                  'overtimeDuration': null,
                };

                final baseRec = mergedDbRec ?? defaultRec;
                final record = _draftRecords.containsKey(empId)
                    ? Map<String, dynamic>.from(_draftRecords[empId]!)
                    : Map<String, dynamic>.from(baseRec);

                // Detect presence if real punch times exist and status isn't explicitly marked non-present
                final hasRealPunch = FinanceLocalStorage.hasAnyPunch(record);
                final curStatus = (record['status'] ?? '').toString().toLowerCase().trim();
                final bool isExplicitNonPresent = curStatus == 'absent' || curStatus == 'leave' || curStatus == 'holiday' || curStatus == 'off';

                if (!isExplicitNonPresent && hasRealPunch && curStatus != 'late') {
                  record['status'] = 'present';
                }

                record['employeeId'] = empId;
                record['localId'] = empId;
                record['id'] = empId;
                record['name'] = emp['name'] ?? 'Employee';
                record['role'] = emp['role'] ?? emp['designation'] ?? 'Staff';
                final bool branchHasCamps = CampSessionService.hasCampsForBranch(widget.branchId) || CampSessionService.isKarachiFamily(widget.branchId);
                record['department'] = empDept;
                record['pin'] = pin;
                record['shiftHours'] = emp['shiftHours'] ?? emp['workingHours'] ?? '09:00 - 17:00';
                record['camps'] = branchHasCamps ? (emp['camps'] ?? (emp['camp'] != null ? [emp['camp']] : null)) : null;
                record['sessions'] = branchHasCamps ? emp['sessions'] : null;
                if (mergedDbRec != null && mergedDbRec['shifts'] != null) {
                  record['shifts'] = mergedDbRec['shifts'];
                }

                // [MULTI-SHIFT FIX] If this employee has multiple sessions but no shift
                // punches yet today, pre-populate placeholder shift rows so the UI shows
                // Morning / Evening rows ready to be filled in (Ali, Iqra etc.)
                final sessions = branchHasCamps ? emp['sessions'] : null;
                if (branchHasCamps &&
                    (record['shifts'] == null || (record['shifts'] is Map && (record['shifts'] as Map).isEmpty)) &&
                    sessions is List && sessions.length > 1) {
                  final placeholderShifts = <String, dynamic>{};
                  for (final sess in sessions) {
                    if (sess is Map) {
                      final sessionName = (sess['session'] ?? 'morning').toString().toLowerCase();
                      final camp = (sess['camp'] ?? '').toString();
                      placeholderShifts[sessionName] = {
                        'session': sessionName,
                        'branchId': (emp['branchId'] ?? 'karachi').toString(),
                        'branchName': camp.isNotEmpty ? camp : 'Office',
                        'location': camp.isNotEmpty ? camp : 'Office',
                        'checkInTime': null,
                        'arrivalTime': null,
                        'checkInTimestamp': null,
                        'checkOutTime': null,
                        'departureTime': null,
                        'checkOutTimestamp': null,
                        'status': 'absent',
                        'source': 'placeholder',
                      };
                    }
                  }
                  if (placeholderShifts.isNotEmpty) {
                    record['shifts'] = placeholderShifts;
                  }
                }

                return record;
              }).toList();

              // Compute Summary Counts
              int presentCount = 0, lateCount = 0, leaveCount = 0, absentCount = 0, holidayCount = 0;
              for (final r in records) {
                final s = (r['status']?.toString() ?? 'absent').toLowerCase();
                if (s == 'present') {
                  presentCount++;
                } else if (s == 'late') {
                  lateCount++;
                } else if (s == 'leave') {
                  leaveCount++;
                } else if (s == 'holiday') {
                  holidayCount++;
                } else if (s == 'absent') {
                  absentCount++;
                }
              }

              // Roster rows (the identity fallback of the old row builder, done once).
              final rows = records.map(_toRosterRow).toList();

              // Filter by status / department / designation (show-hide) & search query
              final visibleRows = rows.where((row) {
                final r = row.record;
                if (_hiddenStatuses.isNotEmpty && _hiddenStatuses.contains((r['status']?.toString() ?? '').toLowerCase())) return false;
                if (_hiddenDepts.isNotEmpty && _hiddenDepts.contains(_deptKey(r['department']))) return false;
                if (_hiddenRoles.isNotEmpty && _hiddenRoles.contains(_roleKey(r['role']))) return false;
                if (_searchQuery.isNotEmpty) {
                  final q = _searchQuery.toLowerCase();
                  final name = (r['name'] ?? '').toString().toLowerCase();
                  final role = (r['role'] ?? '').toString().toLowerCase();
                  final dept = (r['department'] ?? '').toString().toLowerCase();
                  final pin = (r['pin'] ?? '').toString().toLowerCase();
                  if (!name.contains(q) && !role.contains(q) && !dept.contains(q) && !pin.contains(q)) {
                    return false;
                  }
                }
                return true;
              }).toList();

              final offboardedEmployees = FinanceLocalStorage.getOffboardedEmployees(widget.branchId);
              final filteredOffboarded = offboardedEmployees.where((emp) {
                if (_selectedDeptFilter != 'all') {
                  final dept = FinanceLocalStorage.normalizeDepartment(emp['department']?.toString() ?? 'Other');
                  final target = FinanceLocalStorage.normalizeDepartment(_selectedDeptFilter);
                  if (dept.toLowerCase() != target.toLowerCase()) return false;
                }
                if (_hiddenDepts.isNotEmpty && _hiddenDepts.contains(_deptKey(emp['department']))) return false;
                if (_hiddenRoles.isNotEmpty && _hiddenRoles.contains(_roleKey(emp['role'] ?? emp['designation']))) return false;
                if (_searchQuery.isNotEmpty) {
                  final q = _searchQuery.toLowerCase();
                  final name = (emp['name'] ?? '').toString().toLowerCase();
                  final role = (emp['role'] ?? emp['designation'] ?? '').toString().toLowerCase();
                  final dept = (emp['department'] ?? '').toString().toLowerCase();
                  final pin = (emp['pin'] ?? emp['biometricPin'] ?? '').toString().toLowerCase();
                  if (!name.contains(q) && !role.contains(q) && !dept.contains(q) && !pin.contains(q)) {
                    return false;
                  }
                }
                return true;
              }).toList();
              final offRows = filteredOffboarded.map(_toOffRow).toList();

              _lastRows = {for (final r in rows) r.empId: r};
              _lastOffRows = {for (final r in offRows) r.empId: r};
              if (_sheetKey != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _panelTick.value++;
                });
              }

              return _buildPage(
                monthKey: monthKey,
                dateStr: dateStr,
                isSunday: isSunday,
                allEmployees: allEmployees,
                offboardedEmployees: offboardedEmployees,
                rows: rows,
                visibleRows: visibleRows,
                offRows: offRows,
                present: presentCount,
                late: lateCount,
                leave: leaveCount,
                absent: absentCount,
                holiday: holidayCount,
              );
            },
          );
        },
      ),
    );
  }

  _RosterRow _toRosterRow(Map<String, dynamic> record) {
    var empId = record['employeeId']?.toString() ?? '';
    final name = record['name']?.toString() ?? 'Employee';
    final role = record['role']?.toString() ?? 'Staff';
    final dept = record['department']?.toString() ?? 'Office';
    final pin = record['pin']?.toString() ?? '';

    // Robust fallback for empId if empty
    if (empId.isEmpty) {
      empId = (record['localId'] ?? record['id'] ?? '').toString();
    }
    if (empId.isEmpty && pin.isNotEmpty) {
      final found = FinanceLocalStorage.getEmployee(pin);
      if (found != null) {
        empId = (found['localId'] ?? found['id'] ?? '').toString();
      }
    }
    if (empId.isEmpty && name.isNotEmpty) {
      final found = FinanceLocalStorage.getEmployee(name);
      if (found != null) {
        empId = (found['localId'] ?? found['id'] ?? '').toString();
      }
    }
    return _RosterRow(record, empId, name, role, dept, pin);
  }

  _OffRow _toOffRow(Map<String, dynamic> emp) {
    final empId = (emp['localId'] ?? emp['id'] ?? '').toString();
    final name = emp['name']?.toString() ?? 'Employee';
    final role = (emp['role'] ?? emp['designation'] ?? 'Staff').toString();
    final dept = emp['department']?.toString() ?? 'Office';
    final pin = (emp['pin'] ?? emp['biometricPin'] ?? '').toString();

    final details = emp['offboardingDetails'] is Map ? emp['offboardingDetails'] as Map : null;
    final reason = details?['reason'] ?? emp['offboardingStatus'] ?? emp['status'] ?? 'Offboarded';
    final detailedReason = details?['detailedReason']?.toString() ?? '';
    final offboardedAtStr = details?['offboardedAt']?.toString() ?? emp['updatedAt']?.toString();
    DateTime? offboardedAt;
    if (offboardedAtStr != null && offboardedAtStr.isNotEmpty) {
      offboardedAt = DateTime.tryParse(offboardedAtStr);
    }
    final advance = (emp['currentAdvanceBalance'] as num?)?.toDouble() ?? 0.0;
    return _OffRow(emp, empId, name, role, dept, pin, reason.toString(), detailedReason, offboardedAt, advance);
  }

  // ── Page ───────────────────────────────────────────────────────────────────
  Widget _buildPage({
    required String monthKey,
    required String dateStr,
    required bool isSunday,
    required List<Map<String, dynamic>> allEmployees,
    required List<Map<String, dynamic>> offboardedEmployees,
    required List<_RosterRow> rows,
    required List<_RosterRow> visibleRows,
    required List<_OffRow> offRows,
    required int present,
    required int late,
    required int leave,
    required int absent,
    required int holiday,
  }) {
    final c = context.comfort;
    final wide = OfficeErp.wide(context);

    // Show / hide filter options (from active + offboarded staff, one pass).
    final deptCounts = <String, int>{};
    final roleCounts = <String, int>{};
    final roleLabels = <String, String>{};
    void countEmp(Object? dept, Object? role) {
      final d = _deptKey(dept);
      deptCounts[d] = (deptCounts[d] ?? 0) + 1;
      final rk = _roleKey(role);
      roleCounts[rk] = (roleCounts[rk] ?? 0) + 1;
      roleLabels.putIfAbsent(rk, () {
        final s = (role ?? '').toString().trim();
        return s.isEmpty ? 'Staff' : s;
      });
    }

    if (_isViewingOffboarded) {
      for (final e in offboardedEmployees) {
        countEmp(e['department'], e['role'] ?? e['designation']);
      }
    } else {
      for (final r in rows) {
        countEmp(r.record['department'], r.record['role']);
      }
    }
    final deptOptions = {for (final d in (deptCounts.keys.toList()..sort())) d: d};
    final roleKeys = roleCounts.keys.toList()..sort((a, b) => roleLabels[a]!.toLowerCase().compareTo(roleLabels[b]!.toLowerCase()));
    final roleOptions = {for (final k in roleKeys) k: roleLabels[k]!};

    final statusCounts = <String, int>{};
    for (final r in rows) {
      final s = (r.record['status']?.toString() ?? '').toLowerCase();
      statusCounts[s] = (statusCounts[s] ?? 0) + 1;
    }
    final statusOptions = <String, String>{
      for (final s in _statusOrder) s: _statusLook(s).$1,
      for (final s in statusCounts.keys)
        if (!_statusOrder.contains(s)) s: s.isEmpty ? 'Not set' : s,
    };

    final filters = <Widget>[
      if (!_isViewingOffboarded) _dateNavigator(isSunday),
      if (deptOptions.length > 1)
        OfficeErpPickFilter(
          label: 'Departments',
          storageKey: 'emp_mgmt_departments',
          options: deptOptions,
          counts: deptCounts,
          hidden: _hiddenDepts,
          onChanged: (h) => setState(() => _hiddenDepts = h),
        ),
      if (roleOptions.length > 1)
        OfficeErpPickFilter(
          label: 'Designations',
          storageKey: 'emp_mgmt_designations',
          options: roleOptions,
          counts: roleCounts,
          hidden: _hiddenRoles,
          onChanged: (h) => setState(() => _hiddenRoles = h),
        ),
      if (!_isViewingOffboarded)
        OfficeErpPickFilter(
          label: 'Attendance',
          options: statusOptions,
          counts: statusCounts,
          hidden: _hiddenStatuses,
          onChanged: (h) => setState(() => _hiddenStatuses = h),
        ),
    ];

    final toolbar = OfficeErpToolbar(
      search: _searchCtrl,
      searchHint: 'Search by name, PIN, role...',
      onSearch: (v) => setState(() => _searchQuery = v.trim()),
      filters: filters,
    );

    // Header (user, 2026-12-03): the tabs keep their full width, the four
    // secondary actions are an icon group (⋮ menu when the row is narrow) and
    // Register Employee is the one full button. Same actions as before.
    final menuActions = <OfficeErpAction>[
      // No Sync button here (user, 2026-12-05): punches still sync on their own.
      if (!_isViewingOffboarded)
        OfficeErpAction(
          label: 'Calendar',
          icon: GIcons.calendar,
          onPressed: _openMonthCalendar,
        ),
      OfficeErpAction(
        label: 'Monthly Grid',
        icon: GIcons.gridView,
        onPressed: () {
          final t = RoleThemeScope.dataOf(context);
          BulkAttendanceDialog.open(
            context: context,
            branchId: widget.branchId,
            theme: t,
            onSaved: () => setState(() {}),
          );
        },
      ),
      OfficeErpAction(
        label: 'Holidays & Off Days',
        icon: GIcons.event,
        onPressed: _openHolidayManager,
      ),
    ];

    final actions = <Widget>[
      FilledButton.icon(
        onPressed: widget.onAddEmployee,
        icon: const Icon(GIcons.memberAdd, size: 16),
        label: const Text('Register Employee'),
      ),
    ];

    final tabs = OfficeErpTabs(
      labels: const ['Active Staff', 'Offboarded'],
      icons: const [GIcons.users, GIcons.noAccess],
      counts: [allEmployees.length, offboardedEmployees.length],
      selected: _isViewingOffboarded ? 1 : 0,
      onChanged: (i) => setState(() {
        _isViewingOffboarded = i == 1;
        _selectedKey = null;
      }),
    );

    if (_isViewingOffboarded) {
      final withAdvance = offRows.where((r) => r.advance > 0).length;
      final selected = _selectedKey == null ? null : offRows.where((r) => r.empId == _selectedKey).firstOrNull;
      return OfficeErpPage(
        title: 'Employees',
        subtitle: 'Offboarded staff archive',
        icon: GIcons.employee,
        breadcrumbs: const ['Finance'],
        actions: actions,
        menuActions: menuActions,
        tabs: tabs,
        banner: _notice(
          icon: Icons.archive_rounded,
          tone: c.info,
          content: Text(
            'Offboarded Staff Archive (${offRows.length}) · Historical attendance, profile records, and payroll settlements are preserved here permanently.',
          ),
        ),
        stats: OfficeErpStatStrip([
          OfficeErpStat(label: 'Offboarded', value: '${offRows.length}', icon: GIcons.noAccess, color: c.textSecondary),
          OfficeErpStat(label: 'Advance outstanding', value: '$withAdvance', icon: GIcons.money, color: withAdvance > 0 ? c.danger : c.textMuted),
          OfficeErpStat(label: 'Cleared', value: '${offRows.length - withAdvance}', icon: GIcons.checkCircle, color: c.success),
        ]),
        child: OfficeErpMasterDetail(
          master: OfficeErpCard(toolbar: toolbar, child: _buildOffboardedTable(offRows, selected, wide)),
          detail: (wide && selected != null) ? _offPanel(selected, onClose: () => setState(() => _selectedKey = null)) : null,
        ),
      );
    }

    final selected = _selectedKey == null ? null : visibleRows.where((r) => r.empId == _selectedKey).firstOrNull;
    // Ticked rows that are still on screen (filters may hide some).
    final visibleIds = {for (final r in visibleRows) r.empId};
    _checked.removeWhere((id) => !_lastRows.containsKey(id));
    final card = OfficeErpCard(
      toolbar: toolbar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _bulkBar(visibleRows, visibleIds, monthKey, isSunday),
          Expanded(child: _buildRosterTable(visibleRows, monthKey, isSunday, selected, wide)),
        ],
      ),
    );

    return OfficeErpPage(
      title: 'Employees',
      subtitle: 'Staff roster and daily attendance',
      icon: GIcons.employee,
      breadcrumbs: const ['Finance'],
      actions: actions,
      menuActions: menuActions,
      tabs: tabs,
      banner: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHolidayBanner(widget.date),
          _buildCrossBranchBanner(dateStr),
          _buildUnmappedPunchesBanner(),
        ],
      ),
      stats: OfficeErpStatStrip([
        OfficeErpStat(
          label: 'All Staff',
          value: '${allEmployees.length}',
          caption: isSunday ? 'Sunday' : null,
          icon: GIcons.users,
          onTap: () => setState(() => _hiddenStatuses = <String>{}),
        ),
        OfficeErpStat(label: 'Present', value: '$present', icon: GIcons.checkCircle, color: c.success, onTap: () => _onlyStatus('present')),
        OfficeErpStat(label: 'Late', value: '$late', icon: GIcons.time, color: c.warning, onTap: () => _onlyStatus('late')),
        OfficeErpStat(label: 'On Leave', value: '$leave', icon: Icons.beach_access_rounded, color: c.info, onTap: () => _onlyStatus('leave')),
        OfficeErpStat(label: 'Absent', value: '$absent', icon: GIcons.cancel, color: c.danger, onTap: () => _onlyStatus('absent')),
        OfficeErpStat(label: 'Holiday', value: '$holiday', icon: GIcons.event, color: c.accent, onTap: () => _onlyStatus('holiday')),
      ]),
      child: OfficeErpMasterDetail(
        master: card,

        detail: (wide && selected != null)
            ? _activePanel(selected, monthKey, isSunday, onClose: () => setState(() => _selectedKey = null))
            : null,
      ),
    );
  }

  /// Stat strip tap: show only this status (tapping it again shows all, like the old pill).
  void _onlyStatus(String status) {
    setState(() {
      // Every other status is hidden (unknown ones too, as the old single-status filter did).
      final others = <String>{
        ..._statusOrder,
        for (final r in _lastRows.values) (r.record['status']?.toString() ?? '').toLowerCase(),
      }..remove(status);
      final alreadyOnly = _hiddenStatuses.length == others.length && _hiddenStatuses.containsAll(others);
      _hiddenStatuses = alreadyOnly ? <String>{} : others;
    });
  }

  void _openHolidayManager() {
    HolidayManagerDialog.open(
      context: context,
      branchId: widget.branchId,
      branches: widget.branches,
      userRole: widget.userRole,
      onSaved: () => setState(() {}),
    );
  }

  // ── Date navigator (toolbar) ──────────────────────────────────────────────
  Widget _dateNavigator(bool isSunday) {
    final c = context.comfort;
    final dateTitle = GmwfDates.dayDmy(widget.date);
    final tone = isSunday ? c.warning : c.textPrimary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: Icon(GIcons.back, size: 18, color: c.textSecondary),
          tooltip: 'Previous Day',
          onPressed: () {
            _draftRecords.clear();
            widget.onDateChanged(widget.date.subtract(const Duration(days: 1)));
          },
        ),
        InkWell(
          borderRadius: Gr.input,
          onTap: () async {
            final picked = await showGmwfDatePicker(
              context: context,
              initialDate: widget.date,
              firstDate: DateTime(2020),
              lastDate: DateTime(2035),
            );
            if (picked != null) {
              _draftRecords.clear();
              widget.onDateChanged(picked);
            }
          },
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            decoration: BoxDecoration(
              color: isSunday ? c.warningBg : c.surface,
              borderRadius: Gr.input,
              border: Border.all(color: isSunday ? c.warning.withValues(alpha: 0.5) : c.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(GIcons.calendar, size: 15, color: isSunday ? c.warning : c.brand),
                const SizedBox(width: Gsp.sp2),
                Text(isSunday ? '$dateTitle (Sunday Off)' : dateTitle, style: GText.body2Bold(tone)),
                const SizedBox(width: Gsp.sp1),
                Icon(GIcons.chevronDown, size: 16, color: c.textMuted),
              ],
            ),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          icon: Icon(GIcons.forward, size: 18, color: c.textSecondary),
          tooltip: 'Next Day',
          onPressed: () {
            _draftRecords.clear();
            widget.onDateChanged(widget.date.add(const Duration(days: 1)));
          },
        ),
        TextButton(
          onPressed: () {
            _draftRecords.clear();
            final now = DateTime.now();
            widget.onDateChanged(now);
          },
          child: const Text('Today'),
        ),
      ],
    );
  }

  // ── Month calendar (a dialog, user 2026-12-05: "a dialog for the calendar instead of the
  // sticky one") — pick a day to show its attendance; the month's figures sit beside it.
  Future<void> _openMonthCalendar() async {
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (ctx) {
        var month = DateTime(widget.date.year, widget.date.month, 1);
        return StatefulBuilder(builder: (ctx, setD) {
          final c = ctx.comfort;
          final daysInMonth = DateUtils.getDaysInMonth(month.year, month.month);
          int working = 0, sundays = 0, holidays = 0;
          final holidayDays = <int>{};
          for (int d = 1; d <= daysInMonth; d++) {
            final date = DateTime(month.year, month.month, d);
            final isHol = FinanceLocalStorage.isHoliday(
              branchId: widget.branchId,
              department: 'all',
              dateStr: DateFormat('yyyy-MM-dd').format(date),
            );
            if (isHol) holidayDays.add(d);
            if (date.weekday == DateTime.sunday) {
              sundays++;
            } else if (isHol) {
              holidays++;
            } else {
              working++;
            }
          }
          final now = DateTime.now();
          final grid = GmwfMonthGrid(
            month: month,
            onMonth: (m) => setD(() => month = m),
            first: DateTime(2020),
            last: DateTime(2035, 12, 31),
            today: DateTime(now.year, now.month, now.day),
            start: widget.date,
            onTap: (d) => Navigator.of(ctx).pop(d),
            dayMarker: (d) => (d.month == month.month && holidayDays.contains(d.day)) ? c.accent : null,
          );
          final figures = Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Text('${DateFormat('MMMM yyyy').format(month)} at a glance', style: GText.body2Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
              _miniFigure('Total days', '$daysInMonth', 'In the month', c.textPrimary),
              _miniFigure('Working days', '$working', 'Schedule', c.success),
              _miniFigure('Sundays', '$sundays', 'Off days', c.warning),
              _miniFigure('Holidays', '$holidays', 'Public / gazetted', c.accent),
            ]),
            const SizedBox(height: Gsp.sp3),
            Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle)),
              const SizedBox(width: 6),
              Text('Holiday', style: GText.caption(c.textMuted)),
              const SizedBox(width: Gsp.sp3),
              Text('Sun', style: GText.caption(c.warning).copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(width: 6),
              Text('Sunday', style: GText.caption(c.textMuted)),
            ]),
            const SizedBox(height: Gsp.sp2),
            Text('Click a day to show its attendance. Showing now: ${GmwfDates.dayDmy(widget.date)}.',
                style: GText.caption(c.textMuted)),
          ]);
          return Dialog(
            backgroundColor: c.surface,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Icon(GIcons.calendar, size: 18, color: c.brand),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(child: Text('Attendance calendar', style: GText.h3(c.textPrimary))),
                    TextButton(onPressed: () => Navigator.of(ctx).pop(DateTime(now.year, now.month, now.day)), child: const Text('Go to today')),
                  ]),
                  const SizedBox(height: Gsp.sp3),
                  LayoutBuilder(builder: (_, box) {
                    if (box.maxWidth < 620) {
                      return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        grid,
                        Divider(height: Gsp.sp5, color: c.border),
                        figures,
                      ]);
                    }
                    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 360, child: grid),
                      const SizedBox(width: Gsp.sp5),
                      Expanded(child: figures),
                    ]);
                  }),
                  const SizedBox(height: Gsp.sp2),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Close')),
                  ),
                ]),
              ),
            ),
          );
        });
      },
    );
    if (picked != null && mounted) {
      _draftRecords.clear();
      widget.onDateChanged(picked);
    }
  }
  Widget _miniFigure(String label, String value, String caption, Color tone) {
    final c = context.comfort;
    return Container(
      width: 128,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: GText.caption(c.textMuted)),
          Text(value, style: GText.body1Bold(tone).copyWith(fontSize: 17, fontFeatures: const [FontFeature.tabularFigures()])),
          Text(caption, style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
        ],
      ),
    );
  }

  // ── Unmapped Punches Banner ───────────────────────────────────────────────
  Widget _buildUnmappedPunchesBanner() {
    if (!Hive.isBoxOpen(LocalStorageService.unmappedPunchesBox)) return const SizedBox.shrink();

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.unmappedPunchesBox)),
      builder: (context, box, _) {
        final unmappedList = ZkTecoNetworkService.getUnmappedPunches();
        if (unmappedList.isEmpty) return const SizedBox.shrink();

        final uniquePins = unmappedList.map((p) => p['pin']?.toString() ?? '').where((p) => p.isNotEmpty).toSet().toList();
        final c = context.comfort;

        return _notice(
          icon: GIcons.fingerprint,
          tone: c.danger,
          content: Text(
            '${unmappedList.length} Unmapped Biometric Scans Detected (PINs: ${uniquePins.join(", ")})',
            style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
          ),
          trailing: [
            TextButton.icon(
              onPressed: () async {
                final assigned = await ZkTecoNetworkService.bulkAutoAssignBiometricPins();
                final remapped = await ZkTecoNetworkService.processPendingUnmappedPunches();
                if (context.mounted) {
                  AppToast.showSnackBar(context,
                    SnackBar(content: Text('✅ Auto-assigned $assigned PINs and routed $remapped punches!')),
                  );
                  setState(() {});
                }
              },
              style: TextButton.styleFrom(foregroundColor: c.danger, visualDensity: VisualDensity.compact),
              icon: const Icon(Icons.auto_fix_high_rounded, size: 14),
              label: const Text('Auto-Route'),
            ),
          ],
        );
      },
    );
  }

  // ── Scheduled Holiday Notification Banner ──────────────────────────────────
  Widget _buildHolidayBanner(DateTime date) {
    if (!Hive.isBoxOpen(LocalStorageService.financeHolidaysBox)) return const SizedBox.shrink();

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.financeHolidaysBox)),
      builder: (context, _, _) {
        final hol = FinanceLocalStorage.getHolidayForDate(
          branchId: widget.branchId,
          dateStr: DateFormat('yyyy-MM-dd').format(date),
        );
        if (hol == null) return const SizedBox.shrink();

        final name = hol['name']?.toString() ?? 'Public Holiday';
        final type = (hol['type'] ?? 'static').toString().toLowerCase();
        final workingEmps = hol['workingEmployees'] is List ? List<String>.from(hol['workingEmployees'] as List) : <String>[];
        String typeLabel = 'Fixed Annual Holiday';
        if (type == 'floating') typeLabel = 'Interchangeable / Floating Holiday';
        if (type == 'adhoc') typeLabel = 'Emergency / Special Day Off';

        final departments = hol['departments'] is List ? List<String>.from(hol['departments'] as List) : <String>[];
        final roles = hol['roles'] is List ? List<String>.from(hol['roles'] as List) : <String>[];
        final branches = hol['branches'] is List ? List<String>.from(hol['branches'] as List) : <String>[];

        final isSpecificDept = departments.isNotEmpty && !departments.contains('all');
        final isSpecificRole = roles.isNotEmpty && !roles.contains('all');
        final isSpecificBranch = branches.isNotEmpty && !branches.contains('all');

        final List<String> scopeNotes = [];
        if (isSpecificBranch) scopeNotes.add('Branches: ${branches.join(", ")}');
        if (isSpecificDept) scopeNotes.add('Depts: ${departments.join(", ")}');
        if (isSpecificRole) scopeNotes.add('Roles: ${roles.join(", ")}');
        if (workingEmps.isNotEmpty) scopeNotes.add('${workingEmps.length} Duty Staff Working');

        final scopeText = scopeNotes.isNotEmpty
            ? scopeNotes.join(' • ')
            : 'All branch personnel have an authorized organization day off.';
        final c = context.comfort;

        return _notice(
          icon: GIcons.event,
          tone: c.accent,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                spacing: Gsp.sp2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('Official holiday: $name', style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
                  OfficeErpChip(typeLabel, color: c.accentStrong),
                ],
              ),
              const SizedBox(height: 2),
              Text(scopeText, style: GText.caption(c.textSecondary)),
            ],
          ),
          trailing: [
            TextButton.icon(
              onPressed: _openHolidayManager,
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              icon: const Icon(GIcons.settings, size: 14),
              label: const Text('Manage'),
            ),
          ],
        );
      },
    );
  }

  // ── Cross-Branch Punch Banner ─────────────────────────────────────────────
  Widget _buildCrossBranchBanner(String dateStr) {
    if (!Hive.isBoxOpen(LocalStorageService.crossBranchPunchesBox)) return const SizedBox.shrink();

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.crossBranchPunchesBox)),
      builder: (context, box, _) {
        final pendingList = ZkTecoNetworkService.getPendingCrossBranchPunches(
          branchId: widget.branchId,
          dateStr: dateStr,
        );
        if (pendingList.isEmpty) return const SizedBox.shrink();
        final c = context.comfort;

        return _notice(
          icon: GIcons.info,
          tone: c.warning,
          content: Text(
            'Cross-Branch Approvals (${pendingList.length} Pending)',
            style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
          ),
          trailing: [
            FilledButton(
              onPressed: () async {
                for (final p in pendingList) {
                  await ZkTecoNetworkService.approveCrossBranchPunch(
                    pendingId: p['id']?.toString() ?? '',
                    reviewerName: LocalStorageService.getActiveUsername(),
                  );
                }
                if (context.mounted) {
                  AppToast.showSnackBar(context,
                    const SnackBar(content: Text('✅ Approved cross-branch punches!')),
                  );
                  setState(() {});
                }
              },
              style: FilledButton.styleFrom(
                backgroundColor: c.warning,
                foregroundColor: c.onBrand,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
              ),
              child: const Text('Approve All'),
            ),
          ],
        );
      },
    );
  }

  // ── Roster table ──────────────────────────────────────────────────────────
  void _onRowTap(_RosterRow row, String monthKey, bool isSunday, bool wide) {
    if (wide) {
      setState(() => _selectedKey = row.empId == _selectedKey ? null : row.empId);
      return;
    }
    _sheetKey = row.empId;
    OfficeErp.showDetail(context, (sheetCtx) {
      return ValueListenableBuilder<int>(
        valueListenable: _panelTick,
        builder: (_, _, _) {
          final current = _lastRows[row.empId];
          if (current == null) return const SizedBox.shrink();
          return _activePanel(current, monthKey, isSunday, onClose: () => Navigator.pop(sheetCtx));
        },
      );
    }).whenComplete(() => _sheetKey = null);
  }

  Widget _buildRosterTable(List<_RosterRow> rows, String monthKey, bool isSunday, _RosterRow? selected, bool wide) {
    final c = context.comfort;
    return OfficeErpTable<_RosterRow>(
      rows: rows,
      rowKey: (r) => r.empId,
      selectedKey: selected?.empId,
      minWidth: 920,
      rowHeight: 52,
      pageSizes: const [50, 100, 200],
      onRowTap: (r) => _onRowTap(r, monthKey, isSunday, wide),
      empty: AppEmptyState(
        icon: GIcons.users,
        title: 'No employees found',
        subtitle: 'Add a new employee to get started or adjust your filters.',
        compact: true,
        action: FilledButton.icon(
          onPressed: widget.onAddEmployee,
          icon: const Icon(GIcons.memberAdd, size: 16),
          label: const Text('Register Employee'),
        ),
      ),
      columns: [
        OfficeErpColumn(
          label: '',
          width: 40,
          cell: (r) => Checkbox(
            visualDensity: VisualDensity.compact,
            value: _checked.contains(r.empId),
            onChanged: r.empId.isEmpty
                ? null
                : (v) => setState(() => v == true ? _checked.add(r.empId) : _checked.remove(r.empId)),
          ),
        ),
        OfficeErpColumn(
          label: 'Employee',
          flex: 4,
          sortValue: (r) => r.name.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.name, sub: r.role, leading: _initialsAvatar(r.name)),
        ),
        OfficeErpColumn(
          label: 'PIN',
          width: 84,
          hideBelow: 1050,
          sortValue: (r) => r.pin,
          cell: (r) => _pinCell(r),
        ),
        OfficeErpColumn(
          label: 'Department',
          flex: 2,
          hideBelow: 900,
          sortValue: (r) => r.dept.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.dept),
        ),
        OfficeErpColumn(
          label: 'Working hours',
          flex: 2,
          hideBelow: 1300,
          cell: (r) => _shiftHoursCell(r),
        ),
        OfficeErpColumn(
          label: 'Clock in / out',
          flex: 3,
          sortValue: (r) => (r.record['checkInTime'] ?? r.record['arrivalTime'] ?? '').toString(),
          cell: (r) => _clockCell(r, monthKey, isSunday, wide),
        ),
        OfficeErpColumn(
          label: 'Duration',
          flex: 2,
          hideBelow: 1000,
          cell: (r) => _durationCell(r),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => _statusOrder.contains(r.status) ? _statusOrder.indexOf(r.status) : 99,
          cell: (r) => _buildStatusPill(r.status, r.empId, r.record, isSunday),
        ),
        OfficeErpColumn(
          label: 'Attendance',
          flex: 2,
          hideBelow: 800,
          sortValue: (r) => _statsFor(r, monthKey)['percentage'] as double,
          cell: (r) => _attendanceCell(r, monthKey),
        ),
        OfficeErpColumn(
          label: 'Notes',
          flex: 2,
          hideBelow: 1180,
          cell: (r) {
            final note = r.record['note']?.toString() ?? '';
            return InkWell(
              onTap: () => _editNoteDialog(r.empId, r.record),
              child: Text(
                note.isNotEmpty ? note : 'Add Note',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.caption(note.isNotEmpty ? c.textPrimary : c.textMuted)
                    .copyWith(fontStyle: note.isNotEmpty ? FontStyle.normal : FontStyle.italic),
              ),
            );
          },
        ),
        OfficeErpColumn(
          label: '',
          width: 36,
          cell: (r) => _rowMenu(r, monthKey),
        ),
      ],
    );
  }

  Widget _pinCell(_RosterRow r) {
    final c = context.comfort;
    final has = r.pin.isNotEmpty;
    return Tooltip(
      message: 'Change Biometric PIN',
      child: InkWell(
        borderRadius: Gr.chip,
        onTap: () => _editBiometricPin(r.empId, r.name, r.pin),
        child: OfficeErpChip(has ? r.pin : 'Set PIN', color: has ? c.textSecondary : c.danger, icon: GIcons.fingerprint),
      ),
    );
  }

  Widget _shiftHoursCell(_RosterRow r) {
    final c = context.comfort;
    final shiftHours = r.record['shiftHours']?.toString() ?? '09:00 - 17:00';
    final camps = r.record['camps'] is List ? (r.record['camps'] as List) : null;
    final showCamps = camps != null && camps.isNotEmpty && (CampSessionService.hasCampsForBranch(widget.branchId) || CampSessionService.isKarachiFamily(widget.branchId));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        OfficeErpCell.mono(context, shiftHours, color: c.textSecondary),
        if (showCamps)
          Text(
            camps.map((x) => x.toString()).join(' • '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GText.caption(c.brand).copyWith(fontSize: 10, fontWeight: FontWeight.w600),
          ),
      ],
    );
  }

  /// A tappable punch time (dotted underline = can be changed).
  Widget _timeText(String? value, {required Color filled, required VoidCallback onTap, bool dense = false}) {
    final c = context.comfort;
    final v = value ?? '';
    final has = v.isNotEmpty && v != '--:--';
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: Text(
          has ? v : (dense ? '--:--' : '-- : --'),
          style: GText.label(has ? filled : c.textMuted).copyWith(
            fontSize: dense ? 11 : 12,
            fontFeatures: const [FontFeature.tabularFigures()],
            decoration: TextDecoration.underline,
            decorationStyle: TextDecorationStyle.dotted,
            decorationColor: c.textMuted,
          ),
        ),
      ),
    );
  }

  /// One shift line ("MORNING 09:00 AM → 01:00 PM (4h)"), same edit code as before.
  Widget _shiftLine(_RosterRow row, MapEntry<dynamic, dynamic> entry, Map shifts, {bool dense = true}) {
    final c = context.comfort;
    final record = row.record;
    final empId = row.empId;
    final sData = entry.value is Map ? entry.value as Map : {};
    final campLabel = (sData['camp'] ?? entry.key).toString().toUpperCase();
    final sIn = sData['checkIn']?.toString() ?? sData['checkInTime']?.toString() ?? '--:--';
    final sOut = sData['checkOut']?.toString() ?? sData['checkOutTime']?.toString() ?? '--:--';
    final sDur = sData['duration']?.toString() ?? '';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: dense ? 0 : 84),
          child: Text(
            campLabel.length > 9 ? campLabel.substring(0, 9) : campLabel,
            style: GText.overline(c.textMuted).copyWith(fontSize: dense ? 9 : 10),
          ),
        ),
        const SizedBox(width: 4),
        // Interactive Check-In for this shift
        _timeText(
          (sIn != '--:--' && sIn.isNotEmpty) ? sIn : '--:--',
          filled: c.success,
          dense: true,
          onTap: () => _pickTime(context, (t) async {
            final curShifts = Map<String, dynamic>.from(shifts);
            final curShiftData = Map<String, dynamic>.from(sData);
            curShiftData['checkIn'] = t;
            curShiftData['checkInTime'] = t;
            curShiftData['arrivalTime'] = t;
            curShiftData['status'] = 'present';
            curShifts[entry.key.toString()] = curShiftData;
            record['shifts'] = curShifts;
            record['status'] = 'present';
            final earliest = _findEarliestTime(curShifts);
            if (earliest != null) {
              record['checkInTime'] = earliest;
              record['arrivalTime'] = earliest;
            }
            await _saveRecordInstantly(empId, record);
          }),
        ),
        Text(' → ', style: GText.caption(c.textMuted)),
        // Interactive Check-Out for this shift
        _timeText(
          (sOut != '--:--' && sOut.isNotEmpty) ? sOut : '--:--',
          filled: c.brand,
          dense: true,
          onTap: () => _pickTime(context, (t) async {
            final curShifts = Map<String, dynamic>.from(shifts);
            final curShiftData = Map<String, dynamic>.from(sData);
            curShiftData['checkOut'] = t;
            curShiftData['checkOutTime'] = t;
            curShiftData['departureTime'] = t;
            curShifts[entry.key.toString()] = curShiftData;
            record['shifts'] = curShifts;
            final latest = _findLatestTime(curShifts);
            if (latest != null) {
              record['checkOutTime'] = latest;
              record['departureTime'] = latest;
            }
            await _saveRecordInstantly(empId, record);
          }),
        ),
        if (sDur.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text('($sDur)', style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
        ],
      ],
    );
  }

  /// Single-shift check-in / check-out, same edit code as before.
  Widget _singleClock(_RosterRow row) {
    final c = context.comfort;
    final record = row.record;
    final inTime = record['checkInTime']?.toString() ?? record['arrivalTime']?.toString();
    final outTime = record['checkOutTime']?.toString() ?? record['departureTime']?.toString();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Check In
        _timeText(
          inTime,
          filled: c.success,
          onTap: () => _pickTime(context, (t) async {
            record['checkInTime'] = t;
            record['arrivalTime'] = t;
            await _saveRecordInstantly(row.empId, record);
          }),
        ),
        Text('  →  ', style: GText.caption(c.textMuted)),
        // Check Out
        _timeText(
          outTime,
          filled: c.brand,
          onTap: () => _pickTime(context, (t) async {
            record['checkOutTime'] = t;
            record['departureTime'] = t;
            await _saveRecordInstantly(row.empId, record);
          }),
        ),
      ],
    );
  }

  Widget _clockCell(_RosterRow row, String monthKey, bool isSunday, bool wide) {
    final c = context.comfort;
    final shifts = row.record['shifts'] is Map ? (row.record['shifts'] as Map) : null;
    if (shifts == null || shifts.length <= 1) return _singleClock(row);
    if (shifts.length == 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [for (final e in shifts.entries) _shiftLine(row, e, shifts)],
      );
    }
    // Three or more shifts do not fit a row: the panel lists and edits each one.
    return InkWell(
      onTap: () => _onRowTap(row, monthKey, isSunday, wide),
      child: Text('${shifts.length} shifts · open to edit', style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w600)),
    );
  }

  Widget _durationCell(_RosterRow row) {
    final c = context.comfort;
    final record = row.record;
    final inTime = record['checkInTime']?.toString() ?? record['arrivalTime']?.toString();
    final outTime = record['checkOutTime']?.toString() ?? record['departureTime']?.toString();
    final shifts = record['shifts'] is Map ? (record['shifts'] as Map) : null;
    // Calculate duration across single or multiple shifts/camps
    final duration = _computeTotalDuration(inTime, outTime, shifts);
    if (duration == 'Running') {
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: c.success, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text('Running', style: GText.caption(c.success).copyWith(fontWeight: FontWeight.w700)),
      ]);
    }
    return OfficeErpCell.text(context, duration, muted: true);
  }

  Widget _attendanceCell(_RosterRow r, String monthKey) {
    final c = context.comfort;
    // Monthly stats
    final stats = _statsFor(r, monthKey);
    final double pct = stats['percentage'] as double;
    final int workedDays = stats['workingDays'] as int;
    final int totalDays = stats['totalDays'] as int;
    final tone = _pctTone(pct);
    return Tooltip(
      message: 'Click to open monthly attendance calendar for ${r.name}',
      child: InkWell(
        onTap: () => _showEmployeeAttendanceCalendarDialog(
          empId: r.empId,
          empName: r.name,
          role: r.role,
          dept: r.dept,
          pin: r.pin,
          monthKey: monthKey,
        ),
        borderRadius: BorderRadius.circular(6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            OfficeErpChip('${pct.toStringAsFixed(0)}% Att.', color: tone),
            const SizedBox(height: 2),
            Text('$workedDays / $totalDays Days', style: GText.caption(c.textSecondary).copyWith(fontSize: 10.5)),
          ],
        ),
      ),
    );
  }

  // ── Row actions (the old 3-dot menu; shared by the table and the panel) ────
  List<PopupMenuEntry<String>> _rowMenuItems(BuildContext ctx) {
    final c = ctx.comfort;
    PopupMenuItem<String> item(String value, IconData icon, String label, {Color? tone}) => PopupMenuItem(
          value: value,
          height: 40,
          child: Row(children: [
            Icon(icon, size: 16, color: tone ?? c.textSecondary),
            const SizedBox(width: 10),
            Text(label, style: GText.body2(tone ?? c.textPrimary)),
          ]),
        );
    return [
      item('calendar', GIcons.calendar, 'Attendance Calendar'),
      item('edit_times', GIcons.time, 'Edit Check-In / Out Times'),
      item('profile', GIcons.profile, 'View Profile & History'),
      item('edit', GIcons.edit, 'Edit Details / Profile'),
      item('pin', GIcons.fingerprint, 'Change Biometric PIN'),
      const PopupMenuDivider(height: 1),
      item('mark_present', GIcons.checkCircle, 'Mark Present', tone: c.success),
      item('mark_absent', GIcons.cancel, 'Mark Absent', tone: c.danger),
      item('mark_leave', Icons.beach_access_rounded, 'Mark On Leave', tone: c.info),
      item('leave_range', Icons.date_range_rounded, 'Leave for several days…', tone: c.info),
      item('mark_holiday', GIcons.event, 'Mark Holiday', tone: c.accent),
      item('mark_off', GIcons.calendar, 'Mark Off Day', tone: c.textMuted),
      const PopupMenuDivider(height: 1),
      item('offboard', GIcons.noAccess, 'Offboard / Terminate', tone: c.danger),
    ];
  }

  Future<void> _onRowAction(String val, _RosterRow row, String monthKey) async {
    final record = row.record;
    final empId = row.empId;
    final name = row.name;
    final role = row.role;
    final dept = row.dept;
    final pin = row.pin;
    if (val == 'calendar') {
      _showEmployeeAttendanceCalendarDialog(
        empId: empId,
        empName: name,
        role: role,
        dept: dept,
        pin: pin,
        monthKey: monthKey,
      );
    } else if (val == 'profile') {
      _openEmployeeProfile(empId, empName: name, pin: pin);
    } else if (val == 'edit') {
      var resolvedId = empId.trim();
      if (resolvedId.isEmpty || FinanceLocalStorage.getEmployee(resolvedId) == null) {
        if (pin.isNotEmpty) {
          final emp = FinanceLocalStorage.getEmployee(pin);
          if (emp != null) resolvedId = (emp['localId'] ?? emp['id'] ?? '').toString();
        }
        if ((resolvedId.isEmpty || FinanceLocalStorage.getEmployee(resolvedId) == null) && name.isNotEmpty) {
          final emp = FinanceLocalStorage.getEmployee(name);
          if (emp != null) resolvedId = (emp['localId'] ?? emp['id'] ?? '').toString();
        }
      }
      if (resolvedId.isEmpty) resolvedId = empId;
      widget.onEditEmployee?.call(context, resolvedId);
    } else if (val == 'edit_times') {
      _showEditAttendanceTimesDialog(empId, name, record);
    } else if (val == 'pin') {
      _editBiometricPin(empId, name, pin);
    } else if (val == 'mark_present') {
      record['status'] = 'present';
      record['leaveType'] = null;
      record['manualOverride'] = true;
      if (record['checkInTime'] == null) {
        record['checkInTime'] = DateFormat('hh:mm a').format(DateTime.now());
      }
      await _saveRecordInstantly(empId, record);
    } else if (val == 'mark_absent') {
      record['status'] = 'absent';
      record['leaveType'] = null;
      record['checkInTime'] = null;
      record['checkOutTime'] = null;
      record['arrivalTime'] = null;
      record['departureTime'] = null;
      record['lastPunchTime'] = null;
      record['manualOverride'] = true;
      await _saveRecordInstantly(empId, record);
    } else if (val == 'mark_leave') {
      record['status'] = 'leave';
      record['leaveType'] = record['leaveType'] ?? 'Paid';
      record['checkInTime'] = null;
      record['checkOutTime'] = null;
      record['arrivalTime'] = null;
      record['departureTime'] = null;
      record['lastPunchTime'] = null;
      record['manualOverride'] = true;
      await _saveRecordInstantly(empId, record);
    } else if (val == 'mark_holiday') {
      record['status'] = 'holiday';
      record['leaveType'] = null;
      record['checkInTime'] = null;
      record['checkOutTime'] = null;
      record['arrivalTime'] = null;
      record['departureTime'] = null;
      record['lastPunchTime'] = null;
      record['manualOverride'] = true;
      await _saveRecordInstantly(empId, record);
    } else if (val == 'mark_off') {
      record['status'] = 'off';
      record['leaveType'] = null;
      record['checkInTime'] = null;
      record['checkOutTime'] = null;
      record['arrivalTime'] = null;
      record['departureTime'] = null;
      record['lastPunchTime'] = null;
      record['manualOverride'] = true;
      await _saveRecordInstantly(empId, record);
    } else if (val == 'leave_range') {
      _openLeaveRangeDialog(empId: empId);
    } else if (val == 'offboard') {
      _offboardEmployee(empId);
    }
  }

  // ── Multi-select: mark several employees at once (user, 2026-12-03) ───────
  // Uses the same per-row action as the ⋮ menu, so each save is the normal
  // attendance save (audit, upload queue) — nothing new on the data side.
  Widget _bulkBar(List<_RosterRow> visibleRows, Set<String> visibleIds, String monthKey, bool isSunday) {
    final c = context.comfort;
    final pickable = visibleRows.where((r) => r.empId.isNotEmpty).toList();
    final ticked = pickable.where((r) => _checked.contains(r.empId)).toList();
    final all = pickable.isNotEmpty && ticked.length == pickable.length;
    final some = ticked.isNotEmpty && !all;

    Widget btn(String label, IconData icon, Color tone, String action) => TextButton.icon(
          onPressed: _bulkBusy ? null : () => _bulkMark(ticked, action, monthKey),
          icon: Icon(icon, size: 16, color: tone),
          label: Text(label, style: GText.body2Bold(tone)),
        );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 4),
      decoration: BoxDecoration(
        color: ticked.isNotEmpty ? c.brand.withValues(alpha: 0.06) : null,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Gsp.sp2,
        runSpacing: 4,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Checkbox(
              visualDensity: VisualDensity.compact,
              tristate: true,
              value: all ? true : (some ? null : false),
              onChanged: pickable.isEmpty
                  ? null
                  : (_) => setState(() {
                        if (all) {
                          _checked.removeAll(visibleIds);
                        } else {
                          _checked.addAll(pickable.map((r) => r.empId));
                        }
                      }),
            ),
            Text(
              ticked.isEmpty ? 'Select all (${pickable.length})' : '${ticked.length} selected',
              style: GText.body2Bold(c.textPrimary),
            ),
          ]),
          if (_bulkBusy)
            const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          else if (ticked.isNotEmpty) ...[
            btn('Present', GIcons.checkCircle, c.success, 'mark_present'),
            btn('Absent', GIcons.cancel, c.danger, 'mark_absent'),
            btn('On Leave', Icons.beach_access_rounded, c.info, 'mark_leave'),
            btn('Off Day', GIcons.calendar, c.textMuted, 'mark_off'),
            TextButton(
              onPressed: () => setState(() => _checked.clear()),
              child: Text('Clear', style: GText.body2(c.textSecondary)),
            ),
          ] else
            TextButton.icon(
              onPressed: pickable.isEmpty ? null : () => _bulkMark(pickable, 'mark_present', monthKey, everyone: true, isSunday: isSunday),
              icon: Icon(Icons.done_all_rounded, size: 16, color: c.success),
              label: Text('Mark all present', style: GText.body2Bold(c.success)),
            ),
        ],
      ),
    );
  }

  Future<void> _bulkMark(List<_RosterRow> rows, String action, String monthKey, {bool everyone = false, bool isSunday = false}) async {
    if (rows.isEmpty || _bulkBusy) return;
    final label = {
      'mark_present': 'Present',
      'mark_absent': 'Absent',
      'mark_leave': 'On Leave',
      'mark_off': 'Off Day',
    }[action]!;
    final target = {
      'mark_present': 'present',
      'mark_absent': 'absent',
      'mark_leave': 'leave',
      'mark_off': 'off',
    }[action]!;
    final day = GmwfDates.dayDmy(widget.date);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _dialogShell(
          ctx,
          icon: GIcons.users,
          title: 'Mark $label',
          onClose: () => Navigator.pop(ctx, false),
          body: Text(
            '${everyone ? 'Mark all ${rows.length} employees shown' : 'Mark ${rows.length} selected employee(s)'} as $label for $day?'
            '${isSunday ? '\n\nThis day is a Sunday.' : ''}'
            '\n\nEmployees already marked $label are left as they are.',
            style: GText.body2(c.textSecondary).copyWith(height: 1.4),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Mark $label')),
          ],
        );
      },
    );
    if (ok != true || !mounted) return;
    setState(() => _bulkBusy = true);
    var changed = 0;
    try {
      for (final r in rows) {
        if (r.status == target) continue;
        await _onRowAction(action, r, monthKey);
        changed++;
      }
    } finally {
      if (mounted) {
        setState(() {
          _bulkBusy = false;
          _checked.clear();
        });
      }
    }
    SyncService().triggerUpload();
    debugPrint('[EmployeeManagementTab] bulk $action: $changed changed of ${rows.length}');
  }

  Widget _rowMenu(_RosterRow row, String monthKey, {IconData? icon, String tooltip = 'Actions', String? label}) {
    final c = context.comfort;
    if (label != null) {
      // Visible word instead of a bare ⋮ (user, 2026-12-05: no hover-only controls).
      return PopupMenuButton<String>(
        tooltip: tooltip,
        onSelected: (val) => _onRowAction(val, row, monthKey),
        itemBuilder: _rowMenuItems,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(Gr.r2), border: Border.all(color: c.border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: GText.body2Bold(c.textPrimary)),
            const SizedBox(width: 4),
            Icon(GIcons.chevronDown, size: 16, color: c.textSecondary),
          ]),
        ),
      );
    }
    return PopupMenuButton<String>(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      icon: Icon(icon ?? GIcons.more, size: 18, color: c.textMuted),
      onSelected: (val) => _onRowAction(val, row, monthKey),
      itemBuilder: _rowMenuItems,
    );
  }

  // ── Status Pill Widget ────────────────────────────────────────────────────
  Widget _buildStatusPill(String status, String empId, Map<String, dynamic> record, bool isSunday) {
    final look = _statusLook(status);

    return PopupMenuButton<String>(
      tooltip: 'Change status',
      onSelected: (newStatus) async {
        setState(() {
          record['status'] = newStatus;
          record['manualOverride'] = true;
          if (newStatus == 'present') {
            record['leaveType'] = null;
            if (record['checkInTime'] == null) {
              record['checkInTime'] = DateFormat('hh:mm a').format(DateTime.now());
            }
          } else if (newStatus == 'late') {
            record['leaveType'] = null;
            if (record['checkInTime'] == null) {
              record['checkInTime'] = DateFormat('hh:mm a').format(DateTime.now());
            }
          } else if (newStatus == 'leave') {
            record['leaveType'] = record['leaveType'] ?? 'Paid';
            record['checkInTime'] = null;
            record['checkOutTime'] = null;
            record['arrivalTime'] = null;
            record['departureTime'] = null;
            record['lastPunchTime'] = null;
          } else {
            // absent, holiday, off
            record['leaveType'] = null;
            record['checkInTime'] = null;
            record['checkOutTime'] = null;
            record['arrivalTime'] = null;
            record['departureTime'] = null;
            record['lastPunchTime'] = null;
          }
        });
        await _saveRecordInstantly(empId, record);
      },
      itemBuilder: (_) => [
        for (final s in ['present', 'late', 'leave', 'absent', 'holiday', 'off'])
          PopupMenuItem(
            value: s,
            height: 38,
            child: Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: _statusLook(s).$2, shape: BoxShape.circle)),
              const SizedBox(width: 10),
              Text(_statusLook(s).$1, style: GText.body2(context.comfort.textPrimary)),
            ]),
          ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          OfficeErpChip(look.$1, color: look.$2, icon: look.$3),
          Icon(GIcons.chevronDown, size: 14, color: context.comfort.textMuted),
        ],
      ),
    );
  }

  // ── Record panel (active staff) ──────────────────────────────────────────
  Widget _activePanel(_RosterRow row, String monthKey, bool isSunday, {VoidCallback? onClose}) {
    final c = context.comfort;
    final record = row.record;
    final look = _statusLook(row.status);
    final stats = _statsFor(row, monthKey);
    final double pct = stats['percentage'] as double;
    final int workedDays = stats['workingDays'] as int;
    final int totalDays = stats['totalDays'] as int;
    final shifts = record['shifts'] is Map ? (record['shifts'] as Map) : null;
    final inTime = record['checkInTime']?.toString() ?? record['arrivalTime']?.toString();
    final outTime = record['checkOutTime']?.toString() ?? record['departureTime']?.toString();
    final duration = _computeTotalDuration(inTime, outTime, shifts);
    final note = record['note']?.toString() ?? '';
    final camps = record['camps'] is List ? (record['camps'] as List).map((e) => e.toString()).join(', ') : '';

    Widget sectionTitle(String t, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Row(children: [Expanded(child: Text(t.toUpperCase(), style: GText.overline(c.textMuted))), ?trailing]),
        );

    return OfficeErpDetailPanel(
      title: row.name,
      subtitle: '${row.role} · ${row.dept}',
      leading: _initialsAvatar(row.name, size: 44),
      onClose: onClose,
      chips: [
        OfficeErpChip(look.$1, color: look.$2, icon: look.$3),
        OfficeErpChip(row.pin.isNotEmpty ? 'PIN ${row.pin}' : 'No PIN', color: row.pin.isNotEmpty ? c.textSecondary : c.danger, icon: GIcons.fingerprint),
        OfficeErpChip('${pct.toStringAsFixed(0)}% this month', color: _pctTone(pct)),
      ],
      actions: [
        FilledButton.icon(
          onPressed: () => _onRowAction('edit_times', row, monthKey),
          icon: const Icon(GIcons.time, size: 16),
          label: const Text('Edit times'),
        ),
        OutlinedButton.icon(
          onPressed: () => _onRowAction('calendar', row, monthKey),
          icon: const Icon(GIcons.calendar, size: 16),
          label: const Text('Calendar'),
        ),
        OutlinedButton.icon(
          onPressed: () => _onRowAction('leave_range', row, monthKey),
          icon: Icon(Icons.date_range_rounded, size: 16, color: c.info),
          label: const Text('Leave (several days)'),
        ),
        OutlinedButton.icon(
          onPressed: () => _onRowAction('profile', row, monthKey),
          icon: const Icon(GIcons.profile, size: 16),
          label: const Text('Profile & history'),
        ),
        _rowMenu(row, monthKey, tooltip: 'More actions', label: 'More'),
      ],
      children: [
        sectionTitle(
          'Attendance · ${GmwfDates.dayDmy(widget.date)}',
          trailing: _buildStatusPill(row.status, row.empId, record, isSunday),
        ),
        Container(
          decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (shifts != null && shifts.length > 1)
                for (final e in shifts.entries)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: _shiftLine(row, e, shifts, dense: false))
              else
                Row(children: [
                  SizedBox(width: 108, child: Text('Clock in / out', style: GText.caption(c.textMuted))),
                  _singleClock(row),
                ]),
              const SizedBox(height: Gsp.sp2),
              Row(children: [
                SizedBox(width: 108, child: Text('Duration', style: GText.caption(c.textMuted))),
                Text(duration, style: GText.body2(c.textPrimary)),
              ]),
              const SizedBox(height: Gsp.sp2),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 108, child: Text('Note', style: GText.caption(c.textMuted))),
                Expanded(
                  child: InkWell(
                    onTap: () => _editNoteDialog(row.empId, record),
                    child: Text(
                      note.isNotEmpty ? note : 'Add Note',
                      style: GText.body2(note.isNotEmpty ? c.textPrimary : c.textMuted)
                          .copyWith(fontStyle: note.isNotEmpty ? FontStyle.normal : FontStyle.italic),
                    ),
                  ),
                ),
              ]),
            ],
          ),
        ),
        OfficeErpFacts(
          title: 'This month',
          facts: [
            ('Attendance', '${pct.toStringAsFixed(0)}%'),
            ('Days worked', '$workedDays / $totalDays Days'),
          ],
          trailing: TextButton(
            onPressed: () => _onRowAction('calendar', row, monthKey),
            child: const Text('View'),
          ),
        ),
        OfficeErpFacts(
          title: 'Employee',
          facts: [
            ('Designation', row.role),
            ('Department', row.dept),
            ('Working hours', record['shiftHours']?.toString() ?? '09:00 - 17:00'),
            if (camps.isNotEmpty) ('Camps', camps),
            ('Biometric PIN', row.pin),
          ],
          trailing: TextButton(
            onPressed: () => _onRowAction('pin', row, monthKey),
            child: Text(row.pin.isNotEmpty ? 'Change PIN' : 'Set PIN'),
          ),
        ),
      ],
    );
  }

  // ── Offboarded table + panel ─────────────────────────────────────────────
  Widget _buildOffboardedTable(List<_OffRow> rows, _OffRow? selected, bool wide) {
    final c = context.comfort;
    return OfficeErpTable<_OffRow>(
      rows: rows,
      rowKey: (r) => r.empId,
      selectedKey: selected?.empId,
      minWidth: 860,
      pageSizes: const [50, 100, 200],
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedKey = r.empId == _selectedKey ? null : r.empId);
          return;
        }
        _sheetKey = r.empId;
        OfficeErp.showDetail(context, (sheetCtx) {
          return ValueListenableBuilder<int>(
            valueListenable: _panelTick,
            builder: (_, _, _) {
              final current = _lastOffRows[r.empId];
              if (current == null) return const SizedBox.shrink();
              return _offPanel(current, onClose: () => Navigator.pop(sheetCtx));
            },
          );
        }).whenComplete(() => _sheetKey = null);
      },
      empty: const AppEmptyState(
        icon: GIcons.users,
        title: 'No offboarded staff found',
        subtitle: 'Employees moved to offboarded status will appear in this category.',
        compact: true,
      ),
      columns: [
        OfficeErpColumn(
          label: 'Employee',
          flex: 4,
          sortValue: (r) => r.name.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(
            context,
            r.name,
            sub: r.pin.isNotEmpty ? '${r.role} · PIN ${r.pin}' : r.role,
            leading: _initialsAvatar(r.name, tone: c.danger),
          ),
        ),
        OfficeErpColumn(
          label: 'Department',
          flex: 2,
          hideBelow: 900,
          sortValue: (r) => r.dept.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.dept),
        ),
        OfficeErpColumn(
          label: 'Offboarded date',
          flex: 2,
          sortValue: (r) => r.offboardedAt ?? DateTime(1970),
          cell: (r) => OfficeErpCell.text(context, r.offboardedLabel),
        ),
        OfficeErpColumn(
          label: 'Reason / status',
          flex: 3,
          sortValue: (r) => r.reason.toLowerCase(),
          cell: (r) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              OfficeErpChip(r.reason, color: c.danger),
              if (r.detailedReason.isNotEmpty)
                Text(r.detailedReason, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
            ],
          ),
        ),
        OfficeErpColumn(
          label: 'Advance balance',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.advance,
          cell: (r) => OfficeErpCell.mono(context, r.advance > 0 ? 'Rs ${r.advance.toStringAsFixed(0)}' : 'Cleared',
              color: r.advance > 0 ? c.danger : c.success),
        ),
        OfficeErpColumn(
          label: 'Actions',
          width: 200,
          numeric: true,
          cell: (r) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'View Profile & History',
                visualDensity: VisualDensity.compact,
                icon: Icon(GIcons.visibility, size: 18, color: c.textSecondary),
                onPressed: () => _openEmployeeProfile(r.empId),
              ),
              TextButton.icon(
                onPressed: () => _confirmReinstateEmployee(r.empId, r.name),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                icon: const Icon(Icons.restore_rounded, size: 16),
                label: const Text('Reinstate'),
              ),
              IconButton(
                tooltip: 'Delete permanently',
                visualDensity: VisualDensity.compact,
                icon: Icon(GIcons.delete, size: 18, color: c.danger),
                onPressed: () => _confirmDeleteOffboarded(r.empId, r.name),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Offboarded employees can be deleted for good (user, 2026-12-03). Same path as
  /// everywhere else: shared deleted list, queue cleared, cloud delete queued, LAN told.
  Future<void> _confirmDeleteOffboarded(String empId, String name) async {
    final c = context.comfort;
    final reasonC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $name permanently?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('The employee record is removed on every PC and does not come back. This cannot be undone. '
              'Any login account of this person is NOT touched (Users screen).',
              style: GText.body2(ctx.comfort.textSecondary)),
          const SizedBox(height: Gsp.sp3),
          TextField(controller: reasonC, maxLines: 2, decoration: const InputDecoration(isDense: true, labelText: 'Reason *')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger),
            onPressed: () {
              if (reasonC.text.trim().length >= 3) Navigator.pop(ctx, true);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final emp = FinanceLocalStorage.getEmployee(empId);
      await FinanceLocalStorage.deleteEmployeePermanently(
        branchId: (emp?['branchId'] ?? LocalStorageService.getActiveBranchId() ?? '').toString(),
        employeeId: empId,
        performedBy: '${LocalStorageService.getActiveUsername()} — ${reasonC.text.trim()}',
      );
      if (!mounted) return;
      setState(() {});
      AppToast.showSnackBar(context, SnackBar(content: Text('$name deleted'), backgroundColor: c.success));
    } catch (e) {
      if (mounted) AppToast.showSnackBar(context, SnackBar(content: Text('Not deleted: $e'), backgroundColor: c.danger));
    }
  }

  Widget _offPanel(_OffRow r, {VoidCallback? onClose}) {
    final c = context.comfort;
    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: '${r.role} · ${r.dept}',
      leading: _initialsAvatar(r.name, size: 44, tone: c.danger),
      onClose: onClose,
      chips: [
        OfficeErpChip(r.reason, color: c.danger),
        if (r.pin.isNotEmpty) OfficeErpChip('PIN ${r.pin}', color: c.textSecondary, icon: GIcons.fingerprint),
      ],
      actions: [
        FilledButton.icon(
          onPressed: () => _confirmReinstateEmployee(r.empId, r.name),
          icon: const Icon(Icons.restore_rounded, size: 16),
          label: const Text('Reinstate'),
        ),
        OutlinedButton.icon(
          onPressed: () => _openEmployeeProfile(r.empId),
          icon: const Icon(GIcons.profile, size: 16),
          label: const Text('Profile & history'),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(foregroundColor: c.danger),
          onPressed: () => _confirmDeleteOffboarded(r.empId, r.name),
          icon: const Icon(GIcons.delete, size: 16),
          label: const Text('Delete'),
        ),
      ],
      children: [
        OfficeErpFacts(title: 'Offboarding', facts: [
          ('Date', r.offboardedLabel),
          ('Reason / status', r.reason),
          ('Details', r.detailedReason),
          ('Advance balance', r.advance > 0 ? 'Rs ${r.advance.toStringAsFixed(0)}' : 'Cleared'),
        ]),
        OfficeErpFacts(title: 'Employee', facts: [
          ('Designation', r.role),
          ('Department', r.dept),
          ('Biometric PIN', r.pin),
        ]),
      ],
    );
  }

  void _confirmReinstateEmployee(String empId, String name) {
    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _dialogShell(
          ctx,
          icon: Icons.restore_rounded,
          title: 'Reinstate $name',
          body: Text(
            'Are you sure you want to reinstate $name back to Active Staff?\n\nThis will restore their profile in daily attendance and payroll rosters.',
            style: GText.body2(c.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await FinanceLocalStorage.reinstateEmployee(empId, performedBy: LocalStorageService.getActiveUsername());
                if (mounted) {
                  setState(() {});
                  AppToast.showSnackBar(context,
                    SnackBar(content: Text('$name has been reinstated to Active Staff.')),
                  );
                }
              },
              child: const Text('Reinstate'),
            ),
          ],
        );
      },
    );
  }

  // ── Modals & Dialogs ──────────────────────────────────────────────────────
  void _openEmployeeProfile(String empId, {String? empName, String? pin}) {
    var resolvedId = empId.trim();
    if (resolvedId.isEmpty || FinanceLocalStorage.getEmployee(resolvedId) == null) {
      if (pin != null && pin.isNotEmpty) {
        final emp = FinanceLocalStorage.getEmployee(pin);
        if (emp != null) resolvedId = (emp['localId'] ?? emp['id'] ?? '').toString();
      }
      if ((resolvedId.isEmpty || FinanceLocalStorage.getEmployee(resolvedId) == null) && empName != null && empName.isNotEmpty) {
        final emp = FinanceLocalStorage.getEmployee(empName);
        if (emp != null) resolvedId = (emp['localId'] ?? emp['id'] ?? '').toString();
      }
    }
    if (resolvedId.isEmpty) resolvedId = empId;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EmployeeDetailPage(
          employeeId: resolvedId,
          userRole: widget.userRole,
          openEmployeeForm: widget.onEditEmployee,
        ),
      ),
    );
  }

  void _showEmployeeAttendanceCalendarDialog({
    required String empId,
    required String empName,
    required String role,
    required String dept,
    required String pin,
    required String monthKey,
  }) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (dialogCtx) {
        String activeMonth = monthKey;

        return StatefulBuilder(
          builder: (modalCtx, setModalState) {
            final c = modalCtx.comfort;
            final summary = FinanceLocalStorage.getPayrollAttendanceSummary(empId, activeMonth);
            final dailyStatus = (summary['dailyStatus'] as Map<dynamic, dynamic>?)?.map(
                  (k, v) => MapEntry(k is int ? k : int.tryParse(k.toString()) ?? 0, v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{}),
                ) ??
                <int, Map<String, dynamic>>{};

            final daysInMonth = FinanceLocalStorage.getDaysInMonth(activeMonth);
            final parts = activeMonth.split('-');
            final yr = int.tryParse(parts[0]) ?? DateTime.now().year;
            final mo = int.tryParse(parts[1]) ?? DateTime.now().month;
            final monthDt = DateTime(yr, mo, 1);
            final firstWeekday = monthDt.weekday; // 1 = Monday, 7 = Sunday
            final monthTitle = DateFormat('MMMM yyyy').format(monthDt);

            final presentDays = (summary['presentDays'] as num?)?.toInt() ?? 0;
            final lateDays = (summary['lateDays'] as num?)?.toInt() ?? 0;
            final paidLeaves = (summary['paidLeaves'] as num?)?.toDouble() ?? 0.0;
            final unpaidLeaves = (summary['unpaidLeaves'] as num?)?.toDouble() ?? 0.0;
            final totalLeaves = paidLeaves + unpaidLeaves;
            final holidayCount = (summary['holidayCount'] as num?)?.toInt() ?? 0;
            final absentDays = (summary['absentDays'] as num?)?.toInt() ?? 0;
            final workingDays = (summary['workingDays'] as num?)?.toDouble() ?? 0.0;
            final totalEmployed = (summary['totalEmployedDays'] as num?)?.toInt() ?? daysInMonth;
            final pct = totalEmployed > 0 ? ((workingDays / totalEmployed) * 100).clamp(0.0, 100.0) : 0.0;

            final weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

            return _dialogShell(
              modalCtx,
              icon: GIcons.calendar,
              title: pin.isNotEmpty ? '$empName · PIN $pin' : empName,
              subtitle: '$role • $dept',
              maxWidth: 860,
              maxHeight: 820,
              scrollBody: false,
              onClose: () => Navigator.pop(dialogCtx),
              headerActions: [
                // Month Selector
                IconButton(
                  icon: Icon(GIcons.back, size: 18, color: c.textPrimary),
                  tooltip: 'Previous Month',
                  onPressed: () {
                    final prev = DateTime(yr, mo - 1, 1);
                    setModalState(() {
                      activeMonth = DateFormat('yyyy-MM').format(prev);
                    });
                  },
                ),
                Text(monthTitle, style: GText.body2Bold(c.textPrimary)),
                IconButton(
                  icon: Icon(GIcons.forward, size: 18, color: c.textPrimary),
                  tooltip: 'Next Month',
                  onPressed: () {
                    final next = DateTime(yr, mo + 1, 1);
                    setModalState(() {
                      activeMonth = DateFormat('yyyy-MM').format(next);
                    });
                  },
                ),
                const SizedBox(width: Gsp.sp2),
                OutlinedButton.icon(
                  icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
                  label: const Text('Export PDF'),
                  onPressed: () async {
                    await FinanceReportHelper.exportAttendanceCalendarPdf(
                      employeeId: empId,
                      monthKey: activeMonth,
                      context: dialogCtx,
                    );
                  },
                ),
                const SizedBox(width: Gsp.sp1),
              ],
              body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // ── Month Metrics Summary Ribbon ──
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _buildCalendarSummaryBadge('Present', '$presentDays Days', c.success, GIcons.checkCircle),
                      if (lateDays > 0)
                        _buildCalendarSummaryBadge('Late', '$lateDays Days', c.warning, GIcons.time),
                      if (totalLeaves > 0)
                        _buildCalendarSummaryBadge('Leave', '${totalLeaves.toStringAsFixed(1).replaceAll('.0', '')} Days', c.info, Icons.beach_access_rounded),
                      if (holidayCount > 0)
                        _buildCalendarSummaryBadge('Holidays', '$holidayCount Days', c.accent, GIcons.event),
                      _buildCalendarSummaryBadge('Absent', '$absentDays Days', c.danger, GIcons.cancel),
                      _buildCalendarSummaryBadge(
                        'Attendance',
                        '${pct.toStringAsFixed(0)}% (${workingDays.round()}/$totalEmployed)',
                        _pctTone(pct),
                        GIcons.chart,
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // ── Weekday Headers Row ──
                  Row(
                    children: weekdays.map((w) {
                      final isSun = w == 'Sun';
                      return Expanded(
                        child: Container(
                          alignment: Alignment.center,
                          margin: const EdgeInsets.symmetric(horizontal: 3),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(w, style: GText.overline(isSun ? c.warning : c.textSecondary)),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 6),

                  // ── Calendar Grid ──
                  Flexible(
                    child: SingleChildScrollView(
                      child: _buildMonthCalendarGrid(
                        year: yr,
                        month: mo,
                        daysInMonth: daysInMonth,
                        firstWeekday: firstWeekday,
                        dailyStatus: dailyStatus,
                        empName: empName,
                        empId: empId,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // ── Legend Bar ──
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 14,
                    runSpacing: 6,
                    children: [
                      _buildCalendarLegendDot(c.success, 'Present'),
                      _buildCalendarLegendDot(c.warning, 'Late'),
                      _buildCalendarLegendDot(c.info, 'On Leave'),
                      _buildCalendarLegendDot(c.accent, 'Holiday'),
                      _buildCalendarLegendDot(c.textMuted, 'Sunday Off'),
                      _buildCalendarLegendDot(c.danger, 'Absent'),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildCalendarSummaryBadge(String label, String value, Color tone, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: tone.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: tone),
          const SizedBox(width: 6),
          Text('$label: ', style: GText.caption(tone)),
          Text(value, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _buildCalendarLegendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: GText.caption(context.comfort.textSecondary)),
      ],
    );
  }

  Widget _buildMonthCalendarGrid({
    required int year,
    required int month,
    required int daysInMonth,
    required int firstWeekday,
    required Map<int, Map<String, dynamic>> dailyStatus,
    required String empName,
    required String empId,
  }) {
    final totalOffset = firstWeekday - 1;
    final totalCells = totalOffset + daysInMonth;
    final roundedTotal = ((totalCells + 6) ~/ 7) * 7;

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: roundedTotal,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 7,
        childAspectRatio: 1.15,
        crossAxisSpacing: 6,
        mainAxisSpacing: 6,
      ),
      itemBuilder: (context, idx) {
        final c = context.comfort;
        if (idx < totalOffset || idx >= totalCells) {
          return Container(
            decoration: BoxDecoration(
              color: c.surfaceSunken.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(6),
            ),
          );
        }

        final day = idx - totalOffset + 1;
        final dayData = dailyStatus[day] ?? {};
        final status = (dayData['status']?.toString() ?? 'unmarked').toLowerCase();
        final inTime = dayData['checkInTime']?.toString();
        final outTime = dayData['checkOutTime']?.toString();
        final shifts = dayData['shifts'];
        final note = dayData['note']?.toString();

        Color? tone;
        String badgeText = '—';

        if (status == 'present') {
          tone = c.success;
          badgeText = '✓ Present';
        } else if (status == 'late') {
          tone = c.warning;
          badgeText = '⏱ Late';
        } else if (status == 'leave') {
          tone = c.info;
          badgeText = '🏖 Leave';
        } else if (status == 'holiday') {
          tone = c.accent;
          badgeText = '🎉 Holiday';
        } else if (status == 'off') {
          tone = c.textMuted;
          badgeText = 'Off Day';
        } else if (status == 'absent') {
          tone = c.danger;
          badgeText = '✕ Absent';
        }
        final textColor = tone ?? c.textSecondary;

        // Punches string
        String punchStr = '';
        if (shifts is Map && shifts.isNotEmpty) {
          for (final s in shifts.values) {
            if (s is Map) {
              final cin = s['checkIn']?.toString();
              final cout = s['checkOut']?.toString();
              if (cin != null && cin.isNotEmpty && cin != '--:--') {
                punchStr = '$cin - ${cout ?? 'Running'}';
                break;
              }
            }
          }
        }
        if (punchStr.isEmpty && inTime != null && inTime.isNotEmpty && inTime != '--:--') {
          punchStr = '$inTime - ${outTime ?? 'Running'}';
        }

        final duration = _computeTotalDuration(inTime, outTime, shifts is Map ? shifts : null);

        return Tooltip(
          message: '$empName\n${GmwfDates.dayDmy(DateTime(year, month, day))}\nStatus: ${badgeText.replaceAll('✓ ', '').replaceAll('⏱ ', '').replaceAll('🏖 ', '').replaceAll('🎉 ', '').replaceAll('✕ ', '')}${punchStr.isNotEmpty ? '\nPunches: $punchStr ($duration)' : ''}${note != null && note.isNotEmpty ? '\nNote: $note' : ''}',
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: tone == null ? c.surfaceSunken : tone.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tone == null ? c.border : tone.withValues(alpha: 0.35), width: 0.8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '$day',
                      style: GText.caption(status == 'off' ? c.textMuted : c.textPrimary).copyWith(fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                    Flexible(
                      child: Text(
                        badgeText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GText.caption(textColor).copyWith(fontSize: 9.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                if (punchStr.isNotEmpty) ...[
                  Text(
                    punchStr,
                    style: GText.caption(c.textPrimary).copyWith(fontSize: 9, fontWeight: FontWeight.w600),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (duration != '0h')
                    Text(
                      '⏱ $duration',
                      style: GText.caption(textColor).copyWith(fontSize: 8.5),
                    ),
                ] else if (note != null && note.isNotEmpty) ...[
                  Text(
                    note,
                    style: GText.caption(c.textMuted).copyWith(fontSize: 8.5, fontStyle: FontStyle.italic),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _editBiometricPin(String empId, String empName, String currentPin) {
    final ctrl = TextEditingController(text: currentPin);
    final empData = FinanceLocalStorage.getEmployee(empId);
    final dept = empData?['department']?.toString() ?? 'Office';
    final suggestedPins = ZkTecoNetworkService.getSuggestedPinsForDepartment(dept, count: 4, excludeEntityId: empId);
    bool overwriteConfirmed = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final c = dialogCtx.comfort;
          final enteredPin = ctrl.text.trim();
          final takenCred = enteredPin.isNotEmpty ? ZkTecoNetworkService.getCredentialByPin(enteredPin) : null;
          final isCollision = takenCred != null && takenCred.entityId != empId;
          final bannerTone = overwriteConfirmed ? c.success : c.warning;

          return _dialogShell(
            dialogCtx,
            icon: GIcons.fingerprint,
            title: 'Biometric PIN - $empName',
            onClose: () => Navigator.pop(ctx),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Enter the numeric PIN registered on physical ZKTeco attendance hardware. Department pattern for $dept is applied.',
                  style: GText.caption(c.textSecondary),
                ),
                const SizedBox(height: 12),

                // Suggested PIN chips
                if (suggestedPins.isNotEmpty) ...[
                  Row(
                    children: [
                      Icon(GIcons.star, size: 13, color: c.brand),
                      const SizedBox(width: 4),
                      Text('Suggested for $dept:', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: suggestedPins.map((pin) {
                      final isCur = enteredPin == pin;
                      return InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () {
                          ctrl.text = pin;
                          overwriteConfirmed = false;
                          setDialogState(() {});
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: isCur ? c.brand : c.brandSoft,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: isCur ? c.brand : c.brand.withValues(alpha: 0.3)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.pin_rounded, size: 12, color: isCur ? c.onBrand : c.brand),
                              const SizedBox(width: 4),
                              Text(pin, style: GText.caption(isCur ? c.onBrand : c.brand).copyWith(fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 12),
                ],

                TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  style: GText.body2(c.textPrimary),
                  onChanged: (_) => setDialogState(() {
                    overwriteConfirmed = false;
                  }),
                  decoration: const InputDecoration(labelText: 'Hardware PIN'),
                ),

                // PIN Collision Warning Banner
                if (isCollision) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: bannerTone.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: bannerTone.withValues(alpha: 0.4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(overwriteConfirmed ? GIcons.checkCircle : GIcons.warning, color: bannerTone, size: 18),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    overwriteConfirmed ? 'PIN Overwrite Confirmed' : 'PIN $enteredPin is already taken!',
                                    style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    overwriteConfirmed
                                        ? 'This PIN will be unassigned from ${takenCred.entityName} and reassigned to $empName.'
                                        : 'Currently assigned to ${takenCred.entityName} (${takenCred.entityType.replaceAll('_', ' ')}). Should we overwrite this or use a new one?',
                                    style: GText.caption(c.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (!overwriteConfirmed) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 4,
                            children: [
                              if (suggestedPins.isNotEmpty)
                                TextButton(
                                  onPressed: () {
                                    ctrl.text = suggestedPins.first;
                                    overwriteConfirmed = false;
                                    setDialogState(() {});
                                  },
                                  child: Text('Use Suggested (${suggestedPins.first})'),
                                ),
                              FilledButton(
                                style: FilledButton.styleFrom(backgroundColor: c.warning, foregroundColor: c.onBrand, visualDensity: VisualDensity.compact),
                                onPressed: () => setDialogState(() => overwriteConfirmed = true),
                                child: const Text('Overwrite PIN'),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  final newPin = ctrl.text.trim();
                  if (newPin.isEmpty) return;

                  if (isCollision && !overwriteConfirmed) {
                    final proceed = await showDialog<bool>(
                      context: context,
                      builder: (cx) {
                        final cc = cx.comfort;
                        return _dialogShell(
                          cx,
                          icon: GIcons.warning,
                          tone: cc.warning,
                          title: 'Confirm PIN Overwrite',
                          onClose: () => Navigator.pop(cx, false),
                          body: Text(
                            'PIN $newPin is currently assigned to ${takenCred.entityName}. Do you really want to overwrite and assign it to $empName?',
                            style: GText.body2(cc.textSecondary),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(cx, false), child: const Text('No, cancel')),
                            FilledButton(
                              style: FilledButton.styleFrom(backgroundColor: cc.warning, foregroundColor: cc.onBrand),
                              onPressed: () => Navigator.pop(cx, true),
                              child: const Text('Yes, Overwrite'),
                            ),
                          ],
                        );
                      },
                    );
                    if (proceed != true) return;
                  }

                  if (!ctx.mounted) return;
                  Navigator.pop(ctx);

                  await ZkTecoNetworkService.assignPinToEntity(
                    entityId: empId,
                    entityName: empName,
                    entityType: 'employee',
                    branchId: widget.branchId,
                    customPin: newPin,
                  );

                  final emp = FinanceLocalStorage.getEmployee(empId);
                  if (emp != null) {
                    emp['biometricPin'] = newPin;
                    emp['pin'] = newPin;
                    await FinanceLocalStorage.saveEmployee(
                      branchId: emp['branchId']?.toString() ?? widget.branchId,
                      data: emp,
                      performedBy: LocalStorageService.getActiveUsername(),
                    );
                  }

                  if (mounted) {
                    AppToast.showSnackBar(context,
                      SnackBar(content: Text('✅ PIN $newPin assigned to $empName!')),
                    );
                    setState(() {});
                  }
                },
                child: const Text('Save PIN'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _editNoteDialog(String empId, Map<String, dynamic> record) {
    final ctrl = TextEditingController(text: record['note']?.toString() ?? '');
    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _dialogShell(
          ctx,
          icon: GIcons.edit,
          title: 'Attendance Remarks',
          body: TextField(
            controller: ctrl,
            maxLines: 3,
            autofocus: true,
            style: GText.body2(c.textPrimary),
            decoration: const InputDecoration(
              hintText: 'Enter reason, late notes, or remarks...',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                record['note'] = ctrl.text.trim();
                Navigator.pop(ctx);
                await _saveRecordInstantly(empId, record);
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
  }

  String? _findEarliestTime(Map shifts) {
    final format = DateFormat('hh:mm a');
    DateTime? earliest;
    String? earliestStr;
    for (final v in shifts.values) {
      if (v is Map) {
        final t = (v['checkIn'] ?? v['checkInTime'] ?? v['arrivalTime'])?.toString();
        if (t != null && t.isNotEmpty && t != '--:--') {
          try {
            final dt = format.parse(t);
            if (earliest == null || dt.isBefore(earliest)) {
              earliest = dt;
              earliestStr = t;
            }
          } catch (_) {}
        }
      }
    }
    return earliestStr;
  }

  String? _findLatestTime(Map shifts) {
    final format = DateFormat('hh:mm a');
    DateTime? latest;
    String? latestStr;
    for (final v in shifts.values) {
      if (v is Map) {
        final t = (v['checkOut'] ?? v['checkOutTime'] ?? v['departureTime'])?.toString();
        if (t != null && t.isNotEmpty && t != '--:--') {
          try {
            final dt = format.parse(t);
            if (latest == null || dt.isAfter(latest)) {
              latest = dt;
              latestStr = t;
            }
          } catch (_) {}
        }
      }
    }
    return latestStr;
  }

  /// A bordered "pick a time" field used by the edit-times dialog.
  Widget _timeField(BuildContext ctx, {required IconData icon, required Color tone, required String value, String empty = 'Pick Time', required VoidCallback onTap}) {
    final c = ctx.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: Gr.input,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.input, border: Border.all(color: c.border)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: tone),
            const SizedBox(width: 6),
            Text(
              value.isNotEmpty ? value : empty,
              style: GText.label(value.isNotEmpty ? c.textPrimary : c.textMuted).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ],
        ),
      ),
    );
  }

  void _showEditAttendanceTimesDialog(String empId, String empName, Map<String, dynamic> record) {
    final dateStr = (record['date'] ?? DateFormat('yyyy-MM-dd').format(widget.date)).toString();
    final noteCtrl = TextEditingController(text: record['note']?.toString() ?? '');
    String inTime = record['checkInTime']?.toString() ?? record['arrivalTime']?.toString() ?? '';
    String outTime = record['checkOutTime']?.toString() ?? record['departureTime']?.toString() ?? '';
    String curStatus = (record['status']?.toString() ?? 'present').toLowerCase();

    // Shifts clone
    final Map<String, dynamic> localShifts = record['shifts'] is Map
        ? Map<String, dynamic>.from(record['shifts'] as Map)
        : <String, dynamic>{};

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final c = ctx.comfort;
          Widget label(String t) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(t, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
              );
          return _dialogShell(
            ctx,
            icon: GIcons.edit,
            title: 'Edit Attendance: $empName',
            subtitle: 'Date: $dateStr',
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Status Selector
                label('Attendance Status'),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: ['present', 'late', 'absent', 'leave', 'off'].map((st) {
                    final isSel = curStatus == st;
                    return ChoiceChip(
                      label: Text(st.toUpperCase(), style: GText.caption(isSel ? c.onBrand : c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
                      selected: isSel,
                      showCheckmark: false,
                      selectedColor: c.brand,
                      backgroundColor: c.surfaceSunken,
                      onSelected: (val) {
                        if (val) setDlgState(() => curStatus = st);
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),

                // Multi-shift editor if shifts exist
                if (localShifts.isNotEmpty) ...[
                  label('Shift / Camp Punches'),
                  ...localShifts.entries.map((entry) {
                    final sData = entry.value is Map ? Map<String, dynamic>.from(entry.value as Map) : <String, dynamic>{};
                    final campLabel = (sData['camp'] ?? entry.key).toString();
                    final sIn = sData['checkIn']?.toString() ?? sData['checkInTime']?.toString() ?? '--:--';
                    final sOut = sData['checkOut']?.toString() ?? sData['checkOutTime']?.toString() ?? '--:--';

                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(child: Text(campLabel, style: GText.body2Bold(c.textPrimary))),
                          // Shift In Time
                          _timeField(ctx, icon: Icons.login_rounded, tone: c.success, value: sIn, onTap: () => _pickTime(ctx, (t) {
                            setDlgState(() {
                              sData['checkIn'] = t;
                              sData['checkInTime'] = t;
                              sData['arrivalTime'] = t;
                              sData['status'] = 'present';
                              localShifts[entry.key] = sData;
                            });
                          })),
                          Text('  →  ', style: GText.caption(c.textMuted)),
                          // Shift Out Time
                          _timeField(ctx, icon: GIcons.logout, tone: c.brand, value: sOut, onTap: () => _pickTime(ctx, (t) {
                            setDlgState(() {
                              sData['checkOut'] = t;
                              sData['checkOutTime'] = t;
                              sData['departureTime'] = t;
                              localShifts[entry.key] = sData;
                            });
                          })),
                        ],
                      ),
                    );
                  }),
                ] else ...[
                  // Single shift editor
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            label('Check In Time'),
                            _timeField(ctx, icon: Icons.login_rounded, tone: c.success, value: inTime, onTap: () => _pickTime(ctx, (t) => setDlgState(() => inTime = t))),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            label('Check Out Time'),
                            _timeField(ctx, icon: GIcons.logout, tone: c.brand, value: outTime, onTap: () => _pickTime(ctx, (t) => setDlgState(() => outTime = t))),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),

                // Remarks / Note
                label('Remarks / Note'),
                TextField(
                  controller: noteCtrl,
                  maxLines: 2,
                  style: GText.body2(c.textPrimary),
                  decoration: const InputDecoration(
                    hintText: 'e.g. Overtime approved, late arrival note...',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: () async {
                  record['status'] = curStatus;
                  record['note'] = noteCtrl.text.trim();
                  if (localShifts.isNotEmpty) {
                    record['shifts'] = localShifts;
                    final earliest = _findEarliestTime(localShifts);
                    final latest = _findLatestTime(localShifts);
                    if (earliest != null) {
                      record['checkInTime'] = earliest;
                      record['arrivalTime'] = earliest;
                    }
                    if (latest != null) {
                      record['checkOutTime'] = latest;
                      record['departureTime'] = latest;
                    }
                  } else {
                    if (inTime.isNotEmpty) {
                      record['checkInTime'] = inTime;
                      record['arrivalTime'] = inTime;
                    }
                    if (outTime.isNotEmpty) {
                      record['checkOutTime'] = outTime;
                      record['departureTime'] = outTime;
                    }
                  }
                  Navigator.pop(ctx);
                  await _saveRecordInstantly(empId, record);
                  if (mounted) {
                    AppToast.showSnackBar(context,
                      SnackBar(content: Text('Attendance updated for $empName')),
                    );
                  }
                },
                child: const Text('Save Changes'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _offboardEmployee(String empId) {
    final emp = FinanceLocalStorage.getEmployee(empId);
    if (emp == null) return;
    OffboardDialog.show(
      context,
      employeeData: emp,
      performedBy: LocalStorageService.getActiveUsername(),
      onOffboarded: () {
        if (mounted) setState(() {});
      },
    );
  }

  // ── Leave for several days (user, 2026-12-05) ──────────────────────────────
  // One employee (or everyone shown), a date range, a leave type. Each day is
  // saved through the same attendance save as "Mark On Leave". Sundays and
  // holidays are skipped unless the switches say otherwise; a day where the
  // employee already punched in is left as it is; a closed (locked) month is
  // reported, never forced.
  static const _leaveTypes = <String, String>{
    'casual': 'Casual',
    'sick': 'Sick',
    'annual': 'Annual',
    'unpaid': 'Unpaid',
  };

  void _openLeaveRangeDialog({String? empId}) {
    final employees = FinanceLocalStorage.getEmployees(widget.branchId).where((e) => e['isActive'] == true).toList();
    String idOf(Map e) => (e['localId'] ?? e['id'] ?? '').toString();
    final known = empId != null && employees.any((e) => idOf(e) == empId);
    String selectedEmpId = known ? empId : (employees.isNotEmpty ? idOf(employees.first) : '');
    final base = DateTime(widget.date.year, widget.date.month, widget.date.day);
    DateTimeRange range = DateTimeRange(start: base, end: base);
    String leaveType = 'casual';
    bool skipSundays = true;
    bool skipHolidays = true;
    bool saving = false;
    final reason = TextEditingController();

    // Which days of the range will really be marked, and why the others are not.
    ({List<DateTime> mark, int sundays, int holidays, int punched}) plan() {
      final mark = <DateTime>[];
      var sundays = 0, holidays = 0, punched = 0;
      final emp = FinanceLocalStorage.getEmployee(selectedEmpId);
      final dept = (emp?['department'] ?? 'all').toString();
      final role = (emp?['role'] ?? emp?['designation'] ?? 'all').toString();
      for (var d = range.start; !d.isAfter(range.end); d = DateTime(d.year, d.month, d.day + 1)) {
        final ds = DateFormat('yyyy-MM-dd').format(d);
        if (skipSundays && d.weekday == DateTime.sunday) {
          sundays++;
          continue;
        }
        if (skipHolidays &&
            FinanceLocalStorage.isHoliday(branchId: widget.branchId, dateStr: ds, employeeId: selectedEmpId, department: dept, role: role)) {
          holidays++;
          continue;
        }
        final rec = FinanceLocalStorage.attendanceBox.get('${selectedEmpId}_$ds');
        if (rec is Map && FinanceLocalStorage.hasAnyPunch(Map<String, dynamic>.from(rec))) {
          punched++;
          continue;
        }
        mark.add(d);
      }
      return (mark: mark, sundays: sundays, holidays: holidays, punched: punched);
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final c = ctx.comfort;
          final p = plan();
          final totalDays = range.end.difference(range.start).inDays + 1;
          Widget label(String t) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(t, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
              );
          final skipped = <String>[
            if (p.sundays > 0) '${p.sundays} Sunday${p.sundays == 1 ? '' : 's'}',
            if (p.holidays > 0) '${p.holidays} holiday${p.holidays == 1 ? '' : 's'}',
            if (p.punched > 0) '${p.punched} day${p.punched == 1 ? '' : 's'} already present (punched in)',
          ];

          Future<void> apply() async {
            setS(() => saving = true);
            var done = 0;
            final locked = <String>{};
            final note = reason.text.trim();
            for (final d in p.mark) {
              final ds = DateFormat('yyyy-MM-dd').format(d);
              try {
                await FinanceLocalStorage.saveAttendanceRecord(
                  branchId: widget.branchId,
                  data: {
                    'employeeId': selectedEmpId,
                    'date': ds,
                    'status': 'leave',
                    'leaveType': leaveType,
                    'checkInTime': null,
                    'checkOutTime': null,
                    'lastPunchTime': null,
                    'manualOverride': true,
                    if (note.isNotEmpty) 'note': note,
                  },
                  performedBy: LocalStorageService.getActiveUsername(),
                );
                done++;
              } catch (e) {
                locked.add(ds.substring(0, 7));
                debugPrint('[EmployeeManagementTab] leave range $ds: $e');
              }
            }
            if (ctx.mounted) Navigator.pop(ctx);
            if (!mounted) return;
            _draftRecords.remove(selectedEmpId);
            setState(() {});
            final name = (FinanceLocalStorage.getEmployee(selectedEmpId)?['name'] ?? 'Employee').toString();
            AppToast.showSnackBar(
              context,
              SnackBar(
                content: Text(
                  '$name: $done day${done == 1 ? '' : 's'} marked ${_leaveTypes[leaveType]} leave'
                  '${locked.isEmpty ? '' : '. Not changed: month ${locked.join(', ')} is closed.'}',
                ),
              ),
            );
          }

          return _dialogShell(
            ctx,
            icon: Icons.beach_access_rounded,
            tone: c.info,
            title: 'Leave for several days',
            subtitle: 'Marks every day in the range as leave',
            maxWidth: 520,
            onClose: saving ? null : () => Navigator.pop(ctx),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                label('Employee'),
                DropdownButtonFormField<String>(
                  initialValue: selectedEmpId.isEmpty ? null : selectedEmpId,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true),
                  items: employees
                      .map((e) => DropdownMenuItem(
                            value: idOf(e),
                            child: Text(
                              '${e['name'] ?? 'Staff'}${(e['role'] ?? e['designation'] ?? '').toString().isEmpty ? '' : '  ·  ${e['role'] ?? e['designation']}'}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: saving ? null : (v) { if (v != null) setS(() => selectedEmpId = v); },
                ),
                const SizedBox(height: Gsp.sp3),
                label('Dates'),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  onPressed: saving
                      ? null
                      : () async {
                          final picked = await showGmwfDateRangePicker(
                            context: ctx,
                            initialDateRange: range,
                            firstDate: DateTime(2024),
                            lastDate: DateTime.now().add(const Duration(days: 365)),
                            helpText: 'Leave from – to',
                          );
                          if (picked != null) setS(() => range = picked);
                        },
                  icon: const Icon(GIcons.calendar, size: 16),
                  label: Text(
                    totalDays == 1
                        ? '${GmwfDates.dayDmy(range.start)}   (1 day) — tap to change'
                        : 'From ${GmwfDates.dmy(range.start)}  to  ${GmwfDates.dmy(range.end)}   ($totalDays days)',
                    style: GText.body2Bold(c.textPrimary),
                  ),
                ),
                const SizedBox(height: Gsp.sp3),
                label('Type of leave'),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: _leaveTypes.entries
                      .map((t) => ChoiceChip(
                            label: Text(t.value),
                            selected: leaveType == t.key,
                            onSelected: saving ? null : (_) => setS(() => leaveType = t.key),
                          ))
                      .toList(),
                ),
                if (leaveType == 'unpaid')
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('Unpaid leave is taken off the salary.', style: GText.caption(c.warning)),
                  ),
                const SizedBox(height: Gsp.sp2),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: skipSundays,
                  onChanged: saving ? null : (v) => setS(() => skipSundays = v),
                  title: Text('Skip Sundays', style: GText.body2(c.textPrimary)),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: skipHolidays,
                  onChanged: saving ? null : (v) => setS(() => skipHolidays = v),
                  title: Text('Skip holidays', style: GText.body2(c.textPrimary)),
                ),
                const SizedBox(height: Gsp.sp2),
                label('Reason (optional)'),
                TextField(
                  controller: reason,
                  enabled: !saving,
                  decoration: const InputDecoration(isDense: true, hintText: 'e.g. family wedding, illness'),
                ),
                const SizedBox(height: Gsp.sp3),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(Gsp.sp3),
                  decoration: BoxDecoration(
                    color: c.info.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(Gr.r3),
                    border: Border.all(color: c.info.withValues(alpha: 0.25)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.mark.isEmpty
                            ? 'No day in this range will be marked.'
                            : '${p.mark.length} day${p.mark.length == 1 ? '' : 's'} will be marked ${_leaveTypes[leaveType]} leave.',
                        style: GText.body2Bold(c.textPrimary),
                      ),
                      if (skipped.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text('Left as they are: ${skipped.join(', ')}.', style: GText.caption(c.textSecondary)),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton.icon(
                onPressed: saving || p.mark.isEmpty || selectedEmpId.isEmpty ? null : apply,
                icon: saving
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(GIcons.checkCircle, size: 16),
                label: Text(p.mark.isEmpty ? 'Mark leave' : 'Mark ${p.mark.length} day${p.mark.length == 1 ? '' : 's'} as leave'),
              ),
            ],
          );
        },
      ),
    ).whenComplete(() => Future.delayed(const Duration(milliseconds: 400), reason.dispose));
  }

  void _pickTime(BuildContext context, ValueChanged<String> onSelected) async {
    final picked = await showGmwfTimePicker(context: context, initialTime: TimeOfDay.now());
    if (picked != null) {
      final now = DateTime.now();
      final dt = DateTime(now.year, now.month, now.day, picked.hour, picked.minute);
      onSelected(DateFormat('hh:mm a').format(dt));
    }
  }

  String _computeDuration(String inTime, String outTime) {
    try {
      final format = DateFormat('hh:mm a');
      final inDt = format.parse(inTime);
      final outDt = format.parse(outTime);
      final diff = outDt.difference(inDt);
      if (diff.isNegative) return '0h';
      final hours = diff.inHours;
      final mins = diff.inMinutes.remainder(60);
      return '${hours}h ${mins}m';
    } catch (_) {
      return '0h';
    }
  }

  String _computeTotalDuration(String? inTime, String? outTime, Map? shifts) {
    if (shifts != null && shifts.isNotEmpty) {
      int totalMinutes = 0;
      bool hasRunning = false;
      final format = DateFormat('hh:mm a');
      for (final entry in shifts.values) {
        if (entry is Map) {
          final sIn = entry['checkIn']?.toString();
          final sOut = entry['checkOut']?.toString();
          if (sIn != null && sIn.isNotEmpty && sIn != '--:--') {
            if (sOut != null && sOut.isNotEmpty && sOut != '--:--') {
              try {
                final inDt = format.parse(sIn);
                final outDt = format.parse(sOut);
                final diff = outDt.difference(inDt);
                if (!diff.isNegative) {
                  totalMinutes += diff.inMinutes;
                }
              } catch (_) {}
            } else {
              hasRunning = true;
            }
          }
        }
      }
      if (totalMinutes > 0) {
        final hours = totalMinutes ~/ 60;
        final mins = totalMinutes % 60;
        final durStr = '${hours}h ${mins}m';
        return hasRunning ? '$durStr (+Run)' : durStr;
      }
      if (hasRunning) return 'Running';
    }

    if (inTime != null && inTime.isNotEmpty && inTime != '--:--') {
      if (outTime != null && outTime.isNotEmpty && outTime != '--:--') {
        return _computeDuration(inTime, outTime);
      } else {
        return 'Running';
      }
    }
    return '0h';
  }
}
