// lib/pages/access_revoked_screen.dart
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GDecor, GDecorativeImage;
import 'dart:ui' as ui show TextDirection;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/offline_auth_service.dart';
import '../services/local_storage_service.dart';
import '../services/branch_directory.dart';
import 'donations/donations_shared.dart' show branchPhonesFor;
import 'login_page.dart';

class AccessRevokedScreen extends StatefulWidget {
  final Map<String, dynamic>? userData;
  final String? reason;

  const AccessRevokedScreen({
    super.key,
    this.userData,
    this.reason,
  });

  @override
  State<AccessRevokedScreen> createState() => _AccessRevokedScreenState();
}

class _AccessRevokedScreenState extends State<AccessRevokedScreen> {
  bool _submittingRequest = false;
  bool _checkingStatus = false;
  bool _restoreRequestPending = false;
  bool _accessRestored = false;
  String? _requestedAt;
  String? _requestReason;

  @override
  void initState() {
    super.initState();
    final reqStatus = (widget.userData?['restoreRequestStatus'] ?? '').toString().toLowerCase().trim();
    final isRequested = widget.userData?['restoreRequested'] == true || reqStatus == 'pending';
    _restoreRequestPending = isRequested;
    _requestedAt = widget.userData?['restoreRequestedAt']?.toString();
    _requestReason = widget.userData?['restoreRequestReason']?.toString();

    // Check if status in local box or firestore is already pending
    _checkInitialStatus();
  }

  Future<void> _checkInitialStatus() async {
    final uid = (widget.userData?['uid'] ?? widget.userData?['id'] ?? '').toString();
    if (uid.isEmpty) return;

    // 1. Check if already reverted or active in Firestore
    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get()
          .timeout(const Duration(seconds: 4));
      if (doc.exists && doc.data() != null) {
        final d = doc.data()!;
        final status = (d['status'] ?? d['accountStatus'] ?? '').toString().toLowerCase().trim();
        final isActive = d['isActive'] == true;
        final isRevoked = d['isRevoked'] == true || d['accessRevoked'] == true;
        if ((status == 'active' || isActive) && !isRevoked) {
          final restoredUserData = Map<String, dynamic>.from(widget.userData ?? {})..addAll(d);
          restoredUserData['status'] = 'active';
          restoredUserData['accountStatus'] = 'active';
          restoredUserData['isActive'] = true;
          restoredUserData['isRevoked'] = false;
          restoredUserData['accessRevoked'] = false;
          await LocalStorageService.saveLocalUser(restoredUserData);
          if (mounted) {
            setState(() {
              _accessRestored = true;
              _restoreRequestPending = false;
            });
            _showSnack('Your access is active again. Going back to the sign-in page…', success: true);
            await Future.delayed(const Duration(seconds: 2));
            if (mounted) {
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const LoginPage()),
                (route) => false,
              );
            }
          }
          return;
        }
      }
    } catch (_) {}

    // 2. Check local pending request status
    try {
      if (Hive.isBoxOpen('local_users')) {
        final box = Hive.box('local_users');
        final raw = box.get(uid);
        if (raw is Map) {
          final s = (raw['restoreRequestStatus'] ?? '').toString().toLowerCase().trim();
          if (s == 'pending' || raw['restoreRequested'] == true) {
            if (mounted) {
              setState(() {
                _restoreRequestPending = true;
                _requestedAt = raw['restoreRequestedAt']?.toString();
                _requestReason = raw['restoreRequestReason']?.toString();
              });
            }
          }
        }
      }
    } catch (_) {}

    // 3. For corrupted/orphan status, immediately attempt background auto-repair
    final rawStatus = (widget.userData?['status'] ?? widget.reason ?? '').toString().toLowerCase();
    if (rawStatus == 'corrupted' || widget.userData?['isCorruptedOrOrphanAuth'] == true) {
      await _attemptAutoRepair(silent: true);
    }
  }

  Future<void> _attemptAutoRepair({bool silent = false}) async {
    if (!silent) setState(() => _checkingStatus = true);
    try {
      final uid = (widget.userData?['uid'] ?? widget.userData?['id'] ?? '').toString();
      final email = (widget.userData?['email'] ?? '').toString().toLowerCase().trim();
      final username = (widget.userData?['username'] ?? '').toString().toLowerCase().trim();

      Map<String, dynamic>? foundProfile;

      // 1. Check local Hive users
      if (Hive.isBoxOpen('local_users')) {
        final box = Hive.box('local_users');
        for (final val in box.values) {
          if (val is Map) {
            final m = Map<String, dynamic>.from(val);
            final uUid = (m['uid'] ?? m['id'] ?? '').toString();
            final uEmail = (m['email'] ?? '').toString().toLowerCase().trim();
            final uName = (m['username'] ?? m['name'] ?? '').toString().toLowerCase().trim();
            if ((uid.isNotEmpty && uUid == uid) ||
                (email.isNotEmpty && (uEmail == email || uEmail.startsWith('$username@'))) ||
                (username.isNotEmpty && (uName == username || uEmail.startsWith('$username@')))) {
              final r = (m['role'] ?? '').toString().toLowerCase().trim();
              if (r.isNotEmpty && r != 'unknown' && r != 'unassigned') {
                foundProfile = m;
                break;
              }
            }
          }
        }
      }

      // 2. Check local employees database
      if (foundProfile == null && Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        for (final val in empBox.values) {
          if (val is Map) {
            final e = Map<String, dynamic>.from(val);
            final eEmail = (e['email'] ?? '').toString().toLowerCase().trim();
            final eName = (e['name'] ?? e['fullName'] ?? '').toString().toLowerCase().trim();
            final eId = (e['id'] ?? e['employeeId'] ?? '').toString().toLowerCase().trim();
            if ((email.isNotEmpty && eEmail == email) ||
                (username.isNotEmpty && (eName == username || eId == username))) {
              foundProfile = {
                ...e,
                'uid': uid.isNotEmpty ? uid : (e['uid'] ?? eId),
                'role': e['designation'] ?? e['role'] ?? 'staff',
                'branchId': e['branchId'] ?? 'all',
              };
              break;
            }
          }
        }
      }

      // 3. Check Firestore /users collection directly
      if (foundProfile == null && (email.isNotEmpty || username.isNotEmpty)) {
        try {
          if (email.isNotEmpty) {
            final snap = await FirebaseFirestore.instance
                .collection('users')
                .where('email', isEqualTo: email)
                .limit(1)
                .get()
                .timeout(const Duration(seconds: 4));
            if (snap.docs.isNotEmpty) {
              foundProfile = snap.docs.first.data();
            }
          }
          if (foundProfile == null && username.isNotEmpty) {
            final snap = await FirebaseFirestore.instance
                .collection('users')
                .where('usernameLower', isEqualTo: username)
                .limit(1)
                .get()
                .timeout(const Duration(seconds: 4));
            if (snap.docs.isNotEmpty) {
              foundProfile = snap.docs.first.data();
            }
          }
        } catch (_) {}
      }

      if (foundProfile != null) {
        final healed = Map<String, dynamic>.from(widget.userData ?? {})..addAll(foundProfile);
        final effectiveUid = uid.isNotEmpty ? uid : (healed['uid'] ?? healed['id'] ?? '').toString();
        healed['uid'] = effectiveUid;
        healed['status'] = 'active';
        healed['accountStatus'] = 'active';
        healed['isActive'] = true;
        healed['isRevoked'] = false;
        healed['accessRevoked'] = false;
        healed['isCorruptedOrOrphanAuth'] = false;
        healed['isDeleted'] = false;

        await LocalStorageService.saveLocalUser(healed);
        if (effectiveUid.isNotEmpty) {
          try {
            await FirebaseFirestore.instance.collection('users').doc(effectiveUid).set(
              healed,
              SetOptions(merge: true),
            ).timeout(const Duration(seconds: 5));
          } catch (_) {}
        }

        if (mounted) {
          setState(() {
            _accessRestored = true;
            _restoreRequestPending = false;
            _checkingStatus = false;
          });
          _showSnack('Your account details were found and repaired. Going back to the sign-in page…', success: true);
          await Future.delayed(const Duration(seconds: 2));
          if (mounted) {
            Navigator.of(context).pushAndRemoveUntil(
              MaterialPageRoute(builder: (_) => const LoginPage()),
              (route) => false,
            );
          }
          return;
        }
      }
    } catch (e) {
      debugPrint('[AccessRevokedScreen] Auto-repair attempt error: $e');
    }

    if (mounted && !silent) {
      setState(() => _checkingStatus = false);
      _showSnack('Your account details could not be found. Please send a request to the admin.');
    }
  }

  /// Resolve the best display name from userData, trying multiple fields.
  String _resolveDisplayName() {
    final d = widget.userData;
    if (d == null) return 'User';

    for (final key in ['name', 'username', 'userName', 'displayName', 'fullName', 'email']) {
      final val = d[key]?.toString().trim() ?? '';
      if (val.isNotEmpty &&
          val != 'User' &&
          val != 'Employee' &&
          val != '.' &&
          val != 'N/A' &&
          val.toLowerCase() != 'employee') {
        // For email, show just the part before @
        if (key == 'email' && val.contains('@')) return val.split('@').first;
        return val;
      }
    }
    return 'User';
  }

  Future<void> _handleLogout(BuildContext context) async {
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}
    final userKey = (widget.userData?['uid'] ??
            widget.userData?['email'] ??
            widget.userData?['username'] ??
            '')
        .toString();
    if (userKey.isNotEmpty) {
      await OfflineAuthService.clearCredentialsForUser(userKey);
    } else {
      await OfflineAuthService.clearCachedUserData();
    }

    if (context.mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const LoginPage()),
        (route) => false,
      );
    }
  }

  /// Submit request to HQ Manager to restore access.
  /// Does NOT restore directly — only HQ Manager can say "Allow".
  Future<void> _submitRestoreRequest() async {
    final uid = (widget.userData?['uid'] ?? widget.userData?['id'] ?? '').toString();
    final email = (widget.userData?['email'] ?? '').toString();
    final branch = (widget.userData?['branchId'] ?? 'HQ').toString();
    final name = _resolveDisplayName();

    if (uid.isEmpty && email.isEmpty) {
      _showSnack('Unable to identify your account. Please contact the HQ Manager directly.');
      return;
    }

    final reasonCtrl = TextEditingController();

    // Show request confirmation dialog with optional remarks for HQ Manager
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header (offboard_dialog shell)
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
                  child: Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.info.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.mark_email_unread_rounded, color: c.info, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Text('Request Access Back', style: GText.h3(c.textPrimary))),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.pop(ctx, false),
                        icon: Icon(Icons.close_rounded, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Your request will be submitted to the HQ Manager. Your account will only be restored once the HQ Manager approves and clicks "Allow".',
                          style: GText.body2(c.textSecondary).copyWith(height: 1.5),
                        ),
                        const SizedBox(height: 16),
                        TextField(
                          controller: reasonCtrl,
                          maxLines: 2,
                          style: GText.body2(c.textPrimary),
                          decoration: const InputDecoration(
                            labelText: 'Reason / Note for HQ Manager (Optional)',
                            hintText: 'e.g. My account was revoked by mistake during shift...',
                            alignLabelWithHint: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Footer
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      FilledButton.icon(
                        onPressed: () => Navigator.pop(ctx, true),
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: const Text('Submit Request'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (confirm != true || !mounted) return;

    final note = reasonCtrl.text.trim();
    setState(() => _submittingRequest = true);

    try {
      final nowIso = DateTime.now().toIso8601String();
      final requestData = <String, dynamic>{
        'restoreRequested': true,
        'restoreRequestStatus': 'pending',
        'restoreRequestedAt': nowIso,
        'restoreRequestReason': note.isNotEmpty ? note : 'User requested access restoration',
        'restoreRequestBranch': branch,
        'updatedAt': nowIso,
      };

      // 1. Save pending status locally
      for (final boxName in ['local_users', LocalStorageService.usersBox]) {
        try {
          if (Hive.isBoxOpen(boxName)) {
            final box = Hive.box(boxName);
            for (final key in [uid, email]) {
              if (key.isEmpty) continue;
              final raw = box.get(key);
              if (raw is Map) {
                final updated = Map<String, dynamic>.from(raw);
                updated.addAll(requestData);
                await box.put(key, updated);
              }
            }
            // Scan by uid
            for (final k in box.keys) {
              final val = box.get(k);
              if (val is Map) {
                final valUid = (val['uid'] ?? val['id'] ?? '').toString();
                if (valUid == uid && uid.isNotEmpty) {
                  final updated = Map<String, dynamic>.from(val);
                  updated.addAll(requestData);
                  await box.put(k, updated);
                }
              }
            }
            await box.flush();
          }
        } catch (_) {}
      }

      // 2. Save in app_settings cached user data
      try {
        if (Hive.isBoxOpen('app_settings')) {
          final box = Hive.box('app_settings');
          for (final settingsKey in ['user_data', 'currentUser']) {
            final raw = box.get(settingsKey);
            if (raw is Map) {
              final updated = Map<String, dynamic>.from(raw);
              updated.addAll(requestData);
              await box.put(settingsKey, updated);
            }
          }
          await box.flush();
        }
      } catch (_) {}

      // 3. Dispatch Notification locally and in Firestore for HQ Manager
      final notifId = 'restore_req_${uid.isNotEmpty ? uid : email.replaceAll('@', '_')}_${DateTime.now().millisecondsSinceEpoch}';
      final notifDoc = {
        'id': notifId,
        'title': '🔐 Access Restore Request: $name',
        'message': '$name ($branch) requested access restoration: "${note.isNotEmpty ? note : 'No remarks provided'}". Please review in User Management.',
        'category': 'access_restore_request',
        'type': 'access_restore_request',
        'targetRole': 'hq manager',
        'targetRoles': ['hq manager', 'admin', 'chairman', 'super admin', 'global admin'],
        'targetScreen': 'users',
        'branchId': branch,
        'targetUserId': uid,
        'userId': uid,
        'email': email,
        'requesterName': name,
        'reason': note,
        'seen': false,
        'timestamp': nowIso,
      };

      try {
        if (Hive.isBoxOpen(LocalStorageService.notificationsBox)) {
          final nBox = Hive.box(LocalStorageService.notificationsBox);
          await nBox.put(notifId, LocalStorageService.sanitize(notifDoc));
        }
      } catch (_) {}

      // 4. Update Firestore user document & create request notification
      if (uid.isNotEmpty) {
        try {
          await FirebaseFirestore.instance.collection('users').doc(uid).set({
            'restoreRequested': true,
            'restoreRequestStatus': 'pending',
            'restoreRequestedAt': FieldValue.serverTimestamp(),
            'restoreRequestReason': note,
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 4));
        } catch (_) {}

        if (branch.isNotEmpty && branch != 'all' && branch != 'global') {
          try {
            await CloudDb.instance
                .collection('branches')
                .doc(branch)
                .collection('users')
                .doc(uid)
                .set({
              'restoreRequested': true,
              'restoreRequestStatus': 'pending',
              'restoreRequestedAt': FieldValue.serverTimestamp(),
              'restoreRequestReason': note,
            }, SetOptions(merge: true)).timeout(const Duration(seconds: 3));
          } catch (_) {}
        }

        if (branch.isNotEmpty && branch != 'all' && branch != 'global') {
          try {
            await CloudDb.instance
                .collection('branches')
                .doc(branch)
                .collection('notifications')
                .doc(notifId)
                .set(
                  LocalStorageService.sanitize(notifDoc),
                  SetOptions(merge: true),
                )
                .timeout(const Duration(seconds: 3));
          } catch (_) {}
        }
      }

      // 5. Enqueue offline sync
      try {
        await LocalStorageService.enqueueSync({
          'type': 'access_restore_request',
          'userId': uid,
          'email': email,
          'name': name,
          'branchId': branch,
          'reason': note,
          'requestedAt': nowIso,
        });
      } catch (_) {}

      if (mounted) {
        setState(() {
          _submittingRequest = false;
          _restoreRequestPending = true;
          _requestedAt = nowIso;
          _requestReason = note;
        });
        _showSnack('Request sent to the HQ Manager. You will get access back once it is approved.', success: true);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _submittingRequest = false);
        _showSnack('Failed to submit request: $e. Please contact the HQ Manager.');
      }
    }
  }

  /// Check if HQ Manager has approved the restore request.
  Future<void> _checkRequestStatus() async {
    final uid = (widget.userData?['uid'] ?? widget.userData?['id'] ?? '').toString();
    if (uid.isEmpty) {
      _showSnack('Unable to check account status.');
      return;
    }

    setState(() => _checkingStatus = true);

    try {
      bool isNowActive = false;

      // 1. Check Firestore
      try {
        final doc = await FirebaseFirestore.instance
            .collection('users')
            .doc(uid)
            .get()
            .timeout(const Duration(seconds: 4));
        if (doc.exists && doc.data() != null) {
          final data = doc.data()!;
          final status = (data['status'] ?? data['accountStatus'] ?? '').toString().toLowerCase().trim();
          final isActive = data['isActive'] == true;
          final isRevoked = data['isRevoked'] == true || data['accessRevoked'] == true;
          final reqStatus = (data['restoreRequestStatus'] ?? '').toString().toLowerCase().trim();

          if ((status == 'active' || isActive) && !isRevoked) {
            isNowActive = true;
          } else if (reqStatus == 'rejected' || reqStatus == 'denied') {
            if (mounted) {
              setState(() {
                _restoreRequestPending = false;
              });
              _showSnack('Your restore request was declined by the HQ Manager.');
              return;
            }
          }
        }
      } catch (_) {}

      // 2. Check local Hive
      if (!isNowActive && Hive.isBoxOpen('local_users')) {
        final box = Hive.box('local_users');
        final raw = box.get(uid);
        if (raw is Map) {
          final s = (raw['status'] ?? '').toString().toLowerCase().trim();
          final isRev = raw['isRevoked'] == true || raw['accessRevoked'] == true;
          if (s == 'active' && !isRev) {
            isNowActive = true;
          }
        }
      }

      if (mounted) {
        setState(() => _checkingStatus = false);
        if (isNowActive) {
          final restoredUserData = Map<String, dynamic>.from(widget.userData ?? {});
          restoredUserData['status'] = 'active';
          restoredUserData['accountStatus'] = 'active';
          restoredUserData['isActive'] = true;
          restoredUserData['isRevoked'] = false;
          restoredUserData['accessRevoked'] = false;
          restoredUserData['restoreRequested'] = false;
          restoredUserData['restoreRequestStatus'] = 'approved';
          await LocalStorageService.saveLocalUser(restoredUserData);

          setState(() => _accessRestored = true);
          _showSnack('Your access was approved. Going back to the sign-in page…', success: true);
          await Future.delayed(const Duration(seconds: 2));
          if (!mounted || !context.mounted) return;
          try {
            await FirebaseAuth.instance.signOut();
          } catch (_) {}
          if (!context.mounted) return;
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const LoginPage()),
            (route) => false,
          );
        } else {
          _showSnack('Your request is still waiting for the HQ Manager to approve it.');
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _checkingStatus = false);
        _showSnack('Could not check right now. Please check the internet and try again.');
      }
    }
  }

  void _showSnack(String msg, {bool success = false}) {
    if (!mounted) return;
    AppToast.showSnackBar(context, 
      SnackBar(
        content: Text(msg),
        backgroundColor: success ? context.comfort.success : context.comfort.danger,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  // ── Display helpers (read what the record already holds; nothing invented) ────

  /// A stored date (ISO text, Firestore Timestamp, millis or DateTime) as dd-mm-yyyy, hh:mm.
  static String? _fmtWhen(dynamic v) {
    DateTime? d;
    if (v is DateTime) {
      d = v;
    } else if (v is Timestamp) {
      d = v.toDate();
    } else if (v is int) {
      d = DateTime.fromMillisecondsSinceEpoch(v);
    } else if (v is String && v.trim().isNotEmpty) {
      d = DateTime.tryParse(v.trim());
    }
    if (d == null) return null;
    return DateFormat('dd-MM-yyyy, hh:mm a').format(d.toLocal());
  }

  String? _field(List<String> keys) {
    final d = widget.userData;
    if (d == null) return null;
    for (final k in keys) {
      final v = d[k]?.toString().trim() ?? '';
      if (v.isNotEmpty && v.toLowerCase() != 'null') return v;
    }
    return null;
  }

  /// Raw branch id of the account ('' when none).
  String get _branchId => (widget.userData?['branchId'] ?? '').toString().trim();

  /// Branch name for people ("Gujrat"), or "Head office (HQ)" for all / hq / none.
  String _branchName() {
    final id = BranchDirectory.canonical(_branchId);
    if (id == null) return 'Head office (HQ)';
    for (final b in BranchDirectory.list()) {
      if (b['id'] == id) return b['name'] ?? id;
    }
    return id;
  }

  /// Helpline numbers: HQ first, then the branch's own (Branches management › Helpline).
  List<String> _helplines() {
    try {
      return branchPhonesFor(BranchDirectory.canonical(_branchId) ?? '').take(4).toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final name = _resolveDisplayName();
    final login = widget.userData?['email']?.toString() ?? widget.userData?['username']?.toString() ?? '';
    final rawStatus = (widget.reason ?? widget.userData?['status'] ?? 'revoked').toString().toLowerCase().trim();
    final isDeleted = rawStatus == 'deleted' || widget.userData?['isDeleted'] == true;
    final isCorrupted = rawStatus == 'corrupted' || widget.userData?['isCorruptedOrOrphanAuth'] == true;

    final title = isCorrupted ? 'Account details missing' : (isDeleted ? 'Account deleted' : 'Access revoked');
    final subtitle = isCorrupted
        ? 'You signed in, but your account details could not be found.'
        : (isDeleted
            ? 'This account was removed by an administrator.'
            : 'You cannot use the GMWF app with this account right now.');
    final statusLabel = isCorrupted ? 'Details missing' : (isDeleted ? 'Deleted' : 'Revoked');
    final tileIcon = isCorrupted ? GIcons.warning : (isDeleted ? GIcons.delete : GIcons.noAccess);
    final tone = isCorrupted ? c.warning : c.danger;

    // What happened: only what the record has.
    final why = isDeleted ? null : _field(['revocationReason']);
    final by = _field(isDeleted ? ['deletedBy'] : ['revokedByName', 'revokedBy']);
    final when = _fmtWhen(widget.userData?[isDeleted ? 'deletedAt' : 'revokedAt']);
    final phones = _helplines();

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: LayoutBuilder(builder: (context, box) {
          final wide = box.maxWidth >= 860;
          final pad = wide ? Gsp.sp8 : Gsp.sp4;

          final facts = _factsCard(
            name: name,
            login: login,
            statusLabel: statusLabel,
            tone: tone,
          );

          final header = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _iconTile(tileIcon, tone),
              const SizedBox(height: Gsp.sp4),
              Text(title, style: GText.h2(c.textPrimary)),
              const SizedBox(height: Gsp.sp1),
              Text(subtitle, style: GText.body2(c.textSecondary).copyWith(height: 1.45)),
              if (!isCorrupted && !isDeleted) ...[
                const SizedBox(height: Gsp.sp2),
                Text('Thank you for your services.',
                    style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic)),
              ],
            ],
          );

          final leftPanel = Padding(
            padding: const EdgeInsets.all(Gsp.sp6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [header, const SizedBox(height: Gsp.sp5), facts],
            ),
          );

          final rightPanel = Padding(
            padding: const EdgeInsets.all(Gsp.sp6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _sectionTitle(GIcons.info, 'What happened'),
                const SizedBox(height: Gsp.sp2),
                _whatHappened(isCorrupted: isCorrupted, isDeleted: isDeleted, why: why, by: by, when: when),
                if (_restoreRequestPending && !_accessRestored) ...[
                  const SizedBox(height: Gsp.sp4),
                  _pendingNotice(),
                ],
                if (_accessRestored) ...[
                  const SizedBox(height: Gsp.sp4),
                  _notice(
                    tone: c.success,
                    icon: GIcons.checkCircle,
                    child: Text('Access approved — going back to the sign-in page…', style: GText.body2Bold(c.success)),
                  ),
                ],
                const SizedBox(height: Gsp.sp5),
                _sectionTitle(GIcons.checklist, 'What you can do'),
                const SizedBox(height: Gsp.sp2),
                ..._nextSteps(isCorrupted: isCorrupted, isDeleted: isDeleted),
                if (phones.isNotEmpty) ...[
                  const SizedBox(height: Gsp.sp3),
                  _helplineBox(phones),
                ],
                const SizedBox(height: Gsp.sp5),
                ..._actions(isCorrupted: isCorrupted, isDeleted: isDeleted),
              ],
            ),
          );

          final card = Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.border),
              boxShadow: [
                BoxShadow(color: c.textPrimary.withValues(alpha: 0.05), blurRadius: 24, offset: const Offset(0, 8)),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: wide
                ? IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(width: 360, color: c.surfaceSunken, child: leftPanel),
                        VerticalDivider(width: 1, thickness: 1, color: c.border),
                        Expanded(child: rightPanel),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(color: c.surfaceSunken, child: leftPanel),
                      Divider(height: 1, thickness: 1, color: c.border),
                      rightPanel,
                    ],
                  ),
          );

          return SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: pad, vertical: pad),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: (box.maxHeight - pad * 2).clamp(0, double.infinity)),
              child: Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: wide ? 960 : 540),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _brandRow(),
                      const SizedBox(height: Gsp.sp4),
                      card,
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  // ── Pieces ────────────────────────────────────────────────────────────────

  Widget _brandRow() {
    final c = context.comfort;
    return Row(
      children: [
        const GLogo(GBrand.gmwf, size: 36),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Gulzar Madina Welfare', style: GText.body1Bold(c.textPrimary), overflow: TextOverflow.ellipsis),
              Text('Account access', style: GText.caption(c.textSecondary)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _iconTile(IconData icon, Color tone) {
    return Container(
      width: 72,
      height: 72,
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tone.withValues(alpha: 0.25)),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(icon, color: tone, size: 34),
          PositionedDirectional(
            end: 6,
            bottom: 6,
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: context.comfort.surface,
                shape: BoxShape.circle,
                border: Border.all(color: tone.withValues(alpha: 0.35)),
              ),
              child: Icon(GIcons.lock, color: tone, size: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(IconData icon, String text) {
    final c = context.comfort;
    return Row(
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, size: 16, color: c.brand),
        ),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: Text(text, style: GText.body1Bold(c.textPrimary))),
      ],
    );
  }

  Widget _notice({required Color tone, required IconData icon, required Widget child}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tone.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: tone, size: 18),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: child),
          ],
        ),
      );

  Widget _whatHappened({
    required bool isCorrupted,
    required bool isDeleted,
    required String? why,
    required String? by,
    required String? when,
  }) {
    final c = context.comfort;
    final text = isCorrupted
        ? 'Your sign-in exists, but this PC and the cloud have no account details for it (or they are damaged).'
        : (isDeleted
            ? 'An administrator deleted this account. It can no longer open the app.'
            : 'An administrator turned off this account\'s access to the app.');
    final lines = <Widget>[
      Text(text, style: GText.body2(c.textSecondary).copyWith(height: 1.45)),
      if (why != null) ...[
        const SizedBox(height: Gsp.sp2),
        _labelValue('Reason', why),
      ],
      if (by != null) ...[
        const SizedBox(height: Gsp.sp1),
        _labelValue('By', by),
      ],
      if (when != null) ...[
        const SizedBox(height: Gsp.sp1),
        _labelValue('When', when),
      ],
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: lines);
  }

  Widget _labelValue(String label, String value) {
    final c = context.comfort;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 64, child: Text(label, style: GText.caption(c.textMuted))),
        Expanded(child: Text(value, style: GText.body2Bold(c.textPrimary))),
      ],
    );
  }

  Widget _pendingNotice() {
    final c = context.comfort;
    final sent = _requestedAt == null ? null : _fmtWhen(_requestedAt);
    return _notice(
      tone: c.warning,
      icon: GIcons.waiting,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Your request is waiting for approval', style: GText.body2Bold(c.textPrimary)),
          const SizedBox(height: Gsp.sp1),
          Text(
            'The HQ Manager has your request. Your access comes back as soon as they press "Allow". Press "Check again" to see if it is done.',
            style: GText.caption(c.textSecondary).copyWith(height: 1.4),
          ),
          if (sent != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text('Sent: $sent', style: GText.caption(c.textMuted)),
          ],
          if (_requestReason != null && _requestReason!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text('Your note: "$_requestReason"', style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic)),
          ],
        ],
      ),
    );
  }

  List<Widget> _nextSteps({required bool isCorrupted, required bool isDeleted}) {
    final steps = isCorrupted
        ? const [
            'Press "Repair my account". The app looks for your details on this PC and in the cloud.',
            'If that does not work, send a request to the admin, or call your branch manager or HQ.',
          ]
        : (isDeleted
            ? const [
                'Only an administrator can bring back a deleted account.',
                'Call your branch manager or HQ, or send them a request below.',
              ]
            : (_restoreRequestPending
                ? const [
                    'Wait for the HQ Manager to approve your request, then press "Check again".',
                    'If it is urgent, call your branch manager or HQ.',
                  ]
                : const [
                    'If you think this is a mistake, press "Ask to get access back". The HQ Manager decides.',
                    'You can also call your branch manager or HQ.',
                  ]));
    final c = context.comfort;
    return [
      for (final (i, s) in steps.indexed)
        Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.surfaceSunken, shape: BoxShape.circle, border: Border.all(color: c.border)),
                child: Text('${i + 1}', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: Text(s, style: GText.body2(c.textSecondary).copyWith(height: 1.45))),
            ],
          ),
        ),
    ];
  }

  Widget _helplineBox(List<String> phones) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(GIcons.phone, size: 18, color: c.brand),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(BranchDirectory.canonical(_branchId) == null ? 'Helpline — HQ' : 'Helpline — HQ and ${_branchName()}',
                    style: GText.caption(c.textMuted)),
                const SizedBox(height: 2),
                Wrap(
                  spacing: Gsp.sp3,
                  runSpacing: 2,
                  children: [
                    for (final p in phones)
                      Text(p, textDirection: ui.TextDirection.ltr, style: GText.body2Bold(c.textPrimary)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _actions({required bool isCorrupted, required bool isDeleted}) {
    final c = context.comfort;
    Widget spinner(Color color) => SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        );
    const tall = Size.fromHeight(46);
    final out = <Widget>[];
    if (!_accessRestored) {
      if (_restoreRequestPending) {
        out.add(FilledButton.icon(
          onPressed: _checkingStatus ? null : _checkRequestStatus,
          icon: _checkingStatus ? spinner(c.onBrand) : const Icon(GIcons.refresh, size: 18),
          label: Text(_checkingStatus ? 'Checking…' : 'Check again'),
          style: FilledButton.styleFrom(minimumSize: tall),
        ));
      } else {
        if (isCorrupted) {
          out.add(FilledButton.icon(
            onPressed: _checkingStatus ? null : () => _attemptAutoRepair(silent: false),
            icon: _checkingStatus ? spinner(c.onBrand) : const Icon(GIcons.maintenance, size: 18),
            label: Text(_checkingStatus ? 'Looking for your details…' : 'Repair my account'),
            style: FilledButton.styleFrom(minimumSize: tall),
          ));
          out.add(const SizedBox(height: Gsp.sp2));
          out.add(OutlinedButton.icon(
            onPressed: _submittingRequest ? null : _submitRestoreRequest,
            icon: _submittingRequest ? spinner(c.brand) : const Icon(GIcons.send, size: 18),
            label: Text(_submittingRequest ? 'Sending…' : 'Send a request to the admin'),
            style: OutlinedButton.styleFrom(minimumSize: tall),
          ));
        } else {
          out.add(FilledButton.icon(
            onPressed: _submittingRequest ? null : _submitRestoreRequest,
            icon: _submittingRequest ? spinner(c.onBrand) : const Icon(GIcons.send, size: 18),
            label: Text(_submittingRequest
                ? 'Sending…'
                : (isDeleted ? 'Send a request to the admin' : 'Ask to get access back')),
            style: FilledButton.styleFrom(minimumSize: tall),
          ));
        }
      }
      out.add(const SizedBox(height: Gsp.sp2));
    }
    out.add(OutlinedButton.icon(
      onPressed: () => _handleLogout(context),
      icon: const Icon(GIcons.logout, size: 18),
      label: const Text('Sign out'),
      style: OutlinedButton.styleFrom(
        minimumSize: tall,
        foregroundColor: c.danger,
        side: BorderSide(color: c.danger.withValues(alpha: 0.6)),
      ),
    ));
    return out;
  }

  Widget _factsCard({
    required String name,
    required String login,
    required String statusLabel,
    required Color tone,
  }) {
    final c = context.comfort;
    final rows = <Widget>[
      _factRow('Name', Text(name, style: GText.body2Bold(c.textPrimary), overflow: TextOverflow.ellipsis), first: true),
      if (login.isNotEmpty && login != name)
        _factRow('Sign-in', Text(login, style: GText.body2Bold(c.textPrimary), overflow: TextOverflow.ellipsis)),
      _factRow('Branch', Text(_branchName(), style: GText.body2Bold(c.textPrimary), overflow: TextOverflow.ellipsis)),
      _factRow('Status', _pill(statusLabel, tone)),
      if (_restoreRequestPending && !_accessRestored) _factRow('Request', _pill('Waiting for HQ', c.warning)),
    ];
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: rows),
    );
  }

  Widget _pill(String text, Color tone) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
        child: Text(text, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
      );

  Widget _factRow(String label, Widget value, {bool first = false}) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
      child: Row(
        children: [
          SizedBox(width: 72, child: Text(label, style: GText.caption(c.textMuted))),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: Align(alignment: AlignmentDirectional.centerEnd, child: value)),
        ],
      ),
    );
  }
}
