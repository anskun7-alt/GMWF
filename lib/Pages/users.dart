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

import 'package:gmwf/services/patient_branch_download.dart';
import 'package:gmwf/pages/dispensary/widgets/family_fix_dialog.dart';
import 'package:gmwf/services/family_fix.dart';
import 'package:gmwf/services/patient_record_rules.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_directory.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';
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
import '../services/family_name_rules.dart';
import '../services/patient_insights.dart';
import 'patients/patient_panel_sections.dart';
import 'dispensary/widgets/allergy_strip.dart';
import 'package:gmwf/services/family_spouse.dart';
import 'package:gmwf/services/patient_allergies.dart';
import 'patients/patient_manage_dialogs.dart';
import '../services/offline_auth_service.dart';
import '../services/auth_service.dart';
import '../services/image_upload_service.dart';
import '../widgets/global_module_wrapper.dart';
import '../widgets/device_badge_widget.dart';
import '../widgets/gmwf_empty_state.dart';
import '../widgets/restore_deleted_patients_dialog.dart';
import '../utils/formatters.dart';
import 'package:intl/intl.dart' show DateFormat;
import '../services/cloud/sync_log.dart';
import '../utils/debounced_box_listenable.dart';
import '../utils/branch_labels.dart';
import '../services/user_module_access_service.dart';
import '../services/device_info_service.dart';
import '../services/finance_local_storage.dart';
import '../services/deleted_records.dart';
import '../services/user_record_rules.dart';
import '../services/staff_patient_link_service.dart';
import '../services/sync_service.dart';
import '../realtime/realtime_manager.dart';
import '../widgets/gmwf_loading.dart';
import '../widgets/gmwf_pickers.dart';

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

  /// Patient view: patient categories (Zakat / Non-Zakat / GMWF …) the user chose not to see.
  Set<String>? _hiddenPatientStatuses;
  String? _selectedPatientKey;
  String _searchQuery = '';
  final TextEditingController _searchCtrl = TextEditingController();

  /// Staff view: roles / departments the user chose not to see (OfficeErpPickFilter).
  Set<String>? _hiddenStaffRoles;
  Set<String>? _hiddenStaffDepts;
  String? _genderFilter;
  String? _ageFilter;
  bool _familyView = false;
  String _selectedCategoryFilter = 'all';
  Box? _localBox;
  final Set<String> _syncedBranches = {};
  /// Branches whose patient list is being fetched right now (screen only).
  final Set<String> _patientsDownloading = {};
  static DateTime? _lastBranchesFetch;

  @override
  void initState() {
    super.initState();
    PatientBranchDownload.progress.addListener(_onPatientDownloadProgress);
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

  /// Branch scope (user, 2026-12-04): only HQ Manager / Chairman / CEO see other branches.
  bool get _canSeeOtherBranches => BranchScope.canAccessOtherBranches(widget.currentUserRole);

  /// The branch a non-HQ user is locked to (this PC's branch), else the screen's branch.
  String get _scopeBranch {
    final b = (widget.branchId ?? '').toLowerCase().trim();
    if (!_canSeeOtherBranches) {
      final home = BranchScope.homeBranch();
      if (home != null && (b.isEmpty || b == 'all' || b == 'global' || !BranchScope.isHomeBranch(b))) return home;
    }
    return b;
  }
  Future<void> _loadBranches() async {
    // 1. Instant load from local cache if available
    try {
      if (_localBox != null && _localBox!.containsKey('cached_branches_list')) {
        final cached = _localBox!.get('cached_branches_list');
        if (cached is List && cached.isNotEmpty) {
          var list = cached.map((e) => Map<String, dynamic>.from(e as Map)).toList();
          final userBranch = _scopeBranch;
          if (!_canSeeOtherBranches && userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global' && userBranch != 'unknown') {
            list = list.where((b) {
              final bId = (b['id'] as String).toLowerCase().trim();
              return bId == userBranch || bId.contains(userBranch) || userBranch.contains(bId) || BranchScope.isHomeBranch(bId, home: userBranch);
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
    } catch (e, st) { logQuiet(e, st, 'users#1'); }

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
      } catch (e, st) { logQuiet(e, st, 'users#2'); }

      final userBranch = _scopeBranch;
      var branches = rawBranches;
      if (!_canSeeOtherBranches && userBranch.isNotEmpty && userBranch != 'all' && userBranch != 'global' && userBranch != 'unknown') {
        branches = branches.where((b) {
          final bId = (b['id'] as String).toLowerCase().trim();
          return bId == userBranch || bId.contains(userBranch) || userBranch.contains(bId) || BranchScope.isHomeBranch(bId, home: userBranch);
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
            if (_canSeeOtherBranches) {'id': 'all', 'name': 'All Branches'},
            {'id': fallbackBranch, 'name': fallbackBranch.toUpperCase()}
          ];
          _tabController = TabController(length: _branches.length, vsync: this);
        });
      }
    }
  }

  @override
  void dispose() {
    PatientBranchDownload.progress.removeListener(_onPatientDownloadProgress);
    _tabController?.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);

    if (_branches.isEmpty || _tabController == null) {
      final c = context.comfort;
      return ColoredBox(
        color: c.background,
        child: GmwfLoading(
          message: 'Loading branches…',
          detail: widget.isPatientMode ? 'The patient list opens next.' : 'The staff list opens next.',
        ),
      );
    }

    // All three modes are on the Office ERP frame: staff and guardians share
    // _buildStaffErp (guardians: guardian / parent / student roles only),
    // patients use _buildPatientErp.
    if (widget.isPatientMode) return _buildPatientErp(context, t);
    return _buildStaffErp(context, t);
  }

  Future<void> _refreshData([String? branchId]) async {
    final bId = branchId ?? (_tabController != null && _branches.isNotEmpty ? _branches[_tabController!.index]['id'] as String : (widget.branchId ?? 'all'));
    try {
      if (widget.isPatientMode) {
        await _syncPatientsForBranch(bId);
      } else {
        await _syncUsersForBranch(bId, force: true);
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
            backgroundColor: context.comfort.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text('Repair error: $e'),
            backgroundColor: context.comfort.danger,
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
            backgroundColor: ok ? context.comfort.success : context.comfort.danger,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Heal Kashif error: $e'), backgroundColor: context.comfort.danger),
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
            backgroundColor: context.comfort.success,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Upload failed: $e'), backgroundColor: context.comfort.danger),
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
      sanitized['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      sanitized['pendingSync'] = true;

      // A restore takes the account off the shared deleted list (this PC and the cloud),
      // otherwise every PC would drop it again on its next download.
      for (final id in UserRecordRules.idsOf(uid: uid, email: email, username: username)) {
        await DeletedRecords.remove(DeletedRecords.user, id);
      }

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
            backgroundColor: context.comfort.success,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text('Failed to heal account: $e'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    }
  }

  // ── Restore a deleted user ───────────────────────────────────────────────────
  //
  // "Delete user" removes the account from this PC and marks its cloud record deleted
  // (isDeleted / status 'deleted'); the profile itself stays in the cloud. This lists those
  // records and brings one back: active again here at once, and in the cloud as soon as
  // uploads run. Nothing else is changed.

  /// A delete also writes its "deleted" marks under the username and the e-mail as document
  /// ids. Where no such account document existed, that leaves a record holding ONLY the marks.
  static bool _isDeleteMarkerOnly(Map<String, dynamic> d) =>
      (d['email'] ?? '').toString().trim().isEmpty &&
      (d['role'] ?? '').toString().trim().isEmpty &&
      (d['name'] ?? d['username'] ?? '').toString().trim().isEmpty;

  Future<List<Map<String, dynamic>>> _loadDeletedUsers() async {
    final byId = <String, Map<String, dynamic>>{};
    for (final q in [
      FirebaseFirestore.instance.collection('users').where('isDeleted', isEqualTo: true),
      FirebaseFirestore.instance.collection('users').where('status', isEqualTo: 'deleted'),
    ]) {
      final snap = await q.get().timeout(const Duration(seconds: 12));
      for (final doc in snap.docs) {
        final d = Map<String, dynamic>.from(doc.data());
        if (_isDeleteMarkerOnly(d)) continue;
        d['uid'] = (d['uid'] ?? '').toString().trim().isNotEmpty ? d['uid'] : doc.id;
        d['_docId'] = doc.id;
        byId[doc.id] = d;
      }
    }
    DateTime? at(Map<String, dynamic> d) {
      final v = d['deletedAt'];
      if (v is Timestamp) return v.toDate();
      return DateTime.tryParse(v?.toString() ?? '');
    }

    return byId.values.toList()
      ..sort((a, b) => (at(b) ?? DateTime(2000)).compareTo(at(a) ?? DateTime(2000)));
  }

  Future<void> _restoreDeletedUser(Map<String, dynamic> cloud) async {
    final docId = (cloud['_docId'] ?? cloud['uid']).toString();
    final branch = (cloud['branchId'] ?? cloud['branch'] ?? '').toString().trim().toLowerCase();
    final data = Map<String, dynamic>.from(cloud)
      ..remove('_docId')
      ..remove('deletedAt');

    // Active again on this PC, queued for the cloud, and written directly when the cloud answers.
    await _healSingleAccount(data);

    // Best effort: take the old "deleted at" stamp off the cloud records, and remove the
    // marker-only records the delete left under the username / e-mail.
    try {
      final fs = FirebaseFirestore.instance;
      final clear = {'deletedAt': FieldValue.delete()};
      await fs.collection('users').doc(docId).set(clear, SetOptions(merge: true)).timeout(const Duration(seconds: 6));
      if (branch.isNotEmpty && branch != 'all' && branch != 'global') {
        await fs
            .collection('branches')
            .doc(branch)
            .collection('users')
            .doc(docId)
            .set(clear, SetOptions(merge: true))
            .timeout(const Duration(seconds: 6));
      }
      final twins = <String>{
        (cloud['usernameLower'] ?? cloud['username'] ?? '').toString().trim().toLowerCase(),
        (cloud['name'] ?? '').toString().trim().toLowerCase(),
        (cloud['email'] ?? '').toString().trim().toLowerCase(),
      }..removeWhere((id) => id.isEmpty || id == docId || id.contains('/'));
      for (final id in twins) {
        final refs = [
          fs.collection('users').doc(id),
          if (branch.isNotEmpty && branch != 'all' && branch != 'global')
            fs.collection('branches').doc(branch).collection('users').doc(id),
        ];
        for (final ref in refs) {
          final snap = await ref.get().timeout(const Duration(seconds: 6));
          if (snap.exists && _isDeleteMarkerOnly(Map<String, dynamic>.from(snap.data() ?? {}))) {
            await ref.delete().timeout(const Duration(seconds: 6));
          }
        }
      }
    } catch (e) {
      // Not fatal: the account itself is restored; the upload queue carries the active status.
      debugPrint('[Users] restore clean-up skipped: $e');
    }
    SyncLog.write('Deleted user restored: ${cloud['email'] ?? cloud['username'] ?? docId} '
        '(${cloud['role'] ?? ''}, ${branch.isEmpty ? 'no branch' : branch})');
  }

  Future<void> _openRestoreDeletedUsers() async {
    final future = _loadDeletedUsers();
    final restored = <String>{};
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        final c = ctx.comfort;
        return GmwfDialog(
          icon: Icons.restore_rounded,
          title: 'Restore a deleted user',
          subtitle: 'Accounts that were deleted. Restoring makes the account active again with its old details.',
          maxWidth: 640,
          maxHeight: 620,
          scrollBody: false,
          bodyPadding: EdgeInsets.zero,
          body: FutureBuilder<List<Map<String, dynamic>>>(
                  future: future,
                  builder: (ctx, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const GmwfLoading(message: 'Looking for deleted accounts…', detail: 'Reading the cloud user list.');
                    }
                    if (snap.hasError) {
                      return Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'The deleted accounts are kept in the cloud and it could not be reached just now. '
                          'Check the internet and try again.\n\n${snap.error}',
                          style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.4),
                        ),
                      );
                    }
                    final list = snap.data ?? const [];
                    if (list.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(child: Text('No deleted accounts found.', style: TextStyle(color: c.textSecondary))),
                      );
                    }
                    return ListView.builder(
                      shrinkWrap: true,
                      itemCount: list.length,
                      itemBuilder: (ctx, i) {
                        final u = list[i];
                        final id = (u['_docId'] ?? u['uid']).toString();
                        final done = restored.contains(id);
                        final name = resolveUserDisplayName(u, fallback: (u['email'] ?? id).toString());
                        final v = u['deletedAt'];
                        final at = v is Timestamp ? v.toDate() : DateTime.tryParse(v?.toString() ?? '');
                        final sub = [
                          if ((u['email'] ?? '').toString().isNotEmpty) u['email'].toString(),
                          if ((u['role'] ?? '').toString().isNotEmpty) _titleCase(u['role'].toString()),
                          if ((u['branchId'] ?? '').toString().isNotEmpty) _titleCase(u['branchId'].toString()),
                          if (at != null) 'deleted ${DateFormat('dd-MM-yyyy, h:mm a').format(at.toLocal())}',
                        ].join(' · ');
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
                          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                          child: Row(children: [
                            Expanded(
                              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text(name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.textPrimary)),
                                Text(sub,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12, color: c.textSecondary)),
                              ]),
                            ),
                            const SizedBox(width: 12),
                            done
                                ? Row(mainAxisSize: MainAxisSize.min, children: [
                                    Icon(Icons.check_circle_rounded, size: 16, color: c.success),
                                    const SizedBox(width: 6),
                                    Text('Restored', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.success)),
                                  ])
                                : FilledButton(
                                    onPressed: () async {
                                      await _restoreDeletedUser(u);
                                      if (ctx.mounted) setLocal(() => restored.add(id));
                                    },
                                    child: const Text('Restore'),
                                  ),
                          ]),
                        );
                      },
                    );
                  },
                ),
        );
      }),
    );
    if (restored.isNotEmpty && mounted) setState(() {});
  }

  /// [force]: the Refresh button; skips the download's 24-hour pause (it used to do nothing).
  Future<void> _syncUsersForBranch(String branchId, {bool force = false}) async {
    try {
      if (branchId == 'all' || branchId == 'global') {
        await LocalStorageService.downloadUsers('all', force);
      } else {
        await LocalStorageService.downloadUsers(branchId, force);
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
      } catch (e, st) { logQuiet(e, st, 'users#3'); }
    } catch (e) {
      debugPrint('[UsersScreen] _syncUsersForBranch error: $e');
    }
  }

  Future<void> _syncPatientsForBranch(String branchId) async {
    // "All Branches": there is no cloud branch called "all" — fetch each real branch.
    final key = branchId.toLowerCase().trim();
    if (key == 'all' || key == 'global') {
      for (final b in _branches) {
        final id = (b['id'] ?? '').toString();
        final k = id.toLowerCase().trim();
        if (k.isEmpty || k == 'all' || k == 'global') continue;
        await _syncPatientsForBranch(id);
      }
      return;
    }
    // The whole branch, once per PC, in pages; afterwards only what changed. (It used to take
    // the first 100 records and then only records changed since the last fetch, so a patient
    // registered earlier and not edited since never reached an HQ PC: 278 of Gujrat's 5,207.)
    try {
      await PatientBranchDownload.bringUpToDate(branchId);
    } catch (e) {
      debugPrint('Sync patients failed for branch $branchId: $e');
    }
  }

  // ── A full CNIC that is not on this PC is looked up online ───────────────────────────────
  String? _cnicLookedUp;
  bool _cnicLookupBusy = false;
  String? _cnicLookupNote;
  static final RegExp _notDigit = RegExp(r'[^0-9]');
  static final RegExp _numberSearch = RegExp(r'^[0-9\-\s]+$');

  void _lookUpCnicOnline(String digits, String branchId) {
    final key = '${branchId.toLowerCase().trim()}|$digits';
    if (_cnicLookedUp == key) return;
    _cnicLookedUp = key;
    final k = branchId.toLowerCase().trim();
    final branches = (k == 'all' || k == 'global')
        ? _branches.map((b) => (b['id'] ?? '').toString()).where((id) => id.isNotEmpty).toList()
        : [branchId];
    Future<void>(() async {
      if (mounted) {
        setState(() {
          _cnicLookupBusy = true;
          _cnicLookupNote = null;
        });
      }
      var found = 0;
      try {
        found = await PatientBranchDownload.lookUpCnic(digits, branches);
      } catch (e, st) {
        logQuiet(e, st, 'users#cnic_lookup');
      }
      if (!mounted) return;
      setState(() {
        _cnicLookupBusy = false;
        _cnicLookupNote = found > 0
            ? null
            : 'No patient is registered under this CNIC here, on this PC or online. A child is '
                'saved under the guardian\'s CNIC. Without internet only this PC is checked.';
      });
    });
  }

  // Cloud records written by older builds hold the age as text ("57") and a phone as a
  // number; a typed cast on them threw and took the whole Patients screen down.
  static int _patientAgeNum(Map<String, dynamic> p) {
    final v = p['age'];
    if (v is num) return v.toInt();
    return int.tryParse((v ?? '').toString().trim()) ?? 0;
  }

  static String _patientText(Object? v) => (v ?? '').toString().toLowerCase();

  /// "still downloading (2,400 so far)" while a branch's whole list is coming; null when done.
  String? _patientDownloadNote(String branchId, bool isAllBranches) {
    final k = branchId.toLowerCase().trim();
    final all = PatientBranchDownload.progress.value;
    final shown = isAllBranches ? all.values.toList() : [if (all[k] != null) all[k]!];
    final open = shown.where((p) => !p.done).toList();
    if (open.isEmpty) return null;
    final soFar = open.fold<int>(0, (n, p) => n + p.stored);
    if (open.any((p) => p.failed)) {
      return 'download paused at $soFar (no internet or daily limit); it goes on by itself next time';
    }
    return 'still downloading from the cloud ($soFar so far)';
  }

  void _onPatientDownloadProgress() {
    if (mounted && widget.isPatientMode) setState(() {});
  }

  bool _isUserOnline(Map<String, dynamic> data) =>
      DeviceInfoService.isUserOnline(data, thresholdMinutes: 5);

  Future<void> _showGuardianStatusDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final itemId = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString();
    final currentStatus = (data['status'] ?? data['studentStatus'] ?? 'active').toString().toLowerCase().trim();

    String selectedStatus = currentStatus;
    final reasonCtrl = TextEditingController();

    final statusOptions = [
      {'key': 'active', 'label': 'Active Student / Guardian', 'icon': Icons.check_circle_rounded},
      {'key': 'hifz_completed', 'label': 'Hifz Completed', 'icon': Icons.workspace_premium_rounded},
      {'key': 'left', 'label': 'Left Madrassa', 'icon': Icons.exit_to_app_rounded},
      {'key': 'dropped', 'label': 'Dropped Out', 'icon': Icons.person_off_rounded},
      {'key': 'archived', 'label': 'Archived', 'icon': Icons.archive_rounded},
    ];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final c = ctx.comfort;
          Color toneOf(Object? key) => switch (key) {
                'active' => c.success,
                'hifz_completed' => c.info,
                'archived' => c.warning,
                _ => c.danger,
              };
          final currentOpt = statusOptions.firstWhere((o) => o['key'] == selectedStatus, orElse: () => statusOptions[0]);
          final currentTone = toneOf(currentOpt['key']);
          return GmwfDialog(
            icon: currentOpt['icon'] as IconData,
            tone: currentTone,
            title: 'Madrassa Guardian Status',
            subtitle: 'Update enrolment status for @${data['username'] ?? 'Guardian'}',
            onClose: () => Navigator.pop(ctx, false),
            body: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Select Student / Guardian Status', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary)),
                          const SizedBox(height: 8),
                          Container(
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: c.border),
                            ),
                            child: Column(
                              children: [
                                for (var i = 0; i < statusOptions.length; i++) ...[
                                  if (i > 0) Divider(height: 1, thickness: 1, color: c.border),
                                  ListTile(
                                    dense: true,
                                    selected: selectedStatus == statusOptions[i]['key'],
                                    selectedTileColor: c.surfaceSunken,
                                    leading: Icon(statusOptions[i]['icon'] as IconData, color: toneOf(statusOptions[i]['key']), size: 20),
                                    title: Text(
                                      statusOptions[i]['label'] as String,
                                      style: TextStyle(
                                        fontWeight: selectedStatus == statusOptions[i]['key'] ? FontWeight.w700 : FontWeight.w500,
                                        color: c.textPrimary,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                    trailing: selectedStatus == statusOptions[i]['key']
                                        ? Icon(Icons.check_circle_rounded, color: c.brand, size: 18)
                                        : null,
                                    onTap: () => setS(() => selectedStatus = statusOptions[i]['key'] as String),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text('Remarks / Reason (Optional)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary)),
                          const SizedBox(height: 6),
                          TextField(
                            controller: reasonCtrl,
                            style: TextStyle(fontSize: 13, color: c.textPrimary),
                            decoration: const InputDecoration(
                              hintText: 'e.g. Completed Hifz exam / Relocated to another city',
                            ),
                          ),
                        ],
                      ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              GmwfPrimaryButton(
                label: 'Update Status',
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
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
            backgroundColor: context.comfort.success,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to update status: $e'), backgroundColor: context.comfort.danger),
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
    } catch (e, st) { logQuiet(e, st, 'users#4'); }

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
      } catch (e, st) { logQuiet(e, st, 'users#5'); }
    }
    if (!mounted) return;
    targetUser ??= <String, dynamic>{};
    final targetRole = (targetUser['role'] ?? targetUser['accountType'] ?? '').toString().toLowerCase().trim();
    if (targetRole == 'chairman' && !_isChairmanActor()) {
      AppToast.showSnackBar(context, 
        SnackBar(
          content: const Text("Access Denied: Only the Chairman is allowed to access the Chairman's account."),
          backgroundColor: context.comfort.danger,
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

  /// Dialog shell of lib/pages/office/offboard_dialog.dart: tinted icon tile +
  /// title + close in the header, scrolling body, actions in a bordered footer.
  /// [onClose] must do what Cancel does.
  Widget _dialogShell(
    BuildContext ctx, {
    required IconData icon,
    required Color tone,
    required String title,
    String? subtitle,
    required Widget body,
    required List<Widget> actions,
    required VoidCallback onClose,
    double maxWidth = 480,
  }) {
    return GmwfDialog(
      icon: icon,
      tone: tone,
      title: title,
      subtitle: subtitle,
      maxWidth: maxWidth,
      onClose: onClose,
      body: body,
      actions: actions,
    );
  }

  /// Quoted note from the user, shown inside access dialogs.
  Widget _dialogNote(BuildContext ctx, String text) {
    final c = ctx.comfort;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8), border: Border.all(color: c.border)),
      child: Text(text, style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic)),
    );
  }

  bool _isChairmanActor() {
    if (widget.currentUserRole != null && widget.currentUserRole!.toLowerCase().trim() == 'chairman') {
      return true;
    }
    try {
      final label = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
      if (label == 'chairman') return true;
    } catch (e, st) { logQuiet(e, st, 'users#6'); }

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
    } catch (e, st) { logQuiet(e, st, 'users#7'); }

    try {
      final currentUid = FirebaseAuth.instance.currentUser?.uid;
      if (currentUid != null && currentUid.isNotEmpty) {
        final local = LocalStorageService.getLocalUserByUid(currentUid);
        if (local != null) {
          final r = (local['role'] ?? local['type'] ?? local['accountType'] ?? '').toString().toLowerCase().trim();
          if (r == 'chairman') return true;
        }
      }
    } catch (e, st) { logQuiet(e, st, 'users#8'); }

    return false;
  }

  String _getActorRole() {
    if (widget.currentUserRole != null && widget.currentUserRole!.isNotEmpty) {
      return widget.currentUserRole!.toLowerCase().trim();
    }
    try {
      final label = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
      if (label.isNotEmpty) return label;
    } catch (e, st) { logQuiet(e, st, 'users#9'); }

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
    } catch (e, st) { logQuiet(e, st, 'users#10'); }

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

  /// The Chairman account is the top of the hierarchy: never deleted or revoked,
  /// by anyone, the Chairman included (user, 2026-12-03).
  static bool _isChairmanAccount(Map<String, dynamic> u) => (u['role'] ?? '').toString().toLowerCase().trim() == 'chairman';

  /// Name cell of the Chairman: gold-ringed photo, bold name, gold "Chairman" crest.
  Widget _chairmanNameCell(Map<String, dynamic> u, RoleThemeData t) {
    final c = context.comfort;
    return Row(children: [
      Container(
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: c.accent, width: 2)),
        child: _erpAvatar(u, 30, t),
      ),
      const SizedBox(width: Gsp.sp2),
      Expanded(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_displayName(u), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body1Bold(c.textPrimary)),
          Row(children: [
            Icon(GIcons.star, size: 12, color: c.accent),
            const SizedBox(width: 3),
            Flexible(child: Text('Chairman · Head of the organisation', maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.accent))),
          ]),
        ]),
      ),
    ]);
  }

  /// The signed-in user's own account (cannot delete yourself).
  bool _isOwnAccount(Map<String, dynamic> u) {
    final me = LocalStorageService.getActiveUsername().toLowerCase().trim();
    if (me.isEmpty) return false;
    return {u['username'], u['email'], u['uid'], u['id'], u['name']}
        .any((v) => (v ?? '').toString().toLowerCase().trim() == me);
  }

  void _chairmanProtected() => AppToast.showSnackBar(context,
      SnackBar(content: const Text('The Chairman account can never be deleted or have its access revoked.'), backgroundColor: context.comfort.warning));

  Future<void> _showQuickDeleteUserDialog(Map<String, dynamic> data, String branchId, RoleThemeData t, {bool bulk = false}) async {
    if (_isChairmanAccount(data)) {
      if (!bulk) _chairmanProtected();
      return;
    }
    if (_isOwnAccount(data)) {
      if (!bulk) {
        AppToast.showSnackBar(context, SnackBar(content: const Text('You cannot delete your own account.'), backgroundColor: context.comfort.warning));
      }
      return;
    }
    // Offboarded HR employees listed here have no login account: delete the
    // employee record itself (same path as Office › Employees, never comes back).
    if (data['isEmployeeRecord'] == true) {
      final empId = (data['localId'] ?? data['id'] ?? '').toString();
      if (empId.isEmpty) return;
      if (!bulk) {
        final ok = await _confirmBulk('Delete ${_displayName(data)}',
            'This offboarded employee record is removed on every PC. This cannot be undone.', danger: true);
        if (!ok) return;
      }
      try {
        await FinanceLocalStorage.deleteEmployeePermanently(
          branchId: (data['branchId'] ?? branchId).toString(),
          employeeId: empId,
          performedBy: LocalStorageService.getActiveUsername(),
        );
        if (mounted) setState(() {});
        if (!bulk && mounted) {
          AppToast.showSnackBar(context, SnackBar(content: const Text('Employee record deleted'), backgroundColor: context.comfort.success));
        }
      } catch (e) {
        if (mounted) AppToast.showSnackBar(context, SnackBar(content: Text('Not deleted: $e'), backgroundColor: context.comfort.danger));
      }
      return;
    }
    if (!_canManageUserAccess(data)) {
      final roleName = (data['role'] as String? ?? 'User').toUpperCase();
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text((data['role']?.toString().toLowerCase().trim() == 'chairman')
              ? 'Access Denied: The Chairman account can NEVER be deleted or removed.'
              : 'Access Denied: You do not have permission to delete $roleName accounts.'),
          backgroundColor: context.comfort.danger,
        ),
      );
      return;
    }

    final userName = data['name'] ?? data['username'] ?? 'User';
    final targetUid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString();
    final usernameLower = (data['usernameLower'] ?? data['username'] ?? '').toString().trim().toLowerCase();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();

    final confirm = bulk ? true : await showDialog<bool>(
      context: context,
      builder: (ctx) => _dialogShell(
        ctx,
        icon: GIcons.delete,
        tone: ctx.comfort.danger,
        title: 'Delete Account',
        onClose: () => Navigator.pop(ctx, false),
        body: Text(
          'Are you sure you want to PERMANENTLY delete the account for "$userName"? This will remove their credentials and access completely.',
          style: GText.body2(ctx.comfort.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text('Delete Permanently'),
            style: FilledButton.styleFrom(
              backgroundColor: ctx.comfort.danger,
              foregroundColor: ctx.comfort.onBrand,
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
      } catch (e, st) { logQuiet(e, st, 'users#11'); }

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

      // Deleting a login leaves employee records alone (user, 2026-12-03): the
      // employee is offboarded / deleted in Office › Employees if wanted.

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
        } catch (e, st) { logQuiet(e, st, 'users#12'); }
      }

      if (email.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('email', isEqualTo: email).get();
          for (final doc in snap.docs) {
            addBatchSet(doc.reference);
          }
        } catch (e, st) { logQuiet(e, st, 'users#13'); }
      }

      if (targetUid.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('uid', isEqualTo: targetUid).get();
          for (final doc in snap.docs) {
            addBatchSet(doc.reference);
          }
        } catch (e, st) { logQuiet(e, st, 'users#14'); }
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
      } catch (e, st) { logQuiet(e, st, 'users#15'); }

      try {
        await batch.commit();
      } catch (e) {
        debugPrint('[Users] Online purge batch failed: $e');
      }

      try {
        SyncService().triggerUpload(urgent: true);
      } catch (e, st) { logQuiet(e, st, 'users#16'); }

      final deleteMessage = authDeleted
          ? 'Account "$userName" has been permanently deleted.'
          : 'Account "$userName" was removed from the app and server records. Firebase Auth cleanup was skipped because the stored password was missing or invalid.';

      if (mounted && !bulk) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(deleteMessage),
            backgroundColor: context.comfort.danger,
          ),
        );
        setState(() {});
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text('Error deleting account: $e'),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    }
  }

  Future<void> _showQuickRevokeDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    if (!_canManageUserAccess(data)) {
      final roleName = (data['role'] as String? ?? 'User').toUpperCase();
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('Access Denied: You do not have permission to alter access for $roleName accounts.'),
          backgroundColor: context.comfort.danger,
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
        builder: (ctx) => _dialogShell(
          ctx,
          icon: GIcons.notifications,
          tone: ctx.comfort.warning,
          title: 'Access Restore Request',
          onClose: () => Navigator.pop(ctx, 'cancel'),
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Review access restore request for @${data['name'] ?? data['username'] ?? 'User'}.', style: GText.body2(ctx.comfort.textSecondary)),
              if (data['restoreRequestReason'] != null && data['restoreRequestReason'].toString().isNotEmpty) ...[
                const SizedBox(height: 10),
                _dialogNote(ctx, 'User Note: "${data['restoreRequestReason']}"'),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('Cancel'),
            ),
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, 'reject'),
              icon: const Icon(Icons.cancel_outlined, size: 16),
              label: const Text('Reject'),
              style: OutlinedButton.styleFrom(foregroundColor: ctx.comfort.danger),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, 'allow'),
              icon: const Icon(Icons.check_circle_rounded, size: 16),
              label: const Text('Allow & Restore'),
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
  Future<void> _showRevokeAccessDialog(Map<String, dynamic> data, String branchId, RoleThemeData t, {String? bulkReason}) async {
    if (_isChairmanAccount(data)) {
      if (bulkReason == null) _chairmanProtected();
      return;
    }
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

    final confirm = bulkReason != null ? true : await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => _dialogShell(
          ctx,
          icon: GIcons.lock,
          tone: ctx.comfort.danger,
          title: 'Revoke App Access',
          onClose: () => Navigator.pop(ctx, false),
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Are you sure you want to revoke app access for @$name?', style: GText.body2(ctx.comfort.textSecondary)),
              const SizedBox(height: 14),
              Text('Reason for Revoking Access', style: GText.label(ctx.comfort.textSecondary)),
              const SizedBox(height: 6),
              GmwfSelect<String>(
                label: 'Reason',
                showLabel: false,
                value: selectedPredefinedReason,
                expand: true,
                height: 44,
                items: [for (final r in predefinedReasons) GmwfSelectItem(r, r)],
                onChanged: (val) => setS(() => selectedPredefinedReason = val),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: reasonCtrl,
                style: TextStyle(color: ctx.comfort.textPrimary, fontSize: 13),
                decoration: const InputDecoration(
                  hintText: 'Additional remarks (optional)...',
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
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.lock_person_rounded, size: 16),
              label: const Text('Revoke Access'),
              style: FilledButton.styleFrom(
                backgroundColor: ctx.comfort.danger,
                foregroundColor: ctx.comfort.onBrand,
              ),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    final detailedReason = reasonCtrl.text.trim();
    final finalReason = bulkReason ?? (detailedReason.isNotEmpty ? '$selectedPredefinedReason: $detailedReason' : selectedPredefinedReason);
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

    if (mounted && bulkReason == null) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('🔒 App access revoked for @$name'),
          backgroundColor: context.comfort.danger,
        ),
      );
    }
  }

  /// HQ Manager / Admin Allows and Restores User App Access
  Future<void> _allowUserAccess(Map<String, dynamic> data, String branchId, RoleThemeData t, {bool bulk = false}) async {
    final uid = (data['uid'] ?? data['id'] ?? data['docId'] ?? '').toString().trim();
    final name = (data['name'] ?? data['username'] ?? 'User').toString().trim();
    final username = (data['username'] ?? data['usernameLower'] ?? name).toString().trim();
    final branch = (data['branchId'] ?? branchId).toString().trim();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();

    final confirm = bulk ? true : await showDialog<bool>(
      context: context,
      builder: (ctx) => _dialogShell(
        ctx,
        icon: GIcons.checkCircle,
        tone: ctx.comfort.success,
        title: 'Allow App Access',
        onClose: () => Navigator.pop(ctx, false),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Allow and restore app access for @$name?', style: GText.body2(ctx.comfort.textSecondary)),
            if (data['restoreRequestReason'] != null && data['restoreRequestReason'].toString().isNotEmpty) ...[
              const SizedBox(height: 10),
              _dialogNote(ctx, 'User Note: "${data['restoreRequestReason']}"'),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_circle_rounded, size: 16),
            label: const Text('Allow & Restore'),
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

    if (mounted && !bulk) {
      setState(() {});
      AppToast.showSnackBar(context, 
        SnackBar(
          content: Text('✅ Access allowed and restored for @$name'),
          backgroundColor: context.comfort.success,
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
    final rc = context.comfort;
    final confirm = await GmwfDialog.show<bool>(
      context,
      icon: GIcons.cancel,
      tone: rc.danger,
      title: 'Reject Restore Request',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Reject access restoration request for @$name?', style: GText.body2(rc.textSecondary)),
          const SizedBox(height: 14),
          Text('Reason / Notes:', style: GText.label(rc.textSecondary)),
          const SizedBox(height: 6),
          TextField(
            controller: reasonCtrl,
            decoration: const InputDecoration(
              hintText: 'Enter reason for rejection...',
            ),
            style: TextStyle(color: rc.textPrimary, fontSize: 13),
            maxLines: 2,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.cancel_rounded, size: 16),
          label: const Text('Reject Request'),
          style: FilledButton.styleFrom(
            backgroundColor: rc.danger,
            foregroundColor: rc.onBrand,
          ),
        ),
      ],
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
          backgroundColor: context.comfort.danger,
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
        // Only an employee the user LINKED by hand follows the decision (no CNIC / e-mail / name guessing, user 2026-12-03).
        final empId = (data['linkedEmployeeId'] ?? '').toString().toLowerCase().trim();
        final cnic = (data['cnic'] ?? data['identification'] ?? '').toString().replaceAll(RegExp(r'\D'), '');

        bool matchesEmp(dynamic k, Map val) {
          final kStr = k.toString().toLowerCase().trim();
          final eId = (val['localId'] ?? val['id'] ?? val['employeeId'] ?? '').toString().toLowerCase().trim();
          final eCnic = (val['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final eEmail = (val['email'] ?? '').toString().toLowerCase().trim();
          final eName = (val['name'] ?? val['employeeName'] ?? '').toString().toLowerCase().trim();

          if (empId.isNotEmpty && (eId == empId || kStr == empId || kStr == 'emp_$empId')) return true;
          // Name only when nothing else identifies the employee (same-name staff were changed too).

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
    } catch (e, st) { logQuiet(e, st, 'users#17'); }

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
    } catch (e, st) { logQuiet(e, st, 'users#18'); }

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
    } catch (e, st) { logQuiet(e, st, 'users#19'); }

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
    } catch (e, st) { logQuiet(e, st, 'users#20'); }
  }

  /// Dialog to reactivate an offboarded employee profile (HR/Payroll)
  Future<void> _showReactivateEmployeeDialog(Map<String, dynamic> data, String branchId, RoleThemeData t) async {
    final empId = (data['localId'] ?? data['id'] ?? '').toString();
    final name = (data['name'] ?? 'Employee').toString();

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => _dialogShell(
        ctx,
        icon: GIcons.memberAdd,
        tone: ctx.comfort.info,
        title: 'Reactivate Employee',
        onClose: () => Navigator.pop(ctx, false),
        body: Text('Reactivate employee record for $name? This will rehire them in Employee Management.', style: GText.body2(ctx.comfort.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_circle_rounded, size: 16),
            label: const Text('Reactivate Employee'),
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
            backgroundColor: context.comfort.info,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to reactivate employee: $e'), backgroundColor: context.comfort.danger),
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

  /// Accounts listed in guardian mode (the old list's isGuardianOrParentRole).
  bool _isGuardianListRole(Map<String, dynamic> item) {
    final r = (item['role'] as String? ?? '').toLowerCase().trim();
    return r == 'madrassa parent' ||
        r == 'madrassa guardian' ||
        r == 'school parent' ||
        r == 'school guardian' ||
        r.contains('guardian') ||
        r.contains('student');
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
    // Guardian mode: only guardian / parent / student accounts, and no HR
    // employee records (same rule as the old guardian list).
    if (widget.isGuardianMode) return list.where(_isGuardianListRole).toList();
    final revoked = list.where(_isOffboardedOrArchived).toList();
    // Users list shows login accounts only; employees live in Office › Employees (user, 2026-12-03).
    if (false) list.addAll(_offboardedEmployeeRecords(branchId, revoked));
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

  // ── Multi-select (2026-12-03): tick rows, then act on all of them at once.
  //    Each account still goes through its own permission check and the same
  //    save path as the single-account buttons.
  final Set<String> _checkedUsers = <String>{};

  bool _bulkBusy = false;

  /// Text shown for an account with no name (e.g. a stub record).
  String _displayName(Map<String, dynamic> u) {
    final n = resolveUserDisplayName(u, fallback: '').trim();
    if (n.isNotEmpty && n.toLowerCase() != 'unknown') return n;
    final email = (u['email'] ?? '').toString().trim();
    if (email.isNotEmpty) return email;
    final id = _userKey(u);
    return id.isEmpty ? 'No name' : 'No name (${id.length > 8 ? id.substring(0, 8) : id}…)';
  }

  Widget _bulkBar(List<Map<String, dynamic>> rows, String branchId, RoleThemeData t) {
    final c = context.comfort;
    final picked = rows.where((u) => _checkedUsers.contains(_userKey(u))).toList();
    final allTicked = rows.isNotEmpty && picked.length == rows.length;
    return Container(
      margin: const EdgeInsets.only(top: Gsp.sp2),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp1),
      decoration: BoxDecoration(
        color: picked.isEmpty ? c.surfaceSunken : c.brand.withValues(alpha: 0.08),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: picked.isEmpty ? c.border : c.brand.withValues(alpha: 0.35)),
      ),
      child: Wrap(
        spacing: Gsp.sp2,
        runSpacing: Gsp.sp1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Checkbox(
              value: allTicked ? true : (picked.isEmpty ? false : null),
              tristate: true,
              onChanged: rows.isEmpty
                  ? null
                  : (_) => setState(() {
                        if (allTicked) {
                          for (final u in rows) {
                            _checkedUsers.remove(_userKey(u));
                          }
                        } else {
                          for (final u in rows) {
                            _checkedUsers.add(_userKey(u));
                          }
                        }
                      }),
            ),
            Text(picked.isEmpty ? 'Select all ${rows.length}' : '${picked.length} selected', style: GText.label(c.textPrimary)),
          ]),
          if (picked.isNotEmpty) ...[
            OutlinedButton.icon(
              onPressed: _bulkBusy ? null : () => _bulkRevoke(picked, branchId, t),
              icon: const Icon(GIcons.lock, size: 16),
              label: const Text('Revoke access'),
            ),
            OutlinedButton.icon(
              onPressed: _bulkBusy ? null : () => _bulkRestore(picked, branchId, t),
              icon: const Icon(GIcons.checkCircle, size: 16),
              label: const Text('Restore access'),
            ),
            OutlinedButton.icon(
              onPressed: _bulkBusy ? null : () => _changeBranch(picked, branchId),
              icon: const Icon(GIcons.branch, size: 16),
              label: const Text('Change branch'),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(foregroundColor: c.danger),
              onPressed: _bulkBusy ? null : () => _bulkDelete(picked, branchId, t),
              icon: const Icon(GIcons.delete, size: 16),
              label: const Text('Delete'),
            ),
            TextButton(onPressed: () => setState(_checkedUsers.clear), child: const Text('Clear')),
            if (_bulkBusy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          ],
        ],
      ),
    );
  }

  /// Accounts of [picked] this user may change (others are skipped and counted).
  (List<Map<String, dynamic>>, int) _manageable(List<Map<String, dynamic>> picked, {bool employeesOk = false}) {
    final ok = picked.where((u) => !_isChairmanAccount(u) && !_isOwnAccount(u) && (u['isEmployeeRecord'] == true ? employeesOk : _canManageUserAccess(u))).toList();
    return (ok, picked.length - ok.length);
  }

  Future<bool> _confirmBulk(String title, String body, {bool danger = false, Widget? extra}) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => _dialogShell(
        ctx,
        icon: danger ? GIcons.delete : GIcons.users,
        tone: danger ? ctx.comfort.danger : ctx.comfort.brand,
        title: title,
        onClose: () => Navigator.pop(ctx, false),
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(body, style: GText.body2(ctx.comfort.textSecondary)),
          if (extra != null) ...[const SizedBox(height: Gsp.sp3), extra],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: danger ? FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand) : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(title),
          ),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _runBulk(String doneLabel, List<Map<String, dynamic>> list, int skipped, Future<void> Function(Map<String, dynamic>) one) async {
    setState(() => _bulkBusy = true);
    var done = 0, failed = 0;
    for (final u in list) {
      try {
        await one(u);
        done++;
      } catch (e) {
        failed++;
        debugPrint('[Users] bulk $doneLabel failed for ${_userKey(u)}: $e');
      }
    }
    if (!mounted) return;
    setState(() {
      _bulkBusy = false;
      _checkedUsers.clear();
    });
    final parts = ['$doneLabel: $done', if (skipped > 0) 'skipped (no permission / employee record): $skipped', if (failed > 0) 'failed: $failed'];
    AppToast.showSnackBar(context, SnackBar(content: Text(parts.join(' · ')), backgroundColor: failed > 0 ? context.comfort.warning : context.comfort.success));
  }

  Future<void> _bulkRevoke(List<Map<String, dynamic>> picked, String branchId, RoleThemeData t) async {
    final (list, skipped) = _manageable(picked.where((u) => !_isOffboardedOrArchived(u)).toList());
    if (list.isEmpty) return _nothingToDo();
    final reasonCtrl = TextEditingController(text: 'Administrative Revocation');
    final ok = await _confirmBulk('Revoke access', 'Revoke app access for ${list.length} account(s)? They can be restored later.',
        extra: TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'Reason', isDense: true)));
    if (!ok) return;
    final reason = reasonCtrl.text.trim().isEmpty ? 'Administrative Revocation' : reasonCtrl.text.trim();
    await _runBulk('Revoked', list, skipped, (u) => _showRevokeAccessDialog(u, branchId, t, bulkReason: reason));
  }

  Future<void> _bulkRestore(List<Map<String, dynamic>> picked, String branchId, RoleThemeData t) async {
    final (list, skipped) = _manageable(picked.where(_isOffboardedOrArchived).toList());
    if (list.isEmpty) return _nothingToDo();
    if (!await _confirmBulk('Restore access', 'Restore app access for ${list.length} account(s)?')) return;
    await _runBulk('Restored', list, skipped, (u) => _allowUserAccess(u, branchId, t, bulk: true));
  }

  Future<void> _bulkDelete(List<Map<String, dynamic>> picked, String branchId, RoleThemeData t) async {
    final (list, skipped) = _manageable(picked, employeesOk: true);
    if (list.isEmpty) return _nothingToDo();
    final names = list.take(6).map(_displayName).join(', ');
    if (!await _confirmBulk('Delete', 'Delete ${list.length} account(s)? $names${list.length > 6 ? '…' : ''}\n\n'
        'The accounts are marked deleted (offboarded employee records are removed). An account can be brought back with "Restore a deleted user" in the maintenance menu.',
        danger: true)) {
      return;
    }
    await _runBulk('Deleted', list, skipped, (u) => _showQuickDeleteUserDialog(u, (u['branchId'] ?? branchId).toString(), t, bulk: true));
  }

  void _nothingToDo() => AppToast.showSnackBar(context, const SnackBar(content: Text('None of the selected accounts can take this action.')));

  /// Moves accounts to another branch. Saved through saveUserOffline, which
  /// dates the edit and removes the copy kept under the old branch (staleBranchIds).
  Future<void> _changeBranch(List<Map<String, dynamic>> picked, String branchId) async {
    final (list, skipped) = _manageable(picked);
    if (list.isEmpty) return _nothingToDo();
    final targets = _branches.where((b) => !OfficeErp.isAllBranches((b['id'] ?? '').toString())).toList();
    String? target;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => _dialogShell(
          ctx,
          icon: GIcons.branch,
          tone: ctx.comfort.brand,
          title: 'Change branch',
          onClose: () => Navigator.pop(ctx, false),
          body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(list.length == 1 ? 'Move ${_displayName(list.first)} (now: ${_branchLabel(list.first, branchId)}) to:' : 'Move ${list.length} accounts to:',
                style: GText.body2(ctx.comfort.textSecondary)),
            const SizedBox(height: Gsp.sp3),
            Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
              for (final b in targets)
                ChoiceChip(
                  label: Text((b['name'] ?? b['id']).toString()),
                  selected: target == b['id'],
                  onSelected: (_) => setS(() => target = b['id'] as String),
                ),
            ]),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: target == null ? null : () => Navigator.pop(ctx, true), child: const Text('Move')),
          ],
        ),
      ),
    );
    if (ok != true || target == null) return;
    final to = target!;
    final toName = (targets.firstWhere((b) => b['id'] == to)['name'] ?? to).toString();
    await _runBulk('Moved to $toName', list, skipped, (u) async {
      final uid = (u['uid'] ?? u['id'] ?? u['docId'] ?? '').toString();
      if (uid.isEmpty) throw StateError('account has no id');
      final data = Map<String, dynamic>.from(u)
        ..['branchId'] = to
        ..['branch'] = to
        ..['branchName'] = toName
        ..['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      final saved = await LocalStorageService.saveUserOffline(uid: uid, branchId: to, userData: data);
      if (!saved) throw StateError('not saved');
    });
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
        // Show / hide filters (remembered on this PC): the user unticks the roles and
        // departments they do not want to see.
        final hiddenRoles = _hiddenStaffRoles ??= OfficeErpPickFilter.loadHidden('users_roles');
        final hiddenDepts = _hiddenStaffDepts ??= OfficeErpPickFilter.loadHidden('users_departments');
        final roleCounts = <String, int>{};
        final deptCounts = <String, int>{};
        for (final u in base) {
          final r = (u['role'] ?? '').toString().trim().toLowerCase();
          if (r.isNotEmpty) roleCounts[r] = (roleCounts[r] ?? 0) + 1;
          final d = _departmentOf(u);
          deptCounts[d] = (deptCounts[d] ?? 0) + 1;
        }
        final deptOptions = <String, String>{
          for (final g in _staffGroupDefs)
            if (deptCounts.containsKey(g.$1)) g.$1: g.$2,
          for (final d in deptCounts.keys)
            if (!_staffGroupDefs.any((g) => g.$1 == d)) d: _departmentLabels[d] ?? _titleCase(d),
        };

        final filtered = base.where((u) {
          if (hiddenRoles.isNotEmpty && hiddenRoles.contains((u['role'] ?? '').toString().trim().toLowerCase())) return false;
          if (hiddenDepts.isNotEmpty && hiddenDepts.contains(_departmentOf(u))) return false;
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

        final guardians = widget.isGuardianMode;
        final groups = _groupStaff(filtered);
        final tabDefs = _staffGroupDefs.where((g) {
          final always = guardians ? const {'all', 'online', 'revoked'} : const {'all', 'online', 'office', 'kitchen', 'dispensary', 'revoked'};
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
          OfficeErpStat(label: guardians ? 'Guardians' : 'Users', value: '${groups['all']!.length}', icon: GIcons.users, onTap: () => setState(() => _selectedCategoryFilter = 'all')),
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
          searchHint: guardians ? 'Search guardian name, username, email, phone, CNIC' : 'Search name, username, email, phone, CNIC',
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
            OfficeErpPickFilter(
              label: 'Roles',
              storageKey: 'users_roles',
              options: {for (final r in roles) r: _titleCase(r)},
              counts: roleCounts,
              hidden: hiddenRoles,
              onChanged: (h) => setState(() => _hiddenStaffRoles = h),
            ),
            if (deptOptions.length > 1)
              OfficeErpPickFilter(
                label: 'Departments',
                storageKey: 'users_departments',
                options: deptOptions,
                counts: deptCounts,
                hidden: hiddenDepts,
                onChanged: (h) => setState(() => _hiddenStaffDepts = h),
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
          empty: GmwfEmptyState(
            illustration: _searchQuery.isNotEmpty || hiddenRoles.isNotEmpty || hiddenDepts.isNotEmpty
                ? GEmptyIllustrationKind.search
                : GEmptyIllustrationKind.people,
            title: guardians ? 'No guardians here' : 'No users here',
            message: _searchQuery.isNotEmpty || hiddenRoles.isNotEmpty || hiddenDepts.isNotEmpty
                ? 'Try a different search, or show more roles and departments.'
                : null,
            compact: true,
          ),
          columns: [
            OfficeErpColumn(
              label: '',
              width: 40,
              cell: (u) => _isChairmanAccount(u)
                  ? Tooltip(message: 'Protected: the Chairman account', child: Icon(GIcons.lock, size: 16, color: c.accent))
                  : Checkbox(
                value: _checkedUsers.contains(_userKey(u)),
                onChanged: (v) => setState(() => v == true ? _checkedUsers.add(_userKey(u)) : _checkedUsers.remove(_userKey(u))),
              ),
            ),
            OfficeErpColumn(
              label: 'Name',
              flex: 4,
              sortValue: (u) => resolveUserDisplayName(u, fallback: '').toLowerCase(),
              cell: (u) {
                final username = (u['username'] ?? '').toString().trim();
                if (_isChairmanAccount(u)) return _chairmanNameCell(u, t);
                return OfficeErpCell.primary(context, _displayName(u),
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
          toolbar: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [toolbar, _bulkBar(rows, branchId, t)]),
          child: table,
        );

        return OfficeErpPage(
          title: guardians ? 'Guardians' : 'User Management',
          subtitle: guardians ? 'Guardian, parent and student accounts' : 'Accounts, access and devices',
          icon: guardians ? GIcons.guardian : GIcons.users,
          breadcrumbs: const ['Administration'],
          onBack: standalone ? () => Navigator.maybePop(context) : null,
          actions: [
            IconButton(tooltip: 'Refresh', onPressed: () => _refreshData(branchId), icon: const Icon(GIcons.refresh)),
            // The guardian list only ever had search + refresh; the account
            // tools below stay on the staff view.
            if (!guardians) ..._staffPageTools(context, t),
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

  /// Staff-only page actions: access matrix (Chairman), maintenance menu, register.
  List<Widget> _staffPageTools(BuildContext context, RoleThemeData t) {
    return [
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
                if (v == 'undelete') _openRestoreDeletedUsers();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'undelete', child: ListTile(dense: true, leading: Icon(Icons.restore_rounded), title: Text('Restore a deleted user'))),
                PopupMenuItem(value: 'cloud', child: ListTile(dense: true, leading: Icon(GIcons.upload), title: Text('Restore users to cloud'))),
                PopupMenuItem(value: 'repair', child: ListTile(dense: true, leading: Icon(GIcons.maintenance), title: Text('Repair local accounts'))),
              ],
            ),
            FilledButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const Register())),
              icon: const Icon(GIcons.memberAdd, size: 16),
              label: const Text('Register user'),
            ),
    ];
  }

  // ── Patients on the Office ERP frame (2026-12-02) ─────────────────────────
  //
  // Same frame as the staff view: toolbar (search, branch, category, gender,
  // age, family view) · dense table · the selected patient in a right-hand
  // panel. Search, filters and actions are the old patient list's.

  String _patientKey(Map<String, dynamic> p) =>
      (p['uid'] ?? p['id'] ?? p['docId'] ?? p['patientId'] ?? '').toString();

  String _patientName(Map<String, dynamic> p) {
    final resolved = LocalStorageService.resolveCanonicalPatientName(p);
    return resolved.isNotEmpty ? resolved : (p['name'] ?? p['patientName'] ?? 'Unknown').toString();
  }

  /// The patient's category: 'zakat', 'non-zakat', 'gmwf', or '' (none). Only these three
  /// exist (user, 2026-12-05); token states that leaked into the field ("completed",
  /// "pending", "waiting", "skipped") are not categories. Karachi has no Zakat / Non-Zakat:
  /// its Rs 20 patients are "Standard", so a Karachi patient with no real category counts
  /// as Standard ('zakat' key, shown through BranchLabels).
  String _patientStatusKey(Map<String, dynamic> p) {
    final raw = (p['status'] ?? '').toString().toLowerCase().trim();
    final key = switch (raw) {
      'zakat' || '20' || 'standard' || '20 pkr' => 'zakat',
      'non-zakat' || 'non zakat' || 'non_zakat' || 'nonzakat' || '100' || '100 pkr' => 'non-zakat',
      'gmwf' => 'gmwf',
      _ => '',
    };
    if (key.isEmpty && BranchLabels.isKarachiBranch(_patientBranchOf(p))) return 'zakat';
    return key;
  }

  String _patientBranchOf(Map<String, dynamic> p) => (p['branchId'] ?? '').toString();

  /// Category as shown: Zakat / Non-Zakat / GMWF; Karachi: Standard / 100 PKR / GMWF.
  String _patientCategoryLabel(Map<String, dynamic> p) => switch (_patientStatusKey(p)) {
        'zakat' => BranchLabels.zakat(_patientBranchOf(p).isEmpty ? null : _patientBranchOf(p)),
        'non-zakat' => BranchLabels.nonZakat(_patientBranchOf(p).isEmpty ? null : _patientBranchOf(p)),
        'gmwf' => 'GMWF',
        _ => '',
      };

  /// One row per patient (user, 2026-12-05): the same patient is stored under its plain
  /// CNIC, its dashed CNIC and (Karachi camps) a token number. Copies share the patientId;
  /// the copy stored under the patientId itself is shown, blanks filled from the others.
  List<Map<String, dynamic>> _onePerPatient(List<Map<String, dynamic>> all) {
    bool filled(Object? v) {
      final s = (v ?? '').toString().trim().toLowerCase();
      return s.isNotEmpty && s != 'null' && s != 'n/a' && s != 'unknown';
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    final order = <String>[];
    for (final p in all) {
      final pid = (p['patientId'] ?? '').toString().trim();
      final g = pid.isEmpty ? '\u0000${_patientKey(p)}' : pid.toLowerCase();
      if (!groups.containsKey(g)) order.add(g);
      groups.putIfAbsent(g, () => []).add(p);
    }
    return [
      for (final g in order)
        if (groups[g]!.length == 1)
          groups[g]!.first
        else
          () {
            final list = groups[g]!;
            final pid = (list.first['patientId'] ?? '').toString();
            final main = list.firstWhere((p) => _patientKey(p) == pid, orElse: () => list.first);
            final out = Map<String, dynamic>.from(main);
            for (final other in list) {
              if (identical(other, main)) continue;
              other.forEach((k, v) {
                if (!filled(out[k]) && filled(v)) out[k] = v;
              });
            }
            return out;
          }(),
    ];
  }

  String _patientBlood(Map<String, dynamic> p) {
    final bg = (p['bloodGroup'] ?? '').toString().trim().toUpperCase();
    return (bg.isEmpty || bg == 'N/A' || bg == 'NULL') ? '' : bg;
  }

  Color _patientStatusTone(String key) {
    final c = context.comfort;
    if (key == 'zakat') return c.info;
    if (key == 'non-zakat' || key == 'non zakat' || key == 'non_zakat') return c.brandStrong;
    if (key == 'gmwf') return c.success;
    return c.textSecondary;
  }

  Widget _patientAvatar(Map<String, dynamic> p, double size, RoleThemeData t) {
    final c = context.comfort;
    final name = _patientName(p);
    final pic = (p['profilePictureUrl'] as String?)?.trim() ?? '';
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
    return GestureDetector(
      onTap: () => _showEnlargedPhotoDialog(context, name, pic.isEmpty ? null : pic, (p['role'] ?? 'USER').toString(), t),
      child: CircleAvatar(
        radius: size / 2,
        backgroundColor: c.brandSoft,
        backgroundImage: image,
        child: image != null
            ? null
            : Text(initials, style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w700, fontSize: size * 0.36)),
      ),
    );
  }

  Widget? _patientStaffBadge(Map<String, dynamic> p) {
    final staffInfo = StaffPatientLinkService.getStaffInfoForPatient(
      cnic: p['cnic']?.toString() ?? p['guardianCnic']?.toString(),
      name: _patientName(p),
    );
    if (staffInfo == null) return null;
    return StaffPatientLinkService.buildStaffBadge(staffInfo, isDark: Theme.of(context).brightness == Brightness.dark);
  }

  /// "Staff: Role · Dept" for a patient who is also staff, else null.
  String? _patientStaffLabel(Map<String, dynamic> p) {
    final info = StaffPatientLinkService.getStaffInfoForPatient(
      cnic: p['cnic']?.toString() ?? p['guardianCnic']?.toString(),
      name: _patientName(p),
    );
    if (info == null) return null;
    final role = info['role']?.toString() ?? 'Staff';
    final dept = info['department']?.toString() ?? '';
    return dept.isNotEmpty && dept != 'General' && dept != 'Office' ? 'Staff: $role · $dept' : 'Staff: $role';
  }

  Widget _buildPatientErp(BuildContext context, RoleThemeData t) {
    final c = context.comfort;
    final branchIdx = _tabController!.index.clamp(0, _branches.length - 1);
    final branchId = _branches[branchIdx]['id'] as String;
    final isAllBranches = const {'all', 'global'}.contains(branchId.toLowerCase().trim());
    final standalone = !GlobalModuleWrapper.isWrapped(context) && !HomeModuleHost.isModuleRoot(context) && Navigator.canPop(context);
    // With "All Branches", a patient's own branch is used for labels and opening the file.
    String branchOf(Map<String, dynamic> p) {
      final own = (p['branchId'] ?? '').toString().trim();
      return isAllBranches && own.isNotEmpty ? own : branchId;
    }
    String branchName(Map<String, dynamic> p) {
      final key = LocalStorageService.patientBranchKey(p['branchId']?.toString());
      for (final b in _branches) {
        if (LocalStorageService.patientBranchKey(b['id']?.toString()) == key) return (b['name'] ?? b['id']).toString();
      }
      return (p['branchId'] ?? '').toString();
    }

    // Sync in background only once per branch per screen lifecycle (as before).
    if (!_syncedBranches.contains(branchId)) {
      _syncedBranches.add(branchId);
      // Only for the "Loading patients…" line while this PC has none yet.
      _patientsDownloading.add(branchId);
      _syncPatientsForBranch(branchId).whenComplete(() {
        if (mounted) setState(() => _patientsDownloading.remove(branchId));
      });
    }

    // Visits come from a background index of this PC's tokens; the screen redraws when it is ready.
    PatientVisitIndex.ensureFresh();
    return ValueListenableBuilder<int>(
      valueListenable: PatientVisitIndex.revision,
      builder: (context, _, _) => ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.patientsBox)), // batched: a sync writes hundreds of patients
      builder: (context, box, _) {
        final allLocal = _onePerPatient(LocalStorageService.getAllLocalPatients(branchId: branchId));
        final insights = _patientInsights = PatientInsights.build(allLocal);
        int visitsOf(Map<String, dynamic> p) => PatientVisitIndex.of(_patientIdOf(p)).count;

        final hiddenStatuses = _hiddenPatientStatuses ??= OfficeErpPickFilter.loadHidden('patients_status');
        final statusCounts = <String, int>{};
        for (final p in allLocal) {
          final k = _patientStatusKey(p);
          statusCounts[k] = (statusCounts[k] ?? 0) + 1;
        }
        final statusOptions = <String, String>{
          for (final k in (statusCounts.keys.toList()..sort()))
            k: switch (k) {
              '' => 'No category',
              'zakat' => BranchLabels.isKarachiBranch(branchId)
                  ? BranchLabels.karachiZakatLabel
                  : (isAllBranches ? 'Zakat / Standard' : 'Zakat'),
              'non-zakat' => BranchLabels.isKarachiBranch(branchId)
                  ? BranchLabels.karachiNonZakatLabel
                  : (isAllBranches ? 'Non-Zakat / 100 PKR' : 'Non-Zakat'),
              'gmwf' => 'GMWF',
              _ => k,
            },
        };

        final filtered = allLocal.where((p) {
          if (hiddenStatuses.isNotEmpty && hiddenStatuses.contains(_patientStatusKey(p))) return false;
          if (_healthFilter != null &&
              PatientAllergies.of(p, kind: _healthFilter == 'illness' ? HealthKind.illness : HealthKind.allergy)
                  .isEmpty) {
            return false;
          }
          final pf = _problemFilter ?? '';
          if (pf == 'any' && insights.problemsOf(p).isEmpty) return false;
          if (pf.isNotEmpty && pf != 'any' && !insights.has(p, pf)) return false;
          if (_genderFilter != null && p['gender']?.toString().toLowerCase() != _genderFilter!.toLowerCase()) {
            return false;
          }
          if (_ageFilter != null) {
            final age = _patientAgeNum(p);
            if (_ageFilter == 'child' && age > 18) return false;
            if (_ageFilter == 'adult' && (age < 19 || age > 60)) return false;
            if (_ageFilter == 'senior' && age < 61) return false;
          }
          if (_searchQuery.isNotEmpty) {
            final resolvedName = LocalStorageService.resolveCanonicalPatientName(p).toLowerCase();
            final name = _patientText(p['name']);
            final phone = _patientText(p['phone']);
            final cnic = _patientText(p['cnic']);
            final gcnic = _patientText(p['guardianCnic']);
            final uid = _patientText(p['patientId']);
            if (resolvedName.contains(_searchQuery) || name.contains(_searchQuery) || phone.contains(_searchQuery) ||
                cnic.contains(_searchQuery) || gcnic.contains(_searchQuery) || uid.contains(_searchQuery)) {
              return true;
            }
            // A number typed with or without dashes finds the same CNIC / phone.
            if (_numberSearch.hasMatch(_searchQuery)) {
              final q = _searchQuery.replaceAll(_notDigit, '');
              if (q.length >= 5) {
                return cnic.replaceAll(_notDigit, '').contains(q) ||
                    gcnic.replaceAll(_notDigit, '').contains(q) ||
                    phone.replaceAll(_notDigit, '').contains(q) ||
                    uid.replaceAll(_notDigit, '').contains(q);
              }
            }
            return false;
          }
          return true;
        }).toList()
          ..sort((a, b) => LocalStorageService.resolveCanonicalPatientName(a)
              .toLowerCase()
              .compareTo(LocalStorageService.resolveCanonicalPatientName(b).toLowerCase()));

        final selected = _selectedPatientKey == null ? null : filtered.where((p) => _patientKey(p) == _selectedPatientKey).firstOrNull;
        final wide = OfficeErp.wide(context);

        int countWhere(bool Function(Map<String, dynamic>) test) => filtered.where(test).length;
        final stats = OfficeErpStatStrip([
          OfficeErpStat(label: 'Patients', value: '${filtered.length}', caption: filtered.length == allLocal.length ? null : 'of ${allLocal.length}', icon: GIcons.patient),
          OfficeErpStat(label: 'Male', value: '${countWhere((p) => p['gender']?.toString().toLowerCase() == 'male')}', icon: GIcons.users, color: c.info),
          OfficeErpStat(label: 'Female', value: '${countWhere((p) => p['gender']?.toString().toLowerCase() == 'female')}', icon: GIcons.users, color: c.info),
          OfficeErpStat(label: 'Children (0–18)', value: '${countWhere((p) => _patientAgeNum(p) <= 18)}', icon: GIcons.guardian, color: c.warning),
          OfficeErpStat(label: 'Seniors (61+)', value: '${countWhere((p) => _patientAgeNum(p) >= 61)}', icon: GIcons.profile, color: c.textSecondary),
          OfficeErpStat(
            label: 'Visited in 30 days',
            value: PatientVisitIndex.ready
                ? '${countWhere((p) {
                    final last = PatientVisitIndex.of(_patientIdOf(p)).last;
                    return last != null && DateTime.now().difference(last).inDays <= 30;
                  })}'
                : '…',
            icon: GIcons.history,
            color: c.success,
          ),
          OfficeErpStat(
            label: 'Need a check',
            value: '${countWhere((p) => insights.problemsOf(p).isNotEmpty)}',
            icon: GIcons.warning,
            color: c.danger,
            onTap: () => setState(() => _problemFilter = _problemFilter == 'any' ? null : 'any'),
          ),
        ]);

        void openPanel(Map<String, dynamic> p) {
          if (wide) {
            setState(() => _selectedPatientKey = _patientKey(p) == _selectedPatientKey ? null : _patientKey(p));
          } else {
            OfficeErp.showDetail(context, (sheetCtx) => _patientPanel(p, branchOf(p), t, onClose: () => Navigator.pop(sheetCtx)));
          }
        }

        final toolbar = OfficeErpToolbar(
          search: _searchCtrl,
          searchHint: 'Search patient name, phone, CNIC…',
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
                  _selectedPatientKey = null;
                }),
              ),
            if (statusOptions.isNotEmpty)
              OfficeErpPickFilter(
                label: 'Category',
                storageKey: 'patients_status',
                options: statusOptions,
                counts: statusCounts,
                hidden: hiddenStatuses,
                onChanged: (h) => setState(() => _hiddenPatientStatuses = h),
              ),
            OfficeErpFilter<String>(
              label: 'Gender',
              value: _genderFilter ?? '',
              width: 130,
              options: const {'': 'All', 'Male': 'Male', 'Female': 'Female'},
              onChanged: (v) => setState(() => _genderFilter = v.isEmpty ? null : v),
            ),
            OfficeErpFilter<String>(
              label: 'Age',
              value: _ageFilter ?? '',
              width: 120,
              options: const {'': 'All', 'child': '0–18', 'adult': '19–60', 'senior': '61+'},
              onChanged: (v) => setState(() => _ageFilter = v.isEmpty ? null : v),
            ),
            OfficeErpFilter<String>(
              label: 'Allergy / illness',
              value: _healthFilter ?? '',
              width: 190,
              options: const {'': 'All', 'allergy': 'Has an allergy', 'illness': 'Has a long-term illness'},
              onChanged: (v) => setState(() => _healthFilter = v.isEmpty ? null : v),
            ),
            OfficeErpFilter<String>(
              label: 'Record health',
              value: _problemFilter ?? '',
              width: 230,
              options: {
                '': 'All patients',
                'any': 'Any problem (${allLocal.where((p) => insights.problemsOf(p).isNotEmpty).length})',
                for (final e in PatientProblem.labels.entries) e.key: '${e.value} (${insights.count(e.key)})',
              },
              onChanged: (v) => setState(() {
                _problemFilter = v.isEmpty ? null : v;
                _selectedPatientKey = null;
              }),
            ),
          ],
          trailing: [
            if (_canEditPatients)
              OutlinedButton.icon(
                onPressed: filtered.isEmpty
                    ? null
                    : () => exportPatientsExcel(
                          context,
                          rows: filtered,
                          nameOf: _patientName,
                          branchOf: branchName,
                          categoryOf: _patientCategoryLabel,
                          insights: insights,
                        ),
                icon: const Icon(GIcons.download, size: 16),
                label: const Text('Export'),
              ),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: false, icon: Icon(GIcons.listView, size: 16), label: Text('Table')),
                ButtonSegment(value: true, icon: Icon(GIcons.guardian, size: 16), label: Text('Family')),
              ],
              selected: {_familyView},
              onSelectionChanged: (s) => setState(() => _familyView = s.first),
            ),
          ],
        );

        // Nothing on this PC yet and the list is still coming: say so instead of "No patients found".
        final Widget? stillLoading = allLocal.isEmpty && _patientsDownloading.contains(branchId)
            ? GmwfLoading(
                message: isAllBranches ? 'Loading patients of all branches…' : 'Loading patients…',
                detail: 'Getting the list from the cloud. It fills in as it arrives.',
              )
            : null;
        // A whole CNIC that this PC does not have: asked online straight away.
        final wantedCnic = filtered.isEmpty ? PatientBranchDownload.cnicDigits(_searchQuery) : null;
        if (wantedCnic != null) _lookUpCnicOnline(wantedCnic, branchId);
        final downloadNote = _patientDownloadNote(branchId, isAllBranches);
        final Widget nothingFound = stillLoading ??
            (wantedCnic != null && _cnicLookupBusy
                ? const GmwfLoading(
                    message: 'Looking for this CNIC online…',
                    detail: 'It is not on this PC yet.',
                  )
                : AppEmptyState(
                    icon: GIcons.searchOff,
                    title: 'No patients found',
                    subtitle: wantedCnic != null && _cnicLookupNote != null
                        ? _cnicLookupNote!
                        : (downloadNote != null
                            ? 'The list of this branch is still coming from the cloud. Try again in a moment.'
                            : 'Try adjusting your search or filters'),
                    compact: true,
                  ));
        final Widget content;
        if (_familyView) {
          content = filtered.isEmpty
              ? nothingFound
              : _buildPatientFamilies(filtered, branchId, t, onOpen: openPanel);
        } else {
          content = OfficeErpTable<Map<String, dynamic>>(
            rows: filtered,
            rowKey: _patientKey,
            selectedKey: selected == null ? null : _patientKey(selected),
            minWidth: 900,
            pageSizes: const [50, 100, 200],
            onRowTap: openPanel,
            empty: nothingFound,
            columns: [
              if (_canEditPatients)
                OfficeErpColumn(
                  label: '',
                  width: 40,
                  cell: (p) => Checkbox(
                    value: _checkedPatients.contains(_patientKey(p)),
                    onChanged: (v) => setState(() => v == true ? _checkedPatients.add(_patientKey(p)) : _checkedPatients.remove(_patientKey(p))),
                  ),
                ),
              OfficeErpColumn(
                label: 'Name',
                flex: 4,
                sortValue: (p) => _patientName(p).toLowerCase(),
                cell: (p) {
                  final id = (p['patientId'] ?? '').toString();
                  return OfficeErpCell.primary(context, _patientName(p), sub: id.isEmpty ? null : id, leading: _patientAvatar(p, 28, t));
                },
              ),
              if (isAllBranches)
                OfficeErpColumn(
                  label: 'Branch',
                  width: 120,
                  sortValue: (p) => branchName(p).toLowerCase(),
                  cell: (p) => OfficeErpCell.text(context, branchName(p)),
                ),
              OfficeErpColumn(
                label: 'Gender',
                width: 80,
                sortValue: (p) => (p['gender'] ?? '').toString().toLowerCase(),
                cell: (p) => OfficeErpCell.text(context, _clean(p['gender'])),
              ),
              OfficeErpColumn(
                label: 'Age',
                width: 56,
                numeric: true,
                sortValue: (p) => p['age'] == null ? -1 : _patientAgeNum(p),
                cell: (p) => OfficeErpCell.mono(context, p['age'] == null ? '' : '${p['age']}'),
              ),
              OfficeErpColumn(
                label: 'Blood',
                width: 60,
                hideBelow: 900,
                cell: (p) => OfficeErpCell.mono(context, _patientBlood(p)),
              ),
              OfficeErpColumn(
                label: 'CNIC',
                flex: 2,
                hideBelow: 820,
                sortValue: (p) => (p['cnic'] ?? '').toString(),
                cell: (p) => OfficeErpCell.mono(context, _clean(p['cnic'])),
              ),
              OfficeErpColumn(
                label: 'Guardian CNIC',
                flex: 2,
                hideBelow: 1150,
                cell: (p) => OfficeErpCell.mono(context, _clean(p['guardianCnic'])),
              ),
              OfficeErpColumn(
                label: 'Phone',
                flex: 2,
                hideBelow: 1050,
                cell: (p) => OfficeErpCell.mono(context, _clean(p['phone'])),
              ),
              OfficeErpColumn(
                label: 'Registered',
                width: 100,
                hideBelow: 980,
                sortValue: (p) => _patientRegisteredAt(p)?.millisecondsSinceEpoch ?? 0,
                cell: (p) => OfficeErpCell.mono(context, _patientRegisteredOn(p)),
              ),
              OfficeErpColumn(
                label: 'Visits',
                width: 60,
                numeric: true,
                sortValue: visitsOf,
                cell: (p) => OfficeErpCell.mono(context, PatientVisitIndex.ready ? '${visitsOf(p)}' : '…'),
              ),
              OfficeErpColumn(
                label: 'Last visit',
                width: 100,
                hideBelow: 1100,
                sortValue: (p) => PatientVisitIndex.of(_patientIdOf(p)).last?.millisecondsSinceEpoch ?? 0,
                cell: (p) {
                  final last = PatientVisitIndex.of(_patientIdOf(p)).last;
                  return OfficeErpCell.mono(context, last == null ? '' : GmwfDates.dmy(last));
                },
              ),
              OfficeErpColumn(
                label: 'Family',
                width: 64,
                numeric: true,
                hideBelow: 1250,
                sortValue: (p) => insights.familyOf(p)?.size ?? 0,
                cell: (p) => OfficeErpCell.mono(context, '${insights.familyOf(p)?.size ?? ''}'),
              ),
              OfficeErpColumn(
                label: 'Allergy / illness',
                flex: 2,
                hideBelow: 1300,
                sortValue: (p) => PatientAllergies.of(p).length * 100 +
                    PatientAllergies.of(p, kind: HealthKind.illness).length,
                cell: (p) {
                  final allergies = PatientAllergies.of(p).map((a) => a.name).join(', ');
                  final all = [
                    if (allergies.isNotEmpty) allergies,
                    for (final a in PatientAllergies.of(p, kind: HealthKind.illness)) a.name,
                  ].join(', ');
                  return Text(all,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.caption(allergies.isEmpty ? c.textPrimary : c.danger));
                },
              ),
              OfficeErpColumn(
                label: 'Check',
                width: 70,
                sortValue: (p) => insights.problemsOf(p).length,
                cell: (p) {
                  final probs = insights.problemsOf(p);
                  if (probs.isEmpty) return Icon(GIcons.checkCircle, size: 16, color: c.success.withValues(alpha: 0.6));
                  final worst = probs.first.key;
                  return Tooltip(
                    message: probs.map((x) => x.label).join('\n'),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(GIcons.warning, size: 16, color: PatientProblemsSection.problemTone(context, worst)),
                      const SizedBox(width: 2),
                      Text('${probs.length}', style: GText.caption(c.textPrimary)),
                    ]),
                  );
                },
              ),
              OfficeErpColumn(
                label: 'Category',
                flex: 2,
                sortValue: (p) => _patientStatusKey(p),
                cell: (p) {
                  final raw = _patientCategoryLabel(p);
                  // Staff as a chip that shortens with "…" (the wide staff badge
                  // overflowed this cell by 105 px, 2026-12-03); full text on hover.
                  final staff = _patientStaffLabel(p);
                  return Row(mainAxisSize: MainAxisSize.min, children: [
                    if (raw.isNotEmpty)
                      Flexible(child: OfficeErpChip(raw, color: _patientStatusTone(_patientStatusKey(p)))),
                    if (staff != null) ...[
                      const SizedBox(width: Gsp.sp1),
                      Flexible(child: Tooltip(message: staff, child: OfficeErpChip(staff, color: c.info, icon: GIcons.users))),
                    ],
                  ]);
                },
              ),
            ],
          );
        }

        return OfficeErpPage(
          title: 'Patients',
          subtitle: (isAllBranches ? 'Registered patients of all branches' : 'Registered patients of this branch') +
              (downloadNote == null ? '' : ' · $downloadNote'),
          icon: GIcons.patient,
          breadcrumbs: const ['Dispensary'],
          onBack: standalone ? () => Navigator.maybePop(context) : null,
          actions: [
            if (_canEditPatients)
              OutlinedButton.icon(
                onPressed: () async {
                  final ids = isAllBranches
                      ? _branches.map((b) => (b['id'] ?? '').toString()).where((id) => id.isNotEmpty && id != 'all').toList()
                      : [branchId];
                  final n = await showRestoreDeletedPatientsDialog(context, branchIds: ids);
                  if (n > 0 && mounted) {
                    AppToast.fromSnackBar(SnackBar(content: Text('$n patient(s) restored. Other PCs take them back with their next update.')));
                    setState(() {});
                  }
                },
                icon: const Icon(Icons.restore_rounded, size: 16),
                label: const Text('Restore deleted'),
              ),
            IconButton(tooltip: 'Refresh Records', onPressed: () => _refreshData(branchId), icon: const Icon(GIcons.refresh)),
          ],
          stats: stats,
          child: OfficeErpMasterDetail(
            master: OfficeErpCard(
              toolbar: _canEditPatients
                  ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      toolbar,
                      if (_problemFilter == PatientProblem.sameName) _sameNameCleanupBar(insights.count(PatientProblem.sameName)),
                      _patientBulkBar(filtered, branchOf, visitsOf),
                    ])
                  : toolbar,
              child: content,
            ),
            detail: (wide && selected != null)
                ? _patientPanel(selected, branchOf(selected), t, onClose: () => setState(() => _selectedPatientKey = null))
                : null,
          ),
        );
      },
      ),
    );
  }

  /// Under the toolbar when the "Same name in family" problem list is open: the one-name-per-
  /// family clean-up (option A, user 2026-12-07).
  Widget _sameNameCleanupBar(int count) {
    final c = context.comfort;
    return Container(
      margin: const EdgeInsets.only(top: Gsp.sp2),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.08),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.warning.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(GIcons.warning, size: 18, color: c.warning),
        const SizedBox(width: Gsp.sp2),
        Expanded(
          child: Text(
            '$count patient${count == 1 ? '' : 's'} repeat a name in their family. Each one can be merged into the person it repeats '
            '(removed on every PC, visits kept).',
            style: GText.body2(c.textPrimary),
          ),
        ),
        const SizedBox(width: Gsp.sp2),
        FilledButton.icon(
          onPressed: _patientBusy || count == 0 ? null : () => showSameNameCleanupDialog(context),
          icon: const Icon(Icons.merge_rounded, size: 16),
          label: const Text('Clean up'),
        ),
      ]),
    );
  }

  Widget _patientPanel(Map<String, dynamic> p, String branchId, RoleThemeData t, {VoidCallback? onClose}) {
    final c = context.comfort;
    final name = _patientName(p);
    final raw = _patientCategoryLabel(p);
    final badge = _patientStaffBadge(p);
    final insights = _patientInsights;
    final family = insights?.familyOf(p);
    final problems = insights?.problemsOf(p) ?? const <PatientProblem>[];
    final visits = PatientVisitIndex.of(_patientIdOf(p));
    return OfficeErpDetailPanel(
      title: name,
      subtitle: [
        (p['gender'] ?? 'N/A').toString(),
        '${p['age']?.toString() ?? '?'} yrs',
        if (_patientBlood(p).isNotEmpty) _patientBlood(p),
      ].join(' · '),
      leading: _patientAvatar(p, 48, t),
      onClose: onClose,
      chips: [
        if (raw.isNotEmpty) OfficeErpChip(raw, color: _patientStatusTone(_patientStatusKey(p))),
        if (p['isAdult'] == true) const OfficeErpChip('Adult') else if (p['isAdult'] == false) OfficeErpChip('Child', color: c.warning),
        ?badge,
      ],
      actions: [
        FilledButton.icon(
          onPressed: () => _openDetail(_patientKey(p), branchId),
          icon: const Icon(GIcons.profile, size: 16),
          label: const Text('Open patient file'),
        ),
        if (_canEditPatients) ...[
          OutlinedButton.icon(
            onPressed: _patientBusy ? null : () => _editPatient(p, branchId),
            icon: const Icon(GIcons.edit, size: 16),
            label: const Text('Edit details'),
          ),
          if (p['isAdult'] != false && !_patientIdOf(p).contains('_child_') && _clean(p['cnic']).isNotEmpty)
            OutlinedButton.icon(
              onPressed: _patientBusy ? null : () => _editPatient(const {}, branchId, newChildOf: p),
              icon: const Icon(GIcons.add, size: 16),
              label: const Text('Add child'),
            ),
          if (family != null && family.size > 1)
            OutlinedButton.icon(
              onPressed: _patientBusy
                  ? null
                  : () async {
                      final other = await pickFamilyMember(context, p, family.members);
                      if (other == null || !mounted) return;
                      final ok = await showMergePatientsDialog(context, a: p, b: other, visitsOf: (x) => PatientVisitIndex.of(_patientIdOf(x)).count);
                      if (ok && mounted) setState(() => _selectedPatientKey = null);
                    },
              icon: const Icon(Icons.merge_rounded, size: 16),
              label: const Text('Merge with…'),
            ),
          // 18 or older but saved as a child: this is the family's adult (user, 2026-12-07).
          if (FamilyNameRules.isGrownChildRecord(p))
            OutlinedButton.icon(
              onPressed: _patientBusy
                  ? null
                  : () async {
                      final newId = await showMakeAdultDialog(
                        context,
                        p,
                        children: family == null ? 0 : family.children.where((x) => _patientIdOf(x) != _patientIdOf(p)).length,
                      );
                      if (newId != null && mounted) setState(() => _selectedPatientKey = newId);
                    },
              icon: const Icon(GIcons.guardian, size: 16),
              label: const Text('Make the adult'),
            ),
          OutlinedButton.icon(
            onPressed: _patientBusy
                ? null
                : () async {
                    final newId = await showMoveToFamilyDialog(context, p);
                    if (newId != null && mounted) setState(() => _selectedPatientKey = newId);
                  },
            icon: const Icon(GIcons.guardian, size: 16),
            label: const Text('Move to a family'),
          ),
          // The same "Fix family" window as reception (user, 2026-12-12): sent for approval.
          if (FamilyFix.familyOf(Map<String, dynamic>.from(p), p['patientId'] ?? p['id']).length == 13)
            OutlinedButton.icon(
              onPressed: _patientBusy
                  ? null
                  : () async {
                      final fam = FamilyFix.familyOf(Map<String, dynamic>.from(p), p['patientId'] ?? p['id']);
                      final sent = await showFamilyFixDialog(
                        context,
                        cnic: fam,
                        branchId: (p['branchId'] ?? branchId).toString(),
                        seed: [Map<String, dynamic>.from(p)],
                      );
                      if (sent && mounted) setState(() {});
                    },
              icon: const Icon(Icons.family_restroom_rounded, size: 16),
              label: Text(() {
                final n = familyFixProblems(FamilyFix.familyOf(Map<String, dynamic>.from(p), p['patientId'] ?? p['id'])).length;
                return n == 0 ? 'Fix family' : 'Fix family ($n)';
              }()),
            ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            onPressed: _patientBusy ? null : () => _deletePatients([p], (_) => branchId),
            icon: const Icon(GIcons.delete, size: 16),
            label: Text(p['isAdult'] == false ? 'Remove from family' : 'Delete'),
          ),
        ],
      ],
      children: [
        // Allergies and long-term illnesses, as on the doctor's screen (user, 2026-12-16).
        AllergyStrip(token: {...p, 'patientId': _patientIdOf(p)}),
        PatientProblemsSection(problems: problems),
        PatientVisitsSection(
          key: ValueKey('visits_${_patientIdOf(p)}'),
          summary: visits,
          ready: PatientVisitIndex.ready,
          onExport: _canEditPatients ? () => exportVisitsExcel(context, p, visits) : null,
        ),
        PatientFamilySection(
          family: family,
          current: p,
          visitsOf: (x) => PatientVisitIndex.of(_patientIdOf(x)).count,
          onOpen: (x) => setState(() => _selectedPatientKey = _patientKey(x)),
        ),
        OfficeErpFacts(title: 'Patient', facts: [
          ('Patient ID', _clean(p['patientId'])),
          ('Gender', _clean(p['gender'])),
          ('Age', p['age'] == null ? '' : '${p['age']} yrs'),
          ('Blood group', _patientBlood(p)),
          ('Category', raw),
          ('Registered', _patientRegisteredOn(p)),
        ]),
        OfficeErpFacts(title: 'Contact & ID', facts: [
          ('Phone', _clean(p['phone'])),
          ('CNIC', _clean(p['cnic'])),
          ('Guardian CNIC', _clean(p['guardianCnic'])),
          if (FamilyNameRules.isChild(p)) ('Guardian', family?.adults.isNotEmpty == true ? FamilyNameRules.nameOf(family!.adults.first) : ''),
        ]),
        PatientWhoSection(patient: p, branchName: _branchDisplayName(branchId)),
      ],
    );
  }

  String _branchDisplayName(String id) {
    final key = LocalStorageService.patientBranchKey(id);
    for (final b in _branches) {
      if (LocalStorageService.patientBranchKey(b['id']?.toString()) == key) return (b['name'] ?? b['id']).toString();
    }
    return id;
  }

  // ── Patient management for senior roles (user, 2026-12-03): edit details, delete
  //    (one or many), add a child to a guardian's family, move / remove a family
  //    member. Saves go through updatePatientWithCnicMigration (handles a changed
  //    CNIC / child key, LAN message, upload queue, audit); deletes through
  //    deletePatientRegistrationPreservingHistory (registration removed, medical
  //    history kept, shared deleted list so it does not come back).

  bool get _canEditPatients {
    final r = (widget.currentUserRole ?? '').toLowerCase().trim();
    return _isGlobalExec || r.contains('branch manager') || r.contains('branch_manager');
  }

  final Set<String> _checkedPatients = <String>{};
  bool _patientBusy = false;

  /// Families, problems and visits of the list on screen (built with the list).
  PatientInsights? _patientInsights;

  /// Problems filter ('' / null = all patients; else a PatientProblem key, or 'any').
  String? _problemFilter;

  /// '' / null = all; 'allergy' / 'illness' = only patients with one written down.
  String? _healthFilter;

  static const Map<String, String> _patientCategories = {'zakat': 'Zakat', 'non-zakat': 'Non-Zakat', 'gmwf': 'GMWF'};

  String _patientIdOf(Map<String, dynamic> p) => (p['patientId'] ?? p['id'] ?? _patientKey(p)).toString();

  /// When the patient was registered: `registeredAt`, else `createdAt` (records rebuilt by
  /// the old repair carry their first visit's time there). Null when none is stored.
  DateTime? _patientRegisteredAt(Map<String, dynamic> p) => patientRegisteredAt(p);

  /// Registration date as dd-mm-yyyy, or '' (shown as "—").
  String _patientRegisteredOn(Map<String, dynamic> p) {
    final d = _patientRegisteredAt(p);
    return d == null ? '' : GmwfDates.dmy(d);
  }

  Future<void> _editPatient(Map<String, dynamic> p, String branchId, {Map<String, dynamic>? newChildOf}) async {
    final c = context.comfort;
    final isNew = newChildOf != null;
    final isChild = isNew || p['isAdult'] == false || _patientIdOf(p).contains('_child_');
    final nameC = TextEditingController(text: isNew ? '' : _patientName(p));
    final ageC = TextEditingController(text: isNew ? '' : (p['age']?.toString() ?? ''));
    final phoneC = TextEditingController(text: isNew ? _clean(newChildOf['phone']) : _clean(p['phone']));
    final cnicC = TextEditingController(text: isNew ? '' : _clean(p['cnic']));
    final gCnicC = TextEditingController(text: isNew ? _clean(newChildOf['cnic']) : _clean(p['guardianCnic']));
    // The CNIC is changed in one place only: Fix family.
    final locked = isNew ? '' : cnicLockedInEdit(p);
    final shown = isChild ? gCnicC : cnicC;
    if (locked.isNotEmpty && shown.text.trim().isEmpty) shown.text = PatientRecordRules.dashedCnic(locked);
    String gender = (isNew ? '' : (p['gender'] ?? '').toString());
    String blood = isNew ? '' : _patientBlood(p);
    String category = _patientStatusKey(isNew ? newChildOf : p);
    final catBranch = (isNew ? (newChildOf['branchId'] ?? branchId) : (p['branchId'] ?? branchId)).toString();
    final reasonC = TextEditingController();
    String? error;
    final familyPatients =
        (await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox)).values.toList();
    if (!mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        InputDecoration dec(String label, IconData icon) => InputDecoration(isDense: true, labelText: label, prefixIcon: Icon(icon, size: 18));
        Widget chips(List<String> opts, String value, ValueChanged<String> on) => Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
              for (final o in opts) ChoiceChip(label: Text(o.isEmpty ? '—' : o), selected: value.toLowerCase() == o.toLowerCase(), onSelected: (_) => setS(() => on(o))),
            ]);
        return _dialogShell(
          ctx,
          icon: isNew ? GIcons.add : GIcons.edit,
          tone: ctx.comfort.brand,
          title: isNew ? 'Add child to ${_patientName(newChildOf)}' : 'Edit patient',
          onClose: () => Navigator.pop(ctx, false),
          body: SizedBox(
            width: 520,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(controller: nameC, decoration: dec('Name *', GIcons.profile)),
              const SizedBox(height: Gsp.sp3),
              Row(children: [
                Expanded(child: TextField(controller: ageC, keyboardType: TextInputType.number, decoration: dec('Age (years)', GIcons.calendar))),
                const SizedBox(width: Gsp.sp3),
                Expanded(child: TextField(controller: phoneC, keyboardType: TextInputType.phone, decoration: dec('Phone', GIcons.phone))),
              ]),
              const SizedBox(height: Gsp.sp3),
              if (!isChild) TextField(controller: cnicC, readOnly: locked.isNotEmpty, decoration: dec('CNIC', GIcons.fingerprint)),
              if (isChild)
                TextField(controller: gCnicC, enabled: !isNew, readOnly: locked.isNotEmpty, decoration: dec('Guardian CNIC', GIcons.guardian)),
              if (locked.isNotEmpty)
                ChangeCnicButton(onPressed: () async {
                  Navigator.pop(ctx, false);
                  final sent = await showFamilyFixDialog(context,
                      cnic: locked,
                      branchId: (p['branchId'] ?? branchId).toString(),
                      seed: [Map<String, dynamic>.from(p)],
                      changeCnic: true);
                  if (sent && mounted) setState(() {});
                }),
              const SizedBox(height: Gsp.sp3),
              Text('Gender', style: GText.caption(ctx.comfort.textMuted)),
              const SizedBox(height: Gsp.sp1),
              chips(const ['Male', 'Female'], gender, (v) => gender = v),
              const SizedBox(height: Gsp.sp3),
              Text('Blood group', style: GText.caption(ctx.comfort.textMuted)),
              const SizedBox(height: Gsp.sp1),
              chips(const ['', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'], blood, (v) => blood = v),
              const SizedBox(height: Gsp.sp3),
              Text('Category', style: GText.caption(ctx.comfort.textMuted)),
              const SizedBox(height: Gsp.sp1),
              Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
                for (final e in {'zakat': BranchLabels.zakat(catBranch), 'non-zakat': BranchLabels.nonZakat(catBranch), 'gmwf': 'GMWF'}.entries)
                  ChoiceChip(label: Text(e.value), selected: category == e.key, onSelected: (_) => setS(() => category = e.key)),
              ]),
              const SizedBox(height: Gsp.sp3),
              TextField(controller: reasonC, maxLines: 2, decoration: dec('Reason *', Icons.notes_rounded)),
              if (error != null) ...[
                const SizedBox(height: Gsp.sp3),
                Text(error!, style: GText.caption(ctx.comfort.danger)),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: () {
                if (nameC.text.trim().isEmpty) return setS(() => error = 'Name is required.');
                if (reasonC.text.trim().length < 3) return setS(() => error = 'Please write the reason.');
                final cn = (isChild ? gCnicC.text : cnicC.text).replaceAll(RegExp(r'\D'), '');
                if (cn.isNotEmpty && cn.length != 13) return setS(() => error = 'A CNIC has 13 digits.');
                // One name per family (user, 2026-12-07): no two children, and no child and
                // the adult, with the same name on one CNIC.
                final clash = FamilyNameRules.findClash(
                  name: nameC.text.trim(),
                  familyCnic: cn,
                  patients: familyPatients,
                  selfId: isNew ? null : _patientIdOf(p),
                );
                if (clash != null) return setS(() => error = clash.message(nameC.text.trim()));
                Navigator.pop(ctx, true);
              },
              icon: const Icon(GIcons.save, size: 16),
              label: Text(isNew ? 'Add child' : 'Save'),
            ),
          ],
        );
      }),
    );
    if (ok != true || !mounted) return;

    final now = DateTime.now().toUtc().toIso8601String();
    final name = nameC.text.trim();
    final age = int.tryParse(ageC.text.trim());
    final bId = isNew ? (newChildOf['branchId'] ?? branchId).toString() : (p['branchId'] ?? branchId).toString();
    final changes = <String, dynamic>{
      'name': name,
      'patientName': name,
      'fullName': name,
      'age': ?age,
      'phone': phoneC.text.trim(),
      'gender': gender,
      'bloodGroup': blood,
      // Stored in the usual spelling; a patient left without a category keeps what it had.
      'status': _patientCategories[category] ?? (isNew ? '' : (p['status'] ?? '')),
      'branchId': bId,
      'updatedAt': now,
      'editedBy': LocalStorageService.getActiveUsername(),
      'editedByRole': widget.currentUserRole ?? 'HQ',
      'editReason': reasonC.text.trim(),
      if (!isChild) 'cnic': cnicC.text.trim(),
      if (isChild) 'guardianCnic': gCnicC.text.trim(),
      if (isChild) 'isAdult': false,
    };
    setState(() => _patientBusy = true);
    try {
      if (isNew) {
        final g = gCnicC.text.trim();
        final newId = '${g}_child_${LocalStorageService.normalizeNameKey(name)}';
        await LocalStorageService.updatePatientWithCnicMigration(
          oldPatientId: newId,
          updatedPatient: {...changes, 'patientId': newId, 'id': newId, 'registeredAt': now, 'createdAt': now},
        );
      } else {
        final oldId = _patientIdOf(p);
        await LocalStorageService.updatePatientWithCnicMigration(
          oldPatientId: oldId,
          oldCnic: (p['cnic'] ?? '').toString(),
          updatedPatient: changes,
        );
      }
      if (mounted) AppToast.showSnackBar(context, SnackBar(content: Text(isNew ? 'Child added to the family' : 'Patient saved'), backgroundColor: c.success));
    } catch (e) {
      if (mounted) AppToast.showSnackBar(context, SnackBar(content: Text('Not saved: $e'), backgroundColor: c.danger));
    } finally {
      if (mounted) setState(() => _patientBusy = false);
    }
  }

  Future<void> _deletePatients(List<Map<String, dynamic>> list, String Function(Map<String, dynamic>) branchOf) async {
    if (list.isEmpty) return;
    final c = context.comfort;
    final names = list.take(6).map(_patientName).join(', ');
    final reasonC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => _dialogShell(
        ctx,
        icon: GIcons.delete,
        tone: ctx.comfort.danger,
        title: list.length == 1 ? 'Delete patient' : 'Delete ${list.length} patients',
        onClose: () => Navigator.pop(ctx, false),
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            '$names${list.length > 6 ? '…' : ''}\n\nThe registration is removed on every PC. Visits, tokens and prescriptions '
            'are kept in the medical history. Deleting a guardian does not delete their children.',
            style: GText.body2(ctx.comfort.textSecondary),
          ),
          const SizedBox(height: Gsp.sp3),
          TextField(
            controller: reasonC,
            maxLines: 2,
            decoration: const InputDecoration(isDense: true, labelText: 'Reason * (at least 3 letters)', prefixIcon: Icon(Icons.notes_rounded, size: 18)),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ctx.comfort.danger, foregroundColor: ctx.comfort.onBrand),
            onPressed: () {
              if (reasonC.text.trim().length >= 3) Navigator.pop(ctx, true);
            },
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _patientBusy = true);
    var done = 0, failed = 0;
    for (final p in list) {
      try {
        await LocalStorageService.deletePatientRegistrationPreservingHistory(
          _patientIdOf(p),
          branchId: branchOf(p),
          reason: '${reasonC.text.trim()} (by ${LocalStorageService.getActiveUsername()}, '
              '${widget.currentUserRole ?? 'HQ'}, Patients screen)',
        );
        done++;
      } catch (e) {
        failed++;
        debugPrint('[Users] patient delete failed for ${_patientIdOf(p)}: $e');
      }
    }
    if (!mounted) return;
    setState(() {
      _patientBusy = false;
      _checkedPatients.clear();
      _selectedPatientKey = null;
    });
    AppToast.showSnackBar(context, SnackBar(content: Text('Deleted: $done${failed > 0 ? ' · failed: $failed' : ''}'), backgroundColor: failed > 0 ? c.warning : c.success));
  }

  Widget _patientBulkBar(List<Map<String, dynamic>> rows, String Function(Map<String, dynamic>) branchOf,
      int Function(Map<String, dynamic>) visitsOf) {
    final c = context.comfort;
    final picked = rows.where((p) => _checkedPatients.contains(_patientKey(p))).toList();
    final all = rows.isNotEmpty && picked.length == rows.length;
    return Container(
      margin: const EdgeInsets.only(top: Gsp.sp2),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp1),
      decoration: BoxDecoration(
        color: picked.isEmpty ? c.surfaceSunken : c.danger.withValues(alpha: 0.06),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: picked.isEmpty ? c.border : c.danger.withValues(alpha: 0.3)),
      ),
      child: Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp1, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Checkbox(
            tristate: true,
            value: all ? true : (picked.isEmpty ? false : null),
            onChanged: rows.isEmpty
                ? null
                : (_) => setState(() {
                      if (all) {
                        _checkedPatients.removeAll(rows.map(_patientKey));
                      } else {
                        _checkedPatients.addAll(rows.map(_patientKey));
                      }
                    }),
          ),
          Text(picked.isEmpty ? 'Select all ${rows.length}' : '${picked.length} selected', style: GText.label(c.textPrimary)),
        ]),
        if (picked.length == 2)
          OutlinedButton.icon(
            onPressed: _patientBusy
                ? null
                : () async {
                    final ok = await showMergePatientsDialog(context, a: picked[0], b: picked[1], visitsOf: visitsOf);
                    if (ok && mounted) {
                      setState(() {
                        _checkedPatients.clear();
                        _selectedPatientKey = null;
                      });
                    }
                  },
            icon: const Icon(Icons.merge_rounded, size: 16),
            label: const Text('Merge these 2'),
          ),
        if (picked.isNotEmpty) ...[
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            onPressed: _patientBusy ? null : () => _deletePatients(picked, branchOf),
            icon: const Icon(GIcons.delete, size: 16),
            label: const Text('Delete'),
          ),
          TextButton(onPressed: () => setState(_checkedPatients.clear), child: const Text('Clear')),
        ],
        if (_patientBusy) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
      ]),
    );
  }

  /// Family view: children grouped under their guardian's CNIC, then adults
  /// without children (same grouping as the old family view).
  Widget _buildPatientFamilies(List<Map<String, dynamic>> list, String branchId, RoleThemeData t,
      {required ValueChanged<Map<String, dynamic>> onOpen}) {
    final c = context.comfort;
    // A husband and wife are one family with the children of both (user, 2026-12-16): both CNICs
    // go under the smaller one; the father is listed first.
    final guardians = <String, List<Map<String, dynamic>>>{};
    final families = <String, List<Map<String, dynamic>>>{};
    final adultsWithoutChildren = <Map<String, dynamic>>[];

    // Families are matched on the CNIC's DIGITS (user, 2026-12-09: families with an adult
    // showed as "Unknown"): an adult saved "42301-3924331-4" and children saved under
    // "4230139243314" are one family. Adult / child is the app's one rule
    // (isChildPatientRecord), not a bare `isAdult == true`.
    String digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');
    String familyOf(Map<String, dynamic> d) {
      final g = digits(d['guardianCnic']);
      if (g.length == 13) return FamilySpouse.rootOf(g);
      final pid = (d['patientId'] ?? d['id'] ?? '').toString();
      if (pid.contains('_child_')) {
        final fromId = digits(pid.split('_child_').first);
        if (fromId.length == 13) return FamilySpouse.rootOf(fromId);
      }
      return '';
    }

    for (final data in list) {
      if (!LocalStorageService.isChildPatientRecord(data)) {
        final cnic = digits(data['cnic'] ?? data['patientCnic']);
        if (cnic.length == 13) {
          final held = guardians[FamilySpouse.rootOf(cnic)] ??= [];
          // One holder per CNIC, as before.
          if (!held.any((g) => digits(g['cnic'] ?? g['patientCnic']) == cnic)) held.add(data);
        }
        adultsWithoutChildren.add(data);
      } else {
        final family = familyOf(data);
        families.putIfAbsent(family, () => []).add(data);
      }
    }
    for (final held in guardians.values) {
      held.sort((a, b) => FamilySpouse.genderKey(b['gender']).compareTo(FamilySpouse.genderKey(a['gender'])));
    }
    adultsWithoutChildren.removeWhere((a) {
      final d = digits(a['cnic'] ?? a['patientCnic']);
      return d.length == 13 && families.containsKey(FamilySpouse.rootOf(d));
    });

    // The family's heading: the adult's name; with no adult record on this PC, the
    // guardian name the children carry; else plainly that the adult is not here.
    String familyTitle(String key, List<Map<String, dynamic>> kids) {
      final g = guardians[key] ?? const [];
      if (g.isNotEmpty) return g.map(_patientName).join(' & ');
      for (final k in kids) {
        final n = (k['guardianName'] ?? '').toString().trim();
        if (LocalStorageService.isValidPatientNameValue(n)) return '$n (adult not on this PC)';
      }
      if (key.isEmpty) return 'Children with no guardian CNIC';
      return 'Adult not on this PC · ${key.substring(0, 5)}-${key.substring(5, 12)}-${key.substring(12)}';
    }

    String famBranch(Map<String, dynamic> d) {
      final own = (d['branchId'] ?? '').toString().trim();
      return const {'all', 'global'}.contains(branchId.toLowerCase().trim()) && own.isNotEmpty ? own : branchId;
    }

    // Tick boxes (user, 2026-12-05): one per person, and one per family heading that ticks
    // the guardian and every child, so single members or whole families can be deleted
    // with the same bar as the table view.
    Widget memberRow(Map<String, dynamic> data, IconData icon, {bool isGuardian = false}) {
      final key = _patientKey(data);
      return InkWell(
        onTap: () => onOpen(data),
        child: Container(
          height: OfficeErp.rowHeight,
          padding: EdgeInsetsDirectional.fromSTEB(_canEditPatients ? Gsp.sp3 : Gsp.sp6, 0, Gsp.sp3, 0),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
          child: Row(children: [
            if (_canEditPatients) ...[
              const SizedBox(width: Gsp.sp4),
              Checkbox(
                visualDensity: VisualDensity.compact,
                value: _checkedPatients.contains(key),
                onChanged: (v) => setState(() => v == true ? _checkedPatients.add(key) : _checkedPatients.remove(key)),
              ),
            ],
            Icon(icon, size: 16, color: isGuardian ? c.brand : c.textMuted),
            const SizedBox(width: Gsp.sp3),
            Expanded(
              child: Text(_patientName(data), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
            ),
            Text('${data['gender'] ?? 'N/A'} · ${data['age']?.toString() ?? '?'} yrs', style: GText.caption(c.textSecondary)),
            const SizedBox(width: Gsp.sp2),
            TextButton(
              onPressed: () => _openDetail(
                (data['patientId'] ?? data['id'] ?? '').toString(),
                const {'all', 'global'}.contains(branchId.toLowerCase().trim()) && (data['branchId'] ?? '').toString().trim().isNotEmpty
                    ? data['branchId'].toString().trim()
                    : branchId,
              ),
              child: const Text('View'),
            ),
            if (_canEditPatients) ...[
              if (isGuardian && _clean(data['cnic']).isNotEmpty)
                IconButton(
                  tooltip: 'Add child to this family',
                  visualDensity: VisualDensity.compact,
                  onPressed: _patientBusy ? null : () => _editPatient(const {}, famBranch(data), newChildOf: data),
                  icon: Icon(GIcons.add, size: 18, color: c.brand),
                ),
              IconButton(
                tooltip: 'Edit details',
                visualDensity: VisualDensity.compact,
                onPressed: _patientBusy ? null : () => _editPatient(data, famBranch(data)),
                icon: Icon(GIcons.edit, size: 18, color: c.textSecondary),
              ),
              IconButton(
                tooltip: isGuardian
                    ? 'Delete guardian (children are kept)'
                    : (data['isAdult'] == false ? 'Remove from family' : 'Delete'),
                visualDensity: VisualDensity.compact,
                onPressed: _patientBusy ? null : () => _deletePatients([data], famBranch),
                icon: Icon(GIcons.delete, size: 18, color: c.danger),
              ),
            ],
          ]),
        ),
      );
    }

    Widget group({
      required IconData icon,
      required String title,
      required String subtitle,
      required List<Widget> rows,
      List<Map<String, dynamic>> members = const [],
    }) {
      final keys = members.map(_patientKey).toList();
      final ticked = keys.where(_checkedPatients.contains).length;
      final familyBox = _canEditPatients && keys.isNotEmpty
          ? Tooltip(
              message: 'Select the whole family',
              child: Checkbox(
                tristate: true,
                visualDensity: VisualDensity.compact,
                value: ticked == 0 ? false : (ticked == keys.length ? true : null),
                onChanged: (_) => setState(() {
                  if (ticked == keys.length) {
                    _checkedPatients.removeAll(keys);
                  } else {
                    _checkedPatients.addAll(keys);
                  }
                }),
              ),
            )
          : null;
      return Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: Container(
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
          child: ExpansionTile(
            tilePadding: EdgeInsetsDirectional.fromSTEB(familyBox == null ? Gsp.sp3 : 0, 0, Gsp.sp3, 0),
            childrenPadding: EdgeInsets.zero,
            dense: true,
            leading: familyBox == null
                ? Icon(icon, size: 18, color: c.brand)
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    familyBox,
                    Icon(icon, size: 18, color: c.brand),
                  ]),
            title: Text(title, style: GText.body2Bold(c.textPrimary)),
            subtitle: Text(subtitle, style: GText.caption(c.textSecondary)),
            children: rows,
          ),
        ),
      );
    }

    // Built row by row as the list scrolls (hundreds of families).
    final familyList = families.entries.toList(growable: false);
    final hasLoneAdults = adultsWithoutChildren.isNotEmpty;
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: familyList.length + (hasLoneAdults ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= familyList.length) {
          return group(
            icon: GIcons.profile,
            title: 'Adults without Children',
            subtitle: '${adultsWithoutChildren.length} individual${adultsWithoutChildren.length != 1 ? 's' : ''}',
            rows: [for (final a in adultsWithoutChildren) memberRow(a, GIcons.profile)],
          );
        }
        final entry = familyList[i];
        return group(
          icon: GIcons.guardian,
          title: familyTitle(entry.key, entry.value),
          subtitle: '${entry.value.length} child${entry.value.length != 1 ? 'ren' : ''}',
          members: [...?guardians[entry.key], ...entry.value],
          rows: [
            for (final g in guardians[entry.key] ?? const <Map<String, dynamic>>[])
              memberRow(g, GIcons.profile, isGuardian: true),
            for (final ch in entry.value) memberRow(ch, GIcons.patient),
          ],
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
    // The branch ID decides (it is what sign-in, the LAN server and sync use). `branchName`
    // is often stale or holds a department ("Madrassa", "Clinic Doctor"), so it showed
    // Sialkot for people working in Gujrat (2026-12-10).
    final id = (u['branchId'] ?? u['branch'] ?? '').toString().trim();
    if (id.isEmpty) {
      final n = (u['branchName'] ?? '').toString().trim();
      return n.isEmpty ? 'All branches' : n;
    }
    final low = id.toLowerCase();
    if (low == 'all' || low == 'global') return 'All branches';
    final canon = BranchDirectory.canonical(low) ?? low;
    final match = _branches
        .where((x) => (BranchDirectory.canonical((x['id'] as String).toLowerCase()) ?? (x['id'] as String).toLowerCase()) == canon)
        .firstOrNull;
    return (match?['name'] ?? BranchDirectory.nameOf(canon)).toString();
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
    final name = _displayName(u);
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
          // The old guardian card kept "Update status" in its menu at all times.
          if (guardianRole)
            OutlinedButton.icon(
              onPressed: () => _showGuardianStatusDialog(u, branchId, t),
              icon: const Icon(GIcons.student, size: 16),
              label: const Text('Update status'),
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
        if (u['isEmployeeRecord'] != true)
          OutlinedButton.icon(
            onPressed: () => _changeBranch([u], branchId),
            icon: const Icon(GIcons.branch, size: 16),
            label: const Text('Change branch'),
          ),
        if (!_isChairmanAccount(u) && !_isOwnAccount(u)) ...[
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(foregroundColor: c.danger),
            onPressed: () => _showQuickDeleteUserDialog(u, branchId, t),
            icon: const Icon(GIcons.delete, size: 16),
            label: const Text('Delete'),
          ),
        ],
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
        uRole == 'ceo' ||
        uRole == 'global accounts';
    // Admin / HQ Manager accounts tied to one branch (e.g. a Karachi admin) show
    // only there (2026-12-03: they were listed under every branch); with no
    // branch, or branch all / global / hq, they still show everywhere.
    final hqBranch = uBranch == 'hq' || uBranch == 'headquarters';

    if (isGlobalRole || hqBranch || uBranch.isEmpty || uBranch == 'all' || uBranch == 'global') {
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
    // The LAN server PC belongs to the Dispensary (user, 2026-12-10).
    if (role == 'server' || role.contains('doc') || role.contains('dis') || role.contains('rec') || role.contains('nurse') || role.contains('sup') || role.contains('supervisor') || dept.contains('dispensary') || dept.contains('health')) {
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
    } catch (e, st) { logQuiet(e, st, 'users#21'); }
    return out;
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
      builder: (ctx) {
        final c = ctx.comfort;

        return GmwfDialog(
          icon: GIcons.shield,
          title: 'Profile Photo',
          subtitle: 'Executive Identity & Avatar',
          maxWidth: 440,
          body: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 220,
                          height: 220,
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            shape: BoxShape.circle,
                            border: Border.all(color: c.borderStrong, width: 2.0),
                          ),
                          padding: const EdgeInsets.all(4.0),
                          child: ClipOval(
                            child: photoUrl != null && photoUrl.trim().isNotEmpty
                                ? (bytes != null
                                    ? Image.memory(bytes, fit: BoxFit.cover, width: 208, height: 208)
                                    : Image.network(photoUrl, fit: BoxFit.cover, width: 208, height: 208, errorBuilder: (ectx, _, _) => _buildFallbackAvatar(ectx, name, size: 208)))
                                : _buildFallbackAvatar(ctx, name, size: 208),
                          ),
                        ),
                        const SizedBox(height: 16),

                        // User Name
                        Text(
                          name,
                          style: Theme.of(ctx).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),

                        // Badges: Role & Active
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: c.surfaceSunken,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: c.border),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.shield_outlined, size: 13, color: c.textSecondary),
                                  const SizedBox(width: 5),
                                  Text(
                                    _titleCase(role),
                                    style: TextStyle(
                                      color: c.textSecondary,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: c.success.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6.5,
                                    height: 6.5,
                                    decoration: BoxDecoration(
                                      color: c.success,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5.5),
                                  Text(
                                    'Active User',
                                    style: TextStyle(
                                      color: c.success,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
        );
      },
    );
  }

  Widget _buildFallbackAvatar(
    BuildContext ctx,
    String name, {
    required double size,
  }) {
    final c = ctx.comfort;
    final initials = name.trim().isNotEmpty
        ? name.trim().split(RegExp(r'\s+')).take(2).map((e) => e.isNotEmpty ? e[0].toUpperCase() : '').join()
        : '?';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        initials,
        style: TextStyle(
          color: c.textPrimary,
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
          backgroundColor: context.comfort.danger,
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
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      groupDigitsForInput(newValue, const [5, 7, 1]);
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

  // The account list is read once while this sheet is open, not on every key
  // typed in the search box or every module switch (each asked the cloud again;
  // the blocked / allowed marks never came from it). A failed read is tried
  // again on the next rebuild, as before.
  Future<QuerySnapshot>? _usersFuture;
  Future<QuerySnapshot> get _usersOnce {
    final current = _usersFuture;
    if (current != null) return current;
    final made = _loadUsersSnapshot('all');
    _usersFuture = made;
    made.then<void>((_) {}, onError: (Object _) {
      if (identical(_usersFuture, made)) _usersFuture = null;
    });
    return made;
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
    final c = context.comfort;
    final modules = UserModuleAccessService.systemModules;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        border: Border.all(color: c.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
        children: [
          // Drag Handle
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 10, bottom: 2),
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: c.borderStrong, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.brand.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.admin_panel_settings_rounded, color: c.brand, size: 18),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Master Access Control Matrix',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                      ),
                      const SizedBox(height: 2),
                      Text('Chairman Authority & Module Permission Overrides', style: TextStyle(color: c.textSecondary, fontSize: 12)),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(GIcons.close, color: c.textSecondary),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          TabBar(
            controller: _tabCtrl,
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
      ),
    );
  }

  Widget _buildUserOverridesTab(BuildContext context, RoleThemeData t, List<Map<String, String>> modules) {
    final c = context.comfort;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: TextField(
            controller: _searchCtrl,
            style: TextStyle(color: c.textPrimary, fontSize: 13),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            decoration: const InputDecoration(
              hintText: 'Search user by name, username, or role...',
              prefixIcon: Icon(GIcons.search, size: 18),
              isDense: true,
            ),
          ),
        ),
        Expanded(
          child: FutureBuilder<QuerySnapshot>(
            future: _usersOnce,
            builder: (ctx, snap) {
              if (!snap.hasData) {
                return const GmwfLoading(message: 'Loading users…', detail: 'Reading the account list from the cloud.');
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
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                itemCount: users.length,
                itemBuilder: (ctx, idx) {
                  final c = ctx.comfort;
                  final user = users[idx];
                  final userId = (user['id'] ?? user['localId'] ?? user['username'] ?? '').toString();
                  final name = (user['name'] ?? user['username'] ?? 'User').toString();
                  final role = (user['role'] ?? 'staff').toString();
                  final isChairman = role.toLowerCase().trim() == 'chairman';

                  return DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: c.border)),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Row(
                                children: [
                                  CircleAvatar(
                                    radius: 16,
                                    backgroundColor: (isChairman ? c.warning : c.brand).withValues(alpha: 0.12),
                                    child: Text(
                                      name.isNotEmpty ? name[0].toUpperCase() : 'U',
                                      style: TextStyle(color: isChairman ? c.warning : c.brand, fontWeight: FontWeight.bold, fontSize: 13),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(name, style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600, fontSize: 13.5)),
                                      Text('Role: ${role.toUpperCase()} | Branch: ${user['branchId'] ?? 'all'}', style: TextStyle(color: c.textSecondary, fontSize: 11)),
                                    ],
                                  ),
                                ],
                              ),
                              if (isChairman)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(color: c.warning.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
                                  child: Text('👑 Chairman (Unrestricted)', style: TextStyle(color: c.warning, fontSize: 11, fontWeight: FontWeight.w600)),
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (isChairman)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 2.0),
                              child: Text('The Chairman is the highest authority in GMWF and has 100% unrestricted access to all modules and finance.', style: TextStyle(color: c.textSecondary, fontSize: 11.5)),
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
                                    color: isBlocked ? c.danger : (isAllowed ? c.success : c.textMuted),
                                  ),
                                  label: Text(
                                    isBlocked ? '$modName (BLOCKED)' : modName,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: isBlocked ? c.danger : (isAllowed ? c.textPrimary : c.textMuted),
                                    ),
                                  ),
                                  selectedColor: isBlocked ? c.danger.withValues(alpha: 0.12) : c.success.withValues(alpha: 0.12),
                                  backgroundColor: c.surfaceSunken,
                                  side: BorderSide(
                                    color: isBlocked ? c.danger : c.border,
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
    final c = context.comfort;

    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: const EdgeInsets.all(20),
      child: Table(
        border: TableBorder.all(color: c.border, borderRadius: BorderRadius.circular(8)),
        columnWidths: const {
          0: FlexColumnWidth(1.2),
          1: FlexColumnWidth(2.5),
        },
        children: [
          TableRow(
            decoration: BoxDecoration(color: c.surfaceSunken),
            children: [
              Padding(padding: const EdgeInsets.all(10), child: Text('Role Title', style: TextStyle(color: c.textSecondary, fontWeight: FontWeight.w600, fontSize: 12))),
              Padding(padding: const EdgeInsets.all(10), child: Text('Permitted System Modules & Scope', style: TextStyle(color: c.textSecondary, fontWeight: FontWeight.w600, fontSize: 12))),
            ],
          ),
          ...matrix.entries.map((e) {
            return TableRow(
              children: [
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(e.key, style: TextStyle(color: c.textPrimary, fontWeight: FontWeight.w600, fontSize: 12)),
                ),
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: e.value.map((m) {
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(4)),
                        child: Text(m, style: TextStyle(color: c.textSecondary, fontSize: 10.5)),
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
