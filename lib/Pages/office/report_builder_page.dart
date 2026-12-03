// lib/pages/office/report_builder_page.dart
//
// Report builder on the Office ERP kit (2026-12-02): report types as a dense
// pick list on the left, the settings and the Generate button on the right
// (stacked on narrow screens). Colours come only from the user's app theme.
// What Generate does is unchanged (_generateReport).

import 'package:gmwf/utils/formatters.dart' show YearMonthInputFormatter;
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:intl/intl.dart';
import '../../widgets/erp/office_erp.dart';
import 'finance_report_helper.dart';

class ReportBuilderPage extends StatefulWidget {
  final String branchId;
  final String userRole;
  final List<Map<String, dynamic>> branches;

  const ReportBuilderPage({
    super.key,
    required this.branchId,
    required this.userRole,
    required this.branches,
  });

  @override
  State<ReportBuilderPage> createState() => _ReportBuilderPageState();
}

class _ReportBuilderPageState extends State<ReportBuilderPage> {
  String _selectedReportType = 'trial_balance';
  String _selectedMonth = DateFormat('yyyy-MM').format(DateTime.now());
  // ignore: unused_field
  String _selectedBranch = 'all';
  // ignore: unused_field
  final String _selectedDept = 'ALL';
  String _outputFormat = 'pdf'; // 'pdf' or 'excel'

  final List<Map<String, String>> _reportTypes = [
    {'id': 'trial_balance', 'title': 'Monthly Trial Balance', 'desc': 'Standard accounting trial balance verifying Total Debits == Total Credits across all COA accounts.'},
    {'id': 'cashflow', 'title': 'Cashflow Statement', 'desc': 'Opening Balance + Inflows (Donations/Grants) - Outflows (Payroll/Expenses) = Closing Balance.'},
    {'id': 'daily_cash', 'title': 'Daily Cash Position', 'desc': 'Daily running balances per bank/cash account for any chosen transaction date.'},
    {'id': 'dept_pnl', 'title': 'Department & Branch P&L Breakdown', 'desc': 'Departmental expense breakdown separating salary vs non-salary spend.'},
    {'id': 'balance_sheet', 'title': 'Organization Balance Sheet', 'desc': 'Assets (Bank/Cash + Loans) = Liabilities (Payables) + Fund Balance (Equity).'},
    {'id': 'bank_transfer_slip', 'title': 'Bank Transfer Slips (Bulk Salary)', 'desc': 'Formatted PDF & Excel bank slips for bulk salary processing by Meezan Bank, EasyPaisa, UBL, etc.'},
  ];

  @override
  void initState() {
    super.initState();
    _selectedBranch = widget.branchId;
  }

  void _generateReport() async {
    AppToast.showSnackBar(context,
      SnackBar(content: Text('Generating $_selectedReportType report for period $_selectedMonth...')),
    );

    try {
      if (_selectedReportType == 'trial_balance' || _selectedReportType == 'cashflow' || _selectedReportType == 'balance_sheet') {
        // Trigger double-entry report export via FinanceReportHelper
        await FinanceReportHelper.exportIndividualPdf(''); // Triggers save dialog
      } else if (_selectedReportType == 'bank_transfer_slip') {
        // Trigger Bank Transfer Slip generator
      }
    } catch (e) {
      debugPrint('[ReportBuilder Error] $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final pad = MediaQuery.sizeOf(context).width < 700 ? Gsp.sp4 : OfficeErp.pagePad;

    final picker = OfficeErpCard(
      title: 'ERP Report Builder',
      subtitle: 'Pick a report',
      child: ListView.builder(
        padding: EdgeInsets.zero,
        itemCount: _reportTypes.length,
        itemBuilder: (context, idx) {
          final rep = _reportTypes[idx];
          final isSel = _selectedReportType == rep['id'];
          return Material(
            color: isSel ? c.brandSoft : c.surface,
            child: InkWell(
              onTap: () => setState(() => _selectedReportType = rep['id']!),
              child: Container(
                padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp3),
                decoration: BoxDecoration(
                  border: BorderDirectional(
                    bottom: BorderSide(color: c.border),
                    start: BorderSide(color: isSel ? c.brand : Colors.transparent, width: 3),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(rep['title']!, style: GText.body2Bold(isSel ? c.brandStrong : c.textPrimary)),
                    const SizedBox(height: 2),
                    Text(rep['desc']!, style: GText.caption(c.textMuted)),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );

    Widget fieldLabel(String s) => Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: Text(s, style: GText.label(c.textSecondary)),
        );

    Widget settings({required bool expand}) => OfficeErpCard(
      expand: expand,
      title: 'Configure & Export Report',
      subtitle: 'Reports are generated directly from balanced double-entry journal entries ensuring 100% data integrity.',
      padding: const EdgeInsets.all(Gsp.sp4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Month Selector
          fieldLabel('Select Accounting Month'),
          SizedBox(
            width: 220,
            child: TextFormField(
              initialValue: _selectedMonth,
              keyboardType: TextInputType.number,
              inputFormatters: [YearMonthInputFormatter()], // dash added automatically
              style: GText.body2(c.textPrimary),
              decoration: const InputDecoration(
                hintText: 'YYYY-MM',
                isDense: true,
                prefixIcon: Icon(GIcons.calendar, size: 18),
              ),
              onChanged: (v) => _selectedMonth = v.trim(),
            ),
          ),
          const SizedBox(height: Gsp.sp4),

          // Format Selector
          fieldLabel('Output Format'),
          Wrap(
            spacing: Gsp.sp2,
            runSpacing: Gsp.sp2,
            children: [
              ChoiceChip(
                avatar: const Icon(GIcons.report, size: 16),
                label: const Text('PDF Document'),
                selected: _outputFormat == 'pdf',
                onSelected: (sel) { if (sel) setState(() => _outputFormat = 'pdf'); },
              ),
              ChoiceChip(
                avatar: const Icon(GIcons.gridView, size: 16),
                label: const Text('Excel Spreadsheet'),
                selected: _outputFormat == 'excel',
                onSelected: (sel) { if (sel) setState(() => _outputFormat = 'excel'); },
              ),
            ],
          ),

          const SizedBox(height: Gsp.sp5),

          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              icon: const Icon(GIcons.download, size: 18),
              label: const Text('Generate & Save Report'),
              onPressed: _generateReport,
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: c.background,
      body: Padding(
        padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp3, pad, Gsp.sp3),
        child: LayoutBuilder(builder: (context, box) {
          if (box.maxWidth < 900) {
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(child: picker),
              const SizedBox(height: Gsp.sp3),
              settings(expand: false),
            ]);
          }
          return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(flex: 3, child: picker),
            const SizedBox(width: Gsp.sp4),
            Expanded(flex: 4, child: settings(expand: true)),
          ]);
        }),
      ),
    );
  }
}
