// lib/pages/branches_register.dart

import 'package:flutter/material.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../services/local_storage_service.dart';
import '../services/branch_create_permission.dart';
import '../services/finance_local_storage.dart';
import '../services/cloud_messaging_service.dart';
import 'admin/branch_facility_editor.dart';
import 'users.dart';

class BranchesRegister extends StatefulWidget {
  const BranchesRegister({super.key});

  @override
  State<BranchesRegister> createState() => _BranchesRegisterState();
}

class _DepartmentItem {
  final String id;
  final String name;
  final String description;
  final String tag;
  final IconData icon;
  final bool isCore;
  final bool isCustom;

  const _DepartmentItem({
    required this.id,
    required this.name,
    required this.description,
    required this.tag,
    required this.icon,
    this.isCore = false,
    this.isCustom = false,
  });
}

class _BranchesRegisterState extends State<BranchesRegister>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _branchController = TextEditingController();
  final TextEditingController _customDeptController = TextEditingController();

  bool _loading = false;
  late AnimationController _animController;
  late Animation<double> _fadeAnim;

  // Standard predefined departments - Office is the core department
  static const List<_DepartmentItem> _defaultDepartments = [
    _DepartmentItem(
      id: 'office',
      name: 'Office & Administration',
      description: 'Branch coordination, staff payroll, biometric attendance, finance & operational management.',
      tag: 'CORE DEPARTMENT • MANDATORY',
      icon: Icons.business_rounded,
      isCore: true,
    ),
    _DepartmentItem(
      id: 'dispensary',
      name: 'Dispensary',
      description: 'Outpatient clinic, doctor consultations, vitals, OPD queue, patient history & medicine inventory.',
      tag: 'HEALTHCARE & PHARMACY',
      icon: Icons.local_hospital_rounded,
    ),
    _DepartmentItem(
      id: 'dasterkhwaan',
      name: 'Dasterkhwaan',
      description: 'Community kitchen, daily meal distribution, ration inventory & food log tracking.',
      tag: 'COMMUNITY KITCHEN & MEALS',
      icon: Icons.restaurant_rounded,
    ),
    _DepartmentItem(
      id: 'madrassa',
      name: 'Madrassa',
      description: 'Islamic education, Quran Nazra & Hifz programs, student registers, teacher attendance & fee records.',
      tag: 'ISLAMIC EDUCATION',
      icon: Icons.menu_book_rounded,
    ),
    _DepartmentItem(
      id: 'school',
      name: 'School',
      description: 'Formal academic education, multi-grade student enrollment, class curricula & teacher coordination.',
      tag: 'ACADEMIC SCHOOLING',
      icon: Icons.school_rounded,
    ),
  ];

  // Selected department IDs: Office is ALWAYS included and selected by default
  final Set<String> _selectedDepartmentIds = {'office', 'dispensary', 'dasterkhwaan'};

  // Dynamic list of all departments (default + custom)
  final List<_DepartmentItem> _allDepartments = [];

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
    );
    _fadeAnim = CurvedAnimation(parent: _animController, curve: Curves.easeOut);
    _animController.forward();

    _loadDepartments();
    _branchController.addListener(() {
      setState(() {});
    });
  }

  void _loadDepartments() {
    _allDepartments.clear();
    _allDepartments.addAll(_defaultDepartments);

    // Load any custom departments from storage
    try {
      final customDepts = FinanceLocalStorage.getCustomDepartments();
      for (final cd in customDepts) {
        final clean = cd.trim();
        final id = clean.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
        if (clean.isNotEmpty && !_allDepartments.any((d) => d.id == id)) {
          _allDepartments.add(
            _DepartmentItem(
              id: id,
              name: clean,
              description: 'Custom branch operational department.',
              tag: 'CUSTOM DEPARTMENT',
              icon: Icons.category_rounded,
              isCustom: true,
            ),
          );
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _animController.dispose();
    _branchController.dispose();
    _customDeptController.dispose();
    super.dispose();
  }

  String _sanitizeBranchId(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'[^a-z0-9_]'), '');
  }

  // Toggle department: Office is locked as core and cannot be deselected
  void _toggleDepartment(_DepartmentItem dept) {
    if (dept.isCore || dept.id == 'office') {
      _snack(
        'Office & Administration is the core department and is always active for every branch.',
        info: true,
      );
      return;
    }

    setState(() {
      if (_selectedDepartmentIds.contains(dept.id)) {
        _selectedDepartmentIds.remove(dept.id);
      } else {
        _selectedDepartmentIds.add(dept.id);
      }
    });
  }

  // Check whether all optional departments are currently selected
  bool get _areAllOptionalSelected {
    final optionalDepts = _allDepartments.where((d) => !d.isCore && d.id != 'office');
    if (optionalDepts.isEmpty) return true;
    return optionalDepts.every((d) => _selectedDepartmentIds.contains(d.id));
  }

  // Toggle between "Select All" and "Deselect All" (preserving Office)
  void _toggleSelectAll() {
    setState(() {
      if (_areAllOptionalSelected) {
        // Deselect all optional departments, keep Office
        _selectedDepartmentIds.clear();
        _selectedDepartmentIds.add('office');
      } else {
        // Select all departments
        _selectedDepartmentIds.addAll(_allDepartments.map((d) => d.id));
      }
    });
  }

  void _selectPresetDispensaryDasterkhwaan() {
    setState(() {
      _selectedDepartmentIds.clear();
      _selectedDepartmentIds.addAll(['office', 'dispensary', 'dasterkhwaan']);
    });
  }

  void _showAddCustomDepartmentDialog() {
    _customDeptController.clear();
    showDialog(
      context: context,
      builder: (ctx) {
        return _BrDialog(
          icon: Icons.add_circle_outline_rounded,
          title: 'Add Custom Department',
          maxWidth: 440,
          onClose: () => Navigator.pop(ctx),
          body: TextField(
            controller: _customDeptController,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'e.g. Vocational Center, Ambulance Fleet',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () async {
                final text = _customDeptController.text.trim();
                if (text.isEmpty) return;
                final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');

                if (_allDepartments.any((d) => d.id == id)) {
                  _snack('Department "$text" already exists.');
                  Navigator.pop(ctx);
                  return;
                }

                await FinanceLocalStorage.addCustomDepartment(text);

                setState(() {
                  _allDepartments.add(
                    _DepartmentItem(
                      id: id,
                      name: text,
                      description: 'Custom branch operational department.',
                      tag: 'CUSTOM DEPARTMENT',
                      icon: Icons.category_rounded,
                      isCustom: true,
                    ),
                  );
                  _selectedDepartmentIds.add(id);
                });

                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Add & Include'),
            ),
          ],
        );
      },
    );
  }

  // ── Register Branch & Notify HQ Manager ──────────────────────────────────
  Future<void> _registerBranch() async {
    if (!BranchCreatePermission.canCreate()) {
      _snack(BranchCreatePermission.deniedMessage, error: true);
      return;
    }
    if (!_formKey.currentState!.validate()) {
      _snack('Please provide a valid branch name.', error: true);
      return;
    }

    final branchName = _branchController.text.trim();
    final branchId = _sanitizeBranchId(branchName);

    if (branchId.isEmpty) {
      _snack('Invalid branch name. Please use alphanumeric characters.', error: true);
      return;
    }

    // Ensure Office is always part of the selected list
    _selectedDepartmentIds.add('office');

    setState(() => _loading = true);

    try {
      // 1. Check if branch document already exists in Firestore or local cache
      final branchDoc = await FirebaseFirestore.instance.collection('branches').doc(branchId).get();
      if (branchDoc.exists) {
        final data = branchDoc.data() ?? {};
        final isOffboarded = data['isOffboarded'] == true || data['status'] == 'offboarded';
        if (isOffboarded) {
          _snack('Branch "$branchName" is currently offboarded. You can reactivate it from Branch Management.', error: true);
        } else {
          _snack('Branch "$branchName" already exists and is active.', error: true);
        }
        setState(() => _loading = false);
        return;
      }

      // 2. Prepare department-specific facility entries
      final hasDispensary = _selectedDepartmentIds.contains('dispensary');
      final hasDasterkhwaan = _selectedDepartmentIds.contains('dasterkhwaan');
      final hasMadrassa = _selectedDepartmentIds.contains('madrassa');
      final hasSchool = _selectedDepartmentIds.contains('school');

      final List<Map<String, dynamic>> dispensaries = hasDispensary
          ? [{'id': 'main_dispensary', 'name': 'Dispensary'}]
          : [];
      final List<Map<String, dynamic>> dasterkhwaans = hasDasterkhwaan
          ? [{'id': 'main_dasterkhwaan', 'name': 'Dasterkhwaan'}]
          : [];
      final List<Map<String, dynamic>> madrassas = hasMadrassa
          ? [{'id': 'main_madrassa', 'name': 'Madrassa'}]
          : [];
      final List<Map<String, dynamic>> schools = hasSchool
          ? [{'id': 'main_school', 'name': 'School'}]
          : [];

      // 3. Assemble document payload
      final selectedList = _selectedDepartmentIds.toList();
      final now = FieldValue.serverTimestamp();
      final nowIso = DateTime.now().toIso8601String();

      final docData = <String, dynamic>{
        'id': branchId,
        'name': branchName,
        'departments': selectedList,
        'dispensaries': dispensaries,
        'dasterkhwaans': dasterkhwaans,
        'madrassas': madrassas,
        'schools': schools,
        'camps': <Map<String, dynamic>>[],
        'dispensariesCount': dispensaries.length,
        'dasterkhwaansCount': dasterkhwaans.length,
        'madrassasCount': madrassas.length,
        'schoolsCount': schools.length,
        'campsCount': 0,
        'status': 'active',
        'isOffboarded': false,
        'allowDonationBox': true,
        'allowVitalsToken': true,
        'madrassaFeeEnabled': false,
        'sessionsConfig': {
          'dispensary': {
            'morning': {'enabled': true, 'openTime': '08:00', 'closeTime': '14:00'},
            'evening': {'enabled': true, 'openTime': '16:00', 'closeTime': '22:00'},
            'night': {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'},
            'allowVitalsToken': true,
          },
          'dasterkhwaan': {
            'morning': {'enabled': false, 'openTime': '06:00', 'closeTime': '10:00'},
            'lunch': {'enabled': false, 'openTime': '12:00', 'closeTime': '16:00'},
            'evening': {'enabled': true, 'openTime': '16:00', 'closeTime': '20:00'},
            'dinner': {'enabled': true, 'openTime': '16:00', 'closeTime': '20:00'},
            'night': {'enabled': true, 'openTime': '20:00', 'closeTime': '02:00'},
          },
          'madrassa': {
            'morning': {'enabled': true, 'openTime': '06:00', 'closeTime': '12:00'},
            'evening': {'enabled': true, 'openTime': '14:00', 'closeTime': '18:00'},
            'night': {'enabled': false, 'openTime': '19:00', 'closeTime': '22:00'},
            'enableFees': false,
          },
          'school': {
            'morning': {'enabled': true, 'openTime': '07:30', 'closeTime': '13:30'},
            'evening': {'enabled': false, 'openTime': '14:00', 'closeTime': '18:00'},
            'night': {'enabled': false, 'openTime': '18:30', 'closeTime': '21:30'},
          },
        },
        'createdAt': now,
        'updatedAt': now,
      };

      // 4. Save to Firestore branches collection
      await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .set(docData, SetOptions(merge: true));

      // 5. Save immediately to Local Hive 'local_branches' (BOTH with prefix and raw id for maximum compatibility)
      if (Hive.isBoxOpen('local_branches')) {
        final box = Hive.box('local_branches');
        final localData = Map<String, dynamic>.from(docData);
        localData['createdAt'] = nowIso;
        localData['updatedAt'] = nowIso;
        await box.put('branch:$branchId', localData);
        await box.put(branchId, localData);
        await box.flush(); // Immediate disk commit and stream notification
      }

      // 6. Save immediately to Finance Local Storage custom branches & branchesBox
      await FinanceLocalStorage.addCustomBranch(branchId, branchName);
      if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
        final box = Hive.box(LocalStorageService.branchesBox);
        await box.put(branchId, {
          'id': branchId,
          'name': branchName,
          'departments': selectedList,
          'status': 'active',
          'isOffboarded': false,
        });
        await box.flush();
      }

      // 7. Dispatch High-Priority Notification to HQ Manager & Executives
      final notifId = 'branch_created_${branchId}_${DateTime.now().millisecondsSinceEpoch}';
      final notifDoc = {
        'id': notifId,
        'notificationId': notifId,
        'title': '🏢 New Branch Created: $branchName',
        'title_en': '🏢 New Branch Created: $branchName',
        'title_ur': '🏢 نئی برانچ کا قیام: $branchName',
        'message': 'Branch "$branchName" ($branchId) has been registered. HQ Manager action required: Please assign branch personnel and configure operating facilities.',
        'body_en': 'Branch "$branchName" ($branchId) has been registered. HQ Manager action required: Please assign branch personnel and configure operating facilities.',
        'body_ur': 'برانچ "$branchName" رجسٹر ہو گئی ہے۔ ہیڈ کوارٹر مینیجر برائے مہربانی عملہ اور سہولیات مقرر کریں۔',
        'category': 'Branch Onboarding',
        'type': 'branch_management',
        'targetScreen': 'branches_management',
        'targetRoles': ['hq manager', 'hq_manager', 'admin', 'ceo', 'chairman', 'global admin'],
        'branchId': branchId,
        'seen': false,
        'timestamp': now,
        'createdAt': nowIso,
        'meta': {
          'branchId': branchId,
          'branchName': branchName,
          'departments': selectedList,
          'action': 'assign_users',
        },
      };

      try {
        // Save strictly to branch-level notifications subcollection
        final cleanB = LocalStorageService.sanitizeBranchId(branchId);
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(cleanB)
            .collection('notifications')
            .doc(notifId)
            .set(notifDoc, SetOptions(merge: true));

        // Trigger local notification stream
        await CloudMessagingService().showLocalOrDesktopNotification(
          id: notifId,
          title: '🏢 New Branch Created: $branchName',
          message: 'Branch "$branchName" ($branchId) registered. HQ Manager action required: assign branch staff.',
          category: 'Branch Onboarding',
          targetScreen: 'branches_management',
          branchId: branchId,
          targetRoles: ['hq manager', 'hq_manager', 'admin', 'ceo', 'chairman', 'global admin'],
          meta: notifDoc['meta'] as Map<String, dynamic>?,
        );
      } catch (ne) {
        debugPrint('[BranchesRegister] Notification dispatch warning: $ne');
      }

      setState(() => _loading = false);

      // 8. Show Post-Creation Success & Onboarding Action Dialog
      if (mounted) {
        await _showPostCreationSuccessDialog(branchId, branchName, selectedList);
      }
    } catch (e) {
      _snack('Error registering branch: $e', error: true);
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Post-Registration Onboarding Action Dialog ───────────────────────────
  Future<void> _showPostCreationSuccessDialog(
    String branchId,
    String branchName,
    List<String> departments,
  ) async {
    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final c = ctx.comfort;
        return Dialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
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
                          color: c.success.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(Icons.check_circle_rounded, color: c.success, size: 18),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Branch Registered!',
                              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: c.textPrimary),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Saved locally & synced to cloud instantly',
                              style: TextStyle(fontSize: 12, color: c.textSecondary),
                            ),
                          ],
                        ),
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
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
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
                                  Icon(Icons.store_rounded, size: 18, color: c.textSecondary),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      branchName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: c.textPrimary),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: c.textMuted.withValues(alpha: 0.12),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      branchId,
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.textSecondary, fontFamily: 'monospace'),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'Active Departments: ${departments.map((d) => d[0].toUpperCase() + d.substring(1)).join(', ')}',
                                style: TextStyle(fontSize: 12, color: c.textSecondary),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // Notice: HQ Manager Notified
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: c.info.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: c.info.withValues(alpha: 0.35)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.notifications_active_rounded, color: c.info, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'An alert has been dispatched to the HQ Manager & Administrators to assign staff members and configure operational facility timing.',
                                  style: TextStyle(fontSize: 12, color: c.textSecondary, height: 1.4),
                                ),
                              ),
                            ],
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
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: c.border)),
                  ),
                  child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.tune_rounded, size: 16),
                  label: const Text('Configure Facilities'),
                  onPressed: () {
                    Navigator.pop(ctx); // Close dialog
                    Navigator.pop(context, true); // Pop registration screen
                    BranchFacilityEditorDialog.show(
                      context,
                      branchId: branchId,
                      currentBranchName: branchName,
                    );
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.person_add_rounded, size: 16),
                  label: const Text('Assign Users & Staff'),
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.pop(context, true);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => UsersScreen(branchId: branchId)),
                    );
                  },
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.pop(context, true);
                  },
                  child: const Text('Done'),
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
  }

  void _snack(String msg, {bool error = false, bool success = false, bool info = false}) {
    if (!mounted) return;
    final c = context.comfort;
    AppToast.showSnackBar(context, SnackBar(
      content: Row(children: [
        Icon(
          error
              ? Icons.error_outline
              : success
                  ? Icons.check_circle_outline
                  : Icons.info_outline,
          color: c.onBrand,
          size: 18,
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(msg, style: const TextStyle(fontSize: 13))),
      ]),
      backgroundColor: error
          ? c.danger
          : success
              ? c.success
              : info
                  ? c.info
                  : null,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      margin: const EdgeInsets.all(16),
      duration: const Duration(seconds: 3),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final hosted = HomeModuleHost.isModuleRoot(context);
    final branchName = _branchController.text.trim();
    final branchId = _sanitizeBranchId(branchName);

    if (!BranchCreatePermission.canCreate()) {
      return Scaffold(
        backgroundColor: c.background,
        appBar: hosted ? null : AppBar(title: const Text('Register Branch')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.lock_rounded, size: 40, color: c.textSecondary),
              const SizedBox(height: 12),
              Text(BranchCreatePermission.deniedMessage, textAlign: TextAlign.center),
            ]),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: c.background,
      body: Stack(
        children: [
          SafeArea(
            child: FadeTransition(
              opacity: _fadeAnim,
              child: OfficeErpPage(
                title: 'Register New Branch',
                subtitle: 'Set branch name and included operational departments • HQ Manager will be auto-notified',
                icon: Icons.add_business_rounded,
                breadcrumbs: const ['Administration', 'Branches'],
                actions: [
                  if (!hosted)
                    OutlinedButton.icon(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(GIcons.back, size: 16),
                      label: const Text('Back'),
                    ),
                ],
                scroll: true,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1240),
                    child: Form(
                      key: _formKey,
                      child: LayoutBuilder(
                        builder: (context, box) => box.maxWidth >= 900
                            ? _buildDesktopTwoColumnLayout(branchName, branchId)
                            : _buildMobileSingleColumnLayout(branchName, branchId),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Loading Overlay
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
                        width: 36,
                        height: 36,
                        child: CircularProgressIndicator(color: c.brand, strokeWidth: 3),
                      ),
                      const SizedBox(height: Gsp.sp4),
                      Text('Creating Branch', style: GText.body1Bold(c.textPrimary)),
                      const SizedBox(height: Gsp.sp1),
                      Text('Updating local storage & dispatching HQ alerts...', style: GText.caption(c.textMuted)),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // ── Desktop Two-Column Layout ─────────────────────────────────────────────
  Widget _buildDesktopTwoColumnLayout(String branchName, String branchId) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Left Column: identity, HQ notice, summary, submit
        SizedBox(
          width: 380,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildBranchDetailsCard(branchId),
              const SizedBox(height: Gsp.sp3),
              _buildHqDispatchCard(),
              const SizedBox(height: Gsp.sp3),
              _buildSummaryCard(branchName, branchId),
              const SizedBox(height: Gsp.sp4),
              _buildSubmitButton(),
            ],
          ),
        ),

        const SizedBox(width: Gsp.sp4),

        // Right Column: operational departments
        Expanded(child: _buildDepartmentsCard()),
      ],
    );
  }

  // ── Mobile / Narrow Single-Column Layout ──────────────────────────────────
  Widget _buildMobileSingleColumnLayout(String branchName, String branchId) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildBranchDetailsCard(branchId),
        const SizedBox(height: Gsp.sp3),
        _buildDepartmentsCard(),
        const SizedBox(height: Gsp.sp3),
        _buildHqDispatchCard(),
        const SizedBox(height: Gsp.sp3),
        _buildSummaryCard(branchName, branchId),
        const SizedBox(height: Gsp.sp4),
        _buildSubmitButton(),
      ],
    );
  }

  /// A bordered group with a slim title bar (same as the Users screens).
  Widget _group({
    required String title,
    required IconData icon,
    String? subtitle,
    Widget? trailing,
    required Widget child,
    EdgeInsetsGeometry padding = const EdgeInsets.all(Gsp.sp4),
  }) {
    final c = context.comfort;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp3, Gsp.sp3),
            child: Row(
              children: [
                Icon(icon, size: 16, color: c.textSecondary),
                const SizedBox(width: Gsp.sp2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: GText.body1Bold(c.textPrimary)),
                      if (subtitle != null) Text(subtitle, style: GText.caption(c.textMuted)),
                    ],
                  ),
                ),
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

  // ── Card 1: Branch Details ────────────────────────────────────────────────
  Widget _buildBranchDetailsCard(String branchId) {
    final c = context.comfort;
    return _group(
      title: 'Branch Identity',
      icon: Icons.storefront_rounded,
      trailing: OfficeErpChip('INSTANT LOCAL CACHE', color: c.success),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _branchController,
            style: GText.body2(c.textPrimary),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'Branch Name *',
              hintText: 'e.g. Lahore Center, Gujrat City',
              prefixIcon: Icon(Icons.apartment_rounded, size: 18),
            ),
            validator: (val) {
              final clean = val?.trim() ?? '';
              if (clean.isEmpty) return 'Branch name is required';
              if (clean.length < 2) return 'At least 2 characters required';
              return null;
            },
          ),
          const SizedBox(height: Gsp.sp2),

          // Identifier preview
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: OfficeErp.radius,
              border: Border.all(color: c.border),
            ),
            child: Row(
              children: [
                Icon(Icons.tag_rounded, size: 16, color: c.textMuted),
                const SizedBox(width: Gsp.sp2),
                Text('Branch ID: ', style: GText.caption(c.textMuted)),
                Expanded(
                  child: Text(
                    branchId.isEmpty ? '—' : branchId,
                    style: GText.label(branchId.isEmpty ? c.textMuted : c.textPrimary).copyWith(fontFamily: 'monospace'),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Card 2: HQ Dispatch notice ───────────────────────────────────────────
  Widget _buildHqDispatchCard() {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.info.withValues(alpha: 0.08),
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.info.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.manage_accounts_rounded, color: c.info, size: 18),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('HQ Manager Assignment', style: GText.body2Bold(c.textPrimary))),
                    OfficeErpChip('AUTO-DISPATCH', color: c.info),
                  ],
                ),
                const SizedBox(height: Gsp.sp1),
                Text(
                  'Upon creation, HQ Managers and Executive Administrators will be automatically notified to assign staff, link user accounts, and review facility schedules for this branch.',
                  style: GText.caption(c.textSecondary).copyWith(height: 1.35),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Card 3: Summary Preview ───────────────────────────────────────────────
  Widget _buildSummaryCard(String branchName, String branchId) {
    final c = context.comfort;
    final selectedNames = _allDepartments
        .where((d) => _selectedDepartmentIds.contains(d.id))
        .map((d) => d.name)
        .toList();

    Widget row(String label, String value, {bool last = false}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp2),
          decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: c.border))),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 100, child: Text(label, style: GText.caption(c.textMuted))),
              Expanded(child: Text(value, style: GText.body2Bold(c.textPrimary))),
            ],
          ),
        );

    return _group(
      title: 'Registration Summary',
      icon: Icons.fact_check_outlined,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row('Name:', branchName.isEmpty ? '—' : branchName),
          row('Departments:', selectedNames.isEmpty ? 'Office (Core Only)' : selectedNames.join(', '), last: true),
        ],
      ),
    );
  }

  // ── Card 4: Operational Departments Configuration ─────────────────────────
  Widget _buildDepartmentsCard() {
    final c = context.comfort;
    final allSelected = _areAllOptionalSelected;

    return _group(
      title: 'Operational Departments',
      subtitle: 'Office is mandatory; select additional facilities to include in this branch',
      icon: Icons.hub_rounded,
      trailing: OfficeErpChip('${_selectedDepartmentIds.length} Included', color: c.brand),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Toolbar: Select All / Deselect All, preset, custom department
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
            child: Wrap(
              spacing: Gsp.sp2,
              runSpacing: Gsp.sp2,
              children: [
                OutlinedButton.icon(
                  onPressed: _toggleSelectAll,
                  icon: Icon(allSelected ? Icons.deselect_rounded : Icons.select_all_rounded, size: 16),
                  label: Text(allSelected ? 'Deselect All' : 'Select All'),
                ),
                OutlinedButton.icon(
                  onPressed: _selectPresetDispensaryDasterkhwaan,
                  icon: const Icon(Icons.medical_services_outlined, size: 16),
                  label: const Text('Dispensary + Kitchen'),
                ),
                OutlinedButton.icon(
                  onPressed: _showAddCustomDepartmentDialog,
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Custom Department'),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: c.border),

          // Department rows
          for (final (index, dept) in _allDepartments.indexed)
            _departmentRow(dept, last: index == _allDepartments.length - 1),
        ],
      ),
    );
  }

  Widget _departmentRow(_DepartmentItem dept, {required bool last}) {
    final c = context.comfort;
    final isSelected = _selectedDepartmentIds.contains(dept.id);
    final isLocked = dept.isCore || dept.id == 'office';

    return Material(
      color: isSelected ? c.brandSoft.withValues(alpha: 0.5) : c.surface,
      child: InkWell(
        onTap: () => _toggleDepartment(dept),
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
          decoration: BoxDecoration(
            border: last ? null : Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              // Tick / lock
              SizedBox(
                width: 36,
                child: isLocked
                    ? Tooltip(
                        message: 'Office & Admin is required for every branch and cannot be deselected.',
                        child: Icon(Icons.lock_rounded, size: 18, color: c.textMuted),
                      )
                    : Checkbox(
                        value: isSelected,
                        visualDensity: VisualDensity.compact,
                        onChanged: (_) => _toggleDepartment(dept),
                      ),
              ),
              const SizedBox(width: Gsp.sp2),
              Icon(dept.icon, color: isSelected ? c.brand : c.textMuted, size: 20),
              const SizedBox(width: Gsp.sp3),

              // Name & description
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: Gsp.sp2,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(dept.name, style: GText.body2Bold(isSelected ? c.textPrimary : c.textSecondary)),
                        OfficeErpChip(dept.tag, color: isLocked ? c.textSecondary : (dept.isCustom ? c.info : c.textMuted)),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(dept.description, style: GText.caption(c.textMuted).copyWith(height: 1.3)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Submit Button ────────────────────────────────────────────────────────
  Widget _buildSubmitButton() {
    final c = context.comfort;
    return SizedBox(
      height: 44,
      child: FilledButton.icon(
        onPressed: _loading ? null : _registerBranch,
        icon: _loading
            ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
            : const Icon(Icons.add_business_rounded, size: 18),
        label: const Text('Register Branch & Dispatch HQ Alert'),
      ),
    );
  }
}

/// Dialog shell of the Office ERP (same as `office/offboard_dialog.dart`):
/// icon + title header, scrolling body, actions in a bordered footer.
class _BrDialog extends StatelessWidget {
  const _BrDialog({
    required this.icon,
    required this.title,
    required this.body,
    required this.actions,
    this.onClose,
    this.maxWidth = 520,
  });

  final IconData icon;
  final String title;
  final Widget body;
  final List<Widget> actions;
  final VoidCallback? onClose;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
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
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                    child: Icon(icon, color: c.brand, size: 18),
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
