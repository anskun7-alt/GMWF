// lib/pages/office/finance_page.dart

import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:gmwf/design/design_system.dart' hide Gsp, GText, Gr;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../../theme/role_theme_provider.dart';
import '../../theme/app_theme.dart';
import '../../services/permission_service.dart';
import '../../services/finance_local_storage.dart';
import '../../services/finance_loans_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/sync_service.dart';
import 'employee_management_tab.dart';
import 'payroll_tab.dart';
import 'audit_trail_tab.dart';
import 'expenses_tab.dart';
import 'loans_tab.dart';
import 'employee_form_sheet.dart';
import 'holiday_manager_dialog.dart';
import 'finance_report_helper.dart';
import 'shared_widgets.dart';
import '../../services/finance_ledger_storage.dart';
import 'finance_overview_dashboard.dart';
import 'report_builder_page.dart';
import 'bank_accounts_sheet.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show Gsp, GText, GIcons, Gr;

// Colours come only from the user's app theme (`context.comfort`); the page is
// built on the Office ERP kit (header + tabs, toolbar, tab body).

class FinancePage extends StatefulWidget {
  final String branchId;
  final bool isAdmin;
  final int initialTabIndex;

  const FinancePage({
    super.key,
    required this.branchId,
    this.isAdmin = false,
    this.initialTabIndex = 0,
  });

  @override
  State<FinancePage> createState() => _FinancePageState();
}

class _FinancePageState extends State<FinancePage> {
  int _selectedIndex = 0;
  late String _activeBranchId;
  String _selectedDeptFilter = 'all';
  List<Map<String, dynamic>> _branches = [];
  bool _isLoadingBranches = false;
  bool _isDownloadingData = false;

  int _pendingSyncCount = 0;
  bool _hasConflicts = false;
  late final Box _syncBox;

  DateTime _attendanceDate = DateTime.now();
  String _payrollMonthKey = DateFormat('yyyy-MM').format(DateTime.now());

  String _getEffectiveUserBranch() {
    final curUser = LocalStorageService.getActiveUserData();
    if (curUser.isNotEmpty) {
      final role = LocalStorageService.getActiveUserRole();
      final isBranchScoped = role == 'branch manager' || role == 'supervisor' || !BranchLock.canPickOtherBranches();
      if (isBranchScoped) {
        final bId = (curUser['branchId']?.toString() ?? '').trim();
        if (bId.isNotEmpty && bId != 'all' && bId != 'global') return bId;
      }
    }
    final raw = widget.branchId;
    // Branch lock (user, 2026-12-04): non-HQ users always see their own branch only.
    if (!BranchLock.canPickOtherBranches()) {
      final own = BranchLock.scopeBranch(raw);
      if (own.isNotEmpty && own != 'all' && own != 'global') return own;
    }
    return (raw == 'global' || raw.isEmpty) ? 'all' : raw;
  }

  @override
  void didUpdateWidget(covariant FinancePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The app shell's sidebar switches sections by passing a new tab index;
    // keep the loaded data and just change the section.
    if (widget.initialTabIndex != oldWidget.initialTabIndex) {
      setState(() => _selectedIndex = widget.initialTabIndex.clamp(0, 7));
    }
  }

  @override
  void initState() {
    super.initState();
    _activeBranchId = _getEffectiveUserBranch();
    _selectedIndex = widget.initialTabIndex.clamp(0, 7);
    FinanceLocalStorage.ensureBoxesOpen().then((_) {
      if (mounted) setState(() {});
    });
    if (Hive.isBoxOpen(LocalStorageService.syncBox)) {
      _syncBox = Hive.box(LocalStorageService.syncBox);
      _updateSyncCount();
      _syncListenable = DebouncedBoxListenable.shared(_syncBox)..addListener(_updateSyncCount);
    } else {
      LocalStorageService.ensureBoxOpen(LocalStorageService.syncBox).then((box) {
        if (!mounted) return;
        _syncBox = box;
        _updateSyncCount();
        _syncListenable = DebouncedBoxListenable.shared(_syncBox)..addListener(_updateSyncCount);
      });
    }
    FinanceLedgerStorage.initEngine();
    _loadBranches();
  }

  // Kept so dispose() removes the listener from the same listenable (a fresh one removed
  // nothing, and every sync-queue write kept calling into this disposed page).
  ValueListenable<Box>? _syncListenable;

  @override
  void dispose() {
    try {
      _syncListenable?.removeListener(_updateSyncCount);
      _syncListenable = null;
    } catch (_) {}
    super.dispose();
  }

  void _updateSyncCount() {
    if (!mounted) return;
    final pending = _syncBox.values.where((v) =>
        v is Map && (
          v['type']?.toString().startsWith('save_employee') == true ||
          v['type']?.toString().startsWith('save_salary') == true ||
          v['type']?.toString().startsWith('save_attendance') == true ||
          v['type']?.toString().startsWith('save_finance_settings') == true ||
          v['type']?.toString().startsWith('save_branch_transfer') == true ||
          v['type']?.toString().startsWith('save_expense') == true ||
          v['type']?.toString().startsWith('void_expense') == true ||
          v['type']?.toString().startsWith('save_audit_log') == true
        )
      ).length;

      final conflicts = Hive.isBoxOpen(LocalStorageService.financeSettingsBox)
          ? Hive.box(LocalStorageService.financeSettingsBox).get('sync_conflicts') as List?
          : null;
    final hasConflicts = conflicts != null && conflicts.isNotEmpty;
    // Rebuild the whole Finance page only when the badge really changes.
    if (pending == _pendingSyncCount && hasConflicts == _hasConflicts) return;
    setState(() {
      _pendingSyncCount = pending;
      _hasConflicts = hasConflicts;
    });
  }

  Future<void> _loadBranches() async {
    setState(() => _isLoadingBranches = true);
    final userRole = LocalStorageService.getActiveUserRole();
    final isBranchScoped = userRole == 'branch manager' || userRole == 'supervisor' || !BranchLock.canPickOtherBranches();

    // 1. Load 100% locally from Hive first using FinanceLocalStorage.getAllKnownBranches
    if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      final known = FinanceLocalStorage.getAllKnownBranches();
      if (known.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _branches = known;
          if (isBranchScoped) {
            _activeBranchId = _getEffectiveUserBranch();
            _branches = _branches.where((b) => b['id'].toString().toLowerCase().trim() == _activeBranchId.toLowerCase().trim()).toList();
          }
          _isLoadingBranches = false;
        });
        _triggerDownloadForActiveBranch();
        return;
      }
    }

    // 2. Fallback to Firestore only if local box is empty
    try {
      final snap = await FirebaseFirestore.instance.collection('branches').get();
      if (!mounted) return;
      final seen = <String>{};
      final firestoreBranches = <Map<String, dynamic>>[];
      for (final d in snap.docs) {
        final data = d.data();
        final rawId = (data['id'] ?? d.id).toString().trim();
        final normId = rawId.toLowerCase();
        if (normId.isEmpty || normId == 'all' || normId == 'global' || seen.contains(normId)) continue;
        seen.add(normId);
        firestoreBranches.add({
          'id': normId,
          'name': (data['name'] as String?)?.trim() ?? normId,
        });
      }
      setState(() {
        _branches = firestoreBranches;
        if (isBranchScoped) {
          _activeBranchId = _getEffectiveUserBranch();
          _branches = _branches.where((b) => b['id'].toString().toLowerCase().trim() == _activeBranchId.toLowerCase().trim()).toList();
        }
        _isLoadingBranches = false;
      });
      _triggerDownloadForActiveBranch();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingBranches = false);
    }
  }

  Future<void> _triggerDownloadForActiveBranch({bool force = false}) async {
    final bId = _activeBranchId;
    if (bId.isEmpty) return;

    if (!force) {
      // 24/7 HQ Quota Protection: Serve 100% from local Hive.
      // Cloud downloads only execute when user explicitly clicks Refresh (force = true).
      final hasLocal = FinanceLocalStorage.getEmployees(bId).isNotEmpty;
      if (hasLocal) return;
    }

    setState(() => _isDownloadingData = true);
    try {
      SyncService().start(bId);
      if (force) {
        await SyncService().broadcastUniversalForceUpload(branchId: bId);
        await FinanceLocalStorage.deduplicateEmployeeRecords();
      }
      await SyncService().triggerFinanceRefresh(force: force);
      await FinanceLoansStorage.migrateLegacyAdvancesToLoans(performedBy: 'System');
      if (force && mounted) showCustomSnackBar(context, 'Universal sync broadcasted & data refreshed successfully.');
    } catch (e) {
      debugPrint('[FinancePage] Error: $e');
      if (force && mounted) showCustomSnackBar(context, 'Failed to refresh: $e', error: true);
    } finally {
      if (mounted) setState(() => _isDownloadingData = false);
    }
  }

  void _openEmployeeForm(BuildContext ctx, String? employeeId) {
    openEmployeeFormSheet(
      ctx,
      activeBranchId: _activeBranchId,
      branches: _branches,
      employeeId: employeeId,
      onSaved: () {
        if (mounted) {
          _loadBranches();
        }
      },
    );
  }

  // ── Build ──────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final userRole = LocalStorageService.getActiveUserRole();
    
    // Strict Finance Gating
    if (!PermissionService().isFinanceUser(userRole) && !widget.isAdmin) {
      final c = context.comfort;
      return Scaffold(
        backgroundColor: c.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(GIcons.lock, size: 56, color: c.danger),
              const SizedBox(height: Gsp.sp4),
              Text('Access Restricted', style: GText.h3(c.textPrimary)),
              const SizedBox(height: Gsp.sp2),
              Text('You do not have permissions to access the Finance & HR module.',
                  style: GText.body2(c.textSecondary), textAlign: TextAlign.center),
              const SizedBox(height: Gsp.sp5),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Go Back'),
              ),
            ],
          ),
        ),
      );
    }

    final canViewAudits = PermissionService().getAuditTrailScope(userRole) != 'none';

    // RoleThemeScope stays: the hosted tabs still read it.
    return RoleThemeScope(
      role: RoleTheme.globalUser,
      child: Builder(builder: (ctx) {
        final content = _buildContent(userRole, canViewAudits);
        return _buildShell(ctx, userRole, content);
      }),
    );
  }

  // ── Shell: ERP header (tabs · branch/department filters · actions) · tab body ──
  // Inside the executive shell OfficeErpPage drops its title row (one header
  // rule). The branch / department filters sit in that same header row
  // (user, 2026-12-03: no separate filter row). On the overview the row is
  // tabs · filters · sync pill · "More" · "Manage accounts", with no long
  // subtitle (user, 2026-12-05), so the overview starts with its figures.
  Widget _buildShell(BuildContext ctx, String userRole, Widget content) {
    final c = ctx.comfort;
    final showCashTabs = _selectedIndex == 0 || _selectedIndex == 6;
    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: _sectionTitles[_selectedIndex],
        subtitle: _sectionSubtitle(_selectedIndex),
        icon: _sectionIcons[_selectedIndex],
        breadcrumbs: const ['Finance'],
        flush: true,
        filters: _buildFilters(ctx, userRole, overview: showCashTabs),
        // Overview / Audit log: the secondary actions sit behind one labelled
        // "More" button (user, 2026-12-05: no bare ⋮, no hover-only icons).
        menuActions: showCashTabs ? const [] : [
          OfficeErpAction(
            label: 'Force Refresh Data',
            icon: _isDownloadingData ? GIcons.sync : GIcons.refresh,
            onPressed: () => _triggerDownloadForActiveBranch(force: true),
          ),
          OfficeErpAction(
            label: 'Export Reports',
            icon: GIcons.download,
            onPressed: () => _openExportDialog(ctx),
          ),
          OfficeErpAction(
            label: 'Manage Holidays',
            icon: GIcons.calendar,
            onPressed: () => _openHolidaysManager(ctx),
          ),
        ],
        actions: [
          _buildSyncChip(ctx),
          if (showCashTabs)
            GmwfMenuButton<int>(
              onSelected: (v) => switch (v) {
                0 => _triggerDownloadForActiveBranch(force: true),
                1 => _openExportDialog(ctx),
                _ => _openHolidaysManager(ctx),
              },
              items: [
                GmwfMenuItem(0, _isDownloadingData ? 'Refreshing…' : 'Refresh data',
                    icon: _isDownloadingData ? GIcons.sync : GIcons.refresh, enabled: !_isDownloadingData),
                const GmwfMenuItem(1, 'Export reports', icon: GIcons.download),
                const GmwfMenuItem(2, 'Manage holidays', icon: GIcons.calendar),
              ],
            ),
          // Phones: the Accounts card's "Add account" opens the same sheet.
          if (_selectedIndex == 0 && MediaQuery.sizeOf(ctx).width >= 700)
            OutlinedButton.icon(
              // Same call the overview's own button made.
              onPressed: () => BankAccountsSheet.show(context, onSaved: () => setState(() {})),
              icon: const Icon(GIcons.bank, size: 16),
              label: const Text('Manage accounts'),
            ),
        ],
        tabs: showCashTabs
            ? OfficeErpTabs(
                labels: const ['Overview', 'Audit log'],
                icons: const [GIcons.bank, GIcons.audit],
                selected: _selectedIndex == 6 ? 1 : 0,
                onChanged: (i) => setState(() => _selectedIndex = i == 1 ? 6 : 0),
              )
            : null,
        // This page already shows the title, so ERP pages hosted below
        // drop their own title row.
        child: OfficeErpOuterHeader(child: content),
      ),
    );
  }

  /// Header subtitle per section. Employees has its own subtitle beside its
  /// tabs, and the audit trail needs none.
  static String? _sectionSubtitle(int index) => switch (index) {
        0 || 1 || 2 || 6 => null,
        _ => 'Manage and track employees across all branches and departments.',
      };

  static const _sectionTitles = [
    'Finance overview', 'Employee Management', 'Employee Management', 'Payroll',
    'Loans & Advances', 'Expenses', 'Audit Trail & Security Logs', 'Reports & Reconcile'
  ];
  static const _sectionIcons = [
    GIcons.bank, GIcons.employee, GIcons.employee, GIcons.salary,
    GIcons.money, GIcons.expense, GIcons.audit, GIcons.report
  ];

  // Branch / department filters for every hosted tab (same values and rules
  // as before); shown in the page header row.
  static const double _filterWidth = 180;

  /// [overview]: Overview / Audit log. The department filter changes nothing
  /// there, so it is left out; on phones the filter is narrower and Reset is
  /// left out too (pick "All Branches" instead), so the header stays one row.
  List<Widget> _buildFilters(BuildContext ctx, String userRole, {bool overview = false}) {
    final c = ctx.comfort;
    final phone = MediaQuery.sizeOf(ctx).width < 700;
    final filterWidth = overview && phone ? 160.0 : _filterWidth;
    final cleanRole = userRole.toLowerCase().trim();
    final bool isBranchScoped = cleanRole == 'branch manager' || cleanRole == 'supervisor' || !BranchLock.canPickOtherBranches();
    final effectiveUserBranch = _getEffectiveUserBranch();
    final branchName = FinanceLocalStorage.getBranchName(effectiveUserBranch);

    final deptOptions = _getUniqueDepartmentOptions();
    final safeDeptValue = deptOptions.containsKey(_selectedDeptFilter.toLowerCase())
        ? _selectedDeptFilter.toLowerCase()
        : 'all';

    final filters = <Widget>[];
    if (isBranchScoped) {
      filters.add(SizedBox(
        width: filterWidth,
        height: 38,
        child: InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            labelText: 'Branch',
            contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
            suffixIcon: Icon(GIcons.lock, size: 14, color: c.textMuted),
          ),
          child: Text(
            branchName.isNotEmpty ? branchName : effectiveUserBranch,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GText.body2(c.textPrimary),
          ),
        ),
      ));
    } else if (_isLoadingBranches) {
      filters.add(const SizedBox(
        height: 38,
        child: Center(child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))),
      ));
    } else if (_branches.isNotEmpty) {
      final branchOptions = _getUniqueBranchOptions();
      final normActive = _activeBranchId.toLowerCase().trim();
      final safeBranchValue = branchOptions.containsKey(normActive) ? normActive : 'all';
      filters.add(OfficeErpFilter<String>(
        label: 'Branch',
        value: safeBranchValue,
        width: filterWidth,
        options: branchOptions,
        onChanged: (val) {
          setState(() {
            _activeBranchId = val.toLowerCase().trim();
          });
          _triggerDownloadForActiveBranch();
        },
      ));
    }
    if (!overview) {
      filters.add(OfficeErpFilter<String>(
        label: 'Department',
        value: safeDeptValue,
        width: _filterWidth,
        options: deptOptions,
        onChanged: (val) {
          setState(() {
            _selectedDeptFilter = val;
          });
        },
      ));
    }
    final canReset = overview
        ? !phone && !isBranchScoped && _activeBranchId != 'all'
        : (!isBranchScoped && _activeBranchId != 'all') || _selectedDeptFilter != 'all';
    if (canReset) {
      filters.add(TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: c.textSecondary, minimumSize: const Size(0, 34)),
        icon: const Icon(GIcons.close, size: 14),
        label: const Text('Reset'),
        onPressed: () {
          setState(() {
            _activeBranchId = isBranchScoped ? effectiveUserBranch : 'all';
            _selectedDeptFilter = 'all';
          });
          _triggerDownloadForActiveBranch();
        },
      ));
    }
    return filters;
  }

  /// value → label; same de-dup rules as the old dropdown items.
  Map<String, String> _getUniqueDepartmentOptions() {
    final dedupMap = <String, String>{'all': 'All Departments'};
    final defaults = ['Administration', 'Office', 'Dasterkhwaan', 'Dispensary', 'Madrassa', 'School'];
    for (final d in [...defaults, ...FinanceLocalStorage.getCustomDepartments()]) {
      final norm = FinanceLocalStorage.normalizeDepartment(d);
      final key = norm.trim().toLowerCase();
      if (key.isNotEmpty && key != 'all' && !dedupMap.containsKey(key)) {
        dedupMap[key] = norm;
      }
    }
    return dedupMap;
  }

  Map<String, String> _getUniqueBranchOptions({bool includeDetails = false}) {
    final dedupMap = <String, String>{'all': 'All Branches'};

    for (final b in _branches) {
      final rawId = (b['id'] ?? b['branchId'] ?? '').toString().trim();
      final normId = rawId.toLowerCase();
      if (normId.isEmpty || normId == 'all' || normId == 'global') continue;

      if (!dedupMap.containsKey(normId)) {
        final rawName = (b['name'] ?? b['branchName'] ?? rawId).toString().trim();
        final name = rawName.isNotEmpty ? rawName : normId;
        dedupMap[normId] = includeDetails ? '$name ($rawId)' : name;
      }
    }
    return dedupMap;
  }

  void _showSyncStatusDialog() {
    final isOnline = _syncBox.get('last_online_state') as bool? ?? true;
    final isSyncing = _isDownloadingData || SyncService().isUploading;

    final typeCounts = <String, int>{};
    for (final v in _syncBox.values) {
      if (v is Map && v['type'] != null) {
        final t = v['type'].toString();
        typeCounts[t] = (typeCounts[t] ?? 0) + 1;
      }
    }

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        final tone = isSyncing ? c.warning : (isOnline ? c.success : c.info);
        return AlertDialog(
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                isSyncing ? Icons.sync_rounded : (isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded),
                color: tone,
                size: 18,
              ),
            ),
            const SizedBox(width: 12),
            const Expanded(child: Text('Sync & Cloud Status')),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  children: [
                    Text('Connectivity: ', style: TextStyle(fontSize: 12, color: c.textSecondary)),
                    Text(
                      isOnline ? 'Online (Connected)' : 'Offline (Local Only)',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isOnline ? c.success : c.info,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  children: [
                    Text('Pipeline State: ', style: TextStyle(fontSize: 12, color: c.textSecondary)),
                    Text(
                      isSyncing ? 'Active (Uploading / Downloading)' : (_pendingSyncCount > 0 ? 'Queued (Awaiting Flush)' : 'Idle (All Synchronized)'),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: isSyncing ? c.warning : (_pendingSyncCount > 0 ? c.warning : c.success),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Pending Outbox Queue (${_syncBox.length} Total items):',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textPrimary),
                ),
                const SizedBox(height: 6),
                if (typeCounts.isEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: c.success.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.success.withValues(alpha: 0.35)),
                    ),
                    child: Row(children: [
                      Icon(Icons.check_circle_rounded, color: c.success, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('All local changes are fully synced to Cloud Firestore.',
                            style: TextStyle(fontSize: 12, color: c.textSecondary)),
                      ),
                    ]),
                  )
                else
                  Container(
                    constraints: const BoxConstraints(maxHeight: 160),
                    decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.border)),
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      children: typeCounts.entries.map((e) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(
                          children: [
                            Expanded(child: Text(e.key.replaceAll('save_', '').replaceAll('_', ' '), style: TextStyle(fontSize: 11.5, color: c.textPrimary))),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                              decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
                              child: Text('${e.value}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: c.warning)),
                            ),
                          ],
                        ),
                      )).toList(),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (_syncBox.isNotEmpty)
            TextButton(
              style: TextButton.styleFrom(foregroundColor: c.danger),
              onPressed: () async {
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (dc) => AlertDialog(
                    title: const Text('Clear Stuck Queue?'),
                    content: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Text(
                        'This will dismiss pending local outbox actions that may have failed repeated retries. Live employee records in Hive will remain intact.',
                        style: TextStyle(fontSize: 13.5, height: 1.5, color: dc.comfort.textSecondary),
                      ),
                    ),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(dc, false), child: const Text('Cancel')),
                      FilledButton(
                        onPressed: () => Navigator.pop(dc, true),
                        style: FilledButton.styleFrom(backgroundColor: dc.comfort.danger, foregroundColor: dc.comfort.onBrand),
                        child: const Text('Clear Queue'),
                      ),
                    ],
                  ),
                );
                if (confirm == true) {
                  await _syncBox.clear();
                  _updateSyncCount();
                  if (ctx.mounted) Navigator.pop(ctx);
                }
              },
              child: const Text('Clear Stuck Queue'),
            ),
          FilledButton.icon(
            icon: const Icon(Icons.sync_rounded, size: 16),
            label: const Text('Sync Now'),
            onPressed: () {
              Navigator.pop(ctx);
              _triggerDownloadForActiveBranch(force: true);
            },
          ),
        ],
      );
      },
    );
  }

  // Same five states and texts as before, as one small theme-coloured pill.
  Widget _buildSyncChip(BuildContext ctx) {
    final c = ctx.comfort;
    final isSyncing = _isDownloadingData || SyncService().isUploading;
    final Color tone;
    final Widget lead;
    final String label;
    if (_hasConflicts) {
      tone = c.danger;
      lead = Icon(GIcons.warning, color: tone, size: 12);
      label = 'Needs Review';
    } else if (isSyncing) {
      tone = c.warning;
      lead = SizedBox(width: 8, height: 8, child: CircularProgressIndicator(strokeWidth: 2, color: tone));
      label = 'Syncing...';
    } else if (_pendingSyncCount > 0) {
      tone = c.warning;
      lead = Icon(GIcons.upload, color: tone, size: 12);
      label = '$_pendingSyncCount Queued';
    } else {
      final isOnline = _syncBox.get('last_online_state') as bool? ?? true;
      tone = isOnline ? c.success : c.info;
      lead = Icon(isOnline ? GIcons.checkCircle : GIcons.cloudOff, color: tone, size: 12);
      label = isOnline ? 'Synced' : 'Offline';
    }
    return InkWell(
      onTap: _showSyncStatusDialog,
      borderRadius: Gr.chip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.12),
          borderRadius: Gr.chip,
          border: Border.all(color: tone.withValues(alpha: 0.35)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          lead,
          const SizedBox(width: 6),
          Text(label, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  // ── Content builder ────────────────────────────────────────────────────────
  Widget _buildContent(String userRole, bool canViewAudits) {
    switch (_selectedIndex) {
      case 0:
        return FinanceOverviewDashboard(
          branchId: _activeBranchId,
          userRole: userRole,
          onNavigateToTab: (idx) => setState(() => _selectedIndex = idx),
          onOpenBankAccounts: () => BankAccountsSheet.show(context, onSaved: () => setState(() {})),
        );
      case 1:
      case 2:
        return EmployeeManagementTab(
          branchId: _activeBranchId,
          userRole: userRole,
          date: _attendanceDate,
          onDateChanged: (d) => setState(() => _attendanceDate = d),
          onAddEmployee: () => _openEmployeeForm(context, null),
          onEditEmployee: (ctx, empId) => _openEmployeeForm(ctx, empId),
          departmentFilter: _selectedDeptFilter,
          branches: _branches,
        );
      case 3:
        return PayrollTab(
          branchId: _activeBranchId,
          monthKey: _payrollMonthKey,
          onMonthChanged: (m) => setState(() => _payrollMonthKey = m),
          userRole: userRole,
          departmentFilter: _selectedDeptFilter,
        );
      case 4:
        return LoansTab(
          branchId: _activeBranchId,
          userRole: userRole,
          departmentFilter: _selectedDeptFilter,
        );
      case 5:
        return ExpensesTab(
          branchId: _activeBranchId,
          userRole: userRole,
        );
      case 6:
        return canViewAudits
            ? AuditTrailTab(branchId: _activeBranchId, searchQuery: '', onSearchChanged: (_) {})
            : _buildLockedAudit();
      case 7:
        return ReportBuilderPage(
          branchId: _activeBranchId,
          userRole: userRole,
          branches: _branches,
        );
      default:
        return const SizedBox.shrink();
    }
  }


  Widget _buildLockedAudit() {
    final c = context.comfort;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(GIcons.lock, size: 48, color: c.textMuted),
        const SizedBox(height: Gsp.sp3),
        Text('Access Restricted', style: GText.body1Bold(c.textSecondary)),
        const SizedBox(height: Gsp.sp1),
        Text('You do not have permissions to view audit trails.',
            style: GText.caption(c.textMuted), textAlign: TextAlign.center),
      ]),
    );
  }

  // ── Dialogs ────────────────────────────────────────────────────────────────
  void _openExportDialog(BuildContext ctx) {
    showDialog(
      context: ctx,
      builder: (dCtx) => AlertDialog(
        title: Row(children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: dCtx.comfort.brand.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.download_outlined, color: dCtx.comfort.brand, size: 18),
          ),
          const SizedBox(width: 12),
          const Expanded(child: Text('Export Reports')),
        ]),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: _exportView(dCtx),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('Close'),
          )
        ],
      ),
    );
  }

  Widget _exportView(BuildContext dCtx) {
    String selType = 'branch_pdf', selMonth = _payrollMonthKey;
    String selDept = 'All Departments';
    String selCamp = 'All Camps';
    String selScope = 'all'; // 'all' or 'custom'
    final Set<String> selectedEmpIds = {};

    final isKarachi = _activeBranchId.toLowerCase().contains('karachi') || _activeBranchId.toLowerCase() == 'all';
    final depts = [
      'All Departments',
      ...FinanceLedgerStorage.sortDepartmentsCanonical(
        [
          'Dispensary',
          'School',
          'Madrassa',
          'Dasterkhwaan',
          'Administration',
          'Security & Maintenance',
          ...FinanceLocalStorage.getCustomDepartments(),
        ],
      ),
    ];

    return StatefulBuilder(builder: (ctx, setS) {
      final isPayroll = selType == 'branch_pdf' || selType == 'branch';

      // Load filtered staff list (Executives are automatically excluded by FinanceLocalStorage.getEmployees)
      final allStaff = isPayroll ? FinanceLocalStorage.getEmployees(_activeBranchId) : <Map<String, dynamic>>[];
      final filteredStaff = allStaff.where((emp) {
        if (selDept != 'All Departments') {
          final d1 = FinanceLocalStorage.normalizeDepartment(emp['department']?.toString());
          final d2 = FinanceLocalStorage.normalizeDepartment(selDept);
          if (d1.toLowerCase() != d2.toLowerCase()) return false;
        }
        if (selCamp != 'All Camps') {
          if (!FinanceLocalStorage.isEmployeeInCamp(emp, selCamp)) return false;
        }
        return true;
      }).toList();

      return SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 8),
          Text('Report Type:', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          DropdownButtonFormField<String>(
            isExpanded: true, value: selType,
            style: TextStyle(color: context.comfort.textPrimary, fontSize: 13),
            decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
            items: [
              const DropdownMenuItem(value: 'branch_pdf', child: Text('Bank Transfer Slip (PDF)')),
              const DropdownMenuItem(value: 'branch', child: Text('Salary Sheet (Excel)')),
              if (BranchLock.canPickOtherBranches())
                const DropdownMenuItem(value: 'consolidated', child: Text('All Branches Consolidated Excel')),
              const
              DropdownMenuItem(value: 'expenses_excel', child: Text('Daily Expenses Log Excel')),
            ],
            onChanged: (v) { if (v != null) setS(() => selType = v); },
          ),
          if (isPayroll) ...[
            const SizedBox(height: 12),
            Text('Department:', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              isExpanded: true, value: selDept,
              decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
              style: TextStyle(color: context.comfort.textPrimary, fontSize: 13),
              items: depts.map((d) => DropdownMenuItem(value: d, child: Text(d))).toList(),
              onChanged: (v) {
                if (v != null) {
                  setS(() {
                    selDept = v;
                    selectedEmpIds.clear();
                  });
                }
              },
            ),
            if (isKarachi) ...[
              const SizedBox(height: 12),
              Text('Camp / Location:', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                isExpanded: true, value: selCamp,
                decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
                style: TextStyle(color: context.comfort.textPrimary, fontSize: 13),
                items: const [
                  DropdownMenuItem(value: 'All Camps', child: Text('All Camps / Main Branch')),
                  DropdownMenuItem(value: 'Haji Camp', child: Text('Haji Camp Dispensary')),
                  DropdownMenuItem(value: 'Saddar Camp', child: Text('Saddar Camp Dispensary')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    setS(() {
                      selCamp = v;
                      selectedEmpIds.clear();
                    });
                  }
                },
              ),
            ],
            const SizedBox(height: 12),
            Text('Staff Members Scope:', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: ChoiceChip(
                    label: Center(child: Text('All Matching Staff (${filteredStaff.length})')),
                    selected: selScope == 'all',
                    selectedColor: context.comfort.brand.withValues(alpha: 0.15),
                    onSelected: (_) => setS(() => selScope = 'all'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ChoiceChip(
                    label: Center(child: Text('Specific People (${selectedEmpIds.length})')),
                    selected: selScope == 'custom',
                    selectedColor: context.comfort.brand.withValues(alpha: 0.15),
                    onSelected: (_) => setS(() => selScope = 'custom'),
                  ),
                ),
              ],
            ),
            if (selScope == 'custom') ...[
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('Select people to export:', style: TextStyle(fontSize: 11, color: context.comfort.textSecondary, fontWeight: FontWeight.w600)),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed: () {
                          setS(() {
                            selectedEmpIds.clear();
                            selectedEmpIds.addAll(filteredStaff.map((e) => e['localId'].toString()));
                          });
                        },
                        child: const Text('Select All', style: TextStyle(fontSize: 11)),
                      ),
                      TextButton(
                        onPressed: () => setS(() => selectedEmpIds.clear()),
                        child: Text('Clear', style: TextStyle(fontSize: 11, color: context.comfort.textMuted)),
                      ),
                    ],
                  ),
                ],
              ),
              Container(
                constraints: const BoxConstraints(maxHeight: 180),
                decoration: BoxDecoration(
                  color: context.comfort.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: context.comfort.border),
                ),
                child: filteredStaff.isEmpty
                    ? Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: Text('No employees found matching filter', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12))),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: filteredStaff.length,
                        itemBuilder: (c, idx) {
                          final emp = filteredStaff[idx];
                          final id = emp['localId'].toString();
                          final name = emp['name']?.toString() ?? 'Staff';
                          final role = emp['role']?.toString() ?? '';
                          final dept = emp['department']?.toString() ?? '';
                          final camp = FinanceLocalStorage.getEmployeeCampDisplay(emp);
                          final isChecked = selectedEmpIds.contains(id);

                          return CheckboxListTile(
                            dense: true,
                            value: isChecked,
                            activeColor: context.comfort.brand,
                            title: Text(name, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                            subtitle: Text(
                              '$role • $dept${camp.isNotEmpty ? ' [$camp]' : ''}',
                              style: TextStyle(fontSize: 10, color: context.comfort.textSecondary),
                            ),
                            onChanged: (chk) {
                              setS(() {
                                if (chk == true) {
                                  selectedEmpIds.add(id);
                                } else {
                                  selectedEmpIds.remove(id);
                                }
                              });
                            },
                          );
                        },
                      ),
              ),
            ],
          ],
          const SizedBox(height: 12),
          Text('Month:', style: TextStyle(color: context.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Row(children: [
            IconButton(
              icon: const Icon(GIcons.back, size: 16),
              onPressed: () {
                final p = DateFormat('yyyy-MM').parse(selMonth);
                setS(() => selMonth = DateFormat('yyyy-MM').format(DateTime(p.year, p.month - 1)));
              },
            ),
            Expanded(
              child: Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(border: Border.all(color: context.comfort.border), borderRadius: BorderRadius.circular(10)),
                child: Text(DateFormat('MMMM yyyy').format(DateFormat('yyyy-MM').parse(selMonth)),
                    style: TextStyle(color: context.comfort.textPrimary, fontWeight: FontWeight.bold, fontSize: 13)),
              ),
            ),
            IconButton(
              icon: const Icon(GIcons.forward, size: 16),
              onPressed: selMonth == DateFormat('yyyy-MM').format(DateTime.now()) ? null : () {
                final p = DateFormat('yyyy-MM').parse(selMonth);
                setS(() => selMonth = DateFormat('yyyy-MM').format(DateTime(p.year, p.month + 1)));
              },
            ),
          ]),
          const SizedBox(height: 20),
          SizedBox(
            width: double.infinity, height: 44,
            child: FilledButton.icon(
              icon: const Icon(Icons.download_outlined, size: 16),
              label: const Text('Export Now', style: TextStyle(fontWeight: FontWeight.bold)),
              onPressed: () async {
                Navigator.pop(dCtx);
                final dParam = selDept == 'All Departments' ? null : selDept;
                final cParam = selCamp == 'All Camps' ? null : selCamp;
                final pParam = selScope == 'custom' ? selectedEmpIds.toList() : null;

                if (selType == 'branch') {
                  await FinanceReportHelper.exportMonthlyExcel(
                    branchId: _activeBranchId,
                    monthKey: selMonth,
                    department: dParam,
                    camp: cParam,
                    employeeIds: pParam,
                    context: context,
                  );
                } else if (selType == 'branch_pdf') {
                  await FinanceReportHelper.exportMonthlyPdf(
                    branchId: _activeBranchId,
                    monthKey: selMonth,
                    department: dParam,
                    camp: cParam,
                    employeeIds: pParam,
                    context: context,
                  );
                } else if (selType == 'consolidated') {
                  await FinanceReportHelper.exportConsolidatedAllBranchesExcel(
                    branches: _branches,
                    monthKey: selMonth,
                    context: context,
                  );
                } else if (selType == 'expenses_excel') {
                  await FinanceReportHelper.exportExpensesExcel(
                    branchId: _activeBranchId,
                    monthKey: selMonth,
                    context: context,
                  );
                }
              },
            ),
          ),
        ]),
      );
    });
  }

  void _openHolidaysManager(BuildContext ctx) {
    final userRole = LocalStorageService.getActiveUserRole();
    HolidayManagerDialog.open(
      context: ctx,
      branchId: _activeBranchId,
      branches: _branches,
      userRole: userRole,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Standalone Finance Module Wrappers (Without Sidebar)
// ─────────────────────────────────────────────────────────────────────────────

class CashFlowPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  final int initialSubTab;
  const CashFlowPage({super.key, required this.branchId, this.isAdmin = false, this.initialSubTab = 0});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: initialSubTab == 1 ? 6 : 0);
  }
}

class EmployeesPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const EmployeesPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 1);
  }
}

class EmployeeAttendancePage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const EmployeeAttendancePage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 1);
  }
}

class EmployeeManagementPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const EmployeeManagementPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 1);
  }
}

class PayrollPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const PayrollPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 3);
  }
}

class LoansPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const LoansPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 4);
  }
}

class ExpensesPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const ExpensesPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 5);
  }
}

class FinanceReportsPage extends StatelessWidget {
  final String branchId;
  final bool isAdmin;
  const FinanceReportsPage({super.key, required this.branchId, this.isAdmin = false});

  @override
  Widget build(BuildContext context) {
    return FinancePage(branchId: branchId, isAdmin: isAdmin, initialTabIndex: 7);
  }
}
