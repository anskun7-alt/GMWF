// lib/pages/donations/donations_dashboard.dart
//
// Donations ledger (first tab of the Donations screen).
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// slim stat strip (overview figures), a work card whose toolbar holds the old
// quick-filter pills as tabs with counts, search, Show / hide filters
// (OfficeErpPickFilter: status, category, collector), Filters / Sort and the
// overview actions; a dense sortable OfficeErpTable instead of the card feed;
// the donation record opens in a right-hand OfficeErpDetailPanel (bottom sheet
// on narrow screens). The Donations screen around it draws the page header.
// Data, filtering rules, export / import and sync are unchanged.
// Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_loading.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/foundation.dart' show listEquals, kIsWeb;
import 'package:cloud_firestore/cloud_firestore.dart';

import 'package:intl/intl.dart';
import 'package:excel/excel.dart' hide Border;
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'donations_shared.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'widgets/transaction_card.dart';
import '../../models/donation_models.dart';
import '../../services/donations_local_storage.dart';
import '../../services/local_storage_service.dart';
import '../../services/branch_lock.dart';
import 'package:file_picker/file_picker.dart';
import '../../services/sync_service.dart';
import 'widgets/dashboard_premium_overview.dart';
import 'widgets/dashboard_analytics_panel.dart';
import 'widgets/dashboard_empty_state.dart';
import 'donation_pagination_provider.dart';

class DashboardTab extends ConsumerStatefulWidget {
  final String branchId;
  final String username;
  final String branchName;
  final String userId;
  final dynamic col;
  final String today;
  final UserRole role;
  final Future<String> Function() nextReceiptNumber;
  final DonationCategory selectedCategory;
  final ValueChanged<DonationCategory> onCatChanged;
  final VoidCallback onAddTap;
  final Function(double total, double received, double pending, int count)? onStatsChanged;
  final VoidCallback? onSyncTap;
  final bool isSyncing;

  const DashboardTab({
    super.key,
    required this.branchId,
    required this.username,
    required this.branchName,
    required this.userId,
    required this.col,
    required this.today,
    required this.role,
    required this.nextReceiptNumber,
    required this.selectedCategory,
    required this.onCatChanged,
    required this.onAddTap,
    this.onStatsChanged,
    this.onSyncTap,
    this.isSyncing = false,
  });

  @override
  ConsumerState<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends ConsumerState<DashboardTab> {
  GmwfSubCategory? _selectedGmwfSub;
  DonationSubtype? _selectedSubtype;

  DateTime? _startDate;
  DateTime? _endDate;
  String _statusFilter = 'All';
  final TextEditingController _searchCtrl = TextEditingController();

  // Advanced filters
  String _paymentMethodFilter = 'All';
  String _entryTypeFilter = 'All';
  double? _minAmount;
  double? _maxAmount;

  // Sort mode: newestFirst (default), oldestFirst, highestAmount, lowestAmount
  String _sortMode = 'newestFirst';


  List<DonationRecord> _currentDonations = [];
  Timer? _searchDebounce;

  // ── Valid items for each dropdown ──────────────────────────────────────────
  static const _statusItems = ['All', 'Pending', 'Received'];
  static const _paymentItems = ['All', 'Cash', 'Bank Transfer', 'Cheque', 'Online'];

  @override
  void initState() {
    super.initState();
    _searchCtrl.addListener(_onSearchChanged);
    DonationsLocalStorage.downloadAllDonations(widget.branchId);
    // Provider will handle data loading; no need for _initStream()
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        // Local-only filtering already happens in _applyFilters() via setState.
        // No need to hit Firestore again for a text search — just rebuild.
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(DashboardTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId) {
      DonationsLocalStorage.downloadAllDonations(widget.branchId);
    }
    if (oldWidget.branchId != widget.branchId) {
      // Only re-fetch from the provider (Firestore) when the branch actually
      // changes. Category/role changes are filtered locally in _applyFilters(),
      // so they must NOT trigger a Firestore refresh.
      ref.refresh(donationPaginationFamily(DonationFetchConfig(branchId: widget.branchId)));
    }
  }

  void _initStream() {
    // Legacy stream logic removed.
    ref.refresh(donationPaginationFamily(DonationFetchConfig(branchId: widget.branchId)));
  }

  bool _isLocalSyncing = false;

  Future<void> _performLocalSync() async {
    if (_isLocalSyncing) return;
    setState(() => _isLocalSyncing = true);
    try {
      try {
        SyncService().triggerUpload();
      } catch (e) {
        debugPrint('[DashboardTab] triggerUpload error: $e');
      }

      final isHQOrAdmin = widget.role.canSeeAllBranches ||
          widget.role == UserRole.hqManager ||
          widget.role == UserRole.chairman ||
          widget.role == UserRole.manager;

      int count = 0;
      if (isHQOrAdmin) {
        count = await DonationsLocalStorage.downloadAllDonations(
          widget.branchId,
          force: true,
          allTime: true,
        );
        await DonationsLocalStorage.downloadDonors(widget.branchId, force: true);
      } else {
        count = await DonationsLocalStorage.downloadUserDonations(
          branchId: widget.branchId,
          username: widget.username,
          userId: widget.userId,
        );
      }

      ref.refresh(donationPaginationFamily(DonationFetchConfig(branchId: widget.branchId)));

      if (mounted) {
        final msg = isHQOrAdmin
            ? 'Sync Complete: $count donations saved permanently to local storage.'
            : 'Sync Complete: $count of your collected donations saved locally.';
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Row(
              children: [
                Icon(Icons.check_circle_rounded, color: context.comfort.onBrand, size: 18),
                const SizedBox(width: 8),
                Expanded(child: Text(msg)),
              ],
            ),
            backgroundColor: context.comfort.success,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Sync error: $e'),
            backgroundColor: context.comfort.danger,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLocalSyncing = false);
    }
  }

  /// Apply all active client-side filters to the raw donation list.
  // The filtered + sorted list is cached: every rebuild (scroll, hover, a
  // parent tick) used to re-filter and re-sort every donation.
  List<DonationRecord>? _filteredCache;
  Object? _filteredFor;

  List<DonationRecord> _applyFilters(List<DonationRecord> raw) {
    final key = Object.hashAll([
      identityHashCode(raw), raw.length, identityHashCode(widget),
      _searchCtrl.text, _startDate, _endDate, _statusFilter, _selectedGmwfSub, _selectedSubtype,
      _paymentMethodFilter, _entryTypeFilter, _minAmount, _maxAmount, _sortMode,
    ]);
    if (_filteredCache != null && _filteredFor == key) return _filteredCache!;
    _filteredFor = key;
    return _filteredCache = _applyFiltersUncached(raw);
  }

  (double, double, double, int)? _lastStats;

  List<DonationRecord> _applyFiltersUncached(List<DonationRecord> raw) {
    final q = _searchCtrl.text.toLowerCase();
    // Non-HQ users only ever see their own branch (BranchLock), even when 'all' is passed in.
    final scopedBranch = BranchLock.scopeBranch(widget.branchId);
    return raw.where((d) {
      // Branch scoping: when a specific branch is selected, strictly exclude other branches
      if (scopedBranch != 'all' && scopedBranch.isNotEmpty) {
        final target = LocalStorageService.sanitizeBranchId(scopedBranch, fallback: scopedBranch.toLowerCase().trim());
        final bId = d.branchId.toLowerCase().trim();
        final bName = d.branchName.toLowerCase().trim();

        if (bId.isNotEmpty && bId != target && bId != 'all') {
          return false;
        }
        if (bName.isNotEmpty && bName != target && bName != 'all' && !bName.contains(target)) {
          if (target == 'gujrat' && (bName.contains('karachi') || bName.contains('dasterkhwaan'))) {
            return false;
          }
        }
        final rNo = d.receiptNo.toLowerCase();
        if (target == 'gujrat' && (rNo.contains('-khi-') || rNo.contains('_khi_'))) {
          return false;
        }
        if (target == 'karachi' && (rNo.contains('-grt-') || rNo.contains('-gjt-') || rNo.contains('_grt_'))) {
          return false;
        }
      }

      // date range
      if (_startDate != null || _endDate != null) {
        final date = DateTime.tryParse(d.date) ?? DateTime.now();
        final dateOnly = DateTime(date.year, date.month, date.day);
        if (_startDate != null) {
          final start = DateTime(_startDate!.year, _startDate!.month, _startDate!.day);
          if (dateOnly.isBefore(start)) return false;
        }
        if (_endDate != null) {
          final end = DateTime(_endDate!.year, _endDate!.month, _endDate!.day);
          if (dateOnly.isAfter(end)) return false;
        }
      }
      // sync-deleted
      if (d.syncStatus == 'deleted') return false;
      // status
      if (_statusFilter != 'All' && d.status.toLowerCase() != _statusFilter.toLowerCase()) {
        return false;
      }
      // category
      if (widget.selectedCategory != DonationCategory.all &&
          d.categoryId != widget.selectedCategory.name) return false;
      // gmwf sub-category
      if (_selectedGmwfSub != null && d.gmwfSubCategoryId != _selectedGmwfSub!.name) return false;
      // subtype
      if (_selectedSubtype != null && d.subtypeId != _selectedSubtype!.name) return false;
      // search
      if (q.isNotEmpty) {
        final donorMatch = d.donorName.toLowerCase().contains(q);
        final receiptMatch = d.receiptNo.toLowerCase().contains(q);
        final goodsMatch = d.goodsItem?.toLowerCase().contains(q) ?? false;
        if (!donorMatch && !receiptMatch && !goodsMatch) return false;
      }
      // payment method
      if (_paymentMethodFilter != 'All' && d.paymentMethod != _paymentMethodFilter) return false;
      // entry type
      if (_entryTypeFilter != 'All') {
        if (d.isGoods != (_entryTypeFilter == 'Goods Only')) return false;
      }
      // amount range
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      if (_minAmount != null && amt < _minAmount!) return false;
      if (_maxAmount != null && amt > _maxAmount!) return false;
      // role-based visibility
      if (widget.role.canSeeAllBranches || widget.role == UserRole.chairman || widget.role == UserRole.hqManager || widget.role == UserRole.manager) return true;
      final matchesUser = (widget.userId.isNotEmpty && d.collectorId == widget.userId) ||
          (widget.username.isNotEmpty && d.recordedBy.toLowerCase().trim() == widget.username.toLowerCase().trim());
      if (matchesUser) return true;
      if (widget.role == UserRole.officeBoy && (d.collectorId == null || d.collectorId!.isEmpty)) {
        return true;
      }
      return false;
    }).toList()
      ..sort((a, b) {
        switch (_sortMode) {
          case 'oldestFirst':
            final c = a.date.compareTo(b.date);
            return c != 0 ? c : a.localId.compareTo(b.localId);
          case 'highestAmount':
            final amtA = a.amount > 0 ? a.amount : (a.probableAmount ?? 0.0);
            final amtB = b.amount > 0 ? b.amount : (b.probableAmount ?? 0.0);
            return amtB.compareTo(amtA);
          case 'lowestAmount':
            final amtA2 = a.amount > 0 ? a.amount : (a.probableAmount ?? 0.0);
            final amtB2 = b.amount > 0 ? b.amount : (b.probableAmount ?? 0.0);
            return amtA2.compareTo(amtB2);
          case 'newestFirst':
          default:
            final c = b.date.compareTo(a.date);
            return c != 0 ? c : b.localId.compareTo(a.localId);
        }
      });
  }

  // ── Show / hide filters (OfficeErpPickFilter; remembered on this PC) ──────
  static const _pickStatusKey = 'donations_status';
  static const _pickCategoryKey = 'donations_category';
  static const _pickCollectorKey = 'donations_collector';
  Set<String> _hiddenStatus = OfficeErpPickFilter.loadHidden(_pickStatusKey);
  Set<String> _hiddenCategory = OfficeErpPickFilter.loadHidden(_pickCategoryKey);
  Set<String> _hiddenCollector = OfficeErpPickFilter.loadHidden(_pickCollectorKey);

  static String _statusKey(DonationRecord d) => d.status.toLowerCase().trim();
  static String _categoryKey(DonationRecord d) => d.categoryId.toLowerCase().trim();
  static String _collectorKey(DonationRecord d) => d.recordedBy.trim().isEmpty ? '(unknown)' : d.recordedBy.trim();

  static String _categoryName(String id) {
    switch (id) {
      case 'gmwf':
        return 'GMWF';
      case 'jamia':
        return 'Jamia / Masjid';
      default:
        if (id.isEmpty) return '(none)';
        return id[0].toUpperCase() + id.substring(1);
    }
  }

  static String _statusName(String id) {
    if (id.isEmpty) return '(none)';
    return id[0].toUpperCase() + id.substring(1);
  }

  bool get _anyHidden => _hiddenStatus.isNotEmpty || _hiddenCategory.isNotEmpty || _hiddenCollector.isNotEmpty;

  List<DonationRecord>? _shownCache;
  Object? _shownFor;

  /// The filtered list minus the values hidden with the Show / hide filters.
  /// When nothing is hidden this is the filtered list itself (unchanged).
  List<DonationRecord> _applyPickFilters(List<DonationRecord> list) {
    if (!_anyHidden) return list;
    final key = Object.hashAll([
      identityHashCode(list), list.length,
      (_hiddenStatus.toList()..sort()).join('|'),
      (_hiddenCategory.toList()..sort()).join('|'),
      (_hiddenCollector.toList()..sort()).join('|'),
    ]);
    if (_shownCache != null && _shownFor == key) return _shownCache!;
    _shownFor = key;
    return _shownCache = [
      for (final d in list)
        if (!_hiddenStatus.contains(_statusKey(d)) &&
            !_hiddenCategory.contains(_categoryKey(d)) &&
            !_hiddenCollector.contains(_collectorKey(d)))
          d,
    ];
  }

  String? _selectedKey;
  static String _rowKey(DonationRecord d) => '${d.hiveKey}|${d.localId}|${d.receiptNo}';

  DonationFetchConfig get _fetchConfig => DonationFetchConfig(branchId: widget.branchId);

  @override
  Widget build(BuildContext context) {
    // ConsumerStatefulWidget already provides `ref` — no nested Consumer needed.
    final donationState = ref.watch(donationPaginationFamily(_fetchConfig));

    final overview = DashboardPremiumOverview(
      currentDonations: _currentDonations,
      branchName: widget.branchName,
      branchId: widget.branchId,
      role: widget.role,
      onAddTap: widget.onAddTap,
      onExportTap: () => _showExportDialog(context, 'EXCEL'),
      onSummaryTap: _showAnalyticsDialog,
      isAnalyticsActive: false,
      onImportTap: _importDonations,
      onSyncTap: widget.onSyncTap ?? _performLocalSync,
      isSyncing: widget.isSyncing || _isLocalSyncing,
      showActions: false,
    );

    final Widget body = donationState.when(
      data: (rawDonations) {
        final filtered = _applyFilters(rawDonations);
        final donations = _applyPickFilters(filtered);

        // Update stats after frame to avoid setState-during-build.
        // IMPORTANT: only setState when the computed list actually
        // changed — otherwise this runs every single frame forever
        // (setState → rebuild → postFrameCallback → setState → ...).
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;

          final changed = donations.length != _currentDonations.length ||
              !listEquals(donations, _currentDonations);

          if (changed) {
            debugPrint('[Dashboard] raw=${rawDonations.length}, filtered=${donations.length}, _currentDonations=${_currentDonations.length}');
            setState(() {
              _currentDonations = donations;
            });
          }

          double total = 0, received = 0, pending = 0;
          for (final d in donations) {
            final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
            total += amt;
            if (d.status == DonationStatus.received) {
              received += amt;
            } else {
              pending += amt;
            }
          }
          // Tell the parent only when the totals change (it rebuilds on each call).
          final stats = (total, received, pending, donations.length);
          if (stats != _lastStats) {
            _lastStats = stats;
            widget.onStatsChanged?.call(total, received, pending, donations.length);
          }
        });

        return _ledger(context, overview, filtered, donations);
      },
      loading: () => const OfficeErpCard(
        child: GmwfLoading(message: 'Loading donations…', detail: 'Reading the donations saved on this PC, then the latest from the cloud.'),
      ),
      error: (err, _) => _errorNotice(context, err),
    );

    return OfficeErpOuterHeader(
      child: OfficeErpPage(
        title: 'Donations Ledger',
        stats: overview,
        child: body,
      ),
    );
  }

  Widget _errorNotice(BuildContext context, Object err) {
    final c = context.comfort;
    final isIndexError = err.toString().contains('index') || err.toString().contains('failed-precondition');
    return Align(
      alignment: AlignmentDirectional.topStart,
      child: Container(
        padding: const EdgeInsets.all(Gsp.sp4),
        decoration: BoxDecoration(
          color: c.warning.withValues(alpha: 0.10),
          borderRadius: OfficeErp.radius,
          border: Border.all(color: c.warning.withValues(alpha: 0.35)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(isIndexError ? Icons.sync_problem_rounded : Icons.cloud_off_rounded, color: c.warning, size: 20),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Text(
                    isIndexError ? 'Consolidated Cloud Index Synchronizing' : 'Cloud Sync Notice',
                    style: GText.body2Bold(c.textPrimary),
                  ),
                ),
              ],
            ),
            const SizedBox(height: Gsp.sp2),
            Text(
              isIndexError
                  ? 'The multi-branch consolidated query index is being established in Firebase. Local offline donations are displayed safely.'
                  : 'Unable to connect to cloud database: $err. Showing local offline data.',
              style: GText.body2(c.textSecondary),
            ),
            const SizedBox(height: Gsp.sp3),
            OutlinedButton.icon(
              onPressed: () {
                ref.read(donationPaginationFamily(_fetchConfig).notifier).loadAllPages();
              },
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Retry Connection'),
            ),
          ],
        ),
      ),
    );
  }

  /// Toolbar + table + record panel. [filtered] is before the Show / hide
  /// filters (their options and counts), [donations] is what the table shows.
  Widget _ledger(BuildContext context, DashboardPremiumOverview overview, List<DonationRecord> filtered, List<DonationRecord> donations) {
    final wide = OfficeErp.wide(context);

    DonationRecord? selected;
    if (_selectedKey != null) {
      for (final d in donations) {
        if (_rowKey(d) == _selectedKey) {
          selected = d;
          break;
        }
      }
    }

    final table = OfficeErpTable<DonationRecord>(
      rows: donations,
      rowKey: _rowKey,
      selectedKey: selected == null ? null : _rowKey(selected),
      minWidth: 760,
      pageSizes: const [50, 100, 200],
      empty: DashboardEmptyState(
        selectedCategory: widget.selectedCategory,
        selectedSubtype: _selectedSubtype,
        selectedGmwfSub: _selectedGmwfSub,
        isSearchActive: _searchCtrl.text.isNotEmpty,
        paymentMethodFilter: _paymentMethodFilter,
        minAmount: _minAmount,
        maxAmount: _maxAmount,
        otherFiltersActive: _anyHidden || _statusFilter != 'All' || _startDate != null || _entryTypeFilter != 'All',
        onClearFilters: () {
          setState(() {
            _selectedGmwfSub = null;
            _selectedSubtype = null;
            _searchCtrl.clear();
            _paymentMethodFilter = 'All';
            _entryTypeFilter = 'All';
            _minAmount = null;
            _maxAmount = null;
            _startDate = null;
            _endDate = null;
          });
          widget.onCatChanged(DonationCategory.all);
        },
        onAddTap: widget.onAddTap,
      ),
      onRowTap: (d) {
        if (wide) {
          setState(() => _selectedKey = _rowKey(d) == _selectedKey ? null : _rowKey(d));
        } else {
          OfficeErp.showDetail(context, (sheetCtx) => DonationDetailPanel(
                donation: d,
                currentUserRole: widget.role,
                currentUsername: widget.username,
                onClose: () => Navigator.pop(sheetCtx),
              ));
        }
      },
      columns: _columns(context),
    );

    final card = OfficeErpCard(
      toolbar: _buildSearchAndFilterBar(overview, filtered),
      child: table,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.branchId == 'all' && BranchLock.showAllBranchesOption()) _buildBranchSummary(),
        Expanded(
          child: OfficeErpMasterDetail(
            master: card,
            detail: (wide && selected != null)
                ? DonationDetailPanel(
                    key: ValueKey(_rowKey(selected)),
                    donation: selected,
                    currentUserRole: widget.role,
                    currentUsername: widget.username,
                    onClose: () => setState(() => _selectedKey = null),
                  )
                : null,
          ),
        ),
      ],
    );
  }

  List<OfficeErpColumn<DonationRecord>> _columns(BuildContext context) {
    final c = context.comfort;
    final fmt = NumberFormat('#,##0');
    double amountOf(DonationRecord d) => d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
    return [
      OfficeErpColumn(
        label: 'Date',
        width: 104,
        sortValue: (d) => donationDisplayDate(d).millisecondsSinceEpoch,
        cell: (d) {
          final dt = donationDisplayDate(d);
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(DateFormat('dd-MM-yyyy').format(dt), maxLines: 1, style: GText.body2(c.textPrimary)),
            Text(DateFormat('hh:mm a').format(dt), maxLines: 1, style: GText.caption(c.textMuted)),
          ]);
        },
      ),
      OfficeErpColumn(
        label: 'Receipt #',
        width: 128,
        sortValue: (d) => cleanReceiptNumber(d.receiptNo).toLowerCase(),
        cell: (d) => OfficeErpCell.mono(context, cleanReceiptNumber(d.receiptNo)),
      ),
      OfficeErpColumn(
        label: 'Donor',
        flex: 4,
        sortValue: (d) => d.donorName.toLowerCase(),
        cell: (d) => Row(children: [
          Flexible(child: OfficeErpCell.primary(context, d.donorName, sub: d.phone)),
          if (d.isEdited)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: Gsp.sp1),
              child: Tooltip(message: 'Edited', child: Icon(Icons.edit_rounded, size: 13, color: c.warning)),
            ),
        ]),
      ),
      OfficeErpColumn(
        label: 'Category',
        flex: 3,
        sortValue: (d) => donationCategoryLabel(d),
        cell: (d) => OfficeErpCell.text(context, donationCategoryLabel(d)),
      ),
      OfficeErpColumn(
        label: 'Amount',
        flex: 2,
        numeric: true,
        sortValue: amountOf,
        cell: (d) => d.isGoods
            ? OfficeErpCell.text(context, d.goodsItem ?? 'Goods')
            : OfficeErpCell.mono(context, 'PKR ${fmt.format(d.amount)}'),
      ),
      OfficeErpColumn(
        label: 'Method',
        flex: 2,
        hideBelow: 900,
        sortValue: (d) => (d.isGoods ? 'Goods' : d.paymentMethod).toLowerCase(),
        cell: (d) => OfficeErpCell.text(context, d.isGoods ? 'Goods' : d.paymentMethod, muted: true),
      ),
      OfficeErpColumn(
        label: 'Status',
        width: 112,
        sortValue: (d) => (d.isGoods ? DonationStatus.received : d.status),
        cell: (d) => donationStatusChip(context, d),
      ),
      OfficeErpColumn(
        label: 'Branch',
        flex: 2,
        hideBelow: 1050,
        sortValue: (d) => (d.branchName.isNotEmpty ? d.branchName : d.branchId).toLowerCase(),
        cell: (d) => OfficeErpCell.text(context, d.branchName.isNotEmpty ? d.branchName : d.branchId, muted: true),
      ),
      OfficeErpColumn(
        label: 'Collected by',
        flex: 2,
        hideBelow: 1200,
        sortValue: (d) => d.recordedBy.toLowerCase(),
        cell: (d) => OfficeErpCell.text(context, d.recordedBy, muted: true),
      ),
    ];
  }

  void _showAnalyticsDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AnalyticsInsightsDialog(
        currentDonations: _currentDonations,
        branchName: widget.branchName,
        role: widget.role,
      ),
    );
  }

  // ════════════════════════════════════════════════════════════════════════════
  // REDESIGNED EXPORT DIALOG — Excel + PDF side by side
  // ════════════════════════════════════════════════════════════════════════════

  void _showExportDialog(BuildContext context, String type) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: _ExportDialog(
          initialType: type,
          onExport: (selectedType, donations) {
            Navigator.pop(ctx);
            _runExport(selectedType, donations);
          },
          currentDonations: _currentDonations,
        ),
      ),
    );
  }

  void _runExport(String type, List<DonationRecord> list) {
    if (list.isEmpty) {
      AppToast.showSnackBar(context, 
          const SnackBar(content: Text('No data found for the selected range')));
      return;
    }
    if (type == 'EXCEL') {
      _exportToExcel(list);
    } else {
      downloadTransactionsLedgerPdf(list, widget.branchName, context);
    }
  }

  Future<void> _exportToExcel(List<DonationRecord> donations) async {
    final excel = Excel.createExcel();
    final sheet = excel['Donations'];
    excel.delete('Sheet1');

    sheet.appendRow([
      TextCellValue('Date'),
      TextCellValue('Receipt #'),
      TextCellValue('Donor'),
      TextCellValue('Category'),
      TextCellValue('Program'),
      TextCellValue('Type'),
      TextCellValue('Amount'),
      TextCellValue('Method'),
      TextCellValue('Recorded By'),
      TextCellValue('Branch'),
    ]);

    for (var d in donations) {
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      final String cat = d.categoryId;
      final String prog = d.gmwfSubCategoryId ?? '';
      final String sub = d.subtypeId ?? '';
      final bool isGoods = d.isGoods;

      final String finalProgram = (cat.toUpperCase() == 'JAMIA') ? '' : prog;
      final String finalType =
          (cat.toUpperCase() == 'JAMIA') ? sub : (isGoods ? (d.goodsItem ?? '') : sub);
      final String finalMethod = isGoods ? 'GOODS' : d.paymentMethod;

      sheet.appendRow([
        TextCellValue(d.date),
        TextCellValue(d.receiptNo),
        TextCellValue(d.donorName),
        TextCellValue(cat.toUpperCase()),
        TextCellValue(finalProgram),
        TextCellValue(finalType),
        DoubleCellValue(amt),
        TextCellValue(finalMethod),
        TextCellValue(d.recordedBy),
        TextCellValue(d.branchName),
      ]);
    }

    final bytes = excel.encode();
    if (bytes == null) return;

    final String? outputFile = await FilePicker.platform.saveFile(
      dialogTitle: 'Save Excel Report',
      // Android, iOS and web require the bytes and write the file themselves.
      bytes: Uint8List.fromList(bytes),
      fileName:
          'GMWF_Donations_${DateFormat('yyyyMMdd').format(DateTime.now())}.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );

    if (outputFile != null) {
      final file = File(outputFile);
      if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) await file.writeAsBytes(bytes);
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
            content: Text('Report saved to: $outputFile'),
            backgroundColor: context.comfort.success));
      }
    }
  }

  Future<void> _importDonations() async {
    // Pick JSON or Excel file
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: 'Select Donations File (JSON or XLSX)',
      type: FileType.custom,
      allowedExtensions: ['json', 'xlsx'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;

    final fileObj = result.files.first;
    final extension = fileObj.extension?.toLowerCase();

    List<Map<String, dynamic>> recordsList = [];

    if (extension == 'json') {
      try {
        final path = fileObj.path;
        String jsonContent;
        if (fileObj.bytes != null) {
          jsonContent = utf8.decode(fileObj.bytes!);
        } else if (path != null) {
          final file = File(path);
          jsonContent = await file.readAsString();
        } else {
          throw Exception('No file data available');
        }
        final decoded = json.decode(jsonContent);
        if (decoded is List) {
          recordsList = decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        } else {
          throw Exception('JSON file is not a list of donation records');
        }
      } catch (e) {
        if (mounted) {
          AppToast.showSnackBar(context, SnackBar(
            content: Text('Invalid JSON file format: $e'),
            backgroundColor: context.comfort.danger,
          ));
        }
        return;
      }
    } else if (extension == 'xlsx') {
      try {
        Uint8List? bytes = fileObj.bytes;
        final path = fileObj.path;
        if (bytes == null && path != null) {
          bytes = await File(path).readAsBytes();
        }
        if (bytes == null) {
          throw Exception('Could not read Excel file data');
        }

        final excel = Excel.decodeBytes(_sanitizeExcelBytes(bytes));

        // Step 1: Scan for duplicate receipts across all sheets
        final Map<String, int> receiptCounts = {};
        for (final sheetName in excel.tables.keys) {
          final sheet = excel.tables[sheetName]!;
          List<dynamic>? headers;
          int firstRowIdx = -1;
          for (int rIdx = 0; rIdx < sheet.rows.length; rIdx++) {
            final row = sheet.rows[rIdx];
            if (row.any((cell) => cell != null && cell.value != null)) {
              headers = row.map((cell) => cell?.value).toList();
              firstRowIdx = rIdx;
              break;
            }
          }
          if (headers == null || firstRowIdx == -1) continue;

          int receiptIdx = -1;
          for (int idx = 0; idx < headers.length; idx++) {
            final h = headers[idx];
            if (h != null) {
              final hStr = h.toString().toLowerCase();
              if ((hStr.contains('receipt') || hStr.contains('reciept')) && !hStr.contains('deposit')) {
                receiptIdx = idx;
                break;
              }
            }
          }
          if (receiptIdx == -1) {
            receiptIdx = 1;
          }

          for (int rIdx = firstRowIdx + 1; rIdx < sheet.rows.length; rIdx++) {
            final row = sheet.rows[rIdx];

            bool otherFieldsPopulatedScan = false;
            for (int i = 0; i < row.length; i++) {
              if (i != receiptIdx && row[i] != null && row[i]!.value != null) {
                if (row[i]!.value.toString().trim().isNotEmpty) {
                  otherFieldsPopulatedScan = true;
                  break;
                }
              }
            }
            if (!otherFieldsPopulatedScan) continue;

            if (receiptIdx < row.length) {
              final receiptVal = row[receiptIdx]?.value;
              final cleanRc = _cleanReceiptForParsing(receiptVal);
              if (cleanRc.isNotEmpty) {
                receiptCounts[cleanRc] = (receiptCounts[cleanRc] ?? 0) + 1;
              }
            }
          }
        }

        final Set<String> duplicateReceipts = receiptCounts.entries
            .where((e) => e.value > 1)
            .map((e) => e.key)
            .toSet();

        // Step 2: Parse rows and construct donation records
        final Map<String, int> receiptOccurrences = {};

        for (final sheetName in excel.tables.keys) {
          final sheet = excel.tables[sheetName]!;
          List<dynamic>? headers;
          int firstRowIdx = -1;
          for (int rIdx = 0; rIdx < sheet.rows.length; rIdx++) {
            final row = sheet.rows[rIdx];
            if (row.any((cell) => cell != null && cell.value != null)) {
              headers = row.map((cell) => cell?.value).toList();
              firstRowIdx = rIdx;
              break;
            }
          }
          if (headers == null || firstRowIdx == -1) continue;

          final sheetNameUpper = sheetName.toUpperCase();
          final String categoryId = sheetName.toLowerCase().contains('masjid') ? 'jamia' : 'gmwf';

          int dateIdx = 0;
          int receiptIdx = 1;
          int amountIdx = 2;

          int nameIdx = -1;
          int cellIdx = -1;
          int receivedByIdx = -1;
          int categoryColIdx = -1;
          int subCategoryColIdx = -1;
          int statusColIdx = -1;
          List<int> onlineFallbackCols = [];

          for (int idx = 0; idx < headers.length; idx++) {
            final h = headers[idx]?.toString().toLowerCase().trim() ?? '';
            if (h.isEmpty) continue;

            if (h == 'date' || h == 'day') {
              dateIdx = idx;
            } else if ((h.contains('receipt') || h.contains('reciept')) && !h.contains('deposit')) {
              receiptIdx = idx;
            } else if (h == 'amount' || h == 'ammount') {
              amountIdx = idx;
            } else if (h.contains('donor') || h.contains('donner') || h == 'name') {
              if (h.contains('cell') || h.contains('phone') || h.contains('mobile') || h.contains('num')) {
                cellIdx = idx;
              } else {
                nameIdx = idx;
              }
            } else if (h.contains('received') || h.contains('collector') || h.contains('by') || h.contains('recorded')) {
              receivedByIdx = idx;
            } else if (h.contains('category') || h == 'type' || h == 'sector' || h == 'account') {
              categoryColIdx = idx;
            } else if (h.contains('sub') || h.contains('program') || h.contains('head') || h.contains('purpose') || h.contains('project') || h.contains('detail')) {
              subCategoryColIdx = idx;
            } else if (h.contains('status')) {
              statusColIdx = idx;
            }
          }

          // Fallbacks in case headers aren't detected
          if (nameIdx == -1 && headers.length > 3) nameIdx = 3;
          if (cellIdx == -1 && headers.length > 4) cellIdx = 4;
          if (receivedByIdx == -1 && headers.length > 5) receivedByIdx = 5;

          if (sheetNameUpper == 'GMWF-25') {
            onlineFallbackCols = [6, 7];
          }

          String currentDate = "2024-09-29";

          for (int rIdx = firstRowIdx + 1; rIdx < sheet.rows.length; rIdx++) {
            final row = sheet.rows[rIdx];

            // Skip completely blank rows
            final int maxColToCheck = receivedByIdx != -1 ? receivedByIdx + 1 : 4;
            bool otherFieldsPopulated = false;
            final int limit = row.length < maxColToCheck ? row.length : maxColToCheck;
            for (int colI = 0; colI < limit; colI++) {
              if (colI != receiptIdx && colI < row.length && row[colI] != null && row[colI]!.value != null) {
                if (row[colI]!.value.toString().trim().isNotEmpty) {
                  otherFieldsPopulated = true;
                  break;
                }
              }
            }
            if (!otherFieldsPopulated && sheetNameUpper == 'GMWF-25') {
              for (final colI in onlineFallbackCols) {
                if (colI < row.length && row[colI] != null && row[colI]!.value != null) {
                  final val = row[colI]!.value;
                  if (val is! DateCellValue && val is! DateTimeCellValue) {
                    if (val.toString().trim().isNotEmpty) {
                      otherFieldsPopulated = true;
                      break;
                    }
                  }
                }
              }
            }
            if (!otherFieldsPopulated) {
              continue;
            }

            final receiptVal = receiptIdx < row.length ? row[receiptIdx]?.value : null;
            final cleanRc = _cleanReceiptForParsing(receiptVal);

            // Date propagation
            final dateVal = dateIdx < row.length ? row[dateIdx]?.value : null;
            currentDate = _parseDateVal(dateVal, currentDate, sheetName);

            // Duplicate receipt suffixing
            String receiptNo = cleanRc;
            if (duplicateReceipts.contains(cleanRc)) {
              receiptOccurrences[cleanRc] = (receiptOccurrences[cleanRc] ?? 0) + 1;
              final occNum = receiptOccurrences[cleanRc]!;
              final suffix = (occNum == 1) ? "-a" : "-b";
              receiptNo = "$cleanRc$suffix";
            }

            // Read donor name, cell, and received_by
            final nameVal = nameIdx != -1 && nameIdx < row.length ? row[nameIdx]?.value : null;
            final donorName = nameVal != null ? nameVal.toString().trim() : "";

            final cellVal = cellIdx != -1 && cellIdx < row.length ? row[cellIdx]?.value : null;
            final cell = cellVal != null ? cellVal.toString().trim() : "";

            final recVal = receivedByIdx != -1 && receivedByIdx < row.length ? row[receivedByIdx]?.value : null;
            final receivedBy = recVal != null ? recVal.toString().trim() : "Excel Import";

            // Online Donation Name Extraction
            String parsedDonorName = donorName;
            final nameCleanUpper = donorName.toUpperCase().trim();
            if (nameCleanUpper.startsWith('ONLINE') || nameCleanUpper.startsWith('EASYPAISA') || nameCleanUpper.startsWith('JAZZCASH')) {
              // Try to find text in parentheses
              final parenMatch = RegExp(r'\(([^)]+)\)').firstMatch(donorName);
              if (parenMatch != null) {
                parsedDonorName = parenMatch.group(1)!.trim();
              } else {
                // Try to split by dash/hyphen or colon
                final parts = donorName.split(RegExp(r'[-–—:]'));
                if (parts.length > 1 && parts.last.trim().isNotEmpty) {
                  parsedDonorName = parts.last.trim();
                }
              }
            }

            // Check if cancelled
            bool isCancelled = false;
            if (donorName.toLowerCase().contains("cancel")) {
              isCancelled = true;
            }
            final rawAmount = amountIdx < row.length ? row[amountIdx]?.value : null;
            if (rawAmount != null && rawAmount.toString().toLowerCase().contains("cancel")) {
              isCancelled = true;
            }

            double amountVal = 0.0;
            String entryType = "cash";
            String? goodsItem;
            String paymentMethod = "Cash";
            bool onlineFallbackUsed = false;

            if (isCancelled) {
              amountVal = 0.0;
            } else {
              const goodsKeywords = ['pcs', 'kg', 'roti', 'quran'];
              final nameIsGoods = goodsKeywords.any((term) => donorName.toLowerCase().contains(term));

              final amt2 = _parseAmountStr(rawAmount);
              if (amt2 != null && amt2 > 0) {
                final amtIsGoods = goodsKeywords.any((term) => rawAmount.toString().toLowerCase().contains(term));
                if (nameIsGoods || amtIsGoods) {
                  entryType = 'goods';
                  goodsItem = donorName.isNotEmpty ? donorName : rawAmount.toString();
                  amountVal = amt2;
                  paymentMethod = 'Goods';
                } else {
                  amountVal = amt2;
                }
              } else {
                if (nameIsGoods) {
                  entryType = 'goods';
                  goodsItem = donorName;
                  amountVal = 0.0;
                  paymentMethod = 'Goods';
                }
              }

              if (amountVal == 0.0 && entryType != 'goods') {
                isCancelled = true;
              }
            }

            // Build notes (defined early for keyword matching)
            final List<String> notesParts = [];
            if (isCancelled) {
              notesParts.add("CANCELLED receipt. Needs manual check.");
            } else if (entryType == 'goods') {
              notesParts.add("In-kind donation: $goodsItem");
            }
            if (onlineFallbackUsed) {
              notesParts.add("Online Transfer (amount from notes column)");
            }
            if ((isCancelled || entryType == 'goods') && donorName.isNotEmpty) {
              notesParts.add("Original Text: $donorName");
            }
            notesParts.add("sheet: $sheetName.xlsx");
            final notesVal = notesParts.join(" | ");

            // Parse payment method from donorName and notes keywords if not goods
            if (!isCancelled && entryType != 'goods') {
              final textToSearch = '${donorName} ${notesVal}'.toLowerCase();
              if (textToSearch.contains('online') || textToSearch.contains('bank') || textToSearch.contains('transfer') || textToSearch.contains('deposit') || textToSearch.contains('easypaisa') || textToSearch.contains('jazzcash') || textToSearch.contains('ubl') || textToSearch.contains('meezan')) {
                paymentMethod = 'Bank Transfer';
              }
            }

            // Donor anonymity
            bool isAnonymous = true;
            String donorDisplayName = 'Walk-in Donor';
            if (!isCancelled && entryType != 'goods') {
              final nameClean = parsedDonorName.trim().toUpperCase();
              final anonymousNames = {
                'UNKNOWN', 'ANONYMOUS', 'VALUED DONOR', 'WALK-IN DONOR', 'ONLINE',
                'ONLINE TRANSFER', 'ONLINE DEPOSIT', 'SCRAP SALE', ''
              };
              if (nameClean.isNotEmpty && !anonymousNames.contains(nameClean)) {
                isAnonymous = false;
                donorDisplayName = parsedDonorName;
              }
            }

            // Format phone
            String phoneVal = "";
            if (!isCancelled && cell.isNotEmpty) {
              phoneVal = cell.replaceAll(RegExp(r'\D'), '');
              if (phoneVal.length == 10 && phoneVal.startsWith('3')) {
                phoneVal = '0' + phoneVal;
              }
            }

            // Dynamic Category & Subcategory Resolution
            String catId = categoryId;
            String? subTypeId;
            String? gmwfSubId;

            if (categoryColIdx != -1 && categoryColIdx < row.length) {
              final catVal = row[categoryColIdx]?.value?.toString().toLowerCase().trim() ?? '';
              if (catVal.isNotEmpty) {
                if (catVal.contains('jamia') || catVal.contains('masjid')) {
                  catId = 'jamia';
                } else if (catVal.contains('gmwf')) {
                  catId = 'gmwf';
                }
              }
            }

            if (subCategoryColIdx != -1 && subCategoryColIdx < row.length) {
              final subVal = row[subCategoryColIdx]?.value?.toString().toLowerCase().trim() ?? '';
              if (subVal.isNotEmpty) {
                for (final sub in GmwfSubCategory.values) {
                  final label = sub.name.toLowerCase();
                  final display = sub.label.toLowerCase();
                  if (subVal == label || subVal == display || subVal.contains(label) || subVal.contains(display)) {
                    catId = 'gmwf';
                    gmwfSubId = sub.name;
                    break;
                  }
                }
                for (final sub in DonationSubtype.values) {
                  final label = sub.name.toLowerCase();
                  final display = sub.label.toLowerCase();
                  if (subVal == label || subVal == display || subVal.contains(label) || subVal.contains(display)) {
                    catId = 'jamia';
                    subTypeId = sub.name;
                    break;
                  }
                }
              }
            }

            // Keyword fallback mapping if subcategory is not found
            if (catId == 'gmwf' && gmwfSubId == null) {
              final textToSearch = '${donorName} ${notesVal}'.toLowerCase();
              if (textToSearch.contains('dasterkhwaan') || textToSearch.contains('roti') || textToSearch.contains('meals') || textToSearch.contains('food')) {
                gmwfSubId = GmwfSubCategory.dasterkhwaan.name;
              } else if (textToSearch.contains('dispensary') || textToSearch.contains('medicine') || textToSearch.contains('medical') || textToSearch.contains('health')) {
                gmwfSubId = GmwfSubCategory.dispensary.name;
              } else if (textToSearch.contains('madrisa') || textToSearch.contains('madrassa') || textToSearch.contains('madrissa')) {
                gmwfSubId = GmwfSubCategory.madrisa.name;
              } else if (textToSearch.contains('school') || textToSearch.contains('education') || textToSearch.contains('student')) {
                gmwfSubId = GmwfSubCategory.school.name;
              } else if (textToSearch.contains('libaas') || textToSearch.contains('clothes')) {
                gmwfSubId = GmwfSubCategory.libaas.name;
              } else if (textToSearch.contains('rashan') || textToSearch.contains('ration') || textToSearch.contains('grocery')) {
                gmwfSubId = GmwfSubCategory.rashan.name;
              } else {
                gmwfSubId = GmwfSubCategory.general.name;
              }
            }

            if (catId == 'jamia' && subTypeId == null) {
              final textToSearch = '${donorName} ${notesVal}'.toLowerCase();
              if (textToSearch.contains('zakat')) {
                subTypeId = DonationSubtype.zakat.name;
              } else if (textToSearch.contains('sadqa') || textToSearch.contains('sadqa atyaat') || textToSearch.contains('atyaat') || textToSearch.contains('charity')) {
                subTypeId = DonationSubtype.sadqaAtyaat.name;
              } else if (textToSearch.contains('construction') || textToSearch.contains('building') || textToSearch.contains('masjid project')) {
                subTypeId = DonationSubtype.construction.name;
              } else if (textToSearch.contains('maintenance') || textToSearch.contains('repair')) {
                subTypeId = DonationSubtype.maintenance.name;
              } else if (textToSearch.contains('iftar') || textToSearch.contains('ramadan')) {
                subTypeId = DonationSubtype.iftar.name;
              } else if (textToSearch.contains('fitrana') || textToSearch.contains('fitra')) {
                subTypeId = DonationSubtype.fitrana.name;
              } else if (textToSearch.contains('fidya')) {
                subTypeId = DonationSubtype.fidya.name;
              } else {
                subTypeId = DonationSubtype.general.name;
              }
            }

            // Dynamic Status parsing
            String statusVal = 'received';
            if (statusColIdx != -1 && statusColIdx < row.length) {
              final rawStatus = row[statusColIdx]?.value?.toString().toLowerCase().trim() ?? '';
              if (rawStatus.contains('pending')) {
                statusVal = 'pending';
              }
            }

            final record = {
              'branchId':      widget.branchId,
              'branchName':    widget.branchName,
              'date':          currentDate,
              'amount':        amountVal,
              'receiptNo':     receiptNo,
              'donorName':     donorDisplayName,
              'phone':         phoneVal,
              'isAnonymous':   isAnonymous,
              'notes':         notesVal,
              'categoryId':    catId,
              'subtypeId':     subTypeId,
              'gmwfSubCategoryId': gmwfSubId,
              'paymentMethod': paymentMethod,
              'entryType':     entryType,
              'goodsItem':     goodsItem,
              'status':        statusVal,
              'recordedBy':    receivedBy.isNotEmpty ? receivedBy : 'Excel Import'
            };
            recordsList.add(record);
          }
        }
      } catch (e) {
        if (mounted) {
          AppToast.showSnackBar(context, SnackBar(
            content: Text('Error parsing Excel file: $e'),
            backgroundColor: context.comfort.danger,
          ));
        }
        return;
      }
    } else {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: const Text('Unsupported file format. Please upload a JSON or Excel file.'),
          backgroundColor: context.comfort.danger,
        ));
      }
      return;
    }

    final total = recordsList.length;
    if (total == 0) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(
          content: const Text('No records found in selected JSON/Excel file.'),
          backgroundColor: context.comfort.warning,
        ));
      }
      return;
    }

    int imported = 0;
    int skipped = 0;
    String statusMessage = "Checking for existing records...";
    StateSetter? updateDialog;

    // Detect target branch from the JSON data, fallback to current widget branch
    String targetBranchId = widget.branchId;
    String targetBranchName = widget.branchName;
    if (recordsList.isNotEmpty) {
      final firstRecord = recordsList.first;
      if (firstRecord.containsKey('branchId')) {
        targetBranchId = (firstRecord['branchId']?.toString() ?? widget.branchId).toLowerCase().trim();
      }
      if (firstRecord.containsKey('branchName')) {
        targetBranchName = firstRecord['branchName']?.toString() ?? targetBranchId;
      }
    }
    targetBranchId = LocalStorageService.sanitizeBranchId(targetBranchId, fallback: targetBranchId);

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _dialogHeader(ctx, Icons.file_upload_rounded, 'Import donations?', 'Excel / JSON import'),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                '$total records will be imported into $targetBranchName. '
                'Rows from earlier imports for this branch are replaced; donations entered by hand are kept.',
                style: GText.body2(ctx.comfort.textPrimary),
              ),
            ),
            _dialogFooter(ctx, [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Import')),
            ]),
          ]),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    bool importCancelled = false;
    bool progressOpen = true;

    // Show Progress Dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            updateDialog = setStateDialog;
            final percent = total > 0 ? ((imported + skipped) / total * 100).toStringAsFixed(0) : '0';

            final c = context.comfort;
            return PopScope(
              canPop: false,
              child: Dialog(
                insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                clipBehavior: Clip.antiAlias,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    _dialogHeader(context, Icons.file_upload_rounded, 'Importing $targetBranchName Donations', '$percent% done', closable: false),
                    Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LinearProgressIndicator(
                            value: total > 0 ? (imported + skipped) / total : 0,
                            backgroundColor: c.surfaceSunken,
                            color: c.brand,
                          ),
                          const SizedBox(height: Gsp.sp4),
                          Text('Imported: $imported  •  Skipped: $skipped  of  $total', style: GText.label(c.textPrimary)),
                          const SizedBox(height: Gsp.sp2),
                          Text(statusMessage, style: GText.caption(c.textSecondary)),
                        ],
                      ),
                    ),
                    _dialogFooter(context, [
                      TextButton(
                        onPressed: () {
                          importCancelled = true;
                          progressOpen = false;
                          Navigator.of(dialogCtx).pop();
                        },
                        child: const Text('Cancel Import'),
                      ),
                    ]),
                  ]),
                ),
              ),
            );
          },
        );
      },
    );

    try {
      // Replace only rows from earlier imports (localId 'import_…', which
      // includes the row index, so a re-import would otherwise duplicate).
      // Donations entered by hand must survive an import.
      final box = DonationsLocalStorage.getBox();
      final keysToDelete = <dynamic>[];
      for (var key in box.keys) {
        final keyStr = key.toString();
        if (!keyStr.startsWith('${targetBranchId}_')) continue;
        final v = box.get(key);
        final localId = (v is Map ? v['localId'] : null)?.toString() ?? '';
        if (localId.startsWith('import_') || keyStr.contains('__import_')) {
          keysToDelete.add(key);
        }
      }
      for (var k in keysToDelete) {
        await box.delete(k);
      }
      await box.flush();

      // Same for the cloud copy; the range query reads only imported docs.
      final firestoreSnap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(targetBranchId)
          .collection('donations')
          .where('localId', isGreaterThanOrEqualTo: 'import_')
          .where('localId', isLessThan: 'import`')
          .get()
          .timeout(const Duration(seconds: 30));
      for (final doc in firestoreSnap.docs) {
        await doc.reference.delete();
      }

      final branchCode = LocalStorageService.getBranchCode(targetBranchId);

      for (int i = 0; i < total; i++) {
        if (importCancelled) {
          debugPrint("Import cancelled by user at index $i");
          break;
        }
        final recordMap = Map<String, dynamic>.from(recordsList[i]);
        
        final receiptNoRaw = recordMap['receiptNo']?.toString() ?? '';
        final cleanRcpt = cleanReceiptNumber(receiptNoRaw);
        
        if (DonationsLocalStorage.isReceiptNoDuplicate(cleanRcpt)) {
          skipped++;
          continue;
        }
        
        final dateVal = recordMap['date']?.toString() ?? '';
        
        // Generate unique localId
        final sheetName = recordMap['notes']?.toString().split('sheet: ').last.split('.').first ?? 'unknown';
        final localId = "import_${branchCode}_${sheetName.toLowerCase().trim()}_${cleanRcpt.replaceAll(RegExp(r'\D'), '')}_$i";
        recordMap['localId'] = localId;
        imported++;

        // Perform save (updates existing or inserts new)
        await DonationsLocalStorage.saveDonation(
          branchId: targetBranchId,
          data: recordMap,
        );

        if (i % 25 == 0 || i == total - 1) {
          updateDialog?.call(() {
            statusMessage = "Saving receipt: $cleanRcpt";
          });
          // Yield to UI thread to paint the progress update
          await Future.delayed(const Duration(milliseconds: 1));
        }
      }
    } catch (e) {
      debugPrint("Import Error: $e");
    } finally {
      if (mounted) {
        // Cancel already closed the progress dialog; popping again would close this screen.
        if (progressOpen) Navigator.of(context, rootNavigator: true).pop();
        AppToast.showSnackBar(context, SnackBar(
          content: Text('Import complete! Processed $total records: $imported new, $skipped updated/overwritten in $targetBranchName branch.'),
          backgroundColor: context.comfort.success,
        ));
        setState(() {
          _initStream();
        });
      }
    }
  }

  // ── Toolbar: quick-filter tabs · search · show / hide · filters · actions ──
  Widget _buildSearchAndFilterBar(DashboardPremiumOverview overview, List<DonationRecord> filtered) {
    final c = context.comfort;
    final bool hasFilters = _paymentMethodFilter != 'All' ||
        _minAmount != null ||
        _maxAmount != null ||
        _startDate != null ||
        _endDate != null;

    // Counts on the quick-filter tabs (same rules as the old pills).
    final all = _currentDonations;
    final allCount = all.length;
    final receivedCount = all.where((d) => d.status == DonationStatus.received).length;
    final pendingCount = all.where((d) => d.status == DonationStatus.pending).length;
    final gmwfCount = all.where((d) => d.categoryId.toLowerCase().contains('gmwf')).length;
    final jamiaCount = all.where((d) => d.categoryId.toLowerCase().contains('jamia')).length;
    final boxCount = all.where((d) => d.categoryId.toLowerCase().contains('box')).length;

    final isBox = _searchCtrl.text.toLowerCase() == 'box';
    final int selectedTab;
    if (isBox) {
      selectedTab = 5;
    } else if (_statusFilter == 'Received') {
      selectedTab = 1;
    } else if (_statusFilter == 'Pending') {
      selectedTab = 2;
    } else if (widget.selectedCategory == DonationCategory.gmwf) {
      selectedTab = 3;
    } else if (widget.selectedCategory == DonationCategory.jamia) {
      selectedTab = 4;
    } else {
      selectedTab = 0;
    }

    void onTab(int i) {
      switch (i) {
        case 0: // All Records
          setState(() => _statusFilter = 'All');
          widget.onCatChanged(DonationCategory.all);
          break;
        case 1:
          setState(() => _statusFilter = 'Received');
          break;
        case 2:
          setState(() => _statusFilter = 'Pending');
          break;
        case 3:
          widget.onCatChanged(DonationCategory.gmwf);
          break;
        case 4:
          widget.onCatChanged(DonationCategory.jamia);
          break;
        case 5: // Donation Boxes (search toggle, as before)
          setState(() => _searchCtrl.text = isBox ? '' : 'Box');
          break;
      }
    }

    // Show / hide options and counts come from the filtered list.
    final statusCounts = <String, int>{};
    final categoryCounts = <String, int>{};
    final collectorCounts = <String, int>{};
    for (final d in filtered) {
      statusCounts.update(_statusKey(d), (v) => v + 1, ifAbsent: () => 1);
      categoryCounts.update(_categoryKey(d), (v) => v + 1, ifAbsent: () => 1);
      collectorCounts.update(_collectorKey(d), (v) => v + 1, ifAbsent: () => 1);
    }
    Map<String, String> opts(Map<String, int> counts, String Function(String) name) {
      final keys = {...counts.keys}.toList()..sort((a, b) => name(a).toLowerCase().compareTo(name(b).toLowerCase()));
      return {for (final k in keys) k: name(k)};
    }

    final actions = overview.actions(context);
    const primaryLabels = {'Export Excel', 'Analytics Summary'};

    final toolbar = OfficeErpToolbar(
      search: _searchCtrl,
      searchHint: 'Search by donor, receipt #, or goods...',
      filters: [
        if (statusCounts.isNotEmpty || _hiddenStatus.isNotEmpty)
          OfficeErpPickFilter(
            label: 'Status',
            width: 150,
            storageKey: _pickStatusKey,
            options: opts(statusCounts, _statusName),
            counts: statusCounts,
            hidden: _hiddenStatus,
            onChanged: (v) => setState(() => _hiddenStatus = v),
          ),
        if (categoryCounts.isNotEmpty || _hiddenCategory.isNotEmpty)
          OfficeErpPickFilter(
            label: 'Category',
            width: 170,
            storageKey: _pickCategoryKey,
            options: opts(categoryCounts, _categoryName),
            counts: categoryCounts,
            hidden: _hiddenCategory,
            onChanged: (v) => setState(() => _hiddenCategory = v),
          ),
        if (collectorCounts.isNotEmpty || _hiddenCollector.isNotEmpty)
          OfficeErpPickFilter(
            label: 'Collector',
            width: 180,
            storageKey: _pickCollectorKey,
            options: opts(collectorCounts, (k) => k),
            counts: collectorCounts,
            hidden: _hiddenCollector,
            onChanged: (v) => setState(() => _hiddenCollector = v),
          ),
        SizedBox(
          height: 38,
          child: OutlinedButton.icon(
            onPressed: _showAdvancedFilterDialog,
            // Same compact size as the other toolbar buttons: the theme's taller default
            // was cut off at the bottom inside the 38 px box.
            style: hasFilters
                ? _toolbarButtonStyle.copyWith(
                    foregroundColor: WidgetStatePropertyAll(c.brand),
                    backgroundColor: WidgetStatePropertyAll(c.brandSoft),
                    side: WidgetStatePropertyAll(BorderSide(color: c.brand)),
                  )
                : _toolbarButtonStyle,
            icon: const Icon(Icons.tune_rounded, size: 16),
            label: Text(hasFilters ? 'Filters on' : 'Filters', maxLines: 1),
          ),
        ),
        _sortMenu(),
        ..._buildActiveFilterChips(),
      ],
      trailing: [
        SizedBox(
          height: 38,
          child: TextButton.icon(
            style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(0, 38), visualDensity: VisualDensity.compact),
            onPressed: () => ref.read(donationPaginationFamily(_fetchConfig).notifier).fetchNextPage(),
            icon: const Icon(Icons.expand_more_rounded, size: 16),
            label: const Text('Load more'),
          ),
        ),
        for (final a in actions)
          if (primaryLabels.contains(a.label))
            SizedBox(
              height: 38,
              child: OutlinedButton.icon(
                style: _toolbarButtonStyle,
                onPressed: a.onTap,
                icon: Icon(a.icon, size: 16),
                label: Text(a.label, maxLines: 1),
              ),
            ),
        if (actions.any((a) => !primaryLabels.contains(a.label)))
          PopupMenuButton<int>(
            tooltip: 'More actions',
            icon: Icon(Icons.more_vert_rounded, color: c.textSecondary),
            onSelected: (i) => actions[i].onTap?.call(),
            itemBuilder: (ctx) => [
              for (final (i, a) in actions.indexed)
                if (!primaryLabels.contains(a.label))
                  PopupMenuItem<int>(
                    value: i,
                    enabled: a.onTap != null,
                    child: Tooltip(
                      message: a.tooltip ?? a.label,
                      child: Row(children: [
                        Icon(a.icon, size: 16, color: ctx.comfort.textSecondary),
                        const SizedBox(width: Gsp.sp3),
                        Text(a.label, style: GText.body2(ctx.comfort.textPrimary)),
                      ]),
                    ),
                  ),
            ],
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        OfficeErpTabs(
          labels: const ['All Records', 'Received', 'Pending', 'GMWF Projects', 'Jamia / Masjid', 'Donation Boxes'],
          counts: [allCount, receivedCount, pendingCount, gmwfCount, jamiaCount, boxCount],
          selected: selectedTab,
          onChanged: onTab,
        ),
        Divider(height: 1, color: c.border),
        const SizedBox(height: Gsp.sp2),
        toolbar,
      ],
    );
  }

  Widget _sortMenu() {
    final c = context.comfort;
    PopupMenuItem<String> item(String value, IconData icon, String label) {
      final active = _sortMode == value;
      return PopupMenuItem<String>(
        value: value,
        child: Row(children: [
          Icon(icon, size: 16, color: active ? c.brand : c.textMuted),
          const SizedBox(width: Gsp.sp3),
          Expanded(child: Text(label, style: GText.body2(active ? c.brand : c.textPrimary))),
          if (active) Icon(Icons.check_rounded, size: 16, color: c.brand),
        ]),
      );
    }

    return PopupMenuButton<String>(
      tooltip: 'Sort By',
      onSelected: (v) => setState(() => _sortMode = v),
      itemBuilder: (_) => [
        item('newestFirst', Icons.arrow_downward_rounded, 'Newest First'),
        item('oldestFirst', Icons.arrow_upward_rounded, 'Oldest First'),
        item('highestAmount', Icons.attach_money_rounded, 'Highest Amount'),
        item('lowestAmount', Icons.money_off_rounded, 'Lowest Amount'),
      ],
      child: IgnorePointer(
        child: SizedBox(
          height: 38,
          child: OutlinedButton.icon(
            style: _toolbarButtonStyle,
            onPressed: () {},
            icon: const Icon(Icons.swap_vert_rounded, size: 16),
            label: Text(switch (_sortMode) {
              'oldestFirst' => 'Oldest first',
              'highestAmount' => 'Highest amount',
              'lowestAmount' => 'Lowest amount',
              _ => 'Newest first',
            }, maxLines: 1),
          ),
        ),
      ),
    );
  }

  /// One size for every toolbar button (38 px, compact padding), so search, filters and
  /// buttons line up in one height.
  static final ButtonStyle _toolbarButtonStyle = OutlinedButton.styleFrom(
    padding: const EdgeInsets.symmetric(horizontal: 12),
    minimumSize: const Size(0, 38),
    maximumSize: const Size(double.infinity, 38),
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    visualDensity: VisualDensity.compact,
  );

  void _showAdvancedFilterDialog() {
    final minCtrl = TextEditingController(text: _minAmount?.toString() ?? '');
    final maxCtrl = TextEditingController(text: _maxAmount?.toString() ?? '');
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocalState) {
          final c = ctx.comfort;
          Widget heading(String t) => Padding(
                padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
                child: Text(t, style: GText.label(c.textSecondary)),
              );
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460, maxHeight: 720),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _dialogHeader(ctx, Icons.tune_rounded, 'Filter Records', 'Narrow the ledger by date, category, status, method and amount.'),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          heading('Date Range'),
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () async {
                              final range = await showGmwfDateRangePicker(
                                context: ctx,
                                firstDate: DateTime(2020),
                                lastDate: DateTime(2030),
                                initialDateRange: _startDate != null && _endDate != null
                                    ? DateTimeRange(start: _startDate!, end: _endDate!)
                                    : null,
                              );
                              if (range != null) {
                                setLocalState(() {
                                  _startDate = range.start;
                                  _endDate = range.end;
                                });
                              }
                            },
                            child: InputDecorator(
                              decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.calendar_today_rounded, size: 16)),
                              child: Text(
                                _startDate != null
                                    ? '${DateFormat('d MMM').format(_startDate!)} - ${DateFormat('d MMM').format(_endDate!)}'
                                    : 'Select Dates',
                                style: GText.body2(c.textPrimary),
                              ),
                            ),
                          ),
                          heading('Category'),
                          // ── FIX: safe dropdown with validated value ────────────────
                          _dropdownFilter(
                            value: _safeDropdownValue(
                              widget.selectedCategory.name,
                              DonationCategory.values.map((c) => c.name).toList(),
                              DonationCategory.all.name,
                            ),
                            items: DonationCategory.values.map((c) => c.name).toList(),
                            labels: DonationCategory.values.map((c) => c.label).toList(),
                            onChanged: (cat) {
                              if (cat != null) {
                                final category = DonationCategory.values.firstWhere((e) => e.name == cat);
                                setLocalState(() => widget.onCatChanged(category));
                              }
                            },
                          ),
                          heading('Status'),
                          _dropdownFilter(
                            value: _safeDropdownValue(_statusFilter, _statusItems, 'All'),
                            items: _statusItems,
                            onChanged: (v) => setLocalState(() => _statusFilter = v!),
                          ),
                          heading('Payment Method'),
                          _dropdownFilter(
                            value: _safeDropdownValue(_paymentMethodFilter, _paymentItems, 'All'),
                            items: _paymentItems,
                            onChanged: (v) => setLocalState(() => _paymentMethodFilter = v!),
                          ),
                          heading('Donation Entry Type'),
                          _dropdownFilter(
                            value: _safeDropdownValue(_entryTypeFilter, const ['All', 'Cash Only', 'Goods Only'], 'All'),
                            items: const ['All', 'Cash Only', 'Goods Only'],
                            onChanged: (v) => setLocalState(() => _entryTypeFilter = v!),
                          ),
                          heading('Amount Range (PKR)'),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(labelText: 'Min', isDense: true),
                                  onChanged: (v) => _minAmount = double.tryParse(v),
                                  controller: minCtrl,
                                ),
                              ),
                              const SizedBox(width: Gsp.sp3),
                              Expanded(
                                child: TextField(
                                  keyboardType: TextInputType.number,
                                  decoration: const InputDecoration(labelText: 'Max', isDense: true),
                                  onChanged: (v) => _maxAmount = double.tryParse(v),
                                  controller: maxCtrl,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  _dialogFooter(ctx, [
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _startDate = null;
                          _endDate = null;
                          _statusFilter = 'All';
                          _paymentMethodFilter = 'All';
                          _entryTypeFilter = 'All';
                          _minAmount = null;
                          _maxAmount = null;
                          widget.onCatChanged(DonationCategory.all);
                        });
                        Navigator.pop(ctx);
                      },
                      style: TextButton.styleFrom(foregroundColor: c.danger),
                      child: const Text('Reset'),
                    ),
                    FilledButton(
                      onPressed: () {
                        setState(() {});
                        Navigator.pop(ctx);
                      },
                      child: const Text('Apply'),
                    ),
                  ]),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      minCtrl.dispose();
      maxCtrl.dispose();
    });
  }

  /// Dialog header of the offboard_dialog.dart shell.
  Widget _dialogHeader(BuildContext ctx, IconData icon, String title, String subtitle, {bool closable = true}) {
    final c = ctx.comfort;
    return Container(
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
            child: Icon(icon, color: c.brand, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: GText.h3(c.textPrimary)),
                const SizedBox(height: 2),
                Text(subtitle, style: GText.caption(c.textSecondary)),
              ],
            ),
          ),
          if (closable)
            IconButton(
              tooltip: 'Close',
              onPressed: () => Navigator.pop(ctx),
              icon: Icon(Icons.close_rounded, color: c.textSecondary),
            ),
        ],
      ),
    );
  }

  /// Dialog footer of the offboard_dialog.dart shell.
  Widget _dialogFooter(BuildContext ctx, List<Widget> buttons) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: ctx.comfort.border))),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: buttons,
      ),
    );
  }

  /// Ensures [value] is one of [validItems]; falls back to [fallback].
  /// This prevents the DropdownButton assertion crash.
  String _safeDropdownValue(
      String value, List<String> validItems, String fallback) {
    return validItems.contains(value) ? value : fallback;
  }

  /// Removable chips for the active filters (shown in the toolbar).
  List<Widget> _buildActiveFilterChips() {
    final List<Widget> chips = [];
    if (_startDate != null) {
      chips.add(_activeChip('Dates', () => setState(() {
            _startDate = null;
            _endDate = null;
          })));
    }
    if (widget.selectedCategory != DonationCategory.all) {
      chips.add(_activeChip(widget.selectedCategory.label,
          () => setState(() {
                widget.onCatChanged(DonationCategory.all);
              })));
    }
    if (_statusFilter != 'All') {
      chips.add(_activeChip(_statusFilter, () => setState(() {
            _statusFilter = 'All';
          })));
    }
    if (_paymentMethodFilter != 'All') {
      chips.add(_activeChip(_paymentMethodFilter, () => setState(() {
            _paymentMethodFilter = 'All';
          })));
    }
    if (_minAmount != null || _maxAmount != null) {
      chips.add(_activeChip('Amount Range', () => setState(() {
            _minAmount = null;
            _maxAmount = null;
          })));
    }
    return chips;
  }

  Widget _activeChip(String label, VoidCallback onClear) {
    final c = context.comfort;
    return InputChip(
      label: Text(label, style: GText.caption(c.brandStrong).copyWith(fontWeight: FontWeight.w600)),
      backgroundColor: c.brandSoft,
      side: BorderSide(color: c.brand.withValues(alpha: 0.35)),
      visualDensity: VisualDensity.compact,
      deleteIcon: Icon(Icons.close_rounded, size: 14, color: c.brandStrong),
      onDeleted: onClear,
      deleteButtonTooltipMessage: 'Clear',
    );
  }

  Widget _dropdownFilter({
    required String value,
    required List<String> items,
    List<String>? labels,
    required void Function(String?) onChanged,
  }) {
    // Guard: if value not in items, fall back to first item
    final safeValue = items.contains(value) ? value : items.first;
    final c = context.comfort;
    return DropdownButtonFormField<String>(
      key: ValueKey('${items.join('|')}-$safeValue'),
      initialValue: safeValue,
      isExpanded: true,
      isDense: true,
      style: GText.body2(c.textPrimary),
      decoration: const InputDecoration(isDense: true),
      onChanged: onChanged,
      items: List.generate(
          items.length,
          (i) => DropdownMenuItem(
                value: items[i],
                child: Text(labels != null ? labels[i] : items[i]),
              )),
    );
  }

  /// "All Branches" view: received / pending per branch, as a compact table.
  Widget _buildBranchSummary() {
    final c = context.comfort;
    final Map<String, ({double received, double pending, int count})> branchData = {};

    for (var d in _currentDonations) {
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      final isRec = d.status.toLowerCase() == 'received';

      final current = branchData[d.branchName] ?? (received: 0.0, pending: 0.0, count: 0);
      branchData[d.branchName] = (
        received: current.received + (isRec ? amt : 0),
        pending: current.pending + (!isRec ? amt : 0),
        count: current.count + 1,
      );
    }

    if (branchData.isEmpty) return const SizedBox.shrink();

    final sortedBranches = branchData.entries.toList()..sort((a, b) => (b.value.received + b.value.pending).compareTo(a.value.received + a.value.pending));
    final fmt = NumberFormat('#,###');
    final numStyle = GText.label(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

    Widget row(List<Widget> cells, {bool header = false, bool top = false}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
          decoration: BoxDecoration(
            color: header ? c.surfaceSunken : null,
            border: top ? Border(top: BorderSide(color: c.border)) : null,
          ),
          child: Row(children: [
            Expanded(flex: 3, child: cells[0]),
            for (final cell in cells.skip(1)) Expanded(flex: 2, child: Align(alignment: AlignmentDirectional.centerEnd, child: cell)),
          ]),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: Gsp.sp3),
      child: OfficeErpCard(
        expand: false,
        title: 'Branch Performance Summary',
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 170),
          child: SingleChildScrollView(
            child: Column(children: [
              row([
                Text('BRANCH', style: GText.overline(c.textMuted)),
                Text('RECEIVED', style: GText.overline(c.textMuted)),
                Text('PENDING', style: GText.overline(c.textMuted)),
                Text('ENTRIES', style: GText.overline(c.textMuted)),
                Text('TOTAL', style: GText.overline(c.textMuted)),
              ], header: true),
              for (final e in sortedBranches)
                row([
                  Text(e.key.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                  Text('PKR ${fmt.format(e.value.received)}', style: numStyle),
                  Text('PKR ${fmt.format(e.value.pending)}', style: numStyle.copyWith(color: e.value.pending > 0 ? c.warning : c.textMuted)),
                  Text('${e.value.count}', style: GText.caption(c.textMuted)),
                  Text('PKR ${fmt.format(e.value.received + e.value.pending)}', style: numStyle),
                ], top: true),
            ]),
          ),
        ),
      ),
    );
  }
}

// ════════════════════════════════════════════════════════════════════════════════
// REDESIGNED EXPORT DIALOG WIDGET
// ════════════════════════════════════════════════════════════════════════════════

class _ExportDialog extends StatefulWidget {
  final String initialType;
  final void Function(String type, List<DonationRecord> donations) onExport;
  final List<DonationRecord> currentDonations;

  const _ExportDialog({
    required this.initialType,
    required this.onExport,
    required this.currentDonations,
  });

  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  late String _selectedType;

  @override
  void initState() {
    super.initState();
    _selectedType = widget.initialType;
  }

  // ── Date range options ──────────────────────────────────────────────────────
  static const _ranges = [
    _RangeOption(
        id: 'today',
        label: "Today's Data",
        sublabel: 'Only today\'s transactions',
        icon: Icons.today_rounded),
    _RangeOption(
        id: 'specific',
        label: 'Specific Date',
        sublabel: 'Pick a single date',
        icon: Icons.event_rounded),
    _RangeOption(
        id: 'range',
        label: 'Date Range',
        sublabel: 'Start date to end date',
        icon: Icons.date_range_rounded),
    _RangeOption(
        id: 'all',
        label: 'All Time',
        sublabel: 'Complete history',
        icon: Icons.all_inclusive_rounded),
  ];

  Future<void> _handleRange(_RangeOption opt) async {
    List<DonationRecord>? list;

    switch (opt.id) {
      case 'today':
        final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
        list = widget.currentDonations.where((d) => d.date == today).toList();
        break;

      case 'specific':
        final date = await showGmwfDatePicker(
          context: context,
          initialDate: DateTime.now(),
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        );
        if (date == null || !mounted) return;
        final ds = DateFormat('yyyy-MM-dd').format(date);
        list = widget.currentDonations.where((d) => d.date == ds).toList();
        break;

      case 'range':
        final range = await showGmwfDateRangePicker(
          context: context,
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        );
        if (range == null || !mounted) return;
        list = widget.currentDonations.where((d) {
          final dt = DateTime.tryParse(d.date) ?? DateTime.now();
          return dt.isAfter(range.start.subtract(const Duration(days: 1))) &&
              dt.isBefore(range.end.add(const Duration(days: 1)));
        }).toList();
        break;

      case 'all':
      default:
        list = widget.currentDonations;
        break;
    }

    widget.onExport(_selectedType, list);
    }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final excelColor = c.success;
    final pdfColor = c.danger;
    final tone = _selectedType == 'EXCEL' ? excelColor : pdfColor;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: SingleChildScrollView(
       child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // ── Header ──────────────────────────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 20, 12, 12),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: tone.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    _selectedType == 'EXCEL'
                        ? Icons.table_view_rounded
                        : Icons.picture_as_pdf_rounded,
                    color: tone,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Export Report',
                          style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary)),
                      const SizedBox(height: 2),
                      Text(
                        _selectedType == 'EXCEL'
                            ? 'Exports as .xlsx spreadsheet'
                            : 'Exports as printable PDF',
                        style: TextStyle(fontSize: 12, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: Icon(Icons.close_rounded, color: c.textMuted, size: 20),
                  tooltip: 'Close',
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Format toggle ──────────────────────────────────────────
                Text('FORMAT',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: c.textMuted,
                        letterSpacing: 1.2)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      _formatToggleBtn(
                        label: 'Excel',
                        icon: Icons.table_view_rounded,
                        color: excelColor,
                        isSelected: _selectedType == 'EXCEL',
                        onTap: () => setState(() => _selectedType = 'EXCEL'),
                      ),
                      const SizedBox(width: 4),
                      _formatToggleBtn(
                        label: 'PDF',
                        icon: Icons.picture_as_pdf_rounded,
                        color: pdfColor,
                        isSelected: _selectedType == 'PDF',
                        onTap: () => setState(() => _selectedType = 'PDF'),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 20),

                // ── Date range options ─────────────────────────────────────
                Text('DATE RANGE',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: c.textMuted,
                        letterSpacing: 1.2)),
                const SizedBox(height: 10),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 2,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                  childAspectRatio: 2.8,
                  children: _ranges
                      .map((opt) => _rangeCard(opt))
                      .toList(),
                ),
              ],
            ),
          ),
        ],
       ),
      ),
    );
  }

  Widget _formatToggleBtn({
    required String label,
    required IconData icon,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final c = context.comfort;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? c.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
                color: isSelected ? c.border : Colors.transparent),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 16,
                  color: isSelected ? color : c.textMuted),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: isSelected ? color : c.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rangeCard(_RangeOption opt) {
    final c = context.comfort;
    final activeColor = _selectedType == 'EXCEL' ? c.success : c.danger;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _handleRange(opt),
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: activeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(opt.icon, size: 15, color: activeColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(opt.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c.textPrimary)),
                    Text(opt.sublabel,
                        style: TextStyle(fontSize: 10, color: c.textMuted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              Icon(Icons.arrow_forward_ios_rounded,
                  size: 11, color: c.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _RangeOption {
  final String id;
  final String label;
  final String sublabel;
  final IconData icon;
  const _RangeOption({
    required this.id,
    required this.label,
    required this.sublabel,
    required this.icon,
  });
}

String _cleanReceiptForParsing(dynamic receipt) {
  if (receipt == null) return '';
  var rcptStr = receipt.toString().trim();
  if (rcptStr.endsWith('.0')) {
    rcptStr = rcptStr.substring(0, rcptStr.length - 2);
  }
  return rcptStr;
}

String _parseDateVal(dynamic val, String currentDate, String sheetName) {
  if (val == null) return currentDate;
  
  if (val is DateCellValue) {
    final y = val.year;
    final m = val.month.toString().padLeft(2, '0');
    final d = val.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
  if (val is DateTimeCellValue) {
    final y = val.year;
    final m = val.month.toString().padLeft(2, '0');
    final d = val.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
  
  final dateStr = val.toString().trim();
  if (dateStr.isEmpty) return currentDate;
  
  final monthsMap = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12
  };
  
  final parts = dateStr.split('-');
  if (parts.length == 2) {
    final dayPart = parts[0].trim();
    final monthPart = parts[1].trim().toLowerCase();
    
    final day = int.tryParse(dayPart);
    if (day != null) {
      int? month;
      if (int.tryParse(monthPart) != null) {
        month = int.tryParse(monthPart);
      } else if (monthPart.length >= 3 && monthsMap.containsKey(monthPart.substring(0, 3))) {
        month = monthsMap[monthPart.substring(0, 3)];
      }
      
      if (month != null) {
        int year = DateTime.now().year;
        final sheetNameUpper = sheetName.toUpperCase();
        if (sheetNameUpper == 'GMWF' || sheetNameUpper == 'MASJID') {
          year = 2024;
        } else if (sheetNameUpper.contains('25')) {
          year = 2025;
        } else if (sheetNameUpper.contains('26')) {
          year = 2026;
        } else if (sheetNameUpper.contains('24')) {
          year = 2024;
        }
        
        try {
          final dt = DateTime(year, month, day);
          if (dt.year == year && dt.month == month && dt.day == day) {
            final mStr = month.toString().padLeft(2, '0');
            final dStr = day.toString().padLeft(2, '0');
            return '$year-$mStr-$dStr';
          }
        } catch (_) {}
      }
    }
  }
  
  final matchIso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(dateStr);
  if (matchIso != null) {
    return '${matchIso.group(1)}-${matchIso.group(2)}-${matchIso.group(3)}';
  }
  
  return currentDate;
}

double? _parseAmountStr(dynamic val, {bool isFallbackCol = false}) {
  if (val == null) return null;
  if (val is DateCellValue || val is DateTimeCellValue) return null;
  
  if (val is DoubleCellValue) {
    final v = val.value;
    if (isFallbackCol && v >= 2000 && v <= 2100) return null;
    if (isFallbackCol && v >= 1000000) return null;
    return v;
  }
  if (val is IntCellValue) {
    final v = val.value.toDouble();
    if (isFallbackCol && v >= 2000 && v <= 2100) return null;
    if (isFallbackCol && v >= 1000000) return null;
    return v;
  }
  
  final s = val.toString().trim().toUpperCase();
  if (s.isEmpty) return null;
  if (s == 'ONLINE' || s == 'ONLINE TRANSFER' || s == 'ONLINE DEPOSIT') return null;
  
  final m = RegExp(r'^([\d\.]+)\s*K\b').firstMatch(s);
  if (m != null) {
    final parsed = double.tryParse(m.group(1) ?? '');
    if (parsed != null) {
      return parsed * 1000;
    }
  }
  
  final m2 = RegExp(r'^([\d\.]+)').firstMatch(s);
  if (m2 != null) {
    final v = double.tryParse(m2.group(1) ?? '');
    if (v != null) {
      if (isFallbackCol && v >= 2000 && v <= 2100) return null;
      if (isFallbackCol && v >= 1000000) return null;
      return v;
    }
  }
  
  return null;
}

Uint8List _sanitizeExcelBytes(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final newArchive = Archive();
    bool sanitized = false;

    for (final file in archive) {
      if (file.name == 'xl/styles.xml') {
        final contentBytes = file.content as List<int>;
        var xmlText = utf8.decode(contentBytes);
        
        final declRx = RegExp(r'<numFmt\s+[^>]*numFmtId="([0-9]+)"[^>]*>');
        final customIds = declRx.allMatches(xmlText)
            .map((m) => int.tryParse(m.group(1) ?? ''))
            .whereType<int>()
            .where((id) => id < 164)
            .toSet();

        if (customIds.isNotEmpty) {
          xmlText = xmlText.replaceAllMapped(declRx, (match) {
            final idStr = match.group(1);
            if (idStr != null) {
              final id = int.tryParse(idStr) ?? 0;
              if (id < 164) {
                return '';
              }
            }
            return match.group(0)!;
          });

          for (final id in customIds) {
            xmlText = xmlText.replaceAll('numFmtId="$id"', 'numFmtId="0"');
          }
          sanitized = true;
        }
        final sanitizedBytes = utf8.encode(xmlText);
        newArchive.addFile(ArchiveFile('xl/styles.xml', sanitizedBytes.length, sanitizedBytes));
      } else {
        newArchive.addFile(file);
      }
    }

    if (sanitized) {
      final encoder = ZipEncoder();
      final newBytes = encoder.encode(newArchive);
      if (newBytes != null) {
        return Uint8List.fromList(newBytes);
      }
    }
  } catch (e) {
    debugPrint("Error sanitizing excel bytes: $e");
  }
  return bytes;
}
