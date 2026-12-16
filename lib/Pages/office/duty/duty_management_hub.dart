// lib/Pages/office/duty/duty_management_hub.dart
//
// Office ERP look (2026-12-02): OfficeErpPage with tabs + counts (no own title
// bar inside the executive shell), slim stat strip, dense tables with a
// right-hand record panel, dialogs on the offboard_dialog shell. Colours from
// the theme only (context.comfort). Duty / increment rules unchanged.

import 'package:gmwf/pages/office/duty/my_tasks_panel.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/design/components/app_toast.dart' as toast; // the app's notifications
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../services/finance_local_storage.dart';
import '../../../services/request_cloud_feed.dart' show RequestCloudFeed;
import 'package:gmwf/widgets/gmwf_empty_state.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'duty_models.dart';
import 'duty_rules.dart';
import 'duty_storage_service.dart';
import 'my_duties_page.dart';

const _uuid = Uuid();

/// "Tasks" (user, 2026-12-08: My Duties and Duties & Increments merged into
/// one screen). Tabs, by role:
/// - My tasks: everyone except the Chairman (never has tasks);
/// - Team today: every person in scope, Pending / Partial / Done;
/// - Approvals: approve / reject each task, approve the marked ones, or
///   Reject all of a person's waiting tasks;
/// - Assign tasks (permanent, date range, one day);
/// - Year progress & increments (Chairman overrides, HQ Manager requests);
/// - Requests (HQ Manager -> Chairman).
/// Chairman and HQ Manager see every branch (Branch filter); others their own.
class DutyManagementHub extends StatefulWidget {
  final String branchId;
  final String userRole;
  final String userId;

  /// The signed-in account (for the My tasks tab).
  final Map<String, dynamic> userData;

  const DutyManagementHub({
    super.key,
    required this.branchId,
    required this.userRole,
    this.userId = 'system',
    this.userData = const {},
  });

  @override
  State<DutyManagementHub> createState() => _DutyManagementHubState();
}

/// One person's row in Team today.
class _TeamRow {
  _TeamRow({
    required this.emp,
    required this.status,
    required this.done,
    required this.total,
    required this.sheet,
  });
  final Map<String, dynamic> emp;
  final TeamDayStatus status;
  final int done;
  final int total;
  final DailyDutySheet? sheet;
  String get id => (emp['id'] ?? emp['localId']).toString();
  String get name => (emp['name'] ?? id).toString();
}

class _DutyManagementHubState extends State<DutyManagementHub> {
  /// The selected tab, by id (the tabs shown depend on the role).
  String _tabId = '';
  bool _loading = true;
  List<Map<String, dynamic>> _employees = [];
  List<DailyDutySheet> _pendingSheets = [];
  List<_TeamRow> _team = [];

  // Shared search / filters of the Team today and Approvals tables.
  final TextEditingController _teamSearch = TextEditingController();
  String _teamQuery = '';
  final TextEditingController _apprSearch = TextEditingController();
  String _apprQuery = '';
  late Set<String> _hiddenBranches = OfficeErpPickFilter.loadHidden('tasks_branches');
  late Set<String> _hiddenDepts = OfficeErpPickFilter.loadHidden('tasks_departments');
  late Set<String> _hiddenTeamStatus = OfficeErpPickFilter.loadHidden('tasks_team_status');
  String? _selectedTeamId;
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
      _normRole == 'hq_manager' ||
      _normRole == 'hq manager' ||
      _normRole == 'hqmanager' ||
      _normRole == 'headquarters manager' ||
      _normRole == 'hq' ||
      _normRole == 'manager';

  /// Chairman / HQ Manager: every branch.
  bool get _global => DutyRules.seesAllBranches(_normRole);

  /// Roles that approve and assign (same list as the old Duties & Increments menu).
  bool get _isManager =>
      _isChairman ||
      _isHqManager ||
      _normRole == 'branch manager' ||
      _normRole == 'branch_manager' ||
      _normRole.contains('principal') ||
      _normRole.contains('supervisor');

  /// The Chairman has no My tasks tab (never has tasks).
  bool get _hasOwnTasks => !DutyRules.isTaskFreeRole(_normRole);

  /// This account's own staff id: nobody approves their own tasks.
  late final String? _ownEmpId =
      widget.userData.isEmpty ? null : MyTasks.taskOwnerId(widget.userData);

  /// The tabs this role sees: (id, label, icon).
  List<(String, String, IconData)> get _tabs => [
        if (_hasOwnTasks) ('mine', 'My tasks', GIcons.checklist),
        if (_isManager) ...[
          ('team', 'Team today', GIcons.users),
          ('approvals', 'Approvals', GIcons.checkCircle),
          ('assign', 'Assign tasks', GIcons.add),
          ('increments', 'Year progress & increments', GIcons.trendUp),
          ('requests', 'Requests', GIcons.send),
        ],
      ];

  String get _currentTab {
    final ids = [for (final t in _tabs) t.$1];
    if (ids.contains(_tabId)) return _tabId;
    // Managers open on Team today; staff on My tasks.
    return _isManager ? 'team' : (ids.isEmpty ? '' : ids.first);
  }

  void _goTab(String id) => setState(() => _tabId = id);

  /// Canonical branch key (aliases such as grt / Gujrat fold together).
  static String _branchKey(Object? b) {
    final s = (b ?? '').toString().trim();
    return s.isEmpty ? '' : RequestCloudFeed.canonicalBranch(s);
  }

  String _branchLabel(Map<String, dynamic>? emp, [String? fallback]) {
    final name = (emp?['branchName'] ?? '').toString().trim();
    if (name.isNotEmpty) return name;
    final id = (emp?['branchId'] ?? fallback ?? '').toString().trim();
    if (id.isEmpty) return '—';
    return id[0].toUpperCase() + id.substring(1);
  }

  bool _branchShown(String key) => !_hiddenBranches.contains(key.isEmpty ? '—' : key);

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _incSearch.dispose();
    _teamSearch.dispose();
    _apprSearch.dispose();
    _rev.dispose();
    super.dispose();
  }

  bool _canManageEmployee(Map<String, dynamic> emp) {
    if (_isChairman) return true;
    final sup = (emp['supervisorRole'] ?? '').toString().trim().toLowerCase();
    if (_isHqManager) {
      return sup != SupervisorRoles.chairman; // HQ manager does not approve themselves
    }
    // Everyone below HQ: their own branch only (user, 2026-12-09).
    final empBranch = _branchKey(emp['branchId']);
    if (!_global && (empBranch.isEmpty || empBranch != _branchKey(widget.branchId))) {
      return false;
    }
    if (_normRole == 'branch manager' || _normRole == 'branch_manager') return true;
    if (_normRole.contains('school')) {
      return sup == SupervisorRoles.schoolPrincipal;
    }
    if (_normRole.contains('principal')) {
      return sup == SupervisorRoles.principal;
    }
    return false;
  }

  /// [quiet]: keeps the lists on screen while reading again.
  Future<void> _loadAll({bool quiet = false}) async {
    if (!quiet) setState(() => _loading = true);
    await DutyStorageService.ensureInitialized();

    // Staff without a manager role only see My tasks.
    if (!_isManager) {
      if (!mounted) return;
      setState(() => _loading = false);
      return;
    }

    // The Chairman is never in the task lists (never has tasks).
    final allEmps = FinanceLocalStorage.getEmployees(_global ? 'all' : widget.branchId)
        .where((e) => e['isActive'] != false)
        .where(_canManageEmployee)
        .where((e) => !DutyRules.isTaskFreeEmployee(e))
        .toList();
    final empIds = {for (final e in allEmps) (e['id'] ?? e['localId']).toString()};

    // Chairman and HQ Manager: every branch (the HQ Manager saw none when the
    // sheets carried another spelling of the branch). Others: their own branch
    // and staff only. Never the viewer's own sheet, never the Chairman's.
    final pending = (await DutyStorageService.getAllSheets(pendingOnly: true)).where((s) {
      if (s.employeeId == _ownEmpId) return false;
      if (DutyRules.isTaskFreeEmployee(FinanceLocalStorage.getEmployee(s.employeeId))) return false;
      if (_global) return true;
      return empIds.contains(s.employeeId) && RequestCloudFeed.sameBranch(s.branchId, widget.branchId);
    }).toList();
    final requests = await DutyStorageService.getChangeRequests(
      branchId: _global ? null : widget.branchId,
    );

    // Team today: every person in scope, from today's sheet (read only; a
    // sheet is never made for someone else) or their assigned tasks.
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final team = <_TeamRow>[];
    for (final emp in allEmps) {
      final id = (emp['id'] ?? emp['localId'] ?? '').toString();
      if (id.isEmpty) continue;
      DailyDutySheet? sheet;
      var due = 0;
      try {
        sheet = await DutyStorageService.getDailySheet(id, today);
        final duties = await DutyStorageService.getAssignedDutiesForEmployee(id,
            jobTitle: emp['role']?.toString());
        due = duties.where((d) => d.isActiveOnDate(today) && !d.isOnTimeArrival).length;
      } catch (e, st) {
        logQuiet(e, st, 'duty_management_hub#team');
      }
      final markable = sheet?.tasks.where((t) => !t.isOnTimeArrival).toList();
      team.add(_TeamRow(
        emp: emp,
        status: DutyRules.teamDayStatus(sheet: sheet, dueCount: due),
        done: markable?.where((t) => t.claimedDone).length ?? 0,
        total: markable?.length ?? due,
        sheet: sheet,
      ));
    }

    final now = DateTime.now();
    final remainingDays =
        DateTime(_year, 12, 31).difference(now).inDays.clamp(0, 365);

    // One pass over the sheets for everybody (it was one pass per employee).
    final yearSheets = await DutyStorageService.getSheetsOfYearByEmployee(_year);
    _summaries.clear();
    _increments.clear();
    for (final emp in allEmps) {
      final empId = (emp['id'] ?? emp['localId'] ?? '').toString();
      if (empId.isEmpty) continue;
      final sheets = yearSheets[empId] ?? const <DailyDutySheet>[];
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
      _team = team;
      _requests = requests;
      _loading = false;
    });
    _rev.value++;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final pendingRequests = _requests.where((r) => r.status == ChangeRequestStatus.pending).length;
    final tabs = _tabs;
    final current = _currentTab;
    int teamCount(TeamDayStatus s) => _team.where((r) => r.status == s).length;

    final Widget body;
    if (tabs.isEmpty) {
      body = const GmwfEmptyState(
        illustration: GEmptyIllustrationKind.activity,
        title: 'Nothing here for this account',
        message: 'The Chairman is never given tasks.',
      );
    } else if (current == 'mine') {
      // Loads on its own: never waits for the team lists.
      body = MyDutiesPage(userData: widget.userData, embedded: true);
    } else if (_loading) {
      body = const GmwfLoading(message: 'Loading tasks…');
    } else {
      body = switch (current) {
        'team' => _buildTeamTab(),
        'approvals' => _buildApprovalsTab(),
        'assign' => _buildAssignTab(),
        'increments' => _buildIncrementsTab(),
        _ => _buildRequestsTab(),
      };
    }

    int? countOf(String id) => switch (id) {
          'team' => _team.length,
          'approvals' => _pendingSheets.length,
          'increments' => _employees.length,
          'requests' => pendingRequests,
          _ => null,
        };

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: 'Tasks',
        subtitle: _isManager
            ? 'My tasks, the team today, approvals, assigning and yearly increments'
            : 'Your daily tasks and yearly increment progress',
        icon: GIcons.checklist,
        breadcrumbs: const ['Office'],
        actions: [
          if (_isManager)
            OutlinedButton.icon(
              onPressed: _loadAll,
              icon: const Icon(GIcons.refresh, size: 16),
              label: const Text('Refresh'),
            ),
        ],
        tabs: tabs.length < 2
            ? null
            : OfficeErpTabs(
                labels: [for (final t in tabs) t.$2],
                icons: [for (final t in tabs) t.$3],
                counts: [for (final t in tabs) _loading ? null : countOf(t.$1)],
                selected: tabs.indexWhere((t) => t.$1 == current).clamp(0, tabs.length - 1),
                onChanged: (i) => _goTab(tabs[i].$1),
              ),
        stats: (_loading || !_isManager || current == 'mine')
            ? null
            : OfficeErpStatStrip([
                OfficeErpStat(
                  label: 'Pending today',
                  value: '${teamCount(TeamDayStatus.pending)}',
                  caption: 'of ${_team.length} people',
                  icon: GIcons.time,
                  color: teamCount(TeamDayStatus.pending) == 0 ? null : c.warning,
                  onTap: () => _goTab('team'),
                ),
                OfficeErpStat(
                  label: 'Partial today',
                  value: '${teamCount(TeamDayStatus.partial)}',
                  icon: GIcons.trendDown,
                  color: teamCount(TeamDayStatus.partial) == 0 ? null : c.info,
                  onTap: () => _goTab('team'),
                ),
                OfficeErpStat(
                  label: 'Done today',
                  value: '${teamCount(TeamDayStatus.done)}',
                  icon: GIcons.checkCircle,
                  color: teamCount(TeamDayStatus.done) == 0 ? null : c.success,
                  onTap: () => _goTab('team'),
                ),
                OfficeErpStat(
                  label: 'Sheets to approve',
                  value: '${_pendingSheets.length}',
                  icon: GIcons.checklist,
                  color: _pendingSheets.isEmpty ? null : c.warning,
                  onTap: () => _goTab('approvals'),
                ),
                OfficeErpStat(
                  label: 'Pending requests',
                  value: '$pendingRequests',
                  caption: 'of ${_requests.length}',
                  icon: GIcons.send,
                  color: pendingRequests == 0 ? null : c.info,
                  onTap: () => _goTab('requests'),
                ),
              ]),
        child: body,
      ),
    );
  }

  // ── Team today ─────────────────────────────────────────────────────────────

  static const _statusOrder = [
    TeamDayStatus.pending,
    TeamDayStatus.partial,
    TeamDayStatus.done,
    TeamDayStatus.noTasks,
    TeamDayStatus.dayOff,
  ];

  String _teamStatusLabel(TeamDayStatus s) => switch (s) {
        TeamDayStatus.pending => 'Pending',
        TeamDayStatus.partial => 'Partial',
        TeamDayStatus.done => 'Done',
        TeamDayStatus.noTasks => 'No tasks today',
        TeamDayStatus.dayOff => 'Day off',
      };

  Color _teamStatusTone(GComfortColors c, TeamDayStatus s) => switch (s) {
        TeamDayStatus.pending => c.warning,
        TeamDayStatus.partial => c.info,
        TeamDayStatus.done => c.success,
        TeamDayStatus.noTasks => c.textMuted,
        TeamDayStatus.dayOff => c.textMuted,
      };

  /// Branch filter shared by Team today and Approvals (Chairman / HQ Manager).
  Widget? _branchFilter(Iterable<String> keys, Map<String, String> labels) {
    if (!_global) return null;
    final counts = <String, int>{};
    for (final k in keys) {
      final kk = k.isEmpty ? '—' : k;
      counts[kk] = (counts[kk] ?? 0) + 1;
    }
    if (counts.length < 2) return null;
    final sorted = counts.keys.toList()..sort((a, b) => (labels[a] ?? a).compareTo(labels[b] ?? b));
    return OfficeErpPickFilter(
      label: 'Branch',
      options: {for (final k in sorted) k: labels[k] ?? k},
      counts: counts,
      hidden: _hiddenBranches,
      storageKey: 'tasks_branches',
      onChanged: (h) => setState(() => _hiddenBranches = h),
    );
  }

  /// The employee's department as shown ("—" when none is saved).
  static String _deptOf(Map<String, dynamic>? emp) {
    final d = (emp?['department'] ?? '').toString().trim();
    return d.isEmpty ? '—' : d;
  }

  bool _deptShown(Map<String, dynamic>? emp) => !_hiddenDepts.contains(_deptOf(emp));

  /// Department filter shared by Team today, Approvals and Year progress.
  Widget? _deptFilter(Iterable<Map<String, dynamic>?> emps) {
    final counts = <String, int>{};
    for (final e in emps) {
      final d = _deptOf(e);
      counts[d] = (counts[d] ?? 0) + 1;
    }
    if (counts.length < 2) return null;
    final sorted = counts.keys.toList()..sort();
    return OfficeErpPickFilter(
      label: 'Department',
      options: {for (final d in sorted) d: d == '—' ? 'No department' : d},
      counts: counts,
      hidden: _hiddenDepts,
      storageKey: 'tasks_departments',
      onChanged: (h) => setState(() => _hiddenDepts = h),
    );
  }

  Widget _buildTeamTab() {
    final c = context.comfort;
    if (_team.isEmpty) {
      return const GmwfEmptyState(
        illustration: GEmptyIllustrationKind.activity,
        title: 'No staff in your scope',
        message: 'Staff records of your branch show here with their tasks of today.',
      );
    }
    final wide = OfficeErp.wide(context);
    final branchLabels = <String, String>{
      for (final r in _team) (_branchKey(r.emp['branchId']).isEmpty ? '—' : _branchKey(r.emp['branchId'])): _branchLabel(r.emp),
    };
    final statusCounts = <String, int>{};
    for (final r in _team) {
      statusCounts[r.status.name] = (statusCounts[r.status.name] ?? 0) + 1;
    }
    final rows = _team.where((r) {
      if (!_branchShown(_branchKey(r.emp['branchId']))) return false;
      if (!_deptShown(r.emp)) return false;
      if (_hiddenTeamStatus.contains(r.status.name)) return false;
      if (_teamQuery.isEmpty) return true;
      return r.name.toLowerCase().contains(_teamQuery) ||
          (r.emp['role'] ?? '').toString().toLowerCase().contains(_teamQuery);
    }).toList()
      ..sort((a, b) {
        final s = _statusOrder.indexOf(a.status).compareTo(_statusOrder.indexOf(b.status));
        return s != 0 ? s : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    _TeamRow? selected;
    for (final r in rows) {
      if (r.id == _selectedTeamId) selected = r;
    }

    final table = OfficeErpTable<_TeamRow>(
      rows: rows,
      rowKey: (r) => r.id,
      selectedKey: selected?.id,
      minWidth: 640,
      empty: GmwfEmptyState.search(),
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedTeamId = r.id == _selectedTeamId ? null : r.id);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _teamPanel(r, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Person',
          flex: 4,
          sortValue: (r) => r.name.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.name, sub: (r.emp['role'] ?? 'Staff').toString()),
        ),
        if (_global)
          OfficeErpColumn(
            label: 'Branch',
            flex: 2,
            hideBelow: 760,
            sortValue: (r) => _branchLabel(r.emp),
            cell: (r) => OfficeErpCell.text(context, _branchLabel(r.emp)),
          ),
        OfficeErpColumn(
          label: 'Ticked',
          width: 90,
          numeric: true,
          sortValue: (r) => r.total == 0 ? -1 : r.done / r.total,
          cell: (r) => OfficeErpCell.mono(context, r.total == 0 ? '—' : '${r.done} / ${r.total}'),
        ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => _statusOrder.indexOf(r.status),
          cell: (r) => OfficeErpChip(_teamStatusLabel(r.status), color: _teamStatusTone(c, r.status)),
        ),
      ],
    );

    return OfficeErpMasterDetail(
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _teamSearch,
          searchHint: 'Search person or job',
          onSearch: (v) => setState(() => _teamQuery = v.trim().toLowerCase()),
          filters: [
            ?_branchFilter(_team.map((r) => _branchKey(r.emp['branchId'])), branchLabels),
            ?_deptFilter(_team.map((r) => r.emp)),
            OfficeErpPickFilter(
              label: 'Status',
              options: {for (final s in _statusOrder) s.name: _teamStatusLabel(s)},
              counts: statusCounts,
              hidden: _hiddenTeamStatus,
              storageKey: 'tasks_team_status',
              onChanged: (h) => setState(() => _hiddenTeamStatus = h),
            ),
          ],
        ),
        child: table,
      ),
      detail: (wide && selected != null)
          ? _teamPanel(selected, onClose: () => setState(() => _selectedTeamId = null))
          : null,
    );
  }

  Widget _teamPanel(_TeamRow r, {VoidCallback? onClose}) {
    final c = context.comfort;
    final sheet = r.sheet;
    final waiting = _pendingSheets.where((s) => s.employeeId == r.id).length;
    return OfficeErpDetailPanel(
      title: r.name,
      subtitle: '${(r.emp['role'] ?? 'Staff')} · ${_branchLabel(r.emp)}',
      leading: GmwfIconTile(icon: GIcons.users, tone: _teamStatusTone(c, r.status), size: 36),
      onClose: onClose,
      chips: [
        OfficeErpChip(_teamStatusLabel(r.status), color: _teamStatusTone(c, r.status)),
        if (r.total > 0) OfficeErpChip('${r.done} of ${r.total} ticked', color: c.textSecondary),
      ],
      actions: [
        if (waiting > 0)
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
              onPressed: () {
                onClose?.call();
                _goTab('approvals');
              },
              icon: const Icon(GIcons.checkCircle, size: 16),
              label: Text('Open approvals ($waiting waiting)'),
            ),
          ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('TODAY', style: GText.overline(c.textMuted)),
        ),
        if (sheet == null)
          Text(
            r.total == 0
                ? 'No tasks are due today.'
                : '${r.total} ${r.total == 1 ? 'task is' : 'tasks are'} due today. Not opened yet: Pending.',
            style: GText.body2(c.textSecondary),
          )
        else if (!sheet.isWorkingDay)
          Text('Not a working day (${sheet.attendanceStatus}).', style: GText.body2(c.textSecondary))
        else
          for (final t in sheet.tasks)
            Container(
              margin: const EdgeInsets.only(bottom: Gsp.sp2),
              padding: const EdgeInsets.all(Gsp.sp3),
              decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
              child: Row(children: [
                Icon(t.claimedDone ? GIcons.checkCircle : GIcons.time,
                    size: 18, color: t.claimedDone ? c.success : c.warning),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text(t.dutyTitleEn, style: GText.body2Bold(c.textPrimary))),
                OfficeErpChip(t.claimedDone ? 'Done' : 'Pending', color: t.claimedDone ? c.success : c.warning),
              ]),
            ),
      ],
    );
  }

  // ── 1. Approvals Inbox ─────────────────────────────────────────────────────

  /// After a decision: the sheet changes on screen at once, then the figures are read again
  /// behind it (the whole screen went back to "Loading tasks…" after every click).
  Future<void> _afterReview(List<DailyDutySheet> updated) async {
    if (!mounted) return;
    final byId = {for (final s in updated) s.id: s};
    setState(() {
      _pendingSheets = [
        for (final s in _pendingSheets)
          if ((byId[s.id] ?? s).hasPendingApprovals) byId[s.id] ?? s,
      ];
    });
    _rev.value++;
    await _loadAll(quiet: true);
  }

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
    await _afterReview([updated]);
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
    await _afterReview([updated]);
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
    await _afterReview([updated]);
  }

  /// "Reject all" (user, 2026-12-08): every task still waiting from this
  /// person, on all their days waiting for review. Asks first.
  Future<void> _rejectAllFor(String employeeId) async {
    final sheets = _pendingSheets.where((s) => s.employeeId == employeeId).toList();
    final count = sheets.fold<int>(
        0, (n, s) => n + s.tasks.where((t) => t.status == DutyApprovalStatus.pending).length);
    if (count == 0) return;
    final name = _empNameOf(employeeId);
    final ok = await confirmGmwf(
      context,
      title: 'Reject all of $name?',
      message: 'All $count ${count == 1 ? 'task' : 'tasks'} waiting for review from $name'
          '${sheets.length > 1 ? ' (${sheets.length} days)' : ''} will be rejected and count 0 points. '
          'Tasks already approved are not changed.',
      confirmLabel: 'Reject all $count',
      danger: true,
    );
    if (ok != true) return;
    final rejected = [
      for (final s in sheets)
        DutyRules.rejectAllPending(sheet: s, actorId: widget.userId, actorRole: widget.userRole),
    ];
    for (final s in rejected) {
      await DutyStorageService.saveDailySheet(s);
    }
    toast.AppToast.fromSnackBar(SnackBar(content: Text('Rejected $count ${count == 1 ? 'task' : 'tasks'} of $name.')));
    await _afterReview(rejected);
  }

  String _empNameOf(String employeeId) {
    final emp = FinanceLocalStorage.getEmployee(employeeId);
    return (emp?['name'] ?? employeeId).toString();
  }

  Widget _buildApprovalsTab() {
    if (_pendingSheets.isEmpty) {
      return const GmwfEmptyState(
        illustration: GEmptyIllustrationKind.activity,
        title: 'Nothing waiting for approval',
        message: 'Tasks your staff tick show here for you to approve or reject.',
      );
    }
    final wide = OfficeErp.wide(context);
    final names = {for (final s in _pendingSheets) s.employeeId: _empNameOf(s.employeeId)};
    final emps = {for (final s in _pendingSheets) s.employeeId: FinanceLocalStorage.getEmployee(s.employeeId)};
    String keyOf(DailyDutySheet s) => _branchKey(emps[s.employeeId]?['branchId'] ?? s.branchId);
    final branchLabels = <String, String>{
      for (final s in _pendingSheets) (keyOf(s).isEmpty ? '—' : keyOf(s)): _branchLabel(emps[s.employeeId], s.branchId),
    };
    final rows = _pendingSheets.where((s) {
      if (!_branchShown(keyOf(s))) return false;
      if (!_deptShown(emps[s.employeeId])) return false;
      if (_apprQuery.isEmpty) return true;
      return (names[s.employeeId] ?? '').toLowerCase().contains(_apprQuery) || s.date.contains(_apprQuery);
    }).toList();
    DailyDutySheet? selected;
    for (final s in rows) {
      if (s.id == _selectedSheetId) selected = s;
    }

    final table = OfficeErpTable<DailyDutySheet>(
      rows: rows,
      rowKey: (s) => s.id,
      selectedKey: selected?.id,
      minWidth: 620,
      empty: GmwfEmptyState.search(),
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
        if (_global)
          OfficeErpColumn(
            label: 'Branch',
            flex: 2,
            hideBelow: 760,
            sortValue: (s) => branchLabels[keyOf(s).isEmpty ? '—' : keyOf(s)] ?? '',
            cell: (s) => OfficeErpCell.text(context, branchLabels[keyOf(s).isEmpty ? '—' : keyOf(s)] ?? '—'),
          ),
        OfficeErpColumn(
          label: 'Date',
          flex: 2,
          sortValue: (s) => s.date,
          cell: (s) {
            final d = DateTime.tryParse(s.date);
            return OfficeErpCell.mono(context, d == null ? s.date : DateFormat('dd-MM-yyyy').format(d));
          },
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
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _apprSearch,
          searchHint: 'Search person or date',
          onSearch: (v) => setState(() => _apprQuery = v.trim().toLowerCase()),
          filters: [
            ?_branchFilter(_pendingSheets.map(keyOf), branchLabels),
            ?_deptFilter(_pendingSheets.map((s) => emps[s.employeeId])),
          ],
        ),
        child: table,
      ),
      detail: (wide && selected != null)
          ? _sheetPanel(selected, onClose: () => setState(() => _selectedSheetId = null))
          : null,
    );
  }

  Widget _sheetPanel(DailyDutySheet sheet, {VoidCallback? onClose}) {
    final c = context.comfort;
    final empName = _empNameOf(sheet.employeeId);
    final day = DateTime.tryParse(sheet.date);
    final dayText = day == null ? sheet.date : DateFormat('EEE, dd-MM-yyyy').format(day);
    final marked = sheet.tasks.where((t) => t.claimedDone).length;
    String pts(num v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

    // Redesign (user, 2026-12-08): the employee and the day on separate lines, what
    // was marked as chips, each task with its Urdu name on its own line and two
    // labelled buttons instead of bare tick / cross icons. Same three actions.
    return OfficeErpDetailPanel(
      title: empName,
      subtitle: dayText,
      onClose: onClose,
      leading: GmwfIconTile(icon: GIcons.checkCircle, tone: c.brand, size: 36),
      chips: [
        OfficeErpChip('$marked of ${sheet.tasks.length} marked done', color: marked == 0 ? c.textMuted : c.info),
        OfficeErpChip('${pts(sheet.claimedPoints)} / ${pts(sheet.possiblePoints)} points', color: c.textSecondary),
      ],
      // Two buttons of one size (user, 2026-12-08).
      actions: [
        SizedBox(
          width: double.infinity,
          child: Row(children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: marked == 0 ? null : () => _approveClaimed(sheet),
                icon: const Icon(GIcons.checkCircle, size: 16),
                label: Text(marked == 0 ? 'Nothing marked done' : 'Approve $marked marked done',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: c.danger,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(0, 44),
                ),
                onPressed: () => _rejectAllFor(sheet.employeeId),
                icon: const Icon(GIcons.cancel, size: 16),
                label: const Text('Reject all', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ),
          ]),
        ),
      ],
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
          child: Text('TASKS', style: GText.overline(c.textMuted)),
        ),
        for (final task in sheet.tasks)
          Container(
            margin: const EdgeInsets.only(bottom: Gsp.sp2),
            padding: const EdgeInsets.all(Gsp.sp3),
            decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: Text(task.dutyTitleEn, style: GText.body2Bold(c.textPrimary))),
                const SizedBox(width: Gsp.sp2),
                Text('${pts(sheet.taskShare)} points', style: GText.caption(c.textMuted)),
              ]),
              if (task.dutyTitleUr.trim().isNotEmpty && task.dutyTitleUr.trim() != task.dutyTitleEn.trim())
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(task.dutyTitleUr, style: GText.urdu(c.textSecondary, size: 14)),
                ),
              const SizedBox(height: Gsp.sp2),
              Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                OfficeErpChip(
                  task.claimedDone ? 'Marked done by staff' : 'Not marked by staff',
                  color: task.claimedDone ? c.info : c.textMuted,
                  icon: task.claimedDone ? GIcons.checkCircle : null,
                ),
                OfficeErpChip(_taskStatusLabel(task.status.name), color: _taskStatusTone(c, task.status.name)),
              ]),
              const SizedBox(height: Gsp.sp2),
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: c.success,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: () => _approveTask(sheet, task),
                    icon: const Icon(GIcons.checkCircle, size: 16),
                    label: const Text('Approve'),
                  ),
                ),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.danger,
                      side: BorderSide(color: c.danger.withValues(alpha: 0.5)),
                      minimumSize: const Size(0, 40),
                    ),
                    onPressed: () => _rejectTask(sheet, task),
                    icon: const Icon(GIcons.cancel, size: 16),
                    label: const Text('Reject'),
                  ),
                ),
              ]),
            ]),
          ),
      ],
    );
  }

  /// "pending" → "Waiting for review" etc.; an unknown status shows as written.
  String _taskStatusLabel(String status) => switch (status.toLowerCase()) {
        'pending' => 'Waiting for review',
        'approved' => 'Approved',
        'rejected' => 'Rejected',
        'partial' => 'Partly approved',
        _ => status.isEmpty ? '—' : status[0].toUpperCase() + status.substring(1),
      };

  Color _taskStatusTone(GComfortColors c, String status) => switch (status.toLowerCase()) {
        'approved' => c.success,
        'rejected' => c.danger,
        'pending' => c.warning,
        _ => c.textMuted,
      };
  // ── 2. Assign Duties (Permanent / Temporary / One-day) ─────────────────────

  Widget _buildAssignTab() {
    String? selectedEmpId = _employees.isNotEmpty
        ? (_employees.first['id'] ?? _employees.first['localId'])?.toString()
        : null;
    final enCtrl = TextEditingController();
    final urCtrl = TextEditingController();
    DutyDurationType duration = DutyDurationType.permanent;
    DutyFrequency frequency = DutyFrequency.daily;
    int dueWeekday = DateTime.monday;
    int dueDayOfMonth = 1;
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
                                  // Score uses equal shares; kept for older builds.
                                  points: 1.0,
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
                                  assignedByName: MyTasks.nameOfUser(widget.userId),
                                  assignedAt: DateTime.now(),
                                  frequency: duration == DutyDurationType.oneDay
                                      ? DutyFrequency.daily
                                      : frequency,
                                  dueWeekday: frequency == DutyFrequency.weekly
                                      ? dueWeekday
                                      : null,
                                  dueDayOfMonth: frequency == DutyFrequency.monthly
                                      ? dueDayOfMonth
                                      : null,
                                );
                                await DutyStorageService.assignDutyToEmployee(
                                  selectedEmpId!,
                                  item,
                                );
                                if (!ctx.mounted) return;
                                toast.AppToast.fromSnackBar(
                                  SnackBar(
                                      content: Text(
                                          'Task assigned (${MyTasks.repeatLabel(item)}). It shows in their My tasks.')),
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
                      GmwfSelectField<String>(
                        label: 'Employee',
                        value: selectedEmpId,
                        menuWidth: 360,
                        items: [
                          for (final e in _employees)
                            GmwfSelectItem(
                              (e['id'] ?? e['localId']).toString(),
                              '${e['name']} (${e['role'] ?? 'Staff'})',
                            ),
                        ],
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
                            child: GmwfSelect<DutyDurationType>(
                              label: 'Duration',
                              value: duration,
                              expand: true,
                              height: 44,
                              items: const [
                                GmwfSelectItem(DutyDurationType.permanent, 'Permanent (Daily)'),
                                GmwfSelectItem(DutyDurationType.temporary, 'Temporary (Date Range)'),
                                GmwfSelectItem(DutyDurationType.oneDay, 'One-Day Duty'),
                              ],
                              onChanged: (v) => setLocal(() => duration = v),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: Gsp.sp2),
                      // Points are no longer typed (user, 2026-12-08): a day is worth
                      // 100 points shared equally by that person's tasks of the day.
                      Text(
                        'Points are automatic: each day is worth 100 points, shared equally by that '
                        'person\'s tasks of the day (3 tasks = 33 each, 10 tasks = 10 each).',
                        style: GText.caption(context.comfort.textMuted),
                      ),
                      if (duration != DutyDurationType.oneDay) ...[
                        const SizedBox(height: Gsp.sp3),
                        Row(
                          children: [
                            Expanded(
                              child: GmwfSelect<DutyFrequency>(
                                label: 'Repeats',
                                value: frequency,
                                expand: true,
                                height: 44,
                                items: const [
                                  GmwfSelectItem(DutyFrequency.daily, 'Every day'),
                                  GmwfSelectItem(DutyFrequency.weekly, 'Once a week'),
                                  GmwfSelectItem(DutyFrequency.monthly, 'Once a month'),
                                ],
                                onChanged: (v) => setLocal(() => frequency = v),
                              ),
                            ),
                            if (frequency == DutyFrequency.weekly) ...[
                              const SizedBox(width: Gsp.sp3),
                              Expanded(
                                child: GmwfSelect<int>(
                                  label: 'Due on',
                                  value: dueWeekday,
                                  expand: true,
                                  height: 44,
                                  items: [
                                    for (var i = 0; i < 7; i++)
                                      GmwfSelectItem(i + 1, MyTasks.weekdayNames[i]),
                                  ],
                                  onChanged: (v) => setLocal(() => dueWeekday = v),
                                ),
                              ),
                            ],
                            if (frequency == DutyFrequency.monthly) ...[
                              const SizedBox(width: Gsp.sp3),
                              Expanded(
                                child: GmwfSelect<int>(
                                  label: 'Due on day',
                                  value: dueDayOfMonth,
                                  expand: true,
                                  height: 44,
                                  searchAfter: 99,
                                  items: [
                                    for (var d = 1; d <= 31; d++)
                                      GmwfSelectItem(d, d == 31 ? '31 (last day)' : '$d'),
                                  ],
                                  onChanged: (v) => setLocal(() => dueDayOfMonth = v),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (frequency != DutyFrequency.daily)
                          Padding(
                            padding: const EdgeInsets.only(top: Gsp.sp2),
                            child: Text(
                              frequency == DutyFrequency.weekly
                                  ? 'The task shows on that day each week and is counted on that day only.'
                                  : 'The task shows on that day each month (a short month uses its last day; a Sunday moves to Saturday).',
                              style: GText.caption(context.comfort.textSecondary),
                            ),
                          ),
                      ],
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
    String bKey(Map<String, dynamic> e) {
      final k = _branchKey(e['branchId']);
      return k.isEmpty ? '—' : k;
    }
    final branchLabels = <String, String>{for (final e in all) bKey(e): _branchLabel(e)};
    final rows = all.where((e) {
      if (_hiddenIncRoles.contains(roleOf(e))) return false;
      if (!_branchShown(_branchKey(e['branchId']))) return false;
      if (!_deptShown(e)) return false;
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
          cell: (e) => OfficeErpCell.primary(
            context,
            '${e['name']}',
            sub: [roleOf(e), if (_deptOf(e) != '—') _deptOf(e)].join(' · '),
          ),
        ),
        if (_global)
          OfficeErpColumn(
            label: 'Branch',
            flex: 2,
            hideBelow: 900,
            sortValue: (e) => _branchLabel(e),
            cell: (e) => OfficeErpCell.text(context, _branchLabel(e)),
          ),
        // Each working day is worth 100 points shared equally by that day's
        // tasks, so people with few or many tasks are scored alike.
        OfficeErpColumn(
          label: 'Tasks / day',
          width: 90,
          numeric: true,
          hideBelow: 760,
          sortValue: (e) => _summaries[idOf(e)]!.tasksPerDay,
          cell: (e) {
            final s = _summaries[idOf(e)]!;
            if (!s.hasData) return OfficeErpCell.text(context, '—', muted: true);
            final t = s.tasksPerDay;
            return OfficeErpCell.mono(context, t == t.roundToDouble() ? t.toStringAsFixed(0) : t.toStringAsFixed(1));
          },
        ),
        OfficeErpColumn(
          label: 'Days',
          width: 60,
          numeric: true,
          hideBelow: 760,
          sortValue: (e) => _summaries[idOf(e)]!.workingDaysCount,
          cell: (e) => OfficeErpCell.mono(context, '${_summaries[idOf(e)]!.workingDaysCount}'),
        ),
        OfficeErpColumn(
          label: 'Score',
          width: 90,
          numeric: true,
          sortValue: (e) {
            final s = _summaries[idOf(e)]!;
            return s.hasData ? s.performancePercent : -1;
          },
          cell: (e) {
            final s = _summaries[idOf(e)]!;
            if (!s.hasData) return OfficeErpCell.text(context, 'No tasks yet', muted: true);
            return OfficeErpCell.mono(context, '${s.performancePercent.toStringAsFixed(1)}%');
          },
        ),
        OfficeErpColumn(
          label: 'Missed',
          width: 80,
          numeric: true,
          sortValue: (e) => _summaries[idOf(e)]!.percentageDrop,
          cell: (e) {
            final s = _summaries[idOf(e)]!;
            if (!s.hasData) return OfficeErpCell.text(context, '—', muted: true);
            return OfficeErpCell.mono(context, '${s.percentageDrop.toStringAsFixed(1)}%',
                color: s.percentageDrop > 10 ? c.warning : null);
          },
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
            if (inc.currentSalary <= 0) {
              return OfficeErpCell.text(context, 'No salary saved', muted: true);
            }
            // The increment is a percentage of this person's OWN salary.
            final add = inc.newSalary - inc.currentSalary;
            final pct = inc.finalIncrementPercent.toStringAsFixed(0);
            return OfficeErpCell.mono(
              context,
              add > 0
                  ? 'Rs. ${fmt.format(inc.currentSalary)}  →  Rs. ${fmt.format(inc.newSalary)} (+$pct% · +Rs. ${fmt.format(add)})'
                  : 'Rs. ${fmt.format(inc.currentSalary)} (no increment)',
              color: add > 0 ? c.success : c.textSecondary,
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
          ?_branchFilter(all.map(bKey).map((k) => k == '—' ? '' : k), branchLabels),
          ?_deptFilter(all),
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
    return GmwfDialog(
      icon: icon,
      tone: tone,
      title: title,
      subtitle: subtitle,
      maxWidth: 460,
      onClose: () => Navigator.pop(ctx, false),
      body: body,
      actions: actions,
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
              GmwfSelect<ChangeRequestAction>(
                label: 'Action',
                value: reqAction,
                expand: true,
                height: 44,
                items: const [
                  GmwfSelectItem(ChangeRequestAction.increase, 'Increase'),
                  GmwfSelectItem(ChangeRequestAction.decrease, 'Decrease'),
                  GmwfSelectItem(ChangeRequestAction.revert, 'Revert'),
                ],
                onChanged: (v) => setDlg(() => reqAction = v),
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
