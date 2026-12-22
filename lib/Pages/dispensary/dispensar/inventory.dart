// lib/pages/dispensary/dispensar/inventory.dart

import 'package:gmwf/services/branch_records.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/widgets/gmwf_notify.dart';
import 'package:gmwf/services/branch_lock.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:rxdart/rxdart.dart';
import 'dart:async';
import 'inventory_update.dart';
import 'medicine_ledger.dart';
import 'add_medicine_page.dart';
import 'stock_check_report.dart';
import '../widgets/medicine_icon_badge.dart';
import '../widgets/batch_tools_dialogs.dart';
import '../widgets/remove_stock_dialog.dart';
import '../widgets/expiry_month_picker.dart';
import 'package:gmwf/services/stock/batch_merge.dart';
import 'package:gmwf/services/stock/stock_removal.dart';
import 'package:gmwf/services/stock/stock_move_class.dart';
import 'package:gmwf/services/stock/stock_add_approval.dart';
import 'package:gmwf/services/stock/stock_request_list.dart';
import 'package:gmwf/services/stock/medicine_name_gate.dart';
import 'package:gmwf/services/branch_desk_settings.dart';
import 'package:gmwf/services/stock/nebulization_kit.dart';
import 'package:gmwf/pages/request.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/request_approval_rules.dart';
import 'package:gmwf/services/request_decision_recorder.dart';
import 'package:gmwf/services/camp_session_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_actions.dart';
import 'package:gmwf/services/stock/expiry_format.dart';
import 'package:gmwf/services/stock/expiry_rules.dart';
import 'package:gmwf/services/stock/expiry_service.dart';
import 'package:gmwf/services/stock/inventory_entry_checks.dart';
import 'package:gmwf/services/stock/stock_empty_duplicates.dart';
import 'package:gmwf/services/stock/stock_month_book.dart';
import 'expiry_page.dart';
import 'package:gmwf/services/stock/stock_authority.dart';
import 'package:gmwf/services/stock/stock_ledger.dart';
import 'package:gmwf/services/stock/proforma_branch_access.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_menu_button.dart';
import 'package:gmwf/services/stock/stock_movement.dart';
import 'package:gmwf/services/stock/stock_log.dart';
import 'package:gmwf/services/stock/stock_log_display.dart';
import 'package:gmwf/services/stock/stock_base_log.dart';
import 'package:gmwf/services/stock/stock_change_story.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_request_wipe_guard.dart';
import 'package:gmwf/services/stock/stock_delete_archive.dart';
import 'package:gmwf/pages/dispensary/widgets/deleted_batches_view.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'package:gmwf/services/stock/stock_sync.dart';
import 'package:gmwf/services/stock/stock_wipe_service.dart';
import 'package:gmwf/widgets/global_module_wrapper.dart';
import 'package:gmwf/widgets/app_back_button.dart';
import 'package:gmwf/widgets/camp_selector_chip.dart';
import 'package:gmwf/utils/string_similarity_helper.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/services/sync_service.dart';
import 'package:gmwf/services/auto_update_service.dart';
import 'inventory_pdf_helper.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:gmwf/widgets/blurred_dialog_observer.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';

class InventoryPage extends StatefulWidget {
  final String branchId;
  final bool isAdmin;
  final bool isDispenser;
  final bool isEmbedded;
  final bool isSupervisor;
  final bool isDoctor;
  final bool isReadOnly;
  final String? initialTabKey;

  /// Opens the list already searched for this medicine (a restock message leads here).
  final String? initialSearch;

  const InventoryPage({
    super.key,
    required this.branchId,
    this.isAdmin = false,
    this.isDispenser = false,
    this.isEmbedded = false,
    this.isSupervisor = false,
    this.isDoctor = false,
    this.isReadOnly = false,
    this.initialTabKey,
    this.initialSearch,
  });

  static bool isHigherAuthorityRole(Map<dynamic, dynamic>? userData) {
    final raw = userData == null ? '' : (userData['role'] ?? userData['userRole'] ?? '').toString();
    // Same rule as the service-side check, so the screen and the service never disagree.
    return StockAuthority.isHigherAuthorityRole(raw);
  }

  static bool canDeleteInventoryItemFromRole(Map<dynamic, dynamic>? userData) =>
      isHigherAuthorityRole(userData);

  static bool canRegisterMedicineFromRole(Map<dynamic, dynamic>? userData) {
    final raw = userData == null ? '' : (userData['role'] ?? userData['userRole'] ?? '').toString();
    final role = raw.trim().toLowerCase();
    if (role.isEmpty) return false;

    // Explicitly exclude dispensary staff roles
    if (role == 'dispenser' ||
        role.contains('dispens') ||
        role == 'doctor' ||
        role.contains('doctor') ||
        role == 'receptionist' ||
        role.contains('receptionist') ||
        role == 'rec+dis' ||
        role == 'doc+dis' ||
        role == 'doc+rec' ||
        role == 'doc+rec+dis') {
      return false;
    }

    // Who may register a brand-new medicine (user, 2026-12-05): HQ level and Branch
    // Managers only. Supervisors and desk staff may not (they request it from HQ).
    if (role.contains('supervisor')) return false;
    return role == 'branch manager' ||
        role == 'branch_manager' ||
        role == 'bm' ||
        role.contains('branch manager') ||
        role.contains('branch_manager') ||
        role == 'hq manager' ||
        role == 'hq_manager' ||
        role == 'hqmanager' ||
        role == 'headquarters manager' ||
        role.contains('headquarters') ||
        role.contains('hq') ||
        role == 'chairman' ||
        role == 'ceo' ||
        role == 'president' ||
        role == 'director' ||
        role.contains('admin') ||
        role == 'manager';
  }

  @override
  State<InventoryPage> createState() => _InventoryPageState();
}

class _InventoryPageState extends State<InventoryPage>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  // ── Palette ───────────────────────────────────────────────────────────────
  Color get _teal => context.comfort.brand;
  Color get _tealDark => context.comfort.brandStrong;
  // All colours come from the active theme (GMWF / Nexus / Twilight, light or dark).
  Color get _white => context.comfort.surface;
  Color get _green600 => context.comfort.success;
  Color get _red => context.comfort.danger;
  Color get _amber => context.comfort.warning;
  Color get _indigo => context.comfort.info;
  Color get _textDark => context.comfort.textPrimary;
  Color get _textMid => context.comfort.textSecondary;
  Color get _textLight => context.comfort.textMuted;
  Color get _border => context.comfort.border;
  Color get _shadow => context.comfort.textPrimary;

  /// Follows the theme actually shown (not a stored flag), so alpha choices
  /// match what is on screen.
  bool get _isDark => Theme.of(context).brightness == Brightness.dark;

  bool get _canDeleteInventoryItem {
    if (widget.isAdmin) return true;
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ?? Hive.box('app_settings').get('currentUser');
        if (uData is Map) {
          return InventoryPage.canDeleteInventoryItemFromRole(Map<dynamic, dynamic>.from(uData));
        }
      }
    } catch (_) {}
    return false;
  }

  /// Executive / dashboard higher-authority users (Chairman, HQ Manager, Admin, CEO, etc.).
  bool get _isHigherAuthority =>
      !widget.isDoctor && !widget.isDispenser && !widget.isReadOnly && (widget.isAdmin || _canDeleteInventoryItem);

  bool get _isDoctorUser {
    if (widget.isDoctor) return true;
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ?? Hive.box('app_settings').get('currentUser');
        if (uData is Map) {
          final r = (uData['role'] ?? uData['userRole'] ?? '').toString().trim().toLowerCase();
          return r == 'doctor' || r.contains('doctor');
        }
      }
    } catch (_) {}
    return false;
  }

  bool get _isSupervisorUser {
    if (widget.isSupervisor) return true;
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ?? Hive.box('app_settings').get('currentUser');
        if (uData is Map) {
          final r = (uData['role'] ?? uData['userRole'] ?? '').toString().trim().toLowerCase();
          return r == 'supervisor' || r.contains('supervisor');
        }
      }
    } catch (_) {}
    return false;
  }

  bool get _isManager => !widget.isAdmin && !widget.isDispenser;
  bool get _isSupervisorOrReadOnly => _isSupervisorUser || widget.isReadOnly || _isDoctorUser;

  /// Direct edit is strictly reserved for Admins, Global Admins, Chairmen, HQ Managers & Supervisors.
  /// Doctors are restricted to viewing stock and requesting restock.
  /// Dispensers are explicitly barred from direct edits and must use "Update Stock" for approval.
  bool get _isDirectEditAllowed {
    if (widget.isReadOnly) return false;
    if (widget.isDispenser) return false;
    if (_isDoctorUser) return false;
    return widget.isAdmin || widget.isSupervisor;
  }

  bool get _canRegisterMedicine {
    if (widget.isReadOnly || widget.isDispenser || _isDoctorUser) return false;
    if (widget.isAdmin) return true;
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ?? Hive.box('app_settings').get('currentUser');
        if (uData is Map) {
          return InventoryPage.canRegisterMedicineFromRole(Map<dynamic, dynamic>.from(uData));
        }
      }
    } catch (_) {}
    return false;
  }

  static const _editRequestTypes = {'edit_medicine', 'delete_medicine', BatchMerge.requestType, StockRemoval.requestType};

  /// Requests listed here: edits, deletes, merges, and new stock that waits for approval
  /// (branch setting "New stock needs approval", 2026-12-09).
  static bool _isStockRequest(Map<String, dynamic> data) =>
      _editRequestTypes.contains(data['requestType']?.toString() ?? '') || StockAddApproval.isOurs(data);

  late final TabController _tabCtrl;
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (mounted) {
        setState(() {
          _displayLimit = 50;
          _processData();
        });
      }
    });
  }

  String _filterType = 'All';
  String _filterBatch = 'All Batches';
  bool _mergeByFormula = false;
  bool _filterMissingBarcodeOnly = false;
  String _sortField = 'name';
  bool _isAscending = true;
  int _page = 0;
  final int _perPage = 25;
  List<String> _batchKeys = ['All Batches'];
  String? _selectedCampFilter;
  final ScrollController _scrollController = ScrollController();
  int _displayLimit = 50;
  bool _isExportingPdf = false;
  bool _isExportingExcel = false;
  bool _isRefreshingInventory = false;
  bool _isDeletingBatches = false;
  DateTime? _lastManualRefreshAt;
  bool _isSelectMode = false;
  final Set<String> _selectedBatchKeys = {};

  /// "Each expiry month" view (supervisors, managers, HQ only). Off = one row per medicine
  /// with a "See n batches" button (user, 2026-12-10); dispensing desks always see that.
  bool _eachExpiryView = false;

  bool get _mayPickListView => !MedicineNameGate.appliesToRole(LocalStorageService.getActiveUserRole());

  /// One row per medicine. Picking one expiry month, "To check" and selecting rows to delete
  /// work on single batches, so they show the per-expiry rows.
  bool get _perMedicineView =>
      !_mergeByFormula &&
      !(_eachExpiryView && _mayPickListView) &&
      _filterBatch == 'All Batches' &&
      !_filterNeedsLookOnly &&
      !_isSelectMode;

  bool get _allFilteredSelected =>
      _filteredBatches.isNotEmpty &&
      _filteredBatches.every((b) => _selectedBatchKeys.contains(b['batchKey']?.toString()));

  void _toggleSelectAll() {
    setState(() {
      if (_allFilteredSelected) {
        for (final b in _filteredBatches) {
          final key = (b['batchKey'] ?? '').toString();
          _selectedBatchKeys.remove(key);
        }
      } else {
        for (final b in _filteredBatches) {
          final key = (b['batchKey'] ?? '').toString();
          if (key.isNotEmpty) _selectedBatchKeys.add(key);
        }
      }
    });
  }

  void _toggleSelectItem(String batchKey) {
    if (batchKey.isEmpty) return;
    setState(() {
      if (_selectedBatchKeys.contains(batchKey)) {
        _selectedBatchKeys.remove(batchKey);
      } else {
        _selectedBatchKeys.add(batchKey);
      }
    });
  }

  // Cached state for performance/lazy loading
  List<Map<String, dynamic>> _rawItems = [];
  List<Map<String, dynamic>> _groupedBatches = [];
  List<Map<String, dynamic>> _filteredBatches = [];
  List<Map<String, dynamic>> _displayItems = [];

  // ── Sync & Stream Management ─────────────────────────────────────────────
  StreamSubscription? _fireInvSub;
  StreamSubscription? _logCombinedSub;
  final _logState = BehaviorSubject<List<Map<String, dynamic>>>();

  final List<String> _types = [
    'All', 'Tablet', 'Capsule', 'Syrup', 'Injection', 'Infusion',
    'Drip Set', 'Syringe', 'Cannula', 'Needle', 'Nebulization', 'Dressing Item', 'Consumables', 'Others',
  ];

  // ── Proforma per branch (user, 2026-12-05) ────────────────────────────────
  // Medicines HQ hid for this branch are left out of the list, and a type whose catalogue
  // medicines are ALL hidden (e.g. infusions outside Karachi) is left out of the type filter.
  // Stock is never touched. Higher authority can show them again with "Show hidden".
  List<String> _typeOptions = const [];
  Map<String, int> _typeCounts = const {};
  int _hiddenInList = 0;
  bool _showHiddenMeds = false;

  /// Branch whose hiding applies (null in All Branches mode: nothing is hidden there).
  String? get _hideBranch => _isAllBranchesMode ? null : _effectiveBranchId;

  String _typeOptionsKey = '';

  List<String> _computeTypeOptions() {
    final b = _hideBranch;
    final key = '$b|${ProformaBranchAccess.revision.value}|$_showHiddenMeds';
    if (key == _typeOptionsKey && _typeOptions.isNotEmpty) return _typeOptions;
    _typeOptionsKey = key;
    if (b == null || _showHiddenMeds) return _types;
    final hidden = ProformaBranchAccess.hiddenBarcodes(b);
    if (hidden.isEmpty) return _types;
    final cat = MasterProformaService.getAllProformaItems();
    return [
      for (final t in _types)
        if (t == 'All' ||
            _typeShown(ProformaBranchAccess.barcodesOfType(t, catalogue: cat), hidden))
          t,
    ];
  }

  static bool _typeShown(List<String> codes, Set<String> hidden) => codes.isEmpty || codes.any((c) => !hidden.contains(c));

  void _onProformaAccessChanged() {
    if (!mounted) return;
    setState(_processData);
  }

  @override
  void initState() {
    super.initState();
    final firstSearch = (widget.initialSearch ?? '').trim();
    if (firstSearch.isNotEmpty) _searchCtrl.text = firstSearch;
    // One list drives the sidebar, the phone tab strip and the tab views, so they can never
    // disagree (the Supervisor's sidebar listed tabs the view did not build).
    final keys = _tabKeys;
    final tabCount = keys.length;
    var initialIndex = 0;
    if (widget.initialTabKey == 'add_medicine' && keys.contains('add')) initialIndex = keys.indexOf('add');
    if (widget.initialTabKey == 'expiry' && keys.contains('expiry')) initialIndex = keys.indexOf('expiry');
    _tabCtrl = TabController(length: tabCount, initialIndex: initialIndex, vsync: this);
    _tabCtrl.addListener(() {
      if (mounted && !_tabCtrl.indexIsChanging) {
        debugPrint('[InventoryPage] tab -> ${_tabCtrl.index}'
            ' (previous ${_tabCtrl.previousIndex}) from: '
            '${StackTrace.current.toString().split("\n").skip(1).take(4).map((l) => l.trim()).join(" <- ")}');
        setState(() {});
      }
    });
    _scrollController.addListener(_onScroll);

    final isHqOrAdmin = _isHigherAuthority;
    final initBranch = _effectiveBranchId;
    final active = _isAllBranchesMode ? null : CampSessionService.getActiveCamp(initBranch);
    final availableOptions = CampSessionService.getAvailableCampOptions();
    final branchCamps = _isAllBranchesMode ? const <Map<String, dynamic>>[] : CampSessionService.getCampsForBranch(initBranch);
    final hasCamps = !_isAllBranchesMode &&
        (CampSessionService.hasCampsForBranch(initBranch) || initBranch.contains('karachi')) &&
        branchCamps.isNotEmpty;
    // Doctor and dispensar desks always look at their own pool (this PC's active camp), the
    // same pool the doctor's panel and the dispense use — never "all camps" added together,
    // even when the logged-in user is an admin running a desk.
    _selectedCampFilter = !hasCamps
        ? 'all'
        : (isHqOrAdmin && !_isDeskView
            ? 'all'
            : ((active != null && active.isNotEmpty)
                ? active
                : (availableOptions.isNotEmpty ? availableOptions.first['id'] : 'all')));
    if (hasCamps && !_campAllowed(_selectedCampFilter ?? 'all')) {
      _selectedCampFilter = BranchLock.lockCamp(
          _selectedCampFilter, branchCamps.map((m) => (m['id'] ?? '').toString()),
          assigned: BranchLock.myCamps(), active: active);
    }

    CampSessionService.activeCampNotifier.addListener(_onActiveCampChanged);
    RealtimeManager.isLanHealthyNotifier.addListener(_onLanHealthChanged);
    ProformaBranchAccess.revision.addListener(_onProformaAccessChanged);
    // "Dispenser sees medicine names" switched at HQ: names / barcodes change at once.
    BranchDeskSettings.revision.addListener(_onDeskSettingsChanged);

    _initSync();
    if (!_isAllBranchesMode && initBranch.contains('karachi')) {
      LocalStorageService.healKarachiSplitInventory();
    }

    // Cache database loading
    // Kept so dispose() removes the listener from the same listenable (a fresh one removed
    // nothing, leaking a stock-box watcher each time this screen was opened).
    if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
      _stockListenable = Hive.box(LocalStorageService.stockBox).listenable()
        ..addListener(_debouncedLoadDataFromHive);
      _loadDataFromHive();
      // If an executive switched to a branch whose stock isn't cached locally yet, pull from Firestore once.
      if (isHqOrAdmin && !_isAllBranchesMode && _rawItems.isEmpty && Firebase.apps.isNotEmpty) {
        unawaited(_refreshInventory(showToast: false));
      }
    } else {
      LocalStorageService.ensureBoxOpen(LocalStorageService.stockBox).then((box) {
        if (mounted && box.isOpen) {
          _stockListenable = box.listenable()..addListener(_debouncedLoadDataFromHive);
          _loadDataFromHive();
        }
      });
    }
    // A desk compares its list with the server when the screen opens (no Refresh needed).
    if (_isDeskView) StockSync.autoCheck(widget.branchId);
    // The stock book also needs its movements box; reload once both are open.
    if (!StockLedger.isOpen) {
      StockLedger.ensureOpen().then((_) {
        if (mounted) _loadDataFromHive();
      }).catchError((Object e) {
        debugPrint('[Inventory] Stock book open failed: $e');
      });
    }
  }

  /// True when the top-bar branch selector is set to "All Branches" (no single branch selected).
  /// Branch lock (user, 2026-12-04): non-HQ users only ever see their own branch.
  String get _scopedBranchId => BranchLock.scopeBranch(widget.branchId);

  /// Branch lock: dispensary staff only see their own camp(s); HQ and other roles unchanged.
  bool _campAllowed(String id) {
    if (BranchLock.canPickOtherBranches() || !BranchLock.isCampBoundRole()) return true;
    final camps = CampSessionService.getCampsForBranch(_effectiveBranchId).map((m) => (m['id'] ?? '').toString()).toList();
    return BranchLock.lockCamp(id, camps,
            assigned: BranchLock.myCamps(), active: CampSessionService.getActiveCamp(_effectiveBranchId)) ==
        id;
  }

  bool get _isAllBranchesMode {
    final b = _scopedBranchId.trim().toLowerCase();
    return b.isEmpty || b == 'all' || b == 'global' || b == 'unknown';
  }

  List<String> _allKnownBranchIds() {
    final ids = <String>{};
    for (final b in LocalStorageService.getLocalBranchesList()) {
      final norm = StockPool.normalizeBranch(b['id']?.toString());
      if (norm.isNotEmpty && norm != 'all' && norm != 'global' && norm != 'unknown') {
        ids.add(norm);
      }
    }
    if (StockLedger.isOpen) {
      for (final it in StockLedger.items()) {
        final norm = StockPool.normalizeBranch(it['branchId']?.toString());
        if (norm.isNotEmpty && norm != 'all' && norm != 'global' && norm != 'unknown') {
          ids.add(norm);
        }
      }
    }
    return ids.toList()..sort();
  }

  void _onLanHealthChanged() {
    if (!mounted) return;
    debugPrint('[Inventory] LAN Health changed: ${RealtimeManager.isLanHealthyNotifier.value}. Refreshing inventory sync state...');
    _fireInvSub?.cancel();
    _logCombinedSub?.cancel();
    _initSync();
  }

  /// A doctor or dispensar desk: shows exactly one pool, the desk's own.
  bool get _isDeskView => widget.isDoctor || widget.isDispenser;

  void _onActiveCampChanged() {
    if (!mounted || (_isHigherAuthority && !_isDeskView) || _isAllBranchesMode) return;
    final active = CampSessionService.getActiveCamp(_effectiveBranchId);
    if (active != null && active.isNotEmpty && active != _selectedCampFilter) {
      setState(() {
        _selectedCampFilter = active;
      });
      _loadDataFromHive();
    }
  }

  @override
  void didUpdateWidget(covariant InventoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      _fireInvSub?.cancel();
      _logCombinedSub?.cancel();
      _selectedCampFilter = 'all';
      if (!_campAllowed('all')) {
        _selectedCampFilter = BranchLock.lockCamp(
            'all', CampSessionService.getCampsForBranch(_effectiveBranchId).map((m) => (m['id'] ?? '').toString()),
            assigned: BranchLock.myCamps(), active: CampSessionService.getActiveCamp(_effectiveBranchId));
      }
      _selectedBatchKeys.clear();
      _isSelectMode = false;
      _rawItems.clear();
      _groupedBatches.clear();
      _filteredBatches.clear();
      _displayItems.clear();
      _initSync();
      _loadDataFromHive();
      if (_isHigherAuthority && !_isAllBranchesMode && _rawItems.isEmpty && Firebase.apps.isNotEmpty) {
        unawaited(_refreshInventory(showToast: false));
      }
    }
  }

  /// Strictly follows the branch passed by the top-bar branch selector (never silently
  /// substitutes another branch's data when a specific branch is selected).
  // ── Medicine names for the dispenser (user, 2026-12-09) ─────────────────────
  /// Whether this user sees barcodes instead of names for a row: the rule of the row's own
  /// branch / camp (HQ / the Chairman set it in Branches management › Medicines).
  bool _hideFor(Map b) {
    final pool = StockPool.fromKey(b['pool']?.toString());
    if (pool != null) return MedicineNameGate.hidesNames(pool.branch, camp: pool.camp);
    final branch = _isAllBranchesMode ? (b['branchId'] ?? _effectiveBranchId).toString() : _effectiveBranchId;
    final camp = (b['campId'] ?? b['dispensaryId'] ?? _selectedCampFilter)?.toString();
    return MedicineNameGate.hidesNames(branch, camp: camp);
  }

  /// What the screen shows for a medicine: its name, or its barcode (TAB-001) while names
  /// are hidden. Display only: records, logs and requests keep the real name.
  String _shownName(Map b, {String? name}) =>
      MedicineNameGate.labelOf(b, hide: _hideFor(b), name: name ?? (b['name'] ?? b['formula'] ?? '').toString());

  /// The medicine of an activity-log line: its name, or its barcode while names are hidden
  /// (looked up by name when the line carries no barcode).
  String _logShownName(Map data, String title, String type) {
    if (!_hideFor(data)) return title;
    final details = data['details'];
    final code = [
      data['barcode'],
      data['medicineCode'],
      data['rollNo'],
      if (details is Map) details['barcode'],
    ].map((v) => (v ?? '').toString().trim()).firstWhere(
          (v) => MasterProformaService.normalizeProformaBarcode(v) != null,
          orElse: () => '',
        );
    if (code.isNotEmpty) return MedicineNameGate.label(hide: true, name: title, barcode: code, type: type);
    final pool = StockPool.fromKey(data['pool']?.toString());
    return MedicineNameGate.labelByName(
      hide: true,
      name: title,
      branchId: pool?.branch ?? (data['branchId'] ?? _effectiveBranchId).toString(),
      camp: pool?.camp ?? (data['campId'] ?? data['dispensaryId'])?.toString(),
      type: type,
    );
  }

  void _onDeskSettingsChanged() {
    if (!mounted) return;
    setState(_processData);
  }

  String get _effectiveBranchId {
    final b = _scopedBranchId.trim().toLowerCase();
    if (b.isEmpty || b == 'all' || b == 'global' || b == 'unknown') return 'all';
    return CampSessionService.isKarachiFamily(b) ? 'karachi' : b;
  }

  // ── Stock book pools ──────────────────────────────────────────────────────
  /// The pools this screen shows: ONLY the selected branch's pool(s) when a branch is
  /// chosen in the top bar, or all local branch pools when "All Branches" is chosen.
  List<StockPool> _viewPools() {
    if (_isAllBranchesMode) {
      final byKey = <String, StockPool>{};
      for (final b in _allKnownBranchIds()) {
        for (final p in StockPool.allFor(b)) {
          byKey[p.key] = p;
        }
      }
      return byKey.values.toList()..sort((a, b) => a.key.compareTo(b.key));
    }
    final branch = _effectiveBranchId;
    final sel = (_selectedCampFilter ?? '').trim();
    if (widget.isDoctor && (sel.isEmpty || sel.toLowerCase() == 'all')) {
      // The doctor has no camp bar: always the desk's own pool (StockPool.current), the same
      // one the doctor's panel prescribes from. (A dispensar picking "All camps" on its camp
      // bar is a deliberate choice and is left alone.)
      final own = StockPool.current(branch);
      return own == null ? StockPool.allFor(branch).take(1).toList() : [own];
    }
    if (sel.isEmpty || sel.toLowerCase() == 'all') return StockPool.allFor(branch);
    final p = StockPool.of(branch, sel, fallbackCamp: CampSessionService.getActiveCamp(branch));
    return p == null ? const [] : [p];
  }

  /// Pool for writing when the screen shows exactly one pool (else null).
  StockPool? get _singleViewPool {
    final pools = _viewPools();
    return pools.length == 1 ? pools.first : null;
  }

  /// (pool, medicineId) of every ledger batch behind a displayed row.
  List<(StockPool, String)> _batchRefs(Map batchData) {
    final ids = List<String>.from(batchData['_docIds'] as List? ?? const []);
    final pools = List<String>.from(batchData['_docPools'] as List? ?? const []);
    final fallback = _singleViewPool;
    final out = <(StockPool, String)>[];
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i].trim();
      if (id.isEmpty || id == 'unknown') continue;
      final pool = (i < pools.length ? StockPool.fromKey(pools[i]) : null) ?? fallback;
      if (pool != null) out.add((pool, id));
    }
    return out;
  }

  void _initSync() {
    // Log tab: the real activity log (Hive `local_audit_logs`). Every PC of the branch has the
    // same entries (StockLog sends each one over the LAN). It used to read only the upload
    // queue for two retired item types, so it was always empty.
    unawaited(() async {
      try {
        const name = LocalStorageService.auditLogsBox;
        final box = Hive.isBoxOpen(name) ? Hive.box(name) : await Hive.openBox(name);
        if (!mounted) return;
        _logCombinedSub = box
            .watch()
            .debounceTime(const Duration(milliseconds: 400))
            .map((_) => _loadActivityLogs())
            .startWith(_loadActivityLogs())
            .listen((list) {
          if (!_logState.isClosed) _logState.add(list);
        });
      } catch (e) {
        debugPrint('[Inventory] Activity log load error: $e');
        if (!_logState.isClosed) _logState.add(const []);
      }
    }());
  }

  /// Entries of the branch (and camp) picked in the top bar, newest first, max 500.
  List<Map<String, dynamic>> _loadActivityLogs() {
    final all = LocalStorageService.getLocalInventoryLogs();
    final pools = _isAllBranchesMode ? const <String>{} : {for (final p in _viewPools()) p.key};
    final branch = _isAllBranchesMode ? '' : StockPool.normalizeBranch(_effectiveBranchId);
    final out = <Map<String, dynamic>>[];
    for (final e in all) {
      if (!_isAllBranchesMode) {
        final pool = (e['pool'] ?? '').toString().toLowerCase();
        if (pool.isNotEmpty) {
          if (!pools.contains(pool)) continue;
        } else {
          final b = StockPool.normalizeBranch((e['branchId'] ?? '').toString());
          if (b.isNotEmpty && branch.isNotEmpty && b != branch) continue;
        }
      }
      out.add(e);
      if (out.length >= 500) break;
    }
    return out;
  }

  // ─── Manual Cloud / LAN Inventory Refresh ──────────────────────────────
  DateTime? _lastCloudPullTime;

  /// Fetches the latest inventory snapshot from the LAN server (when connected to LAN)
  /// or directly from Firestore cloud (when standalone / web), then reloads the view.
  Future<void> _refreshInventory({bool showToast = true}) async {
    if (_isRefreshingInventory) return;
    final viaLan = StockSync.isLanClient;
    final cooldown = viaLan ? const Duration(seconds: 3) : const Duration(seconds: 15);
    if (_lastManualRefreshAt != null &&
        DateTime.now().difference(_lastManualRefreshAt!) < cooldown) {
      if (showToast && mounted) {
        final left = cooldown.inSeconds - DateTime.now().difference(_lastManualRefreshAt!).inSeconds;
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text('Please wait ${left.clamp(1, cooldown.inSeconds)}s before refreshing again.'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      return;
    }

    _lastManualRefreshAt = DateTime.now();
    if (mounted) setState(() => _isRefreshingInventory = true);

    StreamSubscription<BoxEvent>? watchSub;
    try {
      final effBranch = _effectiveBranchId;
      if (viaLan) {
        final gotUpdate = Completer<void>();
        if (Hive.isBoxOpen(LocalStorageService.stockBox)) {
          watchSub = Hive.box(LocalStorageService.stockBox).watch().listen((_) {
            if (!gotUpdate.isCompleted) gotUpdate.complete();
          });
        }
        StockSync.requestSnapshot(effBranch);
        // Wait briefly for the LAN server's snapshot/wipe frames to land in Hive.
        await gotUpdate.future.timeout(const Duration(milliseconds: 1500), onTimeout: () {});
        if (gotUpdate.isCompleted) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
      } else if (_isAllBranchesMode) {
        for (final b in _allKnownBranchIds()) {
          await LocalStorageService.downloadInventory(b, forceFull: true);
        }
      } else {
        await LocalStorageService.downloadInventory(
          effBranch,
          forceFull: true,
          campId: _selectedCampFilter,
        );
      }

      if (mounted) {
        _loadDataFromHive();
        if (showToast) {
          AppToast.showSnackBar(
            context,
            SnackBar(
              content: Text(
                viaLan
                    ? 'Inventory refreshed from server (${_groupedBatches.length} items).'
                    : 'Inventory refreshed from cloud (${_groupedBatches.length} items).',
              ),
              backgroundColor: context.comfort.brand,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('[Inventory] Manual refresh failed: $e');
      if (showToast && mounted) {
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text('Could not refresh inventory: $e'),
            backgroundColor: context.comfort.danger,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      await watchSub?.cancel();
      if (mounted) setState(() => _isRefreshingInventory = false);
    }
  }

  Future<void> manualCloudPull({bool showToast = true}) async {
    if (_lastCloudPullTime != null &&
        DateTime.now().difference(_lastCloudPullTime!) < const Duration(seconds: 30)) {
      if (showToast && mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(
            content: Text('Please wait 30 seconds between cloud syncs.'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    _lastCloudPullTime = DateTime.now();

    final effBranch = _effectiveBranchId;
    final activeCamp = CampSessionService.getActiveCamp(effBranch);

    if (showToast && mounted) {
      AppToast.showSnackBar(context, 
        const SnackBar(
          content: Text('Refreshing inventory from cloud...'),
          duration: Duration(seconds: 2),
        ),
      );
    }

    try {
      if (CampSessionService.isKarachiFamily(effBranch)) {
        await LocalStorageService.restoreAndSyncKarachiInventory('karachi');
      } else {
        await LocalStorageService.downloadInventory(effBranch, forceFull: true, campId: activeCamp);
      }
      if (mounted) {
        _loadDataFromHive();
        if (showToast) {
          AppToast.showSnackBar(context, 
            SnackBar(
              content: const Text('Inventory cloud sync complete.'),
              backgroundColor: context.comfort.brand,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('[Inventory] Manual cloud pull failed: $e');
    }
  }


  @override
  void dispose() {
    _searchDebounce?.cancel();
    _debounceLoadTimer?.cancel();
    CampSessionService.activeCampNotifier.removeListener(_onActiveCampChanged);
    RealtimeManager.isLanHealthyNotifier.removeListener(_onLanHealthChanged);
    ProformaBranchAccess.revision.removeListener(_onProformaAccessChanged);
    BranchDeskSettings.revision.removeListener(_onDeskSettingsChanged);
    try {
      _stockListenable?.removeListener(_debouncedLoadDataFromHive);
      _stockListenable = null;
    } catch (_) {}
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _fireInvSub?.cancel();
    _logCombinedSub?.cancel();
    _logState.close();
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      if (_displayLimit < _filteredBatches.length) {
        if (mounted) {
          setState(() {
            _displayLimit += 25;
            _processData();
          });
        }
      }
    }
  }

  Timer? _debounceLoadTimer;
  ValueListenable<Box>? _stockListenable;

  void _debouncedLoadDataFromHive() {
    _debounceLoadTimer?.cancel();
    _debounceLoadTimer = Timer(const Duration(milliseconds: 150), () {
      if (mounted) _loadDataFromHive();
    });
  }

  void _loadDataFromHive() {
    // Empty extra batches (0 units beside a stocked batch of the same medicine) are retired
    // first (user, 2026-12-12); the box change reloads this list once without them.
    unawaited(StockEmptyDuplicates.retire());
    // Stock book: each ledger record is one real batch of one pool. No de-duplication,
    // branch guessing or camp rewriting is needed any more.
    final allMapDocs = <Map<String, dynamic>>[];
    final officialBarcodes = MasterProformaService.getOfficialBarcodes();

    for (final pool in _viewPools()) {
      // Higher Authority sees ALL non-deleted records (including blank/unnamed junk rows so
      // they can inspect and delete them); regular desks use StockReader.batches(pool).
      final records = _isHigherAuthority && !_isDeskView
          ? StockLedger.items(pool: pool.key)
          : StockReader.batches(pool);
      for (final rec in records) {
        final m = Map<String, dynamic>.from(rec);
        m['id'] = (m['medicineId'] ?? m['id']).toString();
        m['pool'] = pool.key;

        // Auto-normalize medicine name, formula, code & 3-digit Proforma barcode
        final isCustom = m['isCustomized'] == true || m['userEdited'] == true;
        if (!isCustom) {
          MasterProformaService.alignStockItemWithProforma(m);
          final curBar = (m['barcode'] ?? '').toString().trim();
          final normBar = MasterProformaService.normalizeProformaBarcode(curBar);
          if (normBar != null) {
            m['barcode'] = normBar;
            m['rollNo'] = normBar;
          } else {
            m['barcode'] = '';
          }
          final rawName = (m['name'] ?? m['formula'] ?? '').toString();
          final cleanName = MasterProformaService.cleanBrandToFormula(rawName);
          if (cleanName.isNotEmpty) {
            m['name'] = cleanName;
            m['formula'] = cleanName;
          }
        }
        final resolvedBar = MasterProformaService.normalizeProformaBarcode(
            (m['barcode'] ?? m['rollNo'] ?? '').toString());
        m['_hasOfficialBarcode'] =
            resolvedBar != null && (officialBarcodes.isEmpty || officialBarcodes.contains(resolvedBar));

        allMapDocs.add(m);
      }
    }

    if (mounted) {
      setState(() {
        _rawItems = allMapDocs;
        _processData();
      });
    }
  }

  bool _isBatchMissingOfficialBarcode(Map<String, dynamic> b, Set<String> officialBarcodes) {
    final norm = MasterProformaService.normalizeProformaBarcode(
        (b['barcode'] ?? b['rollNo'] ?? '').toString());
    if (norm == null) return true;
    if (officialBarcodes.isNotEmpty && !officialBarcodes.contains(norm)) return true;
    return false;
  }

  void _processData() {
    if (_rawItems.isEmpty) {
      _groupedBatches = [];
      _filteredBatches = [];
      _displayItems = [];
      return;
    }
    final perExpiry = _groupByBatch(_rawItems);
    InventoryEntryChecks.markRows(perExpiry, merged: _mergeByFormula);
    _groupedBatches = perExpiry;
    final batches = _perMedicineView ? InventoryEntryChecks.perMedicine(perExpiry) : perExpiry;
    final officialBarcodes = _filterMissingBarcodeOnly ? MasterProformaService.getOfficialBarcodes() : const <String>{};

    _typeOptions = _computeTypeOptions();
    if (!_typeOptions.contains(_filterType)) _filterType = 'All';
    final hideBranch = _hideBranch;
    final hiddenKeys = <Map<String, dynamic>>{};
    if (hideBranch != null) {
      for (final b in batches) {
        if (ProformaBranchAccess.isItemHidden(hideBranch, b, camp: (b['campId'] ?? b['dispensaryId'])?.toString())) hiddenKeys.add(b);
      }
    }
    _hiddenInList = hiddenKeys.length;
    final dropHidden = hiddenKeys.isNotEmpty && !_showHiddenMeds;
    final typeCounts = <String, int>{};
    var listed = 0;
    for (final b in batches) {
      if (((b['quantity'] as num?)?.toInt() ?? 0) < 0) continue;
      if (dropHidden && hiddenKeys.contains(b)) continue;
      listed++;
      final ty = (b['type'] ?? '').toString();
      typeCounts[ty] = (typeCounts[ty] ?? 0) + 1;
    }
    typeCounts['All'] = listed;
    _typeCounts = typeCounts;

    var preFiltered = batches.where((b) {
      final qty = (b['quantity'] as num?)?.toInt() ?? 0;
      if (qty < 0) return false;
      if (dropHidden && hiddenKeys.contains(b)) return false;
      if (_filterMissingBarcodeOnly && !_isBatchMissingOfficialBarcode(b, officialBarcodes)) {
        return false;
      }

      // While names are hidden a typed NAME finds nothing (barcodes still do).
      final nameHidden = MedicineNameGate.isHidden(b, hide: _hideFor(b));
      final name = nameHidden ? '' : b['name'].toString().toLowerCase();
      final formula = nameHidden ? '' : (b['formula'] ?? '').toString().toLowerCase();
      final barcode = (b['barcode'] ?? b['code'] ?? '').toString().toLowerCase();
      final packBarcode = (b['packBarcode'] ?? '').toString().toLowerCase();
      final type = b['type'];
      final query = _searchCtrl.text.trim().toLowerCase();
      final byName = query.isEmpty || (!nameHidden && (name.contains(query) || formula.contains(query)));
      return (byName || barcode.contains(query) || packBarcode.contains(query) || MasterProformaService.barcodeMatchesQuery(barcode, query)) &&
          (_filterType == 'All' || type == _filterType);
    }).toList();

    if (preFiltered.isEmpty && _searchCtrl.text.trim().length >= 3) {
      final query = _searchCtrl.text.trim().toLowerCase();
      preFiltered = batches.where((b) {
        final qty = (b['quantity'] as num?)?.toInt() ?? 0;
        if (qty < 0) return false;
        if (dropHidden && hiddenKeys.contains(b)) return false;
        if (_filterMissingBarcodeOnly && !_isBatchMissingOfficialBarcode(b, officialBarcodes)) {
          return false;
        }
        if (MedicineNameGate.isHidden(b, hide: _hideFor(b))) return false;
        final name = b['name'].toString().toLowerCase();
        final formula = (b['formula'] ?? '').toString().toLowerCase();
        final type = b['type'];
        final matchesType = _filterType == 'All' || type == _filterType;
        if (!matchesType) return false;
        final simName = StringSimilarityHelper.calculateSimilarity(query, name);
        final simForm = StringSimilarityHelper.calculateSimilarity(query, formula);
        return simName >= 0.55 || simForm >= 0.55;
      }).toList();
    }

    _updateBatchKeys(preFiltered);

    var filtered = _filterBatch == 'All Batches'
        ? preFiltered
        : preFiltered.where((b) => b['expiryDate'] == _filterBatch).toList();

    if (_filterNeedsLookOnly) {
      filtered = filtered.where(InventoryEntryChecks.needsLook).toList();
    }

    // Ties fall back to name → form → strength → expiry: batches of one medicine always sit
    // together (List.sort alone leaves equal names in any order).
    filtered.sort((a, b) => InventoryEntryChecks.compareRows(a, b, _sortField, ascending: _isAscending));

    // Nebulization is one item under N (user, 2026-12-03): its products (Ventolin, saline…)
    // do not sit under their own letters.
    if (_sortField == 'name' && _showsNebulizationTree) {
      filtered = InventoryEntryChecks.placeNebulization(
        filtered,
        (b) => (b['type'] ?? '').toString() == 'Nebulization',
        ascending: _isAscending,
      );
    }

    _filteredBatches = filtered;
    
    final end = _displayLimit.clamp(0, filtered.length);
    _displayItems = filtered.sublist(0, end);
  }

  void _resetFilters() {
    setState(() {
      _searchCtrl.clear();
      _filterType = 'All';
      _filterBatch = 'All Batches';
      _mergeByFormula = false;
      _filterMissingBarcodeOnly = false;
      _filterNeedsLookOnly = false;
      _sortField = 'name';
      _isAscending = true;
      _displayLimit = 50;
      _page = 0;
      _processData();
    });
  }

  Future<void> _exportPdf() async {
    if (_isExportingPdf) return;
    setState(() => _isExportingPdf = true);
    try {
      await InventoryPdfHelper.exportInventoryChecklistPdf(
        items: InventoryEntryChecks.perMedicine(_groupedBatches), // one row per medicine (user, 2026-12-12)
        branchName: _getBranchName(),
        context: context,
      );
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('PDF export failed: $e'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isExportingPdf = false);
    }
  }

  /// Same list, order and columns as the checklist PDF, as an Excel file (user, 2026-12-10).
  Future<void> _exportExcel() async {
    if (_isExportingExcel) return;
    setState(() => _isExportingExcel = true);
    try {
      final path = await InventoryPdfHelper.exportInventoryChecklistExcel(
        items: InventoryEntryChecks.perMedicine(_groupedBatches), // one row per medicine (user, 2026-12-12)
        branchName: _getBranchName(),
      );
      if (path != null && mounted) {
        GmwfNotify.done(context, 'Inventory Excel saved', detail: path);
      }
    } catch (e) {
      if (mounted) GmwfNotify.failed(context, 'Excel export', why: '$e');
    } finally {
      if (mounted) setState(() => _isExportingExcel = false);
    }
  }

  void _applyLowStockSort() {
    setState(() {
      _sortField = 'quantity';
      _isAscending = true;
      _displayLimit = 50;
      _page = 0;
      _processData();
    });
  }

  void _applyExpirySort() {
    setState(() {
      _sortField = 'expiry';
      _isAscending = true;
      _displayLimit = 50;
      _page = 0;
      _processData();
    });
  }

  int _asInt(dynamic v) {
    int raw = v is int
        ? v
        : v is double
            ? v.toInt()
            : v is String
                ? (int.tryParse(v) ?? 0)
                : 0;
    return raw < 0 ? 0 : raw;
  }

  double _parsePrice(dynamic v) {
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v) ?? 0.0;
    return 0.0;
  }

  String _fmtPrice(double price) =>
      price == price.floorToDouble()
          ? price.toInt().toString()
          : price.toStringAsFixed(2);

  Widget _typeIconWidget(String t, {double size = 14, Color? color}) {
    final c = color ?? _teal;
    return MedicineTypeIcon(
      type: t,
      size: size + 2,
      color: c,
    );
  }

  void _sort(String field) {
    if (field == 'type') return;
    setState(() {
      if (_sortField == field) {
        _isAscending = !_isAscending;
      } else {
        _sortField = field;
        _isAscending = true;
      }
      _page = 0;
      _processData();
    });
  }

  String _formatDate(String? raw) {
    if (raw == null || raw.isEmpty) return '—';
    // Every stored form reads as one date: 01-MM-yyyy (an expiry is a month).
    return ExpiryFormat.display(raw);
  }

  bool _isExpiringSoon(String? exp) {
    if (exp == null || exp.isEmpty) return false;
    try {
      final date = _parseExpiry(exp);
      if (date.year >= 3000) return false;
      final lastDayOfMonth = DateTime(date.year, date.month + 1, 0);
      final diff = lastDayOfMonth.difference(DateTime.now()).inDays;
      return diff <= 30 && diff >= 0;
    } catch (_) {
      return false;
    }
  }

  DateTime _parseExpiry(String? s) {
    if (s == null || s.isEmpty) return DateTime(3000);
    try {
      final clean = s.replaceAll('/', '-').replaceAll('.', '-').trim();
      final p = clean.split('-');
      if (p.length == 2) {
        if (p[0].length == 4) {
          return DateTime(int.parse(p[0]), int.parse(p[1]), 15);
        } else {
          return DateTime(int.parse(p[1]), int.parse(p[0]), 15);
        }
      }
      if (p.length == 3) {
        if (p[0].length == 4) {
          return DateTime(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
        } else {
          return DateTime(int.parse(p[2]), int.parse(p[1]), int.parse(p[0]));
        }
      }
    } catch (_) {}
    return DateTime(3000);
  }

  List<Map<String, dynamic>> _groupByBatch(
      Iterable<Map<String, dynamic>> docs) {
    final Map<String, Map<String, dynamic>> map = {};
    for (final data in docs) {
      final name = (data['name'] ?? '').toString().trim();
      final type = (data['type'] ?? '').toString().trim();
      final dose = (data['dose'] ?? '').toString().trim();
      final expiry = data['expiryDate']?.toString().trim() ?? '';
      final qty = _asInt(data['quantity']);
      final price = _parsePrice(data['price']);
      final formula = (data['formula'] ?? '').toString().trim();
      final barcode = (data['barcode'] ?? data['rollNo'] ?? '').toString().trim();
      final itemCode = (data['code'] ?? data['itemCode'] ?? '').toString().trim();
      final packBarcode = (data['packBarcode'] ?? '').toString().trim();

      // Shown the same way however the batch's expiry is stored: 01-MM-yyyy (the stored
      // form). Unreadable text is shown as it is.
      final String monthYear = ExpiryFormat.display(expiry);

      String doseDisplay = dose;
      if (type == 'Nebulization' && dose.isEmpty) doseDisplay = 'per session';

      final docId = (data['id'] ?? data['medicineId'] ?? 'unknown').toString();
      final docPool = (data['pool'] ?? '').toString();

      String key;
      String displayName = name;
      String displayFormula = formula;

      final itemCamp = (data['campId'] ?? data['dispensaryId'] ?? '').toString().toLowerCase().trim();
      final campSuffix = (_selectedCampFilter == null || _selectedCampFilter == 'all') && itemCamp.isNotEmpty ? '|$itemCamp' : '';
      final scopeSuffix = _isAllBranchesMode && docPool.isNotEmpty ? '|$docPool' : campSuffix;

      if (_mergeByFormula) {
        // Canonical formula resolution
        final rawForm = formula.isNotEmpty ? formula : name;
        final cleanForm = MasterProformaService.cleanBrandToFormula(rawForm).trim();
        final effFormula = cleanForm.isNotEmpty ? cleanForm : rawForm.trim();

        // Key groups strictly by normalized generic formula so same formula quantities merge together
        key = '${effFormula.toLowerCase().trim()}$scopeSuffix';
        displayFormula = effFormula;
        displayName = effFormula;
      } else {
        // Normal mode: one row per medicine (name + form + strength) and expiry MONTH.
        // "500 mg" / "500mg" and "06-2029" / "2029-06-01" are the same row; stock records
        // entered twice for one month then show as one row marked "Entered 2×".
        key = '${InventoryEntryChecks.medicineKey({'name': name, 'type': type, 'dose': dose})}'
            '|${InventoryEntryChecks.expiryMonthKey(expiry)}$scopeSuffix';
      }

      if (map.containsKey(key)) {
        final existing = map[key]!;
        final existingDocIds = existing['_docIds'] as List<String>;
        final existingDocPools = existing['_docPools'] as List<String>;
        var seen = false;
        for (var i = 0; i < existingDocIds.length; i++) {
          if (existingDocIds[i] == docId && existingDocPools[i] == docPool) {
            seen = true;
            break;
          }
        }
        if (!seen) {
          existingDocIds.add(docId);
          existingDocPools.add(docPool);
          existing['quantity'] = (existing['quantity'] as int) + qty;
          existing['_mergedCount'] = ((existing['_mergedCount'] as int?) ?? 1) + 1;
        }
        // Keep the first non-empty barcode, itemCode, and packBarcode found for this batch
        if ((existing['barcode'] as String? ?? '').isEmpty && barcode.isNotEmpty) {
          existing['barcode'] = barcode;
        }
        if ((existing['code'] as String? ?? '').isEmpty && itemCode.isNotEmpty) {
          existing['code'] = itemCode;
          existing['itemCode'] = itemCode;
        }
        if ((existing['packBarcode'] as String? ?? '').isEmpty && packBarcode.isNotEmpty) {
          existing['packBarcode'] = packBarcode;
        }

        if (_mergeByFormula) {
          // Combine dose if different (e.g. 500 mg, 250 mg)
          final currentDose = (existing['dose'] ?? '').toString().trim();
          if (doseDisplay.isNotEmpty && doseDisplay != '—' && currentDose.isNotEmpty && currentDose != '—' && !currentDose.contains(doseDisplay)) {
            existing['dose'] = '$currentDose, $doseDisplay';
          } else if (currentDose.isEmpty || currentDose == '—') {
            existing['dose'] = doseDisplay;
          }

          // Combine type if different
          final currentType = (existing['type'] ?? '').toString().trim();
          if (type.isNotEmpty && currentType.isNotEmpty && !currentType.contains(type)) {
            existing['type'] = '$currentType / $type';
          }

          // Track earliest expiry among merged batches
          final currentExp = existing['expiryDate']?.toString() ?? '';
          if (currentExp.isNotEmpty && monthYear.isNotEmpty && currentExp != monthYear) {
            final d1 = _parseExpiry(currentExp);
            final d2 = _parseExpiry(monthYear);
            final earliest = d1.isBefore(d2) ? currentExp : monthYear;
            existing['expiryDate'] = earliest;
            existing['hasMultipleExpiries'] = true;
          }
        }
      } else {
        map[key] = {
          'name': displayName,
          'type': type,
          'dose': doseDisplay,
          'formula': displayFormula,
          'barcode': barcode,
          'code': itemCode,
          'itemCode': itemCode,
          if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
          'expiryDate': monthYear,
          'quantity': qty,
          'price': price,
          'batchKey': key,
          'campId': data['campId'] ?? itemCamp,
          'dispensaryId': data['dispensaryId'] ?? itemCamp,
          'branchId': data['branchId'],
          '_docIds': <String>[docId],
          '_docPools': <String>[docPool],
          'pool': docPool,
          '_mergedCount': 1,
          '_isMerged': _mergeByFormula,
        };
      }
    }
    return map.values.toList();
  }

  void _updateBatchKeys(List<Map<String, dynamic>> preFiltered) {
    final set = <String>{};
    for (final row in preFiltered) {
      for (final b in (row['_rowsBehind'] as List?)?.cast<Map>() ?? [row]) {
        final e = (b['expiryDate'] ?? '').toString();
        if (e.isNotEmpty) set.add(e);
      }
    }
    var list = set.toList();
    list.sort((a, b) {
      int n(String s) {
        final p = s.split('-');
        if (p.length != 2) return 0;
        return (int.tryParse(p[1]) ?? 0) * 100 + (int.tryParse(p[0]) ?? 0);
      }
      return n(a).compareTo(n(b));
    });
    final newKeys = ['All Batches', ...list];
    if (_batchKeys.join(',') != newKeys.join(',')) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _batchKeys = newKeys;
          if (!_batchKeys.contains(_filterBatch)) _filterBatch = 'All Batches';
        });
      });
    }
  }



  String _getBranchName() {
    if (_isAllBranchesMode) return 'All Branches';
    final effBranch = _effectiveBranchId;
    String bName = LocalStorageService.getBranchName(effBranch);
    if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      final cached = BranchRecords.get(effBranch);
      if (cached is Map && (cached['name'] ?? '').toString().trim().isNotEmpty) {
        bName = cached['name'].toString().trim();
      }
    }
    if (_selectedCampFilter != null && _selectedCampFilter != 'all' && _selectedCampFilter!.isNotEmpty) {
      final campLabel = CampSessionService.getCampLabel(_selectedCampFilter!, effBranch);
      return '$bName ($campLabel)';
    }
    return bName;
  }

  /// The tabs of this screen, in order (keys). Doctors see Stock only.
  List<String> get _tabKeys => _isDoctorUser
      ? const ['stock']
      : [
          'stock',
          'expiry',
          if (!_isSupervisorOrReadOnly) 'update',
          if (_canRegisterMedicine) 'register',
          if (!_isSupervisorUser) 'add',
          'report',
          'pending',
          'log',
          'history',
          'deleted',
        ];

  static const Map<String, (String, IconData)> _tabMeta = {
    'stock': ('Stock', GIcons.inventory),
    'expiry': ('Batch check', GIcons.calendar),
    'update': ('Update Stock', GIcons.stock),
    'register': ('Register Medicine', GIcons.medicine),
    'add': ('Add Medicines', GIcons.add),
    'report': ('Report', GIcons.prescription),
    'pending': ('Pending', GIcons.waiting),
    'log': ('Log', GIcons.audit),
    'history': ('History', GIcons.history),
    'deleted': ('Deleted', GIcons.delete),
  };

  List<Map<String, dynamic>> get _menuItems => [
        for (final k in _tabKeys)
          {
            'key': k,
            'label': _tabMeta[k]!.$1,
            'icon': _tabMeta[k]!.$2,
            if (k == 'expiry') 'badge': _expiredBatchCount(),
          },
      ];

  /// Expired batches with stock in the pools on screen (sidebar badge).
  int _expiredBatchCount() {
    try {
      return ExpiryService.rows(_viewPools()).where((r) => r.status == ExpiryStatus.expired).length;
    } catch (_) {
      return 0;
    }
  }

  Widget _tabView(String key) {
    switch (key) {
      case 'stock':
        return _stockTab();
      case 'expiry':
        return ExpiryPage(
          key: ValueKey('exp_$_effectiveBranchId'),
          pools: _viewPools,
          branchId: _effectiveBranchId,
          needsApproval: widget.isDispenser && !widget.isAdmin,
        );
      case 'update':
        return InventoryUpdatePage(
          key: ValueKey('upd_$_effectiveBranchId'),
          branchId: _effectiveBranchId,
          isAdmin: widget.isAdmin,
          isDispenser: widget.isDispenser,
          isDoctor: widget.isDoctor,
          isEmbedded: true,
          showMode: 1,
        );
      case 'register':
        return InventoryUpdatePage(
          key: ValueKey('reg_$_effectiveBranchId'),
          branchId: _effectiveBranchId,
          isAdmin: widget.isAdmin,
          isDispenser: widget.isDispenser,
          isDoctor: widget.isDoctor,
          isEmbedded: true,
          showMode: 2,
        );
      case 'add':
        return AddMedicinePage(
          key: ValueKey('add_med_$_effectiveBranchId'),
          branchId: _effectiveBranchId,
          isAdmin: widget.isAdmin,
          isDispenser: widget.isDispenser,
          isEmbedded: true,
          onBackToInventory: () {
            _tabCtrl.animateTo(0);
            _loadDataFromHive();
          },
          onOpenRegisterMedicine: _canRegisterMedicine
              ? () {
                  final regIdx = _tabKeys.indexOf('register');
                  if (regIdx >= 0 && regIdx < _tabCtrl.length) {
                    _tabCtrl.animateTo(regIdx);
                    setState(() {});
                  }
                }
              : null,
        );
      case 'report':
        // Report: the medicine ledger + stock check results in one place.
        return StockReportPage(
          key: ValueKey('rep_$_effectiveBranchId'),
          branchId: _effectiveBranchId,
          isEmbedded: true,
          canAdjust: !_isDoctorUser,
        );
      case 'pending':
        return _pendingTab();
      case 'log':
        return _logTab();
      case 'deleted':
        return DeletedBatchesView(
          key: ValueKey('del_$_effectiveBranchId'),
          pools: _viewPools,
          placeLabel: (p) => p.camp == null
              ? LocalStorageService.getBranchName(p.branch)
              : '${LocalStorageService.getBranchName(p.branch)} · ${CampSessionService.getCampLabel(p.camp!, p.branch)}',
        );
      default:
        return _historyTab();
    }
  }

  Widget _buildMobileSubNav(BuildContext context) {
    final c = context.comfort;
    final List<Map<String, dynamic>> menuItems = _menuItems;

    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        itemCount: menuItems.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) {
          final item = menuItems[index];
          final isActive = _tabCtrl.index == index;
          return InkWell(
            onTap: () {
              _tabCtrl.animateTo(index);
              setState(() {});
            },
            borderRadius: BorderRadius.circular(20),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: isActive ? c.brand : c.surfaceSunken,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: isActive ? c.brand : c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item['icon'] as IconData,
                    size: 13,
                    color: isActive ? c.onBrand : c.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    item['label'] as String,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w600,
                      color: isActive ? c.onBrand : c.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSidebarContent(BuildContext context) {
    final c = context.comfort;
    final List<Map<String, dynamic>> menuItems = _menuItems;

    return Container(
      color: c.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 14),
            child: Row(
              children: [
                Image.asset(
                  'assets/logo/gmwf-1.webp',
                  width: 40,
                  height: 40,
                  errorBuilder: (context, error, stackTrace) {
                    return Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: c.brand,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(FontAwesomeIcons.pills, color: c.onBrand, size: 16),
                    );
                  },
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Gulzar Madina',
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                        ),
                      ),
                      Text(
                        '${_getBranchName()} Inventory',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          const SizedBox(height: 10),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemCount: menuItems.length,
              itemBuilder: (context, index) {
                final item = menuItems[index];
                final isActive = _tabCtrl.index == index;
                return Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  decoration: BoxDecoration(
                    color: isActive ? c.brand : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: InkWell(
                    onTap: () {
                      _tabCtrl.animateTo(index);
                      if (GBreakpoint.isCompact(context)) {
                        Navigator.of(context).maybePop();
                      } else {
                        if (mounted) setState(() {});
                      }
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Icon(
                            item['icon'] as IconData,
                            color: isActive ? c.onBrand : c.textSecondary,
                            size: 17,
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Text(
                              item['label'] as String,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isActive ? c.onBrand : c.textPrimary,
                                fontSize: 13,
                                fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                          ),
                          if ((item['badge'] as int? ?? 0) > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: isActive ? c.onBrand : c.danger,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '${item['badge']}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: isActive ? c.danger : c.onBrand,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Divider(height: 1, color: c.border),
          Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: c.brandSoft,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(Icons.store_rounded, color: c.brand, size: 16),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _getBranchName(),
                        style: TextStyle(
                          color: c.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      FutureBuilder<String>(
                        future: AutoUpdateService.getAppVersion(),
                        builder: (context, snapshot) {
                          final version = snapshot.data ?? AutoUpdateService.resolvedVersion;
                          return Text(
                            'v$version',
                            style: TextStyle(
                              color: c.textMuted,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = context.comfort;
    final bool isWrapped = GlobalModuleWrapper.isWrapped(context);
    final bool isMobile = GBreakpoint.isCompact(context);

    if (_isSupervisorUser || _isDoctorUser) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: (!widget.isEmbedded && !isWrapped) ? _buildAppBar(isMobile: isMobile) : null,
        body: _stockTab(),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      appBar: (!widget.isEmbedded && !isWrapped) ? _buildAppBar(isMobile: isMobile) : null,
      drawer: (isMobile && !widget.isDispenser)
          ? Drawer(
              backgroundColor: c.surface,
              child: _buildSidebarContent(context),
            )
          : null,
      floatingActionButton: (_isSupervisorOrReadOnly || widget.isAdmin || !isMobile)
          ? null
          : FloatingActionButton.extended(
              backgroundColor: c.brand,
              foregroundColor: c.onBrand,
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => InventoryUpdatePage(
                            branchId: _effectiveBranchId,
                            isAdmin: widget.isAdmin,
                            isDispenser: widget.isDispenser,
                            isDoctor: widget.isDoctor,
                          ))),
              icon: const Icon(Icons.add_rounded),
              label: const Text(
                'Update Stock',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
      body: BlurredUnderDialogBackground(
        child: Row(
          children: [
            if (!isMobile)
              Container(
                width: 220,
                decoration: BoxDecoration(
                  color: c.surface,
                  border: Border(right: BorderSide(color: c.border, width: 1)),
                ),
                child: _buildSidebarContent(context),
              ),
          Expanded(
            child: Column(
              children: [
                if (isMobile) _buildMobileSubNav(context),
                Expanded(
                  child: TabBarView(
                    controller: _tabCtrl,
                    children: [for (final k in _tabKeys) _tabView(k)],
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

  Widget _buildInternalActionButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return ElevatedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 12, color: context.comfort.onBrand),
      label: Text(label, style: TextStyle(color: context.comfort.onBrand, fontWeight: FontWeight.bold, fontSize: 12)),
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        elevation: 1,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );
  }

  /// Removing from "All Branches" would hit pools the user cannot tell apart, so removal
  /// needs one branch (and camp) picked in the top bar first.
  bool _blockRemovalInAllBranches() {
    if (!_isAllBranchesMode) return false;
    AppToast.showSnackBar(
      context,
      SnackBar(
        content: const Text('Pick one branch in the top bar before removing medicines.'),
        backgroundColor: context.comfort.warning,
      ),
    );
    return true;
  }

  /// Asks why medicines are being removed. Doubles as the final confirmation.
  /// Returns the reason, or null when cancelled.
  Future<String?> _askRemovalReason({required int count, required String scope}) async {
    const reasons = [
      'Wrong entry',
      'Not our medicine / no barcode',
      'Expired',
      'Damaged',
      'Lost',
      'Duplicate',
    ];
    String? picked;
    final noteCtrl = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => _InvDialogShell(
          icon: GIcons.delete,
          tone: ctx.comfort.danger,
          title: 'Remove $count medicine${count == 1 ? '' : 's'}?',
          maxWidth: 500,
          body: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('From: $scope', style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  const Text(
                    'Their stock is written down to 0 and they are hidden on every PC. '
                    'Their history stays in the log.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  const Text('Reason', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final r in reasons)
                        ChoiceChip(
                          label: Text(r),
                          selected: picked == r,
                          onSelected: (_) => setDlg(() => picked = r),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Note (optional)',
                      isDense: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: picked == null
                  ? null
                  : () {
                      final note = noteCtrl.text.trim();
                      Navigator.pop(ctx, note.isEmpty ? picked : '$picked: $note');
                    },
              icon: const Icon(GIcons.delete, size: 17),
              style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
              label: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    disposeAfterClose([noteCtrl]);
    return result;
  }

  Future<void> _showDeleteInventoryDialog(Map<String, dynamic> batchData) async {
    if (!_canDeleteInventoryItem) {
      AppToast.showSnackBar(context,
        SnackBar(
          content: const Text('Only the Chairman and HQ Manager can delete medicines from inventory.'),
          backgroundColor: context.comfort.danger,
        ),
      );
      return;
    }
    if (_blockRemovalInAllBranches()) return;

    final reason = await _askRemovalReason(
      count: 1,
      scope: '${_shownName(batchData)} (${batchData['type'] ?? '—'} ${batchData['dose'] ?? ''}) · '
          'Qty ${batchData['quantity'] ?? 0} · ${_getBranchName()}',
    );
    if (reason == null || !mounted) return;

    try {
      final byPool = <StockPool, List<String>>{};
      for (final (pool, id) in _batchRefs(batchData)) {
        byPool.putIfAbsent(pool, () => []).add(id);
      }
      final res = await StockWipeService.removeBatches(byPool, reason: reason);

      // Refresh UI instantly
      if (mounted) {
        _loadDataFromHive();
        AppToast.clear();
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              res.hasErrors
                  ? '⚠️ Removed ${res.localRemoved}, error: ${res.errors.first}'
                  : '✅ "${_shownName(batchData)}" removed and logged.',
            ),
            backgroundColor: res.hasErrors ? context.comfort.warning : context.comfort.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e, st) {
      debugPrint('[InventoryDelete] ❌ ERROR: $e\n$st');
      if (mounted) {
        AppToast.clear();
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Delete notice: $e'),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }

  Future<void> _confirmDeleteSelectedMedicines() async {
    if (!_canDeleteInventoryItem) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: const Text('Only the Chairman and HQ Manager can delete medicines from inventory.'),
          backgroundColor: context.comfort.danger,
        ),
      );
      return;
    }

    if (_selectedBatchKeys.isEmpty) return;
    if (_blockRemovalInAllBranches()) return;

    final selectedBatches = _filteredBatches
        .where((b) => _selectedBatchKeys.contains(b['batchKey']?.toString()))
        .toList();
    if (selectedBatches.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return _InvDialogShell(
          icon: Icons.warning_amber_rounded,
          tone: ctx.comfort.danger,
          title: 'Delete ${selectedBatches.length} Medicine(s)?',
          maxWidth: 540,
          body: SizedBox(
            width: 500,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Remove the ${selectedBatches.length} selected medicine batch(es) from ${_getBranchName()}?\n\n'
                  '• Their stock is written down to 0 as a logged stock change.\n'
                  '• They are hidden on this PC, every LAN desk and the cloud.\n'
                  '• Their history is kept. You will be asked for a reason next.\n',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 6),
                const Text('Selected items to delete:', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                const SizedBox(height: 6),
                Container(
                  constraints: const BoxConstraints(maxHeight: 180),
                  decoration: BoxDecoration(
                    color: ctx.comfort.surfaceSunken,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: ctx.comfort.border),
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    itemCount: selectedBatches.length,
                    separatorBuilder: (_, __) => Divider(height: 1, color: ctx.comfort.border),
                    itemBuilder: (_, idx) {
                      final sb = selectedBatches[idx];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            MedicineIconBadge(
                              name: sb['name']?.toString() ?? '',
                              type: sb['type']?.toString() ?? '',
                              size: 20,
                              iconSize: 12,
                              borderRadius: 5,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${sb['name']} (${sb['type']} ${sb['dose'] ?? ''}) - Qty: ${sb['quantity']}',
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(GIcons.delete, size: 17),
              label: Text('Remove ${selectedBatches.length}'),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;
    final reason = await _askRemovalReason(count: selectedBatches.length, scope: _getBranchName());
    if (reason == null || !mounted) return;

    try {
      if (mounted) setState(() => _isDeletingBatches = true);
      final byPool = <StockPool, List<String>>{};
      for (final batch in selectedBatches) {
        for (final (pool, id) in _batchRefs(batch)) {
          byPool.putIfAbsent(pool, () => []).add(id);
        }
      }
      final res = await StockWipeService.removeBatches(byPool, reason: reason);

      if (mounted) {
        setState(() {
          _isDeletingBatches = false;
          _isSelectMode = false;
          _selectedBatchKeys.clear();
        });
        _loadDataFromHive();
        AppToast.clear();
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              res.hasErrors
                  ? '⚠️ Removed ${res.localRemoved} (${res.errors.length} error(s): ${res.errors.first})'
                  : '✅ Removed ${res.localRemoved} medicine(s) and logged the reason.',
            ),
            backgroundColor: res.hasErrors ? context.comfort.warning : context.comfort.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e, st) {
      if (mounted) setState(() => _isDeletingBatches = false);
      debugPrint('[InventoryDelete] ❌ ERROR: $e\n$st');
      if (mounted) {
        AppToast.clear();
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Delete notice: $e'),
            backgroundColor: context.comfort.warning,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }

  PreferredSizeWidget _buildAppBar({bool isMobile = false}) => AppBar(
        backgroundColor: _teal,
        elevation: 1,
        toolbarHeight: 55,
        automaticallyImplyLeading: false,
        leading: (!widget.isEmbedded && Navigator.canPop(context))
            ? AppBackButton(color: context.comfort.onBrand)
            : (isMobile && !widget.isDispenser && !_isDoctorUser && !_isSupervisorUser
                ? Builder(
                    builder: (context) => IconButton(
                      icon: Icon(Icons.menu_rounded, color: context.comfort.onBrand, size: 22),
                      onPressed: () => Scaffold.of(context).openDrawer(),
                    ),
                  )
                : null),
        iconTheme: IconThemeData(color: context.comfort.onBrand),
        title: Row(children: [
          Icon(FontAwesomeIcons.pills,
              color: context.comfort.onBrand.withValues(alpha: 0.7), size: 14),
          const SizedBox(width: 8),
          Text('Inventory',
              style: TextStyle(
                  color: context.comfort.onBrand,
                  fontSize: 16,
                  fontWeight: FontWeight.bold)),
        ]),
        actions: [
          if (_isDoctorUser)
            Tooltip(
              message: 'Refresh inventory',
              child: IconButton(
                onPressed: _isRefreshingInventory ? null : () => _refreshInventory(),
                icon: _isRefreshingInventory
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2, color: context.comfort.onBrand),
                      )
                    : Icon(Icons.refresh_rounded, color: context.comfort.onBrand, size: 20),
              ),
            ),
          if (!_isHigherAuthority)
            CampSelectorChip(
              branchId: _effectiveBranchId,
              onCampChanged: (newCamp) {
                _selectedCampFilter = newCamp;
                _loadDataFromHive();
              },
            ),
          const SizedBox(width: 6),
          ValueListenableBuilder(
            valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.syncBox), cooldown: const Duration(seconds: 2)),
            builder: (context, Box box, _) {
              final failuresCount = box.values
                  .whereType<Map>()
                  .where((action) => (action['attempts'] ?? 0) > 0)
                  .length;
              if (failuresCount == 0) return const SizedBox.shrink();
              return Tooltip(
                message: '$failuresCount sync operations retrying',
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: IconButton(
                    icon: Stack(
                      alignment: Alignment.center,
                      children: [
                        Icon(Icons.sync_problem_rounded, color: context.comfort.warning),
                        PositionedDirectional(
                          end: 0,
                          top: 0,
                          child: CircleAvatar(
                            radius: 6,
                            backgroundColor: context.comfort.danger,
                            child: Text(
                              '$failuresCount',
                              style: TextStyle(color: context.comfort.onBrand, fontSize: 8, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ),
                      ],
                    ),
                    onPressed: () => _showSyncFailuresDialog(context),
                  ),
                ),
              );
            },
          ),
        ],
      );

  /// Items that failed to upload and are waiting in the retry queue, with their Hive keys.
  List<MapEntry<dynamic, Map>> _failedSyncEntries() {
    final box = Hive.box(LocalStorageService.syncBox);
    return box
        .toMap()
        .entries
        .where((e) => e.value is Map && ((e.value as Map)['attempts'] ?? 0) > 0)
        .map((e) => MapEntry<dynamic, Map>(e.key, e.value as Map))
        .toList();
  }

  /// "Clearing" moves the item to the dead-letter queue instead of deleting it, so it is
  /// no longer retried but can still be recovered. The local record itself is untouched.
  Future<void> _dismissSyncEntry(dynamic key, Map item) async {
    await LocalStorageService.moveToDeadLetterQueue(
      LocalStorageService.syncBox,
      key,
      Map<String, dynamic>.from(item),
      reason: 'Dismissed by user from Sync Retry Queue',
    );
  }

  void _showSyncFailuresDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final failed = _failedSyncEntries();

            Future<void> clearAll() async {
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (ctx) => _InvDialogShell(
                  icon: Icons.delete_sweep_rounded,
                  tone: ctx.comfort.danger,
                  title: 'Clear all failed items?',
                  maxWidth: 460,
                  body: Text(
                      '${failed.length} items that could not be uploaded will stop retrying. '
                      'The data stays saved on this computer and the items are kept in the '
                      'dead-letter queue, but they will not reach the cloud unless re-queued.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Clear all'),
                    ),
                  ],
                ),
              );
              if (confirmed != true) return;
              for (final e in failed) {
                await _dismissSyncEntry(e.key, e.value);
              }
              if (context.mounted) setDialogState(() {});
            }

            final c = context.comfort;
            return _InvDialogShell(
              icon: Icons.sync_problem_rounded,
              tone: c.warning,
              title: 'Sync Retry Queue',
              maxWidth: 600,
              body: SizedBox(
                width: double.maxFinite,
                child: failed.isEmpty
                    ? const Text('All sync operations are running smoothly.')
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: failed.length,
                        separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
                        itemBuilder: (context, index) {
                          final entry = failed[index];
                          final item = entry.value;
                          final type = item['type'] ?? 'Unknown';
                          final attempts = item['attempts'] ?? 0;
                          final error = item['lastError'] ?? 'Unknown network timeout';
                          final data = item['data'] is Map ? item['data'] as Map : {};
                          final name = data['name'] ?? item['medicineName'] ?? 'General Sync Item';

                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('$name ($type)'),
                            subtitle: Text('Error: $error\nRetries: $attempts'),
                            isThreeLine: true,
                            leading: Icon(Icons.error_outline_rounded, color: c.danger),
                            trailing: IconButton(
                              tooltip: 'Clear this item (stop retrying)',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () async {
                                await _dismissSyncEntry(entry.key, item);
                                if (context.mounted) setDialogState(() {});
                              },
                            ),
                          );
                        },
                      ),
              ),
              actions: [
                if (failed.isNotEmpty) ...[
                  TextButton.icon(
                    onPressed: clearAll,
                    icon: Icon(Icons.delete_sweep_rounded, color: c.danger),
                    label: Text('Clear all', style: TextStyle(color: c.danger)),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      SyncService().triggerUpload(force: true);
                      AppToast.showSnackBar(context, 
                        const SnackBar(content: Text('Retrying upload now…'), duration: Duration(seconds: 2)),
                      );
                    },
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Retry now'),
                  ),
                ],
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  // ── Stock Tab ─────────────────────────────────────────────────────────────
  Widget _stockTab() {
    if (_rawItems.isEmpty) {
      // Nothing on this PC yet while the stock is being fetched: say so, not "No medicines".
      final emptyCard = _isRefreshingInventory
          ? GmwfLoading(
              message: 'Loading ${_getBranchName()} medicines…',
              detail: 'Getting the latest stock from the server or the cloud.',
            )
          : Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 500),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: context.comfort.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: context.comfort.border),
            boxShadow: [
              BoxShadow(
                color: context.comfort.textPrimary.withValues(alpha: 0.05),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const GEmptyIllustration(
                GEmptyIllustrationKind.inventory,
                size: 148,
                fallbackIcon: Icons.inventory_2_outlined,
              ),
              const SizedBox(height: 14),
              Text(
                'No Medicines in ${_getBranchName()} Stock',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: _textDark,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Stock for this branch has not been loaded or added yet. You can add medicines from Add Medicine or refresh from cloud.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: _textLight,
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 12,
                runSpacing: 10,
                children: [
                  if (!_isSupervisorOrReadOnly)
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _teal,
                        foregroundColor: context.comfort.onBrand,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => AddMedicinePage(
                              branchId: _effectiveBranchId,
                              isAdmin: widget.isAdmin,
                              isDispenser: widget.isDispenser,
                            ),
                          ),
                        ).then((_) => _loadDataFromHive());
                      },
                      icon: const Icon(Icons.playlist_add_rounded, size: 18),
                      label: const Text('Add Medicine'),
                    ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _teal,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      side: BorderSide(color: _teal),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: _isRefreshingInventory ? null : () => _refreshInventory(),
                    icon: _isRefreshingInventory
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: _teal),
                          )
                        : const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(_isRefreshingInventory ? 'Refreshing...' : 'Refresh Inventory'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      if (_isHigherAuthority) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildCampScopeBar(),
            _buildHigherAuthorityControls(),
            Expanded(child: emptyCard),
          ],
        );
      }
      return emptyCard;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isHigherAuthority) _buildCampScopeBar(),
        _buildMetricsRow(_groupedBatches, GBreakpoint.isCompact(context)),
        if (_isHigherAuthority) _buildHigherAuthorityControls(),
        _buildFilterSection(),
        if (_isSelectMode) _buildSelectionActionBar(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _displayItems.isEmpty
                ? Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const GEmptyIllustration(
                            GEmptyIllustrationKind.search,
                            size: 144,
                            fallbackIcon: GIcons.searchOff,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'No medicines match your current filter',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: context.comfort.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Try a different search term or reset your active filters.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              color: context.comfort.textSecondary,
                            ),
                          ),
                          if (_searchCtrl.text.trim().isNotEmpty ||
                              _filterType != 'All' ||
                              _filterBatch != 'All Batches' ||
                              _filterMissingBarcodeOnly) ...[
                            const SizedBox(height: 14),
                            OutlinedButton.icon(
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {
                                  _filterType = 'All';
                                  _filterBatch = 'All Batches';
                                  _filterMissingBarcodeOnly = false;
                                  _processData();
                                });
                              },
                              icon: const Icon(GIcons.close, size: 15),
                              label: const Text('Clear Filters'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : LayoutBuilder(builder: (ctx, constraints) {
                    return constraints.maxWidth > 640
                        ? _stockTable(_displayItems, constraints.maxWidth, _filteredBatches.length, constraints.maxHeight)
                        : _stockCards(_displayItems, _filteredBatches.length);
                  }),
          ),
        ),
      ],
    );
  }

  /// Nebulization as ONE item in the list (user, 2026-12-02), drawn as a small tree: this
  /// row says how many the doctor can prescribe, and the products (Ventolin, saline, …) are
  /// the indented rows right under it. Tapping it closes / opens them.
  bool _nebOpen = true;

  /// Only rows that need a look: entered twice, or an empty batch next to a stocked one.
  bool _filterNeedsLookOnly = false;

  bool get _showsNebulizationTree => !_isSelectMode && _singleViewPool != null;

  /// [data] with the Nebulization rows moved together, under one header row. The header is
  /// not a medicine, so it takes no row number (`_no`).
  List<Map<String, dynamic>> _withNebulizationTree(List<Map<String, dynamic>> data) {
    if (!_showsNebulizationTree) return data;
    bool isNeb(Map b) => (b['type'] ?? '').toString() == 'Nebulization';
    final first = data.indexWhere(isNeb);
    if (first < 0) return data;
    final kids = data.where(isNeb).toList();
    // Nebulization is ONE item (user, 2026-12-03): the header takes one number and its
    // materials share it (35a, 35b), so opening / closing never shifts the numbers below.
    var no = 0;
    final before = [for (final b in data.take(first)) {...b, '_no': ++no}];
    final nebNo = ++no;
    return [
      ...before,
      {'_nebHeader': true, '_nebCount': kids.length, '_no': nebNo},
      if (_nebOpen)
        for (final (i, b) in kids.indexed) {...b, '_no': '$nebNo${String.fromCharCode(97 + i)}', '_nebChild': true},
      for (final b in data.skip(first))
        if (!isNeb(b)) {...b, '_no': ++no},
    ];
  }

  // ── Rows that need a look, and the batches + history of one medicine ──────

  Widget _rowTag(String text, Color fg, Color bg, {String? tip, VoidCallback? onTap}) {
    final tag = Container(
      margin: const EdgeInsetsDirectional.only(start: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: fg.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Text(text, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: fg)),
    );
    final tappable = onTap == null ? tag : InkWell(onTap: onTap, borderRadius: BorderRadius.circular(5), child: tag);
    return tip == null ? tappable : Tooltip(message: tip, child: tappable);
  }

  /// Tags after a medicine's name: entered twice / empty batch / how many batches.
  List<Widget> _rowTags(Map<String, dynamic> b) {
    final c = context.comfort;
    final count = (b['_batchCount'] as int?) ?? 1;
    final records = (b['_mergedCount'] as int?) ?? 1;
    void open() => _showBatchesDialog(_sameMedicineRows(b));
    if (b['_perMedicine'] == true) {
      final toCheck = (b['_checkCount'] as int?) ?? 0;
      return [
        _rowTag('See $count batches', c.brand, c.brandSoft,
            tip: 'This figure is $count batches added together. Click to see each batch: '
                'its expiry, how much it holds and its history.',
            onTap: open),
        if (toCheck > 0)
          _rowTag('$toCheck to check', c.warning, c.warningBg,
              tip: '$toCheck of these batches need a look (entered twice, empty, or no expiry). Click to see them.',
              onTap: open),
      ];
    }
    return [
      if (b['_twice'] == true)
        _rowTag('Entered $records×', c.warning, c.warningBg,
            tip: '$records stock records of this medicine with the same expiry month are added together in this row. '
                'Click to see each one and when it was added.',
            onTap: open),
      if (b['_noExpiry'] == true)
        _rowTag('No expiry', c.info, c.infoBg,
            tip: 'This batch has no expiry date. Click to add one, merge it into another batch, or ask to remove it.',
            onTap: () => _openNoExpiry(b)),
      if (b['_emptyBatch'] == true)
        _rowTag('Empty batch', c.danger, c.dangerBg,
            tip: 'This batch holds 0, and another batch of the same medicine has stock. '
                'Click to see all batches.',
            onTap: open)
      else if (count > 1 && !_mergeByFormula)
        _rowTag('$count batches', c.textSecondary, c.surfaceSunken,
            tip: 'This medicine has $count batches (different expiry months). Click to see them with their history.',
            onTap: open),
    ];
  }

  /// Every row of the same medicine (name + form + strength) in the same place as [b].
  List<Map<String, dynamic>> _sameMedicineRows(Map<String, dynamic> b) {
    final behind = b['_rowsBehind'];
    if (behind is List) return [for (final x in behind) if (x is Map) Map<String, dynamic>.from(x)];
    if (_mergeByFormula) return [b];
    final key = InventoryEntryChecks.medicineKey(b);
    return [
      for (final r in _groupedBatches)
        if (InventoryEntryChecks.medicineKey(r) == key && (r['pool'] ?? '') == (b['pool'] ?? '')) r,
    ];
  }

  Widget _needsLookChip() {
    final n = _groupedBatches.where(InventoryEntryChecks.needsLook).length;
    if (n == 0 && !_filterNeedsLookOnly) return const SizedBox.shrink();
    final on = _filterNeedsLookOnly;
    return Row(mainAxisSize: MainAxisSize.min, children: [_needsLookFilter(n, on), _tagsHelpButton()]);
  }

  Widget _needsLookFilter(int n, bool on) {
    final c = context.comfort;
    return Tooltip(
      message: 'Show only rows entered twice, empty batches next to a stocked one, and batches with no expiry',
      child: InkWell(
        onTap: () => setState(() {
          _filterNeedsLookOnly = !_filterNeedsLookOnly;
          _displayLimit = 50;
          _processData();
        }),
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 9),
          decoration: BoxDecoration(
            color: on ? c.warningBg : c.surfaceSunken,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: on ? c.warning : c.border, width: on ? 1.3 : 1.0),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(GIcons.warning, size: 14, color: on ? c.warning : c.textSecondary),
            const SizedBox(width: 5),
            Text('To check ($n)',
                style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w600,
                    color: on ? c.warning : c.textPrimary)),
          ]),
        ),
      ),
    );
  }

  /// All batches behind [rows] (one medicine, or one merged formula): what each holds, when
  /// and by whom it was added, the month-by-month book and every recorded change. Read-only.
  /// Redesign 2026-12-03 (user: "confusing, some data missing"): the activity now comes
  /// from the stock ledger's own movements (every add / dispense / correction / count,
  /// with who, when and the token), not only from this PC's inventory log, whose batch
  /// ids often differ; "added" falls back to the first stock-in movement.
  Future<void> _showBatchesDialog(List<Map<String, dynamic>> rows) async {
    final refs = <(StockPool, String)>[for (final r in rows) ..._batchRefs(r)];
    if (refs.isEmpty) return;
    try {
      if (!Hive.isBoxOpen(StockMonthBook.boxName)) await Hive.openBox(StockMonthBook.boxName);
    } catch (_) {
      // The month table is simply empty.
    }
    if (!mounted) return;

    final ids = {for (final r in refs) r.$2};
    final pools = {for (final r in refs) r.$1.key};
    final batches = <Map<String, dynamic>>[];
    for (final (pool, id) in refs) {
      final it = StockLedger.item(pool.key, id);
      if (it == null) continue;
      final m = Map<String, dynamic>.from(it);
      if (m['isCustomized'] != true && m['userEdited'] != true) {
        try {
          MasterProformaService.alignStockItemByCode(m);
        } catch (_) {}
      }
      batches.add({...m, 'id': id, 'medicineId': id, 'pool': pool.key});
    }
    StockReader.sortFefo(batches);
    final months = StockMonthBook.months(pools: pools, onlyMedicineIds: ids, nameOf: (_, _, _) => 'all');

    // Every movement of these batches still kept on this PC (newest first).
    final moves = <StockMovement>[];
    try {
      if (Hive.isBoxOpen(StockLedger.movesBoxName)) {
        for (final raw in Hive.box(StockLedger.movesBoxName).values) {
          final m = StockMovement.fromMap(raw);
          if (m != null && ids.contains(m.medicineId) && pools.contains(m.pool)) moves.add(m);
        }
      }
    } catch (_) {}
    // Figure changes with no stock entry (cloud copy / LAN server / repair), with old → new.
    moves.addAll(StockBaseLog.movementsSync(pools: pools, medicineIds: ids));
    moves.sort((a, b) => b.at.compareTo(a.at));
    final moveIds = {for (final m in moves) m.opId};

    // The inventory log adds edits / requests the ledger does not hold.
    final logs = LocalStorageService.getLocalInventoryLogs(branchId: _effectiveBranchId).where((e) {
      final id = (e['medicineId'] ?? e['docId'] ?? '').toString();
      if (id.isEmpty) return false;
      if (moveIds.contains((e['opId'] ?? '').toString())) return false;
      return ids.contains(id) || ids.any((x) => id.endsWith(x) || x.endsWith(id));
    }).toList()
      ..sort((a, b) => (_logTime(b) ?? DateTime(2000)).compareTo(_logTime(a) ?? DateTime(2000)));

    // Approved requests on this PC: who asked and who approved a change (display only).
    final requests = <Map>[];
    for (final boxName in ['local_edit_requests', LocalStorageService.restockRequestsBox]) {
      try {
        if (Hive.isBoxOpen(boxName)) requests.addAll(Hive.box(boxName).values.whereType<Map>());
      } catch (e, st) {
        logQuiet(e, st, 'inventory#batch-requests');
      }
    }

    final title = _shownName(rows.first, name: (rows.first['name'] ?? 'Medicine').toString());
    final total = batches.fold<double>(0, (s, b) => s + (StockReader.qty(b) > 0 ? StockReader.qty(b) : 0));
    String f(num v) => v == v.roundToDouble() ? NumberFormat('#,###').format(v) : v.toStringAsFixed(1);
    String day(DateTime? t) => t == null ? '—' : DateFormat('dd-MM-yyyy').format(t.toLocal());
    DateTime? expiryOf(Map<String, dynamic> b) {
      final raw = (b['expiryDate'] ?? '').toString().trim();
      if (raw.isEmpty) return null;
      try {
        final d = _parseExpiry(raw);
        return d.year >= 3000 ? null : d;
      } catch (_) {
        return null;
      }
    }

    String expiryText(Map<String, dynamic> b) {
      final d = expiryOf(b);
      if (d == null) return '—';
      final monthsLeft = (d.year - DateTime.now().year) * 12 + d.month - DateTime.now().month;
      final label = DateFormat('MMM yyyy').format(d);
      if (monthsLeft < 0) return '$label (expired)';
      if (monthsLeft <= 3) return '$label (in $monthsLeft mo)';
      return label;
    }

    String addedText(Map<String, dynamic> b) {
      final id = b['id'].toString();
      final created = DateTime.tryParse((b['createdAt'] ?? b['addedAt'] ?? '').toString());
      var by = (b['addedBy'] ?? b['performedByName'] ?? b['createdByName'] ?? '').toString().trim();
      var when = created;
      final firstIn = moves.where((m) => m.medicineId == id && m.delta > 0 && m.kind == StockMoveKind.restock).toList();
      if (firstIn.isNotEmpty) {
        final earliest = firstIn.last;
        when ??= earliest.at;
        if (by.isEmpty) by = earliest.by;
      }
      if (when == null) return 'Before this PC\'s records';
      return [day(when), if (by.isNotEmpty) by].join(' · ');
    }

    final next = batches.where((b) => StockReader.qty(b) > 0).firstOrNull;

    // Merge batches (user, 2026-12-07): offered when two or more live batches of this one
    // medicine sit in one pool. Not in the "merge by formula" view (different medicines).
    final mergePool = pools.length == 1 ? refs.first.$1 : null;
    final mergeable = mergePool == null || _mergeByFormula
        ? const <Map<String, dynamic>>[]
        : BatchTools.liveBatches(mergePool, ids);
    final canMerge = mergeable.length >= 2;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        final head = TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: c.textMuted, letterSpacing: 0.4);
        final cell = TextStyle(fontSize: 12.5, color: c.textPrimary, fontFeatures: const [FontFeature.tabularFigures()]);
        Widget section(String t, {String? hint, IconData? icon}) => Padding(
              padding: const EdgeInsets.only(top: 18, bottom: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                if (icon != null) ...[Icon(icon, size: 16, color: c.brand), const SizedBox(width: 6)],
                Text(t, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: c.textPrimary)),
                if (hint != null) ...[
                  const SizedBox(width: 8),
                  Expanded(child: Text(hint, style: TextStyle(fontSize: 11, color: c.textMuted))),
                ],
              ]),
            );
        Widget line(List<(int, Widget)> cols, {Color? bg}) => Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              decoration: BoxDecoration(color: bg, border: Border(bottom: BorderSide(color: c.border))),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final (n, (flex, w)) in cols.indexed) ...[
                  if (n > 0) const SizedBox(width: 10),
                  Expanded(flex: flex, child: w),
                ],
              ]),
            );
        Widget txt(String s, [TextStyle? st]) => Text(s, style: st ?? cell, maxLines: 2, overflow: TextOverflow.ellipsis);
        Widget hd(String s) => Text(s, style: head, maxLines: 1);
        Widget none(String t) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(t, style: TextStyle(fontSize: 12, color: c.textMuted)),
            );
        Widget stat(IconData icon, String label, String value, Color tone) => Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: tone.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tone.withValues(alpha: 0.25)),
                ),
                child: Row(children: [
                  Icon(icon, size: 18, color: tone),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(label, style: TextStyle(fontSize: 11, color: c.textMuted)),
                      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tone)),
                    ]),
                  ),
                ]),
              ),
            );

        (String, IconData, Color) kindLabel(StockMovement m) => switch (m.kind) {
              _ when StockMonthBook.isMergeMove(m) => (
                  m.delta >= 0 ? 'Merged in (from another batch)' : 'Merged out (into another batch)',
                  GIcons.layers,
                  c.textSecondary
                ),
              StockMoveKind.restock => ('Stock added', Icons.add_box_rounded, c.success),
              StockMoveKind.dispense => ('Given to patient', Icons.medication_rounded, c.info),
              StockMoveKind.returned => ('Returned', Icons.undo_rounded, c.success),
              StockMoveKind.count => StockMoveClasses.isExpiredWriteOff(m)
                  ? ('Expired (written off)', Icons.remove_circle_outline_rounded, c.danger)
                  : ('Counted (set to count)', Icons.fact_check_rounded, c.warning),
              StockMoveKind.adjust => StockRemoval.isRemoval(m)
                  ? ('Removed: ${StockMoveClasses.removalReason(m)}', Icons.remove_circle_outline_rounded, c.danger)
                  : (m.delta >= 0 ? 'Corrected up' : 'Corrected down', Icons.tune_rounded, c.warning),
            };

        final batchById = {for (final b in batches) b['id'].toString(): b};

        return _InvDialogShell(
          icon: GIcons.inventory,
          title: title,
          maxWidth: 860,
          actions: [
            // Damaged / expired / lost (stock audit plan part 10): always through a request.
            if (mergePool != null && !_mergeByFormula)
              OutlinedButton.icon(
                key: const ValueKey('batches-remove'),
                onPressed: () => Navigator.pop(ctx, 'remove'),
                icon: Icon(Icons.remove_circle_outline_rounded, size: 16, color: c.danger),
                label: Text('Remove damaged / expired', style: TextStyle(color: c.danger)),
              ),
            if (canMerge)
              OutlinedButton.icon(
                key: const ValueKey('batches-merge'),
                onPressed: () => Navigator.pop(ctx, 'merge'),
                icon: const Icon(GIcons.layers, size: 16),
                label: const Text('Merge batches'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          ],
          body: SizedBox(
            width: 820,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                stat(Icons.inventory_2_rounded, 'In stock now', f(total), total > 0 ? c.brand : c.danger),
                const SizedBox(width: 8),
                stat(Icons.layers_rounded, 'Batches', '${batches.length}', c.textSecondary),
                const SizedBox(width: 8),
                stat(Icons.event_rounded, 'Given out next', next == null ? '—' : expiryText(next), c.warning),
              ]),

              section('Batches', icon: Icons.layers_rounded, hint: 'The batch that expires first is given out first.'),
              line([
                (5, hd('NAME ON BATCH')),
                (3, hd('FORM · DOSE')),
                (3, hd('EXPIRES')),
                (2, hd('IN STOCK')),
                (4, hd('ADDED')),
              ], bg: c.surfaceSunken),
              for (final (i, b) in batches.indexed)
                line([
                  (
                    5,
                    Row(children: [
                      if (i == 0 && StockReader.qty(b) > 0)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Tooltip(message: 'Given out next', child: Icon(Icons.arrow_right_alt_rounded, size: 16, color: c.warning)),
                        ),
                      Expanded(child: txt(_shownName(b, name: (b['name'] ?? '—').toString()))),
                    ])
                  ),
                  (3, txt([(b['type'] ?? '').toString(), (b['dose'] ?? '').toString()].where((s) => s.trim().isNotEmpty).join(' · '))),
                  (3, txt(expiryText(b))),
                  (
                    2,
                    txt(f(StockReader.qty(b) < 0 ? 0 : StockReader.qty(b)),
                        cell.copyWith(fontWeight: FontWeight.w700, color: StockReader.qty(b) > 0 ? c.textPrimary : c.textMuted))
                  ),
                  (4, txt(addedText(b), cell.copyWith(color: c.textSecondary))),
                ]),

              section('Month by month', icon: Icons.calendar_month_rounded, hint: 'All batches together.'),
              if (months.isEmpty)
                none('No month figures on this PC yet.')
              else ...[
                line([(4, hd('MONTH')), (3, hd('ADDED')), (3, hd('GIVEN OUT')), (3, hd('CORRECTIONS'))], bg: c.surfaceSunken),
                for (final e in months.entries)
                  for (final r in e.value)
                    line([
                      (4, txt(() {
                        final p = e.key.split('-');
                        final y = int.tryParse(p.first), mo = p.length > 1 ? int.tryParse(p[1]) : null;
                        return y == null || mo == null ? e.key : DateFormat('MMMM yyyy').format(DateTime(y, mo));
                      }())),
                      (3, txt(r.added == 0 ? '—' : '+${f(r.added)}', cell.copyWith(color: r.added == 0 ? c.textMuted : c.success))),
                      (3, txt(r.dispensed == 0 ? '—' : '−${f(r.dispensed)}', cell.copyWith(color: r.dispensed == 0 ? c.textMuted : c.info))),
                      (3, txt(r.adjusted == 0 ? '—' : '${r.adjusted > 0 ? '+' : '−'}${f(r.adjusted.abs())}')),
                    ]),
              ],

              section('What happened', icon: Icons.history_rounded, hint: 'Newest first. What was done, who did it, who asked and who approved.'),
              if (moves.isEmpty && logs.isEmpty)
                none('No changes kept on this PC for these batches (changes older than 3 weeks are summed up in the month table).')
              else ...[
                line([(3, hd('WHEN')), (5, hd('WHAT HAPPENED')), (2, hd('QUANTITY')), (3, hd('BATCH')), (4, hd('WHO'))], bg: c.surfaceSunken),
                for (final m in moves.take(60))
                  () {
                    final (_, icon, tone) = kindLabel(m);
                    final story = StockChangeStory.of(m, requests);
                    final b = batchById[m.medicineId];
                    return line([
                      (3, txt(DateFormat('dd-MM-yyyy, h:mm a').format(m.at.toLocal()))),
                      (
                        5,
                        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 15, color: tone)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              txt(story.what),
                              if (story.delivery.isNotEmpty)
                                Text('Delivery: ${story.delivery}', style: cell.copyWith(fontSize: 11, color: c.textSecondary)),
                              if (story.reason.isNotEmpty)
                                Text('Reason: ${story.reason}', style: cell.copyWith(fontSize: 11, color: c.textMuted)),
                            ]),
                          ),
                        ])
                      ),
                      (2, txt('${m.delta >= 0 ? '+' : '−'}${f(m.delta.abs())}', cell.copyWith(fontWeight: FontWeight.w700, color: m.delta >= 0 ? c.success : c.danger))),
                      (3, txt(b == null ? '—' : expiryText(b), cell.copyWith(color: c.textSecondary))),
                      (
                        4,
                        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          for (final w in story.whoLines()) txt(w, cell.copyWith(color: c.textSecondary)),
                        ])
                      ),
                    ]);
                  }(),
                for (final e in logs.take(30))
                  line([
                    (3, txt(() {
                      final t = _logTime(e);
                      return t == null ? '—' : DateFormat('dd-MM-yyyy, h:mm a').format(t);
                    }())),
                    (5, txt(switch (_logGroup((e['action'] ?? '').toString())) {
                      'dispensed' => 'Given to patient',
                      _ => StockLogDisplay.shortLabel((e['action'] ?? '').toString()),
                    })),
                    (2, txt(() {
                      final before = _logNum(e['quantityBefore']), after = _logNum(e['quantityAfter']);
                      final added = _logNum(e['quantityAdded']), removed = _logNum(e['quantityRemoved']);
                      if (before != null && after != null && before != after) return '${f(before)} → ${f(after)}';
                      if (added != null && added > 0) return '+${f(added)}';
                      if (removed != null && removed > 0) return '−${f(removed)}';
                      return '—';
                    }())),
                    (3, txt(() {
                      final was = (e['expiryBefore'] ?? '').toString().trim();
                      final now = (e['expiryDate'] ?? '').toString().trim();
                      if (was.isNotEmpty && now.isNotEmpty && was != now) return '${_formatDate(was)} → ${_formatDate(now)}';
                      return now.isEmpty ? '—' : _formatDate(now);
                    }(), cell.copyWith(color: c.textSecondary))),
                    (
                      4,
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        for (final w in _logWhoLines(e)) txt(w, cell.copyWith(color: c.textSecondary)),
                      ])
                    ),
                  ]),
              ],
              const SizedBox(height: 10),
              Row(children: [
                Icon(Icons.info_outline_rounded, size: 14, color: c.textMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Shows what this PC has received. The server PC holds the fullest record; '
                    'single changes are kept for 3 weeks, the month table keeps the totals.',
                    style: TextStyle(fontSize: 11, color: c.textMuted),
                  ),
                ),
              ]),
            ]),
          ),
        );
      },
    );
    if (action == 'remove' && mergePool != null && mounted) {
      final sent = await showRemoveStockDialog(context,
          pool: mergePool, batches: BatchTools.liveBatches(mergePool, ids), branchId: _effectiveBranchId);
      if (sent != null && mounted) {
        GmwfNotify.done(context, 'Sent for approval', detail: 'Nothing leaves the stock until someone else approves it.');
        _loadDataFromHive();
      }
    }
    if (action == 'merge' && mergePool != null && mounted) {
      final done = await showMergeBatchesDialog(context,
          pool: mergePool, batches: mergeable, branchId: _effectiveBranchId);
      if (done && mounted) _loadDataFromHive();
    }
  }

  /// "Who" lines for an inventory-log entry: who did it, and for a request who asked / approved.
  static List<String> _logWhoLines(Map e) {
    String s(Object? v) {
      final t = (v ?? '').toString().trim();
      return (t == 'null' || RegExp(r'^[A-Za-z0-9_\-]{20,}$').hasMatch(t)) ? '' : t;
    }

    final asked = s(e['requesterName']).isNotEmpty ? s(e['requesterName']) : s(e['requestedByName']);
    final approved = [e['approvedByName'], e['reviewedByName'], e['approvedBy'], e['reviewedBy']].map(s).firstWhere((x) => x.isNotEmpty, orElse: () => '');
    final by = [e['performedByName'], e['createdByName'], e['performedBy']].map(s).firstWhere((x) => x.isNotEmpty, orElse: () => '');
    return [
      if (asked.isNotEmpty) 'Asked by $asked',
      if (approved.isNotEmpty) 'Approved by $approved',
      if (by.isNotEmpty && by != approved && by != asked) 'By $by',
      if (asked.isEmpty && approved.isEmpty && by.isEmpty) 'Not recorded',
    ];
  }

  /// A batch with no expiry (user, 2026-12-07): add the month, merge it into a dated batch,
  /// or ask to remove it. Nobody deletes it directly from here.
  Future<void> _openNoExpiry(Map<String, dynamic> row) async {
    final refs = _batchRefs(row);
    if (refs.isEmpty) return;
    // The record behind this row that really has no expiry (a row can be several records).
    (StockPool, String)? hit;
    for (final r in refs) {
      final it = StockLedger.item(r.$1.key, r.$2);
      if (it != null && it['deleted'] != true && InventoryEntryChecks.hasNoExpiry(it['expiryDate'] ?? it['expiry'])) {
        hit = r;
        break;
      }
    }
    hit ??= refs.first;
    final live = BatchTools.liveBatches(hit.$1, [hit.$2]);
    if (live.isEmpty) return;
    final changed = await showNoExpiryDialog(context,
        pool: hit.$1,
        batch: live.first,
        needsApproval: widget.isDispenser && !widget.isAdmin,
        branchId: _effectiveBranchId);
    if (changed && mounted) _loadDataFromHive();
  }

  /// "What do these tags mean?" next to the "To check" chip: a visible, labelled button.
  Widget _tagsHelpButton() {
    final c = context.comfort;
    return TextButton.icon(
      key: const ValueKey('stock-tags-help'),
      onPressed: () => showStockTagsHelp(context),
      style: TextButton.styleFrom(
        foregroundColor: c.textSecondary,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 34),
        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
      ),
      icon: const Icon(GIcons.info, size: 14),
      // Short label: the desktop toolbar is one row. The dialog's title is the full question.
      label: const Text('Tag meanings'),
    );
  }

  Widget _nebulizationRow(double w, int products, {Object? no}) {
    final c = context.comfort;
    final s = NebulizationKit.summary(_singleViewPool!);
    final ok = s.count > 0;
    final accent = ok ? c.brand : c.warning;
    final hint = ok
        ? '1 nebulization = 1 Ventolin dose (0.5 ml) + 1 saline dose (1 ml)'
        : 'The doctor cannot prescribe it yet: ${NebulizationKit.missing(_singleViewPool!) ?? ''}';
    return InkWell(
      onTap: () => setState(() => _nebOpen = !_nebOpen),
      child: Container(
        width: w,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: c.surfaceSunken.withValues(alpha: 0.6),
          border: Border(
            bottom: BorderSide(color: c.border.withValues(alpha: 0.75)),
            left: BorderSide(color: accent, width: 3),
          ),
        ),
        child: Row(children: [
          if (no != null) SizedBox(width: 30, child: Text('$no', style: TextStyle(color: c.textSecondary, fontSize: 12.5, fontWeight: FontWeight.w700))),
          Icon(_nebOpen ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 18, color: c.textSecondary),
          const SizedBox(width: 6),
          MedicineTypeIcon(type: 'Nebulization', size: 18, color: accent),
          const SizedBox(width: 9),
          Text('Nebulization', style: TextStyle(color: c.textPrimary, fontSize: 13, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Text('$products product${products == 1 ? '' : 's'}',
              style: TextStyle(color: c.textMuted, fontSize: 11.5, fontWeight: FontWeight.w600)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w500)),
          ),
          const SizedBox(width: 10),
          Text('${s.count}', style: TextStyle(color: accent, fontSize: 14, fontWeight: FontWeight.w800)),
          const SizedBox(width: 5),
          Text('available', style: TextStyle(color: c.textMuted, fontSize: 11, fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  Widget _buildSelectionActionBar() {
    final allSelected = _allFilteredSelected;
    final count = _selectedBatchKeys.length;
    final total = _filteredBatches.length;

    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: c.dangerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.danger.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          // Select all checkbox
          InkWell(
            onTap: _toggleSelectAll,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: Checkbox(
                      value: allSelected,
                      tristate: count > 0 && !allSelected,
                      activeColor: c.danger,
                      onChanged: (_) => _toggleSelectAll(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    allSelected ? 'Deselect All' : 'Select All ($total)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: c.danger,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 14),
          // Count badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(
              color: count > 0 ? c.danger.withValues(alpha: 0.15) : c.surfaceSunken,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '$count of $total selected',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: count > 0 ? c.danger : c.textSecondary,
              ),
            ),
          ),
          const Spacer(),
          // Delete selected button
          ElevatedButton.icon(
            onPressed: count > 0 ? _confirmDeleteSelectedMedicines : null,
            icon: Icon(GIcons.delete, size: 16, color: count > 0 ? c.onBrand : c.textMuted),
            label: Text(
              'Delete Selected ($count)',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: c.danger,
              foregroundColor: c.onBrand,
              disabledBackgroundColor: c.surfaceSunken,
              disabledForegroundColor: c.textMuted,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              minimumSize: const Size(0, 36),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
          const SizedBox(width: 8),
          // Cancel / Exit button
          OutlinedButton.icon(
            onPressed: () {
              setState(() {
                _isSelectMode = false;
                _selectedBatchKeys.clear();
                _processData();
              });
            },
            icon: const Icon(Icons.close_rounded, size: 16),
            label: const Text('Exit Selection', style: TextStyle(fontSize: 12)),
            style: OutlinedButton.styleFrom(
              foregroundColor: c.textSecondary,
              side: BorderSide(color: c.borderStrong),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              minimumSize: const Size(0, 36),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCampFilterChip(String campId, String label) {
    final c = context.comfort;
    final active = _selectedCampFilter ?? 'all';
    final isSelected = active == campId || (campId == 'haji_camp' && active == 'haji') || (campId == 'haji' && active == 'haji_camp');
    return InkWell(
      onTap: () {
        setState(() {
          _selectedCampFilter = campId;
          _selectedBatchKeys.clear();
          _displayLimit = 50;
          _loadDataFromHive();
        });
        if (!_isHigherAuthority) {
          CampSessionService.setActiveCamp(campId, isManual: true);
        }
      },
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? c.brand : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w600,
            color: isSelected ? c.onBrand : c.textSecondary,
          ),
        ),
      ),
    );
  }

  /// Camp selector bar for Higher Authority users — branch selection itself is controlled
  /// by the top-bar branch selector so there is zero duplication or clashing across screens.
  /// Shows Camp chips ONLY when the active branch has multiple camps (e.g. Karachi -> Saddar / Haji Camp),
  /// or a brief hint when "All Branches" is active in the top bar.
  Widget _buildCampScopeBar() {
    final c = context.comfort;
    if (_isAllBranchesMode) {
      return Container(
        margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.brand.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(Icons.public_rounded, size: 16, color: c.brand),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Viewing All Branches — choose a specific branch from the top bar above to view or manage only that branch\'s inventory.',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
              ),
            ),
          ],
        ),
      );
    }

    final effBranch = _effectiveBranchId;
    final branchCamps = CampSessionService.getCampsForBranch(effBranch);
    final hasCamps = (CampSessionService.hasCampsForBranch(effBranch) || effBranch.contains('karachi')) &&
        branchCamps.isNotEmpty;
    if (!hasCamps) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.brand.withValues(alpha: 0.25)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.brandSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(Icons.location_on_rounded, size: 15, color: c.brand),
              ),
              const SizedBox(width: 8),
              Text(
                'Camp:',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: c.textPrimary),
              ),
            ],
          ),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: c.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_campAllowed('all')) _buildCampFilterChip('all', 'All Camps'),
                for (final camp in branchCamps.where((m) => _campAllowed((m['id'] ?? '').toString()))) ...[
                  const SizedBox(width: 2),
                  _buildCampFilterChip(
                    (camp['id'] ?? '').toString(),
                    (camp['name'] ?? camp['id'] ?? '').toString(),
                  ),
                ],
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: c.brand.withValues(alpha: 0.25)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.track_changes_rounded, size: 13, color: c.brand),
                const SizedBox(width: 5),
                Text(
                  'Active: ${_getBranchName()}',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.brand),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// HQ tools bar — visible ONLY to Chairman, HQ Manager & Admins. One slim card in the
  /// stock screens' look (user, 2026-12-05: "redesign this"): who sees it on the left, the
  /// everyday actions as buttons, the removal tools in one labelled "Clean up" menu.
  Widget _buildHigherAuthorityControls() {
    final c = context.comfort;
    final isCompact = GBreakpoint.isCompact(context);
    const h = 36.0;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(9));
    const pad = EdgeInsets.symmetric(horizontal: 12);
    const labelStyle = TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5);
    final busy = _isDeletingBatches;

    void openRegister() {
      const regIdx = 2;
      if (regIdx < _tabCtrl.length) {
        _tabCtrl.animateTo(regIdx);
        setState(() {});
      } else {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => InventoryUpdatePage(
              branchId: _effectiveBranchId,
              isAdmin: widget.isAdmin,
              isDispenser: widget.isDispenser,
              isDoctor: widget.isDoctor,
              showMode: 2,
            ),
          ),
        );
      }
    }

    final who = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: c.warningBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.warning.withValues(alpha: 0.24)),
          ),
          child: Icon(GIcons.shield, color: c.warning, size: 19),
        ),
        const SizedBox(width: 12),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('HQ tools', style: TextStyle(color: c.textPrimary, fontSize: 14, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(GIcons.visibilityOff, size: 12, color: c.textMuted),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      'Only Chairman, HQ Manager & Admins see this',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.textSecondary, fontSize: 11.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );

    final actions = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_canRegisterMedicine)
          SizedBox(
            height: h,
            child: ElevatedButton.icon(
              onPressed: openRegister,
              icon: const Icon(GIcons.add, size: 16),
              label: const Text('Register medicine', style: labelStyle),
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                elevation: 0,
                padding: pad,
                shape: shape,
              ),
            ),
          ),
        SizedBox(
          height: h,
          child: OutlinedButton.icon(
            onPressed: _isRefreshingInventory ? null : _syncInventoryFromCloud,
            icon: _isRefreshingInventory
                ? SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.textSecondary),
                  )
                : Icon(GIcons.sync, size: 16, color: c.brand),
            label: Text(_isRefreshingInventory ? 'Syncing…' : 'Sync from cloud', style: labelStyle),
            style: OutlinedButton.styleFrom(
              backgroundColor: c.surfaceSunken,
              foregroundColor: c.textPrimary,
              side: BorderSide(color: c.border),
              padding: pad,
              shape: shape,
            ),
          ),
        ),
        SizedBox(
          height: h,
          child: OutlinedButton.icon(
            onPressed: busy
                ? null
                : () => setState(() {
                      _isSelectMode = !_isSelectMode;
                      if (!_isSelectMode) _selectedBatchKeys.clear();
                      _processData();
                    }),
            icon: Icon(_isSelectMode ? GIcons.close : GIcons.checklist, size: 16),
            label: Text(_isSelectMode ? 'Stop selecting' : 'Select to delete', style: labelStyle),
            style: OutlinedButton.styleFrom(
              backgroundColor: _isSelectMode ? c.dangerBg : c.surfaceSunken,
              foregroundColor: c.danger,
              side: BorderSide(color: c.danger.withValues(alpha: _isSelectMode ? 0.8 : 0.45)),
              padding: pad,
              shape: shape,
            ),
          ),
        ),
        Opacity(
          opacity: busy ? 0.5 : 1,
          child: IgnorePointer(
            ignoring: busy,
            child: GmwfMenuButton<String>(
              label: 'Clean up',
              icon: GIcons.delete,
              tooltip: 'Remove medicines from this branch / camp',
              items: [
                GmwfMenuItem('barcodes', 'Remove by barcodes…', icon: GIcons.qr, tone: c.danger),
                GmwfMenuItem('unbarcoded', 'Remove medicines without a barcode…', icon: GIcons.filter, tone: c.warning),
                GmwfMenuItem('wipe', 'Wipe this pool (all stock here)…', icon: GIcons.delete, tone: c.danger),
              ],
              onSelected: (v) {
                switch (v) {
                  case 'barcodes':
                    _showSelectByBarcodesDialog();
                  case 'unbarcoded':
                    _showRemoveUnbarcodedDialog();
                  case 'wipe':
                    _confirmWipeSelectedPool();
                }
              },
            ),
          ),
        ),
      ],
    );

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: EdgeInsets.symmetric(horizontal: isCompact ? 10 : 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 900) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [who, const SizedBox(height: 10), actions],
          );
        }
        return Row(
          children: [
            Flexible(child: who),
            const SizedBox(width: 16),
            actions,
          ],
        );
      }),
    );
  }
  /// Higher Authority tool: paste/type 3-digit barcodes (e.g. `012, 040, 046, 053, 059, 063, 071`)
  /// to immediately preview and either select or permanently delete all matching batches in the
  /// currently selected Branch / Camp.
  Future<void> _showSelectByBarcodesDialog() async {
    if (_blockRemovalInAllBranches()) return;
    final scopeLabel = _getBranchName();
    List<Map<String, dynamic>> matchedBatches = [];
    List<String> parsedCodes = [];
    List<String> notFoundCodes = [];

    void recompute(String raw) {
      // A segment (line / comma part) with words, like "Ponstan 250 046", gives only its LAST
      // 3-digit code (the dose 250 is not a barcode). A bare list "012 040 046" gives all.
      final threeDigits = RegExp(r'^\d{3}$');
      final tokens = <String>[];
      for (final seg in raw.split(RegExp(r'[\n,;]+'))) {
        final parts = seg.trim().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
        if (parts.isEmpty) continue;
        final codes = parts.where(threeDigits.hasMatch).toList();
        if (codes.isEmpty) continue;
        final hasWords = parts.any((p) => RegExp(r'[A-Za-z؀-ۿ]').hasMatch(p));
        tokens.addAll(hasWords ? [codes.last] : codes);
      }
      final normSet = <String>{};
      for (final t in tokens) {
        final norm = MasterProformaService.parseBarcodeQuery(t);
        if (norm != null) normSet.add(norm);
      }
      parsedCodes = normSet.toList()..sort();
      final matched = <Map<String, dynamic>>[];
      final foundCodes = <String>{};
      for (final b in _groupedBatches) {
        final bar = MasterProformaService.normalizeProformaBarcode(
            (b['barcode'] ?? b['rollNo'] ?? '').toString());
        if (bar != null && normSet.contains(bar)) {
          matched.add(b);
          foundCodes.add(bar);
        }
      }
      matchedBatches = matched;
      notFoundCodes = parsedCodes.where((c) => !foundCodes.contains(c)).toList();
    }

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => _InvDialogShell(
          icon: Icons.qr_code_scanner_rounded,
          tone: ctx.comfort.danger,
          title: 'Remove Medicines by Barcodes — $scopeLabel',
          maxWidth: 580,
          body: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Enter 3-digit barcodes separated by spaces, commas, or new lines — or paste lines like "Calcium 012" directly. '
                    'Only medicines in "$scopeLabel" will be matched.',
                    style: const TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    maxLines: 3,
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: '012, 040, 046, 053, 059, 063, 071',
                      contentPadding: EdgeInsets.all(10),
                    ),
                    onChanged: (v) => setDlgState(() => recompute(v)),
                  ),
                  const SizedBox(height: 10),
                  if (parsedCodes.isNotEmpty) ...[
                    Text(
                      'Matched ${matchedBatches.length} medicine row(s) in $scopeLabel'
                      '${notFoundCodes.isNotEmpty ? ' • Not found: ${notFoundCodes.join(", ")}' : ''}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: matchedBatches.isNotEmpty ? ctx.comfort.danger : ctx.comfort.textSecondary,
                      ),
                    ),
                    if (matchedBatches.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 200),
                        decoration: BoxDecoration(
                          color: ctx.comfort.surfaceSunken,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: ctx.comfort.border),
                        ),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < matchedBatches.length; i++) ...[
                                if (i > 0) Divider(height: 1, color: ctx.comfort.border),
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 4),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: ctx.comfort.brand.withValues(alpha: 0.12),
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          MasterProformaService.displayBarcode((matchedBatches[i]['barcode'] ?? '—').toString(), matchedBatches[i]['type']?.toString()),
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          '${matchedBatches[i]['name']} (${matchedBatches[i]['type'] ?? ''} ${matchedBatches[i]['dose'] ?? ''})',
                                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      Text(
                                        'Qty: ${matchedBatches[i]['quantity'] ?? 0}',
                                        style: TextStyle(fontSize: 11.5, color: ctx.comfort.textMuted),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            if (matchedBatches.isNotEmpty)
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'select'),
                icon: const Icon(Icons.checklist_rounded, size: 16),
                label: Text('Select (${matchedBatches.length})'),
              ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: ctx.comfort.danger,
                foregroundColor: ctx.comfort.onBrand,
              ),
              onPressed: matchedBatches.isEmpty ? null : () => Navigator.pop(ctx, 'delete'),
              icon: const Icon(GIcons.delete, size: 17),
              label: Text('Remove (${matchedBatches.length})'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || action == null || matchedBatches.isEmpty) return;

    if (action == 'select') {
      setState(() {
        _isSelectMode = true;
        _selectedBatchKeys.clear();
        for (final b in matchedBatches) {
          final k = (b['batchKey'] ?? '').toString();
          if (k.isNotEmpty) _selectedBatchKeys.add(k);
        }
        _processData();
      });
      return;
    }

    if (action == 'delete') {
      final reason = await _askRemovalReason(count: matchedBatches.length, scope: scopeLabel);
      if (reason == null || !mounted) return;
      setState(() => _isDeletingBatches = true);
      try {
        final byPool = <StockPool, List<String>>{};
        for (final b in matchedBatches) {
          for (final (pool, id) in _batchRefs(b)) {
            byPool.putIfAbsent(pool, () => []).add(id);
          }
        }
        final res = await StockWipeService.removeBatches(byPool, reason: reason);
        if (mounted) {
          setState(() => _isDeletingBatches = false);
          _loadDataFromHive();
          AppToast.showSnackBar(
            context,
            SnackBar(
              content: Text(
                res.hasErrors
                    ? '⚠️ Removed ${res.localRemoved} (${res.errors.first})'
                    : '✅ Removed ${res.localRemoved} medicine(s) from $scopeLabel and logged the reason.',
              ),
              backgroundColor: res.hasErrors ? context.comfort.warning : context.comfort.success,
              duration: const Duration(seconds: 4),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          setState(() => _isDeletingBatches = false);
          AppToast.showSnackBar(context, SnackBar(content: Text('Delete error: $e'), backgroundColor: context.comfort.danger));
        }
      }
    }
  }

  /// Higher Authority tool: scans either the selected Branch/Camp OR ALL Branches & Camps
  /// (local Hive + Firestore server) for medicines with no barcode or not carrying an official
  /// GMWF Master Proforma barcode, previews them, and deletes them permanently everywhere.
  Future<void> _showRemoveUnbarcodedDialog() async {
    // Default to the branch picked in the top bar; "All" must be chosen on purpose.
    var allInventories = _isAllBranchesMode;
    final scopeAtOpen = _isAllBranchesMode ? 'All branches & camps' : _getBranchName();
    final poolsAtOpen = _viewPools();
    var scanning = false;
    var deleting = false;
    var scannedOnce = false;
    String statusText = 'Choose a scope and click Scan to find all medicines without an official GMWF medicine barcode.';
    List<UnbarcodedMedicineMatch> matches = [];
    List<String> scanErrors = [];
    int totalScanned = 0;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          Future<void> runScan() async {
            setDlgState(() {
              scanning = true;
              scannedOnce = false;
              matches = [];
              scanErrors = [];
              statusText = allInventories
                  ? 'Scanning ALL branches & camps (Local + Firestore Cloud)…'
                  : 'Scanning $scopeAtOpen (Local + Firestore Cloud)…';
            });
            try {
              final pools = allInventories
                  ? await StockWipeService.allBranchPools(includeCloudBranches: true)
                  : poolsAtOpen;
              final res = await StockWipeService.scanUnbarcodedMedicines(
                pools: pools,
                includeCloud: true,
                onProgress: (msg) {
                  if (ctx.mounted) setDlgState(() => statusText = msg);
                },
              );
              if (ctx.mounted) {
                setDlgState(() {
                  scanning = false;
                  scannedOnce = true;
                  matches = res.matches;
                  totalScanned = res.totalScanned;
                  scanErrors = res.errors;
                  statusText = matches.isEmpty
                      ? '✅ All $totalScanned scanned medicine(s) have a valid official GMWF barcode!'
                      : 'Found ${matches.length} medicine(s) without an official GMWF barcode (out of $totalScanned scanned across ${pools.length} pool(s)).';
                });
              }
            } catch (e) {
              if (ctx.mounted) {
                setDlgState(() {
                  scanning = false;
                  scannedOnce = true;
                  scanErrors = ['Scan failed: $e'];
                  statusText = '❌ Scan failed: $e';
                });
              }
            }
          }

          Future<void> runDelete() async {
            if (matches.isEmpty || deleting) return;
            final reason = await _askRemovalReason(
              count: matches.length,
              scope: allInventories
                  ? 'ALL branches & camps (${matches.map((m) => m.pool.key).toSet().length} pools)'
                  : scopeAtOpen,
            );
            if (reason == null || !ctx.mounted) return;
            setDlgState(() {
              deleting = true;
              statusText = 'Removing ${matches.length} unbarcoded medicine(s)…';
            });
            try {
              final byPool = <StockPool, List<String>>{};
              for (final m in matches) {
                byPool.putIfAbsent(m.pool, () => []).add(m.medicineId);
              }
              final res = await StockWipeService.removeBatches(
                byPool,
                reason: reason,
                onProgress: (msg) {
                  if (ctx.mounted) setDlgState(() => statusText = msg);
                },
              );
              if (ctx.mounted) {
                Navigator.pop(ctx);
              }
              if (mounted) {
                _loadDataFromHive();
                AppToast.showSnackBar(
                  context,
                  SnackBar(
                    content: Text(
                      res.hasErrors
                          ? '⚠️ Removed ${res.localRemoved} (${res.errors.length} error(s): ${res.errors.first})'
                          : '✅ Removed ${res.localRemoved} unbarcoded medicine(s) and logged the reason.',
                    ),
                    backgroundColor: res.hasErrors ? context.comfort.warning : context.comfort.success,
                    duration: const Duration(seconds: 5),
                  ),
                );
              }
            } catch (e) {
              if (ctx.mounted) {
                setDlgState(() {
                  deleting = false;
                  statusText = '❌ Delete error: $e';
                });
              }
            }
          }

          final c = ctx.comfort;
          return _InvDialogShell(
            icon: Icons.cleaning_services_rounded,
            tone: c.warning,
            title: 'Remove Unbarcoded / Non-Catalog Medicines',
            maxWidth: 640,
            // Close stays disabled while a scan or removal runs (same as the Close button).
            showClose: !(scanning || deleting),
            body: SizedBox(
              width: 580,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Finds medicines that have NO barcode or whose barcode does not match our official GMWF Medicine Catalog. '
                    'Check the list before removing: a spelling variant of a real medicine can show up here.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (BranchLock.canPickOtherBranches())
                      ChoiceChip(
                        label: const Text('All Branches & Camps (All Inventories)'),
                        selected: allInventories,
                        onSelected: (scanning || deleting)
                            ? null
                            : (_) => setDlgState(() {
                                  allInventories = true;
                                  scannedOnce = false;
                                  matches = [];
                                }),
                      ),
                      ChoiceChip(
                        label: Text('Current Scope ($scopeAtOpen)'),
                        selected: !allInventories,
                        onSelected: (scanning || deleting || _isAllBranchesMode)
                            ? null
                            : (_) => setDlgState(() {
                                  allInventories = false;
                                  scannedOnce = false;
                                  matches = [];
                                }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.surfaceSunken,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.border),
                    ),
                    child: Row(
                      children: [
                        if (scanning || deleting) ...[
                          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Text(statusText, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                  if (scanErrors.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      'Notes: ${scanErrors.take(2).join(' | ')}',
                      style: TextStyle(fontSize: 11, color: c.warning),
                    ),
                  ],
                  if (matches.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 260),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.border),
                      ),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < matches.length; i++) ...[
                              if (i > 0) Divider(height: 1, color: c.border),
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 5),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            matches[i].name.isEmpty ? '(Blank / Unnamed)' : matches[i].name,
                                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          Text(
                                            '${matches[i].poolLabel} • ${matches[i].type.isEmpty ? 'No Type' : matches[i].type}'
                                            '${matches[i].dose.isNotEmpty ? ' ${matches[i].dose}' : ''} • Qty: ${matches[i].quantity.toInt()}',
                                            style: TextStyle(fontSize: 11, color: c.textMuted),
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: c.danger.withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        matches[i].rawBarcode.isEmpty ? 'No Barcode' : 'Invalid: ${matches[i].rawBarcode}',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: c.danger,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: (scanning || deleting) ? null : () => Navigator.pop(ctx),
                child: const Text('Close'),
              ),
              OutlinedButton.icon(
                onPressed: (scanning || deleting) ? null : runScan,
                icon: const Icon(Icons.search_rounded, size: 17),
                label: Text(scannedOnce ? 'Re-Scan' : 'Scan Now'),
              ),
              if (matches.isNotEmpty)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: c.danger,
                    foregroundColor: c.onBrand,
                  ),
                  onPressed: (scanning || deleting) ? null : runDelete,
                  icon: const Icon(GIcons.delete, size: 17),
                  label: Text('Remove All ${matches.length}'),
                ),
            ],
          );
        },
      ),
    );
  }

  /// Higher Authority tool: permanently wipes the currently selected single branch/camp pool
  /// after verifying the single wipe password (`admin123`), using `StockWipeService.wipePool`.
  Future<void> _confirmWipeSelectedPool() async {
    final pool = _singleViewPool;
    if (pool == null) {
      await showDialog(
        context: context,
        builder: (ctx) => _InvDialogShell(
          icon: Icons.info_outline_rounded,
          tone: ctx.comfort.info,
          title: 'Select a Specific Branch / Camp First',
          maxWidth: 460,
          body: const Text(
            'Please pick a specific branch from the top bar above (and a specific camp such as Saddar or Haji Camp if the branch has multiple camps) before wiping.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Understood')),
          ],
        ),
      );
      return;
    }

    var enteredPw = '';
    String? err;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => _InvDialogShell(
          icon: Icons.warning_amber_rounded,
          tone: ctx.comfort.danger,
          title: 'Wipe All Meds — ${_getBranchName()}',
          maxWidth: 500,
          body: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This will permanently wipe EVERY medicine and movement from:\n'
                  '• Pool: ${pool.key}\n'
                  '• Firestore: branches/${pool.cloudBranch}/${pool.collection}\n'
                  '• Connected Doctor, Dispensary & Hybrid desks\n\n'
                  'Enter the wipe password to confirm:',
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                TextField(
                  obscureText: true,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Wipe Password',
                    errorText: err,
                  ),
                  onChanged: (v) {
                    enteredPw = v;
                    if (err != null) setDlgState(() => err = null);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
              icon: const Icon(GIcons.delete, size: 17),
              label: const Text('Wipe Permanently'),
              onPressed: () {
                if (!StockAuthority.verifyWipePassword(enteredPw)) {
                  setDlgState(() => err = 'Incorrect password.');
                  return;
                }
                Navigator.pop(ctx, true);
              },
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _isDeletingBatches = true);
    try {
      final result = await StockWipeService.wipePool(pool);
      if (mounted) {
        setState(() => _isDeletingBatches = false);
        _loadDataFromHive();
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text(
              result.hasErrors
                  ? '⚠️ Wiped ${result.itemsWiped} local, ${result.cloudDocsDeleted} cloud (${result.errors.first})'
                  : '✅ Wiped ${pool.key} completely (Local: ${result.itemsWiped}, Firestore: ${result.cloudDocsDeleted}).',
            ),
            backgroundColor: result.hasErrors ? context.comfort.warning : context.comfort.success,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isDeletingBatches = false);
        AppToast.showSnackBar(context, SnackBar(content: Text('Wipe error: $e'), backgroundColor: context.comfort.danger));
      }
    }
  }

  Widget _buildMissingBarcodeFilterChip({bool isCompact = false}) {
    final c = context.comfort;
    final officialBarcodes = MasterProformaService.getOfficialBarcodes();
    final missingCount = _groupedBatches
        .where((b) => _isBatchMissingOfficialBarcode(b, officialBarcodes))
        .length;
    if (missingCount == 0 && !_filterMissingBarcodeOnly) {
      return const SizedBox.shrink();
    }
    return Tooltip(
      message: 'Show only medicines missing an official GMWF medicine barcode',
      child: InkWell(
        onTap: () {
          setState(() {
            _filterMissingBarcodeOnly = !_filterMissingBarcodeOnly;
            _displayLimit = 50;
            _processData();
          });
        },
        borderRadius: BorderRadius.circular(9),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: 34,
          padding: EdgeInsets.symmetric(horizontal: isCompact ? 8 : 9),
          decoration: BoxDecoration(
            color: _filterMissingBarcodeOnly
                ? c.warningBg
                : c.surfaceSunken,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: _filterMissingBarcodeOnly ? c.warning : c.border,
              width: _filterMissingBarcodeOnly ? 1.3 : 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _filterMissingBarcodeOnly ? GIcons.warning : GIcons.qr,
                size: 14,
                color: _filterMissingBarcodeOnly ? c.warning : c.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                'No Barcode ($missingCount)',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: _filterMissingBarcodeOnly ? FontWeight.w700 : FontWeight.w600,
                  color: _filterMissingBarcodeOnly ? c.warning : c.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilterSection() {
    final c = context.comfort;
    final isCompact = GBreakpoint.isCompact(context);
    final effBranch = _effectiveBranchId;
    final branchCamps = CampSessionService.getCampsForBranch(effBranch);
    final hasCamps = (effBranch.contains('karachi') || CampSessionService.hasCampsForBranch(effBranch)) &&
        branchCamps.isNotEmpty;
    final showInlineCampBar = hasCamps && !widget.isDoctor && !_isHigherAuthority;
    const ctrlHeight = 34.0;

    Widget buildSearchField() {
      return Container(
        height: ctrlHeight,
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.borderStrong),
        ),
        child: TextField(
          controller: _searchCtrl,
          cursorColor: c.brand,
          onChanged: (_) {
            setState(() {});
            _onSearchChanged();
          },
          style: TextStyle(fontSize: 12.5, color: c.textPrimary),
          decoration: InputDecoration(
            prefixIcon: Icon(GIcons.search, color: c.brand, size: 16),
            prefixIconConstraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            suffixIcon: _searchCtrl.text.isNotEmpty
                ? IconButton(
                    icon: Icon(GIcons.close, size: 15, color: c.textSecondary),
                    padding: EdgeInsets.zero,
                    tooltip: 'Clear search',
                    onPressed: () {
                      _searchCtrl.clear();
                      _displayLimit = 50;
                      setState(() => _processData());
                    },
                  )
                : null,
            hintText: isCompact
                ? 'Search formula or barcode...'
                : 'Search medicine, formula, or barcode (SYP-401)...',
            hintStyle: TextStyle(color: c.textMuted, fontSize: 12),
            border: InputBorder.none,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 9),
          ),
        ),
      );
    }

    // Shared dropdown look (lib/widgets/gmwf_select.dart): the button says what it filters.
    Widget buildDropdownChip({
      required String value,
      required List<String> items,
      required IconData icon,
      required ValueChanged<String?> onChanged,
      required String label,
      Map<String, int>? counts,
    }) {
      return GmwfSelect<String>(
        label: label,
        icon: icon,
        height: ctrlHeight,
        value: items.contains(value) ? value : items.first,
        items: [for (final v in items) GmwfSelectItem(v, v, count: counts?[v])],
        onChanged: onChanged,
      );
    }
    Widget buildCampBar() {
      return Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_campAllowed('all')) _buildCampFilterChip('all', isCompact ? '🏥 All' : '🏥 All Camps'),
            for (final camp in branchCamps.where((m) => _campAllowed((m['id'] ?? '').toString()))) ...[
              const SizedBox(width: 2),
              _buildCampFilterChip(
                (camp['id'] ?? '').toString(),
                '📍 ${(camp['name'] ?? camp['id'] ?? '').toString()}',
              ),
            ],
          ],
        ),
      );
    }

    List<Widget> buildActionButtons() {
      final btns = <Widget>[];
      final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
      final btnPad = EdgeInsets.symmetric(horizontal: isCompact ? 8 : 10);
      final labelStyle = TextStyle(fontWeight: FontWeight.w700, fontSize: isCompact ? 11.5 : 12);

      if (!_isSupervisorUser) {
        btns.add(
          SizedBox(
            height: ctrlHeight,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brand,
                foregroundColor: c.onBrand,
                elevation: 0,
                padding: btnPad,
                shape: shape,
              ),
              onPressed: () async {
                final res = await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => AddMedicinePage(
                      branchId: _effectiveBranchId,
                      isDispenser: widget.isDispenser,
                      isAdmin: widget.isAdmin,
                    ),
                  ),
                );
                if (res == true) _loadDataFromHive();
              },
              icon: const Icon(GIcons.add, size: 15),
              label: Text('Add Medicines', style: labelStyle),
            ),
          ),
        );
      }

      if (_isDoctorUser && !_canDeleteInventoryItem) {
        btns.add(
          _isRefreshingInventory
              ? Container(
                  height: ctrlHeight,
                  padding: btnPad,
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.brand.withValues(alpha: 0.4)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2, color: c.brand),
                      ),
                      const SizedBox(width: 6),
                      Text('Refreshing...', style: labelStyle.copyWith(color: c.brand)),
                    ],
                  ),
                )
              : SizedBox(
                  height: ctrlHeight,
                  child: Tooltip(
                    message: 'Fetch latest inventory from server / cloud',
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        backgroundColor: c.surfaceSunken,
                        foregroundColor: c.brand,
                        side: BorderSide(color: c.brand.withValues(alpha: 0.45)),
                        padding: btnPad,
                        shape: shape,
                      ),
                      onPressed: () => _refreshInventory(),
                      icon: const Icon(GIcons.refresh, size: 14),
                      label: Text('Refresh', style: labelStyle),
                    ),
                  ),
                ),
        );
      }

      btns.add(
        _isExportingPdf
            ? Container(
                height: ctrlHeight,
                padding: btnPad,
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.brand.withValues(alpha: 0.4)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: c.brand),
                    ),
                    const SizedBox(width: 6),
                    Text('Exporting...', style: labelStyle.copyWith(color: c.brand)),
                  ],
                ),
              )
            : SizedBox(
                height: ctrlHeight,
                child: Tooltip(
                  message: 'Download Inventory Checklist PDF',
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: c.surfaceSunken,
                      foregroundColor: c.brand,
                      side: BorderSide(color: c.brand.withValues(alpha: 0.45)),
                      padding: btnPad,
                      shape: shape,
                    ),
                    onPressed: _exportPdf,
                    icon: const Icon(GIcons.download, size: 14),
                    label: Text(isCompact ? 'Inventory PDF' : 'PDF', style: labelStyle),
                  ),
                ),
              ),
      );

      btns.add(
        SizedBox(
          height: ctrlHeight,
          child: Tooltip(
            message: 'Download Inventory Checklist Excel',
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                backgroundColor: c.surfaceSunken,
                foregroundColor: c.brand,
                side: BorderSide(color: c.brand.withValues(alpha: 0.45)),
                padding: btnPad,
                shape: shape,
              ),
              onPressed: _isExportingExcel ? null : _exportExcel,
              icon: const Icon(GIcons.download, size: 14),
              label: Text(
                _isExportingExcel ? 'Exporting...' : (isCompact ? 'Inventory Excel' : 'Excel'),
                style: labelStyle,
              ),
            ),
          ),
        ),
      );

      // Non-higher-authority roles with Register permission (e.g. Branch Manager) keep Register
      // Medicine in the regular toolbar; Chairman / HQ Manager / Admin have it in Higher Authority Controls.
      if (_canRegisterMedicine && !_isHigherAuthority) {
        btns.add(
          SizedBox(
            height: ctrlHeight,
            child: ElevatedButton.icon(
              onPressed: () {
                const regIdx = 2;
                if (regIdx < _tabCtrl.length) {
                  _tabCtrl.animateTo(regIdx);
                  setState(() {});
                } else {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => InventoryUpdatePage(
                        branchId: _effectiveBranchId,
                        isAdmin: widget.isAdmin,
                        isDispenser: widget.isDispenser,
                        isDoctor: widget.isDoctor,
                        showMode: 2,
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.add_circle_outline_rounded, size: 15),
              label: Text(isCompact ? 'Register Med' : 'Register Medicine', style: labelStyle),
              style: ElevatedButton.styleFrom(
                backgroundColor: c.brandStrong,
                foregroundColor: c.onBrand,
                elevation: 0,
                padding: btnPad,
                shape: shape,
              ),
            ),
          ),
        );
      }

      return btns;
    }

    final typeDropdown = buildDropdownChip(
      label: 'Type',
      value: _filterType,
      items: _typeOptions.isEmpty ? _types : _typeOptions,
      counts: _typeCounts,
      icon: GIcons.catalogue,
      onChanged: (val) {
        if (val != null) {
          setState(() {
            _filterType = val;
            _displayLimit = 50;
            _processData();
          });
        }
      },
    );

    final batchDropdown = buildDropdownChip(
      label: 'Expiry',
      value: _filterBatch,
      items: _batchKeys,
      icon: GIcons.layers,
      onChanged: (val) {
        if (val != null) {
          setState(() {
            _filterBatch = val;
            _displayLimit = 50;
            _processData();
          });
        }
      },
    );

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 7,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: c.border),
      ),
      child: isCompact
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: buildSearchField()),
                    const SizedBox(width: 8),
                    typeDropdown,
                  ],
                ),
                const SizedBox(height: 6),
                if (showInlineCampBar) ...[
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: buildCampBar(),
                  ),
                  const SizedBox(height: 6),
                ],
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      batchDropdown,
                      const SizedBox(width: 6),
                      _buildMergeFormulaCheckButton(isCompact: true),
                      if (_hiddenInList > 0 && _isHigherAuthority) _buildShowHiddenButton(),
                      const SizedBox(width: 6),
                      _needsLookChip(),
                      if (_isHigherAuthority) ...[
                        const SizedBox(width: 6),
                        _buildMissingBarcodeFilterChip(isCompact: true),
                      ],
                      for (final btn in buildActionButtons()) ...[
                        const SizedBox(width: 6),
                        btn,
                      ],
                    ],
                  ),
                ),
              ],
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final actionBtns = buildActionButtons();
                final missingChip = _isHigherAuthority ? _buildMissingBarcodeFilterChip(isCompact: false) : null;
                final hasMissingChip = missingChip != null && missingChip is! SizedBox;
                // One row only when everything really fits (the row holds the search, three
                // selects, two or three chips and up to four buttons, ~1,650 px); below that two
                // rows, the second wrapping (it overflowed at 1,280 px, user 2026-12-11).
                if (constraints.maxWidth >= 1650 && !showInlineCampBar) {
                  return Row(
                    children: [
                      Expanded(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 160),
                          child: buildSearchField(),
                        ),
                      ),
                      const SizedBox(width: 6),
                      typeDropdown,
                      const SizedBox(width: 6),
                      batchDropdown,
                      const SizedBox(width: 6),
                      _buildMergeFormulaCheckButton(isCompact: false),
                      if (_hiddenInList > 0 && _isHigherAuthority) _buildShowHiddenButton(),
                      const SizedBox(width: 6),
                      _needsLookChip(),
                      if (hasMissingChip) ...[
                        const SizedBox(width: 6),
                        missingChip,
                      ],
                      for (final btn in actionBtns) ...[
                        const SizedBox(width: 6),
                        btn,
                      ],
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 180),
                            child: buildSearchField(),
                          ),
                        ),
                        const SizedBox(width: 6),
                        typeDropdown,
                        const SizedBox(width: 6),
                        batchDropdown,
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildMergeFormulaCheckButton(isCompact: false),
                      if (_hiddenInList > 0 && _isHigherAuthority) _buildShowHiddenButton(),
                        _needsLookChip(),
                        if (hasMissingChip) missingChip,
                        if (showInlineCampBar) buildCampBar(),
                        ...actionBtns,
                      ],
                    ),
                  ],
                );
              },
            ),
    );
  }

  /// "Hidden here (n)" / "Showing hidden (n)": medicines HQ hid for this branch, shown again
  /// on request (higher authority only). Visible word, no hover needed.
  Widget _buildShowHiddenButton() {
    final c = context.comfort;
    final on = _showHiddenMeds;
    return OutlinedButton.icon(
      onPressed: () => setState(() {
        _showHiddenMeds = !_showHiddenMeds;
        _displayLimit = 50;
        _processData();
      }),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        backgroundColor: on ? c.warning.withValues(alpha: 0.10) : null,
        side: BorderSide(color: on ? c.warning : c.border),
      ),
      icon: Icon(on ? GIcons.visibility : GIcons.visibilityOff, size: 15, color: on ? c.warning : c.textSecondary),
      label: Text(
        on ? 'Showing hidden ($_hiddenInList)' : 'Hidden here ($_hiddenInList) · show',
        style: GText.caption(on ? c.warning : c.textPrimary).copyWith(fontWeight: FontWeight.w700),
      ),
    );
  }

  /// How the list is grouped (supervisors, managers, HQ). Dispensing desks get no choice:
  /// one row per medicine (user, 2026-12-10). "Same formula" joins different forms and
  /// strengths, so with names hidden it would show one barcode for several medicines.
  Widget _buildMergeFormulaCheckButton({bool isCompact = false}) {
    if (!_mayPickListView) return const SizedBox.shrink();
    final current = _mergeByFormula ? 'formula' : (_eachExpiryView ? 'expiry' : 'medicine');
    return GmwfSelect<String>(
      label: 'Show',
      icon: GIcons.layers,
      height: 34,
      menuWidth: 300,
      value: current,
      items: const [
        GmwfSelectItem('medicine', 'One row per medicine', subtitle: 'All batches added together'),
        GmwfSelectItem('expiry', 'Each expiry month', subtitle: 'One row per batch month'),
        GmwfSelectItem('formula', 'Same formula together', subtitle: 'All forms and strengths of a formula'),
      ],
      onChanged: (v) {
        setState(() {
          _mergeByFormula = v == 'formula';
          _eachExpiryView = v == 'expiry';
          if (_mergeByFormula) _filterBatch = 'All Batches';
          _displayLimit = 50;
          _page = 0;
          _processData();
        });
      },
    );
  }

  Future<void> _syncInventoryFromCloud() async {
    final effBranch = _effectiveBranchId;
    if (mounted) setState(() => _isRefreshingInventory = true);
    AppToast.showSnackBar(
      context,
      SnackBar(
        content: Text('🔄 Downloading & restoring inventory for ${_getBranchName()} from Firestore...'),
        duration: const Duration(seconds: 2),
      ),
    );
    try {
      if (_isAllBranchesMode) {
        for (final b in _allKnownBranchIds()) {
          await LocalStorageService.downloadInventory(b, forceFull: true);
        }
      } else {
        await LocalStorageService.downloadInventory(effBranch, forceFull: true, campId: _selectedCampFilter);
      }
      if (mounted) {
        _loadDataFromHive();
        AppToast.showSnackBar(
          context,
          SnackBar(
            content: Text('✅ ${_getBranchName()} synced! Showing ${_groupedBatches.length} records.'),
            backgroundColor: context.comfort.success,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isRefreshingInventory = false);
    }
  }

  Widget _buildUpdateStockButton() {
    return ElevatedButton.icon(
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => InventoryUpdatePage(
            branchId: _effectiveBranchId,
            isAdmin: widget.isAdmin,
            isDispenser: widget.isDispenser,
            isDoctor: widget.isDoctor,
          ),
        ),
      ),
      icon: Icon(Icons.add_rounded, color: context.comfort.onBrand, size: 18),
      label: Text(
        'Update Stock',
        style: TextStyle(
          color: context.comfort.onBrand,
          fontWeight: FontWeight.bold,
          fontSize: 13,
        ),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: _teal,
        foregroundColor: context.comfort.onBrand,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        elevation: 1,
      ),
    );
  }

  Widget _searchField() {
    return Container(
      decoration: BoxDecoration(
        color: _white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: _shadow.withValues(alpha: 0.05),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: TextField(
        controller: _searchCtrl,
        cursorColor: _teal,
        style: TextStyle(color: _textDark, fontSize: 14),
        decoration: InputDecoration(
          prefixIcon: Icon(Icons.search_rounded, color: _teal, size: 20),
          hintText: 'Search formula or name (Tap row to edit)...',
          hintStyle: TextStyle(color: _textLight, fontSize: 13),
          filled: true,
          fillColor: Colors.transparent,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: _border, width: 1),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: _teal, width: 1.5),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        ),
        onChanged: (_) => setState(() => _page = 0),
      ),
    );
  }

  Widget _buildMetricsRow(List<Map<String, dynamic>> batches, bool isMobile) {
    final c = context.comfort;
    final totalMedicines = batches.length;
    final lowStockCount = batches.where((b) => (b['quantity'] as int) < 10).length;
    final expiringSoonCount = batches.where((b) => _isExpiringSoon(b['expiryDate'] as String?)).length;
    final totalStockQty = batches.fold<int>(0, (acc, b) => acc + (b['quantity'] as int));

    final numberFormat = NumberFormat('#,###');

    final card1 = _buildMetricItem(
      GIcons.medicine,
      c.brand,
      c.brandSoft,
      '$totalMedicines',
      'Formulas',
      onTap: _resetFilters,
    );
    final card2 = _buildMetricItem(
      GIcons.inventory,
      c.info,
      c.infoBg,
      numberFormat.format(totalStockQty),
      'Total Units',
      onTap: _resetFilters,
    );
    final card3 = _buildMetricItem(
      GIcons.lowStock,
      c.danger,
      c.dangerBg,
      '$lowStockCount',
      'Low Stock',
      onTap: _applyLowStockSort,
    );
    final card4 = _buildMetricItem(
      GIcons.overdue,
      c.warning,
      c.warningBg,
      '$expiringSoonCount',
      'Expiring Soon',
      onTap: _applyExpirySort,
    );

    if (isMobile) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(child: card1),
                const SizedBox(width: 8),
                Expanded(child: card2),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(child: card3),
                const SizedBox(width: 8),
                Expanded(child: card4),
              ],
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      child: Row(
        children: [
          Expanded(child: card1),
          const SizedBox(width: 8),
          Expanded(child: card2),
          const SizedBox(width: 8),
          Expanded(child: card3),
          const SizedBox(width: 8),
          Expanded(child: card4),
        ],
      ),
    );
  }

  Widget _buildMetricItem(
    IconData icon,
    Color accentColor,
    Color bgTint,
    String value,
    String label, {
    VoidCallback? onTap,
  }) {
    final c = context.comfort;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: bgTint,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, color: accentColor, size: 17),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.textPrimary,
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        height: 1.05,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterDropdown(
      String value, List<String> items, ValueChanged<String?> onChange,
      {String Function(String)? display, IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      decoration: BoxDecoration(
        color: _white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border, width: 1),
        boxShadow: [
          BoxShadow(
            color: _shadow.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, color: _teal, size: 16),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: DropdownButton<String>(
              value: value,
              isExpanded: true,
              underline: const SizedBox(),
              dropdownColor: _white,
              style: TextStyle(color: _textDark, fontSize: 13.5, fontWeight: FontWeight.w500),
              icon: Icon(Icons.keyboard_arrow_down_rounded, color: _textMid, size: 20),
              items: items
                  .map((t) => DropdownMenuItem<String>(
                      value: t,
                      child: Text(display != null ? display(t) : t,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: _textDark, fontSize: 13.5))))
                  .toList(),
              onChanged: onChange,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestRestock(Map<String, dynamic> b) async {
    final name = (b['name'] ?? 'Medicine').toString();
    final qty = _asInt(b['quantity']);
    final noteCtrl = TextEditingController();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => _InvDialogShell(
        icon: Icons.notification_important_rounded,
        tone: ctx.comfort.warning,
        title: 'Request Restock',
        maxWidth: 480,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Alert the dispensary that this medicine needs to be restocked:'),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ctx.comfort.surfaceSunken,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ctx.comfort.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      name,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: (qty < 10 ? ctx.comfort.danger : ctx.comfort.warning).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'Qty: $qty',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: qty < 10 ? ctx.comfort.danger : ctx.comfort.warning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(
                labelText: 'Optional Note / Target Qty',
                hintText: 'e.g. Need 50 more tablets',
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.send_rounded, size: 16),
            label: const Text('Send Alert to Dispensary'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    String doctorName = 'Doctor';
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data') ?? Hive.box('app_settings').get('currentUser');
        if (uData is Map) {
          doctorName = (uData['name'] ?? uData['username'] ?? 'Doctor').toString();
        }
      }
    } catch (_) {}

    final reqId = 'restock_${DateTime.now().millisecondsSinceEpoch}_${name.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')}';
    final reqData = {
      'id': reqId,
      'medicineName': name,
      'currentQty': qty,
      'requestedBy': doctorName,
      'notes': noteCtrl.text.trim(),
      'status': 'pending',
      'createdAt': DateTime.now().toIso8601String(),
      'timestamp': DateTime.now().toIso8601String(),
      'branchId': _scopedBranchId,
    };

    // 1. Save locally in Hive so it is immediately persisted and available offline
    await LocalStorageService.saveRestockRequest(_scopedBranchId, reqData);

    final payload = RealtimeEvents.payload(
      type: RealtimeEvents.restockRequest,
      branchId: _scopedBranchId,
      data: reqData,
    );

    // 2. Realtime broadcast
    RealtimeManager().sendMessage(payload);

    // 3. Persistent cloud & offline sync storage. Always through the upload queue: the
    // un-awaited direct write never reached its catch on Windows (an unanswered write
    // neither completes nor fails), so the request only sat in the SDK's hidden queue.
    unawaited(LocalStorageService.enqueueSync({
      'type': 'save_restock_request',
      'branchId': _scopedBranchId,
      'id': reqId,
      'data': reqData,
    }));

    if (mounted) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle_rounded, color: context.comfort.onBrand, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text('Restock alert sent & persisted for $name!')),
            ],
          ),
          backgroundColor: context.comfort.brand,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  /// "Gujrat" / "Karachi — Haji Camp" for the pool(s) a grouped row comes from.
  String _poolsLabel(Map<String, dynamic> b) {
    final keys = <String>{
      for (final p in (b['_docPools'] as List? ?? const [])) p.toString(),
    }..removeWhere((k) => k.isEmpty);
    if (keys.isEmpty) return '—';
    final labels = <String>[];
    for (final k in keys) {
      final pool = StockPool.fromKey(k);
      if (pool == null) {
        labels.add(k);
        continue;
      }
      final branchName = LocalStorageService.getBranchName(pool.branch);
      labels.add(pool.camp == null
          ? branchName
          : '$branchName — ${CampSessionService.getCampLabel(pool.camp!, pool.branch)}');
    }
    return labels.join(', ');
  }

  // ── Stock Table (wide screens) ─────────────────────────────────────────────
  Widget _stockTable(
      List<Map<String, dynamic>> data, double screenWidth, int totalCount, [double? availableHeight]) {
    final c = context.comfort;
    data = _withNebulizationTree(data);
    // In "All Branches" every row needs its branch/camp shown, and removing is blocked
    // (a delete there could land in a pool the user cannot tell apart).
    final showBranchCol = _isAllBranchesMode;
    final hasDeleteAction = _canDeleteInventoryItem && !_isSelectMode && !showBranchCol;
    final hasDoctorAction = !hasDeleteAction && _isDoctorUser && !_isSelectMode;
    final hasActionCol = hasDeleteAction || hasDoctorAction;

    final double cardInnerWidth = screenWidth - 26;
    final double minTableWidth = (hasDoctorAction ? 820 : 760) + (showBranchCol ? 150 : 0);
    final double w = cardInnerWidth < minTableWidth ? minTableWidth : cardInnerWidth;

    const double numW = 46;
    const double barcodeW = 116;
    const double typeW = 118;
    const double doseW = 88;
    const double qtyW = 86;
    const double expW = 112;
    final double branchW = showBranchCol ? 150 : 0;
    final double actionW = hasDeleteAction ? 54 : (hasDoctorAction ? 116 : 0);
    final double nameW =
        (w - numW - barcodeW - typeW - doseW - qtyW - expW - branchW - actionW).clamp(180, double.infinity);

    final cols = [
      const _Col('#', numW, null),
      _Col('Medicine / Formula', nameW, 'name'),
      const _Col('Barcode', barcodeW, null),
      const _Col('Type', typeW, null),
      const _Col('Dose', doseW, 'dose'),
      const _Col('Qty', qtyW, 'quantity', alignEnd: true),
      const _Col('Expiry', expW, 'expiry'),
      if (showBranchCol) _Col('Branch / Camp', branchW, null),
      if (hasActionCol) _Col('', actionW, null, alignEnd: true),
    ];

    Widget buildTableRow(int i) {
      if (i == data.length) {
        return Container(
          width: w,
          padding: const EdgeInsets.symmetric(vertical: 11),
          alignment: Alignment.center,
          color: c.surface,
          child: Text(
            data.length >= totalCount
                ? 'Showing all $totalCount medicines'
                : 'Loading more...',
            style: TextStyle(color: c.textMuted, fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
        );
      }
      final b = data[i];
      if (b['_nebHeader'] == true) return _nebulizationRow(w, b['_nebCount'] as int, no: b['_no']);
      final isNebChild = b['_nebChild'] == true;
      final batchKey = (b['batchKey'] ?? b['id'] ?? b['name'] ?? '$i').toString();
      final isSelected = _selectedBatchKeys.contains(batchKey);
      final qty = b['quantity'] as int;
      final type = (b['type'] ?? '').toString().trim();
      final rawName = (b['name'] ?? '').toString().trim();
      final rawFormula = (b['formula'] ?? '').toString().trim();
      final nameHidden = MedicineNameGate.isHidden(b, hide: _hideFor(b));
      final shownName = nameHidden ? _shownName(b) : rawName;
      final showFormulaSubtitle =
          !nameHidden && rawFormula.isNotEmpty && rawFormula.toLowerCase() != rawName.toLowerCase();
      final barcode = (b['barcode'] ?? b['rollNo'] ?? '').toString().trim();
      final itemCode = (b['code'] ?? b['itemCode'] ?? '').toString().trim();
      final packBarcode = (b['packBarcode'] ?? '').toString().trim();
      final doseText = (b['dose'] ?? '').toString().trim();
      final lowStock = qty < 10;
      final expSoon = _isExpiringSoon(b['expiryDate'] as String?);
      final expText = _formatDate(b['expiryDate'] as String?);
      final isWarning = lowStock || expSoon;
      final statusDotColor = lowStock ? c.danger : (expSoon ? c.warning : c.brand);

      final baseBg = isSelected
          ? c.dangerBg
          : (isWarning
              ? c.dangerBg.withValues(alpha: 0.32)
              : (i.isEven ? c.surface : c.surfaceSunken.withValues(alpha: 0.35)));
      final hoverBg = isSelected
          ? c.dangerBg
          : (isWarning
              ? c.dangerBg.withValues(alpha: 0.50)
              : c.surfaceSunken.withValues(alpha: 0.72));

      void Function()? handleTap;
      if (_isSelectMode) {
        handleTap = () => _toggleSelectItem(batchKey);
      } else if (_isDoctorUser) {
        handleTap = () => _requestRestock(b);
      } else if (b['_perMedicine'] == true) {
        // One row per medicine: several batches added together. It opens the batches;
        // editing it would write one expiry onto every batch.
        handleTap = () => _showBatchesDialog(_sameMedicineRows(b));
      } else if (_mergeByFormula && ((b['_mergedCount'] as int?) ?? 1) > 1) {
        // A merged row is several batches (often different strengths and expiries): it
        // opens the list of them. Editing it would write one name, strength and expiry onto
        // every batch.
        handleTap = () => _showBatchesDialog([b]);
      } else if (_isDirectEditAllowed) {
        handleTap = () => _showEditSheet(b);
      } else {
        handleTap = () {
          if (widget.isDispenser && mounted) {
            AppToast.showSnackBar(
              context,
              SnackBar(
                content: Text(
                  '💡 Dispensers must use "Update Stock" to submit medicine changes for Supervisor approval.',
                  style: TextStyle(color: c.onBrand, fontWeight: FontWeight.bold),
                ),
                backgroundColor: c.brand,
                duration: const Duration(seconds: 3),
              ),
            );
          }
        };
      }

      return _InventoryHoverRow(
        baseColor: baseBg,
        hoverColor: hoverBg,
        borderColor: isSelected
            ? c.danger
            : (isWarning ? c.danger.withValues(alpha: 0.22) : c.border.withValues(alpha: 0.75)),
        borderWidth: isSelected ? 1.5 : 1.0,
        onTap: handleTap,
        builder: (rowHovered) => Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _dCell(
              cols[0].w,
              _isSelectMode
                  ? Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: Checkbox(
                          value: isSelected,
                          activeColor: c.danger,
                          onChanged: (_) => _toggleSelectItem(batchKey),
                        ),
                      ),
                    )
                  : Center(
                      child: Text(
                        '${b['_no'] ?? i + 1}',
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
            ),
            _dCell(
              cols[1].w,
              Row(
                children: [
                  // A product inside the Nebulization item: indented, with a branch mark.
                  if (isNebChild)
                    Padding(
                      padding: const EdgeInsets.only(left: 14, right: 6),
                      child: Icon(Icons.subdirectory_arrow_right_rounded, size: 14, color: c.textMuted),
                    ),
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsetsDirectional.only(end: 9),
                    decoration: BoxDecoration(
                      color: rawName.isEmpty ? c.warning : statusDotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: rawName.isEmpty
                        ? Row(
                            children: [
                              Text(
                                '(Unnamed Medicine)',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontStyle: FontStyle.italic,
                                  fontWeight: FontWeight.w600,
                                  color: c.textMuted,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: c.warningBg,
                                  borderRadius: BorderRadius.circular(5),
                                ),
                                child: Text(
                                  'Blank Record',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: c.warning),
                                ),
                              ),
                            ],
                          )
                        : RichText(
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            text: TextSpan(
                              style: TextStyle(fontSize: 13, color: c.textPrimary),
                              children: [
                                TextSpan(
                                  text: shownName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: isWarning ? c.danger : c.textPrimary,
                                  ),
                                ),
                                if (showFormulaSubtitle) ...[
                                  const TextSpan(text: '  '),
                                  TextSpan(
                                    text: rawFormula,
                                    style: TextStyle(
                                      color: isWarning ? c.danger.withValues(alpha: 0.78) : c.textMuted,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                  ),
                  if (!_isSelectMode) ..._rowTags(b),
                ],
              ),
            ),
            _dCell(cols[2].w, _barcodeCell(barcode, itemCode: itemCode, packBarcode: packBarcode, type: type)),
            _dCell(cols[3].w, _typePill(type)),
            _dCell(
              cols[4].w,
              Text(
                doseText.isEmpty ? '—' : doseText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: doseText.isEmpty ? c.textMuted : c.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            _dCell(
              cols[5].w,
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: EdgeInsets.symmetric(horizontal: lowStock ? 8 : 4, vertical: lowStock ? 2.5 : 1),
                      decoration: lowStock
                          ? BoxDecoration(
                              color: c.dangerBg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: c.danger.withValues(alpha: 0.3)),
                            )
                          : null,
                      child: Text(
                        NumberFormat('#,###').format(qty),
                        style: TextStyle(
                          color: lowStock ? c.danger : c.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    if (_mergeByFormula && (b['_mergedCount'] as int? ?? 1) > 1) ...[
                      const SizedBox(width: 4),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: c.brandSoft,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: c.brand.withValues(alpha: 0.35), width: 0.8),
                        ),
                        child: Text(
                          'Merged',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: c.brandStrong,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            _dCell(
              cols[6].w,
              Text(
                b['hasMultipleExpiries'] == true ? '$expText (Earliest)' : expText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: expText == '—' ? c.textMuted : (expSoon ? c.danger : c.textSecondary),
                  fontWeight: expSoon ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 12.5,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (showBranchCol)
              _dCell(
                branchW,
                Text(
                  _poolsLabel(b),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.textSecondary, fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            if (hasDeleteAction)
              _dCell(
                actionW,
                Center(
                  child: _InventoryRowDeleteButton(
                    rowHovered: rowHovered,
                    onTap: () => _showDeleteInventoryDialog(b),
                  ),
                ),
              )
            else if (hasDoctorAction)
              _dCell(
                actionW,
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: Tooltip(
                    message: 'Request restock from Dispensary',
                    child: InkWell(
                      onTap: () => _requestRestock(b),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                          color: c.warningBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: c.warning.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(GIcons.notifications, size: 13, color: c.warning),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'Restock',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c.warning,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final tableContent = Column(
            children: [
              Container(
                height: 36,
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  border: Border(bottom: BorderSide(color: c.borderStrong)),
                ),
                child: Row(
                    children: cols.asMap().entries.map((entry) {
                      final idx = entry.key;
                      final col = entry.value;
                      if (idx == 0 && _isSelectMode) {
                        return Container(
                          width: col.w,
                          height: 36,
                          alignment: Alignment.center,
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: Checkbox(
                              value: _allFilteredSelected,
                              tristate: _selectedBatchKeys.isNotEmpty && !_allFilteredSelected,
                              activeColor: c.brand,
                              checkColor: c.onBrand,
                              side: BorderSide(color: c.textSecondary, width: 1.5),
                              onChanged: (_) => _toggleSelectAll(),
                            ),
                          ),
                        );
                      }
                      return _hCell(col.w, col.label, col.sort, alignEnd: col.alignEnd, centered: idx == 0);
                    }).toList()),
              ),
              Expanded(
                child: ListView.builder(
                  controller: _scrollController,
                  padding: EdgeInsets.zero,
                  itemCount: data.length + 1,
                  itemBuilder: (ctx, i) => buildTableRow(i),
                ),
              ),
            ],
          );

          if (w > constraints.maxWidth) {
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: SizedBox(
                width: w,
                height: constraints.maxHeight,
                child: tableContent,
              ),
            );
          }

          return tableContent;
        },
      ),
    );
  }

  // ── Stock Cards (narrow screens) ──────────────────────────────────────────
  Widget _stockCards(List<Map<String, dynamic>> data, int totalCount) =>
      ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.all(12),
        itemCount: data.length + 1,
        itemBuilder: (ctx, i) {
          final c = ctx.comfort;
          if (i == data.length) {
            return Container(
              padding: const EdgeInsets.symmetric(vertical: 12),
              alignment: Alignment.center,
              child: Text(
                data.length >= totalCount
                    ? 'Showing all $totalCount medicines'
                    : 'Loading more...',
                style: TextStyle(color: c.textMuted, fontSize: 12, fontWeight: FontWeight.w500),
              ),
            );
          }
          final b = data[i];
          final batchKey = (b['batchKey'] ?? b['id'] ?? b['name'] ?? '$i').toString();
          final isSelected = _selectedBatchKeys.contains(batchKey);
          final qty = _asInt(b['quantity']);
          final type = b['type']?.toString() ?? '';
          final price = _parsePrice(b['price']);
          final barcode = (b['barcode'] ?? b['rollNo'] ?? '').toString().trim();
          final packBarcode = (b['packBarcode'] ?? '').toString().trim();
          final lowStock = qty < 10;
          final expSoon = _isExpiringSoon(b['expiryDate']?.toString());
          final expText = _formatDate(b['expiryDate']?.toString());

          final isWarning = lowStock || expSoon;

          final card = Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: isSelected
                  ? c.dangerBg
                  : (isWarning ? c.dangerBg.withValues(alpha: 0.35) : c.surface),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected
                    ? c.danger
                    : (isWarning ? c.danger.withValues(alpha: 0.45) : c.border),
                width: isSelected ? 1.6 : 1.0,
              ),
            ),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (_isSelectMode)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: SizedBox(
                          width: 22,
                          height: 22,
                          child: Checkbox(
                            value: isSelected,
                            activeColor: c.danger,
                            onChanged: (_) => _toggleSelectItem(batchKey),
                          ),
                        ),
                      ),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                          color: isWarning ? c.dangerBg : c.brandSoft,
                          borderRadius: BorderRadius.circular(8)),
                      child: _typeIconWidget(type,
                          size: 13,
                          color: isWarning ? c.danger : c.brand),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${i + 1}. ${_shownName(b)}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: isWarning ? c.danger : c.textPrimary,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5),
                        ),
                        // Same tags as the desktop table ("Entered 2×", "No expiry",
                        // "Empty batch", "n batches"); tap opens the same window.
                        if (_rowTags(b).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Wrap(runSpacing: 4, children: _rowTags(b)),
                          ),
                      ],
                    )),
                    if (_canDeleteInventoryItem && !_isSelectMode)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 6),
                        child: _InventoryRowDeleteButton(
                          rowHovered: true,
                          onTap: () => _showDeleteInventoryDialog(b),
                        ),
                      )
                    else if (_isDoctorUser && !_isSelectMode)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(start: 8),
                        child: Tooltip(
                          message: 'Request restock from Dispensary',
                          child: InkWell(
                            onTap: () => _requestRestock(b),
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: c.warningBg,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: c.warning.withValues(alpha: 0.4)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.notification_important_rounded, size: 13, color: c.warning),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Restock',
                                    style: TextStyle(
                                      color: c.warning,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (!_isSelectMode)
                      _qtyBadge(qty, lowStock),
                    if (_canDeleteInventoryItem && !_isSelectMode) ...[
                      const SizedBox(width: 8),
                      _qtyBadge(qty, lowStock),
                    ] else if (_isDoctorUser && !_isSelectMode) ...[
                      const SizedBox(width: 8),
                      _qtyBadge(qty, lowStock),
                    ] else if (_isSelectMode) ...[
                      const SizedBox(width: 8),
                      _qtyBadge(qty, lowStock),
                    ],
                  ]),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, runSpacing: 4, children: [
                    _typePill(type),
                    if ((b['dose'] ?? '').toString().isNotEmpty)
                      _infoBadge(b['dose'].toString(), c.textSecondary),
                    if (barcode.isNotEmpty)
                      _infoBadge(MasterProformaService.displayBarcodeFor(barcode, type: type), c.brandStrong, icon: Icons.qr_code_rounded),
                    if (packBarcode.isNotEmpty)
                      _infoBadge(packBarcode, c.brand, icon: Icons.qr_code_scanner_rounded),
                    _priceBadge(price),
                    _expBadge(b['hasMultipleExpiries'] == true ? '$expText (Earliest)' : expText, expSoon),
                    if (_mergeByFormula && (b['_mergedCount'] as int? ?? 1) > 1)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: c.brandSoft,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: c.brand.withValues(alpha: 0.35), width: 0.8),
                        ),
                        child: Text(
                          'Merged (${b['_mergedCount']} batches)',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: c.brandStrong,
                          ),
                        ),
                      ),
                    if (lowStock || expSoon)
                      _statusLabel(lowStock: lowStock, expSoon: expSoon),
                  ]),
                ]),
          );

          void Function()? handleCardTap;
          if (_isSelectMode) {
            handleCardTap = () => _toggleSelectItem(batchKey);
          } else if (_isDoctorUser) {
            handleCardTap = () { _requestRestock(b); };
          } else if (b['_perMedicine'] == true) {
            handleCardTap = () => _showBatchesDialog(_sameMedicineRows(b));
          } else if (_isDirectEditAllowed) {
            handleCardTap = () { _showEditSheet(b); };
          } else {
            handleCardTap = () {
              if (widget.isDispenser && mounted) {
                AppToast.showSnackBar(context,
                  SnackBar(
                    content: Text(
                      '💡 Dispensers must use "Update Stock" to submit medicine changes for Supervisor approval.',
                      style: TextStyle(color: c.onBrand, fontWeight: FontWeight.bold),
                    ),
                    backgroundColor: c.brand,
                    duration: const Duration(seconds: 3),
                  ),
                );
              }
            };
          }

          return GestureDetector(
            onTap: handleCardTap,
            child: card,
          );
        },
      );

  // Small pill showing the 3-digit Proforma barcode (and optional packBarcode)
  Widget _barcodeCell(String barcode, {String itemCode = '', String packBarcode = '', String? type}) {
    final c = context.comfort;
    if (barcode.isEmpty && packBarcode.isEmpty) {
      if (_isHigherAuthority) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
          decoration: BoxDecoration(
            color: c.warningBg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: c.warning.withValues(alpha: 0.32)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(GIcons.warning, size: 11, color: c.warning),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  'Missing',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.warning, fontSize: 10.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        );
      }
      return Text('—', style: TextStyle(color: c.textMuted, fontSize: 12.5));
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (barcode.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.brand.withValues(alpha: 0.28)),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(GIcons.qr, size: 12, color: c.brandStrong),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  MasterProformaService.displayBarcodeFor(barcode, type: type), // SYP-401
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.brandStrong,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ]),
          ),
        if (packBarcode.isNotEmpty) ...[
          const SizedBox(height: 1),
          Text(
            'Pack: $packBarcode',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.textSecondary, fontSize: 9.5, fontWeight: FontWeight.w500),
          ),
        ],
      ],
    );
  }

  void _showEditSheet(Map<String, dynamic> batchData) {
    if (!_isDirectEditAllowed) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: const Text('🔒 Direct editing is restricted for Dispensers. Use "Update Stock" for Supervisor approval.'),
            backgroundColor: context.comfort.warning,
          ),
        );
      }
      return;
    }
    final refs = _batchRefs(batchData);
    if (refs.isEmpty) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _EditMedicineSheet(
        branchId: _effectiveBranchId,
        docIds: [for (final r in refs) r.$2],
        docPools: [for (final r in refs) r.$1],
        initial: batchData,
        medicineTypes: _types.where((t) => t != 'All').toList(),
        formatDate: _formatDate,
        isAdmin: widget.isAdmin,
        isDoctor: widget.isDoctor,
        isDispenser: widget.isDispenser,
      ),
    );
  }



  // Cloud copies of the request lists, fetched once per status and branch (Refresh fetches
  // again). The lists never wait for them: this PC's own copies show at once.
  final Map<String, Future<List<MapEntry<String, Map>>>> _cloudRequestFetches = {};

  Future<List<MapEntry<String, Map>>> _fetchCloudRequests(String status) {
    final key = '$_effectiveBranchId|$status';
    return _cloudRequestFetches[key] ??= () async {
      try {
        final snap = await FirebaseFirestore.instance
            .collection('branches')
            .doc(_effectiveBranchId)
            .collection('edit_requests')
            .where('status', isEqualTo: status)
            .get(const GetOptions(source: Source.serverAndCache))
            .timeout(const Duration(seconds: 8));
        return [for (final d in snap.docs) MapEntry(d.id, d.data())];
      } catch (e, st) {
        logQuiet(e, st, 'inventory#cloud-requests');
        _cloudRequestFetches.remove(key); // try again next time the tab opens
        return const <MapEntry<String, Map>>[];
      }
    }();
  }

  /// This PC's copies (made here or arrived over the LAN) of the stock requests.
  static List<Map> _localStockRequests() => [
        for (final boxName in ['local_edit_requests', LocalStorageService.restockRequestsBox])
          if (Hive.isBoxOpen(boxName)) ...Hive.box(boxName).values.whereType<Map>(),
      ];

  /// One list for a tab: this PC's requests at once, the cloud's added when it answers,
  /// rebuilt when a request arrives or is decided here.
  Widget _stockRequestList(
    String status,
    Widget Function(List<MapEntry<String, Map<String, dynamic>>> docs, bool cloudDone) builder,
  ) {
    final box = Hive.isBoxOpen('local_edit_requests') ? Hive.box('local_edit_requests') : null;
    Widget inner() => FutureBuilder<List<MapEntry<String, Map>>>(
          future: _fetchCloudRequests(status),
          builder: (context, snap) => builder(
            StockRequestList.merge(
              local: _localStockRequests(),
              cloud: snap.data ?? const [],
              status: status,
              branch: _effectiveBranchId,
              include: _isStockRequest,
            ),
            snap.connectionState == ConnectionState.done,
          ),
        );
    if (box == null) return inner();
    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(box),
      builder: (_, _, _) => inner(),
    );
  }

  // ── Pending Tab ───────────────────────────────────────────────────────────
  Widget _pendingTab() => _stockRequestList('pending', (docs, cloudDone) {
          if (docs.isEmpty && !cloudDone) {
            return const GmwfLoading(message: 'Loading pending stock requests…');
          }

          if (docs.isEmpty) {
            return _emptyState(
              Icons.pending_actions_rounded,
              'No pending stock requests',
              illustration: GEmptyIllustrationKind.requests,
              subtitle: 'All caught up. New stock, edit, merge and remove requests will appear here for review.',
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(14),
            itemCount: docs.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (ctx, i) => _requestCard(docs[i].key, docs[i].value, 'pending'),
          );
        });

  // ── Log Tab (activity log of this branch, same on every PC) ───────────────
  String _logFilter = 'all';
  String _logQuery = '';

  static const _logFilters = <(String, String)>[
    ('all', 'All'),
    ('added', 'Added'),
    ('removed', 'Removed'),
    ('edited', 'Edits'),
    ('counted', 'Counts'),
    ('dispensed', 'Dispensed'),
    ('requests', 'Requests'),
  ];

  /// Which filter group an action belongs to.
  static String _logGroup(String action) => StockLogDisplay.group(action);

  // Proforma barcode → medicine name, for log entries that stored only the barcode.
  // Rebuilt when the catalogue size changes.
  Map<String, String>? _logCatalogueNames;
  int _logCatalogueSize = -1;
  String? _logCatalogueName(String barcode) {
    final norm = MasterProformaService.normalizeProformaBarcode(barcode);
    if (norm == null) return null;
    final open = Hive.isBoxOpen(MasterProformaService.boxName);
    final size = open ? Hive.box(MasterProformaService.boxName).length : -2;
    if (_logCatalogueNames == null || size != _logCatalogueSize) {
      final map = <String, String>{};
      for (final it in MasterProformaService.getAllProformaItems()) {
        final b = MasterProformaService.normalizeProformaBarcode((it['barcode'] ?? it['rollNo'] ?? '').toString());
        final n = (it['name'] ?? it['formula'] ?? '').toString().trim();
        if (b != null && n.isNotEmpty) map.putIfAbsent(b, () => n);
      }
      _logCatalogueNames = map;
      _logCatalogueSize = size;
    }
    return _logCatalogueNames![norm];
  }

  StockLogView _logView(Map<String, dynamic> e) => StockLogDisplay.of(e, catalogueName: _logCatalogueName);

  /// A request time as a Timestamp, whatever form it was stored in
  /// (Timestamp from the cloud; ISO text / millis / DateTime from Hive or LAN).
  static Timestamp? _reqTs(Object? raw) {
    if (raw is Timestamp) return raw;
    if (raw is DateTime) return Timestamp.fromDate(raw);
    if (raw is int) return Timestamp.fromMillisecondsSinceEpoch(raw);
    if (raw is Map && raw['_seconds'] is num) {
      return Timestamp((raw['_seconds'] as num).toInt(), ((raw['_nanoseconds'] ?? 0) as num).toInt());
    }
    final d = DateTime.tryParse(raw?.toString() ?? '');
    return d == null ? null : Timestamp.fromDate(d);
  }

  static DateTime? _logTime(Map<String, dynamic> e) {
    final raw = e['createdAt'] ?? e['timestamp'] ?? e['savedAt'];
    if (raw is DateTime) return raw;
    if (raw is Timestamp) return raw.toDate();
    return DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
  }

  static double? _logNum(Object? v) =>
      v is num ? v.toDouble() : double.tryParse(v?.toString() ?? '');

  Widget _logTab() => StreamBuilder<List<Map<String, dynamic>>>(
        stream: _logState.stream,
        builder: (context, snap) {
          final c = context.comfort;
          if (!snap.hasData) {
            return const GmwfLoading(message: 'Loading stock activity…');
          }
          final all = snap.data!;
          final q = _logQuery.trim().toLowerCase();
          final list = all.where((e) {
            if (_logFilter != 'all' && _logGroup((e['action'] ?? '').toString()) != _logFilter) return false;
            if (q.isEmpty) return true;
            final v = _logView(e);
            return '${_logShownName(e, v.title, v.type)} ${v.person} ${v.detail ?? ''} ${e['reason'] ?? ''} ${e['serial'] ?? ''}'
                .toLowerCase()
                .contains(q);
          }).toList()
            ..sort((a, b) => (_logTime(b) ?? DateTime(2000)).compareTo(_logTime(a) ?? DateTime(2000)));

          final toolbar = Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: SizedBox(
                    height: 40,
                    child: TextField(
                      onChanged: (v) => setState(() => _logQuery = v),
                      decoration: InputDecoration(
                        hintText: 'Search medicine, person, reason or token',
                        prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
                        isDense: true,
                        filled: true,
                        fillColor: c.surface,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.border)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text('${list.length} of ${all.length}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textMuted)),
              ]),
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (key, label) in _logFilters)
                  ChoiceChip(
                    label: Text(label, style: const TextStyle(fontSize: 12)),
                    selected: _logFilter == key,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _logFilter = key),
                  ),
              ]),
            ]),
          );

          if (list.isEmpty) {
            return Column(children: [
              toolbar,
              Expanded(
                child: _emptyState(
                  Icons.history_edu_rounded,
                  all.isEmpty
                      ? 'No activity yet.\nStock updates will appear here.'
                      : 'Nothing matches this filter.',
                  illustration: all.isEmpty ? GEmptyIllustrationKind.activity : GEmptyIllustrationKind.search,
                ),
              ),
            ]);
          }

          // Day headers between entries.
          final rows = <Widget>[];
          String? lastDay;
          for (final e in list) {
            final t = _logTime(e);
            final day = t == null ? 'Unknown date' : DateFormat('EEEE, dd-MM-yyyy').format(t);
            if (day != lastDay) {
              rows.add(Padding(
                padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
                child: Text(day, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c.textSecondary)),
              ));
              lastDay = day;
            }
            rows.add(_logCard(e));
          }
          return Column(children: [
            toolbar,
            Expanded(
              child: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 14), children: rows),
            ),
          ]);
        },
      );

  Widget _logCard(Map<String, dynamic> data) {
    final c = context.comfort;
    final action = (data['action'] ?? '').toString();
    final view = _logView(data);
    final group = view.group;
    final medicineName = _logShownName(data, view.title, view.type);
    final medicineType = view.type;
    final dose = view.dose;
    final performedBy = view.person;
    final reason = (data['reason'] ?? '').toString().trim();
    final t = _logTime(data);
    final label = view.label;

    final (Color fg, Color bg, IconData icon) = switch (group) {
      'added' => (c.success, c.successBg, GIcons.add),
      'removed' => (c.danger, c.dangerBg, GIcons.delete),
      'counted' => (c.warning, c.warningBg, GIcons.inventory),
      'dispensed' => (c.brand, c.brandSoft, GIcons.medicine),
      'requests' => (
          action.contains('reject') ? c.danger : (action.contains('approv') ? c.success : c.info),
          action.contains('reject') ? c.dangerBg : (action.contains('approv') ? c.successBg : c.infoBg),
          GIcons.send,
        ),
      _ => (c.info, c.infoBg, GIcons.edit),
    };

    // Quantity line: "+50", "−12", or "120 → 100".
    String? qtyText;
    final before = _logNum(data['quantityBefore']);
    final after = _logNum(data['quantityAfter']);
    final added = _logNum(data['quantityAdded']);
    final removedQ = _logNum(data['quantityRemoved']);
    String f(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);
    if (before != null && after != null && before != after) {
      qtyText = '${f(before)} → ${f(after)}';
    } else if (added != null && added > 0) {
      qtyText = '+${f(added)}';
    } else if (removedQ != null && removedQ > 0) {
      qtyText = '−${f(removedQ)}';
    }
    final expBefore = (data['expiryBefore'] ?? '').toString().trim();
    final exp = (data['expiryDate'] ?? '').toString().trim();
    final expText = expBefore.isNotEmpty && exp.isNotEmpty && expBefore != exp
        ? 'Exp ${_formatDate(expBefore)} → ${_formatDate(exp)}'
        : (exp.isNotEmpty && group == 'added' ? 'Exp ${_formatDate(exp)}' : null);
    final serial = (data['serial'] ?? '').toString();

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: fg, size: 18),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
                child: Text(label, style: TextStyle(color: fg, fontSize: 10, fontWeight: FontWeight.w800)),
              ),
              const Spacer(),
              if (t != null)
                Text(DateFormat('hh:mm a').format(t), style: TextStyle(color: c.textMuted, fontSize: 11.5)),
            ]),
            const SizedBox(height: 6),
            Text(medicineName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w700, fontSize: 14)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 5, children: [
              if (qtyText != null) _miniChip(qtyText, fg),
              if (medicineType.isNotEmpty) _miniChip(medicineType, c.brandStrong),
              if (dose.isNotEmpty) _miniChip(dose, c.textSecondary),
              if (expText != null) _miniChip(expText, c.textSecondary),
              if (serial.isNotEmpty) _miniChip('Token $serial', c.textSecondary),
            ]),
            if (view.detail != null && view.detail!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(view.detail!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.textSecondary)),
            ],
            if (reason.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('Reason: $reason', style: TextStyle(fontSize: 12, color: c.textSecondary)),
            ],
            const SizedBox(height: 6),
            Row(children: [
              Icon(GIcons.profile, size: 13, color: c.textMuted),
              const SizedBox(width: 5),
              Flexible(
                child: Text(performedBy,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }


  // ── History Tab ───────────────────────────────────────────────────────────
  Widget _historyTab() {
    final c = context.comfort;
    return DefaultTabController(
      length: 3,
      child: Column(children: [
        Container(
          margin: const EdgeInsets.fromLTRB(14, 10, 14, 2),
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: TabBar(
            indicator: BoxDecoration(
              color: c.brand,
              borderRadius: BorderRadius.circular(8),
            ),
            indicatorSize: TabBarIndicatorSize.tab,
            labelColor: c.onBrand,
            unselectedLabelColor: c.textSecondary,
            labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            dividerColor: Colors.transparent,
            isScrollable: false,
            tabs: const [
              Tab(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.check_circle_rounded, size: 16),
                    SizedBox(width: 6),
                    Text('Approved'),
                  ],
                ),
              ),
              Tab(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.cancel_rounded, size: 16),
                    SizedBox(width: 6),
                    Text('Rejected'),
                  ],
                ),
              ),
              Tab(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.delete_outline_rounded, size: 16),
                    SizedBox(width: 6),
                    Text('Deleted'),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
            child: TabBarView(children: [
          _historyList('approved'),
          _historyList('rejected'),
          _historyList('approved', deletesOnly: true),
        ])),
      ]),
    );
  }

  /// [deletesOnly]: History › Deleted = approved delete requests (who asked, who approved,
  /// why, what happened to the units), 2026-12-12.
  Widget _historyList(String status, {bool deletesOnly = false}) => _stockRequestList(status, (allDocs, cloudDone) {
          final docs = deletesOnly
              ? allDocs.where((d) => (d.value['requestType'] ?? '').toString() == 'delete_medicine').toList()
              : allDocs;
          if (docs.isEmpty && !cloudDone) {
            return const GmwfLoading(message: 'Loading stock requests…');
          }
          if (deletesOnly && docs.isEmpty) {
            return _emptyState(Icons.delete_outline_rounded, 'No approved deletes',
                illustration: GEmptyIllustrationKind.requests,
                subtitle: 'Approved delete requests are kept here with who asked, who approved and why. '
                    'The Deleted tab lists the deleted batches themselves.');
          }

          if (docs.isEmpty) {
            return _emptyState(
              status == 'approved'
                  ? Icons.check_circle_outline
                  : Icons.cancel_outlined,
              'No $status stock requests',
              illustration: GEmptyIllustrationKind.requests,
              subtitle: status == 'approved'
                  ? 'Approved stock requests will be kept here.'
                  : 'Rejected stock requests will be listed here.',
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(14),
            itemCount: docs.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (ctx, i) => _requestCard(docs[i].key, docs[i].value, status),
          );
        });

  String _resolveCampLabel(Map<String, dynamic> data) {
    String? rawCamp = data['campName']?.toString() ??
        data['campLabel']?.toString() ??
        data['campId']?.toString() ??
        data['dispensaryId']?.toString() ??
        data['camp']?.toString();

    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final items = data['items'] ?? data['draftItems'];
      if (items is List && items.isNotEmpty && items.first is Map) {
        rawCamp = items.first['campId']?.toString() ??
            items.first['dispensaryId']?.toString() ??
            items.first['campName']?.toString();
      }
    }

    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final orig = data['originalData'];
      if (orig is Map) {
        rawCamp = orig['campId']?.toString() ??
            orig['dispensaryId']?.toString() ??
            orig['campName']?.toString();
      }
    }

    if (rawCamp == null || rawCamp.isEmpty || rawCamp == 'all') {
      final docId = (data['docId'] ?? data['id'] ?? '').toString().toLowerCase();
      if (docId.contains('saddar') || docId.contains('sadd') || docId.contains('kapay')) {
        rawCamp = 'saddar';
      } else if (docId.contains('haji')) {
        rawCamp = 'haji_camp';
      }
    }

    if (rawCamp != null && rawCamp.isNotEmpty && rawCamp != 'all') {
      if (rawCamp.toLowerCase().contains('kapay')) {
        rawCamp = 'saddar';
      }
      return CampSessionService.getCampLabel(rawCamp);
    }

    final isKarachi = CampSessionService.isKarachiFamily(_effectiveBranchId);
    return (_selectedCampFilter != null && _selectedCampFilter != 'all')
        ? CampSessionService.getCampLabel(_selectedCampFilter!, _effectiveBranchId)
        : (isKarachi ? 'Saddar Camp' : 'Main Facility');
  }

  Widget _requestCard(
      String docId, Map<String, dynamic> data, String status) {
    final c = context.comfort;
    final requestType = data['requestType']?.toString() ?? '';
    final reason = data['reason']?.toString() ?? '';
    final ts = _reqTs(data['requestedAt']);
    final cachedName =
        (data['requesterName']?.toString() ?? '').trim();
    final requesterId =
        (data['requestedBy']?.toString() ??
                data['requester']?.toString() ??
                '')
            .trim();

    final Future<String> nameFuture = cachedName.isNotEmpty
        ? Future.value(cachedName)
        : requesterId.isEmpty
            ? Future.value('Unknown')
            : FirebaseFirestore.instance
                .collection('branches')
                .doc(widget.branchId)
                .collection('users')
                .doc(requesterId)
                .get()
                .then((s) =>
                    s.data()?['username']?.toString() ?? 'User')
                .timeout(const Duration(seconds: 5),
                    onTimeout: () => 'User')
                .catchError((_) => 'User');

    Color badgeBg = switch (requestType) {
      'edit_medicine' => c.infoBg,
      'delete_medicine' => c.dangerBg,
      BatchMerge.requestType => c.warningBg,
      StockRemoval.requestType => c.dangerBg,
      StockAddApproval.requestType => c.successBg,
      _ => c.surfaceSunken,
    };
    Color badgeFg = switch (requestType) {
      'edit_medicine' => c.info,
      'delete_medicine' => c.danger,
      BatchMerge.requestType => c.warning,
      StockRemoval.requestType => c.danger,
      StockAddApproval.requestType => c.success,
      _ => c.textSecondary,
    };
    String typeLabel = switch (requestType) {
      'edit_medicine' => 'EDIT MEDICINE',
      'delete_medicine' => 'DELETE MEDICINE',
      BatchMerge.requestType => 'MERGE BATCHES',
      StockRemoval.requestType => 'REMOVE FROM STOCK',
      StockAddApproval.requestType => 'NEW STOCK',
      _ => requestType.replaceAll('_', ' ').toUpperCase(),
    };

    final rawItems = status == 'pending'
        ? (data['draftItems'] as List?) ?? (data['items'] as List?) ?? []
        : (data['items'] as List?) ?? [];
    // Local copies hold Map<dynamic, dynamic> (Hive); a plain cast crashed History (2026-12-11).
    final items = _safeItemList(rawItems);

    final campLabel = _resolveCampLabel(data);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                switch (requestType) {
                  'edit_medicine' => 'Edit Medicine Request',
                  'delete_medicine' => 'Delete Medicine Request',
                  BatchMerge.requestType => 'Merge Batches Request',
                  StockRemoval.requestType => 'Remove From Stock Request',
                  StockAddApproval.requestType => 'New Stock Request',
                  _ => 'Inventory Request',
                },
                style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: c.textPrimary),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: c.brandSoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.brand.withValues(alpha: 0.3)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.holiday_village_rounded, size: 13, color: c.brandStrong),
                  const SizedBox(width: 4),
                  Text(
                    campLabel.toUpperCase(),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: c.brandStrong,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(20)),
              child: Text(typeLabel,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: badgeFg)),
            ),
          ]),
          const SizedBox(height: 10),
          FutureBuilder<String>(
            future: nameFuture,
            builder: (_, snap) => Row(children: [
              Icon(Icons.person_rounded, size: 15, color: c.brand),
              const SizedBox(width: 6),
              Text('By: ${snap.data ?? '…'}',
                  style:
                      TextStyle(fontSize: 13, color: c.textPrimary)),
            ]),
          ),
          const SizedBox(height: 4),
          Row(children: [
            Icon(Icons.location_on_rounded, size: 14, color: c.brand),
            const SizedBox(width: 6),
            Text(
              'Facility Camp: $campLabel',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: c.brandStrong,
              ),
            ),
          ]),
          const SizedBox(height: 4),
          if (ts != null)
            Row(children: [
              Icon(Icons.access_time_rounded,
                  size: 14, color: c.textMuted),
              const SizedBox(width: 6),
              Text(
                DateFormat('dd-MM-yyyy, hh:mm a')
                    .format(ts.toDate()),
                style:
                    TextStyle(fontSize: 12, color: c.textSecondary),
              ),
            ]),
          const SizedBox(height: 12),
          if (requestType == 'edit_medicine')
            _buildMedicineEditComparison(data)
          else if (items.isNotEmpty)
            _buildItemsList(items),
          if (requestType == 'delete_medicine') ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.dangerBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.danger.withValues(alpha: 0.35)),
              ),
              child: Text(
                '${status == 'pending' ? 'What approving does' : status == 'approved' ? 'What was done' : 'What was asked (rejected, nothing changed)'}:\n'
                '${StockDeleteSummary.of(data)}',
                style: TextStyle(fontSize: 12.5, color: c.textPrimary),
              ),
            ),
          ],
          if (reason.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.surfaceSunken,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.comment_rounded,
                      size: 14, color: c.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text('Reason: $reason',
                          style: TextStyle(
                              fontSize: 13, color: c.textPrimary))),
                ],
              ),
            ),
          ],
          if (status != 'pending') ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: status == 'approved' ? c.successBg : c.dangerBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: (status == 'approved' ? c.success : c.danger).withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(
                      status == 'approved'
                          ? Icons.verified_user_rounded
                          : Icons.gavel_rounded,
                      size: 14,
                      color: status == 'approved' ? c.success : c.danger,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      status == 'approved' ? 'Approved by:' : 'Rejected by:',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: status == 'approved' ? c.success : c.danger,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        data['reviewedByName']?.toString() ?? '—',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: status == 'approved' ? c.success : c.danger,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ]),
                  // A decision stored on this PC or sent over the LAN carries its time as
                  // text, not a Timestamp: casting it crashed the History list.
                  if (_reqTs(data['reviewedAt']) != null) ...[
                    const SizedBox(height: 4),
                    Row(children: [
                      Icon(Icons.access_time_rounded,
                          size: 12, color: c.textMuted),
                      const SizedBox(width: 5),
                      Text(
                        DateFormat('dd-MM-yyyy, hh:mm a').format(
                            _reqTs(data['reviewedAt'])!.toDate()),
                        style: TextStyle(
                            fontSize: 11, color: c.textSecondary),
                      ),
                    ]),
                  ],
                ],
              ),
            ),
          ],
        ]),
      ),
    );
  }

  Future<void> _handleApproval(
      String docId, Map<String, dynamic> data, String newStatus) async {
    // The request's own branch (not the screen's, which may differ or be 'all').
    // Never a guess (it used to fall back to Gujrat): no certain branch, no decision.
    final certainBranch = RequestApprovalRules.certainBranchOf(data, screenBranch: _effectiveBranchId);
    if (certainBranch == null) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: const Text(RequestApprovalRules.noBranchMessage),
          backgroundColor: context.comfort.warning,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 8),
        ));
      }
      return;
    }
    final reqBranch = certainBranch;
    final db = FirebaseFirestore.instance;
    final branchRef = db.collection('branches').doc(reqBranch);

    try {
      // Reviewer from this PC; the cloud users/<uid> read hung with no internet / quota.
      final activeName = LocalStorageService.getActiveUsername().trim();
      final String? reviewerName = activeName.isEmpty ? null : activeName;
      final reviewerUid = FirebaseAuth.instance.currentUser?.uid ?? reviewerName;

      if (LocalStorageService.isLocalRequestDecided(docId)) {
        throw 'This request was already decided on another PC.';
      }

      // 1. Apply the approved change FIRST (this PC's stock book; movements reach the LAN
      //    and the cloud by themselves). If it throws, the request stays pending.
      if (newStatus == 'approved') {
        final requestType = data['requestType']?.toString() ?? '';
        // Stock asked for before this place's stock was wiped never comes back (2026-12-12).
        final wipeBlock = StockRequestWipeGuard.blockReason(
            {...data, 'requestId': docId}, _requestPool(data));
        if (wipeBlock != null) throw wipeBlock;

        if (requestType == 'edit_medicine') {
          final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
              ? _safeItemList(data['draftItems'])
              : _safeItemList(data['items']);

          if (itemsToUse.isNotEmpty) {
            await _applyEditMedicine(
                branchRef, data, itemsToUse, reviewerUid, reviewerName,
                requestId: docId);
          }
        } else if (requestType == 'delete_medicine') {
          final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
              ? _safeItemList(data['draftItems'])
              : _safeItemList(data['items']);
          await _applyDeleteMedicine(data, itemsToUse, requestId: docId, approvedBy: reviewerName);
        } else if (requestType == BatchMerge.requestType) {
          // Two once-only movements made from the request id (approving twice, or on the
          // Requests screen too, moves the stock once). Throws when it cannot be done.
          await BatchMerge.applyRequest({...data, 'requestId': docId}, approvedBy: reviewerName);
          _loadDataFromHive();
        } else if (StockAddApproval.isOurs(data)) {
          // New stock that waited for approval: one once-only movement per line, made
          // from the request id (approving here and on the Requests screen adds it once).
          await StockAddApproval.applyRequest({...data, 'requestId': docId}, approvedBy: reviewerName);
          _loadDataFromHive();
        } else if (requestType == 'register_medicine') {
          final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
              ? _safeItemList(data['draftItems'])
              : _safeItemList(data['items']);
          if (itemsToUse.isNotEmpty) {
            // Stock book: a new batch in the request's pool with its first stock. The
            // request id makes the first stock once-only (approving twice adds nothing).
            final pool = _requestPool(data);
            if (pool == null) {
              throw 'Could not work out the stock place (camp) for this request. Choose a camp first.';
            }
            for (final item in itemsToUse) {
              final name = item['name']?.toString() ?? '';
              final type = item['type'] ?? '';
              final dose = item['dose'] ?? '';
              final exp  = item['expiryDate'] ?? '';
              final id = RequestUtils.generateDocId(name, type, dose, exp);
              final qty = _asInt(item['quantity']).toDouble();
              final details = _stockDetailsOnly({
                ...item,
                'createdBy': data['requestedBy'],
                'createdByName': data['requesterName'],
                'approvedBy': reviewerUid,
                'approvedByName': reviewerName ?? 'Supervisor',
                'addedAt': DateTime.now().toIso8601String(),
              });
              await StockActions.addBatch(pool, id, details,
                  initialQty: qty, ref: 'approved registration', opKey: docId);
            }
          }
        }
      }

      if (newStatus == 'approved' &&
          (data['requestType']?.toString() ?? '') == 'edit_medicine') {
        final itemsToUse = _safeItemList(data['draftItems']).isNotEmpty
            ? _safeItemList(data['draftItems'])
            : _safeItemList(data['items']);
        final originalDocId = data['docId']?.toString();

        for (final item in itemsToUse) {
          final name = item['name']?.toString() ?? '';
          final type = item['type'] ?? '';
          final dose = item['dose'] ?? '';
          final oldId = originalDocId ?? item['oldId']?.toString();
          // Local + LAN + cloud once by id (was an awaited direct cloud add).
          unawaited(StockLog.record({
            'id': 'log_edit_${docId}_${oldId ?? ''}',
            'action': 'medicine_edited',
            'medicineName': name,
            'medicineType': type,
            'dose': dose,
            'oldId': oldId,
            'approvedRequestId': docId,
            'performedBy': reviewerUid,
            'performedByName': reviewerName ?? 'Supervisor',
            'branchId': reqBranch,
          }));
        }
      }

      // 2. Record the decision: this PC's boxes, the upload queue (the LAN server uploads
      //    for a LAN desk) and the LAN event, so it reaches every Requests page.
      await RequestDecisionRecorder.record(
        requestId: docId,
        status: newStatus,
        branchId: reqBranch,
        collection: (data['collection'] ?? 'edit_requests').toString(),
        reviewerUid: reviewerUid,
        reviewerName: reviewerName,
      );
      _cloudRequestFetches.clear(); // the lists read the cloud again next time

      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: Text('Request ${newStatus.toUpperCase()}'),
          backgroundColor: newStatus == 'approved' ? context.comfort.brand : context.comfort.danger,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10)),
        ));
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: Text('Error: $e'),
          backgroundColor: context.comfort.danger,
        ));
      }
    }
  }

  Future<void> _applyEditMedicine(
      DocumentReference branchRef,
      Map<String, dynamic> requestData,
      List<Map<String, dynamic>> items,
      String? reviewerUid,
      String? reviewerName,
      {String? requestId}) async {
    final originalDocId = requestData['docId']?.toString();
    final effCamp = (requestData['dispensaryId'] ?? requestData['campId'])?.toString();
    // Stock book: the request's pool. Details via saveDetails, quantity only via a counted
    // difference (setCounted), never an absolute overwrite.
    final pool = _requestPool(requestData);
    if (pool == null) {
      throw 'Could not work out the stock place (camp) for this request. Choose a camp first.';
    }
    final original = requestData['originalData'];
    final originalQty = original is Map && original['quantity'] != null ? _asInt(original['quantity']) : null;
    // Edits whose batch is gone by now (removed / renamed meanwhile): nothing is changed.
    final skipped = <String>[];

    for (final item in items) {
      var name = (item['name'] ?? '').toString().trim();
      var type = (item['type'] ?? '').toString().trim();
      var dose = (item['dose'] ?? '').toString().trim();
      var formula = (item['formula'] ?? item['name'] ?? '').toString().trim();
      final price = _parsePrice(item['price']);
      final expiry = (item['expiryDate'] ?? '').toString().trim();
      var barcode = (item['barcode'] ?? item['rollNo'] ?? '').toString().trim();
      var itemCode = (item['code'] ?? item['itemCode'] ?? '').toString().trim();
      var packBarcode = (item['packBarcode'] ?? '').toString().trim();
      final qty = (item['quantity'] is num)
          ? (item['quantity'] as num).toInt()
          : (int.tryParse(item['quantity']?.toString() ?? '') ?? 0);
      final distilledWater = (item['distilledWater'] as num?)?.toInt();
      final drops = (item['drops'] as num?)?.toInt();

      String cleanDocId(dynamic raw) {
        final s = (raw ?? '').toString().trim();
        return s.startsWith('stock:') ? s.substring(6) : s;
      }

      var targetDocId = cleanDocId(originalDocId ?? item['oldId']);
      // The batch being edited must still exist here (same rule as the Requests screen):
      // approving a stale edit used to open a new empty batch, often with a "null--" id.
      // When this PC holds no batch of the pool at all it cannot tell and goes ahead.
      if (targetDocId.isNotEmpty) {
        final live = editBatchStillExists(
          targetDocId,
          exists: (id) {
            final it = StockLedger.item(pool.key, id);
            return it != null && it['deleted'] != true;
          },
          poolHasBatches: StockLedger.items(pool: pool.key).isNotEmpty,
        );
        if (live == null) {
          skipped.add(name.isEmpty ? targetDocId : name);
          continue;
        }
        targetDocId = live;
      }

      // An edit request changes only quantity and expiry (user, 2026-12-05): name, formula,
      // form, strength and codes come from the batch itself, whatever the request carries.
      final liveItem = targetDocId.isEmpty ? null : StockLedger.item(pool.key, targetDocId);
      if (liveItem != null) {
        String keep(Object? v, String fallback) {
          final s = (v ?? '').toString().trim();
          return s.isEmpty ? fallback : s;
        }
        name = keep(liveItem['name'], name);
        formula = keep(liveItem['formula'], name);
        type = keep(liveItem['type'], type);
        dose = (liveItem['dose'] ?? '').toString().trim();
        itemCode = keep(liveItem['code'] ?? liveItem['itemCode'], itemCode);
        barcode = keep(liveItem['barcode'] ?? liveItem['rollNo'], barcode);
        packBarcode = keep(liveItem['packBarcode'], packBarcode);
      }

      final updateData = <String, dynamic>{
        'name': name,
        'name_lower': name.toLowerCase(),
        'formula': formula,
        'formula_lower': formula.toLowerCase(),
        'type': type,
        'dose': type == 'Nebulization' ? '' : dose,
        'price': price,
        if (barcode.isNotEmpty) 'barcode': barcode,
        if (barcode.isNotEmpty) 'rollNo': barcode,
        if (itemCode.isNotEmpty) 'code': itemCode,
        if (itemCode.isNotEmpty) 'itemCode': itemCode,
        if (packBarcode.isNotEmpty) 'packBarcode': packBarcode,
        'expiryDate': expiry,
        'approvedBy': reviewerUid,
        'approvedByName': reviewerName ?? 'Supervisor',
      };
      if (type == 'Nebulization') {
        updateData['distilledWater'] = distilledWater ?? 0;
        updateData['drops'] = drops ?? 0;
      }

      // Same medicine (name / form / strength) keeps its batch id; only details change.
      final keepId = targetDocId.isNotEmpty &&
          StockLedger.item(pool.key, targetDocId) != null &&
          RequestApprovalRules.editKeepsBatchId(StockLedger.item(pool.key, targetDocId),
              name: name, type: type, dose: type == 'Nebulization' ? '' : dose);
      final newId = keepId ? targetDocId : RequestUtils.generateDocId(
        name,
        type,
        type == 'Nebulization' ? '' : dose,
        expiry,
        distilledWater: distilledWater,
        drops: drops,
        campId: effCamp,
      );
      // Approval adds / takes off the difference asked for (user, 2026-12-11: no overwrites), only
      // when the request changed it (expiry-only edits leave the shelf figure alone).
      // Once per request, so approving on two PCs moves stock once.
      final qtyChanged = originalQty == null || originalQty != qty;

      if (targetDocId.isNotEmpty && targetDocId == newId) {
        await StockActions.saveDetails(pool, targetDocId, updateData);
        if (qtyChanged) {
          await StockActions.setApprovedQuantity(pool, targetDocId, qty.toDouble(),
              requestId: requestId, name: name, reason: 'approved edit', askedFrom: originalQty?.toDouble());
        }
      } else {
        // The id changes: hide the old batch and open the new one with the old batch's
        // current stock. The request id makes that transfer once-only.
        final oldItem = targetDocId.isEmpty ? null : StockLedger.item(pool.key, targetDocId);
        final carried = oldItem == null ? 0.0 : StockReader.qty(oldItem);
        if (oldItem != null) await StockActions.deleteBatch(pool, targetDocId);
        updateData['addedAt'] = DateTime.now().toIso8601String();
        await StockActions.addBatch(pool, newId, updateData,
            initialQty: carried,
            ref: 'approved edit (renamed)',
            opKey: requestId ?? 'edit:$targetDocId');
        if (qtyChanged || oldItem == null) {
          await StockActions.setApprovedQuantity(pool, newId, qty.toDouble(),
              requestId: requestId, name: name, reason: 'approved edit',
              askedFrom: oldItem == null ? null : originalQty?.toDouble());
        }
      }
    }

    if (skipped.isNotEmpty && mounted) {
      AppToast.showSnackBar(context, SnackBar(
        content: Text('Not changed (that stock record no longer exists): ${skipped.join(', ')}'),
        backgroundColor: context.comfort.warning,
        behavior: SnackBarBehavior.floating,
      ));
    }
    _loadDataFromHive();
  }

  /// Pool of an edit/registration request: its camp, else this PC's active camp.
  StockPool? _requestPool(Map requestData) {
    final camp = (requestData['dispensaryId'] ?? requestData['campId'])?.toString();
    final branch = RequestApprovalRules.certainBranchOf(requestData, screenBranch: _effectiveBranchId);
    if (branch == null) return null; // no certain branch: no pool (never Gujrat by default)
    return StockPool.of(branch, camp, fallbackCamp: CampSessionService.getActiveCamp(branch));
  }

  /// Item details without quantity / server-only fields (the stock book keeps quantity).
  static Map<String, dynamic> _stockDetailsOnly(Map item) {
    final out = <String, dynamic>{};
    item.forEach((k, v) {
      final key = k.toString();
      if (v is FieldValue || v is Timestamp) return;
      if (const {'quantity', 'stock', '_quantityDelta', 'pool', 'id', 'medicineId', 'docId'}.contains(key)) return;
      out[key] = v;
    });
    return out;
  }

  Future<void> _applyDeleteMedicine(
      Map<String, dynamic> requestData,
      List<Map<String, dynamic>> items, {String requestId = '', String? approvedBy}) async {
    final why = (requestData['reason'] ?? '').toString();
    // Units still in a batch leave as "Batch deleted" first (reports show where they went);
    // only this pool's stock changes, the master proforma is never touched.
    Future<void> hide(StockPool p, String id, [Map? item]) async {
      // Archive delete (2026-12-12): what happened to the units left is the requester's answer.
      final fate = StockDeleteArchive.fateOf(requestData, item);
      await StockDeleteArchive.deleteBatch(p, id,
          requestId: requestId.isEmpty ? 'del_$id' : requestId, reason: why,
          fate: fate?.fate, fateNote: fate?.note ?? '',
          askedBy: (requestData['requestedByName'] ?? requestData['requesterName'] ?? '').toString(),
          approvedBy: approvedBy);
    }
    // Stock book: hide the matching batches of the request's pool (kept for history).
    final pool = _requestPool(requestData);
    if (pool == null) {
      throw 'Could not work out the stock place (camp) for this request. Choose a camp first.';
    }
    for (final item in items) {
      final name = item['name']?.toString();
      final type = item['type']?.toString();
      if (name == null || type == null) continue;
      // The batch the requester picked (2026-12-07). Without it (an old request) every
      // batch of that name and type is hidden, as before. Matching by name alone hid ALL
      // batches of a medicine when one batch (e.g. one with no expiry) was to be removed.
      final picked = RequestApprovalRules.deleteBatchIdOf(item);
      if (picked != null) {
        await hide(pool, picked, item);
        continue;
      }
      for (final rec in StockLedger.items(pool: pool.key)) {
        final rName = (rec['name'] ?? '').toString().toLowerCase();
        final rType = (rec['type'] ?? '').toString();
        if (rName != name.toLowerCase() || rType != type) continue;
        final id = (rec['medicineId'] ?? rec['id'] ?? '').toString();
        if (id.isNotEmpty) await hide(pool, id, item);
      }
    }
    _loadDataFromHive();
  }

  Widget _buildMedicineEditComparison(Map<String, dynamic> data) {
    final c = context.comfort;
    final rawOriginal = data['originalData'];
    final originalData = rawOriginal is Map ? Map<String, dynamic>.from(rawOriginal) : <String, dynamic>{};
    final rawItems = data['draftItems'] ?? data['items'] ?? [];
    final items = _safeItemList(rawItems);
    
    final proposedData = items.isNotEmpty ? items.first : <String, dynamic>{};
    
    final fields = [
      {'key': 'name', 'label': 'Formula'},
      {'key': 'type', 'label': 'Type'},
      {'key': 'dose', 'label': 'Dose'},
      {'key': 'barcode', 'label': 'Barcode'},
      {'key': 'quantity', 'label': 'Qty'},
      {'key': 'expiryDate', 'label': 'Expiry'},
    ];

    String getValue(Map<String, dynamic> m, String key) {
      final v = m[key];
      if (key == 'price' && v != null && v.toString().isNotEmpty) {
        return 'PKR ${v.toString()}';
      }
      if (key == 'barcode' && v != null && v.toString().isNotEmpty) {
        return MasterProformaService.displayBarcodeFor(v.toString(), type: m['type']?.toString());
      }
      if (key == 'name' && v != null && v.toString().isNotEmpty) {
        return _shownName({
          ...m,
          'barcode': m['barcode'] ?? proposedData['barcode'] ?? originalData['barcode'],
          'type': m['type'] ?? proposedData['type'] ?? originalData['type'],
          'pool': m['pool'] ?? data['pool'],
          'campId': m['campId'] ?? data['campId'],
          'branchId': m['branchId'] ?? data['branchId'],
        }, name: v.toString());
      }
      return v?.toString() ?? '—';
    }

    final isWide = !GBreakpoint.isMobile(context);

    if (isWide) {
      return Container(
        margin: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: c.surfaceSunken,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: DataTable(
            headingRowColor: WidgetStateProperty.all(c.brandSoft),
            columnSpacing: 20,
            horizontalMargin: 16,
            columns: [
              DataColumn(label: Text('Field', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: c.textSecondary))),
              DataColumn(label: Text('Original', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: c.textSecondary))),
              DataColumn(label: Text('Proposed', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: c.textSecondary))),
            ],
            rows: fields.map((f) {
              final key = f['key'] as String;
              final oldVal = getValue(originalData, key);
              final newVal = getValue(proposedData, key);
              final isChanged = oldVal != newVal && newVal != '—';

              return DataRow(cells: [
                DataCell(Text(f['label']!, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: c.textPrimary))),
                DataCell(Text(oldVal, style: TextStyle(
                  color: isChanged ? c.textMuted : c.textPrimary,
                  decoration: isChanged ? TextDecoration.lineThrough : null,
                  fontSize: 12,
                ))),
                DataCell(Text(newVal, style: TextStyle(
                  color: isChanged ? c.info : c.textPrimary,
                  fontWeight: isChanged ? FontWeight.w700 : FontWeight.normal,
                  fontSize: 12,
                ))),
              ]);
            }).toList(),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, top: 4),
          child: Text('Proposed Changes:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.brandStrong)),
        ),
        ...fields.map((f) {
          final key = f['key'] as String;
          final label = f['label'] as String;
          final oldVal = getValue(originalData, key);
          final newVal = getValue(proposedData, key);
          
          if (oldVal == newVal || newVal == '—') return const SizedBox.shrink();

          return Container(
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 60,
                  child: Text(label, style: TextStyle(fontSize: 11, color: c.textSecondary, fontWeight: FontWeight.w700)),
                ),
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.start,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(oldVal, style: TextStyle(fontSize: 11, color: c.textMuted, decoration: TextDecoration.lineThrough)),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(Icons.arrow_forward, size: 10, color: c.textMuted),
                      ),
                      Text(newVal, style: TextStyle(fontSize: 12, color: c.info, fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  List<Map<String, dynamic>> _safeItemList(dynamic raw) {
    if (raw == null) return [];
    if (raw is! List) return [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Widget _buildItemsList(List<Map<String, dynamic>> items) {
    final isWide = !GBreakpoint.isMobile(context);
    return isWide ? _itemsTable(items) : _itemsCompact(items);
  }

  Widget _itemsTable(List<Map<String, dynamic>> items) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowColor:
            WidgetStateProperty.all(_tealDark.withValues(alpha: 0.07)),
        dataRowMinHeight: 36,
        dataRowMaxHeight: 44,
        columnSpacing: 16,
        columns: const [
          DataColumn(
              label: Text('Formula',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Type',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Dose',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Camp',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Barcode',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Qty',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          DataColumn(
              label: Text('Expiry',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
        ],
        rows: items.map((m) {
          final campId = (m['dispensaryId'] ?? m['campId'] ?? 'all').toString();
          final campLabel = CampSessionService.getCampLabel(campId);
          return DataRow(cells: [
            DataCell(Text(_shownName(m, name: m['name']?.toString() ?? '—'),
                style: const TextStyle(
                    fontWeight: FontWeight.w600, fontSize: 12))),
            DataCell(Row(children: [
              _typeIconWidget(m['type'] ?? '',
                  size: 12, color: _teal),
              const SizedBox(width: 5),
              Text(m['type']?.toString() ?? '—',
                  style: const TextStyle(fontSize: 12)),
            ])),
            DataCell(Text(m['dose']?.toString() ?? '—',
                style: const TextStyle(fontSize: 12))),
            DataCell(Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: _teal.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: _teal.withValues(alpha: 0.3)),
              ),
              child: Text(campLabel,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: _teal)),
            )),
            DataCell(Text(
                (m['barcode']?.toString().isNotEmpty ?? false)
                    ? MasterProformaService.displayBarcode(m['barcode'].toString(), m['type']?.toString())
                    : '—',
                style: const TextStyle(fontSize: 12))),
            DataCell(Text('${m['quantity'] ?? 0}',
                style: const TextStyle(fontSize: 12))),
            DataCell(Text(
                _formatDate(m['expiryDate']?.toString()),
                style: const TextStyle(fontSize: 12))),
          ]);
        }).toList(),
      ),
    );
  }

  Widget _itemsCompact(List<Map<String, dynamic>> items) {
    return Column(
      children: items.map((m) {
        final name = _shownName(m, name: m['name']?.toString() ?? '—');
        final type = m['type']?.toString() ?? '';
        final dose = (m['dose']?.toString().isNotEmpty == true)
            ? ' · ${m['dose']}'
            : '';
        final qty = m['quantity'] ?? 0;
        final price = _parsePrice(m['price']);
        final expiry = _formatDate(m['expiryDate']?.toString());
        final barcode = (m['barcode'] ?? m['rollNo'] ?? '').toString().trim();
        final campId = (m['dispensaryId'] ?? m['campId'] ?? 'all').toString();
        final campLabel = CampSessionService.getCampLabel(campId);

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            Container(
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                  color: _white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _border)),
              child: _typeIconWidget(type, size: 13),
            ),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
              Text('$name ($type$dose) × $qty',
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: _textDark)),
              const SizedBox(height: 2),
              Row(children: [
                _miniChip('PKR ${_fmtPrice(price)}', _green600),
                const SizedBox(width: 6),
                _miniChip(expiry, _textMid),
                const SizedBox(width: 6),
                _miniChip('Camp: $campLabel', _teal),
                if (barcode.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  _miniChip(MasterProformaService.displayBarcodeFor(barcode, type: type), _indigo),
                ],
              ]),
            ])),
          ]),
        );
      }).toList(),
    );
  }

  Widget _hCell(double w, String label, String? sort, {bool alignEnd = false, bool centered = false}) {
    final c = context.comfort;
    final active = _sortField == sort;
    return InkWell(
      onTap: sort != null ? () => _sort(sort) : null,
      child: Container(
        width: w,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisAlignment: centered
              ? MainAxisAlignment.center
              : (alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start),
          children: [
            Flexible(
              child: Text(
                label.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: active ? c.brand : c.textMuted,
                  fontWeight: FontWeight.w700,
                  fontSize: 10.5,
                  letterSpacing: 0.5,
                ),
              ),
            ),
            if (active) ...[
              const SizedBox(width: 3),
              Icon(
                _isAscending ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                size: 12,
                color: c.brand,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _typePill(String type) {
    final clean = type.trim();
    if (clean.isEmpty) {
      return Text('—', style: TextStyle(color: context.comfort.textMuted, fontSize: 12.5));
    }
    // One shared per-form colour table (same as the doctor / dispense screens).
    final color = MedicineIconBadge.typeColor(clean, dark: _isDark);
    final bg = color.withValues(alpha: 0.12);
    final border = color.withValues(alpha: 0.32);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border, width: 0.9),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        _typeIconWidget(clean, size: 10, color: color),
        const SizedBox(width: 4),
        Flexible(
            child: Text(clean,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: color,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700))),
      ]),
    );
  }

  Widget _priceBadge(double price) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
        decoration: BoxDecoration(
          color: context.comfort.successBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: context.comfort.success.withValues(alpha: 0.45)),
        ),
        child: Text('PKR ${_fmtPrice(price)}',
            style: TextStyle(
                color: context.comfort.success,
                fontWeight: FontWeight.w800,
                fontSize: 11.5)),
      );

  Widget _dCell(double w, Widget child) => Container(
      width: w,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      child: child);

  Widget _qtyBadge(int qty, bool low) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: (low ? _red : _green600).withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
              color: (low ? _red : _green600).withValues(alpha: 0.3)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (low) ...[
            Icon(Icons.warning_rounded, size: 11, color: _red),
            const SizedBox(width: 3)
          ],
          Text(qty.toString(),
              style: TextStyle(
                  color: low ? _red : _green600,
                  fontWeight: FontWeight.bold,
                  fontSize: 13)),
        ]),
      );

  Widget _expBadge(String text, bool soon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: soon ? _red.withValues(alpha: 0.18) : context.comfort.surfaceSunken,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
              color: soon ? _red.withValues(alpha: 0.5) : context.comfort.border,
              width: 0.8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.calendar_today_rounded, size: 10, color: soon ? _red : _textMid),
          const SizedBox(width: 4),
          Text(text,
              style: TextStyle(
                  color: soon ? _red : _textMid,
                  fontWeight: soon ? FontWeight.bold : FontWeight.normal,
                  fontSize: 11)),
        ]),
      );

  Widget _statusDot({required bool lowStock, required bool expSoon}) {
    final Color dotColor = lowStock
        ? _red
        : (expSoon ? _amber : _green600);
    
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: dotColor,
        shape: BoxShape.circle,
      ),
    );
  }

  Widget _statusLabel(
      {required bool lowStock, required bool expSoon, bool isTable = false}) {
    String label = '';
    IconData icon = Icons.warning_rounded;
    Color badgeColor = _red;

    if (lowStock && expSoon) {
      label = isTable ? 'CRITICAL' : 'CRITICAL: LOW STOCK & NEAR EXPIRY';
      icon = Icons.error_outline_rounded;
      badgeColor = _red;
    } else if (lowStock) {
      label = isTable ? 'LOW STOCK' : 'WARNING: LOW STOCK';
      icon = Icons.inventory_2_rounded;
      badgeColor = _red;
    } else if (expSoon) {
      label = isTable ? 'NEAR EXPIRY' : 'ALERT: NEAR EXPIRY';
      icon = Icons.access_time_rounded;
      badgeColor = _amber;
    } else {
      return const SizedBox.shrink();
    }

    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: isTable ? 8 : 12, vertical: isTable ? 3 : 5),
      decoration: BoxDecoration(
        color: badgeColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: badgeColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: badgeColor, size: isTable ? 10 : 12),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: badgeColor,
                fontSize: isTable ? 8 : 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoBadge(String text, Color color, {IconData? icon}) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 4),
          ],
          Text(text,
              style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w600)),
        ]),
      );

  Widget _miniChip(String text, Color color) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(text,
            style: TextStyle(
                color: color,
                fontSize: 10,
                fontWeight: FontWeight.w600)),
      );

  Widget _emptyState(
    IconData icon,
    String msg, {
    GEmptyIllustrationKind? illustration,
    String? subtitle,
  }) {
    final c = context.comfort;
    final kind = illustration ??
        GEmptyIllustrationKind.infer(icon: icon, title: msg, subtitle: subtitle);
    final lines = msg.split('\n');
    final headline = lines.first.trim();
    final sub = subtitle ??
        (lines.length > 1 ? lines.sublist(1).join('\n').trim() : null);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              GEmptyIllustration(kind, size: 164, fallbackIcon: icon),
              const SizedBox(height: 16),
              Text(
                headline,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: c.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (sub != null && sub.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  sub,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _EditMedicineSheet extends StatefulWidget {
  final String branchId;
  final List<String> docIds;
  /// Pool of each entry in [docIds] (same order).
  final List<StockPool> docPools;
  final Map<String, dynamic> initial;
  final List<String> medicineTypes;
  final String Function(String?) formatDate;
  final bool isAdmin;
  final bool isDoctor;
  final bool isDispenser;

  const _EditMedicineSheet({
    required this.branchId,
    required this.docIds,
    required this.docPools,
    required this.initial,
    required this.medicineTypes,
    required this.formatDate,
    this.isAdmin = false,
    this.isDoctor = false,
    this.isDispenser = false,
  });

  @override
  State<_EditMedicineSheet> createState() => _EditMedicineSheetState();
}

class _EditMedicineSheetState extends State<_EditMedicineSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _doseCtrl;
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _expiryCtrl;
  late final TextEditingController _barcodeCtrl;
  late final TextEditingController _packBarcodeCtrl;
  late String _selectedType;

  bool _saving = false;
  final _formKey = GlobalKey<FormState>();

  double _parsePrice(dynamic v) {
    if (v is double) return v;
    if (v is int) return v.toDouble();
    if (v is String) return double.tryParse(v) ?? 0.0;
    return 0.0;
  }

  String _fmtPrice(double p) =>
      p == p.floorToDouble()
          ? p.toInt().toString()
          : p.toStringAsFixed(2);

  int _toInt(dynamic v) {
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? (double.tryParse(v?.toString() ?? '')?.toInt() ?? 0);
  }

  @override
  void initState() {
    super.initState();
    final initialPrice = _parsePrice(widget.initial['price']);
    _nameCtrl =
        TextEditingController(text: widget.initial['name']?.toString() ?? '');
    _doseCtrl =
        TextEditingController(text: widget.initial['dose']?.toString() ?? '');
    _qtyCtrl = TextEditingController(
        text: '${widget.initial['quantity'] ?? 0}');
    _priceCtrl =
        TextEditingController(text: _fmtPrice(initialPrice));
    _expiryCtrl = TextEditingController(
        text: ExpiryFormat.display(widget.initial['expiryDate']));
    _barcodeCtrl = TextEditingController(
        text: widget.initial['barcode']?.toString() ?? '');
    _packBarcodeCtrl = TextEditingController(
        text: widget.initial['packBarcode']?.toString() ?? '');
    _selectedType = widget.medicineTypes
            .contains(widget.initial['type'])
        ? widget.initial['type'].toString()
        : widget.medicineTypes.first;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _doseCtrl.dispose();
    _qtyCtrl.dispose();
    _priceCtrl.dispose();
    _expiryCtrl.dispose();
    _barcodeCtrl.dispose();
    _packBarcodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);

    try {
      final qty = int.tryParse(_qtyCtrl.text.trim()) ?? 0;
      final price = double.tryParse(_priceCtrl.text.trim()) ?? 0.0;
      final rawBar = _barcodeCtrl.text.trim();
      final barcode = MasterProformaService.normalizeProformaBarcode(rawBar) ?? rawBar;
      final packBarcode = _packBarcodeCtrl.text.trim();
      final existingCode = (widget.initial['code'] ?? '').toString().trim();
      final existingFormula = (widget.initial['formula'] ?? '').toString();
      final n = widget.docIds.length < widget.docPools.length ? widget.docIds.length : widget.docPools.length;

      // 1. Details (name, type, dose, expiry, price, codes) on every batch of this row.
      //    Quantity is never part of the details.
      for (int i = 0; i < n; i++) {
        final id = widget.docIds[i];
        final pool = widget.docPools[i];
        var formula = existingFormula;
        if (formula.isEmpty) {
          formula = (StockLedger.item(pool.key, id)?['formula'] ?? '').toString();
        }
        await StockActions.saveDetails(pool, id, {
          if (formula.isNotEmpty) 'formula': formula,
          'name': _nameCtrl.text.trim(),
          'name_lower': _nameCtrl.text.trim().toLowerCase(),
          'type': _selectedType,
          'dose': _doseCtrl.text.trim(),
          'price': price,
          'barcode': barcode,
          'rollNo': barcode,
          if (existingCode.isNotEmpty) 'code': existingCode,
          'packBarcode': packBarcode,
          // One stored form (01-MM-yyyy), whatever was typed (MM-yyyy / dd-MM-yyyy).
          'expiryDate': ExpiryFormat.storedOrAsWritten(_expiryCtrl.text),
        });
      }

      // 2. Quantity: only if the user changed the figure, and only as a counted difference
      //    on ONE batch (for a grouped row the earliest-expiry batch). A fall below zero
      //    carries on to the next batches. Never spread a total over the batches.
      final shownQty = _toInt(widget.initial['quantity']);
      // Never changed here any more: every stock change needs approval (user, 2026-12-12);
      // the figure changes only through Update Stock › Add / Take off.
      final diff = 0 * (qty - shownQty);
      if (diff != 0 && n > 0) {
        final batches = <Map<String, dynamic>>[];
        for (int i = 0; i < n; i++) {
          final it = StockLedger.item(widget.docPools[i].key, widget.docIds[i]);
          batches.add({
            ...?it,
            'id': widget.docIds[i],
            'medicineId': widget.docIds[i],
            '_pool': widget.docPools[i],
            'quantity': it == null ? 0.0 : StockReader.qty(it),
          });
        }
        StockReader.sortFefo(batches);
        if (diff > 0) {
          final b = batches.first;
          await StockActions.setCounted(b['_pool'] as StockPool, b['id'].toString(),
              StockReader.qty(b) + diff, reason: 'edit medicine');
        } else {
          var left = -diff.toDouble();
          for (final b in batches) {
            if (left <= 0) break;
            final have = StockReader.qty(b);
            if (have <= 0) continue;
            final take = left <= have ? left : have;
            await StockActions.setCounted(b['_pool'] as StockPool, b['id'].toString(),
                have - take, reason: 'edit medicine');
            left -= take;
          }
        }
      }

      await StockLog.record({
        'action': 'medicine_edited',
        'medicineName': _nameCtrl.text.trim(),
        'medicineType': _selectedType,
        'dose': _doseCtrl.text.trim(),
        'medicineId': widget.docIds.isNotEmpty ? widget.docIds.first : '',
        'pool': widget.docPools.isNotEmpty ? widget.docPools.first.key : '',
        'expiryBefore': widget.initial['expiryDate'],
        'expiryDate': ExpiryFormat.storedOrAsWritten(_expiryCtrl.text),
        'quantityBefore': shownQty,
        'quantityAfter': qty,
        'quantityChange': diff,
        'branchId': widget.branchId,
      });

      if (!mounted) return;
      Navigator.pop(context);
      AppFeedback.showSuccess(
        context,
        'Medicine updated successfully',
        subtitle: 'Saved locally • Synced across dispensary & clinic',
      );
    } catch (e) {
      setState(() => _saving = false);
      if (!mounted) return;
      AppFeedback.showError(context, 'Failed to update: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: EdgeInsets.fromLTRB(20, 0, 20, bottom + 24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Center(
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 12),
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: c.borderStrong,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.edit_rounded, color: c.brand, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
              Text('Edit Medicine',
                  style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: c.textPrimary)),
              Text('${widget.docIds.length} batch doc(s) will be updated',
                  style: TextStyle(
                      fontSize: 11.5, color: c.textSecondary)),
            ]),
          ),
          IconButton(
            icon: Icon(Icons.close_rounded, color: c.textMuted),
            onPressed: () => Navigator.pop(context),
          ),
        ]),
        const SizedBox(height: 14),
        Divider(height: 1, color: c.border),
        const SizedBox(height: 14),
        // Flexible so the fields scroll on short windows / with the keyboard up, and the
        // Save button below always stays visible.
        Flexible(
          child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(children: [
              _field(
                controller: _nameCtrl,
                label: 'Formula',
                icon: Icons.medication_rounded,
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Required' : null,
              ),
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text('Type',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.textSecondary)),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.border),
                  ),
                  child: DropdownButton<String>(
                    value: _selectedType,
                    isExpanded: true,
                    underline: const SizedBox(),
                    dropdownColor: c.surface,
                    style: TextStyle(color: c.textPrimary, fontSize: 14),
                    icon: Icon(Icons.expand_more_rounded, color: c.brand),
                    items: widget.medicineTypes
                        .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                        .toList(),
                    onChanged: (v) =>
                        setState(() => _selectedType = v ?? _selectedType),
                  ),
                ),
              ])),
              const SizedBox(width: 12),
              Expanded(
                child: _field(
                  controller: _doseCtrl,
                  label: 'Dose (e.g. 500mg, 5ml)',
                  icon: Icons.vaccines_rounded,
                ),
              ),
              ]),
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: _field(
                    controller: _barcodeCtrl,
                    label: 'Barcode',
                    enabled: false,
                    helperText: 'Shown as ${MasterProformaService.displayBarcodeFor(_barcodeCtrl.text, type: widget.initial['type']?.toString())} · given automatically from the type',
                    icon: Icons.qr_code_rounded,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(3),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                    child: _field(
                  controller: _qtyCtrl,
                  label: 'Total Quantity',
                  icon: Icons.numbers_rounded,
                  enabled: false,
                  helperText: 'To add or take off, use Update Stock (sent for approval).',
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly
                  ],
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Required' : null,
                )),
              ]),
              const SizedBox(height: 12),
              _field(
                controller: _expiryCtrl,
                label: 'Expiry month (click to choose)',
                icon: Icons.calendar_today_rounded,
                // Month and year only, from the app's month picker (user, 2026-12-07).
                onTap: () async {
                  final picked = await pickExpiryMonth(context, current: _expiryCtrl.text);
                  if (picked != null && mounted) setState(() => _expiryCtrl.text = picked);
                },
                // Only a CHANGED expiry is checked, so fixing the price of a batch that
                // already expires soon is still possible.
                validator: (v) => ExpiryFormat.sameMonth(v, widget.initial['expiryDate'])
                    ? null
                    : expiryInputError(v ?? '', allowEmpty: true),
              ),
              const SizedBox(height: 8),
            ]),
          ),
        ),
        ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: c.onBrand))
                      : const Icon(Icons.save_rounded, size: 18),
                  label: Text(_saving ? 'Saving…' : 'Save Changes',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: c.brand,
                    foregroundColor: c.onBrand,
                    disabledBackgroundColor: c.brand.withValues(alpha: 0.45),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 0,
                  ),
                ),
              ),
      ]),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    List<TextInputFormatter>? inputFormatters,
    String? Function(String?)? validator,
    bool enabled = true,
    String? helperText,
    VoidCallback? onTap,
  }) {
    final c = context.comfort;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.textSecondary)),
      const SizedBox(height: 6),
      TextFormField(
        controller: controller,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        validator: validator,
        enabled: enabled,
        readOnly: !enabled || onTap != null,
        onTap: onTap,
        cursorColor: c.brand,
        style: TextStyle(
            color: enabled ? c.textPrimary : c.textMuted,
            fontSize: 14),
        decoration: InputDecoration(
          prefixIcon: Icon(icon, size: 17, color: enabled ? c.brand : c.textMuted),
          suffixIcon: !enabled ? Icon(Icons.lock_rounded, size: 16, color: c.textMuted) : null,
          helperText: helperText,
          helperStyle: TextStyle(color: c.warning, fontSize: 11, fontWeight: FontWeight.w700),
          filled: true,
          fillColor: enabled ? c.surfaceSunken : c.background,
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.border)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.brand, width: 1.6)),
          disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.border)),
          errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.danger)),
          focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.danger, width: 1.5)),
          contentPadding: const EdgeInsets.symmetric(
              horizontal: 14, vertical: 13),
        ),
      ),
    ]);
  }
}

class _Col {
  final String label;
  final double w;
  final String? sort;
  final bool alignEnd;
  const _Col(this.label, this.w, this.sort, {this.alignEnd = false});
}

/// Interactive medicine table row with smooth hover state and crisp hairline divider.
class _InventoryHoverRow extends StatefulWidget {
  const _InventoryHoverRow({
    required this.baseColor,
    required this.hoverColor,
    required this.borderColor,
    required this.borderWidth,
    required this.onTap,
    required this.builder,
  });

  final Color baseColor;
  final Color hoverColor;
  final Color borderColor;
  final double borderWidth;
  final VoidCallback? onTap;
  final Widget Function(bool hovered) builder;

  @override
  State<_InventoryHoverRow> createState() => _InventoryHoverRowState();
}

class _InventoryHoverRowState extends State<_InventoryHoverRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          constraints: const BoxConstraints(minHeight: 44),
          decoration: BoxDecoration(
            color: _hovered ? widget.hoverColor : widget.baseColor,
            border: Border(
              bottom: BorderSide(color: widget.borderColor, width: widget.borderWidth),
            ),
          ),
          child: widget.builder(_hovered),
        ),
      ),
    );
  }
}

/// Sleek, low-noise row delete action using GMWF's new `GIcons.delete` rounded icon:
/// quiet muted ghost icon at rest, smoothly elevating into a soft-danger pill on hover.
class _InventoryRowDeleteButton extends StatefulWidget {
  const _InventoryRowDeleteButton({
    required this.onTap,
    this.rowHovered = false,
  });

  final VoidCallback onTap;
  final bool rowHovered;

  @override
  State<_InventoryRowDeleteButton> createState() => _InventoryRowDeleteButtonState();
}

class _InventoryRowDeleteButtonState extends State<_InventoryRowDeleteButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final bg = _hovered
        ? c.dangerBg
        : (widget.rowHovered ? c.danger.withValues(alpha: 0.08) : Colors.transparent);
    final border = _hovered
        ? c.danger.withValues(alpha: 0.42)
        : (widget.rowHovered ? c.danger.withValues(alpha: 0.18) : Colors.transparent);
    final iconColor = _hovered
        ? c.danger
        : (widget.rowHovered ? c.danger.withValues(alpha: 0.82) : c.textMuted.withValues(alpha: 0.65));

    return Tooltip(
      message: 'Remove medicine from inventory',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            splashColor: c.danger.withValues(alpha: 0.14),
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border, width: 1),
              ),
              child: AnimatedScale(
                duration: const Duration(milliseconds: 140),
                scale: _hovered ? 1.08 : 1.0,
                child: Icon(GIcons.delete, size: 16, color: iconColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


/// Dialog shell of `lib/pages/office/offboard_dialog.dart`: icon tile + title +
/// subtitle + close in a bordered header, scrolling body, bordered footer with
/// the buttons at the end. Colours come from the active theme only.
class _InvDialogShell extends StatelessWidget {
  final IconData icon;
  final Color? tone;
  final String title;
  final Widget body;
  final List<Widget> actions;
  final double maxWidth;
  final bool showClose;

  const _InvDialogShell({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.tone,
    this.maxWidth = 520,
    this.showClose = true,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final t = tone ?? c.brand;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.border)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: t.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: t, size: 18),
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
                      ],
                    ),
                  ),
                  if (showClose)
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(GIcons.close, color: c.textSecondary),
                    ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: c.textPrimary),
                  child: body,
                ),
              ),
            ),
            if (actions.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.border)),
                ),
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
