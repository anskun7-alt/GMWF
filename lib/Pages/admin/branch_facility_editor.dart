// lib/pages/admin/branch_facility_editor.dart
//
// Layout simplified 2026-12-03 (user: "way too much data like text"): one tab
// per department (Timings · Rules · Units), one short line per setting with the
// detail in a tooltip, saved state in the footer. Office ERP kit + theme tokens
// (context.comfort, GIcons). Settings and what they do are unchanged.

import 'dart:async';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'dart:convert';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;
import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../services/local_storage_service.dart';
import '../../services/camp_session_service.dart';
import '../../widgets/erp/office_erp.dart';
import '../../services/branch_desk_settings.dart';
import '../../services/branch_create_permission.dart';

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
    if (!BranchCreatePermission.canCreate()) {
      AppToast.show(message: BranchCreatePermission.deniedMessage, kind: GToastKind.error);
      return;
    }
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

    final picked = await showGmwfTimePicker(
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

    final picked = await showGmwfTimePicker(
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
        // Dated, so the branch's desks take this value (BranchDeskSettings: newest wins).
        'allowVitalsTokenAt': DateTime.now().toUtc().toIso8601String(),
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
        BranchDeskSettings.revision.value++; // open desk screens re-read the dual-token switch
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

  // ── Look (2026-12-03: simpler) ─────────────────────────────────────────────
  // User: "looks good but way too much data like text". One tab per department,
  // three plain groups in each (Timings · Rules · Units), one short line per
  // setting with the detail in a tooltip, and the saved state always in the
  // footer. Every control and handler is the same as before; only layout,
  // wording and grouping changed. Office ERP kit + theme tokens only.

  int _tab = 0;
  String? _savedSignature;

  static const _sessionsStd = [('morning', 'Morning'), ('evening', 'Evening'), ('night', 'Night')];
  static const _sessionsDast = [
    ('evening', 'Evening / Dinner'),
    ('night', 'Night / Sehri'),
    ('morning', 'Breakfast'),
    ('lunch', 'Lunch'),
  ];

  /// Everything Save writes, as text: differs from the opened copy = not saved yet.
  String _signature() => jsonEncode({
        'name': _nameController.text.trim(),
        'camps': _camps,
        'disp': _dispensaries,
        'dast': _dasterkhwaans,
        'mad': _madrassas,
        'sch': _schools,
        'conf': _sessionsConfig,
      }, toEncodable: (o) => o.toString());

  /// Small-caps group heading.
  Widget _heading(String text, {Widget? trailing}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(top: Gsp.sp4, bottom: Gsp.sp2),
      child: Row(children: [
        Expanded(child: Text(text.toUpperCase(), style: GText.overline(c.textMuted))),
        ?trailing,
      ]),
    );
  }

  /// Bordered list: rows split by hairlines.
  Widget _rows(List<Widget> rows) {
    final c = context.comfort;
    return Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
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

  /// One setting: title, at most one short line, details behind the (i), control on the right.
  Widget _setting({
    required String title,
    String? line,
    String? tip,
    bool muted = false,
    List<Widget> trailing = const [],
    Widget? below,
  }) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, Gsp.sp2, Gsp.sp2, Gsp.sp2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 32),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Flexible(
                          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2(muted ? c.textMuted : c.textPrimary)),
                        ),
                        if (tip != null) ...[
                          const SizedBox(width: Gsp.sp1),
                          Tooltip(message: tip, child: Icon(GIcons.info, size: 14, color: c.textMuted)),
                        ],
                      ]),
                      if (line != null) Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                    ],
                  ),
                ),
                ...trailing,
              ],
            ),
          ),
          if (below != null) Padding(padding: const EdgeInsets.only(top: Gsp.sp2, bottom: Gsp.sp1), child: below),
        ],
      ),
    );
  }

  /// Quiet selectable chip (sessions, departments, single choices).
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

  /// One choice out of a few: (key, label, tooltip).
  Widget _choice({
    required List<(String, String, String)> options,
    required String? value,
    required ValueChanged<String> onChanged,
  }) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final o in options)
          Tooltip(
            message: o.$3,
            child: _toggleChip(label: Text(o.$2), selected: value == o.$1, onSelected: (_) => onChanged(o.$1)),
          ),
      ],
    );
  }

  /// Small bordered time button.
  Widget _timeButton(String text, VoidCallback onTap) {
    final c = context.comfort;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(6), border: Border.all(color: c.border)),
        child: Text(text, style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
      ),
    );
  }

  /// Text field + add button on one line.
  Widget _addLine({
    required TextEditingController ctrl,
    required String hint,
    required VoidCallback onAdd,
    required String buttonLabel,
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
        const SizedBox(width: Gsp.sp2),
        OutlinedButton.icon(onPressed: onAdd, icon: const Icon(GIcons.add, size: 16), label: Text(buttonLabel)),
      ],
    );
  }

  Widget _emptyNote(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Gsp.sp2),
        child: Text(text, style: GText.caption(context.comfort.textMuted)),
      );

  /// Session chips of a unit or camp; a chosen session shows its hours (tap to change).
  Widget _sessionChips({
    required Map<String, dynamic> owner,
    required List<(String, String)> options,
    required (String, String) Function(String sessionKey) defaultHours,
  }) {
    final c = context.comfort;
    final active = (owner['sessions'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];
    final custom = owner['sessionTimings'] as Map<String, dynamic>? ?? {};
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (sKey, sLabel) in options)
          Builder(builder: (_) {
            final isSelected = active.contains(sKey);
            final (defOpen, defClose) = defaultHours(sKey);
            final customSess = custom[sKey] as Map<String, dynamic>? ?? {};
            final effOpen = customSess['openTime']?.toString() ?? defOpen;
            final effClose = customSess['closeTime']?.toString() ?? defClose;
            return _toggleChip(
              selected: isSelected,
              onSelected: (_) => _toggleSession(owner, sKey),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(sLabel),
                  if (isSelected) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: 'Change hours',
                      child: InkWell(
                        onTap: () async {
                          await _pickFacilityCustomTime(context, owner, sKey, 'openTime', defOpen);
                          if (mounted) {
                            await _pickFacilityCustomTime(context, owner, sKey, 'closeTime', defClose);
                          }
                        },
                        child: Text(
                          '${_formatTimeStr(effOpen)} – ${_formatTimeStr(effClose)}',
                          style: GText.caption(c.textSecondary).copyWith(fontSize: 10.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    _savedSignature ??= _signature();
    final dirty = _signature() != _savedSignature;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 820),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header: what this is, for which branch.
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp4, Gsp.sp3, Gsp.sp2, Gsp.sp2),
              child: Row(
                children: [
                  Icon(GIcons.branch, color: c.brand, size: 20),
                  const SizedBox(width: Gsp.sp2),
                  Text('Facilities', style: GText.h3(c.textPrimary)),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 300),
                        child: Tooltip(
                          message: 'Branch name (ID: ${widget.branchId})',
                          child: TextField(
                            controller: _nameController,
                            onChanged: (_) => setState(() {}),
                            style: GText.body2(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
                            decoration: const InputDecoration(isDense: true, hintText: 'Branch name'),
                          ),
                        ),
                      ),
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

            // One tab per department.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
              child: OfficeErpTabs(
                labels: const ['Dispensary', 'Dasterkhwaan', 'Madrassa', 'School', 'Camps'],
                icons: const [GIcons.dispensary, GIcons.food, GIcons.quran, GIcons.student, GIcons.location],
                counts: [_dispensaries.length, _dasterkhwaans.length, _madrassas.length, _schools.length, _camps.length],
                selected: _tab,
                onChanged: (i) => setState(() => _tab = i),
              ),
            ),

            Expanded(
              child: ColoredBox(
                color: c.background,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(Gsp.sp4, 0, Gsp.sp4, Gsp.sp4),
                  child: switch (_tab) {
                    0 => _departmentTab(
                        deptKey: 'dispensary',
                        unitWord: 'dispensary',
                        ctrl: _dispensaryInputCtrl,
                        hint: 'e.g. Saddar Dispensary',
                        onAdd: _addDispensary,
                        items: _dispensaries,
                        sessions: _sessionsStd,
                        onDelete: (id) => setState(() => _dispensaries.removeWhere((i) => i['id'] == id)),
                        rules: [_vitalsTokenRule(), _doctorApprovalRule()],
                      ),
                    1 => _departmentTab(
                        deptKey: 'dasterkhwaan',
                        unitWord: 'unit',
                        ctrl: _dasterkhwaanInputCtrl,
                        hint: 'e.g. Main Dasterkhwaan',
                        onAdd: _addDasterkhwaan,
                        items: _dasterkhwaans,
                        sessions: _sessionsDast,
                        onDelete: (id) => setState(() => _dasterkhwaans.removeWhere((i) => i['id'] == id)),
                        rules: [_foodDetailsRule()],
                      ),
                    2 => _departmentTab(
                        deptKey: 'madrassa',
                        unitWord: 'campus',
                        ctrl: _madrassaInputCtrl,
                        hint: 'e.g. Main Madrassa',
                        onAdd: _addMadrassa,
                        items: _madrassas,
                        sessions: _sessionsStd,
                        onDelete: (id) => setState(() => _madrassas.removeWhere((i) => i['id'] == id)),
                        rules: [_madrassaShiftsRule(), _madrassaProgrammeRule(), _madrassaFeesRule()],
                      ),
                    3 => _departmentTab(
                        deptKey: 'school',
                        unitWord: 'wing',
                        ctrl: _schoolInputCtrl,
                        hint: 'e.g. Primary Wing',
                        onAdd: _addSchool,
                        items: _schools,
                        sessions: _sessionsStd,
                        onDelete: (id) => setState(() => _schools.removeWhere((i) => i['id'] == id)),
                        rules: const [],
                      ),
                    _ => _campsTab(),
                  },
                ),
              ),
            ),

            // Footer: saved state always visible.
            Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
              child: Row(
                children: [
                  Icon(
                    dirty ? GIcons.edit : GIcons.checkCircle,
                    size: 16,
                    color: _isSaving ? c.textMuted : (dirty ? c.warning : c.success),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  Expanded(
                    child: Text(
                      _isSaving ? 'Saving…' : (dirty ? 'Changes not saved yet' : 'Saved'),
                      style: GText.caption(_isSaving ? c.textMuted : (dirty ? c.warning : c.success)).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: _isSaving ? null : () => Navigator.pop(context),
                    child: Text(dirty ? 'Cancel' : 'Close'),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  FilledButton.icon(
                    onPressed: (_isSaving || !dirty) ? null : _saveBranchData,
                    icon: _isSaving
                        ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand))
                        : const Icon(GIcons.save, size: 18),
                    label: const Text('Save'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── A department tab: Timings · Rules · Units ──────────────────────────────

  Widget _departmentTab({
    required String deptKey,
    required String unitWord,
    required TextEditingController ctrl,
    required String hint,
    required VoidCallback onAdd,
    required List<Map<String, dynamic>> items,
    required List<(String, String)> sessions,
    required Function(String id) onDelete,
    required List<Widget> rules,
  }) {
    final c = context.comfort;
    final deptConf = _sessionsConfig[deptKey] as Map<String, dynamic>? ?? {};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading('Timings'),
        _rows([
          for (final (sKey, sLabel) in sessions)
            Builder(builder: (_) {
              final sConf = deptConf[sKey] as Map<String, dynamic>? ?? {
                'enabled': sKey != 'night',
                'openTime': '08:00',
                'closeTime': '14:00',
              };
              final isEnabled = sConf['enabled'] == true;
              final openTime = sConf['openTime']?.toString() ?? '08:00';
              final closeTime = sConf['closeTime']?.toString() ?? '14:00';

              return _setting(
                title: sLabel,
                muted: !isEnabled,
                trailing: [
                  if (isEnabled) ...[
                    _timeButton(_formatTimeStr(openTime), () => _pickDeptTime(context, deptKey, sKey, 'openTime')),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Text('–', style: GText.caption(c.textMuted)),
                    ),
                    _timeButton(_formatTimeStr(closeTime), () => _pickDeptTime(context, deptKey, sKey, 'closeTime')),
                  ] else
                    Text('Closed', style: GText.caption(c.textMuted)),
                  const SizedBox(width: Gsp.sp2),
                  Switch(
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
                ],
              );
            }),
        ]),

        if (rules.isNotEmpty) ...[
          _heading('Rules'),
          _rows(rules),
        ],

        _heading('Units (${items.length})'),
        _addLine(ctrl: ctrl, hint: hint, onAdd: onAdd, buttonLabel: 'Add $unitWord'),
        const SizedBox(height: Gsp.sp2),
        if (items.isEmpty)
          _emptyNote('None yet.')
        else
          _rows([
            for (final facility in items)
              Builder(builder: (_) {
                final id = facility['id']?.toString() ?? '';
                final name = facility['name']?.toString() ?? id;
                return _setting(
                  title: name,
                  tip: 'ID: $id',
                  trailing: [
                    IconButton(
                      icon: Icon(GIcons.delete, color: c.danger, size: 18),
                      tooltip: 'Remove',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => onDelete(id),
                    ),
                  ],
                  below: _sessionChips(
                    owner: facility,
                    options: sessions,
                    defaultHours: (sKey) {
                      final d = deptConf[sKey] as Map<String, dynamic>? ?? {};
                      return (d['openTime']?.toString() ?? '08:00', d['closeTime']?.toString() ?? '14:00');
                    },
                  ),
                );
              }),
          ]),
      ],
    );
  }

  // ── Dispensary rules ───────────────────────────────────────────────────────

  Widget _vitalsTokenRule() {
    return _setting(
      title: 'Dual tokens',
      line: _allowVitalsToken ? 'On — vitals token and doctor token' : 'Off — one token per patient per day',
      tip: 'On: reception can issue a vitals-only token and a regular token for the same patient in one day.\n'
          'Off: one token per patient per day; another one needs the doctor\'s approval.',
      trailing: [
        Switch(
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
        ),
      ],
    );
  }

  Widget _doctorApprovalRule() {
    return _setting(
      title: 'Doctor approves stock requests',
      line: _allowDoctorInventoryApproval ? 'On — doctor sees inventory and approves' : 'Off — consultation and prescriptions only',
      tip: 'On: the doctor desk has the medicine inventory and can approve restock, add-medicine and stock-edit requests.\n'
          'Off: the doctor desk is for consultation and prescriptions only.',
      trailing: [
        Switch(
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
        ),
      ],
    );
  }

  // ── Dasterkhwaan rule ──────────────────────────────────────────────────────

  Widget _foodDetailsRule() {
    return _setting(
      title: 'Who records food details',
      tip: 'Who may record cooked food and food brought from outside (کھانے کی تفصیلات کا اندراج).',
      below: _choice(
        value: _foodDetailsPolicy,
        options: const [
          (LocalStorageService.dasterkhwaanFoodDetailsPolicyDisabled, 'Nobody', 'Food details are not recorded (بند ہے).'),
          (LocalStorageService.dasterkhwaanFoodDetailsPolicyOfficeBoy, 'Office boy', 'Only the office boy records them (صرف آفس بوائے).'),
          (LocalStorageService.dasterkhwaanFoodDetailsPolicyKitchen, 'Kitchen', 'Only kitchen staff record them (صرف کچن عملہ).'),
          (LocalStorageService.dasterkhwaanFoodDetailsPolicyBoth, 'Both', 'Office boy and kitchen staff (دونوں).'),
        ],
        onChanged: (key) {
          setState(() {
            _foodDetailsPolicy = key;
            if (_sessionsConfig['dasterkhwaan'] is Map) {
              (_sessionsConfig['dasterkhwaan'] as Map)['foodDetailsPolicy'] = _foodDetailsPolicy;
              (_sessionsConfig['dasterkhwaan'] as Map)['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;
            }
            _sessionsConfig['foodDetailsPolicy'] = _foodDetailsPolicy;
            _sessionsConfig['dasterkhwaanFoodDetailsPolicy'] = _foodDetailsPolicy;
          });
        },
      ),
    );
  }

  // ── Madrassa rules ─────────────────────────────────────────────────────────

  Widget _madrassaShiftsRule() {
    final deptConf = _sessionsConfig['madrassa'] as Map<String, dynamic>? ?? {};
    final mornEnabled = (deptConf['morning'] as Map?)?['enabled'] == true;
    final eveEnabled = (deptConf['evening'] as Map?)?['enabled'] == true;
    final nightEnabled = (deptConf['night'] as Map?)?['enabled'] == true;
    final value = (mornEnabled && !eveEnabled && !nightEnabled)
        ? '1'
        : (mornEnabled && eveEnabled && !nightEnabled)
            ? '2'
            : (mornEnabled && eveEnabled && nightEnabled)
                ? '3'
                : null;

    void apply(bool morning, bool evening, bool night) {
      setState(() {
        if (deptConf['morning'] is Map) (deptConf['morning'] as Map)['enabled'] = morning;
        if (deptConf['evening'] is Map) (deptConf['evening'] as Map)['enabled'] = evening;
        if (deptConf['night'] is Map) (deptConf['night'] as Map)['enabled'] = night;
      });
    }

    return _setting(
      title: 'Shifts per day',
      tip: 'A shortcut for the three switches under Timings.',
      below: _choice(
        value: value,
        options: const [
          ('1', '1 · Morning', 'Morning only (صرف صبح).'),
          ('2', '2 · Morning + Evening', 'Morning and evening (صبح اور شام).'),
          ('3', '3 · With night', 'Morning, evening and night (صبح، شام اور رات).'),
        ],
        onChanged: (key) => apply(true, key != '1', key == '3'),
      ),
    );
  }

  Widget _madrassaProgrammeRule() {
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

    return _setting(
      title: 'Programme',
      below: _choice(
        value: _madrassaProgramMode,
        options: const [
          ('both', 'Hifz and Nazra', 'Both programmes; each student is enrolled in Hifz or Nazra (حفظ اور ناظرہ دونوں).'),
          ('hifz_only', 'Hifz only', 'Every student is enrolled in Hifz: Sabak, Sabqi and Manzil (صرف حفظ).'),
          ('nazra_only', 'Nazra only', 'Every student is enrolled in Nazra: Sabak and attendance only. Always free (صرف ناظرہ).'),
        ],
        onChanged: selectMode,
      ),
    );
  }

  Widget _madrassaFeesRule() {
    final isLockedByNazra = _madrassaProgramMode == 'nazra_only';
    return _setting(
      title: 'Fees',
      muted: isLockedByNazra,
      line: isLockedByNazra
          ? 'Off — Nazra only is always free'
          : (_madrassaFeeEnabled ? 'On — monthly dues and payments' : 'Off — free, fee screens hidden'),
      tip: 'On: monthly dues, fee credits and payment cards work on the parent, teacher and principal screens.\n'
          'Off: fees, dues, discounts and payment records are stopped and hidden on those screens.',
      trailing: [
        Switch(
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
        ),
      ],
    );
  }

  // ── Camps tab ──────────────────────────────────────────────────────────────

  Widget _campsTab() {
    final c = context.comfort;

    const deptDefinitions = [
      ('dispensary', 'Dispensary'),
      ('dasterkhwaan', 'Dasterkhwaan'),
      ('madrassa', 'Madrassa'),
      ('school', 'School'),
    ];
    final open = _camps.where((c) => c['isClosed'] != true).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (BranchCreatePermission.canCreate()) ...[
          _heading('New camp'),
          _addLine(ctrl: _campInputCtrl, hint: 'e.g. Model Town Camp', onAdd: _addCamp, buttonLabel: 'Add camp'),
          const SizedBox(height: Gsp.sp2),
        ],
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Has', style: GText.caption(c.textMuted)),
            for (final (key, label) in deptDefinitions)
              _toggleChip(
                label: Text(label),
                selected: _newCampDepts.contains(key),
                onSelected: (val) {
                  setState(() {
                    if (val) {
                      _newCampDepts.add(key);
                    } else if (_newCampDepts.length > 1) {
                      _newCampDepts.remove(key);
                    }
                  });
                },
              ),
          ],
        ),

        _heading('Camps (${_camps.length})', trailing: Text('$open open', style: GText.caption(c.textMuted))),
        if (_camps.isEmpty)
          _emptyNote('None yet.')
        else
          _rows([
            for (final camp in _camps)
              Builder(builder: (_) {
                final id = (camp['id'] ?? '').toString();
                final name = (camp['name'] ?? id).toString();
                final isClosed = camp['isClosed'] == true;
                final depts = List<String>.from(camp['departments'] as List? ?? ['dispensary']);

                return _setting(
                  title: name,
                  tip: 'ID: $id',
                  muted: isClosed,
                  trailing: [
                    isClosed ? OfficeErpChip('Closed', color: c.danger) : OfficeErpChip('Open', color: c.success),
                    const SizedBox(width: Gsp.sp1),
                    TextButton(
                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                      onPressed: () => _toggleCampClose(camp),
                      child: Text(isClosed ? 'Reopen' : 'Close'),
                    ),
                    IconButton(
                      icon: Icon(GIcons.delete, color: c.danger, size: 18),
                      tooltip: 'Remove',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        setState(() {
                          _camps.removeWhere((c) => c['id'] == id);
                        });
                      },
                    ),
                  ],
                  below: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final (dKey, dLabel) in deptDefinitions)
                            _toggleChip(
                              label: Text(dLabel),
                              selected: depts.contains(dKey),
                              onSelected: (_) => _toggleCampDept(camp, dKey),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _sessionChips(
                        owner: camp,
                        options: _sessionsStd,
                        defaultHours: (sKey) => (
                          sKey == 'morning' ? '08:00' : (sKey == 'evening' ? '16:00' : '22:00'),
                          sKey == 'morning' ? '14:00' : (sKey == 'evening' ? '22:00' : '04:00'),
                        ),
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
