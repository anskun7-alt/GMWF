import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:intl/intl.dart';
import '../../services/finance_local_storage.dart';

class OffboardDialog extends StatefulWidget {
  final Map<String, dynamic> employeeData;
  final String performedBy;
  final VoidCallback? onOffboarded;

  const OffboardDialog({
    super.key,
    required this.employeeData,
    required this.performedBy,
    this.onOffboarded,
  });

  static Future<bool?> show(
    BuildContext context, {
    required Map<String, dynamic> employeeData,
    required String performedBy,
    VoidCallback? onOffboarded,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => OffboardDialog(
        employeeData: employeeData,
        performedBy: performedBy,
        onOffboarded: onOffboarded,
      ),
    );
  }

  @override
  State<OffboardDialog> createState() => _OffboardDialogState();
}

class _OffboardDialogState extends State<OffboardDialog> {
  late String _selectedReason;
  late TextEditingController _detailedReasonCtrl;
  late DateTime _effectiveDate;
  late TimeOfDay _effectiveTime;
  String _shiftMilestone = 'Immediate';
  bool _isClearanceConfirmed = true;
  bool _isProcessing = false;
  late Map<String, dynamic> _lastRecordedData;

  final List<String> _reasonOptions = [
    'Resigned',
    'Terminated',
    'Contract Ended',
    'Retired',
    'Suspended',
    'Disciplinary Action',
    'Relocated',
    'Medical Reasons',
    'Other',
  ];

  final List<String> _milestoneOptions = [
    'Immediate',
    'End of Morning Shift',
    'End of Evening Shift',
    'End of Day / Month-End',
  ];

  @override
  void initState() {
    super.initState();
    _selectedReason = 'Resigned';
    _detailedReasonCtrl = TextEditingController();
    _effectiveDate = DateTime.now();
    _effectiveTime = TimeOfDay.now();

    final empId = widget.employeeData['localId']?.toString() ??
        widget.employeeData['employeeId']?.toString() ??
        widget.employeeData['id']?.toString() ??
        '';
    final cnic = widget.employeeData['cnic']?.toString();
    final userId = widget.employeeData['linkedUserId']?.toString() ??
        widget.employeeData['uid']?.toString();

    _lastRecordedData = FinanceLocalStorage.getLastRecordedDataForEmployee(
      employeeId: empId,
      cnic: cnic,
      userId: userId,
    );
  }

  @override
  void dispose() {
    _detailedReasonCtrl.dispose();
    super.dispose();
  }

  String _formatTimeOfDay(TimeOfDay tod) {
    final now = DateTime.now();
    final dt = DateTime(now.year, now.month, now.day, tod.hour, tod.minute);
    return DateFormat('hh:mm a').format(dt);
  }

  Future<void> _pickDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _effectiveDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (picked != null) {
      setState(() => _effectiveDate = picked);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showGmwfTimePicker(
      context: context,
      initialTime: _effectiveTime,
    );
    if (picked != null) {
      setState(() => _effectiveTime = picked);
    }
  }

  Future<void> _handleConfirm() async {
    final detailed = _detailedReasonCtrl.text.trim();
    if (detailed.isEmpty && _selectedReason == 'Other') {
      AppToast.showSnackBar(context, 
        const SnackBar(content: Text('Please provide specific remarks for the offboarding reason.')),
      );
      return;
    }

    if (!_isClearanceConfirmed) {
      AppToast.showSnackBar(context, 
        const SnackBar(content: Text('Please check the confirmation box to complete offboarding.')),
      );
      return;
    }

    setState(() => _isProcessing = true);

    try {
      final empId = widget.employeeData['localId']?.toString() ??
          widget.employeeData['employeeId']?.toString() ??
          widget.employeeData['id']?.toString() ??
          '';
      final cnic = widget.employeeData['cnic']?.toString();
      final userId = widget.employeeData['linkedUserId']?.toString() ??
          widget.employeeData['uid']?.toString();

      await FinanceLocalStorage.syncBiDirectionalOffboarding(
        employeeId: empId,
        userId: userId,
        cnic: cnic,
        performedBy: widget.performedBy,
        reason: _selectedReason,
        detailedReason: detailed,
        effectiveDate: _effectiveDate,
        effectiveTime: _formatTimeOfDay(_effectiveTime),
        shiftMilestone: _shiftMilestone,
        lastRecordedData: _lastRecordedData,
      ).timeout(const Duration(seconds: 4));

      widget.onOffboarded?.call();

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to complete offboarding: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bgCard = c.surfaceSunken;
    final textColor = c.textPrimary;
    final subtextColor = c.textSecondary;
    final borderColor = c.border;

    final empName = widget.employeeData['name']?.toString() ??
        widget.employeeData['fullName']?.toString() ??
        widget.employeeData['username']?.toString() ??
        'Employee';
    final empRole = widget.employeeData['role']?.toString() ??
        widget.employeeData['designation']?.toString() ??
        'Staff';
    final empId = widget.employeeData['localId']?.toString() ??
        widget.employeeData['employeeId']?.toString() ??
        widget.employeeData['id']?.toString() ??
        '';
    final empBranch = widget.employeeData['branchId']?.toString() ??
        widget.employeeData['branchName']?.toString() ??
        'Main Branch';

    final lastAtt = _lastRecordedData['lastAttendance']?.toString() ?? 'No punches recorded';
    final lastAct = _lastRecordedData['lastActivity']?.toString() ?? 'No app logins recorded';
    final salaryNum = (_lastRecordedData['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final loanNum = (_lastRecordedData['loanBalance'] as num?)?.toDouble() ?? 0.0;
    final joinDateStr = _lastRecordedData['joiningDate']?.toString() ?? '';

    Widget sectionTitle(IconData icon, Color tone, String text) => Row(
          children: [
            Icon(icon, size: 16, color: tone),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: textColor),
              ),
            ),
          ],
        );

    Widget pickerBox({required String label, required String value, required IconData icon, required VoidCallback onTap}) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, suffixIcon: Icon(icon, size: 18)),
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: textColor),
          ),
        ),
      );
    }

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 860),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: borderColor)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.danger.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(Icons.person_off_rounded, color: c.danger, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Employee Offboarding & Access Revocation',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: textColor),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Terminate active status, freeze salary & record detailed audit handover for $empName',
                          style: TextStyle(fontSize: 12, color: subtextColor),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: subtextColor),
                  ),
                ],
              ),
            ),

            // Form Body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Target Employee Summary Card
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: bgCard,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: borderColor),
                      ),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 20,
                            backgroundColor: c.danger.withValues(alpha: 0.12),
                            child: Text(
                              empName.isNotEmpty ? empName[0].toUpperCase() : 'E',
                              style: TextStyle(color: c.danger, fontWeight: FontWeight.bold, fontSize: 16),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      empName,
                                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: textColor),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: c.textMuted.withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        empRole.toUpperCase(),
                                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: subtextColor),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'ID: $empId • Branch: $empBranch',
                                  style: TextStyle(fontSize: 11, color: subtextColor),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),

                    // ── Section 1: Details about Last Recorded Data ──
                    sectionTitle(Icons.history_rounded, c.info, 'Last Recorded System Data & Status Audit'),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: bgCard,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: borderColor),
                      ),
                      child: Column(
                        children: [
                          _buildAuditRow(
                            icon: Icons.fingerprint_rounded,
                            iconColor: c.brand,
                            label: 'Last Attendance / Punch:',
                            value: lastAtt,
                            textColor: textColor,
                            subtextColor: subtextColor,
                          ),
                          const Divider(height: 16, thickness: 0.6),
                          _buildAuditRow(
                            icon: Icons.devices_rounded,
                            iconColor: c.info,
                            label: 'Last App / System Activity:',
                            value: lastAct,
                            textColor: textColor,
                            subtextColor: subtextColor,
                          ),
                          const Divider(height: 16, thickness: 0.6),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: _buildAuditRow(
                                  icon: Icons.payments_rounded,
                                  iconColor: c.warning,
                                  label: 'Active Base Salary:',
                                  value: 'PKR ${NumberFormat('#,##0').format(salaryNum)}',
                                  textColor: textColor,
                                  subtextColor: subtextColor,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _buildAuditRow(
                                  icon: Icons.account_balance_wallet_rounded,
                                  iconColor: loanNum > 0 ? c.danger : c.success,
                                  label: 'Advance / Loan Balance:',
                                  value: 'PKR ${NumberFormat('#,##0').format(loanNum)} ${loanNum > 0 ? '(Outstanding)' : '(Cleared)'}',
                                  textColor: textColor,
                                  subtextColor: subtextColor,
                                ),
                              ),
                            ],
                          ),
                          if (joinDateStr.isNotEmpty) ...[
                            const Divider(height: 16, thickness: 0.6),
                            _buildAuditRow(
                              icon: Icons.event_available_rounded,
                              iconColor: c.brand,
                              label: 'Joining / Service Record:',
                              value: 'Joined: $joinDateStr',
                              textColor: textColor,
                              subtextColor: subtextColor,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── Section 2: Offboarding Reasons ──
                    sectionTitle(Icons.assignment_late_rounded, c.warning, 'Offboarding Reasons & Justification'),
                    const SizedBox(height: 10),

                    // Reason Category Dropdown
                    DropdownButtonFormField<String>(
                      value: _selectedReason,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Primary Reason Category *'),
                      items: _reasonOptions.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                      onChanged: (val) {
                        if (val != null) setState(() => _selectedReason = val);
                      },
                    ),
                    const SizedBox(height: 12),

                    // Detailed Notes / Remarks
                    TextField(
                      controller: _detailedReasonCtrl,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'Detailed Circumstances / Exit Remarks',
                        hintText: 'Enter reason, resignation letter details, disciplinary grounds or handover notes...',
                        alignLabelWithHint: true,
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ── Section 3: Exact Timing From When It Will Be Offboarded ──
                    sectionTitle(Icons.access_time_filled_rounded, c.brand, 'Exact Effective Timing & Shift Cutoff'),
                    const SizedBox(height: 10),

                    Row(
                      children: [
                        // Date Picker
                        Expanded(
                          child: pickerBox(
                            label: 'Effective Date *',
                            value: DateFormat('dd-MM-yyyy').format(_effectiveDate),
                            icon: Icons.calendar_today_rounded,
                            onTap: _pickDate,
                          ),
                        ),
                        const SizedBox(width: 12),

                        // Time Picker
                        Expanded(
                          child: pickerBox(
                            label: 'Exact Cutoff Time *',
                            value: _formatTimeOfDay(_effectiveTime),
                            icon: Icons.schedule_rounded,
                            onTap: _pickTime,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // Shift Milestone Chips
                    Text('Timing Milestone / Shift Window', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: subtextColor)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _milestoneOptions.map((m) {
                        final isSel = _shiftMilestone == m;
                        return ChoiceChip(
                          label: Text(m),
                          selected: isSel,
                          onSelected: (_) => setState(() => _shiftMilestone = m),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 18),

                    // Clearance Confirmation Checkbox
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: c.danger.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.danger.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Checkbox(
                            value: _isClearanceConfirmed,
                            activeColor: c.danger,
                            onChanged: (val) => setState(() => _isClearanceConfirmed = val ?? false),
                          ),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(
                                'I verify that the last recorded data has been audited, departmental assets/credentials are handed over, and active salary calculations should be stopped effective immediately.',
                                style: TextStyle(fontSize: 12, height: 1.4, color: subtextColor),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Footer Actions
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: borderColor)),
              ),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _isProcessing ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  FilledButton.icon(
                    onPressed: _isProcessing ? null : _handleConfirm,
                    icon: _isProcessing
                        ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                        : const Icon(Icons.person_off_rounded, size: 18),
                    label: Text(_isProcessing ? 'Processing Offboarding...' : 'Confirm Offboarding & Terminate'),
                    style: FilledButton.styleFrom(
                      backgroundColor: c.danger,
                      foregroundColor: c.onBrand,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAuditRow({
    required IconData icon,
    required Color iconColor,
    required String label,
    required String value,
    required Color textColor,
    required Color subtextColor,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: iconColor),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: subtextColor),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: textColor),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
