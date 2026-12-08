// lib/pages/dispensary/receptionist/patient_register.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart' show GmwfIconTile;
import 'package:flutter/services.dart';
import 'package:dropdown_button2/dropdown_button2.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'dart:async';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:gmwf/services/firestore_service.dart';
import 'package:gmwf/services/cloud/lan_firestore_gate.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/family_name_rules.dart';
import 'package:gmwf/services/sync_service.dart';
import 'package:gmwf/utils/formatters.dart';
import 'package:gmwf/design/design_system.dart';
import 'package:gmwf/utils/branch_labels.dart';

class PatientRegisterPage extends StatefulWidget {
  final String branchId;
  final String receptionistId;
  final String? initialCnic;
  final void Function(String patientIdOrCnic)? onPatientRegistered;
  final bool isCompactHybrid;

  const PatientRegisterPage({
    super.key,
    required this.branchId,
    required this.receptionistId,
    this.initialCnic,
    this.onPatientRegistered,
    this.isCompactHybrid = false,
  });

  @override
  State<PatientRegisterPage> createState() => PatientRegisterPageState();
}

class PatientRegisterPageState extends State<PatientRegisterPage> {
  final _formKey       = GlobalKey<FormState>();
  final _formScopeNode = FocusScopeNode();

  final _nameController  = TextEditingController();
  final _cnicController  = TextEditingController();
  final _phoneController = TextEditingController();
  final _dobController   = TextEditingController();
  final _ageController   = TextEditingController();

  String? _selectedGender = 'Male';
  String? _selectedBloodGroup = 'N/A';
  String? _guardianName;
  String? _guardianPhone;
  // Tracks a phone number auto-filled from the guardian so changing CNIC can cleanly clear it.
  String? _autoFilledGuardianPhone;
  String  _visitType     = 'Zakat';
  int     _calculatedAge = 0;
  bool    _isSaving      = false;
  bool    _isChild       = false;
  // Child mode was forced because the CNIC belongs to a registered adult (shown inline).
  bool    _autoSwitchedToChild = false;
  // Child mode is selected for a 13-digit CNIC that has no registered adult yet (blocked).
  bool    _noAdultFoundForChild = false;
  // Bumped to replay the guardian/missing-adult notice's attention shake.
  int     _guardianNoticePulse = 0;
  // The typed name is already a person on this CNIC (user, 2026-12-07: a warning in the
  // form, never a jump to the token screen). Checked while typing and on Register.
  FamilyNameClash? _nameClash;
  int _nameClashPulse = 0;
  Timer? _nameCheckTimer;

  bool get _isKarachi => BranchLabels.isKarachiBranch(widget.branchId);

  final _nameNode        = FocusNode();
  final _cnicNode        = FocusNode();
  final _phoneNode       = FocusNode();
  final _ageNode         = FocusNode();
  final _dobNode         = FocusNode();
  final _genderNode      = FocusNode();
  final _bloodGroupNode  = FocusNode();
  final _visitNode       = FocusNode();
  final _registerButtonNode = FocusNode();

  final _nameKey       = GlobalKey();
  final _cnicKey       = GlobalKey();
  final _phoneKey      = GlobalKey();
  final _ageKey        = GlobalKey();
  final _dobKey        = GlobalKey();
  final _genderKey     = GlobalKey();
  final _bloodGroupKey = GlobalKey();
  final _visitKey      = GlobalKey();

  final _scrollController = ScrollController();
  Timer? _cnicDebounceTimer;

  List<FocusNode> get activeFocusNodes {
    return [
      _cnicNode,
      _phoneNode,
      _nameNode,
      _ageNode,
      _dobNode,
      _genderNode,
      _bloodGroupNode,
      _visitNode,
      _registerButtonNode,
    ];
  }

  @override
  void initState() {
    super.initState();
    LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    _selectedGender = 'Male';
    _selectedBloodGroup ??= 'N/A';
    if (_isKarachi && _visitType == 'Non-Zakat') {
      _visitType = 'Zakat';
    }
    _addFocusListeners();
    _cnicController.addListener(_handleCnicChanged);
    _cnicController.addListener(_scheduleNameCheck);
    _nameController.addListener(_scheduleNameCheck);
    if (widget.initialCnic != null && widget.initialCnic!.isNotEmpty) {
      _cnicController.text = _formatCnic(widget.initialCnic!);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleCnicChanged(widget.initialCnic!);
        _nameNode.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant PatientRegisterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCnic != null &&
        widget.initialCnic!.isNotEmpty &&
        widget.initialCnic != oldWidget.initialCnic) {
      prefillCnic(widget.initialCnic!);
    }
  }

  void _addFocusListeners() {
    void scrollTo(BuildContext? ctx) {
      if (ctx != null && _scrollController.hasClients) {
        final renderObject = ctx.findRenderObject();
        if (renderObject != null) {
          _scrollController.position.ensureVisible(
            renderObject,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeInOut,
          );
        }
      }
    }

    _nameNode.addListener(()       { if (_nameNode.hasFocus)       scrollTo(_nameKey.currentContext); });
    _cnicNode.addListener(()       { if (_cnicNode.hasFocus)       scrollTo(_cnicKey.currentContext); });
    _phoneNode.addListener(()      { if (_phoneNode.hasFocus)      scrollTo(_phoneKey.currentContext); });
    _ageNode.addListener(()        { if (_ageNode.hasFocus)        scrollTo(_ageKey.currentContext); });
    _dobNode.addListener(()        { if (_dobNode.hasFocus)        scrollTo(_dobKey.currentContext); });
    _genderNode.addListener(()     { if (_genderNode.hasFocus)     scrollTo(_genderKey.currentContext); });
    _bloodGroupNode.addListener(() { if (_bloodGroupNode.hasFocus) scrollTo(_bloodGroupKey.currentContext); });
    _visitNode.addListener(()      { if (_visitNode.hasFocus)      scrollTo(_visitKey.currentContext); });
  }

  @override
  void dispose() {
    _cnicDebounceTimer?.cancel();
    _nameCheckTimer?.cancel();
    _formScopeNode.dispose();
    _scrollController.dispose();
    for (var c in [_nameController, _cnicController, _phoneController, _dobController, _ageController]) {
      c.dispose();
    }
    for (var n in [
      _nameNode, _cnicNode, _phoneNode, _ageNode, _dobNode,
      _genderNode, _bloodGroupNode, _visitNode, _registerButtonNode,
    ]) {
      n.dispose();
    }
    super.dispose();
  }

  String _lastNameCheck = '';

  void _scheduleNameCheck() {
    final key = '${_cnicController.text.trim()}|${_nameController.text.trim()}';
    if (key == _lastNameCheck) return;
    _lastNameCheck = key;
    _nameCheckTimer?.cancel();
    _nameCheckTimer = Timer(const Duration(milliseconds: 250), _checkNameClash);
  }

  /// Is the typed name already someone on this CNIC? Shows / hides the warning card.
  Future<void> _checkNameClash() async {
    final cnic = _cnicController.text.trim();
    final name = _nameController.text.trim();
    FamilyNameClash? clash;
    if (cnic.replaceAll(RegExp(r'\D'), '').length == 13 && name.isNotEmpty) {
      try {
        clash = await FamilyNameRules.findClashLocal(name: name, familyCnic: cnic);
        // The same tests Register makes, so the card shows on the spot whenever Register
        // would stop (user, 2026-12-07) — also on placeholder CNICs (00000-0000000-0),
        // which the family rule skips: (1) the CNIC's adult has this name, (2) this exact
        // record (adult or `<cnic>_child_<name>`) is already stored.
        clash ??= _sameRecordClash(cnic, name);
      } catch (e, st) { logQuiet(e, st, 'patient_register#1'); }
    }
    // Stale answer (the fields changed meanwhile): the newer check decides.
    if (!mounted || cnic != _cnicController.text.trim() || name != _nameController.text.trim()) return;
    // Also when only the name changed (the card kept the first letter typed, "I is …").
    if (clash?.patientId != _nameClash?.patientId || clash?.name != _nameClash?.name) {
      setState(() => _nameClash = clash);
    }
  }

  /// A stored record with no real name: empty, or a placeholder such as "Unknown Patient"
  /// / "Unknown" / "Adult" / "N/A". It is not a person and never blocks registering.
  static bool _isNamelessStub(Map<String, dynamic> p) {
    final n = LocalStorageService.resolveCanonicalPatientName(p).trim().toLowerCase();
    final raw = (p['name'] ?? p['patientName'] ?? '').toString().trim().toLowerCase();
    bool placeholder(String s) =>
        s.isEmpty || RegExp(r'^(unknown( patient)?|adult|patient|n/?a|-+|—)$').hasMatch(s);
    return placeholder(n) && placeholder(raw);
  }

  FamilyNameClash? _sameRecordClash(String cnic, String name) {
    final want = FamilyNameRules.nameKey(name);
    if (want.isEmpty) return null;
    var adult = _findLocalAdult(cnic);
    if (adult != null && _isNamelessStub(adult)) adult = null;
    if (adult != null && !LocalStorageService.isChildPatientRecord(adult)) {
      if (FamilyNameRules.nameKey(LocalStorageService.resolveCanonicalPatientName(adult)) == want) {
        return FamilyNameClash.of({...adult, 'patientId': LocalStorageService.getPatientKey(adult)}, fallbackName: name);
      }
    }
    if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return null;
    final box = Hive.box(LocalStorageService.patientsBox);
    final asChild = adult != null || _isChild;
    final key = LocalStorageService.getPatientKey(<String, dynamic>{
      'name': name,
      'patientName': name,
      'isAdult': !asChild,
      'guardianCnic': asChild ? cnic : null,
      'cnic': asChild ? null : cnic,
    });
    final existing = box.get(key);
    if (existing is Map) {
      final exMap = Map<String, dynamic>.from(existing.map((k, v) => MapEntry(k.toString(), v)));
      // A nameless placeholder is not "already registered": Register fills it in. (It
      // showed "I is already registered" with the first typed letter, 2026-12-08.)
      if (_isNamelessStub(exMap)) return null;
      final exName = FamilyNameRules.nameOf(exMap);
      if (FamilyNameRules.nameKey(exName) == want) {
        return FamilyNameClash.of({...existing, 'patientId': key}, fallbackName: name);
      }
    }
    return null;
  }

  /// Shows the warning card for [clash] (shake + scroll to it) instead of saving.
  void _showNameClash(FamilyNameClash clash) {
    if (!mounted) return;
    setState(() {
      _nameClash = clash;
      _nameClashPulse++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _nameKey.currentContext;
      if (ctx != null && _scrollController.hasClients) {
        final ro = ctx.findRenderObject();
        if (ro != null) {
          _scrollController.position.ensureVisible(ro,
              duration: const Duration(milliseconds: 300), curve: Curves.easeInOut, alignment: 0.2);
        }
      }
    });
  }

  void prefillCnic(String cnic) {
    final formatted = _formatCnic(cnic);
    if (_cnicController.text != formatted) {
      _cnicController.text = formatted;
    }
    _handleCnicChanged(cnic);
    if (mounted) {
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nameNode.requestFocus();
      });
    }
  }

  String _formatCnic(String input) {
    final digits = input.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length <= 5)  return digits;
    if (digits.length <= 12) return '${digits.substring(0, 5)}-${digits.substring(5)}';
    return '${digits.substring(0, 5)}-${digits.substring(5, 12)}-${digits.substring(12, digits.length > 13 ? 13 : digits.length)}';
  }

  void _calculateAge(String dob) {
    if (!RegExp(r'^\d{2}-\d{2}-\d{4}$').hasMatch(dob)) {
      return;
    }
    final birth = parseDobDateTime(dob);
    if (birth == null) {
      return;
    }
    final today = DateTime.now();
    int age     = today.year - birth.year;
    if (today.month < birth.month ||
        (today.month == birth.month && today.day < birth.day)) {
      age--;
    }
    final newAge = age >= 0 ? age : 0;
    if (_calculatedAge != newAge) {
      setState(() => _calculatedAge = newAge);
    }
    if (_ageController.text != newAge.toString()) {
      _ageController.text = newAge.toString();
    }
  }

  void _onAgeChanged(String val) {
    final age = int.tryParse(val.trim());
    if (age != null && age >= 0 && age <= 130) {
      if (_calculatedAge != age) {
        setState(() => _calculatedAge = age);
      }
      final approxYear = DateTime.now().year - age;
      final approxDob = '01-01-$approxYear';
      if (_dobController.text != approxDob) {
        _dobController.text = approxDob;
      }
    } else if (val.trim().isEmpty) {
      if (_calculatedAge != 0) {
        setState(() => _calculatedAge = 0);
      }
    }
  }

  Future<void> _pickDobDate() async {
    final now = DateTime.now();
    final initialDate = _calculatedAge > 0
        ? now.subtract(Duration(days: 365 * _calculatedAge))
        : (_isChild ? now.subtract(const Duration(days: 365 * 5)) : now.subtract(const Duration(days: 365 * 25)));
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: initialDate.isAfter(now) ? now : (initialDate.year < 1900 ? DateTime(1900) : initialDate),
      firstDate: DateTime(1900),
      lastDate: now,
    );
    if (picked != null) {
      final formatted = '${picked.day.toString().padLeft(2, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.year}';
      _dobController.text = formatted;
      _calculateAge(formatted);
      if (_calculatedAge >= 0) {
        _ageController.text = _calculatedAge.toString();
      }
    }
  }

  DateTime? _resolveDob() {
    if (_dobController.text.trim().isNotEmpty) {
      final parsed = parseDobDateTime(_dobController.text.trim());
      if (parsed != null) return parsed;
    }
    final ageFromCtrl = int.tryParse(_ageController.text.trim()) ?? _calculatedAge;
    if (ageFromCtrl > 0) {
      return DateTime(DateTime.now().year - ageFromCtrl, 1, 1);
    }
    return null;
  }

  void _cleanupFormFields() {
    _nameController.clear();
    _cnicController.clear();
    _phoneController.clear();
    _dobController.clear();
    _ageController.clear();
    if (mounted) {
      setState(() {
        _guardianName            = null;
        _guardianPhone           = null;
        _autoFilledGuardianPhone = null;
        _selectedGender          = 'Male';
        _selectedBloodGroup      = 'N/A';
        _visitType               = 'Zakat';
        _isChild                 = false;
        _autoSwitchedToChild     = false;
        _noAdultFoundForChild    = false;
        _calculatedAge           = 0;
        _nameClash               = null;
      });
    }
  }

  /// Looks up the single registered adult for [cnic] locally (rule: 1 adult per CNIC,
  /// multiple children allowed on a CNIC).
  Map<String, dynamic>? _findLocalAdult(String cnic) {
    return LocalStorageService.getLocalAdultByCnic(cnic);
  }

  /// Fallback cloud lookup for an existing adult on [clean13] (checks both canonical
  /// dashed and legacy un-dashed doc IDs; skipped on LAN desks).
  Future<Map<String, dynamic>?> _fetchRemoteAdultIfMissing(String clean13) async {
    if (clean13.length != 13 || LanFirestoreGate.isLanDesk) return null;
    final cleanBranch = LocalStorageService.sanitizeBranchId(widget.branchId);
    final dashed = _formatCnic(clean13);

    try {
      final patientsRef = FirebaseFirestore.instance
          .collection('branches')
          .doc(cleanBranch)
          .collection('patients');

      for (final docId in [dashed, clean13]) {
        try {
          final doc = await patientsRef
              .doc(docId)
              .get()
              // 600 ms was too short on clinic internet: the lookup timed out, the
              // existing patient was missed and the receptionist registered them again.
              .timeout(const Duration(seconds: 3));
          if (!doc.exists || doc.data() == null) continue;
          final data = Map<String, dynamic>.from(doc.data()!);
          data['patientId'] ??= doc.id;
          final status = (data['status'] ?? '').toString().toLowerCase().trim();
          if (data['isDeleted'] == true || status == 'deleted') continue;
          if (!LocalStorageService.isChildPatientRecord(data)) {
            LocalStorageService.normalizePatientRecordIdentity(data);
            await LocalStorageService.saveLocalPatient(data, isFromSync: true);
            return data;
          }
        } catch (e, st) { logQuiet(e, st, 'patient_register#2'); }
      }
    } catch (e, st) { logQuiet(e, st, 'patient_register#3'); }
    return null;
  }

  Future<void> _savePatient() async {
    if (!_formKey.currentState!.validate()) {
      if (mounted) {
        AppFeedback.showWarning(
          context,
          'Please complete all required fields',
          subtitle: 'Ensure CNIC/Phone, Full Name, and Date of Birth or Age are entered.',
        );
      }
      return;
    }

    final formattedCnic = _cnicController.text.trim();

    setState(() => _isSaving = true);

    try {
      final ageFromCtrl = int.tryParse(_ageController.text.trim());
      if (ageFromCtrl != null && ageFromCtrl >= 0) {
        _calculatedAge = ageFromCtrl;
      }

      DateTime? dob = _resolveDob();
      if (dob == null) {
        if (mounted) {
          AppFeedback.showWarning(context, 'Please enter a valid date of birth or age');
        }
        return;
      }

      final enteredName = _nameController.text.trim();
      final normEntered = enteredName.toLowerCase().replaceAll(LocalStorageService.nonNameChars, '');
      final rawClean = formattedCnic.replaceAll('-', '').trim();
      final cleanBranch = LocalStorageService.sanitizeBranchId(widget.branchId);

      Map<String, dynamic>? localAdult = _findLocalAdult(formattedCnic);

      // Verify Firestore in case adult was registered on another terminal in the branch
      if (localAdult == null && rawClean.length == 13) {
        localAdult = await _fetchRemoteAdultIfMissing(rawClean);
      }

      // A record with no real name ("Unknown Patient" placeholder left by a token whose
      // adult was deleted) is not a person: registering fills it in (2026-12-08). Before,
      // it blocked Register for good, or filed the new person as its "child".
      if (localAdult != null && _isNamelessStub(localAdult)) localAdult = null;

      bool isRegisteringAsChildOfAdult = false;
      String? adultGuardianName;

      if (localAdult != null && !LocalStorageService.isChildPatientRecord(localAdult)) {
        final resolvedAdultName = LocalStorageService.resolveCanonicalPatientName(localAdult);
        adultGuardianName = resolvedAdultName.isNotEmpty ? resolvedAdultName : 'Adult';
        final normAdult = adultGuardianName.toLowerCase().replaceAll(LocalStorageService.nonNameChars, '');

        if (normEntered.isNotEmpty && normAdult.isNotEmpty && normEntered == normAdult) {
          // Rule: 1 adult per CNIC — this exact adult is already registered. Never a
          // duplicate; the warning card in the form says so and offers "Use this patient"
          // (user, 2026-12-07: no automatic jump to the token screen).
          _showNameClash(FamilyNameClash.of(
            {...localAdult, 'patientId': LocalStorageService.getPatientKey(localAdult)},
            fallbackName: adultGuardianName,
          ));
          return;
        }

        // Rule: 1 adult per CNIC, multiple children allowed on a CNIC.
        // Never overwrite the registered adult — register this new person as a child under them.
        isRegisteringAsChildOfAdult = true;
      }

      final effectiveIsChild = _isChild || isRegisteringAsChildOfAdult;

      if (effectiveIsChild && formattedCnic.isEmpty) {
        if (mounted) {
          AppFeedback.showWarning(
            context,
            'Guardian CNIC required',
            subtitle: 'A valid guardian CNIC is required for child registration.',
          );
        }
        return;
      }

      // Rule: A child cannot be registered unless an adult (guardian) already exists on the same CNIC.
      if (effectiveIsChild && localAdult == null) {
        if (mounted) {
          setState(() {
            _noAdultFoundForChild = true;
            _guardianNoticePulse++;
          });
          AppFeedback.showWarning(
            context,
            'Cannot register child: No adult found',
            subtitle: 'No adult (guardian) is registered on this CNIC. Please register the adult first.',
          );
        }
        return;
      }

      // One name per family (user, 2026-12-07): never a second person with the same name
      // on one CNIC (two children, or a child and the adult). The form stays filled so the
      // name can be corrected.
      final clash = await FamilyNameRules.findClashLocal(name: enteredName, familyCnic: formattedCnic);
      if (clash != null) {
        _showNameClash(clash);
        return;
      }

      if (isRegisteringAsChildOfAdult && !_isChild) {
        setState(() {
          _isChild = true;
          _guardianName = adultGuardianName;
          _guardianPhone = (localAdult!['phone'] ?? localAdult['contactPhone'])?.toString();
          if (_guardianPhone != null && _phoneController.text.trim().isEmpty) {
            _phoneController.text = _guardianPhone!;
          }
        });
      }

      final guardianPhone = (localAdult?['phone'] ?? localAdult?['contactPhone'])?.toString().trim();

      final patientMap = <String, dynamic>{
        'branchId':    cleanBranch,
        'name':        enteredName,
        'patientName': enteredName,
        'isAdult':     !effectiveIsChild,
        'guardianCnic': effectiveIsChild ? formattedCnic : null,
        'guardianName': effectiveIsChild ? (_guardianName ?? adultGuardianName) : null,
        'cnic':        effectiveIsChild ? null : formattedCnic,
        'dob':         dob.toIso8601String(),
        'gender':      _selectedGender ?? 'Male',
        'bloodGroup':  _selectedBloodGroup ?? 'N/A',
        'status':      (_isKarachi && _visitType == 'Non-Zakat') ? 'Zakat' : _visitType,
        'phone':       _phoneController.text.trim().isNotEmpty
            ? _phoneController.text.trim()
            : (effectiveIsChild && guardianPhone != null && guardianPhone.isNotEmpty
                ? guardianPhone
                : null),
        'age':         _calculatedAge,
        'createdBy':   widget.receptionistId,
        'createdAt':   DateTime.now().toIso8601String(),
      };

      final patientId = LocalStorageService.getPatientKey(patientMap);
      patientMap['patientId'] = patientId;

      final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
      final existingAtKey = pBox.get(patientId);
      final existingIsStub = existingAtKey is Map && _isNamelessStub(Map<String, dynamic>.from(existingAtKey));
      if (pBox.containsKey(patientId) && !existingIsStub) {
        final existingRaw = pBox.get(patientId);
        final existingName = (existingRaw is Map ? (existingRaw['name'] ?? existingRaw['patientName']) : '')?.toString().trim() ?? '';
        final normExisting = existingName.toLowerCase().replaceAll(LocalStorageService.nonNameChars, '');

        // SAFETY LOCK: If an existing adult has a DIFFERENT name, NEVER overwrite! Register as child!
        if (normExisting.isNotEmpty && normEntered.isNotEmpty && normExisting != normEntered) {
          final childKey = '${formattedCnic}_child_$normEntered';
          final childMap = Map<String, dynamic>.from(patientMap)
            ..['isAdult'] = false
            ..['guardianCnic'] = formattedCnic
            ..['guardianName'] = existingName
            ..['cnic'] = null
            ..['patientId'] = childKey;

          await LocalStorageService.saveLocalPatient(childMap, recordAudit: true);
          try {
            await FirestoreService().savePatient(
              branchId: cleanBranch,
              patientId: childKey,
              patientData: childMap,
            );
          } catch (e, st) { logQuiet(e, st, 'patient_register#4'); }
          SyncService().triggerUpload();

          if (mounted) {
            AppFeedback.showSuccess(
              context,
              'Registered "$enteredName" as Child of $existingName',
              subtitle: 'Adult record for $existingName was preserved and not overwritten.',
            );
          }
          _cleanupFormFields();
          widget.onPatientRegistered?.call(childKey);
          return;
        }

        // The same person is already registered: warn in the form (user, 2026-12-07), and
        // do not overwrite their record with this form's values.
        _showNameClash(FamilyNameClash.of(
          {...(existingRaw is Map ? existingRaw : const {}), 'patientId': patientId},
          fallbackName: enteredName,
        ));
        return;
      }

      // STEP 1 — Hive first (offline-safe, instant, with audit trail)
      await LocalStorageService.saveLocalPatient(patientMap, recordAudit: true);
      debugPrint('[PatientRegister] ✅ Hive write: $patientId');

      // STEP 2 — Firestore Service handles LAN broadcast, durable queue, and direct cloud push
      try {
        await FirestoreService().savePatient(
          branchId:    cleanBranch,
          patientId:   patientId,
          patientData: patientMap,
        );
      } catch (e) {
        debugPrint('[PatientRegister] Firestore save notice (offline-safe): $e');
      }
      SyncService().triggerUpload();

      final message = isRegisteringAsChildOfAdult
          ? '$enteredName registered as child under Guardian $adultGuardianName!'
          : (effectiveIsChild
              ? 'Child patient registered successfully!'
              : 'Adult patient registered successfully!');
      if (mounted) {
        AppFeedback.showSuccess(
          context,
          message,
          subtitle: isRegisteringAsChildOfAdult
              ? 'Adult record for $adultGuardianName was preserved without being overwritten.'
              : 'Patient record saved locally and queued for sync.',
        );
      }

      _cleanupFormFields();
      widget.onPatientRegistered?.call(patientId);
    } catch (e, stack) {
      debugPrint('Patient registration failed: $e\n$stack');
      if (mounted) {
        AppFeedback.showError(
          context,
          'Registration failed',
          subtitle: e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  void _handleCnicChanged([String? overrideCnic]) {
    _cnicDebounceTimer?.cancel();
    final input = (overrideCnic ?? _cnicController.text).trim();
    final clean = input.replaceAll(RegExp(r'[^0-9]'), '');
    if (clean.length < 13) {
      if (_guardianName != null ||
          _guardianPhone != null ||
          _autoSwitchedToChild ||
          _noAdultFoundForChild ||
          _autoFilledGuardianPhone != null) {
        if (_autoFilledGuardianPhone != null &&
            _phoneController.text.trim() == _autoFilledGuardianPhone) {
          _phoneController.clear();
        }
        setState(() {
          _guardianName = null;
          _guardianPhone = null;
          _autoFilledGuardianPhone = null;
          _noAdultFoundForChild = false;
          // CNIC changed: undo a Child switch that was forced by the old CNIC.
          if (_autoSwitchedToChild) {
            _isChild = false;
            _autoSwitchedToChild = false;
          }
        });
      }
      return;
    }

    // Debounce fast O(1) check by 150ms to eliminate UI stutter/lag during typing
    _cnicDebounceTimer = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      _executeCnicCheck(clean);
    });
  }

  void _executeCnicCheck(String clean) {
    final formatted = _formatCnic(clean);

    // Rules:
    // 1) 1 adult per CNIC — if an adult already exists, auto-select Child & lock Adult.
    // 2) Multiple children allowed under that registered adult's CNIC.
    // 3) A child cannot be registered unless an adult already exists on that CNIC.
    Map<String, dynamic>? adultRecord;
    try {
      adultRecord = _findLocalAdult(formatted) ?? _findLocalAdult(clean);
    } catch (e, st) { logQuiet(e, st, 'patient_register#5'); }

    if (adultRecord != null && !LocalStorageService.isChildPatientRecord(adultRecord)) {
      final gName = LocalStorageService.resolveCanonicalPatientName(adultRecord);
      final gPhone = (adultRecord['phone'] ?? adultRecord['contactPhone'])?.toString().trim();
      final effectiveName = gName.isNotEmpty ? gName : 'Registered Adult';

      final wasAdultMode = !_isChild;
      setState(() {
        // Automatically switch to Child mode because this CNIC already has its 1 adult.
        // Explained by the inline notice under the CNIC field (a top toast was ignored).
        if (wasAdultMode) {
          _autoSwitchedToChild = true;
          _guardianNoticePulse++;
        }
        _isChild = true;
        _noAdultFoundForChild = false;
        _guardianName = effectiveName;
        _guardianPhone = (gPhone != null && gPhone.isNotEmpty) ? gPhone : null;
        if (_guardianPhone != null &&
            _guardianPhone!.isNotEmpty &&
            (_phoneController.text.trim().isEmpty ||
                _phoneController.text.trim() == _autoFilledGuardianPhone)) {
          _phoneController.text = _guardianPhone!;
          _autoFilledGuardianPhone = _guardianPhone;
        }
      });
      return;
    }

    // No adult found locally for this 13-digit CNIC:
    // - If Child mode was auto-forced by a previous CNIC (e.g. user pasted a new 13-digit CNIC
    //   directly over the old one), cleanly revert back to Adult mode.
    // - If the user manually chose Child mode, show the inline "No adult registered" warning
    //   because a child cannot be registered until an adult exists on that CNIC.
    final nextIsChild = _autoSwitchedToChild ? false : _isChild;
    final nextNoAdultWarning = nextIsChild && clean.length == 13;
    if (_autoSwitchedToChild ||
        _guardianName != null ||
        _guardianPhone != null ||
        _noAdultFoundForChild != nextNoAdultWarning) {
      if (_autoFilledGuardianPhone != null &&
          _phoneController.text.trim() == _autoFilledGuardianPhone) {
        _phoneController.clear();
      }
      setState(() {
        _guardianName = null;
        _guardianPhone = null;
        _autoFilledGuardianPhone = null;
        if (_autoSwitchedToChild) {
          _isChild = false;
          _autoSwitchedToChild = false;
        }
        _noAdultFoundForChild = nextNoAdultWarning;
        if (nextNoAdultWarning) {
          _guardianNoticePulse++;
        }
      });
    }

    // If local record not found, check Firestore in background in case registered on another terminal
    if (clean.length == 13 && !LanFirestoreGate.isLanDesk) {
      _fetchRemoteAdultIfMissing(clean).then((remoteAdult) {
        if (!mounted || remoteAdult == null) return;
        // Ignore stale responses if the user already changed the CNIC field.
        final currentDigits = _cnicController.text.replaceAll(RegExp(r'[^0-9]'), '');
        if (currentDigits == clean) {
          _executeCnicCheck(clean);
        }
      }).catchError((_) {});
    }
  }

  /// One look for the form's notices (user, 2026-12-07: match the app's newer screens):
  /// soft tinted card, thin border, icon tile, short title, one or two plain lines, small
  /// fact chips and labelled buttons. A short shake each time [pulse] changes.
  Widget _registerNotice({
    required int pulse,
    required Color tone,
    required Color toneBg,
    required IconData icon,
    required String title,
    String? body,
    List<(IconData, String)> facts = const [],
    List<Widget> actions = const [],
    required bool isMobile,
  }) {
    final c = context.comfort;
    final card = Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: BoxDecoration(
        color: toneBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tone.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GmwfIconTile(icon: icon, tone: tone, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: isMobile ? 13.5 : 14.5, color: c.textPrimary)),
                    if (body != null && body.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(body, style: TextStyle(fontSize: isMobile ? 12 : 12.5, height: 1.35, color: c.textSecondary)),
                    ],
                    if (facts.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final f in facts)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: c.surface,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: c.border),
                              ),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                Icon(f.$1, size: 13, color: c.textMuted),
                                const SizedBox(width: 4),
                                Text(f.$2, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textSecondary)),
                              ]),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 6, children: actions),
          ],
        ],
      ),
    );

    return TweenAnimationBuilder<double>(
      key: ValueKey('$title#$pulse'),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 450),
      builder: (context, t, child) => Transform.translate(
        offset: Offset(math.sin(t * math.pi * 6) * (1 - t) * 8, 0),
        child: child,
      ),
      child: card,
    );
  }

  /// Small labelled buttons for the notices: [filled] = the main choice.
  Widget _noticeButton(String label, IconData icon, Color tone, VoidCallback onTap, {bool filled = false}) {
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(8));
    const pad = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
    final text = Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5));
    return filled
        ? FilledButton.icon(
            onPressed: onTap,
            style: FilledButton.styleFrom(
              backgroundColor: tone,
              foregroundColor: context.comfort.onBrand,
              padding: pad,
              shape: shape,
              visualDensity: VisualDensity.compact,
            ),
            icon: Icon(icon, size: 16),
            label: text,
          )
        : OutlinedButton.icon(
            onPressed: onTap,
            style: OutlinedButton.styleFrom(
              foregroundColor: tone,
              side: BorderSide(color: tone.withValues(alpha: 0.5)),
              padding: pad,
              shape: shape,
              visualDensity: VisualDensity.compact,
            ),
            icon: Icon(icon, size: 16),
            label: text,
          );
  }

  /// Under the CNIC field. When Child mode was forced by an existing adult it is an amber
  /// "attention" card (with a shake); otherwise a calm green guardian confirmation.
  Widget _buildGuardianNotice(bool isMobile) {
    final forced = _autoSwitchedToChild;
    final c = context.comfort;
    final tone = forced ? c.warning : c.success;
    return _registerNotice(
      pulse: _guardianNoticePulse,
      tone: tone,
      toneBg: forced ? c.warningBg : c.successBg,
      icon: forced ? Icons.family_restroom_rounded : Icons.verified_user_rounded,
      title: forced ? 'Adding a child of $_guardianName' : 'Guardian: $_guardianName',
      body: forced
          ? '$_guardianName is the adult on this CNIC (one adult per CNIC). '
              'Children can be added here. Another adult needs their own CNIC.'
          : null,
      facts: [
        if (_guardianPhone != null && _guardianPhone!.isNotEmpty)
          (Icons.phone_rounded, 'Contact $_guardianPhone filled in'),
      ],
      actions: [
        if (forced)
          _noticeButton('Change CNIC', Icons.edit_rounded, tone, () {
            _cnicController.clear();
            _handleCnicChanged('');
            _cnicNode.requestFocus();
          }),
      ],
      isMobile: isMobile,
    );
  }

  /// Child mode for a 13-digit CNIC that has no registered adult (guardian) yet.
  Widget _buildMissingAdultNotice(bool isMobile) {
    final c = context.comfort;
    return _registerNotice(
      pulse: _guardianNoticePulse,
      tone: c.danger,
      toneBg: c.dangerBg,
      icon: Icons.person_off_rounded,
      title: 'No adult registered on this CNIC',
      body: 'Register the adult (guardian) on this CNIC first, then add the child.',
      actions: [
        _noticeButton('Register the adult', Icons.person_add_alt_1_rounded, c.danger, () {
          setState(() {
            _isChild = false;
            _autoSwitchedToChild = false;
            _noAdultFoundForChild = false;
          });
        }, filled: true),
      ],
      isMobile: isMobile,
    );
  }

  /// Under the name field: this name is already a person on this CNIC (user, 2026-12-07:
  /// a warning here instead of jumping to the token screen).
  Widget _buildNameClashNotice(bool isMobile) {
    final clash = _nameClash!;
    final c = context.comfort;
    final reg = clash.registeredAt;
    return _registerNotice(
      pulse: _nameClashPulse,
      tone: c.warning,
      toneBg: c.warningBg,
      icon: Icons.person_search_rounded,
      title: '${clash.name} is already registered on this CNIC',
      body: 'Same person? Use the existing record. A different person? '
          'Write the full name (for example with the father\'s name).',
      facts: [
        (clash.isAdult ? Icons.person_rounded : Icons.child_care_rounded, clash.isAdult ? 'Adult (CNIC holder)' : 'Child'),
        if (clash.age > 0) (Icons.hourglass_bottom_rounded, '${clash.age} yrs'),
        if (clash.phone.isNotEmpty) (Icons.phone_rounded, clash.phone),
        if (reg != null) (Icons.event_rounded, 'Registered ${GmwfDates.dmy(reg)}'),
      ],
      actions: [
        _noticeButton('Change name', Icons.edit_rounded, c.warning, () {
          _nameController.selection = TextSelection(baseOffset: 0, extentOffset: _nameController.text.length);
          _nameNode.requestFocus();
        }),
        if (widget.onPatientRegistered != null && clash.patientId.isNotEmpty)
          _noticeButton('Use this patient', Icons.confirmation_number_rounded, c.brand, () {
            final id = clash.patientId;
            _cleanupFormFields();
            widget.onPatientRegistered?.call(id);
          }, filled: true),
      ],
      isMobile: isMobile,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isMobile  = GBreakpoint.isMobile(context);
    final formWidth = isMobile ? double.infinity : 560.0;
    final fontSize  = isMobile ? 14.0 : 16.0;
    final c         = context.comfort;

    return FocusScope(
      node: _formScopeNode,
      onKey: (node, event) {
        if (event is RawKeyDownEvent) {
          if (_genderNode.hasFocus) {
            String? newValue;
            if (event.logicalKey == LogicalKeyboardKey.keyM) {
              newValue = 'Male';
            } else if (event.logicalKey == LogicalKeyboardKey.keyF) newValue = 'Female';
            else if (event.logicalKey == LogicalKeyboardKey.keyO) newValue = 'Other';
            if (newValue != null) {
              setState(() => _selectedGender = newValue);
              _formScopeNode.requestFocus(_bloodGroupNode);
              return KeyEventResult.handled;
            }
          }
          if (_bloodGroupNode.hasFocus) {
            String? bg;
            final key = event.logicalKey;
            if (key == LogicalKeyboardKey.keyN || key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0) {
              bg = 'N/A';
            } else if (key == LogicalKeyboardKey.keyA || key == LogicalKeyboardKey.digit1 || key == LogicalKeyboardKey.numpad1) {
              bg = 'A+';
            } else if (key == LogicalKeyboardKey.digit2 || key == LogicalKeyboardKey.numpad2) {
              bg = 'A-';
            } else if (key == LogicalKeyboardKey.keyB || key == LogicalKeyboardKey.digit3 || key == LogicalKeyboardKey.numpad3) {
              bg = 'B+';
            } else if (key == LogicalKeyboardKey.digit4 || key == LogicalKeyboardKey.numpad4) {
              bg = 'B-';
            } else if (key == LogicalKeyboardKey.keyO || key == LogicalKeyboardKey.digit5 || key == LogicalKeyboardKey.numpad5) {
              bg = 'O+';
            } else if (key == LogicalKeyboardKey.digit6 || key == LogicalKeyboardKey.numpad6) {
              bg = 'O-';
            } else if (key == LogicalKeyboardKey.keyX || key == LogicalKeyboardKey.digit7 || key == LogicalKeyboardKey.numpad7) {
              bg = 'AB+';
            } else if (key == LogicalKeyboardKey.digit8 || key == LogicalKeyboardKey.numpad8) {
              bg = 'AB-';
            }
            if (bg != null) {
              setState(() => _selectedBloodGroup = bg);
              _formScopeNode.requestFocus(_visitNode);
              return KeyEventResult.handled;
            }
          }
          if (_visitNode.hasFocus) {
            if (event.logicalKey == LogicalKeyboardKey.keyZ) {
              setState(() => _visitType = 'Zakat');
              return KeyEventResult.handled;
            } else if (event.logicalKey == LogicalKeyboardKey.keyN) {
              if (!_isKarachi) {
                setState(() => _visitType = 'Non-Zakat');
              }
              return KeyEventResult.handled;
            } else if (event.logicalKey == LogicalKeyboardKey.keyG) {
              setState(() => _visitType = 'GMWF');
              return KeyEventResult.handled;
            }
          }
        }
        return KeyEventResult.ignored;
      },
      child: Container(
        color: Colors.transparent,
        child: Center(
          child: SingleChildScrollView(
            controller: _scrollController,
            child: Container(
              width: formWidth,
              margin: EdgeInsets.symmetric(horizontal: isMobile ? 8 : 0),
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 4 : 8, vertical: 8),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            height: 1.5,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  c.brand.withValues(alpha: 0.04),
                                  c.brand.withValues(alpha: 0.55),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Transform.rotate(
                          angle: 0.785398,
                          child: Container(
                            width: 5.5,
                            height: 5.5,
                            color: c.brand.withValues(alpha: 0.65),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Image.asset(
                            'assets/logo/gmwf-1.webp',
                            height: isMobile ? 68 : (widget.isCompactHybrid ? 96 : 120),
                          ),
                        ),
                        Transform.rotate(
                          angle: 0.785398,
                          child: Container(
                            width: 5.5,
                            height: 5.5,
                            color: c.brand.withValues(alpha: 0.65),
                          ),
                        ),
                        Expanded(
                          child: Container(
                            height: 1.5,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  c.brand.withValues(alpha: 0.55),
                                  c.brand.withValues(alpha: 0.04),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Patient Registration',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: isMobile ? 16 : 18,
                        fontWeight: FontWeight.w800,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Registration type toggle (Stacked bar container)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: c.surfaceSunken,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: c.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(Icons.person_add,
                                color: c.brand,
                                size: isMobile ? 18 : 20),
                            SizedBox(width: isMobile ? 6 : 8),
                            Text('Registration Type',
                                style: TextStyle(
                                    color:    c.textSecondary,
                                    fontWeight: FontWeight.w600,
                                    fontSize: isMobile ? 12 : 13.5)),
                          ]),
                          const SizedBox(height: 4),
                          Row(children: [
                            Expanded(child: RadioListTile<bool>(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text('Adult',
                                  style: TextStyle(
                                      color:    c.textPrimary,
                                      fontSize: fontSize)),
                              value:      false,
                              groupValue: _isChild,
                              activeColor: c.brand,
                              onChanged: (v) {
                                final clean = _cnicController.text.replaceAll(RegExp(r'[^0-9]'), '');
                                if (clean.length == 13) {
                                  final existingAdult = _findLocalAdult(clean);
                                  if (existingAdult != null) {
                                    // Rule: 1 adult per CNIC — keep Child selected and shake the inline notice.
                                    final gName = LocalStorageService.resolveCanonicalPatientName(existingAdult);
                                    setState(() {
                                      _isChild = true;
                                      _autoSwitchedToChild = true;
                                      _guardianName = gName.isNotEmpty ? gName : 'Registered Adult';
                                      _guardianNoticePulse++;
                                    });
                                    return;
                                  }
                                }
                                if (_autoFilledGuardianPhone != null &&
                                    _phoneController.text.trim() == _autoFilledGuardianPhone) {
                                  _phoneController.clear();
                                }
                                _lastNameCheck = '';
                                _scheduleNameCheck();
                                setState(() {
                                  _isChild = false;
                                  _autoSwitchedToChild = false;
                                  _noAdultFoundForChild = false;
                                  _guardianName = null;
                                  _guardianPhone = null;
                                  _autoFilledGuardianPhone = null;
                                });
                              },
                            )),
                            Expanded(child: RadioListTile<bool>(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              title: Text('Child',
                                  style: TextStyle(
                                      color:    c.textPrimary,
                                      fontSize: fontSize)),
                              value:      true,
                              groupValue: _isChild,
                              activeColor: c.brand,
                              onChanged: (v) {
                                setState(() => _isChild = v!); _lastNameCheck = ''; _scheduleNameCheck();
                                final clean = _cnicController.text.replaceAll(RegExp(r'[^0-9]'), '');
                                if (clean.length == 13) {
                                  _executeCnicCheck(clean);
                                } else {
                                  _handleCnicChanged();
                                }
                              },
                            )),
                          ]),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    _buildTextField(
                      controller: _cnicController,
                      label: _isChild
                          ? 'Guardian CNIC (XXXXX-XXXXXXX-X)'
                          : 'CNIC (XXXXX-XXXXXXX-X)',
                      icon:      Icons.credit_card,
                      focusNode: _cnicNode,
                      key:       _cnicKey,
                      maxLength: 15,
                      inputFormatters: [CNICInputFormatter()],
                      validator: (v) {
                        if (v == null || v.trim().isEmpty) {
                          return 'Enter ${_isChild ? 'Guardian ' : ''}CNIC';
                        }
                        final clean = v.replaceAll(RegExp(r'[^0-9]'), '');
                        if (clean.length != 13) {
                          return 'CNIC must be 13 digits (XXXXX-XXXXXXX-X)';
                        }
                        return null;
                      },
                    ),

                    if (_isChild && _guardianName != null && _guardianName!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _buildGuardianNotice(isMobile),
                    ] else if (_isChild && _noAdultFoundForChild) ...[
                      const SizedBox(height: 10),
                      _buildMissingAdultNotice(isMobile),
                    ],
                    const SizedBox(height: 12),

                    _buildTextField(
                      controller: _phoneController,
                      label:     'Phone Number (optional)',
                      icon:      Icons.phone,
                      focusNode: _phoneNode,
                      key:       _phoneKey,
                      maxLength: 11,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(11)],
                      validator: (v) {
                        if (v != null && v.isNotEmpty && v.length != 11) {
                          return 'Phone must be 11 digits';
                        }
                        return null;
                      },
                      keyboardType: TextInputType.phone,
                    ),
                    const SizedBox(height: 12),

                    _buildTextField(
                      controller: _nameController,
                      label:     'Full Name${_isChild ? ' (Child)' : ''}',
                      icon:      Icons.person,
                      focusNode: _nameNode,
                      key:       _nameKey,
                      validator: (v) =>
                          v?.isEmpty ?? true ? 'Enter name' : null,
                    ),
                    if (_nameClash != null) ...[
                      const SizedBox(height: 10),
                      _buildNameClashNotice(isMobile),
                    ],
                    const SizedBox(height: 12),

                    // Age & DOB row
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: isMobile ? 110 : 135,
                          child: TextFormField(
                            key: _ageKey,
                            controller: _ageController,
                            focusNode: _ageNode,
                            cursorColor: c.brand,
                            style: TextStyle(
                              color: c.textPrimary,
                              fontSize: fontSize - 2,
                              fontWeight: FontWeight.bold,
                            ),
                            decoration: _inputDecoration(
                              'Age (Yrs)',
                              Icons.hourglass_bottom_rounded,
                            ),
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(3),
                            ],
                            onChanged: _onAgeChanged,
                            textInputAction: TextInputAction.next,
                            onFieldSubmitted: (_) => _formScopeNode.requestFocus(_dobNode),
                            validator: (v) {
                              final ageVal = int.tryParse(v?.trim() ?? '');
                              final dobVal = _dobController.text.trim();
                              if ((ageVal == null || ageVal <= 0) && dobVal.isEmpty) {
                                return 'Enter age';
                              }
                              if (ageVal != null && ageVal > 130) {
                                return 'Max 130';
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextFormField(
                            key: _dobKey,
                            controller: _dobController,
                            focusNode: _dobNode,
                            cursorColor: c.brand,
                            style: TextStyle(
                              color: c.textPrimary,
                              fontSize: fontSize - 2,
                            ),
                            decoration: _inputDecoration(
                              '${_isChild ? 'Child ' : ''}Date of Birth (dd-MM-yyyy)',
                              Icons.cake,
                              suffixIcon: IconButton(
                                tooltip: 'Pick Date of Birth from Calendar',
                                icon: Icon(
                                  Icons.calendar_month_rounded,
                                  color: c.brand,
                                  size: 22,
                                ),
                                onPressed: _pickDobDate,
                              ),
                            ),
                            autocorrect: false,
                            enableSuggestions: false,
                            inputFormatters: [
                              FilteringTextInputFormatter.allow(RegExp(r'[0-9-]')),
                              LengthLimitingTextInputFormatter(10),
                              DobInputFormatter(),
                            ],
                            keyboardType: TextInputType.datetime,
                            validator: (v) {
                              final ageVal = int.tryParse(_ageController.text.trim()) ?? _calculatedAge;
                              if ((v == null || v.trim().isEmpty) && ageVal > 0) {
                                return null;
                              }
                              if (v == null || v.trim().isEmpty) {
                                return 'Enter DOB or Age';
                              }
                              if (!RegExp(r'^\d{2}-\d{2}-\d{4}$').hasMatch(v.trim())) {
                                return 'Use dd-MM-yyyy';
                              }
                              final p = v.trim().split('-');
                              final day = int.tryParse(p[0]) ?? 0;
                              final month = int.tryParse(p[1]) ?? 0;
                              final year = int.tryParse(p[2]) ?? 0;
                              if (day < 1 || day > 31) return 'Day: 01-31';
                              if (month < 1 || month > 12) return 'Month: 01-12';
                              if (year < 1900 || year > DateTime.now().year) {
                                return 'Year: 1900-${DateTime.now().year}';
                              }
                              try {
                                final date = DateTime(year, month, day);
                                if (date.day != day || date.month != month) {
                                  return 'Invalid date';
                                }
                                if (date.isAfter(DateTime.now())) {
                                  return 'DOB cannot be in future';
                                }
                                return null;
                              } catch (_) {
                                return 'Invalid date';
                              }
                            },
                            onChanged: _calculateAge,
                            textInputAction: TextInputAction.next,
                            onFieldSubmitted: (_) => _formScopeNode.requestFocus(_genderNode),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    _buildDropdown(
                      focusNode: _genderNode,
                      value:     _selectedGender,
                      label:     '${_isChild ? 'Child ' : ''}Gender',
                      icon:      Icons.person_outline,
                      key:       _genderKey,
                      items:     const ['Male', 'Female', 'Other'],
                      onChanged: (val) {
                        setState(() => _selectedGender = val);
                        _formScopeNode.requestFocus(_bloodGroupNode);
                      },
                    ),
                    const SizedBox(height: 12),

                    _buildDropdown(
                      focusNode: _bloodGroupNode,
                      value:     _selectedBloodGroup,
                      label:     '${_isChild ? 'Child ' : ''}Blood Group',
                      icon:      Icons.bloodtype_outlined,
                      key:       _bloodGroupKey,
                      items: const [
                        'N/A', 'A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'
                      ],
                      validator: (val) => null,
                      onChanged: (val) {
                        setState(() => _selectedBloodGroup = val);
                        _formScopeNode.requestFocus(_visitNode);
                      },
                    ),
                    const SizedBox(height: 12),

                    // Visit type (Stacked bar container)
                    Focus(
                      focusNode: _visitNode,
                      child: Container(
                        key: _visitKey,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: c.surfaceSunken,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(children: [
                              Icon(Icons.mosque,
                                  color: c.brand,
                                  size: isMobile ? 18 : 20),
                              SizedBox(width: isMobile ? 6 : 8),
                              Text('Visit Type',
                                  style: TextStyle(
                                      color:    c.textSecondary,
                                      fontWeight: FontWeight.w600,
                                      fontSize: isMobile ? 12 : 13.5)),
                            ]),
                            const SizedBox(height: 4),
                            Row(children: [
                              Expanded(child: RadioListTile<String>(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(_isKarachi ? '${BranchLabels.karachiZakatLabel} Token' : 'Zakat',
                                    style: TextStyle(
                                        color: c.textPrimary,
                                        fontSize: fontSize)),
                                value:       'Zakat',
                                groupValue:  _visitType,
                                activeColor: c.brand,
                                onChanged:   (v) => setState(() => _visitType = v!),
                              )),
                              Expanded(child: RadioListTile<String>(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(_isKarachi ? '${BranchLabels.karachiNonZakatLabel} (Disabled)' : 'Non-Zakat',
                                    style: TextStyle(
                                        color: _isKarachi ? c.textMuted : c.textPrimary,
                                        fontSize: fontSize)),
                                value:       'Non-Zakat',
                                groupValue:  _visitType,
                                activeColor: c.brand,
                                onChanged:   _isKarachi ? null : (v) => setState(() => _visitType = v!),
                              )),
                              Expanded(child: RadioListTile<String>(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text('GMWF',
                                    style: TextStyle(
                                        color: c.textPrimary,
                                        fontSize: fontSize)),
                                value:       'GMWF',
                                groupValue:  _visitType,
                                activeColor: c.brand,
                                onChanged:   (v) => setState(() => _visitType = v!),
                              )),
                            ]),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    Focus(
                      focusNode: _registerButtonNode,
                      child: SizedBox(
                        height: 46,
                        child: ElevatedButton.icon(
                          onPressed: _isSaving ? null : _savePatient,
                          icon: _isSaving
                              ? SizedBox(
                                  width: 18, height: 18,
                                  child: CircularProgressIndicator(
                                      color: c.textMuted, strokeWidth: 2))
                              : const Icon(Icons.person_add_alt_1_rounded, size: 19),
                          label: Text(
                            _isSaving ? 'Saving...' : 'Register Patient',
                            style: const TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.2,
                            ),
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: c.brand,
                            disabledBackgroundColor: c.surfaceSunken,
                            foregroundColor: c.onBrand,
                            disabledForegroundColor: c.textMuted,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }


  Widget _buildTextField({
    required TextEditingController controller,
    required String label,
    required IconData icon,
    required FocusNode focusNode,
    GlobalKey? key,
    String? Function(String?)? validator,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
    TextInputType? keyboardType,
  }) {
    final isMobile = GBreakpoint.isMobile(context);
    final c = context.comfort;
    return TextFormField(
      key:            key,
      controller:     controller,
      focusNode:      focusNode,
      cursorColor:    c.brand,
      style: TextStyle(color: c.textPrimary, fontSize: isMobile ? 14 : 15),
      decoration:     _inputDecoration(label, icon),
      validator:      validator,
      inputFormatters: inputFormatters,
      maxLength:      maxLength,
      buildCounter:   (_, {required currentLength, required isFocused, maxLength}) =>
          null,
      keyboardType:   keyboardType,
      autocorrect:    false,
      enableSuggestions: false,
      textInputAction: TextInputAction.next,
      onFieldSubmitted: (_) {
        final idx = activeFocusNodes.indexOf(focusNode);
        if (idx < activeFocusNodes.length - 1) {
          _formScopeNode.requestFocus(activeFocusNodes[idx + 1]);
        }
      },
    );
  }

  Widget _buildDropdown({
    required FocusNode focusNode,
    required String? value,
    required String label,
    required IconData icon,
    required GlobalKey? key,
    required List<String> items,
    required void Function(String?) onChanged,
    String? Function(String?)? validator,
  }) {
    final isMobile = GBreakpoint.isMobile(context);
    final c = context.comfort;
    return DropdownButtonFormField2<String>(
      key:        key,
      focusNode:  focusNode,
      isExpanded: true,
      value:      value,
      dropdownStyleData: DropdownStyleData(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.border),
        ),
      ),
      items: items
          .map((e) => DropdownMenuItem<String>(
              value: e,
              child: Text(e,
                  style: TextStyle(color: c.textPrimary))))
          .toList(),
      onChanged:  onChanged,
      decoration: _inputDecoration(label, icon),
      validator:  validator ?? ((val) => val == null ? 'Select $label' : null),
      style: TextStyle(color: c.textPrimary, fontSize: isMobile ? 14 : 15),
    );
  }

  InputDecoration _inputDecoration(String label, IconData icon, {Widget? suffixIcon}) {
    final c = context.comfort;
    return InputDecoration(
      labelText:  label,
      labelStyle: TextStyle(color: c.textSecondary),
      prefixIcon: Icon(icon, color: c.brand),
      suffixIcon: suffixIcon,
      filled:     true,
      fillColor:  c.surfaceSunken,
      enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.borderStrong)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: c.brand, width: 1.8)),
      contentPadding:
          const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    );
  }
}

// ── Formatters ────────────────────────────────────────────────────────────────

class CNICInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
      TextEditingValue oldValue, TextEditingValue newValue) {
    final digits = newValue.text.replaceAll(RegExp(r'[^0-9]'), '');
    final buffer = StringBuffer();
    final clean = digits.length > 13 ? digits.substring(0, 13) : digits;
    for (int i = 0; i < clean.length; i++) {
      buffer.write(clean[i]);
      if (i == 4 || i == 11) {
        if (i != clean.length - 1) buffer.write('-');
      }
    }
    return TextEditingValue(
        text:      buffer.toString(),
        selection: TextSelection.collapsed(offset: buffer.length));
  }
}
