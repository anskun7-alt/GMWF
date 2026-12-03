import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart'
    show AppEmptyState, GEmptyIllustration, GEmptyIllustrationKind, GText, Gsp;
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/local_storage_service.dart';
import '../../services/cloud/cloud_db.dart';
import '../../services/stock_floor.dart';
import '../../models/stock_item.dart';
import 'widgets/cook_dialog.dart';

class DasterkhwaanStock extends StatefulWidget {
  static const String routeName = '/dasterkhwaan-stock';
  final String? branchId;

  const DasterkhwaanStock({
    super.key,
    this.branchId,
  });

  @override
  State<DasterkhwaanStock> createState() => _DasterkhwaanStockState();
}

class _DasterkhwaanStockState extends State<DasterkhwaanStock> {
  String? _branchId;
  List<StockItem> _allStockItems = [];
  final TextEditingController _searchController = TextEditingController();
  bool _loading = true;
  int _viewMode = 0; // 0 = Stock Items, 1 = Audit & Deductions Log
  late final String _today = DateFormat('yyyy-MM-dd').format(DateTime.now());

  /// The item open in the right-hand panel (wide screens).
  String? _selectedItemId;

  @override
  void initState() {
    super.initState();
    _loadBranchAndStock();
  }

  Future<void> _loadBranchAndStock() async {
    if (widget.branchId != null && widget.branchId!.isNotEmpty && widget.branchId != 'all') {
      setState(() => _branchId = widget.branchId);
      await _loadStockItems();
      return;
    }

    // Check local Hive cache for user branch first (0 cloud reads)
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final u = box.get('user_data') ?? box.get('currentUser');
        if (u is Map) {
          final b = (u['branchId'] ?? u['branch'] ?? u['selectedBranchId'])?.toString();
          if (b != null && b.isNotEmpty && b != 'all') {
            setState(() => _branchId = b);
            await _loadStockItems();
            return;
          }
        }
        final cb = box.get('current_branch_id')?.toString();
        if (cb != null && cb.isNotEmpty && cb != 'all') {
          setState(() => _branchId = cb);
          await _loadStockItems();
          return;
        }
      }
    } catch (_) {}

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final branches =
        await FirebaseFirestore.instance.collection('branches').get();
    for (final branch in branches.docs) {
      final doc =
          await branch.reference.collection('users').doc(user.uid).get();
      if (doc.exists) {
        setState(() => _branchId = branch.id);
        await _loadStockItems();
        return;
      }
    }
  }

  Future<void> _loadStockItems() async {
    if (_branchId == null) return;
    setState(() => _loading = true);
    final QuerySnapshot<Map<String, dynamic>> snapshot;
    try {
      snapshot = await FirebaseFirestore.instance
          .collection('branches')
          .doc(_branchId)
          .collection('dasterkhwaan_stock')
          .orderBy('name')
          .get();
    } catch (_) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (!mounted) return;
    setState(() {
      _allStockItems =
          snapshot.docs.map((e) => StockItem.fromMap(e.data(), e.id)).toList();
      _loading = false;
    });
  }

  void _showAddItemDialog() {
    final formKey = GlobalKey<FormState>();
    final nameController = TextEditingController();
    String unit = 'kg';
    const units = [
      'kg','gram','liter','piece','packet','bundle','bunch','handi','plate'
    ];

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModal) {
          final c = context.comfort;
          return Padding(
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: c.brand.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8)),
                        child: Icon(Icons.add_box_rounded,
                            color: c.brand, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text("Add Charity Stock Item",
                            style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary)),
                      ),
                    ]),
                    const SizedBox(height: 20),
                    TextFormField(
                      controller: nameController,
                      decoration: _inputDeco(
                          label: "Item Name *",
                          icon: Icons.inventory_2_outlined),
                      textCapitalization: TextCapitalization.words,
                      validator: (v) =>
                          v?.trim().isEmpty ?? true ? "Required" : null,
                    ),
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: unit,
                      decoration:
                          _inputDeco(label: "Unit", icon: Icons.straighten),
                      items: units
                          .map((e) =>
                              DropdownMenuItem(value: e, child: Text(e)))
                          .toList(),
                      onChanged: (v) => setModal(() => unit = v!),
                    ),
                    const SizedBox(height: 24),
                    Row(children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text("Cancel"),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          onPressed: () async {
                            if (!formKey.currentState!.validate()) return;
                            final name = nameController.text.trim();
                            if (_allStockItems.any((i) => i.name == name)) {
                              _showSnack("Item already exists", isError: true);
                              return;
                            }
                            final ref = FirebaseFirestore.instance
                                .collection('branches')
                                .doc(_branchId)
                                .collection('dasterkhwaan_stock')
                                .doc(name);
                            await CloudDb.instance.ref(ref).set({
                              'name': name,
                              'quantity': 0.0,
                              'unit': unit,
                              'lastUpdated': FieldValue.serverTimestamp(),
                            });

                            // Log creation
                            await _writeAuditLog(
                              itemName: name,
                              changeType: 'received',
                              qtyChanged: 0.0,
                              prevQty: 0.0,
                              newQty: 0.0,
                              unit: unit,
                              notes: 'Item created in Dasterkhwaan Stock Registry',
                            );

                            if (context.mounted) Navigator.pop(context);
                            await _loadStockItems();
                            _showSnack("$name added to stock");
                          },
                          child: const Text("Add Item"),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showAdjustDialog(StockItem item, {required bool isIncrement}) {
    final formKey = GlobalKey<FormState>();
    final qtyController = TextEditingController(text: "1.0");
    final notesController = TextEditingController();
    
    // Default reason
    String reason = isIncrement ? 'received' : 'consumed';
    
    final Map<String, String> reasonLabels = isIncrement
        ? {
            'received': 'Stock Received / Purchased / Donated',
            'audit': 'Audit Adjustment (Count Correction)',
          }
        : {
            'consumed': 'Used in Kitchen (Meal Preparation)',
            'wasted': 'Spoiled / Wasted / Damaged Food',
            'expired': 'Expired Stock',
            'audit': 'Audit Adjustment / Discrepancy',
          };

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModal) {
          final c = context.comfort;
          final tone = isIncrement ? c.success : c.danger;
          return Padding(
            padding:
                EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              child: Form(
                key: formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: tone.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          isIncrement
                              ? Icons.add_circle_outline_rounded
                              : Icons.remove_circle_outline_rounded,
                          color: tone,
                          size: 18,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isIncrement ? "Add Stock / Received" : "Deduct / Record Usage & Waste",
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary),
                            ),
                            Text(item.name,
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 13)),
                          ],
                        ),
                      ),
                    ]),
                    const SizedBox(height: 14),

                    // Current stock indicator
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: c.warning.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.inventory_2_outlined, color: c.warning, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text("Current Stock Level",
                                style: TextStyle(
                                    color: c.textSecondary, fontSize: 13, fontWeight: FontWeight.w500)),
                          ),
                          Text(
                            "${item.quantity} ${item.unit}",
                            style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                                fontSize: 15),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    TextFormField(
                      controller: qtyController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: _inputDeco(
                          label: "Quantity (${item.unit}) *",
                          icon: Icons.scale_rounded),
                      validator: (v) {
                        final parsed = double.tryParse(v ?? '');
                        if (parsed == null || parsed <= 0) return "Must be > 0";
                        if (!isIncrement && parsed > item.quantity) {
                          return "Cannot exceed current stock (${item.quantity} ${item.unit})";
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 14),

                    DropdownButtonFormField<String>(
                      initialValue: reason,
                      isExpanded: true,
                      decoration: _inputDeco(
                          label: "Deduction / Stock Reason *",
                          icon: Icons.category_rounded),
                      items: reasonLabels.entries
                          .map((e) => DropdownMenuItem(
                                value: e.key,
                                child: Text(e.value,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13)),
                              ))
                          .toList(),
                      onChanged: (v) => setModal(() => reason = v!),
                    ),
                    const SizedBox(height: 14),

                    TextFormField(
                      controller: notesController,
                      decoration: _inputDeco(
                          label: "Audit Notes / Reason Details (Optional)",
                          icon: Icons.notes_rounded),
                      maxLines: 2,
                    ),
                    const SizedBox(height: 24),

                    Row(children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text("Cancel"),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: FilledButton(
                          style: isIncrement
                              ? null
                              : FilledButton.styleFrom(
                                  backgroundColor: c.danger,
                                  foregroundColor: c.onBrand,
                                ),
                          onPressed: () async {
                            if (!formKey.currentState!.validate()) return;
                            final qty = double.parse(qtyController.text);
                            final delta = isIncrement ? qty : -qty;
                            final notes = notesController.text.trim();

                            await _updateStockWithAudit(
                              item: item,
                              delta: delta,
                              reason: reason,
                              notes: notes,
                            );

                            if (context.mounted) Navigator.pop(context);
                            _showSnack(isIncrement
                                ? "Added $qty ${item.unit} to ${item.name}"
                                : "Deducted $qty ${item.unit} from ${item.name}");
                          },
                          child: Text(
                            isIncrement ? "Add Stock" : "Deduct & Record Log",
                          ),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _updateStockWithAudit({
    required StockItem item,
    required double delta,
    required String reason,
    required String notes,
  }) async {
    if (_branchId == null) return;

    final prevQty = item.quantity;
    final newQty = (prevQty + delta).clamp(0.0, 999999.0);

    final ref = FirebaseFirestore.instance
        .collection('branches')
        .doc(_branchId)
        .collection('dasterkhwaan_stock')
        .doc(item.name);

    // Increment, not the screen's copy + delta: the kitchen may have deducted ingredients
    // since this screen loaded, and writing a fixed number erased those deductions.
    await CloudDb.instance.ref(ref).update({
      'quantity': FieldValue.increment(delta),
      'lastUpdated': FieldValue.serverTimestamp(),
    });
    // Stock cannot go below 0.
    if (delta < 0) unawaited(StockFloor.repair(ref.path));

    await _writeAuditLog(
      itemName: item.name,
      changeType: reason,
      qtyChanged: delta,
      prevQty: prevQty,
      newQty: newQty,
      unit: item.unit,
      notes: notes,
    );

    await _loadStockItems();
  }

  Future<void> _writeAuditLog({
    required String itemName,
    required String changeType,
    required double qtyChanged,
    required double prevQty,
    required double newQty,
    required String unit,
    required String notes,
  }) async {
    if (_branchId == null) return;

    final user = FirebaseAuth.instance.currentUser;
    final auditUser = user?.email ?? user?.displayName ?? 'Kitchen Auditor';

    await CloudDb.instance
        .collection('branches')
        .doc(_branchId)
        .collection('dasterkhwaan_stock_logs')
        .add({
      'itemName': itemName,
      'changeType': changeType,
      'quantityChanged': qtyChanged,
      'previousQuantity': prevQty,
      'newQuantity': newQty,
      'unit': unit,
      'notes': notes,
      'auditedBy': auditUser,
      'timestamp': FieldValue.serverTimestamp(),
    });
  }

  void _showSnack(String msg, {bool isError = false}) {
    final c = context.comfort;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
            isError ? Icons.error_outline : Icons.check_circle_outline,
            color: c.onBrand,
            size: 18),
        const SizedBox(width: 10),
        Expanded(
            child: Text(msg,
                style: TextStyle(
                    fontWeight: FontWeight.w600, color: c.onBrand))),
      ]),
      backgroundColor: isError ? c.danger : c.success,
      behavior: SnackBarBehavior.floating,
      margin: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ));
  }

  InputDecoration _inputDeco(
      {required String label, required IconData icon}) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon, size: 20),
    );
  }

  // ── Status ────────────────────────────────────────────────────────────────

  /// Low stock is 2 units or fewer (the rule this screen always used).
  static bool _isLow(StockItem i) => i.quantity <= 2;

  static String _itemKey(StockItem i) => i.id.isEmpty ? i.name : i.id;

  (String, Color) _statusOf(StockItem i, GComfortColors c) {
    if (i.quantity <= 0) return ('Out of stock', c.danger);
    if (_isLow(i)) return ('Low', c.warning);
    return ('In stock', c.textSecondary);
  }

  void _openLogFood() {
    showFoodTypeChooser(
      context,
      allStockItems: _allStockItems,
      stockLoaded: !_loading,
      branchId: _branchId!,
      today: _today,
      onDone: _loadStockItems,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    // Filtered once per rebuild; the table sorts and pages it (cached there).
    final query = _searchController.text.toLowerCase();
    final filtered = query.isEmpty
        ? _allStockItems
        : _allStockItems
            .where((i) => i.name.toLowerCase().contains(query))
            .toList();

    final lowStock = _allStockItems.where(_isLow).length;
    final wide = OfficeErp.wide(context);
    final itemsTab = _viewMode == 0;

    StockItem? selected;
    if (itemsTab && _selectedItemId != null) {
      for (final i in _allStockItems) {
        if (_itemKey(i) == _selectedItemId) {
          selected = i;
          break;
        }
      }
    }

    // OfficeErpPage drops its own title row inside the executive shell (one
    // header rule) and keeps only the tabs and these actions in a slim row.
    final page = OfficeErpPage(
      title: 'Stock',
      subtitle:
          'Dasterkhwaan Food Inventory · Branch: ${_branchId ?? 'all'}',
      icon: Icons.volunteer_activism_rounded,
      breadcrumbs: const ['Dasterkhwaan'],
      actions: itemsTab
          ? [
              OutlinedButton.icon(
                onPressed: _openLogFood,
                icon: const Icon(Icons.soup_kitchen_rounded, size: 16),
                label: const Text('Log Food'),
              ),
              FilledButton.icon(
                onPressed: _showAddItemDialog,
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text('Add New Stock'),
              ),
            ]
          : const [],
      tabs: OfficeErpTabs(
        labels: const ['Stock Inventory', 'Audit & Deductions'],
        icons: const [Icons.inventory_2_rounded, Icons.history_rounded],
        counts: [_allStockItems.length, null],
        selected: _viewMode,
        onChanged: (i) => setState(() => _viewMode = i),
      ),
      stats: itemsTab
          ? OfficeErpStatStrip([
              OfficeErpStat(
                label: 'Items',
                value: '${_allStockItems.length}',
                icon: Icons.inventory_2_rounded,
              ),
              OfficeErpStat(
                label: 'Low stock',
                value: '$lowStock',
                caption: '≤ 2 units',
                icon: Icons.warning_amber_rounded,
                color: lowStock > 0 ? c.warning : c.textMuted,
              ),
            ])
          : null,
      banner: itemsTab && lowStock > 0
          ? Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: Gsp.sp3, vertical: Gsp.sp2),
              decoration: BoxDecoration(
                color: c.warning.withValues(alpha: 0.10),
                borderRadius: OfficeErp.radius,
                border: Border.all(color: c.warning.withValues(alpha: 0.35)),
              ),
              child: Row(children: [
                Icon(Icons.warning_amber_rounded, color: c.warning, size: 16),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Text(
                    "$lowStock items low on stock (≤ 2 units remaining). Replenish for Dasterkhwaan meals.",
                    style: GText.caption(c.textSecondary),
                  ),
                ),
              ]),
            )
          : null,
      child: itemsTab
          ? OfficeErpMasterDetail(
              master: _buildItemsCard(context, filtered, selected, wide),
              detail: (wide && selected != null)
                  ? _itemPanel(selected,
                      onClose: () => setState(() => _selectedItemId = null))
                  : null,
            )
          : _buildAuditLogs(context),
    );

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(child: page),
    );
  }

  // ── Stock items: toolbar + table ──────────────────────────────────────────

  Widget _buildItemsCard(BuildContext context, List<StockItem> filtered,
      StockItem? selected, bool wide) {
    final c = context.comfort;
    final updatedFmt = DateFormat('dd MMM, hh:mm a');

    Widget rowButton(
        {required IconData icon,
        required Color color,
        required String tooltip,
        required VoidCallback onTap}) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(icon, color: color),
        iconSize: 18,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      );
    }

    final Widget body;
    if (_loading) {
      body = Center(
        child: CircularProgressIndicator(color: c.brand, strokeWidth: 2),
      );
    } else {
      body = OfficeErpTable<StockItem>(
        rows: filtered,
        rowKey: _itemKey,
        selectedKey: selected == null ? null : _itemKey(selected),
        minWidth: 620,
        pageSizes: const [50, 100, 200],
        onRowTap: (item) {
          if (wide) {
            final key = _itemKey(item);
            setState(() =>
                _selectedItemId = key == _selectedItemId ? null : key);
          } else {
            OfficeErp.showDetail(
              context,
              (sheetCtx) => _itemPanel(item,
                  inSheet: true, onClose: () => Navigator.pop(sheetCtx)),
            );
          }
        },
        empty: Center(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const GEmptyIllustration(
                  GEmptyIllustrationKind.kitchen,
                  size: 148,
                  fallbackIcon: Icons.inventory_2_outlined,
                ),
                const SizedBox(height: 12),
                Text("No items found", style: GText.body2(c.textMuted)),
              ],
            ),
          ),
        ),
        columns: [
          OfficeErpColumn(
            label: 'Item',
            flex: 4,
            sortValue: (i) => i.name.toLowerCase(),
            cell: (i) => OfficeErpCell.primary(context, i.name),
          ),
          OfficeErpColumn(
            label: 'Quantity',
            flex: 2,
            numeric: true,
            sortValue: (i) => i.quantity,
            cell: (i) => OfficeErpCell.mono(context, '${i.quantity}'),
          ),
          OfficeErpColumn(
            label: 'Unit',
            flex: 2,
            sortValue: (i) => i.unit.toLowerCase(),
            cell: (i) => OfficeErpCell.text(context, i.unit),
          ),
          OfficeErpColumn(
            label: 'Status',
            flex: 2,
            sortValue: (i) => i.quantity <= 0 ? 0 : (_isLow(i) ? 1 : 2),
            cell: (i) {
              final s = _statusOf(i, c);
              return OfficeErpChip(s.$1, color: s.$2);
            },
          ),
          OfficeErpColumn(
            label: 'Updated',
            flex: 3,
            hideBelow: 760,
            sortValue: (i) => i.lastUpdated.millisecondsSinceEpoch,
            cell: (i) => OfficeErpCell.text(
                context, updatedFmt.format(i.lastUpdated.toDate()),
                muted: true),
          ),
          // The two actions the old card carried, one click away as before.
          OfficeErpColumn(
            label: '',
            width: 72,
            cell: (i) => Row(mainAxisSize: MainAxisSize.min, children: [
              rowButton(
                icon: Icons.add_rounded,
                color: c.success,
                tooltip: 'Add Stock / Received',
                onTap: () => _showAdjustDialog(i, isIncrement: true),
              ),
              const SizedBox(width: 4),
              rowButton(
                icon: Icons.remove_rounded,
                color: c.danger,
                tooltip: 'Deduct / Record Usage & Waste',
                onTap: () => _showAdjustDialog(i, isIncrement: false),
              ),
            ]),
          ),
        ],
      );
    }

    return OfficeErpCard(
      toolbar: OfficeErpToolbar(
        search: _searchController,
        searchHint: "Search food stock (e.g. Chawal, Aloo, Ghee)...",
        onSearch: (_) => setState(() {}),
      ),
      child: body,
    );
  }

  // ── Record panel (right-hand side; bottom sheet on narrow screens) ────────

  Widget _itemPanel(StockItem item,
      {required VoidCallback onClose, bool inSheet = false}) {
    final c = context.comfort;
    final s = _statusOf(item, c);

    void adjust(bool isIncrement) {
      // A sheet shows a copy of the item, so close it before the figure changes.
      if (inSheet) onClose();
      _showAdjustDialog(item, isIncrement: isIncrement);
    }

    return OfficeErpDetailPanel(
      title: item.name,
      subtitle: "${item.quantity} ${item.unit}",
      chips: [OfficeErpChip(s.$1, color: s.$2)],
      onClose: onClose,
      actions: [
        FilledButton.icon(
          onPressed: () => adjust(true),
          icon: const Icon(Icons.add_rounded, size: 16),
          label: const Text('Add Stock'),
        ),
        OutlinedButton.icon(
          onPressed: () => adjust(false),
          style: OutlinedButton.styleFrom(foregroundColor: c.danger),
          icon: const Icon(Icons.remove_rounded, size: 16),
          label: const Text('Deduct & Record Log'),
        ),
      ],
      children: [
        OfficeErpFacts(title: 'Stock', facts: [
          ('Item', item.name),
          ('Quantity', '${item.quantity}'),
          ('Unit', item.unit),
          ('Status', s.$1),
          (
            'Updated',
            DateFormat('dd MMM, hh:mm a').format(item.lastUpdated.toDate())
          ),
        ]),
      ],
    );
  }

  // ── Audit & deductions ────────────────────────────────────────────────────

  Widget _buildAuditLogs(BuildContext context) {
    if (_branchId == null) {
      return const OfficeErpCard(
        child: AppEmptyState(
          icon: Icons.history_rounded,
          title: "Select a branch to view audit logs",
          compact: true,
        ),
      );
    }
    return OfficeErpCard(child: _StockAuditTable(branchId: _branchId!));
  }
}

/// One line of the audit table, read once from the audit box.
class _AuditRow {
  const _AuditRow({
    required this.key,
    required this.itemName,
    required this.changeType,
    required this.qtyChanged,
    required this.unit,
    required this.notes,
    required this.auditedBy,
    required this.ts,
  });

  final String key;
  final String itemName;
  final String changeType;
  final double qtyChanged;
  final String unit;
  final String notes;
  final String auditedBy;
  final DateTime ts;
}

/// The latest 100 stock audit / deduction records of one branch. The audit box
/// is scanned and sorted only when the box changes (debounced) or the branch
/// changes, never on a plain rebuild.
class _StockAuditTable extends StatefulWidget {
  const _StockAuditTable({required this.branchId});
  final String branchId;

  @override
  State<_StockAuditTable> createState() => _StockAuditTableState();
}

class _StockAuditTableState extends State<_StockAuditTable> {
  late final DebouncedBoxListenable _listenable;
  List<_AuditRow> _rows = const [];
  final DateFormat _fmt = DateFormat('dd MMM yyyy, hh:mm a');

  @override
  void initState() {
    super.initState();
    _listenable = DebouncedBoxListenable.shared(
        Hive.box(LocalStorageService.auditLogsBox));
    _listenable.addListener(_onBoxChanged);
    _rows = _read();
  }

  @override
  void didUpdateWidget(covariant _StockAuditTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) _rows = _read();
  }

  @override
  void dispose() {
    _listenable.removeListener(_onBoxChanged);
    super.dispose();
  }

  void _onBoxChanged() {
    if (!mounted) return;
    setState(() => _rows = _read());
  }

  List<_AuditRow> _read() {
    final box = _listenable.value;
    final normBranch = widget.branchId.toLowerCase().trim();
    final List<Map<String, dynamic>> logs = [];
    for (final val in box.values) {
      if (val is! Map) continue;
      final m = Map<String, dynamic>.from(val);
      final mod = m['module']?.toString().toLowerCase();
      final b = (m['branchId'] ?? m['branchContext'])
          ?.toString()
          .toLowerCase()
          .trim();
      if (mod == 'dasterkhwaan' ||
          mod == 'dasterkhwan' ||
          m['entityType'] == 'stock') {
        if (b == null || b.isEmpty || b == 'all' || b == normBranch) {
          logs.add(m);
        }
      }
    }
    logs.sort((a, b) {
      final tA = a['timestamp']?.toString() ?? a['date']?.toString() ?? '';
      final tB = b['timestamp']?.toString() ?? b['date']?.toString() ?? '';
      return tB.compareTo(tA);
    });

    final rows = <_AuditRow>[];
    for (final data in logs.take(100)) {
      final dynamic rawTs =
          data['timestamp'] ?? data['date'] ?? data['createdAt'];
      DateTime ts = DateTime.now();
      if (rawTs is Timestamp) {
        ts = rawTs.toDate();
      } else if (rawTs is String) {
        ts = DateTime.tryParse(rawTs) ?? DateTime.now();
      } else if (rawTs is DateTime) {
        ts = rawTs;
      }
      final qty = data['quantityChanged'];
      rows.add(_AuditRow(
        key: '${rows.length}',
        itemName: (data['itemName'] ?? 'Item').toString(),
        changeType: (data['changeType'] ?? 'consumed').toString(),
        qtyChanged: qty is num ? qty.toDouble() : 0.0,
        unit: (data['unit'] ?? 'kg').toString(),
        notes: (data['notes'] ?? '').toString(),
        auditedBy: (data['auditedBy'] ?? 'Staff').toString(),
        ts: ts,
      ));
    }
    return rows;
  }

  (String, Color, IconData) _typeOf(String changeType, GComfortColors c) {
    switch (changeType) {
      case 'consumed':
        return ('Used in Kitchen', c.success, Icons.soup_kitchen_rounded);
      case 'wasted':
        return ('Spoiled / Wasted', c.danger, Icons.delete_outline_rounded);
      case 'expired':
        return ('Expired', c.warning, Icons.event_busy_rounded);
      case 'received':
        return ('Received / Added', c.info, Icons.add_circle_outline_rounded);
      default:
        return ('Audit Adjustment', c.textSecondary, Icons.rule_rounded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return OfficeErpTable<_AuditRow>(
      rows: _rows,
      rowKey: (r) => r.key,
      minWidth: 900,
      empty: const AppEmptyState(
        icon: Icons.history_rounded,
        title: "No stock audit or deduction records found",
        compact: true,
      ),
      columns: [
        OfficeErpColumn(
          label: 'Date',
          width: 160,
          sortValue: (r) => r.ts.millisecondsSinceEpoch,
          cell: (r) => OfficeErpCell.text(context, _fmt.format(r.ts)),
        ),
        OfficeErpColumn(
          label: 'Item',
          flex: 3,
          sortValue: (r) => r.itemName.toLowerCase(),
          cell: (r) => OfficeErpCell.primary(context, r.itemName),
        ),
        OfficeErpColumn(
          label: 'Type',
          flex: 3,
          sortValue: (r) => _typeOf(r.changeType, c).$1,
          cell: (r) {
            final t = _typeOf(r.changeType, c);
            return OfficeErpChip(t.$1, color: t.$2, icon: t.$3);
          },
        ),
        OfficeErpColumn(
          label: 'Changed',
          flex: 2,
          numeric: true,
          sortValue: (r) => r.qtyChanged,
          cell: (r) => OfficeErpCell.mono(
            context,
            "${r.qtyChanged > 0 ? '+' : ''}${r.qtyChanged} ${r.unit}",
            color: r.qtyChanged < 0 ? c.danger : c.success,
          ),
        ),
        OfficeErpColumn(
          label: 'Notes',
          flex: 4,
          cell: (r) => r.notes.isEmpty
              ? OfficeErpCell.text(context, '', muted: true)
              : Tooltip(
                  message: r.notes,
                  child: OfficeErpCell.text(context, r.notes),
                ),
        ),
        OfficeErpColumn(
          label: 'Audited by',
          flex: 3,
          sortValue: (r) => r.auditedBy.toLowerCase(),
          cell: (r) => OfficeErpCell.text(context, r.auditedBy, muted: true),
        ),
      ],
    );
  }
}
