// lib/pages/office/shared_finance_components.dart
//
// Small finance building blocks (account picker, filter bar, void dialog,
// department / branch chips). Restyled 2026-11-30 for the Office ERP look:
// theme tokens only (gmwf_ui), so they follow GMWF / Nexus / Twilight, light
// or dark. Public names and constructors are unchanged.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';
import '../../services/finance_ledger_storage.dart';
import '../../services/finance_local_storage.dart';
import '../../widgets/bank_logo_widget.dart';

// ── 1. AccountPicker Component ───────────────────────────────────────────────

class AccountPicker extends StatelessWidget {
  final String? selectedAccountCode;
  final ValueChanged<OrgBankAccount?> onChanged;
  final String? label;
  final bool isRequired;
  final String? hint;

  const AccountPicker({
    super.key,
    required this.selectedAccountCode,
    required this.onChanged,
    this.label,
    this.isRequired = false,
    this.hint = 'Select Org Bank / Cash Account',
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final accounts = FinanceLedgerStorage.getOrgBankAccounts();
    final showBalances = BranchScope.canAccessOtherBranches();
    final balances = showBalances ? FinanceLedgerStorage.getAllAccountBalancesPaisa() : const <String, int>{};
    OrgBankAccount? selectedAcc;
    if (selectedAccountCode != null) {
      selectedAcc = accounts.where((a) => a.accountCode == selectedAccountCode).firstOrNull;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label != null) ...[
          Row(
            children: [
              Text(label!, style: GText.label(c.textPrimary)),
              if (isRequired) Text(' *', style: GText.label(c.danger)),
            ],
          ),
          const SizedBox(height: Gsp.sp1 + 2),
        ],
        Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 2),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(Gr.r3),
            border: Border.all(color: c.border),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<OrgBankAccount>(
              value: selectedAcc,
              hint: Text(hint!, style: GText.body2(c.textMuted)),
              isExpanded: true,
              dropdownColor: c.surfaceRaised,
              icon: Icon(GIcons.chevronDown, color: c.textSecondary),
              items: accounts.map((acc) {
                final balancePaisa = balances[acc.accountCode] ?? 0;
                final balancePkr = NumberFormat.currency(symbol: 'PKR ', decimalDigits: 0).format(balancePaisa / 100);

                return DropdownMenuItem<OrgBankAccount>(
                  value: acc,
                  child: Row(
                    children: [
                      BankLogoWidget(bankName: acc.bankName, size: 24),
                      const SizedBox(width: Gsp.sp2 + 2),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(acc.accountTitle, style: GText.body2Bold(c.textPrimary), overflow: TextOverflow.ellipsis),
                            // Branch staff never see the main accounts' balances (user, 2026-12-09).
                            Text(showBalances ? '${acc.accountNumber} • Balance: $balancePkr' : acc.accountNumber,
                                style: GText.caption(c.textMuted), overflow: TextOverflow.ellipsis),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

// ── 2. Unified Single FilterBar ───────────────────────────────────────────────

class GlobalFilterBar extends StatelessWidget {
  final String selectedBranchId;
  final String selectedDeptId;
  final String? selectedAccountCode;
  final List<Map<String, dynamic>> branches;
  final ValueChanged<String> onBranchChanged;
  final ValueChanged<String> onDeptChanged;
  final ValueChanged<String?>? onAccountChanged;
  final VoidCallback? onReset;

  const GlobalFilterBar({
    super.key,
    required this.selectedBranchId,
    required this.selectedDeptId,
    this.selectedAccountCode,
    required this.branches,
    required this.onBranchChanged,
    required this.onDeptChanged,
    this.onAccountChanged,
    this.onReset,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final depts = FinanceLedgerStorage.getDepartments();

    final uniqueBranches = <String, Map<String, dynamic>>{};
    for (final b in branches) {
      final id = b['id']?.toString().trim() ?? '';
      if (id.isNotEmpty && id.toLowerCase() != 'all') {
        uniqueBranches[id] = b;
      }
    }
    // Branch lock (user, 2026-12-04): non-HQ users get only their own branch, no "All Branches".
    final canPickAll = BranchLock.canPickOtherBranches();
    final allowedBranches = BranchLock.filterBranches<Map<String, dynamic>>(
        uniqueBranches.values, (b) => b['id']?.toString() ?? '');
    final branchItems = <GmwfSelectItem<String>>[
      if (canPickAll) const GmwfSelectItem('all', 'All Branches'),
      ...allowedBranches.map((b) => GmwfSelectItem(
            b['id']?.toString() ?? '',
            b['name']?.toString() ?? b['id']?.toString() ?? '',
          )),
    ];
    final safeBranchValue = branchItems.any((it) => it.value == selectedBranchId)
        ? selectedBranchId
        : (branchItems.isNotEmpty ? branchItems.first.value : 'all');

    final uniqueDepts = <String, Map<String, dynamic>>{};
    for (final d in depts) {
      final id = d['id']?.toString().toUpperCase().trim() ?? '';
      if (id.isNotEmpty && id != 'ALL') {
        uniqueDepts[id] = d;
      }
    }
    final deptItems = <GmwfSelectItem<String>>[
      const GmwfSelectItem('ALL', 'All Departments'),
      ...uniqueDepts.values.map((d) => GmwfSelectItem(
            d['id']?.toString().toUpperCase() ?? '',
            d['name']?.toString() ?? '',
          )),
    ];
    final safeDeptValue = deptItems.any((it) => it.value == selectedDeptId.toUpperCase()) ? selectedDeptId.toUpperCase() : 'ALL';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Wrap(
        spacing: Gsp.sp3,
        runSpacing: Gsp.sp2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(GIcons.filter, size: 16, color: c.textMuted),
            const SizedBox(width: Gsp.sp2),
            Text('Filters', style: GText.label(c.textSecondary)),
          ]),
          if (branches.isNotEmpty && branchItems.isNotEmpty)
            _buildDropdown<String>(
              context: context,
              label: 'Branch',
              value: safeBranchValue,
              items: branchItems,
              onChanged: (v) {
                if (v != null) onBranchChanged(v);
              },
            ),
          _buildDropdown<String>(
            context: context,
            label: 'Department',
            value: safeDeptValue,
            items: deptItems,
            onChanged: (v) {
              if (v != null) onDeptChanged(v);
            },
          ),
          if (selectedBranchId != 'all' || selectedDeptId.toUpperCase() != 'ALL')
            TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: c.danger,
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(GIcons.close, size: 14),
              label: const Text('Reset Filters'),
              onPressed: onReset,
            ),
        ],
      ),
    );
  }

  Widget _buildDropdown<T>({
    required BuildContext context,
    required String label,
    required T value,
    required List<GmwfSelectItem<T>> items,
    required ValueChanged<T?> onChanged,
  }) {
    final uniqueItems = <T, GmwfSelectItem<T>>{};
    for (final it in items) {
      if (it.value != null && !uniqueItems.containsKey(it.value)) {
        uniqueItems[it.value] = it;
      }
    }
    final dedupedItems = uniqueItems.values.toList();
    final safeValue = dedupedItems.any((it) => it.value == value) ? value : (dedupedItems.isNotEmpty ? dedupedItems.first.value : value);

    return GmwfSelect<T>(
      label: label,
      value: safeValue,
      height: 32,
      items: dedupedItems,
      onChanged: onChanged,
    );
  }
}

// ── 3. VoidableRecordDialog Component ────────────────────────────────────────

class VoidableRecordDialog extends StatefulWidget {
  final String title;
  final String entityDescription;

  const VoidableRecordDialog({
    super.key,
    required this.title,
    required this.entityDescription,
  });

  static Future<Map<String, String>?> show(BuildContext context, {required String title, required String entityDescription}) {
    return showDialog<Map<String, String>>(
      context: context,
      builder: (ctx) => VoidableRecordDialog(title: title, entityDescription: entityDescription),
    );
  }

  @override
  State<VoidableRecordDialog> createState() => _VoidableRecordDialogState();
}

class _VoidableRecordDialogState extends State<VoidableRecordDialog> {
  final _reasonCtrl = TextEditingController();
  final _approverCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _reasonCtrl.dispose();
    _approverCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return GmwfDialog(
      icon: GIcons.warning,
      tone: c.danger,
      title: widget.title,
      scrollBody: false,
      body: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    'Are you sure you want to void/reverse "${widget.entityDescription}"? This action will generate a balancing reversal entry in the double-entry ledger.',
                    style: GText.body2(c.textSecondary)),
                const SizedBox(height: Gsp.sp4),
                TextFormField(
                  controller: _reasonCtrl,
                  decoration: const InputDecoration(labelText: 'Reason for Voiding *', isDense: true),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Please provide a valid reason' : null,
                ),
                const SizedBox(height: Gsp.sp3),
                TextFormField(
                  controller: _approverCtrl,
                  decoration: const InputDecoration(labelText: 'Approved By (Manager / Admin) *', isDense: true),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Approver name is required' : null,
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: 'Confirm Void',
          danger: true,
          onPressed: () {
            if (_formKey.currentState!.validate()) {
              Navigator.pop(context, {
                'reason': _reasonCtrl.text.trim(),
                'approvedBy': _approverCtrl.text.trim(),
              });
            }
          },
        ),
      ],
    );
  }
}

// ── 4. Department & Branch Chips ─────────────────────────────────────────────

class DepartmentChip extends StatelessWidget {
  final String department;

  const DepartmentChip({super.key, required this.department});

  /// Fixed (theme-independent) department colour, kept for callers that need
  /// a plain Color. The chip itself uses [toneOf], which follows the theme.
  static Color getDeptColor(String dept) {
    final d = dept.toLowerCase();
    if (d.contains('dispensary')) return GPalette.cerulean500;
    if (d.contains('madrassa')) return GPalette.emerald500;
    if (d.contains('school')) return GPalette.violet500;
    if (d.contains('dasterkhwaan')) return GPalette.gold500;
    if (d.contains('office') || d.contains('admin')) return GPalette.graphite500;
    return GPalette.stone500;
  }

  /// Theme-aware department tone.
  static Color toneOf(BuildContext context, String dept) {
    final c = context.comfort;
    final d = dept.toLowerCase();
    if (d.contains('dispensary')) return c.info;
    if (d.contains('madrassa')) return c.brand;
    if (d.contains('school')) return c.chart3;
    if (d.contains('dasterkhwaan')) return c.warning;
    if (d.contains('office') || d.contains('admin')) return c.textSecondary;
    return c.textMuted;
  }

  @override
  Widget build(BuildContext context) {
    final col = toneOf(context, department);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 2),
      decoration: BoxDecoration(color: col.withValues(alpha: 0.12), borderRadius: Gr.chip),
      child: Text(
        department.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GText.caption(col).copyWith(fontWeight: FontWeight.w700, fontSize: 10),
      ),
    );
  }
}

class BranchChip extends StatelessWidget {
  final String branchId;

  const BranchChip({super.key, required this.branchId});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    // Show the branch name, not the raw id.
    String name = branchId;
    try {
      final n = FinanceLocalStorage.getBranchName(branchId);
      if (n.trim().isNotEmpty) name = n;
    } catch (e, st) { logQuiet(e, st, 'shared_finance_components#1'); }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 2),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: Gr.chip, border: Border.all(color: c.border)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(GIcons.branch, size: 11, color: c.textMuted),
          const SizedBox(width: Gsp.sp1),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600, fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }
}
