// lib/pages/register.dart

import 'dart:async';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:flutter/services.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:hive/hive.dart';

import '../theme/role_theme_provider.dart';
import '../services/auth_service.dart';
import '../services/camp_session_service.dart';
import '../services/finance_local_storage.dart';
import '../services/local_storage_service.dart';
import '../services/image_upload_service.dart';
import '../services/zkteco_network_service.dart';
import '../widgets/media_upload_tile.dart';
import '../widgets/person_match_suggest.dart';
import '../widgets/global_module_wrapper.dart';
import '../services/sync_service.dart';

class Register extends StatefulWidget {
  const Register({super.key});

  @override
  State<Register> createState() => _RegisterState();
}

class _RegisterState extends State<Register>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final AuthService _authService = AuthService();
  final PageController _pageController = PageController();

  int _currentStep = 0;
  static const int _totalSteps = 3;

  String? _selectedDepartment;
  String? _selectedRole;
  String? _selectedBranch;
  bool _branchManuallySelected = false; // true once user or code has made an intentional selection
  String? _selectedDispensary;
  final Set<String> _selectedDispensaries = {};
  final Map<String, String> _campSessions = {};
  String _selectedMadrassaSession = 'morning';
  String _selectedMadrassaTeachingType = 'hifz'; // 'nazra', 'hifz', 'both'
  final Set<String> _selectedMadrassaSessions = {'morning'};
  String? _selectedDegree;
  // An employee record the person picked from the suggestions (never automatic).
  String? _pickedEmployeeId;
  String _pickedEmployeeLabel = '';
  bool _linkPickedEmployee = true;

  final TextEditingController _usernameController     = TextEditingController();
  final TextEditingController _emailController        = TextEditingController();
  final TextEditingController _passwordController     = TextEditingController();
  final TextEditingController _phoneController        = TextEditingController();
  final TextEditingController _customDegreeController = TextEditingController();
  final TextEditingController _cnicController         = TextEditingController();

  bool _isSinglePageMode = true;

  Timer? _usernameCheckTimer;
  bool _isCheckingUsername = false;
  String? _usernameError;
  bool? _isUsernameAvailable;

  Timer? _emailCheckTimer;
  bool _isCheckingEmail = false;
  String? _emailError;
  bool? _isEmailAvailable;

  String? _passwordStrengthText;
  Color? _passwordStrengthColor;

  String? _selectedStudentId;
  List<Map<String, dynamic>> _branchStudents = [];

  XFile?        _profileImageXFile;
  Uint8List?    _profileImageBytes;
  PlatformFile? _degreeFile;
  String?       _profilePictureBase64;
  String?       _degreeBase64;

  bool _loading         = false;
  bool _obscurePassword = true;

  late AnimationController _animController;
  late Animation<double>   _fadeAnim;

  // ── Departments and Roles ────────────────────────────────────────────────
  static const List<Map<String, dynamic>> _departments = [
    {
      'name': 'Administration',
      'icon': Icons.admin_panel_settings_rounded,
      'description': 'Executive leadership & central organization',
      'roles': [
        {'label': 'CEO',              'icon': Icons.workspace_premium_rounded,    'type': 'crown',    'value': 'CEO'},
        {'label': 'Admin',            'icon': Icons.workspace_premium_rounded,    'type': 'crown',    'value': 'Admin'},
        {'label': 'Chairman',         'icon': Icons.workspace_premium_rounded,    'type': 'crown',    'value': 'Chairman'},
        {'label': 'HQ Manager',       'icon': Icons.business_center_rounded,      'type': 'crown',    'value': 'HQ Manager'},
      ],
    },
    {
      'name': 'Office',
      'icon': Icons.business_rounded,
      'description': 'Branch management, logistics & operations',
      'roles': [
        {'label': 'Branch Manager',   'icon': Icons.manage_accounts_rounded,      'type': 'normal',   'value': 'Branch Manager'},
        {'label': 'Office Boy',       'icon': Icons.confirmation_number_outlined, 'type': 'normal',   'value': 'Office Boy'},
        {'label': 'Server',           'icon': Icons.shield_rounded,               'type': 'shield',   'value': 'Server'},
      ],
    },
    {
      'name': 'Dispensary',
      'icon': Icons.local_hospital_rounded,
      'description': 'Healthcare, medical staff & clinic reception',
      'roles': [
        {'label': 'Supervisor',       'icon': Icons.manage_accounts_outlined,     'type': 'normal',   'value': 'Supervisor'},
        {'label': 'Doctor',           'icon': Icons.medical_services_outlined,    'type': 'normal',   'value': 'Doctor'},
        {'label': 'Receptionist',     'icon': Icons.support_agent_rounded,        'type': 'normal',   'value': 'Receptionist'},
        {'label': 'Dispenser',        'icon': Icons.medication_outlined,          'type': 'normal',   'value': 'Dispenser'},
        {'label': 'Rec + Dispenser',       'icon': Icons.swap_horiz_rounded, 'type': 'hybrid', 'value': 'rec+dis'},
        {'label': 'Doc + Receptionist',    'icon': Icons.swap_horiz_rounded, 'type': 'hybrid', 'value': 'doc+rec'},
        {'label': 'Doc + Dispenser',       'icon': Icons.swap_horiz_rounded, 'type': 'hybrid', 'value': 'doc+dis'},
        {'label': 'Doc + Rec + Dispenser', 'icon': Icons.swap_horiz_rounded, 'type': 'hybrid', 'value': 'doc+rec+dis'},
      ],
    },
    {
      'name': 'Dasterkhwaan',
      'icon': Icons.restaurant_rounded,
      'description': 'Food distribution & kitchen operations',
      'roles': [
        {'label': 'Kitchen',          'icon': Icons.restaurant_outlined,          'type': 'normal',   'value': 'Kitchen'},
      ],
    },
    {
      'name': 'Madrassa',
      'icon': Icons.menu_book_rounded,
      'description': 'Religious education, teachers & administration',
      'roles': [
        {'label': 'Madrassa Principal / Admin', 'icon': Icons.menu_book_rounded, 'type': 'madrassa', 'value': 'Madrassa Admin'},
        {'label': 'Madrassa Teacher',           'icon': Icons.school_rounded,    'type': 'madrassa', 'value': 'Madrassa Teacher'},
        {'label': 'Madrassa Parent',            'icon': Icons.family_restroom_rounded, 'type': 'madrassa', 'value': 'Madrassa Parent'},
      ],
    },
    {
      'name': 'School',
      'icon': Icons.school_rounded,
      'description': 'Academic education, teachers & principals',
      'roles': [
        {'label': 'School Principal',           'icon': Icons.stars_rounded,      'type': 'school',   'value': 'School Principal'},
        {'label': 'School Admin',               'icon': Icons.school_rounded,     'type': 'school',   'value': 'School Admin'},
        {'label': 'School Teacher',             'icon': Icons.co_present_rounded, 'type': 'school',   'value': 'School Teacher'},
      ],
    },
  ];

  final List<String> _degrees = ['MBBS', 'MD', 'DO', 'BDS', 'DPT (Physiotherapist)', 'Other'];
  List<Map<String, dynamic>> _branches = [];

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _animController.forward();
    _loadBranches();
    _usernameController.addListener(_onUsernameChanged);
    _emailController.addListener(_onEmailChanged);
    _passwordController.addListener(_onPasswordChanged);
  }

  @override
  void dispose() {
    _usernameCheckTimer?.cancel();
    _emailCheckTimer?.cancel();
    _usernameController.removeListener(_onUsernameChanged);
    _emailController.removeListener(_onEmailChanged);
    _passwordController.removeListener(_onPasswordChanged);
    _animController.dispose();
    _pageController.dispose();
    for (final c in [
      _usernameController, _emailController, _passwordController,
      _phoneController, _customDegreeController,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadBranches() async {
    final List<Map<String, dynamic>> localList = [];

    void addBranchIfNew(String rawId, String rawName) {
      final id = rawId.replaceAll('branch:', '').trim();
      final name = rawName.trim();
      if (id.isEmpty || id.toLowerCase() == 'all' || id.toLowerCase() == 'global') return;
      if (!localList.any((b) => b['id'].toString().toLowerCase().trim() == id.toLowerCase())) {
        localList.add({'id': id, 'name': name.isNotEmpty ? name : id});
      }
    }

    try {
      if (Hive.isBoxOpen('local_branches')) {
        final box = Hive.box('local_branches');
        for (final val in box.values) {
          if (val is Map) {
            final isOffboarded = val['isOffboarded'] == true || val['status'] == 'offboarded';
            if (!isOffboarded) {
              addBranchIfNew(val['id']?.toString() ?? '', val['name']?.toString() ?? '');
            }
          }
        }
      }
    } catch (_) {}

    try {
      if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
        final box = Hive.box(LocalStorageService.branchesBox);
        for (final val in box.values) {
          if (val is Map) {
            final isOffboarded = val['isOffboarded'] == true || val['status'] == 'offboarded';
            if (!isOffboarded) {
              addBranchIfNew(val['id']?.toString() ?? '', val['name']?.toString() ?? '');
            }
          }
        }
      }
    } catch (_) {}

    try {
      final custom = FinanceLocalStorage.getAllBranches([]);
      for (final b in custom) {
        addBranchIfNew(b['id']?.toString() ?? '', b['name']?.toString() ?? '');
      }
    } catch (_) {}

    if (localList.isEmpty) {
      for (final def in [
        {'id': 'main', 'name': 'Main Branch'},
        {'id': 'karachi', 'name': 'Karachi Branch'},
        {'id': 'gujrat', 'name': 'Gujrat Branch'},
        {'id': 'sialkot', 'name': 'Sialkot Branch'},
        {'id': 'rawalpindi', 'name': 'Rawalpindi Branch'},
      ]) {
        addBranchIfNew(def['id']!, def['name']!);
      }
    }

    final role = _getCurrentUserRole();
    final scopedBranchId = _getCurrentUserBranchId();
    final isGlobalExec = ['chairman', 'ceo', 'admin', 'administrator', 'super admin', 'global admin', 'hq manager', 'president', 'founder'].contains(role);

    List<Map<String, dynamic>> applyFilter(List<Map<String, dynamic>> inputList) {
      var filtered = List<Map<String, dynamic>>.from(inputList);
      if (!isGlobalExec && scopedBranchId.isNotEmpty && scopedBranchId != 'all' && scopedBranchId != 'global') {
        final cleanScoped = scopedBranchId.replaceAll('branch:', '').trim().toLowerCase();
        final matched = filtered.where((b) {
          final bId = b['id'].toString().replaceAll('branch:', '').trim().toLowerCase();
          final bName = b['name'].toString().trim().toLowerCase();
          return bId == cleanScoped || bName == cleanScoped || bId.contains(cleanScoped) || cleanScoped.contains(bId);
        }).toList();

        if (matched.isNotEmpty) {
          filtered = matched;
        } else {
          final fallbackName = cleanScoped.length > 1
              ? cleanScoped[0].toUpperCase() + cleanScoped.substring(1)
              : cleanScoped.toUpperCase();
          filtered = [{'id': cleanScoped, 'name': fallbackName}];
        }
      }
      filtered.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
      return filtered;
    }

    final immediateBranches = applyFilter(localList);
    if (mounted) {
      setState(() {
        _branches = immediateBranches;
        // Only auto-select if the user hasn't already made an intentional choice
        if (_branches.isNotEmpty && !_branchManuallySelected) {
          if (_selectedBranch == null || !_branches.any((b) => b['name'] == _selectedBranch)) {
            if (!isGlobalExec || _branches.length == 1) {
              _selectedBranch = _branches.first['name'];
            }
          }
        }
      });
    }

    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .get()
          .timeout(const Duration(seconds: 4));

      if (snap.docs.isNotEmpty) {
        final remoteList = <Map<String, dynamic>>[];
        for (final d in snap.docs) {
          final data = d.data();
          final isOffboarded = data['isOffboarded'] == true || data['status'] == 'offboarded';
          if (!isOffboarded) {
            final id = d.id.replaceAll('branch:', '').trim();
            final name = (data['name'] as String? ?? id).trim();
            if (id.isNotEmpty && id.toLowerCase() != 'all' && id.toLowerCase() != 'global') {
              if (!remoteList.any((b) => b['id'].toString().toLowerCase().trim() == id.toLowerCase())) {
                remoteList.add({'id': id, 'name': name.isNotEmpty ? name : id});
              }
            }
          }
        }

        if (remoteList.isNotEmpty) {
          try {
            if (Hive.isBoxOpen('local_branches')) {
              final box = Hive.box('local_branches');
              for (final b in remoteList) {
                await box.put(b['id'], b);
              }
            }
          } catch (_) {}

          final updatedBranches = applyFilter(remoteList);
          if (mounted) {
            setState(() {
              _branches = updatedBranches;
              // Only auto-select if the user hasn't already explicitly chosen
              if (_branches.isNotEmpty && !_branchManuallySelected) {
                if (_selectedBranch == null || !_branches.any((b) => b['name'] == _selectedBranch)) {
                  if (!isGlobalExec || _branches.length == 1) {
                    _selectedBranch = _branches.first['name'];
                  }
                }
              }
            });
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _loadStudentsForBranch(String bId) async {
    try {
      final cleanBId = bId.toLowerCase().trim();
      List<Map<String, dynamic>> students = [];
      if (Hive.isBoxOpen(LocalStorageService.madrassaStudentsBox)) {
        final box = Hive.box(LocalStorageService.madrassaStudentsBox);
        for (final val in box.values) {
          if (val is Map) {
            final sBranch = (val['branchId'] ?? val['branch'] ?? '').toString().toLowerCase().trim();
            final isDel = val['isDeleted'] == true || val['status'] == 'deleted' || val['status'] == 'inactive';
            if (!isDel && (sBranch == cleanBId || sBranch.isEmpty || cleanBId.isEmpty)) {
              students.add(Map<String, dynamic>.from(val));
            }
          }
        }
      }

      if (mounted && students.isNotEmpty) {
        setState(() {
          _branchStudents = students;
          _branchStudents.sort((a, b) => (a['rollNumber'] ?? '').compareTo(b['rollNumber'] ?? ''));
        });
      }

      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(cleanBId)
          .collection('madrassa_students')
          .get()
          .timeout(const Duration(seconds: 4));

      final remoteStudents = snap.docs
          .map((d) => {'id': d.id, ...d.data()})
          .where((s) => s['isDeleted'] != true && s['status'] != 'inactive')
          .toList();

      if (mounted && remoteStudents.isNotEmpty) {
        setState(() {
          _branchStudents = remoteStudents;
          _branchStudents.sort((a, b) => (a['rollNumber'] ?? '').compareTo(b['rollNumber'] ?? ''));
        });
      }
    } catch (e) {
      if (_branchStudents.isEmpty) {
        _snack('Failed to load students: $e', error: true);
      }
    }
  }

  Future<bool> _usernameExists(String username) async {
    final lower = username.trim().toLowerCase();
    try {
      if (!Hive.isBoxOpen('local_users')) {
        await LocalStorageService.openBoxSafe('local_users');
      }
      final box = Hive.box('local_users');
      for (final val in box.values) {
        if (val is Map) {
          final uName = (val['username']?.toString() ?? '').toLowerCase().trim();
          final uNameLower = (val['usernameLower']?.toString() ?? '').toLowerCase().trim();
          final isDeleted = val['isDeleted'] == true || val['status'] == 'deleted' || val['accountStatus'] == 'deleted';
          if (!isDeleted && (uName == lower || uNameLower == lower)) {
            return true;
          }
        }
      }
    } catch (_) {}

    try {
      final res = await FirebaseFirestore.instance
          .collection('users')
          .where('usernameLower', isEqualTo: lower)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 4));
      if (res.docs.isNotEmpty) {
        final docData = res.docs.first.data();
        final status = (docData['status'] ?? docData['accountStatus'] ?? '').toString().toLowerCase();
        if (docData['isDeleted'] != true && status != 'deleted') {
          return true;
        }
      }
    } catch (_) {}

    return false;
  }

  Future<bool> _emailExists(String email) async {
    final lower = email.trim().toLowerCase();
    if (lower.isEmpty) return false;

    try {
      if (!Hive.isBoxOpen('local_users')) {
        await LocalStorageService.openBoxSafe('local_users');
      }
      final box = Hive.box('local_users');
      for (final val in box.values) {
        if (val is Map) {
          final uEmail = (val['email']?.toString() ?? '').toLowerCase().trim();
          final isDeleted = val['isDeleted'] == true || val['status'] == 'deleted' || val['accountStatus'] == 'deleted';
          if (!isDeleted && uEmail == lower) {
            return true;
          }
        }
      }
    } catch (_) {}

    try {
      final res = await FirebaseFirestore.instance
          .collection('users')
          .where('email', isEqualTo: lower)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 4));
      if (res.docs.isNotEmpty) {
        final docData = res.docs.first.data();
        final status = (docData['status'] ?? docData['accountStatus'] ?? '').toString().toLowerCase();
        if (docData['isDeleted'] != true && status != 'deleted') {
          return true;
        }
      }
    } catch (_) {}

    return false;
  }

  void _onUsernameChanged() {
    _usernameCheckTimer?.cancel();
    final text = _usernameController.text.trim();
    if (text.isEmpty) {
      if (_usernameError != null || _isUsernameAvailable != null || _isCheckingUsername) {
        setState(() {
          _isCheckingUsername = false;
          _usernameError = null;
          _isUsernameAvailable = null;
        });
      }
      return;
    }

    if (text.length < 3) {
      setState(() {
        _isCheckingUsername = false;
        _usernameError = 'Minimum 3 characters';
        _isUsernameAvailable = false;
      });
      return;
    }

    setState(() {
      _isCheckingUsername = true;
      _usernameError = null;
    });

    _usernameCheckTimer = Timer(const Duration(milliseconds: 350), () async {
      final exists = await _usernameExists(text);
      if (!mounted) return;
      setState(() {
        _isCheckingUsername = false;
        if (exists) {
          _usernameError = 'Username "$text" is already taken';
          _isUsernameAvailable = false;
        } else {
          _usernameError = null;
          _isUsernameAvailable = true;
        }
      });
    });
  }

  void _onEmailChanged() {
    _emailCheckTimer?.cancel();
    final text = _emailController.text.trim().toLowerCase();
    if (text.isEmpty) {
      if (_emailError != null || _isEmailAvailable != null || _isCheckingEmail) {
        setState(() {
          _isCheckingEmail = false;
          _emailError = null;
          _isEmailAvailable = null;
        });
      }
      return;
    }

    if (!text.contains('@') || !text.contains('.')) {
      setState(() {
        _isCheckingEmail = false;
        _emailError = 'Enter a valid email address';
        _isEmailAvailable = false;
      });
      return;
    }

    setState(() {
      _isCheckingEmail = true;
      _emailError = null;
    });

    _emailCheckTimer = Timer(const Duration(milliseconds: 350), () async {
      final exists = await _emailExists(text);
      if (!mounted) return;
      setState(() {
        _isCheckingEmail = false;
        if (exists) {
          _emailError = 'Email "$text" is already registered';
          _isEmailAvailable = false;
        } else {
          _emailError = null;
          _isEmailAvailable = true;
        }
      });
    });
  }

  void _onPasswordChanged() {
    final text = _passwordController.text;
    if (text.isEmpty) {
      if (_passwordStrengthText != null) {
        setState(() {
          _passwordStrengthText = null;
          _passwordStrengthColor = null;
        });
      }
      return;
    }

    if (text.length < 6) {
      setState(() {
        _passwordStrengthText = 'Too short (${text.length}/6 characters minimum)';
        _passwordStrengthColor = context.comfort.danger;
      });
    } else if (text.length < 8) {
      final hasNum = text.contains(RegExp(r'[0-9]'));
      final hasAlpha = text.contains(RegExp(r'[a-zA-Z]'));
      if (hasNum && hasAlpha) {
        setState(() {
          _passwordStrengthText = 'Fair / Acceptable';
          _passwordStrengthColor = context.comfort.warning;
        });
      } else {
        setState(() {
          _passwordStrengthText = 'Basic (mix numbers & letters for better safety)';
          _passwordStrengthColor = context.comfort.warning;
        });
      }
    } else {
      final hasNum = text.contains(RegExp(r'[0-9]'));
      final hasSpecial = text.contains(RegExp(r'[!@#$%^&*(),.?":{}|<>]'));
      if (hasNum && hasSpecial) {
        setState(() {
          _passwordStrengthText = 'Very Safe & Strong ✓';
          _passwordStrengthColor = context.comfort.success;
        });
      } else if (hasNum) {
        setState(() {
          _passwordStrengthText = 'Safe password ✓';
          _passwordStrengthColor = context.comfort.success;
        });
      } else {
        setState(() {
          _passwordStrengthText = 'Safe (add numbers or symbols to strengthen)';
          _passwordStrengthColor = context.comfort.info;
        });
      }
    }
  }

  bool _requiresBranch() {
    final r = _selectedRole?.toLowerCase();
    return r != 'ceo' && r != 'chairman' && r != 'admin' && r != 'hq manager';
  }

  String _getBranchId() {
    if (!_requiresBranch()) return 'all';
    if (_selectedBranch == null || _selectedBranch!.trim().isEmpty) return 'all';
    final match = _branches.where((b) => b['name'] == _selectedBranch).toList();
    if (match.isNotEmpty) return match.first['id'] as String;
    return (_selectedBranch ?? 'all').toLowerCase().replaceAll(' ', '_');
  }

  String _getBranchName() =>
      _requiresBranch() ? (_selectedBranch ?? 'All Branches') : 'All Branches';

  Future<void> _pickProfileImage() async {
    try {
      final source = await ImageUploadService.showSourceDialog(context, title: 'Choose Profile Photo Source');
      if (source == null) return;
      final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 85);
      if (b64 == null || b64.isEmpty) return;
      final bytes = ImageUploadService.decodeBase64ToBytes(b64);
      if (bytes == null || !mounted) return;
      setState(() {
        _profileImageBytes = bytes;
        _profilePictureBase64 = b64;
      });
    } catch (e) {
      _snack('Failed to pick image: $e', error: true);
    }
  }

  void _removeProfileImage() =>
      setState(() { _profileImageXFile = null; _profileImageBytes = null; _profilePictureBase64 = null; });

  bool _validateStep(int step) {
    if (step == 0) {
      if (_selectedDepartment == null) {
        _snack('Please select a Department to continue', error: true);
        return false;
      }
      if (_selectedRole == null) {
        _snack('Please select a Role to continue', error: true);
        return false;
      }
      return true;
    }
    if (step == 1) {
      if (_usernameController.text.trim().isEmpty) {
        _snack('Please enter a username', error: true);
        return false;
      }
      if (_emailController.text.trim().isEmpty) {
        _snack('Please enter an email address', error: true);
        return false;
      }
      if (_passwordController.text.trim().length < 6) {
        _snack('Password must be at least 6 characters', error: true);
        return false;
      }
      return true;
    }
    if (step == 2) {
      if (_requiresBranch() && _selectedBranch == null) {
        _snack('Please select a Branch for this role', error: true);
        return false;
      }
      if (_selectedRole == 'Madrassa Parent' && _selectedStudentId == null) {
        _snack('Please select the associated student for this parent', error: true);
        return false;
      }
      if (_selectedRole == 'Madrassa Teacher') {
        if (_selectedMadrassaTeachingType.isEmpty) {
          _snack('Please select teaching specialization (Nazra / Hifz / Both)', error: true);
          return false;
        }
        if (_selectedMadrassaSession.isEmpty && _selectedMadrassaSessions.isEmpty) {
          _snack('Please select a teaching shift for Madrassa Teacher', error: true);
          return false;
        }
      }
      final isDoctor = (_selectedRole ?? '').toLowerCase().contains('doc');
      if (isDoctor && _selectedDegree == null) {
        _snack('Please select medical degree for Doctor role', error: true);
        return false;
      }
      return true;
    }
    return true;
  }

  void _goToStep(int targetStep) {
    if (targetStep > _currentStep) {
      for (int s = _currentStep; s < targetStep; s++) {
        if (!_validateStep(s)) return;
      }
    }
    setState(() => _currentStep = targetStep);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        targetStep,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeInOutCubic,
      );
    }
  }

  Future<void> _registerUser() async {
    if (_isSinglePageMode) {
      if (_selectedDepartment == null) {
        _snack('Please select a Department to continue', error: true);
        return;
      }
      if (_selectedRole == null) {
        _snack('Please select a Role to continue', error: true);
        return;
      }
      if (_isCheckingUsername || _isCheckingEmail) {
        _snack('Checking username/email availability, please wait...', error: false);
        return;
      }
      if (_usernameController.text.trim().isEmpty) {
        _snack('Please enter a username', error: true);
        return;
      }
      if (_isUsernameAvailable == false || _usernameError != null) {
        _snack(_usernameError ?? 'Username is already taken. Please choose another.', error: true);
        return;
      }
      if (_emailController.text.trim().isEmpty) {
        _snack('Please enter an email address', error: true);
        return;
      }
      if (_isEmailAvailable == false || _emailError != null) {
        _snack(_emailError ?? 'Email is already registered. Please choose another.', error: true);
        return;
      }
      if (_passwordController.text.trim().length < 6) {
        _snack('Password must be at least 6 characters', error: true);
        return;
      }
      if (_requiresBranch() && _selectedBranch == null) {
        _snack('Please select a Branch for this role', error: true);
        return;
      }
      if (_selectedRole == 'Madrassa Parent' && _selectedStudentId == null) {
        _snack('Please select the associated student for this parent', error: true);
        return;
      }
      if (_selectedRole == 'Madrassa Teacher') {
        if (_selectedMadrassaTeachingType.isEmpty) {
          _snack('Please select teaching specialization (Nazra / Hifz / Both)', error: true);
          return;
        }
        if (_selectedMadrassaSession.isEmpty && _selectedMadrassaSessions.isEmpty) {
          _snack('Please select a teaching shift for Madrassa Teacher', error: true);
          return;
        }
      }
      final isDoctor = (_selectedRole ?? '').toLowerCase().contains('doc');
      if (isDoctor && _selectedDegree == null) {
        _snack('Please select medical degree for Doctor role', error: true);
        return;
      }
    } else {
      for (int s = 0; s < _totalSteps; s++) {
        if (!_validateStep(s)) {
          _goToStep(s);
          return;
        }
      }
    }

    if (_formKey.currentState != null && !_formKey.currentState!.validate()) {
      _snack('Please correct the highlighted errors in the form', error: true);
      return;
    }

    setState(() { _loading = true; });

    final email    = _emailController.text.trim().toLowerCase();
    final username = _usernameController.text.trim();
    if (_selectedRole == null || _selectedRole!.trim().isEmpty) {
      _snack('Please select a valid role before proceeding', error: true);
      if (!_isSinglePageMode) _goToStep(0);
      return;
    }

    final roleToAssign = _selectedRole!.trim();

    if (roleToAssign.toLowerCase() == 'chairman' && _getCurrentUserRole() != 'chairman') {
      _snack('Access Denied: Only the Chairman can register a Chairman account.', error: true);
      return;
    }

    try {
      if (await _usernameExists(username)) {
        _snack('Username "$username" already exists. Please choose another.', error: true);
        if (!_isSinglePageMode) _goToStep(1);
        return;
      }

      if (await _emailExists(email)) {
        _snack('Email "$email" already exists. Please choose another.', error: true);
        if (!_isSinglePageMode) _goToStep(1);
        return;
      }

      final degree = _selectedDegree == 'Other'
          ? _customDegreeController.text.trim()
          : (_selectedDegree ?? '');

      String branchId = _getBranchId();
      final curRole = _getCurrentUserRole();
      final curBranch = _getCurrentUserBranchId();
      if ((curRole.contains('teacher') || curRole.contains('principal') || curRole.contains('admin')) &&
          curBranch.isNotEmpty && curBranch != 'all' && curBranch != 'global' &&
          (branchId.isEmpty || branchId == 'all')) {
        branchId = curBranch;
      } else if (roleToAssign == 'Madrassa Parent' && _selectedStudentId != null) {
        final match = _branchStudents.where((s) => s['id'] == _selectedStudentId).firstOrNull;
        final studentBranch = (match?['branchId'] ?? match?['branch'] ?? '').toString().trim().toLowerCase();
        if (studentBranch.isNotEmpty && studentBranch != 'all' && studentBranch != 'global') {
          branchId = studentBranch;
        }
      }

      String branchName = _getBranchName();
      if (branchId.isNotEmpty && branchId != 'all') {
        final bMatch = _branches.where((b) => b['id'].toString().toLowerCase().trim() == branchId).firstOrNull;
        if (bMatch != null && bMatch['name'] != null) {
          branchName = bMatch['name'].toString();
        }
      }

      final cnicValue = _cnicController.text.trim().replaceAll('-', '');
      final registeredUid = await _authService.signUp(
        email:              email,
        password:           _passwordController.text.trim(),
        username:           username,
        name:               username,
        role:               roleToAssign,
        branchId:           branchId,
        branchName:         branchName,
        phone:              _phoneController.text.trim().isNotEmpty ? _phoneController.text.trim() : null,
        cnic:               cnicValue.isNotEmpty ? _cnicController.text.trim() : '',
        linkedEmployeeId:   _pickedEmployeeId != null && _linkPickedEmployee ? _pickedEmployeeId : null,
        degree:             degree.isNotEmpty ? degree : null,
        studentId:          _selectedStudentId,
        dispensaryId:       _selectedDispensary,
        dispensaryIds:      _selectedDispensaries.toList(),
        campSchedule:       _selectedDispensaries.map((id) {
                              final sess = _campSessions[id] ?? 'morning';
                              String startTime = '08:00';
                              String endTime = '14:00';
                              if (sess == 'evening') {
                                startTime = '14:00';
                                endTime = '20:00';
                              } else if (sess == 'night') {
                                startTime = '20:00';
                                endTime = '08:00';
                              } else if (sess == 'both') {
                                startTime = '08:00';
                                endTime = '20:00';
                              }
                              return {
                                'campId': id,
                                'session': sess,
                                'startTime': startTime,
                                'endTime': endTime,
                              };
                            }).toList(),
        profileImageXFile:  _profileImageXFile,
        profileImageBytes:  _profileImageBytes,
        degreeFile:         _degreeFile,
        profilePictureBase64: _profilePictureBase64,
        degreeBase64:         _degreeBase64,
        specialization:     roleToAssign == 'Madrassa Teacher' ? _selectedMadrassaTeachingType : null,
        teachingType:       roleToAssign == 'Madrassa Teacher' ? _selectedMadrassaTeachingType : null,
        session:            roleToAssign == 'Madrassa Teacher' ? (_selectedMadrassaSession.isNotEmpty ? _selectedMadrassaSession : 'morning') : null,
        sessions:           roleToAssign == 'Madrassa Teacher'
                                ? (_selectedMadrassaSession == 'all'
                                    ? ['morning', 'evening', 'night']
                                    : (_selectedMadrassaSessions.isNotEmpty
                                        ? _selectedMadrassaSessions.toList()
                                        : [if (_selectedMadrassaSession.isNotEmpty) _selectedMadrassaSession else 'morning']))
                                : const [],
      );

      // Cache specialization, teachingType and sessions in local_users
      if (roleToAssign == 'Madrassa Teacher') {
        try {
          if (Hive.isBoxOpen('local_users')) {
            final box = Hive.box('local_users');
            final effectiveSessions = _selectedMadrassaSession == 'all'
                ? ['morning', 'evening', 'night']
                : (_selectedMadrassaSessions.isNotEmpty
                    ? _selectedMadrassaSessions.toList()
                    : [if (_selectedMadrassaSession.isNotEmpty) _selectedMadrassaSession else 'morning']);
            final keys = <String>{
              username,
              username.toLowerCase(),
              if (registeredUid.isNotEmpty) registeredUid,
              'user:$username',
              'user:${username.toLowerCase()}',
              if (registeredUid.isNotEmpty) 'user:$registeredUid',
              email,
              'user:$email',
            };
            for (final k in keys) {
              final raw = box.get(k);
              if (raw is Map) {
                final updated = Map<String, dynamic>.from(raw);
                updated['specialization'] = _selectedMadrassaTeachingType;
                updated['teachingType'] = _selectedMadrassaTeachingType;
                updated['session'] = _selectedMadrassaSession;
                updated['sessions'] = effectiveSessions;
                await box.put(k, updated);
              }
            }
          }
        } catch (_) {}
      }

      try {
        unawaited(LocalStorageService.pushLocalUsersToFirestore());
        SyncService().triggerUpload(urgent: true);
      } catch (_) {}

      final registeredName = _usernameController.text.trim();
      _formKey.currentState?.reset();
      setState(() {
        _selectedDepartment       = null;
        _selectedRole             = null;
        _profileImageBytes        = null;
        _profileImageXFile        = null;
        _degreeFile               = null;
        _profilePictureBase64     = null;
        _degreeBase64             = null;
        _selectedBranch           = null;
        _branchManuallySelected   = false;
        _selectedDispensary       = null;
        _selectedDispensaries.clear();
        _campSessions.clear();
        _selectedMadrassaSession  = 'morning';
        _selectedMadrassaTeachingType = 'hifz';
        _selectedMadrassaSessions.clear();
        _selectedMadrassaSessions.add('morning');
        _selectedDegree           = null;
        _selectedStudentId        = null;
        _currentStep              = 0;
      });
      if (_pageController.hasClients) {
        _pageController.jumpToPage(0);
      }
      for (final c in [
        _usernameController, _emailController, _passwordController,
        _phoneController, _customDegreeController, _cnicController,
      ]) { c.clear(); }

      _snack('🎉 $registeredName registered successfully as $roleToAssign!', success: true);
    } on Exception catch (e) {
      _snack(e.toString().replaceAll('Exception: ', ''), error: true);
    } catch (e) {
      _snack('Unexpected error: $e', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String msg, {bool error = false, bool success = false}) {
    if (!mounted) return;
    final c = context.comfort;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
          error ? Icons.error_outline_rounded : success ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
          color: c.onBrand, size: 20),
        const SizedBox(width: 12),
        Expanded(child: Text(msg, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
      ]),
      backgroundColor: error ? c.danger : success ? c.success : c.textPrimary,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      duration: const Duration(seconds: 4),
    ));
  }

  String _getCurrentUserRole() {
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      final curUid = currentUser?.uid ?? '';
      if (curUid.isNotEmpty && Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final curMap = Hive.box(LocalStorageService.usersBox).get(curUid);
        if (curMap is Map && curMap['role'] != null) {
          return (curMap['role'] as String).toLowerCase().trim();
        }
      }
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final currentMap = box.get('user_data') ?? box.get('currentUser');
        if (currentMap is Map && currentMap['role'] != null) {
          return (currentMap['role'] as String).toLowerCase().trim();
        }
      }
      return RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
    } catch (_) {
      return '';
    }
  }

  String _getCurrentUserBranchId() {
    try {
      final currentUser = FirebaseAuth.instance.currentUser;
      final curUid = currentUser?.uid ?? '';
      if (curUid.isNotEmpty && Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final curMap = Hive.box(LocalStorageService.usersBox).get(curUid);
        if (curMap is Map) {
          final b = (curMap['branchId'] ?? curMap['branch'] ?? '').toString().toLowerCase().trim();
          if (b.isNotEmpty) return b;
        }
      }
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final currentMap = box.get('user_data') ?? box.get('currentUser');
        if (currentMap is Map) {
          final b = (currentMap['branchId'] ?? currentMap['branch'] ?? '').toString().toLowerCase().trim();
          if (b.isNotEmpty) return b;
        }
      }
      return '';
    } catch (_) {
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hosted = HomeModuleHost.isModuleRoot(context);
    final showBack = !hosted && !GlobalModuleWrapper.isWrapped(context) && Navigator.canPop(context);

    const steps = [
      ('Role & Dept', Icons.category_rounded),
      ('Credentials', Icons.person_rounded),
      ('Station & Privileges', Icons.location_city_rounded),
    ];

    return Scaffold(
      backgroundColor: c.background,
      body: Stack(
        children: [
          SafeArea(
            child: Form(
              key: _formKey,
              child: OfficeErpPage(
                title: 'Register Staff User',
                subtitle: _isSinglePageMode
                    ? 'Single-page form · All sections on one screen'
                    : 'Step-by-step wizard · Step ${_currentStep + 1} of $_totalSteps',
                icon: Icons.person_add_alt_1_rounded,
                breadcrumbs: const ['Administration', 'Users'],
                actions: [
                  if (showBack)
                    OutlinedButton.icon(
                      onPressed: () => Navigator.maybePop(context),
                      icon: const Icon(GIcons.back, size: 16),
                      label: const Text('Back'),
                    ),
                  // View mode switcher
                  Tooltip(
                    message: _isSinglePageMode ? 'Switch to Step-by-Step Wizard' : 'Switch to Single Screen Form',
                    child: OutlinedButton.icon(
                      onPressed: () {
                        setState(() {
                          _isSinglePageMode = !_isSinglePageMode;
                        });
                      },
                      icon: Icon(_isSinglePageMode ? Icons.view_agenda_rounded : Icons.splitscreen_rounded, size: 16),
                      label: Text(_isSinglePageMode ? 'Single Screen' : 'Wizard Mode'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Clear / Reset Form',
                    icon: const Icon(GIcons.refresh),
                    onPressed: () => _confirmAndResetForm(),
                  ),
                ],
                // Interactive stepper (3-step wizard) - only shown in wizard mode
                tabs: _isSinglePageMode
                    ? null
                    : OfficeErpTabs(
                        labels: [for (final s in steps) s.$1],
                        icons: [
                          for (final (i, s) in steps.indexed) _currentStep > i ? Icons.check_circle_rounded : s.$2,
                        ],
                        selected: _currentStep,
                        onChanged: _goToStep,
                      ),
                flush: true,
                child: Column(
                  children: [
                    // Main form body
                    Expanded(
                      child: FadeTransition(
                        opacity: _fadeAnim,
                        child: _isSinglePageMode
                            ? _buildStepWrapper(_buildSinglePageBody())
                            : PageView(
                                controller: _pageController,
                                physics: const NeverScrollableScrollPhysics(),
                                onPageChanged: (page) => setState(() => _currentStep = page),
                                children: [
                                  _buildStepWrapper(_buildStep0DepartmentAndRole()),
                                  _buildStepWrapper(_buildStep1PersonalAndAccount()),
                                  _buildStepWrapper(_buildStep2StationAndBiometrics()),
                                ],
                              ),
                      ),
                    ),

                    // Sticky bottom action bar
                    _buildBottomActionBar(),
                  ],
                ),
              ),
            ),
          ),

          // Loading overlay
          if (_loading)
            Container(
              color: c.textPrimary.withValues(alpha: 0.35),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: OfficeErp.radius,
                    border: Border.all(color: c.border),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 36, height: 36,
                        child: CircularProgressIndicator(color: c.brand, strokeWidth: 3),
                      ),
                      const SizedBox(height: Gsp.sp4),
                      Text('Creating User Account...', style: GText.body1Bold(c.textPrimary)),
                      const SizedBox(height: Gsp.sp1),
                      Text('Securing credentials & configuring station access', style: GText.caption(c.textMuted)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Single-page mode: all three sections. On wide screens identity + station
  /// sit on the left and department + role on the right.
  Widget _buildSinglePageBody() {
    return LayoutBuilder(builder: (context, box) {
      if (box.maxWidth >= 1000) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildStep1PersonalAndAccount(),
                  const SizedBox(height: Gsp.sp5),
                  _buildStep2StationAndBiometrics(),
                ],
              ),
            ),
            const SizedBox(width: Gsp.sp4),
            Expanded(child: _buildStep0DepartmentAndRole()),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildStep1PersonalAndAccount(),
          const SizedBox(height: Gsp.sp5),
          _buildStep0DepartmentAndRole(),
          const SizedBox(height: Gsp.sp5),
          _buildStep2StationAndBiometrics(),
        ],
      );
    });
  }

  void _confirmAndResetForm() {
    showDialog(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _RegDialog(
          icon: GIcons.refresh,
          tone: c.danger,
          title: 'Reset Form?',
          onClose: () => Navigator.pop(ctx),
          body: Text('All entered registration fields will be cleared.', style: GText.body2(c.textSecondary)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () {
                Navigator.pop(ctx);
                _formKey.currentState?.reset();
                setState(() {
                  _selectedDepartment   = null;
                  _selectedRole         = null;
                  _profileImageBytes    = null;
                  _profileImageXFile    = null;
                  _degreeFile           = null;
                  _profilePictureBase64 = null;
                  _degreeBase64         = null;
                  _selectedBranch       = null;
                  _selectedDispensary   = null;
                  _selectedDispensaries.clear();
                  _selectedDegree       = null;
                  _selectedStudentId    = null;
                  _currentStep          = 0;
                  _isUsernameAvailable  = null;
                  _isEmailAvailable     = null;
                  _usernameError        = null;
                  _emailError           = null;
                });
                if (_pageController.hasClients) {
                  _pageController.jumpToPage(0);
                }
                for (final c in [
                  _usernameController, _emailController, _passwordController,
                  _phoneController, _customDegreeController,
                ]) { c.clear(); }
              },
              child: const Text('Reset'),
            ),
          ],
        );
      },
    );
  }

  // ── Step Wrapper with Responsive Scroll ──────────────────────────────────
  Widget _buildStepWrapper(Widget content) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp4, Gsp.sp4, Gsp.sp5),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1280),
          child: content,
        ),
      ),
    );
  }

  // ── Available Roles Helper ───────────────────────────────────────────────
  List<Map<String, dynamic>> _getAvailableRolesForDept(Map<String, dynamic> dept) {
    var roles = List<Map<String, dynamic>>.from(dept['roles'] as List);
    if (_getCurrentUserRole() != 'chairman') {
      roles = roles.where((r) => (r['value'] as String).toLowerCase().trim() != 'chairman').toList();
    }
    return roles;
  }

  /// A selectable bordered tile (department, role, teaching type, shift).
  Widget _choiceTile({
    required bool selected,
    required VoidCallback onTap,
    required IconData icon,
    required Widget title,
    String? subtitle,
    Widget? trailing,
    double minHeight = 52,
    bool radio = true,
  }) {
    final c = context.comfort;
    return Material(
      color: selected ? c.brandSoft : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: OfficeErp.radius,
        side: BorderSide(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: BoxConstraints(minHeight: minHeight),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          child: Row(
            children: [
              Icon(icon, size: 18, color: selected ? c.brand : c.textMuted),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    title,
                    if (subtitle != null)
                      Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: Gsp.sp2), trailing],
              const SizedBox(width: Gsp.sp2),
              Icon(
                selected
                    ? Icons.check_circle_rounded
                    : (radio ? Icons.radio_button_unchecked_rounded : Icons.check_box_outline_blank_rounded),
                color: selected ? c.brand : c.borderStrong,
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Lays tiles out in [cols] columns (one column on narrow screens).
  Widget _tileGrid(List<Widget> tiles, {int cols = 2, double breakpoint = 520}) {
    return LayoutBuilder(builder: (context, box) {
      final n = box.maxWidth >= breakpoint ? cols : 1;
      final w = (box.maxWidth - Gsp.sp2 * (n - 1)) / n;
      return Wrap(
        spacing: Gsp.sp2,
        runSpacing: Gsp.sp2,
        children: [for (final t in tiles) SizedBox(width: w.floorToDouble(), child: t)],
      );
    });
  }

  // ── Step 0: Department & Role ─────────────────────────────────────────────
  Widget _buildStep0DepartmentAndRole() {
    final c = context.comfort;
    final selectedDeptData = _selectedDepartment != null
        ? _departments.firstWhere((d) => d['name'] == _selectedDepartment, orElse: () => _departments.first)
        : null;

    final List<Map<String, dynamic>> roles = selectedDeptData != null
        ? _getAvailableRolesForDept(selectedDeptData)
        : [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle(
          title: 'Department & Operational Role',
          subtitle: 'Select the operational department to choose the staff role and system permissions.',
          icon: Icons.hub_rounded,
        ),
        const SizedBox(height: Gsp.sp3),

        _buildCard(
          title: 'Department',
          icon: Icons.apartment_rounded,
          child: _tileGrid(
            cols: 3,
            breakpoint: 600,
            [
              for (final dept in _departments)
                Builder(builder: (context) {
                  final isSelected = _selectedDepartment == dept['name'];
                  final roleCount = _getAvailableRolesForDept(dept).length;
                  return _choiceTile(
                    selected: isSelected,
                    icon: dept['icon'] as IconData,
                    title: Text(
                      dept['name'] as String,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.body2Bold(isSelected ? c.brandStrong : c.textPrimary),
                    ),
                    subtitle: roleCount == 1 ? '1 Role' : '$roleCount Roles',
                    onTap: () {
                      setState(() {
                        _selectedDepartment = dept['name'] as String;
                        _selectedRole = null;
                        _selectedDegree = null;
                        _customDegreeController.clear();
                        _degreeFile = null;
                        if (!_requiresBranch()) _selectedBranch = null;
                      });
                    },
                  );
                }),
            ],
          ),
        ),

        const SizedBox(height: Gsp.sp3),

        // Roles
        if (_selectedDepartment == null)
          Container(
            padding: const EdgeInsets.all(Gsp.sp5),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.border),
            ),
            child: Column(
              children: [
                Icon(Icons.touch_app_rounded, size: 32, color: c.textMuted),
                const SizedBox(height: Gsp.sp2),
                Text('Select a Department Above', style: GText.body2Bold(c.textSecondary)),
                const SizedBox(height: 2),
                Text('Available roles for that department will appear here.', style: GText.caption(c.textMuted)),
              ],
            ),
          )
        else
          _buildCard(
            title: 'Available Roles for ${_selectedDepartment!}',
            icon: Icons.badge_rounded,
            trailing: _selectedRole != null ? OfficeErpChip('Selected: $_selectedRole', color: c.brand) : null,
            child: _tileGrid(
              [
                for (final role in roles)
                  Builder(builder: (context) {
                    final isRoleSelected = _selectedRole == role['value'];
                    final type = role['type'] as String;

                    String badgeLabel = 'Staff';
                    if (type == 'crown') {
                      badgeLabel = 'Executive';
                    } else if (type == 'shield') {
                      badgeLabel = 'System';
                    } else if (type == 'hybrid') {
                      badgeLabel = 'Hybrid Multi-Duty';
                    } else if (type == 'madrassa') {
                      badgeLabel = 'Faculty';
                    } else if (type == 'school') {
                      badgeLabel = 'Faculty';
                    }

                    return _choiceTile(
                      selected: isRoleSelected,
                      icon: role['icon'] as IconData,
                      title: Text(
                        role['label'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GText.body2Bold(isRoleSelected ? c.brandStrong : c.textPrimary),
                      ),
                      subtitle: badgeLabel,
                      onTap: () {
                        setState(() {
                          _selectedRole = role['value'] as String;
                          if (_selectedRole != 'Doctor' && _selectedRole != 'doc+rec' && _selectedRole != 'doc+dis' && _selectedRole != 'doc+rec+dis') {
                            _selectedDegree = null;
                            _customDegreeController.clear();
                            _degreeFile = null;
                          }
                          if (!_requiresBranch()) _selectedBranch = null;
                        });
                      },
                    );
                  }),
              ],
            ),
          ),
      ],
    );
  }

  // ── Step 1: User Account & Credentials ────────────────────────────────────
  Widget _buildStep1PersonalAndAccount() {
    final c = context.comfort;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle(
          title: 'User Identity & Login Credentials',
          subtitle: 'Set up login username, authentication password, and contact telephone number.',
          icon: Icons.person_outline_rounded,
        ),
        const SizedBox(height: Gsp.sp3),

        // Profile Avatar
        _buildAvatarUploader(),
        const SizedBox(height: Gsp.sp3),

        PersonMatchSuggest(
          side: PersonSide.employee,
          name: _usernameController,
          cnic: _cnicController,
          phone: _phoneController,
          onPick: (m) => setState(() {
            if (m.name.isNotEmpty) _usernameController.text = m.name;
            if (m.cnic.isNotEmpty) _cnicController.text = m.cnic;
            if (m.phone.isNotEmpty) _phoneController.text = m.phone;
            final b = _branches.where((x) => x['id'].toString().toLowerCase() == m.branch.toLowerCase()).firstOrNull;
            if (b != null) {
              _selectedBranch = b['name'] as String;
              _branchManuallySelected = true;
            }
            if (m.photo.isNotEmpty && !m.photo.startsWith('http') && _profilePictureBase64 == null) _profilePictureBase64 = m.photo;
            _pickedEmployeeId = m.id;
            _pickedEmployeeLabel = m.role.isNotEmpty ? '${m.name} (${m.role})' : m.name;
            _linkPickedEmployee = true;
          }),
        ),
        if (_pickedEmployeeId != null)
          CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _linkPickedEmployee,
            onChanged: (v) => setState(() => _linkPickedEmployee = v ?? false),
            title: Text('Link this login to the employee $_pickedEmployeeLabel'),
            subtitle: const Text('Untick to keep them as separate records (details stay filled in). Role and department are chosen below.'),
          ),

        // Credential Details
        _buildCard(
          title: 'Account Credentials',
          icon: Icons.lock_outline_rounded,
          child: Column(
            children: [
              _buildResponsiveFieldPair([
                _buildField(
                  controller: _usernameController,
                  label: 'Username / Display Name',
                  hint: 'e.g. dr_tariq or ahmad_khan',
                  icon: Icons.alternate_email_rounded,
                  required: true,
                  customSuffix: _isCheckingUsername
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: Padding(
                            padding: EdgeInsets.all(12),
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : _isUsernameAvailable == true
                          ? Icon(Icons.check_circle_rounded, color: c.success, size: 19)
                          : _isUsernameAvailable == false
                              ? Icon(Icons.cancel_rounded, color: c.danger, size: 19)
                              : null,
                  helperText: _isUsernameAvailable == true ? '✓ Username is available' : null,
                  customErrorText: _usernameError,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return 'Username is required';
                    if (_usernameError != null) return _usernameError;
                    return null;
                  },
                ),
                _buildField(
                  controller: _emailController,
                  label: 'Official Email Address',
                  hint: 'staff@gmwf.org',
                  icon: Icons.mail_outline_rounded,
                  required: true,
                  keyboardType: TextInputType.emailAddress,
                  customSuffix: _isCheckingEmail
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: Padding(
                            padding: EdgeInsets.all(12),
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : _isEmailAvailable == true
                          ? Icon(Icons.check_circle_rounded, color: c.success, size: 19)
                          : _isEmailAvailable == false
                              ? Icon(Icons.cancel_rounded, color: c.danger, size: 19)
                              : null,
                  helperText: _isEmailAvailable == true ? '✓ Email address is available' : null,
                  customErrorText: _emailError,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return 'Email is required';
                    if (!v.contains('@') || !v.contains('.')) return 'Enter a valid email address';
                    if (_emailError != null) return _emailError;
                    return null;
                  },
                ),
              ]),
              const SizedBox(height: Gsp.sp3),
              _buildResponsiveFieldPair([
                _buildField(
                  controller: _passwordController,
                  label: 'Initial Password',
                  hint: 'Minimum 6 characters',
                  icon: Icons.lock_outline_rounded,
                  isPassword: true,
                  required: true,
                  helperText: _passwordStrengthText ?? 'Minimum 6 characters required',
                  helperColor: _passwordStrengthColor ?? c.textMuted,
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return 'Password is required';
                    if (v.trim().length < 6) return 'Password must be at least 6 characters';
                    return null;
                  },
                ),
                _buildField(
                  controller: _phoneController,
                  label: 'Contact Phone Number (Optional)',
                  hint: '03001234567',
                  icon: Icons.phone_android_rounded,
                  keyboardType: TextInputType.phone,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(11),
                  ],
                ),
              ]),
              const SizedBox(height: Gsp.sp3),
              _buildResponsiveFieldPair([
                _buildField(
                  controller: _cnicController,
                  label: 'CNIC Number (Optional)',
                  hint: 'xxxxx-xxxxxxxx-x',
                  icon: Icons.credit_card_rounded,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    _CnicInputFormatter(),
                    LengthLimitingTextInputFormatter(15),
                  ],
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null; // optional
                    final digits = v.replaceAll('-', '');
                    if (digits.length != 13) return 'CNIC must be 13 digits (xxxxx-xxxxxxxx-x)';
                    return null;
                  },
                ),
              ]),
            ],
          ),
        ),
      ],
    );
  }

  // ── Step 2: Station, Facilities & Biometrics ──────────────────────────────
  Widget _buildStep2StationAndBiometrics() {
    final c = context.comfort;
    final requiresBranch = _requiresBranch();
    final isDoctor = _selectedRole != null &&
        (_selectedRole!.toLowerCase() == 'doctor' || _selectedRole!.toLowerCase().contains('doc'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionTitle(
          title: 'Station Assignment & Facilities',
          subtitle: 'Assign branch location, facility shift schedule, and access privileges.',
          icon: Icons.location_on_outlined,
        ),
        const SizedBox(height: Gsp.sp3),

        // Branch
        _buildCard(
          title: 'Branch Station Assignment',
          icon: Icons.business_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!requiresBranch) ...[
                _buildGlobalBadge(),
              ] else ...[
                Text(
                  'Select the primary operating branch station for this staff user:',
                  style: GText.caption(c.textSecondary),
                ),
                const SizedBox(height: Gsp.sp2),
                _buildBranchDropdown(),
              ],
            ],
          ),
        ),

        // Dispensary Multi-Camp & Shifts
        _buildDispensaryDropdown(),

        // Madrassa Teacher Specialization (Nazra, Hifz, Both) & Shifts
        if (_selectedRole == 'Madrassa Teacher') ...[
          const SizedBox(height: Gsp.sp3),
          _buildMadrassaTeachingTypeSelector(),
          const SizedBox(height: Gsp.sp3),
          _buildMadrassaTeacherSessionSelector(),
        ],

        // Madrassa Parent Child Selector
        if (_selectedRole == 'Madrassa Parent') ...[
          const SizedBox(height: Gsp.sp3),
          _buildCard(
            title: 'Associated Student Profile',
            icon: Icons.child_care_rounded,
            child: _buildChildDropdown(),
          ),
        ],

        // Doctor Qualifications
        if (isDoctor) ...[
          const SizedBox(height: Gsp.sp3),
          _buildCard(
            title: 'Medical Degree & Licensing',
            icon: Icons.medical_services_outlined,
            child: Column(
              children: [
                _buildSimpleDropdown(
                  initialValue: _selectedDegree,
                  items: _degrees,
                  hint: 'Select Medical Degree *',
                  icon: Icons.school_outlined,
                  onChanged: (v) => setState(() {
                    _selectedDegree = v;
                    if (v != 'Other') _customDegreeController.clear();
                  }),
                  validator: (v) => isDoctor && v == null ? 'Medical degree is required' : null,
                ),
                if (_selectedDegree == 'Other') ...[
                  const SizedBox(height: Gsp.sp3),
                  _buildField(
                    controller: _customDegreeController,
                    label: 'Specify Degree Name',
                    hint: 'e.g. FCPS Surgery',
                    icon: Icons.edit_note_rounded,
                    required: true,
                    validator: (v) => v?.trim().isEmpty ?? true ? 'Degree name is required' : null,
                  ),
                ],
                const SizedBox(height: Gsp.sp3),
                MediaUploadTile(
                  label: 'PMDC License / Degree Certificate (PDF or Image)',
                  icon: Icons.verified_user_outlined,
                  initialValue: _degreeBase64,
                  isDocument: true,
                  onChanged: (val) => setState(() => _degreeBase64 = val),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: Gsp.sp3),

        // Summary Preview
        _buildSummaryCard(),
      ],
    );
  }

  // ── Summary Card ──────────────────────────────────────────────────────────
  Widget _buildSummaryCard() {
    return _buildCard(
      title: 'User Registration Summary Preview',
      icon: Icons.fact_check_rounded,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _summaryRow('Department:', _selectedDepartment ?? 'Not chosen'),
          _summaryRow('Role:', _selectedRole ?? 'Not chosen'),
          _summaryRow('Branch / Station:', _requiresBranch() ? (_selectedBranch ?? 'Not assigned') : 'Global Executive (All)'),
          _summaryRow('Account Username:', _usernameController.text.trim().isNotEmpty ? _usernameController.text.trim() : 'None'),
          _summaryRow('Email:', _emailController.text.trim().isNotEmpty ? _emailController.text.trim() : 'None'),
          if (_phoneController.text.trim().isNotEmpty)
            _summaryRow('Phone:', _phoneController.text.trim()),
          if (_selectedRole == 'Madrassa Teacher') ...[
            _summaryRow(
              'Teaching Focus:',
              _selectedMadrassaTeachingType == 'nazra'
                  ? '📖 Nazra (Reading & Recitation)'
                  : _selectedMadrassaTeachingType == 'both'
                      ? '✨ Hifz & Nazra (Combined)'
                      : '🕋 Hifz (Memorization)',
            ),
            _summaryRow(
              'Teaching Shift:',
              _selectedMadrassaSession == 'all'
                  ? '📑 All Shifts (Full-Day Coverage)'
                  : _selectedMadrassaSessions.length > 1
                      ? '🕒 ${_selectedMadrassaSessions.map((s) => s[0].toUpperCase() + s.substring(1)).join(', ')}'
                      : _selectedMadrassaSession == 'morning'
                          ? '☀️ Morning (8:00 AM – 2:00 PM)'
                          : _selectedMadrassaSession == 'evening'
                              ? '🌅 Evening (2:00 PM – 8:00 PM)'
                              : _selectedMadrassaSession == 'night'
                                  ? '🌙 Night (8:00 PM – 8:00 AM)'
                                  : _selectedMadrassaSession,
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryRow(String label, String value) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: GText.caption(c.textMuted)),
          ),
          Expanded(
            child: Text(value, style: GText.body2Bold(c.textPrimary)),
          ),
        ],
      ),
    );
  }

  // ── Bottom Action Bar ─────────────────────────────────────────────────────
  Widget _buildBottomActionBar() {
    final c = context.comfort;
    final isLastStep = _currentStep == _totalSteps - 1;

    final List<Widget> children;
    if (_isSinglePageMode) {
      children = [
        OutlinedButton.icon(
          onPressed: _loading ? null : () => _confirmAndResetForm(),
          icon: const Icon(GIcons.refresh, size: 16),
          label: const Text('Reset Form'),
        ),
        const Spacer(),
        FilledButton.icon(
          onPressed: _loading ? null : _registerUser,
          icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
          label: const Text('Create User Account'),
        ),
      ];
    } else {
      children = [
        // Back (hidden on first step)
        if (_currentStep > 0)
          OutlinedButton.icon(
            onPressed: _loading ? null : () => _goToStep(_currentStep - 1),
            icon: const Icon(GIcons.back, size: 16),
            label: const Text('Back'),
          )
        else
          const SizedBox.shrink(),

        const Spacer(),

        // Next or Register
        if (!isLastStep)
          FilledButton.icon(
            onPressed: () => _goToStep(_currentStep + 1),
            icon: const Icon(GIcons.forward, size: 16),
            label: const Text('Next Step'),
          )
        else
          FilledButton.icon(
            onPressed: _loading ? null : _registerUser,
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
            label: const Text('Create User Account'),
          ),
      ];
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2 + 2),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1280),
          child: Row(children: children),
        ),
      ),
    );
  }

  // ── Avatar Uploader ───────────────────────────────────────────────────────
  Widget _buildAvatarUploader() {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      padding: const EdgeInsets.all(Gsp.sp3),
      child: Row(
        children: [
          GestureDetector(
            onTap: _pickProfileImage,
            child: Stack(
              children: [
                Container(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: _profileImageBytes != null ? c.brand : c.border, width: 2),
                  ),
                  child: Builder(
                    builder: (context) {
                      final displayBytes = _profileImageBytes ?? ImageUploadService.decodeBase64ToBytes(_profilePictureBase64);
                      return CircleAvatar(
                        radius: 30,
                        backgroundColor: c.surfaceSunken,
                        backgroundImage: displayBytes != null ? MemoryImage(displayBytes) : null,
                        child: displayBytes == null
                            ? Icon(Icons.person_outline_rounded, size: 26, color: c.textMuted)
                            : null,
                      );
                    },
                  ),
                ),
                PositionedDirectional(
                  end: 0, bottom: 0,
                  child: GestureDetector(
                    onTap: _profileImageBytes != null ? _removeProfileImage : _pickProfileImage,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: _profileImageBytes != null ? c.danger : c.brand,
                        shape: BoxShape.circle,
                        border: Border.all(color: c.surface, width: 2),
                      ),
                      child: Icon(
                        _profileImageBytes != null ? Icons.close_rounded : Icons.camera_alt_rounded,
                        color: c.onBrand, size: 12,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: Gsp.sp4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Profile Photo (Optional)', style: GText.body2Bold(c.textPrimary)),
                const SizedBox(height: 2),
                Text(
                  'Upload a clear passport-style staff photo for badge printing and ID verification.',
                  style: GText.caption(c.textMuted),
                ),
                const SizedBox(height: Gsp.sp1),
                Wrap(
                  spacing: Gsp.sp2,
                  children: [
                    TextButton.icon(
                      onPressed: _pickProfileImage,
                      icon: const Icon(Icons.upload_rounded, size: 16),
                      label: Text(_profileImageBytes == null ? 'Upload Photo' : 'Change Photo'),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                    if (_profileImageBytes != null)
                      TextButton.icon(
                        onPressed: _removeProfileImage,
                        icon: const Icon(Icons.delete_outline_rounded, size: 16),
                        label: const Text('Remove'),
                        style: TextButton.styleFrom(
                          foregroundColor: c.danger,
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Helper UI Components ─────────────────────────────────────────────────
  /// Section heading: plain text on the page, no card.
  Widget _buildSectionTitle({
    required String title,
    required String subtitle,
    required IconData icon,
  }) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2),
      child: Row(
        children: [
          Icon(icon, color: c.textSecondary, size: 18),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: GText.h3(c.textPrimary).copyWith(fontSize: 16)),
                Text(subtitle, style: GText.caption(c.textMuted)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A bordered group with a slim title bar (same as the Users screens).
  Widget _buildCard({
    required String title,
    required IconData icon,
    required Widget child,
    Widget? trailing,
    EdgeInsetsGeometry padding = const EdgeInsets.all(Gsp.sp4),
  }) {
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
          Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp2, Gsp.sp3, Gsp.sp2),
            child: Row(
              children: [
                Icon(icon, color: c.textSecondary, size: 16),
                const SizedBox(width: Gsp.sp2),
                Expanded(child: Text(title, style: GText.body1Bold(c.textPrimary))),
                ?trailing,
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }

  Widget _buildResponsiveFieldPair(List<Widget> children) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 600) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children
                .expand((w) => [Expanded(child: w), const SizedBox(width: Gsp.sp3)])
                .toList()
              ..removeLast(),
          );
        } else {
          return Column(
            children: children
                .expand((w) => [w, const SizedBox(height: Gsp.sp3)])
                .toList()
              ..removeLast(),
          );
        }
      },
    );
  }

  Widget _buildField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    String? hint,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
    bool isPassword = false,
    bool required   = false,
    int maxLines    = 1,
    Widget? customSuffix,
    String? helperText,
    Color? helperColor,
    String? customErrorText,
    String? Function(String?)? validator,
  }) {
    final c = context.comfort;
    return TextFormField(
      controller: controller,
      obscureText: isPassword && _obscurePassword,
      keyboardType: keyboardType,
      inputFormatters: inputFormatters,
      maxLines: maxLines,
      style: GText.body2(c.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        labelText: required ? '$label *' : label,
        hintText: hint,
        prefixIcon: Icon(icon, size: 18),
        suffixIcon: customSuffix ?? (isPassword
            ? IconButton(
                icon: Icon(
                  _obscurePassword ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                  size: 18,
                ),
                onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
              )
            : null),
        helperText: helperText,
        helperStyle: GText.caption(helperColor ?? c.success).copyWith(fontWeight: FontWeight.w600),
        errorText: customErrorText,
        errorStyle: const TextStyle(fontSize: 11),
      ),
      validator: validator,
    );
  }

  Widget _buildSimpleDropdown({
    required String? initialValue,
    required List<String> items,
    required String hint,
    required IconData icon,
    required Function(String?)? onChanged,
    String? Function(String?)? validator,
    String Function(String)? itemLabel,
  }) {
    final c = context.comfort;
    return DropdownButtonFormField<String>(
      initialValue: initialValue,
      hint: Text(hint, style: GText.body2(c.textMuted)),
      isExpanded: true,
      icon: const Icon(Icons.keyboard_arrow_down_rounded),
      decoration: InputDecoration(
        isDense: true,
        prefixIcon: Icon(icon, size: 18),
        errorStyle: const TextStyle(fontSize: 11),
      ),
      items: items.map((e) => DropdownMenuItem(
        value: e,
        child: Text(itemLabel != null ? itemLabel(e) : e, style: GText.body2(c.textPrimary)),
      )).toList(),
      onChanged: onChanged,
      validator: validator,
    );
  }

  Widget _buildBranchDropdown() {
    final c = context.comfort;
    final requiresBranch = _requiresBranch();
    final isBranchLoading = _branches.isEmpty;
    final hintText = !requiresBranch
        ? 'Global Access (No branch required)'
        : (isBranchLoading ? 'Loading branches...' : 'Select Station Branch *');

    final bool branchExists = _selectedBranch != null && _branches.any((b) => b['name'] == _selectedBranch);
    final String? effectiveValue = branchExists ? _selectedBranch : null;

    return DropdownButtonFormField<String>(
      key: ValueKey('branch_${requiresBranch}_${effectiveValue}_${_branches.length}'),
      initialValue: effectiveValue,
      isExpanded: true,
      icon: const Icon(Icons.keyboard_arrow_down_rounded),
      decoration: InputDecoration(
        isDense: true,
        prefixIcon: const Icon(Icons.location_city_rounded, size: 18),
        suffixIcon: isBranchLoading && requiresBranch
            ? SizedBox(
                width: 24, height: 24,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  icon: const Icon(GIcons.refresh, size: 18),
                  tooltip: 'Reload branches',
                  onPressed: _loadBranches,
                ),
              )
            : null,
        errorStyle: const TextStyle(fontSize: 11),
      ),
      hint: Text(hintText, style: GText.body2(c.textMuted)),
      items: !requiresBranch
          ? []
          : _branches.map((b) {
              final name = b['name'] as String;
              return DropdownMenuItem(
                value: name,
                child: Text(name, style: GText.body2(c.textPrimary)),
              );
            }).toList(),
      onChanged: !requiresBranch
          ? null
          : (v) {
              setState(() {
                _selectedBranch = v;
                _branchManuallySelected = true; // Mark user as having explicitly chosen
                _selectedStudentId = null;
                if (_selectedRole == 'Madrassa Parent') {
                  final bId = _getBranchId();
                  _loadStudentsForBranch(bId);
                }
              });
            },
      validator: (v) {
        if (requiresBranch && v == null) {
          return 'Branch is mandatory';
        }
        return null;
      },
    );
  }

  Widget _buildDispensaryDropdown() {
    final c = context.comfort;
    final bool isDispensaryRelated = (_selectedDepartment?.toLowerCase() == 'dispensary') ||
        ['doctor', 'receptionist', 'dispenser', 'rec+dis', 'doc+rec', 'doc+dis', 'doc+rec+dis', 'supervisor', 'branch manager']
            .contains(_selectedRole?.toLowerCase().trim());
    if (!isDispensaryRelated || _selectedBranch == null) return const SizedBox.shrink();

    String bId = '';
    try { bId = _getBranchId().toLowerCase().trim(); } catch (_) {}

    List<Map<String, dynamic>> rawDispensaries = CampSessionService.getCampsForBranch(bId, includeClosed: false);
    if (rawDispensaries.isEmpty) return const SizedBox.shrink();

    final isAllSelected = _selectedDispensaries.isEmpty;

    Widget campRow({required String label, required bool selected, required ValueChanged<bool> onSelected, bool last = false, Widget? trailing}) {
      return InkWell(
        onTap: () => onSelected(!selected),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsetsDirectional.only(start: Gsp.sp1, end: Gsp.sp3),
          decoration: BoxDecoration(
            color: selected ? c.brandSoft.withValues(alpha: 0.5) : null,
            border: last ? null : Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Checkbox(
                value: selected,
                visualDensity: VisualDensity.compact,
                onChanged: (v) => onSelected(v ?? false),
              ),
              Expanded(
                child: Text(label, style: selected ? GText.body2Bold(c.textPrimary) : GText.body2(c.textSecondary)),
              ),
              ?trailing,
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: Gsp.sp3),
      child: _buildCard(
        title: 'Dispensary Camps & Operating Shift Schedule',
        icon: Icons.local_hospital_rounded,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp2),
              child: Text(
                'Select which facility camp(s) this healthcare staff user operates at:',
                style: GText.caption(c.textSecondary),
              ),
            ),
            Divider(height: 1, color: c.border),
            campRow(
              label: 'All Dispensaries (Central)',
              selected: isAllSelected,
              onSelected: (selected) {
                setState(() {
                  _selectedDispensaries.clear();
                  _selectedDispensary = null;
                  _campSessions.clear();
                });
              },
            ),
            for (final (i, d) in rawDispensaries.indexed)
              Builder(builder: (context) {
                final id = (d['id'] ?? '').toString().toLowerCase().trim();
                final label = (d['name'] ?? d['id'] ?? '').toString();
                final isSelected = _selectedDispensaries.contains(id);
                final currentSession = _campSessions[id] ?? 'morning';

                return campRow(
                  label: label,
                  selected: isSelected,
                  last: i == rawDispensaries.length - 1,
                  onSelected: (selected) {
                    setState(() {
                      if (selected) {
                        _selectedDispensaries.add(id);
                        _campSessions[id] ??= 'morning';
                      } else {
                        _selectedDispensaries.remove(id);
                        _campSessions.remove(id);
                      }
                      _selectedDispensary = _selectedDispensaries.isNotEmpty ? _selectedDispensaries.first : null;
                    });
                  },
                  // Mandatory shift per selected facility
                  trailing: !isSelected
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('Shift: ', style: GText.caption(c.textMuted)),
                            DropdownButton<String>(
                              value: currentSession,
                              underline: const SizedBox.shrink(),
                              isDense: true,
                              style: GText.body2(c.textPrimary),
                              items: const [
                                DropdownMenuItem(value: 'morning', child: Text('☀️ Morning')),
                                DropdownMenuItem(value: 'evening', child: Text('🌅 Evening')),
                                DropdownMenuItem(value: 'night', child: Text('🌙 Night')),
                                DropdownMenuItem(value: 'all', child: Text('📑 All Sessions')),
                              ],
                              onChanged: (val) {
                                if (val != null) {
                                  setState(() => _campSessions[id] = val);
                                }
                              },
                            ),
                          ],
                        ),
                );
              }),
            // Selected camps that are no longer in the open list keep their shift row.
            ..._selectedDispensaries
                .where((campId) => !rawDispensaries.any((d) => (d['id'] ?? '').toString().toLowerCase().trim() == campId))
                .map((campId) {
              final currentSession = _campSessions[campId] ?? 'morning';
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
                decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
                child: Row(
                  children: [
                    Icon(Icons.location_on, size: 16, color: c.textMuted),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(child: Text(campId, style: GText.body2Bold(c.textPrimary))),
                    Text('Shift: ', style: GText.caption(c.textMuted)),
                    DropdownButton<String>(
                      value: currentSession,
                      underline: const SizedBox.shrink(),
                      isDense: true,
                      style: GText.body2(c.textPrimary),
                      items: const [
                        DropdownMenuItem(value: 'morning', child: Text('☀️ Morning')),
                        DropdownMenuItem(value: 'evening', child: Text('🌅 Evening')),
                        DropdownMenuItem(value: 'night', child: Text('🌙 Night')),
                        DropdownMenuItem(value: 'all', child: Text('📑 All Sessions')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setState(() => _campSessions[campId] = val);
                        }
                      },
                    ),
                  ],
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildMadrassaTeachingTypeSelector() {
    final c = context.comfort;
    if (_selectedRole != 'Madrassa Teacher') return const SizedBox.shrink();

    const types = [
      {
        'value': 'nazra',
        'label': 'Nazra',
        'arabic': 'نَظْرَة',
        'sub': 'Quran Reading, Qaida & Recitation',
        'icon': Icons.menu_book_rounded,
        'badge': 'Reading & Recitation',
      },
      {
        'value': 'hifz',
        'label': 'Hifz',
        'arabic': 'حِفْظ',
        'sub': 'Quran Memorization & Revision',
        'icon': Icons.auto_stories_rounded,
        'badge': 'Memorization Focus',
      },
      {
        'value': 'both',
        'label': 'Both',
        'arabic': 'حِفْظ + نَظْرَة',
        'sub': 'Combined Hifz & Nazra classes',
        'icon': Icons.import_contacts_rounded,
        'badge': 'Full Quranic Spectrum',
      },
    ];

    return _buildCard(
      title: 'Teaching Specialization & Focus (تخصص / تدریسی شعبہ) *',
      icon: Icons.menu_book_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Select whether this teacher specializes in Nazra (Reading/Qaida), Hifz (Memorization), or both:',
            style: GText.caption(c.textSecondary),
          ),
          const SizedBox(height: Gsp.sp3),
          for (final item in types)
            Padding(
              padding: const EdgeInsets.only(bottom: Gsp.sp2),
              child: Builder(builder: (context) {
                final isSelected = _selectedMadrassaTeachingType == item['value'];
                return _choiceTile(
                  selected: isSelected,
                  icon: item['icon'] as IconData,
                  title: Wrap(
                    spacing: Gsp.sp2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(item['label'] as String, style: GText.body2Bold(isSelected ? c.brandStrong : c.textPrimary)),
                      Text(item['arabic'] as String, style: GText.body2(c.textMuted)),
                    ],
                  ),
                  subtitle: item['sub'] as String,
                  trailing: OfficeErpChip(item['badge'] as String, color: isSelected ? c.brand : c.textMuted),
                  onTap: () {
                    setState(() {
                      _selectedMadrassaTeachingType = item['value'] as String;
                    });
                  },
                );
              }),
            ),
        ],
      ),
    );
  }

  Widget _buildMadrassaTeacherSessionSelector() {
    final c = context.comfort;
    if (_selectedRole != 'Madrassa Teacher') return const SizedBox.shrink();

    String bId = '';
    try { bId = _getBranchId().toLowerCase().trim(); } catch (_) {}
    final List<String> availableSessions = CampSessionService.getMadrassaSessions(bId);

    const shiftOptions = [
      {
        'value': 'morning',
        'label': 'Morning Shift',
        'arabic': 'صبح کا سیشن',
        'time': '8:00 AM – 2:00 PM',
        'icon': Icons.wb_sunny_rounded,
      },
      {
        'value': 'evening',
        'label': 'Evening Shift',
        'arabic': 'شام کا سیشن',
        'time': '2:00 PM – 8:00 PM',
        'icon': Icons.wb_twilight_rounded,
      },
      {
        'value': 'night',
        'label': 'Night Shift',
        'arabic': 'رات کا سیشن',
        'time': '8:00 PM – 8:00 AM',
        'icon': Icons.nights_stay_rounded,
      },
      {
        'value': 'all',
        'label': 'All Shifts',
        'arabic': 'تمام سیشنز / مکمل دن',
        'time': 'Full-Day Coverage',
        'icon': Icons.all_inclusive_rounded,
      },
    ];

    final filteredShifts = shiftOptions.where((s) {
      final val = s['value'] as String;
      if (val == 'all') return true;
      if (availableSessions.isEmpty) return true;
      return availableSessions.contains(val);
    }).toList();

    return _buildCard(
      title: 'Madrassa Teaching Shift / Session (تدریسی اوقات و سیشن) *',
      icon: Icons.schedule_rounded,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Select the operational teaching shift(s) this instructor is assigned to:',
            style: GText.caption(c.textSecondary),
          ),
          const SizedBox(height: Gsp.sp3),
          // Interactive shift tiles
          _tileGrid(
            breakpoint: 540,
            [
              for (final s in filteredShifts)
                Builder(builder: (context) {
                  final val = s['value'] as String;
                  final isAll = val == 'all';
                  final isSelected = isAll
                      ? _selectedMadrassaSession == 'all'
                      : (_selectedMadrassaSession == val || _selectedMadrassaSessions.contains(val));

                  return _choiceTile(
                    selected: isSelected,
                    radio: false,
                    icon: s['icon'] as IconData,
                    title: Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(s['label'] as String, style: GText.body2Bold(isSelected ? c.brandStrong : c.textPrimary)),
                        Text(s['arabic'] as String, style: GText.caption(c.textMuted)),
                      ],
                    ),
                    subtitle: s['time'] as String,
                    onTap: () {
                      setState(() {
                        if (isAll) {
                          _selectedMadrassaSession = 'all';
                          _selectedMadrassaSessions.clear();
                          _selectedMadrassaSessions.addAll(['morning', 'evening', 'night']);
                        } else {
                          if (_selectedMadrassaSession == 'all') {
                            _selectedMadrassaSessions.clear();
                          }
                          if (_selectedMadrassaSessions.contains(val)) {
                            if (_selectedMadrassaSessions.length > 1) {
                              _selectedMadrassaSessions.remove(val);
                              _selectedMadrassaSession = _selectedMadrassaSessions.first;
                            }
                          } else {
                            _selectedMadrassaSessions.add(val);
                            _selectedMadrassaSession = val;
                          }
                          if (_selectedMadrassaSessions.length == 3) {
                            _selectedMadrassaSession = 'all';
                          }
                        }
                      });
                    },
                  );
                }),
            ],
          ),
          const SizedBox(height: Gsp.sp3),
          // Dropdown selector backup
          DropdownButtonFormField<String>(
            initialValue: filteredShifts.any((s) => s['value'] == _selectedMadrassaSession)
                ? _selectedMadrassaSession
                : (filteredShifts.isNotEmpty ? filteredShifts.first['value'] as String : 'morning'),
            isExpanded: true,
            decoration: const InputDecoration(isDense: true),
            items: filteredShifts.map((s) => DropdownMenuItem(
              value: s['value'] as String,
              child: Text('${s['label']} (${s['arabic']}) • ${s['time']}'),
            )).toList(),
            onChanged: (val) {
              if (val != null) {
                setState(() {
                  _selectedMadrassaSession = val;
                  if (val == 'all') {
                    _selectedMadrassaSessions.clear();
                    _selectedMadrassaSessions.addAll(['morning', 'evening', 'night']);
                  } else {
                    _selectedMadrassaSessions.clear();
                    _selectedMadrassaSessions.add(val);
                  }
                });
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildChildDropdown() {
    final c = context.comfort;
    final hasBranch = _selectedBranch != null;
    final hintText = !hasBranch
        ? 'Select Branch first *'
        : (_branchStudents.isEmpty ? 'No students found' : 'Select Associated Child (Student) *');

    final studentExists = _branchStudents.any((s) => s['id'] == _selectedStudentId);
    final selectedId = studentExists ? _selectedStudentId : null;

    return DropdownButtonFormField<String>(
      key: ValueKey('child_${_selectedBranch}_$selectedId'),
      initialValue: selectedId,
      isExpanded: true,
      icon: const Icon(Icons.keyboard_arrow_down_rounded),
      decoration: const InputDecoration(
        isDense: true,
        prefixIcon: Icon(Icons.child_care_rounded, size: 18),
        errorStyle: TextStyle(fontSize: 11),
      ),
      hint: Text(hintText, style: GText.body2(c.textMuted)),
      items: !hasBranch
          ? []
          : _branchStudents.map((s) {
              final id = s['id'] as String;
              final name = s['name'] as String? ?? 'Unknown';
              final roll = s['rollNumber'] as String? ?? '';
              return DropdownMenuItem(
                value: id,
                child: Text('$name (Roll: $roll)', style: GText.body2(c.textPrimary)),
              );
            }).toList(),
      onChanged: !hasBranch
          ? null
          : (v) => setState(() => _selectedStudentId = v),
      validator: (v) => v == null ? 'Child selection is mandatory' : null,
    );
  }

  Widget _buildGlobalBadge() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.brandSoft,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.brand.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.workspace_premium_rounded, color: c.brand, size: 20),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Global Access Granted', style: GText.body2Bold(c.brandStrong)),
                const SizedBox(height: 2),
                Text('This executive role has cross-branch access privileges across all operations.', style: GText.caption(c.textSecondary)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Dialog shell of the Office ERP (same as `office/offboard_dialog.dart`):
/// icon + title header, scrolling body, actions in a bordered footer.
class _RegDialog extends StatelessWidget {
  const _RegDialog({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.tone,
    this.onClose,
  });

  final IconData icon;
  final Color? tone;
  final String title;
  final Widget body;
  final List<Widget> actions;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final tint = tone ?? c.brand;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
                    decoration: BoxDecoration(color: tint.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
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
                  if (onClose != null) IconButton(onPressed: onClose, icon: Icon(GIcons.close, color: c.textSecondary)),
                ],
              ),
            ),
            Flexible(child: SingleChildScrollView(padding: const EdgeInsets.all(20), child: body)),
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
