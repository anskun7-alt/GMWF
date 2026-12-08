// lib/pages/office/employee_detail_page.dart
//
// Employee profile & history on the Office ERP kit (redesign 2026-12-02):
// OfficeErpPage (title + actions + tabs) · record header with a slim stat strip
// · tab bodies built from bordered fact rows, a stat strip, the month calendar
// and OfficeErpTable history lists. Colours come only from `context.comfort`.
// Behaviour, figures and texts are unchanged from the earlier hero/card layout.

import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:collection/collection.dart';
import 'package:gmwf/widgets/photo_viewer.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:flutter/services.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../theme/role_theme_provider.dart';
import '../../theme/app_theme.dart';
import '../../services/finance_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/salary_security.dart';
import '../../services/zkteco_network_service.dart';
import '../../services/staff_patient_link_service.dart';
import '../home/home_module_host.dart';
import 'finance_report_helper.dart';
import 'employee_form_sheet.dart';
import 'shared_widgets.dart';
import 'offboard_dialog.dart';
import 'duty/employee_duty_tab.dart';

class EmployeeDetailPage extends StatefulWidget {
  final String employeeId;
  final String userRole;
  final Function(BuildContext context, String employeeId)? openEmployeeForm;

  const EmployeeDetailPage({
    super.key,
    required this.employeeId,
    required this.userRole,
    this.openEmployeeForm,
  });

  @override
  State<EmployeeDetailPage> createState() => _EmployeeDetailPageState();
}

class _EmployeeDetailPageState extends State<EmployeeDetailPage> {
  int _tab = 0;
  String _selectedMonthKey = DateFormat('yyyy-MM').format(DateTime.now());

  static const _tabLabels = ['Profile Details', 'Attendance Logs', 'Leave Quotas', 'Audit History', 'Duties & Increment'];
  static const _tabIcons = [GIcons.employee, GIcons.attendance, Icons.verified_user_rounded, GIcons.history, GIcons.checklist];

  void _showOffboardDialog(Map<String, dynamic> emp) async {
    final result = await OffboardDialog.show(
      context,
      employeeData: emp,
      performedBy: widget.userRole,
    );
    if (result == true && mounted) {
      setState(() {});
      AppToast.showSnackBar(context,
        SnackBar(content: Text('${emp['name'] ?? 'Employee'} has been offboarded.')),
      );
    }
  }

  void _showTransferBranchDialog(Map<String, dynamic> emp) {
    final currentBranchId = emp['branchId']?.toString() ?? 'karachi';
    final allBranches = FinanceLocalStorage.getAllKnownBranches([]);
    final c = context.comfort;
    final empName = emp['name']?.toString() ?? 'Employee';
    String targetBranchId = allBranches.firstWhereOrNull((b) => b['id'] != currentBranchId)?['id']?.toString() ?? currentBranchId;
    final reasonController = TextEditingController();
    bool isTransferring = false;

    showDialog(
      context: context,
      builder: (dlgCtx) => StatefulBuilder(
        builder: (dc, setDlgState) {
          String fromName = allBranches.firstWhereOrNull((b) => b['id'] == currentBranchId)?['name']?.toString() ?? currentBranchId;
          if (currentBranchId == 'karachi-1' || currentBranchId == 'karachi1') fromName = 'Karachi';

          return _EdDialog(
            icon: Icons.swap_horiz_rounded,
            title: 'Transfer Employee Branch',
            subtitle: 'Relocate active employee across facility branches',
            maxWidth: 520,
            onClose: isTransferring ? null : () => Navigator.pop(dlgCtx),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Transfer $empName to a different branch facility.',
                  style: GText.body2(c.textSecondary),
                ),
                const SizedBox(height: Gsp.sp4),
                Container(
                  padding: const EdgeInsets.all(Gsp.sp3),
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('CURRENT BRANCH', style: GText.overline(c.textMuted)),
                            const SizedBox(height: 3),
                            Text(fromName, style: GText.body2Bold(c.textPrimary)),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
                        child: Icon(GIcons.forward, color: c.textMuted, size: 16),
                      ),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('DESTINATION BRANCH', style: GText.overline(c.textMuted)),
                            const SizedBox(height: 3),
                            GmwfSelect<String>(
                              label: 'Destination branch',
                              showLabel: false,
                              value: targetBranchId,
                              expand: true,
                              items: allBranches.map((b) {
                                final id = b['id']?.toString() ?? '';
                                String name = b['name']?.toString() ?? id;
                                if (id == 'karachi-1' || id == 'karachi1') name = 'Karachi';
                                return GmwfSelectItem<String>(id, '$name ($id)');
                              }).toList(),
                              onChanged: (val) => setDlgState(() => targetBranchId = val),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: Gsp.sp3),
                TextField(
                  controller: reasonController,
                  decoration: const InputDecoration(
                    labelText: 'Transfer Reason / Notes (Optional)',
                    hintText: 'e.g. Relocation, Staff Rebalancing',
                  ),
                ),
                const SizedBox(height: Gsp.sp3),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(GIcons.info, size: 14, color: c.textMuted),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Updates active records, biometric device routes, and cleans up cloud documents from old branch.',
                        style: GText.caption(c.textMuted),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isTransferring ? null : () => Navigator.pop(dlgCtx),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                icon: isTransferring
                    ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                    : const Icon(Icons.swap_horiz_rounded, size: 16),
                label: Text(isTransferring ? 'Transferring...' : 'Confirm Transfer'),
                onPressed: isTransferring || targetBranchId == currentBranchId
                    ? null
                    : () async {
                        setDlgState(() => isTransferring = true);
                        try {
                          await FinanceLocalStorage.transferEmployee(
                            employeeId: widget.employeeId,
                            fromBranchId: currentBranchId,
                            toBranchId: targetBranchId,
                            performedBy: widget.userRole,
                            reason: reasonController.text.trim().isNotEmpty ? reasonController.text.trim() : null,
                          );
                          if (!mounted) return;
                          setState(() {});
                          if (dlgCtx.mounted) Navigator.pop(dlgCtx);
                          AppToast.showSnackBar(context,
                            SnackBar(content: Text('✅ $empName transferred to $targetBranchId successfully!')),
                          );
                        } catch (e) {
                          if (!mounted) return;
                          setDlgState(() => isTransferring = false);
                          AppToast.showSnackBar(context,
                            SnackBar(content: Text('Transfer failed: $e'), backgroundColor: c.danger),
                          );
                        }
                      },
              ),
            ],
          );
        },
      ),
    );
  }

  void _openQuickEditPinDialog(Map<String, dynamic> emp) {
    final empId = widget.employeeId;
    final empName = emp['name']?.toString() ?? 'Employee';
    final dept = emp['department']?.toString() ?? 'Office';
    final currentPin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
    final ctrl = TextEditingController(text: currentPin);
    bool overwriteConfirmed = false;
    final c = context.comfort;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final enteredPin = ctrl.text.trim();
          final takenCred = enteredPin.isNotEmpty ? ZkTecoNetworkService.getCredentialByPin(enteredPin) : null;
          final isCollision = takenCred != null && takenCred.entityId != empId;
          final suggestedPins = ZkTecoNetworkService.getSuggestedPinsForDepartment(dept, count: 4, excludeEntityId: empId);
          final tone = overwriteConfirmed ? c.success : c.warning;

          return _EdDialog(
            icon: GIcons.fingerprint,
            title: 'Biometric PIN Assignment',
            subtitle: '$empName • $dept',
            maxWidth: 520,
            onClose: () => Navigator.pop(ctx),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Assign or update the ZKTeco biometric device punch PIN for $empName. Follows department sequence patterns.',
                  style: GText.body2(c.textSecondary),
                ),
                const SizedBox(height: Gsp.sp3),

                // Suggested PINs for this department
                if (suggestedPins.isNotEmpty) ...[
                  Text('SUGGESTED FOR ${dept.toUpperCase()}:', style: GText.overline(c.textMuted)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: Gsp.sp2,
                    runSpacing: 6,
                    children: suggestedPins.take(4).map((sug) {
                      final isSel = sug == ctrl.text.trim();
                      return InkWell(
                        onTap: () {
                          ctrl.text = sug;
                          overwriteConfirmed = false;
                          setDialogState(() {});
                        },
                        borderRadius: Gr.chip,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: isSel ? c.brand : c.surfaceSunken,
                            borderRadius: Gr.chip,
                            border: Border.all(color: isSel ? c.brand : c.border),
                          ),
                          child: Text(
                            'PIN $sug',
                            style: GText.label(isSel ? c.onBrand : c.textPrimary),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: Gsp.sp3),
                ],

                TextField(
                  controller: ctrl,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  style: GText.body1Bold(c.textPrimary),
                  onChanged: (_) {
                    overwriteConfirmed = false;
                    setDialogState(() {});
                  },
                  decoration: InputDecoration(
                    labelText: 'Device Punch PIN',
                    hintText: 'e.g. ${suggestedPins.isNotEmpty ? suggestedPins.first : '2001'}',
                    prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                  ),
                ),

                // PIN collision notice
                if (isCollision) ...[
                  const SizedBox(height: Gsp.sp3),
                  Container(
                    padding: const EdgeInsets.all(Gsp.sp3),
                    decoration: BoxDecoration(
                      color: tone.withValues(alpha: 0.10),
                      borderRadius: OfficeErp.radius,
                      border: Border.all(color: tone.withValues(alpha: 0.35)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(overwriteConfirmed ? GIcons.checkCircle : GIcons.warning, color: tone, size: 18),
                            const SizedBox(width: Gsp.sp2),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    overwriteConfirmed
                                        ? 'PIN Overwrite Confirmed'
                                        : '⚠️ PIN $enteredPin is already taken!',
                                    style: GText.body2Bold(tone),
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
                          const SizedBox(height: Gsp.sp2),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: Gsp.sp2,
                            runSpacing: Gsp.sp1,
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
                                style: FilledButton.styleFrom(backgroundColor: c.warning, foregroundColor: c.onBrand),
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
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton.icon(
                icon: const Icon(GIcons.check, size: 16),
                label: const Text('Save PIN'),
                onPressed: () async {
                  final newPin = ctrl.text.trim();
                  if (newPin.isEmpty) return;

                  if (isCollision && !overwriteConfirmed) {
                    final proceed = await showDialog<bool>(
                      context: context,
                      builder: (cc) => _EdDialog(
                        icon: GIcons.warning,
                        tone: c.warning,
                        title: 'Confirm PIN Overwrite',
                        maxWidth: 440,
                        body: Text(
                          'PIN $newPin is currently assigned to ${takenCred.entityName}. Do you really want to overwrite and assign it to $empName?',
                          style: GText.body2(c.textSecondary),
                        ),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(cc, false), child: const Text('No, cancel')),
                          FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: c.warning, foregroundColor: c.onBrand),
                            onPressed: () => Navigator.pop(cc, true),
                            child: const Text('Yes, Overwrite'),
                          ),
                        ],
                      ),
                    );
                    if (proceed != true) return;
                  }

                  if (ctx.mounted) Navigator.pop(ctx);

                  await ZkTecoNetworkService.assignPinToEntity(
                    entityId: empId,
                    entityName: empName,
                    entityType: 'employee',
                    branchId: emp['branchId']?.toString() ?? 'all',
                    customPin: newPin,
                  );

                  final updated = FinanceLocalStorage.getEmployee(empId);
                  if (updated != null) {
                    updated['biometricPin'] = newPin;
                    updated['pin'] = newPin;
                    await FinanceLocalStorage.saveEmployee(
                      branchId: updated['branchId']?.toString() ?? 'all',
                      data: updated,
                      performedBy: LocalStorageService.getActiveUsername(),
                    );
                  }

                  if (!mounted) return;
                  AppToast.showSnackBar(context,
                    SnackBar(content: Text('✅ PIN $newPin assigned to $empName!'), backgroundColor: c.brand),
                  );
                  setState(() {});
                },
              ),
            ],
          );
        },
      ),
    );
  }

  /// "2026-09-03T17:44:19.743379" / "2026-09-03" → "03 Sep 2026".
  static String _niceDate(String? raw, {String empty = ''}) {
    if (raw == null || raw.trim().isEmpty) return empty;
    final d = DateTime.tryParse(raw.trim());
    return d == null ? raw : DateFormat('dd-MM-yyyy').format(d.toLocal());
  }

  String _calculateTenure(String? joiningDateStr) {
    if (joiningDateStr == null || joiningDateStr.isEmpty) return '';
    try {
      final joined = DateTime.parse(joiningDateStr);
      final now = DateTime.now();
      final difference = now.difference(joined);
      final days = difference.inDays;
      if (days < 0) return 'Future Joining';
      if (days < 30) return '$days days';
      final months = (days / 30.4375).floor();
      if (months < 12) return '$months mos';
      final years = (months / 12).floor();
      final remMonths = months % 12;
      if (remMonths == 0) return '$years yrs';
      return '$years yrs $remMonths mos';
    } catch (_) {
      return '';
    }
  }

  String _getDepartmentRangeDisplay(String? department) {
    final d = (department ?? '').toLowerCase();
    if (d.contains('madrassa') || d.contains('islamic') || d.contains('quran') || d.contains('hifz')) {
      return 'Madrassa Pattern: 3001 - 3999';
    } else if (d.contains('school') || d.contains('education') || d.contains('teacher')) {
      return 'School Pattern: 5001 - 5999';
    } else if (d.contains('dispensary') || d.contains('health') || d.contains('medical') || d.contains('clinic')) {
      return 'Dispensary Pattern: 2001 - 2999';
    } else if (d.contains('kitchen') || d.contains('dasterkhwaan') || d.contains('food')) {
      return 'Kitchen Pattern: 1001 - 1999';
    }
    return 'Office / General Pattern: 101 - 999';
  }

  double _pad(BuildContext context) => MediaQuery.sizeOf(context).width < 700 ? Gsp.sp4 : OfficeErp.pagePad;

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final c = context.comfort;

    return ValueListenableBuilder(
      valueListenable: DebouncedBoxListenable.shared(FinanceLocalStorage.employeesBox),
      builder: (bc, Box box, _) {
        final emp = FinanceLocalStorage.getEmployee(widget.employeeId);

        if (emp == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && Navigator.canPop(context)) {
              Navigator.pop(context);
            }
          });
          return Scaffold(
            backgroundColor: c.background,
            body: const SafeArea(
              bottom: false,
              child: OfficeErpPage(title: 'Employee Details', child: SizedBox.shrink()),
            ),
          );
        }

        final name = emp['name']?.toString() ?? '';
        final role = emp['role']?.toString() ?? emp['designation']?.toString() ?? 'Employee';
        final dept = emp['department']?.toString() ?? 'Office';
        final isActive = emp['isActive'] as bool? ?? true;
        final status = emp['status'] as String? ?? (isActive ? 'Active' : 'Offboarded');

        final curRole = widget.userRole.toLowerCase().trim();
        final empRole = role.toLowerCase().trim();
        final isExecOrAdmin = empRole == 'ceo' ||
            empRole == 'hq manager' ||
            empRole == 'hq_manager' ||
            empRole == 'admin' ||
            empRole == 'chairman';
        final isSuperAdmin = curRole == 'chairman' ||
            curRole == 'admin' ||
            curRole == 'hq manager' ||
            curRole == 'hq_manager' ||
            curRole == 'finance' ||
            curRole == 'hr';
        final canEditEmp = isSuperAdmin || (!isExecOrAdmin);

        final branchName = FinanceLocalStorage.getBranchName(emp['branchId']?.toString() ?? '');
        final standalone = !HomeModuleHost.isModuleRoot(context) && Navigator.of(context).canPop();

        final Widget tabBody = switch (_tab) {
          0 => _buildProfileTab(emp, t),
          1 => _buildAttendanceTab(emp, t),
          2 => _buildLeavesTab(emp, t),
          3 => _buildHistoryTab(emp, t),
          _ => EmployeeDutyTab(employee: emp, userRole: widget.userRole),
        };

        return Scaffold(
          backgroundColor: c.background,
          body: SafeArea(
            bottom: false,
            child: OfficeErpPage(
              title: name,
              subtitle: '$role • $dept ${branchName.isNotEmpty ? '($branchName)' : ''}',
              icon: GIcons.employee,
              breadcrumbs: const ['Office', 'Employees'],
              flush: true,
              actions: _buildPageActions(
                emp: emp,
                name: name,
                role: role,
                isActive: isActive,
                canEditEmp: canEditEmp,
                standalone: standalone,
              ),
              tabs: OfficeErpTabs(
                labels: _tabLabels,
                icons: _tabIcons,
                selected: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Record header (who this is) stays above every tab.
                  _buildRecordHeader(emp, t, isActive, status),
                  Expanded(child: tabBody),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Page actions (were the pills of the old gradient app bar).
  List<Widget> _buildPageActions({
    required Map<String, dynamic> emp,
    required String name,
    required String role,
    required bool isActive,
    required bool canEditEmp,
    required bool standalone,
  }) {
    final c = context.comfort;
    return [
      if (standalone)
        OutlinedButton.icon(
          onPressed: () => Navigator.pop(context),
          icon: const Icon(GIcons.back, size: 16),
          label: const Text('Back'),
        ),
      OutlinedButton.icon(
        icon: const Icon(Icons.medical_services_rounded, size: 16),
        label: const Text('Medical'),
        onPressed: () => StaffPatientLinkService.openStaffMedicalHistory(
          context,
          name: name,
          cnic: emp['cnic']?.toString(),
          branchId: emp['branchId']?.toString(),
          role: role,
        ),
      ),
      if (isActive && canEditEmp) ...[
        OutlinedButton.icon(
          icon: const Icon(Icons.swap_horiz_rounded, size: 16),
          label: const Text('Transfer'),
          onPressed: () => _showTransferBranchDialog(emp),
        ),
        FilledButton.icon(
          icon: const Icon(GIcons.edit, size: 16),
          label: const Text('Edit Profile'),
          onPressed: () {
            if (widget.openEmployeeForm != null) {
              widget.openEmployeeForm!(context, widget.employeeId);
            } else {
              openEmployeeFormSheet(
                context,
                activeBranchId: emp['branchId']?.toString() ?? 'all',
                branches: const [],
                employeeId: widget.employeeId,
                onSaved: () => setState(() {}),
              );
            }
          },
        ),
      ],
      PopupMenuButton<String>(
        tooltip: 'More actions & exports',
        icon: const Icon(GIcons.more),
        onSelected: (val) {
          if (val == 'pdf_profile') {
            FinanceReportHelper.exportIndividualPdf(widget.employeeId);
          } else if (val == 'pdf_payments') {
            FinanceReportHelper.exportPaymentReportPdf(widget.employeeId);
          } else if (val == 'offboard') {
            _showOffboardDialog(emp);
          }
        },
        itemBuilder: (ctx) => [
          PopupMenuItem(
            value: 'pdf_profile',
            child: Row(
              children: [
                Icon(Icons.picture_as_pdf_rounded, size: 18, color: c.textSecondary),
                const SizedBox(width: 10),
                Text('Export Profile PDF', style: GText.body2(c.textPrimary)),
              ],
            ),
          ),
          PopupMenuItem(
            value: 'pdf_payments',
            child: Row(
              children: [
                Icon(GIcons.receiptLong, size: 18, color: c.textSecondary),
                const SizedBox(width: 10),
                Text('Export Payment History PDF', style: GText.body2(c.textPrimary)),
              ],
            ),
          ),
          if (isActive && canEditEmp) ...[
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'offboard',
              child: Row(
                children: [
                  Icon(Icons.person_off_rounded, size: 18, color: c.danger),
                  const SizedBox(width: 10),
                  Text('Offboard Employee', style: GText.body2(c.danger)),
                ],
              ),
            ),
          ],
        ],
      ),
    ];
  }

  // ── Record header ───────────────────────────────────────────────────────────
  Widget _buildRecordHeader(Map<String, dynamic> emp, RoleThemeData t, bool isActive, String status) {
    final c = context.comfort;
    final pad = _pad(context);
    final name = emp['name']?.toString() ?? '';
    final role = emp['role']?.toString() ?? emp['designation']?.toString() ?? 'Employee';
    final dept = emp['department']?.toString() ?? 'Office';
    final branchName = FinanceLocalStorage.getBranchName(emp['branchId']?.toString() ?? '');
    final salary = (emp['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final pin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
    final joiningDate = emp['joiningDate']?.toString() ?? '';
    final tenure = _calculateTenure(joiningDate);
    final statusTone = isActive ? c.success : c.danger;

    Widget meta(IconData icon, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: c.textMuted),
          const SizedBox(width: 4),
          Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary))),
        ]);

    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp3, pad, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
            padding: const EdgeInsets.all(Gsp.sp3),
            child: Row(
              children: [
                Stack(
                  children: [
                    GestureDetector(
                      // Tap the photo to see it full size.
                      onTap: (emp['profilePictureUrl']?.toString().trim() ?? '').isEmpty
                          ? null
                          : () => GmwfPhotoViewer.show(context,
                              source: emp['profilePictureUrl'].toString().trim(), title: name),
                      child: buildInitialsAvatar(
                        context: context,
                        name: name,
                        theme: t,
                        radius: 22,
                        imageUrl: emp['profilePictureUrl']?.toString(),
                        imagePath: emp['profilePicturePath']?.toString(),
                        gender: emp['gender']?.toString(),
                      ),
                    ),
                    PositionedDirectional(
                      bottom: 0,
                      end: 0,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: statusTone,
                          shape: BoxShape.circle,
                          border: Border.all(color: c.surface, width: 2),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: Gsp.sp3),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: Gsp.sp2,
                        runSpacing: Gsp.sp1,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(name, style: GText.body1Bold(c.textPrimary)),
                          OfficeErpChip(status.toUpperCase(), color: statusTone),
                        ],
                      ),
                      const SizedBox(height: Gsp.sp1),
                      Wrap(
                        spacing: Gsp.sp3,
                        runSpacing: Gsp.sp1,
                        children: [
                          meta(Icons.badge_rounded, role),
                          meta(Icons.domain_rounded, dept),
                          if (branchName.isNotEmpty) meta(GIcons.location, branchName),
                          meta(Icons.tag_rounded, 'ID: ${widget.employeeId}'),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: Gsp.sp2),
          OfficeErpStatStrip([
            OfficeErpStat(
              label: 'SALARY',
              value: 'PKR ${NumberFormat('#,##0').format(salary.toInt())}',
              icon: GIcons.salary,
            ),
            OfficeErpStat(
              label: 'DEVICE PIN',
              value: pin.isNotEmpty ? 'PIN $pin' : 'Unassigned',
              caption: 'Edit',
              icon: GIcons.fingerprint,
              color: pin.isNotEmpty ? c.brand : c.warning,
              onTap: () => _openQuickEditPinDialog(emp),
            ),
            if (joiningDate.isNotEmpty)
              OfficeErpStat(
                label: 'JOINED',
                value: _niceDate(joiningDate),
                caption: tenure.isNotEmpty ? 'Tenure: $tenure' : null,
                icon: GIcons.calendar,
              ),
          ]),
        ],
      ),
    );
  }

  // ── Tab 1: Profile & Job Details ───────────────────────────────────────────
  Widget _buildProfileTab(Map<String, dynamic> emp, RoleThemeData t) {
    final salary = (emp['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final bankName = emp['bankName']?.toString() ?? 'Meezan Bank Limited';
    final iban = emp['bankAccount']?.toString() ?? 'N/A';
    final pin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
    final dept = emp['department']?.toString() ?? 'Office';
    final branchName = FinanceLocalStorage.getBranchName(emp['branchId']?.toString() ?? '');
    final pad = _pad(context);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, pad),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isWide = constraints.maxWidth >= 760;
          const gap = SizedBox(width: Gsp.sp4, height: Gsp.sp4);

          if (isWide) {
            return Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _buildEmploymentCard(emp, t, branchName)),
                    gap,
                    Expanded(child: _buildCompensationCard(emp, t, salary, bankName, iban)),
                  ],
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _buildPersonalCard(emp, t)),
                    gap,
                    Expanded(child: _buildBiometricCard(emp, t, pin, dept)),
                  ],
                ),
                _buildSecurityCard(emp),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildEmploymentCard(emp, t, branchName),
              _buildCompensationCard(emp, t, salary, bankName, iban),
              _buildSecurityCard(emp),
              _buildPersonalCard(emp, t),
              _buildBiometricCard(emp, t, pin, dept),
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmploymentCard(Map<String, dynamic> emp, RoleThemeData t, String branchName) {
    final c = context.comfort;
    return _buildSection(
      title: 'EMPLOYMENT & POSITION',
      rows: [
        _buildFact(
          icon: GIcons.calendar,
          label: 'Joining Date',
          value: _niceDate(emp['joiningDate']?.toString(), empty: 'Not specified'),
        ),
        if (emp['exitDate'] != null && emp['exitDate'].toString().isNotEmpty)
          _buildFact(
            icon: Icons.event_busy_rounded,
            label: 'Exit Date',
            value: emp['exitDate'].toString(),
            tone: c.danger,
          ),
        _buildFact(
          icon: Icons.domain_rounded,
          label: 'Department',
          value: emp['department']?.toString() ?? 'General Office',
        ),
        _buildFact(
          icon: Icons.badge_rounded,
          label: 'Designation / Role',
          value: emp['role']?.toString() ?? emp['designation']?.toString() ?? 'Staff Member',
        ),
        _buildFact(
          icon: GIcons.location,
          label: 'Assigned Branch',
          value: branchName.isNotEmpty ? branchName : 'Headquarters',
        ),
        _buildFact(
          icon: Icons.school_rounded,
          label: 'Education / Qualification',
          value: emp['qualification']?.toString() ?? emp['education']?.toString() ?? 'Not specified',
        ),
        _buildFact(
          icon: Icons.calendar_view_week_rounded,
          label: 'Weekly Rest Schedule',
          value: FinanceLocalStorage.getEmployeeWeeklyOffDisplay(emp),
        ),
        _buildFact(
          icon: Icons.weekend_rounded,
          label: 'Sunday Working Status',
          value: (emp['isSundayOff'] == false) ? 'Working Day (Scheduled)' : 'Weekly Off (Excused)',
          tone: (emp['isSundayOff'] == false) ? c.warning : c.success,
        ),
      ],
    );
  }

  Widget _buildCompensationCard(Map<String, dynamic> emp, RoleThemeData t, double salary, String bankName, String iban) {
    final c = context.comfort;
    return _buildSection(
      title: 'COMPENSATION & BANKING',
      rows: [
        _buildFact(
          icon: GIcons.salary,
          label: 'Base Monthly Salary',
          value: 'PKR ${NumberFormat('#,##0').format(salary.toInt())}',
          bold: true,
        ),
        _buildFact(
          icon: GIcons.bank,
          label: 'Disbursement Bank',
          value: bankName,
        ),
        _buildFact(
          icon: Icons.credit_card_rounded,
          label: 'Account / IBAN',
          value: iban,
          trailing: iban.isNotEmpty && iban != 'N/A' ? _copyButton('Copy IBAN', iban, 'IBAN copied to clipboard') : null,
        ),
        _buildFact(
          icon: GIcons.receiptLong,
          label: 'Disbursement Method',
          value: bankName.toLowerCase().contains('cash') ? 'Direct Cash Payment' : 'Bank Transfer',
        ),
        _buildFact(
          icon: GIcons.shield,
          label: 'Payroll Ledger Status',
          value: (emp['isActive'] ?? true) ? 'Active In Payroll Registry' : 'Excluded From Run',
          tone: (emp['isActive'] ?? true) ? c.success : c.danger,
        ),
      ],
    );
  }

  // ── Salary security (one salary kept, collected in chunks) ─────────────────
  Widget _buildSecurityCard(Map<String, dynamic> emp) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    final branchId = emp['branchId']?.toString() ?? '';
    final s = SalarySecurity.summarize(
      emp,
      FinanceLocalStorage.getLedgerEntries(branchId, employeeId: widget.employeeId).cast<Map>(),
    );
    final targetFixed = ((emp['securityTarget'] as num?) ?? 0) > 0;
    String state;
    Color tone;
    if (s.settled) {
      state = s.refunded > 0 && s.kept > 0
          ? 'Settled: paid back PKR ${fmt.format(s.refunded)}, kept PKR ${fmt.format(s.kept)}'
          : (s.refunded > 0 ? 'Paid back PKR ${fmt.format(s.refunded)}' : 'Kept PKR ${fmt.format(s.kept)} (left without notice)');
      tone = c.textMuted;
    } else if (s.complete) {
      state = 'Complete: one salary held';
      tone = c.success;
    } else {
      state = 'Collecting: PKR ${fmt.format((s.target - s.held).clamp(0, double.infinity))} still to collect';
      tone = c.warning;
    }
    return _buildSection(
      title: 'SALARY SECURITY',
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        TextButton(onPressed: () => _editSecurityMonthly(emp), child: const Text('Monthly amount')),
        if (s.held > 0)
          TextButton(onPressed: () => _settleSecurity(emp, s), child: const Text('Settle on leaving')),
      ]),
      rows: [
        _buildFact(
          icon: GIcons.shield,
          label: 'Held now',
          value: 'PKR ${fmt.format(s.held)} of ${fmt.format(s.target)}${targetFixed ? '' : ' (target fixed at first collection)'}',
          bold: true,
        ),
        _buildFact(icon: GIcons.salary, label: 'Taken each month', value: s.monthly > 0 ? 'PKR ${fmt.format(s.monthly)} (can be changed at payout)' : 'Nothing by default'),
        _buildFact(icon: Icons.info_outline_rounded, label: 'Status', value: state, tone: tone),
        for (final e in s.events.take(6))
          _buildFact(
            icon: e['type'] == 'payout' ? Icons.south_west_rounded : Icons.north_east_rounded,
            label: _niceDate((e['date'] ?? e['createdAt'])?.toString(), empty: '—'),
            value: e['type'] == 'payout'
                ? 'Collected PKR ${fmt.format(SalarySecurity.collectedIn(e))} from salary ${e['monthKey'] ?? ''}'
                : (e['type'] == 'security_refund'
                    ? 'Paid back PKR ${fmt.format((e['amount'] as num?) ?? 0)}${e['note'] != null ? ' · ${e['note']}' : ''}'
                    : 'Kept PKR ${fmt.format((e['amount'] as num?) ?? 0)}${e['note'] != null ? ' · ${e['note']}' : ''}'),
          ),
      ],
    );
  }

  Future<void> _editSecurityMonthly(Map<String, dynamic> emp) async {
    final ctrl = TextEditingController(text: SalarySecurity.monthlyOf(emp).toStringAsFixed(0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => GmwfDialog(
        icon: GIcons.money,
        title: 'Security taken each month',
        maxWidth: 420,
        body: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(labelText: 'Amount (PKR, 0 = none)', helperText: 'Filled in at each payout; you can change it that month.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          GmwfPrimaryButton(label: 'Save', onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok != true) return;
    await FinanceLocalStorage.setEmployeeFields(widget.employeeId, {'securityMonthly': double.tryParse(ctrl.text) ?? 0.0});
    if (mounted) setState(() {});
  }

  Future<void> _settleSecurity(Map<String, dynamic> emp, SecuritySummary s) async {
    final fmt = NumberFormat('#,##0');
    DateTime lastDay = DateTime.tryParse(emp['exitDate']?.toString() ?? '') ?? DateTime.now();
    DateTime? noticeDate;
    final reasonCtrl = TextEditingController();
    bool refund = false;
    final amountCtrl = TextEditingController(text: '0');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final suggest = SalarySecurity.suggestRefund(noticeDate: noticeDate, lastDay: lastDay);
        Future<DateTime?> pick(DateTime init) => showGmwfDatePicker(
              context: ctx, initialDate: init, firstDate: DateTime(2020), lastDate: DateTime(2100));
        return GmwfDialog(
          icon: GIcons.money,
          title: 'Settle security',
          subtitle: 'PKR ${fmt.format(s.held)} held',
          maxWidth: 460,
          body: SizedBox(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Last working day'),
                subtitle: Text(DateFormat('dd-MM-yyyy').format(lastDay)),
                trailing: const Icon(Icons.edit_calendar_rounded),
                onTap: () async { final d = await pick(lastDay); if (d != null) setD(() => lastDay = d); },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Notice given on'),
                subtitle: Text(noticeDate == null ? 'No notice (left without telling)' : DateFormat('dd-MM-yyyy').format(noticeDate!)),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (noticeDate != null) IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setD(() => noticeDate = null)),
                  const Icon(Icons.edit_calendar_rounded),
                ]),
                onTap: () async { final d = await pick(noticeDate ?? lastDay); if (d != null) setD(() => noticeDate = d); },
              ),
              const SizedBox(height: 6),
              Text(
                suggest
                    ? 'Suggested: pay back (notice was ${SalarySecurity.noticeDaysForRefund}+ days before the last day).'
                    : 'Suggested: keep (no notice, or less than ${SalarySecurity.noticeDaysForRefund} days).',
                style: GText.body2(suggest ? ctx.comfort.success : ctx.comfort.warning).copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Pay back')),
                  ButtonSegment(value: false, label: Text('Keep')),
                ],
                selected: {refund},
                onSelectionChanged: (v) => setD(() {
                  refund = v.first;
                  amountCtrl.text = refund ? s.held.toStringAsFixed(0) : '0';
                }),
              ),
              if (refund) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(labelText: 'Amount paid back (rest is kept)'),
                ),
              ],
              const SizedBox(height: 10),
              TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'Reason (required)')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            GmwfPrimaryButton(
              label: 'Confirm',
              onPressed: () {
                if (reasonCtrl.text.trim().isEmpty) return;
                Navigator.pop(ctx, true);
              },
            ),
          ],
        );
      }),
    );
    if (ok != true) return;

    final paid = refund ? (double.tryParse(amountCtrl.text) ?? 0.0).clamp(0.0, s.held) : 0.0;
    final kept = s.held - paid;
    final by = LocalStorageService.getActiveUsername();
    final branchId = emp['branchId']?.toString() ?? '';
    final common = {
      'employeeId': widget.employeeId,
      'employeeName': emp['name'],
      'date': DateTime.now().toIso8601String(),
      'lastWorkingDay': DateFormat('yyyy-MM-dd').format(lastDay),
      'noticeDate': noticeDate == null ? null : DateFormat('yyyy-MM-dd').format(noticeDate!),
      'note': reasonCtrl.text.trim(),
    };
    if (paid > 0) {
      await FinanceLocalStorage.saveLedgerEntry(branchId: branchId, data: {...common, 'type': 'security_refund', 'amount': paid}, performedBy: by);
    }
    if (kept > 0.5) {
      await FinanceLocalStorage.saveLedgerEntry(branchId: branchId, data: {...common, 'type': 'security_forfeit', 'amount': kept}, performedBy: by);
    }
    if (mounted) {
      setState(() {});
      AppToast.showSnackBar(context, SnackBar(content: Text('Security settled: paid back PKR ${fmt.format(paid)}, kept PKR ${fmt.format(kept)}.')));
    }
  }

  Widget _buildPersonalCard(Map<String, dynamic> emp, RoleThemeData t) {
    final cnic = emp['cnic']?.toString() ?? 'N/A';
    final phone = emp['phone']?.toString() ?? 'N/A';

    return _buildSection(
      title: 'PERSONAL & CONTACT DETAILS',
      rows: [
        _buildFact(
          icon: Icons.badge_rounded,
          label: 'CNIC / Identification',
          value: cnic,
          trailing: cnic.isNotEmpty && cnic != 'N/A' ? _copyButton('Copy CNIC', cnic, 'CNIC copied to clipboard') : null,
        ),
        _buildFact(
          icon: GIcons.phone,
          label: 'Contact Phone',
          value: phone,
          trailing: phone.isNotEmpty && phone != 'N/A' ? _copyButton('Copy Phone', phone, 'Phone number copied to clipboard') : null,
        ),
        _buildFact(
          icon: Icons.cake_rounded,
          label: 'Date of Birth',
          value: emp['dob']?.toString() ?? 'Not specified',
        ),
        _buildFact(
          icon: Icons.people_outline_rounded,
          label: 'Gender',
          value: emp['gender']?.toString() ?? 'Not specified',
        ),
        _buildFact(
          icon: Icons.family_restroom_rounded,
          label: 'Relationship Type & Name',
          value: '${emp['relationshipType'] ?? 'Father'}: ${emp['fatherName'] ?? emp['guardianName'] ?? 'N/A'}',
        ),
        _buildFact(
          icon: GIcons.home,
          label: 'Residential Address',
          value: emp['address']?.toString() ?? 'Not specified',
        ),
      ],
    );
  }

  Widget _buildBiometricCard(Map<String, dynamic> emp, RoleThemeData t, String pin, String dept) {
    final c = context.comfort;
    final deptRange = _getDepartmentRangeDisplay(dept);

    return _buildSection(
      title: 'BIOMETRIC & DEVICE ACCESS',
      trailing: TextButton.icon(
        icon: const Icon(GIcons.edit, size: 14),
        label: const Text('Edit PIN'),
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => _openQuickEditPinDialog(emp),
      ),
      rows: [
        _buildFact(
          icon: GIcons.fingerprint,
          label: 'Assigned Device PIN',
          value: pin.isNotEmpty ? 'PIN $pin' : 'No PIN Assigned',
          tone: pin.isNotEmpty ? null : c.danger,
          bold: true,
          trailing: pin.isNotEmpty ? OfficeErpChip('Active', color: c.success) : null,
        ),
        _buildFact(
          icon: Icons.auto_awesome_rounded,
          label: 'Department PIN Pattern',
          value: deptRange,
        ),
        _buildFact(
          icon: Icons.router_rounded,
          label: 'Biometric Sync Status',
          value: pin.isNotEmpty ? 'Registered In Device Roster' : 'Needs PIN Enrollment',
          tone: pin.isNotEmpty ? c.success : c.warning,
        ),
        _buildFact(
          icon: GIcons.time,
          label: 'Attendance Capture Method',
          value: 'Dual Shift Punch (In / Out)',
        ),
      ],
    );
  }

  Widget _copyButton(String tooltip, String value, String message) {
    final c = context.comfort;
    return IconButton(
      icon: Icon(GIcons.copy, size: 14, color: c.textMuted),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      onPressed: () {
        Clipboard.setData(ClipboardData(text: value));
        AppToast.showSnackBar(context, SnackBar(content: Text(message)));
      },
    );
  }

  /// A titled group of bordered label / value rows (OfficeErpFacts look, with
  /// a status tone and a trailing control per row).
  Widget _buildSection({required String title, required List<Widget> rows, Widget? trailing}) {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: Gsp.sp3, bottom: Gsp.sp2),
          child: SizedBox(
            height: 28,
            child: Row(children: [
              Expanded(child: Text(title, style: GText.overline(c.textMuted))),
              ?trailing,
            ]),
          ),
        ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
          child: Column(children: [
            for (final (i, r) in rows.indexed)
              Container(
                decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
                child: r,
              ),
          ]),
        ),
      ],
    );
  }

  Widget _buildFact({
    required IconData icon,
    required String label,
    required String value,
    Color? tone,
    Widget? trailing,
    bool bold = false,
  }) {
    final c = context.comfort;
    final valueColor = tone ?? c.textPrimary;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp2, Gsp.sp2),
        child: Row(
          children: [
            Icon(icon, size: 15, color: c.textMuted),
            const SizedBox(width: Gsp.sp2),
            SizedBox(width: 150, child: Text(label, style: GText.caption(c.textMuted))),
            const SizedBox(width: Gsp.sp2),
            Expanded(
              child: Text(
                value,
                style: (bold || tone != null ? GText.body2Bold(valueColor) : GText.body2(valueColor))
                    .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }

  // ── Tab 2: Attendance ──────────────────────────────────────────────────────
  Widget _buildAttendanceTab(Map<String, dynamic> emp, RoleThemeData t) {
    final c = context.comfort;
    final pad = _pad(context);
    final summary = FinanceLocalStorage.getPayrollAttendanceSummary(widget.employeeId, _selectedMonthKey);
    final daysInMonth = (summary['totalDays'] as num?)?.toInt() ?? 30;
    final present = (summary['presentDays'] as num?)?.toDouble() ?? 0.0;
    final lateDays = (summary['lateDays'] as num?)?.toDouble() ?? 0.0;
    final absent = (summary['absentDays'] as num?)?.toDouble() ?? 0.0;
    final paidLeaves = (summary['paidLeaves'] as num?)?.toDouble() ?? 0.0;
    final unpaidLeaves = (summary['unpaidLeaves'] as num?)?.toDouble() ?? 0.0;

    final months = <String, String>{
      for (final index in List.generate(12, (i) => i))
        DateFormat('yyyy-MM').format(DateTime(DateTime.now().year, DateTime.now().month - index, 1)):
            DateFormat('MMMM yyyy').format(DateTime(DateTime.now().year, DateTime.now().month - index, 1)),
    };

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Title + month picker + export
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Gsp.sp3,
            runSpacing: Gsp.sp2,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('Attendance Summary', style: GText.body1Bold(c.textPrimary)),
                  Text('Monthly audit breakdown and daily punch calendar', style: GText.caption(c.textMuted)),
                ],
              ),
              Wrap(
                spacing: Gsp.sp2,
                runSpacing: Gsp.sp2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OfficeErpFilter<String>(
                    label: 'Month',
                    value: _selectedMonthKey,
                    options: months,
                    width: 180,
                    onChanged: (val) => setState(() => _selectedMonthKey = val),
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.picture_as_pdf_rounded, size: 16),
                    label: const Text('Export Calendar PDF'),
                    onPressed: () async {
                      await FinanceReportHelper.exportAttendanceCalendarPdf(
                        employeeId: widget.employeeId,
                        monthKey: _selectedMonthKey,
                        context: context,
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: Gsp.sp3),

          // Month figures
          OfficeErpStatStrip([
            OfficeErpStat(label: 'TOTAL DAYS', value: '$daysInMonth', icon: GIcons.calendar, color: c.textSecondary),
            OfficeErpStat(label: 'PRESENT', value: present.toStringAsFixed(1).replaceAll('.0', ''), icon: GIcons.checkCircle, color: c.success),
            OfficeErpStat(label: 'LATE DAYS', value: lateDays.toStringAsFixed(1).replaceAll('.0', ''), icon: GIcons.time, color: c.warning),
            OfficeErpStat(label: 'ABSENT DAYS', value: absent.toStringAsFixed(1).replaceAll('.0', ''), icon: GIcons.cancel, color: c.danger),
            OfficeErpStat(label: 'PAID LEAVES', value: paidLeaves.toStringAsFixed(1).replaceAll('.0', ''), icon: GIcons.event, color: c.info),
            OfficeErpStat(label: 'UNPAID LEAVES', value: unpaidLeaves.toStringAsFixed(1).replaceAll('.0', ''), icon: GIcons.event, color: c.textMuted),
          ]),
          const SizedBox(height: Gsp.sp3),

          // Monthly Attendance Calendar
          _buildDetailCalendar(summary, daysInMonth, t),
        ],
      ),
    );
  }

  /// Tone per day status (theme tokens only).
  Color? _statusTone(String status) {
    final c = context.comfort;
    switch (status) {
      case 'present':
        return c.success;
      case 'late':
        return c.warning;
      case 'leave':
        return c.info;
      case 'holiday':
        return c.accent;
      case 'off':
        return c.textMuted;
      case 'absent':
        return c.danger;
    }
    return null;
  }

  Widget _buildDetailCalendar(Map<String, dynamic> summary, int daysInMonth, RoleThemeData t) {
    final c = context.comfort;
    final dailyStatus = (summary['dailyStatus'] as Map<dynamic, dynamic>?)?.map(
          (k, v) => MapEntry(k is int ? k : int.tryParse(k.toString()) ?? 0, v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{}),
        ) ??
        <int, Map<String, dynamic>>{};

    final parts = _selectedMonthKey.split('-');
    final yr = int.tryParse(parts[0]) ?? DateTime.now().year;
    final mo = int.tryParse(parts[1]) ?? DateTime.now().month;
    final firstWeekday = DateTime(yr, mo, 1).weekday; // 1 = Mon, 7 = Sun
    final totalOffset = firstWeekday - 1;
    final totalCells = totalOffset + daysInMonth;
    final roundedTotal = ((totalCells + 6) ~/ 7) * 7;
    final weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    return OfficeErpCard(
      title: 'Monthly Attendance Calendar',
      expand: false,
      padding: const EdgeInsets.all(Gsp.sp3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: weekdays.map((w) {
              final isSun = w == 'Sun';
              return Expanded(
                child: Container(
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: isSun ? c.surfaceSunken : null,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(w, style: GText.overline(isSun ? c.textMuted : c.textSecondary)),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 6),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: roundedTotal,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 7,
              childAspectRatio: 1.1,
              crossAxisSpacing: 6,
              mainAxisSpacing: 6,
            ),
            itemBuilder: (context, idx) {
              if (idx < totalOffset || idx >= totalCells) {
                return Container(
                  decoration: BoxDecoration(
                    color: c.surfaceSunken.withValues(alpha: 0.5),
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

              final tone = _statusTone(status);
              final Color cellBg = tone == null ? c.surface : tone.withValues(alpha: 0.10);
              final Color borderColor = tone == null ? c.border : tone.withValues(alpha: 0.35);
              final Color textColor = tone ?? c.textSecondary;
              String badge = '—';

              if (status == 'present') {
                badge = '✓ Present';
              } else if (status == 'late') {
                badge = '⏱ Late';
              } else if (status == 'leave') {
                badge = '🏖 Leave';
              } else if (status == 'holiday') {
                badge = '🎉 Holiday';
              } else if (status == 'off') {
                badge = 'Off Day';
              } else if (status == 'absent') {
                badge = '✕ Absent';
              }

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

              return Tooltip(
                message: '${DateFormat('EEE, dd-MM-yyyy').format(DateTime(yr, mo, day))}\nStatus: ${badge.replaceAll('✓ ', '').replaceAll('⏱ ', '').replaceAll('🏖 ', '').replaceAll('🎉 ', '').replaceAll('✕ ', '')}${punchStr.isNotEmpty ? '\nPunches: $punchStr' : ''}${note != null && note.isNotEmpty ? '\nNote: $note' : ''}',
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: cellBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: borderColor, width: 0.8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('$day', style: GText.caption(status == 'off' ? c.textMuted : c.textPrimary).copyWith(fontSize: 11, fontWeight: FontWeight.bold)),
                          Flexible(
                            child: Text(badge,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GText.caption(textColor).copyWith(fontSize: 8.5, fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
                      const Spacer(),
                      if (punchStr.isNotEmpty)
                        Text(
                          punchStr,
                          style: GText.caption(c.textPrimary).copyWith(fontSize: 8, fontWeight: FontWeight.w600),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        )
                      else if (note != null && note.isNotEmpty)
                        Text(
                          note,
                          style: GText.caption(c.textMuted).copyWith(fontSize: 7.5, fontStyle: FontStyle.italic),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: Gsp.sp3),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: Gsp.sp3,
            runSpacing: Gsp.sp1,
            children: [
              _buildLegend(_statusTone('present')!, 'Present'),
              _buildLegend(_statusTone('late')!, 'Late'),
              _buildLegend(_statusTone('leave')!, 'Leave'),
              _buildLegend(_statusTone('holiday')!, 'Holiday'),
              _buildLegend(_statusTone('off')!, 'Off Day'),
              _buildLegend(_statusTone('absent')!, 'Absent'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLegend(Color color, String label) {
    final c = context.comfort;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(label, style: GText.caption(c.textSecondary)),
      ],
    );
  }

  // ── Tab 3: Leaves & Quotas ─────────────────────────────────────────────────
  Widget _buildLeavesTab(Map<String, dynamic> emp, RoleThemeData t) {
    final usage = FinanceLocalStorage.getLeaveUsage(widget.employeeId, DateTime.now().year);
    final pad = _pad(context);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, pad),
      child: OfficeErpCard(
        title: 'Annual Leave Quotas (${DateTime.now().year})',
        subtitle: 'Entitlements, usage ledger, and accumulated balances',
        expand: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildLeaveRow('Casual Leaves', usage['casual'] ?? 0.0, 10.0, first: true),
            _buildLeaveRow('Sick Leaves', usage['sick'] ?? 0.0, 8.0),
            _buildLeaveRow('Annual / Earned Leaves', usage['annual'] ?? 0.0, 14.0),
            _buildLeaveRow('Unpaid / Special Leaves', usage['unpaid'] ?? 0.0, 0.0),
          ],
        ),
      ),
    );
  }

  // ── Tab 4: History & Audit Ledger ──────────────────────────────────────────
  Widget _buildHistoryTab(Map<String, dynamic> emp, RoleThemeData t) {
    final c = context.comfort;
    final pad = _pad(context);
    final history = FinanceLocalStorage.getSalaryHistory(widget.employeeId);
    final transfers = FinanceLocalStorage.getTransfersForEmployee(widget.employeeId);

    final salaryRows = history.indexed.toList();
    final transferRows = transfers.indexed.toList();

    // A bounded height for each table (header + rows + paging footer, at most
    // 10 rows before the table scrolls itself).
    double tableHeight(int rows) => OfficeErp.headerHeight + 40 + (rows.clamp(1, 10)) * OfficeErp.rowHeight + 2;

    Widget emptyRow(String text) => Padding(
          padding: const EdgeInsets.all(Gsp.sp4),
          child: Row(
            children: [
              Icon(GIcons.info, size: 16, color: c.textMuted),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(text, style: GText.body2(c.textMuted))),
            ],
          ),
        );

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Salary History
          OfficeErpCard(
            title: 'Salary Revision & Adjustment History',
            expand: false,
            child: history.isEmpty
                ? emptyRow('No historical salary adjustments logged for this employee.')
                : SizedBox(
                    height: tableHeight(salaryRows.length),
                    child: OfficeErpTable<(int, Map<String, dynamic>)>(
                      rows: salaryRows,
                      rowKey: (r) => '${r.$1}',
                      columns: [
                        OfficeErpColumn(
                          label: 'Reason',
                          flex: 4,
                          cell: (r) => OfficeErpCell.primary(context, r.$2['reason']?.toString() ?? 'Adjustment'),
                        ),
                        OfficeErpColumn(
                          label: 'Effective Date',
                          flex: 2,
                          sortValue: (r) => r.$2['effectiveDate']?.toString() ?? 'N/A',
                          cell: (r) => OfficeErpCell.text(context, _niceDate(r.$2['effectiveDate']?.toString(), empty: 'N/A')),
                        ),
                        OfficeErpColumn(
                          label: 'Old → New',
                          flex: 3,
                          numeric: true,
                          sortValue: (r) => (r.$2['amount'] as num?)?.toDouble() ?? 0.0,
                          cell: (r) {
                            final f = NumberFormat('#,##0');
                            final amt = (r.$2['amount'] as num?)?.toDouble() ?? 0.0;
                            final old = (r.$2['oldAmount'] as num?)?.toDouble();
                            return OfficeErpCell.mono(context, old == null || r.$2['changeType'] == 'initial'
                                ? 'PKR ${f.format(amt)}'
                                : '${f.format(old)} → ${f.format(amt)}');
                          },
                        ),
                        OfficeErpColumn(
                          label: 'Change',
                          flex: 2,
                          cell: (r) {
                            final c = context.comfort;
                            final type = (r.$2['changeType'] ?? '').toString();
                            final diff = (r.$2['changeAmount'] as num?)?.toDouble();
                            if (type == 'initial') return OfficeErpChip('Starting salary', color: c.info);
                            if (diff == null || type.isEmpty) return OfficeErpCell.text(context, '—');
                            final up = diff > 0;
                            return OfficeErpChip('${up ? '+' : '−'}${NumberFormat('#,##0').format(diff.abs())}', color: up ? c.success : c.danger);
                          },
                        ),
                        OfficeErpColumn(
                          label: 'By',
                          flex: 2,
                          hideBelow: 900,
                          cell: (r) => OfficeErpCell.text(context, (r.$2['performedBy'] ?? r.$2['approvedBy'] ?? '').toString()),
                        ),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: Gsp.sp4),

          // Branch Transfer History
          OfficeErpCard(
            title: 'Branch Relocation & Transfer Timeline',
            expand: false,
            child: transfers.isEmpty
                ? emptyRow('No branch transfers recorded.')
                : SizedBox(
                    height: tableHeight(transferRows.length),
                    child: OfficeErpTable<(int, Map<String, dynamic>)>(
                      rows: transferRows,
                      rowKey: (r) => '${r.$1}',
                      columns: [
                        OfficeErpColumn(
                          label: 'Transfer',
                          flex: 4,
                          cell: (r) {
                            final from = FinanceLocalStorage.getBranchName(r.$2['fromBranchId']?.toString() ?? '');
                            final to = FinanceLocalStorage.getBranchName(r.$2['toBranchId']?.toString() ?? '');
                            return OfficeErpCell.primary(context, '$from ➔ $to');
                          },
                        ),
                        OfficeErpColumn(
                          label: 'Transfer Date',
                          flex: 2,
                          sortValue: (r) => r.$2['transferDate']?.toString() ?? 'N/A',
                          cell: (r) => OfficeErpCell.text(context, r.$2['transferDate']?.toString() ?? 'N/A'),
                        ),
                        OfficeErpColumn(
                          label: 'Reason',
                          flex: 3,
                          hideBelow: 520,
                          cell: (r) => OfficeErpCell.text(context, r.$2['reason']?.toString() ?? '', muted: true),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  // ── Helper Widgets ────────────────────────────────────────────────────────
  Widget _buildLeaveRow(String label, double used, double total, {bool first = false}) {
    final c = context.comfort;
    final progress = total > 0 ? (used / total).clamp(0.0, 1.0) : 0.0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, style: GText.body2Bold(c.textPrimary))),
              Text(
                '${used.toStringAsFixed(1)} / ${total > 0 ? total.toStringAsFixed(0) : '∞'} Days',
                style: GText.label(c.textSecondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
            ],
          ),
          if (total > 0) ...[
            const SizedBox(height: Gsp.sp2),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: progress, backgroundColor: c.surfaceSunken, color: c.brand, minHeight: 6),
            ),
          ],
        ],
      ),
    );
  }
}

/// Dialog shell of `offboard_dialog.dart`: icon + title header with a hairline,
/// scrolling body, footer actions aligned to the end.
class _EdDialog extends StatelessWidget {
  const _EdDialog({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.subtitle,
    this.tone,
    this.onClose,
    this.maxWidth = 520,
  });

  final IconData icon;
  final Color? tone;
  final String title;
  final String? subtitle;
  final VoidCallback? onClose;
  final Widget body;
  final List<Widget> actions;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tint = tone ?? c.brand;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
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
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: tint, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: GText.caption(c.textSecondary)),
                        ],
                      ],
                    ),
                  ),
                  if (onClose != null)
                    IconButton(
                      onPressed: onClose,
                      icon: Icon(GIcons.close, color: c.textSecondary),
                    ),
                ],
              ),
            ),
            // Body
            Flexible(
              child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: body),
            ),
            // Footer
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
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
}
