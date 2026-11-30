// lib/pages/users.dart — User Management
//
// Staff users are shown on the Office ERP frame (lib/widgets/erp/office_erp.dart,
// redesign of 2026-11-30): stat strip · toolbar (search, branch, group, role,
// status) · dense sortable table · the selected user in a right-hand panel
// (bottom sheet on narrow screens). Every action of the old cards lives in the
// panel's action bar or the page actions; all permission checks are unchanged.
//
// Patient mode (module 'patients_list') and guardian mode keep their own list
// layout (build() → _buildList): they are not part of the Users redesign.
// The staff view itself is _buildStaffErp / _staffPanel.

import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/tokens/soft_palette.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter/services.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'dispensary/patient_detail_screen.dart';
import 'user_detail_screen.dart';
import 'register.dart';
import 'home/home_module_host.dart';
import 'dart:async';
import '../theme/role_theme_provider.dart';
import '../theme/app_theme.dart';
import '../services/local_storage_service.dart';
import '../services/offline_auth_service.dart';
import '../services/auth_service.dart';
import '../services/user_theme_service.dart';
import '../services/image_upload_service.dart';
import '../widgets/global_module_wrapper.dart';
import '../widgets/app_back_button.dart';
import '../widgets/device_badge_widget.dart';
import '../utils/formatters.dart';
import '../utils/debounced_box_listenable.dart';
import '../utils/branch_labels.dart';
import '../services/user_module_access_service.dart';
import '../services/device_info_service.dart';
import '../services/finance_local_storage.dart';
import '../services/staff_patient_link_service.dart';
import '../services/sync_service.dart';
import '../realtime/realtime_manager.dart';

class UsersScreen extends StatefulWidget {
  final bool isPatientMode;
  final bool isGuardianMode;
  final String? branchId;
  final String? currentUserRole;

  const UsersScreen({
    super.key,
    this.isPatientMode = false,
    this.isGuardianMode = false,
    this.branchId,
    this.currentUserRole,
  });

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen>
    with SingleTickerProviderStateMixin {
  List<Map<String, dynamic>> _branches = [];
  TabController? _tabController;

  String? _filterStatus;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();
  String? _roleFilter;
  String? _genderFilter;
  String? _ageFilter;
  bool _familyView = false;
  String _selectedCategoryFilter = 'all';
  Box? _localBox;
  bool _filtersExpanded = false;
  final Set<String> _syncedBranches = {};
  final Set<String> _collapsedCategories = {};
  static DateTime? _lastBranchesFetch;

  void _toggleCategory(String key) {
    setState(() {
      if (_collapsedCategories.contains(key)) {
        _collapsedCategories.remove(key);
      } else {
        _collapsedCategories.add(key);
      }
    });
  }

  void _collapseAll(List<String> keys) {
    setState(() {
      _collapsedCategories.addAll(keys);
    });
  }

  void _expandAll() {
    setState(() {
      _collapsedCategories.clear();
    });
  }

  @override
  void initState() {
    super.initState();
    _initAndLoad();
  }

  Future<void> _initAndLoad() async {
    await _initHive();
    await _loadBranches();
  }

  Future<void> _initHive() async => _localBox = await Hive.openBox('local');

  bool get _isGlobalExec {
    final roleLower = (widget.currentUserRole ?? '').toLowerCase().trim();
    return [
      'chairman', 'ceo', 'admin', 'administrator', 'super admin',
      'global admin', 'hq manager', 'hqmanager', 'hq_manager',
      'president', 'founder', 'director'
    ].contains(roleLower);
  }

  Future<void> _loadBranches() async {
    // 1. Instant load from local cache if available
    try {
      if (_localBox != null && _localBox!.containsKey('cached_branches_list')) {
        final cached = _localBox!.get('cached_branches_list');
        if (cached is List && cached.isNotEmpty) {
          var list = cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          final userBranch = (widget.branchId ?? '').toLowerCase().trim();
          if (!_isGlobalExec && userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global' && userBranch != 'unknown') {
            list = list.where((b) {
              final bId = (b['id'] as String).toLowerCase().trim();
              return bId == userBranch || bId.contains(userBranch) || userBranch.contains(bId);
            }).toList();
          } else {
            // Ensure All Branches is at index 0 for executives
            if (!list.any((b) => b['id'] == 'all')) {
              list.insert(0, {'id': 'all', 'name': 'All Branches'});
            }
          }

          if (mounted && _branches.isEmpty) {
            int initIdx = 0;
            if (userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global') {
              final found = list.indexWhere((b) => (b['id'] as String).toLowerCase().trim() == userBranch);
              if (found != -1) initIdx = found;
            }
            setState(() {
              _branches = list;
              _tabController = TabController(length: list.length, vsync: this, initialIndex: initIdx);
            });
          }
        }
      }
    } catch (_) {}

    // 2. Fetch fresh branches in background (guarded by 6-hour TTL)
    if (_branches.isNotEmpty && _lastBranchesFetch != null && DateTime.now().difference(_lastBranchesFetch!).inHours < 6) {
      return;
    }
    try {
      final snap = await FirebaseFirestore.instance.collection('branches').get();
      _lastBranchesFetch = DateTime.now();

      var rawBranches = snap.docs.where((d) {
        final idLower = d.id.toLowerCase().trim();
        final nameLower = (d.data()['name'] as String? ?? '').toLowerCase().trim();
        return idLower != 'all' && idLower != 'global' && nameLower != 'all' && nameLower != 'global';
      }).map((d) {
        final data = d.data();
        return {'id': d.id, 'name': data['name'] as String? ?? d.id};
      }).toList();

      rawBranches.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

      // Cache branches locally
      try {
        _localBox?.put('cached_branches_list', rawBranches);
      } catch (_) {}

      final userBranch = (widget.branchId ?? '').toLowerCase().trim();
      var branches = rawBranches;
      if (!_isGlobalExec && userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global' && userBranch != 'unknown') {
        branches = branches.where((b) {
          final bId = (b['id'] as String).toLowerCase().trim();
          return bId == userBranch || bId.contains(userBranch) || userBranch.contains(bId);
        }).toList();
      } else {
        branches = [
          {'id': 'all', 'name': 'All Branches'},
          ...branches,
        ];
      }

      int initIdx = 0;
      if (userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global') {
        final found = branches.indexWhere((b) => (b['id'] as String).toLowerCase().trim() == userBranch);
        if (found != -1) initIdx = found;
      }

      if (mounted) {
        final oldLen = _tabController?.length ?? 0;
        if (oldLen != branches.length) {
          final old = _tabController;
          _tabController = TabController(
            length: branches.length,
            vsync: this,
            initialIndex: initIdx.clamp(0, branches.length - 1),
          );
          old?.dispose();
        }
        setState(() {
          _branches = branches;
        });
        if (!widget.isPatientMode && !widget.isGuardianMode) {
          unawaited(LocalStorageService.pushLocalUsersToFirestore());
        }
      }
    } catch (e) {
      if (mounted && _branches.isEmpty) {
        // Fallback default branch if completely offline with no cache
        final fallbackBranch = widget.branchId ?? 'main';
        setState(() {
          _branches = [
            if (_isGlobalExec || fallbackBranch == 'all') {'id': 'all', 'name': 'All Branches'},
            {'id': fallbackBranch, 'name': fallbackBranch.toUpperCase()}
          ];
          _tabController = TabController(length: _branches.length, vsync: this);
        });
      }
    }
  }

  @override
  void dispose() {
    _tabController?.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);

    if (_branches.isEmpty || _tabController == null) {
      return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
        CircularProgressIndicator(color: t.accent),
        const SizedBox(height: 16),
        Text('Loading branches…', style: TextStyle(color: t.textSecondary, fontSize: 14)),
      ]));
    }

    // Staff users: Office ERP frame. Patients and guardians keep the list below.
    if (!widget.isPatientMode && !widget.isGuardianMode) {
      return _buildStaffErp(context, t);
    }

    final isWrapped = GlobalModuleWrapper.isWrapped(context);

    return Scaffold(
      backgroundColor: t.bg,
      appBar: isWrapped
          ? null
          : AppBar(
              backgroundColor: t.bgCard,
              elevation: 0,
              surfaceTintColor: Colors.transparent,
              leading: AppBackButton(color: t.textPrimary),
              title: Text(
                widget.isPatientMode
                    ? 'Patients'
                    : (widget.isGuardianMode ? 'Guardians' : 'User Management'),
                style: TextStyle(
                  color: t.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                ),
              ),
              actions: [
                if (!widget.isPatientMode && !widget.isGuardianMode) ...[
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
                      label: const Text('Register User', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: t.accent,
                        foregroundColor: SoftPalette.gray50,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      ),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const Register()),
                      ),
                    ),
                  ),
                ],
              ],
              bottom: PreferredSize(
                preferredSize: const Size.fromHeight(1),
                child: Divider(height: 1, color: t.bgRule),
              ),
            ),
      body: Column(children: [
        // Without its own app bar (executive shell), keep "Register User".
        if (isWrapped && !widget.isPatientMode && !widget.isGuardianMode)
          Container(
            color: t.bgCard,
            padding: const EdgeInsets.fromLTRB(10, 8, 12, 2),
            alignment: AlignmentDirectional.centerEnd,
            child: ElevatedButton.icon(
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
              label: const Text('Register User', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
              style: ElevatedButton.styleFrom(
                backgroundColor: t.accent,
                foregroundColor: SoftPalette.gray50,
                elevation: 0,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const Register()),
              ),
            ),
          ),
        // ── Tab bar ──
        if (_branches.length > 1)
          Container(
            color: t.bgCard,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: TabBar(
              key: ValueKey(_tabController),
              controller: _tabController!,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              indicatorSize: TabBarIndicatorSize.tab,
              indicator: BoxDecoration(
                color: t.accent,
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: t.accent.withValues(alpha: 0.28),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              labelColor: SoftPalette.gray50,
              unselectedLabelColor: t.textSecondary,
              labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
              unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 12.5),
              padding: EdgeInsets.zero,
              tabs: _branches.map((b) => Tab(
                height: 36,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.apartment_rounded, size: 14),
                      const SizedBox(width: 6),
                      Text(b['name'] as String),
                    ],
                  ),
                ),
              )).toList(),
            ),
          ),

        // ── Filter bar ──
        _buildFilterBar(t),

        // ── Content ──
        Expanded(
          child: TabBarView(
            key: ValueKey(_tabController),
            controller: _tabController!,
            children: _branches.map((b) => _buildList(b['id'] as String, t)).toList(),
          ),
        ),
      ]),
    );
  }

  Future<void> _refreshData([String? branchId]) async {
    final bId = branchId ?? (_tabController != null && _branches.isNotEmpty ? _branches[_tabController!.index]['id'] as String : (widget.branchId ?? 'all'));
    try {
      if (widget.isPatientMode) {
        await _syncPatientsForBranch(bId);
      } else {
        await _syncUsersForBranch(bId);
        await LocalStorageService.repairAndSanitizeLocalAccounts();
      }
      if (mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(content: Text('Records refreshed successfully'), duration: Duration(seconds: 2)),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Refresh failed: $e'), duration: const Duration(seconds: 2)),
        );
      }
    }
  }

  Future<void> _repairLocalAccounts() async {
    try {
      final res = await LocalStorageService.repairAndSanitizeLocalAccounts(force: true);
      final pushed = await LocalStorageService.pushLocalUsersToFirestore();
      if (mounted) {
        setState(() {});
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(
              'Accounts Repaired: ${res["canonicalUsers"]} verified, ${res["rolesRepaired"]} roles fixed, $pushed synced to Firestore.',
            ),
            backgroundColor: SoftPalette.emerald350,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Repair error: $e'),
            backgroundColor: SoftPalette.red400,
          ),
        );
      }
    }
  }

  Future<void> _triggerHealKashif() async {
    try {
      if (mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(content: Text('Healing Kashif account and synchronizing with Cloud...'), duration: Duration(seconds: 1)),
        );
      }
      final ok = await LocalStorageService.healKashifAccount(syncToCloud: true);
      if (mounted) {
        setState(() {});
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(ok
                ? '✅ Kashif account healed & fully activated! (rec+dis · Karachi · Pin: 1122)'
                : 'Failed to heal Kashif account'),
            backgroundColor: ok ? SoftPalette.emerald350 : SoftPalette.red400,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Heal Kashif error: $e'), backgroundColor: SoftPalette.red400),
        );
      }
    }
  }

  Future<void> _pushUsersToCloud() async {
    try {
      if (mounted) {
        AppToast.showSnackBar(context, 
          const SnackBar(content: Text('Restoring local users to Firestore...'), duration: Duration(seconds: 1)),
        );
      }
      final pushed = await LocalStorageService.pushLocalUsersToFirestore();
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('✅ $pushed local users successfully restored to Firestore!'),
            backgroundColor: SoftPalette.emerald350,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Upload failed: $e'), backgroundColor: SoftPalette.red400),
        );
      }
    }
  }

  Future<void> _healSingleAccount(Map<String, dynamic> data) async {
    try {
      final rawUid = (data['uid'] ?? data['id'] ?? '').toString().trim();
      final branch = (data['branchId'] ?? data['branch'] ?? 'all').toString().trim();
      final sanitized = LocalStorageService.sanitizeForCloudUpload(data);
      final email = (sanitized['email'] ?? data['email'] ?? '').toString().trim().toLowerCase();
      final username = (sanitized['username'] ?? data['username'] ?? (email.isNotEmpty ? email.split('@').first : '')).toString().trim();
      final uid = rawUid.isNotEmpty ? rawUid : (username.isNotEmpty ? 'local_$username' : '');

      sanitized['uid'] = uid;
      sanitized['id'] = uid;
      sanitized['status'] = 'active';
      sanitized['accountStatus'] = 'active';
      sanitized['isActive'] = true;
      sanitized['isRevoked'] = false;
      sanitized['accessRevoked'] = false;
      sanitized['isCorruptedOrOrphanAuth'] = false;
      sanitized['isDeleted'] = false;
      sanitized.remove('deletedAt');
      sanitized.remove(null);
      sanitized.remove('null');
      if (username.isNotEmpty) {
        sanitized['username'] = username;
        sanitized['usernameLower'] = username.toLowerCase();
      }
      sanitized['updatedAt'] = DateTime.now().toIso8601String();

      // Save locally
      await LocalStorageService.saveLocalUser(sanitized);

      // Enqueue for guaranteed background sync
      await LocalStorageService.enqueueSync({
        'type': 'save_user',
        'branchId': branch,
        'uid': uid,
        'data': sanitized,
      });
      SyncService().triggerUpload(urgent: true);

      // Attempt direct push to Firestore
      bool directWriteSucceeded = false;
      if (uid.isNotEmpty) {
        final fsPayload = Map<String, dynamic>.from(sanitized);
        for (final k in ['profilePictureBase64', 'identificationBase64', 'degreeCertificateBase64']) {
          final v = fsPayload[k]?.toString() ?? '';
          if (v.length > 500000) {
            fsPayload.remove(k);
          }
        }
        try {
          final batch = FirebaseFirestore.instance.batch();
          batch.set(
            FirebaseFirestore.instance.collection('users').doc(uid),
            fsPayload,
            SetOptions(merge: true),
          );

          if (branch.isNotEmpty && branch != 'all' && branch != 'global') {
            batch.set(
              FirebaseFirestore.instance.collection('branches').doc(branch).collection('users').doc(uid),
              fsPayload,
              SetOptions(merge: true),
            );
          }
          await batch.commit().timeout(const Duration(seconds: 15));
          directWriteSucceeded = true;
        } catch (cloudErr) {
          debugPrint('[_healSingleAccount] Direct write notice (queued for sync): $cloudErr');
        }
      }

      if (mounted) {
        setState(() {});
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(
              directWriteSucceeded
                  ? '✅ Account active and confirmed in Cloud Firestore!'
                  : '✅ Account healed locally & enqueued for Cloud sync!',
            ),
            backgroundColor: SoftPalette.emerald350,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Failed to heal account: $e'),
            backgroundColor: SoftPalette.red400,
          ),
        );
      }
    }
  }

  Future<void> _syncUsersForBranch(String branchId) async {
    try {
      if (branchId == 'all' || branchId == 'global') {
        await LocalStorageService.downloadUsers('all');
      } else {
        await LocalStorageService.downloadUsers(branchId);
      }

      // Explicitly pull any pending access restore requests across the board
      try {
        final pendingSnap = await FirebaseFirestore.instance
            .collection('users')
            .where('restoreRequested', isEqualTo: true)
            .get()
            .timeout(const Duration(seconds: 5));
        if (Hive.isBoxOpen('local_users')) {
          final box = Hive.box('local_users');
          final pendingBatch = <String, dynamic>{};
          for (final pDoc in pendingSnap.docs) {
            final data = pDoc.data();
            final email = (data['email'] ?? '').toString().toLowerCase().trim();
            final usernameLower = (data['usernameLower'] ?? data['username'] ?? '').toString().toLowerCase().trim();
            final uid = pDoc.id.trim();

            // Protect local resolution: if already approved/rejected locally, do not revert to pending!
            final existing = (email.isNotEmpty ? box.get('user:$email') : null) ??
                (usernameLower.isNotEmpty ? box.get('user:$usernameLower') : null) ??
                (uid.isNotEmpty ? (box.get('user:$uid') ?? box.get(uid)) : null);
            if (existing is Map) {
              final localStatus = (existing['restoreRequestStatus'] ?? '').toString().toLowerCase().trim();
              final localReq = existing['restoreRequested'] == true;
              if (!localReq && (localStatus == 'approved' || localStatus == 'rejected')) {
                continue;
              }
            }

            final Map<String, dynamic> u = {'id': pDoc.id, 'uid': pDoc.id, ...data};
            final sanitized = LocalStorageService.sanitize(u);
            if (email.isNotEmpty) pendingBatch['user:$email'] = sanitized;
            if (usernameLower.isNotEmpty) pendingBatch['user:$usernameLower'] = sanitized;
            if (uid.isNotEmpty) {
              pendingBatch['user:$uid'] = sanitized;
              pendingBatch[uid] = sanitized;
            }
          }
          if (pendingBatch.isNotEmpty) {
            await box.putAll(pendingBatch);
          }
          await box.flush();
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('[UsersScreen] _syncUsersForBranch error: $e');
    }
  }

  Widget _buildFilterBar(RoleThemeData t) {
    return Container(
      color: t.bgCard,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(children: [
        Row(children: [
          Expanded(
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: t.bg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: t.bgRule),
                boxShadow: [
                  BoxShadow(
                    color: SoftPalette.gray900.withValues(alpha: 0.03),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()),
                style: TextStyle(fontSize: 13.5, color: t.textPrimary),
                decoration: InputDecoration(
                  hintText: widget.isPatientMode
                      ? 'Search patient name, phone, CNIC…'
                      : (widget.isGuardianMode ? 'Search guardian name, email, student…' : 'Search by name, username, email…'),
                  hintStyle: TextStyle(color: t.textTertiary, fontSize: 12.5),
                  prefixIcon: Icon(Icons.search_rounded, color: t.accent, size: 20),
                  suffixIcon: _searchQuery.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.clear_rounded, size: 16, color: t.textTertiary),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() => _searchQuery = '');
                          },
                        )
                      : null,
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Tooltip(
            message: 'Refresh Records',
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _refreshData(),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: t.bg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: t.bgRule),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.refresh_rounded, color: t.accent, size: 20),
              ),
            ),
          ),
          if (widget.isPatientMode) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: _filtersExpanded ? t.accent : t.bg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _filtersExpanded ? t.accent : t.bgRule),
                  boxShadow: _filtersExpanded
                      ? [
                          BoxShadow(
                            color: t.accent.withValues(alpha: 0.25),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                child: Row(children: [
                  Icon(Icons.tune_rounded, color: _filtersExpanded ? SoftPalette.gray50 : t.textSecondary, size: 18),
                  const SizedBox(width: 6),
                  Text('Filters', style: TextStyle(
                      color: _filtersExpanded ? SoftPalette.gray50 : t.textSecondary,
                      fontSize: 12.5, fontWeight: FontWeight.w700)),
                ]),
              ),
            ),
          ],
          if (!widget.isGuardianMode && !widget.isPatientMode && _isChairmanActor()) ...[
            const SizedBox(width: 8),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftPalette.emerald700,
                foregroundColor: SoftPalette.gray50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                elevation: 0,
              ),
              icon: const Icon(Icons.admin_panel_settings_rounded, size: 18),
              label: const Text('Access Matrix', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              onPressed: () => _openAccessControlMatrixSheet(context, t),
            ),
          ],
          if (!widget.isGuardianMode && !widget.isPatientMode) ...[
            const SizedBox(width: 8),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftPalette.sky500,
                foregroundColor: SoftPalette.gray50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                elevation: 0,
              ),
              icon: const Icon(Icons.cloud_upload_rounded, size: 18),
              label: const Text('Restore Cloud', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              onPressed: () => _pushUsersToCloud(),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftPalette.slate800,
                foregroundColor: SoftPalette.gray50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                elevation: 0,
              ),
              icon: const Icon(Icons.auto_fix_high_rounded, size: 18, color: SoftPalette.sky350),
              label: const Text('Repair Accounts', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              onPressed: () => _repairLocalAccounts(),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftPalette.emerald600,
                foregroundColor: SoftPalette.gray50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                elevation: 0,
              ),
              icon: const Icon(Icons.healing_rounded, size: 18, color: SoftPalette.emerald300),
              label: const Text('Heal Kashif', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              onPressed: () => _triggerHealKashif(),
            ),
          ],
        ]),
        if (widget.isPatientMode)
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 250),
            crossFadeState: _filtersExpanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(),
            secondChild: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: _buildPatientFilters(t),
            ),
          ),
      ]),
    );
  }

  Widget _buildPatientFilters(RoleThemeData t) {
    final tabBranchId = (_tabController != null && _branches.isNotEmpty && _tabController!.index < _branches.length)
        ? _branches[_tabController!.index]['id']?.toString()
        : widget.branchId;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // Status chips
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          _chip(t, 'All Status', _filterStatus == null, () => setState(() => _filterStatus = null)),
          const SizedBox(width: 6),
          _chip(t, BranchLabels.zakat(tabBranchId), _filterStatus == 'Zakat', () => setState(() => _filterStatus = _filterStatus == 'Zakat' ? null : 'Zakat')),
          const SizedBox(width: 6),
          _chip(t, BranchLabels.nonZakat(tabBranchId), _filterStatus == 'Non-Zakat', () => setState(() => _filterStatus = _filterStatus == 'Non-Zakat' ? null : 'Non-Zakat')),
          const SizedBox(width: 6),
          _chip(t, 'GMWF', _filterStatus == 'GMWF', () => setState(() => _filterStatus = _filterStatus == 'GMWF' ? null : 'GMWF')),
        ]),
      ),
      const SizedBox(height: 8),
      // Gender + Age + Family in one scrollable row
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          _chip(t, 'All Gender', _genderFilter == null, () => setState(() => _genderFilter = null)),
          const SizedBox(width: 6),
          _chip(t, 'Male', _genderFilter == 'Male', () => setState(() => _genderFilter = _genderFilter == 'Male' ? null : 'Male')),
          const SizedBox(width: 6),
          _chip(t, 'Female', _genderFilter == 'Female', () => setState(() => _genderFilter = _genderFilter == 'Female' ? null : 'Female')),
          const SizedBox(width: 12),
          _chip(t, '0–18', _ageFilter == 'child', () => setState(() => _ageFilter = _ageFilter == 'child' ? null : 'child')),
          const SizedBox(width: 6),
          _chip(t, '19–60', _ageFilter == 'adult', () => setState(() => _ageFilter = _ageFilter == 'adult' ? null : 'adult')),
          const SizedBox(width: 6),
          _chip(t, '61+', _ageFilter == 'senior', () => setState(() => _ageFilter = _ageFilter == 'senior' ? null : 'senior')),
          const SizedBox(width: 12),
          GestureDetector(
            onTap: () => setState(() => _familyView = !_familyView),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: _familyView ? t.accent : t.bg,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _familyView ? t.accent : t.bgRule),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.family_restroom_rounded, color: _familyView ? SoftPalette.gray50 : t.textSecondary, size: 14),
                const SizedBox(width: 5),
                Text('Family', style: TextStyle(color: _familyView ? SoftPalette.gray50 : t.textSecondary,
                    fontSize: 12, fontWeight: FontWeight.w600)),
              ]),
            ),
          ),
        ]),
      ),
    ]);
  }

  Widget _chip(RoleThemeData t, String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? t.accent : t.bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? t.accent : t.bgRule),
        ),
        child: Text(label, style: TextStyle(
            color: active ? SoftPalette.gray50 : t.textSecondary,
            fontSize: 12, fontWeight: FontWeight.w600)),
      ),
    );
  }

  // ── List ──

  Future<void> _syncPatientsForBranch(String branchId) async {
    try {
      final localCount = LocalStorageService.getAllLocalPatients(branchId: branchId).length;
      final syncKey = 'patients_sync_$branchId';
      final lastSynced = LocalStorageService.getLastSyncedServerTimestamp(syncKey);

      Query<Map<String, dynamic>> query = FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('patients');

      // Delta sync: If we already have local data, only query recently updated docs
      if (localCount > 0 && lastSynced != null) {
        query = query.where('updatedAt', isGreaterThan: lastSynced).limit(200);
      } else if (localCount > 0) {
        query = query.limit(50);
      } else {
        query = query.limit(100);
      }

      final snap = await query.get().timeout(const Duration(seconds: 10));
      if (snap.docs.isEmpty) return;

      String? maxTs = lastSynced;
      final List<Map<String, dynamic>> patientsToSave = [];
      for (final doc in snap.docs) {
        final d = doc.data();
        d['patientId'] = doc.id;
        d['branchId'] = branchId;
        patientsToSave.add(d);
        final docTs = d['updatedAt']?.toString();
        if (docTs != null && (maxTs == null || docTs.compareTo(maxTs) > 0)) {
          maxTs = docTs;
        }
      }
      await LocalStorageService.saveAllLocalPatients(patientsToSave);
      if (maxTs != null) {
        await LocalStorageService.setLastSyncedServerTimestamp(syncKey, maxTs);
      }
    } catch (e) {
      debugPrint('Sync patients failed for branch $branchId: $e');
    }
  }

  Widget _buildList(String branchId, RoleThemeData t) {
    if (widget.isPatientMode) {
      // Sync in background only once per branch per screen lifecycle
      if (!_syncedBranches.contains(branchId)) {
        _syncedBranches.add(branchId);
        _syncPatientsForBranch(branchId);
      }
      return ValueListenableBuilder<Box>(
        valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.patientsBox)), // batched: a sync writes hundreds of patients
        builder: (context, box, _) {
          final allLocal = LocalStorageService.getAllLocalPatients(branchId: branchId);
          var filtered = allLocal.where((p) {
            if (_filterStatus != null && p['status']?.toString().toLowerCase() != _filterStatus!.toLowerCase()) {
              return false;
            }
            if (_genderFilter != null && p['gender']?.toString().toLowerCase() != _genderFilter!.toLowerCase()) {
              return false;
            }
            if (_ageFilter != null) {
              final age = (p['age'] as num?)?.toInt() ?? 0;
              if (_ageFilter == 'child' && age > 18) return false;
              if (_ageFilter == 'adult' && (age < 19 || age > 60)) return false;
              if (_ageFilter == 'senior' && age < 61) return false;
            }
            if (_searchQuery.isNotEmpty) {
              final resolvedName = LocalStorageService.resolveCanonicalPatientName(p).toLowerCase();
              final name = (p['name'] as String?)?.toLowerCase() ?? '';
              final phone = (p['phone'] as String?)?.toLowerCase() ?? '';
              final cnic = (p['cnic'] as String?)?.toLowerCase() ?? '';
              final gcnic = (p['guardianCnic'] as String?)?.toLowerCase() ?? '';
              final uid = (p['patientId'] as String?)?.toLowerCase() ?? '';
              return resolvedName.contains(_searchQuery) || name.contains(_searchQuery) || phone.contains(_searchQuery) ||
                  cnic.contains(_searchQuery) || gcnic.contains(_searchQuery) || uid.contains(_searchQuery);
            }
            return true;
          }).toList();

          filtered.sort((a, b) => LocalStorageService.resolveCanonicalPatientName(a)
              .toLowerCase()
              .compareTo(LocalStorageService.resolveCanonicalPatientName(b).toLowerCase()));

          if (filtered.isEmpty) {
            return _emptyState(t, Icons.person_search_rounded, 'No patients found', 'Try adjusting your search or filters');
          }

          return Column(children: [
            Container(
              color: t.accentMuted.withValues(alpha: 0.3),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: t.accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.people_rounded, color: t.accent, size: 14),
                    const SizedBox(width: 5),
                    Text('${filtered.length} Patients', style: TextStyle(color: t.accent, fontWeight: FontWeight.w700, fontSize: 12)),
                  ]),
                ),
              ]),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _refreshData(branchId),
                child: _familyView
                    ? _buildFamilyView(filtered, branchId, t)
                    : ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 24),
                        itemCount: filtered.length,
                        itemBuilder: (ctx, i) => _buildCard(filtered[i], branchId, t),
                      ),
              ),
            ),
          ]);
        },
      );
    }

    // Staff path (Local-first + Hive reactive updates)
    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box('local_users')), // batched: one rebuild per sync burst
      builder: (context, box, _) {
        if (!_syncedBranches.contains('users_$branchId')) {
          _syncedBranches.add('users_$branchId');
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncUsersForBranch(branchId);
          });
        }

        var list = _canonicalUsers(box);

        if (branchId != 'all' && branchId != 'global') {
          list = list.where((item) => _userInBranch(item, branchId)).toList();
        }

        if (_searchQuery.isNotEmpty) {
          list = list.where((item) {
            final username = (item['username'] as String?)?.toLowerCase() ?? '';
            final name = (item['name'] as String?)?.toLowerCase() ?? '';
            final email = (item['email'] as String?)?.toLowerCase() ?? '';
            return username.contains(_searchQuery) || name.contains(_searchQuery) || email.contains(_searchQuery);
          }).toList();
        }

        bool isGuardianOrParentRole(Map<String, dynamic> item) {
          final r = (item['role'] as String? ?? '').toLowerCase().trim();
          return r == 'madrassa parent' ||
              r == 'madrassa guardian' ||
              r == 'school parent' ||
              r == 'school guardian' ||
              r.contains('guardian') ||
              r.contains('student');
        }

        if (widget.isGuardianMode) {
          list = list.where((item) => isGuardianOrParentRole(item)).toList();
        }

        if (!widget.isGuardianMode && _roleFilter != null) {
          final target = _roleFilter!.toLowerCase();
          list = list.where((item) {
            final role = (item['role'] as String? ?? '').toLowerCase();
            if (target == 'dispenser') {
              return role.contains('dis') || role.contains('dispens');
            } else if (target == 'doctor') {
              return role.contains('doc');
            } else if (target == 'receptionist') {
              return role.contains('rec');
            } else if (target == 'supervisor') {
              return role.contains('sup') || role.contains('manag');
            }
            return role == target;
          }).toList();
        }

        list.sort((a, b) {
          final roleA = (a['role'] as String? ?? '').toLowerCase().trim();
          final roleB = (b['role'] as String? ?? '').toLowerCase().trim();
          final isChairmanA = roleA == 'chairman';
          final isChairmanB = roleB == 'chairman';

          if (isChairmanA && !isChairmanB) return -1;
          if (!isChairmanA && isChairmanB) return 1;

          final nameA = (a['name'] ?? a['username'] ?? '').toString().toLowerCase();
          final nameB = (b['name'] ?? b['username'] ?? '').toString().toLowerCase();
          return nameA.compareTo(nameB);
        });

        bool isUserOnline(Map<String, dynamic> data) =>
            DeviceInfoService.isUserOnline(data, thresholdMinutes: 5);

        String getDepartment(Map<String, dynamic> u) => _departmentOf(u);

        final onlineList = <Map<String, dynamic>>[];
        final officeList = <Map<String, dynamic>>[];
        final kitchenList = <Map<String, dynamic>>[];
        final dispensaryList = <Map<String, dynamic>>[];
        final madrassaFacultyList = <Map<String, dynamic>>[];
        final madrassaGuardianList = <Map<String, dynamic>>[];
        final schoolFacultyList = <Map<String, dynamic>>[];
        final schoolGuardianList = <Map<String, dynamic>>[];
        final revokedList = <Map<String, dynamic>>[];

        for (final item in list) {
          final isOffboardedOrArchived = _isOffboardedOrArchived(item);

          if (isOffboardedOrArchived) {
            revokedList.add(item);
          } else if (isUserOnline(item)) {
            onlineList.add(item);
          } else {
            final dept = getDepartment(item);
            if (dept == 'school_faculty') {
              schoolFacultyList.add(item);
            } else if (dept == 'school_guardian') {
              schoolGuardianList.add(item);
            } else if (dept == 'madrassa_faculty') {
              madrassaFacultyList.add(item);
            } else if (dept == 'madrassa_guardian') {
              madrassaGuardianList.add(item);
            } else if (dept == 'dispensary') {
              dispensaryList.add(item);
            } else if (dept == 'kitchen') {
              kitchenList.add(item);
            } else {
              officeList.add(item);
            }
          }
        }

        // Also include offboarded HR employees from local_employees box so HQ Manager sees both in User Management
        if (!widget.isGuardianMode) {
          revokedList.addAll(_offboardedEmployeeRecords(branchId, revokedList));
        }

        if (list.isEmpty && revokedList.isEmpty) {
          return _emptyState(t, widget.isGuardianMode ? Icons.people_outline : Icons.manage_accounts_rounded, widget.isGuardianMode ? 'No guardians found' : 'No users found', 'Try adjusting your search query');
        }

        final sectionItems = <_UserScreenSectionItem>[];

        // Check for pending restore requests
        final pendingRestoreList = revokedList.where((u) {
          final s = (u['restoreRequestStatus'] ?? '').toString().toLowerCase().trim();
          return s == 'pending' || u['restoreRequested'] == true;
        }).toList();

        if (pendingRestoreList.isNotEmpty) {
          sectionItems.add(_UserScreenSectionItem.banner(pendingRestoreList));
        }

        void addCategorySection(String key, String title, int count, IconData icon, Color color, List<Map<String, dynamic>> items) {
          if (items.isEmpty) return;
          final isCollapsed = _searchQuery.isEmpty && _collapsedCategories.contains(key);
          sectionItems.add(_UserScreenSectionItem.header(key, title, count, icon, color, isCollapsed: isCollapsed));
          if (!isCollapsed) {
            for (final item in items) {
              sectionItems.add(_UserScreenSectionItem.card(item));
            }
          }
        }

        if (_selectedCategoryFilter == 'online') {
          addCategorySection('online', 'Currently Online', onlineList.length, Icons.fiber_manual_record, SoftPalette.green400, onlineList);
        } else if (_selectedCategoryFilter == 'office') {
          addCategorySection('office', 'Office & Administration', officeList.length, Icons.business_center_rounded, SoftPalette.indigo600, officeList);
        } else if (_selectedCategoryFilter == 'kitchen') {
          addCategorySection('kitchen', 'Dasterkhawaan & Kitchen', kitchenList.length, Icons.soup_kitchen_rounded, SoftPalette.orange350, kitchenList);
        } else if (_selectedCategoryFilter == 'dispensary') {
          addCategorySection('dispensary', 'Dispensary Department', dispensaryList.length, Icons.local_hospital_rounded, SoftPalette.blue400, dispensaryList);
        } else if (_selectedCategoryFilter == 'madrassa_faculty') {
          addCategorySection('madrassa_faculty', 'Madrassa Faculty', madrassaFacultyList.length, Icons.school_rounded, SoftPalette.teal500, madrassaFacultyList);
        } else if (_selectedCategoryFilter == 'madrassa_guardian') {
          addCategorySection('madrassa_guardian', 'Madrassa Guardians', madrassaGuardianList.length, Icons.family_restroom_rounded, SoftPalette.amber300, madrassaGuardianList);
        } else if (_selectedCategoryFilter == 'school_faculty') {
          addCategorySection('school_faculty', 'School Faculty', schoolFacultyList.length, Icons.account_balance_rounded, SoftPalette.violet600, schoolFacultyList);
        } else if (_selectedCategoryFilter == 'school_guardian') {
          addCategorySection('school_guardian', 'School Guardians', schoolGuardianList.length, Icons.family_restroom_rounded, SoftPalette.purple400, schoolGuardianList);
        } else if (_selectedCategoryFilter == 'revoked') {
          addCategorySection('revoked', 'Revoked Users & Offboarded Employees', revokedList.length, Icons.no_accounts_rounded, SoftPalette.red400, revokedList);
        } else {
          addCategorySection('online', 'Currently Online', onlineList.length, Icons.fiber_manual_record, SoftPalette.green400, onlineList);
          addCategorySection('office', 'Office & Administration', officeList.length, Icons.business_center_rounded, SoftPalette.indigo600, officeList);
          addCategorySection('kitchen', 'Dasterkhawaan & Kitchen', kitchenList.length, Icons.soup_kitchen_rounded, SoftPalette.orange350, kitchenList);
          addCategorySection('dispensary', 'Dispensary Department', dispensaryList.length, Icons.local_hospital_rounded, SoftPalette.blue400, dispensaryList);
          if (madrassaFacultyList.isNotEmpty) addCategorySection('madrassa_faculty', 'Madrassa Faculty', madrassaFacultyList.length, Icons.school_rounded, SoftPalette.teal500, madrassaFacultyList);
          if (madrassaGuardianList.isNotEmpty) addCategorySection('madrassa_guardian', 'Madrassa Guardians', madrassaGuardianList.length, Icons.family_restroom_rounded, SoftPalette.amber300, madrassaGuardianList);
          if (schoolFacultyList.isNotEmpty) addCategorySection('school_faculty', 'School Faculty', schoolFacultyList.length, Icons.account_balance_rounded, SoftPalette.violet600, schoolFacultyList);
          if (schoolGuardianList.isNotEmpty) addCategorySection('school_guardian', 'School Guardians', schoolGuardianList.length, Icons.family_restroom_rounded, SoftPalette.purple400, schoolGuardianList);
          addCategorySection('revoked', 'Revoked Users & Offboarded Employees', revokedList.length, Icons.no_accounts_rounded, SoftPalette.red400, revokedList);
        }

        final activeCategoryKeys = <String>[
          if (onlineList.isNotEmpty) 'online',
          if (officeList.isNotEmpty) 'office',
          if (kitchenList.isNotEmpty) 'kitchen',
          if (dispensaryList.isNotEmpty) 'dispensary',
          if (madrassaFacultyList.isNotEmpty) 'madrassa_faculty',
          if (madrassaGuardianList.isNotEmpty) 'madrassa_guardian',
          if (schoolFacultyList.isNotEmpty) 'school_faculty',
          if (schoolGuardianList.isNotEmpty) 'school_guardian',
          if (revokedList.isNotEmpty) 'revoked',
        ];
        final allCategoriesCollapsed = activeCategoryKeys.isNotEmpty && activeCategoryKeys.every((k) => _collapsedCategories.contains(k));

        return Column(children: [
          Container(
            color: t.bgCard,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        _categoryChip(t, 'All (${list.length})', 'all', Icons.grid_view_rounded, t.accent),
                        const SizedBox(width: 6),
                        _categoryChip(t, 'Online (${onlineList.length})', 'online', Icons.fiber_manual_record, SoftPalette.green400),
                        const SizedBox(width: 6),
                        _categoryChip(t, 'Office (${officeList.length})', 'office', Icons.business_center_rounded, SoftPalette.indigo600),
                        const SizedBox(width: 6),
                        _categoryChip(t, 'Dasterkhawaan (${kitchenList.length})', 'kitchen', Icons.soup_kitchen_rounded, SoftPalette.orange350),
                        const SizedBox(width: 6),
                        _categoryChip(t, 'Dispensary (${dispensaryList.length})', 'dispensary', Icons.local_hospital_rounded, SoftPalette.blue400),
                        const SizedBox(width: 6),
                        if (madrassaFacultyList.isNotEmpty) ...[
                          _categoryChip(t, 'Madrassa Faculty (${madrassaFacultyList.length})', 'madrassa_faculty', Icons.school_rounded, SoftPalette.teal500),
                          const SizedBox(width: 6),
                        ],
                        if (madrassaGuardianList.isNotEmpty) ...[
                          _categoryChip(t, 'Madrassa Guardians (${madrassaGuardianList.length})', 'madrassa_guardian', Icons.family_restroom_rounded, SoftPalette.amber300),
                          const SizedBox(width: 6),
                        ],
                        if (schoolFacultyList.isNotEmpty) ...[
                          _categoryChip(t, 'School Faculty (${schoolFacultyList.length})', 'school_faculty', Icons.account_balance_rounded, SoftPalette.violet600),
                          const SizedBox(width: 6),
                        ],
                        if (schoolGuardianList.isNotEmpty) ...[
                          _categoryChip(t, 'School Guardians (${schoolGuardianList.length})', 'school_guardian', Icons.family_restroom_rounded, SoftPalette.purple400),
                          const SizedBox(width: 6),
                        ],
                        _categoryChip(t, 'Revoked & Offboarded (${revokedList.length})', 'revoked', Icons.no_accounts_rounded, SoftPalette.red400),
                      ],
                    ),
                  ),
                ),
                if (activeCategoryKeys.length > 1) ...[
                  const SizedBox(width: 10),
                  Tooltip(
                    message: allCategoriesCollapsed ? 'Expand all categories' : 'Collapse all categories',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (allCategoriesCollapsed) {
                          _expandAll();
                        } else {
                          _collapseAll(activeCategoryKeys);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6.5),
                        decoration: BoxDecoration(
                          color: t.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: t.bgRule, width: 0.8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              allCategoriesCollapsed ? Icons.unfold_more_rounded : Icons.unfold_less_rounded,
                              size: 14,
                              color: t.accent,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              allCategoriesCollapsed ? 'Expand All' : 'Collapse All',
                              style: TextStyle(
                                color: t.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _refreshData(branchId),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1440),
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 32),
                    itemCount: sectionItems.length,
                    itemBuilder: (ctx, i) {
                      final it = sectionItems[i];
                      if (it.isBanner) {
                        return _buildPendingRequestsBanner(it.bannerList!, branchId, t);
                      }
                      if (it.isHeader) {
                        return _buildCategoryHeader(t, it.categoryKey!, it.title!, it.count!, it.icon!, it.color!, it.isCollapsed);
                      }
                      return _buildCard(it.userData!, branchId, t);
                    },
                  ),
                ),
              ),
            ),
          ),
        ]);
      },
    );
  }

  Color _getStatusColor(String rawStatus) {
    final s = rawStatus.toLowerCase().trim();
    if (s == 'hifz_completed' || s == 'hifz completed') return SoftPalette.indigo550;
    if (s == 'left') return SoftPalette.red400;
    if (s == 'dropped' || s == 'dropped out' || s == 'dropped_out') return SoftPalette.red400;
    if (s == 'archived') return SoftPalette.amber300;
    if (s == 'active') return SoftPalette.green400;
    return SoftPalette.red400;
  }

  bool _isUserOnline(Map<String, dynamic> data) =>
      DeviceInfoService.isUserOnline(data, thresholdMinutes: 5);

  Widget _categoryChip(RoleThemeData t, String label, String catKey, IconData icon, Color color) {
    final active = _selectedCategoryFilter == catKey;
    return GestureDetector(
      onTap: () => setState(() => _selectedCategoryFilter = catKey),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active ? color : color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? color : color.withValues(alpha: 0.25),
            width: active ? 1.2 : 0.8,
          ),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.3),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: active ? SoftPalette.gray50 : color, size: 13),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: active ? SoftPalette.gray50 : color,
                fontSize: 11.5,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryHeader(RoleThemeData t, String key, String title, int count, IconData icon, Color color, bool isCollapsed) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _toggleCategory(key),
          hoverColor: color.withValues(alpha: 0.06),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  color.withValues(alpha: isCollapsed ? 0.08 : 0.14),
                  color.withValues(alpha: isCollapsed ? 0.03 : 0.06),
                  t.bgCard,
                ],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              ),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isCollapsed ? color.withValues(alpha: 0.28) : color.withValues(alpha: 0.45),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: isCollapsed ? Colors.transparent : color.withValues(alpha: 0.08),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              children: [
                // Category Icon Badge
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, color: color, size: 17),
                ),
                const SizedBox(width: 10),
                // Title and Subtitle hint
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: color,
                          letterSpacing: -0.2,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (isCollapsed)
                        Text(
                          'Collapsed · Tap to view $count accounts',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: t.textTertiary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                // Count Badge
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
                  decoration: BoxDecoration(
                    color: isCollapsed ? color.withValues(alpha: 0.18) : color,
                    borderRadius: BorderRadius.circular(12),
                    border: isCollapsed ? Border.all(color: color.withValues(alpha: 0.4), width: 0.8) : null,
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      color: isCollapsed ? color : SoftPalette.gray50,
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                // Smooth Animated Chevron
                AnimatedRotation(
                  turns: isCollapsed ? -0.25 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: color,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCard(Map<String, dynamic> data, String branchId, RoleThemeData t) {
    final itemId = (data['uid'] ?? data['id'] ?? data['docId'] ?? data['patientId'] ?? '').toString();
    final profilePicUrl = data['profilePictureUrl'] as String?;
    final resolvedPatientName = widget.isPatientMode
        ? LocalStorageService.resolveCanonicalPatientName(data)
        : '';
    final name = widget.isPatientMode
        ? (resolvedPatientName.isNotEmpty ? resolvedPatientName : (data['name'] ?? data['patientName'] ?? 'Unknown').toString())
        : resolveUserDisplayName(data, fallback: 'Unknown');
    final bgStr = widget.isPatientMode ? (data['bloodGroup'] ?? '').toString().trim().toUpperCase() : '';
    final hasValidBg = bgStr.isNotEmpty && bgStr != 'N/A' && bgStr != 'NULL';
    final subtitle = widget.isPatientMode
        ? '${data['gender'] ?? 'N/A'} · ${data['age']?.toString() ?? '?'} yrs${hasValidBg ? ' · $bgStr' : ''} · ${BranchLabels.text((data['status'] ?? '').toString(), branchId)}'
        : ((data['role'] as String? ?? 'N/A').toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : (data['role'] as String? ?? 'N/A').toUpperCase());

    final initials = name.trim().isEmpty ? '?' :
        name.trim().split(' ').map((w) => w[0]).take(2).join().toUpperCase();

    final gender = (data['gender'] ?? data['patientGender'] ?? '').toString().toLowerCase();
    final isFemale = gender == 'female';
    final isMale = gender == 'male';

    final rawRole = (data['role'] as String? ?? '').toLowerCase();
    final isGuardianRole = rawRole == 'madrassa parent' || rawRole == 'madrassa guardian';
    final isOnline = _isUserOnline(data);
    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isPendingRestore = (data['restoreRequestStatus'] ?? '').toString().toLowerCase().trim() == 'pending' ||
        data['restoreRequested'] == true;
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true ||
        isPendingRestore;

    final Map<String, dynamic>? devInfo = (data['lastDeviceInfo'] is Map)
        ? Map<String, dynamic>.from(data['lastDeviceInfo'] as Map)
        : ((data['deviceInfo'] is Map) ? Map<String, dynamic>.from(data['deviceInfo'] as Map) : null);

    final effectiveDevInfo = devInfo ?? (isOnline ? {
      'platform': 'Active Device',
      'browser': 'App/Web',
      'os': 'Online Session',
      'iconType': 'unknown',
      'isOnline': true,
    } : null);

    final isChairmanCard = rawRole == 'chairman';
    final isServerDesk = rawRole == 'server' ||
        name.toLowerCase().contains('dispensary') ||
        name.toLowerCase().contains('haji camp') ||
        name.toLowerCase().contains('kapaya') ||
        name.toLowerCase().contains('saddar');
    final username = (data['username'] ?? '').toString().trim();
    final phone = (data['phone'] ?? '').toString().trim();
    final branchDisplay = (data['branchName'] ?? data['branchId'] ?? data['branch'] ?? branchId).toString().trim();
    final zkPin = (data['zkPin'] ?? data['biometricId'] ?? data['pin'] ?? '').toString().trim();
    final isKashif = (data['uid'] == 'e5I5hQJQNpe08MuKmOc937dcMR43' ||
        (data['email']?.toString().toLowerCase().trim() == 'kashif@khi.com') ||
        (data['username']?.toString().toLowerCase().trim() == 'kashif'));

    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        gradient: isChairmanCard
            ? const LinearGradient(
                colors: [SoftPalette.purple900, SoftPalette.orange900, SoftPalette.violet900, SoftPalette.slate900],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              )
            : null,
        color: isChairmanCard
            ? null
            : (isPendingRestore
                ? SoftPalette.amber300.withValues(alpha: 0.08)
                : (isRevoked ? SoftPalette.red400.withValues(alpha: 0.04) : t.bgCard)),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: isChairmanCard
              ? SoftPalette.amber200
              : (isPendingRestore
                  ? SoftPalette.amber300.withValues(alpha: 0.6)
                  : (isRevoked
                      ? SoftPalette.red400.withValues(alpha: 0.35)
                      : (isServerDesk ? SoftPalette.sky500.withValues(alpha: 0.35) : t.bgRule))),
          width: isChairmanCard ? 2.0 : (isPendingRestore ? 1.4 : 0.9),
        ),
        boxShadow: [
          BoxShadow(
            color: isChairmanCard
                ? SoftPalette.amber300.withValues(alpha: 0.30)
                : (isServerDesk ? SoftPalette.sky500.withValues(alpha: 0.05) : SoftPalette.gray900.withValues(alpha: 0.03)),
            blurRadius: isChairmanCard ? 16 : 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          hoverColor: isChairmanCard
              ? SoftPalette.amber200.withValues(alpha: 0.06)
              : t.accent.withValues(alpha: 0.04),
          onTap: () => _openDetail(itemId, branchId),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // Avatar with online badge and tap to enlarge photo
                GestureDetector(
                  onTap: () => _showEnlargedPhotoDialog(context, name, profilePicUrl, (data['role'] ?? 'USER').toString(), t),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: Tooltip(
                      message: 'Tap to enlarge profile photo',
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: isChairmanCard
                                  ? SoftPalette.amber800
                                  : (isServerDesk
                                      ? context.comfort.surfaceSunken
                                      : (isFemale ? context.comfort.dangerBg : (isMale ? context.comfort.surfaceSunken : t.accentMuted))),
                              border: Border.all(
                                color: isChairmanCard
                                    ? SoftPalette.amber200
                                    : (isOnline
                                        ? SoftPalette.green350
                                        : (isServerDesk ? SoftPalette.sky500.withValues(alpha: 0.6) : t.bgRule)),
                                width: isChairmanCard ? 2.2 : (isOnline ? 1.8 : 1.0),
                              ),
                              image: profilePicUrl != null && profilePicUrl.trim().isNotEmpty
                                  ? (() {
                                      final b64Bytes = ImageUploadService.decodeBase64ToBytes(profilePicUrl);
                                      // Decode at the 48 px avatar size, not the photo's full resolution.
                                      final avatarPx = (48 * MediaQuery.devicePixelRatioOf(context)).round();
                                      if (b64Bytes != null) {
                                        return DecorationImage(image: ResizeImage(MemoryImage(b64Bytes), width: avatarPx), fit: BoxFit.cover);
                                      }
                                      if (profilePicUrl.startsWith('http://') || profilePicUrl.startsWith('https://')) {
                                        return DecorationImage(image: ResizeImage(NetworkImage(profilePicUrl), width: avatarPx), fit: BoxFit.cover);
                                      }
                                      return null;
                                    })()
                                  : null,
                              boxShadow: [
                                BoxShadow(
                                  color: isChairmanCard
                                      ? SoftPalette.amber300.withValues(alpha: 0.35)
                                      : (isOnline ? SoftPalette.green350.withValues(alpha: 0.2) : t.accent.withValues(alpha: 0.08)),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            alignment: Alignment.center,
                            child: (profilePicUrl == null || profilePicUrl.trim().isEmpty)
                                ? (isChairmanCard
                                    ? const Text('👑', style: TextStyle(fontSize: 22))
                                    : (isServerDesk
                                        ? const Icon(Icons.dns_rounded, size: 24, color: SoftPalette.sky500)
                                        : (isFemale
                                            ? const Icon(Icons.face_3_rounded, size: 26, color: SoftPalette.pink500)
                                            : (isMale
                                                ? const Icon(Icons.face_6_rounded, size: 26, color: SoftPalette.sky500)
                                                : Text(initials, style: TextStyle(color: t.accent, fontWeight: FontWeight.w900, fontSize: 16))))))
                                : null,
                          ),
                          if (isOnline)
                            Positioned(
                              right: 0,
                              bottom: 0,
                              child: Container(
                                width: 14,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: SoftPalette.green350,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: isChairmanCard ? SoftPalette.purple900 : t.bgCard,
                                    width: 2.2,
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: SoftPalette.green350A40,
                                      blurRadius: 4,
                                      spreadRadius: 1,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                // Center Info
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Name row + status badges
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Text(
                            name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: isChairmanCard ? SoftPalette.yellow50m : (isRevoked ? SoftPalette.red550 : t.textPrimary),
                              decoration: isRevoked ? TextDecoration.lineThrough : null,
                              height: 1.2,
                              letterSpacing: isChairmanCard ? 0.3 : 0,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (isChairmanCard)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [SoftPalette.orange600, SoftPalette.orange800],
                                ),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: SoftPalette.yellow200, width: 0.8),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text('👑 ', style: TextStyle(fontSize: 9)),
                                  Text('CHAIRMAN', style: TextStyle(color: SoftPalette.yellow150, fontSize: 9.5, fontWeight: FontWeight.w900)),
                                ],
                              ),
                            )
                          else if (isServerDesk && rawRole == 'server')
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.sky500.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: SoftPalette.sky500.withValues(alpha: 0.4), width: 0.6),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.dns_rounded, size: 10, color: SoftPalette.sky500),
                                  SizedBox(width: 4),
                                  Text('SERVER DESK', style: TextStyle(color: SoftPalette.sky500, fontSize: 9.5, fontWeight: FontWeight.w900)),
                                ],
                              ),
                            ),
                          if (isOnline)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.green350.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: SoftPalette.green350.withValues(alpha: 0.4), width: 0.6),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.circle, size: 6, color: SoftPalette.green350),
                                  SizedBox(width: 4),
                                  Text('ONLINE', style: TextStyle(color: SoftPalette.green400, fontSize: 9, fontWeight: FontWeight.w800)),
                                ],
                              ),
                            ),
                          if (widget.isPatientMode) ...[
                            Builder(builder: (_) {
                              final staffInfo = StaffPatientLinkService.getStaffInfoForPatient(
                                cnic: data['cnic']?.toString() ?? data['guardianCnic']?.toString(),
                                name: name,
                              );
                              if (staffInfo != null) {
                                return StaffPatientLinkService.buildStaffBadge(
                                  staffInfo,
                                  isDark: Theme.of(context).brightness == Brightness.dark,
                                );
                              }
                              return const SizedBox.shrink();
                            }),
                          ],
                          if (isPendingRestore)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.amber300.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: SoftPalette.amber300, width: 0.8),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.mark_email_unread_rounded, size: 10, color: SoftPalette.amber200),
                                  SizedBox(width: 4),
                                  Text(
                                    'RESTORE REQUESTED',
                                    style: TextStyle(color: SoftPalette.amber200, fontSize: 9, fontWeight: FontWeight.w900),
                                  ),
                                ],
                              ),
                            )
                          else if (data['isEmployeeRecord'] == true)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.purple550.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: SoftPalette.purple550.withValues(alpha: 0.4), width: 0.6),
                              ),
                              child: const Text(
                                'OFFBOARDED EMPLOYEE',
                                style: TextStyle(color: SoftPalette.purple400, fontSize: 9, fontWeight: FontWeight.bold),
                              ),
                            )
                          else if (isRevoked)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.red400.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: SoftPalette.red400.withValues(alpha: 0.4), width: 0.6),
                              ),
                              child: const Text(
                                'REVOKED USER',
                                style: TextStyle(color: SoftPalette.red400, fontSize: 9, fontWeight: FontWeight.bold),
                              ),
                            )
                          else if (status == 'corrupted' || data['isCorruptedOrOrphanAuth'] == true)
                            InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () => _healSingleAccount(data),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: SoftPalette.red400.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: SoftPalette.red400, width: 0.8),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.auto_fix_high_rounded, size: 10, color: SoftPalette.red400),
                                    SizedBox(width: 4),
                                    Text(
                                      'CORRUPTED · HEAL',
                                      style: TextStyle(color: SoftPalette.red400, fontSize: 9, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else if (status != 'active' && status.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: _getStatusColor(status).withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                status.replaceAll('_', ' ').toUpperCase(),
                                style: TextStyle(color: _getStatusColor(status), fontSize: 9, fontWeight: FontWeight.bold),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      // Subtitle row: Role + Username
                      Row(
                        children: [
                          if (!widget.isPatientMode && username.isNotEmpty) ...[
                            Text(
                              '@$username',
                              style: TextStyle(
                                fontSize: 12,
                                color: isChairmanCard ? SoftPalette.yellow150.withValues(alpha: 0.8) : t.textSecondary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text('•', style: TextStyle(color: t.textTertiary, fontSize: 12)),
                            const SizedBox(width: 8),
                          ],
                          Flexible(
                            child: Text(
                              subtitle,
                              style: TextStyle(
                                fontSize: 12,
                                color: isChairmanCard ? SoftPalette.amber200 : t.accent,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      // Metadata chips row (Branch, Phone, PIN, Device)
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (branchDisplay.isNotEmpty && branchDisplay != 'all' && branchDisplay != 'global')
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: t.bgCardAlt,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: t.bgRule, width: 0.5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.location_on_outlined, size: 10, color: t.textSecondary),
                                  const SizedBox(width: 3),
                                  Text(
                                    branchDisplay.toUpperCase(),
                                    style: TextStyle(color: t.textSecondary, fontSize: 9.5, fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),
                          if (phone.isNotEmpty && phone != 'N/A')
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: t.bgCardAlt,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: t.bgRule, width: 0.5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.phone_outlined, size: 10, color: t.textSecondary),
                                  const SizedBox(width: 3),
                                  Text(
                                    phone,
                                    style: TextStyle(color: t.textSecondary, fontSize: 9.5, fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),
                          if (zkPin.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: SoftPalette.sky500.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: SoftPalette.sky500.withValues(alpha: 0.3), width: 0.5),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.pin_outlined, size: 10, color: SoftPalette.sky500),
                                  const SizedBox(width: 3),
                                  Text(
                                    'PIN: $zkPin',
                                    style: const TextStyle(color: SoftPalette.sky500, fontSize: 9.5, fontWeight: FontWeight.w700),
                                  ),
                                ],
                              ),
                            ),
                          if (effectiveDevInfo != null)
                            DeviceBadgeWidget(
                              deviceInfo: effectiveDevInfo,
                              compact: true,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                // Action Hub Toolbar
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  decoration: BoxDecoration(
                    color: isChairmanCard ? SoftPalette.gray50.withValues(alpha: 0.08) : t.bg.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isChairmanCard ? SoftPalette.gray50.withValues(alpha: 0.16) : t.bgRule,
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!widget.isPatientMode && _canManageUserAccess(data)) ...[
                        if (isKashif || status == 'corrupted' || data['isCorruptedOrOrphanAuth'] == true) ...[
                          Tooltip(
                            message: isKashif ? 'Heal & Fully Activate Kashif Account' : 'Heal & Upload Account to Cloud',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () async {
                                if (isKashif) {
                                  await _triggerHealKashif();
                                } else {
                                  await _healSingleAccount(data);
                                }
                              },
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: SoftPalette.emerald350.withValues(alpha: 0.18),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: SoftPalette.emerald350, width: 1.0),
                                ),
                                alignment: Alignment.center,
                                child: const Icon(Icons.auto_fix_high_rounded, size: 16, color: SoftPalette.emerald350),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        // Quick Lock/Unlock toggle
                        if (!isGuardianRole)
                          Tooltip(
                            message: isPendingRestore
                                ? 'Allow Access (Restore Requested)'
                                : (isRevoked ? 'Allow / Restore App Access' : 'Revoke App Access'),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () => _showQuickRevokeDialog(data, branchId, t),
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: isPendingRestore
                                      ? SoftPalette.emerald350.withValues(alpha: 0.18)
                                      : (isRevoked ? SoftPalette.green400.withValues(alpha: 0.14) : SoftPalette.red400.withValues(alpha: 0.12)),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: isPendingRestore
                                        ? SoftPalette.emerald350
                                        : (isRevoked ? SoftPalette.green400 : SoftPalette.red400),
                                    width: 0.8,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  isPendingRestore
                                      ? Icons.check_circle_rounded
                                      : (isRevoked ? Icons.lock_open_rounded : Icons.lock_person_rounded),
                                  size: 16,
                                  color: isPendingRestore
                                      ? SoftPalette.emerald350
                                      : (isRevoked ? SoftPalette.green400 : SoftPalette.red400),
                                ),
                              ),
                            ),
                          )
                        else
                          Tooltip(
                            message: 'Update Student / Guardian Status',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () => _showGuardianStatusDialog(data, branchId, t),
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: SoftPalette.teal500.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: SoftPalette.teal500.withValues(alpha: 0.5), width: 0.8),
                                ),
                                alignment: Alignment.center,
                                child: const Icon(Icons.school_rounded, size: 16, color: SoftPalette.teal500),
                              ),
                            ),
                          ),
                        const SizedBox(width: 4),
                        // Primary Edit Button
                        Tooltip(
                          message: 'Edit Profile & Credentials',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap: () => _openDetail(itemId, branchId),
                            child: Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: isChairmanCard ? SoftPalette.amber200.withValues(alpha: 0.18) : t.accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(
                                  color: isChairmanCard ? SoftPalette.amber200.withValues(alpha: 0.6) : t.accent.withValues(alpha: 0.5),
                                  width: 0.8,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Icon(Icons.edit_rounded, size: 16, color: isChairmanCard ? SoftPalette.amber200 : t.accent),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        // Overflow Popup Menu for Medical History & Delete
                        PopupMenuButton<String>(
                          icon: Container(
                            width: 30,
                            height: 34,
                            alignment: Alignment.center,
                            child: Icon(Icons.more_vert_rounded, size: 18, color: isChairmanCard ? SoftPalette.gray50A70 : t.textSecondary),
                          ),
                          tooltip: 'More actions',
                          color: t.bgCard,
                          surfaceTintColor: Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(color: t.bgRule),
                          ),
                          onSelected: (val) {
                            if (val == 'detail') {
                              _openDetail(itemId, branchId);
                            } else if (val == 'sync_cloud') {
                              _healSingleAccount(data);
                            } else if (val == 'heal_kashif') {
                              _triggerHealKashif();
                            } else if (val == 'medical') {
                              StaffPatientLinkService.openStaffMedicalHistory(
                                context,
                                name: name,
                                cnic: data['cnic']?.toString(),
                                branchId: branchId,
                                role: data['role']?.toString(),
                              );
                            } else if (val == 'delete') {
                              _showQuickDeleteUserDialog(data, branchId, t);
                            } else if (val == 'guardian_status') {
                              _showGuardianStatusDialog(data, branchId, t);
                            }
                          },
                          itemBuilder: (ctx) => [
                            PopupMenuItem(
                              value: 'detail',
                              child: Row(
                                children: [
                                  Icon(Icons.person_pin_rounded, size: 17, color: t.accent),
                                  const SizedBox(width: 10),
                                  Text('View Profile', style: TextStyle(color: t.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                                ],
                              ),
                            ),
                            PopupMenuItem(
                              value: 'sync_cloud',
                              child: Row(
                                children: [
                                  Icon(Icons.cloud_upload_rounded, size: 17, color: SoftPalette.emerald350),
                                  const SizedBox(width: 10),
                                  Text('Sync to Cloud', style: TextStyle(color: t.textPrimary, fontSize: 13, fontWeight: FontWeight.w600)),
                                ],
                              ),
                            ),
                            if (isKashif)
                              const PopupMenuItem(
                                value: 'heal_kashif',
                                child: Row(
                                  children: [
                                    Icon(Icons.healing_rounded, size: 17, color: SoftPalette.emerald350),
                                    SizedBox(width: 10),
                                    Text('Heal Kashif Account', style: TextStyle(color: SoftPalette.emerald350, fontSize: 13, fontWeight: FontWeight.bold)),
                                  ],
                                ),
                              ),
                            if (isGuardianRole)
                              PopupMenuItem(
                                value: 'guardian_status',
                                child: const Row(
                                  children: [
                                    Icon(Icons.school_rounded, size: 17, color: SoftPalette.teal500),
                                    SizedBox(width: 10),
                                    Text('Update Status', style: TextStyle(color: SoftPalette.teal500, fontSize: 13, fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              )
                            else
                              PopupMenuItem(
                                value: 'medical',
                                child: const Row(
                                  children: [
                                    Icon(Icons.medical_services_outlined, size: 17, color: SoftPalette.teal500),
                                    SizedBox(width: 10),
                                    Text('Medical History', style: TextStyle(color: SoftPalette.teal500, fontSize: 13, fontWeight: FontWeight.w600)),
                                  ],
                                ),
                              ),
                            const PopupMenuDivider(),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Row(
                                children: [
                                  Icon(Icons.delete_forever_rounded, size: 17, color: SoftPalette.red400),
                                  SizedBox(width: 10),
                                  Text('Delete Account', style: TextStyle(color: SoftPalette.red400, fontSize: 13, fontWeight: FontWeight.w700)),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ] else
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => _openDetail(itemId, branchId),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                            decoration: BoxDecoration(
                              color: t.accent.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(9),
                              border: Border.all(color: t.accent.withValues(alpha: 0.3), width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text('View', style: TextStyle(color: t.accent, fontSize: 12, fontWeight: FontWeight.bold)),
                                const SizedBox(width: 2),
                                Icon(Icons.chevron_right_rounded, color: t.accent, size: 16),
                              ],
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
      ),
    );
  }

  Future<void> _showGuardianStatusDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final itemId = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString();
    final currentStatus = (data['status'] ?? data['studentStatus'] ?? 'active').toString().toLowerCase().trim();

    String selectedStatus = currentStatus;
    final reasonCtrl = TextEditingController();

    final statusOptions = [
      {'key': 'active', 'label': 'Active Student / Guardian', 'color': SoftPalette.green400, 'icon': Icons.check_circle_rounded},
      {'key': 'hifz_completed', 'label': 'Hifz Completed', 'color': SoftPalette.indigo550, 'icon': Icons.workspace_premium_rounded},
      {'key': 'left', 'label': 'Left Madrassa', 'color': SoftPalette.red400, 'icon': Icons.exit_to_app_rounded},
      {'key': 'dropped', 'label': 'Dropped Out', 'color': SoftPalette.red400, 'icon': Icons.person_off_rounded},
      {'key': 'archived', 'label': 'Archived', 'color': SoftPalette.amber300, 'icon': Icons.archive_rounded},
    ];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final currentOpt = statusOptions.firstWhere((o) => o['key'] == selectedStatus, orElse: () => statusOptions[0]);
          return Dialog(
            backgroundColor: t.bgCard,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: (currentOpt['color'] as Color).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(currentOpt['icon'] as IconData, color: currentOpt['color'] as Color, size: 24),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Madrassa Guardian Status',
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: t.textPrimary),
                            ),
                            Text(
                              'Update enrolment status for @${data['username'] ?? 'Guardian'}',
                              style: TextStyle(fontSize: 12, color: t.textTertiary),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text('Select Student / Guardian Status', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: t.textSecondary)),
                  const SizedBox(height: 8),
                  ...statusOptions.map((opt) {
                    final isSelected = selectedStatus == opt['key'];
                    final optColor = opt['color'] as Color;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      decoration: BoxDecoration(
                        color: isSelected ? optColor.withValues(alpha: 0.1) : t.bg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isSelected ? optColor : t.bgRule,
                          width: isSelected ? 1.5 : 0.8,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        leading: Icon(opt['icon'] as IconData, color: optColor, size: 20),
                        title: Text(
                          opt['label'] as String,
                          style: TextStyle(
                            fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                            color: isSelected ? optColor : t.textPrimary,
                            fontSize: 13.5,
                          ),
                        ),
                        trailing: isSelected ? Icon(Icons.check_circle_rounded, color: optColor, size: 18) : null,
                        onTap: () => setS(() => selectedStatus = opt['key'] as String),
                      ),
                    );
                  }),
                  const SizedBox(height: 12),
                  Text('Remarks / Reason (Optional)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: t.textSecondary)),
                  const SizedBox(height: 6),
                  TextField(
                    controller: reasonCtrl,
                    style: TextStyle(fontSize: 13, color: t.textPrimary),
                    decoration: InputDecoration(
                      hintText: 'e.g. Completed Hifz exam / Relocated to another city',
                      hintStyle: TextStyle(color: t.textTertiary, fontSize: 12),
                      filled: true,
                      fillColor: t.bg,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: t.bgRule)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: t.bgRule)),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: currentOpt['color'] as Color,
                            foregroundColor: SoftPalette.gray50,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Update Status', style: TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (confirm != true) return;

    final reason = reasonCtrl.text.trim();
    final isReadOnly = selectedStatus != 'active';

    final updates = <String, dynamic>{
      'status': selectedStatus,
      'studentStatus': selectedStatus,
      'accountStatus': selectedStatus,
      'isReadOnly': isReadOnly,
      'statusReason': reason.isNotEmpty ? reason : 'Status updated to $selectedStatus',
      'statusUpdatedAt': FieldValue.serverTimestamp(),
    };

    try {
      await LocalStorageService.saveUserOffline(
        uid: itemId,
        branchId: branchId,
        userData: {...data, ...updates, 'uid': itemId, 'branchId': branchId},
      );

      if (!itemId.startsWith('local-')) {
        await FirebaseFirestore.instance.collection('users').doc(itemId).set(updates, SetOptions(merge: true));
      }

      if (mounted) {
        setState(() {});
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Guardian status updated to ${selectedStatus.replaceAll('_', ' ').toUpperCase()}'),
            backgroundColor: SoftPalette.green500,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to update status: $e'), backgroundColor: SoftPalette.red400),
        );
      }
    }
  }

  Future<void> _openDetail(String itemId, String branchId) async {
    if (_localBox == null) return;
    if (widget.isPatientMode) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => PatientDetailScreen(
        patientId: itemId, isOnline: true, localBox: _localBox!,
        branchId: branchId, doctorId: '', isAdmin: true,
      )));
      if (mounted) {
        setState(() {});
      }
      return;
    }
    String curRole = '';
    try {
      curRole = RoleThemeScope.dataOf(context).roleLabel;
    } catch (_) {}

    // Find target user
    Map<String, dynamic>? targetUser = LocalStorageService.getLocalUserByUid(itemId);
    if (targetUser == null && Hive.isBoxOpen(LocalStorageService.usersBox)) {
      final uBox = Hive.box(LocalStorageService.usersBox);
      final raw = uBox.get(itemId) ?? uBox.get('user:$itemId');
      if (raw is Map) {
        targetUser = Map<String, dynamic>.from(raw);
      } else {
        for (final v in uBox.values) {
          if (v is Map && (v['id'] == itemId || v['uid'] == itemId || v['username'] == itemId || v['docId'] == itemId)) {
            targetUser = Map<String, dynamic>.from(v);
            break;
          }
        }
      }
    }
    if (targetUser == null && _localBox != null) {
      final raw = _localBox!.get(itemId) ?? _localBox!.get('user:$itemId');
      if (raw is Map) {
        targetUser = Map<String, dynamic>.from(raw);
      }
    }
    if (targetUser == null && !itemId.startsWith('local-')) {
      try {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(itemId)
            .get()
            .timeout(const Duration(seconds: 3));
        if (doc.exists && doc.data() != null) {
          targetUser = Map<String, dynamic>.from(doc.data()!);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    targetUser ??= <String, dynamic>{};
    final targetRole = (targetUser['role'] ?? targetUser['accountType'] ?? '').toString().toLowerCase().trim();
    if (targetRole == 'chairman' && !_isChairmanActor()) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: const Text("Access Denied: Only the Chairman is allowed to access the Chairman's account."),
          backgroundColor: SoftPalette.red550,
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    if (widget.isPatientMode) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => PatientDetailScreen(
        patientId: itemId, isOnline: true, localBox: _localBox!,
        branchId: branchId, doctorId: '', isAdmin: true,
      )));
    } else {
      final roleData = RoleThemeScope.of(context);
      await Navigator.push(context, MaterialPageRoute(builder: (_) => RoleThemeScope(
        role: roleData,
        child: UserDetailScreen(
          userId: itemId, branchId: branchId, localBox: _localBox!, isOnline: true,
          currentUserRole: curRole,
        ),
      )));
      if (mounted) {
        setState(() {});
      }
    }
  }

  bool _isChairmanActor() {
    if (widget.currentUserRole != null && widget.currentUserRole!.toLowerCase().trim() == 'chairman') {
      return true;
    }
    try {
      final label = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
      if (label == 'chairman') return true;
    } catch (_) {}

    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser != null) {
      final uid = currentUser.uid;
      final email = currentUser.email?.toLowerCase().trim();
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final box = Hive.box(LocalStorageService.usersBox);
        final uDoc = box.get(uid) ?? box.get('user:$uid') ?? (email != null ? box.get('user:$email') : null);
        if (uDoc is Map) {
          final r = (uDoc['role'] ?? uDoc['type'] ?? uDoc['accountType'] ?? '').toString().toLowerCase().trim();
          if (r == 'chairman') return true;
        }
      }
    }

    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final r1 = (box.get('user_role') ?? box.get('role'))?.toString().toLowerCase().trim() ?? '';
        if (r1 == 'chairman') return true;

        final uMap = box.get('user_data') ?? box.get('currentUser') ?? box.get('active_user');
        if (uMap is Map) {
          final r2 = (uMap['role'] ?? uMap['type'] ?? uMap['accountType'] ?? '').toString().toLowerCase().trim();
          if (r2 == 'chairman') return true;
        }
      }
    } catch (_) {}

    try {
      final currentUid = FirebaseAuth.instance.currentUser?.uid;
      if (currentUid != null && currentUid.isNotEmpty) {
        final local = LocalStorageService.getLocalUserByUid(currentUid);
        if (local != null) {
          final r = (local['role'] ?? local['type'] ?? local['accountType'] ?? '').toString().toLowerCase().trim();
          if (r == 'chairman') return true;
        }
      }
    } catch (_) {}

    return false;
  }

  String _getActorRole() {
    if (widget.currentUserRole != null && widget.currentUserRole!.isNotEmpty) {
      return widget.currentUserRole!.toLowerCase().trim();
    }
    try {
      final label = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
      if (label.isNotEmpty) return label;
    } catch (_) {}

    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser != null) {
      final uid = currentUser.uid;
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final uDoc = Hive.box(LocalStorageService.usersBox).get(uid);
        if (uDoc is Map) {
          final r = (uDoc['role'] ?? '').toString().toLowerCase().trim();
          if (r.isNotEmpty) return r;
        }
      }
    }

    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final r1 = (box.get('user_role') ?? box.get('role'))?.toString().toLowerCase().trim() ?? '';
        if (r1.isNotEmpty) return r1;

        final uMap = box.get('user_data') ?? box.get('currentUser') ?? box.get('active_user');
        if (uMap is Map) {
          final r2 = (uMap['role'] ?? '').toString().toLowerCase().trim();
          if (r2.isNotEmpty) return r2;
        }
      }
    } catch (_) {}

    return 'admin';
  }

  bool _canManageUserAccess(Map<String, dynamic> targetData) {
    final targetRole = (targetData['role'] as String? ?? '').toLowerCase().trim();

    // Only Chairman can manage or edit the Chairman account.
    if (targetRole == 'chairman') {
      return _isChairmanActor();
    }

    final actorRole = _getActorRole();
    const allowedRoles = {'chairman', 'global admin', 'admin', 'ceo', 'hq manager', 'branch manager', 'supervisor'};
    return allowedRoles.contains(actorRole);
  }

  Future<void> _showQuickDeleteUserDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    if (!_canManageUserAccess(data)) {
      final roleName = (data['role'] as String? ?? 'User').toUpperCase();
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text((data['role']?.toString().toLowerCase().trim() == 'chairman')
              ? 'Access Denied: The Chairman account can NEVER be deleted or removed.'
              : 'Access Denied: You do not have permission to delete $roleName accounts.'),
          backgroundColor: SoftPalette.red550,
        ),
      );
      return;
    }

    final userName = data['name'] ?? data['username'] ?? 'User';
    final targetUid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString();
    final usernameLower = (data['usernameLower'] ?? data['username'] ?? '').toString().trim().toLowerCase();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.bgCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            const Icon(Icons.delete_forever_rounded, color: SoftPalette.red400, size: 28),
            const SizedBox(width: 10),
            Text('Delete Account', style: TextStyle(color: t.textPrimary, fontWeight: FontWeight.bold, fontSize: 18)),
          ],
        ),
        content: Text(
          'Are you sure you want to PERMANENTLY delete the account for "$userName"? This will remove their credentials and access completely.',
          style: TextStyle(color: t.textSecondary, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text('Delete Permanently'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SoftPalette.red400,
              foregroundColor: SoftPalette.gray50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final targetEmail = (data['email'] ?? '').toString().trim();
      final targetPass = (data['password'] ?? '').toString().trim();
      bool authDeleted = false;

      if (targetEmail.isNotEmpty && targetPass.isNotEmpty) {
        try {
          const appName = 'AdminDeleteAuthApp';
          FirebaseApp? secondaryApp;
          try {
            secondaryApp = Firebase.app(appName);
          } catch (_) {
            secondaryApp = await Firebase.initializeApp(
              name: appName,
              options: Firebase.app().options,
            );
          }

          final secondaryAuth = FirebaseAuth.instanceFor(app: secondaryApp);
          final creds = await secondaryAuth.signInWithEmailAndPassword(email: targetEmail, password: targetPass);
          final targetUser = creds.user;
          if (targetUser == null) {
            throw Exception('Firebase Auth user not found for $targetEmail.');
          }
          await targetUser.delete();
          await OfflineAuthService.clearCredentialsForUser(targetEmail);
          await secondaryAuth.signOut();
          authDeleted = true;
        } catch (e) {
          debugPrint('[UsersPage] Auth delete skipped or failed: $e');
        }
      }

      // Purge from local Hive storage boxes
      for (final boxName in [LocalStorageService.usersBox, 'local', 'app_settings']) {
        try {
          if (!Hive.isBoxOpen(boxName)) continue;
          final box = Hive.box(boxName);
          // Delete by all possible key formats
          final directKeys = <String>{
            if (targetUid.isNotEmpty) ...[targetUid, 'user:$targetUid'],
            if (usernameLower.isNotEmpty) ...[usernameLower, 'user:$usernameLower'],
            if (email.isNotEmpty) ...[email, 'user:$email'],
          };
          for (final dk in directKeys) {
            if (box.containsKey(dk)) await box.delete(dk);
          }
          // Scan remaining entries for matching uid/email/username
          final keysToDelete = <dynamic>[];
          for (final key in box.keys) {
            final val = box.get(key);
            if (val is Map) {
              final uidVal = (val['uid'] ?? val['id'] ?? '').toString().trim();
              final uNameVal = (val['username'] ?? '').toString().toLowerCase().trim();
              final uNameLowerVal = (val['usernameLower'] ?? '').toString().toLowerCase().trim();
              final emailVal = (val['email'] ?? '').toString().toLowerCase().trim();
              if ((targetUid.isNotEmpty && uidVal == targetUid) ||
                  (usernameLower.isNotEmpty && (uNameVal == usernameLower || uNameLowerVal == usernameLower)) ||
                  (email.isNotEmpty && emailVal == email)) {
                keysToDelete.add(key);
              }
            }
          }
          for (final k in keysToDelete) {
            await box.delete(k);
          }
          await box.flush();
        } catch (e) {
          debugPrint('[UsersPage] Box purge notice for $boxName: $e');
        }
      }

      // Clear offline credentials for all identifiers
      try {
        if (targetUid.isNotEmpty) await OfflineAuthService.clearCredentialsForUser(targetUid);
        if (email.isNotEmpty) await OfflineAuthService.clearCredentialsForUser(email);
        if (usernameLower.isNotEmpty) await OfflineAuthService.clearCredentialsForUser(usernameLower);
      } catch (_) {}

      // Permanent Firebase Auth deletion
      await AuthService.deleteAuthUser(
        uid: targetUid,
        email: email,
        username: usernameLower,
        password: (data['password'] ?? '').toString(),
        branchId: branchId,
      );

      await LocalStorageService.deleteUserOffline(
        uid: targetUid,
        branchId: branchId,
        email: email,
        username: usernameLower,
      );

      // Bi-directional Employee & Biometric purge
      await FinanceLocalStorage.syncBiDirectionalOffboarding(
        userId: targetUid,
        cnic: (data['cnic'] ?? data['identification'])?.toString(),
        performedBy: widget.currentUserRole ?? 'UserAdmin',
      );
      await FinanceLocalStorage.purgeEmployeeForDeletedUser(targetUid);

      // Direct Online Purge from Firestore
      final firestore = FirebaseFirestore.instance;
      final identifiers = <String>{
        if (targetUid.isNotEmpty) targetUid,
        if (usernameLower.isNotEmpty) usernameLower,
        if (email.isNotEmpty) email,
      };

      final deletePayload = {
        'isDeleted': true,
        'status': 'deleted',
        'accountStatus': 'deleted',
        'deletedAt': FieldValue.serverTimestamp(),
      };

      final batch = firestore.batch();
      final seenPaths = <String>{};

      void addBatchSet(DocumentReference ref) {
        if (seenPaths.add(ref.path)) {
          batch.set(ref, deletePayload, SetOptions(merge: true));
        }
      }

      for (final id in identifiers) {
        addBatchSet(firestore.collection('users').doc(id));
        if (branchId.isNotEmpty && branchId != 'all') {
          addBatchSet(firestore.collection('branches').doc(branchId).collection('users').doc(id));
        }
      }

      if (usernameLower.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('usernameLower', isEqualTo: usernameLower).get();
          for (final doc in snap.docs) {
            addBatchSet(doc.reference);
          }
        } catch (_) {}
      }

      if (email.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('email', isEqualTo: email).get();
          for (final doc in snap.docs) {
            addBatchSet(doc.reference);
          }
        } catch (_) {}
      }

      if (targetUid.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('uid', isEqualTo: targetUid).get();
          for (final doc in snap.docs) {
            addBatchSet(doc.reference);
          }
        } catch (_) {}
      }

      try {
        if (targetUid.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('uid', isEqualTo: targetUid).get();
          for (final doc in gSnap.docs) {
            addBatchSet(doc.reference);
          }
        }
        if (email.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('email', isEqualTo: email).get();
          for (final doc in gSnap.docs) {
            addBatchSet(doc.reference);
          }
        }
        if (usernameLower.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('usernameLower', isEqualTo: usernameLower).get();
          for (final doc in gSnap.docs) {
            addBatchSet(doc.reference);
          }
        }
      } catch (_) {}

      try {
        await batch.commit();
      } catch (e) {
        debugPrint('[Users] Online purge batch failed: $e');
      }

      try {
        SyncService().triggerUpload(urgent: true);
      } catch (_) {}

      final deleteMessage = authDeleted
          ? 'Account "$userName" has been permanently deleted.'
          : 'Account "$userName" was removed from the app and server records. Firebase Auth cleanup was skipped because the stored password was missing or invalid.';

      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(deleteMessage),
            backgroundColor: SoftPalette.red550,
          ),
        );
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Error deleting account: $e'),
            backgroundColor: SoftPalette.red550,
          ),
        );
      }
    }
  }

  Widget _buildPendingRequestsBanner(List<Map<String, dynamic>> pendingList, String branchId, RoleThemeData t) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SoftPalette.amber300.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: SoftPalette.amber300.withValues(alpha: 0.45), width: 1.2),
        boxShadow: [
          BoxShadow(color: SoftPalette.amber300.withValues(alpha: 0.1), blurRadius: 10, offset: const Offset(0, 3)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: SoftPalette.amber300.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.notifications_active_rounded, color: SoftPalette.amber200, size: 18),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Access Restore Requests (${pendingList.length})',
                  style: const TextStyle(
                    color: SoftPalette.amber200,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: SoftPalette.amber300,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'REQUIRES HQ APPROVAL',
                  style: TextStyle(color: SoftPalette.gray900, fontSize: 9, fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ...pendingList.map((user) {
            final uName = (user['name'] ?? user['username'] ?? 'User').toString();
            final uBranch = (user['branchId'] ?? branchId).toString();
            final uReason = (user['restoreRequestReason'] ?? 'No remarks provided').toString();
            final uRole = (user['role'] ?? 'User').toString();

            return Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: t.bgCard,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SoftPalette.amber300.withValues(alpha: 0.25)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                uName,
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: t.textPrimary),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: t.accentMuted,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(uRole, style: TextStyle(fontSize: 9, color: t.accent, fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Branch: $uBranch · "$uReason"',
                          style: TextStyle(fontSize: 11, color: t.textSecondary, fontStyle: FontStyle.italic),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => _rejectUserAccess(user, branchId, t),
                    icon: const Icon(Icons.cancel_outlined, size: 14),
                    label: const Text('Reject'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: SoftPalette.red400,
                      side: BorderSide(color: SoftPalette.red400.withValues(alpha: 0.6)),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: () => _allowUserAccess(user, branchId, t),
                    icon: const Icon(Icons.check_circle_rounded, size: 14),
                    label: const Text('Allow'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: SoftPalette.emerald350,
                      foregroundColor: SoftPalette.gray50,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      elevation: 0,
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Future<void> _showQuickRevokeDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    if (!_canManageUserAccess(data)) {
      final roleName = (data['role'] as String? ?? 'User').toUpperCase();
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('Access Denied: You do not have permission to alter access for $roleName accounts.'),
          backgroundColor: SoftPalette.red550,
        ),
      );
      return;
    }

    // If this is an employee record (from local_employees)
    if (data['isEmployeeRecord'] == true) {
      await _showReactivateEmployeeDialog(data, branchId, t);
      return;
    }

    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isPendingRestore = (data['restoreRequestStatus'] ?? '').toString().toLowerCase().trim() == 'pending' ||
        data['restoreRequested'] == true;
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true ||
        isPendingRestore;

    if (isPendingRestore) {
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: t.bgCard,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: SoftPalette.amber300.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.notifications_active_rounded, color: SoftPalette.amber200, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Access Restore Request',
                  style: TextStyle(color: t.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Review access restore request for @${data['name'] ?? data['username'] ?? 'User'}.', style: TextStyle(color: t.textSecondary, fontSize: 13)),
              if (data['restoreRequestReason'] != null && data['restoreRequestReason'].toString().isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(8)),
                  child: Text('User Note: "${data['restoreRequestReason']}"', style: TextStyle(color: t.textTertiary, fontSize: 12, fontStyle: FontStyle.italic)),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'reject'),
              icon: const Icon(Icons.cancel_outlined, size: 16),
              label: const Text('Reject'),
              style: OutlinedButton.styleFrom(foregroundColor: SoftPalette.red400),
            ),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'allow'),
              icon: const Icon(Icons.check_circle_rounded, size: 16),
              label: const Text('Allow & Restore'),
              style: ElevatedButton.styleFrom(backgroundColor: SoftPalette.emerald350, foregroundColor: SoftPalette.gray50),
            ),
          ],
        ),
      );
      if (choice == 'allow') {
        await _allowUserAccess(data, branchId, t);
      } else if (choice == 'reject') {
        await _rejectUserAccess(data, branchId, t);
      }
      return;
    }

    if (isRevoked) {
      // Allow / Restore user access
      await _allowUserAccess(data, branchId, t);
    } else {
      // Explicitly REVOKE user app access (distinct from employee offboarding)
      await _showRevokeAccessDialog(data, branchId, t);
    }
  }

  /// Explicitly Revoke a User's App Access
  Future<void> _showRevokeAccessDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final uid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString();
    final name = (data['name'] ?? data['username'] ?? 'User').toString();
    final branch = (data['branchId'] ?? branchId).toString();
    final email = (data['email'] ?? '').toString();

    final reasonCtrl = TextEditingController();
    String selectedPredefinedReason = 'Administrative Revocation';
    final predefinedReasons = [
      'Administrative Revocation',
      'Suspicious Activity',
      'Temporary Suspension',
      'Role Reassignment',
      'Disciplinary Action',
      'Other',
    ];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          backgroundColor: t.bgCard,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: SoftPalette.red400.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.lock_person_rounded, color: SoftPalette.red400, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Revoke App Access',
                  style: TextStyle(color: t.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Are you sure you want to revoke app access for @$name?', style: TextStyle(color: t.textSecondary, fontSize: 13)),
              const SizedBox(height: 14),
              Text('Reason for Revoking Access', style: TextStyle(color: t.textPrimary, fontSize: 12, fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              DropdownButtonFormField<String>(
                value: selectedPredefinedReason,
                dropdownColor: t.bgCard,
                style: TextStyle(color: t.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: t.bg,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: t.bgRule)),
                ),
                items: predefinedReasons.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                onChanged: (val) {
                  if (val != null) setS(() => selectedPredefinedReason = val);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reasonCtrl,
                style: TextStyle(color: t.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'Additional remarks (optional)...',
                  hintStyle: TextStyle(color: t.textTertiary, fontSize: 12),
                  filled: true,
                  fillColor: t.bg,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: t.bgRule)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
            ),
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.lock_person_rounded, size: 16),
              label: const Text('Revoke Access'),
              style: ElevatedButton.styleFrom(
                backgroundColor: SoftPalette.red400,
                foregroundColor: SoftPalette.gray50,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    final detailedReason = reasonCtrl.text.trim();
    final finalReason = detailedReason.isNotEmpty ? '$selectedPredefinedReason: $detailedReason' : selectedPredefinedReason;
    final nowIso = DateTime.now().toIso8601String();

    final updates = <String, dynamic>{
      'status': 'revoked',
      'accountStatus': 'revoked',
      'isActive': false,
      'isRevoked': true,
      'accessRevoked': true,
      'revocationReason': finalReason,
      'revokedAt': nowIso,
      'revokedBy': widget.currentUserRole ?? 'HQ Manager',
      'restoreRequested': false,
      'restoreRequestStatus': 'revoked',
      'updatedAt': nowIso,
    };

    final username = (data['username'] ?? data['usernameLower'] ?? name).toString().trim();
    await _persistUserAccessDecision(
      data: data,
      branch: branch,
      uid: uid,
      name: name,
      username: username,
      email: email,
      updates: updates,
      isAllow: false,
      rejectionReason: finalReason,
    );

    // Clear offline credentials for the revoked user
    final userKey = uid.isNotEmpty ? uid : (email.isNotEmpty ? email : username);
    if (userKey.isNotEmpty) {
      unawaited(OfflineAuthService.clearCredentialsForUser(userKey));
    }

    if (mounted) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('🔒 App access revoked for @$name'),
          backgroundColor: SoftPalette.red550,
        ),
      );
    }
  }

  /// HQ Manager / Admin Allows and Restores User App Access
  Future<void> _allowUserAccess(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final uid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString().trim();
    final name = (data['name'] ?? data['username'] ?? 'User').toString().trim();
    final username = (data['username'] ?? data['usernameLower'] ?? name).toString().trim();
    final branch = (data['branchId'] ?? branchId).toString().trim();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.bgCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: SoftPalette.green400.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.check_circle_rounded, color: SoftPalette.green400, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Allow App Access',
                style: TextStyle(color: t.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Allow and restore app access for @$name?', style: TextStyle(color: t.textSecondary, fontSize: 13)),
            if (data['restoreRequestReason'] != null && data['restoreRequestReason'].toString().isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: t.bg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text('User Note: "${data['restoreRequestReason']}"', style: TextStyle(color: t.textTertiary, fontSize: 12, fontStyle: FontStyle.italic)),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_circle_rounded, size: 16),
            label: const Text('Allow & Restore'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SoftPalette.green400,
              foregroundColor: SoftPalette.gray50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final nowIso = DateTime.now().toIso8601String();
    final updates = <String, dynamic>{
      'status': 'active',
      'accountStatus': 'active',
      'isActive': true,
      'isRevoked': false,
      'accessRevoked': false,
      'restoreRequested': false,
      'restoreRequestStatus': 'approved',
      'restoredAt': nowIso,
      'restoredBy': widget.currentUserRole ?? 'HQ Manager',
      'revocationReason': null,
      'revokedAt': null,
      'updatedAt': nowIso,
    };

    await _persistUserAccessDecision(
      data: data,
      branch: branch,
      uid: uid,
      name: name,
      username: username,
      email: email,
      updates: updates,
      isAllow: true,
    );

    if (mounted) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('✅ Access allowed and restored for @$name'),
          backgroundColor: SoftPalette.green400,
        ),
      );
    }
  }

  /// HQ Manager / Admin Rejects User Access Restore Request
  Future<void> _rejectUserAccess(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final uid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString().trim();
    final name = (data['name'] ?? data['username'] ?? 'User').toString().trim();
    final username = (data['username'] ?? data['usernameLower'] ?? name).toString().trim();
    final branch = (data['branchId'] ?? branchId).toString().trim();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();

    final reasonCtrl = TextEditingController(text: 'Request rejected by HQ');
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.bgCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: SoftPalette.red400.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.cancel_rounded, color: SoftPalette.red400, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Reject Restore Request',
                style: TextStyle(color: t.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Reject access restoration request for @$name?', style: TextStyle(color: t.textSecondary, fontSize: 13)),
            const SizedBox(height: 14),
            Text('Reason / Notes:', style: TextStyle(color: t.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            TextField(
              controller: reasonCtrl,
              decoration: InputDecoration(
                hintText: 'Enter reason for rejection...',
                hintStyle: TextStyle(color: t.textTertiary, fontSize: 12),
                filled: true,
                fillColor: t.bg,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: t.bgRule)),
              ),
              style: TextStyle(color: t.textPrimary, fontSize: 13),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.cancel_rounded, size: 16),
            label: const Text('Reject Request'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SoftPalette.red400,
              foregroundColor: SoftPalette.gray50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final rejectionReason = reasonCtrl.text.trim().isNotEmpty ? reasonCtrl.text.trim() : 'Request rejected by HQ';
    final nowIso = DateTime.now().toIso8601String();
    final updates = <String, dynamic>{
      'restoreRequested': false,
      'restoreRequestStatus': 'rejected',
      'rejectionReason': rejectionReason,
      'rejectedAt': nowIso,
      'rejectedBy': widget.currentUserRole ?? 'HQ Manager',
      'isRevoked': true,
      'accessRevoked': true,
      'status': 'revoked',
      'updatedAt': nowIso,
    };

    await _persistUserAccessDecision(
      data: data,
      branch: branch,
      uid: uid,
      name: name,
      username: username,
      email: email,
      updates: updates,
      isAllow: false,
      rejectionReason: rejectionReason,
    );

    if (mounted) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('❌ Access restore request rejected for @$name'),
          backgroundColor: SoftPalette.red500,
        ),
      );
    }
  }

  /// Comprehensive decision persistence across local Hive, Firestore, and LAN broadcast
  Future<void> _persistUserAccessDecision({
    required Map<String, dynamic> data,
    required String branch,
    required String uid,
    required String name,
    required String username,
    required String email,
    required Map<String, dynamic> updates,
    required bool isAllow,
    String? rejectionReason,
  }) async {
    final nowIso = DateTime.now().toIso8601String();
    final cleanUid = uid.trim().toLowerCase();
    final cleanUsername = username.trim().toLowerCase();
    final cleanName = name.trim().toLowerCase();
    final cleanEmail = email.trim().toLowerCase();
    final effectiveBranch = (branch.isNotEmpty && branch != 'all' && branch != 'global') ? branch.toLowerCase().trim() : 'karachi';

    // 1. Update in local Hive local_users
    if (Hive.isBoxOpen('local_users')) {
      final box = Hive.box('local_users');

      bool matchesUser(dynamic k, Map val) {
        final kStr = k.toString().toLowerCase().trim();
        final vUid = (val['uid'] ?? val['id'] ?? val['docId'] ?? '').toString().toLowerCase().trim();
        final vEmail = (val['email'] ?? '').toString().toLowerCase().trim();
        final vUsername = (val['usernameLower'] ?? val['username'] ?? '').toString().toLowerCase().trim();
        final vName = (val['name'] ?? '').toString().toLowerCase().trim();

        if (cleanUid.isNotEmpty && (vUid == cleanUid || kStr == cleanUid || kStr == 'user:$cleanUid')) return true;
        if (cleanEmail.isNotEmpty && (vEmail == cleanEmail || kStr == cleanEmail || kStr == 'user:$cleanEmail')) return true;
        if (cleanUsername.isNotEmpty && (vUsername == cleanUsername || kStr == cleanUsername || kStr == 'user:$cleanUsername')) return true;
        // Not by display name: other people with the same name were revoked/restored too.
        if (cleanUid.isEmpty && cleanEmail.isEmpty && cleanUsername.isEmpty && cleanName.isNotEmpty &&
            (vName == cleanName || kStr == cleanName || kStr == 'user:$cleanName')) {
          return true;
        }
        return false;
      }

      for (final k in box.keys) {
        final val = box.get(k);
        if (val is Map && matchesUser(k, val)) {
          final u = Map<String, dynamic>.from(val)..addAll(updates);
          await box.put(k, u);
        }
      }
      if (cleanEmail.isNotEmpty) {
        final raw = box.get('user:$cleanEmail') ?? box.get(cleanEmail);
        if (raw is Map) await box.put('user:$cleanEmail', Map<String, dynamic>.from(raw)..addAll(updates));
      }
      if (cleanUsername.isNotEmpty) {
        final raw = box.get('user:$cleanUsername') ?? box.get(cleanUsername);
        if (raw is Map) await box.put('user:$cleanUsername', Map<String, dynamic>.from(raw)..addAll(updates));
      }
      if (cleanUid.isNotEmpty) {
        final raw = box.get('user:$cleanUid') ?? box.get(cleanUid);
        if (raw is Map) {
          await box.put('user:$cleanUid', Map<String, dynamic>.from(raw)..addAll(updates));
          await box.put(cleanUid, Map<String, dynamic>.from(raw)..addAll(updates));
        }
      }
      await box.flush();
    }

    // 2. Update linked employee in local_employees
    try {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        final empId = (data['linkedEmployeeId'] ?? data['localId'] ?? data['id'] ?? data['employeeId'] ?? '').toString().toLowerCase().trim();
        final cnic = (data['cnic'] ?? data['identification'] ?? '').toString().replaceAll(RegExp(r'\D'), '');

        bool matchesEmp(dynamic k, Map val) {
          final kStr = k.toString().toLowerCase().trim();
          final eId = (val['localId'] ?? val['id'] ?? val['employeeId'] ?? '').toString().toLowerCase().trim();
          final eCnic = (val['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final eEmail = (val['email'] ?? '').toString().toLowerCase().trim();
          final eName = (val['name'] ?? val['employeeName'] ?? '').toString().toLowerCase().trim();

          if (empId.isNotEmpty && (eId == empId || kStr == empId || kStr == 'emp_$empId')) return true;
          if (cnic.isNotEmpty && eCnic == cnic) return true;
          if (cleanEmail.isNotEmpty && eEmail == cleanEmail) return true;
          // Name only when nothing else identifies the employee (same-name staff were changed too).
          if (empId.isEmpty && cnic.isEmpty && cleanEmail.isEmpty && cleanName.isNotEmpty && eName == cleanName) return true;
          return false;
        }

        for (final k in empBox.keys) {
          final val = empBox.get(k);
          if (val is Map && matchesEmp(k, val)) {
            final updatedEmp = Map<String, dynamic>.from(val)
              ..['isActive'] = isAllow ? true : (val['isActive'] ?? false)
              ..['status'] = isAllow ? 'active' : (val['status'] ?? 'offboarded')
              ..['employeeStatus'] = isAllow ? 'active' : (val['employeeStatus'] ?? 'offboarded')
              ..['restoreRequested'] = false
              ..['restoreRequestStatus'] = isAllow ? 'approved' : 'rejected'
              ..['restoreRequestReason'] = null
              ..['restoredAt'] = isAllow ? nowIso : null
              ..['restoredBy'] = isAllow ? (widget.currentUserRole ?? 'HQ Manager') : null
              ..['rejectedAt'] = !isAllow ? nowIso : null
              ..['rejectedBy'] = !isAllow ? (widget.currentUserRole ?? 'HQ Manager') : null
              ..['rejectionReason'] = !isAllow ? rejectionReason : null;
            await empBox.put(k, updatedEmp);
          }
        }
        await empBox.flush();
      }
    } catch (_) {}

    // 3. Update the user's real documents: root /users/{uid} and its own branch's copy.
    // This used to write {uid, username, email} × root + seven branches. Every id that wasn't
    // a real user doc became a "ghost" holding only these status fields; login reads
    // users/{typed username/email} first, so a ghost from an old revoke kept showing
    // "Access Revoked" after the account was restored.
    final candidateBranches = <String>{LocalStorageService.sanitizeBranchId(effectiveBranch)};

    final targetDocIds = <String>{};
    if (uid.isNotEmpty) {
      targetDocIds.add(uid);
    } else if (cleanUsername.isNotEmpty) {
      targetDocIds.add(cleanUsername); // legacy account keyed by username
    }

    final fsPayload = <String, dynamic>{
      ...updates,
      if (isAllow) 'restoredAt': FieldValue.serverTimestamp(),
      if (!isAllow) 'rejectedAt': FieldValue.serverTimestamp(),
    };

    // Direct cloud writes run in the background via CloudDb: the queue item and LAN event
    // below must not wait on them. An awaited SDK set() on root /users never returned when
    // the quota was used up, so the decision was never queued or broadcast.
    unawaited(() async {
      try {
        final batch = CloudDb.instance.batch();
        // Update root /users
        for (final docId in targetDocIds) {
          batch.set(
            CloudDb.instance.collection('users').doc(docId),
            fsPayload,
            SetOptions(merge: true),
          );
        }

        // Update branch-level collections
        for (final bId in candidateBranches) {
          for (final docId in targetDocIds) {
            batch.set(
              CloudDb.instance.collection('branches').doc(bId).collection('users').doc(docId),
              fsPayload,
              SetOptions(merge: true),
            );
          }

          final empId = (data['linkedEmployeeId'] ?? data['localId'] ?? data['id'] ?? '').toString().trim();
          if (empId.isNotEmpty) {
            batch.set(
              CloudDb.instance.collection('branches').doc(bId).collection('employees').doc(empId),
              {
                'restoreRequested': false,
                'restoreRequestStatus': isAllow ? 'approved' : 'rejected',
                'isActive': isAllow,
                'status': isAllow ? 'active' : 'offboarded',
                'employeeStatus': isAllow ? 'active' : 'offboarded',
                if (isAllow) 'restoredAt': FieldValue.serverTimestamp(),
                if (!isAllow) 'rejectedAt': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true),
            );
          }
        }
        await batch.commit();
      } catch (e) {
        debugPrint('[Users] restore/reject batch write notice: $e');
      }
    }());

    // 4. Enqueue in offline sync queue
    await LocalStorageService.enqueueSync({
      'type': 'save_user',
      'branchId': effectiveBranch,
      'uid': uid.isNotEmpty ? uid : cleanUsername,
      'data': {
        ...data,
        ...updates,
        'uid': uid.isNotEmpty ? uid : cleanUsername,
        'branchId': effectiveBranch,
      },
    });

    try {
      SyncService().triggerUpload(urgent: true);
    } catch (_) {}

    // 5. Broadcast LAN event
    try {
      RealtimeManager().sendMessage({
        'event_type': 'user_access_updated',
        'branchId': effectiveBranch,
        'userId': uid.isNotEmpty ? uid : cleanUsername,
        'username': cleanUsername,
        'name': name,
        'email': email,
        'status': isAllow ? 'active' : 'revoked',
        'restoreRequested': false,
        'restoreRequestStatus': isAllow ? 'approved' : 'rejected',
        'isRevoked': !isAllow,
        'accessRevoked': !isAllow,
        'timestamp': nowIso,
      });
    } catch (_) {}

    // 6. User notification
    try {
      final notifId = '${isAllow ? 'restored' : 'rejected'}_${uid.isNotEmpty ? uid : cleanUsername}_${DateTime.now().millisecondsSinceEpoch}';
      final notif = {
        'id': notifId,
        'title': isAllow ? '🎉 Access Restored' : '🚫 Access Request Declined',
        'message': isAllow
            ? 'Your app access has been approved and restored by HQ. You can now log in normally.'
            : 'Your access restoration request was reviewed and declined by HQ${rejectionReason != null ? ': "$rejectionReason"' : '.'}',
        'category': 'Account Alert',
        'type': isAllow ? 'access_restored' : 'access_rejected',
        'targetUserId': uid.isNotEmpty ? uid : cleanUsername,
        'branchId': effectiveBranch,
        'timestamp': nowIso,
        'seen': false,
      };
      if (Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
        await Hive.box(LocalStorageService.notificationsBox).put(notifId, notif);
      }
    } catch (_) {}
  }

  /// Dialog to reactivate an offboarded employee profile (HR/Payroll)
  Future<void> _showReactivateEmployeeDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final empId = (data['localId'] ?? data['id'] ?? '').toString();
    final name = (data['name'] ?? 'Employee').toString();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.bgCard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: SoftPalette.purple550.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.person_add_rounded, color: SoftPalette.purple400, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Reactivate Employee',
                style: TextStyle(color: t.textPrimary, fontSize: 17, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: Text('Reactivate employee record for $name? This will rehire them in Employee Management.', style: TextStyle(color: t.textSecondary, fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_circle_rounded, size: 16),
            label: const Text('Reactivate Employee'),
            style: ElevatedButton.styleFrom(
              backgroundColor: SoftPalette.purple550,
              foregroundColor: SoftPalette.gray50,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final box = Hive.box(LocalStorageService.employeesBox);
        final raw = box.get(empId);
        if (raw is Map) {
          final updated = Map<String, dynamic>.from(raw)
            ..['isActive'] = true
            ..['status'] = 'Active'
            ..['offboardingStatus'] = null
            ..['payrollStatus'] = 'Active'
            ..['updatedAt'] = DateTime.now().toIso8601String();
          await box.put(empId, updated);
          await box.flush();
        }
      }

      if (mounted) {
        setState(() {});
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('✅ Employee $name has been reactivated.'),
            backgroundColor: SoftPalette.purple550,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to reactivate employee: $e'), backgroundColor: SoftPalette.red400),
        );
      }
    }
  }

  // ── Staff users on the Office ERP frame (2026-11-30) ─────────────────────
  //
  // Page actions · group tabs with counts · stat strip · toolbar (search,
  // branch, role) · sortable table · the selected user in a right-hand panel
  // (bottom sheet on narrow screens). Every action of the old card is in the
  // panel; permission checks are the same calls as before.

  String? _selectedUserKey;

  static const List<(String, String, IconData)> _staffGroupDefs = [
    ('all', 'All', GIcons.users),
    ('online', 'Online', GIcons.network),
    ('office', 'Office', GIcons.office),
    ('kitchen', 'Dasterkhwaan', GIcons.kitchen),
    ('dispensary', 'Dispensary', GIcons.dispensary),
    ('madrassa_faculty', 'Madrassa staff', GIcons.madrassa),
    ('madrassa_guardian', 'Madrassa guardians', GIcons.guardian),
    ('school_faculty', 'School staff', GIcons.teacher),
    ('school_guardian', 'School guardians', GIcons.guardian),
    ('revoked', 'Revoked & offboarded', GIcons.noAccess),
    ('requests', 'Restore requests', GIcons.inbox),
  ];

  static const Map<String, String> _departmentLabels = {
    'office': 'Office',
    'kitchen': 'Dasterkhwaan',
    'dispensary': 'Dispensary',
    'madrassa_faculty': 'Madrassa staff',
    'madrassa_guardian': 'Madrassa guardian',
    'school_faculty': 'School staff',
    'school_guardian': 'School guardian',
  };

  String _userKey(Map<String, dynamic> u) =>
      (u['uid'] ?? u['id'] ?? u['docId'] ?? u['localId'] ?? u['username'] ?? u['email'] ?? '').toString();

  bool _isPendingRestore(Map<String, dynamic> u) =>
      (u['restoreRequestStatus'] ?? '').toString().toLowerCase().trim() == 'pending' || u['restoreRequested'] == true;

  bool _isGuardianRoleUser(Map<String, dynamic> u) {
    final r = (u['role'] as String? ?? '').toLowerCase();
    return r == 'madrassa parent' || r == 'madrassa guardian';
  }

  bool _isKashifUser(Map<String, dynamic> u) =>
      u['uid'] == 'e5I5hQJQNpe08MuKmOc937dcMR43' ||
      u['email']?.toString().toLowerCase().trim() == 'kashif@khi.com' ||
      u['username']?.toString().toLowerCase().trim() == 'kashif';

  bool _isCorrupted(Map<String, dynamic> u) =>
      (u['status'] ?? u['accountStatus'] ?? '').toString().toLowerCase().trim() == 'corrupted' || u['isCorruptedOrOrphanAuth'] == true;

  /// Users of [branchId] plus offboarded HR employees, before search/role filters.
  List<Map<String, dynamic>> _staffBaseList(Box box, String branchId) {
    var list = _canonicalUsers(box);
    if (!OfficeErp.isAllBranches(branchId)) {
      list = list.where((u) => _userInBranch(u, branchId)).toList();
    }
    final revoked = list.where(_isOffboardedOrArchived).toList();
    list.addAll(_offboardedEmployeeRecords(branchId, revoked));
    return list;
  }

  Map<String, List<Map<String, dynamic>>> _groupStaff(List<Map<String, dynamic>> list) {
    final groups = {for (final g in _staffGroupDefs) g.$1: <Map<String, dynamic>>[]};
    for (final u in list) {
      groups['all']!.add(u);
      if (_isOffboardedOrArchived(u)) {
        groups['revoked']!.add(u);
        if (_isPendingRestore(u)) groups['requests']!.add(u);
        continue;
      }
      if (_isUserOnline(u)) groups['online']!.add(u);
      groups[_departmentOf(u)]?.add(u);
    }
    return groups;
  }

  Widget _buildStaffErp(BuildContext context, RoleThemeData t) {
    final c = context.comfort;
    final branchIdx = _tabController!.index.clamp(0, _branches.length - 1);
    final branchId = _branches[branchIdx]['id'] as String;
    final standalone = !GlobalModuleWrapper.isWrapped(context) && !HomeModuleHost.isModuleRoot(context) && Navigator.canPop(context);

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box('local_users')), // batched: one rebuild per sync burst
      builder: (context, box, _) {
        if (!_syncedBranches.contains('users_$branchId')) {
          _syncedBranches.add('users_$branchId');
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncUsersForBranch(branchId);
          });
        }

        final base = _staffBaseList(box, branchId);
        final roles = <String>{
          for (final u in base)
            if ((u['role'] ?? '').toString().trim().isNotEmpty) (u['role'] ?? '').toString().trim().toLowerCase(),
        }.toList()
          ..sort();
        final roleFilter = (_roleFilter != null && roles.contains(_roleFilter)) ? _roleFilter : null;

        final filtered = base.where((u) {
          if (roleFilter != null && (u['role'] ?? '').toString().trim().toLowerCase() != roleFilter) return false;
          if (_searchQuery.isEmpty) return true;
          final hay = [u['name'], u['username'], u['email'], u['phone'], u['role'], u['cnic']]
              .map((v) => (v ?? '').toString().toLowerCase())
              .join(' ');
          return hay.contains(_searchQuery);
        }).toList()
          ..sort((a, b) {
            final ca = (a['role'] ?? '').toString().toLowerCase().trim() == 'chairman';
            final cb = (b['role'] ?? '').toString().toLowerCase().trim() == 'chairman';
            if (ca != cb) return ca ? -1 : 1;
            return resolveUserDisplayName(a, fallback: '').toLowerCase().compareTo(resolveUserDisplayName(b, fallback: '').toLowerCase());
          });

        final groups = _groupStaff(filtered);
        final tabDefs = _staffGroupDefs.where((g) {
          const always = {'all', 'online', 'office', 'kitchen', 'dispensary', 'revoked'};
          return always.contains(g.$1) || groups[g.$1]!.isNotEmpty || g.$1 == _selectedCategoryFilter;
        }).toList();
        var tabIdx = tabDefs.indexWhere((g) => g.$1 == _selectedCategoryFilter);
        if (tabIdx < 0) tabIdx = 0;
        final rows = groups[tabDefs[tabIdx].$1]!;

        final selected = _selectedUserKey == null ? null : groups['all']!.where((u) => _userKey(u) == _selectedUserKey).firstOrNull;
        final wide = OfficeErp.wide(context);

        final pending = groups['requests']!.length;
        final revokedCount = groups['revoked']!.length;
        final stats = OfficeErpStatStrip([
          OfficeErpStat(label: 'Users', value: '${groups['all']!.length}', icon: GIcons.users, onTap: () => setState(() => _selectedCategoryFilter = 'all')),
          OfficeErpStat(label: 'Online now', value: '${groups['online']!.length}', icon: GIcons.network, color: c.success, onTap: () => setState(() => _selectedCategoryFilter = 'online')),
          OfficeErpStat(label: 'Active', value: '${groups['all']!.length - revokedCount}', icon: GIcons.checkCircle, color: c.info),
          OfficeErpStat(label: 'Revoked & offboarded', value: '$revokedCount', icon: GIcons.noAccess, color: c.danger, onTap: () => setState(() => _selectedCategoryFilter = 'revoked')),
          OfficeErpStat(
            label: 'Restore requests',
            value: '$pending',
            caption: pending > 0 ? 'need approval' : null,
            icon: GIcons.inbox,
            color: pending > 0 ? c.warning : c.textMuted,
            onTap: pending > 0 ? () => setState(() => _selectedCategoryFilter = 'requests') : null,
          ),
        ]);

        final toolbar = OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Search name, username, email, phone, CNIC',
          onSearch: (v) => setState(() => _searchQuery = v.trim().toLowerCase()),
          filters: [
            if (_branches.length > 1)
              OfficeErpFilter<int>(
                label: 'Branch',
                value: branchIdx,
                width: 180,
                options: {for (final (i, b) in _branches.indexed) i: (b['name'] ?? b['id']).toString()},
                onChanged: (i) => setState(() {
                  _tabController!.index = i;
                  _selectedUserKey = null;
                }),
              ),
            OfficeErpFilter<String>(
              label: 'Role',
              value: roleFilter ?? '',
              width: 180,
              options: {'': 'All roles', for (final r in roles) r: _titleCase(r)},
              onChanged: (r) => setState(() => _roleFilter = r.isEmpty ? null : r),
            ),
          ],
        );

        final table = OfficeErpTable<Map<String, dynamic>>(
          rows: rows,
          rowKey: _userKey,
          selectedKey: selected == null ? null : _userKey(selected),
          minWidth: 760,
          pageSizes: const [50, 100, 200],
          rowColor: (u) => _isPendingRestore(u) ? c.warningBg : null,
          onRowTap: (u) {
            if (wide) {
              setState(() => _selectedUserKey = _userKey(u) == _selectedUserKey ? null : _userKey(u));
            } else {
              OfficeErp.showDetail(context, (sheetCtx) => _staffPanel(u, branchId, t, onClose: () => Navigator.pop(sheetCtx)));
            }
          },
          empty: AppEmptyState(
            icon: GIcons.searchOff,
            title: 'No users here',
            subtitle: _searchQuery.isNotEmpty || roleFilter != null ? 'Try a different search or role.' : null,
            compact: true,
          ),
          columns: [
            OfficeErpColumn(
              label: 'Name',
              flex: 4,
              sortValue: (u) => resolveUserDisplayName(u, fallback: '').toLowerCase(),
              cell: (u) {
                final username = (u['username'] ?? '').toString().trim();
                return OfficeErpCell.primary(context, resolveUserDisplayName(u, fallback: 'Unknown'),
                    sub: username.isEmpty ? null : '@$username', leading: _erpAvatar(u, 28, t));
              },
            ),
            OfficeErpColumn(
              label: 'Role',
              flex: 2,
              sortValue: (u) => (u['role'] ?? '').toString().toLowerCase(),
              cell: (u) => OfficeErpCell.text(context, _titleCase((u['role'] ?? '').toString())),
            ),
            OfficeErpColumn(
              label: 'Department',
              flex: 2,
              hideBelow: 900,
              sortValue: (u) => _departmentLabels[_departmentOf(u)] ?? '',
              cell: (u) => OfficeErpCell.text(context, _departmentLabels[_departmentOf(u)] ?? ''),
            ),
            OfficeErpColumn(
              label: 'Branch',
              flex: 2,
              hideBelow: 820,
              sortValue: (u) => _branchLabel(u, branchId).toLowerCase(),
              cell: (u) => OfficeErpCell.text(context, _branchLabel(u, branchId)),
            ),
            OfficeErpColumn(
              label: 'Phone',
              flex: 2,
              hideBelow: 1050,
              cell: (u) => OfficeErpCell.mono(context, _clean(u['phone'])),
            ),
            OfficeErpColumn(
              label: 'PIN',
              width: 64,
              hideBelow: 1200,
              cell: (u) => OfficeErpCell.mono(context, _clean(u['zkPin'] ?? u['biometricId'] ?? u['pin'])),
            ),
            OfficeErpColumn(
              label: 'Status',
              flex: 2,
              sortValue: (u) => _statusOf(u).$1,
              cell: (u) {
                final s = _statusOf(u);
                return OfficeErpChip(s.$1, color: s.$2);
              },
            ),
          ],
        );

        final body = OfficeErpCard(
          toolbar: toolbar,
          child: table,
        );

        return OfficeErpPage(
          title: 'User Management',
          subtitle: 'Accounts, access and devices',
          icon: GIcons.users,
          breadcrumbs: const ['Administration'],
          actions: [
            if (standalone)
              OutlinedButton.icon(onPressed: () => Navigator.maybePop(context), icon: const Icon(GIcons.back, size: 16), label: const Text('Back')),
            IconButton(tooltip: 'Refresh', onPressed: () => _refreshData(branchId), icon: const Icon(GIcons.refresh)),
            if (_isChairmanActor())
              OutlinedButton.icon(
                onPressed: () => _openAccessControlMatrixSheet(context, t),
                icon: const Icon(GIcons.shield, size: 16),
                label: const Text('Access matrix'),
              ),
            PopupMenuButton<String>(
              tooltip: 'Maintenance',
              icon: const Icon(GIcons.maintenance),
              onSelected: (v) {
                if (v == 'cloud') _pushUsersToCloud();
                if (v == 'repair') _repairLocalAccounts();
                if (v == 'kashif') _triggerHealKashif();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'cloud', child: ListTile(dense: true, leading: Icon(GIcons.upload), title: Text('Restore users to cloud'))),
                PopupMenuItem(value: 'repair', child: ListTile(dense: true, leading: Icon(GIcons.maintenance), title: Text('Repair local accounts'))),
                PopupMenuItem(value: 'kashif', child: ListTile(dense: true, leading: Icon(GIcons.sync), title: Text('Heal Kashif account'))),
              ],
            ),
            FilledButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const Register())),
              icon: const Icon(GIcons.memberAdd, size: 16),
              label: const Text('Register user'),
            ),
          ],
          tabs: OfficeErpTabs(
            labels: [for (final g in tabDefs) g.$2],
            icons: [for (final g in tabDefs) g.$3],
            counts: [for (final g in tabDefs) groups[g.$1]!.length],
            selected: tabIdx,
            onChanged: (i) => setState(() {
              _selectedCategoryFilter = tabDefs[i].$1;
              _selectedUserKey = null;
            }),
          ),
          stats: stats,
          child: OfficeErpMasterDetail(
            master: body,
            detail: (wide && selected != null)
                ? _staffPanel(selected, branchId, t, onClose: () => setState(() => _selectedUserKey = null))
                : null,
          ),
        );
      },
    );
  }

  String _clean(Object? v) {
    final s = (v ?? '').toString().trim();
    return (s == 'N/A' || s == 'null') ? '' : s;
  }

  String _titleCase(String s) => s
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .map((w) => w.length <= 3 && w == w.toLowerCase() && (w == 'hq' || w == 'ceo') ? w.toUpperCase() : '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  String _branchLabel(Map<String, dynamic> u, String branchId) {
    final b = (u['branchName'] ?? u['branchId'] ?? u['branch'] ?? '').toString().trim();
    if (b.isEmpty || b == 'all' || b == 'global') return 'All branches';
    final match = _branches.where((x) => (x['id'] as String).toLowerCase() == b.toLowerCase()).firstOrNull;
    return (match?['name'] ?? b).toString();
  }

  /// Status label + tone for a user row.
  (String, Color) _statusOf(Map<String, dynamic> u) {
    final c = context.comfort;
    if (_isPendingRestore(u)) return ('Restore requested', c.warning);
    if (u['isEmployeeRecord'] == true) return ('Offboarded employee', c.danger);
    if (_isOffboardedOrArchived(u)) {
      final s = (u['status'] ?? u['accountStatus'] ?? '').toString().toLowerCase().trim();
      final known = s.isNotEmpty && s != 'active' && s != 'inactive';
      return (known ? _titleCase(s.replaceAll('_', ' ')) : 'Revoked', c.danger);
    }
    if (_isCorrupted(u)) return ('Needs repair', c.danger);
    if (_isUserOnline(u)) return ('Online', c.success);
    return ('Active', c.info);
  }

  Widget _erpAvatar(Map<String, dynamic> u, double size, RoleThemeData t) {
    final c = context.comfort;
    final name = resolveUserDisplayName(u, fallback: '?');
    final pic = (u['profilePictureUrl'] as String?)?.trim() ?? '';
    final role = (u['role'] ?? '').toString().toLowerCase().trim();
    ImageProvider? image;
    if (pic.isNotEmpty) {
      final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
      final bytes = ImageUploadService.decodeBase64ToBytes(pic);
      if (bytes != null) {
        image = ResizeImage(MemoryImage(bytes), width: px);
      } else if (pic.startsWith('http://') || pic.startsWith('https://')) {
        image = ResizeImage(NetworkImage(pic), width: px);
      }
    }
    final initials = name.trim().isEmpty
        ? '?'
        : name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).map((w) => w[0]).take(2).join().toUpperCase();
    final online = _isUserOnline(u);
    return GestureDetector(
      onTap: () => _showEnlargedPhotoDialog(context, name, pic.isEmpty ? null : pic, (u['role'] ?? 'USER').toString(), t),
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(clipBehavior: Clip.none, children: [
          CircleAvatar(
            radius: size / 2,
            backgroundColor: role == 'chairman' ? c.accentSoft : c.brandSoft,
            backgroundImage: image,
            child: image != null
                ? null
                : (role == 'chairman'
                    ? Icon(GIcons.crown, size: size * 0.5, color: c.accentStrong)
                    : (role == 'server'
                        ? Icon(GIcons.server, size: size * 0.5, color: c.brand)
                        : Text(initials, style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w700, fontSize: size * 0.36)))),
          ),
          if (online)
            PositionedDirectional(
              end: -1,
              bottom: -1,
              child: Container(
                width: size * 0.32,
                height: size * 0.32,
                decoration: BoxDecoration(color: c.success, shape: BoxShape.circle, border: Border.all(color: c.surface, width: 1.5)),
              ),
            ),
        ]),
      ),
    );
  }

  Widget _staffPanel(Map<String, dynamic> u, String branchId, RoleThemeData t, {VoidCallback? onClose}) {
    final c = context.comfort;
    final itemId = (u['uid'] ?? u['id'] ?? u['docId'] ?? u['patientId'] ?? '').toString();
    final name = resolveUserDisplayName(u, fallback: 'Unknown');
    final username = (u['username'] ?? '').toString().trim();
    final status = _statusOf(u);
    final pendingRestore = _isPendingRestore(u);
    final revoked = _isOffboardedOrArchived(u);
    final guardianRole = _isGuardianRoleUser(u);
    final canManage = _canManageUserAccess(u);
    final online = _isUserOnline(u);

    final Map<String, dynamic>? devInfo = (u['lastDeviceInfo'] is Map)
        ? Map<String, dynamic>.from(u['lastDeviceInfo'] as Map)
        : ((u['deviceInfo'] is Map) ? Map<String, dynamic>.from(u['deviceInfo'] as Map) : null);

    final actions = <Widget>[
      if (canManage) ...[
        FilledButton.icon(
          onPressed: () => _openDetail(itemId, branchId),
          icon: const Icon(GIcons.edit, size: 16),
          label: const Text('Edit profile'),
        ),
        if (pendingRestore) ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: c.success),
            onPressed: () => _allowUserAccess(u, branchId, t),
            icon: const Icon(GIcons.checkCircle, size: 16),
            label: const Text('Allow access'),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            onPressed: () => _rejectUserAccess(u, branchId, t),
            icon: const Icon(GIcons.cancel, size: 16),
            label: const Text('Reject'),
          ),
        ] else if (guardianRole)
          OutlinedButton.icon(
            onPressed: () => _showGuardianStatusDialog(u, branchId, t),
            icon: const Icon(GIcons.student, size: 16),
            label: const Text('Update status'),
          )
        else
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: revoked ? c.success : c.danger),
            onPressed: () => _showQuickRevokeDialog(u, branchId, t),
            icon: Icon(revoked ? GIcons.checkCircle : GIcons.lock, size: 16),
            label: Text(revoked ? 'Restore access' : 'Revoke access'),
          ),
        if (_isKashifUser(u) || _isCorrupted(u))
          OutlinedButton.icon(
            onPressed: () => _isKashifUser(u) ? _triggerHealKashif() : _healSingleAccount(u),
            icon: const Icon(GIcons.maintenance, size: 16),
            label: const Text('Repair account'),
          ),
        PopupMenuButton<String>(
          tooltip: 'More actions',
          icon: const Icon(GIcons.more),
          onSelected: (v) {
            if (v == 'sync') _healSingleAccount(u);
            if (v == 'medical') {
              StaffPatientLinkService.openStaffMedicalHistory(
                context,
                name: name,
                cnic: u['cnic']?.toString(),
                branchId: branchId,
                role: u['role']?.toString(),
              );
            }
            if (v == 'delete') _showQuickDeleteUserDialog(u, branchId, t);
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'sync', child: ListTile(dense: true, leading: Icon(GIcons.upload), title: Text('Sync to cloud'))),
            if (!guardianRole)
              const PopupMenuItem(value: 'medical', child: ListTile(dense: true, leading: Icon(GIcons.vitals), title: Text('Medical history'))),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'delete',
              child: ListTile(dense: true, leading: Icon(GIcons.delete, color: c.danger), title: Text('Delete account', style: TextStyle(color: c.danger))),
            ),
          ],
        ),
      ] else
        OutlinedButton.icon(
          onPressed: () => _openDetail(itemId, branchId),
          icon: const Icon(GIcons.profile, size: 16),
          label: const Text('View profile'),
        ),
    ];

    final restoreReason = (u['restoreRequestReason'] ?? '').toString().trim();
    return OfficeErpDetailPanel(
      title: name,
      subtitle: username.isEmpty ? null : '@$username',
      leading: _erpAvatar(u, 48, t),
      onClose: onClose,
      chips: [
        OfficeErpChip(status.$1, color: status.$2),
        if ((u['role'] ?? '').toString().trim().isNotEmpty) OfficeErpChip(_titleCase(u['role'].toString()), color: c.brand),
        if (_departmentLabels[_departmentOf(u)] != null) OfficeErpChip(_departmentLabels[_departmentOf(u)]!),
      ],
      actions: actions,
      children: [
        if (pendingRestore)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp3),
            child: Container(
              padding: const EdgeInsets.all(Gsp.sp3),
              decoration: BoxDecoration(color: c.warningBg, borderRadius: OfficeErp.radius, border: Border.all(color: c.warning.withValues(alpha: 0.4))),
              child: Text(
                'Asked for access to be restored${restoreReason.isEmpty ? '' : ': "$restoreReason"'}. Needs HQ approval.',
                style: GText.body2(c.textPrimary),
              ),
            ),
          ),
        OfficeErpFacts(title: 'Account', facts: [
          ('Username', username),
          ('Email', _clean(u['email'])),
          ('Role', _titleCase((u['role'] ?? '').toString())),
          ('Department', _departmentLabels[_departmentOf(u)] ?? ''),
          ('Branch', _branchLabel(u, branchId)),
        ]),
        OfficeErpFacts(title: 'Contact & ID', facts: [
          ('Phone', _clean(u['phone'])),
          ('CNIC', _clean(u['cnic'])),
          ('Biometric PIN', _clean(u['zkPin'] ?? u['biometricId'] ?? u['pin'])),
        ]),
        OfficeErpFacts(
          title: 'Device',
          facts: [('Online now', online ? 'Yes' : 'No')],
          trailing: devInfo == null ? null : DeviceBadgeWidget(deviceInfo: devInfo, compact: true),
        ),
      ],
    );
  }

  // ── List helpers (restored 2026-11-30: the a8970eb refactor called these
  //    but never added them; logic is the same as the old inline code) ──

  /// One card per real user: records sharing a uid, email or username are
  /// merged, keeping the richer non-empty fields. Deleted users never show.
  List<Map<String, dynamic>> _canonicalUsers(Box box) {
    final List<Map<String, dynamic>> canonicalUsers = [];
    final Map<String, int> uidIndex = {};
    final Map<String, int> emailIndex = {};
    final Map<String, int> usernameIndex = {};

    for (final val in box.values) {
      if (val is! Map) continue;
      final Map<String, dynamic> u = Map<String, dynamic>.from(val);
      final uid = (u['uid'] ?? u['id'] ?? u['patientId'] ?? '').toString().trim();
      final status = (u['status'] ?? u['accountStatus'] ?? '').toString().toLowerCase().trim();
      final isDeleted = u['isDeleted'] == true || status == 'deleted' || status == 'purged';
      if (isDeleted) continue; // NEVER SHOW DELETED USERS

      final email = (u['email'] ?? '').toString().trim().toLowerCase();
      final username = (u['usernameLower'] ?? u['username'] ?? '').toString().trim().toLowerCase();

      int? existingIdx;
      if (uid.isNotEmpty && uidIndex.containsKey(uid)) {
        existingIdx = uidIndex[uid];
      } else if (email.isNotEmpty && emailIndex.containsKey(email)) {
        existingIdx = emailIndex[email];
      } else if (username.isNotEmpty && usernameIndex.containsKey(username)) {
        existingIdx = usernameIndex[username];
      }

      if (existingIdx != null) {
        final existing = canonicalUsers[existingIdx];
        final merged = <String, dynamic>{...existing};
        u.forEach((k, v) {
          if (v != null && v.toString().trim().isNotEmpty && v != 'null') {
            final exVal = merged[k];
            if (exVal == null || exVal.toString().trim().isEmpty || exVal == 'null' || exVal == 'unknown' || exVal == 'staff') {
              merged[k] = v;
            }
          }
        });
        canonicalUsers[existingIdx] = merged;
        if (uid.isNotEmpty) uidIndex[uid] = existingIdx;
        if (email.isNotEmpty) emailIndex[email] = existingIdx;
        if (username.isNotEmpty) usernameIndex[username] = existingIdx;
      } else {
        final newIdx = canonicalUsers.length;
        canonicalUsers.add(u);
        if (uid.isNotEmpty) uidIndex[uid] = newIdx;
        if (email.isNotEmpty) emailIndex[email] = newIdx;
        if (username.isNotEmpty) usernameIndex[username] = newIdx;
      }
    }
    return canonicalUsers;
  }

  /// Whether [item] belongs in the [branchId] view. System and executive
  /// roles, and users with no branch, show in every branch.
  bool _userInBranch(Map<String, dynamic> item, String branchId) {
    final targetBranch = branchId.trim().toLowerCase();
    final uBranch = (item['branchId'] ?? item['branch'] ?? '').toString().trim().toLowerCase();
    final uBranchName = (item['branchName'] ?? '').toString().trim().toLowerCase();
    final uRole = (item['role'] ?? '').toString().trim().toLowerCase();

    final isGlobalRole = uRole == 'chairman' ||
        uRole == 'global admin' ||
        uRole == 'admin' ||
        uRole == 'ceo' ||
        uRole == 'global accounts' ||
        uRole == 'hq manager';

    if (isGlobalRole || uBranch.isEmpty || uBranch == 'all' || uBranch == 'global') {
      return true;
    }
    return uBranch == targetBranch || uBranchName == targetBranch || uBranch.contains(targetBranch) || targetBranch.contains(uBranch);
  }

  String _departmentOf(Map<String, dynamic> u) {
    final role = (u['role'] as String? ?? '').toLowerCase().trim();
    final dept = (u['department'] as String? ?? '').toLowerCase().trim();

    if (role.contains('school') || dept.contains('school')) {
      if (role.contains('guardian') || role.contains('parent')) {
        return 'school_guardian';
      }
      return 'school_faculty';
    }
    if (role == 'madrassa parent' || role == 'madrassa guardian' || role.contains('madrassa')) {
      if (role.contains('guardian') || role.contains('parent')) {
        return 'madrassa_guardian';
      }
      return 'madrassa_faculty';
    }
    if (role.contains('doc') || role.contains('dis') || role.contains('rec') || role.contains('nurse') || role.contains('sup') || role.contains('supervisor') || dept.contains('dispensary') || dept.contains('health')) {
      return 'dispensary';
    }
    if (role.contains('kitchen') || role.contains('cook') || role.contains('food') || role.contains('token') || role.contains('daster') || dept.contains('kitchen') || dept.contains('daster')) {
      return 'kitchen';
    }
    return 'office';
  }

  bool _isOffboardedOrArchived(Map<String, dynamic> item) {
    final status = (item['status'] ?? item['accountStatus'] ?? item['studentStatus'] ?? 'active').toString().toLowerCase().trim();
    final isPendingRestore = (item['restoreRequestStatus'] ?? '').toString().toLowerCase().trim() == 'pending' ||
        item['restoreRequested'] == true;
    return status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        status == 'archived' ||
        status == 'hifz_completed' ||
        status == 'hifz completed' ||
        status == 'left' ||
        status == 'dropped' ||
        status == 'dropped_out' ||
        item['isActive'] == false ||
        item['isRevoked'] == true ||
        item['accessRevoked'] == true ||
        isPendingRestore;
  }

  /// Offboarded HR employees (local_employees) not already in [existing],
  /// so the HQ Manager sees both in User Management.
  List<Map<String, dynamic>> _offboardedEmployeeRecords(String branchId, List<Map<String, dynamic>> existing) {
    final out = <Map<String, dynamic>>[];
    try {
      if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return out;
      final empBox = Hive.box(LocalStorageService.employeesBox);
      for (final val in empBox.values) {
        if (val is! Map) continue;
        final emp = Map<String, dynamic>.from(val);
        final empBranch = (emp['branchId'] ?? '').toString().trim().toLowerCase();
        if (branchId != 'all' && branchId != 'global' && empBranch.isNotEmpty && empBranch != branchId.trim().toLowerCase()) {
          continue;
        }
        final isActive = emp['isActive'] as bool? ?? true;
        final empStatus = (emp['status'] ?? emp['employeeStatus'] ?? '').toString().trim().toLowerCase();
        final isEmpOffboarded = !isActive ||
            empStatus == 'inactive' ||
            empStatus == 'offboarded' ||
            empStatus == 'terminated' ||
            empStatus == 'resigned' ||
            empStatus == 'left' ||
            empStatus.contains('offboard');
        if (!isEmpOffboarded) continue;

        final empId = emp['localId'] ?? emp['id'] ?? '';
        final cleanCnic = (emp['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
        bool matches(Map<String, dynamic> r) {
          final rEmpId = (r['linkedEmployeeId'] ?? '').toString();
          final rCnic = (r['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          return (empId.toString().isNotEmpty && rEmpId == empId.toString()) ||
              (cleanCnic.isNotEmpty && rCnic == cleanCnic);
        }
        if (existing.any(matches) || out.any(matches)) continue;

        final empItem = Map<String, dynamic>.from(emp);
        empItem['isEmployeeRecord'] = true;
        empItem['status'] = 'offboarded';
        empItem['role'] = emp['designation'] ?? emp['role'] ?? 'Employee';
        out.add(empItem);
      }
    } catch (_) {}
    return out;
  }

  Widget _emptyState(RoleThemeData t, IconData icon, String title, String subtitle, {bool isError = false}) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          GEmptyIllustration.inferred(
            icon: icon,
            title: title,
            subtitle: subtitle,
            size: 148,
          ),
          const SizedBox(height: 16),
          Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.textPrimary)),
          const SizedBox(height: 6),
          Text(subtitle, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: t.textSecondary)),
        ]),
      ),
    );
  }

  // ── Family view ──

  Widget _buildFamilyView(List<Map<String, dynamic>> list, String branchId, RoleThemeData t) {
    Map<String, Map<String, dynamic>> cnicToGuardian = {};
    Map<String, List<Map<String, dynamic>>> families = {};
    List<Map<String, dynamic>> adultsWithoutChildren = [];

    for (var data in list) {
      if (data['isAdult'] == true) {
        final cnic = data['cnic'] as String? ?? '';
        if (cnic.isNotEmpty) cnicToGuardian[cnic] = data;
        adultsWithoutChildren.add(data);
      } else {
        final guardianCnic = data['guardianCnic'] as String? ?? 'Unknown';
        families.putIfAbsent(guardianCnic, () => []);
        families[guardianCnic]!.add(data);
      }
    }
    for (var gc in families.keys) {
      adultsWithoutChildren.removeWhere((a) => a['cnic'] == gc);
    }

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 24),
      children: [
        ...families.entries.map((entry) => _familyCard(
          t: t, guardianName: cnicToGuardian[entry.key]?['name'] ?? 'Unknown',
          guardianCnic: entry.key, guardian: cnicToGuardian[entry.key],
          children: entry.value, branchId: branchId,
        )),
        if (adultsWithoutChildren.isNotEmpty)
          _soloAdultsCard(adultsWithoutChildren, branchId, t),
      ],
    );
  }

  Widget _familyCard({required RoleThemeData t, required String guardianName,
      required String guardianCnic, required Map<String, dynamic>? guardian,
      required List<Map<String, dynamic>> children, required String branchId}) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: t.bgCard, borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.bgRule, width: 0.8),
        boxShadow: [BoxShadow(color: SoftPalette.gray900.withValues(alpha: 0.04), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          leading: Container(padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(color: t.accentMuted, borderRadius: BorderRadius.circular(10)),
              child: Icon(Icons.family_restroom_rounded, color: t.accent, size: 20)),
          title: Text(guardianName, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: t.textPrimary)),
          subtitle: Text('${children.length} child${children.length != 1 ? 'ren' : ''}',
              style: TextStyle(fontSize: 11, color: t.textSecondary)),
          children: [
            if (guardian != null)
              _familyMemberTile(guardian, Icons.person_rounded, t.accent, branchId, t, isGuardian: true),
            ...children.map((c) => _familyMemberTile(c, Icons.child_care_rounded, SoftPalette.orange350, branchId, t)),
          ],
        ),
      ),
    );
  }

  Widget _familyMemberTile(Map<String, dynamic> data, IconData icon, Color color, String branchId, RoleThemeData t, {bool isGuardian = false}) {
    final resolvedName = LocalStorageService.resolveCanonicalPatientName(data);
    final displayName = resolvedName.isNotEmpty ? resolvedName : (data['name'] ?? data['patientName'] ?? 'N/A').toString();
    final memberId = (data['patientId'] ?? data['id'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.15))),
      child: Row(children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(displayName, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: t.textPrimary)),
          Text('${data['gender'] ?? 'N/A'} · ${data['age']?.toString() ?? '?'} yrs',
              style: TextStyle(fontSize: 11, color: t.textSecondary)),
        ])),
        GestureDetector(
          onTap: () => _openDetail(memberId, branchId),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Text('View', style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
          ),
        ),
      ]),
    );
  }

  Widget _soloAdultsCard(List<Map<String, dynamic>> adults, String branchId, RoleThemeData t) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: t.bgCard, borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.bgRule, width: 0.8),
        boxShadow: [BoxShadow(color: SoftPalette.gray900.withValues(alpha: 0.04), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          leading: Container(padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(color: t.accentMuted, borderRadius: BorderRadius.circular(10)),
              child: Icon(Icons.person_outline_rounded, color: t.accent, size: 20)),
          title: Text('Adults without Children', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: t.textPrimary)),
          subtitle: Text('${adults.length} individual${adults.length != 1 ? 's' : ''}',
              style: TextStyle(fontSize: 11, color: t.textSecondary)),
          children: adults.map((a) => _familyMemberTile(a, Icons.person_rounded, t.accent, branchId, t)).toList(),
        ),
      ),
    );
  }

  // ── Stream ──

  // ignore: unused_element
  Future<QuerySnapshot> _loadUsersSnapshot(String branchId) async {
    final normalizedBranch = branchId.trim().toLowerCase();
    if (normalizedBranch.isEmpty || normalizedBranch == 'all' || normalizedBranch == 'global') {
      return FirebaseFirestore.instance.collection('users').limit(200).get();
    }
    return FirebaseFirestore.instance
        .collection('branches')
        .doc(normalizedBranch)
        .collection('users')
        .limit(200)
        .get();
  }


  void _showEnlargedPhotoDialog(
    BuildContext context,
    String name,
    String? photoUrl,
    String role,
    RoleThemeData t,
  ) {
    final bytes = photoUrl != null && photoUrl.trim().isNotEmpty
        ? ImageUploadService.decodeBase64ToBytes(photoUrl)
        : null;

    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (ctx) {
        final isDark = UserThemeService.isDarkMode() ||
            Theme.of(context).brightness == Brightness.dark ||
            t.isDarkCanvas;

        // Solid executive palette tokens (zero translucency / zero glassmorphic slop)
        final cardBgColor = isDark ? const Color(0xFF18181B) : Colors.white;
        final cardBorderColor = isDark ? const Color(0xFF27272A) : const Color(0xFFE2E8F0);
        final textPrimaryColor = isDark ? Colors.white : const Color(0xFF0F172A);
        final textSecondaryColor = isDark ? const Color(0xFFA1A1AA) : const Color(0xFF64748B);
        final innerSpacerColor = isDark ? const Color(0xFF18181B) : Colors.white;
        final surfaceCardColor = isDark ? const Color(0xFF27272A) : const Color(0xFFF8FAFC);

        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 440),
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
            decoration: BoxDecoration(
              color: cardBgColor,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: cardBorderColor,
                width: 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: isDark ? const Color(0x66000000) : const Color(0x14000000),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header bar
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(7.5),
                          decoration: BoxDecoration(
                            color: surfaceCardColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: cardBorderColor),
                          ),
                          child: Icon(Icons.shield_outlined, color: textPrimaryColor, size: 18),
                        ),
                        const SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Profile Photo',
                              style: TextStyle(
                                color: textPrimaryColor,
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.2,
                              ),
                            ),
                            Text(
                              'Executive Identity & Avatar',
                              style: TextStyle(
                                color: textSecondaryColor,
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: () => Navigator.pop(ctx),
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: surfaceCardColor,
                            shape: BoxShape.circle,
                            border: Border.all(color: cardBorderColor),
                          ),
                          child: Icon(Icons.close_rounded, size: 18, color: textSecondaryColor),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 22),

                // Solid Tactile Avatar Showcase (zero glow halos / zero sweep gradients)
                Container(
                  width: 220,
                  height: 220,
                  decoration: BoxDecoration(
                    color: innerSpacerColor,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isDark ? const Color(0xFF3F3F46) : const Color(0xFFCBD5E1),
                      width: 3.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: isDark ? const Color(0x40000000) : const Color(0x10000000),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(4.0),
                  child: ClipOval(
                    child: photoUrl != null && photoUrl.trim().isNotEmpty
                        ? (bytes != null
                            ? Image.memory(bytes, fit: BoxFit.cover, width: 206, height: 206)
                            : Image.network(photoUrl, fit: BoxFit.cover, width: 206, height: 206, errorBuilder: (_, _, _) => _buildFallbackAvatar(name, t, size: 206, isDark: isDark)))
                        : _buildFallbackAvatar(name, t, size: 206, isDark: isDark),
                  ),
                ),
                const SizedBox(height: 18),

                // User Name
                Text(
                  name,
                  style: TextStyle(
                    color: textPrimaryColor,
                    fontSize: 21.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),

                // Badges: Executive Role & Active
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                      decoration: BoxDecoration(
                        color: surfaceCardColor,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: cardBorderColor),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.shield_outlined, size: 13, color: textPrimaryColor),
                          const SizedBox(width: 5),
                          Text(
                            role.toUpperCase(),
                            style: TextStyle(
                              color: textPrimaryColor,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF064E3B) : const Color(0xFFDCFCE7),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: isDark ? const Color(0xFF047857) : const Color(0xFF86EFAC),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6.5,
                            height: 6.5,
                            decoration: const BoxDecoration(
                              color: Color(0xFF22C55E),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5.5),
                          Text(
                            'Active User',
                            style: TextStyle(
                              color: isDark ? const Color(0xFF6EE7B7) : const Color(0xFF166534),
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFallbackAvatar(
    String name,
    RoleThemeData t, {
    required double size,
    bool isDark = true,
  }) {
    final initials = name.trim().isNotEmpty
        ? name.trim().split(RegExp(r'\s+')).take(2).map((e) => e.isNotEmpty ? e[0].toUpperCase() : '').join()
        : '?';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF27272A) : const Color(0xFFE2E8F0),
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        initials,
        style: TextStyle(
          color: isDark ? Colors.white : const Color(0xFF0F172A),
          fontWeight: FontWeight.w800,
          fontSize: size * 0.36,
          letterSpacing: 2,
        ),
      ),
    );
  }

  void _openAccessControlMatrixSheet(BuildContext context, RoleThemeData t) {
    if (!_isChairmanActor()) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: const Text('Access Denied: Only the Chairman may open and use the Master Access Control Matrix.'),
          backgroundColor: SoftPalette.red550,
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return DraggableScrollableSheet(
          initialChildSize: 0.90,
          maxChildSize: 0.96,
          minChildSize: 0.5,
          builder: (sheetCtx, scrollController) {
            return _AccessControlMatrixView(
              scrollController: scrollController,
              t: t,
            );
          },
        );
      },
    );
  }
}

// ─── Formatters ───────────────────────────────────────────────────────────────
class CNICInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    final buffer = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      buffer.write(digits[i]);
      if ((i == 4 || i == 11) && i != digits.length - 1) buffer.write('-');
    }
    return TextEditingValue(text: buffer.toString(), selection: TextSelection.collapsed(offset: buffer.length));
  }
}

// ─── Chairman Access Control Matrix View Widget ────────────────────────────────
class _AccessControlMatrixView extends StatefulWidget {
  final ScrollController scrollController;
  final RoleThemeData t;

  const _AccessControlMatrixView({
    required this.scrollController,
    required this.t,
  });

  @override
  State<_AccessControlMatrixView> createState() => _AccessControlMatrixViewState();
}

class _AccessControlMatrixViewState extends State<_AccessControlMatrixView> with SingleTickerProviderStateMixin {
  late TabController _tabCtrl;
  String _query = '';
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 2, vsync: this);
  }

  Future<QuerySnapshot> _loadUsersSnapshot([String branchId = 'all']) async {
    final normalizedBranch = branchId.trim().toLowerCase();
    if (normalizedBranch.isEmpty || normalizedBranch == 'all' || normalizedBranch == 'global') {
      return FirebaseFirestore.instance.collection('users').limit(200).get();
    }
    return FirebaseFirestore.instance
        .collection('branches')
        .doc(normalizedBranch)
        .collection('users')
        .limit(200)
        .get();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.t;
    final modules = UserModuleAccessService.systemModules;

    return Container(
      decoration: BoxDecoration(
        color: SoftPalette.slate900,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: t.accent.withValues(alpha: 0.4), width: 1.5),
      ),
      child: Column(
        children: [
          // Drag Handle
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 10, bottom: 6),
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: SoftPalette.gray50A30, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          // Header
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: SoftPalette.emerald700.withValues(alpha: 0.3),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(Icons.admin_panel_settings_rounded, color: SoftPalette.emerald350, size: 24),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: const [
                        Text('Master Access Control Matrix', style: TextStyle(color: SoftPalette.gray50, fontSize: 17, fontWeight: FontWeight.bold)),
                        Text('Chairman Authority & Module Permission Overrides', style: TextStyle(color: SoftPalette.gray50A60, fontSize: 11)),
                      ],
                    ),
                  ],
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded, color: SoftPalette.gray50A70),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabCtrl,
            labelColor: SoftPalette.emerald350,
            unselectedLabelColor: SoftPalette.gray50A60,
            indicatorColor: SoftPalette.emerald350,
            tabs: const [
              Tab(icon: Icon(Icons.person_off_rounded, size: 18), text: 'User Module Overrides'),
              Tab(icon: Icon(Icons.table_chart_rounded, size: 18), text: 'Role Access Matrix'),
            ],
          ),
          Expanded(
            child: TabBarView(
              controller: _tabCtrl,
              children: [
                _buildUserOverridesTab(context, t, modules),
                _buildRoleMatrixTab(t),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUserOverridesTab(BuildContext context, RoleThemeData t, List<Map<String, String>> modules) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Container(
            height: 42,
            decoration: BoxDecoration(color: SoftPalette.slate800, borderRadius: BorderRadius.circular(12)),
            child: TextField(
              controller: _searchCtrl,
              style: const TextStyle(color: SoftPalette.gray50, fontSize: 13),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
              decoration: const InputDecoration(
                hintText: 'Search user by name, username, or role...',
                hintStyle: TextStyle(color: SoftPalette.gray50A54, fontSize: 12),
                prefixIcon: Icon(Icons.search, color: SoftPalette.gray50A54, size: 18),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 10),
              ),
            ),
          ),
        ),
        Expanded(
          child: FutureBuilder<QuerySnapshot>(
            future: _loadUsersSnapshot('all'),
            builder: (ctx, snap) {
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }
              final docs = snap.data!.docs;
              var users = docs.map((d) {
                final data = Map<String, dynamic>.from(d.data() as Map);
                data['id'] = d.id;
                return data;
              }).toList();

              if (_query.isNotEmpty) {
                users = users.where((u) {
                  final name = (u['name'] ?? u['username'] ?? '').toString().toLowerCase();
                  final role = (u['role'] ?? '').toString().toLowerCase();
                  return name.contains(_query) || role.contains(_query);
                }).toList();
              }

              users.sort((a, b) {
                final roleA = (a['role'] ?? '').toString().toLowerCase().trim();
                final roleB = (b['role'] ?? '').toString().toLowerCase().trim();
                if (roleA == 'chairman' && roleB != 'chairman') return -1;
                if (roleA != 'chairman' && roleB == 'chairman') return 1;
                return (a['name'] ?? a['username'] ?? '').toString().compareTo((b['name'] ?? b['username'] ?? '').toString());
              });

              return ListView.builder(
                controller: widget.scrollController,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                itemCount: users.length,
                itemBuilder: (ctx, idx) {
                  final user = users[idx];
                  final userId = (user['id'] ?? user['localId'] ?? user['username'] ?? '').toString();
                  final name = (user['name'] ?? user['username'] ?? 'User').toString();
                  final role = (user['role'] ?? 'staff').toString();
                  final isChairman = role.toLowerCase().trim() == 'chairman';

                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      gradient: isChairman
                          ? const LinearGradient(
                              colors: [SoftPalette.amber800, SoftPalette.slate800],
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                            )
                          : null,
                      color: isChairman ? null : SoftPalette.slate800,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isChairman ? SoftPalette.amber300 : SoftPalette.gray50A10,
                        width: isChairman ? 1.8 : 1.0,
                      ),
                      boxShadow: isChairman
                          ? [
                              BoxShadow(
                                color: SoftPalette.amber300.withValues(alpha: 0.3),
                                blurRadius: 14,
                                spreadRadius: 1,
                              )
                            ]
                          : null,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(14.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  CircleAvatar(
                                    backgroundColor: isChairman ? SoftPalette.orange400 : SoftPalette.emerald700,
                                    child: Text(name.isNotEmpty ? name[0].toUpperCase() : 'U', style: const TextStyle(color: SoftPalette.gray50, fontWeight: FontWeight.bold)),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(name, style: const TextStyle(color: SoftPalette.gray50, fontWeight: FontWeight.bold, fontSize: 14)),
                                      Text('Role: ${role.toUpperCase()} | Branch: ${user['branchId'] ?? 'all'}', style: const TextStyle(color: SoftPalette.gray50A60, fontSize: 11)),
                                    ],
                                  ),
                                ],
                              ),
                              if (isChairman)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                  decoration: BoxDecoration(color: SoftPalette.orange400.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(20), border: Border.all(color: SoftPalette.orange400)),
                                  child: const Text('👑 Chairman (Unrestricted)', style: TextStyle(color: SoftPalette.amber300, fontSize: 10, fontWeight: FontWeight.bold)),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          const Divider(color: SoftPalette.gray50A12, height: 1),
                          const SizedBox(height: 8),
                          if (isChairman)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6.0),
                              child: Text('The Chairman is the highest authority in GMWF and has 100% unrestricted access to all modules and finance.', style: TextStyle(color: SoftPalette.gray50A70, fontSize: 11, fontStyle: FontStyle.italic)),
                            )
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: modules.map((mod) {
                                final modId = mod['id']!;
                                final modName = mod['name']!;
                                final isBlocked = UserModuleAccessService.isModuleBlockedForUser(userId, modId);
                                final isAllowed = UserModuleAccessService.canUserAccessModule(userId: userId, role: role, moduleId: modId);

                                return FilterChip(
                                  selected: isAllowed,
                                  showCheckmark: false,
                                  avatar: Icon(
                                    isBlocked ? Icons.block_rounded : (isAllowed ? Icons.check_circle_rounded : Icons.lock_outline_rounded),
                                    size: 14,
                                    color: isBlocked ? SoftPalette.red400 : (isAllowed ? SoftPalette.emerald200 : SoftPalette.gray50A54),
                                  ),
                                  label: Text(
                                    isBlocked ? '$modName (BLOCKED)' : modName,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: isBlocked ? SoftPalette.red400 : (isAllowed ? SoftPalette.gray50 : SoftPalette.gray50A54),
                                    ),
                                  ),
                                  selectedColor: isBlocked ? SoftPalette.red400.withValues(alpha: 0.2) : SoftPalette.emerald700,
                                  backgroundColor: SoftPalette.slate900,
                                  side: BorderSide(
                                    color: isBlocked ? SoftPalette.red400 : (isAllowed ? SoftPalette.emerald350 : SoftPalette.gray50A24),
                                  ),
                                  onSelected: (val) async {
                                    final newBlocked = !isBlocked;
                                    await UserModuleAccessService.setModuleAccessForUser(
                                      userId: userId,
                                      moduleId: modId,
                                      isBlocked: newBlocked,
                                      performedBy: 'Chairman',
                                    );
                                    if (!mounted) return;
                                    setState(() {});
                                    AppToast.fromSnackBar(
                                      SnackBar(
                                        content: Text(newBlocked
                                            ? 'Blocked $modName for $name'
                                            : 'Unblocked $modName for $name'),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  },
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRoleMatrixTab(RoleThemeData t) {
    final matrix = UserModuleAccessService.getRoleDefaultsMap();

    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: const EdgeInsets.all(16),
      child: Table(
        border: TableBorder.all(color: SoftPalette.gray50A24, borderRadius: BorderRadius.circular(10)),
        columnWidths: const {
          0: FlexColumnWidth(1.2),
          1: FlexColumnWidth(2.5),
        },
        children: [
          TableRow(
            decoration: const BoxDecoration(color: SoftPalette.slate800),
            children: const [
              Padding(padding: EdgeInsets.all(10), child: Text('Role Title', style: TextStyle(color: SoftPalette.gray50, fontWeight: FontWeight.bold, fontSize: 12))),
              Padding(padding: EdgeInsets.all(10), child: Text('Permitted System Modules & Scope', style: TextStyle(color: SoftPalette.gray50, fontWeight: FontWeight.bold, fontSize: 12))),
            ],
          ),
          ...matrix.entries.map((e) {
            return TableRow(
              children: [
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(e.key, style: const TextStyle(color: SoftPalette.emerald350, fontWeight: FontWeight.bold, fontSize: 12)),
                ),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: e.value.map((m) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: SoftPalette.gray50A10, borderRadius: BorderRadius.circular(4)),
                        child: Text(m, style: const TextStyle(color: SoftPalette.gray50A70, fontSize: 10)),
                      );
                    }).toList(),
                  ),
                ),
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _UserScreenSectionItem {
  final bool isBanner;
  final bool isHeader;
  final String? categoryKey;
  final String? title;
  final int? count;
  final IconData? icon;
  final Color? color;
  final bool isCollapsed;
  final List<Map<String, dynamic>>? bannerList;
  final Map<String, dynamic>? userData;

  _UserScreenSectionItem.banner(this.bannerList)
      : isBanner = true,
        isHeader = false,
        categoryKey = null,
        title = null,
        count = null,
        icon = null,
        color = null,
        isCollapsed = false,
        userData = null;

  _UserScreenSectionItem.header(this.categoryKey, this.title, this.count, this.icon, this.color, {this.isCollapsed = false})
      : isBanner = false,
        isHeader = true,
        bannerList = null,
        userData = null;

  _UserScreenSectionItem.card(this.userData)
      : isBanner = false,
        isHeader = false,
        categoryKey = null,
        title = null,
        count = null,
        icon = null,
        color = null,
        isCollapsed = false,
        bannerList = null;
}
