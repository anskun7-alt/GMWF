// lib/pages/office/expenses_tab.dart
//
// Daily expenses. Rebuilt 2026-12-02 on the Office ERP kit
// (lib/widgets/erp/office_erp.dart): slim control row (day picker, Add) ·
// stat strip (day total + category breakdown) · toolbar (search, category and
// status show/hide filters) · dense table · record panel on the right (bottom
// sheet on narrow screens). Hosted by finance_page.dart, which draws the title,
// so this tab never draws its own title bar.
// Data, totals, saving, voiding and sync are unchanged. Colours come from
// context.comfort only.

import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../theme/role_theme_provider.dart';
import '../../theme/app_theme.dart';
import '../../services/finance_expenses_storage.dart';
import '../../services/local_storage_service.dart';
import 'shared_widgets.dart';

class ExpensesTab extends StatefulWidget {
  final String branchId;
  final String userRole;

  const ExpensesTab({
    super.key,
    required this.branchId,
    required this.userRole,
  });

  @override
  State<ExpensesTab> createState() => _ExpensesTabState();
}

/// One expense of the selected day, with its display fields read once.
class _ExpenseRow {
  _ExpenseRow(this.data, this.index);
  final Map<String, dynamic> data;

  /// Position in the storage order (the old list order); used as a fallback key.
  final int index;

  String get id => data['id']?.toString() ?? 'row_$index';
  bool get isVoided => data['isVoided'] == true;
  double get amount => (data['amount'] as num?)?.toDouble() ?? 0.0;
  String get category => data['category']?.toString() ?? 'Other';
  String? get customCategory => data['customCategory']?.toString();
  String get description => data['description']?.toString() ?? '';
  String get performedBy => data['performedByName']?.toString() ?? 'Staff';
  String get branchTag => data['branchId']?.toString() ?? '';
  String get syncStatus => data['syncStatus']?.toString() ?? 'synced';

  DateTime? get time {
    final dtStr = data['date']?.toString();
    if (dtStr == null) return null;
    return DateTime.tryParse(dtStr)?.toLocal();
  }

  String get timeStr {
    final t = time;
    return t == null ? '' : DateFormat('jm').format(t);
  }

  String get categoryDisplay =>
      (category == 'Other' && customCategory != null && customCategory!.isNotEmpty) ? customCategory! : category;
}

class _ExpensesTabState extends State<ExpensesTab> {
  DateTime _selectedDate = DateTime.now();
  bool _viewAllBranches = false;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  Set<String> _hiddenCategories = OfficeErpPickFilter.loadHidden('expenses_category');
  Set<String> _hiddenStatus = OfficeErpPickFilter.loadHidden('expenses_status');
  String? _selectedId;

  bool get _isBranchScopedUser {
    final role = LocalStorageService.getActiveUserRole();
    // Branch lock (user, 2026-12-04): every non-HQ role is limited to its own branch.
    return role == 'branch manager' || role == 'supervisor' || role == 'bm' || !BranchLock.canPickOtherBranches();
  }

  /// Roles that may void an expense (unchanged rule).
  bool get _canVoid => ['admin', 'ceo', 'chairman', 'global admin', 'hq manager', 'branch manager', 'supervisor']
      .contains(widget.userRole.toLowerCase());

  final List<String> _categories = [
    'Office',
    'Administration',
    'Dasterkhwaan',
    'Dispensary',
    'Madrassa',
    'School',
    'Other',
  ];

  @override
  void initState() {
    super.initState();
    if (_isBranchScopedUser) {
      _viewAllBranches = false;
    } else if (widget.branchId == 'all') {
      _viewAllBranches = true;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _getEffectiveBranchId() {
    if (_isBranchScopedUser) return BranchLock.scopeBranch(widget.branchId.isNotEmpty ? widget.branchId : 'karachi');
    if (_viewAllBranches) return 'all';
    return widget.branchId;
  }

  IconData _getCategoryIcon(String category) {
    switch (category.toLowerCase()) {
      case 'masjid':
        return Icons.mosque_outlined;
      case 'dasterkhawaan':
        return Icons.restaurant_outlined;
      case 'school':
        return Icons.school_outlined;
      case 'office':
        return Icons.work_outline;
      case 'dispensary':
        return Icons.local_hospital_outlined;
      case 'home':
        return Icons.home_outlined;
      default:
        return Icons.category_outlined;
    }
  }

  void _changeDate(int days) {
    setState(() {
      _selectedDate = _selectedDate.add(Duration(days: days));
      _selectedId = null;
    });
  }

  Future<void> _pickDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = picked;
        _selectedId = null;
      });
    }
  }

  void _openAddExpenseSheet(BuildContext context, RoleThemeData tOriginal) {
    // The sheet follows the app theme (no fixed light palette); the form
    // helpers take their colours from the theme's inputDecorationTheme.
    final t = RoleThemeScope.dataOf(context);
    final amountCtrl = TextEditingController();
    final descCtrl = TextEditingController();
    final customCatCtrl = TextEditingController();
    final dateCtrl = TextEditingController(text: DateFormat('yyyy-MM-dd').format(_selectedDate));

    String selectedCategory = _categories.first;
    bool isOtherSelected = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        return RoleThemeScope(
          role: RoleTheme.admin,
          child: StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              return Padding(
                padding: EdgeInsetsDirectional.only(
                  start: 20,
                  end: 20,
                  bottom: MediaQuery.of(dialogCtx).viewInsets.bottom + 20,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              'Log Daily Expense',
                              style: Theme.of(dialogCtx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(GIcons.close),
                            onPressed: () => Navigator.pop(dialogCtx),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // Amount Field
                      buildFormField(
                        controller: amountCtrl,
                        label: 'Amount (PKR)',
                        icon: Icons.payments_outlined,
                        theme: t,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d+\.?\d{0,2}'))],
                      ),

                      // Date Field
                      buildDatePickerField(
                        context: dialogCtx,
                        controller: dateCtrl,
                        label: 'Expense Date',
                        icon: Icons.calendar_today_outlined,
                        theme: t,
                      ),

                      // Category Dropdown Container
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButtonFormField<String>(
                            initialValue: selectedCategory,
                            decoration: InputDecoration(
                              labelText: 'Category',
                              prefixIcon: Icon(_getCategoryIcon(selectedCategory), color: dialogCtx.comfort.brand, size: 18),
                            ),
                            items: _categories.map((cat) {
                              return DropdownMenuItem<String>(
                                value: cat,
                                child: Text(cat),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setDialogState(() {
                                  selectedCategory = val;
                                  isOtherSelected = (val == 'Other');
                                });
                              }
                            },
                          ),
                        ),
                      ),

                      // Custom Category Name (Conditional)
                      if (isOtherSelected)
                        buildFormField(
                          controller: customCatCtrl,
                          label: 'Custom Category Name',
                          icon: Icons.edit_note_outlined,
                          theme: t,
                        ),

                      // Description Field
                      buildFormField(
                        controller: descCtrl,
                        label: 'Description / Remarks',
                        icon: Icons.description_outlined,
                        theme: t,
                        maxLines: 2,
                      ),

                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: FilledButton(
                          onPressed: () async {
                            final amt = double.tryParse(amountCtrl.text);
                            final desc = descCtrl.text.trim();
                            final dateStr = dateCtrl.text.trim();

                            if (amt == null || amt <= 0) {
                              AppToast.showSnackBar(context,
                                const SnackBar(content: Text('Please enter a valid amount')),
                              );
                              return;
                            }

                            if (desc.isEmpty) {
                              AppToast.showSnackBar(context,
                                const SnackBar(content: Text('Please enter a description')),
                              );
                              return;
                            }

                            if (isOtherSelected && customCatCtrl.text.trim().isEmpty) {
                              AppToast.showSnackBar(context,
                                const SnackBar(content: Text('Please specify the custom category')),
                              );
                              return;
                            }

                            DateTime expDate;
                            try {
                              expDate = DateFormat('yyyy-MM-dd').parse(dateStr);
                            } catch (_) {
                              expDate = DateTime.now();
                            }

                            // Retrieve Current User
                            final userMap = LocalStorageService.getActiveUserData();
                            final username = LocalStorageService.getActiveUsername();
                            final userId = userMap['uid']?.toString() ?? userMap['id']?.toString() ?? 'admin';

                            final bId = widget.branchId == 'all' ? 'hq' : widget.branchId;

                            try {
                              await FinanceExpensesStorage.saveExpense(
                                branchId: bId,
                                amount: amt,
                                category: selectedCategory,
                                customCategory: isOtherSelected ? customCatCtrl.text.trim() : null,
                                description: desc,
                                performedBy: userId,
                                performedByName: username,
                                date: expDate,
                              );

                              if (context.mounted) {
                                Navigator.pop(dialogCtx);
                                AppToast.showSnackBar(context,
                                  const SnackBar(content: Text('Daily Expense logged successfully')),
                                );
                              }
                            } catch (e) {
                              if (dialogCtx.mounted) {
                                showCustomSnackBar(dialogCtx, e.toString().replaceAll('Exception: ', ''), error: true);
                              }
                            }
                          },
                          child: const Text('Save Expense', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  void _openVoidConfirmDialog(BuildContext context, Map<String, dynamic> expense, RoleThemeData t) {
    final reasonCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return AlertDialog(
          title: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c.danger.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.block_rounded, color: c.danger, size: 18),
              ),
              const SizedBox(width: 12),
              const Expanded(child: Text('Void Expense')),
            ],
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Are you sure you want to void this expense of PKR ${expense['amount']}?',
                    style: TextStyle(color: c.textSecondary, fontSize: 13.5, height: 1.5),
                  ),
                  const SizedBox(height: 12),
                  buildFormField(
                    controller: reasonCtrl,
                    label: 'Void Reason',
                    icon: Icons.comment_bank_outlined,
                    theme: t,
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () async {
                final reason = reasonCtrl.text.trim();
                if (reason.isEmpty) {
                  AppToast.showSnackBar(context,
                    const SnackBar(content: Text('Please enter a void reason')),
                  );
                  return;
                }

                // Retrieve Current User
                final username = LocalStorageService.getActiveUsername();

                final bId = expense['branchId']?.toString() ?? widget.branchId;

                try {
                  await FinanceExpensesStorage.voidExpense(
                    branchId: bId,
                    expenseId: expense['id']?.toString() ?? '',
                    voidedBy: username,
                    voidReason: reason,
                  );

                  if (context.mounted) {
                    Navigator.pop(ctx);
                    AppToast.showSnackBar(context,
                      const SnackBar(content: Text('Expense has been voided')),
                    );
                  }
                } catch (e) {
                  if (ctx.mounted) {
                    showCustomSnackBar(ctx, e.toString().replaceAll('Exception: ', ''), error: true);
                  }
                }
              },
              child: const Text('Void Record', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final t = RoleThemeScope.dataOf(context);
    final dateKey = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final isGlobalRole = ['admin', 'ceo', 'chairman', 'global admin', 'hq manager'].contains(widget.userRole.toLowerCase());
    final monthKey = DateFormat('yyyy-MM').format(_selectedDate);
    final isLocked = Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_$monthKey') == true;

    return Scaffold(
      backgroundColor: c.background,
      body: ValueListenableBuilder(
        valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.expensesBox)),
        builder: (context, Box box, _) {
          final activeBranch = _getEffectiveBranchId();
          final dayExpenses = FinanceExpensesStorage.getExpensesForDate(activeBranch, dateKey);
          final breakdown = FinanceExpensesStorage.getCategoryBreakdown(dayExpenses);

          double totalDailySpend = 0.0;
          for (final exp in dayExpenses) {
            if (exp['isVoided'] != true) {
              totalDailySpend += (exp['amount'] as num?)?.toDouble() ?? 0.0;
            }
          }

          final all = [for (final (i, e) in dayExpenses.indexed) _ExpenseRow(e, i)];
          return _page(
            context,
            t: t,
            rows: all,
            breakdown: breakdown,
            totalDailySpend: totalDailySpend,
            isLocked: isLocked,
            isGlobalRole: isGlobalRole,
            monthKey: monthKey,
          );
        },
      ),
    );
  }

  Widget _page(
    BuildContext context, {
    required RoleThemeData t,
    required List<_ExpenseRow> rows,
    required Map<String, double> breakdown,
    required double totalDailySpend,
    required bool isLocked,
    required bool isGlobalRole,
    required String monthKey,
  }) {
    final c = context.comfort;
    final wide = OfficeErp.wide(context);
    final today = DateTime.now();
    final isToday = _selectedDate.year == today.year && _selectedDate.month == today.month && _selectedDate.day == today.day;

    // Filter options (show / hide) with counts.
    final categoryCounts = <String, int>{};
    var voidedCount = 0;
    for (final r in rows) {
      categoryCounts[r.category] = (categoryCounts[r.category] ?? 0) + 1;
      if (r.isVoided) voidedCount++;
    }
    final categoryOptions = <String, String>{
      for (final cat in _categories) cat: cat,
      for (final cat in categoryCounts.keys) cat: cat,
    };
    final statusOptions = const {'active': 'Active', 'voided': 'Voided'};
    final statusCounts = {'active': rows.length - voidedCount, 'voided': voidedCount};

    final q = _query;
    final shown = [
      for (final r in rows)
        if (!_hiddenCategories.contains(r.category) &&
            !_hiddenStatus.contains(r.isVoided ? 'voided' : 'active') &&
            (q.isEmpty ||
                r.description.toLowerCase().contains(q) ||
                r.categoryDisplay.toLowerCase().contains(q) ||
                r.performedBy.toLowerCase().contains(q)))
          r,
    ];

    _ExpenseRow? selected;
    if (_selectedId != null) {
      for (final r in shown) {
        if (r.id == _selectedId) {
          selected = r;
          break;
        }
      }
    }

    final stats = <OfficeErpStat>[
      OfficeErpStat(
        label: _viewAllBranches ? 'Total Cross-Branch Spent Today' : 'Total Spent Today',
        value: 'PKR ${NumberFormat('#,##0.00').format(totalDailySpend)}',
        icon: GIcons.expense,
      ),
      OfficeErpStat(
        label: 'Entries',
        value: '${rows.length}',
        caption: voidedCount > 0 ? '$voidedCount voided' : null,
        icon: GIcons.receiptLong,
        color: c.info,
      ),
      for (final e in breakdown.entries)
        OfficeErpStat(
          label: e.key,
          value: 'PKR ${NumberFormat('#,##0').format(e.value)}',
          icon: _getCategoryIcon(e.key),
          color: c.textSecondary,
        ),
    ];

    final body = OfficeErpMasterDetail(
      master: OfficeErpCard(
        toolbar: OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Search description, category or staff',
          onSearch: (v) => setState(() {
            _query = v.trim().toLowerCase();
            _selectedId = null;
          }),
          filters: [
            OfficeErpPickFilter(
              label: 'Category',
              options: categoryOptions,
              counts: categoryCounts,
              hidden: _hiddenCategories,
              storageKey: 'expenses_category',
              onChanged: (v) => setState(() {
                _hiddenCategories = v;
                _selectedId = null;
              }),
            ),
            OfficeErpPickFilter(
              label: 'Status',
              width: 150,
              options: statusOptions,
              counts: statusCounts,
              hidden: _hiddenStatus,
              storageKey: 'expenses_status',
              onChanged: (v) => setState(() {
                _hiddenStatus = v;
                _selectedId = null;
              }),
            ),
          ],
        ),
        child: _table(context, shown, selected, wide, t, isLocked),
      ),
      detail: (wide && selected != null)
          ? _detailPanel(selected, t, isLocked, onClose: () => setState(() => _selectedId = null))
          : null,
    );

    return OfficeErpOuterHeader(
      child: OfficeErpPage(
        title: 'Expenses',
        subtitle: DateFormat('EEEE, dd-MM-yyyy').format(_selectedDate),
        actions: [
          IconButton(
            tooltip: 'Previous day',
            icon: const Icon(GIcons.back, size: 18),
            onPressed: () => _changeDate(-1),
          ),
          Tooltip(
            message: 'Select date',
            child: OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(GIcons.calendar, size: 16),
              label: Text(DateFormat('EEE, dd-MM-yyyy').format(_selectedDate)),
            ),
          ),
          IconButton(
            tooltip: 'Next day',
            icon: const Icon(GIcons.forward, size: 18),
            onPressed: () => _changeDate(1),
          ),
          if (isToday)
            OfficeErpChip('Today', color: c.brand)
          else
            TextButton.icon(
              onPressed: () => setState(() {
                _selectedDate = DateTime.now();
                _selectedId = null;
              }),
              icon: const Icon(Icons.today_outlined, size: 16),
              label: const Text('Go to today'),
            ),
          // Cross-branch reporting switch (executive roles only)
          if (isGlobalRole && widget.branchId == 'all' && !_isBranchScopedUser)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('All Branches', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(width: 4),
                Switch(
                  value: _viewAllBranches,
                  onChanged: (val) => setState(() {
                    _viewAllBranches = val;
                    _selectedId = null;
                  }),
                ),
              ],
            ),
          Tooltip(
            message: isLocked ? 'Period is locked' : 'Log a daily expense',
            child: FilledButton.icon(
              icon: const Icon(GIcons.add, size: 16),
              label: const Text('Add'),
              onPressed: isLocked ? null : () => _openAddExpenseSheet(context, t),
            ),
          ),
        ],
        banner: isLocked ? _lockBanner(monthKey) : null,
        stats: OfficeErpStatStrip(stats),
        child: body,
      ),
    );
  }

  Widget _lockBanner(String monthKey) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.10),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(GIcons.lock, color: c.warning, size: 16),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Text(
              'The period $monthKey is locked and closed. Logging or voiding expenses is disabled.',
              style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(_ExpenseRow r) {
    final c = context.comfort;
    return r.isVoided
        ? OfficeErpChip('Voided', color: c.danger, icon: GIcons.block)
        : OfficeErpChip('Active', color: c.success);
  }

  Widget _syncIcon(_ExpenseRow r) {
    final c = context.comfort;
    if (r.isVoided) return const SizedBox.shrink();
    final synced = r.syncStatus == 'synced';
    return Tooltip(
      message: synced ? 'Uploaded' : 'Waiting to upload',
      child: Icon(synced ? Icons.cloud_done : Icons.cloud_upload, size: 16, color: synced ? c.success : c.warning),
    );
  }

  Widget _amountText(_ExpenseRow r) {
    final c = context.comfort;
    return Text(
      'PKR ${NumberFormat('#,##0').format(r.amount)}',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: GText.label(r.isVoided ? c.textMuted : c.textPrimary).copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
        decoration: r.isVoided ? TextDecoration.lineThrough : null,
      ),
    );
  }

  Widget _table(BuildContext context, List<_ExpenseRow> rows, _ExpenseRow? selected, bool wide, RoleThemeData t, bool isLocked) {
    final c = context.comfort;
    return OfficeErpTable<_ExpenseRow>(
      rows: rows,
      rowKey: (r) => r.id,
      selectedKey: selected?.id,
      minWidth: 680,
      pageSizes: const [50, 100, 200],
      empty: _emptyState(),
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedId = r.id == _selectedId ? null : r.id);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _detailPanel(r, t, isLocked, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Time',
          width: 84,
          sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.timeStr),
        ),
        OfficeErpColumn(
          label: 'Description',
          flex: 5,
          sortValue: (r) => r.description.toLowerCase(),
          cell: (r) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                r.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: GText.body2Bold(r.isVoided ? c.textMuted : c.textPrimary)
                    .copyWith(decoration: r.isVoided ? TextDecoration.lineThrough : null),
              ),
              Text('By ${r.performedBy}', maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
            ],
          ),
        ),
        OfficeErpColumn(
          label: 'Category',
          flex: 3,
          sortValue: (r) => r.categoryDisplay.toLowerCase(),
          cell: (r) => OfficeErpChip(r.categoryDisplay, icon: _getCategoryIcon(r.category)),
        ),
        if (_viewAllBranches)
          OfficeErpColumn(
            label: 'Branch',
            flex: 2,
            hideBelow: 820,
            sortValue: (r) => r.branchTag.toLowerCase(),
            cell: (r) => OfficeErpCell.text(context, r.branchTag.toUpperCase()),
          ),
        OfficeErpColumn(
          label: 'Status',
          flex: 2,
          sortValue: (r) => r.isVoided ? 1 : 0,
          cell: _statusChip,
        ),
        OfficeErpColumn(label: 'Sync', width: 44, cell: _syncIcon),
        OfficeErpColumn(
          label: 'Amount',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.amount,
          cell: _amountText,
        ),
        OfficeErpColumn(
          label: '',
          width: 40,
          cell: (r) => (!r.isVoided && _canVoid)
              ? IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.delete_sweep_outlined, color: isLocked ? c.textMuted : c.danger, size: 18),
                  onPressed: isLocked ? null : () => _openVoidConfirmDialog(context, r.data, t),
                  tooltip: isLocked ? 'Period is locked' : 'Void this record',
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _detailPanel(_ExpenseRow r, RoleThemeData t, bool isLocked, {VoidCallback? onClose}) {
    final c = context.comfort;
    return OfficeErpDetailPanel(
      title: r.description.isEmpty ? 'Expense' : r.description,
      subtitle: 'PKR ${NumberFormat('#,##0').format(r.amount)} · ${r.categoryDisplay}',
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
        child: Icon(_getCategoryIcon(r.category), size: 18, color: c.brand),
      ),
      chips: [
        _statusChip(r),
        OfficeErpChip(r.categoryDisplay),
        if (!r.isVoided)
          r.syncStatus == 'synced'
              ? OfficeErpChip('Uploaded', color: c.success, icon: Icons.cloud_done)
              : OfficeErpChip('Waiting to upload', color: c.warning, icon: Icons.cloud_upload),
      ],
      actions: [
        if (!r.isVoided && _canVoid)
          Tooltip(
            message: isLocked ? 'Period is locked' : 'Void this record',
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
              onPressed: isLocked ? null : () => _openVoidConfirmDialog(context, r.data, t),
              icon: const Icon(Icons.delete_sweep_outlined, size: 16),
              label: const Text('Void'),
            ),
          ),
      ],
      children: [
        OfficeErpFacts(title: 'Expense', facts: [
          ('Amount', 'PKR ${NumberFormat('#,##0').format(r.amount)}'),
          ('Category', r.categoryDisplay),
          ('Description', r.description),
          ('Date', DateFormat('EEE, dd-MM-yyyy').format(_selectedDate)),
          ('Time', r.timeStr),
        ]),
        OfficeErpFacts(title: 'Record', facts: [
          ('Logged by', r.performedBy),
          ('Branch', r.branchTag.toUpperCase()),
          ('Sync', r.syncStatus),
        ]),
        if (r.isVoided)
          OfficeErpFacts(title: 'Voided', facts: [
            ('Reason', '${r.data['voidReason'] ?? 'no reason'}'),
            ('Voided by', '${r.data['voidedBy'] ?? 'Unknown'}'),
          ]),
      ],
    );
  }

  Widget _emptyState() {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.wallet_outlined, size: 52, color: c.textMuted),
            const SizedBox(height: Gsp.sp3),
            Text('No expenses logged for this day', textAlign: TextAlign.center, style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp1),
            Text('Use "Add" to log a spend', textAlign: TextAlign.center, style: GText.body2(c.textSecondary)),
          ],
        ),
      ),
    );
  }
}
