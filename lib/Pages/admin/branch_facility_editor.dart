// lib/pages/admin/branch_facility_editor.dart
//
// Look restyled 2026-12-02 (Office ERP): offboard_dialog shell, dense bordered
// groups, theme colours only (context.comfort). Logic unchanged.

import 'dart:async';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/local_storage_service.dart';
import '../../services/camp_session_service.dart';

class BranchFacilityEditorDialog extends StatefulWidget {
  final String branchId;
  final String currentBranchName;
  final List<Map<String, dynamic>> initialDispensaries;
  final List<Map<String, dynamic>> initialDasterkhwaans;
  final List<Map<String, dynamic>> initialMadrassas;
  final List<Map<String, dynamic>> initialSchools;
  final List<Map<String, dynamic>> initialCamps;
  final Map<String, dynamic>? initialSessionsConfig;

  const BranchFacilityEditorDialog({
    super.key,
    required this.branchId,
    required this.currentBranchName,
    this.initialDispensaries = const [],
    this.initialDasterkhwaans = const [],
    this.initialMadrassas = const [],
    this.initialSchools = const [],
    this.initialCamps = const [],
    this.initialSessionsConfig,
  });

  static Future<bool?> show(
    BuildContext context, {
    required String branchId,
    required String currentBranchName,
    List<Map<String, dynamic>> initialDispensaries = const [],
    List<Map<String, dynamic>> initialDasterkhwaans = const [],
    List<Map<String, dynamic>> initialMadrassas = const [],
    List<Map<String, dynamic>> initialSchools = const [],
    List<Map<String, dynamic>> initialCamps = const [],
    Map<String, dynamic>? initialSessionsConfig,
  }) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BranchFacilityEditorDialog(
        branchId: branchId,
        currentBranchName: currentBranchName,
        initialDispensaries: initialDispensaries,
        initialDasterkhwaans: initialDasterkhwaans,
        initialMadrassas: initialMadrassas,
        initialSchools: initialSchools,
        initialCamps: initialCamps,
        initialSessionsConfig: initialSessionsConfig,
      ),
    );
  }

  @override
  State<BranchFacilityEditorDialog> createState() =>
      _BranchFacilityEditorDialogState();
}

class _BranchFacilityEditorDialogState
    extends State<BranchFacilityEditorDialog> {
  late TextEditingController _nameController;
  late TextEditingController _campInputCtrl;
  late TextEditingController _dispensaryInputCtrl;
  late TextEditingController _dasterkhwaanInputCtrl;
  late TextEditingController _madrassaInputCtrl;
  late TextEditingController _schoolInputCtrl;

  late List<Map<String, dynamic>> _camps;
  late List<Map<String, dynamic>> _dispensaries;
  late List<Map<String, dynamic>> _dasterkhwaans;
  late List<Map<String, dynamic>> _madrassas;
  late List<Map<String, dynamic>> _schools;
  late Map<String, dynamic> _sessionsConfig;
  late bool _madrassaFeeEnabled;
  late bool _madrassaNazraOnly;
  late String _madrassaProgramMode;
  late bool _allowVitalsToken;
  late bool _allowDoctorInventoryApproval;
  late String _foodDetailsPolicy;
  final List<String> _newCampDepts = ['dispensary'];
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.currentBranchName);
    _campInputCtrl = TextEditingController();
    _dispensaryInputCtrl = TextEditingController();
    _dasterkhwaanInputCtrl = TextEditingController();
    _madrassaInputCtrl = TextEditingController();
    _schoolInputCtrl = TextEditingController();

    final defaults = LocalStorageService.getDefaultBranchFacilities(widget.branchId);

    // Initialize Sessions Config with Department-Level Separation
    final initSess = widget.initialSessionsConfig ?? {};
    final defaultDisp = CampSessionService.getDefaultSessionConfig(widget.branchId, 'dispensary');
    final defaultDast = CampSessionService.getDefaultSessionConfig(widget.branchId, 'dasterkhwaan');
    final defaultMad  = CampSessionService.getDefaultSessionConfig(widget.branchId, 'madrassa');
    final defaultSch  = CampSessionService.getDefaultSessionConfig(widget.branchId, 'school');

    // Dispensary Config
    final rawDisp = initSess['dispensary'] is Map ? initSess['dispensary'] as Map : initSess;
    _allowVitalsToken = rawDisp['allowVitalsToken'] ?? initSess['allowVitalsToken'] ?? widget.initialSessionsConfig?['allowVitalsToken'] ?? LocalStorageService.isVitalsTokenAllowed(widget.branchId);
    _allowDoctorInventoryApproval = rawDisp['allowDoctorInventoryApproval'] ?? initSess['allowDoctorInventoryApproval'] ?? widget.initialSessionsConfig?['allowDoctorInventoryApproval'] ?? LocalStorageService.isDoctorInventoryApprovalAllowed(widget.branchId);

    final dispConfig = {
      'morning': Map<String, dynamic>.from(rawDisp['morning'] ?? defaultDisp['morning'] ?? {'enabled': true, 'openTime': '08:00', 'closeTime': '14:00'}),
      'evening': Map<String, dynamic>.from(rawDisp['evening'] ?? defaultDisp['evening'] ?? {'enabled': true, 'openTime': '16:00', 'closeTime': '22:00'}),
      'night':   Map<String, dynamic>.from(rawDisp['night']   ?? defaultDisp['night']   ?? {'enabled': false, 'openTime': '22:00', 'closeTime': '04:00'}),
      'allowVitalsToken': _allowVitalsToken,
      'allowDoctorInventoryApproval': _allowDoctorInventoryApproval,
    };

    // Dasterkhwaan Config (Evening, Night, Morning, Lunch, Food Details Policy)
    final rawDast = initSess['dasterkhwaan'] is Map ? initSess['dasterkhwaan'] as Map : {};
    final eveSource = rawDast['evening'] ?? rawDast['dinner'] ?? defaultDast['evening'] ?? defaultDast['dinner'];
    final policyFromStorage = LocalStorageService.getDasterkhwaanFoodDetailsPolicy(widget.branchId);
    final rawPolicy = rawDast['foodDetailsPolicy'] ??
        rawDast['dasterkhwaanFoodDetailsPolicy'] ??
        initSess['foodDetailsPolicy'] ??
        initSess['dasterkhwaanFoodDetailsPolicy'] ??
        policyFromStorage;
    _foodDetailsPolicy = (rawPolicy == 'office_boy' || rawPolicy == 'kitchen' || rawPolicy == 'both')
        ? rawPolicy.toString()
        : LocalStorageService.dasterkhwaanFoodDetailsPolicyDisabled;

    final dastConfig = {
      'evening': Map<String, dynamic>.from(eveSource ?? {'enabled': true, 'openTime': '16:00', 'closeTime': '20:00'}),
      'dinner':  Map<String, dynamic>.from(eveSource ?? {'enabled': true, 'openTime': '16:00', 'closeTime': '20:00'}),
      'night':   Map<String, dynamic>.from(rawDast['night']   ?? defaultDast['night']   ?? {'enabled': true, 'openTime': '20:00', 'closeTime': '02:00'}),
      'morning': Map<String, dynamic>.from(rawDast['morning'] ?? defaultDast['morning'] ?? {'enabled': false, 'openTime': '06:00', 'closeTime': '10:00'}),
      'lunch':   Map<String, dynamic>.from(rawDast['lunch']   ?? defaultDast['lunch']   ?? {'enabled': false, 'openTime': '12:00', 'closeTime': '16:00'}),
      'foodDetailsPolicy': _foodDetailsPolicy,
      'dasterkhwaanFoodDetailsPolicy': _foodDetailsPolicy,
    };

    // Madrassa Config & Fee Factor & Program Mode (Both / Hifz Only / Nazra Only)
    final rawMad = initSess['madrassa'] is Map ? initSess['madrassa'] as Map : {};
    final modeFromStorage = LocalStorageService.getMadrassaProgramMode(widget.branchId);
    final rawMode = rawMad['madrassaProgramMode'] ??
        rawMad['madrassaMode'] ??
        initSess['madrassaProgramMode'] ??
        initSess['madrassaMode'] ??
        modeFromStorage;

    if (rawMode == 'hifz_only' || rawMode == 'nazra_only' || rawMode == 'both') {
      _madrassaProgramMode = rawMode.toString();
    } else {
      final isNaz = rawMad['isNazraOnly'] ?? initSess['isNazraOnly'] ?? LocalStorageService.isMadrassaNazraOnly(widget.branchId);
      _madrassaProgramMode = isNaz ? 'nazra_only' : 'both';
    }
    _madrassaNazraOnly = (_madrassaProgramMode == 'nazra_only');

    _madrassaFeeEnabled = _madrassaNazraOnly
        ? false
        : (rawMad['enableFees'] ?? initSess['madrassaFeeEnabled'] ?? LocalStorageService.isMadrassaFeeEnabled(widget.branchId));

    final madConfig = {
      'morning': Map<String, dynamic>.from(rawMad['morning'] ?? defaultMad['morning'] ?? {'enabled': true, 'openTime': '06:00', 'closeTime': '12:00'}),
      'evening': Map<String, dynamic>.from(rawMad['evening'] ?? defaultMad['evening'] ?? {'enabled': true, 'openTime': '14:00', 'closeTime': '18:00'}),
      'night':   Map<String, dynamic>.from(rawMad['night']   ?? defaultMad['night']   ?? {'enabled': false, 'openTime': '19:00', 'closeTime': '22:00'}),
      'enableFees': _madrassaFeeEnabled,
      'isNazraOnly': _madrassaNazraOnly,
      'madrassaProgramMode': _madrassaProgramMode,
      'madrassaMode': _madrassaProgramMode,
    };

    // School Config
    final rawSch = initSess['school'] is Map ? initSess['school'] as Map : {};
    final schConfig = {
      'morning': Map<String, dynamic>.from(rawSch['morning'] ?? defaultSch['morning'] ?? {'enabled': true, 'openTime': '07:30', 'closeTime': '13:30'}),
      'evening': Map<String, dynamic>.from(rawSch['evening'] ?? defaultSch['evening'] ?? {'enabled': false, 'openTime': '14:00', 'closeTime': '18:00'}),
      'night':   Map<String, dynamic>.from(rawSch['night']   ?? defaultSch['night']   ?? {'enabled': false, 'openTime': '18:30', 'closeTime': '21:30'}),
    };

    _sessionsConfig = {
      'dispensary': dispConfig,
      'dasterkhwaan': dastConfig,
      'madrassa': madConfig,
      'school': schConfig,
      'madrassaFeeEnabled': _madrassaFeeEnabled,
      'madrassaNazraOnly': _madrassaNazraOnly,
      'isNazraOnly': _madrassaNazraOnly,
      'madrassaProgramMode': _madrassaProgramMode,
      'madrassaMode': _madrassaProgramMode,
      'allowVitalsToken': _allowVitalsToken,
      'allowDoctorInventoryApproval': _allowDoctorInventoryApproval,
      'foodDetailsPolicy': _foodDetailsPolicy,
      'dasterkhwaanFoodDetailsPolicy': _foodDetailsPolicy,
      // Backward-compatible top-level keys
      'morning': dispConfig['morning']!,
      'evening': dispConfig['evening']!,
      'night': dispConfig['night']!,
    };

    _dispensaries = widget.initialDispensaries.isNotEmpty
        ? widget.initialDispensaries.map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList()
        : (defaults['dispensaries'] ?? []).map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList();

    _dasterkhwaans = widget.initialDasterkhwaans.isNotEmpty
        ? widget.initialDasterkhwaans.map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'lunch', 'dinner'])).toList()
        : (defaults['dasterkhwaans'] ?? []).map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'lunch', 'dinner'])).toList();

    _madrassas = widget.initialMadrassas.isNotEmpty
        ? widget.initialMadrassas.map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList()
        : (defaults['madrassas'] ?? []).map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList();

    _schools = widget.initialSchools.isNotEmpty
        ? widget.initialSchools.map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList()
        : (defaults['schools'] ?? []).map((d) => _normalizeFacility(d, defaultSessions: ['morning', 'evening'])).toList();

    _camps = widget.initialCamps.isNotEmpty
        ? widget.initialCamps.map((c) => _normalizeCamp(c)).toList()
        : CampSessionService.getCampsForBranch(widget.branchId, includeClosed: true).map((c) => _normalizeCamp(c)).toList();
  }

  Map<String, dynamic> _normalizeCamp(Map c) {
    final m = Map<String, dynamic>.from(c);
    final rawDepts = m['departments'];
    List<String> depts = [];
    if (rawDepts is List) {
      depts = rawDepts.map((e) => e.toString().toLowerCase().trim()).where((e) => e.isNotEmpty).toList();
    }
    if (depts.isEmpty) {
      depts = ['dispensary'];
    }
    final rawSessions = m['sessions'];
    List<String> sessions = [];
    if (rawSessions is List) {
      sessions = rawSessions.map((e) => e.toString().toLowerCase().trim()).where((e) => e.isNotEmpty).toList();
    }
    if (sessions.isEmpty) {
      sessions = ['morning', 'evening'];
    }
    final rawTimings = m['sessionTimings'];
    Map<String, dynamic> sessionTimings = {};
    if (rawTimings is Map) {
      sessionTimings = Map<String, dynamic>.from(rawTimings);
    }
    final isClosed = m['isClosed'] == true || m['status'] == 'closed' || m['status'] == 'offboarded';

    return {
      'id': (m['id'] ?? '').toString().trim().toLowerCase(),
      'name': (m['name'] ?? m['id'] ?? 'Camp').toString().trim(),
      'departments': depts,
      'sessions': sessions,
      'sessionTimings': sessionTimings,
      'status': isClosed ? 'closed' : 'active',
      'isClosed': isClosed,
      'closedAt': m['closedAt'],
      'closureReason': m['closureReason'] ?? '',
    };
  }

  Map<String, dynamic> _normalizeFacility(Map d, {required List<String> defaultSessions}) {
    final m = Map<String, dynamic>.from(d);
    final rawSessions = m['sessions'];
    List<String> sessions = [];
    if (rawSessions is List) {
      sessions = rawSessions.map((e) => e.toString().toLowerCase().trim()).where((e) => e.isNotEmpty).toList();
    }
    if (sessions.isEmpty) {
      sessions = List<String>.from(defaultSessions);
    }
    final rawTimings = m['sessionTimings'];
    Map<String, dynamic> sessionTimings = {};
    if (rawTimings is Map) {
      sessionTimings = Map<String, dynamic>.from(rawTimings);
    }

    return {
      'id': (m['id'] ?? '').toString(),
      'name': (m['name'] ?? m['id'] ?? '').toString(),
      'sessions': sessions,
      'sessionTimings': sessionTimings,
    };
  }

  @override
  void dispose() {
    _nameController.dispose();
    _campInputCtrl.dispose();
    _dispensaryInputCtrl.dispose();
    _dasterkhwaanInputCtrl.dispose();
    _madrassaInputCtrl.dispose();
    _schoolInputCtrl.dispose();
    super.dispose();
  }

  void _addCamp() {
    final text = _campInputCtrl.text.trim();
    if (text.isEmpty) return;
    final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (_camps.any((c) => c['id'] == id)) {
      AppToast.showSnackBar(context, 
        SnackBar(content: Text('Camp with ID "$id" already exists')),
      );
      return;
    }
    setState(() {
      _camps.add({
        'id': id,
        'name': text,
        'departments': _newCampDepts.isNotEmpty ? List<String>.from(_newCampDepts) : ['dispensary'],
        'sessions': ['morning', 'evening'],
        'sessionTimings': <String, dynamic>{},
        'status': 'active',
        'isClosed': false,
      });
      _campInputCtrl.clear();
    });
  }

  void _toggleCampDept(Map<String, dynamic> camp, String deptKey) {
    setState(() {
      final depts = List<String>.from(camp['departments'] as List? ?? []);
      if (depts.contains(deptKey)) {
        if (depts.length > 1) {
          depts.remove(deptKey);
        } else {
          AppToast.showSnackBar(context, 
            const SnackBar(content: Text('Camp must have at least one active department.')),
          );
        }
      } else {
        depts.add(deptKey);
      }
      camp['departments'] = depts;
    });
  }

  void _toggleCampClose(Map<String, dynamic> camp) {
    setState(() {
      final currentlyClosed = camp['isClosed'] == true;
      camp['isClosed'] = !currentlyClosed;
      camp['status'] = !currentlyClosed ? 'closed' : 'active';
      if (!currentlyClosed) {
        camp['closedAt'] = DateTime.now().toIso8601String();
      } else {
        camp['closedAt'] = null;
        camp['reactivatedAt'] = DateTime.now().toIso8601String();
      }
    });
  }

  void _addDispensary() {
    final text = _dispensaryInputCtrl.text.trim();
    if (text.isEmpty) return;
    final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (_dispensaries.any((d) => d['id'] == id)) return;
    setState(() {
      _dispensaries.add({
        'id': id,
        'name': text,
        'sessions': ['morning', 'evening'],
        'sessionTimings': <String, dynamic>{},
      });
      _dispensaryInputCtrl.clear();
    });
  }

  void _addDasterkhwaan() {
    final text = _dasterkhwaanInputCtrl.text.trim();
    if (text.isEmpty) return;
    final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (_dasterkhwaans.any((d) => d['id'] == id)) return;
    setState(() {
      _dasterkhwaans.add({
        'id': id,
        'name': text,
        'sessions': ['morning', 'lunch', 'dinner'],
        'sessionTimings': <String, dynamic>{},
      });
      _dasterkhwaanInputCtrl.clear();
    });
  }

  void _addMadrassa() {
    final text = _madrassaInputCtrl.text.trim();
    if (text.isEmpty) return;
    final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (_madrassas.any((d) => d['id'] == id)) return;
    setState(() {
      _madrassas.add({
        'id': id,
        'name': text,
        'sessions': ['morning', 'evening'],
        'sessionTimings': <String, dynamic>{},
      });
      _madrassaInputCtrl.clear();
    });
  }

  void _addSchool() {
    final text = _schoolInputCtrl.text.trim();
    if (text.isEmpty) return;
    final id = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (_schools.any((d) => d['id'] == id)) return;
    setState(() {
      _schools.add({
        'id': id,
        'name': text,
        'sessions': ['morning'],
        'sessionTimings': <String, dynamic>{},
      });
      _schoolInputCtrl.clear();
    });
  }

  void _toggleSession(Map<String, dynamic> facility, String sessionKey) {
    setState(() {
      final sessions = List<String>.from(facility['sessions'] as List);
      if (sessions.contains(sessionKey)) {
        if (sessions.length > 1) {
          sessions.remove(sessionKey);
        }
      } else {
        sessions.add(sessionKey);
      }
      facility['sessions'] = sessions;
    });
  }

  String _formatTimeStr(String? timeStr) {
    if (timeStr == null || timeStr.isEmpty) return '--:--';
    final parts = timeStr.split(':');
    if (parts.length >= 2) {
      int h = int.tryParse(parts[0]) ?? 0;
      int m = int.tryParse(parts[1]) ?? 0;
      final period = h >= 12 ? 'PM' : 'AM';
      final displayH = h == 0 ? 12 : (h > 12 ? h - 12 : h);
      final displayM = m.toString().padLeft(2, '0');
      return '$displayH:$displayM $period';
    }
    return timeStr;
  }

  Future<void> _pickDeptTime(BuildContext context, String deptKey, String sessionKey, String timeKey) async {
    final deptMap = _sessionsConfig[deptKey] as Map<String, dynamic>? ?? {};
    final sessMap = deptMap[sessionKey] as Map<String, dynamic>? ?? {};
    final currentStr = sessMap[timeKey]?.toString() ?? (timeKey == 'openTime' ? '08:00' : '14:00');
    final parts = currentStr.split(':');
    final initial = TimeOfDay(
      hour: parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 8) : 8,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );

    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
    );

    if (picked != null) {
      final hh = picked.hour.toString().padLeft(2, '0');
      final mm = picked.minute.toString().padLeft(2, '0');
      setState(() {
        if (_sessionsConfig[deptKey] is Map) {
          final sMap = (_sessionsConfig[deptKey] as Map)[sessionKey];
          if (sMap is Map) {
            sMap[timeKey] = '$hh:$mm';
          }
          if (deptKey == 'dasterkhwaan' && (sessionKey == 'evening' || sessionKey == 'dinner')) {
            final otherKey = sessionKey == 'evening' ? 'dinner' : 'evening';
            final otherMap = (_sessionsConfig['dasterkhwaan'] as Map)[otherKey];
            if (otherMap is Map) {
              otherMap[timeKey] = '$hh:$mm';
            }
          }
        }
        // Mirror to top-level if dispensary
        if (deptKey == 'dispensary') {
          if (_sessionsConfig[sessionKey] is Map) {
            (_sessionsConfig[sessionKey] as Map)[timeKey] = '$hh:$mm';
          }
        }
      });
    }
  }

  Future<void> _pickFacilityCustomTime(
    BuildContext context,
    Map<String, dynamic> facility,
    String sessionKey,
    String timeKey,
    String fallbackTime,
  ) async {
    final timings = facility['sessionTimings'] as Map<String, dynamic>? ?? {};
    final sessTiming = timings[sessionKey] as Map<String, dynamic>? ?? {};
    final currentStr = sessTiming[timeKey]?.toString() ?? fallbackTime;
    final parts = currentStr.split(':');
    final initial = TimeOfDay(
      hour: parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 8) : 8,
      minute: parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0,
    );

    final picked = await showTimePicker(
      context: context,
      initialTime: initial,
    );

    if (picked != null) {
      final hh = picked.hour.toString().padLeft(2, '0');
      final mm = picked.minute.toString().padLeft(2, '0');
      setState(() {
        if (facility['sessionTimings'] is! Map) {
          facility['sessionTimings'] = <String, dynamic>{};
        }
        final fTimings = facility['sessionTimings'] as Map<String, dynamic>;
        if (fTimings[sessionKey] is! Map) {
          fTimings[sessionKey] = <String, dynamic>{};
        }
        (fTimings[sessionKey] as Map<String, dynamic>)[timeKey] = '$hh:$mm';
      });
    }
  }

  Future<void> _saveBranchData() async {
    final newName = _nameController.text.trim();
    if (newName.isEmpty) {
      AppToast.showSnackBar(context, 
        const SnackBar(content: Text('Branch Name cannot be empty')),
      );
      return;
    }

    setState(() => _isSaving = true);

    try {
      if (_sessionsConfig['dispensary'] is Map) {
        (_sessionsConfig['dispensary'] as Map)['allowVitalsToken'] = _allowVitalsToken;
        (_sessionsConfig['dispensary'] as Map)['allowDoctorInventoryApproval'] = _allowDoctorInventoryApproval;
      }
      _sessionsConfig['allowVitalsToken'] = _allowVitalsToken;
      _sessionsConfig['allowDoctorInventoryApproval'] = _allowDoctorInventoryApproval;

      if (_sessionsConfig['dasterkhwaan'] is Map) {
        (_sessionsConfig['dasterkhwaan'] as Map)['foodDetailsPolicy'] = _foodDetailsPolicy;
        (_sessionsConfig['dasterkhwaan'] as Map)['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;
      }
      _sessionsConfig['foodDetailsPolicy'] = _foodDetailsPolicy;
      _sessionsConfig['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;

      final isNazra = _madrassaProgramMode == 'nazra_only';
      final effectiveMadrassaFees = isNazra ? false : _madrassaFeeEnabled;

      if (_sessionsConfig['madrassa'] is Map) {
        (_sessionsConfig['madrassa'] as Map)['enableFees'] = effectiveMadrassaFees;
        (_sessionsConfig['madrassa'] as Map)['isNazraOnly'] = isNazra;
        (_sessionsConfig['madrassa'] as Map)['madrassaProgramMode'] = _madrassaProgramMode;
        (_sessionsConfig['madrassa'] as Map)['madrassaMode'] = _madrassaProgramMode;
      }
      _sessionsConfig['madrassaFeeEnabled'] = effectiveMadrassaFees;
      _sessionsConfig['madrassaNazraOnly'] = isNazra;
      _sessionsConfig['isNazraOnly'] = isNazra;
      _sessionsConfig['madrassaProgramMode'] = _madrassaProgramMode;
      _sessionsConfig['madrassaMode'] = _madrassaProgramMode;

      final docData = <String, dynamic>{
        'name': newName,
        'sessionsConfig': _sessionsConfig,
        'foodDetailsPolicy': _foodDetailsPolicy,
        'dasterkhwaanFoodDetailsPolicy': _foodDetailsPolicy,
        'madrassaFeeEnabled': effectiveMadrassaFees,
        'madrassaProgramMode': _madrassaProgramMode,
        'madrassaMode': _madrassaProgramMode,
        'madrassaNazraOnly': isNazra,
        'isNazraOnly': isNazra,
        'allowVitalsToken': _allowVitalsToken,
        'allowDoctorInventoryApproval': _allowDoctorInventoryApproval,
        'dispensaries': _dispensaries,
        'dasterkhwaans': _dasterkhwaans,
        'madrassas': _madrassas,
        'schools': _schools,
        'camps': _camps,
        'campsCount': _camps.length,
        'dispensariesCount': _dispensaries.length,
        'dasterkhwaansCount': _dasterkhwaans.length,
        'madrassasCount': _madrassas.length,
        'schoolsCount': _schools.length,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      // 1. Local Hive Box Update FIRST (0ms, immediate response, never hangs)
      final localPayload = Map<String, dynamic>.from(docData);
      localPayload['id'] = widget.branchId;
      localPayload['updatedAt'] = DateTime.now().toIso8601String();

      if (Hive.isBoxOpen('local_branches')) {
        final box = Hive.box('local_branches');
        await box.put('branch:${widget.branchId}', localPayload);
        await box.put(widget.branchId, localPayload);
      }
      unawaited(LocalStorageService.setDasterkhwaanFoodDetailsPolicy(widget.branchId, _foodDetailsPolicy));

      // 2. Cloud Firestore Update with strict 3-second timeout (never blocks modal close)
      try {
        await Future.wait([
          FirebaseFirestore.instance
              .collection('branches')
              .doc(widget.branchId)
              .set(docData, SetOptions(merge: true)),
          FirebaseFirestore.instance
              .collection('branches')
              .doc(widget.branchId)
              .collection('madrassa_config')
              .doc('current')
              .set({
                'enableFees': effectiveMadrassaFees,
                'isNazraOnly': isNazra,
                'madrassaProgramMode': _madrassaProgramMode,
                'madrassaMode': _madrassaProgramMode,
                'updatedAt': FieldValue.serverTimestamp(),
              }, SetOptions(merge: true)),
        ]).timeout(const Duration(seconds: 3));
      } catch (cloudErr) {
        debugPrint('[BranchFacilityEditor] Background network save note: $cloudErr');
      }

      // 3. Enqueue local sync queue so changes persist across all platforms reliably
      try {
        await LocalStorageService.enqueueSync({
          'type': 'update_branch',
          'collection': 'branches',
          'docId': widget.branchId,
          'branchId': widget.branchId,
          'data': docData,
          'timestamp': DateTime.now().toIso8601String(),
        });
      } catch (_) {}

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(content: Text('Failed to update branch: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  // ── Look (Office ERP, 2026-12-02) ──────────────────────────────────────────
  // Dialog on the offboard_dialog shell; each department is one dense bordered
  // group. Colours from the theme only (context.comfort). Every control and
  // handler below is the same as before; only the look changed.

  static const _sessionKeysDisp = [
    {'key': 'morning', 'label': 'Morning', 'icon': Icons.wb_sunny_rounded},
    {'key': 'evening', 'label': 'Evening', 'icon': Icons.nights_stay_rounded},
    {'key': 'night',   'label': 'Night',   'icon': Icons.dark_mode_rounded},
  ];

  /// A titled, bordered group (header strip + body).
  Widget _group({
    required String title,
    String? subtitle,
    IconData? icon,
    List<Widget> trailing = const [],
    required List<Widget> children,
  }) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: c.surfaceSunken,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (icon != null) ...[
                  Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 18, color: c.textSecondary)),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: GText.body2Bold(c.textPrimary)),
                      if (subtitle != null) Text(subtitle, style: GText.caption(c.textMuted)),
                    ],
                  ),
                ),
                ...trailing,
              ],
            ),
          ),
          Divider(height: 1, color: c.border),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
          ),
        ],
      ),
    );
  }

  /// Small caps label inside a group.
  Widget _label(String text) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(text.toUpperCase(), style: GText.overline(c.textMuted)),
    );
  }

  /// Bordered list: rows split by hairlines.
  Widget _rows(List<Widget> rows) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, r) in rows.indexed)
            DecoratedBox(
              decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
              child: r,
            ),
        ],
      ),
    );
  }

  Widget _pill(String text, Color tone) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
      child: Text(text, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600, fontSize: 10.5)),
    );
  }

  /// A policy row: icon, title + state pill, description, switch.
  Widget _switchRow({
    required IconData icon,
    required String title,
    required String state,
    required Color stateTone,
    required String description,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(icon, size: 18, color: c.textSecondary)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(title, style: GText.body2Bold(c.textPrimary)),
                    _pill(state, stateTone),
                  ],
                ),
                const SizedBox(height: 2),
                Text(description, style: GText.caption(c.textSecondary)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  /// One option of a single-choice list (radio look).
  Widget _choiceRow({
    required bool selected,
    required IconData icon,
    required String title,
    required String urdu,
    required String badge,
    required String description,
    required VoidCallback onTap,
    Widget? trailing,
  }) {
    final c = context.comfort;
    return Material(
      color: selected ? c.brandSoft : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                selected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                color: selected ? c.brand : c.textMuted,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Icon(icon, size: 15, color: c.textSecondary),
                        Text(title, style: GText.body2Bold(c.textPrimary)),
                        Text('($urdu)', style: GText.caption(c.textSecondary)),
                        _pill(badge, selected ? c.brand : c.textMuted),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(description, style: GText.caption(c.textSecondary)),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }

  /// Quiet selectable chip (sessions, departments).
  Widget _toggleChip({required Widget label, required bool selected, required ValueChanged<bool> onSelected}) {
    final c = context.comfort;
    return FilterChip(
      label: label,
      selected: selected,
      showCheckmark: true,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      selectedColor: c.brandSoft,
      checkmarkColor: c.brand,
      backgroundColor: c.surface,
      labelStyle: GText.caption(selected ? c.brandStrong : c.textSecondary)
          .copyWith(fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: selected ? c.brand : c.border),
      onSelected: onSelected,
    );
  }

  /// Small bordered "Open: 8:00 AM" button.
  Widget _timeButton(String text, VoidCallback onTap) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(text, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(width: 4),
            Icon(Icons.edit_calendar_rounded, size: 12, color: c.textMuted),
          ],
        ),
      ),
    );
  }

  /// Text field + add button on one line.
  Widget _addLine({
    required TextEditingController ctrl,
    required String hint,
    required VoidCallback onAdd,
    required String buttonLabel,
    required IconData buttonIcon,
  }) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: ctrl,
            style: GText.body2(context.comfort.textPrimary),
            decoration: InputDecoration(isDense: true, hintText: hint),
            onSubmitted: (_) => onAdd(),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: onAdd,
          icon: Icon(buttonIcon, size: 16),
          label: Text(buttonLabel),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 920),
        child: Column(
          children: [
            // Header
            Container(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 14),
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
                      color: c.brand.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(GIcons.branch, color: c.brand, size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Branch Facilities & Operational Schedules', style: GText.h3(c.textPrimary)),
                        const SizedBox(height: 2),
                        Text(
                          'Configure separate operational timings, shift windows & facilities for ${widget.currentBranchName} (${widget.branchId})',
                          style: GText.caption(c.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: Icon(GIcons.close, color: c.textSecondary),
                  ),
                ],
              ),
            ),

            // Form Body
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Branch Name
                    TextField(
                      controller: _nameController,
                      style: GText.body2(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Branch Name',
                        prefixIcon: Icon(GIcons.branch, size: 18),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ── Section 0: Camps & Field Sub-Locations ──
                    _buildCampsCard(),
                    const SizedBox(height: 16),

                    // ── Section 1: Dispensary Camps & Separate Shift Timings ──
                    _buildFacilityCard(
                      deptKey: 'dispensary',
                      title: 'Dispensary Camps / Desks (${_dispensaries.length})',
                      subtitle: 'Medical clinical consultations, patient registration & medicine dispensing',
                      icon: GIcons.dispensary,
                      ctrl: _dispensaryInputCtrl,
                      hint: 'e.g. Saddar Dispensary, Haji Camp',
                      onAdd: _addDispensary,
                      items: _dispensaries,
                      sessionOptions: _sessionKeysDisp,
                      onDelete: (id) => setState(() => _dispensaries.removeWhere((i) => i['id'] == id)),
                    ),
                    const SizedBox(height: 16),

                    // ── Section 2: Dasterkhwaan Meal Desks & Separate Shift Timings ──
                    _buildFacilityCard(
                      deptKey: 'dasterkhwaan',
                      title: 'Dasterkhwaan Meal Units & Desks (${_dasterkhwaans.length})',
                      subtitle: 'Kitchen food distribution, breakfast, lunch, dinner & special meal shifts',
                      icon: GIcons.food,
                      ctrl: _dasterkhwaanInputCtrl,
                      hint: 'e.g. Unit 1 - Main Dasterkhwaan, Camp 2 Desks',
                      onAdd: _addDasterkhwaan,
                      items: _dasterkhwaans,
                      sessionOptions: const [
                        {'key': 'evening', 'label': 'Evening / Dinner (شام)', 'icon': Icons.wb_sunny_rounded},
                        {'key': 'night',   'label': 'Night / Sehri (رات)',     'icon': Icons.dark_mode_rounded},
                        {'key': 'morning', 'label': 'Morning / Breakfast',     'icon': Icons.free_breakfast_rounded},
                        {'key': 'lunch',   'label': 'Lunch / Afternoon',       'icon': Icons.lunch_dining_rounded},
                      ],
                      onDelete: (id) => setState(() => _dasterkhwaans.removeWhere((i) => i['id'] == id)),
                    ),
                    const SizedBox(height: 16),

                    // ── Section 3: Madrassa Campuses & Separate Shift Timings ──
                    _buildFacilityCard(
                      deptKey: 'madrassa',
                      title: 'Madrassa Campuses (${_madrassas.length})',
                      subtitle: 'Quranic education, student attendance, Hifz & Nazra classes',
                      icon: GIcons.quran,
                      ctrl: _madrassaInputCtrl,
                      hint: 'e.g. Main Madrassa, Hifz Section',
                      onAdd: _addMadrassa,
                      items: _madrassas,
                      sessionOptions: const [
                        {'key': 'morning', 'label': 'Morning / Day', 'icon': Icons.wb_sunny_rounded},
                        {'key': 'evening', 'label': 'Evening',       'icon': Icons.nights_stay_rounded},
                        {'key': 'night',   'label': 'Night',         'icon': Icons.dark_mode_rounded},
                      ],
                      onDelete: (id) => setState(() => _madrassas.removeWhere((i) => i['id'] == id)),
                    ),
                    const SizedBox(height: 16),

                    // ── Section 4: School Wings & Separate Shift Timings ──
                    _buildFacilityCard(
                      deptKey: 'school',
                      title: 'School Wings / Campus (${_schools.length})',
                      subtitle: 'Taleem-wa-Tarbiyat academic classes, faculty & student schedules',
                      icon: GIcons.student,
                      ctrl: _schoolInputCtrl,
                      hint: 'e.g. Primary Wing, Girls Section',
                      onAdd: _addSchool,
                      items: _schools,
                      sessionOptions: const [
                        {'key': 'morning', 'label': 'Morning / Day Shift',        'icon': Icons.wb_sunny_rounded},
                        {'key': 'evening', 'label': 'Evening / Afternoon Shift',  'icon': Icons.nights_stay_rounded},
                        {'key': 'night',   'label': 'Night Shift',                'icon': Icons.dark_mode_rounded},
                      ],
                      onDelete: (id) => setState(() => _schools.removeWhere((i) => i['id'] == id)),
                    ),
                  ],
                ),
              ),
            ),

            // Footer Actions
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: c.border)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _isSaving ? null : _saveBranchData,
                    icon: _isSaving
                        ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                        : const Icon(GIcons.checkCircle, size: 18),
                    label: Text(_isSaving ? 'Saving Configurations...' : 'Save & Sync All Schedules'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFacilityCard({
    required String deptKey,
    required String title,
    required String subtitle,
    required IconData icon,
    required TextEditingController ctrl,
    required String hint,
    required VoidCallback onAdd,
    required List<Map<String, dynamic>> items,
    required List<Map<String, dynamic>> sessionOptions,
    required Function(String id) onDelete,
  }) {
    final c = context.comfort;
    final deptConf = _sessionsConfig[deptKey] as Map<String, dynamic>? ?? {};

    return _group(
      title: title,
      subtitle: subtitle,
      icon: icon,
      children: [
        // ── Department Dedicated Shift Timings & Allowance Panel ──
        _label('Operational Hours & Shift Timings · Department Specific'),
        _rows([
          for (final opt in sessionOptions)
            Builder(builder: (_) {
              final sKey = opt['key'] as String;
              final sLabel = opt['label'] as String;
              final sIcon = opt['icon'] as IconData? ?? Icons.schedule_rounded;

              final sConf = deptConf[sKey] as Map<String, dynamic>? ?? {
                'enabled': sKey != 'night',
                'openTime': '08:00',
                'closeTime': '14:00',
              };
              final isEnabled = sConf['enabled'] == true;
              final openTime = sConf['openTime']?.toString() ?? '08:00';
              final closeTime = sConf['closeTime']?.toString() ?? '14:00';

              return Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 8, 4),
                child: Row(
                  children: [
                    Icon(sIcon, size: 16, color: isEnabled ? c.textSecondary : c.textMuted),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: Text(sLabel, style: GText.body2(isEnabled ? c.textPrimary : c.textMuted)),
                    ),

                    // Allowed Switch
                    Transform.scale(
                      scale: 0.75,
                      child: Switch(
                        value: isEnabled,
                        onChanged: (val) {
                          setState(() {
                            if (deptConf[sKey] is! Map) {
                              deptConf[sKey] = <String, dynamic>{};
                            }
                            (deptConf[sKey] as Map)['enabled'] = val;
                            if (deptKey == 'dispensary') {
                              if (_sessionsConfig[sKey] is Map) {
                                (_sessionsConfig[sKey] as Map)['enabled'] = val;
                              }
                            }
                          });
                        },
                      ),
                    ),

                    if (isEnabled) ...[
                      const SizedBox(width: 8),
                      // Open Time Picker
                      _timeButton('Open: ${_formatTimeStr(openTime)}', () => _pickDeptTime(context, deptKey, sKey, 'openTime')),
                      const SizedBox(width: 6),
                      Text('-', style: GText.caption(c.textMuted)),
                      const SizedBox(width: 6),
                      // Close Time Picker
                      _timeButton('Close: ${_formatTimeStr(closeTime)}', () => _pickDeptTime(context, deptKey, sKey, 'closeTime')),
                    ] else ...[
                      const SizedBox(width: 12),
                      _pill('DISALLOWED / CLOSED', c.danger),
                    ],
                  ],
                ),
              );
            }),
        ]),

        if (deptKey == 'dispensary') ...[
          const SizedBox(height: 12),
          _label('Policies'),
          _rows([
            _buildVitalsTokenToggle(),
            _buildDoctorInventoryApprovalToggle(),
          ]),
        ],

        if (deptKey == 'dasterkhwaan') ...[
          const SizedBox(height: 12),
          _buildDasterkhwaanFoodDetailsPolicySelector(),
        ],

        if (deptKey == 'madrassa') ...[
          const SizedBox(height: 12),
          _buildMadrassaSessionPresets(deptConf: deptConf),
          const SizedBox(height: 12),
          _buildMadrassaProgramModeSelector(),
          const SizedBox(height: 12),
          _rows([_buildMadrassaMoneyFactorToggle()]),
        ],

        const SizedBox(height: 12),

        // ── Registered Facility Desks & Individual Schedule Overrides ──
        _label('Registered Units & Sub-Facility Desks'),
        _addLine(ctrl: ctrl, hint: hint, onAdd: onAdd, buttonLabel: 'Add Desk/Unit', buttonIcon: GIcons.add),
        const SizedBox(height: 8),

        // Facility Items List
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'No units or desks registered for this department yet.',
              style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic),
            ),
          )
        else
          _rows([
            for (final facility in items)
              Builder(builder: (_) {
                final id = facility['id']?.toString() ?? '';
                final name = facility['name']?.toString() ?? id;
                final activeSessions = (facility['sessions'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];
                final customTimings = facility['sessionTimings'] as Map<String, dynamic>? ?? {};

                return Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(child: Text(name, style: GText.body2Bold(c.textPrimary))),
                          const SizedBox(width: 8),
                          Text('ID: $id', style: GText.caption(c.textMuted)),
                          const Spacer(),
                          IconButton(
                            icon: Icon(GIcons.delete, color: c.danger, size: 18),
                            tooltip: 'Remove unit',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => onDelete(id),
                          ),
                        ],
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text('Active Sessions: ', style: GText.caption(c.textMuted)),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: sessionOptions.map((opt) {
                                final sKey = opt['key'] as String;
                                final sLabel = opt['label'] as String;
                                final isSelected = activeSessions.contains(sKey);

                                // Effective timing for this session
                                final deptSessConf = deptConf[sKey] as Map<String, dynamic>? ?? {};
                                final defaultOpen = deptSessConf['openTime']?.toString() ?? '08:00';
                                final defaultClose = deptSessConf['closeTime']?.toString() ?? '14:00';

                                final customSess = customTimings[sKey] as Map<String, dynamic>? ?? {};
                                final effOpen = customSess['openTime']?.toString() ?? defaultOpen;
                                final effClose = customSess['closeTime']?.toString() ?? defaultClose;

                                return _toggleChip(
                                  selected: isSelected,
                                  onSelected: (_) => _toggleSession(facility, sKey),
                                  label: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(sLabel),
                                      if (isSelected) ...[
                                        const SizedBox(width: 6),
                                        InkWell(
                                          onTap: () async {
                                            await _pickFacilityCustomTime(context, facility, sKey, 'openTime', defaultOpen);
                                            if (mounted) {
                                              await _pickFacilityCustomTime(context, facility, sKey, 'closeTime', defaultClose);
                                            }
                                          },
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                '${_formatTimeStr(effOpen)} - ${_formatTimeStr(effClose)}',
                                                style: GText.caption(c.textSecondary).copyWith(fontSize: 10, fontWeight: FontWeight.w600),
                                              ),
                                              const SizedBox(width: 3),
                                              Icon(GIcons.edit, size: 10, color: c.textSecondary),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ]),
      ],
    );
  }

  Widget _buildVitalsTokenToggle() {
    final c = context.comfort;
    return _switchRow(
      icon: _allowVitalsToken ? Icons.monitor_heart : Icons.heart_broken_rounded,
      title: 'Dual Token Feasibility (Vitals + Doctor)',
      state: _allowVitalsToken ? 'DUAL TOKEN ALLOWED' : 'SINGLE TOKEN ONLY',
      stateTone: _allowVitalsToken ? c.success : c.danger,
      description: _allowVitalsToken
          ? 'Dual Token Allowed: Receptionist can issue both Vitals-Only and Regular Consultation tokens for the same patient in one day.'
          : 'Single Token Only: Strict limit of 1 token per patient per day. Once any token is issued today, no further tokens can be issued without Doctor approval.',
      value: _allowVitalsToken,
      onChanged: (val) {
        setState(() {
          _allowVitalsToken = val;
          if (_sessionsConfig['dispensary'] is Map) {
            (_sessionsConfig['dispensary'] as Map)['allowVitalsToken'] = val;
          }
          _sessionsConfig['allowVitalsToken'] = val;
        });
      },
    );
  }

  Widget _buildDoctorInventoryApprovalToggle() {
    final c = context.comfort;
    return _switchRow(
      icon: _allowDoctorInventoryApproval ? Icons.approval_rounded : Icons.lock_outline_rounded,
      title: 'Doctor Medicine & Request Approvals',
      state: _allowDoctorInventoryApproval ? 'ENABLED' : 'DISABLED',
      stateTone: _allowDoctorInventoryApproval ? c.success : c.textMuted,
      description: _allowDoctorInventoryApproval
          ? 'Doctor panel includes full medicine inventory access and supervisor-level request approval powers (medicine restock, add medicine, stock edits).'
          : 'Doctor panel is restricted to clinical consultation and prescriptions only.',
      value: _allowDoctorInventoryApproval,
      onChanged: (val) {
        setState(() {
          _allowDoctorInventoryApproval = val;
          if (_sessionsConfig['dispensary'] is Map) {
            (_sessionsConfig['dispensary'] as Map)['allowDoctorInventoryApproval'] = val;
          }
          _sessionsConfig['allowDoctorInventoryApproval'] = val;
        });
      },
    );
  }

  Widget _buildDasterkhwaanFoodDetailsPolicySelector() {
    final policies = [
      {
        'key': LocalStorageService.dasterkhwaanFoodDetailsPolicyDisabled,
        'title': 'Disabled (Default)',
        'urdu': 'بند ہے (عام حالت)',
        'desc': 'Food details logging is turned off. Staff cannot log cooked/procured food details.',
        'badge': 'DISABLED',
        'icon': Icons.block_rounded,
      },
      {
        'key': LocalStorageService.dasterkhwaanFoodDetailsPolicyOfficeBoy,
        'title': 'Office Boy Only',
        'urdu': 'صرف آفس بوائے',
        'desc': 'Allows the branch Office Boy to record cooked and hotel food procurement entries.',
        'badge': 'OFFICE BOY',
        'icon': Icons.badge_rounded,
      },
      {
        'key': LocalStorageService.dasterkhwaanFoodDetailsPolicyKitchen,
        'title': 'Kitchen User Only',
        'urdu': 'صرف کچن عملہ',
        'desc': 'Allows kitchen staff to record cooking sessions and outside food entries.',
        'badge': 'KITCHEN',
        'icon': Icons.restaurant_rounded,
      },
      {
        'key': LocalStorageService.dasterkhwaanFoodDetailsPolicyBoth,
        'title': 'Both (Office Boy & Kitchen)',
        'urdu': 'آفس بوائے اور کچن دونوں',
        'desc': 'Both Office Boy and Kitchen personnel are authorized to log food details.',
        'badge': 'BOTH AUTHORIZED',
        'icon': Icons.groups_rounded,
      },
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _label('Food Details Logging Permission (کھانے کی تفصیلات کا اندراج)'),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            'Determine who can record meal cooking & outside food details. Disabled by default.',
            style: GText.caption(context.comfort.textSecondary),
          ),
        ),
        _rows([
          for (final p in policies)
            _choiceRow(
              selected: _foodDetailsPolicy == p['key'],
              icon: p['icon'] as IconData,
              title: p['title'] as String,
              urdu: p['urdu'] as String,
              badge: p['badge'] as String,
              description: p['desc'] as String,
              onTap: () {
                setState(() {
                  _foodDetailsPolicy = p['key'] as String;
                  if (_sessionsConfig['dasterkhwaan'] is Map) {
                    (_sessionsConfig['dasterkhwaan'] as Map)['foodDetailsPolicy'] = _foodDetailsPolicy;
                    (_sessionsConfig['dasterkhwaan'] as Map)['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;
                  }
                  _sessionsConfig['foodDetailsPolicy'] = _foodDetailsPolicy;
                  _sessionsConfig['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;
                });
              },
            ),
        ]),
      ],
    );
  }

  Widget _buildMadrassaSessionPresets({
    required Map<String, dynamic> deptConf,
  }) {
    final c = context.comfort;
    final mornEnabled = (deptConf['morning'] as Map?)?['enabled'] == true;
    final eveEnabled  = (deptConf['evening'] as Map?)?['enabled'] == true;
    final nightEnabled = (deptConf['night'] as Map?)?['enabled'] == true;

    final int activeCount = (mornEnabled ? 1 : 0) + (eveEnabled ? 1 : 0) + (nightEnabled ? 1 : 0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: _label('Madrassa Shift / Session Presets (شعبہ حفظ و ناظرہ کے اوقات)')),
            Padding(padding: const EdgeInsets.only(bottom: 6), child: _pill('$activeCount Active Shifts', c.textSecondary)),
          ],
        ),
        Text(
          'Quickly configure whether this Madrassa operates on 1, 2, or 3 shifts daily. Teachers and students are assigned to these operational sessions.',
          style: GText.caption(c.textSecondary),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            // 1 Session
            _sessionPresetButton(
              label: '1 Session (Morning Only)',
              urduLabel: 'صرف صبح کا سیشن',
              isSelected: mornEnabled && !eveEnabled && !nightEnabled,
              onTap: () {
                setState(() {
                  if (deptConf['morning'] is Map) (deptConf['morning'] as Map)['enabled'] = true;
                  if (deptConf['evening'] is Map) (deptConf['evening'] as Map)['enabled'] = false;
                  if (deptConf['night'] is Map) (deptConf['night'] as Map)['enabled'] = false;
                });
              },
            ),
            // 2 Sessions
            _sessionPresetButton(
              label: '2 Sessions (Morning + Evening)',
              urduLabel: 'صبح اور شام سیشن',
              isSelected: mornEnabled && eveEnabled && !nightEnabled,
              onTap: () {
                setState(() {
                  if (deptConf['morning'] is Map) (deptConf['morning'] as Map)['enabled'] = true;
                  if (deptConf['evening'] is Map) (deptConf['evening'] as Map)['enabled'] = true;
                  if (deptConf['night'] is Map) (deptConf['night'] as Map)['enabled'] = false;
                });
              },
            ),
            // 3 Sessions
            _sessionPresetButton(
              label: '3 Sessions (Morning + Evening + Night)',
              urduLabel: 'صبح، شام اور رات (تین سیشن)',
              isSelected: mornEnabled && eveEnabled && nightEnabled,
              onTap: () {
                setState(() {
                  if (deptConf['morning'] is Map) (deptConf['morning'] as Map)['enabled'] = true;
                  if (deptConf['evening'] is Map) (deptConf['evening'] as Map)['enabled'] = true;
                  if (deptConf['night'] is Map) (deptConf['night'] as Map)['enabled'] = true;
                });
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _sessionPresetButton({
    required String label,
    required String urduLabel,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: isSelected ? c.brand : c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isSelected ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
              size: 14,
              color: isSelected ? c.brand : c.textMuted,
            ),
            const SizedBox(width: 6),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: GText.caption(isSelected ? c.brandStrong : c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
                Text(urduLabel, style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMadrassaProgramModeSelector() {
    final modes = [
      {
        'key': 'both',
        'title': 'Both Hifz & Nazra',
        'urdu': 'حفظ اور ناظرہ دونوں',
        'desc': 'Offers both programs. In student enrollment, teachers/admins select whether each student fits into Hifz or Nazra.',
        'badge': 'BOTH AVAILABLE',
        'icon': Icons.auto_stories_rounded,
      },
      {
        'key': 'hifz_only',
        'title': 'Hifz Only Campus',
        'urdu': 'صرف حفظ قرآن کیمپس',
        'desc': 'Dedicated Quran memorization. All enrolled students are set to Hifz with Sabak, Sabqi, and Manzil progression.',
        'badge': 'HIFZ ONLY',
        'icon': Icons.mosque_rounded,
      },
      {
        'key': 'nazra_only',
        'title': 'Nazra Only Campus',
        'urdu': 'صرف ناظرہ قرآن کیمپس',
        'desc': 'Dedicated Nazra reading. All students are enrolled into Nazra (Sabak & Attendance only). 100% Free / No fees.',
        'badge': 'NAZRA ONLY',
        'icon': Icons.menu_book_rounded,
      },
    ];

    void selectMode(String modeKey) {
      setState(() {
        _madrassaProgramMode = modeKey;
        _madrassaNazraOnly = (modeKey == 'nazra_only');
        if (modeKey == 'nazra_only') {
          _madrassaFeeEnabled = false;
          if (_sessionsConfig['madrassa'] is Map) {
            (_sessionsConfig['madrassa'] as Map)['enableFees'] = false;
          }
          _sessionsConfig['madrassaFeeEnabled'] = false;
        }
        if (_sessionsConfig['madrassa'] is Map) {
          (_sessionsConfig['madrassa'] as Map)['isNazraOnly'] = _madrassaNazraOnly;
          (_sessionsConfig['madrassa'] as Map)['madrassaProgramMode'] = _madrassaProgramMode;
          (_sessionsConfig['madrassa'] as Map)['madrassaMode'] = _madrassaProgramMode;
        }
        _sessionsConfig['madrassaNazraOnly'] = _madrassaNazraOnly;
        _sessionsConfig['isNazraOnly'] = _madrassaNazraOnly;
        _sessionsConfig['madrassaProgramMode'] = _madrassaProgramMode;
        _sessionsConfig['madrassaMode'] = _madrassaProgramMode;
      });
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _label('Madrassa Educational Programs (تعلیمی پروگرامز)'),
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            'Choose whether this Madrassa offers Both Hifz & Nazra, or specializes in Hifz Only or Nazra Only.',
            style: GText.caption(context.comfort.textSecondary),
          ),
        ),
        _rows([
          for (final m in modes)
            _choiceRow(
              selected: _madrassaProgramMode == m['key'],
              icon: m['icon'] as IconData,
              title: m['title'] as String,
              urdu: m['urdu'] as String,
              badge: m['badge'] as String,
              description: m['desc'] as String,
              onTap: () => selectMode(m['key'] as String),
            ),
        ]),
      ],
    );
  }

  Widget _buildMadrassaMoneyFactorToggle() {
    final c = context.comfort;
    final isLockedByNazra = _madrassaProgramMode == 'nazra_only';

    return _switchRow(
      icon: isLockedByNazra
          ? Icons.money_off_rounded
          : (_madrassaFeeEnabled ? Icons.payments_rounded : Icons.money_off_rounded),
      title: 'Madrassa Financial System & Fees (Money Factor)',
      state: isLockedByNazra
          ? 'FREE / NO FEES (LOCKED BY NAZRA-ONLY)'
          : (_madrassaFeeEnabled ? 'FEES ACTIVE' : 'FREE / NO FEES'),
      stateTone: isLockedByNazra ? c.textMuted : (_madrassaFeeEnabled ? c.success : c.warning),
      description: isLockedByNazra
          ? 'Fees are completely disabled and locked because this campus is set to "Nazra Only". Nazra facilities are 100% Free / Non-Fee.'
          : (_madrassaFeeEnabled
              ? 'Keep money factor active: Student monthly dues, base tuition, fee deduction rewards, and payment cards operate as standard across Parent, Teacher, and Principal screens.'
              : 'Remove money factor: All student fees, monthly dues, discounts, and payment records are completely stopped and hidden across Parent, Teacher, and Principal screens (100% Free / Non-Fee Facility).'),
      value: isLockedByNazra ? false : _madrassaFeeEnabled,
      onChanged: isLockedByNazra
          ? null
          : (val) {
              setState(() {
                _madrassaFeeEnabled = val;
                if (_sessionsConfig['madrassa'] is Map) {
                  (_sessionsConfig['madrassa'] as Map)['enableFees'] = val;
                }
                _sessionsConfig['madrassaFeeEnabled'] = val;
              });
            },
    );
  }

  Widget _buildCampsCard() {
    final c = context.comfort;

    const deptDefinitions = [
      {'key': 'dispensary',   'label': 'Dispensary'},
      {'key': 'dasterkhwaan', 'label': 'Dasterkhwaan'},
      {'key': 'madrassa',     'label': 'Madrassa'},
      {'key': 'school',       'label': 'School'},
    ];

    const sessionOptions = [
      {'key': 'morning', 'label': 'Morning'},
      {'key': 'evening', 'label': 'Evening'},
      {'key': 'night',   'label': 'Night'},
    ];

    return _group(
      title: 'Camps & Field Sub-Locations (${_camps.length})',
      subtitle: 'Manage branch camps, assign operational departments (Dispensary, Dasterkhwaan, Madrassa, School), configure timings, and close/reopen camps just like branches.',
      icon: GIcons.location,
      trailing: [_pill('${_camps.where((c) => c['isClosed'] != true).length} Active', c.success)],
      children: [
        // Add New Camp
        _label('Register New Camp / Sub-Facility'),
        _addLine(
          ctrl: _campInputCtrl,
          hint: 'e.g. Model Town Camp, DHA Medical Center, Kapayya Desk',
          onAdd: _addCamp,
          buttonLabel: 'Add Camp',
          buttonIcon: Icons.add_location_alt_rounded,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Initial Departments: ', style: GText.caption(c.textMuted)),
            ...deptDefinitions.map((d) {
              final key = d['key'] as String;
              final label = d['label'] as String;
              final isSelected = _newCampDepts.contains(key);
              return _toggleChip(
                label: Text(label),
                selected: isSelected,
                onSelected: (val) {
                  setState(() {
                    if (val) {
                      _newCampDepts.add(key);
                    } else if (_newCampDepts.length > 1) {
                      _newCampDepts.remove(key);
                    }
                  });
                },
              );
            }),
          ],
        ),
        const SizedBox(height: 12),

        // Camps List
        if (_camps.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'No camps registered for this branch yet. Add camps above to enable multi-location operations.',
              style: GText.caption(c.textMuted).copyWith(fontStyle: FontStyle.italic),
            ),
          )
        else
          _rows([
            for (final camp in _camps)
              Builder(builder: (_) {
                final id = (camp['id'] ?? '').toString();
                final name = (camp['name'] ?? id).toString();
                final isClosed = camp['isClosed'] == true;
                final depts = List<String>.from(camp['departments'] as List? ?? ['dispensary']);
                final activeSessions = List<String>.from(camp['sessions'] as List? ?? ['morning', 'evening']);
                final customTimings = camp['sessionTimings'] as Map<String, dynamic>? ?? {};

                return Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 4, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Camp Header Row
                      Row(
                        children: [
                          Icon(
                            isClosed ? Icons.location_off_rounded : GIcons.location,
                            color: isClosed ? c.textMuted : c.textSecondary,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              name,
                              style: GText.body2Bold(isClosed ? c.textMuted : c.textPrimary)
                                  .copyWith(decoration: isClosed ? TextDecoration.lineThrough : null),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _pill(isClosed ? 'CLOSED / ARCHIVED' : 'ACTIVE', isClosed ? c.danger : c.success),
                          const SizedBox(width: 8),
                          Text('ID: $id', style: GText.caption(c.textMuted)),
                          const Spacer(),

                          // Close / Reopen Toggle Button
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              foregroundColor: isClosed ? c.success : c.warning,
                            ),
                            onPressed: () => _toggleCampClose(camp),
                            icon: Icon(
                              isClosed ? Icons.published_with_changes_rounded : Icons.archive_rounded,
                              size: 14,
                            ),
                            label: Text(isClosed ? 'Reopen Camp' : 'Close Camp'),
                          ),

                          IconButton(
                            icon: Icon(GIcons.delete, color: c.danger, size: 18),
                            tooltip: 'Remove Camp',
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              setState(() {
                                _camps.removeWhere((c) => c['id'] == id);
                              });
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Included Departments Row
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 120,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text('Active Departments: ', style: GText.caption(c.textMuted)),
                            ),
                          ),
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: deptDefinitions.map((d) {
                                final dKey = d['key'] as String;
                                final dLabel = d['label'] as String;
                                final isSelected = depts.contains(dKey);
                                return _toggleChip(
                                  label: Text(dLabel),
                                  selected: isSelected,
                                  onSelected: (_) => _toggleCampDept(camp, dKey),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),

                      // Active Sessions Row
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 120,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text('Active Shifts: ', style: GText.caption(c.textMuted)),
                            ),
                          ),
                          Expanded(
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: sessionOptions.map((opt) {
                                final sKey = opt['key'] as String;
                                final sLabel = opt['label'] as String;
                                final isSelected = activeSessions.contains(sKey);

                                final customSess = customTimings[sKey] as Map<String, dynamic>? ?? {};
                                final effOpen = customSess['openTime']?.toString() ?? (sKey == 'morning' ? '08:00' : (sKey == 'evening' ? '16:00' : '22:00'));
                                final effClose = customSess['closeTime']?.toString() ?? (sKey == 'morning' ? '14:00' : (sKey == 'evening' ? '22:00' : '04:00'));

                                return _toggleChip(
                                  selected: isSelected,
                                  onSelected: (_) => _toggleSession(camp, sKey),
                                  label: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(sLabel),
                                      if (isSelected) ...[
                                        const SizedBox(width: 5),
                                        InkWell(
                                          onTap: () async {
                                            await _pickFacilityCustomTime(context, camp, sKey, 'openTime', effOpen);
                                            if (mounted) {
                                              await _pickFacilityCustomTime(context, camp, sKey, 'closeTime', effClose);
                                            }
                                          },
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                '${_formatTimeStr(effOpen)} - ${_formatTimeStr(effClose)}',
                                                style: GText.caption(c.textSecondary).copyWith(fontSize: 10, fontWeight: FontWeight.w600),
                                              ),
                                              const SizedBox(width: 2),
                                              Icon(GIcons.edit, size: 9, color: c.textSecondary),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ]),
      ],
    );
  }
}
