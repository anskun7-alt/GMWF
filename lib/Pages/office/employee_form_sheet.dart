// lib/pages/office/employee_form_sheet.dart
//
// Add / edit employee form. Restyled 2026-12-02 for the Office ERP look:
// dense bordered sections (OfficeErpCard), two fields per row on wide screens
// and one on phones, dialogs on the offboard_dialog shell, colours only from
// the app theme (`context.comfort`: GMWF / Nexus / Twilight, light or dark).
// Fields, duty options, validation and the save path are unchanged.

import 'package:gmwf/widgets/person_match_suggest.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:collection/collection.dart';
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'dart:async';
import 'dart:io';

import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import '../../widgets/erp/office_erp.dart';
import '../../theme/role_theme_provider.dart';
import '../../theme/app_theme.dart';
import '../../services/finance_local_storage.dart';
import '../../services/finance_ledger_storage.dart';
import '../../services/zkteco_network_service.dart';
import '../../services/image_upload_service.dart';
import '../../utils/formatters.dart';
import '../../services/camp_session_service.dart';
import 'shared_widgets.dart';
import 'duty/duty_models.dart';
import 'duty/duty_rules.dart';

const _uuid = Uuid();

void openEmployeeFormSheet(
  BuildContext context, {
  required String activeBranchId,
  required List<Map<String, dynamic>> branches,
  String? employeeId,
  VoidCallback? onSaved,
}) {
  // The shared form helpers still take a RoleThemeData (their colours now come
  // from the app theme); every colour in this file comes from `context.comfort`.
  final RoleThemeData t = RoleThemeScope.dataOf(context);

  final cleanEmpId = (employeeId ?? '').trim();
  final isEdit = cleanEmpId.isNotEmpty;
  final Map<String, dynamic> existing = isEdit
      ? (FinanceLocalStorage.getEmployee(cleanEmpId) ??
          (FinanceLocalStorage.employeesBox.values.firstWhereOrNull((v) {
            if (v is! Map) return false;
            final loc = v['localId']?.toString().trim();
            final id = v['id']?.toString().trim();
            final emp = v['employeeId']?.toString().trim();
            final pin = (v['pin'] ?? v['biometricPin'])?.toString().trim();
            final name = v['name']?.toString().trim().toLowerCase();
            return loc == cleanEmpId ||
                id == cleanEmpId ||
                emp == cleanEmpId ||
                pin == cleanEmpId ||
                (cleanEmpId.length > 2 && name == cleanEmpId.toLowerCase());
          }) as Map?)
              ?.cast<String, dynamic>() ??
          {})
      : {};

  final String initialBank = existing['bankName']?.toString() ??
      (isEdit
          ? ((existing['bankName'] == 'Cash' || (existing['bankName'] == null && existing['bankAccount'] == null))
              ? 'Cash'
              : 'Meezan Bank Limited')
          : 'Meezan Bank Limited');

  final nameController = TextEditingController(text: existing['name'] ?? '');
  final phoneController = TextEditingController(text: existing['phone'] ?? '');
  final alternatePhoneController = TextEditingController(text: existing['alternatePhone'] ?? '');
  final relationshipController = TextEditingController(text: existing['relationshipName'] ?? '');
  final addressController = TextEditingController(text: existing['currentAddress'] ?? '');

  final double initialSalary = existing['currentSalaryMinor'] != null
      ? (existing['currentSalaryMinor'] as int) / 100.0
      : (existing['currentSalary'] as num?)?.toDouble() ?? 0.0;
  final double initialInstallment = existing['monthlyAdvanceInstallmentMinor'] != null
      ? (existing['monthlyAdvanceInstallmentMinor'] as int) / 100.0
      : (existing['monthlyAdvanceInstallment'] as num?)?.toDouble() ?? 0.0;

  final salaryController = TextEditingController(
    text: existing['salaryText']?.toString() ?? (initialSalary > 0 ? initialSalary.toStringAsFixed(0) : ''),
  );
  final bankNameController = TextEditingController(text: initialBank);
  final bankAccountController = TextEditingController(text: existing['bankAccount'] ?? '');
  final educationController = TextEditingController(text: existing['education'] ?? '');
  final monthlyInstallmentController = TextEditingController(
    text: initialInstallment > 0 ? initialInstallment.toStringAsFixed(0) : '',
  );

  final cnicController = TextEditingController(text: existing['cnic'] ?? '');
  final cnicExpiryController = TextEditingController(
      text: existing['cnicExpiry'] != null && existing['cnicExpiry'].toString().isNotEmpty
          ? (DateTime.tryParse(existing['cnicExpiry'].toString()) != null
              ? DateFormat('yyyy-MM-dd').format(DateTime.parse(existing['cnicExpiry'].toString()))
              : existing['cnicExpiry'].toString())
          : '');
  final dobController = TextEditingController(
      text: existing['dob'] != null && existing['dob'].toString().isNotEmpty
          ? (DateTime.tryParse(existing['dob'].toString()) != null
              ? DateFormat('yyyy-MM-dd').format(DateTime.parse(existing['dob'].toString()))
              : existing['dob'].toString())
          : '');
  final joiningController = TextEditingController(
      text: existing['joiningDate'] != null && existing['joiningDate'].toString().isNotEmpty
          ? (DateTime.tryParse(existing['joiningDate'].toString()) != null
              ? DateFormat('yyyy-MM-dd').format(DateTime.parse(existing['joiningDate'].toString()))
              : existing['joiningDate'].toString())
          : DateFormat('yyyy-MM-dd').format(DateTime.now()));

  final existingCred = (isEdit && employeeId != null) ? ZkTecoNetworkService.getCredentialByEntityId(employeeId) : null;
  final initialPin = existingCred?.biometricPin ?? existing['biometricPin']?.toString() ?? '';
  final biometricPinController = TextEditingController(text: initialPin);

  String selectedBranchId = existing['branchId']?.toString() ?? activeBranchId;
  // A user account the person picked from the suggestions (never automatic).
  String? pickedUserId;
  String pickedUserLabel = '';
  bool linkPickedUser = true;
  String compensationType = existing['compensationType'] ?? 'monthly';
  String maritalStatus = existing['maritalStatus'] ?? 'Single';
  String role = existing['role'] ?? 'Office Boy';
  String department = FinanceLocalStorage.normalizeDepartment(existing['department']?.toString() ?? 'Office');
  String supervisorRole = (existing['supervisorRole']?.toString().trim().isNotEmpty == true)
      ? existing['supervisorRole'].toString()
      : SupervisorRoles.defaultForDepartment(
          department,
          isBranchStaff: selectedBranchId != 'hq' && selectedBranchId != 'all',
          employeeRole: role,
        );
  String shiftStartTime = existing['shiftStartTime']?.toString() ?? '09:00';
  final graceMinutesController = TextEditingController(
    text: (existing['graceMinutes'] ?? DutyRules.defaultGraceMinutes).toString(),
  );
  String relationshipType = existing['relationshipType'] ?? 'Father';
  String gender = existing['gender'] ?? 'Male';
  String paymentMethod = isEdit
      ? ((existing['bankName'] == 'Cash' || (existing['bankName'] == null && existing['bankAccount'] == null))
          ? 'Cash'
          : 'Bank Transfer')
      : 'Bank Transfer';
  String selectedBank = initialBank;

  bool branchHasCamps(String bId) =>
      CampSessionService.hasCampsForBranch(bId) || CampSessionService.isKarachiFamily(bId);

  List<String> getAvailableCampsForBranch(String bId) {
    if (!branchHasCamps(bId)) return <String>[];
    final configured = CampSessionService.getCampsForBranch(bId, includeClosed: false);
    if (configured.isNotEmpty) {
      return configured.map((c) => (c['name'] ?? c['id'] ?? '').toString().trim()).where((s) => s.isNotEmpty).toList();
    }
    if (CampSessionService.isKarachiFamily(bId)) {
      return ['Saddar Camp', 'Haji Camp', 'Central Office'];
    }
    return <String>[];
  }

  final List<String> availableCamps = getAvailableCampsForBranch(selectedBranchId);
  final List<String> selectedCamps = branchHasCamps(selectedBranchId)
      ? List<String>.from(
          existing['camps'] is List
              ? (existing['camps'] as List).map((e) => e.toString())
              : (existing['camp'] != null ? [existing['camp'].toString()] : <String>[]),
        ).where((c) => availableCamps.contains(c)).toList()
      : <String>[];

  final rawSessions = existing['sessions'];
  final List<Map<String, String>> employeeSessions = branchHasCamps(selectedBranchId) && (rawSessions is List)
      ? rawSessions.whereType<Map>().map((s) => <String, String>{
            'camp': s['camp']?.toString() ?? (availableCamps.isNotEmpty ? availableCamps.first : 'Saddar Camp'),
            'session': s['session']?.toString() ?? 'Morning',
            'startTime': s['startTime']?.toString() ?? '09:00 AM',
            'endTime': s['endTime']?.toString() ?? '01:00 PM',
          }).where((s) => availableCamps.contains(s['camp'])).toList()
      : <Map<String, String>>[];

  // If branch supports camps, has camps selected, but no sessions configured yet, pre-populate sessions for selected camps
  if (branchHasCamps(selectedBranchId) && employeeSessions.isEmpty && selectedCamps.isNotEmpty) {
    if (selectedCamps.contains('Saddar Camp')) {
      employeeSessions.add({
        'camp': 'Saddar Camp',
        'session': 'Morning',
        'startTime': '09:00 AM',
        'endTime': '01:00 PM',
      });
    }
    if (selectedCamps.contains('Haji Camp')) {
      employeeSessions.add({
        'camp': 'Haji Camp',
        'session': 'Evening',
        'startTime': '04:00 PM',
        'endTime': '08:00 PM',
      });
    }
  }

  final workSchedule = existing['workScheduleOverride'] is Map ? (existing['workScheduleOverride'] as Map) : null;
  final winterShiftController = TextEditingController(text: workSchedule?['winter']?.toString() ?? '');
  final summerShiftController = TextEditingController(text: workSchedule?['summer']?.toString() ?? '');

  // Weekly Rest & Sunday Off Configuration (HQ Default: Sunday is off)
  final rawWeeklyOffDays = existing['weeklyOffDays'];
  final List<String> selectedWeeklyOffDays = (rawWeeklyOffDays is List)
      ? rawWeeklyOffDays.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
      : (existing.containsKey('isSundayOff') && existing['isSundayOff'] == false
          ? (existing['weeklyOffDay'] != null &&
                  existing['weeklyOffDay'].toString().isNotEmpty &&
                  existing['weeklyOffDay'].toString().toLowerCase() != 'none'
              ? [existing['weeklyOffDay'].toString().trim()]
              : <String>[])
          : <String>['Sunday']);

  bool isSundayOff = selectedWeeklyOffDays.contains('Sunday');

  final rawContacts = existing['emergencyContacts'];
  List<Map<String, String>> emergencyContacts = (rawContacts is List)
      ? rawContacts.whereType<Map>().map((e) => <String, String>{
            'name': e['name']?.toString() ?? '',
            'relation': e['relation']?.toString() ?? '',
            'phone': e['phone']?.toString() ?? '',
          }).toList()
      : <Map<String, String>>[];

  String? existingProfileUrl = existing['profilePictureUrl']?.toString();
  String? existingIdFrontUrl = existing['identificationUrl']?.toString();
  String? existingIdBackUrl  = existing['identificationBackUrl']?.toString();

  XFile? selectedProfileFile;
  XFile? selectedIdFrontFile;
  XFile? selectedIdBackFile;

  int currentStep = 0;
  bool isSaving = false;
  bool showIdDocs = existingIdFrontUrl != null || existingIdBackUrl != null;
  bool allowPinOverwrite = false;

  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) {
      return RoleThemeScope(
        role: RoleTheme.admin,
        child: StatefulBuilder(
          builder: (ctx, setState) {
            final isNarrow = GBreakpoint.isMobile(ctx);

            final List<String> rolesList = List<String>.from(FinanceLocalStorage.getRolesForDepartment(department));
            final curUserRole = RoleThemeScope.dataOf(context).roleLabel.toLowerCase().trim();
            if (curUserRole != 'chairman') {
              rolesList.removeWhere((r) => r.toLowerCase().trim() == 'chairman');
            }
            if (!rolesList.contains(role)) rolesList.add(role);
            if (!rolesList.contains('+ Add Custom Role...')) rolesList.add('+ Add Custom Role...');

            final List<String> deptsList = FinanceLedgerStorage.sortDepartmentsCanonical(
              ['Administration', 'Office', 'Dasterkhwaan', 'Dispensary', 'Madrassa', 'School']
                ..addAll(FinanceLocalStorage.getCustomDepartments())
            );
            if (!deptsList.contains(department)) deptsList.add(department);
            if (!deptsList.contains('+ Add Custom Department...')) deptsList.add('+ Add Custom Department...');

            final allBranches = FinanceLocalStorage.getAllKnownBranches(branches);

            final List<String> branchDropdownItems = allBranches.map((b) => b['id']?.toString() ?? '').toList();
            if (!branchDropdownItems.contains('+ Add Custom Branch...')) {
              branchDropdownItems.add('+ Add Custom Branch...');
            }
            if (!branchDropdownItems.contains(selectedBranchId) && branchDropdownItems.isNotEmpty) {
              selectedBranchId = branchDropdownItems.first;
            }

            final c = ctx.comfort;

            // ── Step 1: Personal Details ──────────────────────────────────────────
            Widget buildPersonalStep() {
              final hasPhoto = selectedProfileFile != null || (existingProfileUrl != null && existingProfileUrl!.isNotEmpty);
              Future<void> pickProfilePhoto() async {
                final source = await ImageUploadService.showSourceDialog(
                  ctx,
                  title: 'Select Profile Picture',
                );
                if (source == null) return;
                final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 80);
                if (b64 != null && b64.isNotEmpty) {
                  setState(() {
                    existingProfileUrl = b64;
                    selectedProfileFile = null;
                  });
                }
              }

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _formSection(
                    ctx,
                    title: 'Personal details',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Profile photo
                        Padding(
                          padding: const EdgeInsets.only(bottom: Gsp.sp3),
                          child: Row(
                            children: [
                              Stack(
                                children: [
                                  Container(
                                    width: 64,
                                    height: 64,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: c.surfaceSunken,
                                      border: Border.all(color: c.border),
                                      image: (selectedProfileFile != null)
                                          ? DecorationImage(
                                              image: FileImage(File(selectedProfileFile!.path)),
                                              fit: BoxFit.cover,
                                            )
                                          : (existingProfileUrl != null && existingProfileUrl!.isNotEmpty)
                                              ? DecorationImage(
                                                  image: (ImageUploadService.decodeBase64ToBytes(existingProfileUrl) != null
                                                      ? MemoryImage(ImageUploadService.decodeBase64ToBytes(existingProfileUrl)!)
                                                      : NetworkImage(existingProfileUrl!) as ImageProvider),
                                                  fit: BoxFit.cover,
                                                )
                                              : null,
                                    ),
                                    child: !hasPhoto ? Icon(GIcons.profile, size: 32, color: c.textMuted) : null,
                                  ),
                                  PositionedDirectional(
                                    bottom: 0,
                                    end: 0,
                                    child: Material(
                                      color: c.brand,
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: pickProfilePhoto,
                                        child: Padding(
                                          padding: const EdgeInsets.all(5),
                                          child: Icon(Icons.camera_alt_rounded, size: 13, color: c.onBrand),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(width: Gsp.sp3),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Photo', style: GText.label(c.textPrimary)),
                                    const SizedBox(height: 2),
                                    Text(
                                      existingProfileUrl != null ? 'Tap camera to change photo' : 'Upload Employee Photo (Optional)',
                                      style: GText.caption(c.textMuted),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),

                        if (!isEdit)
                          PersonMatchSuggest(
                            side: PersonSide.user,
                            name: nameController,
                            cnic: cnicController,
                            phone: phoneController,
                            onPick: (m) => setState(() {
                              if (m.name.isNotEmpty) nameController.text = m.name;
                              if (m.cnic.isNotEmpty) cnicController.text = m.cnic;
                              if (m.phone.isNotEmpty) phoneController.text = m.phone;
                              if (m.gender == 'Male' || m.gender == 'Female') gender = m.gender;
                              if (m.branch.isNotEmpty) selectedBranchId = m.branch;
                              if (m.department.isNotEmpty) department = FinanceLocalStorage.normalizeDepartment(m.department);
                              if (m.role.isNotEmpty) role = m.role;
                              if (m.photo.isNotEmpty && existingProfileUrl == null) existingProfileUrl = m.photo;
                              pickedUserId = m.id;
                              pickedUserLabel = m.username.isNotEmpty ? '@${m.username}' : m.name;
                              linkPickedUser = true;
                            }),
                          ),
                        if (!isEdit && pickedUserId != null)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            value: linkPickedUser,
                            onChanged: (v) => setState(() => linkPickedUser = v ?? false),
                            title: Text('Link this employee to the login $pickedUserLabel'),
                            subtitle: const Text('Untick to keep them as separate records (details stay filled in).'),
                          ),

                        // Name & Gender Row
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildFormField(
                                controller: nameController,
                                label: 'Full Name *',
                                icon: Icons.person_outline_rounded,
                                theme: t,
                              ),
                            ),
                            Expanded(
                              child: buildDropdownField(
                                label: 'Gender',
                                value: gender,
                                items: const ['Male', 'Female'],
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() {
                                      gender = val;
                                      if (gender == 'Male') relationshipType = 'Father';
                                    });
                                  }
                                },
                                theme: t,
                              ),
                            ),
                          ],
                        ),

                        // Phone & Alternate Phone Row
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildFormField(
                                controller: phoneController,
                                label: 'Primary Phone (11 digits) *',
                                icon: GIcons.phone,
                                theme: t,
                                keyboardType: TextInputType.phone,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(11),
                                ],
                              ),
                            ),
                            Expanded(
                              child: buildFormField(
                                controller: alternatePhoneController,
                                label: 'Alternate Phone (Optional)',
                                icon: Icons.phone_android_rounded,
                                theme: t,
                                keyboardType: TextInputType.phone,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(11),
                                ],
                              ),
                            ),
                          ],
                        ),

                        // CNIC & Date of Birth
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildFormField(
                                controller: cnicController,
                                label: 'CNIC Number (Optional)',
                                icon: Icons.credit_card_rounded,
                                theme: t,
                                inputFormatters: [CNICInputFormatter()],
                              ),
                            ),
                            Expanded(
                              child: buildDatePickerField(
                                context: ctx,
                                controller: dobController,
                                label: 'Date of Birth',
                                icon: Icons.cake_rounded,
                                theme: t,
                              ),
                            ),
                          ],
                        ),

                        // CNIC Expiry & Marital Status
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildDatePickerField(
                                context: ctx,
                                controller: cnicExpiryController,
                                label: 'CNIC Expiry Date',
                                icon: Icons.calendar_month_rounded,
                                theme: t,
                              ),
                            ),
                            Expanded(
                              child: buildDropdownField(
                                label: 'Marital Status',
                                value: maritalStatus,
                                items: const ['Single', 'Married', 'Divorced', 'Widowed'],
                                onChanged: (val) {
                                  if (val != null) setState(() => maritalStatus = val);
                                },
                                theme: t,
                              ),
                            ),
                          ],
                        ),

                        // Relationship / Father Name
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 110,
                                    child: buildDropdownField(
                                      label: 'Relation',
                                      value: relationshipType,
                                      items: gender == 'Male' ? const ['Father'] : const ['Father', 'Spouse'],
                                      onChanged: (val) {
                                        if (val != null) setState(() => relationshipType = val);
                                      },
                                      theme: t,
                                    ),
                                  ),
                                  const SizedBox(width: Gsp.sp2),
                                  Expanded(
                                    child: buildFormField(
                                      controller: relationshipController,
                                      label: '$relationshipType Name',
                                      icon: Icons.people_outline_rounded,
                                      theme: t,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: buildFormField(
                                controller: educationController,
                                label: 'Highest Education / Degree',
                                icon: Icons.school_rounded,
                                theme: t,
                              ),
                            ),
                          ],
                        ),

                        // Address
                        buildFormField(
                          controller: addressController,
                          label: 'Current Address',
                          icon: Icons.home_rounded,
                          theme: t,
                          maxLines: 2,
                        ),
                      ],
                    ),
                  ),

                  // ID Card Attachments (show / hide)
                  _formSection(
                    ctx,
                    title: 'ID card scans',
                    actions: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: c.brand,
                          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => setState(() => showIdDocs = !showIdDocs),
                        icon: Icon(showIdDocs ? Icons.expand_less_rounded : GIcons.chevronDown, size: 18),
                        label: Text(
                          showIdDocs ? 'Hide ID Card Scans' : 'Attach CNIC / ID Card Scans (Front & Back)',
                          style: GText.label(c.brand),
                        ),
                      ),
                    ],
                    child: !showIdDocs
                        ? null
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildMediaPickerRow(
                                context: ctx,
                                label: 'ID Card (Front)',
                                existingUrl: existingIdFrontUrl,
                                selectedFile: selectedIdFrontFile,
                                onPick: () async {
                                  final source = await ImageUploadService.showSourceDialog(ctx, title: 'Select ID Front Source');
                                  if (source == null) return;
                                  final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 80);
                                  if (b64 != null && b64.isNotEmpty) {
                                    setState(() {
                                      existingIdFrontUrl = b64;
                                      selectedIdFrontFile = null;
                                    });
                                  }
                                },
                                onClear: () {
                                  setState(() {
                                    selectedIdFrontFile = null;
                                    existingIdFrontUrl = null;
                                  });
                                },
                              ),
                              Divider(height: 1, color: c.border),
                              _buildMediaPickerRow(
                                context: ctx,
                                label: 'ID Card (Back)',
                                existingUrl: existingIdBackUrl,
                                selectedFile: selectedIdBackFile,
                                onPick: () async {
                                  final source = await ImageUploadService.showSourceDialog(ctx, title: 'Select ID Back Source');
                                  if (source == null) return;
                                  final b64 = await ImageUploadService.pickAndProcessImage(source: source, quality: 80);
                                  if (b64 != null && b64.isNotEmpty) {
                                    setState(() {
                                      existingIdBackUrl = b64;
                                      selectedIdBackFile = null;
                                    });
                                  }
                                },
                                onClear: () {
                                  setState(() {
                                    selectedIdBackFile = null;
                                    existingIdBackUrl = null;
                                  });
                                },
                              ),
                            ],
                          ),
                  ),
                ],
              );
            }

            // ── Step 2: Job & Compensation ────────────────────────────────────────
            Widget buildJobStep() {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Branch selection
                  _formSection(
                    ctx,
                    title: 'Assigned Branch *',
                    actions: [
                      if (isEdit)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: c.brand,
                            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () => _showBranchTransferDialog(
                            ctx: ctx,
                            employeeId: employeeId ?? (existing['id'] ?? existing['employeeId'] ?? '').toString(),
                            employeeName: nameController.text.trim().isNotEmpty
                                ? nameController.text.trim()
                                : (existing['name']?.toString() ?? 'Employee'),
                            currentBranchId: selectedBranchId,
                            branches: allBranches,
                            currentUser: RoleThemeScope.dataOf(context).roleLabel,
                            onTransferred: (newBranchId) {
                              setState(() => selectedBranchId = newBranchId);
                            },
                            onSaved: onSaved,
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                          label: Text('Transfer Branch', style: GText.label(c.brand)),
                        ),
                    ],
                    child: DropdownButtonFormField<String>(
                      value: selectedBranchId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(GIcons.branch, size: 18),
                      ),
                      style: GText.body2(c.textPrimary),
                      items: branchDropdownItems.map((id) {
                        if (id == '+ Add Custom Branch...') {
                          return DropdownMenuItem(
                            value: '+ Add Custom Branch...',
                            child: Text('+ Add Custom Branch...', style: GText.body2Bold(c.brand)),
                          );
                        }
                        final b = allBranches.firstWhereOrNull((x) => x['id'] == id);
                        String name = b?['name']?.toString() ?? id;
                        if (id == 'karachi-1' || id == 'karachi1') name = 'Karachi';
                        return DropdownMenuItem(value: id, child: Text('$name ($id)', overflow: TextOverflow.ellipsis));
                      }).toList(),
                      onChanged: (val) {
                        if (val == '+ Add Custom Branch...') {
                          showCustomBranchDialog(
                            context: ctx,
                            theme: t,
                            onAdded: (newId, newName) {
                              setState(() {
                                selectedBranchId = newId;
                                availableCamps.clear();
                                availableCamps.addAll(getAvailableCampsForBranch(newId));
                                if (!branchHasCamps(newId)) {
                                  selectedCamps.clear();
                                  employeeSessions.clear();
                                } else {
                                  selectedCamps.removeWhere((c) => !availableCamps.contains(c));
                                  employeeSessions.removeWhere((s) => !availableCamps.contains(s['camp']));
                                }
                              });
                            },
                          );
                        } else if (val != null) {
                          setState(() {
                            selectedBranchId = val;
                            availableCamps.clear();
                            availableCamps.addAll(getAvailableCampsForBranch(val));
                            if (!branchHasCamps(val)) {
                              selectedCamps.clear();
                              employeeSessions.clear();
                            } else {
                              selectedCamps.removeWhere((c) => !availableCamps.contains(c));
                              employeeSessions.removeWhere((s) => !availableCamps.contains(s['camp']));
                            }
                          });
                        }
                      },
                    ),
                  ),

                  _formSection(
                    ctx,
                    title: 'Job',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Department & Role
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildDropdownField(
                                label: 'Department *',
                                value: department,
                                items: deptsList,
                                onChanged: (val) {
                                  if (val == '+ Add Custom Department...') {
                                    showAddCustomDialog(
                                      context: ctx,
                                      title: 'Add Custom Department',
                                      hint: 'Enter department name',
                                      onAdded: (newVal) async {
                                        if (newVal.isNotEmpty) {
                                          await FinanceLocalStorage.addCustomDepartment(newVal);
                                          setState(() {
                                            department = newVal;
                                            final newRoles = FinanceLocalStorage.getRolesForDepartment(newVal);
                                            role = newRoles.isNotEmpty ? newRoles.first : 'Staff';
                                          });
                                        }
                                      },
                                      theme: t,
                                    );
                                  } else if (val != null) {
                                    setState(() {
                                      department = val;
                                      final newRoles = FinanceLocalStorage.getRolesForDepartment(val);
                                      role = newRoles.isNotEmpty ? newRoles.first : 'Staff';
                                    });
                                  }
                                },
                                theme: t,
                              ),
                            ),
                            Expanded(
                              child: buildDropdownField(
                                label: 'Role / Designation *',
                                value: role,
                                items: rolesList,
                                onChanged: (val) {
                                  if (val == '+ Add Custom Role...') {
                                    showAddCustomDialog(
                                      context: ctx,
                                      title: 'Add Custom Role',
                                      hint: 'Enter role name',
                                      onAdded: (newVal) async {
                                        if (newVal.isNotEmpty) {
                                          await FinanceLocalStorage.addCustomRoleForDepartment(department, newVal);
                                          setState(() => role = newVal);
                                        }
                                      },
                                      theme: t,
                                    );
                                  } else if (val != null) {
                                    setState(() => role = val);
                                  }
                                },
                                theme: t,
                              ),
                            ),
                          ],
                        ),

                        // Joining Date & Compensation Type
                        _fieldRow(
                          isNarrow: isNarrow,
                          children: [
                            Expanded(
                              child: buildDatePickerField(
                                context: ctx,
                                controller: joiningController,
                                label: 'Joining Date *',
                                icon: GIcons.calendar,
                                theme: t,
                              ),
                            ),
                            Expanded(
                              child: buildDropdownField(
                                label: 'Payment Schedule',
                                value: compensationType == 'monthly'
                                    ? 'Monthly'
                                    : (compensationType == 'hourly' ? 'Hourly' : 'Contract'),
                                items: const ['Monthly', 'Hourly', 'Contract'],
                                onChanged: (val) {
                                  if (val != null) {
                                    setState(() {
                                      if (val == 'Monthly') compensationType = 'monthly';
                                      if (val == 'Hourly') compensationType = 'hourly';
                                      if (val == 'Contract') compensationType = 'contract';
                                    });
                                  }
                                },
                                theme: t,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Base salary
                  _formSection(
                    ctx,
                    title: 'Base Monthly Salary *',
                    subtitle: 'Gross monthly pay before deductions & loan installments.',
                    child: TextField(
                      controller: salaryController,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: GText.numeric(c.textPrimary).copyWith(fontSize: 18, fontWeight: FontWeight.w700),
                      decoration: InputDecoration(
                        hintText: 'e.g. 35000',
                        isDense: true,
                        prefixIcon: Padding(
                          padding: const EdgeInsetsDirectional.only(start: Gsp.sp3, end: Gsp.sp2),
                          child: Text('PKR', style: GText.label(c.textSecondary)),
                        ),
                        prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                      ),
                    ),
                  ),

                  // Biometric Scanner PIN, Department Pattern Suggestions & Collision Detection
                  Builder(
                    builder: (bCtx) {
                      final enteredPin = biometricPinController.text.trim();
                      final takenCred = enteredPin.isNotEmpty
                          ? ZkTecoNetworkService.getCredentialByPin(enteredPin)
                          : null;
                      final isCollision = takenCred != null && takenCred.entityId != employeeId;
                      final suggestedPins = ZkTecoNetworkService.getSuggestedPinsForDepartment(
                        department,
                        count: 4,
                        excludeEntityId: employeeId,
                      );
                      final pinTone = allowPinOverwrite ? c.success : c.warning;

                      return _formSection(
                        ctx,
                        title: 'Biometric PIN',
                        subtitle: 'Hardware PIN for physical ZKTeco machine. Follows $department numbering convention.',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            buildFormField(
                              controller: biometricPinController,
                              label: 'Biometric Scanner PIN (Optional)',
                              icon: GIcons.fingerprint,
                              theme: t,
                              keyboardType: TextInputType.number,
                              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                              onChanged: (_) => setState(() {
                                allowPinOverwrite = false;
                              }),
                            ),

                            // Suggested PINs
                            if (suggestedPins.isNotEmpty)
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Icon(Icons.auto_awesome_rounded, size: 12, color: c.brand),
                                  const SizedBox(width: Gsp.sp1),
                                  Text('Suggested for $department: ', style: GText.caption(c.textSecondary)),
                                  const SizedBox(width: Gsp.sp1),
                                  Expanded(
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: suggestedPins.map((pin) {
                                        final isCur = enteredPin == pin;
                                        return InkWell(
                                          borderRadius: Gr.chip,
                                          onTap: () {
                                            biometricPinController.text = pin;
                                            allowPinOverwrite = false;
                                            setState(() {});
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: isCur ? c.brand : c.surface,
                                              borderRadius: Gr.chip,
                                              border: Border.all(color: isCur ? c.brand : c.border),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.pin_rounded, size: 11, color: isCur ? c.onBrand : c.textMuted),
                                                const SizedBox(width: 3),
                                                Text(
                                                  pin,
                                                  style: GText.caption(isCur ? c.onBrand : c.textPrimary).copyWith(fontWeight: FontWeight.w700),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ),
                                ],
                              ),

                            // Collision warning
                            if (isCollision) ...[
                              const SizedBox(height: Gsp.sp2),
                              Container(
                                padding: const EdgeInsets.all(Gsp.sp2 + 2),
                                decoration: BoxDecoration(
                                  color: allowPinOverwrite ? c.successBg : c.warningBg,
                                  borderRadius: OfficeErp.radius,
                                  border: Border.all(color: pinTone.withValues(alpha: 0.4)),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          allowPinOverwrite ? GIcons.checkCircle : GIcons.warning,
                                          color: pinTone,
                                          size: 18,
                                        ),
                                        const SizedBox(width: Gsp.sp2),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                allowPinOverwrite
                                                    ? 'PIN Overwrite Confirmed'
                                                    : 'PIN $enteredPin is already taken!',
                                                style: GText.label(pinTone),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                allowPinOverwrite
                                                    ? 'This PIN will be reassigned from ${takenCred.entityName} upon saving.'
                                                    : 'Currently assigned to ${takenCred.entityName} (${takenCred.entityType.replaceAll('_', ' ')}). Should we overwrite this or use a new one?',
                                                style: GText.caption(c.textPrimary),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (!allowPinOverwrite) ...[
                                      const SizedBox(height: Gsp.sp2),
                                      Wrap(
                                        alignment: WrapAlignment.end,
                                        spacing: Gsp.sp2,
                                        runSpacing: Gsp.sp1,
                                        children: [
                                          if (suggestedPins.isNotEmpty)
                                            TextButton(
                                              style: TextButton.styleFrom(
                                                foregroundColor: c.brand,
                                                visualDensity: VisualDensity.compact,
                                              ),
                                              onPressed: () {
                                                biometricPinController.text = suggestedPins.first;
                                                allowPinOverwrite = false;
                                                setState(() {});
                                              },
                                              child: Text('Use Suggested (${suggestedPins.first})'),
                                            ),
                                          FilledButton(
                                            style: FilledButton.styleFrom(
                                              backgroundColor: c.warning,
                                              foregroundColor: c.onBrand,
                                              visualDensity: VisualDensity.compact,
                                            ),
                                            onPressed: () => setState(() => allowPinOverwrite = true),
                                            child: const Text('Overwrite PIN'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ],
              );
            }

            // ── Step 3: Bank & Schedule ───────────────────────────────────────────
            Widget buildBankAndScheduleStep() {
              final List<String> banksList = [
                'Habib Bank Limited (HBL)',
                'United Bank Limited (UBL)',
                'MCB Bank Limited (MCB)',
                'National Bank of Pakistan (NBP)',
                'Meezan Bank Limited',
                'Bank Alfalah Limited',
                'Allied Bank Limited (ABL)',
                'Faysal Bank Limited',
                'Askari Bank Limited',
                'Bank Islami Pakistan',
              ]..addAll(FinanceLocalStorage.getCustomBanks());

              if (paymentMethod == 'Bank Transfer') {
                if (selectedBank == 'Cash') selectedBank = 'Meezan Bank Limited';
                if (!banksList.contains(selectedBank)) banksList.add(selectedBank);
                if (!banksList.contains('+ Add Custom Bank...')) banksList.add('+ Add Custom Bank...');
              } else {
                selectedBank = 'Cash';
              }

              // Selected / unselected look shared by the toggles on this step.
              Widget choiceBox({
                required bool selected,
                required VoidCallback onTap,
                required Widget child,
                EdgeInsetsGeometry padding = const EdgeInsets.symmetric(vertical: Gsp.sp2 + 2),
              }) {
                return InkWell(
                  onTap: onTap,
                  borderRadius: OfficeErp.radius,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: padding,
                    decoration: BoxDecoration(
                      color: selected ? c.brandSoft : c.surface,
                      borderRadius: OfficeErp.radius,
                      border: Border.all(color: selected ? c.brand : c.border, width: selected ? 1.5 : 1.0),
                    ),
                    child: child,
                  ),
                );
              }

              Widget paymentOption(String value, IconData icon, String label, VoidCallback onTap) {
                final sel = paymentMethod == value;
                return choiceBox(
                  selected: sel,
                  onTap: onTap,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, size: 16, color: sel ? c.brand : c.textMuted),
                      const SizedBox(width: Gsp.sp2),
                      Flexible(child: Text(label, style: GText.label(sel ? c.brand : c.textSecondary))),
                    ],
                  ),
                );
              }

              Widget timeBox(String text, IconData icon, Color iconColor, VoidCallback onTap) {
                return InkWell(
                  onTap: onTap,
                  borderRadius: OfficeErp.radius,
                  child: Container(
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
                    decoration: BoxDecoration(
                      border: Border.all(color: c.border),
                      borderRadius: OfficeErp.radius,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 13, color: iconColor),
                        const SizedBox(width: Gsp.sp1),
                        Text(text, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                );
              }

              const weekDays = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Payment method + bank
                  _formSection(
                    ctx,
                    title: 'Disbursement / Payment Method',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: paymentOption('Bank Transfer', GIcons.bank, 'Bank Transfer', () {
                                setState(() {
                                  paymentMethod = 'Bank Transfer';
                                  selectedBank = 'Meezan Bank Limited';
                                  bankNameController.text = 'Meezan Bank Limited';
                                  if (bankAccountController.text == 'N/A') bankAccountController.text = '';
                                });
                              }),
                            ),
                            const SizedBox(width: Gsp.sp2),
                            Expanded(
                              child: paymentOption('Cash', GIcons.money, 'Cash in Hand', () {
                                setState(() {
                                  paymentMethod = 'Cash';
                                  selectedBank = 'Cash';
                                  bankNameController.text = 'Cash';
                                  bankAccountController.text = 'N/A';
                                });
                              }),
                            ),
                          ],
                        ),
                        const SizedBox(height: Gsp.sp3),

                        if (paymentMethod == 'Bank Transfer') ...[
                          _fieldRow(
                            isNarrow: isNarrow,
                            children: [
                              Expanded(
                                child: buildDropdownField(
                                  label: 'Bank Name *',
                                  value: selectedBank,
                                  items: banksList,
                                  onChanged: (val) {
                                    if (val == '+ Add Custom Bank...') {
                                      showAddCustomDialog(
                                        context: ctx,
                                        title: 'Add Custom Bank',
                                        hint: 'Enter bank name',
                                        onAdded: (newVal) async {
                                          if (newVal.isNotEmpty) {
                                            await FinanceLocalStorage.addCustomBank(newVal);
                                            setState(() {
                                              selectedBank = newVal;
                                              bankNameController.text = newVal;
                                            });
                                          }
                                        },
                                        theme: t,
                                      );
                                    } else if (val != null) {
                                      setState(() {
                                        selectedBank = val;
                                        bankNameController.text = val;
                                      });
                                    }
                                  },
                                  theme: t,
                                ),
                              ),
                              Expanded(
                                child: buildFormField(
                                  controller: bankAccountController,
                                  label: 'Account Number / IBAN *',
                                  icon: Icons.numbers_rounded,
                                  theme: t,
                                ),
                              ),
                            ],
                          ),
                        ],

                        // Monthly Advance Limit
                        buildFormField(
                          controller: monthlyInstallmentController,
                          label: 'Monthly Advance Deduction Limit (Optional)',
                          icon: Icons.money_off_rounded,
                          theme: t,
                          keyboardType: TextInputType.number,
                          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                        ),
                      ],
                    ),
                  ),

                  // Camps & Multi-Session Shift Schedule (Only for branches that operate camps)
                  if (branchHasCamps(selectedBranchId) && availableCamps.isNotEmpty)
                    _formSection(
                      ctx,
                      title: 'Camps & Shift Sessions (Multi-Camp)',
                      subtitle: 'Configure which camps this employee works at (e.g. Saddar Morning vs Haji Camp Evening) and joining/shift times.',
                      actions: [
                        TextButton.icon(
                          onPressed: () {
                            setState(() {
                              employeeSessions.add({
                                'camp': selectedCamps.isNotEmpty ? selectedCamps.last : availableCamps.first,
                                'session': 'Evening',
                                'startTime': '04:00 PM',
                                'endTime': '08:00 PM',
                              });
                            });
                          },
                          icon: const Icon(GIcons.add, size: 16),
                          label: Text('Add Session', style: GText.label(c.brand)),
                          style: TextButton.styleFrom(
                            foregroundColor: c.brand,
                            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ],
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Camp selection
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: availableCamps.map((camp) {
                              final isSel = selectedCamps.contains(camp);
                              return FilterChip(
                                label: Text(camp, style: GText.caption(isSel ? c.brand : c.textPrimary).copyWith(fontWeight: isSel ? FontWeight.w700 : FontWeight.w500)),
                                selected: isSel,
                                selectedColor: c.brandSoft,
                                checkmarkColor: c.brand,
                                backgroundColor: c.surface,
                                side: BorderSide(color: isSel ? c.brand : c.border),
                                visualDensity: VisualDensity.compact,
                                onSelected: (selected) {
                                  setState(() {
                                    if (selected) {
                                      if (!selectedCamps.contains(camp)) selectedCamps.add(camp);
                                    } else {
                                      selectedCamps.remove(camp);
                                    }
                                  });
                                },
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: Gsp.sp3),

                          // Sessions list
                          if (employeeSessions.isEmpty)
                            Row(
                              children: [
                                Icon(GIcons.info, size: 14, color: c.textMuted),
                                const SizedBox(width: Gsp.sp2),
                                Expanded(
                                  child: Text('No per-camp sessions configured. Standard working hours will be used.', style: GText.caption(c.textMuted)),
                                ),
                              ],
                            )
                          else
                            ...employeeSessions.asMap().entries.map((entry) {
                              final idx = entry.key;
                              final s = entry.value;
                              return Container(
                                padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
                                decoration: BoxDecoration(
                                  border: Border(top: BorderSide(color: c.border)),
                                ),
                                child: Row(
                                  children: [
                                    // Camp selector
                                    Expanded(
                                      flex: 3,
                                      child: DropdownButtonFormField<String>(
                                        value: availableCamps.contains(s['camp']) ? s['camp'] : availableCamps.first,
                                        isExpanded: true,
                                        decoration: const InputDecoration(
                                          labelText: 'Camp',
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                        ),
                                        style: GText.caption(c.textPrimary),
                                        items: availableCamps.map((camp) => DropdownMenuItem(value: camp, child: Text(camp, overflow: TextOverflow.ellipsis))).toList(),
                                        onChanged: (val) {
                                          if (val != null) setState(() => s['camp'] = val);
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    // Session (Morning, Evening, etc.)
                                    Expanded(
                                      flex: 2,
                                      child: TextFormField(
                                        initialValue: s['session'],
                                        decoration: const InputDecoration(
                                          labelText: 'Session',
                                          isDense: true,
                                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                        ),
                                        style: GText.caption(c.textPrimary),
                                        onChanged: (val) => s['session'] = val,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    // Joining / Start Time
                                    timeBox(s['startTime'] ?? '09:00 AM', Icons.login_rounded, c.brand, () async {
                                      final picked = await showGmwfTimePicker(context: ctx, initialTime: TimeOfDay.now());
                                      if (picked != null) {
                                        final now = DateTime.now();
                                        final dt = DateTime(now.year, now.month, now.day, picked.hour, picked.minute);
                                        setState(() => s['startTime'] = DateFormat('hh:mm a').format(dt));
                                      }
                                    }),
                                    const SizedBox(width: 4),
                                    // Exit / End Time
                                    timeBox(s['endTime'] ?? '01:00 PM', GIcons.logout, c.textMuted, () async {
                                      final picked = await showGmwfTimePicker(context: ctx, initialTime: TimeOfDay.now());
                                      if (picked != null) {
                                        final now = DateTime.now();
                                        final dt = DateTime(now.year, now.month, now.day, picked.hour, picked.minute);
                                        setState(() => s['endTime'] = DateFormat('hh:mm a').format(dt));
                                      }
                                    }),
                                    const SizedBox(width: 2),
                                    // Delete session
                                    IconButton(
                                      icon: Icon(GIcons.close, size: 16, color: c.danger),
                                      tooltip: 'Remove',
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                      onPressed: () {
                                        setState(() => employeeSessions.removeAt(idx));
                                      },
                                    ),
                                  ],
                                ),
                              );
                            }),
                        ],
                      ),
                    ),

                  // ── Weekly Rest Days & Sunday Off Configuration ─────────
                  _formSection(
                    ctx,
                    title: 'Weekly Rest Days & Sunday Schedule',
                    subtitle: 'HQ default is Sunday off. Customize if this employee works on Sundays or has different rest days.',
                    actions: [
                      OfficeErpChip(
                        isSundayOff ? 'HQ Standard' : 'Custom Shift',
                        color: isSundayOff ? c.brand : c.warning,
                      ),
                    ],
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Sunday toggle
                        Container(
                          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp2, Gsp.sp2),
                          decoration: BoxDecoration(
                            color: c.surfaceSunken,
                            borderRadius: OfficeErp.radius,
                            border: Border.all(color: c.border),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                isSundayOff ? GIcons.checkCircle : GIcons.info,
                                size: 18,
                                color: isSundayOff ? c.success : c.warning,
                              ),
                              const SizedBox(width: Gsp.sp2 + 2),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      isSundayOff ? 'Sunday is Off (Weekly Rest)' : 'Sunday is a Working Day (Not Off)',
                                      style: GText.label(c.textPrimary),
                                    ),
                                    const SizedBox(height: 1),
                                    Text(
                                      isSundayOff
                                          ? 'Excused from punch requirement. Unmarked Sundays will not be recorded as absent.'
                                          : 'Employee must check in on Sundays. Unmarked Sundays will be treated as regular work shifts.',
                                      style: GText.caption(c.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: Gsp.sp2),
                              Switch.adaptive(
                                value: isSundayOff,
                                activeTrackColor: c.brand,
                                onChanged: (val) {
                                  setState(() {
                                    isSundayOff = val;
                                    if (val) {
                                      if (!selectedWeeklyOffDays.contains('Sunday')) {
                                        selectedWeeklyOffDays.add('Sunday');
                                      }
                                    } else {
                                      selectedWeeklyOffDays.remove('Sunday');
                                    }
                                  });
                                },
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: Gsp.sp3),

                        // Quick Presets
                        Text('Quick Presets:', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _buildWeeklyOffPresetChip(
                              context: ctx,
                              label: 'Sunday Off (HQ Default)',
                              icon: Icons.check_circle_outline_rounded,
                              isSelected: selectedWeeklyOffDays.length == 1 && selectedWeeklyOffDays.contains('Sunday'),
                              onTap: () {
                                setState(() {
                                  selectedWeeklyOffDays.clear();
                                  selectedWeeklyOffDays.add('Sunday');
                                  isSundayOff = true;
                                });
                              },
                            ),
                            _buildWeeklyOffPresetChip(
                              context: ctx,
                              label: 'Friday Off',
                              icon: Icons.mosque_rounded,
                              isSelected: selectedWeeklyOffDays.length == 1 && selectedWeeklyOffDays.contains('Friday'),
                              onTap: () {
                                setState(() {
                                  selectedWeeklyOffDays.clear();
                                  selectedWeeklyOffDays.add('Friday');
                                  isSundayOff = false;
                                });
                              },
                            ),
                            _buildWeeklyOffPresetChip(
                              context: ctx,
                              label: 'Saturday & Sunday Off',
                              icon: Icons.beach_access_rounded,
                              isSelected: selectedWeeklyOffDays.length == 2 &&
                                  selectedWeeklyOffDays.contains('Saturday') &&
                                  selectedWeeklyOffDays.contains('Sunday'),
                              onTap: () {
                                setState(() {
                                  selectedWeeklyOffDays.clear();
                                  selectedWeeklyOffDays.addAll(['Saturday', 'Sunday']);
                                  isSundayOff = true;
                                });
                              },
                            ),
                            _buildWeeklyOffPresetChip(
                              context: ctx,
                              label: 'No Off Day (7 Days / Continuous)',
                              icon: Icons.all_inclusive_rounded,
                              isSelected: selectedWeeklyOffDays.isEmpty,
                              onTap: () {
                                setState(() {
                                  selectedWeeklyOffDays.clear();
                                  isSundayOff = false;
                                });
                              },
                            ),
                          ],
                        ),

                        const SizedBox(height: Gsp.sp3),

                        // 7-day weekday strip
                        Text('Select Rest Day(s) Across the Week:', style: GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
                        const SizedBox(height: 6),
                        Row(
                          children: weekDays.map((dayName) {
                            final isOff = selectedWeeklyOffDays.contains(dayName);
                            final isSun = dayName == 'Sunday';
                            final shortName = dayName.substring(0, 3).toUpperCase();

                            return Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 2),
                                child: choiceBox(
                                  selected: isOff,
                                  padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
                                  onTap: () {
                                    setState(() {
                                      if (isOff) {
                                        selectedWeeklyOffDays.remove(dayName);
                                        if (isSun) isSundayOff = false;
                                      } else {
                                        selectedWeeklyOffDays.add(dayName);
                                        if (isSun) isSundayOff = true;
                                      }
                                    });
                                  },
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        shortName,
                                        style: GText.caption(isOff ? c.brand : c.textSecondary).copyWith(fontWeight: FontWeight.w800),
                                      ),
                                      const SizedBox(height: 4),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: isOff ? c.brand : c.surfaceSunken,
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                        child: Text(
                                          isOff ? 'OFF' : 'WORK',
                                          style: GText.micro(isOff ? c.onBrand : c.textMuted).copyWith(fontWeight: FontWeight.w800),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),

                        const SizedBox(height: Gsp.sp2 + 2),

                        // Schedule impact summary
                        Row(
                          children: [
                            Icon(
                              selectedWeeklyOffDays.isEmpty
                                  ? Icons.all_inclusive_rounded
                                  : (!isSundayOff ? GIcons.warning : GIcons.info),
                              size: 14,
                              color: selectedWeeklyOffDays.isEmpty
                                  ? c.info
                                  : (!isSundayOff ? c.warning : c.textMuted),
                            ),
                            const SizedBox(width: Gsp.sp2),
                            Expanded(
                              child: Text(
                                selectedWeeklyOffDays.isEmpty
                                    ? 'Continuous Shift (7 days working/week) • No automatic rest days'
                                    : '${7 - selectedWeeklyOffDays.length} Working Days • ${selectedWeeklyOffDays.length} Off Day(s) (${selectedWeeklyOffDays.join(', ')})'
                                        '${!isSundayOff ? ' • Sunday is a Working Day' : ''}',
                                style: GText.caption(!isSundayOff ? c.warning : c.textSecondary).copyWith(fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Duty & Attendance Configuration (Supervisor, Shift Start, Grace)
                  _formSection(
                    ctx,
                    title: 'Duty & Punctuality Configuration',
                    child: _fieldRow(
                      isNarrow: isNarrow,
                      spacing: isNarrow ? Gsp.sp2 + 2 : 0,
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: supervisorRole,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Reports To (Supervisor)',
                              prefixIcon: Icon(Icons.supervisor_account_rounded, size: 18),
                              contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                            ),
                            items: const [
                              DropdownMenuItem(value: SupervisorRoles.hqManager, child: Text('HQ Manager')),
                              DropdownMenuItem(value: SupervisorRoles.branchManager, child: Text('Branch Manager')),
                              DropdownMenuItem(value: SupervisorRoles.principal, child: Text('Principal (Madrassa)')),
                              DropdownMenuItem(value: SupervisorRoles.schoolPrincipal, child: Text('School Principal')),
                              DropdownMenuItem(value: SupervisorRoles.chairman, child: Text('Chairman')),
                            ],
                            onChanged: (val) {
                              if (val != null) setState(() => supervisorRole = val);
                            },
                          ),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: InkWell(
                                  onTap: () async {
                                    final parts = shiftStartTime.split(':');
                                    final initTime = TimeOfDay(
                                      hour: int.tryParse(parts.first) ?? 9,
                                      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
                                    );
                                    final picked = await showGmwfTimePicker(context: context, initialTime: initTime);
                                    if (picked != null) {
                                      setState(() {
                                        shiftStartTime =
                                            '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
                                      });
                                    }
                                  },
                                  child: InputDecorator(
                                    decoration: const InputDecoration(
                                      labelText: 'Shift Start (HH:mm)',
                                      prefixIcon: Icon(GIcons.time, size: 18),
                                      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    ),
                                    child: Text(shiftStartTime, style: GText.body2(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
                                  ),
                                ),
                              ),
                              const SizedBox(width: Gsp.sp2),
                              Expanded(
                                flex: 2,
                                child: TextField(
                                  controller: graceMinutesController,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                                  decoration: const InputDecoration(
                                    labelText: 'Grace (min)',
                                    contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Work Schedule Timings
                  _formSection(
                    ctx,
                    title: 'Work Schedule (Optional)',
                    child: _fieldRow(
                      isNarrow: isNarrow,
                      children: [
                        Expanded(
                          child: buildFormField(
                            controller: winterShiftController,
                            label: 'Winter Timings (e.g. 8:00 AM - 4:00 PM)',
                            icon: Icons.ac_unit_rounded,
                            theme: t,
                          ),
                        ),
                        Expanded(
                          child: buildFormField(
                            controller: summerShiftController,
                            label: 'Summer Timings (e.g. 7:30 AM - 3:30 PM)',
                            icon: Icons.wb_sunny_rounded,
                            theme: t,
                          ),
                        ),
                      ],
                    ),
                  ),

                  // Emergency Contacts
                  _formSection(
                    ctx,
                    title: 'Emergency Contacts (${emergencyContacts.length})',
                    actions: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: c.brand,
                          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: Gsp.sp1),
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(GIcons.add, size: 16),
                        label: Text('Add Contact', style: GText.label(c.brand)),
                        onPressed: () {
                          final cName = TextEditingController();
                          final cRel = TextEditingController();
                          final cPhone = TextEditingController();
                          showDialog(
                            context: ctx,
                            builder: (subCtx) => _erpDialog(
                              subCtx,
                              icon: GIcons.contact,
                              title: 'Add Emergency Contact',
                              maxWidth: 440,
                              body: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  buildFormField(controller: cName, label: 'Contact Name', icon: GIcons.profile, theme: t),
                                  buildFormField(controller: cRel, label: 'Relation (e.g. Brother)', icon: Icons.group_rounded, theme: t),
                                  buildFormField(
                                    controller: cPhone,
                                    label: 'Phone Number',
                                    icon: GIcons.phone,
                                    theme: t,
                                    keyboardType: TextInputType.phone,
                                  ),
                                ],
                              ),
                              actions: [
                                TextButton(onPressed: () => Navigator.pop(subCtx), child: const Text('Cancel')),
                                FilledButton(
                                  onPressed: () {
                                    if (cName.text.trim().isNotEmpty && cPhone.text.trim().isNotEmpty) {
                                      setState(() {
                                        emergencyContacts.add({
                                          'name': cName.text.trim(),
                                          'relation': cRel.text.trim(),
                                          'phone': cPhone.text.trim(),
                                        });
                                      });
                                      Navigator.pop(subCtx);
                                    }
                                  },
                                  child: const Text('Add'),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ],
                    child: emergencyContacts.isEmpty
                        ? Text('No emergency contacts added. (Optional)', style: GText.caption(c.textMuted))
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (i, contact) in emergencyContacts.indexed)
                                Container(
                                  constraints: const BoxConstraints(minHeight: 36),
                                  decoration: BoxDecoration(
                                    border: i == 0 ? null : Border(top: BorderSide(color: c.border)),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(GIcons.contact, size: 14, color: c.textMuted),
                                      const SizedBox(width: Gsp.sp2),
                                      Expanded(
                                        child: Text(
                                          '${contact['name']} (${contact['relation']}) • ${contact['phone']}',
                                          style: GText.body2(c.textPrimary),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: 'Remove',
                                        icon: Icon(GIcons.close, size: 16, color: c.danger),
                                        padding: EdgeInsets.zero,
                                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                                        onPressed: () => setState(() => emergencyContacts.remove(contact)),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              );
            }


            // ── Save Execution (Local-First + Queue Sync + Realtime) ──────────────
            Future<void> handleSave() async {
              final rawName = nameController.text.trim();
              if (rawName.isEmpty) {
                showCustomSnackBar(ctx, 'Employee name is required.', error: true);
                setState(() => currentStep = 0);
                return;
              }

              final rawSalary = salaryController.text.trim();
              final double parsedSalary = double.tryParse(rawSalary) ?? 0.0;
              if (parsedSalary <= 0 && rawSalary.isEmpty) {
                showCustomSnackBar(ctx, 'Please enter a valid base monthly salary.', error: true);
                setState(() => currentStep = 1);
                return;
              }

              // A salary change on an existing employee is an increment / decrement:
              // ask for the reason and the date it applies from (user, 2026-12-03).
              final double oldSalaryForTrail = FinanceLocalStorage.currentSalaryOf(existing);
              String salaryReason = '';
              DateTime salaryEffective = DateTime.now();
              if (isEdit && (parsedSalary - oldSalaryForTrail).abs() >= 0.5) {
                final picked = await showSalaryChangeDialog(ctx, oldSalary: oldSalaryForTrail, newSalary: parsedSalary);
                if (picked == null) return;
                salaryReason = picked.$1;
                salaryEffective = picked.$2;
              }

              setState(() => isSaving = true);

              try {
                final curUser = RoleThemeScope.dataOf(context).roleLabel;

                // Handle profile and identification image paths
                String? profileUrl = existingProfileUrl;
                String? profilePath;
                String? idFrontUrl = existingIdFrontUrl;
                String? idFrontPath;
                String? idBackUrl = existingIdBackUrl;
                String? idBackPath;

                if (selectedProfileFile != null) {
                  profilePath = selectedProfileFile!.path;
                }
                if (selectedIdFrontFile != null) {
                  idFrontPath = selectedIdFrontFile!.path;
                }
                if (selectedIdBackFile != null) {
                  idBackPath = selectedIdBackFile!.path;
                }

                String enteredPin = biometricPinController.text.trim();

                // ── Biometric PIN Collision & Overwrite Confirmation ──
                if (enteredPin.isNotEmpty && !allowPinOverwrite) {
                  final takenCred = ZkTecoNetworkService.getCredentialByPin(enteredPin);
                  if (takenCred != null && takenCred.entityId != employeeId) {
                    final suggested = ZkTecoNetworkService.getSuggestedPinsForDepartment(
                      department,
                      count: 3,
                      excludeEntityId: employeeId,
                    );
                    final chosen = await showDialog<String>(
                      context: context,
                      barrierDismissible: false,
                      builder: (dialogCtx) {
                        final dc = dialogCtx.comfort;
                        return _erpDialog(
                          dialogCtx,
                          icon: GIcons.warning,
                          tone: dc.warning,
                          title: 'PIN Already Taken',
                          showClose: false,
                          maxWidth: 480,
                          body: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'PIN $enteredPin is currently assigned to ${takenCred.entityName} (${takenCred.entityType.replaceAll('_', ' ')}).\n\nShould we overwrite this PIN or assign a new recommended PIN?',
                                style: GText.body2(dc.textPrimary),
                              ),
                              if (suggested.isNotEmpty) ...[
                                const SizedBox(height: Gsp.sp3),
                                Text(
                                  'Recommended for $department:',
                                  style: GText.caption(dc.textSecondary).copyWith(fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: Gsp.sp2,
                                  runSpacing: Gsp.sp1,
                                  children: suggested.map((s) => ActionChip(
                                    avatar: Icon(Icons.pin_rounded, size: 14, color: dc.brand),
                                    label: Text(s, style: GText.caption(dc.textPrimary).copyWith(fontWeight: FontWeight.w700)),
                                    backgroundColor: dc.surface,
                                    side: BorderSide(color: dc.border),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => Navigator.pop(dialogCtx, 'use_$s'),
                                  )).toList(),
                                ),
                              ],
                            ],
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialogCtx, 'cancel'),
                              child: const Text('Cancel'),
                            ),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: dc.warning,
                                side: BorderSide(color: dc.warning),
                              ),
                              onPressed: () => Navigator.pop(dialogCtx, 'overwrite'),
                              child: const Text('Overwrite PIN'),
                            ),
                            if (suggested.isNotEmpty)
                              FilledButton(
                                onPressed: () => Navigator.pop(dialogCtx, 'use_${suggested.first}'),
                                child: Text('Use Suggested (${suggested.first})'),
                              ),
                          ],
                        );
                      },
                    );

                    if (chosen == null || chosen == 'cancel') {
                      setState(() => isSaving = false);
                      return;
                    } else if (chosen == 'overwrite') {
                      allowPinOverwrite = true;
                    } else if (chosen.startsWith('use_')) {
                      final newPin = chosen.replaceFirst('use_', '');
                      biometricPinController.text = newPin;
                      enteredPin = newPin;
                      allowPinOverwrite = false;
                      setState(() {});
                    }
                  }
                }

                final enteredCnic = cnicController.text.trim();

                final scheduleOverride = (winterShiftController.text.trim().isNotEmpty || summerShiftController.text.trim().isNotEmpty)
                    ? {
                        'winter': winterShiftController.text.trim(),
                        'summer': summerShiftController.text.trim(),
                      }
                    : null;

                final validContacts = emergencyContacts
                    .where((c) => (c['name']?.isNotEmpty == true) && (c['phone']?.isNotEmpty == true))
                    .toList();

                final targetBranchId = selectedBranchId.isNotEmpty ? selectedBranchId : (existing['branchId']?.toString() ?? activeBranchId);
                final bool hasBranchCamps = branchHasCamps(targetBranchId);

                final List<String> computedCamps = hasBranchCamps
                    ? employeeSessions
                        .map((s) => s['camp'] ?? '')
                        .where((c) => c.isNotEmpty && availableCamps.contains(c))
                        .toSet()
                        .toList()
                    : <String>[];
                if (hasBranchCamps && computedCamps.isEmpty && selectedCamps.isNotEmpty) {
                  computedCamps.addAll(selectedCamps.where((c) => availableCamps.contains(c)));
                }

                final List<Map<String, String>> finalSessions = hasBranchCamps
                    ? employeeSessions.where((s) => availableCamps.contains(s['camp'])).toList()
                    : <Map<String, String>>[];

                String formattedShiftHours = '09:00 AM - 05:00 PM';
                if (finalSessions.isNotEmpty) {
                  formattedShiftHours = finalSessions
                      .map((s) => '${s['camp']}: ${s['startTime']} - ${s['endTime']}')
                      .join(' | ');
                } else if (winterShiftController.text.trim().isNotEmpty) {
                  formattedShiftHours = winterShiftController.text.trim();
                }

                final List<String> allowedBranches = hasBranchCamps && CampSessionService.isKarachiFamily(targetBranchId)
                    ? ['karachi', 'saddar', 'haji_camp', targetBranchId]
                    : [targetBranchId];

                final resolvedSaveId = (isEdit ? (existing['localId'] ?? existing['id'] ?? cleanEmpId) : _uuid.v4()).toString();
                final employeeData = <String, dynamic>{
                  'id': resolvedSaveId,
                  'localId': resolvedSaveId,
                  'name': rawName,
                  'gender': gender,
                  'dob': dobController.text.isNotEmpty ? dobController.text.trim() : null,
                  'cnic': enteredCnic.isNotEmpty ? enteredCnic : null,
                  'cnicExpiry': cnicExpiryController.text.isNotEmpty ? cnicExpiryController.text.trim() : null,
                  'phone': phoneController.text.trim(),
                  'alternatePhone': alternatePhoneController.text.trim().isNotEmpty ? alternatePhoneController.text.trim() : null,
                  'relationshipType': relationshipType,
                  'relationshipName': relationshipController.text.trim().isNotEmpty ? relationshipController.text.trim() : null,
                  'maritalStatus': maritalStatus,
                  'department': department,
                  'role': role,
                  'joiningDate': joiningController.text.isNotEmpty ? joiningController.text.trim() : DateFormat('yyyy-MM-dd').format(DateTime.now()),
                  'compensationType': compensationType,
                  'currentSalary': parsedSalary,
                  'salaryText': salaryController.text.trim(),
                  'bankName': paymentMethod == 'Cash' ? 'Cash' : (bankNameController.text.trim().isNotEmpty ? bankNameController.text.trim() : 'Meezan Bank Limited'),
                  'bankAccount': paymentMethod == 'Cash' ? 'N/A' : bankAccountController.text.trim(),
                  'education': educationController.text.isNotEmpty ? educationController.text.trim() : null,
                  'currentAddress': addressController.text.trim().isNotEmpty ? addressController.text.trim() : null,
                  'emergencyContacts': validContacts,
                  'workScheduleOverride': scheduleOverride,
                  'isSundayOff': isSundayOff,
                  'weeklyOffDays': selectedWeeklyOffDays,
                  'weeklyOffDay': selectedWeeklyOffDays.isNotEmpty ? selectedWeeklyOffDays.first : 'None',
                  'weeklyOffDisplay': selectedWeeklyOffDays.isEmpty
                      ? 'No Weekly Off (7 Days Working)'
                      : (selectedWeeklyOffDays.length == 1 && selectedWeeklyOffDays.first == 'Sunday'
                          ? 'Sunday Off (HQ Default)'
                          : '${selectedWeeklyOffDays.join(' & ')} Off'),
                  'camps': computedCamps,
                  'sessions': finalSessions,
                  'shiftHours': formattedShiftHours,
                  'workingHours': formattedShiftHours,
                  'supervisorRole': supervisorRole,
                  'shiftStartTime': shiftStartTime,
                  'graceMinutes': int.tryParse(graceMinutesController.text.trim()) ?? DutyRules.defaultGraceMinutes,
                  'allowedBranches': allowedBranches,
                  'isActive': existing['isActive'] ?? true,
                  'biometricPin': enteredPin.isNotEmpty ? enteredPin : null,
                  'monthlyAdvanceInstallment': monthlyInstallmentController.text.trim().isNotEmpty
                      ? double.tryParse(monthlyInstallmentController.text) ?? 0.0
                      : 0.0,
                  'branchId': selectedBranchId,
                  'profilePictureUrl': profileUrl,
                  'profilePicturePath': profilePath,
                  'identificationUrl': idFrontUrl,
                  'identificationPath': idFrontPath,
                  'identificationBackUrl': idBackUrl,
                  'identificationBackPath': idBackPath,
                };

                // 1. Instant local save (Hive) + Local audit trail + Biometric cred mapping + Server sync enqueue + LAN WebSocket + Background upload
                final empLocalId = await FinanceLocalStorage.saveEmployee(
                  branchId: targetBranchId,
                  data: employeeData,
                  performedBy: curUser,
                );

                // Linked only when the person picked a user account and left the box ticked.
                if (!isEdit && pickedUserId != null && linkPickedUser && empLocalId.isNotEmpty) {
                  try {
                    await FinanceLocalStorage.linkUserToEmployee(userId: pickedUserId!, employeeId: empLocalId);
                  } catch (e) {
                    debugPrint('[EmployeeForm] link to user failed: $e');
                  }
                }

                // Uploaded by the queued item above. The direct write that was here was a second
                // write of the same document, left in the SDK's hidden queue whenever Firestore
                // did not answer (and sent again later, costing quota twice).

                // 2. Initial / Updated Salary History (Safe & local)
                try {
                  if (!isEdit) {
                    await FinanceLocalStorage.saveSalaryHistory(
                      branchId: targetBranchId,
                      employeeId: empLocalId,
                      amount: parsedSalary,
                      effectiveDate: joiningController.text.isNotEmpty ? DateTime.parse(joiningController.text) : DateTime.now(),
                      reason: 'Initial onboarding salary configuration',
                      approvedBy: curUser,
                      performedBy: curUser,
                    );
                  } else if ((parsedSalary - oldSalaryForTrail).abs() >= 0.5) {
                    await FinanceLocalStorage.saveSalaryHistory(
                      branchId: targetBranchId,
                      employeeId: empLocalId,
                      amount: parsedSalary,
                      effectiveDate: salaryEffective,
                      reason: salaryReason.isEmpty ? 'Salary changed in the employee profile' : salaryReason,
                      approvedBy: curUser,
                      performedBy: curUser,
                      oldAmount: oldSalaryForTrail,
                    );
                  }
                } catch (e) {
                  debugPrint('[EmployeeForm] Salary history notice: $e');
                }

                // 3. Assign Biometric PIN (Non-blocking background)
                unawaited(ZkTecoNetworkService.assignPinToEntity(
                  entityId: empLocalId,
                  entityName: rawName,
                  entityType: 'employee',
                  branchId: targetBranchId,
                  customPin: enteredPin.isNotEmpty ? enteredPin : null,
                ).catchError((e) {
                  debugPrint('[EmployeeForm] Biometric PIN assignment notice: $e');
                  return '';
                }));

                // 4. Instant UI Dismiss & Feedback
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext, rootNavigator: true).pop();
                } else if (Navigator.canPop(ctx)) {
                  Navigator.pop(ctx);
                }
                if (onSaved != null) onSaved();
                showCustomSnackBar(context, '✅ $rawName saved locally & queued for sync!');
              } catch (e) {
                if (ctx.mounted) {
                  setState(() => isSaving = false);
                  showCustomSnackBar(ctx, e.toString().replaceAll('Exception: ', ''), error: true);
                }
              }
            }

            void goToStep(int idx) {
              if (!isSaving) setState(() => currentStep = idx);
            }

            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 780, maxHeight: 780),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Header
                    _erpDialogHeader(
                      ctx,
                      icon: GIcons.employee,
                      title: isEdit ? 'Edit Employee Profile' : 'Add New Employee',
                      subtitle: 'Instant local save with automated server sync',
                      onClose: isSaving ? null : () => Navigator.pop(dialogContext),
                    ),

                    // Step tabs
                    Container(
                      padding: const EdgeInsetsDirectional.only(start: Gsp.sp3, end: Gsp.sp3),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        border: Border(bottom: BorderSide(color: c.border)),
                      ),
                      child: OfficeErpTabs(
                        labels: const ['1. Personal', '2. Job & Pay', '3. Bank & Schedule'],
                        icons: [
                          currentStep > 0 ? GIcons.checkCircle : GIcons.profile,
                          currentStep > 1 ? GIcons.checkCircle : GIcons.employee,
                          GIcons.bank,
                        ],
                        selected: currentStep,
                        onChanged: goToStep,
                      ),
                    ),

                    // Scrollable step body
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp4, Gsp.sp5, Gsp.sp1),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: currentStep == 0
                              ? buildPersonalStep()
                              : (currentStep == 1 ? buildJobStep() : buildBankAndScheduleStep()),
                        ),
                      ),
                    ),

                    // Footer: back / cancel · next · save
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp5, vertical: Gsp.sp3),
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: c.border)),
                      ),
                      child: Row(
                        children: [
                          if (currentStep > 0)
                            OutlinedButton.icon(
                              icon: const Icon(GIcons.back, size: 16),
                              label: const Text('Back'),
                              onPressed: isSaving ? null : () => setState(() => currentStep--),
                            )
                          else
                            TextButton(
                              onPressed: isSaving ? null : () => Navigator.pop(dialogContext),
                              child: const Text('Cancel'),
                            ),
                          const Spacer(),
                          if (currentStep < 2) ...[
                            OutlinedButton(
                              onPressed: () {
                                if (currentStep == 0 && nameController.text.trim().isEmpty) {
                                  showCustomSnackBar(ctx, 'Please enter the employee name to continue.', error: true);
                                  return;
                                }
                                setState(() => currentStep++);
                              },
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text('Next Step'),
                                  SizedBox(width: Gsp.sp2),
                                  Icon(GIcons.forward, size: 16),
                                ],
                              ),
                            ),
                            const SizedBox(width: Gsp.sp2),
                          ],
                          FilledButton.icon(
                            icon: isSaving
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand),
                                  )
                                : const Icon(GIcons.checkCircle, size: 18),
                            label: Text(
                              isSaving
                                  ? 'Saving & Syncing...'
                                  : (isEdit ? 'Update Employee' : 'Save Employee'),
                            ),
                            onPressed: isSaving ? null : handleSave,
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
    },
  );
}

// ── Layout helpers (ERP look, theme tokens only) ─────────────────────────────

/// Two fields side by side on wide screens (with a gap), stacked on phones.
Widget _fieldRow({
  required bool isNarrow,
  required List<Widget> children,
  double spacing = 0,
}) {
  if (isNarrow) {
    return buildResponsiveFieldRow(isNarrow: true, spacing: spacing, children: children);
  }
  final spaced = <Widget>[];
  for (final (i, w) in children.indexed) {
    if (i > 0) spaced.add(const SizedBox(width: Gsp.sp3));
    spaced.add(w);
  }
  return Padding(
    padding: EdgeInsets.only(bottom: spacing),
    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: spaced),
  );
}

/// One bordered form section: title bar (+ actions) over its fields.
Widget _formSection(
  BuildContext context, {
  required String title,
  String? subtitle,
  List<Widget> actions = const [],
  Widget? child,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: Gsp.sp3),
    child: OfficeErpCard(
      expand: false,
      title: title,
      subtitle: subtitle,
      actions: actions,
      padding: child == null ? EdgeInsets.zero : const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp2),
      child: child ?? const SizedBox.shrink(),
    ),
  );
}

/// Dialog header of the offboard_dialog shell: tone tile, title, subtitle, close.
Widget _erpDialogHeader(
  BuildContext context, {
  required IconData icon,
  required String title,
  String? subtitle,
  Color? tone,
  VoidCallback? onClose,
  bool showClose = true,
}) {
  final c = context.comfort;
  final t = tone ?? c.brand;
  return Container(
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
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle, style: GText.caption(c.textSecondary)),
              ],
            ],
          ),
        ),
        if (showClose)
          IconButton(
            onPressed: onClose,
            icon: Icon(GIcons.close, color: c.textSecondary),
          ),
      ],
    ),
  );
}

/// Small dialog on the offboard_dialog shell: header · scrolling body · footer.
Widget _erpDialog(
  BuildContext context, {
  required IconData icon,
  required String title,
  String? subtitle,
  Color? tone,
  required Widget body,
  required List<Widget> actions,
  double maxWidth = 520,
  bool showClose = true,
  VoidCallback? onClose,
}) {
  final c = context.comfort;
  return Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
    clipBehavior: Clip.antiAlias,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: 720),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _erpDialogHeader(
            context,
            icon: icon,
            title: title,
            subtitle: subtitle,
            tone: tone,
            showClose: showClose,
            onClose: onClose ?? () => Navigator.pop(context),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: body,
            ),
          ),
          Container(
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

Widget _buildWeeklyOffPresetChip({
  required BuildContext context,
  required String label,
  required IconData icon,
  required bool isSelected,
  required VoidCallback onTap,
}) {
  final c = context.comfort;
  return InkWell(
    onTap: onTap,
    borderRadius: OfficeErp.radius,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: isSelected ? c.brandSoft : c.surface,
        borderRadius: OfficeErp.radius,
        border: Border.all(
          color: isSelected ? c.brand : c.border,
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: isSelected ? c.brand : c.textMuted),
          const SizedBox(width: 5),
          Text(
            label,
            style: GText.caption(isSelected ? c.brand : c.textSecondary).copyWith(
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ],
      ),
    ),
  );
}

void showCustomBranchDialog({
  required BuildContext context,
  required RoleThemeData theme, // kept for callers; colours come from the app theme
  required void Function(String id, String name) onAdded,
}) {
  final idController = TextEditingController();
  final nameController = TextEditingController();
  showDialog(
    context: context,
    builder: (ctx) {
      return _erpDialog(
        ctx,
        icon: GIcons.branch,
        title: 'Add Custom Branch',
        maxWidth: 440,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: idController,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Enter Branch ID (e.g. lahore)',
              ),
            ),
            const SizedBox(height: Gsp.sp3),
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                hintText: 'Enter Branch Name (e.g. Lahore)',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () async {
              final id = idController.text.trim().toLowerCase();
              final name = nameController.text.trim();
              if (id.isNotEmpty && name.isNotEmpty) {
                await FinanceLocalStorage.addCustomBranch(id, name);
                Navigator.pop(ctx);
                onAdded(id, name);
              }
            },
            child: const Text('Add Branch'),
          ),
        ],
      );
    },
  );
}

Widget _buildMediaPickerRow({
  required BuildContext context,
  required String label,
  required String? existingUrl,
  required XFile? selectedFile,
  required VoidCallback onPick,
  required VoidCallback onClear,
}) {
  final c = context.comfort;
  final bool hasImage = selectedFile != null || (existingUrl != null && existingUrl.isNotEmpty);

  return Padding(
    padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
    child: Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: OfficeErp.radius,
            border: Border.all(color: c.border),
            image: hasImage
                ? DecorationImage(
                    image: selectedFile != null
                        ? FileImage(File(selectedFile.path))
                        : (ImageUploadService.decodeBase64ToBytes(existingUrl) != null
                            ? MemoryImage(ImageUploadService.decodeBase64ToBytes(existingUrl)!)
                            : NetworkImage(existingUrl!) as ImageProvider),
                    fit: BoxFit.cover,
                  )
                : null,
          ),
          child: !hasImage ? Icon(GIcons.image, color: c.textMuted, size: 18) : null,
        ),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: GText.label(c.textPrimary)),
              const SizedBox(height: 2),
              Text(
                selectedFile != null
                    ? 'Ready to upload'
                    : (existingUrl != null ? 'Uploaded' : 'No file chosen'),
                style: GText.caption(
                  selectedFile != null
                      ? c.brand
                      : (existingUrl != null ? c.textSecondary : c.textMuted),
                ),
              ),
            ],
          ),
        ),
        if (hasImage) ...[
          IconButton(
            tooltip: 'Remove',
            icon: Icon(GIcons.delete, color: c.danger, size: 18),
            onPressed: onClear,
          ),
        ] else ...[
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: c.brand,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(GIcons.upload, size: 14),
            label: const Text('Choose'),
            onPressed: onPick,
          ),
        ],
      ],
    ),
  );
}

void _showBranchTransferDialog({
  required BuildContext ctx,
  required String employeeId,
  required String employeeName,
  required String currentBranchId,
  required List<Map<String, dynamic>> branches,
  required String currentUser,
  required ValueChanged<String> onTransferred,
  VoidCallback? onSaved,
}) {
  String targetBranchId = branches.firstWhereOrNull((b) => b['id'] != currentBranchId)?['id']?.toString() ?? currentBranchId;
  final reasonController = TextEditingController();
  bool isTransferring = false;

  showDialog(
    context: ctx,
    builder: (dlgCtx) => StatefulBuilder(
      builder: (context, setDlgState) {
        final c = context.comfort;
        String fromName = branches.firstWhereOrNull((b) => b['id'] == currentBranchId)?['name']?.toString() ?? currentBranchId;
        if (currentBranchId == 'karachi-1' || currentBranchId == 'karachi1') fromName = 'Karachi';

        return _erpDialog(
          context,
          icon: Icons.swap_horiz_rounded,
          title: 'Transfer Branch',
          subtitle: 'Transfer $employeeName to a different branch location.',
          maxWidth: 480,
          showClose: !isTransferring,
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(Gsp.sp3),
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: OfficeErp.radius,
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Current Branch', style: GText.caption(c.textMuted)),
                          const SizedBox(height: 2),
                          Text(fromName, style: GText.body2Bold(c.textPrimary)),
                        ],
                      ),
                    ),
                    Icon(GIcons.forward, color: c.textMuted, size: 18),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Destination Branch', style: GText.caption(c.textMuted)),
                          const SizedBox(height: 2),
                          DropdownButton<String>(
                            value: targetBranchId,
                            isDense: true,
                            isExpanded: true,
                            underline: const SizedBox.shrink(),
                            style: GText.body2Bold(c.brand),
                            items: branches.map((b) {
                              final id = b['id']?.toString() ?? '';
                              String name = b['name']?.toString() ?? id;
                              if (id == 'karachi-1' || id == 'karachi1') name = 'Karachi';
                              return DropdownMenuItem(value: id, child: Text('$name ($id)', overflow: TextOverflow.ellipsis));
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) setDlgState(() => targetBranchId = val);
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: Gsp.sp3),
              TextField(
                controller: reasonController,
                style: GText.body2(c.textPrimary),
                decoration: const InputDecoration(
                  labelText: 'Transfer Reason / Notes (Optional)',
                  hintText: 'e.g. Relocation, Branch Staff Rebalancing',
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                ),
              ),
              const SizedBox(height: Gsp.sp2 + 2),
              Row(
                children: [
                  Icon(GIcons.info, size: 14, color: c.textMuted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Updates active records, biometric device routes, and cleans up cloud documents from old branch.',
                      style: GText.caption(c.textMuted),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: isTransferring ? null : () => Navigator.pop(dlgCtx),
              child: const Text('Cancel'),
            ),
            FilledButton.icon(
              icon: isTransferring
                  ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                  : const Icon(Icons.swap_horiz_rounded, size: 16),
              label: Text(isTransferring ? 'Transferring...' : 'Confirm Transfer'),
              onPressed: isTransferring || targetBranchId == currentBranchId
                  ? null
                  : () async {
                      setDlgState(() => isTransferring = true);
                      try {
                        await FinanceLocalStorage.transferEmployee(
                          employeeId: employeeId,
                          fromBranchId: currentBranchId,
                          toBranchId: targetBranchId,
                          performedBy: currentUser,
                          reason: reasonController.text.trim().isNotEmpty ? reasonController.text.trim() : null,
                        );
                        onTransferred(targetBranchId);
                        if (onSaved != null) onSaved();
                        if (dlgCtx.mounted) Navigator.pop(dlgCtx);
                        showCustomSnackBar(ctx, '✅ $employeeName transferred to $targetBranchId successfully!');
                      } catch (e) {
                        setDlgState(() => isTransferring = false);
                        showCustomSnackBar(ctx, 'Transfer failed: $e', error: true);
                      }
                    },
            ),
          ],
        );
      },
    ),
  );
}

/// Asks why the salary changes and from which date. Null = cancelled.
Future<(String, DateTime)?> showSalaryChangeDialog(BuildContext context, {required double oldSalary, required double newSalary}) {
  final reasonC = TextEditingController();
  DateTime effective = DateTime.now();
  final up = newSalary > oldSalary;
  final diff = (newSalary - oldSalary).abs();
  final fmt = NumberFormat('#,##0');
  return showDialog<(String, DateTime)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      return AlertDialog(
        title: Text(up ? 'Salary increment' : 'Salary decrement'),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Rs ${fmt.format(oldSalary)}  →  Rs ${fmt.format(newSalary)}', style: GText.h3(c.textPrimary)),
            Text('${up ? '+' : '−'} Rs ${fmt.format(diff)} per month', style: GText.body2(up ? c.success : c.danger)),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: Text('Applies from ${DateFormat('dd-MM-yyyy').format(effective)}', style: GText.body2(c.textSecondary))),
              TextButton(
                onPressed: () async {
                  final d = await showGmwfDatePicker(
                    context: ctx,
                    initialDate: effective,
                    firstDate: DateTime(2020),
                    lastDate: DateTime.now().add(const Duration(days: 730)),
                  );
                  if (d != null) setS(() => effective = d);
                },
                child: const Text('Change date'),
              ),
            ]),
            const SizedBox(height: 8),
            TextField(controller: reasonC, maxLines: 2, decoration: const InputDecoration(isDense: true, labelText: 'Reason * (kept in the salary trail)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (reasonC.text.trim().length >= 3) Navigator.pop(ctx, (reasonC.text.trim(), effective));
            },
            child: const Text('Save change'),
          ),
        ],
      );
    }),
  );
}
