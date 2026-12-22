// lib/pages/dispensary/dispensar/add_medicine_page.dart
//
// Redesigned "Add Medicine" screen (replacing the legacy Universal Proforma Sheet).
//
// Two user-selectable modes:
//   1. Guided  (default) — one medicine at a time in 3 clear steps: Find -> Quantity & Expiry -> Done.
//   2. Express — multi-medicine queue + rapid barcode scanning + bulk expiry + batch save.
//
// Write path:
//   Uses the EXACT existing StockActions / StockLedger / StockSync / StockCloud +
//   LocalStorageService.saveLocalInventoryLog + save_inventory_log sync queue path
//   so stock totals, batches, expiry alerts, low-stock counts, Medicine Ledger,
//   and Log/History tabs behave identically to before.

import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/services/stock/stock_open_requests.dart';
import 'package:gmwf/pages/dispensary/widgets/stock_open_requests_view.dart';
import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart' show Firebase;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import 'package:gmwf/design/design_system.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GEmptyIllustration, GEmptyIllustrationKind, GIcons;
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/services/stock/inventory_entry_checks.dart';
import 'package:gmwf/services/stock/expiry_rules.dart';
import 'package:gmwf/services/stock/stock_log.dart';
import 'package:gmwf/pages/dispensary/dispensar/inventory.dart';
import 'package:gmwf/pages/dispensary/dispensar/inventory_update.dart';
import 'package:gmwf/pages/dispensary/dispensar/repeat_add_confirm.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:gmwf/pages/request.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/services/add_medicine_mode_service.dart';
import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/proforma_branch_access.dart';
import 'package:gmwf/pages/dispensary/proforma_access/proforma_add_medicine_wizard.dart';
import 'package:gmwf/pages/dispensary/proforma_access/proforma_hidden_matches.dart';
import 'package:gmwf/pages/dispensary/widgets/delivery_details_dialog.dart';
import 'package:gmwf/pages/dispensary/widgets/medicine_icon_badge.dart';
import 'package:gmwf/pages/dispensary/widgets/stock_kpi_tile.dart';
import 'package:gmwf/services/stock/stock_actions.dart';
import 'package:gmwf/services/stock/stock_add_approval.dart';
import 'package:gmwf/services/stock/medicine_name_gate.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/utils/string_similarity_helper.dart';
import 'package:gmwf/widgets/app_back_button.dart';
import 'package:gmwf/widgets/blurred_dialog_observer.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/pages/dispensary/widgets/deleted_stock_prompt.dart';

class AddMedicinePage extends StatefulWidget {
  final String branchId;
  final bool isDispenser;
  final bool isAdmin;
  final bool isEmbedded;
  final VoidCallback? onBackToInventory;
  final VoidCallback? onOpenRegisterMedicine;

  const AddMedicinePage({
    super.key,
    required this.branchId,
    this.isDispenser = true,
    this.isAdmin = false,
    this.isEmbedded = false,
    this.onBackToInventory,
    this.onOpenRegisterMedicine,
  });

  @override
  State<AddMedicinePage> createState() => _AddMedicinePageState();
}

enum _GuidedStep { find, details, done }

class _ExpressItemDraft {
  final Map<String, dynamic> catalogItem;
  final String keyCode;
  final TextEditingController qtyController;
  DateTime? expiryDate;

  _ExpressItemDraft({
    required this.catalogItem,
    required this.keyCode,
    DateTime? initialExpiry,
  })  : qtyController = TextEditingController(),
        expiryDate = initialExpiry;

  int get quantity => int.tryParse(qtyController.text.trim()) ?? 0;

  void dispose() => qtyController.dispose();
}

class _SessionAddedRecord {
  final String barcode;
  final String name;
  final String dose;
  final String type;
  final int qtyAdded;
  final int previousStock;
  final int newStock;
  final String expiryDate;
  final DateTime addedAt;

  const _SessionAddedRecord({
    required this.barcode,
    required this.name,
    required this.dose,
    required this.type,
    required this.qtyAdded,
    required this.previousStock,
    required this.newStock,
    required this.expiryDate,
    required this.addedAt,
  });
}

class _CommitEntry {
  final Map<String, dynamic> catalogItem;
  final int qty;
  final DateTime? expiryDate;

  const _CommitEntry({
    required this.catalogItem,
    required this.qty,
    required this.expiryDate,
  });
}

class _AddMedicinePageState extends State<AddMedicinePage> {
  // ── Mode & First-run Preference ───────────────────────────────────────────
  AddMedicineMode _mode = AddMedicineMode.guided;
  bool _showFirstRunBanner = false;

  // ── Catalog & Live Stock State ────────────────────────────────────────────
  List<Map<String, dynamic>> _catalogItems = [];
  /// Proforma medicines HQ hid for this branch (shown only as "Request from HQ").
  List<Map<String, dynamic>> _hiddenCatalogItems = [];
  final Map<String, int> _inStockQuantities = {};
  // Catalogue items that already have a batch in this pool (even an empty one). Stock for
  // any other item opens a NEW batch, which needs an expiry month (user, 2026-12-07).
  final Set<String> _hasBatchKeys = {};
  // Batches of each medicine in this pool, and how many of them have no expiry yet:
  // an "expiry only" save must know which batch it changes.
  final Map<String, int> _batchCount = {};
  final Map<String, int> _undatedBatchCount = {};
  List<String> _availableTypes = const [
    'All',
    'Tablet',
    'Capsule',
    'Syrup',
    'Injection',
    'Nebulization',
    'Dressing Item',
    'Consumables',
  ];

  // ── Shared Search & Expandable Full List ──────────────────────────────────
  final TextEditingController _searchCtrl = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  bool _showFullList = true; // list visible at once, like Update Stock
  String _selectedTypeFilter = 'All';
  String _stockFilter = 'all'; // 'all' | 'in_stock' | 'out_of_stock'

  // ── Guided Mode State ─────────────────────────────────────────────────────
  _GuidedStep _guidedStep = _GuidedStep.find;
  Map<String, dynamic>? _guidedSelectedItem;
  final TextEditingController _guidedQtyCtrl = TextEditingController();
  final FocusNode _guidedQtyFocus = FocusNode();
  DateTime? _guidedExpiryDate;
  _SessionAddedRecord? _guidedLastResult;

  // ── Express Mode State (persists across mode toggles within the visit) ────
  final List<_ExpressItemDraft> _expressList = [];
  bool _expressShowDone = false;
  List<_SessionAddedRecord> _expressLastResults = [];
  DateTime? _expressBulkExpiry;
  // Same quantity for every item on the list (e.g. 20 or 200), like the bulk expiry.
  int? _expressBulkQty;
  final TextEditingController _expressBulkQtyCtrl = TextEditingController();

  // ── Session History & Saving Flag ─────────────────────────────────────────
  final List<_SessionAddedRecord> _sessionAdded = [];
  bool _isSaving = false;

  // ── Reactive Subscriptions ────────────────────────────────────────────────
  Timer? _stockDebounce;
  ValueListenable<Box>? _stockListenable;
  StreamSubscription<Map<String, dynamic>>? _realtimeSub;

  static const List<String> _preferredTypeOrder = [
    'Tablet',
    'Capsule',
    'Syrup',
    'Injection',
    'Nebulization',
    'Dressing Item',
    'Consumables',
    'Infusion',
    'Cannula',
    'Syringe',
    'Drip Set',
    'Others',
  ];

  // ── Role & Permission Helpers ─────────────────────────────────────────────
  Map<String, dynamic> _getUserData() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ??
            Hive.box('app_settings').get('currentUser');
        if (uData is Map) return Map<String, dynamic>.from(uData);
      }
    } catch (_) {}
    return {};
  }

  /// Chairman / HQ Manager / Admin can edit, delete, and audit catalog entries.
  bool get _canManageCatalog {
    if (widget.isDispenser && !widget.isAdmin) return false;
    final uData = _getUserData();
    final role = (uData['role'] ?? uData['userRole'] ?? uData['roleType'] ?? '')
        .toString()
        .toLowerCase()
        .trim();
    if (role.contains('dispenser') ||
        role.contains('dispensary') ||
        role.contains('doctor') ||
        role.contains('pharmacist') ||
        role.contains('receptionist')) {
      if (!role.contains('admin') &&
          !role.contains('chairman') &&
          !role.contains('hq') &&
          !role.contains('manager') &&
          !role.contains('super')) {
        return false;
      }
    }
    return widget.isAdmin ||
        role.contains('admin') ||
        role.contains('chairman') ||
        role.contains('hq') ||
        role.contains('manager') ||
        role.contains('super');
  }

  /// Respects the exact existing "Register Medicine" role gating:
  /// Dispensers and doctors can restock but must NOT see "Register new medicine".
  bool get _canRegisterMedicine {
    if (widget.isDispenser && !widget.isAdmin) return false;
    if (widget.isAdmin) return true;
    final uData = _getUserData();
    if (uData.isEmpty) return false;
    return InventoryPage.canRegisterMedicineFromRole(uData);
  }

  /// Follows the theme actually shown, so per-form colours pick their dark set.
  bool get _isDark {
    if (!mounted) return false;
    return Theme.of(context).brightness == Brightness.dark;
  }

  // ── Lifecycle ─────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    _mode = AddMedicineModeService.getPreferredMode();
    _showFirstRunBanner = AddMedicineModeService.shouldShowFirstRunPrompt();

    _ensurePickedBranch();
    _loadCatalogAndStock();
    _searchCtrl.addListener(_onSearchChanged);
    _guidedQtyCtrl.addListener(_onGuidedInputChanged);

    if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
      _stockListenable = Hive.box(LocalStorageService.stockBox).listenable()
        ..addListener(_debouncedReload);
    } else {
      LocalStorageService.ensureBoxOpen(LocalStorageService.stockBox).then((box) {
        if (mounted && box.isOpen) {
          _stockListenable = box.listenable()..addListener(_debouncedReload);
          _loadCatalogAndStock();
        }
      });
    }

    _realtimeSub = RealtimeManager().messageStream.listen((event) {
      final type = event['event_type'] as String?;
      // Legacy 'proforma' LAN event names preserved for cross-version sync.
      if (type == RealtimeEvents.saveProformaItem ||
          type == 'save_proforma_item' ||
          type == RealtimeEvents.proformaItemUpdated ||
          type == 'proforma_item_updated') {
        if (mounted) _loadCatalogAndStock();
      }
    });

    ProformaBranchAccess.revision.addListener(_debouncedReload);
    // "New stock needs approval" switched in Branches management: the buttons change at once.
    BranchDeskSettings.revision.addListener(_onDeskSettingsChanged);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusSearch();
    });
  }

  @override
  void dispose() {
    _realtimeSub?.cancel();
    ProformaBranchAccess.revision.removeListener(_debouncedReload);
    BranchDeskSettings.revision.removeListener(_onDeskSettingsChanged);
    _stockDebounce?.cancel();
    _expressBulkQtyCtrl.dispose();
    try {
      _stockListenable?.removeListener(_debouncedReload);
      _stockListenable = null;
    } catch (_) {}
    _searchCtrl.removeListener(_onSearchChanged);
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _guidedQtyCtrl.removeListener(_onGuidedInputChanged);
    _guidedQtyCtrl.dispose();
    _guidedQtyFocus.dispose();
    for (final draft in _expressList) {
      draft.dispose();
    }
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  void _onGuidedInputChanged() {
    if (mounted) setState(() {});
  }

  void _focusSearch() {
    if (!mounted) return;
    if ((_mode == AddMedicineMode.guided && _guidedStep == _GuidedStep.find) ||
        (_mode == AddMedicineMode.express && !_expressShowDone)) {
      _searchFocusNode.requestFocus();
    }
  }

  void _debouncedReload() {
    _stockDebounce?.cancel();
    _stockDebounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _loadCatalogAndStock();
    });
  }

  // ── Branch & Pool Helpers ─────────────────────────────────────────────────
  String _resolvedBranch() => _resolveBranchFor(widget.branchId);

  static bool _isWildBranch(String b) {
    final low = b.trim().toLowerCase();
    return low.isEmpty ||
        low == 'default' ||
        low == 'all' ||
        low == 'global' ||
        low == 'hq' ||
        low == 'unknown' ||
        low == 'null';
  }

  String _resolveBranchFor(String requested) {
    // Branch lock (user, 2026-12-04): non-HQ users only add stock to their own branch.
    var b = BranchLock.scopeBranch(requested).trim();
    if (_isWildBranch(b)) {
      // "All Branches" in the top bar (HQ): the branch picked on this page, never a
      // silent fallback to the user's own branch.
      final picked = _pickedBranch;
      if (BranchLock.canPickOtherBranches() && picked != null && picked.isNotEmpty) return picked;
      b = LocalStorageService.getActiveBranchId() ?? 'karachi';
    }
    return b;
  }

  /// Branch picked on this page while the top bar says "All Branches" (HQ only).
  String? _pickedBranch;

  /// True when the top bar has no single branch and the user may add stock to any branch:
  /// the header then shows the "Adding stock to:" picker.
  bool get _showBranchPicker =>
      BranchLock.canPickOtherBranches() &&
      _isWildBranch(BranchLock.scopeBranch(widget.branchId)) &&
      _pickableBranches().isNotEmpty;

  /// Real branches (no all / global / hq / unknown), names from the branch directory.
  List<MapEntry<String, String>> _pickableBranches() {
    final out = <MapEntry<String, String>>[];
    final seen = <String>{};
    for (final b in LocalStorageService.getLocalBranchesList()) {
      final id = (b['id'] ?? '').toString().trim();
      if (_isWildBranch(id) || !seen.add(id.toLowerCase())) continue;
      out.add(MapEntry(id, LocalStorageService.getBranchName(id)));
    }
    out.sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return out;
  }

  /// Default for the picker: the user's own branch when it is in the list, else the first.
  void _ensurePickedBranch() {
    if (!BranchLock.canPickOtherBranches() || !_isWildBranch(BranchLock.scopeBranch(widget.branchId))) return;
    final options = _pickableBranches();
    if (options.isEmpty) return;
    bool listed(String? id) => id != null && options.any((o) => o.key.toLowerCase() == id.toLowerCase());
    if (listed(_pickedBranch)) return;
    final own = LocalStorageService.getActiveBranchId();
    _pickedBranch = listed(own)
        ? options.firstWhere((o) => o.key.toLowerCase() == own!.toLowerCase()).key
        : options.first.key;
  }

  bool get _hasUnsavedWork =>
      _expressList.isNotEmpty || (_guidedStep == _GuidedStep.details && _guidedSelectedItem != null);

  /// Drops the express list and the guided selection (they belong to the old branch).
  void _resetWorkForBranchChange() {
    for (final d in _expressList) {
      d.dispose();
    }
    _expressList.clear();
    _expressBulkExpiry = null;
    _expressBulkQty = null;
    _expressBulkQtyCtrl.clear();
    _expressShowDone = false;
    _guidedSelectedItem = null;
    _guidedQtyCtrl.clear();
    _guidedExpiryDate = null;
    _guidedStep = _GuidedStep.find;
  }

  Future<void> _onPickBranch(String? next) async {
    if (next == null || next == _pickedBranch || _isSaving) return;
    if (_hasUnsavedWork) {
      final count = _expressList.length;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => _AddMedDialogShell(
          icon: GIcons.branch,
          tone: ctx.comfort.warning,
          title: 'Change branch?',
          subtitle: 'Adding stock to ${LocalStorageService.getBranchName(next)}',
          body: Text(
            count > 0
                ? 'Your list of $count medicine${count == 1 ? '' : 's'} has not been added yet. '
                    'It will be cleared, because it was made for ${LocalStorageService.getBranchName(_pickedBranch ?? '')}.'
                : 'The medicine you selected will be cleared, because it was picked for '
                    '${LocalStorageService.getBranchName(_pickedBranch ?? '')}.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep current branch')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear and change')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _resetWorkForBranchChange();
      _pickedBranch = next;
    });
    _loadCatalogAndStock();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
  }

  @override
  void didUpdateWidget(covariant AddMedicinePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId == widget.branchId) return;
    final before = _resolveBranchFor(oldWidget.branchId);
    _ensurePickedBranch();
    final after = _resolvedBranch();
    if (before.toLowerCase() != after.toLowerCase() && _hasUnsavedWork) {
      // The list was made for the old branch; it must not be added to the new one.
      _resetWorkForBranchChange();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        AppToast.showSnackBar(
          context,
          SnackBar(content: Text('Branch changed to ${LocalStorageService.getBranchName(after)}: your list was cleared.')),
        );
      });
    }
    _loadCatalogAndStock();
  }

  StockPool? _stockPool(String branch) => StockPool.of(
        branch,
        CampSessionService.getActiveCamp(branch),
        fallbackCamp: CampSessionService.getActiveCamp(branch),
      );

  // ── Catalog & Stock Loading ───────────────────────────────────────────────
  void _loadCatalogAndStock() {
    // Legacy MasterProformaService reads from local Hive box `master_proforma_catalog`.
    // Only the medicines HQ shows for this branch (ProformaBranchAccess); the hidden ones are
    // kept aside so a search can offer "Request from HQ".
    final all = MasterProformaService.getAllProformaItems();
    final branchForList = _resolvedBranch();
    final campForList = _stockPool(branchForList)?.camp;
    final list = ProformaBranchAccess.visibleItems(all, branchForList, camp: campForList);
    _hiddenCatalogItems = ProformaBranchAccess.hiddenItems(all, branchForList, camp: campForList);
    final List<Map<String, dynamic>> existingStock = [];
    try {
      final pool = _stockPool(_resolvedBranch());
      if (pool != null) {
        for (final rec in StockReader.batches(pool)) {
          if (rec['status'] == 'deleted') continue;
          existingStock.add(Map<String, dynamic>.from(rec));
        }
      }
    } catch (_) {}

    final nextStockMap = <String, int>{};
    final nextHasBatch = <String>{};
    final nextBatchCount = <String, int>{};
    final nextUndatedCount = <String, int>{};
    final presentTypes = <String>{};

    for (final item in list) {
      final code = _itemKey(item);
      final name = (item['name'] as String? ?? '').trim().toLowerCase();
      final formula = (item['formula'] as String? ?? name).trim().toLowerCase();
      final type = (item['type'] as String? ?? 'Tablet').trim();
      final typeLower = type.toLowerCase();
      final dose = (item['dose'] as String? ?? '').trim().toLowerCase();
      final cleanCode = code.trim().toLowerCase();
      if (type.isNotEmpty) presentTypes.add(type);

      int inStockQty = 0;
      for (final stockItem in existingStock) {
        final sName = (stockItem['name'] as String? ?? '').trim().toLowerCase();
        final sFormula = (stockItem['formula'] as String? ?? sName).trim().toLowerCase();
        final sType = (stockItem['type'] as String? ?? '').trim().toLowerCase();
        final sDose = (stockItem['dose'] as String? ?? '').trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
        final sBarcode = (stockItem['code'] as String? ?? stockItem['barcode'] as String? ?? '').trim().toLowerCase();

        bool isMatch = false;
        if (cleanCode.isNotEmpty && sBarcode.isNotEmpty && cleanCode == sBarcode) {
          isMatch = true;
        } else if ((sFormula == formula ||
                sName == name ||
                sFormula == name ||
                sName == formula) &&
            sType == typeLower &&
            (dose.isEmpty || sDose == dose.replaceAll(RegExp(r'\s+'), ''))) {
          isMatch = true;
        }

        if (isMatch) {
          nextHasBatch.add(code);
          nextBatchCount[code] = (nextBatchCount[code] ?? 0) + 1;
          if (InventoryEntryChecks.hasNoExpiry(stockItem['expiryDate'])) {
            nextUndatedCount[code] = (nextUndatedCount[code] ?? 0) + 1;
          }
          final q = (stockItem['quantity'] as num?)?.toInt() ?? 0;
          if (q > 0) inStockQty += q;
        }
      }

      if (inStockQty > 0) {
        nextStockMap[code] = inStockQty;
      }
    }

    final orderedTypes = <String>['All'];
    for (final t in _preferredTypeOrder) {
      if (presentTypes.contains(t) ||
          const {
            'Tablet',
            'Capsule',
            'Syrup',
            'Injection',
            'Nebulization',
            'Dressing Item',
            'Consumables',
          }.contains(t)) {
        orderedTypes.add(t);
      }
    }
    for (final t in presentTypes) {
      if (!orderedTypes.contains(t)) orderedTypes.add(t);
    }

    if (!mounted) return;
    setState(() {
      _catalogItems = list;
      _inStockQuantities
        ..clear()
        ..addAll(nextStockMap);
      _hasBatchKeys
        ..clear()
        ..addAll(nextHasBatch);
      _batchCount
        ..clear()
        ..addAll(nextBatchCount);
      _undatedBatchCount
        ..clear()
        ..addAll(nextUndatedCount);
      _availableTypes = orderedTypes;
      if (!_availableTypes.contains(_selectedTypeFilter)) {
        _selectedTypeFilter = 'All';
      }
    });
  }

  // ── Item Display & Search Helpers ─────────────────────────────────────────
  String _itemKey(Map<String, dynamic> item) =>
      (item['code'] ?? item['barcode'] ?? item['rollNo'] ?? item['name'] ?? 'MED').toString().trim();

  String _itemBarcode(Map<String, dynamic> item) {
    final raw = (item['barcode'] ?? item['rollNo'] ?? '').toString().trim();
    final norm = MasterProformaService.normalizeProformaBarcode(raw);
    if (norm != null) return norm;
    if (raw.isNotEmpty) return raw;
    return '---';
  }

  String _itemName(Map<String, dynamic> item) {
    final f = (item['formula'] ?? '').toString().trim();
    final n = (item['name'] ?? '').toString().trim();
    return f.isNotEmpty ? f : (n.isNotEmpty ? n : 'Unknown Medicine');
  }

  /// The dispenser of this branch / camp sees barcodes, not medicine names (user,
  /// 2026-12-09; HQ / the Chairman set it in Branches management › Medicines).
  bool get _hideNames {
    final branch = _resolvedBranch();
    return MedicineNameGate.hidesNames(branch, camp: _stockPool(branch)?.camp);
  }

  /// What the screen shows for a medicine: [_itemName], or its barcode (TAB-001) while
  /// names are hidden. Display only: storage, logs and matching keep [_itemName].
  String _shownName(Map<String, dynamic> item, {bool? hide}) =>
      MedicineNameGate.label(hide: hide ?? _hideNames, name: _itemName(item), barcode: _itemBarcode(item), type: _itemType(item));

  String _itemDose(Map<String, dynamic> item) => (item['dose'] ?? '').toString().trim();

  String _itemType(Map<String, dynamic> item) {
    final t = (item['type'] ?? 'Tablet').toString().trim();
    return t.isEmpty ? 'Tablet' : t;
  }

  int _currentStockFor(Map<String, dynamic> item) => _inStockQuantities[_itemKey(item)] ?? 0;

  /// The note to show when [qty] of [item] would open a NEW batch without an expiry month,
  /// or null when the add may go ahead (an expiry is chosen, or the stock tops up a batch
  /// that is already here).
  ///
  /// Also blocks an "expiry only" save (expiry, no quantity) when the app cannot tell which
  /// batch it would change (several dated batches) or there is no batch at all.
  String? _newBatchExpiryNote(Map<String, dynamic> item, int qty, DateTime? expiry) {
    if (qty <= 0) {
      if (expiry == null) return null;
      final k = _itemKey(item);
      return InventoryEntryChecks.expiryOnlyError(
        batchCount: _batchCount[k] ?? 0,
        undatedCount: _undatedBatchCount[k] ?? 0,
      );
    }
    // Expiry is always required when adding stock (both new batches and restocks).
    return InventoryEntryChecks.newBatchExpiryError(
      expiry,
      opensNewBatch: true,
    );
  }

  /// Exact barcode / packBarcode / legacy code match used when a barcode scanner hits Enter.
  Map<String, dynamic>? _findExactBarcodeMatch(String rawQuery) {
    final q = rawQuery.trim();
    if (q.isEmpty) return null;
    final lower = q.toLowerCase();
    final normBar = MasterProformaService.parseBarcodeQuery(q); // 001, TAB-001, tab 001

    for (final item in _catalogItems) {
      final itemBar = MasterProformaService.normalizeProformaBarcode(
        (item['barcode'] ?? item['rollNo'] ?? '').toString(),
      );
      if (normBar != null && itemBar != null && itemBar == normBar) {
        return item;
      }
      final pack = (item['packBarcode'] ?? '').toString().trim().toLowerCase();
      if (pack.isNotEmpty && pack == lower) {
        return item;
      }
      final legacyCode = (item['code'] ?? item['itemCode'] ?? '').toString().trim().toLowerCase();
      if (legacyCode.isNotEmpty && legacyCode == lower) {
        return item;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _searchCatalog({required bool applyTypeFilter, bool applyStockFilter = true, int? limit}) {
    final query = _searchCtrl.text.trim().toLowerCase();
    final queryNum = int.tryParse(query);
    final normQueryBar = MasterProformaService.parseBarcodeQuery(query); // 001, TAB-001, tab 001

    bool matchesType(Map<String, dynamic> item) {
      if (!applyTypeFilter || _selectedTypeFilter == 'All') return true;
      final t = _itemType(item);
      if (t == _selectedTypeFilter) return true;
      if (_selectedTypeFilter == 'Infusion' && (t == 'Infusion' || t == 'Drip')) return true;
      return false;
    }

    bool matchesStock(Map<String, dynamic> item) {
      if (!applyStockFilter || _stockFilter == 'all') return true;
      final hasStock = _currentStockFor(item) > 0;
      return _stockFilter == 'in_stock' ? hasStock : !hasStock;
    }

    // While names are hidden a typed NAME finds nothing (barcodes still do).
    final hide = _hideNames;
    bool nameHidden(Map<String, dynamic> item) => MedicineNameGate.isHidden(item, hide: hide);

    var matches = _catalogItems.where((item) {
      if (!matchesType(item)) return false;
      if (!matchesStock(item)) return false;
      if (query.isEmpty) return true;

      final name = (item['name'] ?? '').toString().toLowerCase();
      final formula = (item['formula'] ?? '').toString().toLowerCase();
      final dose = (item['dose'] ?? '').toString().toLowerCase();
      final barcode = (item['barcode'] ?? '').toString().toLowerCase();
      final rollNo = (item['rollNo'] ?? '').toString().toLowerCase();
      final packBarcode = (item['packBarcode'] ?? '').toString().toLowerCase();
      final legacyCode = (item['code'] ?? item['itemCode'] ?? '').toString().toLowerCase();

      bool barMatch = barcode.contains(query) || rollNo.contains(query) || packBarcode.contains(query);
      if (!barMatch && normQueryBar != null) {
        final normItemBar = MasterProformaService.normalizeProformaBarcode(
          (item['barcode'] ?? item['rollNo'] ?? '').toString(),
        );
        if (normItemBar == normQueryBar) barMatch = true;
      }
      if (!barMatch && queryNum != null) {
        final rNum = int.tryParse(rollNo);
        final bNum = int.tryParse(barcode);
        if ((rNum != null && rNum == queryNum) || (bNum != null && bNum == queryNum)) {
          barMatch = true;
        }
      }

      if (barMatch) return true;
      if (nameHidden(item)) return false;
      return name.contains(query) ||
          formula.contains(query) ||
          dose.contains(query) ||
          legacyCode.contains(query);
    }).toList();

    if (matches.isEmpty && query.length >= 3) {
      matches = _catalogItems.where((item) {
        if (!matchesType(item)) return false;
        if (!matchesStock(item)) return false;
        if (nameHidden(item)) return false;
        final name = (item['name'] ?? '').toString().toLowerCase();
        final formula = (item['formula'] ?? '').toString().toLowerCase();
        final simName = StringSimilarityHelper.calculateSimilarity(query, name);
        final simForm = StringSimilarityHelper.calculateSimilarity(query, formula);
        return simName >= 0.55 || simForm >= 0.55;
      }).toList();
    }

    // Rank exact barcode / prefix name hits first when searching.
    if (query.isNotEmpty) {
      matches.sort((a, b) {
        int score(Map<String, dynamic> it) {
          final bar = _itemBarcode(it).toLowerCase();
          final n = _itemName(it).toLowerCase();
          if (normQueryBar != null && bar == normQueryBar) return 0;
          if (bar == query) return 0;
          if (n.startsWith(query)) return 1;
          if (bar.startsWith(query)) return 2;
          return 3;
        }

        final sCmp = score(a).compareTo(score(b));
        if (sCmp != 0) return sCmp;
        return _itemName(a).toLowerCase().compareTo(_itemName(b).toLowerCase());
      });
    }

    if (limit != null && matches.length > limit) {
      return matches.sublist(0, limit);
    }
    return matches;
  }

  // ── Date Helpers & Validation ─────────────────────────────────────────────
  DateTime _todayDateOnly() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// True when the expiry is NOT accepted: in the past OR in the current month
  /// (user rule 2026-11-21: expiry must be after this month).
  bool _isPastDate(DateTime? d) {
    if (d == null) return false;
    return !isExpiryAcceptable(d);
  }

  /// Expiry is month + year only; the day is always 01 (user rule 2026-11-21).
  DateTime _addMonths(int months) {
    final now = DateTime.now();
    return DateTime(now.year, now.month + months, 1);
  }

  String _formatDisplayDate(DateTime d) => DateFormat('MMM yyyy').format(d);

  /// The one stored form of an expiry: "01-MM-yyyy" (ExpiryFormat).
  String _formatStorageDate(DateTime d) => ExpiryFormat.toStored(d);

  /// Stored expiry (any stored form) shown as month + year ("Dec 2027"); anything else as is.
  String _shownExpiry(String stored) {
    final d = ExpiryFormat.parseMonth(stored);
    return d == null ? stored : _formatDisplayDate(d);
  }

  Future<DateTime?> _openExpiryPicker({DateTime? initialDate}) async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month + 1, 1);
    var init = initialDate ?? DateTime(now.year + 1, now.month, 1);
    if (init.isBefore(first)) init = first;
    // The app's own date picker (month + year lists, day-first). Only months after the
    // current one can be picked; the chosen day is replaced by 01.
    // Month and year only (user, 2026-12-07): the app's month picker; no day to pick.
    return showGmwfMonthPicker(
      context,
      initial: init,
      first: first,
      last: DateTime(now.year + 15, 12),
      title: 'Expiry month',
    );
  }

  // ── Mode Switching & Navigation ───────────────────────────────────────────
  Future<void> _switchMode(AddMedicineMode next) async {
    if (_mode == next && !_showFirstRunBanner) return;
    setState(() {
      _mode = next;
      _showFirstRunBanner = false;
    });
    await AddMedicineModeService.setPreferredMode(
      next,
      branchId: _resolvedBranch(),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
  }

  Future<void> _dismissFirstRun() async {
    setState(() => _showFirstRunBanner = false);
    await AddMedicineModeService.dismissFirstRunPrompt();
  }

  void _goBackToInventory() {
    if (widget.isEmbedded && widget.onBackToInventory != null) {
      widget.onBackToInventory!.call();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(true);
    }
  }

  Future<void> _openRegisterNewMedicine() async {
    if (!_canRegisterMedicine) return;
    // New medicines are added only through the Proforma per branch wizard (user, 2026-12-02):
    // one path, synced to every branch.
    if (ProformaBranchAccess.canManage(null)) {
      final added = await showProformaAddMedicineWizard(
        context,
        branchId: _resolvedBranch(),
        initialName: _searchCtrl.text.trim(),
      );
      if (mounted && added != null) _loadCatalogAndStock();
      return;
    }
    if (widget.onOpenRegisterMedicine != null) {
      widget.onOpenRegisterMedicine!.call();
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => InventoryUpdatePage(
          branchId: _resolvedBranch(),
          isAdmin: widget.isAdmin,
          isDispenser: widget.isDispenser,
          showMode: 2,
        ),
      ),
    );
    if (mounted) _loadCatalogAndStock();
  }

  // ── Stock month (month-wise ledger) ───────────────────────────────────────
  /// Month ("yyyy-MM") the stock being added is booked under in the month-wise ledger.
  /// null = automatic (the month it is entered in). Same choice as Update Stock's dialog;
  /// it stays for this visit so a whole monthly batch goes under one month.
  String? _bookMonth;

  /// [showLabel] false = the dropdown alone (the express settings card has its own
  /// "Stock month" row label). Same options and the same value either way.
  Widget _bookMonthPicker(GComfortColors c, {bool showLabel = true}) {
    final now = DateTime.now();
    final options = <String?>[
      null,
      for (var i = 1; i <= 11; i++) DateFormat('yyyy-MM').format(DateTime(now.year, now.month - i)),
    ];
    String label(String? m) {
      if (m == null) return 'Automatic — ${DateFormat('MMMM yyyy').format(now)}';
      final p = m.split('-');
      return DateFormat('MMMM yyyy').format(DateTime(int.parse(p[0]), int.parse(p[1])));
    }

    final dropdown = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 280),
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: OfficeErp.radius,
          border: Border.all(color: _bookMonth == null ? c.borderStrong : c.brand),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String?>(
            value: _bookMonth,
            isExpanded: true,
            isDense: true,
            dropdownColor: c.surface,
            icon: Icon(GIcons.calendar, size: 16, color: c.brand),
            style: GText.body2Bold(c.textPrimary),
            items: [
              for (final m in options)
                DropdownMenuItem<String?>(value: m, child: Text(label(m), maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: _isSaving ? null : (v) => setState(() => _bookMonth = v),
          ),
        ),
      ),
    );

    if (!showLabel) {
      return Align(alignment: AlignmentDirectional.centerStart, child: dropdown);
    }
    return Row(
      children: [
        Text('Stock month:', style: GText.body2Bold(c.textPrimary)),
        const SizedBox(width: Gsp.sp3),
        Flexible(child: dropdown),
      ],
    );
  }

  // ── Guided Actions ────────────────────────────────────────────────────────
  void _selectForGuided(Map<String, dynamic> item) {
    setState(() {
      _guidedSelectedItem = item;
      _guidedQtyCtrl.clear();
      _guidedExpiryDate = null;
      _guidedStep = _GuidedStep.details;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _guidedQtyFocus.requestFocus();
    });
  }

  void _resetGuidedToFind() {
    setState(() {
      _guidedSelectedItem = null;
      _guidedQtyCtrl.clear();
      _guidedExpiryDate = null;
      _guidedStep = _GuidedStep.find;
      _searchCtrl.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
  }

  void _adjustGuidedQty(int delta) {
    final cur = int.tryParse(_guidedQtyCtrl.text.trim()) ?? 0;
    final next = cur + delta;
    setState(() {
      if (next <= 0) {
        _guidedQtyCtrl.clear();
      } else {
        _guidedQtyCtrl.text = '$next';
        _guidedQtyCtrl.selection = TextSelection.collapsed(offset: _guidedQtyCtrl.text.length);
      }
    });
  }

  Future<void> _submitGuided() async {
    final item = _guidedSelectedItem;
    if (item == null || _isSaving) return;
    final qty = int.tryParse(_guidedQtyCtrl.text.trim()) ?? 0;
    final exp = _guidedExpiryDate;

    if (qty <= 0 && exp == null) return;
    if (_isPastDate(exp)) return;

    final results = await _commitEntries([
      _CommitEntry(catalogItem: item, qty: qty, expiryDate: exp),
    ]);
    if (!mounted) return;
    // Sent for approval: nothing was added, so back to the search for the next medicine.
    if (_lastSentForApproval > 0) {
      _resetGuidedToFind();
      return;
    }
    if (results == null || results.isEmpty) return;

    setState(() {
      _guidedLastResult = results.first;
      _guidedStep = _GuidedStep.done;
    });
  }

  // ── Express Actions ───────────────────────────────────────────────────────
  bool _isInExpressList(Map<String, dynamic> item) {
    final key = _itemKey(item);
    return _expressList.any((d) => d.keyCode == key);
  }

  void _toggleExpressItem(Map<String, dynamic> item) {
    final key = _itemKey(item);
    final idx = _expressList.indexWhere((d) => d.keyCode == key);
    setState(() {
      _expressShowDone = false;
      if (idx >= 0) {
        final removed = _expressList.removeAt(idx);
        removed.dispose();
      } else {
        final draft = _ExpressItemDraft(
          catalogItem: item,
          keyCode: key,
          initialExpiry: _expressBulkExpiry,
        );
        if (_expressBulkQty != null) draft.qtyController.text = '$_expressBulkQty';
        draft.qtyController.addListener(_onExpressDraftChanged);
        _expressList.add(draft);
      }
    });
  }

  void _onExpressDraftChanged() {
    if (mounted) setState(() {});
  }

  void _removeExpressItem(String keyCode) {
    final idx = _expressList.indexWhere((d) => d.keyCode == keyCode);
    if (idx < 0) return;
    setState(() {
      final removed = _expressList.removeAt(idx);
      removed.dispose();
    });
  }

  void _clearExpressList() {
    setState(() {
      for (final d in _expressList) {
        d.dispose();
      }
      _expressList.clear();
      _expressBulkExpiry = null;
      _expressBulkQty = null;
      _expressBulkQtyCtrl.clear();
    });
  }

  /// Puts [qty] in every item's quantity box (null clears them). Each box can still be
  /// changed afterwards for an item that came in a different amount.
  void _applyBulkQtyToExpressList(int? qty) {
    setState(() {
      _expressBulkQty = (qty != null && qty > 0) ? qty : null;
      final text = _expressBulkQty == null ? '' : '$_expressBulkQty';
      if (_expressBulkQtyCtrl.text != text) _expressBulkQtyCtrl.text = text;
      for (final d in _expressList) {
        d.qtyController.text = text;
      }
    });
  }

  void _applyBulkExpiryToExpressList(DateTime? date) {
    setState(() {
      _expressBulkExpiry = date;
      for (final d in _expressList) {
        d.expiryDate = date;
      }
    });
  }

  bool get _canSubmitExpress {
    if (_isSaving || _expressList.isEmpty) return false;
    for (final d in _expressList) {
      if (d.quantity <= 0 && d.expiryDate == null) return false;
      if (_isPastDate(d.expiryDate)) return false;
      if (_newBatchExpiryNote(d.catalogItem, d.quantity, d.expiryDate) != null) return false;
    }
    return true;
  }

  Future<void> _submitExpress() async {
    if (!_canSubmitExpress) return;
    final entries = _expressList
        .map((d) => _CommitEntry(
              catalogItem: d.catalogItem,
              qty: d.quantity,
              expiryDate: d.expiryDate,
            ))
        .toList();

    final results = await _commitEntries(entries);
    if (!mounted) return;
    final sent = _lastSentForApproval > 0;
    if (results == null && !sent) return;

    setState(() {
      for (final d in _expressList) {
        d.dispose();
      }
      _expressList.clear();
      _expressBulkExpiry = null;
      _expressBulkQty = null;
      _expressBulkQtyCtrl.clear();
      _expressLastResults = results ?? [];
      // Lines sent for approval added nothing: the "done" list shows only what was saved.
      _expressShowDone = results != null && results.isNotEmpty;
    });
  }

  void _handleSearchSubmitted(String value) {
    final exact = _findExactBarcodeMatch(value);
    if (exact == null) return;

    if (_mode == AddMedicineMode.guided) {
      _selectForGuided(exact);
    } else {
      final alreadyAdded = _isInExpressList(exact);
      if (!alreadyAdded) {
        _toggleExpressItem(exact);
      } else {
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text('"${_shownName(exact)}" is already in your list.'),
            backgroundColor: context.comfort.brand,
            duration: const Duration(seconds: 2),
          ),
        );
      }
      _searchCtrl.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
    }
  }

  // ── EXACT EXISTING WRITE PATH ─────────────────────────────────────────────
  Future<void> _uploadInventoryLog(String branch, Map<String, dynamic> logData) async {
    // Already saved locally (with its id); StockLog sends it to every PC over the LAN and
    // the LAN server / a standalone PC uploads it to the cloud.
    logData['branchId'] ??= branch;
    await StockLog.share(logData);
  }

  /// Writes stock & activity logs through the EXACT same StockActions + StockLedger +
  /// LocalStorageService.saveLocalInventoryLog + sync queue pipeline as the old Proforma Sheet.
  /// Lines of the last save that went as a request for approval instead of onto the shelf.
  int _lastSentForApproval = 0;

  /// This user's new stock in the branch shown waits for approval (branch setting).
  bool get _stockNeedsApproval {
    final branch = _resolvedBranch();
    return StockAddApproval.mustAsk(branch, camp: _stockPool(branch)?.camp);
  }

  void _onDeskSettingsChanged() {
    if (mounted) setState(() {});
  }

  Future<List<_SessionAddedRecord>?> _commitEntries(List<_CommitEntry> entries) async {
    _lastSentForApproval = 0;
    if (entries.isEmpty) return null;

    // The same medicine, quantity and expiry month already added in the last hours: ask
    // before doubling the stock.
    final checkBranch = _resolvedBranch();
    final goAhead = await RepeatAddConfirm.check(
      context,
      [
        for (final e in entries)
          (
            name: (e.catalogItem['name'] as String? ?? _itemName(e.catalogItem)),
            type: (e.catalogItem['type'] as String? ?? 'Tablet'),
            dose: (e.catalogItem['dose'] as String? ?? ''),
            qty: e.qty,
            expiry: e.expiryDate != null ? _formatStorageDate(e.expiryDate!) : '',
          ),
      ],
      branchId: checkBranch,
      camp: _stockPool(checkBranch)?.camp ?? '',
      shownName: (a) {
        final e = entries.firstWhere(
          (e) => (e.catalogItem['name'] as String? ?? _itemName(e.catalogItem)) == a.name,
          orElse: () => entries.first,
        );
        return _shownName(e.catalogItem);
      },
    );
    if (!goAhead || !mounted) return null;

    setState(() => _isSaving = true);
    // Expiry given without a quantity for a medicine that has no batch here: nothing to
    // update, and an empty batch must not be created.
    final skippedEmpty = <String>[];
    // Quantity given without an expiry for a medicine that has no batch here: a new batch
    // is never opened without an expiry month.
    final skippedNoExpiry = <String>[];
    // Expiry only, for a medicine with several dated batches: the app cannot tell which one.
    final skippedUnclear = <String>[];

    try {
      final String activeBranch = _resolvedBranch();
      final pool = _stockPool(activeBranch);
      if (pool == null) {
        if (mounted) {
          setState(() => _isSaving = false);
          AppToast.showSnackBar(
            context,
            SnackBar(
              content: const Text('Please choose a camp first, then add medicines to stock.'),
              backgroundColor: context.comfort.danger,
            ),
          );
        }
        return null;
      }

      final poolBatches = StockReader.batches(pool);
      // Firebase not started (offline preview / tests): the user comes from Hive below.
      final user = Firebase.apps.isNotEmpty ? FirebaseAuth.instance.currentUser : null;
      String addedBy = 'Dispenser';
      String performedByRole = 'Dispenser';
      String performedByEmail = user?.email ?? '';
      String performedByUid = user?.uid ?? '';

      try {
        if (Hive.isBoxOpen('app_settings')) {
          final uData = Hive.box('app_settings').get('user_data') ??
              Hive.box('app_settings').get('currentUser');
          if (uData is Map) {
            addedBy = (uData['username'] ?? uData['name'] ?? uData['displayName'] ?? addedBy).toString();
            performedByRole = (uData['role'] ?? uData['userRole'] ?? performedByRole).toString();
            if (performedByUid.isEmpty) performedByUid = (uData['uid'] ?? uData['id'] ?? '').toString();
            if (performedByEmail.isEmpty) performedByEmail = (uData['email'] ?? '').toString();
          }
        }
      } catch (_) {}

      if (addedBy == 'Dispenser' && user != null) {
        final local = LocalStorageService.getLocalUserByUid(user.uid);
        if (local != null) {
          addedBy = (local['username'] ?? local['name'] ?? local['displayName'] ?? addedBy).toString();
          performedByRole = (local['role'] ?? performedByRole).toString();
        }
      }
      if (addedBy == 'Dispenser' && user?.displayName != null && user!.displayName!.isNotEmpty) {
        addedBy = user.displayName!;
      } else if (addedBy == 'Dispenser' && user?.email != null && user!.email!.isNotEmpty) {
        addedBy = user.email!.split('@').first;
      }

      final String activeCamp = pool.camp ?? '';
      final committed = <_SessionAddedRecord>[];
      var seq = 0;

      // Every line with a quantity goes through StockAddApproval.submit: ONE request where
      // the branch asks for approval (Gujrat), straight onto the shelf everywhere else (user,
      // 2026-12-16). Lines that only set an expiry go on below, as before.
      {
        final lines = <StockAddLine>[];
        final added = <_SessionAddedRecord>[];
        for (final entry in entries.where((e) => e.qty > 0)) {
          final prof = Map<String, dynamic>.from(entry.catalogItem);
          final String name = (prof['name'] as String? ?? _itemName(prof));
          final String formula = (prof['formula'] as String? ?? '');
          final String type = (prof['type'] as String? ?? 'Tablet');
          final String dose = (prof['dose'] as String? ?? '');
          final String code = (prof['code'] as String? ?? '');
          final String exp = entry.expiryDate != null ? _formatStorageDate(entry.expiryDate!) : '';
          final target = StockAddApproval.batchFor(poolBatches, {
            'name': name,
            'formula': formula,
            'type': type,
            'dose': dose,
            'code': code,
            'expiryDate': exp,
          });
          // A NEW batch always has an expiry month (same rule as adding directly).
          if (target == null && InventoryEntryChecks.newBatchExpiryError(exp, opensNewBatch: true) != null) {
            skippedNoExpiry.add(name);
            continue;
          }
          final barcode = (prof['barcode'] ?? prof['rollNo'] ?? '').toString();
          final itemCode = (prof['itemCode'] ?? prof['code'] ?? '').toString();
          final packBarcode = (prof['packBarcode'] ?? '').toString().trim();
          lines.add(StockAddLine(
            name: name,
            formula: formula,
            type: type,
            dose: dose,
            qty: entry.qty.toDouble(),
            expiry: exp,
            targetBatchId: target == null ? '' : (target['medicineId'] ?? target['id'] ?? '').toString(),
            newBatchId: RequestUtils.generateDocId(name, type, dose, exp, campId: activeCamp),
            codes: {
              if (itemCode.isNotEmpty || code.isNotEmpty) 'code': itemCode.isNotEmpty ? itemCode : code,
              if (itemCode.isNotEmpty || code.isNotEmpty) 'itemCode': itemCode.isNotEmpty ? itemCode : code,
              if (barcode.isNotEmpty || code.isNotEmpty) 'barcode': barcode.isNotEmpty ? barcode : code,
              if (barcode.isNotEmpty) 'rollNo': barcode,
              if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
            },
          ));
          final before = (target?['quantity'] as num?)?.toInt() ?? 0;
          added.add(_SessionAddedRecord(
            barcode: _itemBarcode(prof),
            name: _shownName(prof),
            dose: dose,
            type: type,
            qtyAdded: entry.qty,
            previousStock: before,
            newStock: before + entry.qty,
            expiryDate: exp,
            addedAt: DateTime.now(),
          ));
        }
        // A medicine that already has new stock waiting: ask before it is entered again.
        final waiting = StockOpenRequests.waiting([pool]).where((r) => r.kind == StockRequestKind.add).toList();
        final again = <String>[
          for (final l in lines)
            for (final r in StockOpenRequests.forMedicine(
                waiting, {'name': l.name, 'formula': l.formula, 'type': l.type, 'dose': l.dose, 'pool': pool.key}))
              '${_shownName({...l.codes, 'name': l.name, 'type': l.type, 'dose': l.dose})}: '
                  '${r.what} (${StockRequestedLines.whoWhen(r)})',
        ];
        if (again.isNotEmpty) {
          final goOn = mounted &&
              await confirmGmwf(
                context,
                icon: Icons.hourglass_top_rounded,
                title: 'Already requested',
                message: 'This is still waiting for approval:\n• ${again.join('\n• ')}\n\nAdd it once more?',
                confirmLabel: 'Add once more',
              );
          if (!goOn) {
            if (mounted) setState(() => _isSaving = false);
            return null;
          }
        }
        if (lines.isNotEmpty) {
          // Delivery details for every addition (stock audit plan part 2).
          final units = lines.fold<double>(0, (n, l) => n + l.qty);
          final answer = !mounted
              ? null
              : await askDeliveryDetails(context,
                  what: lines.length == 1
                      ? '+${units.toStringAsFixed(0)} ${lines.first.name}'
                      : '${lines.length} medicines, ${units.toStringAsFixed(0)} units');
          if (answer == null) {
            if (mounted) setState(() => _isSaving = false);
            return null;
          }
          // A medicine deleted here before: old units back, or start anew (2026-12-12).
          final asked = !mounted ? null : await DeletedStockPrompt.ask(context, pool, lines);
          if (asked == null) {
            if (mounted) setState(() => _isSaving = false);
            return null;
          }
          final sent = await StockAddApproval.submit(
            pool: pool,
            lines: asked,
            branchId: activeBranch,
            month: _bookMonth,
            source: 'Add Medicine',
            delivery: answer.delivery,
            deliveryPhoto: answer.photo,
          );
          if (sent.added) {
            committed.addAll(added);
          } else {
            _lastSentForApproval = lines.length;
          }
        }
        entries = entries.where((e) => e.qty <= 0).toList();
      }

      for (final entry in entries) {
        seq++;
        final prof = Map<String, dynamic>.from(entry.catalogItem);
        final String name = (prof['name'] as String? ?? _itemName(prof));
        final String formula = (prof['formula'] as String? ?? '');
        final String type = (prof['type'] as String? ?? 'Tablet');
        final String dose = (prof['dose'] as String? ?? '');
        final String code = (prof['code'] as String? ?? '');
        final int qty = entry.qty;
        final String exp = entry.expiryDate != null ? _formatStorageDate(entry.expiryDate!) : '';
        final String nowIso = DateTime.now().toIso8601String();

        // Match existing batch in this pool identically to the previous sheet:
        // Name/Formula + Type + Dose, or exact code/barcode.
        final cleanCode = code.trim().toLowerCase();
        final cleanN = (formula.isNotEmpty ? formula : name)
            .trim()
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), ' ');
        final cleanF = formula.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
        final cleanT = type.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
        final cleanD = dose.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');

        // A restock with an expiry joins only a batch of the SAME expiry month (or one with no
        // expiry yet). A different expiry is a new batch: old units must keep their own expiry
        // (it used to overwrite the old batch's expiry for every unit).
        final newExpMonth = exp.isEmpty ? null : parseExpiryMonth(exp);
        bool expiryFits(Map map) {
          if (qty <= 0 || newExpMonth == null) return true; // expiry-only update / no expiry given
          final have = parseExpiryMonth((map['expiryDate'] ?? '').toString());
          return have == null || (have.year == newExpMonth.year && have.month == newExpMonth.month);
        }

        Map<String, dynamic>? existingStockData;
        // A batch of the same medicine that has no expiry yet: used only when no batch of
        // the same expiry month exists (the same-month batch always wins).
        Map<String, dynamic>? noExpiryMatch;
        final expiryOnly = qty <= 0 && exp.isNotEmpty;
        final expiryOnlyMatches = <Map<String, dynamic>>[];
        for (final val in poolBatches) {
          final map = Map<String, dynamic>.from(val);
          final itemN = MasterProformaService.cleanBrandToFormula(
            (map['name'] ?? '').toString().toLowerCase().trim(),
          ).toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
          final itemF = MasterProformaService.cleanBrandToFormula(
            (map['formula'] ?? '').toString().toLowerCase().trim(),
          ).toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
          final itemT = (map['type'] ?? map['dosageForm'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
          // Spaces removed on both sides: "200 mg" and "200mg" are the same dose.
          final itemD = (map['dose'] ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
          final itemCode = (map['code'] ?? map['barcode'] ?? '').toString().trim().toLowerCase();

          bool isMatch = false;
          if ((itemN == cleanN ||
                  itemF == cleanN ||
                  itemN == cleanF ||
                  (map['name']?.toString().toLowerCase().trim() == cleanN)) &&
              itemT == cleanT &&
              // No "standard" wildcard: it sent 300 mg Sodamint stock into the "Standard" batch.
              (cleanD.isEmpty || itemD == cleanD)) {
            isMatch = true;
          } else if (cleanCode.isNotEmpty && itemCode.isNotEmpty && itemCode == cleanCode) {
            isMatch = true;
          }

          if (isMatch && expiryOnly) {
            // Expiry only: collect every batch of this medicine; which one changes is decided
            // below (it used to be whichever batch came first).
            expiryOnlyMatches.add(val);
            continue;
          }
          if (isMatch && expiryFits(map)) {
            if (qty > 0 && newExpMonth != null && parseExpiryMonth((map['expiryDate'] ?? '').toString()) == null) {
              noExpiryMatch ??= val;
              continue;
            }
            existingStockData = val;
            break;
          }
        }
        existingStockData ??= noExpiryMatch;
        if (expiryOnly) {
          existingStockData = InventoryEntryChecks.expiryOnlyTarget(expiryOnlyMatches);
          if (existingStockData == null) {
            // Several dated batches (or none): never guess which expiry to overwrite.
            (expiryOnlyMatches.isEmpty ? skippedEmpty : skippedUnclear).add(name);
            continue;
          }
        }

        if (qty > 0 && InventoryEntryChecks.newBatchExpiryError(exp, opensNewBatch: true) != null) {
          skippedNoExpiry.add(name);
          continue;
        }

        if (existingStockData != null) {
          final oldQty = (existingStockData['quantity'] as num?)?.toInt() ?? 0;
          final newTotalQty = oldQty + qty;
          final existingDocId = (existingStockData['medicineId'] ?? existingStockData['id'] ?? code).toString();
          final detailsUpdate = <String, dynamic>{
            if (exp.isNotEmpty) 'expiryDate': exp,
            'lastUpdated': nowIso,
          };

          if (qty > 0) {
            // Same StockActions.restock write path as legacy Proforma Sheet.
            await StockActions.restock(
              pool,
              existingDocId,
              qty.toDouble(),
              details: detailsUpdate,
              ref: 'proforma restock', // Legacy 'proforma' ref tag preserved for ledger history.
              month: _bookMonth,
            );
          } else if (exp.isNotEmpty) {
            // Quantity left blank ("Save Expiry Date"): update batch details without moving stock.
            await StockActions.saveDetails(pool, existingDocId, detailsUpdate);
          }

          existingStockData['quantity'] = newTotalQty;
          if (exp.isNotEmpty) existingStockData['expiryDate'] = exp;

          final detailMsg = qty > 0
              ? 'Restocked +$qty units of $name ($type $dose, New Total: $newTotalQty${exp.isNotEmpty ? ', Expiry: $exp' : ''}) via Add Medicine by $addedBy ($performedByRole)'
              : 'Updated expiry date of $name ($type $dose, Expiry: $exp) via Add Medicine by $addedBy ($performedByRole)';

          final logData = {
            'id': 'inv_${DateTime.now().microsecondsSinceEpoch}_$seq',
            'action': 'add_stock',
            'medicineName': name,
            'medicineFormula': formula,
            'medicineType': type,
            'medicineDose': dose,
            'medicineCode': code,
            'medicineId': existingDocId,
            'docId': existingDocId,
            'quantityAdded': qty,
            'previousQuantity': oldQty,
            'newQuantity': newTotalQty,
            'price': 0.0,
            'expiryDate': exp,
            'branchId': activeBranch,
            'dispensaryId': activeCamp.isNotEmpty ? activeCamp : 'all',
            'campId': activeCamp.isNotEmpty ? activeCamp : 'all',
            // Legacy 'proforma' field name kept for Firestore/audit log compatibility.
            'isProforma': true,
            'source': 'Add Medicine (Restock)',
            'performedBy': performedByUid,
            'performedByName': addedBy,
            'performedByRole': performedByRole,
            'performedByEmail': performedByEmail,
            'details': detailMsg,
            'timestamp': nowIso,
            'createdAt': nowIso,
          };

          await LocalStorageService.saveLocalInventoryLog(logData);
          await _uploadInventoryLog(activeBranch, logData);

          committed.add(_SessionAddedRecord(
            barcode: _itemBarcode(prof),
            name: _shownName(prof), // shown only (the "added" list)
            dose: dose,
            type: type,
            qtyAdded: qty,
            previousStock: oldQty,
            newStock: newTotalQty,
            expiryDate: exp,
            addedAt: DateTime.now(),
          ));
          continue;
        }

        if (qty <= 0) {
          skippedEmpty.add(name);
          continue;
        }

        // A NEW batch always has an expiry month (user, 2026-12-07). The buttons already
        // stop this; this is the last check before anything is written.
        if (InventoryEntryChecks.newBatchExpiryError(exp, opensNewBatch: true) != null) {
          skippedNoExpiry.add(name);
          continue;
        }

        // Brand-new batch in this pool (exact same docId & schema as legacy sheet).
        final docId = RequestUtils.generateDocId(name, type, dose, exp, campId: activeCamp);
        final barcode = (prof['barcode'] ?? prof['rollNo'] ?? '').toString();
        final itemCode = (prof['itemCode'] ?? prof['code'] ?? '').toString();
        final packBarcode = (prof['packBarcode'] ?? '').toString().trim();

        final stockData = {
          'docId': docId,
          'id': docId,
          'medicineId': docId,
          'code': itemCode.isNotEmpty ? itemCode : code,
          'itemCode': itemCode.isNotEmpty ? itemCode : code,
          'barcode': barcode.isNotEmpty ? barcode : code,
          'rollNo': barcode,
          if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
          'name': name,
          'formula': formula,
          'type': type,
          'dose': dose,
          'price': 0.0,
          'expiryDate': exp,
          // Legacy 'proforma' field name kept for Firestore/Hive data compatibility.
          'isProforma': true,
          'source': 'Add Medicine',
          'addedBy': addedBy,
          'performedByName': addedBy,
          'performedByRole': performedByRole,
          'performedByUid': performedByUid,
          'createdAt': nowIso,
          'lastUpdated': nowIso,
        };

        await StockActions.addBatch(
          pool,
          docId,
          stockData,
          initialQty: qty.toDouble(),
          // Legacy 'proforma' ref & opKey prefix kept for movement idempotency & history.
          ref: 'proforma import',
          opKey: 'proforma-${DateTime.now().microsecondsSinceEpoch}_$seq',
          month: _bookMonth,
        );
        poolBatches.add({
          ...stockData,
          'id': docId,
          'medicineId': docId,
          'pool': pool.key,
          'quantity': qty,
        });

        final detailMsg = qty > 0
            ? 'Added $qty units of $name ($type $dose${exp.isNotEmpty ? ', Expiry: $exp' : ', No expiry'}) via Add Medicine by $addedBy ($performedByRole)'
            : 'Saved expiry date ($exp) for $name ($type $dose) via Add Medicine by $addedBy ($performedByRole)';

        final logData = {
          'id': 'inv_${DateTime.now().microsecondsSinceEpoch}_$seq',
          // Legacy 'proforma' action & field names kept for Firestore & Medicine Ledger compatibility.
          'action': 'add_from_proforma',
          'medicineName': name,
          'medicineFormula': formula,
          'medicineType': type,
          'medicineDose': dose,
          'medicineCode': code,
          'medicineId': docId,
          'docId': docId,
          'quantityAdded': qty,
          'quantity': qty,
          'previousQuantity': 0,
          'newQuantity': qty,
          'price': 0.0,
          'totalAmount': 0.0,
          'expiryDate': exp,
          'branchId': activeBranch,
          'dispensaryId': activeCamp.isNotEmpty ? activeCamp : 'all',
          'campId': activeCamp.isNotEmpty ? activeCamp : 'all',
          'isProforma': true,
          'source': 'Add Medicine',
          'proformaCode': code,
          'performedBy': performedByUid,
          'performedByName': addedBy,
          'performedByRole': performedByRole,
          'performedByEmail': performedByEmail,
          'details': detailMsg,
          'timestamp': nowIso,
          'createdAt': nowIso,
        };

        await LocalStorageService.saveLocalInventoryLog(logData);
        await _uploadInventoryLog(activeBranch, logData);

        committed.add(_SessionAddedRecord(
          barcode: _itemBarcode(prof),
          name: _shownName(prof), // shown only (the "added" list)
          dose: dose,
          type: type,
          qtyAdded: qty,
          previousStock: 0,
          newStock: qty,
          expiryDate: exp,
          addedAt: DateTime.now(),
        ));
      }

      if (!mounted) return committed;

      setState(() {
        _isSaving = false;
        _sessionAdded.insertAll(0, committed);
      });
      if (_lastSentForApproval > 0) {
        final n = _lastSentForApproval;
        AppToast.show(
          message: 'Sent for approval: $n medicine${n == 1 ? '' : 's'}. '
              '${n == 1 ? 'It is' : 'They are'} added to stock once approved.',
          kind: GToastKind.info,
          duration: const Duration(seconds: 5),
        );
      }
      if (skippedEmpty.isNotEmpty) {
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              'Not added — enter a quantity: ${skippedEmpty.join(', ')}. '
              '${skippedEmpty.length == 1 ? 'It has' : 'They have'} no stock here yet, so there is no batch to set an expiry on.',
            ),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 6),
          ),
        );
        if (committed.isEmpty) return null;
      }
      if (skippedNoExpiry.isNotEmpty) {
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              'Not added — choose the expiry month: ${skippedNoExpiry.join(', ')}. '
              'A new batch cannot be added without one.',
            ),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 6),
          ),
        );
        if (committed.isEmpty) return null;
      }
      if (skippedUnclear.isNotEmpty) {
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              'Expiry not changed: ${skippedUnclear.join(', ')}. '
              '${skippedUnclear.length == 1 ? 'It has' : 'They have'} several batches, so the app cannot tell which one. '
              'Correct the expiry in Med Inventory.',
            ),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 7),
          ),
        );
        if (committed.isEmpty) return null;
      }
      _loadCatalogAndStock();
      return committed;
    } catch (e) {
      if (!mounted) return null;
      setState(() => _isSaving = false);
      AppToast.showSnackBar(
        context,
        SnackBar(
          content: Text('Failed to save stock: $e'),
          backgroundColor: context.comfort.danger,
        ),
      );
      return null;
    }
  }

  // ── Admin-only Catalog Management Dialogs (kept for HQ/Chairman/Admin) ────
  void _showEditCatalogMedicineDialog(Map<String, dynamic> item) {
    final code = _itemKey(item);
    final barcode = _itemBarcode(item);
    final currentName = _itemName(item);
    final currentType = _itemType(item);
    final currentDose = _itemDose(item);

    final nameCtrl = TextEditingController(text: currentName);
    final doseCtrl = TextEditingController(text: currentDose);
    final reasonCtrl = TextEditingController();
    final allTypes = _preferredTypeOrder;
    String selectedType = allTypes.contains(currentType) ? currentType : 'Tablet';

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDialogState) { final c = ctx.comfort; return _AddMedDialogShell(
          icon: Icons.edit_note_rounded,
          tone: c.brand,
          title: 'Edit Catalog Medicine',
          maxWidth: 540,
          body: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _barcodeChip(MasterProformaService.displayBarcode(barcode, _itemType(item))),
                  const SizedBox(height: 14),
                  Text('Medicine Name / Formula *', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.brandStrong)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: nameCtrl,
                    style: TextStyle(color: c.textPrimary, fontSize: 14),
                    decoration: _dialogInputDec(c, hint: 'Medicine formula / name'),
                  ),
                  const SizedBox(height: 12),
                  Text('Type *', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.brandStrong)),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: selectedType,
                    style: TextStyle(color: c.textPrimary, fontSize: 14),
                    decoration: _dialogInputDec(c),
                    items: allTypes.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                    onChanged: (v) {
                      if (v != null) setDialogState(() => selectedType = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  Text('Dose', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.brandStrong)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: doseCtrl,
                    style: TextStyle(color: c.textPrimary, fontSize: 14),
                    decoration: _dialogInputDec(c, hint: 'e.g. 500 mg, 5 ml'),
                  ),
                  const SizedBox(height: 12),
                  Text('Reason for Modification (Mandatory Audit) *', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.warning)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    style: TextStyle(color: c.textPrimary, fontSize: 13.5),
                    decoration: _dialogInputDec(c, hint: 'e.g. Corrected dose per HQ directive'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              onPressed: () async {
                final newName = nameCtrl.text.trim();
                final newDose = doseCtrl.text.trim();
                final reason = reasonCtrl.text.trim();
                if (newName.isEmpty) {
                  AppToast.showSnackBar(context, SnackBar(content: const Text('Medicine name cannot be empty.'), backgroundColor: c.danger));
                  return;
                }
                if (reason.isEmpty) {
                  AppToast.showSnackBar(context, SnackBar(content: const Text('A reason is required for audit logging.'), backgroundColor: c.danger));
                  return;
                }
                final uData = _getUserData();
                final performedBy = (uData['username'] ?? uData['name'] ?? uData['displayName'] ?? 'HQ Manager').toString();
                final role = (uData['role'] ?? uData['userRole'] ?? 'HQ Manager').toString();
                final uid = (uData['uid'] ?? uData['id'] ?? FirebaseAuth.instance.currentUser?.uid ?? '').toString();

                final auditLog = {
                  'id': 'audit_${DateTime.now().millisecondsSinceEpoch}',
                  // Legacy 'proforma' audit action name preserved.
                  'action': 'edit_proforma_medicine',
                  'medicineCode': code,
                  'oldName': currentName,
                  'newName': newName,
                  'oldType': currentType,
                  'newType': selectedType,
                  'oldDose': currentDose,
                  'newDose': newDose,
                  'reason': reason,
                  'performedBy': uid,
                  'performedByName': performedBy,
                  'performedByRole': role,
                  'timestamp': DateTime.now().toIso8601String(),
                  'branchId': _resolvedBranch(),
                };

                final ok = await MasterProformaService.editProformaItem(
                  code: code,
                  newName: newName,
                  newType: selectedType,
                  newDose: newDose,
                  auditLog: auditLog,
                );
                if (ok) {
                  if (dialogCtx.mounted) Navigator.pop(dialogCtx);
                  if (!mounted) return;
                  _loadCatalogAndStock();
                  AppToast.showSnackBar(
                    context,
                    SnackBar(
                      content: Text('Updated "$currentName" to "$newName" ($selectedType / $newDose).'),
                      backgroundColor: c.brand,
                    ),
                  );
                }
              },
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Update Medicine'),
            ),
          ],
        ); },
      ),
    ).whenComplete(() => disposeAfterClose([nameCtrl, doseCtrl, reasonCtrl]));
  }

  void _showDeleteCatalogMedicineDialog(Map<String, dynamic> item) {
    final code = _itemKey(item);
    final barcode = _itemBarcode(item);
    final name = _itemName(item);
    final reasonCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (dialogCtx) { final c = dialogCtx.comfort; return _AddMedDialogShell(
        icon: Icons.delete_forever_rounded,
        tone: c.danger,
        title: 'Delete from Medicine Catalog',
        maxWidth: 500,
        body: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Remove "$name" (Barcode ${MasterProformaService.displayBarcode(barcode, _itemType(item))}) permanently from the Master Medicine Catalog?',
                style: TextStyle(fontSize: 14, color: c.textPrimary),
              ),
              const SizedBox(height: 14),
              Text('Mandatory Reason for Deletion *', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.danger)),
              const SizedBox(height: 6),
              TextField(
                controller: reasonCtrl,
                maxLines: 2,
                style: TextStyle(color: c.textPrimary, fontSize: 13.5),
                decoration: _dialogInputDec(c, hint: 'e.g. Discontinued formulation per HQ decision'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
            onPressed: () async {
              final reason = reasonCtrl.text.trim();
              if (reason.isEmpty) {
                AppToast.showSnackBar(
                  context,
                  SnackBar(content: const Text('A reason is required to delete a catalog medicine.'), backgroundColor: c.danger),
                );
                return;
              }
              Navigator.pop(dialogCtx);

              final uData = _getUserData();
              final performedByName = (uData['username'] ?? uData['name'] ?? uData['displayName'] ?? 'HQ Manager').toString();
              final performedByRole = (uData['role'] ?? uData['userRole'] ?? 'HQ Manager').toString();
              final performedByUid = (uData['uid'] ?? uData['id'] ?? FirebaseAuth.instance.currentUser?.uid ?? '').toString();

              final auditLog = {
                'id': 'audit_${DateTime.now().millisecondsSinceEpoch}',
                // Legacy 'proforma' audit action name preserved.
                'action': 'delete_proforma_medicine',
                'medicineCode': code,
                'medicineName': name,
                'reason': reason,
                'performedBy': performedByUid,
                'performedByName': performedByName,
                'performedByRole': performedByRole,
                'timestamp': DateTime.now().toIso8601String(),
                'branchId': _resolvedBranch(),
              };

              final ok = await MasterProformaService.deleteProformaItem(code: code, auditLog: auditLog);
              if (ok && mounted) {
                AppToast.showSnackBar(
                  context,
                  SnackBar(content: Text('Removed "$name" from the Medicine Catalog.'), backgroundColor: c.brand),
                );
                _loadCatalogAndStock();
              }
            },
            child: const Text('Delete Permanently'),
          ),
        ],
      ); },
    ).whenComplete(() => disposeAfterClose([reasonCtrl]));
  }

  void _showCatalogAuditDialog(Map<String, dynamic> item) {
    final code = _itemKey(item);
    final barcode = _itemBarcode(item);
    final name = _itemName(item);
    final audits = MasterProformaService.getAuditTrailForItem(code);

    showDialog(
      context: context,
      builder: (dialogCtx) { final c = dialogCtx.comfort; return _AddMedDialogShell(
        icon: Icons.history_rounded,
        tone: c.brand,
        title: 'Catalog Audit Trail',
        subtitle: '$name • Barcode ${MasterProformaService.displayBarcode(barcode, _itemType(item))}',
        maxWidth: 540,
        body: SizedBox(
          width: 480,
          child: audits.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: Text(
                      'Standard catalog medicine (no edits recorded).',
                      style: TextStyle(fontSize: 13.5, color: c.textSecondary),
                    ),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: audits.length,
                  separatorBuilder: (_, _) => Divider(height: 16, color: c.border),
                  itemBuilder: (_, idx) {
                    final log = audits[audits.length - 1 - idx];
                    final action = (log['action'] ?? '').toString();
                    final user = (log['performedByName'] ?? log['performedBy'] ?? 'Authorized User').toString();
                    final role = (log['performedByRole'] ?? 'Staff').toString();
                    final time = (log['timestamp'] ?? log['savedAt'] ?? '').toString();
                    final reason = (log['reason'] ?? 'No reason provided').toString();
                    final oldN = log['oldName']?.toString();
                    final newN = log['newName']?.toString();
                    final isEdit = action.contains('edit');

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: isEdit ? c.infoBg : c.successBg,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                isEdit ? 'Modified' : 'Added to Catalog',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: isEdit ? c.info : c.success,
                                ),
                              ),
                            ),
                            const Spacer(),
                            if (time.isNotEmpty)
                              Text(
                                time.length > 16 ? time.substring(0, 16).replaceAll('T', ' ') : time,
                                style: TextStyle(fontSize: 11.5, color: c.textMuted),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text('By $user ($role)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary)),
                        if (oldN != null && newN != null) ...[
                          const SizedBox(height: 3),
                          Text('Changed from "$oldN" to "$newN"', style: TextStyle(fontSize: 12.5, color: c.textSecondary)),
                        ],
                        const SizedBox(height: 6),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: c.warningBg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.warning.withValues(alpha: 0.3)),
                          ),
                          child: Text(
                            'Reason: $reason',
                            style: TextStyle(fontSize: 12.5, color: c.warning, fontStyle: FontStyle.italic),
                          ),
                        ),
                      ],
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('Close'),
          ),
        ],
      ); },
    );
  }

  InputDecoration _dialogInputDec(GComfortColors c, {String? hint}) => InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: c.textMuted, fontSize: 13),
        filled: true,
        fillColor: c.surfaceSunken,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.borderStrong),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.borderStrong),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.brand, width: 2),
        ),
      );

  // ═══════════════════════════════════════════════════════════════════════════
  // BUILD
  // ═══════════════════════════════════════════════════════════════════════════
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hideAppBar = widget.isEmbedded || HomeModuleHost.isModuleRoot(context);

    return Scaffold(
      backgroundColor: c.background,
      appBar: hideAppBar
          ? null
          : AppBar(
              backgroundColor: c.surface,
              foregroundColor: c.textPrimary,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              automaticallyImplyLeading: false,
              leading: (!widget.isEmbedded && Navigator.canPop(context))
                  ? AppBackButton(color: c.textPrimary)
                  : null,
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: c.brandSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(Icons.playlist_add_rounded, color: c.brand, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Add Medicine',
                          style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 17),
                        ),
                        Text(
                          'Add stock or expiry dates to dispensary inventory',
                          style: TextStyle(color: c.textSecondary, fontSize: 12, fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(height: 1, color: c.border),
              ),
            ),
      body: BlurredUnderDialogBackground(
        child: Column(
          children: [
            _buildTopModeHeader(c),
            if (_stockNeedsApproval)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp2),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                decoration: BoxDecoration(
                  color: c.warningBg,
                  borderRadius: OfficeErp.radius,
                  border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                ),
                child: Row(children: [
                  Icon(GIcons.info, size: 16, color: c.warning),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Text(
                      'New stock in this branch needs approval. What you enter is sent as a request '
                      'and is added to stock once it is approved.',
                      style: GText.caption(c.textPrimary),
                    ),
                  ),
                ]),
              ),
            if (_showFirstRunBanner) _buildFirstRunBanner(c),
            Expanded(
              child: _mode == AddMedicineMode.guided
                  ? _buildGuidedBody(c)
                  : _buildExpressBody(c),
            ),
          ],
        ),
      ),
    );
  }

  // ── Top Header + Guided | Express Switch ──────────────────────────────────
  Widget _buildTopModeHeader(GComfortColors c) {
    // Same stat tiles as Update Stock (user, 2026-12-05: the stock screens must look alike).
    // The shell already shows the page title, so no title bar here (CLAUDE.md §4b).
    final branch = _resolvedBranch();
    final pool = _stockPool(branch);
    final poolMissing = pool == null;
    final fmt = NumberFormat('#,###');
    final express = _mode == AddMedicineMode.express;

    final int listCount;
    final int units;
    final int needs;
    if (express) {
      listCount = _expressList.length;
      units = _expressList.fold<int>(0, (s, d) => s + (d.quantity > 0 ? d.quantity : (_expressBulkQty ?? 0)));
      needs = _expressList
          .where((d) =>
              (d.quantity <= 0 && d.expiryDate == null) ||
              _isPastDate(d.expiryDate) ||
              _newBatchExpiryNote(d.catalogItem, d.quantity, d.expiryDate) != null)
          .length;
    } else {
      listCount = _sessionAdded.length;
      units = _sessionAdded.fold<int>(0, (s, r) => s + r.qtyAdded);
      needs = 0;
    }

    final campLabel = (pool?.camp != null && pool!.camp!.isNotEmpty)
        ? CampSessionService.getCampLabel(pool.camp!, branch)
        : null;

    final tiles = <Widget>[
      StockKpiTile(
        icon: GIcons.medicine,
        accent: c.brand,
        tint: c.brandSoft,
        value: '$listCount',
        label: express ? 'In your list' : 'Added this session',
        active: listCount > 0,
      ),
      StockKpiTile(
        icon: GIcons.inventory,
        accent: c.info,
        tint: c.infoBg,
        value: fmt.format(units),
        label: express ? 'Units to add' : 'Units added',
      ),
      if (express)
        StockKpiTile(
          icon: needs > 0 ? GIcons.warning : GIcons.checkCircle,
          accent: needs > 0 ? c.warning : c.success,
          tint: needs > 0 ? c.warningBg : c.successBg,
          value: listCount == 0 ? '—' : (needs > 0 ? '$needs' : 'All ready'),
          label: needs > 0 ? 'Need quantity / expiry' : 'Ready to add',
        )
      else
        StockKpiTile(
          icon: GIcons.catalogue,
          accent: c.success,
          tint: c.successBg,
          value: fmt.format(_catalogItems.length),
          label: 'Medicines in catalogue',
        ),
      StockKpiTile(
        icon: poolMissing ? GIcons.warning : GIcons.branch,
        accent: poolMissing ? c.danger : c.success,
        tint: poolMissing ? c.dangerBg : c.successBg,
        value: _showBranchPicker ? null : LocalStorageService.getBranchName(branch),
        valueWidget: _showBranchPicker ? _buildBranchPicker(c, poolMissing: poolMissing) : null,
        label: poolMissing ? 'Select a camp first' : (campLabel ?? 'Adding stock to'),
      ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, 0),
      child: StockKpiRow(tiles: tiles, trailing: _buildModeSegmentedSwitch(c), twoRowsBelow: 900),
    );
  }

  /// Branch dropdown inside the "Adding stock to" tile, shown when the top bar says
  /// "All Branches" (HQ): the stock goes to the branch picked here, never silently to the
  /// user's own.
  Widget _buildBranchPicker(GComfortColors c, {required bool poolMissing}) {
    final options = _pickableBranches();
    final value = options.any((o) => o.key == _pickedBranch) ? _pickedBranch : options.first.key;
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: value,
        isDense: true,
        isExpanded: true,
        dropdownColor: c.surface,
        icon: Icon(GIcons.chevronDown, size: 18, color: c.success),
        style: TextStyle(color: c.textPrimary, fontSize: 16, fontWeight: FontWeight.w800),
        items: [
          for (final o in options)
            DropdownMenuItem<String>(
              value: o.key,
              child: Text(o.value, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _isSaving ? null : _onPickBranch,
      ),
    );
  }
  Widget _buildModeSegmentedSwitch(GComfortColors c) {
    Widget seg(AddMedicineMode m, IconData icon, String subtitleHint) {
      final selected = _mode == m;
      return Semantics(
        button: true,
        selected: selected,
        label: '${m.label} mode: $subtitleHint',
        child: InkWell(
          onTap: () => _switchMode(m),
          borderRadius: BorderRadius.circular(6),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            constraints: const BoxConstraints(minHeight: 34, minWidth: 112),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? c.brand : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: selected ? c.onBrand : c.textSecondary),
                const SizedBox(width: 6),
                Text(
                  m.label,
                  style: GText.body2Bold(selected ? c.onBrand : c.textPrimary),
                ),
                if (m == AddMedicineMode.express && _expressList.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: selected ? c.onBrand.withValues(alpha: 0.22) : c.brandSoft,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${_expressList.length}',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: selected ? c.onBrand : c.brandStrong,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          seg(AddMedicineMode.guided, Icons.looks_one_rounded, 'One medicine at a time'),
          const SizedBox(width: 4),
          seg(AddMedicineMode.express, Icons.flash_on_rounded, 'Several medicines at once'),
        ],
      ),
    );
  }

  // ── Optional First-Run Mode Choice Card ───────────────────────────────────
  Widget _buildFirstRunBanner(GComfortColors c) {
    Widget choiceTile({
      required AddMedicineMode mode,
      required IconData icon,
      required String title,
      required String desc,
      bool recommended = false,
    }) {
      return InkWell(
        onTap: () => _switchMode(mode),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          constraints: const BoxConstraints(minHeight: 74),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: recommended ? c.brand : c.borderStrong,
              width: recommended ? 1.5 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: c.brandSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: c.brand, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          title,
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        if (recommended) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.brandSoft,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'Easy default',
                              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c.brandStrong),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      desc,
                      style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.35),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.brandSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.brand.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, color: c.brandStrong, size: 19),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'How do you want to add medicines?',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary),
                ),
              ),
              IconButton(
                tooltip: 'Dismiss and keep Guided mode',
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                icon: Icon(Icons.close_rounded, color: c.textSecondary, size: 20),
                onPressed: _dismissFirstRun,
              ),
            ],
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (ctx, box) {
              final guidedTile = choiceTile(
                mode: AddMedicineMode.guided,
                icon: Icons.looks_one_rounded,
                title: 'Guided',
                desc: 'Add one medicine at a time in 3 simple steps — find it, enter quantity & expiry, confirm.',
                recommended: true,
              );
              final expressTile = choiceTile(
                mode: AddMedicineMode.express,
                icon: Icons.flash_on_rounded,
                title: 'Express',
                desc: 'Scan or pick several medicines into a list and add them all to stock in one go.',
              );
              if (box.maxWidth < 680) {
                return Column(
                  children: [guidedTile, const SizedBox(height: 10), expressTile],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: guidedTile),
                  const SizedBox(width: 12),
                  Expanded(child: expressTile),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // MODE 1: GUIDED (3 STEPS)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildGuidedBody(GComfortColors c) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildGuidedStepper(c),
              const SizedBox(height: 16),
              if (_guidedStep == _GuidedStep.find) _buildGuidedStep1Find(c),
              if (_guidedStep == _GuidedStep.details) _buildGuidedStep2Details(c),
              if (_guidedStep == _GuidedStep.done) _buildGuidedStep3Done(c),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGuidedStepper(GComfortColors c) {
    Widget stepPill(int num, String label, bool active, bool done) {
      final bg = active ? c.brand : (done ? c.successBg : c.surfaceSunken);
      final fg = active ? c.onBrand : (done ? c.success : c.textMuted);
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: active ? c.brandSoft : c.surface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: active ? c.brand : (done ? c.success.withValues(alpha: 0.4) : c.border),
              width: active ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                child: done
                    ? Icon(Icons.check_rounded, size: 15, color: fg)
                    : Text('$num', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: fg)),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                    color: active ? c.brandStrong : (done ? c.textPrimary : c.textSecondary),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        stepPill(1, 'Find', _guidedStep == _GuidedStep.find, _guidedStep != _GuidedStep.find),
        const SizedBox(width: 8),
        stepPill(2, 'Quantity & Expiry', _guidedStep == _GuidedStep.details, _guidedStep == _GuidedStep.done),
        const SizedBox(width: 8),
        stepPill(3, 'Done', _guidedStep == _GuidedStep.done, false),
      ],
    );
  }

  Widget _buildGuidedStep1Find(GComfortColors c) {
    final query = _searchCtrl.text.trim();
    final hasQuery = query.isNotEmpty;
    final results = _showFullList
        ? _searchCatalog(applyTypeFilter: true)
        : (hasQuery ? _searchCatalog(applyTypeFilter: false, limit: 6) : const <Map<String, dynamic>>[]);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Step 1: Find the medicine',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: c.textPrimary),
              ),
              const SizedBox(height: 4),
              Text(
                'Scan a barcode (press Enter to open immediately) or type a medicine name.',
                style: TextStyle(fontSize: 13.5, color: c.textSecondary),
              ),
              const SizedBox(height: 14),
              _buildSearchField(c),
              const SizedBox(height: 12),
              _buildFullListToggleRow(c),
              if (_showFullList) ...[
                const SizedBox(height: 12),
                _buildTypeFilterPills(c),
              ],
              const SizedBox(height: 14),
              if (!hasQuery && !_showFullList)
                _buildSearchIdleHint(c, isExpress: false)
              else if (results.isEmpty)
                _buildNoMatchesState(c, query)
              else ...[
                if (!_showFullList)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Showing ${results.length} matching medicine${results.length == 1 ? '' : 's'} (max 6)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textSecondary),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      'Showing ${results.length} of ${_catalogItems.length} medicines',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.textSecondary),
                    ),
                  ),
                if (_showFullList)
                  SizedBox(
                    height: 420,
                    child: ListView.separated(
                      itemCount: results.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _buildCatalogResultRow(
                        c,
                        results[i],
                        isExpress: false,
                        showAdminActions: _canManageCatalog,
                      ),
                    ),
                  )
                else
                  Column(
                    children: [
                      for (int i = 0; i < results.length; i++) ...[
                        if (i > 0) const SizedBox(height: 8),
                        _buildCatalogResultRow(c, results[i], isExpress: false),
                      ],
                    ],
                  ),
              ],
            ],
          ),
        ),
        if (_sessionAdded.isNotEmpty) ...[
          const SizedBox(height: 16),
          _buildSessionAddedCard(c),
        ],
      ],
    );
  }

  Widget _buildGuidedStep2Details(GComfortColors c) {
    final item = _guidedSelectedItem;
    if (item == null) {
      return const SizedBox.shrink();
    }

    final currentStock = _currentStockFor(item);
    final qty = int.tryParse(_guidedQtyCtrl.text.trim()) ?? 0;
    final exp = _guidedExpiryDate;
    final expIsPast = _isPastDate(exp);
    // A new batch needs an expiry month; a top-up into a batch already here does not.
    final expiryNote = _newBatchExpiryNote(item, qty, exp);
    final hasValidInput = (qty > 0 || exp != null) && !expIsPast && expiryNote == null;
    final newTotal = currentStock + qty;

    String primaryLabel;
    if (qty > 0 && exp != null) {
      primaryLabel = _stockNeedsApproval ? 'Send $qty for approval' : 'Add $qty to Stock';
    } else if (qty > 0 && expiryNote != null) {
      primaryLabel = 'Choose the expiry month first';
    } else if (qty > 0 && exp == null) {
      primaryLabel = _stockNeedsApproval ? 'Send $qty for approval' : 'Add $qty to the batch already here';
    } else if (qty == 0 && exp != null && expiryNote != null) {
      primaryLabel = 'Enter a quantity';
    } else if (qty == 0 && exp != null) {
      primaryLabel = 'Save Expiry Date';
    } else {
      primaryLabel = 'Enter quantity or expiry date';
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: c.brandStrong,
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              onPressed: _isSaving ? null : _resetGuidedToFind,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('Change medicine', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            ),
          ),
          const SizedBox(height: 8),

          // Selected Medicine Summary Card
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.brand.withValues(alpha: 0.3)),
            ),
            child: Wrap(
              spacing: 12,
              runSpacing: 10,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _barcodeChip(MasterProformaService.displayBarcode(_itemBarcode(item), _itemType(item)), large: true),
                    const SizedBox(width: 12),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _shownName(item),
                            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: c.textPrimary),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _typeBadge(_itemType(item)),
                              if (_itemDose(item).isNotEmpty)
                                Text(
                                  _itemDose(item),
                                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.textSecondary),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                _stockStatusPill(c, currentStock, large: true),
              ],
            ),
          ),
          const SizedBox(height: 22),

          // Quantity Section
          Text(
            'Quantity to add (optional)',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _stepperIconButton(
                c,
                icon: Icons.remove_rounded,
                tooltip: 'Decrease quantity by 1',
                onTap: qty > 0 ? () => _adjustGuidedQty(-1) : null,
                size: 52,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Semantics(
                  label: 'Quantity to add',
                  textField: true,
                  child: SizedBox(
                    height: 52,
                    child: TextField(
                      controller: _guidedQtyCtrl,
                      focusNode: _guidedQtyFocus,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: '0',
                        hintStyle: TextStyle(color: c.textMuted, fontSize: 22, fontWeight: FontWeight.w600),
                        filled: true,
                        fillColor: c.surfaceSunken,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.borderStrong),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.borderStrong),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: c.brand, width: 2),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _stepperIconButton(
                c,
                icon: Icons.add_rounded,
                tooltip: 'Increase quantity by 1',
                onTap: () => _adjustGuidedQty(1),
                size: 52,
                primaryTint: true,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final add in const [10, 50, 100, 500])
                _actionChipButton(
                  c,
                  label: '+$add',
                  onTap: () => _adjustGuidedQty(add),
                ),
              _actionChipButton(
                c,
                label: 'Clear',
                isMuted: true,
                onTap: _guidedQtyCtrl.text.isEmpty
                    ? null
                    : () => setState(() => _guidedQtyCtrl.clear()),
              ),
            ],
          ),
          if (qty > 0) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: c.successBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.success.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.trending_up_rounded, color: c.success, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Stock after adding: $currentStock + $qty = $newTotal',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: c.success,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),

          // Expiry Date Section
          Text(
            'Expiry date (optional)',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _expiryQuickChip(c, '6 months', _addMonths(6), exp, (d) => setState(() => _guidedExpiryDate = d)),
              _expiryQuickChip(c, '1 year', _addMonths(12), exp, (d) => setState(() => _guidedExpiryDate = d)),
              _expiryQuickChip(c, '2 years', _addMonths(24), exp, (d) => setState(() => _guidedExpiryDate = d)),
              _expiryQuickChip(c, '3 years', _addMonths(36), exp, (d) => setState(() => _guidedExpiryDate = d)),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(44, 44),
                  foregroundColor: c.brandStrong,
                  backgroundColor: c.surfaceSunken,
                  side: BorderSide(color: c.brand.withValues(alpha: 0.45)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () async {
                  final picked = await _openExpiryPicker(initialDate: exp);
                  if (picked != null && mounted) {
                    setState(() => _guidedExpiryDate = picked);
                  }
                },
                icon: const Icon(Icons.calendar_month_rounded, size: 18),
                label: Text(
                  exp != null ? _formatDisplayDate(exp) : 'Pick exact date',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (exp != null)
                _actionChipButton(
                  c,
                  label: 'Clear date',
                  isMuted: true,
                  onTap: () => setState(() => _guidedExpiryDate = null),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _bookMonthPicker(c),
          const SizedBox(height: 12),

          if (expIsPast)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.dangerBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.danger.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, color: c.danger, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Expiry (${_formatDisplayDate(exp!)}) must be after this month. Pick next month or later.',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.danger),
                    ),
                  ),
                ],
              ),
            )
          else if (exp == null || expiryNote != null)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.warningBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.warning.withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: c.warning, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      key: const ValueKey('guided-expiry-note'),
                      expiryNote ?? 'Choose the expiry month. Stock cannot be added without one.',
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.warning),
                    ),
                  ),
                ],
              ),
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.surfaceSunken,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: Row(
                children: [
                  Icon(Icons.event_available_rounded, color: c.brand, size: 19),
                  const SizedBox(width: 8),
                  Text(
                    'Selected expiry: ${_formatDisplayDate(exp)}',
                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 24),

          // Full-width Primary Button
          SizedBox(
            height: 54,
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                disabledBackgroundColor: c.surfaceSunken,
                disabledForegroundColor: c.textMuted,
                elevation: 0,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: (hasValidInput && !_isSaving) ? _submitGuided : null,
              icon: _isSaving
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2.5),
                    )
                  : const Icon(Icons.check_circle_outline_rounded, size: 22),
              label: Text(
                _isSaving ? 'Saving...' : primaryLabel,
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGuidedStep3Done(GComfortColors c) {
    final res = _guidedLastResult;
    if (res == null) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: c.successBg,
              shape: BoxShape.circle,
              border: Border.all(color: c.success.withValues(alpha: 0.4), width: 2),
            ),
            child: Icon(Icons.check_rounded, color: c.success, size: 38),
          ),
          const SizedBox(height: 16),
          Text(
            res.qtyAdded > 0 ? 'Added to Stock!' : 'Expiry Date Saved!',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: c.textPrimary),
          ),
          const SizedBox(height: 6),
          Text(
            res.qtyAdded > 0
                ? 'Saved locally and queued for clinic & cloud sync.'
                : 'Batch expiry date updated locally and synced.',
            style: TextStyle(fontSize: 14, color: c.textSecondary),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _barcodeChip(MasterProformaService.displayBarcodeFor(res.barcode, type: res.type)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        res.name,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: c.textPrimary),
                      ),
                    ),
                    _typeBadge(res.type),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (res.dose.isNotEmpty)
                      _infoTag(c, Icons.science_outlined, res.dose),
                    if (res.qtyAdded > 0)
                      _infoTag(c, Icons.add_circle_outline_rounded, 'Added: +${res.qtyAdded}', highlight: c.brandStrong),
                    _infoTag(c, Icons.inventory_2_outlined, 'New stock: ${res.newStock}', highlight: c.success),
                    _infoTag(
                      c,
                      Icons.event_outlined,
                      res.expiryDate.isNotEmpty ? 'Expiry: ${_shownExpiry(res.expiryDate)}' : 'No expiry set',
                      highlight: res.expiryDate.isEmpty ? c.warning : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          LayoutBuilder(
            builder: (ctx, box) {
              final addAnother = SizedBox(
                height: 50,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.brand,
                    foregroundColor: c.onBrand,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _resetGuidedToFind,
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: const Text('Add another medicine', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
              );
              final backBtn = SizedBox(
                height: 50,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.textPrimary,
                    side: BorderSide(color: c.borderStrong),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  onPressed: _goBackToInventory,
                  icon: const Icon(Icons.inventory_2_outlined, size: 19),
                  label: const Text('Back to inventory', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
              );

              if (box.maxWidth < 500) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [addAnother, const SizedBox(height: 10), backBtn],
                );
              }
              return Row(
                children: [
                  Expanded(child: addAnother),
                  const SizedBox(width: 12),
                  Expanded(child: backBtn),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSessionAddedCard(GComfortColors c) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, color: c.success, size: 19),
              const SizedBox(width: 8),
              Text(
                'Added in this session (${_sessionAdded.length})',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < _sessionAdded.length; i++) ...[
            if (i > 0) Divider(height: 14, color: c.border),
            Builder(builder: (_) {
              final r = _sessionAdded[i];
              return Row(
                children: [
                  _barcodeChip(MasterProformaService.displayBarcodeFor(r.barcode, type: r.type)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.name,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary),
                        ),
                        Text(
                          [
                            if (r.dose.isNotEmpty) r.dose,
                            r.type,
                            if (r.expiryDate.isNotEmpty) 'Exp: ${_shownExpiry(r.expiryDate)}' else 'No expiry',
                          ].join(' • '),
                          style: TextStyle(fontSize: 12, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        r.qtyAdded > 0 ? '+${r.qtyAdded}' : 'Expiry saved',
                        style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: c.brandStrong),
                      ),
                      Text(
                        'Stock: ${r.newStock}',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.success),
                      ),
                    ],
                  ),
                ],
              );
            }),
          ],
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // MODE 2: EXPRESS (MULTI-MEDICINE)
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildExpressBody(GComfortColors c) {
    if (_expressShowDone) {
      return _buildExpressDoneScreen(c);
    }

    return LayoutBuilder(
      builder: (ctx, constraints) {
        final isWide = constraints.maxWidth >= 920;

        if (isWide) {
          // The catalogue takes the room (names need it); the list keeps a steady width.
          final listWidth = (constraints.maxWidth * 0.40).clamp(400.0, 540.0);
          return Padding(
            padding: const EdgeInsets.all(Gsp.sp4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildExpressSearchPane(c, expandList: true)),
                const SizedBox(width: Gsp.sp3),
                SizedBox(width: listWidth, child: _buildExpressYourListPane(c, expandList: true)),
              ],
            ),
          );
        }

        // Narrow: everything scrolls, the Add button stays pinned at the bottom.
        return Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Gsp.sp3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildExpressSearchPane(c, expandList: false),
                    const SizedBox(height: Gsp.sp3),
                    _buildExpressYourListPane(c, expandList: false, withFooter: false),
                  ],
                ),
              ),
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: SafeArea(top: false, child: _buildExpressFooter(c)),
            ),
          ],
        );
      },
    );
  }

  Widget _buildExpressSearchPane(GComfortColors c, {required bool expandList}) {
    final query = _searchCtrl.text.trim();
    final hasQuery = query.isNotEmpty;
    final results = _showFullList
        ? _searchCatalog(applyTypeFilter: true)
        : (hasQuery ? _searchCatalog(applyTypeFilter: false) : const <Map<String, dynamic>>[]);

    Widget listArea;
    var isTable = false;
    if (!hasQuery && !_showFullList) {
      listArea = _buildSearchIdleHint(c, isExpress: true);
    } else if (results.isEmpty) {
      listArea = _buildNoMatchesState(c, query);
    } else {
      isTable = true;
      listArea = _buildCatalogTable(
        c,
        results,
        expand: expandList,
        showAdminActions: _showFullList && _canManageCatalog,
      );
    }
    // Hints and the "not found" box size to their content; in a fixed-height pane they
    // may scroll instead of overflowing on short windows.
    if (expandList && !isTable) {
      listArea = SingleChildScrollView(child: listArea);
    }

    // Same search + type-pill card as Update Stock.
    return OfficeErpCard(
      expand: expandList,
      toolbar: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(child: _buildSearchField(c)),
              const SizedBox(width: Gsp.sp2),
              _fullListToggleButton(c),
            ],
          ),
          const SizedBox(height: Gsp.sp2),
          _buildTypeFilterPills(c),
          const SizedBox(height: Gsp.sp2),
          Row(
            children: [
              Icon(Icons.playlist_add_check_circle_rounded, size: 15, color: c.brand),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  (hasQuery || _showFullList)
                      ? 'Showing ${results.length} of ${_catalogItems.length} medicines · Enter adds the scanned medicine'
                      : '${_catalogItems.length} medicines · scan box after box (Enter adds) or type a name',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 12.5),
                ),
              ),
            ],
          ),
        ],
      ),
      padding: const EdgeInsets.all(Gsp.sp3),
      child: listArea,
    );
  }

  /// Bulk settings for the whole list as ONE row of shared dropdowns (user, 2026-12-05:
  /// "user cannot even see the med they added" — the old block took a third of the panel).
  /// Same handlers as before (bulk expiry / bulk qty / book month).
  Widget _buildExpressBulkSettings(GComfortColors c) {
    // Expiry for all
    String expiryKey = 'none';
    final be = _expressBulkExpiry;
    if (be != null) {
      expiryKey = 'custom';
      for (final m in const [6, 12, 24, 36]) {
        final t = _addMonths(m);
        if (be.year == t.year && be.month == t.month) expiryKey = '$m';
      }
    }
    final expiryItems = <GmwfSelectItem<String>>[
      const GmwfSelectItem('none', 'Not set', icon: GIcons.close),
      const GmwfSelectItem('6', '6 months', icon: GIcons.event),
      const GmwfSelectItem('12', '1 year', icon: GIcons.event),
      const GmwfSelectItem('24', '2 years', icon: GIcons.event),
      const GmwfSelectItem('36', '3 years', icon: GIcons.event),
      if (expiryKey == 'custom') GmwfSelectItem('custom', _formatDisplayDate(be!), icon: GIcons.calendar),
      const GmwfSelectItem('pick', 'Pick a month…', icon: GIcons.calendar),
    ];

    // Quantity for all
    final bq = _expressBulkQty;
    const presets = [10, 20, 50, 100, 200, 500];
    final qtyKey = bq == null ? 'none' : (presets.contains(bq) ? '$bq' : 'custom');
    final qtyItems = <GmwfSelectItem<String>>[
      const GmwfSelectItem('none', 'Not set', icon: GIcons.close),
      for (final q in presets) GmwfSelectItem('$q', '$q'),
      if (qtyKey == 'custom') GmwfSelectItem('custom', '$bq'),
      const GmwfSelectItem('other', 'Other quantity…', icon: GIcons.edit),
    ];

    // Stock month
    final now = DateTime.now();
    final monthItems = <GmwfSelectItem<String>>[
      GmwfSelectItem('', 'Automatic (${DateFormat('MMM yyyy').format(now)})'),
      for (var i = 1; i <= 11; i++)
        GmwfSelectItem(
          DateFormat('yyyy-MM').format(DateTime(now.year, now.month - i)),
          DateFormat('MMMM yyyy').format(DateTime(now.year, now.month - i)),
        ),
    ];

    return Wrap(
      spacing: Gsp.sp2,
      runSpacing: Gsp.sp2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        GmwfSelect<String>(
          label: 'Expiry for all',
          icon: GIcons.event,
          height: 34,
          enabled: !_isSaving,
          value: expiryKey,
          items: expiryItems,
          onChanged: (k) async {
            if (k == 'none') {
              _applyBulkExpiryToExpressList(null);
            } else if (k == 'pick' || k == 'custom') {
              final picked = await _openExpiryPicker(initialDate: _expressBulkExpiry);
              if (picked != null && mounted) _applyBulkExpiryToExpressList(picked);
            } else {
              _applyBulkExpiryToExpressList(_addMonths(int.parse(k)));
            }
          },
        ),
        GmwfSelect<String>(
          label: 'Quantity for all',
          icon: GIcons.stock,
          height: 34,
          enabled: !_isSaving,
          value: qtyKey,
          items: qtyItems,
          onChanged: (k) async {
            if (k == 'none') {
              _applyBulkQtyToExpressList(null);
            } else if (k == 'other' || k == 'custom') {
              final q = await _askOtherQuantity(c);
              if (q != null && mounted) _applyBulkQtyToExpressList(q);
            } else {
              _applyBulkQtyToExpressList(int.parse(k));
            }
          },
        ),
        GmwfSelect<String>(
          label: 'Stock month',
          icon: GIcons.ledger,
          height: 34,
          enabled: !_isSaving,
          value: _bookMonth ?? '',
          items: monthItems,
          onChanged: (k) => setState(() => _bookMonth = k.isEmpty ? null : k),
        ),
      ],
    );
  }

  Future<int?> _askOtherQuantity(GComfortColors c) async {
    _expressBulkQtyCtrl.text = _expressBulkQty?.toString() ?? '';
    return showDialog<int>(
      context: context,
      builder: (ctx) => GmwfDialog(
        icon: GIcons.edit,
        title: 'Same quantity for every item',
        maxWidth: 360,
        body: TextField(
          controller: _expressBulkQtyCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(labelText: 'Quantity', hintText: 'e.g. 150'),
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v.trim())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Apply to all',
            onPressed: () => Navigator.pop(ctx, int.tryParse(_expressBulkQtyCtrl.text.trim())),
          ),
        ],
      ),
    );
  }
  /// Pinned footer: the warning line and the one primary button (same rules as before).
  Widget _buildExpressFooter(GComfortColors c) {
    final count = _expressList.length;
    final invalidCount = _expressList
        .where((d) =>
            (d.quantity <= 0 && d.expiryDate == null) ||
            _isPastDate(d.expiryDate) ||
            _newBatchExpiryNote(d.catalogItem, d.quantity, d.expiryDate) != null)
        .length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2 + 2, Gsp.sp3, Gsp.sp3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (count > 0 && invalidCount > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: Gsp.sp2),
              child: Row(
                children: [
                  Icon(GIcons.warning, size: 16, color: c.warning),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Text(
                      '$invalidCount item${invalidCount == 1 ? '' : 's'} need a quantity or valid future expiry date.',
                      style: GText.body2Bold(c.warning),
                    ),
                  ),
                ],
              ),
            ),
          SizedBox(
            height: 46,
            width: double.infinity,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                disabledBackgroundColor: c.surfaceSunken,
                disabledForegroundColor: c.textMuted,
                elevation: 0,
                shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
              ),
              onPressed: _canSubmitExpress ? _submitExpress : null,
              icon: _isSaving
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2.5),
                    )
                  : const Icon(GIcons.checkCircle, size: 20),
              label: Text(
                _isSaving
                    ? 'Saving...'
                    : (count == 0
                        ? (_stockNeedsApproval ? 'Send medicines for approval' : 'Add medicines to Stock')
                        : _stockNeedsApproval
                            ? 'Send $count medicine${count == 1 ? '' : 's'} for approval'
                            : 'Add $count medicine${count == 1 ? '' : 's'} to Stock'),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpressYourListPane(GComfortColors c, {required bool expandList, bool withFooter = true}) {
    final count = _expressList.length;

    Widget listContent = _expressList.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Gsp.sp6, horizontal: Gsp.sp4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const GEmptyIllustration(GEmptyIllustrationKind.inventory, size: 96),
                  const SizedBox(height: Gsp.sp3),
                  Text('Your list is empty', style: GText.body1Bold(c.textPrimary)),
                  const SizedBox(height: 2),
                  Text(
                    'Scan barcodes or tap "+ Add" on medicines to build your batch.',
                    textAlign: TextAlign.center,
                    style: GText.body2(c.textSecondary),
                  ),
                ],
              ),
            ),
          )
        : ListView.separated(
            shrinkWrap: !expandList,
            physics: expandList ? null : const NeverScrollableScrollPhysics(),
            itemCount: _expressList.length,
            separatorBuilder: (_, _) => const SizedBox(height: Gsp.sp2),
            itemBuilder: (_, i) => _buildExpressDraftCard(c, _expressList[i]),
          );
    if (expandList && _expressList.isEmpty) {
      listContent = SingleChildScrollView(child: listContent);
    }

    return OfficeErpCard(
      expand: expandList,
      title: 'Your list ($count)',
      subtitle: count == 0
          ? 'Medicines you add show here.'
          : 'Set quantity and expiry, then add them to stock.',
      actions: [
        if (count > 0)
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: c.danger,
              minimumSize: const Size(36, 34),
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _isSaving ? null : _clearExpressList,
            icon: const Icon(Icons.delete_sweep_rounded, size: 18),
            label: Text('Clear all', style: GText.body2Bold(c.danger)),
          ),
      ],
      toolbar: count > 0 ? _buildExpressBulkSettings(c) : null,
      padding: const EdgeInsets.all(Gsp.sp3),
      footer: withFooter ? _buildExpressFooter(c) : null,
      child: listContent,
    );
  }

  Widget _buildExpressDraftCard(GComfortColors c, _ExpressItemDraft draft) {
    final item = draft.catalogItem;
    final currentStock = _currentStockFor(item);
    final qty = draft.quantity;
    final exp = draft.expiryDate;
    final isPast = _isPastDate(exp);
    final isMissingBoth = qty <= 0 && exp == null;
    final tone = isPast ? c.danger : (isMissingBoth ? c.warning : null);
    final dose = _itemDose(item);

    Widget statusLine(IconData? icon, String text, Color color, {bool bold = true}) {
      final style = (bold ? GText.body2Bold(color) : GText.body2(color)).copyWith(fontSize: 12);
      if (icon == null) return Text(text, style: style);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 14, color: color)),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: style)),
        ],
      );
    }

    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2 + 2, Gsp.sp1, Gsp.sp2 + 2),
      decoration: BoxDecoration(
        color: tone == null ? c.surface : tone.withValues(alpha: 0.05),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: tone == null ? c.border : tone.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: _barcodeChip(MasterProformaService.displayBarcode(_itemBarcode(item), _itemType(item))),
              ),
              const SizedBox(width: Gsp.sp2 + 2),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _shownName(item),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GText.body2Bold(c.textPrimary),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _typeBadge(_itemType(item)),
                        if (dose.isNotEmpty) Text(dose, style: GText.caption(c.textSecondary)),
                        _stockStatusPill(c, currentStock),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Remove ${_shownName(item)} from list',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                icon: Icon(GIcons.close, color: c.textMuted, size: 18),
                onPressed: () => _removeExpressItem(draft.keyCode),
              ),
            ],
          ),
          const SizedBox(height: Gsp.sp2),
          // Quantity, expiry and the stock line on ONE row when there is room (user,
          // 2026-12-05: the list must show the medicines that were added).
          Builder(builder: (context) {
            final stepper =                 Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _stepperIconButton(
                      c,
                      icon: Icons.remove_rounded,
                      tooltip: 'Decrease quantity',
                      onTap: qty > 0
                          ? () {
                              final next = qty - 1;
                              draft.qtyController.text = next > 0 ? '$next' : '';
                            }
                          : null,
                      size: 34,
                    ),
                    const SizedBox(width: 4),
                    Semantics(
                      label: 'Quantity for ${_shownName(item)}',
                      textField: true,
                      child: SizedBox(
                        width: 72,
                        height: 34,
                        child: TextField(
                          controller: draft.qtyController,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                          style: GText.body1Bold(c.textPrimary),
                          decoration: _compactInputDecoration(c, hint: 'Qty'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    _stepperIconButton(
                      c,
                      icon: Icons.add_rounded,
                      tooltip: 'Increase quantity',
                      onTap: () => draft.qtyController.text = '${qty + 1}',
                      size: 34,
                      primaryTint: true,
                    ),
                  ],
                );
            final expiry =                 Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 34,
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(44, 34),
                          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
                          backgroundColor: c.surface,
                          foregroundColor: isPast ? c.danger : (exp != null ? c.brandStrong : c.textSecondary),
                          side: BorderSide(color: isPast ? c.danger : (exp != null ? c.brand : c.borderStrong)),
                          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () async {
                          final picked = await _openExpiryPicker(initialDate: exp);
                          if (picked != null && mounted) {
                            setState(() => draft.expiryDate = picked);
                          }
                        },
                        icon: const Icon(GIcons.calendar, size: 15),
                        label: Text(
                          exp != null ? _formatDisplayDate(exp) : 'Expiry date',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    if (exp != null)
                      _clearIconButton(c, tooltip: 'Clear expiry date', onTap: () => setState(() => draft.expiryDate = null)),
                  ],
                );
            final status = isPast
                ? statusLine(GIcons.error, 'Expiry must be after this month.', c.danger)
                : isMissingBoth
                    ? statusLine(GIcons.warning, 'Enter a quantity or pick an expiry date.', c.warning)
                    : _newBatchExpiryNote(item, qty, exp) != null
                        ? statusLine(
                            GIcons.warning,
                            qty > 0 ? 'Choose the expiry month first.' : _newBatchExpiryNote(item, qty, exp)!,
                            c.danger)
                        : (qty > 0 && exp == null)
                        ? statusLine(
                            GIcons.warning,
                            'Stock after adding: $currentStock + $qty = ${currentStock + qty} • joins the batch already here.',
                            c.warning,
                            bold: false,
                          )
                        : qty > 0
                            ? statusLine(null, 'Stock after adding: $currentStock + $qty = ${currentStock + qty}', c.success)
                            : statusLine(null, 'Will update expiry date only (stock stays $currentStock).', c.brandStrong,
                                bold: false);
            return LayoutBuilder(builder: (context, box) {
              if (box.maxWidth >= 430) {
                return Padding(
                  padding: const EdgeInsetsDirectional.only(end: Gsp.sp2),
                  child: Row(children: [
                    stepper,
                    const SizedBox(width: Gsp.sp2),
                    expiry,
                    const SizedBox(width: Gsp.sp3),
                    Expanded(child: status),
                  ]),
                );
              }
              return Padding(
                padding: const EdgeInsetsDirectional.only(end: Gsp.sp2),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [stepper, expiry]),
                  const SizedBox(height: 6),
                  status,
                ]),
              );
            });
          }),
        ],
      ),
    );
  }

  Widget _buildExpressDoneScreen(GComfortColors c) {
    final totalUnits = _expressLastResults.fold<int>(0, (s, r) => s + r.qtyAdded);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 32),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                Container(
                  width: 66,
                  height: 66,
                  decoration: BoxDecoration(
                    color: c.successBg,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.success.withValues(alpha: 0.4), width: 2),
                  ),
                  child: Icon(Icons.check_rounded, color: c.success, size: 36),
                ),
                const SizedBox(height: 14),
                Text(
                  '${_expressLastResults.length} Medicine${_expressLastResults.length == 1 ? '' : 's'} Updated!',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800, color: c.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  totalUnits > 0
                      ? 'Added $totalUnits total units • Saved locally and synced.'
                      : 'Expiry dates updated • Saved locally and synced.',
                  style: TextStyle(fontSize: 14, color: c.textSecondary),
                ),
                const SizedBox(height: 20),
                for (int i = 0; i < _expressLastResults.length; i++) ...[
                  if (i > 0) const SizedBox(height: 8),
                  Builder(builder: (_) {
                    final r = _expressLastResults[i];
                    return Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          _barcodeChip(MasterProformaService.displayBarcodeFor(r.barcode, type: r.type)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.name, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: c.textPrimary)),
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    if (r.dose.isNotEmpty) r.dose,
                                    r.type,
                                    if (r.expiryDate.isNotEmpty) 'Expiry: ${_shownExpiry(r.expiryDate)}' else 'No expiry',
                                  ].join(' • '),
                                  style: TextStyle(fontSize: 12.5, color: c.textSecondary),
                                ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                r.qtyAdded > 0 ? '+${r.qtyAdded}' : 'Expiry saved',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: c.brandStrong),
                              ),
                              Text(
                                'New stock: ${r.newStock}',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.success),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
                ],
                const SizedBox(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: SizedBox(
                        height: 50,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.brand,
                            foregroundColor: c.onBrand,
                            elevation: 0,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: () {
                            setState(() {
                              _expressShowDone = false;
                              _searchCtrl.clear();
                            });
                            WidgetsBinding.instance.addPostFrameCallback((_) => _focusSearch());
                          },
                          icon: const Icon(Icons.add_rounded, size: 20),
                          label: const Text('Add more medicines', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: SizedBox(
                        height: 50,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.textPrimary,
                            side: BorderSide(color: c.borderStrong),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                          ),
                          onPressed: _goBackToInventory,
                          icon: const Icon(Icons.inventory_2_outlined, size: 19),
                          label: const Text('Back to inventory', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════
  // SHARED BUILDING BLOCKS
  // ═══════════════════════════════════════════════════════════════════════════
  Widget _buildSearchField(GComfortColors c) {
    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );
    return Semantics(
      label: 'Search medicine by barcode or name',
      textField: true,
      child: TextField(
        controller: _searchCtrl,
        focusNode: _searchFocusNode,
        textInputAction: TextInputAction.search,
        onSubmitted: _handleSearchSubmitted,
        cursorColor: c.brand,
        style: GText.body1Bold(c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: _hideNames ? 'Scan or type the barcode (e.g. TAB-079 or 079)...' : 'Scan barcode (e.g. TAB-079 or 079) or type medicine name...',
          hintStyle: GText.body2(c.textMuted),
          prefixIcon: Icon(Icons.qr_code_scanner_rounded, color: c.brand, size: 20),
          prefixIconConstraints: const BoxConstraints(minWidth: 42, minHeight: 40),
          suffixIcon: _searchCtrl.text.isNotEmpty
              ? IconButton(
                  tooltip: 'Clear search',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                  icon: Icon(GIcons.close, color: c.textSecondary, size: 18),
                  onPressed: () {
                    _searchCtrl.clear();
                    _focusSearch();
                  },
                )
              : null,
          filled: true,
          fillColor: c.surfaceSunken,
          contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp3),
          border: border(c.borderStrong),
          enabledBorder: border(c.borderStrong),
          focusedBorder: border(c.brand, 2),
        ),
      ),
    );
  }

  /// "Show / Hide full list (n)" — a compact toggle used by both modes.
  Widget _fullListToggleButton(GComfortColors c) {
    return SizedBox(
      height: 32,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 32),
          visualDensity: VisualDensity.compact,
          backgroundColor: _showFullList ? c.brandSoft : c.surface,
          foregroundColor: _showFullList ? c.brandStrong : c.textPrimary,
          side: BorderSide(color: _showFullList ? c.brand : c.borderStrong),
          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        ),
        onPressed: () => setState(() => _showFullList = !_showFullList),
        icon: Icon(_showFullList ? Icons.unfold_less_rounded : GIcons.listView, size: 16),
        label: Text(
          _showFullList
              ? 'Hide full list (${_catalogItems.length})'
              : 'Show full list (${_catalogItems.length})',
          maxLines: 1,
          softWrap: false,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildFullListToggleRow(GComfortColors c) {
    return Row(children: [_fullListToggleButton(c)]);
  }

  /// Medicines per type for the tabs, counted over the current search (display only;
  /// the list itself still comes from [_searchCatalog]).
  Map<String, int> _typeCounts() {
    final base = _searchCatalog(applyTypeFilter: false);
    final counts = <String, int>{for (final t in _availableTypes) t: 0};
    counts['All'] = base.length;
    for (final item in base) {
      final t = _itemType(item);
      if (counts.containsKey(t) && t != 'All') counts[t] = counts[t]! + 1;
      if ((t == 'Drip') && counts.containsKey('Infusion')) counts['Infusion'] = counts['Infusion']! + 1;
    }
    return counts;
  }

  /// Type filter + stock availability filter (`All`, `In stock`, `Not in stock`).
  Widget _buildTypeFilterPills(GComfortColors c) {
    final counts = _typeCounts();
    final stockBase = _searchCatalog(applyTypeFilter: true, applyStockFilter: false);
    final inStockCount = stockBase.where((it) => _currentStockFor(it) > 0).length;
    final outOfStockCount = stockBase.length - inStockCount;

    Widget stockPill(String id, String label, int count, IconData icon) {
      final selected = _stockFilter == id;
      return InkWell(
        onTap: () => setState(() {
          _stockFilter = id;
          _showFullList = true;
        }),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? c.brand : c.surfaceSunken,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: selected ? c.brand : c.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: selected ? c.onBrand : c.textSecondary),
              const SizedBox(width: 5),
              Text(
                '$label ($count)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? c.onBrand : c.textPrimary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            stockPill('all', 'All', stockBase.length, Icons.inventory_2_outlined),
            stockPill('in_stock', 'In stock', inStockCount, Icons.check_circle_outline_rounded),
            stockPill('out_of_stock', 'Not in stock', outOfStockCount, Icons.remove_circle_outline_rounded),
          ],
        ),
        const SizedBox(height: 8),
        StockTypePills(
          types: _availableTypes,
          selected: _availableTypes.contains(_selectedTypeFilter) ? _selectedTypeFilter : _availableTypes.first,
          counts: counts,
          onSelect: (t) => setState(() {
            _selectedTypeFilter = t;
            _showFullList = true;
          }),
        ),
      ],
    );
  }

  Widget _buildSearchIdleHint(GComfortColors c, {required bool isExpress}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp6, horizontal: Gsp.sp5),
      decoration: BoxDecoration(
        color: c.surfaceSunken.withValues(alpha: 0.5),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const GEmptyIllustration(GEmptyIllustrationKind.search, size: 96),
          const SizedBox(height: Gsp.sp3),
          Text(
            isExpress
                ? 'Scan a barcode or type to find medicines'
                : 'Start typing a medicine name or scan its barcode',
            textAlign: TextAlign.center,
            style: GText.body1Bold(c.textPrimary),
          ),
          const SizedBox(height: 2),
          Text(
            'Or tap "Show full list (${_catalogItems.length})" above to browse by medicine type.',
            textAlign: TextAlign.center,
            style: GText.body2(c.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildNoMatchesState(GComfortColors c, String query) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp6, horizontal: Gsp.sp5),
      decoration: BoxDecoration(
        color: c.surfaceSunken.withValues(alpha: 0.5),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(GIcons.searchOff, size: 36, color: c.textMuted),
          const SizedBox(height: Gsp.sp2),
          Text(
            query.isEmpty
                ? 'No medicines in this category'
                : 'No medicine found for "$query"',
            textAlign: TextAlign.center,
            style: GText.body1Bold(c.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            _canRegisterMedicine
                ? 'Check the spelling or register it as a brand-new medicine in the catalog.'
                : 'Check the spelling or barcode number. Only authorized supervisors/admins can register new medicines.',
            textAlign: TextAlign.center,
            style: GText.body2(c.textSecondary),
          ),
          if (query.isNotEmpty)
            ProformaHiddenMatches(
              // Place key (branch@camp): a camp run on its own asks for its own list.
              branchId: ProformaBranchAccess.placeKey(_resolvedBranch(), camp: _stockPool(_resolvedBranch())?.camp) ?? _resolvedBranch(),
              query: query,
              hiddenItems: _hiddenCatalogItems,
            ),
          if (_canRegisterMedicine) ...[
            const SizedBox(height: Gsp.sp4),
            SizedBox(
              height: 38,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: c.brand,
                  foregroundColor: c.onBrand,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                  shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
                ),
                onPressed: _openRegisterNewMedicine,
                icon: const Icon(Icons.add_circle_outline_rounded, size: 19),
                label: const Text('Register new medicine', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Catalogue as a dense ERP table: # · Barcode · Medicine (2 lines + form · dose) ·
  /// Stock · actions · Add. Header stays put while rows scroll. Below 460 px the # and
  /// barcode columns fold into the medicine cell so the name keeps its room.
  Widget _buildCatalogTable(
    GComfortColors c,
    List<Map<String, dynamic>> results, {
    required bool expand,
    required bool showAdminActions,
  }) {
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 460;
      final narrowAdd = box.maxWidth < 560;
      const idxW = 34.0;
      const barW = 80.0;
      final stockW = compact ? 50.0 : 64.0;
      final actW = showAdminActions ? 76.0 : 0.0;
      // Wide enough for "✓ Added" at a larger text size; the label never wraps (it broke
      // into "Adde / d" at 84 px).
      final addW = narrowAdd ? 44.0 : 104.0;
      const gap = Gsp.sp2;

      Widget head(String t, {TextAlign align = TextAlign.start}) => Text(
            t,
            maxLines: 1,
            overflow: TextOverflow.clip,
            softWrap: false,
            textAlign: align,
            style: GText.overline(c.textMuted),
          );

      final header = Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          border: Border(bottom: BorderSide(color: c.border)),
        ),
        child: Row(children: [
          if (!compact) ...[
            SizedBox(width: idxW, child: head('#', align: TextAlign.center)),
            const SizedBox(width: gap),
            SizedBox(width: barW, child: head('BARCODE')),
            const SizedBox(width: gap),
          ],
          Expanded(child: head('MEDICINE')),
          const SizedBox(width: gap),
          SizedBox(width: stockW, child: head('STOCK', align: TextAlign.end)),
          if (showAdminActions) SizedBox(width: actW),
          const SizedBox(width: gap),
          SizedBox(width: addW),
        ]),
      );

      final hideNames = _hideNames;

      Widget row(int i) {
        final item = results[i];
        final barcode = _itemBarcode(item);
        final name = _shownName(item, hide: hideNames);
        final dose = _itemDose(item);
        final type = _itemType(item);
        final qty = _currentStockFor(item);
        final added = _isInExpressList(item);
        final bg = added ? c.brandSoft : (i.isOdd ? c.surfaceSunken.withValues(alpha: 0.35) : c.surface);
        final shownBarcode = MasterProformaService.displayBarcode(barcode, type);
        final detail = [type, if (dose.isNotEmpty) dose].join(' · ');

        final medicineCell = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: dose.isEmpty ? name : '$name · $dose',
              waitDuration: const Duration(milliseconds: 600),
              child: Text(
                name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GText.body2Bold(c.textPrimary).copyWith(height: 1.3),
              ),
            ),
            const SizedBox(height: 2),
            Row(children: [
              if (compact) ...[
                _barcodeChip(shownBarcode, dense: true),
                const SizedBox(width: 6),
              ],
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(color: _getTypeBadgeColor(type), shape: BoxShape.circle),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GText.caption(c.textSecondary).copyWith(fontSize: 11.5),
                ),
              ),
            ]),
          ],
        );

        final addButton = narrowAdd
            ? InkWell(
                onTap: () => _toggleExpressItem(item),
                borderRadius: OfficeErp.radius,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: added ? c.brand : c.surface,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.brand),
                  ),
                  child: Tooltip(
                    message: added ? 'Added — tap to remove' : 'Add',
                    child: Icon(added ? GIcons.check : GIcons.add, size: 17, color: added ? c.onBrand : c.brandStrong),
                  ),
                ),
              )
            : SizedBox(
                height: 32,
                child: added
                    ? FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: c.brand,
                          foregroundColor: c.onBrand,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
                        ),
                        onPressed: () => _toggleExpressItem(item),
                        icon: const Icon(GIcons.check, size: 15),
                        label: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('Added', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                      )
                    : OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.brandStrong,
                          backgroundColor: c.surface,
                          side: BorderSide(color: c.brand),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
                        ),
                        onPressed: () => _toggleExpressItem(item),
                        icon: const Icon(GIcons.add, size: 15),
                        label: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('Add', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ),
              );

        return RepaintBoundary(
          child: Material(
            color: bg,
            child: InkWell(
              hoverColor: c.textPrimary.withValues(alpha: 0.05),
              onTap: () => _toggleExpressItem(item),
              child: Container(
                constraints: const BoxConstraints(minHeight: 52),
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 6),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: c.border.withValues(alpha: 0.7)),
                    left: BorderSide(color: added ? c.brand : Colors.transparent, width: 3),
                  ),
                ),
                child: Row(children: [
                  if (!compact) ...[
                    SizedBox(
                      width: idxW,
                      child: Text('${i + 1}',
                          textAlign: TextAlign.center,
                          style: GText.caption(c.textMuted).copyWith(
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          )),
                    ),
                    const SizedBox(width: gap),
                    SizedBox(
                      width: barW,
                      child: Align(alignment: AlignmentDirectional.centerStart, child: _barcodeChip(shownBarcode)),
                    ),
                    const SizedBox(width: gap),
                  ],
                  Expanded(child: medicineCell),
                  const SizedBox(width: gap),
                  SizedBox(
                    width: stockW,
                    child: Text(
                      qty > 0 ? '$qty' : '—',
                      textAlign: TextAlign.end,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.fade,
                      style: GText.body2Bold(qty > 0 ? c.success : c.textMuted).copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  if (showAdminActions)
                    SizedBox(
                      width: actW,
                      child: PopupMenuButton<String>(
                        tooltip: 'More',
                        padding: EdgeInsets.zero,
                        child: _moreLabel(c),
                        onSelected: (v) {
                          if (v == 'edit') _showEditCatalogMedicineDialog(item);
                          if (v == 'delete') _showDeleteCatalogMedicineDialog(item);
                          if (v == 'history') _showCatalogAuditDialog(item);
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(value: 'edit', child: Row(children: [Icon(GIcons.edit, size: 17, color: c.brand), const SizedBox(width: 10), const Text('Edit catalog medicine')])),
                          PopupMenuItem(value: 'history', child: Row(children: [Icon(GIcons.history, size: 17, color: c.textMuted), const SizedBox(width: 10), const Text('Audit history')])),
                          PopupMenuItem(value: 'delete', child: Row(children: [Icon(GIcons.delete, size: 17, color: c.danger), const SizedBox(width: 10), const Text('Delete from catalog')])),
                        ],
                      ),
                    ),
                  const SizedBox(width: gap),
                  SizedBox(
                    width: addW,
                    child: Align(alignment: AlignmentDirectional.centerEnd, child: addButton),
                  ),
                ]),
              ),
            ),
          ),
        );
      }

      final body = ListView.builder(
        shrinkWrap: !expand,
        itemCount: results.length,
        itemBuilder: (_, i) => row(i),
      );

      return Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: OfficeErp.radius,
          border: Border.all(color: c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          children: [
            header,
            if (expand)
              Expanded(child: body)
            else
              ConstrainedBox(constraints: const BoxConstraints(maxHeight: 360), child: body),
          ],
        ),
      );
    });
  }

  Widget _buildCatalogResultRow(
    GComfortColors c,
    Map<String, dynamic> item, {
    required bool isExpress,
    bool showAdminActions = false,
  }) {
    final barcode = _itemBarcode(item);
    final name = _shownName(item);
    final dose = _itemDose(item);
    final type = _itemType(item);
    final inStockQty = _currentStockFor(item);
    final isAdded = isExpress && _isInExpressList(item);

    return Material(
      color: isAdded ? c.brandSoft : c.surface,
      borderRadius: OfficeErp.radius,
      child: InkWell(
        onTap: () {
          if (isExpress) {
            _toggleExpressItem(item);
          } else {
            _selectForGuided(item);
          }
        },
        hoverColor: c.textPrimary.withValues(alpha: 0.04),
        borderRadius: OfficeErp.radius,
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
          decoration: BoxDecoration(
            borderRadius: OfficeErp.radius,
            border: Border.all(
              color: isAdded ? c.brand : c.border,
              width: isAdded ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              _barcodeChip(MasterProformaService.displayBarcode(barcode, _itemType(item))),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GText.body1Bold(c.textPrimary),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _typeBadge(type),
                        if (dose.isNotEmpty)
                          Text(dose, style: GText.caption(c.textSecondary).copyWith(fontSize: 12)),
                        _stockStatusPill(c, inStockQty),
                      ],
                    ),
                  ],
                ),
              ),
              if (showAdminActions)
                PopupMenuButton<String>(
                  tooltip: 'More',
                  child: _moreLabel(c),
                  onSelected: (v) {
                    if (v == 'edit') _showEditCatalogMedicineDialog(item);
                    if (v == 'delete') _showDeleteCatalogMedicineDialog(item);
                    if (v == 'history') _showCatalogAuditDialog(item);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Row(children: [Icon(GIcons.edit, size: 17, color: c.brand), const SizedBox(width: 10), const Text('Edit catalog medicine')])),
                    PopupMenuItem(value: 'history', child: Row(children: [Icon(GIcons.history, size: 17, color: c.textMuted), const SizedBox(width: 10), const Text('View audit history')])),
                    PopupMenuItem(value: 'delete', child: Row(children: [Icon(GIcons.delete, size: 17, color: c.danger), const SizedBox(width: 10), const Text('Delete from catalog')])),
                  ],
                ),
              const SizedBox(width: Gsp.sp2),
              if (isExpress)
                SizedBox(
                  height: 36,
                  child: isAdded
                      ? ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.brand,
                            foregroundColor: c.onBrand,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: () => _toggleExpressItem(item),
                          icon: const Icon(Icons.check_rounded, size: 17),
                          label: const Text('Added', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                        )
                      : OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: c.brandStrong,
                            backgroundColor: c.surface,
                            side: BorderSide(color: c.brand),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          onPressed: () => _toggleExpressItem(item),
                          child: const Text('+ Add', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                        ),
                )
              else
                SizedBox(
                  height: 36,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: c.brand,
                      foregroundColor: c.onBrand,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                      shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
                    ),
                    onPressed: () => _selectForGuided(item),
                    child: const Text('Select', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Visual Chips & Controls ───────────────────────────────────────────────
  /// Barcode tag (TAB-001). One line always: never wraps, at least 64 px wide.
  Widget _barcodeChip(String barcode, {bool large = false, bool dense = false}) {
    final c = context.comfort;
    return Container(
      constraints: BoxConstraints(minWidth: dense ? 0 : (large ? 76 : 64)),
      padding: EdgeInsets.symmetric(
        horizontal: large ? 10 : (dense ? 5 : 7),
        vertical: large ? 5 : (dense ? 1 : 3),
      ),
      decoration: BoxDecoration(
        color: c.brandSoft,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: c.brand.withValues(alpha: 0.30)),
      ),
      child: Text(
        // TAB-001 / SYP-401: form code from the catalogue when the caller passed a bare number.
        MasterProformaService.displayBarcodeFor(barcode),
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.fade,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: large ? 14 : (dense ? 10.5 : 12),
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          height: 1.25,
          color: c.brandStrong,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }

  Widget _stockStatusPill(GComfortColors c, int qty, {bool large = false}) {
    final inStock = qty > 0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: large ? 10 : 7, vertical: large ? 4 : 1),
      decoration: BoxDecoration(
        color: inStock ? c.success.withValues(alpha: 0.12) : c.surfaceSunken,
        borderRadius: Gr.chip,
      ),
      child: Text(
        inStock ? 'In stock: $qty' : 'Not in stock',
        maxLines: 1,
        softWrap: false,
        style: GText.caption(inStock ? c.success : c.textSecondary).copyWith(
          fontSize: large ? 12.5 : 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _typeBadge(String type) {
    final color = _getTypeBadgeColor(type);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        type,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color, height: 1.4),
      ),
    );
  }

  Widget _stepperIconButton(
    GComfortColors c, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    double size = 44,
    bool primaryTint = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: onTap == null
                ? c.surfaceSunken
                : (primaryTint ? c.brandSoft : c.surface),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: onTap == null
                  ? c.border
                  : (primaryTint ? c.brand.withValues(alpha: 0.45) : c.borderStrong),
            ),
          ),
          child: Icon(
            icon,
            size: 22,
            color: onTap == null
                ? c.textMuted
                : (primaryTint ? c.brandStrong : c.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _actionChipButton(
    GComfortColors c, {
    required String label,
    required VoidCallback? onTap,
    bool isMuted = false,
  }) {
    return SizedBox(
      height: _chipHeight,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, _chipHeight),
          visualDensity: VisualDensity.compact,
          backgroundColor: isMuted ? c.surfaceSunken : c.surface,
          foregroundColor: isMuted ? c.textSecondary : c.brandStrong,
          side: BorderSide(color: isMuted ? c.borderStrong : c.brand.withValues(alpha: 0.45)),
          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        ),
        onPressed: onTap,
        child: Text(label, maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      ),
    );
  }

  static const double _chipHeight = 34;

  /// One compact choice chip (selected = filled brand). Used by the quick quantity /
  /// expiry choices and the "Pick date" button.
  Widget _compactChip(
    GComfortColors c, {
    required String label,
    required bool selected,
    required VoidCallback? onTap,
    IconData? icon,
  }) {
    return SizedBox(
      height: _chipHeight,
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(40, _chipHeight),
          visualDensity: VisualDensity.compact,
          backgroundColor: selected ? c.brand : c.surface,
          foregroundColor: selected ? c.onBrand : c.textPrimary,
          disabledForegroundColor: c.textMuted,
          side: BorderSide(color: selected ? c.brand : c.borderStrong),
          shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3 - 2),
        ),
        onPressed: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: selected ? c.onBrand : c.brand),
              const SizedBox(width: 5),
            ],
            Text(label, maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  // Visible word, not a bare ✕ (user, 2026-12-05: no hover-only controls).
  Widget _clearIconButton(GComfortColors c, {required String tooltip, required VoidCallback onTap}) {
    return TextButton.icon(
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        foregroundColor: c.textSecondary,
      ),
      icon: Icon(GIcons.close, size: 14, color: c.textMuted),
      label: Text('Clear', semanticsLabel: tooltip, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
      onPressed: onTap,
    );
  }

  /// "More ▾" instead of a bare ⋮ (user, 2026-12-05).
  Widget _moreLabel(GComfortColors c) => Container(
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text('More', style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
          Icon(GIcons.chevronDown, size: 14, color: c.textSecondary),
        ]),
      );

  InputDecoration _compactInputDecoration(GComfortColors c, {required String hint}) {
    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
          borderRadius: OfficeErp.radius,
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      hintText: hint,
      hintStyle: GText.body2(c.textMuted),
      isDense: true,
      filled: true,
      fillColor: c.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      border: border(c.borderStrong),
      enabledBorder: border(c.borderStrong),
      focusedBorder: border(c.brand, 2),
    );
  }

  Widget _expiryQuickChip(
    GComfortColors c,
    String label,
    DateTime targetDate,
    DateTime? selected,
    ValueChanged<DateTime> onSelected,
  ) {
    final isMatch = selected != null &&
        selected.year == targetDate.year &&
        selected.month == targetDate.month &&
        selected.day == targetDate.day;
    return _compactChip(c, label: label, selected: isMatch, onTap: () => onSelected(targetDate));
  }

  Widget _infoTag(GComfortColors c, IconData icon, String label, {Color? highlight}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: (highlight ?? c.borderStrong).withValues(alpha: highlight != null ? 0.35 : 1)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: highlight ?? c.textSecondary),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: highlight ?? c.textPrimary),
          ),
        ],
      ),
    );
  }

  /// One shared per-form colour table (MedicineIconBadge), already split light / dark.
  Color _getTypeBadgeColor(String type) =>
      MedicineIconBadge.typeColor(type.trim(), dark: _isDark);
}


/// Dialog shell of `lib/pages/office/offboard_dialog.dart`: icon tile + title +
/// subtitle + close in a bordered header, scrolling body, bordered footer with
/// the buttons at the end. Colours come from the active theme only.
class _AddMedDialogShell extends StatelessWidget {
  final IconData icon;
  final Color? tone;
  final String title;
  final String? subtitle;
  final Widget body;
  final List<Widget> actions;
  final double maxWidth;

  const _AddMedDialogShell({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.tone,
    this.subtitle,
    this.maxWidth = 520,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return GmwfDialog(
      icon: icon,
      tone: tone,
      title: title,
      subtitle: subtitle,
      maxWidth: maxWidth,
      actions: actions,
      body: DefaultTextStyle.merge(
        style: TextStyle(color: c.textPrimary),
        child: body,
      ),
    );
  }
}

/// One labelled row of the express "same for every item" card: icon + label in a
/// fixed column on the left, controls on the right. Below 440 px the label sits
/// above the controls.
