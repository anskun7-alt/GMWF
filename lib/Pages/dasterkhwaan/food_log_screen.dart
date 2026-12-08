// lib/pages/dasterkhwaan/food_log_screen.dart
//
// Dasterkhwaan food log (cooked in-house / hotel or outside food per day).
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// page header · slim stat strip · toolbar with the source filter · dense table ·
// record panel on the right (bottom sheet on narrow screens).
// Data, saving and sync are unchanged. Colours come from context.comfort only.

import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/local_storage_service.dart';
import '../../services/sync_service.dart';
import '../home/home_module_host.dart';

class DasterkhwaanFoodLogScreen extends StatefulWidget {
  final String branchId;
  final String? userName;

  const DasterkhwaanFoodLogScreen({
    super.key,
    required this.branchId,
    this.userName,
  });

  @override
  State<DasterkhwaanFoodLogScreen> createState() => _DasterkhwaanFoodLogScreenState();
}

/// One food log of the selected day, with its time parsed once.
class _FoodLogRow {
  _FoodLogRow(this.data, this.id, this.time);
  final Map<String, dynamic> data;
  final String id;
  final DateTime? time;

  bool get isCooked => data['sourceType'] == 'cooked';
  String get dishName => data['dishName']?.toString() ?? 'Food Item';
  String get quantity => data['quantity']?.toString() ?? '1';
  String get mealType => data['mealType']?.toString() ?? 'Lunch';
  String get remarks => (data['remarks'] ?? '').toString().trim();

  /// Cost is shown only for purchased outside food (same rule as before).
  bool get hasCost => !isCooked && data['isPurchased'] == true && data['cost'] != null;

  String get sourceDetail => isCooked
      ? (data['cookName'] != null && data['cookName'].toString().isNotEmpty ? 'Cook: ${data['cookName']}' : 'Cooked In-House')
      : (data['vendorName'] != null && data['vendorName'].toString().isNotEmpty ? 'Hotel/Vendor: ${data['vendorName']}' : 'Outside Sourced');
}

class _DasterkhwaanFoodLogScreenState extends State<DasterkhwaanFoodLogScreen> {
  String _filterSource = 'All'; // All, Cooked, Outside
  DateTime _selectedDate = DateTime.now();
  String? _selectedId;
  final DateFormat _dateFmt = DateFormat('yyyy-MM-dd');
  final DateFormat _displayDateFmt = DateFormat('EEE, dd-MM-yyyy');
  final DateFormat _shortDateFmt = DateFormat('dd-MM-yyyy');
  final DateFormat _timeFmt = DateFormat('hh:mm a');

  @override
  void initState() {
    super.initState();
    _ensureBox();
  }

  Future<void> _ensureBox() async {
    if (!Hive.isBoxOpen(LocalStorageService.dasterkhwaanFoodLogsBox)) {
      await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanFoodLogsBox);
      if (mounted) setState(() {});
    }
    // Background refresh from cloud
    LocalStorageService.downloadDasterkhwaanFoodLogs(widget.branchId);
  }

  static DateTime? _parseTime(dynamic raw) =>
      raw is Timestamp ? raw.toDate() : (raw is String ? DateTime.tryParse(raw) : (raw is DateTime ? raw : null));

  /// The selected day's logs of this branch, newest first. One pass over the
  /// box and one sort per rebuild.
  List<_FoodLogRow> _dayRows(Box box) {
    final dateKey = _dateFmt.format(_selectedDate);
    final branch = LocalStorageService.sanitizeBranchId(widget.branchId);
    final rows = <_FoodLogRow>[];
    for (final key in box.keys) {
      final value = box.get(key);
      if (value is! Map) continue;
      if ((value['dateKey']?.toString() ?? '') != dateKey) continue;
      final logBranch = (value['branchId']?.toString() ?? '').trim();
      if (logBranch.isEmpty || LocalStorageService.sanitizeBranchId(logBranch) != branch) continue;
      final data = Map<String, dynamic>.from(value);
      data['id'] ??= key.toString();
      rows.add(_FoodLogRow(data, data['id'].toString(), _parseTime(data['createdAt'] ?? data['timestamp'])));
    }
    final epoch = DateTime(1970);
    rows.sort((a, b) => (b.time ?? epoch).compareTo(a.time ?? epoch));
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: !Hive.isBoxOpen(LocalStorageService.dasterkhwaanFoodLogsBox)
            ? _page(context, rows: null)
            : ValueListenableBuilder<Box>(
                valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.dasterkhwaanFoodLogsBox)),
                builder: (context, box, _) => _page(context, rows: _dayRows(box)),
              ),
      ),
    );
  }

  /// [rows] is null while the box is still opening.
  Widget _page(BuildContext context, {required List<_FoodLogRow>? rows}) {
    final c = context.comfort;
    final hosted = HomeModuleHost.isModuleRoot(context);
    final wide = OfficeErp.wide(context);

    final all = rows ?? const <_FoodLogRow>[];
    var cooked = 0;
    var outside = 0;
    for (final r in all) {
      if (r.data['sourceType'] == 'cooked') cooked++;
      if (r.data['sourceType'] == 'outside') outside++;
    }
    final shown = _filterSource == 'Cooked'
        ? [for (final r in all) if (r.data['sourceType'] == 'cooked') r]
        : _filterSource == 'Outside'
            ? [for (final r in all) if (r.data['sourceType'] == 'outside') r]
            : all;

    _FoodLogRow? selected;
    if (_selectedId != null) {
      for (final r in shown) {
        if (r.id == _selectedId) {
          selected = r;
          break;
        }
      }
    }

    void setFilter(String v) => setState(() {
          _filterSource = v;
          _selectedId = null;
        });

    final Widget body;
    if (rows == null) {
      body = GmwfLoading(message: 'Loading the food log…');
    } else {
      body = OfficeErpMasterDetail(
        master: OfficeErpCard(
          toolbar: OfficeErpToolbar(
            filters: [
              OfficeErpFilter<String>(
                label: 'Source',
                value: _filterSource,
                width: 200,
                options: const {'All': 'All Logs', 'Cooked': 'Cooked In-House', 'Outside': 'Hotel / Outside'},
                onChanged: setFilter,
              ),
            ],
          ),
          child: _table(context, shown, selected, wide),
        ),
        detail: (wide && selected != null) ? _detailPanel(selected, onClose: () => setState(() => _selectedId = null)) : null,
      );
    }

    return OfficeErpPage(
      title: 'Food log',
      subtitle: 'Branch: ${widget.branchId.toUpperCase()} • ${_displayDateFmt.format(_selectedDate)}',
      icon: Icons.restaurant_menu_rounded,
      breadcrumbs: const ['Dasterkhwaan'],
      actions: [
        if (!hosted && Navigator.of(context).canPop())
          OutlinedButton.icon(onPressed: () => Navigator.maybePop(context), icon: const Icon(GIcons.back, size: 16), label: const Text('Back')),
        Tooltip(
          message: 'Select Date',
          child: OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_month_rounded, size: 16),
            label: Text(_shortDateFmt.format(_selectedDate)),
          ),
        ),
        FilledButton.icon(
          onPressed: () => _openAddFoodLogSheet(context),
          icon: const Icon(Icons.add_rounded, size: 16),
          label: const Text('Add food entry'),
        ),
      ],
      stats: rows == null
          ? null
          : OfficeErpStatStrip([
              OfficeErpStat(label: 'Entries', value: '${all.length}', icon: Icons.restaurant_menu_rounded, onTap: () => setFilter('All')),
              OfficeErpStat(label: 'Cooked In-House', value: '$cooked', icon: Icons.soup_kitchen_rounded, color: c.warning, onTap: () => setFilter('Cooked')),
              OfficeErpStat(label: 'Hotel / Outside', value: '$outside', icon: Icons.storefront_rounded, color: c.info, onTap: () => setFilter('Outside')),
            ]),
      child: body,
    );
  }

  Widget _sourceChip(_FoodLogRow r) {
    final c = context.comfort;
    return r.isCooked
        ? OfficeErpChip('Cooked In-House', color: c.warning, icon: Icons.soup_kitchen_rounded)
        : OfficeErpChip('Hotel / Outside', color: c.info, icon: Icons.storefront_rounded);
  }

  Widget _table(BuildContext context, List<_FoodLogRow> rows, _FoodLogRow? selected, bool wide) {
    return OfficeErpTable<_FoodLogRow>(
      rows: rows,
      rowKey: (r) => r.id,
      selectedKey: selected?.id,
      minWidth: 620,
      pageSizes: const [50, 100, 200],
      empty: _buildEmptyState(),
      onRowTap: (r) {
        if (wide) {
          setState(() => _selectedId = r.id == _selectedId ? null : r.id);
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => _detailPanel(r, onClose: () => Navigator.pop(sheetCtx)));
        }
      },
      columns: [
        OfficeErpColumn(
          label: 'Time',
          width: 84,
          sortValue: (r) => r.time?.millisecondsSinceEpoch ?? 0,
          cell: (r) => OfficeErpCell.mono(context, r.time != null ? _timeFmt.format(r.time!) : ''),
        ),
        OfficeErpColumn(
          label: 'Dish',
          flex: 4,
          sortValue: (r) => r.dishName.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.dishName, sub: r.sourceDetail),
        ),
        OfficeErpColumn(
          label: 'Meal',
          flex: 2,
          sortValue: (r) => r.mealType.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.mealType),
        ),
        OfficeErpColumn(
          label: 'Source',
          flex: 3,
          sortValue: (r) => r.isCooked ? 0 : 1,
          cell: _sourceChip,
        ),
        OfficeErpColumn(
          label: 'Portions',
          flex: 2,
          sortValue: (r) => r.quantity.toLowerCase(),
          cell: (r) => OfficeErpCell.mono(context, r.quantity),
        ),
        OfficeErpColumn(
          label: 'Cost (PKR)',
          flex: 2,
          numeric: true,
          hideBelow: 760,
          sortValue: (r) {
            final v = r.hasCost ? r.data['cost'] : null;
            return v is num ? v : (double.tryParse('${v ?? ''}') ?? 0);
          },
          cell: (r) => OfficeErpCell.mono(context, r.hasCost ? '${r.data['cost']}' : ''),
        ),
        OfficeErpColumn(
          label: 'Note',
          flex: 3,
          hideBelow: 900,
          cell: (r) => OfficeErpCell.text(context, r.remarks, muted: true),
        ),
      ],
    );
  }

  /// The record panel. The old card had no per-entry actions (no edit, no
  /// delete), so the panel has none either: it shows the full record.
  Widget _detailPanel(_FoodLogRow r, {VoidCallback? onClose}) {
    final c = context.comfort;
    final tone = r.isCooked ? c.warning : c.info;
    return OfficeErpDetailPanel(
      title: r.dishName,
      subtitle: r.sourceDetail,
      onClose: onClose,
      leading: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: OfficeErp.radius),
        child: Icon(r.isCooked ? Icons.soup_kitchen_rounded : Icons.storefront_rounded, size: 18, color: tone),
      ),
      chips: [_sourceChip(r), OfficeErpChip(r.mealType)],
      children: [
        OfficeErpFacts(title: 'Food entry', facts: [
          ('Dish', r.dishName),
          ('Meal Type', r.mealType),
          ('Portions', r.quantity),
          ('Time', r.time != null ? _timeFmt.format(r.time!) : ''),
          ('Date', (r.data['dateKey'] ?? '').toString()),
        ]),
        OfficeErpFacts(title: 'Source', facts: [
          ('Source', r.isCooked ? 'Cooked In-House' : 'Hotel / Outside Sourced'),
          if (r.isCooked)
            ('Cook', (r.data['cookName'] ?? '').toString())
          else ...[
            ('Hotel/Vendor', (r.data['vendorName'] ?? '').toString()),
            if (r.data['isPurchased'] != null) ('Bought or donated', r.data['isPurchased'] == true ? 'Purchased / Bought' : 'Donated / Free'),
            if (r.hasCost) ('Purchased Cost', 'PKR ${r.data['cost']}'),
          ],
        ]),
        OfficeErpFacts(title: 'Record', facts: [
          ('Note', r.remarks),
          ('Logged by', (r.data['loggedBy'] ?? '').toString()),
        ]),
      ],
    );
  }

  Widget _buildEmptyState() {
    final c = context.comfort;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Gsp.sp5),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GEmptyIllustration(
              GEmptyIllustrationKind.kitchen,
              size: 152,
              fallbackIcon: Icons.restaurant_menu_rounded,
            ),
            const SizedBox(height: Gsp.sp4),
            Text('No food logs found for this date', textAlign: TextAlign.center, style: GText.body1Bold(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Text(
              'Use "Add food entry" to record cooked or hotel food.',
              textAlign: TextAlign.center,
              style: GText.body2(c.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2023),
      lastDate: DateTime(2030),
    );
    if (picked != null && picked != _selectedDate) {
      setState(() {
        _selectedDate = picked;
        _selectedId = null;
      });
    }
  }

  void _openAddFoodLogSheet(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => _AddFoodLogSheet(
        branchId: widget.branchId,
        userName: widget.userName,
        defaultDate: _selectedDate,
      ),
    );
  }
}

/// "Log Dasterkhwaan Food" dialog (shell of office/offboard_dialog.dart:
/// header with icon and close, scrolling form, footer actions).
class _AddFoodLogSheet extends StatefulWidget {
  final String branchId;
  final String? userName;
  final DateTime defaultDate;

  const _AddFoodLogSheet({
    required this.branchId,
    this.userName,
    required this.defaultDate,
  });

  @override
  State<_AddFoodLogSheet> createState() => _AddFoodLogSheetState();
}

class _AddFoodLogSheetState extends State<_AddFoodLogSheet> {
  int _sourceType = 0; // 0 = Cooked In-House, 1 = Hotel / Outside Sourced

  final _dishCtrl = TextEditingController();
  final _qtyCtrl = TextEditingController();
  final _cookCtrl = TextEditingController();
  final _vendorCtrl = TextEditingController();
  final _costCtrl = TextEditingController();
  final _remarksCtrl = TextEditingController();

  String _mealType = 'Lunch';
  bool _isPurchased = true;
  bool _isSaving = false;

  final DateFormat _dateFmt = DateFormat('yyyy-MM-dd');

  @override
  void dispose() {
    _dishCtrl.dispose();
    _qtyCtrl.dispose();
    _cookCtrl.dispose();
    _vendorCtrl.dispose();
    _costCtrl.dispose();
    _remarksCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveEntry() async {
    final c = context.comfort;
    final dish = _dishCtrl.text.trim();
    final qty = _qtyCtrl.text.trim();
    if (dish.isEmpty) {
      AppToast.showSnackBar(context, const SnackBar(content: Text('Please enter food / dish name')));
      return;
    }
    if (qty.isEmpty) {
      AppToast.showSnackBar(context, const SnackBar(content: Text('Please enter portions / quantity')));
      return;
    }

    setState(() => _isSaving = true);
    try {
      final dateKey = _dateFmt.format(widget.defaultDate);
      final logId = 'food_log_${DateTime.now().millisecondsSinceEpoch}';
      final logData = <String, dynamic>{
        'id': logId,
        'branchId': LocalStorageService.sanitizeBranchId(widget.branchId),
        'dateKey': dateKey,
        'sourceType': _sourceType == 0 ? 'cooked' : 'outside',
        'dishName': dish,
        'quantity': qty,
        'mealType': _mealType,
        'remarks': _remarksCtrl.text.trim(),
        'loggedBy': widget.userName ?? 'Staff',
        'createdAt': DateTime.now().toIso8601String(),
        'synced': false,
      };

      if (_sourceType == 0) {
        logData['cookName'] = _cookCtrl.text.trim();
      } else {
        logData['vendorName'] = _vendorCtrl.text.trim();
        logData['isPurchased'] = _isPurchased;
        if (_isPurchased && _costCtrl.text.trim().isNotEmpty) {
          logData['cost'] = double.tryParse(_costCtrl.text.trim()) ?? _costCtrl.text.trim();
        }
      }

      final box = await LocalStorageService.openBoxSafe(LocalStorageService.dasterkhwaanFoodLogsBox);
      await box.put(logId, logData);

      // ── Enqueue for Cloud Sync (Offline-first idempotent sync) ─────
      await LocalStorageService.enqueueSync({
        'type': 'save_dasterkhwan_food_log',
        'entityId': logId,
        'branchId': LocalStorageService.sanitizeBranchId(widget.branchId),
        'dateKey': dateKey,
        'data': logData,
      });

      // ── Direct cloud write if online and branch valid ───────────────
      if (LocalStorageService.isValidBranchId(widget.branchId)) {
        try {
          final payload = Map<String, dynamic>.from(logData);
          payload['updatedAt'] = FieldValue.serverTimestamp();
          final parsedDate = DateTime.tryParse(logData['createdAt'].toString());
          if (parsedDate != null) {
            payload['timestamp'] = Timestamp.fromDate(parsedDate);
          }
          await FirebaseFirestore.instance
              .collection('branches')
              .doc(LocalStorageService.sanitizeBranchId(widget.branchId))
              .collection('dasterkhwaan_food_logs')
              .doc(logId)
              .set(payload, SetOptions(merge: true));

          logData['synced'] = true;
          logData['syncStatus'] = 'synced';
          await box.put(logId, logData);
        } catch (e, st) { logQuiet(e, st, 'food_log_screen#1'); }
      }

      // Trigger delta sync / server broadcast
      SyncService().triggerUpload(urgent: true);

      if (mounted) {
        Navigator.pop(context);
        AppToast.showSnackBar(context,
          SnackBar(
            content: const Text('✅ Food entry logged successfully!'),
            backgroundColor: c.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(content: Text('Error saving log: $e'), backgroundColor: c.danger));
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
                    child: Icon(Icons.restaurant_rounded, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Log Dasterkhwaan Food',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Record food prepared by cook or received from outside restaurant.',
                          style: TextStyle(fontSize: 12, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    icon: Icon(Icons.close_rounded, color: c.textSecondary),
                  ),
                ],
              ),
            ),

            // Form body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Source Selector Tabs
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: _sourceTab(0, 'Cooked In-House', Icons.local_fire_department_rounded),
                          ),
                          Expanded(
                            child: _sourceTab(1, 'Hotel / Outside', Icons.storefront_rounded),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // Meal Type Dropdown
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: GmwfSelect<String>(
                        label: 'Meal Type',
                        icon: Icons.access_time_rounded,
                        value: _mealType,
                        items: const [
                          GmwfSelectItem('Lunch', 'Lunch'),
                          GmwfSelectItem('Dinner', 'Dinner'),
                          GmwfSelectItem('Iftar', 'Iftar'),
                          GmwfSelectItem('Sehri', 'Sehri'),
                          GmwfSelectItem('Special Meal', 'Special Meal'),
                        ],
                        onChanged: (v) => setState(() => _mealType = v),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Dish Name
                    TextField(
                      controller: _dishCtrl,
                      decoration: _inputDeco('Dish / Food Name (e.g. Chicken Biryani)', Icons.restaurant_rounded),
                    ),
                    const SizedBox(height: 12),

                    // Quantity
                    TextField(
                      controller: _qtyCtrl,
                      decoration: _inputDeco('Quantity / Portions (e.g. 150 Plates, 2 Daigs)', Icons.scale_rounded),
                    ),
                    const SizedBox(height: 12),

                    // Specific fields based on source
                    if (_sourceType == 0) ...[
                      TextField(
                        controller: _cookCtrl,
                        decoration: _inputDeco('Cook / Chef Name', Icons.person_rounded),
                      ),
                    ] else ...[
                      TextField(
                        controller: _vendorCtrl,
                        decoration: _inputDeco('Hotel / Restaurant / Donor Name', Icons.storefront_rounded),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: ChoiceChip(
                              label: const Text('Purchased / Bought'),
                              selected: _isPurchased,
                              onSelected: (v) => setState(() => _isPurchased = true),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ChoiceChip(
                              label: const Text('Donated / Free'),
                              selected: !_isPurchased,
                              onSelected: (v) => setState(() => _isPurchased = false),
                            ),
                          ),
                        ],
                      ),
                      if (_isPurchased) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _costCtrl,
                          keyboardType: TextInputType.number,
                          decoration: _inputDeco('Total Bill Cost (PKR)', Icons.payments_outlined),
                        ),
                      ],
                    ],

                    const SizedBox(height: 12),
                    TextField(
                      controller: _remarksCtrl,
                      maxLines: 2,
                      decoration: _inputDeco('Remarks / Notes (Optional)', Icons.notes_rounded),
                    ),
                  ],
                ),
              ),
            ),

            // Footer actions
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: _isSaving ? null : _saveEntry,
                    child: _isSaving
                        ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                        : const Text('Save Food Log'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceTab(int index, String label, IconData icon) {
    final c = context.comfort;
    final active = _sourceType == index;
    final fg = active ? c.onBrand : c.textSecondary;
    return GestureDetector(
      onTap: () => setState(() => _sourceType = index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: active ? c.brand : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  InputDecoration _inputDeco(String label, IconData icon) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 18),
    );
  }
}
