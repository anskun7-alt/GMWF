// lib/pages/office/bulk_attendance_dialog.dart

import 'package:flutter/material.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import '../../theme/app_theme.dart';
import '../../services/finance_local_storage.dart';
import '../../services/sync_service.dart';
import '../../services/local_storage_service.dart';

class BulkAttendanceDialog {
  static void open({
    required BuildContext context,
    required String branchId,
    required RoleThemeData theme,
    VoidCallback? onSaved,
  }) {
    DateTime selectedMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
    final Map<String, TextEditingController> presentCtrls = {};
    final Map<String, TextEditingController> absentCtrls = {};
    final Map<String, TextEditingController> leaveCtrls = {};
    final Map<String, String> leaveTypes = {};
    final Map<String, FocusNode> presentFocus = {};
    final Map<String, FocusNode> absentFocus = {};
    final Map<String, FocusNode> leaveFocus = {};

    List<DateTime> eligibleDays(String department) {
      final monthStart = DateTime(selectedMonth.year, selectedMonth.month, 1);
      final monthEnd = DateTime(selectedMonth.year, selectedMonth.month + 1, 0);
      final today = DateTime.now();
      final todayLimit = DateTime(today.year, today.month, today.day);
      final days = <DateTime>[];
      var d = monthStart;
      while (!d.isAfter(monthEnd)) {
        final dateStr = DateFormat('yyyy-MM-dd').format(d);
        final isFuture = d.isAfter(todayLimit);
        final isSunday = d.weekday == DateTime.sunday;
        final isHol = FinanceLocalStorage.isHoliday(branchId: branchId, department: department, dateStr: dateStr);
        if (!isFuture && !isSunday && !isHol) days.add(d);
        d = d.add(const Duration(days: 1));
      }
      return days;
    }

    final employees = FinanceLocalStorage.getEmployees(branchId).where((e) => e['isActive'] == true).toList();
    for (final e in employees) {
      final id = e['localId']?.toString() ?? '';
      final dept = e['department']?.toString() ?? '';
      
      presentCtrls[id] = TextEditingController();
      absentCtrls[id] = TextEditingController();
      leaveCtrls[id] = TextEditingController();
      leaveTypes[id] = 'sick';
      presentFocus[id] = FocusNode();
      absentFocus[id] = FocusNode();
      leaveFocus[id] = FocusNode();

      presentCtrls[id]!.addListener(() {
        if (presentFocus[id]!.hasFocus) {
          final total = eligibleDays(dept).length;
          final presVal = int.tryParse(presentCtrls[id]!.text.trim()) ?? 0;
          final leaveVal = int.tryParse(leaveCtrls[id]!.text.trim()) ?? 0;
          if (presVal > total) {
            presentCtrls[id]!.text = '$total';
            absentCtrls[id]!.text = '0';
            leaveCtrls[id]!.text = '0';
          } else {
            final rem = total - presVal - leaveVal;
            absentCtrls[id]!.text = '${rem >= 0 ? rem : 0}';
            if (rem < 0) {
              leaveCtrls[id]!.text = '${total - presVal}';
            }
          }
        }
      });

      absentCtrls[id]!.addListener(() {
        if (absentFocus[id]!.hasFocus) {
          final total = eligibleDays(dept).length;
          final absVal = int.tryParse(absentCtrls[id]!.text.trim()) ?? 0;
          final leaveVal = int.tryParse(leaveCtrls[id]!.text.trim()) ?? 0;
          if (absVal > total) {
            absentCtrls[id]!.text = '$total';
            presentCtrls[id]!.text = '0';
            leaveCtrls[id]!.text = '0';
          } else {
            final rem = total - absVal - leaveVal;
            presentCtrls[id]!.text = '${rem >= 0 ? rem : 0}';
            if (rem < 0) {
              leaveCtrls[id]!.text = '${total - absVal}';
            }
          }
        }
      });

      leaveCtrls[id]!.addListener(() {
        if (leaveFocus[id]!.hasFocus) {
          final total = eligibleDays(dept).length;
          final leaveVal = int.tryParse(leaveCtrls[id]!.text.trim()) ?? 0;
          final absVal = int.tryParse(absentCtrls[id]!.text.trim()) ?? 0;
          if (leaveVal > total) {
            leaveCtrls[id]!.text = '$total';
            presentCtrls[id]!.text = '0';
            absentCtrls[id]!.text = '0';
          } else {
            final rem = total - leaveVal - absVal;
            presentCtrls[id]!.text = '${rem >= 0 ? rem : 0}';
            if (rem < 0) {
              absentCtrls[id]!.text = '${total - leaveVal}';
            }
          }
        }
      });
    }

    void resetControllersForMonth() {
      for (final e in employees) {
        final id = e['localId']?.toString() ?? '';
        final dept = e['department']?.toString() ?? '';
        final total = eligibleDays(dept).length;
        
        presentCtrls[id]?.text = '$total';
        absentCtrls[id]?.text = '0';
        leaveCtrls[id]?.text = '0';
      }
    }

    resetControllersForMonth();

    bool isSaving = false;
    String statusMessage = '';

    // Modern Light Theme Color System Overrides
    // Theme tokens (follow GMWF / Nexus / Twilight, light or dark).
    final cc = context.comfort;
    final cardBg = cc.surfaceSunken;
    final cardBorder = cc.border;
    final textPrimary = cc.textPrimary;
    final textSecondary = cc.textSecondary;
    final textTertiary = cc.textMuted;

    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          child: StatefulBuilder(
            builder: (diagCtx, setDiagState) {
              Future<void> saveAll() async {
                setDiagState(() {
                  isSaving = true;
                  statusMessage = 'Saving Attendance...';
                });
                try {
                  final curUser = LocalStorageService.getActiveUsername();
                  int employeesUpdated = 0;

                  for (final emp in employees) {
                    final empId = emp['localId']?.toString() ?? '';
                    final dept = emp['department']?.toString() ?? '';
                    final absentN = int.tryParse(absentCtrls[empId]!.text.trim()) ?? 0;
                    final leaveN = int.tryParse(leaveCtrls[empId]!.text.trim()) ?? 0;

                    final days = eligibleDays(dept);
                    if (absentN + leaveN > days.length) {
                      throw Exception(
                          '${emp['name']}: entered ${absentN + leaveN} days off but only ${days.length} eligible working days exist this month.');
                    }

                    final total = days.length;
                    final absentDates = days.sublist(total - absentN, total);
                    final leaveDates = days.sublist(total - absentN - leaveN, total - absentN);
                    final presentDates = days.sublist(0, total - absentN - leaveN);

                    for (final d in presentDates) {
                      await FinanceLocalStorage.saveAttendanceRecord(
                        branchId: branchId,
                        data: {
                          'employeeId': empId,
                          'date': DateFormat('yyyy-MM-dd').format(d),
                          'status': 'present',
                          'note': 'Bulk month-entry',
                        },
                        performedBy: curUser,
                      );
                    }
                    for (final d in leaveDates) {
                      await FinanceLocalStorage.saveAttendanceRecord(
                        branchId: branchId,
                        data: {
                          'employeeId': empId,
                          'date': DateFormat('yyyy-MM-dd').format(d),
                          'status': 'leave',
                          'leaveType': leaveTypes[empId],
                          'note': 'Bulk month-entry',
                        },
                        performedBy: curUser,
                      );
                    }
                    for (final d in absentDates) {
                      await FinanceLocalStorage.saveAttendanceRecord(
                        branchId: branchId,
                        data: {
                          'employeeId': empId,
                          'date': DateFormat('yyyy-MM-dd').format(d),
                          'status': 'absent',
                          'note': 'Bulk month-entry',
                        },
                        performedBy: curUser,
                      );
                    }

                    await FinanceLocalStorage.logAction(
                      branchId: branchId,
                      entityType: 'attendance',
                      entityId: empId,
                      action: 'update',
                      performedBy: curUser,
                      reason: 'Bulk month entry for ${DateFormat('MMMM yyyy').format(selectedMonth)}: '
                          '$absentN absent, $leaveN leave, ${presentDates.length} present.',
                    );
                    employeesUpdated++;
                  }

                  // Trigger upload instantly
                  SyncService().triggerUpload();

                  setDiagState(() {
                    isSaving = false;
                    statusMessage = '✓ Updated $employeesUpdated employee(s).';
                  });
                  onSaved?.call();
                } catch (e) {
                  setDiagState(() {
                    isSaving = false;
                    statusMessage = 'Failed: $e';
                  });
                }
              }

              Future<void> saveBulkPresent() async {
                setDiagState(() {
                  isSaving = true;
                  statusMessage = 'Saving Bulk Present...';
                });
                try {
                  final curUser = LocalStorageService.getActiveUsername();
                  int employeesUpdated = 0;

                  for (final emp in employees) {
                    final empId = emp['localId']?.toString() ?? '';
                    final dept = emp['department']?.toString() ?? '';
                    final days = eligibleDays(dept);

                    for (final d in days) {
                      await FinanceLocalStorage.saveAttendanceRecord(
                        branchId: branchId,
                        data: {
                          'employeeId': empId,
                          'date': DateFormat('yyyy-MM-dd').format(d),
                          'status': 'present',
                          'note': 'Bulk present-entry',
                        },
                        performedBy: curUser,
                      );
                    }

                    await FinanceLocalStorage.logAction(
                      branchId: branchId,
                      entityType: 'attendance',
                      entityId: empId,
                      action: 'update',
                      performedBy: curUser,
                      reason: 'Bulk present entry for ${DateFormat('MMMM yyyy').format(selectedMonth)}: all days marked present.',
                    );
                    employeesUpdated++;
                  }

                  // Reset controllers to 0
                  for (final e in employees) {
                    final id = e['localId']?.toString() ?? '';
                    final dept = e['department']?.toString() ?? '';
                    final total = eligibleDays(dept).length;
                    presentCtrls[id]?.text = '$total';
                    absentCtrls[id]?.text = '0';
                    leaveCtrls[id]?.text = '0';
                  }

                  // Trigger upload instantly
                  SyncService().triggerUpload();

                  setDiagState(() {
                    isSaving = false;
                    statusMessage = '✓ Bulk marked $employeesUpdated employee(s) present.';
                  });
                  onSaved?.call();
                } catch (e) {
                  setDiagState(() {
                    isSaving = false;
                    statusMessage = 'Failed: $e';
                  });
                }
              }

              Widget buildHeader() {
                return Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 32,
                          height: 32,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: cc.brand.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.fact_check_outlined, color: cc.brand, size: 18),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          'Bulk Month Attendance',
                          style: Theme.of(diagCtx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: textPrimary),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: cardBorder),
                          ),
                          child: Row(
                            children: [
                              IconButton(
                                icon: Icon(Icons.chevron_left, color: textPrimary, size: 20),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                onPressed: () => setDiagState(() {
                                  selectedMonth = DateTime(selectedMonth.year, selectedMonth.month - 1, 1);
                                  resetControllersForMonth();
                                }),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Text(
                                  DateFormat('MMMM yyyy').format(selectedMonth),
                                  style: TextStyle(color: textPrimary, fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ),
                              IconButton(
                                icon: Icon(Icons.chevron_right, color: textPrimary, size: 20),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                                onPressed: DateFormat('yyyy-MM').format(selectedMonth) == DateFormat('yyyy-MM').format(DateTime.now())
                                    ? null
                                    : () => setDiagState(() {
                                          selectedMonth = DateTime(selectedMonth.year, selectedMonth.month + 1, 1);
                                          resetControllersForMonth();
                                        }),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          ),
                          icon: const Icon(Icons.done_all_rounded, size: 14),
                          label: const Text('Bulk Present All', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                          onPressed: isSaving
                              ? null
                              : () async {
                                  final confirm = await showDialog<bool>(
                                    context: diagCtx,
                                    builder: (confirmCtx) => AlertDialog(
                                      title: const Text('Bulk Mark Present'),
                                      content: ConstrainedBox(
                                        constraints: const BoxConstraints(maxWidth: 420),
                                        child: Text(
                                          'Mark all eligible working days of ${DateFormat('MMMM yyyy').format(selectedMonth)} as Present for all active employees? This will overwrite existing records for this month.',
                                          style: TextStyle(color: textSecondary, fontSize: 13.5, height: 1.5),
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.pop(confirmCtx, false),
                                          child: const Text('Cancel'),
                                        ),
                                        FilledButton(
                                          onPressed: () => Navigator.pop(confirmCtx, true),
                                          child: const Text('Confirm'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirm == true) {
                                    await saveBulkPresent();
                                  }
                                },
                        ),
                      ],
                    ),
                  ],
                );
              }

              Widget buildInfoPanel() {
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: cc.info.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: cc.info.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: cc.info),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Enter absent or leave days for the month. All remaining eligible working days (excluding Sundays and holidays) will be automatically marked as Present. Entering data overwrites the month\'s attendance.',
                          style: TextStyle(color: textSecondary, fontSize: 11.5, height: 1.4),
                        ),
                      ),
                    ],
                  ),
                );
              }

              Widget buildStatusMessage() {
                final isSuccess = statusMessage.startsWith('✓');
                final tone = isSuccess ? cc.success : cc.danger;
                return Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tone.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(isSuccess ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded, size: 16, color: tone),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          statusMessage,
                          style: TextStyle(color: textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                );
              }

              Widget buildColumnHeaders() {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: Text('EMPLOYEE', style: TextStyle(color: textTertiary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1)),
                      ),
                      Expanded(
                        flex: 2,
                        child: Center(child: Text('PRESENT', style: TextStyle(color: textTertiary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1))),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Center(child: Text('ABSENT', style: TextStyle(color: textTertiary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1))),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Center(child: Text('LEAVE', style: TextStyle(color: textTertiary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1))),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: Text('LEAVE TYPE', style: TextStyle(color: textTertiary, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: 1)),
                      ),
                    ],
                  ),
                );
              }

              Widget buildEmployeeRow(Map<String, dynamic> emp) {
                final empId = emp['localId']?.toString() ?? '';
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: cardBorder),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 15,
                              backgroundColor: cc.brand.withValues(alpha: 0.12),
                              child: Text(
                                (emp['name']?.toString() ?? 'E').substring(0, 1).toUpperCase(),
                                style: TextStyle(color: cc.brand, fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                emp['name']?.toString() ?? '',
                                style: TextStyle(color: textPrimary, fontWeight: FontWeight.bold, fontSize: 13),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: TextField(
                            controller: presentCtrls[empId],
                            focusNode: presentFocus[empId],
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            textAlign: TextAlign.center,
                            style: TextStyle(color: textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: TextField(
                            controller: absentCtrls[empId],
                            focusNode: absentFocus[empId],
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            textAlign: TextAlign.center,
                            style: TextStyle(color: textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: TextField(
                            controller: leaveCtrls[empId],
                            focusNode: leaveFocus[empId],
                            keyboardType: TextInputType.number,
                            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                            textAlign: TextAlign.center,
                            style: TextStyle(color: textPrimary, fontSize: 13, fontWeight: FontWeight.bold),
                            decoration: const InputDecoration(
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: DropdownButtonFormField<String>(
                          value: leaveTypes[empId],
                          isExpanded: true,
                          style: TextStyle(color: textPrimary, fontSize: 12, fontWeight: FontWeight.w600),
                          decoration: const InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          ),
                          items: ['sick', 'casual', 'annual', 'unpaid']
                              .map((lt) => DropdownMenuItem(
                                    value: lt,
                                    child: Text(lt.toUpperCase(), style: TextStyle(color: textPrimary, fontSize: 11)),
                                  ))
                              .toList(),
                          onChanged: (val) => setDiagState(() => leaveTypes[empId] = val ?? 'sick'),
                        ),
                      ),
                    ],
                  ),
                );
              }

              Widget buildFooter() {
                return Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: isSaving ? null : () => Navigator.pop(ctx),
                      child: const Text('Close'),
                    ),
                    const SizedBox(width: 12),
                    FilledButton(
                      onPressed: isSaving ? null : saveAll,
                      child: Text(
                        isSaving ? 'Saving...' : 'Save All',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                );
              }

              return Container(
                constraints: const BoxConstraints(maxWidth: 680, maxHeight: 600),
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    buildHeader(),
                    const SizedBox(height: 16),
                    buildInfoPanel(),
                    const SizedBox(height: 16),
                    if (statusMessage.isNotEmpty) buildStatusMessage(),
                    buildColumnHeaders(),
                    const SizedBox(height: 6),
                    Expanded(
                      child: ListView.builder(
                        itemCount: employees.length,
                        itemBuilder: (c, i) => buildEmployeeRow(employees[i]),
                      ),
                    ),
                    const SizedBox(height: 20),
                    buildFooter(),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}
