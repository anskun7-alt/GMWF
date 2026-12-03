// lib/pages/access_revoked_screen.dart
import 'package:gmwf/services/cloud/cloud_db.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/decorative_image.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GDecor, GDecorativeImage;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../services/offline_auth_service.dart';
import '../services/local_storage_service.dart';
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

class _AccessRevokedScreenState extends State<AccessRevokedScreen>
    with SingleTickerProviderStateMixin {
  bool _submittingRequest = false;
  bool _checkingStatus = false;
  bool _restoreRequestPending = false;
  bool _accessRestored = false;
  String? _requestedAt;
  String? _requestReason;
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    // Eye comfort: no endless pulse.
    if (GDecor.reduceMotion) {
      _pulseCtrl.value = 1.0;
    } else {
      _pulseCtrl.repeat(reverse: true);
    }
    _pulseAnim = Tween<double>(begin: 0.85, end: 1.0).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );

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
            _showSnack('🎉 Your access is active! Returning to login...', success: true);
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
          _showSnack('🎉 Profile verified & restored! Returning to login...', success: true);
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
      _showSnack('Could not automatically resolve your profile. Please submit a request to admin.');
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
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
        _showSnack('✅ Request submitted to HQ Manager. Awaiting approval.', success: true);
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
          _showSnack('🎉 Your access has been approved and restored! Logging in...', success: true);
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
          _showSnack('⏳ Request is still pending approval from the HQ Manager.');
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => _checkingStatus = false);
        _showSnack('Could not verify status. Please check your connection.');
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

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final name = _resolveDisplayName();
    final email = widget.userData?['email']?.toString() ??
        widget.userData?['username']?.toString() ??
        '';
    final branch = widget.userData?['branchId'] ?? 'HQ';
    final rawStatus = (widget.reason ?? widget.userData?['status'] ?? 'revoked').toString().toLowerCase().trim();
    final isDeleted = rawStatus == 'deleted' || widget.userData?['isDeleted'] == true;
    final isCorrupted = rawStatus == 'corrupted' || widget.userData?['isCorruptedOrOrphanAuth'] == true;
    final status = isDeleted ? 'DELETED' : (isCorrupted ? 'PROFILE MISSING' : rawStatus.toUpperCase());

    Widget spinner(Color color) => SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2, color: color),
        );

    // A slim bordered notice (tone at 10 % + tone border), the ERP banner style.
    Widget notice({required Color tone, required IconData icon, required Widget child}) => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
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

    return Scaffold(
      backgroundColor: c.background,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 480),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Header: icon + title + one-line subtitle ─────────────────
                Container(
                  color: c.surfaceSunken,
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
                  child: Row(
                    children: [
                      AnimatedBuilder(
                        animation: _pulseAnim,
                        builder: (_, child) => Transform.scale(
                          scale: _pulseAnim.value,
                          child: child,
                        ),
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: c.danger.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(
                            isCorrupted
                                ? Icons.warning_amber_rounded
                                : (isDeleted ? Icons.delete_forever_rounded : Icons.no_accounts_rounded),
                            color: c.danger,
                            size: 24,
                          ),
                        ),
                      ),
                      const SizedBox(width: Gsp.sp3),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isCorrupted
                                  ? 'Account Profile Missing'
                                  : (isDeleted ? 'Account Deleted' : 'Access Revoked'),
                              style: GText.h2(c.textPrimary),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isCorrupted
                                  ? 'Authentication exists, but account data is not found or corrupted'
                                  : (isDeleted
                                      ? 'This account has been permanently deleted'
                                      : 'Thank you for your services'),
                              style: GText.caption(isCorrupted || isDeleted ? c.danger : c.textSecondary).copyWith(
                                fontWeight: FontWeight.w600,
                                fontStyle: (isCorrupted || isDeleted) ? FontStyle.normal : FontStyle.italic,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.border),

                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Revocation message or pending request notice
                      if (_restoreRequestPending && !_accessRestored)
                        notice(
                          tone: c.warning,
                          icon: Icons.hourglass_top_rounded,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Restore Request Pending Approval', style: GText.body2Bold(c.textPrimary)),
                              const SizedBox(height: 4),
                              Text(
                                'Your restoration request has been forwarded to the HQ Manager. Your account will automatically be restored once the HQ Manager reviews and clicks "Allow".',
                                style: GText.caption(c.textSecondary).copyWith(height: 1.4),
                              ),
                              if (_requestedAt != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  'Submitted: ${DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.tryParse(_requestedAt!)?.toLocal() ?? DateTime.now())}',
                                  style: GText.caption(c.textMuted),
                                ),
                              ],
                              if (_requestReason != null && _requestReason!.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  'Reason: "$_requestReason"',
                                  style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic),
                                ),
                              ],
                            ],
                          ),
                        )
                      else
                        notice(
                          tone: c.danger,
                          icon: Icons.info_outline_rounded,
                          child: Text(
                            isCorrupted
                                ? 'Your login credentials exist, but your account profile is missing or corrupted. Please contact your system administrator to restore or re-register your profile.'
                                : (isDeleted
                                    ? 'This account was deleted by an administrator. You can no longer access this application with these credentials. Please contact your system administrator.'
                                    : 'Your app access has been revoked. If you believe this is a mistake, request the HQ Manager to restore your account.'),
                            style: GText.body2(c.textSecondary).copyWith(height: 1.4),
                          ),
                        ),
                      const SizedBox(height: Gsp.sp4),

                      // Account facts (dense bordered rows)
                      Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          children: [
                            _buildDetailRow('Account Name', name, first: true),
                            if (email.isNotEmpty) _buildDetailRow('Email / Username', email),
                            _buildDetailRow('Branch', branch.toString()),
                            _buildDetailRow('Account Status', status, isBadge: true),
                            if (_restoreRequestPending)
                              _buildDetailRow('Restore Request', 'PENDING HQ APPROVAL', isWarningBadge: true),
                          ],
                        ),
                      ),
                      const SizedBox(height: Gsp.sp5),

                      // ── ACTIONS: Restore Request / Check Status ──────────────────
                      if (!_accessRestored) ...[
                        if (_restoreRequestPending) ...[
                          // Check Status Button (checks if HQ Manager has approved)
                          FilledButton.icon(
                            onPressed: _checkingStatus ? null : _checkRequestStatus,
                            icon: _checkingStatus ? spinner(c.onBrand) : const Icon(Icons.refresh_rounded, size: 18),
                            label: Text(
                              _checkingStatus ? 'Checking Approval Status...' : 'Check Status / Refresh',
                            ),
                            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                          ),
                        ] else ...[
                          if (isCorrupted) ...[
                            FilledButton.icon(
                              onPressed: _checkingStatus ? null : () => _attemptAutoRepair(silent: false),
                              icon: _checkingStatus ? spinner(c.onBrand) : const Icon(Icons.auto_fix_high_rounded, size: 18),
                              label: Text(
                                _checkingStatus ? 'Checking & Repairing...' : 'Auto-Repair & Sync Account',
                              ),
                              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                            ),
                            const SizedBox(height: Gsp.sp2),
                          ],
                          // Submit Request to HQ Manager (secondary when Auto-Repair is the main action)
                          if (isCorrupted)
                            OutlinedButton.icon(
                              onPressed: _submittingRequest ? null : _submitRestoreRequest,
                              icon: _submittingRequest
                                  ? spinner(c.brand)
                                  : const Icon(Icons.mark_email_unread_rounded, size: 18),
                              label: Text(
                                _submittingRequest ? 'Submitting Request...' : 'Contact Admin / Submit Inquiry',
                              ),
                              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                            )
                          else
                            FilledButton.icon(
                              onPressed: _submittingRequest ? null : _submitRestoreRequest,
                              icon: _submittingRequest
                                  ? spinner(c.onBrand)
                                  : const Icon(Icons.mark_email_unread_rounded, size: 18),
                              label: Text(
                                _submittingRequest
                                    ? 'Submitting Request...'
                                    : (isDeleted
                                        ? 'Contact Admin / Submit Inquiry'
                                        : 'Think this is a mistake? Request Access Back'),
                              ),
                              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                            ),
                        ],
                      ],
                      if (_accessRestored)
                        notice(
                          tone: c.success,
                          icon: Icons.check_circle_rounded,
                          child: Text('Access Approved! Restarting...', style: GText.body2Bold(c.success)),
                        ),
                      const SizedBox(height: Gsp.sp2),

                      // Logout Button
                      OutlinedButton.icon(
                        onPressed: () => _handleLogout(context),
                        icon: const Icon(Icons.logout_rounded, size: 18),
                        label: const Text('Back to Login'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(44),
                          foregroundColor: c.danger,
                          side: BorderSide(color: c.danger.withValues(alpha: 0.6)),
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

  Widget _buildDetailRow(String label, String value,
      {bool isBadge = false, bool isWarningBadge = false, bool first = false}) {
    final c = context.comfort;
    Widget pill(Color tone) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(value, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700)),
        );
    return Container(
      decoration: BoxDecoration(border: first ? null : Border(top: BorderSide(color: c.border))),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2 + 2),
      child: Row(
        children: [
          SizedBox(width: 130, child: Text(label, style: GText.caption(c.textMuted))),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: isWarningBadge
                  ? pill(c.warning)
                  : isBadge
                      ? pill(c.danger)
                      : Text(
                          value,
                          style: GText.body2Bold(c.textPrimary),
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                        ),
            ),
          ),
        ],
      ),
    );
  }
}
