// lib/pages/user_detail_screen.dart — Role-Theme Aware

import 'package:gmwf/services/branch_records.dart';
import 'package:gmwf/utils/debounced_box_listenable.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:flutter/services.dart';
import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import 'package:image_picker/image_picker.dart';
import 'dart:io';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../services/local_storage_service.dart';
import '../services/offline_auth_service.dart';
import '../services/branch_create_permission.dart';
import '../services/auth_service.dart';
import '../services/finance_local_storage.dart';
import '../services/image_upload_service.dart';
import '../services/zkteco_network_service.dart';
import '../theme/role_theme_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/device_badge_widget.dart';
import '../utils/formatters.dart';
import '../services/camp_session_service.dart';
import '../services/auto_update_service.dart';
import '../services/staff_patient_link_service.dart';
import '../services/sync_service.dart';
import '../services/device_info_service.dart';
import '../realtime/realtime_manager.dart';
import 'home/home_module_host.dart';

class UserDetailScreen extends StatefulWidget {
  final String userId;
  final String branchId;
  final bool isOnline;
  final Box localBox;
  final String? currentUserRole;

  const UserDetailScreen({
    super.key,
    required this.userId,
    required this.branchId,
    this.isOnline = true,
    required this.localBox,
    this.currentUserRole,
  });

  @override
  State<UserDetailScreen> createState() => _UserDetailScreenState();
}

class _UserDetailScreenState extends State<UserDetailScreen>
    with SingleTickerProviderStateMixin {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  Future<void> _updateFirebaseAuthUser(String email, String password, {String? newEmail, String? newPassword, String? newDisplayName}) async {
    final cleanEmail = email.trim();
    final cleanPass = password.trim();
    if (cleanEmail.isEmpty) return;

    FirebaseApp? secondaryApp;
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      final isSelf = currentUser != null &&
          (currentUser.email?.toLowerCase() == cleanEmail.toLowerCase() || currentUser.uid == widget.userId);

      if (isSelf) {
        if (cleanPass.isNotEmpty) {
          try {
            final cred = EmailAuthProvider.credential(
              email: currentUser.email ?? cleanEmail,
              password: cleanPass,
            );
            await currentUser.reauthenticateWithCredential(cred).timeout(const Duration(seconds: 3));
          } catch (reauthErr) {
            debugPrint('[UserDetailScreen] Reauthentication skipped/failed: $reauthErr');
          }
        }
        if (newEmail != null && newEmail.isNotEmpty && newEmail.toLowerCase() != cleanEmail.toLowerCase()) {
          await currentUser.verifyBeforeUpdateEmail(newEmail).timeout(const Duration(seconds: 3)).catchError((_) {});
        }
        if (newPassword != null && newPassword.isNotEmpty && newPassword != cleanPass) {
          await currentUser.updatePassword(newPassword).timeout(const Duration(seconds: 3)).catchError((_) {});
          await OfflineAuthService.updateCachedPassword(newPassword, usernameOrEmail: currentUser.email ?? cleanEmail);
        }
        if (newDisplayName != null && newDisplayName.isNotEmpty) {
          await currentUser.updateDisplayName(newDisplayName).timeout(const Duration(seconds: 3)).catchError((_) {});
        }
        return;
      }

      final appName = 'TempAuthApp_${DateTime.now().millisecondsSinceEpoch}';
      secondaryApp = await Firebase.initializeApp(
        name: appName,
        options: Firebase.app().options,
      ).timeout(const Duration(seconds: 3));
      final secondaryAuth = FirebaseAuth.instanceFor(app: secondaryApp);
      UserCredential? creds;
      if (cleanPass.isNotEmpty) {
        try {
          creds = await secondaryAuth.signInWithEmailAndPassword(
            email: cleanEmail,
            password: cleanPass,
          ).timeout(const Duration(seconds: 2));
        } catch (_) {}
      }

      if (creds == null || creds.user == null) {
        try {
          final createPw = (newPassword != null && newPassword.length >= 6)
              ? newPassword
              : (cleanPass.length >= 6 ? cleanPass : '123456');
          creds = await secondaryAuth.createUserWithEmailAndPassword(
            email: cleanEmail,
            password: createPw,
          ).timeout(const Duration(seconds: 3));
        } catch (_) {}
      }

      final user = creds?.user;
      if (user != null) {
        if (newEmail != null && newEmail.isNotEmpty && newEmail.toLowerCase() != cleanEmail.toLowerCase()) {
          await user.verifyBeforeUpdateEmail(newEmail).timeout(const Duration(seconds: 2)).catchError((_) {});
        }
        if (newPassword != null && newPassword.isNotEmpty) {
          final authPw = newPassword.length >= 6 ? newPassword : '${newPassword}33';
          await user.updatePassword(authPw).timeout(const Duration(seconds: 2)).catchError((_) {});
          await OfflineAuthService.updateCachedPassword(newPassword, usernameOrEmail: cleanEmail);
        }
        if (newDisplayName != null && newDisplayName.isNotEmpty) {
          await user.updateDisplayName(newDisplayName).timeout(const Duration(seconds: 2)).catchError((_) {});
        }
      }
    } catch (e) {
      debugPrint('[UserDetailScreen] Firebase Auth update bypassed/safe-handled: $e');
    } finally {
      if (secondaryApp != null) {
        try {
          await secondaryApp.delete().timeout(const Duration(seconds: 1));
        } catch (_) {}
      }
    }
  }

  final TextEditingController _usernameController =
      TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _degreeController = TextEditingController();
  final TextEditingController _identificationController =
      TextEditingController();
  final TextEditingController _addressController =
      TextEditingController();
  final TextEditingController _bankNameController =
      TextEditingController();
  final TextEditingController _bankAccountController =
      TextEditingController();

  String? _selectedRole;
  String? _selectedStatus;
  XFile? _profileFile, _idFile, _degreeFile;
  String? branchName;

  late AnimationController _animController;
  late Animation<double> _fadeAnim;

  Map<String, dynamic>? _remoteUserData;
  bool _isLoadingRemote = true;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 500));
    _fadeAnim =
        CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _animController.forward();
    _fetchBranchName();
    _fetchUserDataFromFirestore();
  }

  Future<void> _fetchUserDataFromFirestore() async {
    if (widget.userId.trim().isEmpty) {
      if (mounted) setState(() => _isLoadingRemote = false);
      return;
    }
    try {
      Map<String, dynamic>? found;

      // 1. Check branch sub-collection
      if (widget.branchId.isNotEmpty && widget.branchId != 'all' && widget.branchId != 'global') {
        final bDoc = await _firestore
            .collection('branches')
            .doc(widget.branchId)
            .collection('users')
            .doc(widget.userId)
            .get();
        if (bDoc.exists && bDoc.data() != null) {
          found = Map<String, dynamic>.from(bDoc.data()!);
        }
      }

      // 2. Check root collection
      final rootDoc = await _firestore.collection('users').doc(widget.userId).get();
      if (rootDoc.exists && rootDoc.data() != null) {
        final rootMap = Map<String, dynamic>.from(rootDoc.data()!);
        found = { ...(found ?? {}), ...rootMap };
      }

      // 3. Query collectionGroup users by uid
      if (found == null || found['username'] == null) {
        try {
          final qUid = await _firestore
              .collectionGroup('users')
              .where('uid', isEqualTo: widget.userId)
              .limit(1)
              .get();
          if (qUid.docs.isNotEmpty) {
            final qMap = Map<String, dynamic>.from(qUid.docs.first.data());
            found = { ...(found ?? {}), ...qMap };
          }
        } catch (_) {}
      }

      if (found != null) {
        if (found.containsKey('updates') && found['updates'] is Map) {
          found = {
            ...found,
            ...Map<String, dynamic>.from(found['updates'] as Map),
          }..remove('updates');
        }

        _remoteUserData = found;

        if (Hive.isBoxOpen('local_users')) {
          final box = Hive.box('local_users');
          final email = (found['email'] ?? '').toString().toLowerCase().trim();
          final uName = (found['username'] ?? found['usernameLower'] ?? '').toString().toLowerCase().trim();
          final targetUid = widget.userId;

          final keys = <String>{
            if (email.isNotEmpty) 'user:$email',
            if (targetUid.isNotEmpty) 'user:$targetUid',
            if (targetUid.isNotEmpty) targetUid,
            if (uName.isNotEmpty) 'user:$uName',
          };
          for (final k in keys) {
            box.put(k, found);
          }
        }
      }
    } catch (e) {
      debugPrint('[UserDetailScreen] Remote fetch error: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoadingRemote = false);
      }
    }
  }

  @override
  void dispose() {
    _animController.dispose();
    _usernameController.dispose();
    _emailController.dispose();
    _phoneController.dispose();
    _degreeController.dispose();
    _identificationController.dispose();
    _addressController.dispose();
    _bankNameController.dispose();
    _bankAccountController.dispose();
    super.dispose();
  }

  Future<void> _fetchBranchName() async {
    if (widget.branchId.isEmpty || widget.branchId == 'all' || widget.branchId == 'global') {
      setState(() => branchName = 'All Branches');
      return;
    }
    try {
      final doc = await _firestore
          .collection('branches')
          .doc(widget.branchId)
          .get();
      if (doc.exists) {
        setState(() =>
            branchName = doc.data()?['name'] as String? ?? widget.branchId);
      }
    } catch (_) {}
  }

  Future<bool> _checkPassword(RoleThemeData t) async {
    final completer = Completer<bool>();
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        void onVerify() {
          if (ctrl.text == 'admin1122') {
            Navigator.pop(ctx);
            completer.complete(true);
          } else {
            _snack('Wrong password', error: true);
          }
        }

        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: c.brand.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.lock_outline_rounded,
                          color: c.brand, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text('Admin Verification',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary)),
                    ),
                  ]),
                ),
                // Body
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: TextField(
                    controller: ctrl,
                    obscureText: true,
                    autofocus: true,
                    style: TextStyle(fontSize: 14, color: c.textPrimary),
                    decoration: const InputDecoration(
                      hintText: 'Enter admin password',
                      prefixIcon: Icon(Icons.password_rounded, size: 20),
                    ),
                    onSubmitted: (_) => onVerify(),
                  ),
                ),
                // Footer
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          completer.complete(false);
                        },
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: onVerify,
                        child: const Text('Verify'),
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
    return completer.future;
  }

  Map<String, dynamic>? _getLocalUser() {
    try {
      if (!Hive.isBoxOpen('local_users')) return null;
      final box = Hive.box('local_users');
      final target = widget.userId.trim().toLowerCase();

      // Check direct keys first
      for (final k in [widget.userId, 'user:${widget.userId}', target, 'user:$target']) {
        final v = box.get(k);
        if (v is Map) {
          var m = Map<String, dynamic>.from(v);
          if (m.containsKey('updates') && m['updates'] is Map) {
            m = {...m, ...Map<String, dynamic>.from(m['updates'] as Map)}..remove('updates');
          }
          return m;
        }
      }

      for (final val in box.values) {
        if (val is Map) {
          Map<String, dynamic> u = Map<String, dynamic>.from(val);
          if (u.containsKey('updates') && u['updates'] is Map) {
            u = {
              ...u,
              ...Map<String, dynamic>.from(u['updates'] as Map),
            }..remove('updates');
          }
          final uid = (u['uid'] ?? u['id'] ?? u['docId'] ?? '').toString().trim().toLowerCase();
          final username = (u['username'] ?? '').toString().trim().toLowerCase();
          final email = (u['email'] ?? '').toString().trim().toLowerCase();
          if (uid == target ||
              (username.isNotEmpty && username == target) ||
              (email.isNotEmpty && email == target)) {
            box.put(widget.userId, u);
            return u;
          }
        }
      }
    } catch (e) {
      debugPrint('Error reading local users: $e');
    }
    return null;
  }

  void _showEditDialog(Map<String, dynamic> data, RoleThemeData t) async {
    final targetRole = (data['role']?.toString() ?? '').toLowerCase().trim();
    final actorRole = _getActorRole();
    if (targetRole == 'chairman' && actorRole != 'chairman') {
      _snack(
        'Access Denied: Only the Chairman is allowed to modify the Chairman account.',
        error: true,
      );
      return;
    }
    if (!_canManageUserAccess(data)) {
      _snack(
        'Access Denied: You do not have authority to edit or manage user accounts.',
        error: true,
      );
      return;
    }
    if (!await _checkPassword(t)) return;

    final editKey = GlobalKey<FormState>();
    // Prefill password with existing password so user sees their current one
    final passCtrl = TextEditingController(
      text: data['password']?.toString() ?? '',
    );

    _usernameController.text = data['username']?.toString() ?? '';
    _emailController.text = data['email']?.toString() ?? '';
    _phoneController.text = data['phone']?.toString() ?? '';
    
    // Roles configuration for dropdown and normalization
    List<Map<String, dynamic>> roleConfigs = [
      {'value': 'CEO', 'label': 'CEO', 'type': 'crown', 'icon': Icons.workspace_premium_rounded},
      {'value': 'Admin', 'label': 'Admin', 'type': 'crown', 'icon': Icons.workspace_premium_rounded},
      {'value': 'Chairman', 'label': 'Chairman', 'type': 'crown', 'icon': Icons.workspace_premium_rounded},
      {'value': 'HQ Manager', 'label': 'HQ Manager', 'type': 'crown', 'icon': Icons.business_center_rounded},
      {'value': 'Branch Manager', 'label': 'Branch Manager', 'type': 'normal', 'icon': Icons.manage_accounts_rounded},
      {'value': 'Doctor', 'label': 'Doctor', 'type': 'normal', 'icon': Icons.medical_services_outlined},
      {'value': 'Receptionist', 'label': 'Receptionist', 'type': 'normal', 'icon': Icons.support_agent_rounded},
      {'value': 'Dispenser', 'label': 'Dispenser', 'type': 'normal', 'icon': Icons.medication_outlined},
      {'value': 'rec+dis', 'label': 'Rec + Dispenser', 'type': 'hybrid', 'icon': Icons.swap_horiz_rounded},
      {'value': 'doc+rec', 'label': 'Doc + Receptionist', 'type': 'hybrid', 'icon': Icons.swap_horiz_rounded},
      {'value': 'doc+dis', 'label': 'Doc + Dispenser', 'type': 'hybrid', 'icon': Icons.swap_horiz_rounded},
      {'value': 'doc+rec+dis', 'label': 'Doc + Rec + Dispenser', 'type': 'hybrid', 'icon': Icons.swap_horiz_rounded},
      {'value': 'Supervisor', 'label': 'Supervisor', 'type': 'normal', 'icon': Icons.manage_accounts_outlined},
      {'value': 'Server', 'label': 'Server', 'type': 'shield', 'icon': Icons.shield_rounded},
      {'value': 'Office Boy', 'label': 'Office Boy', 'type': 'normal', 'icon': Icons.confirmation_number_outlined},
      {'value': 'Kitchen', 'label': 'Kitchen', 'type': 'normal', 'icon': Icons.restaurant_outlined},
      {'value': 'Food Token Generator', 'label': 'Food Token Generator', 'type': 'normal', 'icon': Icons.confirmation_number_outlined},
      {'value': 'Madrassa Admin', 'label': 'Madrassa Admin', 'type': 'madrassa', 'icon': Icons.menu_book_rounded},
      {'value': 'Madrassa Teacher', 'label': 'Madrassa Teacher', 'type': 'madrassa', 'icon': Icons.school_rounded},
      {'value': 'Madrassa Parent', 'label': 'Madrassa Parent', 'type': 'madrassa', 'icon': Icons.child_care_rounded},
      {'value': 'Madrassa Guardian', 'label': 'Madrassa Guardian', 'type': 'madrassa', 'icon': Icons.child_care_rounded},
      {'value': 'School Principal', 'label': 'School Principal', 'type': 'crown', 'icon': Icons.stars_rounded},
      {'value': 'School Admin', 'label': 'School Admin', 'type': 'normal', 'icon': Icons.school_rounded},
      {'value': 'School Teacher', 'label': 'School Teacher', 'type': 'normal', 'icon': Icons.co_present_rounded},
      {'value': 'School Guardian', 'label': 'School Guardian', 'type': 'normal', 'icon': Icons.family_restroom_rounded},
      {'value': 'School Parent', 'label': 'School Parent', 'type': 'normal', 'icon': Icons.family_restroom_rounded},
      {'value': 'Student', 'label': 'Student', 'type': 'normal', 'icon': Icons.school_outlined},
      {'value': 'Madrassa Student', 'label': 'Madrassa Student', 'type': 'madrassa', 'icon': Icons.school_outlined},
      {'value': 'School Student', 'label': 'School Student', 'type': 'normal', 'icon': Icons.school_outlined},
    ];

    if (!_canManageUserAccess({'role': 'chairman'})) {
      roleConfigs.removeWhere((r) => r['value'].toString().toLowerCase().trim() == 'chairman');
    }

    final String rawRole = (data['role'] ?? '').toString().trim();
    final matchingRole = roleConfigs.firstWhere(
      (r) => r['value'].toString().toLowerCase() == rawRole.toLowerCase() ||
             r['label'].toString().toLowerCase() == rawRole.toLowerCase(),
      orElse: () => {
        'value': rawRole.isNotEmpty ? rawRole : 'Staff',
        'label': rawRole.isNotEmpty ? rawRole : 'Staff',
        'type': 'normal',
        'icon': Icons.person_rounded,
      },
    );
    _selectedRole = matchingRole['value'] as String;

    final List<String> statusList = ['Active', 'Inactive', 'Resigned', 'Terminated', 'Retired', 'Suspended'];
    final String rawStatus = (data['status'] ?? data['accountStatus'] ?? 'Active').toString();
    _selectedStatus = statusList.firstWhere(
      (s) => s.toLowerCase() == rawStatus.toLowerCase(),
      orElse: () => 'Active',
    );
    _degreeController.text = data['degree']?.toString() ?? '';
    _identificationController.text = data['identification']?.toString() ?? '';
    _addressController.text = data['address']?.toString() ?? '';
    _bankNameController.text = data['bankName']?.toString() ?? '';
    _bankAccountController.text = data['bankAccount']?.toString() ?? '';
    final initialUserPin = ZkTecoNetworkService.getCredentialByEntityId(widget.userId)?.biometricPin ?? data['biometricPin']?.toString() ?? '';
    final pinController = TextEditingController(text: initialUserPin);
    bool editedCanRegisterMed = data['canRegisterMedicine'] == true;

    // Track branch selection — start from user's existing branch
    String editedBranchId = (data['branchId'] ?? widget.branchId ?? '').toString().toLowerCase().trim();
    if (editedBranchId.isEmpty || editedBranchId == 'global') editedBranchId = widget.branchId;

    List<String> editedDispensaryIds = [];
    if (data['dispensaryIds'] is List) {
      editedDispensaryIds = (data['dispensaryIds'] as List).map((e) => e.toString().toLowerCase().trim()).toList();
    } else if (data['dispensaryId'] != null) {
      final d = data['dispensaryId'].toString().toLowerCase().trim();
      if (d.isNotEmpty && d != 'all') editedDispensaryIds = [d];
    }

    List<Map<String, String>> editedSchedule = [];
    if (data['campSchedule'] is List) {
      for (final item in data['campSchedule']) {
        if (item is Map) {
          editedSchedule.add({
            'campId': item['campId']?.toString() ?? '',
            'session': item['session']?.toString() ?? '',
            'startTime': item['startTime']?.toString() ?? '',
            'endTime': item['endTime']?.toString() ?? '',
          });
        }
      }
    }

    String editedTeachingType = (data['specialization'] ?? data['teachingType'] ?? 'hifz').toString().toLowerCase().trim();
    if (editedTeachingType != 'nazra' && editedTeachingType != 'both') editedTeachingType = 'hifz';
    String editedMadrassaSession = (data['session'] ?? (data['sessions'] is List && (data['sessions'] as List).isNotEmpty ? (data['sessions'] as List).first : 'morning')).toString().toLowerCase().trim();
    if (editedMadrassaSession.isEmpty) editedMadrassaSession = 'morning';

    final availableBranches = await _loadAvailableBranchesForEdit();
    bool isSaving = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final roleLower = (_selectedRole ?? '').toLowerCase().trim();
          final isDoctor = roleLower == 'doctor' || roleLower.contains('doc');
          final isMadrassaTeacher = roleLower == 'madrassa teacher';
          final isDispensaryRole = [
            'doctor', 'receptionist', 'dispenser', 'rec+dis', 'doc+rec',
            'doc+dis', 'doc+rec+dis', 'supervisor', 'branch manager'
          ].contains(roleLower);
          // Use editedBranchId so branch selection affects camp chips immediately
          final branchCamps = CampSessionService.getCampsForBranch(editedBranchId, includeClosed: false);

          final c = ctx.comfort;

          return Dialog(
            clipBehavior: Clip.antiAlias,
            insetPadding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding:
                      const EdgeInsets.fromLTRB(20, 16, 12, 14),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.brand.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(Icons.edit_rounded, color: c.brand, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text('Edit User',
                            style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w700))),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(Icons.close_rounded,
                          color: c.textSecondary),
                    ),
                  ]),
                ),
                // Form
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Form(
                      key: editKey,
                      child: Column(children: [
                        _editField(t, _usernameController,
                            'Username', Icons.alternate_email_rounded,
                            validator: (v) =>
                                v?.trim().isEmpty ?? true
                                    ? 'Required'
                                    : null),
                        _editField(t, _emailController, 'Email',
                            Icons.mail_outline_rounded,
                            type: TextInputType.emailAddress,
                            validator: (v) =>
                                v?.trim().isEmpty ?? true
                                    ? 'Required'
                                    : null),
                        _editField(t, _phoneController, 'Phone (11 digits)',
                            Icons.phone_outlined,
                            type: TextInputType.phone,
                            formatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(11),
                            ],
                            maxLen: 11),
                        _editField(t, passCtrl,
                            'Password (min 6 characters)',
                            Icons.lock_outline_rounded,
                            obscure: true,
                            validator: (v) {
                              if (v != null && v.trim().isNotEmpty && v.trim().length < 6) {
                                return 'Password must be at least 6 characters';
                              }
                              return null;
                            }),
                        _editField(
                            t,
                            _identificationController,
                            'CNIC (xxxxx-xxxxxxxx-x)',
                            Icons.credit_card_outlined,
                            type: TextInputType.number,
                            formatters: [
                              _CnicInputFormatter(),
                              LengthLimitingTextInputFormatter(15),
                            ],
                            validator: (v) {
                              if (v == null || v.trim().isEmpty) return null;
                              final digits = v.replaceAll('-', '');
                              if (digits.length != 13) return 'CNIC must be 13 digits';
                              return null;
                            }),
                        _editField(t, _addressController, 'Address',
                            Icons.home_outlined,
                            maxLines: 2),
                        _editField(t, _bankNameController,
                            'Bank Name',
                            Icons.account_balance_outlined),
                        _editField(
                            t,
                            _bankAccountController,
                            'Account Number',
                            Icons.numbers_outlined,
                            type: TextInputType.number),
                        _editField(
                            t,
                            pinController,
                            'Biometric Scanner PIN',
                            Icons.fingerprint_rounded,
                            type: TextInputType.number),
                        const SizedBox(height: 4),
                        _editRoleDropdown(
                          t: t,
                          value: _selectedRole,
                          roles: roleConfigs,
                          onChanged: (v) =>
                              setS(() => _selectedRole = v),
                        ),
                        const SizedBox(height: 12),
                        _editDropdown(
                          t: t,
                          value: _selectedStatus,
                          label: 'Account Status / Access',
                          icon: Icons.no_accounts_rounded,
                          items: const [
                            'Active',
                            'Inactive',
                            'Resigned',
                            'Terminated',
                            'Retired',
                            'Suspended'
                          ],
                          onChanged: (v) => setS(() => _selectedStatus = v),
                        ),
                        const SizedBox(height: 12),
                        // Branch selector — always editable
                        Builder(
                          builder: (ctx) {
                            final branches = availableBranches;
                            if (branches.isEmpty) return const SizedBox.shrink();
                            final branchItems = branches.map((b) =>
                              (b['id'] ?? '').toString().toLowerCase().trim()
                            ).where((id) => id.isNotEmpty).toList();
                            final branchLabels = {for (final b in branches)
                              (b['id'] ?? '').toString().toLowerCase().trim():
                              (b['name'] ?? b['id'] ?? '').toString()
                            };
                            final effectiveBranch = branchItems.contains(editedBranchId)
                              ? editedBranchId : (branchItems.isNotEmpty ? branchItems.first : editedBranchId);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: DropdownButtonFormField<String>(
                                initialValue: effectiveBranch,
                                isExpanded: true,
                                icon: const Icon(Icons.keyboard_arrow_down_rounded),
                                decoration: const InputDecoration(
                                  labelText: 'Branch',
                                  prefixIcon: Icon(Icons.location_city_rounded, size: 20),
                                ),
                                items: branchItems.map((id) => DropdownMenuItem(
                                  value: id,
                                  child: Text(branchLabels[id] ?? id, style: TextStyle(fontSize: 14, color: c.textPrimary)),
                                )).toList(),
                                onChanged: (v) {
                                  if (v != null) {
                                    setS(() {
                                      editedBranchId = v;
                                      // Clear camp selection when branch changes
                                      editedDispensaryIds.clear();
                                    });
                                  }
                                },
                              ),
                            );
                          },
                        ),
                        if (isDispensaryRole && branchCamps.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Container(
                              padding: const EdgeInsets.all(14),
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
                                      Icon(Icons.local_hospital_rounded, color: c.textSecondary, size: 18),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Assigned Camp Facilities',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: c.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      FilterChip(
                                        label: const Text('All Dispensaries (Central)'),
                                        selected: editedDispensaryIds.isEmpty,
                                        onSelected: (selected) {
                                          setS(() => editedDispensaryIds.clear());
                                        },
                                      ),
                                      ...branchCamps.map((camp) {
                                        final campId = (camp['id'] ?? '').toString().toLowerCase().trim();
                                        final label = (camp['name'] ?? CampSessionService.getCampLabel(campId, editedBranchId)).toString();
                                        final isSelected = editedDispensaryIds.contains(campId);
                                        return FilterChip(
                                          label: Text(label),
                                          selected: isSelected,
                                          onSelected: (selected) {
                                            setS(() {
                                              if (selected) {
                                                editedDispensaryIds.add(campId);
                                              } else {
                                                editedDispensaryIds.remove(campId);
                                              }
                                            });
                                          },
                                        );
                                      }),
                                    ],
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 14),
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: c.surfaceSunken,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: c.border),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Row(
                                        children: [
                                          Icon(Icons.schedule_rounded, color: c.textSecondary, size: 18),
                                          const SizedBox(width: 8),
                                          Text(
                                            'Shift Schedule (Time-based)',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: c.textPrimary,
                                            ),
                                          ),
                                        ],
                                      ),
                                      TextButton.icon(
                                        icon: const Icon(Icons.add_circle_outline_rounded, size: 16),
                                        label: const Text('Add Slot', style: TextStyle(fontSize: 12)),
                                        onPressed: () async {
                                          String selectedCamp = editedDispensaryIds.isNotEmpty
                                              ? editedDispensaryIds.first
                                              : (branchCamps.isNotEmpty ? (branchCamps.first['id'] ?? 'central').toString() : 'central');
                                          String selectedSession = 'morning';

                                          final added = await showDialog<Map<String, String>>(
                                            context: ctx,
                                            builder: (dialogCtx) => StatefulBuilder(
                                              builder: (dialogCtx, setD) {
                                                final campOptions = branchCamps.isNotEmpty
                                                    ? branchCamps.map((c) => (c['id'] ?? '').toString()).toList()
                                                    : [selectedCamp];
                                                String selectedStartTime = '08:00';
                                                String selectedEndTime = '14:00';

                                                void updateDefaultsForSession(String s) {
                                                  switch (s.toLowerCase()) {
                                                    case 'morning':
                                                      selectedStartTime = '08:00';
                                                      selectedEndTime = '14:00';
                                                      break;
                                                    case 'evening':
                                                      selectedStartTime = '14:00';
                                                      selectedEndTime = '20:00';
                                                      break;
                                                    case 'night':
                                                      selectedStartTime = '20:00';
                                                      selectedEndTime = '02:00';
                                                      break;
                                                    case 'all':
                                                    default:
                                                      selectedStartTime = '00:00';
                                                      selectedEndTime = '23:59';
                                                      break;
                                                  }
                                                }

                                                return StatefulBuilder(
                                                  builder: (dialogCtx, setInnerD) {
                                                    Future<void> pickTime({required bool isStart}) async {
                                                      final currentStr = isStart ? selectedStartTime : selectedEndTime;
                                                      final parts = currentStr.split(':');
                                                      final initialHour = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 8) : 8;
                                                      final initialMinute = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
                                                      final picked = await showGmwfTimePicker(
                                                        context: dialogCtx,
                                                        initialTime: TimeOfDay(hour: initialHour, minute: initialMinute),
                                                      );
                                                      if (picked != null) {
                                                        final hh = picked.hour.toString().padLeft(2, '0');
                                                        final mm = picked.minute.toString().padLeft(2, '0');
                                                        setInnerD(() {
                                                          if (isStart) {
                                                            selectedStartTime = '$hh:$mm';
                                                          } else {
                                                            selectedEndTime = '$hh:$mm';
                                                          }
                                                        });
                                                      }
                                                    }

                                                    final dc = dialogCtx.comfort;
                                                    return _UdDialog(
                                                      icon: Icons.schedule_rounded,
                                                      title: 'Add Mandatory Shift Schedule Slot',
                                                      onClose: () => Navigator.pop(dialogCtx),
                                                      maxWidth: 460,
                                                      body: Column(
                                                          mainAxisSize: MainAxisSize.min,
                                                          crossAxisAlignment: CrossAxisAlignment.start,
                                                          children: [
                                                            DropdownButtonFormField<String>(
                                                              value: campOptions.contains(selectedCamp) ? selectedCamp : campOptions.first,
                                                              decoration: const InputDecoration(labelText: 'Camp Facility'),
                                                              items: campOptions.map((id) => DropdownMenuItem(
                                                                value: id,
                                                                child: Text(CampSessionService.getCampLabel(id, editedBranchId)),
                                                              )).toList(),
                                                              onChanged: (v) => setInnerD(() => selectedCamp = v ?? campOptions.first),
                                                            ),
                                                            const SizedBox(height: 12),
                                                            DropdownButtonFormField<String>(
                                                              value: selectedSession,
                                                              decoration: const InputDecoration(labelText: 'Mandatory Shift / Session'),
                                                              items: const [
                                                                DropdownMenuItem(value: 'morning', child: Text('☀️ Morning')),
                                                                DropdownMenuItem(value: 'evening', child: Text('🌅 Evening')),
                                                                DropdownMenuItem(value: 'night', child: Text('🌙 Night')),
                                                                DropdownMenuItem(value: 'all', child: Text('📑 All Sessions')),
                                                              ],
                                                              onChanged: (v) {
                                                                final val = v ?? 'morning';
                                                                setInnerD(() {
                                                                  selectedSession = val;
                                                                  updateDefaultsForSession(val);
                                                                });
                                                              },
                                                            ),
                                                            const SizedBox(height: 14),
                                                            Text('Session Time (Click to edit)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: dc.textSecondary)),
                                                            const SizedBox(height: 6),
                                                            Row(
                                                              children: [
                                                                Expanded(
                                                                  child: InkWell(
                                                                    onTap: () => pickTime(isStart: true),
                                                                    borderRadius: BorderRadius.circular(8),
                                                                    child: Container(
                                                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                                                      decoration: BoxDecoration(
                                                                        border: Border.all(color: dialogCtx.comfort.border),
                                                                        borderRadius: BorderRadius.circular(8),
                                                                      ),
                                                                      child: Column(
                                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                                        children: [
                                                                          Text('Start Time', style: TextStyle(fontSize: 11, color: dc.textSecondary)),
                                                                          const SizedBox(height: 2),
                                                                          Row(
                                                                            children: [
                                                                              Icon(Icons.access_time_rounded, size: 14, color: dc.textMuted),
                                                                              const SizedBox(width: 4),
                                                                              Text(selectedStartTime, style: TextStyle(fontWeight: FontWeight.bold, color: dc.textPrimary)),
                                                                            ],
                                                                          ),
                                                                        ],
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                                const SizedBox(width: 8),
                                                                Expanded(
                                                                  child: InkWell(
                                                                    onTap: () => pickTime(isStart: false),
                                                                    borderRadius: BorderRadius.circular(8),
                                                                    child: Container(
                                                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                                                      decoration: BoxDecoration(
                                                                        border: Border.all(color: dialogCtx.comfort.border),
                                                                        borderRadius: BorderRadius.circular(8),
                                                                      ),
                                                                      child: Column(
                                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                                        children: [
                                                                          Text('End Time', style: TextStyle(fontSize: 11, color: dc.textSecondary)),
                                                                          const SizedBox(height: 2),
                                                                          Row(
                                                                            children: [
                                                                              Icon(Icons.access_time_rounded, size: 14, color: dc.textMuted),
                                                                              const SizedBox(width: 4),
                                                                              Text(selectedEndTime, style: TextStyle(fontWeight: FontWeight.bold, color: dc.textPrimary)),
                                                                            ],
                                                                          ),
                                                                        ],
                                                                      ),
                                                                    ),
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ],
                                                        ),
                                                      actions: [
                                                        TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text('Cancel')),
                                                        FilledButton(
                                                          onPressed: () {
                                                            Navigator.pop(dialogCtx, {
                                                              'campId': selectedCamp,
                                                              'session': selectedSession,
                                                              'startTime': selectedStartTime,
                                                              'endTime': selectedEndTime,
                                                            });
                                                          },
                                                          child: const Text('Add Slot'),
                                                        ),
                                                      ],
                                                    );
                                                  },
                                                );
                                              },
                                            ),
                                          );

                                          if (added != null) {
                                            setS(() => editedSchedule.add(added));
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  if (editedSchedule.isEmpty)
                                    Text(
                                      'No specific shift schedule defined (Manual camp picker will be used).',
                                      style: TextStyle(fontSize: 12, color: c.textMuted),
                                    )
                                  else
                                    Column(
                                      children: editedSchedule.asMap().entries.map<Widget>((e) {
                                        final idx = e.key;
                                        final item = e.value;
                                        final label = CampSessionService.getCampLabel(item['campId'] ?? '');
                                        final timeRange = (item['startTime']?.isNotEmpty == true && item['endTime']?.isNotEmpty == true)
                                            ? ' (${item['startTime']} – ${item['endTime']})'
                                            : '';
                                        final sess = item['session']?.toString().toLowerCase();
                                        String sessionDisplay = '';
                                        if (sess == 'morning') {
                                          sessionDisplay = '☀️ Morning';
                                        } else if (sess == 'evening') {
                                          sessionDisplay = '🌅 Evening';
                                        } else if (sess == 'night') {
                                          sessionDisplay = '🌙 Night';
                                        } else if (sess == 'all') {
                                          sessionDisplay = '📑 All Sessions';
                                        }
                                        final combinedSessionStr = sessionDisplay.isNotEmpty
                                            ? (timeRange.isNotEmpty ? '$sessionDisplay$timeRange' : sessionDisplay)
                                            : (timeRange.isNotEmpty ? '${item['startTime']} – ${item['endTime']}' : '📑 All Sessions');
                                        return Container(
                                          padding: const EdgeInsets.symmetric(vertical: 8),
                                          decoration: BoxDecoration(
                                            border: Border(top: BorderSide(color: c.border)),
                                          ),
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  '$label — $combinedSessionStr',
                                                  style: TextStyle(fontSize: 12, color: c.textPrimary, fontWeight: FontWeight.w600),
                                                ),
                                              ),
                                              IconButton(
                                                icon: Icon(Icons.close_rounded, size: 16, color: c.danger),
                                                onPressed: () => setS(() => editedSchedule.removeAt(idx)),
                                                padding: EdgeInsets.zero,
                                                constraints: const BoxConstraints(),
                                              ),
                                            ],
                                          ),
                                        );
                                      }).toList(),
                                    ),
                              ],
                            ),
                          ),
                        ],

                        if (isMadrassaTeacher) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(14),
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
                                    Icon(Icons.menu_book_rounded, color: c.textSecondary, size: 18),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Teaching Specialization & Focus',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    FilterChip(
                                      label: const Text('📖 Nazra (نَظْرَة)'),
                                      selected: editedTeachingType == 'nazra',
                                      onSelected: (s) => setS(() => editedTeachingType = 'nazra'),
                                    ),
                                    FilterChip(
                                      label: const Text('🕋 Hifz (حِفْظ)'),
                                      selected: editedTeachingType == 'hifz',
                                      onSelected: (s) => setS(() => editedTeachingType = 'hifz'),
                                    ),
                                    FilterChip(
                                      label: const Text('✨ Both (حِفْظ + نَظْرَة)'),
                                      selected: editedTeachingType == 'both',
                                      onSelected: (s) => setS(() => editedTeachingType = 'both'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(14),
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
                                    Icon(Icons.schedule_rounded, color: c.textSecondary, size: 18),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Teaching Shift / Session',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: c.textPrimary,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [
                                    FilterChip(
                                      label: const Text('☀️ Morning (8 AM – 2 PM)'),
                                      selected: editedMadrassaSession == 'morning',
                                      onSelected: (s) => setS(() => editedMadrassaSession = 'morning'),
                                    ),
                                    FilterChip(
                                      label: const Text('🌅 Evening (2 PM – 8 PM)'),
                                      selected: editedMadrassaSession == 'evening',
                                      onSelected: (s) => setS(() => editedMadrassaSession = 'evening'),
                                    ),
                                    FilterChip(
                                      label: const Text('🌙 Night (8 PM – 8 AM)'),
                                      selected: editedMadrassaSession == 'night',
                                      onSelected: (s) => setS(() => editedMadrassaSession = 'night'),
                                    ),
                                    FilterChip(
                                      label: const Text('📑 All Shifts (Full Day)'),
                                      selected: editedMadrassaSession == 'all',
                                      onSelected: (s) => setS(() => editedMadrassaSession = 'all'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],

                        if (isDoctor || roleLower == 'dispenser' || roleLower == 'doc+dis' || roleLower == 'rec+dis' || roleLower == 'doc+rec+dis') ...[
                        const SizedBox(height: 12),
                        Container(
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.border),
                          ),
                          child: SwitchListTile(
                            title: Text('Allow Register Medicine Access', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: c.textPrimary)),
                            subtitle: Text('Grants user permission to register new stock medicines', style: TextStyle(fontSize: 11, color: c.textSecondary)),
                            value: editedCanRegisterMed,
                            onChanged: (val) => setS(() => editedCanRegisterMed = val),
                          ),
                        ),
                        ],

                        if (isDoctor) ...[
                          const SizedBox(height: 12),
                          _editField(t, _degreeController,
                              'Degree', Icons.school_outlined),
                        ],
                        const SizedBox(height: 16),
                        _uploadTile(t, 'Profile Picture',
                            _profileFile,
                            (f) => setS(() => _profileFile = f)),
                        _uploadTile(t, 'ID Document', _idFile,
                            (f) => setS(() => _idFile = f)),
                        if (isDoctor)
                          _uploadTile(t, 'Degree Certificate',
                              _degreeFile,
                              (f) => setS(() => _degreeFile = f)),
                      ]),
                    ),
                  ),
                ),
                // Actions
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancel'),
                    ),
                    FilledButton.icon(
                        icon: isSaving
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: c.onBrand,
                                ),
                              )
                            : const Icon(Icons.save_rounded, size: 18),
                        label: Text(isSaving ? 'Saving...' : 'Save Changes'),
                        onPressed: isSaving
                            ? null
                            : () async {
                                setS(() => isSaving = true);
                                try {
                                  await _saveUser(ctx,
                                      editKey, data, passCtrl, isDoctor,
                                      pinController: pinController,
                                      dispensaryIds: editedDispensaryIds,
                                      campSchedule: editedSchedule,
                                      canRegisterMedicine: editedCanRegisterMed,
                                      editedBranchId: editedBranchId,
                                      madrassaTeachingType: editedTeachingType,
                                      madrassaSession: editedMadrassaSession);
                                } finally {
                                  if (ctx.mounted) {
                                    setS(() => isSaving = false);
                                  }
                                }
                              },
                    ),
                  ]),
                ),
              ],
            ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _saveUser(
      BuildContext ctx,
      GlobalKey<FormState> key,
      Map<String, dynamic> old,
      TextEditingController passCtrl,
      bool isDoctor, {
      TextEditingController? pinController,
      List<String> dispensaryIds = const [],
      List<Map<String, String>> campSchedule = const [],
      bool? canRegisterMedicine,
      String editedBranchId = '',
      String madrassaTeachingType = 'hifz',
      String madrassaSession = 'morning',
  }) async {
    if (key.currentState != null && !key.currentState!.validate()) return;

    final String targetRole = (old['role'] ?? '').toString().toLowerCase().trim();
    final actorRole = _getActorRole();
    if (targetRole == 'chairman' && actorRole != 'chairman') {
      _snack('Access Denied: Only the Chairman is allowed to modify the Chairman account!', error: true);
      return;
    }
    if (!_canManageUserAccess(old)) {
      _snack('Access Denied: You do not have permission to modify user account details, roles, or access status!', error: true);
      return;
    }

    final enteredPin = pinController?.text.trim() ?? '';
    if (enteredPin.isNotEmpty) {
      final conflict = ZkTecoNetworkService.findPinConflict(enteredPin, excludeEntityId: widget.userId);
      if (conflict != null) {
        _snack('❌ PIN $enteredPin is already assigned to "${conflict.entityName}" (${conflict.branchId.toUpperCase()} • ${conflict.entityType.toUpperCase()}). Please enter a unique PIN.', error: true);
        return;
      }
    }

    final allowedSessionsSet = <String>{};
    for (final item in campSchedule) {
      final s = item['session']?.toString().toLowerCase().trim();
      if (s != null && s.isNotEmpty) allowedSessionsSet.add(s);
    }
    final allowedSessionsList = allowedSessionsSet.isEmpty ? ['all'] : allowedSessionsSet.toList();

    final updates = <String, dynamic>{
      'username': _usernameController.text.trim(),                              // original casing
      'usernameLower': _usernameController.text.trim().toLowerCase(),            // for lookup
      'email': _emailController.text.trim().toLowerCase(),
      if (canRegisterMedicine != null) 'canRegisterMedicine': canRegisterMedicine,
      'biometricPin': enteredPin.isNotEmpty ? enteredPin : null,
      'phone': _phoneController.text.trim().isNotEmpty
          ? _phoneController.text.trim()
          : null,
      'identification':
          _identificationController.text.trim().isNotEmpty
              ? _identificationController.text.trim()
              : null,
      'cnic':
          _identificationController.text.trim().isNotEmpty
              ? _identificationController.text.trim()
              : null,
      'address': _addressController.text.trim().isNotEmpty
          ? _addressController.text.trim()
          : null,
      'bankName': _bankNameController.text.trim().isNotEmpty
          ? _bankNameController.text.trim()
          : null,
      'bankAccount': _bankAccountController.text.trim().isNotEmpty
          ? _bankAccountController.text.trim()
          : null,
      'role': _selectedRole ?? old['role'],
      'status': _selectedStatus ?? 'Active',
      'accountStatus': _selectedStatus ?? 'Active',
      'isActive': (_selectedStatus ?? 'Active') == 'Active',
      'password': passCtrl.text.trim().isEmpty
          ? (old['password']?.toString().isNotEmpty == true ? old['password'].toString() : '112233')
          : passCtrl.text.trim(),
      'dispensaryIds': dispensaryIds,
      'dispensaryId': dispensaryIds.isNotEmpty ? dispensaryIds.first : null,
      'campSchedule': campSchedule,
      'allowedSessions': allowedSessionsList,
    };

    final String rawRole = (_selectedRole ?? old['role'] ?? '').toString().toLowerCase().trim();
    final bool isMadrassaTeacher = rawRole == 'madrassa teacher';
    if (isMadrassaTeacher) {
      updates['specialization'] = madrassaTeachingType;
      updates['teachingType'] = madrassaTeachingType;
      updates['session'] = madrassaSession;
      updates['sessions'] = madrassaSession == 'all'
          ? ['morning', 'evening', 'night']
          : [madrassaSession];
    }

    final effectivePw = updates['password'].toString();
    updates['passwordHash'] = LocalStorageService.hashPassword(effectivePw);
    if (isDoctor) updates['degree'] = _degreeController.text.trim();

    if (enteredPin.isNotEmpty) {
      await ZkTecoNetworkService.assignPinToEntity(
        entityId: widget.userId,
        entityName: _usernameController.text.trim(),
        entityType: 'user',
        branchId: widget.branchId,
        customPin: enteredPin,
      );
    }

    Future<String> upload(XFile f, String name) async {
      try {
        final path = f.path.trim();
        // Direct Base64 data string handling
        if (path.startsWith('data:') || path.length > 200 || ImageUploadService.isValidMediaString(path)) {
          return path;
        }
        final file = File(path);
        if (await file.exists()) {
          try {
            final storagePath =
                'branches/${widget.branchId}/users/${widget.userId}/$name.${f.name.split('.').last}';
            final ref = FirebaseStorage.instance.ref(storagePath);
            await ref.putFile(file).timeout(const Duration(seconds: 10));
            return await ref.getDownloadURL().timeout(const Duration(seconds: 6));
          } catch (_) {
            final bytes = await file.readAsBytes();
            final b64 = ImageUploadService.processBytesToBase64(bytes);
            if (b64 != null) return b64;
          }
        }
      } catch (e) {
        debugPrint('[UserDetailScreen] upload error: $e');
      }
      return '';
    }

    if (_profileFile != null) {
      final res = await upload(_profileFile!, 'profile');
      if (res.isNotEmpty) {
        updates['profilePictureUrl'] = res;
        updates['photoUrl'] = res;
        updates['profileImage'] = res;
      }
    }
    if (_idFile != null) {
      final res = await upload(_idFile!, 'identification');
      if (res.isNotEmpty) updates['identificationUrl'] = res;
    }
    if (isDoctor && _degreeFile != null) {
      final res = await upload(_degreeFile!, 'degree');
      if (res.isNotEmpty) updates['degreeUrl'] = res;
    }

    try {
      final String oldRole = (old['role'] ?? '').toString().toLowerCase();
      final String newRole = (_selectedRole ?? oldRole).toLowerCase();
      final bool isStudentOrGuardian = oldRole.contains('guardian') ||
          oldRole.contains('parent') ||
          oldRole.contains('student') ||
          newRole.contains('guardian') ||
          newRole.contains('parent') ||
          newRole.contains('student');

      final String oldEmail = old['email']?.toString() ?? '';
      final String oldPassword = old['password']?.toString() ?? '112233';
      final String newEmail = (updates['email'] ?? oldEmail).toString();
      final String newPassword = (updates['password'] ?? oldPassword).toString();
      final String newName = (updates['name'] ?? updates['username'] ?? old['name'] ?? old['username'])?.toString() ?? '';
      final bool hasPasswordChanged = passCtrl.text.trim().isNotEmpty;
      final isLocal = widget.userId.startsWith('local-');

      // Attempt Firebase Auth sync for accounts that changed credentials (password, email, or name)
      final bool hasEmailChanged = newEmail.toLowerCase() != oldEmail.toLowerCase();
      final bool hasNameChanged = newName.isNotEmpty && newName != (old['name']?.toString() ?? old['username']?.toString() ?? '');
      final bool hasCredentialChanged = hasPasswordChanged || hasEmailChanged || hasNameChanged;
      if (!isLocal && hasCredentialChanged) {
        unawaited(_updateFirebaseAuthUser(
          oldEmail,
          oldPassword,
          newEmail: hasEmailChanged ? newEmail : null,
          newPassword: hasPasswordChanged ? newPassword : null,
          newDisplayName: hasNameChanged ? newName : null,
        ));
      }

      // Preserve and deduplicate studentIds for student/guardian portal profiles
      if (old['studentIds'] != null) {
        final rawIds = old['studentIds'];
        if (rawIds is List) {
          updates['studentIds'] = rawIds.map((e) => e.toString()).toSet().toList();
        }
      }

      String resolvedEditRole = (_selectedRole ?? old['role'] ?? '').toString().trim();
      if (resolvedEditRole.isEmpty ||
          resolvedEditRole.toLowerCase() == 'user' ||
          resolvedEditRole.toLowerCase() == 'staff' ||
          resolvedEditRole.toLowerCase() == 'unknown') {
        resolvedEditRole = (old['role'] != null &&
                old['role'].toString().trim().isNotEmpty &&
                old['role'].toString().toLowerCase() != 'user' &&
                old['role'].toString().toLowerCase() != 'staff')
            ? old['role'].toString().trim()
            : 'Admin';
      }

      // Use editedBranchId which may have been changed in branch dropdown
      final resolvedBranchId = editedBranchId.isNotEmpty && editedBranchId != 'global'
          ? editedBranchId
          : (widget.branchId.isNotEmpty && widget.branchId != 'global'
              ? widget.branchId
              : (old['branchId']?.toString() ?? 'all'));

      final fullUserData = <String, dynamic>{
        ...old,
        ...updates,
        'uid': widget.userId,
        'id': widget.userId,
        'name': _usernameController.text.trim(),
        'username': _usernameController.text.trim(),
        'usernameLower': _usernameController.text.trim().toLowerCase(),
        'email': _emailController.text.trim().toLowerCase(),
        'branchId': resolvedBranchId,
        'role': resolvedEditRole,
        'userRole': resolvedEditRole,
        'roles': [resolvedEditRole],
        'status': _selectedStatus ?? 'Active',
        'accountStatus': _selectedStatus ?? 'Active',
        'isActive': (_selectedStatus ?? 'Active') == 'Active',
        'password': effectivePw,
        'passwordHash': LocalStorageService.hashPassword(effectivePw),
      };

      await LocalStorageService.saveUserOffline(
        uid: widget.userId,
        branchId: resolvedBranchId,
        userData: fullUserData,
      );

      // Save credentials into OfflineAuthService so offline login works immediately
      await OfflineAuthService.saveCredentials(
        usernameOrEmail: fullUserData['usernameLower'],
        password: effectivePw,
        userData: fullUserData,
        setAsLastLoggedIn: false,
      );
      if (fullUserData['email'] != null && fullUserData['email'].toString().isNotEmpty) {
        await OfflineAuthService.saveCredentials(
          usernameOrEmail: fullUserData['email'].toString().toLowerCase(),
          password: effectivePw,
          userData: fullUserData,
          setAsLastLoggedIn: false,
        );
      }

      // (A second save_user was queued here with the SCREEN's branch and the record's OLD
      // updatedAt. saveUserOffline above already queues the upload, dated, with the user's
      // own branch, and removes copies under a branch the user left. Removed 2026-12-03.)

      _remoteUserData = fullUserData;

      final cnicVal = ((updates['cnic'] ?? updates['identification']) ?? (old['cnic'] ?? old['identification']))?.toString() ?? '';
      // No automatic link to an employee (user, 2026-12-03); "Link employee" does it by hand.
      if (false && cnicVal.isNotEmpty && !isStudentOrGuardian) {
        await FinanceLocalStorage.linkUserAndEmployeeByCnic(
          cnic: cnicVal,
          userId: widget.userId,
          userRole: (updates['role'] ?? old['role'])?.toString(),
          userName: (updates['username'] ?? old['username'])?.toString(),
        );
      }

      // Instant Firestore push (with short timeout so UI is never blocked)
      unawaited(() async {
        try {
          final firestoreData = Map<String, dynamic>.from(fullUserData);
          firestoreData.remove('password'); // Never store plaintext password in Firestore
          firestoreData.remove('pendingSync');
          firestoreData.remove('cloudPushedAt');
          firestoreData['updatedAt'] = FieldValue.serverTimestamp();

          await _firestore
              .collection('users')
              .doc(widget.userId)
              .set(firestoreData, SetOptions(merge: true))
              .timeout(const Duration(seconds: 4));

          if (resolvedBranchId != 'all' && resolvedBranchId.isNotEmpty && resolvedBranchId != 'global') {
            await _firestore
                .collection('branches')
                .doc(resolvedBranchId)
                .collection('users')
                .doc(widget.userId)
                .set(firestoreData, SetOptions(merge: true))
                .timeout(const Duration(seconds: 4));
          }
          debugPrint('[UserDetailScreen] ✅ Instant Firestore sync complete for ${widget.userId}');
        } catch (e) {
          debugPrint('[UserDetailScreen] ⚠️ Firestore update note (will retry via sync queue): $e');
        }
      }());

      SyncService().triggerUpload(urgent: true);

      _snack('User updated successfully!', success: true);
      if (mounted) {
        Navigator.pop(ctx);
        setState(() {});
      }
    } catch (e) {
      _snack('Error: $e', error: true);
    }
  }

  void _deleteUser(Map<String, dynamic> data, RoleThemeData t) async {
    if (!await _checkPassword(t)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: c.border)),
                  ),
                  child: Row(children: [
                    Container(
                      width: 32,
                      height: 32,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: c.danger.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8)),
                      child: Icon(Icons.delete_forever_rounded,
                          color: c.danger, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text('Delete User?',
                          style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: c.textPrimary)),
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                      'Are you sure you want to delete this user profile? This action is permanent.',
                      style: TextStyle(
                          fontSize: 13,
                          color: c.textSecondary,
                          height: 1.4)),
                ),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('Cancel'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        style: FilledButton.styleFrom(
                          backgroundColor: c.danger,
                          foregroundColor: c.onBrand,
                        ),
                        child: const Text('Delete'),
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
    if (confirmed != true) return;

    final targetUid = widget.userId;
    final targetEmail = (data['email'] ?? '').toString().trim().toLowerCase();
    final targetUsername = (data['username'] ?? data['name'] ?? '').toString().trim().toLowerCase();
    final targetPass = (data['password'] ?? '112233').toString();

    try {
      final authDeleted = await AuthService.deleteAuthUser(
        uid: targetUid,
        email: targetEmail,
        username: targetUsername,
        password: targetPass,
        branchId: widget.branchId,
      );

      // Deleting a login no longer offboards an employee (user, 2026-12-03).
      await LocalStorageService.deleteUserOffline(
        uid: targetUid,
        branchId: widget.branchId,
        email: targetEmail,
        username: targetUsername,
      );

      // Comprehensive Firestore deletion
      final firestore = FirebaseFirestore.instance;
      final identifiers = <String>{
        if (targetUid.isNotEmpty) targetUid,
        if (targetUsername.isNotEmpty) targetUsername,
        if (targetEmail.isNotEmpty) targetEmail,
      };

      final deletePayload = {
        'isDeleted': true,
        'status': 'deleted',
        'accountStatus': 'deleted',
        'deletedAt': FieldValue.serverTimestamp(),
      };

      for (final id in identifiers) {
        await firestore.collection('users').doc(id).set(deletePayload, SetOptions(merge: true)).catchError((_) {});
        if (widget.branchId.isNotEmpty && widget.branchId != 'all') {
          await firestore.collection('branches').doc(widget.branchId).collection('users').doc(id).set(deletePayload, SetOptions(merge: true)).catchError((_) {});
        }
      }

      if (targetUsername.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('usernameLower', isEqualTo: targetUsername).get();
          for (final doc in snap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        } catch (_) {}
      }

      if (targetEmail.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('email', isEqualTo: targetEmail).get();
          for (final doc in snap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        } catch (_) {}
      }

      if (targetUid.isNotEmpty) {
        try {
          final snap = await firestore.collection('users').where('uid', isEqualTo: targetUid).get();
          for (final doc in snap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        } catch (_) {}
      }

      try {
        if (targetEmail.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('email', isEqualTo: targetEmail).get();
          for (final doc in gSnap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        }
        if (targetUsername.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('usernameLower', isEqualTo: targetUsername).get();
          for (final doc in gSnap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        }
        if (targetUid.isNotEmpty) {
          final gSnap = await firestore.collectionGroup('users').where('uid', isEqualTo: targetUid).get();
          for (final doc in gSnap.docs) {
            await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        }
      } catch (_) {}

      SyncService().triggerUpload(urgent: true);

      final authMessage = authDeleted
          ? 'User deleted successfully.'
          : 'User deleted permanently from app and cloud records.';

      _snack(authMessage, success: true);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      _snack('Error: $e', error: true);
    }
  }

  void _snack(String msg,
      {bool error = false, bool success = false}) {
    if (!mounted) return;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
            error
                ? Icons.error_outline
                : success
                    ? Icons.check_circle_outline
                    : Icons.info_outline,
            color: context.comfort.onBrand,
            size: 18),
        const SizedBox(width: 10),
        Expanded(
            child: Text(msg,
                style: const TextStyle(fontSize: 13))),
      ]),
      backgroundColor: error
          ? context.comfort.danger
          : success
              ? context.comfort.success
              : context.comfort.info,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.all(16),
    ));
  }

  Future<void> _refreshUser() async {
    setState(() => _isLoadingRemote = true);
    await _fetchUserDataFromFirestore();
    if (mounted) {
      _snack('User details refreshed', success: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final c = context.comfort;

    if (!Hive.isBoxOpen('local_users')) {
      return Scaffold(
        backgroundColor: c.background,
        body: Center(child: CircularProgressIndicator(color: c.brand)),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: ValueListenableBuilder<Box>(
          valueListenable: DebouncedBoxListenable.shared(Hive.box('local_users')),
          builder: (context, box, _) {
            final localUser = _getLocalUser();
            final Map<String, dynamic> merged = {};

            if (_remoteUserData != null) {
              merged.addAll(_remoteUserData!);
            }
            if (localUser != null) {
              merged.addAll(localUser);
            }

            if (merged.containsKey('updates') && merged['updates'] is Map) {
              final unnested = Map<String, dynamic>.from(merged['updates'] as Map);
              merged.addAll(unnested);
              merged.remove('updates');
            }

            if (merged.isEmpty && _isLoadingRemote) {
              return _pageShell(context, child: Center(child: CircularProgressIndicator(color: c.brand)));
            }

            if (merged.isEmpty) {
              return _pageShell(context, child: _notFoundState(t));
            }

            final rawName = (merged['name'] ?? merged['username'] ?? merged['displayName'] ?? '').toString().trim();
            final rawUsername = (merged['username'] ?? merged['name'] ?? '').toString().trim();
            final rawEmail = (merged['email'] ?? '').toString().trim();
            final rawRole = (merged['role'] ?? 'User').toString().trim();

            merged['name'] = rawName.isNotEmpty ? rawName : (rawUsername.isNotEmpty ? rawUsername : 'User');
            merged['username'] = rawUsername.isNotEmpty ? rawUsername : (rawName.isNotEmpty ? rawName : 'user');
            merged['email'] = rawEmail;
            merged['role'] = rawRole;
            merged['uid'] = (merged['uid'] ?? merged['id'] ?? widget.userId).toString();
            merged['id'] = merged['uid'];

            return _pageShell(
              context,
              data: merged,
              t: t,
              child: RefreshIndicator(
                onRefresh: _refreshUser,
                child: FadeTransition(
                  opacity: _fadeAnim,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth >= 950;
                      return SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                        padding: const EdgeInsets.only(bottom: Gsp.sp5),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1440),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildProfileHeader(merged, t),
                                const SizedBox(height: Gsp.sp3),
                                _buildResponsiveBody(merged, t, isWide: isWide),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Page frame on the Office ERP kit. Inside the executive shell
  /// [OfficeErpPage] drops its own title row (one header rule); a pushed
  /// route keeps a Back button.
  Widget _pageShell(BuildContext context, {required Widget child, Map<String, dynamic>? data, RoleThemeData? t}) {
    final standalone = !HomeModuleHost.isModuleRoot(context) && Navigator.of(context).canPop();
    final handle = (data?['username'] ?? '').toString().trim();
    return OfficeErpPage(
      title: data == null ? 'User profile' : resolveUserDisplayName(data),
      subtitle: handle.isNotEmpty ? '@$handle' : null,
      icon: GIcons.profile,
      breadcrumbs: const ['Administration', 'Users'],
      actions: [
        if (standalone)
          OutlinedButton.icon(
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(GIcons.back, size: 16),
            label: const Text('Back'),
          ),
        if (data != null && t != null) ..._headerActions(data, t),
      ],
      child: child,
    );
  }

  /// The record's page actions (were the icon buttons of the old top banner).
  List<Widget> _headerActions(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;
    final username = resolveUserDisplayName(data);
    final rawRole = data['role'] as String? ?? '';
    final role = rawRole.toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : rawRole.toUpperCase();
    final isGuardian = rawRole.toLowerCase() == 'madrassa parent' || rawRole.toLowerCase() == 'madrassa guardian';
    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true;

    return [
      IconButton(
        tooltip: 'Refresh User Data',
        onPressed: _refreshUser,
        icon: const Icon(GIcons.refresh),
      ),
      if (data['email']?.toString().toLowerCase().contains('kashif') == true ||
          data['username']?.toString().toLowerCase() == 'kashif' ||
          widget.userId == 'e5I5hQJQNpe08MuKmOc937dcMR43')
        Tooltip(
          message: 'Self-Heal Kashif account to Karachi branch with active camps',
          child: OutlinedButton.icon(
            onPressed: () async {
              await LocalStorageService.healKashifAccount(syncToCloud: true);
              await _refreshUser();
              _snack('✅ Kashif account healed to Karachi with active camps!', success: true);
            },
            icon: const Icon(Icons.healing_rounded, size: 16),
            label: const Text('Heal Kashif'),
          ),
        ),
      if (_canManageUserAccess(data)) ...[
        IconButton(
          tooltip: 'Medical History',
          onPressed: () => StaffPatientLinkService.openStaffMedicalHistory(
            context,
            name: username,
            cnic: data['cnic']?.toString(),
            branchId: data['branchId']?.toString() ?? widget.branchId,
            role: role,
          ),
          icon: const Icon(Icons.medical_services_outlined),
        ),
        if (!isGuardian)
          IconButton(
            tooltip: isRevoked ? 'Restore Access' : 'Revoke Access',
            onPressed: () => _showRevokeAccessDialog(data, t),
            icon: Icon(
              isRevoked ? Icons.lock_open_rounded : Icons.lock_person_rounded,
              color: isRevoked ? c.success : c.warning,
            ),
          ),
        IconButton(
          tooltip: 'Delete User Permanently',
          onPressed: () => _deleteUser(data, t),
          icon: Icon(Icons.delete_outline_rounded, color: c.danger),
        ),
        Tooltip(
          message: 'Edit Profile & Credentials',
          child: FilledButton.icon(
            onPressed: () => _showEditDialog(data, t),
            icon: const Icon(GIcons.edit, size: 16),
            label: const Text('Edit'),
          ),
        ),
      ],
    ];
  }

  Widget _buildResponsiveBody(Map<String, dynamic> data, RoleThemeData t, {required bool isWide}) {
    final hasDoctor = (data['role'] as String?) != null &&
        ((data['role'] as String).toLowerCase() == 'doctor' ||
            (data['role'] as String).toLowerCase().contains('doc'));
    final hasDocs = data['identificationUrl'] != null || data['degreeUrl'] != null;
    final hasDispensary = _hasDispensaryOrCamps(data);
    const gap = SizedBox(height: Gsp.sp3);

    if (isWide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Start column (HR link, devices, access management)
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildLinkedEmployeeSection(data, t),
                gap,
                _buildActiveDeviceSection(data, t),
                gap,
                _buildRevokeAccessCard(data, t),
                if (_showBranchCreateGrant(data)) ...[gap, _buildBranchCreateGrantCard(data, t)],
              ],
            ),
          ),
          const SizedBox(width: Gsp.sp3),
          // End column (account info, dispensary/camps, contact, financials, medical, documents, audit)
          Expanded(
            flex: 7,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildInfoSection(data, t),
                if (hasDispensary) ...[
                  gap,
                  _buildDispensaryScheduleCard(data, t),
                ],
                gap,
                _buildContactSection(data, t),
                gap,
                _buildFinancialSection(data, t),
                if (hasDoctor) ...[
                  gap,
                  _buildMedicalSection(data, t),
                ],
                if (hasDocs) ...[
                  gap,
                  _buildDocumentsSection(data, t),
                ],
                gap,
                _buildMetaSection(data, t),
              ],
            ),
          ),
        ],
      );
    }

    // Narrow / mobile layout
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildInfoSection(data, t),
        if (hasDispensary) ...[
          gap,
          _buildDispensaryScheduleCard(data, t),
        ],
        gap,
        _buildLinkedEmployeeSection(data, t),
        gap,
        _buildContactSection(data, t),
        gap,
        _buildFinancialSection(data, t),
        if (hasDoctor) ...[
          gap,
          _buildMedicalSection(data, t),
        ],
        if (hasDocs) ...[
          gap,
          _buildDocumentsSection(data, t),
        ],
        gap,
        _buildActiveDeviceSection(data, t),
        gap,
        _buildMetaSection(data, t),
        gap,
        _buildRevokeAccessCard(data, t),
        if (_showBranchCreateGrant(data)) ...[gap, _buildBranchCreateGrantCard(data, t)],
      ],
    );
  }

  // ── Branch / camp creation grant (user rule 2026-12-04) ──────────────────
  // Only the Chairman sees and changes it, and only on HQ Manager accounts.
  bool _showBranchCreateGrant(Map<String, dynamic> data) =>
      BranchCreatePermission.canGrant() && BranchCreatePermission.canReceiveGrant(data);

  Widget _buildBranchCreateGrantCard(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;
    final granted = BranchCreatePermission.isGranted(data);
    final by = (data[BranchCreatePermission.grantedByField] ?? '').toString();
    final at = DateTime.tryParse((data[BranchCreatePermission.grantedAtField] ?? '').toString());
    final when = at == null ? '' : DateFormat('dd-MM-yyyy, hh:mm a').format(at.toLocal());
    return _card(t, 'Branch creation', Icons.add_business_rounded, [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text('May create branches and camps', style: GText.body1(c.textPrimary)),
        subtitle: Text(
          by.isEmpty
              ? 'Only the Chairman can change this.'
              : '${granted ? 'Allowed' : 'Taken back'} by $by${when.isEmpty ? '' : ' · $when'}',
          style: GText.caption(c.textSecondary),
        ),
        value: granted,
        onChanged: (v) => _setBranchCreateGrant(data, v),
      ),
    ]);
  }

  Future<void> _setBranchCreateGrant(Map<String, dynamic> data, bool allow) async {
    if (!BranchCreatePermission.canGrant() || !BranchCreatePermission.canReceiveGrant(data)) {
      _snack('Only the Chairman can change this.', error: true);
      return;
    }
    final me = LocalStorageService.getActiveUserData();
    final byName = (me['name'] ?? me['displayName'] ?? me['email'] ?? 'Chairman').toString();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final history = <dynamic>[
      ...((data['canCreateBranchesHistory'] as List?) ?? const []),
      {'allowed': allow, 'by': byName, 'byUid': (me['uid'] ?? '').toString(), 'at': nowIso},
    ];
    final updates = <String, dynamic>{
      BranchCreatePermission.grantField: allow,
      BranchCreatePermission.grantedByField: byName,
      BranchCreatePermission.grantedAtField: nowIso,
      'canCreateBranchesHistory': history,
    };
    try {
      await LocalStorageService.saveUserOffline(
        uid: widget.userId,
        branchId: widget.branchId,
        userData: {...data, ...updates, 'uid': widget.userId, 'branchId': widget.branchId},
      );
      try {
        await FinanceLocalStorage.logAction(
          branchId: widget.branchId,
          entityType: 'user',
          entityId: widget.userId,
          action: allow ? 'grant_branch_create' : 'revoke_branch_create',
          performedBy: byName,
          reason: allow
              ? 'Allowed to create branches and camps'
              : 'No longer allowed to create branches and camps',
        );
      } catch (_) {}
      if (mounted) {
        setState(() {});
        _snack(allow ? 'Allowed to create branches and camps.' : 'No longer allowed to create branches and camps.',
            success: true);
      }
    } catch (e) {
      if (mounted) _snack('Could not save: $e', error: true);
    }
  }

  bool _hasDispensaryOrCamps(Map<String, dynamic> data) {
    if (data['dispensaryIds'] is List && (data['dispensaryIds'] as List).isNotEmpty) return true;
    if (data['dispensaryId'] != null && data['dispensaryId'].toString().isNotEmpty) return true;
    if (data['campSchedule'] is List && (data['campSchedule'] as List).isNotEmpty) return true;
    final r = (data['role'] ?? '').toString().toLowerCase();
    if (r.contains('dis') || r.contains('camp') || r.contains('rec+dis')) return true;
    return false;
  }

  /// Record header: photo, name, status chips and quick actions (replaces the
  /// old coloured top banner and the "Profile Overview" card).
  Widget _buildProfileHeader(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;

    // Photo + name (were in the top banner)
    final displayName = resolveUserDisplayName(data);
    final photoRawRole = data['role'] as String? ?? '';
    final photoRole = photoRawRole.toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : photoRawRole.toUpperCase();
    final photoUrl = data['profilePictureUrl'] as String?;
    final initials = displayName.trim().isEmpty
        ? '?'
        : displayName
            .trim()
            .split(' ')
            .map((w) => w[0])
            .take(2)
            .join()
            .toUpperCase();

    // Overview (was the "Profile Overview" card)
    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true;
    final rawRole = (data['role'] as String? ?? 'User').trim();
    final role = rawRole.toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : rawRole.toUpperCase();
    final email = (data['email'] ?? '').toString().toLowerCase().trim();
    final username = (data['username'] ?? data['name'] ?? 'User').toString().trim();
    final uid = (data['uid'] ?? data['id'] ?? widget.userId).toString();
    final isKashif = email.contains('kashif') || username.toLowerCase() == 'kashif' || uid == 'e5I5hQJQNpe08MuKmOc937dcMR43';
    final branch = (branchName ?? data['branchId'] ?? widget.branchId).toString().toUpperCase();
    final isOnline = DeviceInfoService.isUserOnline(data, thresholdMinutes: 5);

    final linkedEmpId = (data['linkedEmployeeId'] ?? data['employeeId'])?.toString();
    final isHrLinked = linkedEmpId != null && linkedEmpId.isNotEmpty;

    Widget quickAction(IconData icon, String label, VoidCallback onTap) => TextButton.icon(
          onPressed: onTap,
          icon: Icon(icon, size: 16),
          label: Text(label),
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        );

    final avatar = GestureDetector(
      onTap: () => _showEnlargedPhotoDialog(context, displayName, photoUrl, photoRole, t),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Tooltip(
          message: 'Tap to enlarge profile photo',
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.brandSoft,
                  image: (photoUrl != null && photoUrl.isNotEmpty)
                      ? DecorationImage(
                          image: (photoUrl.startsWith('http://') || photoUrl.startsWith('https://'))
                              ? NetworkImage(photoUrl) as ImageProvider
                              : MemoryImage(ImageUploadService.decodeBase64ToBytes(photoUrl) ?? Uint8List(0)),
                          fit: BoxFit.cover)
                      : null,
                  border: Border.all(color: c.border),
                ),
                alignment: Alignment.center,
                child: (photoUrl == null || photoUrl.isEmpty)
                    ? Text(initials, style: GText.h3(c.brand))
                    : null,
              ),
              if (isOnline)
                PositionedDirectional(
                  end: 0,
                  bottom: 0,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: c.success,
                      shape: BoxShape.circle,
                      border: Border.all(color: c.surface, width: 2),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(Gsp.sp4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              avatar,
              const SizedBox(width: Gsp.sp4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.h3(c.textPrimary)),
                    Text(
                      '@$username • $branch',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.caption(c.textSecondary),
                    ),
                    const SizedBox(height: Gsp.sp2),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        OfficeErpChip(role, icon: Icons.badge_outlined),
                        OfficeErpChip(isRevoked ? 'REVOKED' : 'ACTIVE', color: isRevoked ? c.danger : c.success),
                        if (isOnline) OfficeErpChip('ONLINE NOW', icon: Icons.wifi_rounded, color: c.success),
                        OfficeErpChip(branch, icon: Icons.location_on_outlined),
                        if (isHrLinked)
                          OfficeErpChip('HR LINKED', icon: Icons.fingerprint_rounded, color: c.success)
                        else
                          OfficeErpChip('UNLINKED', icon: Icons.link_off_rounded, color: c.warning),
                        if (isKashif) OfficeErpChip('KARACHI DISPENSARY', icon: Icons.local_hospital_rounded, color: c.info),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: Gsp.sp3),
          Divider(height: 1, color: c.border),
          const SizedBox(height: Gsp.sp2),
          Wrap(
            spacing: Gsp.sp1,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(end: Gsp.sp2),
                child: Text('Quick actions', style: GText.caption(c.textMuted)),
              ),
              if (_canManageUserAccess(data)) ...[
                quickAction(Icons.edit_rounded, 'Edit Details', () => _showEditDialog(data, t)),
                if (isKashif)
                  quickAction(Icons.healing_rounded, 'Heal Kashif', () async {
                    await LocalStorageService.healKashifAccount(syncToCloud: true);
                    await _refreshUser();
                    _snack('✅ Kashif account successfully healed to Karachi with all camps!', success: true);
                  }),
              ],
              quickAction(
                Icons.medical_services_outlined,
                'Medical File',
                () => StaffPatientLinkService.openStaffMedicalHistory(
                  context,
                  name: resolveUserDisplayName(data),
                  cnic: data['cnic']?.toString(),
                  branchId: data['branchId']?.toString() ?? widget.branchId,
                  role: role,
                ),
              ),
              quickAction(Icons.copy_rounded, 'Copy User ID', () {
                Clipboard.setData(ClipboardData(text: uid));
                _snack('Copied User ID to clipboard', success: true);
              }),
              quickAction(Icons.refresh_rounded, 'Sync Fresh Data', _refreshUser),
            ],
          ),
        ],
      ),
    );
  }

  /// Small upper-case label above a group of rows inside a section.
  TextStyle _groupLabel(GComfortColors c) =>
      GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w600, letterSpacing: 0.5);

  Widget _buildDispensaryScheduleCard(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;
    final dispensaryIds = (data['dispensaryIds'] is List)
        ? (data['dispensaryIds'] as List).map((e) => e.toString()).toList()
        : (data['dispensaryId'] != null ? [data['dispensaryId'].toString()] : <String>[]);
    final scheduleList = (data['campSchedule'] is List)
        ? (data['campSchedule'] as List).whereType<Map>().toList()
        : <Map>[];

    final branch = (data['branchId'] ?? widget.branchId ?? '').toString();
    final activeCampId = CampSessionService.getActiveCamp(branch.isNotEmpty ? branch : null) ??
        (dispensaryIds.isNotEmpty ? dispensaryIds.first : 'saddar');
    final currentSession = CampSessionService.getCurrentSession(null, branch.isNotEmpty ? branch : null);
    final isMorning = currentSession.toLowerCase() == 'morning';

    return _card(
      t,
      'Dispensary Sessions & Camp Shifts',
      Icons.local_hospital_rounded,
      trailing: OfficeErpChip(isMorning ? 'MORNING SHIFT ACTIVE' : 'EVENING SHIFT ACTIVE', color: c.info),
      [
        // Active shift notice
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          decoration: BoxDecoration(
            color: c.info.withValues(alpha: 0.10),
            borderRadius: OfficeErp.radius,
            border: Border.all(color: c.info.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.access_time_filled_rounded, size: 16, color: c.info),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(
                  'Current Operating Shift: ${isMorning ? "Morning (10:00 AM – 01:00 PM)" : "Evening (05:00 PM – 08:00 PM)"} • Active Camp: ${CampSessionService.getCampLabel(activeCampId, branch.isNotEmpty ? branch : null)}',
                  style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Gsp.sp3),
        Text('ASSIGNED DISPENSARIES / CAMPS', style: _groupLabel(c)),
        const SizedBox(height: Gsp.sp2),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: dispensaryIds.map((cid) {
            final isCurrent = cid == activeCampId;
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: isCurrent ? c.brandSoft : c.surfaceSunken,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: isCurrent ? c.brand : c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isCurrent ? Icons.check_circle_rounded : Icons.location_on_outlined,
                    size: 14,
                    color: isCurrent ? c.brand : c.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    CampSessionService.getCampLabel(cid),
                    style: GText.label(isCurrent ? c.brand : c.textPrimary),
                  ),
                  if (isCurrent) ...[
                    const SizedBox(width: 6),
                    OfficeErpChip('ACTIVE', color: c.brand),
                  ],
                ],
              ),
            );
          }).toList(),
        ),
        if (scheduleList.isNotEmpty) ...[
          const SizedBox(height: Gsp.sp3),
          Text('DAILY SHIFT SCHEDULE', style: _groupLabel(c)),
          const SizedBox(height: Gsp.sp2),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                for (final (i, s) in scheduleList.indexed)
                  Builder(builder: (_) {
                    final cid = s['campId']?.toString() ?? '';
                    final session = (s['session'] ?? '').toString();
                    final start = (s['startTime'] ?? '').toString();
                    final end = (s['endTime'] ?? '').toString();
                    final isCurrent = cid == activeCampId;

                    return Container(
                      constraints: const BoxConstraints(minHeight: 40),
                      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 6),
                      decoration: BoxDecoration(
                        color: isCurrent ? c.brandSoft : null,
                        border: i == 0 ? null : Border(top: BorderSide(color: c.border)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            session.toLowerCase() == 'morning' ? Icons.wb_sunny_rounded : Icons.nightlight_round,
                            size: 16,
                            color: session.toLowerCase() == 'morning' ? c.warning : c.info,
                          ),
                          const SizedBox(width: Gsp.sp2),
                          Text('${session.toUpperCase()}:', style: GText.label(c.textPrimary)),
                          const SizedBox(width: Gsp.sp2),
                          Expanded(
                            child: Text(
                              CampSessionService.getCampLabel(cid),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GText.caption(isCurrent ? c.brand : c.textSecondary).copyWith(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Text(
                            '$start – $end',
                            style: GText.caption(c.textSecondary).copyWith(
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildInfoSection(
      Map<String, dynamic> data, RoleThemeData t) {
    final rawRole = (data['role'] as String? ?? 'N/A').trim();
    final role = rawRole.toLowerCase() == 'madrassa parent' ? 'GUARDIAN' : rawRole.toUpperCase();
    final bId = (branchName ?? data['branchId'] ?? widget.branchId).toString().toUpperCase();
    final hasPassword = (data['password'] != null && data['password'].toString().isNotEmpty) ||
        (data['passwordHash'] != null && data['passwordHash'].toString().isNotEmpty);

    return _card(
      t,
      'Account Credentials & Identity',
      Icons.badge_rounded,
      trailing: OfficeErpChip(role),
      [
        LayoutBuilder(
          builder: (context, constraints) {
            final is2Col = constraints.maxWidth >= 520;
            if (is2Col) {
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: _infoRow(t, 'User ID', widget.userId, Icons.fingerprint_rounded)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: _infoRow(t, 'Username', data['username'] ?? 'N/A', Icons.alternate_email_rounded)),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(child: _infoRow(t, 'Email Address', data['email'] ?? 'N/A', Icons.mail_outline_rounded)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: _infoRow(t, 'Assigned Role', role, Icons.admin_panel_settings_outlined)),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(child: _infoRow(t, 'Branch Location', bId, Icons.location_on_outlined)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: _infoRow(t, 'Offline Password', hasPassword ? 'Configured' : 'Default (1122)', Icons.password_rounded, copyable: false)),
                    ],
                  ),
                ],
              );
            }
            return Column(
              children: [
                _infoRow(t, 'User ID', widget.userId, Icons.fingerprint_rounded),
                _infoRow(t, 'Username', data['username'] ?? 'N/A', Icons.alternate_email_rounded),
                _infoRow(t, 'Email Address', data['email'] ?? 'N/A', Icons.mail_outline_rounded),
                _infoRow(t, 'Assigned Role', role, Icons.admin_panel_settings_outlined),
                _infoRow(t, 'Branch Location', bId, Icons.location_on_outlined),
                _infoRow(t, 'Offline Password', hasPassword ? 'Configured' : 'Default (1122)', Icons.password_rounded, copyable: false),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildContactSection(
      Map<String, dynamic> data, RoleThemeData t) {
    return _card(
      t,
      'Contact & Location',
      Icons.contact_phone_rounded,
      [
        LayoutBuilder(
          builder: (context, constraints) {
            final is2Col = constraints.maxWidth >= 520;
            if (is2Col) {
              return Column(
                children: [
                  Row(
                    children: [
                      Expanded(child: _infoRow(t, 'Phone Number', data['phone'] ?? 'N/A', Icons.phone_outlined)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: _infoRow(t, 'National ID / CNIC', data['identification'] ?? data['cnic'] ?? 'N/A', Icons.credit_card_outlined)),
                    ],
                  ),
                  Row(
                    children: [
                      Expanded(child: _infoRow(t, 'Assigned Branch', branchName ?? widget.branchId, Icons.location_on_outlined)),
                      const SizedBox(width: Gsp.sp4),
                      Expanded(child: _infoRow(t, 'Residential Address', data['address'] ?? 'N/A', Icons.home_outlined)),
                    ],
                  ),
                ],
              );
            }
            return Column(
              children: [
                _infoRow(t, 'Phone Number', data['phone'] ?? 'N/A', Icons.phone_outlined),
                _infoRow(t, 'National ID / CNIC', data['identification'] ?? data['cnic'] ?? 'N/A', Icons.credit_card_outlined),
                _infoRow(t, 'Assigned Branch', branchName ?? widget.branchId, Icons.location_on_outlined),
                _infoRow(t, 'Residential Address', data['address'] ?? 'N/A', Icons.home_outlined),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildLinkedEmployeeSection(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;
    final linkedEmpId = (data['linkedEmployeeId'] ?? data['employeeId'])?.toString();
    Map<String, dynamic>? emp;
    if (linkedEmpId != null && linkedEmpId.isNotEmpty) {
      emp = FinanceLocalStorage.getEmployee(linkedEmpId);
      if (emp == null && Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final raw = Hive.box(LocalStorageService.employeesBox).get(linkedEmpId);
        if (raw is Map) emp = Map<String, dynamic>.from(raw);
      }
    }

    final isLinked = emp != null && emp.isNotEmpty;

    return _card(
      t,
      'HR Employee & Attendance Link',
      Icons.badge_outlined,
      [
        if (isLinked) ...[
          _infoRow(t, 'Employee ID', emp['id']?.toString() ?? emp['localId']?.toString() ?? linkedEmpId ?? 'N/A', Icons.fingerprint_rounded),
          _infoRow(t, 'Staff Name', emp['name']?.toString() ?? 'N/A', Icons.person_outline),
          _infoRow(t, 'Designation', emp['designation']?.toString() ?? emp['role']?.toString() ?? 'N/A', Icons.work_outline),
          _infoRow(t, 'Department', emp['department']?.toString() ?? 'N/A', Icons.business_outlined),
          _infoRow(t, 'Base Salary', 'PKR ${NumberFormat('#,###').format((emp['currentSalary'] as num?)?.toDouble() ?? 0.0)}', Icons.payments_outlined),
          _infoRow(t, 'Attendance Status', (emp['isActive'] != false) ? 'Active on Roster' : 'Inactive / Offboarded', Icons.check_circle_outline),
          const SizedBox(height: Gsp.sp3),
          Wrap(
            spacing: Gsp.sp2,
            runSpacing: Gsp.sp2,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                label: const Text('Change Link'),
                onPressed: () => _showManualLinkEmployeeDialog(data, t),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.danger,
                  side: BorderSide(color: c.danger.withValues(alpha: 0.5)),
                ),
                icon: const Icon(Icons.link_off_rounded, size: 16),
                label: const Text('Unlink Employee'),
                onPressed: () => _confirmUnlinkEmployee(data, linkedEmpId, t),
              ),
            ],
          ),
        ] else ...[
          Container(
            padding: const EdgeInsets.all(Gsp.sp3),
            decoration: BoxDecoration(
              color: c.warning.withValues(alpha: 0.10),
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.warning.withValues(alpha: 0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.warning_amber_rounded, color: c.warning, size: 18),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('No Linked HR Profile', style: GText.label(c.textPrimary)),
                      const SizedBox(height: 2),
                      Text(
                        'This login user is not attached to an Employee record. It will not appear in attendance, staff payroll, or biometrics until linked.',
                        style: GText.caption(c.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: Gsp.sp3),
          Wrap(
            spacing: Gsp.sp2,
            runSpacing: Gsp.sp2,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.link_rounded, size: 16),
                label: const Text('Link Existing'),
                onPressed: () => _showManualLinkEmployeeDialog(data, t),
              ),
              FilledButton.icon(
                icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
                label: const Text('Create & Link'),
                onPressed: () => _showManualCreateEmployeeDialog(data, t),
              ),
            ],
          ),
        ],
      ],
    );
  }

  void _showManualLinkEmployeeDialog(Map<String, dynamic> data, RoleThemeData t) {
    final allEmployees = FinanceLocalStorage.getEmployees('all');
    String? selectedId;
    String search = '';

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDState) {
          final filtered = allEmployees.where((e) {
            final name = (e['name'] ?? '').toString().toLowerCase();
            final id = (e['id'] ?? e['localId'] ?? '').toString().toLowerCase();
            final dept = (e['department'] ?? '').toString().toLowerCase();
            final q = search.toLowerCase().trim();
            return q.isEmpty || name.contains(q) || id.contains(q) || dept.contains(q);
          }).toList();

          final c = ctx.comfort;
          return _UdDialog(
            icon: Icons.link_rounded,
            tone: c.info,
            title: 'Link User to Employee',
            onClose: () => Navigator.pop(dialogCtx),
            maxWidth: 560,
            scroll: false,
            body: SizedBox(
              height: 400,
              child: Column(
                children: [
                  TextField(
                    style: TextStyle(color: c.textPrimary, fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'Search employees by name, department, or ID...',
                      prefixIcon: Icon(Icons.search, size: 18),
                      isDense: true,
                    ),
                    onChanged: (val) => setDState(() => search = val),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: OfficeErp.radius,
                        border: Border.all(color: c.border),
                      ),
                      child: filtered.isEmpty
                          ? Center(child: Text('No employees found.', style: TextStyle(color: c.textSecondary)))
                          : ListView.builder(
                              itemCount: filtered.length,
                              itemBuilder: (ctx, idx) {
                                final c = ctx.comfort;
                                final emp = filtered[idx];
                                final empId = emp['id']?.toString() ?? emp['localId']?.toString() ?? '';
                                final isSelected = selectedId == empId;

                                return DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border(bottom: BorderSide(color: c.border)),
                                  ),
                                  child: ListTile(
                                    dense: true,
                                    selected: isSelected,
                                    selectedTileColor: c.brandSoft,
                                    leading: CircleAvatar(
                                      radius: 16,
                                      backgroundColor: isSelected ? c.brand : c.surfaceSunken,
                                      child: Text(
                                        (emp['name']?.toString() ?? '?').isNotEmpty ? (emp['name']?.toString() ?? '?')[0].toUpperCase() : '?',
                                        style: TextStyle(color: isSelected ? c.onBrand : c.textPrimary, fontWeight: FontWeight.bold, fontSize: 12),
                                      ),
                                    ),
                                    title: Text(emp['name']?.toString() ?? 'Unnamed', style: TextStyle(fontWeight: FontWeight.w600, color: c.textPrimary, fontSize: 13)),
                                    subtitle: Text('${emp['department'] ?? 'General'} • ${emp['designation'] ?? emp['role'] ?? 'Staff'} (ID: $empId)', style: TextStyle(color: c.textSecondary, fontSize: 11)),
                                    trailing: isSelected ? Icon(Icons.check_circle, color: c.brand, size: 20) : null,
                                    onTap: () => setDState(() => selectedId = empId),
                                  ),
                                );
                              },
                            ),
                    ),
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
                onPressed: selectedId == null
                    ? null
                    : () async {
                        Navigator.pop(dialogCtx);
                        final success = await FinanceLocalStorage.linkUserToEmployee(
                          userId: widget.userId,
                          employeeId: selectedId ?? '',
                        );
                        if (success) {
                          setState(() {
                            data['linkedEmployeeId'] = selectedId;
                            data['employeeId'] = selectedId;
                          });
                          _snack('✅ Successfully linked User to Employee $selectedId!', success: true);
                        } else {
                          _snack('❌ Failed to link Employee.', error: true);
                        }
                      },
                child: const Text('Link Selected Employee'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showManualCreateEmployeeDialog(Map<String, dynamic> data, RoleThemeData t) {
    final nameCtrl = TextEditingController(text: data['name'] ?? data['username'] ?? '');
    final cnicCtrl = TextEditingController(text: data['cnic'] ?? data['identification'] ?? '');
    final phoneCtrl = TextEditingController(text: data['phone'] ?? '');
    final roleCtrl = TextEditingController(text: data['role'] ?? 'Staff');
    final salaryCtrl = TextEditingController(text: (data['salary'] ?? data['baseSalary'] ?? '30000').toString());
    final bankCtrl = TextEditingController(text: data['bankName'] ?? 'Meezan Bank Limited');
    final accountCtrl = TextEditingController(text: data['bankAccount'] ?? '');
    String selectedDept = 'Office';
    String selectedBranch = widget.branchId.isNotEmpty && widget.branchId != 'all' ? widget.branchId : 'gujrat';

    final depts = ['Administration Staff', 'Dispensary', 'Office', 'Madrassa', 'School', 'Dasterkhwaan', 'Welfare', 'Security', 'Maintenance'];

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (ctx, setDState) {
          final c = ctx.comfort;
          return _UdDialog(
            icon: Icons.person_add_alt_1_rounded,
            title: 'Create & Link Employee Profile',
            onClose: () => Navigator.pop(dialogCtx),
            maxWidth: 560,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  style: TextStyle(fontSize: 13, color: c.textPrimary),
                  decoration: const InputDecoration(labelText: 'Employee Full Name *'),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: selectedDept,
                        decoration: const InputDecoration(labelText: 'Department'),
                        items: depts.map((d) => DropdownMenuItem(value: d, child: Text(d, style: const TextStyle(fontSize: 12)))).toList(),
                        onChanged: (val) { if (val != null) setDState(() => selectedDept = val); },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: roleCtrl,
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: const InputDecoration(labelText: 'Designation / Role'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: cnicCtrl,
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: const InputDecoration(labelText: 'CNIC / ID'),
                        inputFormatters: [CNICInputFormatter()],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: phoneCtrl,
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: const InputDecoration(labelText: 'Phone'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: salaryCtrl,
                  style: TextStyle(fontSize: 13, color: c.textPrimary),
                  decoration: const InputDecoration(labelText: 'Base Salary (PKR) *'),
                  keyboardType: TextInputType.number,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: bankCtrl,
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: const InputDecoration(labelText: 'Bank Name'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: accountCtrl,
                        style: TextStyle(fontSize: 13, color: c.textPrimary),
                        decoration: const InputDecoration(labelText: 'Account / IBAN'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () async {
                  if (nameCtrl.text.trim().isEmpty) {
                    _snack('Please enter employee name.', error: true);
                    return;
                  }
                  final salary = double.tryParse(salaryCtrl.text.trim()) ?? 0.0;
                  final newEmpId = 'emp_${DateTime.now().millisecondsSinceEpoch}';

                  final empData = <String, dynamic>{
                    'localId': newEmpId,
                    'id': newEmpId,
                    'name': nameCtrl.text.trim(),
                    'role': roleCtrl.text.trim(),
                    'designation': roleCtrl.text.trim(),
                    'department': selectedDept,
                    'branchId': selectedBranch,
                    'cnic': cnicCtrl.text.trim(),
                    'phone': phoneCtrl.text.trim(),
                    'currentSalary': salary,
                    'baseSalary': salary,
                    'bankName': bankCtrl.text.trim(),
                    'bankAccount': accountCtrl.text.trim(),
                    'isActive': true,
                    'joiningDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
                    'userId': widget.userId,
                    'linkedUserId': widget.userId,
                  };

                  Navigator.pop(dialogCtx);
                  await FinanceLocalStorage.saveEmployee(
                    branchId: selectedBranch,
                    data: empData,
                    performedBy: LocalStorageService.getActiveUsername(),
                  );
                  await FinanceLocalStorage.linkUserToEmployee(
                    userId: widget.userId,
                    employeeId: newEmpId,
                  );

                  setState(() {
                    data['linkedEmployeeId'] = newEmpId;
                    data['employeeId'] = newEmpId;
                  });
                  _snack('✅ Created and linked Employee $newEmpId successfully!', success: true);
                },
                child: const Text('Save & Link Employee'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _confirmUnlinkEmployee(Map<String, dynamic> data, String? empId, RoleThemeData t) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => _UdDialog(
        icon: Icons.link_off_rounded,
        tone: dialogCtx.comfort.danger,
        title: 'Unlink Employee Profile',
        maxWidth: 460,
        body: Text(
          'Are you sure you want to disconnect this login User from Employee profile ($empId)?\n\nThe employee profile will remain intact in HR records, but will no longer be attached to this login account.',
          style: TextStyle(color: dialogCtx.comfort.textSecondary, fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: dialogCtx.comfort.danger,
              foregroundColor: dialogCtx.comfort.onBrand,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final success = await FinanceLocalStorage.unlinkUserAndEmployee(
        userId: widget.userId,
        employeeId: empId,
      );
      if (success) {
        setState(() {
          data.remove('linkedEmployeeId');
          data.remove('employeeId');
        });
        _snack('✅ Successfully unlinked Employee profile.', success: true);
      } else {
        _snack('❌ Failed to unlink Employee profile.', error: true);
      }
    }
  }

  Widget _buildFinancialSection(
      Map<String, dynamic> data, RoleThemeData t) {
    return _card(t, 'Financial',
        Icons.account_balance_wallet_outlined, [
      _infoRow(t, 'Bank', data['bankName'] ?? 'N/A',
          Icons.account_balance_outlined),
      _infoRow(t, 'Account No.',
          data['bankAccount'] ?? 'N/A', Icons.numbers_outlined),
      if (data['salary'] != null)
        _infoRow(t, 'Salary', 'PKR ${data['salary']}',
            Icons.payments_outlined),
    ]);
  }

  Widget _buildMedicalSection(
      Map<String, dynamic> data, RoleThemeData t) {
    return _card(t, 'Medical', Icons.local_hospital_outlined, [
      _infoRow(t, 'Degree', data['degree'] ?? 'N/A',
          Icons.school_outlined),
    ]);
  }

  Widget _buildDocumentsSection(
      Map<String, dynamic> data, RoleThemeData t) {
    return _card(t, 'Documents', Icons.folder_outlined, [
      if (data['identificationUrl'] != null)
        _docRow(t, 'Identification',
            data['identificationUrl'] as String),
      if (data['degreeUrl'] != null)
        _docRow(t, 'Degree Certificate',
            data['degreeUrl'] as String),
    ]);
  }

  Future<Map<String, dynamic>?>? _deviceInfoFuture;

  Widget _buildActiveDeviceSection(Map<String, dynamic> data, RoleThemeData t) {
    Map<String, dynamic>? deviceInfo = (data['lastDeviceInfo'] != null && data['lastDeviceInfo'] is Map)
        ? Map<String, dynamic>.from(data['lastDeviceInfo'] as Map)
        : ((data['deviceInfo'] != null && data['deviceInfo'] is Map)
            ? Map<String, dynamic>.from(data['deviceInfo'] as Map)
            : null);

    if (deviceInfo == null) {
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final u = Hive.box(LocalStorageService.usersBox).get(widget.userId);
        if (u is Map && u['lastDeviceInfo'] is Map) {
          deviceInfo = Map<String, dynamic>.from(u['lastDeviceInfo'] as Map);
        }
      }
    }

    if (deviceInfo == null && widget.userId.isNotEmpty) {
      _deviceInfoFuture ??= () async {
        try {
          final doc = await FirebaseFirestore.instance.collection('users').doc(widget.userId).get().timeout(const Duration(seconds: 4));
          if (doc.exists && doc.data() != null && doc.data()!['lastDeviceInfo'] is Map) {
            return Map<String, dynamic>.from(doc.data()!['lastDeviceInfo'] as Map);
          }
          final sDoc = await FirebaseFirestore.instance.collection('user_sessions').doc(widget.userId).get().timeout(const Duration(seconds: 4));
          if (sDoc.exists && sDoc.data() != null) {
            return Map<String, dynamic>.from(sDoc.data()!);
          }
        } catch (_) {}
        return null;
      }();

      return FutureBuilder<Map<String, dynamic>?>(
        future: _deviceInfoFuture,
        builder: (context, snapshot) {
          return _renderDeviceCard(snapshot.data, t, userDoc: data);
        },
      );
    }

    return _renderDeviceCard(deviceInfo, t, userDoc: data);
  }

  Widget _renderDeviceCard(Map<String, dynamic>? deviceInfo, RoleThemeData t, {Map<String, dynamic>? userDoc}) {
    final c = context.comfort;
    final platform = deviceInfo?['platform']?.toString() ?? 'N/A';
    final browser = deviceInfo?['browser']?.toString() ?? 'N/A';
    final os = deviceInfo?['os']?.toString() ?? 'N/A';
    final deviceName = deviceInfo?['deviceName']?.toString() ?? deviceInfo?['deviceModel']?.toString() ?? 'N/A';
    final deviceModel = deviceInfo?['deviceModel']?.toString() ?? 'N/A';
    final appVersion = deviceInfo?['appVersion']?.toString() ?? AutoUpdateService.currentVersion;
    final isOnline = deviceInfo?['isOnline'] as bool? ?? widget.isOnline;

    final Map<String, dynamic>? devicesMap = (userDoc != null && userDoc['devices'] is Map)
        ? Map<String, dynamic>.from(userDoc['devices'] as Map)
        : null;

    return _card(
      t,
      'Active Device & Session History',
      Icons.devices_rounded,
      [
        if (deviceInfo != null) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp2),
            child: Row(
              children: [
                Text('Active Badge:', style: GText.caption(c.textSecondary)),
                const SizedBox(width: Gsp.sp3),
                DeviceBadgeWidget(deviceInfo: deviceInfo),
              ],
            ),
          ),
          _infoRow(t, 'App Version', 'v$appVersion', Icons.verified_rounded),
          _infoRow(t, 'Platform', platform, Icons.computer_rounded),
          _infoRow(t, 'Browser / App', browser, Icons.language_rounded),
          _infoRow(t, 'Operating System', os, Icons.phonelink_setup_rounded),
          _infoRow(t, 'Device / PC Name', deviceName, Icons.badge_outlined),
          if (deviceModel != deviceName && deviceModel.isNotEmpty && deviceModel != 'N/A')
            _infoRow(t, 'Hardware Model', deviceModel, Icons.memory_rounded),
          _infoRow(t, 'Status', isOnline ? 'ONLINE NOW' : 'Offline', isOnline ? Icons.wifi_rounded : Icons.wifi_off_rounded),
          if (devicesMap != null && devicesMap.length > 1) ...[
            const SizedBox(height: Gsp.sp3),
            Text('All Transitioned Devices (${devicesMap.length}):', style: GText.label(c.textPrimary)),
            const SizedBox(height: Gsp.sp2),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: devicesMap.values.map((dev) {
                if (dev is Map) {
                  return DeviceBadgeWidget(deviceInfo: Map<String, dynamic>.from(dev));
                }
                return const SizedBox.shrink();
              }).toList(),
            ),
          ],
        ] else ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
            child: Text(
              'No active device session recorded yet. Session info will automatically record once the user opens or logs into the app.',
              style: GText.caption(c.textMuted),
            ),
          ),
        ]
      ],
    );
  }

  Widget _buildMetaSection(
      Map<String, dynamic> data, RoleThemeData t) {
    String joined = 'N/A';
    final rawCreated = data['createdAt'] ?? data['createdAtLocal'];
    if (rawCreated is Timestamp) {
      joined = DateFormat('dd-MM-yyyy, hh:mm a').format(rawCreated.toDate());
    } else if (rawCreated is String && rawCreated.isNotEmpty) {
      final dt = DateTime.tryParse(rawCreated);
      if (dt != null) {
        joined = DateFormat('dd-MM-yyyy, hh:mm a').format(dt);
      } else {
        joined = rawCreated;
      }
    }

    final createdByName = (data['createdByName'] ?? data['createdBy'] ?? '').toString().trim();
    final createdByRole = (data['createdByRole'] ?? '').toString().trim();
    final creatorDisplay = createdByName.isNotEmpty
        ? (createdByRole.isNotEmpty ? '$createdByName ($createdByRole)' : createdByName)
        : 'System / Pre-configured';

    final lastLoginRaw = data['lastLoginAt'] ?? data['lastOnlineAt'] ?? data['updatedAt'];
    String lastLoginText = 'Never / Not Available';
    if (lastLoginRaw is Timestamp) {
      lastLoginText = DateFormat('dd-MM-yyyy, hh:mm a').format(lastLoginRaw.toDate());
    } else if (lastLoginRaw is String && lastLoginRaw.isNotEmpty) {
      final parsed = DateTime.tryParse(lastLoginRaw);
      if (parsed != null) {
        lastLoginText = DateFormat('dd-MM-yyyy, hh:mm a').format(parsed);
      } else {
        lastLoginText = lastLoginRaw;
      }
    }

    final uid = (data['uid'] ?? data['id'] ?? widget.userId).toString();

    return _card(t, 'Account & Audit Trail', Icons.admin_panel_settings_outlined, [
      _infoRow(t, 'Account Created', joined, Icons.calendar_today_outlined),
      _infoRow(t, 'Created By', creatorDisplay, Icons.person_add_alt_1_outlined),
      _infoRow(t, 'User ID', uid, Icons.fingerprint_rounded),
      _infoRow(t, 'Last Activity', lastLoginText, Icons.access_time_rounded),
    ]);
  }

  /// One bordered section: small icon + title (+ trailing), hairline, rows.
  Widget _card(RoleThemeData t, String title, IconData icon,
      List<Widget> children, {Widget? trailing}) {
    final c = context.comfort;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.textSecondary),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text(title, style: GText.body1Bold(c.textPrimary))),
                if (trailing != null) trailing,
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp1, Gsp.sp4, Gsp.sp3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ],
      ),
    );
  }

  /// Dense label / value row with a hairline under it and an optional copy button.
  Widget _infoRow(RoleThemeData t, String label, String value,
      IconData icon, {bool copyable = true}) {
    final c = context.comfort;
    final canCopy = copyable && value.isNotEmpty && value != 'N/A' && value != '?';
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 16, color: c.textMuted),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: GText.caption(c.textMuted)),
                const SizedBox(height: 1),
                Text(value, style: GText.body2Bold(c.textPrimary)),
              ],
            ),
          ),
          if (canCopy)
            IconButton(
              tooltip: 'Copy $label',
              visualDensity: VisualDensity.compact,
              iconSize: 15,
              icon: Icon(GIcons.copy, color: c.textMuted),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: value));
                AppToast.showSnackBar(context,
                  SnackBar(
                    content: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.check_circle_rounded, color: context.comfort.onBrand, size: 16),
                        const SizedBox(width: 8),
                        Text('Copied $label to clipboard', style: const TextStyle(fontSize: 12.5)),
                      ],
                    ),
                    duration: const Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _docRow(RoleThemeData t, String label, String url) {
    final c = context.comfort;
    final isPdf = url.toLowerCase().contains('.pdf');
    Widget placeholder(IconData icon) => Container(
          height: 80,
          color: c.surfaceSunken,
          alignment: Alignment.center,
          child: Icon(icon, color: c.textMuted),
        );
    return Padding(
      padding: const EdgeInsets.only(top: Gsp.sp2, bottom: Gsp.sp2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: Gsp.sp2),
          if (!isPdf)
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: OfficeErp.radius,
                border: Border.all(color: c.border),
              ),
              child: (url.startsWith('http://') || url.startsWith('https://'))
                  ? Image.network(
                      url,
                      height: 160,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => placeholder(Icons.broken_image_outlined),
                    )
                  : (() {
                      final b64Bytes = ImageUploadService.decodeBase64ToBytes(url);
                      if (b64Bytes != null) {
                        return Image.memory(
                          b64Bytes,
                          height: 160,
                          width: double.infinity,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => placeholder(Icons.broken_image_outlined),
                        );
                      }
                      return placeholder(Icons.insert_drive_file_outlined);
                    })(),
            )
          else
            InkWell(
              borderRadius: OfficeErp.radius,
              onTap: () async {
                final uri = Uri.parse(url);
                if (await canLaunchUrl(uri)) launchUrl(uri);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp3),
                decoration: BoxDecoration(
                    color: c.surfaceSunken,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.border)),
                child: Row(children: [
                  Icon(Icons.picture_as_pdf_rounded, color: c.danger, size: 20),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(child: Text('View PDF', style: GText.label(c.textPrimary))),
                  Icon(GIcons.openExternal, color: c.textMuted, size: 16),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  // ── Edit form helpers ──

  /// Loads all available branches for the edit dialog branch dropdown.
  Future<List<Map<String, dynamic>>> _loadAvailableBranchesForEdit() async {
    final result = <Map<String, dynamic>>[];
    final seen = <String>{};
    try {
      // Try Hive branches box first (fastest)
      final branchesBox = LocalStorageService.branchesBox;
      if (Hive.isBoxOpen(branchesBox)) {
        for (final val in BranchRecords.all()) {
          {
            final id = (val['id'] ?? '').toString().toLowerCase().trim();
            if (id.isNotEmpty && id != 'all' && id != 'global' && !seen.contains(id)) {
              seen.add(id);
              result.add({'id': id, 'name': (val['name'] ?? id).toString()});
            }
          }
        }
      }
    } catch (_) {}
    // Fallback to Firestore if Hive has no entries
    if (result.isEmpty) {
      try {
        final snap = await FirebaseFirestore.instance
            .collection('branches')
            .get()
            .timeout(const Duration(seconds: 5));
        for (final doc in snap.docs) {
          final id = doc.id.toLowerCase().trim();
          if (id.isNotEmpty && !seen.contains(id)) {
            seen.add(id);
            result.add({'id': id, 'name': (doc.data()['name'] ?? id).toString()});
          }
        }
      } catch (_) {}
    }
    // Always include current widget branchId as a minimum option
    if (widget.branchId.isNotEmpty && widget.branchId != 'global' && !seen.contains(widget.branchId)) {
      result.add({'id': widget.branchId, 'name': widget.branchId.toUpperCase()});
    }
    return result;
  }

  Widget _editField(RoleThemeData t, TextEditingController ctrl,
      String label, IconData icon,
      {TextInputType? type,
      List<TextInputFormatter>? formatters,
      int? maxLen,
      int maxLines = 1,
      bool obscure = false,
      String? Function(String?)? validator}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextFormField(
        controller: ctrl,
        obscureText: obscure,
        keyboardType: type,
        inputFormatters: formatters,
        maxLength: maxLen,
        maxLines: maxLines,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon, size: 20),
          counterText: '',
          errorStyle: const TextStyle(fontSize: 11),
        ),
        validator: validator,
      ),
    );
  }

  Widget _editDropdown({
    required RoleThemeData t,
    required String? value,
    required String label,
    required IconData icon,
    required List<String> items,
    required Function(String?) onChanged,
  }) {
    final effectiveItems = List<String>.from(items);
    if (value != null && value.isNotEmpty && !effectiveItems.any((e) => e.toLowerCase() == value.toLowerCase())) {
      effectiveItems.add(value);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        hint: Text(label, style: const TextStyle(fontSize: 13)),
        isExpanded: true,
        icon: const Icon(Icons.keyboard_arrow_down_rounded),
        decoration: InputDecoration(
          prefixIcon: Icon(icon, size: 20),
        ),
        items: effectiveItems
            .map((e) => DropdownMenuItem(
                value: e,
                child: Text(e, style: const TextStyle(fontSize: 14))))
            .toList(),
        onChanged: onChanged,
        validator: (v) => v == null ? 'Select $label' : null,
      ),
    );
  }

  Widget _editRoleDropdown({
    required RoleThemeData t,
    required String? value,
    required List<Map<String, dynamic>> roles,
    required Function(String?) onChanged,
  }) {
    Widget roleBadge(String text, Color color) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(6)),
          child: Text(text,
              style: TextStyle(
                  fontSize: 10.5,
                  color: color,
                  fontWeight: FontWeight.w600)),
        );

    final effectiveRoles = List<Map<String, dynamic>>.from(roles);
    if (value != null && value.isNotEmpty && !effectiveRoles.any((r) => r['value'].toString().toLowerCase() == value.toLowerCase())) {
      effectiveRoles.add({
        'value': value,
        'label': value,
        'type': value.toLowerCase().contains('madrassa') ? 'madrassa' : 'normal',
        'icon': Icons.person_rounded,
      });
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        value: value,
        icon: const Icon(Icons.keyboard_arrow_down_rounded),
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Assign System Role',
          prefixIcon: Icon(Icons.admin_panel_settings_outlined, size: 20),
          errorStyle: TextStyle(fontSize: 11),
        ),
        selectedItemBuilder: (context) => effectiveRoles.map((role) {
          final c = context.comfort;
          return Row(
            children: [
              Icon(role['icon'] as IconData, color: c.textSecondary, size: 18),
              const SizedBox(width: 10),
              Text(role['label'] as String,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: c.textPrimary)),
            ],
          );
        }).toList(),
        items: effectiveRoles.map((role) {
          final type = role['type'] as String;
          final isCrown = type == 'crown';
          final isShield = type == 'shield';
          final isMadrassa = type == 'madrassa';
          final isHybrid = type == 'hybrid';

          return DropdownMenuItem<String>(
            value: role['value'] as String,
            child: Builder(
              builder: (itemCtx) {
                final c = itemCtx.comfort;
                return Row(
                  children: [
                    Icon(role['icon'] as IconData,
                        color: c.textSecondary, size: 18),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(role['label'] as String,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: c.textPrimary)),
                    ),
                    if (isCrown) roleBadge('Authority', c.brand),
                    if (isShield) roleBadge('Server', c.info),
                    if (isMadrassa) roleBadge('Madrassa', c.info),
                    if (isHybrid) roleBadge('Hybrid', c.textSecondary),
                  ],
                );
              },
            ),
          );
        }).toList(),
        onChanged: onChanged,
        validator: (v) => v == null ? 'Role is mandatory' : null,
      ),
    );
  }

  Widget _uploadTile(RoleThemeData t, String label, XFile? file,
      Function(XFile?) onPicked) {
    final has = file != null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onTap: () async {
          final source = await ImageUploadService.showSourceDialog(context, title: 'Select Image / File Source');
          if (source == null) return;
          final b64 = await ImageUploadService.pickAndProcessImage(source: source);
          if (b64 != null && b64.isNotEmpty) {
            onPicked(XFile(b64));
          }
        },
        child: Builder(builder: (tileCtx) {
          final c = tileCtx.comfort;
          return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: has ? c.success : c.border),
          ),
          child: Row(children: [
            Icon(
                has
                    ? Icons.check_circle_rounded
                    : Icons.upload_file_rounded,
                color: has ? c.success : c.textMuted,
                size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: c.textPrimary)),
                    if (has)
                      Text(file.name,
                          style: TextStyle(
                              fontSize: 11, color: c.textSecondary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                  ]),
            ),
            Text(has ? 'Change' : 'Upload',
                style: TextStyle(
                    fontSize: 12,
                    color: c.brand,
                    fontWeight: FontWeight.w600)),
          ]),
        );
        }),
      ),
    );
  }

  Future<void> _showGuardianStatusDialog(Map<String, dynamic> data, RoleThemeData t) async {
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
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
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
                          decoration: BoxDecoration(
                            color: currentTone.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(currentOpt['icon'] as IconData, color: currentTone, size: 18),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Madrassa Guardian Status',
                                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Update enrolment status for @${data['username'] ?? 'Guardian'}',
                                style: TextStyle(fontSize: 12, color: c.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  // Body
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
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
                    ),
                  ),
                  // Footer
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
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Update Status'),
                        ),
                      ],
                    ),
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
        uid: widget.userId,
        branchId: widget.branchId,
        userData: {...data, ...updates, 'uid': widget.userId, 'branchId': widget.branchId},
      );

      if (widget.isOnline && !widget.userId.startsWith('local-')) {
        await FirebaseFirestore.instance.collection('users').doc(widget.userId).set(updates, SetOptions(merge: true));
        if (widget.branchId.isNotEmpty && widget.branchId != 'all') {
          await FirebaseFirestore.instance.collection('branches').doc(widget.branchId).collection('users').doc(widget.userId).set(updates, SetOptions(merge: true));
        }
      }

      if (mounted) {
        setState(() {});
        _snack('Guardian status updated to ${selectedStatus.replaceAll('_', ' ').toUpperCase()}', success: true);
      }
    } catch (e) {
      if (mounted) {
        _snack('Failed to update status: $e', error: true);
      }
    }
  }

  Widget _buildRevokeAccessCard(Map<String, dynamic> data, RoleThemeData t) {
    final c = context.comfort;
    final rawRole = (data['role'] as String? ?? '').toLowerCase();
    final isGuardian = rawRole == 'madrassa parent' || rawRole == 'madrassa guardian';
    final canManageAccess = _canManageUserAccess(data);

    if (!canManageAccess) {
      return const SizedBox.shrink();
    }

    if (isGuardian) {
      return _card(
        t,
        'Madrassa Family / Guardian Portal',
        Icons.family_restroom_rounded,
        [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
            child: Text(
              'Guardian accounts are linked to student profiles. Historical records remain read-only when students leave, complete Hifz, or archive.',
              style: GText.caption(c.textSecondary),
            ),
          ),
          const SizedBox(height: Gsp.sp2),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: () => _showGuardianStatusDialog(data, t),
              icon: const Icon(Icons.school_rounded, size: 16),
              label: const Text('Update Student / Guardian Status'),
            ),
          ),
        ],
      );
    }

    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true;

    return _card(
      t,
      'Access Control & Offboarding',
      isRevoked ? Icons.no_accounts_rounded : Icons.shield_outlined,
      trailing: OfficeErpChip(isRevoked ? 'REVOKED' : 'ACTIVE', color: isRevoked ? c.danger : c.success),
      [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
          child: Text(
            isRevoked
                ? 'Account access is currently revoked (${data['status'] ?? 'Revoked'}).'
                : 'Revoke user access to immediately block app login.',
            style: GText.caption(c.textSecondary),
          ),
        ),
        if (data['revocationReason'] != null && data['revocationReason'].toString().isNotEmpty) ...[
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            decoration: BoxDecoration(
              color: c.danger.withValues(alpha: 0.08),
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.danger.withValues(alpha: 0.30)),
            ),
            child: Text(
              'Reason: ${data['revocationReason']}',
              style: GText.caption(c.danger).copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
        const SizedBox(height: Gsp.sp3),
        Wrap(
          spacing: Gsp.sp2,
          runSpacing: Gsp.sp2,
          children: [
            OutlinedButton.icon(
              onPressed: () => _showRevokeAccessDialog(data, t),
              style: isRevoked
                  ? null
                  : OutlinedButton.styleFrom(
                      foregroundColor: c.warning,
                      side: BorderSide(color: c.warning.withValues(alpha: 0.5)),
                    ),
              icon: Icon(isRevoked ? Icons.key_rounded : Icons.lock_person_rounded, size: 16),
              label: Text(isRevoked ? 'Update Access / Status' : 'Revoke User Access'),
            ),
            OutlinedButton.icon(
              onPressed: () => _showDeleteUserDialog(data, t),
              style: OutlinedButton.styleFrom(
                foregroundColor: c.danger,
                side: BorderSide(color: c.danger.withValues(alpha: 0.5)),
              ),
              icon: const Icon(Icons.delete_forever_rounded, size: 16),
              label: const Text('Delete Account'),
            ),
          ],
        ),
      ],
    );
  }

  String _getActorRole() {
    if (widget.currentUserRole != null && widget.currentUserRole!.isNotEmpty) {
      return widget.currentUserRole!.toLowerCase().trim();
    }
    try {
      final label = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
      if (label.isNotEmpty && label != 'overview' && label != 'system') return label;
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
          final r2 = (uMap['role'] ?? uMap['type'] ?? uMap['accountType'] ?? '').toString().toLowerCase().trim();
          if (r2.isNotEmpty) return r2;
        }
      }
    } catch (_) {}

    try {
      final currentUid = FirebaseAuth.instance.currentUser?.uid;
      if (currentUid != null && currentUid.isNotEmpty) {
        final local = LocalStorageService.getLocalUserByUid(currentUid);
        if (local != null) {
          final r = (local['role'] ?? local['type'] ?? local['accountType'] ?? '').toString().toLowerCase().trim();
          if (r.isNotEmpty) return r;
        }
      }
    } catch (_) {}

    return 'admin';
  }

  bool _canManageUserAccess(Map<String, dynamic> targetData) {
    final targetRole = (targetData['role'] as String? ?? '').toLowerCase().trim();
    final actorRole = _getActorRole();

    // Only Chairman can manage or edit the Chairman account.
    if (targetRole == 'chairman') {
      return actorRole == 'chairman';
    }

    const allowedRoles = {'chairman', 'global admin', 'admin', 'ceo', 'hq manager', 'branch manager', 'supervisor'};
    return allowedRoles.contains(actorRole);
  }

  Future<void> _showDeleteUserDialog(Map<String, dynamic> data, RoleThemeData t) async {
    final targetRole = (data['role'] as String? ?? '').toLowerCase().trim();
    if (targetRole == 'chairman') {
      _snack('Access Denied: The Chairman account can NEVER be deleted.', error: true);
      return;
    }
    if (!_canManageUserAccess(data)) {
      _snack('Access Denied: You do not have permission to delete ${(data['role'] as String? ?? 'User').toUpperCase()} accounts.', error: true);
      return;
    }

    final userName = data['name'] ?? data['username'] ?? 'User';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => _UdDialog(
        icon: Icons.delete_forever_rounded,
        tone: ctx.comfort.danger,
        title: 'Delete User Account',
        maxWidth: 460,
        body: Text(
          'Are you sure you want to PERMANENTLY delete the account for "$userName"? This action will remove their profile and access permissions completely.',
          style: TextStyle(color: ctx.comfort.textSecondary, fontSize: 13, height: 1.4),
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

    if (!await _checkPassword(t)) return;

    final targetUid = widget.userId;
    final usernameLower = (data['usernameLower'] ?? data['username'] ?? '').toString().trim().toLowerCase();
    final targetEmail = (data['email'] ?? '').toString().trim().toLowerCase();
    final targetPass = (data['password'] ?? '112233').toString();

    try {
      await AuthService.deleteAuthUser(
        uid: targetUid,
        email: targetEmail,
        username: usernameLower,
        password: targetPass,
        branchId: widget.branchId,
      );

      // Purge from Local Storage
      await LocalStorageService.deleteUserOffline(
        uid: targetUid,
        branchId: widget.branchId,
        email: targetEmail,
        username: usernameLower,
      );

      // Mark as deleted in Firestore with tombstone so other devices sync the deletion
      if (widget.isOnline) {
        final deletePayload = {
          'isDeleted': true,
          'status': 'deleted',
          'accountStatus': 'deleted',
          'deletedAt': DateTime.now().toIso8601String(),
          'updatedAt': DateTime.now().toIso8601String(),
          'isActive': false,
          'isRevoked': true,
        };

        final identifiers = <String>{
          if (targetUid.isNotEmpty) targetUid,
          if (usernameLower.isNotEmpty) usernameLower,
          if (targetEmail.isNotEmpty) targetEmail,
        };

        for (final id in identifiers) {
          await _firestore.collection('users').doc(id).set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          if (widget.branchId.isNotEmpty && widget.branchId != 'all') {
            await _firestore.collection('branches').doc(widget.branchId).collection('users').doc(id).set(deletePayload, SetOptions(merge: true)).catchError((_) {});
          }
        }

        if (usernameLower.isNotEmpty) {
          try {
            final snap = await _firestore.collection('users').where('usernameLower', isEqualTo: usernameLower).get();
            for (final doc in snap.docs) {
              await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
            }
          } catch (_) {}
        }

        if (targetEmail.isNotEmpty) {
          try {
            final snap = await _firestore.collection('users').where('email', isEqualTo: targetEmail).get();
            for (final doc in snap.docs) {
              await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
            }
          } catch (_) {}
        }

        if (targetUid.isNotEmpty) {
          try {
            final snap = await _firestore.collection('users').where('uid', isEqualTo: targetUid).get();
            for (final doc in snap.docs) {
              await doc.reference.set(deletePayload, SetOptions(merge: true)).catchError((_) {});
            }
          } catch (_) {}
        }

        try {
          SyncService().triggerUpload(urgent: true);
        } catch (_) {}
      }

      _snack('Account deleted successfully.', success: true);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      _snack('Failed to delete account: $e', error: true);
    }
  }

  Future<void> _showRevokeAccessDialog(Map<String, dynamic> data, RoleThemeData t) async {
    if (!_canManageUserAccess(data)) {
      _snack('Access Denied: You do not have permission to revoke or alter access for ${(data['role'] as String? ?? 'User').toUpperCase()} accounts.', error: true);
      return;
    }

    final status = (data['status'] ?? data['accountStatus'] ?? 'active').toString().toLowerCase().trim();
    final isRevoked = status == 'inactive' ||
        status == 'suspended' ||
        status == 'terminated' ||
        status == 'resigned' ||
        status == 'retired' ||
        status == 'offboarded' ||
        status == 'revoked' ||
        data['isActive'] == false ||
        data['isRevoked'] == true ||
        data['accessRevoked'] == true;

    final userName = (data['username'] ?? data['name'] ?? 'User').toString();

    if (!isRevoked) {
      // ── REVOKE / SUSPEND APP ACCESS ───────────────────────────────────────
      final reasonCtrl = TextEditingController();
      String selectedPredefinedReason = 'Administrative Revocation';
      bool alsoOffboardEmployee = false;
      final predefinedReasons = [
        'Administrative Revocation',
        'Suspicious Activity',
        'Temporary Suspension',
        'Role Reassignment',
        'Disciplinary Action',
        'Resigned / Terminated',
        'Other',
      ];

      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => _UdDialog(
            icon: Icons.lock_person_rounded,
            tone: ctx.comfort.danger,
            title: 'Revoke App Access',
            onClose: () => Navigator.pop(ctx, false),
            maxWidth: 500,
            body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Are you sure you want to revoke app access for @$userName?', style: TextStyle(color: ctx.comfort.textSecondary, fontSize: 13)),
                  const SizedBox(height: 14),
                  Text('Reason for Revoking Access', style: TextStyle(color: ctx.comfort.textSecondary, fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    value: selectedPredefinedReason,
                    style: TextStyle(color: ctx.comfort.textPrimary, fontSize: 13),
                    decoration: const InputDecoration(),
                    items: predefinedReasons.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
                    onChanged: (val) {
                      if (val != null) setS(() => selectedPredefinedReason = val);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    style: TextStyle(color: ctx.comfort.textPrimary, fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'Additional remarks (optional)...',
                    ),
                  ),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    value: alsoOffboardEmployee,
                    onChanged: (val) => setS(() => alsoOffboardEmployee = val ?? false),
                    title: Text(
                      'Also offboard employee record & halt payroll',
                      style: TextStyle(fontSize: 12, color: ctx.comfort.textPrimary, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Unenrolls biometric and flags employee as offboarded in finance/HR',
                      style: TextStyle(fontSize: 11, color: ctx.comfort.textMuted),
                    ),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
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
      if (!await _checkPassword(t)) return;

      final detailedReason = reasonCtrl.text.trim();
      final finalReason = detailedReason.isNotEmpty ? '$selectedPredefinedReason: $detailedReason' : selectedPredefinedReason;
      final nowIso = DateTime.now().toIso8601String();

      if (alsoOffboardEmployee) {
        try {
          final empId = (data['linkedEmployeeId'] ?? data['localId'] ?? data['id'] ?? data['employeeId'] ?? '').toString();
          final cnic = data['cnic']?.toString();
          final userId = (data['uid'] ?? data['id'] ?? widget.userId).toString();
          await FinanceLocalStorage.syncBiDirectionalOffboarding(
            employeeId: empId,
            userId: userId,
            cnic: cnic,
            performedBy: widget.currentUserRole ?? 'Admin',
            reason: selectedPredefinedReason,
            detailedReason: detailedReason,
          ).timeout(const Duration(seconds: 4));
        } catch (_) {}
      }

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

      await _applyUserAccessDecision(data, updates, isAllow: false, reason: finalReason);
      return;
    }

    // ── RESTORE APP ACCESS ──────────────────────────────────────────────────
    final reasonCtrl = TextEditingController();

    final confirmCategory = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final c = ctx.comfort;
          return Dialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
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
                          decoration: BoxDecoration(
                            color: c.success.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(
                            Icons.lock_open_rounded,
                            color: c.success,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Re-Enable App Access',
                                style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: c.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Restore access for @$userName',
                                style: TextStyle(fontSize: 12, color: c.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          icon: Icon(Icons.close_rounded, color: c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  // Body
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Restoration Remarks (Optional)',
                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.textSecondary),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: reasonCtrl,
                            maxLines: 2,
                            style: TextStyle(fontSize: 13, color: c.textPrimary),
                            decoration: const InputDecoration(
                              hintText: 'e.g. Access restored by HQ Manager',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Footer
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
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton.icon(
                          onPressed: () => Navigator.pop(ctx, true),
                          icon: const Icon(Icons.lock_open_rounded, size: 18),
                          label: const Text('Restore'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (confirmCategory != true) return;
    if (!await _checkPassword(t)) return;

    final String reason = reasonCtrl.text.trim();
    final nowIso = DateTime.now().toIso8601String();
    final updates = <String, dynamic>{
      'status': 'active',
      'accountStatus': 'active',
      'isActive': true,
      'isRevoked': false,
      'accessRevoked': false,
      'restoreRequested': false,
      'restoreRequestStatus': 'approved',
      'revocationReason': null,
      'revokedAt': null,
      'restoredAt': nowIso,
      if (reason.isNotEmpty) 'restorationRemarks': reason,
      'updatedAt': nowIso,
    };

    await _applyUserAccessDecision(data, updates, isAllow: true, reason: reason);
  }

  /// Persists user access status across local Hive, linked employees, Firestore, and broadcasts LAN
  Future<void> _applyUserAccessDecision(
    Map<String, dynamic> data,
    Map<String, dynamic> updates, {
    required bool isAllow,
    String? reason,
  }) async {
    final nowIso = DateTime.now().toIso8601String();
    final uid = (data['uid'] ?? data['id'] ?? data['docId'] ?? widget.userId).toString().trim();
    final username = (data['username'] ?? data['usernameLower'] ?? '').toString().trim();
    final email = (data['email'] ?? '').toString().trim().toLowerCase();
    final name = (data['name'] ?? (username.isNotEmpty ? username : 'User')).toString().trim();
    final branch = (data['branchId'] ?? widget.branchId).toString().trim();
    final effectiveBranch = (branch.isNotEmpty && branch != 'all' && branch != 'global') ? branch.toLowerCase().trim() : 'karachi';

    final cleanUid = uid.toLowerCase();
    final cleanUsername = username.toLowerCase();
    final cleanEmail = email.toLowerCase();
    final cleanName = name.toLowerCase();

    // Dated and marked not-uploaded, so an older cloud / LAN copy cannot undo this decision.
    final localUpdates = <String, dynamic>{...updates, 'updatedAt': updates['updatedAt'] ?? nowIso, 'pendingSync': true};
    // 1. Multi-key update in local_users
    try {
      final box = Hive.isBoxOpen('local_users') ? Hive.box('local_users') : await Hive.openBox('local_users');
      bool matchesUser(dynamic k, Map val) {
        final kStr = k.toString().toLowerCase().trim();
        final vUid = (val['uid'] ?? val['id'] ?? val['docId'] ?? '').toString().toLowerCase().trim();
        final vEmail = (val['email'] ?? '').toString().toLowerCase().trim();
        final vUsername = (val['usernameLower'] ?? val['username'] ?? '').toString().toLowerCase().trim();
        final vName = (val['name'] ?? '').toString().toLowerCase().trim();

        if (cleanUid.isNotEmpty && (vUid == cleanUid || kStr == cleanUid || kStr == 'user:$cleanUid')) return true;
        if (cleanEmail.isNotEmpty && (vEmail == cleanEmail || kStr == cleanEmail || kStr == 'user:$cleanEmail')) return true;
        if (cleanUsername.isNotEmpty && (vUsername == cleanUsername || kStr == cleanUsername || kStr == 'user:$cleanUsername')) return true;
        if (cleanName.isNotEmpty && (vName == cleanName || kStr == cleanName || kStr == 'user:$cleanName')) return true;
        return false;
      }

      for (final k in box.keys) {
        final val = box.get(k);
        if (val is Map && matchesUser(k, val)) {
          final u = Map<String, dynamic>.from(val)..addAll(localUpdates);
          await box.put(k, u);
        }
      }
      if (cleanEmail.isNotEmpty) {
        final raw = box.get('user:$cleanEmail') ?? box.get(cleanEmail);
        if (raw is Map) {
          await box.put('user:$cleanEmail', Map<String, dynamic>.from(raw)..addAll(localUpdates));
          await box.put(cleanEmail, Map<String, dynamic>.from(raw)..addAll(localUpdates));
        }
      }
      if (cleanUsername.isNotEmpty) {
        final raw = box.get('user:$cleanUsername') ?? box.get(cleanUsername);
        if (raw is Map) {
          await box.put('user:$cleanUsername', Map<String, dynamic>.from(raw)..addAll(localUpdates));
          await box.put(cleanUsername, Map<String, dynamic>.from(raw)..addAll(localUpdates));
        }
      }
      if (cleanUid.isNotEmpty) {
        final raw = box.get('user:$cleanUid') ?? box.get(cleanUid);
        if (raw is Map) {
          await box.put('user:$cleanUid', Map<String, dynamic>.from(raw)..addAll(localUpdates));
          await box.put(cleanUid, Map<String, dynamic>.from(raw)..addAll(localUpdates));
        }
      }
      await box.flush();
    } catch (_) {}

    // 2. Update linked employee in local_employees
    try {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        // Only the employee LINKED by hand follows (no CNIC / e-mail / name guessing, user 2026-12-03).
        final empId = (data['linkedEmployeeId'] ?? '').toString().toLowerCase().trim();
        final cnic = (data['cnic'] ?? data['identification'] ?? '').toString().replaceAll(RegExp(r'\D'), '');

        bool matchesEmp(dynamic k, Map val) {
          final kStr = k.toString().toLowerCase().trim();
          final eId = (val['localId'] ?? val['id'] ?? val['employeeId'] ?? '').toString().toLowerCase().trim();
          final eCnic = (val['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          final eEmail = (val['email'] ?? '').toString().toLowerCase().trim();
          final eName = (val['name'] ?? val['employeeName'] ?? '').toString().toLowerCase().trim();

          if (empId.isNotEmpty && (eId == empId || kStr == empId || kStr == 'emp_$empId')) return true;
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
              ..['restoreRequestStatus'] = isAllow ? 'approved' : 'revoked'
              ..['restoredAt'] = isAllow ? nowIso : null
              ..['restoredBy'] = isAllow ? (widget.currentUserRole ?? 'HQ Manager') : null;
            await empBox.put(k, updatedEmp);
          }
        }
        await empBox.flush();
      }
    } catch (_) {}

    // 3. Firestore updates across root and candidate branches
    final candidateBranches = <String>{};
    candidateBranches.add(effectiveBranch);
    try {
      final customBranches = FinanceLocalStorage.getAllBranches([]);
      for (final b in customBranches) {
        final id = (b['id'] ?? '').toString().toLowerCase().trim();
        if (id.isNotEmpty && id != 'all' && id != 'global') {
          candidateBranches.add(id);
        }
      }
    } catch (_) {}
    candidateBranches.addAll(['karachi', 'khi', 'gujrat', 'grt', 'saddar', 'main']);

    final targetDocIds = <String>{};
    if (uid.isNotEmpty) targetDocIds.add(uid);
    if (cleanUsername.isNotEmpty) targetDocIds.add(cleanUsername);
    if (cleanEmail.isNotEmpty) targetDocIds.add(cleanEmail);

    final fsPayload = <String, dynamic>{
      ...updates,
      'updatedAt': updates['updatedAt'] ?? nowIso,
      if (isAllow) 'restoredAt': FieldValue.serverTimestamp(),
      if (!isAllow) 'revokedAt': FieldValue.serverTimestamp(),
    };

    for (final docId in targetDocIds) {
      try {
        await _firestore.collection('users').doc(docId).set(fsPayload, SetOptions(merge: true));
      } catch (_) {}
    }

    for (final bId in candidateBranches) {
      for (final docId in targetDocIds) {
        try {
          await _firestore.collection('branches').doc(bId).collection('users').doc(docId).set(fsPayload, SetOptions(merge: true));
        } catch (_) {}
      }
    }

    // 4. Offline sync queue
    await LocalStorageService.enqueueSync({
      'type': 'save_user',
      'branchId': effectiveBranch,
      'uid': uid.isNotEmpty ? uid : cleanUsername,
      'data': {
        ...data,
        ...updates,
      },
    });

    // 5. Offline auth credentials management
    final userKey = uid.isNotEmpty ? uid : (cleanEmail.isNotEmpty ? cleanEmail : cleanUsername);
    if (!isAllow && userKey.isNotEmpty) {
      unawaited(OfflineAuthService.clearCredentialsForUser(userKey));
      if (cleanEmail.isNotEmpty) unawaited(OfflineAuthService.clearCredentialsForUser(cleanEmail));
      if (cleanUsername.isNotEmpty) unawaited(OfflineAuthService.clearCredentialsForUser(cleanUsername));
    }

    // 6. Broadcast over LAN
    try {
      RealtimeManager().sendMessage({
        'event_type': 'user_access_updated',
        'branchId': effectiveBranch,
        'userId': uid.isNotEmpty ? uid : cleanUsername,
        'username': cleanUsername,
        'name': name,
        'email': cleanEmail,
        'status': updates['status'],
        'restoreRequested': false,
        'restoreRequestStatus': updates['restoreRequestStatus'],
        'isRevoked': updates['isRevoked'],
        'accessRevoked': updates['accessRevoked'],
        'timestamp': nowIso,
        'reason': reason,
      });
    } catch (_) {}

    try {
      SyncService().triggerUpload(urgent: true);
    } catch (_) {}

    if (mounted) setState(() {});
    _snack(
      isAllow ? 'App access restored for @$name' : '🔒 App access revoked for @$name',
      success: isAllow,
    );
  }

  Widget _errorState(RoleThemeData t) {
    final c = context.comfort;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.error_outline_rounded, size: 40, color: c.danger),
        const SizedBox(height: Gsp.sp3),
        Text('Error loading user', style: GText.body2Bold(c.textSecondary)),
      ]),
    );
  }

  Widget _notFoundState(RoleThemeData t) {
    final c = context.comfort;
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.person_off_outlined, size: 40, color: c.textMuted),
        const SizedBox(height: Gsp.sp3),
        Text('User not found', style: GText.body2Bold(c.textSecondary)),
      ]),
    );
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
        final roleLabel = role
            .trim()
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .map((w) => '${w[0].toUpperCase()}${w.substring(1)}')
            .join(' ');

        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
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
                        decoration: BoxDecoration(
                          color: c.brand.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.shield_outlined, color: c.brand, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Profile Photo',
                              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Executive Identity & Avatar',
                              style: TextStyle(color: c.textSecondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(ctx),
                        icon: Icon(Icons.close_rounded, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),

                // Body
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: Column(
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
                                    roleLabel,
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
                  ),
                ),
              ],
            ),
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
}

/// Dialog shell used by this screen (same layout as office/offboard_dialog.dart):
/// tinted icon tile + title + close, scrollable body, footer actions.
class _UdDialog extends StatelessWidget {
  const _UdDialog({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.tone,
    this.onClose,
    this.maxWidth = 520,
    this.scroll = true,
  });

  final IconData icon;
  final Color? tone;
  final String title;
  final VoidCallback? onClose;
  final Widget body;
  final List<Widget> actions;
  final double maxWidth;

  /// False when [body] brings its own scrolling (a list with a fixed height).
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tint = tone ?? c.brand;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: tint.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(icon, color: tint, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                      ),
                    ),
                  ),
                  if (onClose != null)
                    IconButton(
                      onPressed: onClose,
                      icon: Icon(GIcons.close, color: c.textSecondary),
                    ),
                ],
              ),
            ),
            // Body
            Flexible(
              child: scroll
                  ? SingleChildScrollView(padding: const EdgeInsets.all(20), child: body)
                  : Padding(padding: const EdgeInsets.all(20), child: body),
            ),
            // Footer
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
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

/// Formats CNIC input as xxxxx-xxxxxxxx-x (13 digits with auto-dashes)
class _CnicInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length > 13) {
      return oldValue;
    }
    final buffer = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      if (i == 5 || i == 12) buffer.write('-');
      buffer.write(digits[i]);
    }
    final formatted = buffer.toString();
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}
