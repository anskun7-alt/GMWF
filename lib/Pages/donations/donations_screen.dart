// lib/pages/donations/donations_screen.dart
//
// Donations module shell: Donations ledger · Donors directory · Donation boxes.
// Rebuilt 2026-12-02 on the Office ERP kit (lib/widgets/erp/office_erp.dart):
// page header (none of its own inside the executive shell) with the branch
// picker, Sync and New Receipt, underlined tabs. Tab bodies, sync, branch
// logic and the add-donation flow are unchanged. Colours come from
// context.comfort only (the old DonDS fixed-colour tokens are gone; nothing
// used them any more).

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_lock.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppFeedback, AppToast;
import 'package:gmwf/widgets/erp/office_erp.dart';
import '../../widgets/lazy_indexed_stack.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../services/local_storage_service.dart';
import '../../services/donations_local_storage.dart';
import 'donations_shared.dart';
import 'donations_dashboard.dart';
import 'donors_registry.dart';
import 'donation_boxes_screen.dart';
import 'donation_pagination_provider.dart';
import 'widgets/add_donation_wizard.dart';
import '../../models/donation_models.dart';
import '../../services/sync_service.dart';
import '../../widgets/global_module_wrapper.dart';
import '../../design/components/app_feedback.dart';

const String kStatusPending = 'pending';

// UserRole moved to donations_shared.dart

// ─────────────────────────────────────────────────────────────────────────────
// DONATIONS SCREEN
// ─────────────────────────────────────────────────────────────────────────────

class DonationsScreen extends ConsumerStatefulWidget {
  final String   branchId, username, branchName, userId;
  final UserRole role;
  final List<String> allBranchIds;
  final List<String> allBranchNames;
  final bool isEmbedded;

  const DonationsScreen({
    super.key,
    required this.branchId,
    required this.username,
    required this.branchName,
    required this.userId,
    required this.role,
    this.allBranchIds   = const [],
    this.allBranchNames = const [],
    this.isEmbedded     = false,
  });

  const DonationsScreen.embedded({
    super.key,
    this.branchId       = '',
    this.username       = '',
    this.branchName     = '',
    this.userId         = '',
    this.role           = UserRole.staff,
    this.allBranchIds   = const [],
    this.allBranchNames = const [],
    this.isEmbedded     = true,
  });

  factory DonationsScreen.withStringRole({
    Key?   key,
    required String branchId,
    required String username,
    String branchName    = '',
    String userId        = '',
    String role          = 'staff',
    List<String> allBranchIds   = const [],
    List<String> allBranchNames = const [],
  }) => DonationsScreen(
    key: key,
    branchId: branchId, username: username,
    branchName: branchName, userId: userId,
    role: UserRoleX.fromString(role),
    allBranchIds: allBranchIds, allBranchNames: allBranchNames,
  );

  @override
  ConsumerState<DonationsScreen> createState() => _DonationsScreenState();
}

class _DonationsScreenState extends ConsumerState<DonationsScreen> with TickerProviderStateMixin {
  TabController? _motionTabController;
  TabController? _mobileTabController;
  int _selectedDesktopTab = 0;
  DonationCategory _selectedCategory = DonationCategory.all;
  late String _viewingBranchId;
  late String _viewingBranchName;

  // Auto-fetched branch list for HQ Manager / Chairman
  List<({String id, String name})> _fetchedBranches = [];
  bool _fetchingBranches = false;

  void _initControllers() {
    if (_motionTabController == null) {
      _motionTabController = TabController(
        initialIndex: _selectedDesktopTab,
        length: 3,
        vsync: this,
      );
      _mobileTabController = _motionTabController;
      _mobileTabController?.addListener(_onTabChanged);
    }
  }

  void _onTabChanged() {
    if (_mobileTabController != null && !_mobileTabController!.indexIsChanging) {
      if (mounted) {
        setState(() => _selectedDesktopTab = _mobileTabController!.index);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _initControllers();

    final isExplicitBranch = widget.branchId.isNotEmpty &&
        widget.branchId != 'global' &&
        widget.branchId != 'all';

    if (isExplicitBranch) {
      _viewingBranchId   = widget.branchId;
      _viewingBranchName = widget.branchName.isNotEmpty
          ? widget.branchName
          : resolveBranchName(widget.branchId);
    } else if (widget.allBranchIds.isNotEmpty && !widget.role.canSeeAllBranches) {
      _viewingBranchId   = widget.allBranchIds.first;
      _viewingBranchName = widget.allBranchNames.isNotEmpty
          ? widget.allBranchNames.first
          : _viewingBranchId;
    } else {
      _viewingBranchId   = 'all';
      _viewingBranchName = 'All Branches (Consolidated)';
    }
    _lockViewingBranch();

    final effectiveSyncBranch = _viewingBranchId != 'all' ? _viewingBranchId : (widget.allBranchIds.isNotEmpty ? widget.allBranchIds.first : 'karachi');
    SyncService().start(effectiveSyncBranch, authorizedBranches: widget.allBranchIds);

    _loadAllBranches();
  }

  @override
  void didUpdateWidget(covariant DonationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.branchId != widget.branchId || oldWidget.branchName != widget.branchName) {
      final isExplicitBranch = widget.branchId.isNotEmpty &&
          widget.branchId != 'global' &&
          widget.branchId != 'all';
      setState(() {
        if (isExplicitBranch) {
          _viewingBranchId   = widget.branchId;
          _viewingBranchName = widget.branchName.isNotEmpty
              ? widget.branchName
              : resolveBranchName(widget.branchId);
        } else {
          _viewingBranchId   = 'all';
          _viewingBranchName = 'All Branches (Consolidated)';
        }
        _lockViewingBranch();
      });
    }
  }

  /// Branch lock (user, 2026-12-04): only HQ Manager / CEO / Chairman see other branches or
  /// "All Branches"; everyone else always views their own branch.
  void _lockViewingBranch() {
    if (BranchLock.canPickOtherBranches()) return;
    final locked = BranchLock.scopeBranch(_viewingBranchId);
    if (locked.isEmpty || locked == _viewingBranchId) return;
    _viewingBranchId = locked;
    _viewingBranchName = resolveBranchName(locked);
  }

  Future<void> _loadAllBranches() async {
    if (_fetchingBranches) return;
    setState(() => _fetchingBranches = true);
    try {
      // 1. Check local cached branches first (0 Firestore reads)
      final local = LocalStorageService.getLocalBranchesList();
      if (local.isNotEmpty) {
        final branches = local.map((d) {
          final id = d['id'] as String;
          final name = (d['name'] as String? ?? id);
          return (id: id, name: name);
        }).toList()
          ..sort((a, b) => a.name.compareTo(b.name));

        if (mounted) {
          setState(() {
            _fetchedBranches = branches;
            if (_viewingBranchId.isEmpty || _viewingBranchId == 'global') {
              if (widget.branchId == 'all' || widget.branchId.isEmpty || widget.branchId == 'global') {
                _viewingBranchId = 'all';
                _viewingBranchName = 'All Branches (Consolidated)';
              } else if (branches.isNotEmpty) {
                _viewingBranchId   = branches.first.id;
                _viewingBranchName = branches.first.name;
              }
            } else if (_viewingBranchId == 'all') {
              _viewingBranchName = 'All Branches (Consolidated)';
            }
            _lockViewingBranch();
          });
          return;
        }
      }

      final snap = await FirebaseFirestore.instance.collection('branches').get();
      final branches = snap.docs.map((d) {
        final name = (d.data()['name'] as String? ?? d.id);
        return (id: d.id, name: name);
      }).toList()
        ..sort((a, b) => a.name.compareTo(b.name));

      if (!mounted) return;
      setState(() {
        _fetchedBranches = branches;
        // If we had no valid branch selected yet, pick the first one or 'all'
        if (_viewingBranchId.isEmpty || _viewingBranchId == 'global') {
          if (widget.branchId == 'all' || widget.branchId.isEmpty || widget.branchId == 'global') {
            _viewingBranchId = 'all';
            _viewingBranchName = 'All Branches (Consolidated)';
          } else if (branches.isNotEmpty) {
            _viewingBranchId   = branches.first.id;
            _viewingBranchName = branches.first.name;
          }
        } else if (_viewingBranchId == 'all') {
          _viewingBranchName = 'All Branches (Consolidated)';
        }
        _lockViewingBranch();
      });
    } catch (e) {
      debugPrint('DonationsScreen: Failed to load branches: $e');
    } finally {
      if (mounted) setState(() => _fetchingBranches = false);
    }
  }

  bool _isSyncing = false;

  Future<void> _performSync() async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);

    try {
      // 1. Flush any pending local changes first
      try {
        SyncService().triggerUpload();
      } catch (e) {
        debugPrint('[DonationsScreen] triggerUpload error: $e');
      }

      final isHQOrAdmin = widget.role.canSeeAllBranches ||
          widget.role == UserRole.hqManager ||
          widget.role == UserRole.chairman ||
          widget.role == UserRole.manager;

      int count = 0;
      if (isHQOrAdmin) {
        // Download all donations across branches or current branch and save permanently to Hive
        count = await DonationsLocalStorage.downloadAllDonations(
          _viewingBranchId,
          force: true,
          allTime: true,
        );
        // Also download donors
        await DonationsLocalStorage.downloadDonors(_viewingBranchId, force: true);
      } else {
        // Download only this user's collected donations and save locally forever
        count = await DonationsLocalStorage.downloadUserDonations(
          branchId: _viewingBranchId,
          username: _effectiveUsername,
          userId: widget.userId,
        );
      }

      ref.refresh(donationPaginationFamily(DonationFetchConfig(branchId: _viewingBranchId)));

      if (mounted) {
        final msg = isHQOrAdmin
            ? 'Sync Complete: $count donations saved permanently to local storage.'
            : 'Sync Complete: $count of your collected donations saved locally.';
        AppFeedback.showSuccess(context, msg);
      }
    } catch (e) {
      if (mounted) {
        AppFeedback.showError(context, 'Sync error: $e');
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  String get _today => DateFormat('yyyy-MM-dd').format(DateTime.now());

  dynamic get _col {
    if (_viewingBranchId == 'all' || _viewingBranchId.isEmpty) return 'all';
    return FirebaseFirestore.instance
        .collection('branches')
        .doc(LocalStorageService.sanitizeBranchId(_viewingBranchId))
        .collection('donations');
  }

  Future<String> _nextReceiptNumber() async {
    try { return await LocalStorageService.nextReceiptNumber(_viewingBranchId); }
    catch (_) { return 'TEMP-${DateTime.now().millisecondsSinceEpoch}'; }
  }

  List<({String id, String name})> get _branchOptions {
    if (!BranchLock.canPickOtherBranches()) {
      final own = BranchLock.scopeBranch(_viewingBranchId);
      return [(id: own, name: resolveBranchName(own))];
    }
    if (_fetchedBranches.isNotEmpty) {
      return [
        (id: 'all', name: 'All Branches (Consolidated)'),
        ..._fetchedBranches,
      ];
    }
    if (widget.allBranchIds.isNotEmpty) {
      return [
        (id: 'all', name: 'All Branches (Consolidated)'),
        ...List.generate(widget.allBranchIds.length, (i) {
          final id   = widget.allBranchIds[i];
          final name = i < widget.allBranchNames.length
              ? widget.allBranchNames[i]
              : resolveBranchName(id);
          return (id: id, name: name);
        }),
      ];
    }
    return [
      (id: widget.branchId, name: widget.branchName.isNotEmpty ? widget.branchName : resolveBranchName(widget.branchId)),
    ];
  }

  String get _effectiveUsername {
    if (widget.username.isNotEmpty && widget.username != 'Staff' && widget.username != 'User') {
      return widget.username;
    }
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data');
        if (uData is Map) {
          final n = (uData['name'] ?? uData['username'] ?? uData['fullName'])?.toString();
          if (n != null && n.trim().isNotEmpty) return n;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'donations_screen#1'); }
    return widget.username.isNotEmpty ? widget.username : 'Staff';
  }

  String get _effectiveBranchName {
    if (_viewingBranchName.isNotEmpty && _viewingBranchName != 'Loading...') {
      return _viewingBranchName;
    }
    if (widget.branchName.isNotEmpty && widget.branchName != 'Loading...') {
      return widget.branchName;
    }
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final uData = Hive.box('app_settings').get('user_data');
        if (uData is Map && uData['branchName'] != null) {
          return uData['branchName'].toString();
        }
      }
    } catch (e, st) { logQuiet(e, st, 'donations_screen#2'); }
    return resolveBranchName(widget.branchId);
  }

  bool get _canSwitchBranch {
    if (GlobalModuleWrapper.isWrapped(context)) return false;
    return BranchLock.canPickOtherBranches() && widget.role.canSeeAllBranches && _branchOptions.length > 1;
  }

  void _switchBranch(String id, String name) =>
      setState(() { _viewingBranchId = id; _viewingBranchName = name; _lockViewingBranch(); });

  @override
  void dispose() {
    _mobileTabController?.removeListener(_onTabChanged);
    _motionTabController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _initControllers();
    final c = context.comfort;
    final isMobile = GBreakpoint.isCompact(context);

    final displayUser = _effectiveUsername;
    final displayBranch = _effectiveBranchName;

    final views = [
      _donationsTab(),
      DonorRegistryWidget(
        branchId: _viewingBranchId,
        branchName: displayBranch,
      ),
      DonationBoxesWidget(
        branchId: _viewingBranchId,
        branchName: displayBranch,
        username: displayUser,
        role: widget.role,
      ),
    ];

    if (widget.isEmbedded) {
      return Scaffold(
        backgroundColor: c.background,
        body: _donationsTab(),
        floatingActionButton: _newReceiptFab(context),
      );
    }

    final title = (isMobile && displayBranch.toLowerCase().contains('consolidated'))
        ? 'All Donations'
        : '$displayBranch Donations';

    return Scaffold(
      backgroundColor: c.background,
      body: OfficeErpPage(
        title: title,
        subtitle: 'Monitor collections, donor records, and donation boxes.',
        icon: GIcons.donation,
        breadcrumbs: const ['Office', 'Donations'],
        flush: true,
        actions: [
          if (_canSwitchBranch) _branchFilter(),
          if (isMobile)
            IconButton(
              onPressed: _isSyncing ? null : _performSync,
              icon: _isSyncing
                  ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
                  : const Icon(GIcons.sync),
              tooltip: widget.role.canSeeAllBranches
                  ? 'Sync All Donations (Local Save)'
                  : 'Sync My Collected Donations (Local Save)',
            )
          else
            OutlinedButton.icon(
              onPressed: _isSyncing ? null : _performSync,
              icon: _isSyncing
                  ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
                  : const Icon(GIcons.sync, size: 16),
              label: Text(
                _isSyncing
                    ? 'Syncing...'
                    : (widget.role.canSeeAllBranches ? 'Sync All' : 'Sync My Data'),
              ),
            ),
          if (!isMobile)
            FilledButton.icon(
              onPressed: _onAddTap,
              icon: const Icon(GIcons.add, size: 16),
              label: const Text('New Receipt'),
            ),
          OfficeErpChip(widget.role.displayLabel.toUpperCase(), color: c.info),
        ],
        tabs: OfficeErpTabs(
          labels: const ['Donations Ledger', 'Donors Directory', 'Donation Boxes'],
          icons: const [GIcons.receiptLong, GIcons.donor, GIcons.donationBox],
          selected: _selectedDesktopTab,
          onChanged: (idx) => setState(() {
            _selectedDesktopTab = idx;
            _mobileTabController?.animateTo(idx);
          }),
        ),
        child: isMobile
            ? TabBarView(
                controller: _mobileTabController,
                children: views,
              )
            : LazyIndexedStack(
                index: _selectedDesktopTab,
                children: views,
              ),
      ),
      // On phones the header has no room for a labelled button, so New Receipt
      // stays a floating button there (it was a floating button everywhere).
      floatingActionButton: isMobile ? _newReceiptFab(context) : null,
    );
  }

  Widget _newReceiptFab(BuildContext context) {
    final c = context.comfort;
    return FloatingActionButton.extended(
      onPressed: _onAddTap,
      elevation: 2,
      highlightElevation: 4,
      backgroundColor: c.brand,
      foregroundColor: c.onBrand,
      icon: const Icon(GIcons.add, size: 20),
      label: Text('New Receipt', style: GText.label(c.onBrand)),
    );
  }

  /// Branch picker (HQ roles only): an either-or choice, so a plain dropdown.
  Widget _branchFilter() {
    final options = <String, String>{for (final b in _branchOptions) b.id: b.name};
    return OfficeErpFilter<String>(
      label: 'Branch',
      value: _viewingBranchId,
      width: 220,
      options: options,
      onChanged: (bId) {
        final opt = _branchOptions.firstWhere(
          (o) => o.id == bId,
          orElse: () => _branchOptions.first,
        );
        _switchBranch(opt.id, opt.name);
      },
    );
  }

  Widget _donationsTab() => DashboardTab(
    branchId:          _viewingBranchId,
    username:          widget.username,
    branchName:        _viewingBranchName,
    userId:            widget.userId,
    col:               _col,
    today:             _today,
    role:              widget.role,
    nextReceiptNumber: _nextReceiptNumber,
    selectedCategory:  _selectedCategory,
    onCatChanged:      (c) => setState(() => _selectedCategory = c),
    onAddTap:          _onAddTap,
    onSyncTap:         _performSync,
    isSyncing:         _isSyncing,
  );

  Future<void> _onAddTap() async {
    final result = await showDialog<DonationRecord>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AddDonationWizard(
        branchId: _viewingBranchId.isNotEmpty ? _viewingBranchId : widget.branchId,
        branchName: _viewingBranchName.isNotEmpty ? _viewingBranchName : widget.branchName,
        currentUsername: widget.username,
        userId: widget.userId,
        currentUserRole: widget.role,
      ),
    );

    if (result != null && mounted) {
      AppFeedback.showSuccess(context, 'Donation recorded: ${result.receiptNo}');
    }
  }
}
