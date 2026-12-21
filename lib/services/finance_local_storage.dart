// lib/services/finance_local_storage.dart

import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/services/branch_scope.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:gmwf/services/sync_activity.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import 'branch_desk_settings.dart';
import 'branch_records.dart';
import 'local_storage_service.dart';
import 'attendance_day_index.dart';
import 'deleted_records.dart';
import 'finance_loans_storage.dart';
import 'finance_ledger_storage.dart';
import 'finance_expenses_storage.dart';
import 'payroll_payout_rules.dart';
import 'zkteco_network_service.dart';
import 'camp_session_service.dart';
import 'package:gmwf/realtime/realtime_manager.dart';
import 'package:gmwf/realtime/realtime_events.dart';
import 'package:gmwf/services/sync_service.dart';
import '../pages/office/duty/duty_rules.dart';


class FinanceLocalStorage {
  static const Uuid _uuid = Uuid();

  // ── Box Accessors & Pre-loading ──────────────────────────────────────────
  static Box get employeesBox => Hive.box(LocalStorageService.employeesBox);
  static Box get salaryHistoryBox => Hive.box(LocalStorageService.salaryHistoryBox);
  static Box get attendanceBox => Hive.box(LocalStorageService.attendanceBox);
  static Box get salaryLedgerBox => Hive.box(LocalStorageService.salaryLedgerBox);
  static Box get settingsBox => Hive.box(LocalStorageService.financeSettingsBox);
  static Box get transfersBox => Hive.box(LocalStorageService.branchTransfersBox);
  static Box get auditLogsBox => Hive.box(LocalStorageService.auditLogsBox);

  static Future<void> ensureBoxesOpen() async {
    final boxes = [
      LocalStorageService.employeesBox,
      LocalStorageService.salaryHistoryBox,
      LocalStorageService.attendanceBox,
      LocalStorageService.salaryLedgerBox,
      LocalStorageService.financeSettingsBox,
      LocalStorageService.branchTransfersBox,
      LocalStorageService.auditLogsBox,
      LocalStorageService.financeHolidaysBox,
      LocalStorageService.financeLoansBox,
      LocalStorageService.expensesBox,
      LocalStorageService.biometricDevicesBox,
      LocalStorageService.biometricCredentialsBox,
      LocalStorageService.unmappedPunchesBox,
      LocalStorageService.crossBranchPunchesBox,
      LocalStorageService.zktecoPunchDedupBox,
      'payroll_cache',
      LocalStorageService.chartOfAccountsBox,
      LocalStorageService.orgBankAccountsBox,
      LocalStorageService.journalEntriesBox,
      LocalStorageService.journalIndexBox,
      LocalStorageService.departmentMapBox,
    ];
    for (final b in boxes) {
      if (!Hive.isBoxOpen(b)) {
        await LocalStorageService.ensureBoxOpen(b);
      }
    }
    // Self-healing: automatically purge any ghost/placeholder employees from local cache
    purgeUnknownPlaceholderEmployees().ignore();

    // Self-healing: Ensure Ans is marked offboarded and moved to the Offboarded Staff category
    try {
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = employeesBox;
        for (final k in empBox.keys) {
          final v = empBox.get(k);
          if (v is Map) {
            final name = (v['name'] ?? '').toString().toLowerCase();
            if (name.contains('ans') && (v['isActive'] == true || v['isOffboarded'] != true)) {
              final updated = Map<String, dynamic>.from(v);
              updated['isActive'] = false;
              updated['isOffboarded'] = true;
              updated['status'] = 'offboarded';
              updated['offboardingStatus'] = 'Resigned';
              updated['offboardingDetails'] = {
                'reason': 'Offboarded',
                'detailedReason': 'Offboarded per user request',
                'offboardedAt': _nowIso(),
                'offboardedBy': 'Admin',
              };
              empBox.put(k, _sanitize(updated));
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#1'); }
  }

  // ── Deleted Employee Tombstone Helpers ─────────────────────────────────────
  // Kept in DeletedRecords (same local key 'deleted_employee_ids'), shared with every PC
  // through the cloud list app_config/deleted_employees (2026-12-03).
  static Future<void> addDeletedEmployeeTombstone(String empId) =>
      DeletedRecords.add(DeletedRecords.employee, empId);

  static bool isEmployeeDeleted(String empId) =>
      DeletedRecords.isDeleted(DeletedRecords.employee, empId);

  // ── Serialization Helpers ──────────────────────────────────────────────────
  static Map<String, dynamic> _sanitize(Map<String, dynamic> input) {
    final out = <String, dynamic>{};
    input.forEach((k, v) => out[k] = _val(v));
    return out;
  }

  static dynamic _val(dynamic v) {
    if (v == null) return null;
    if (v is String) return v;
    if (v is int) return v;
    if (v is double) return v;
    if (v is bool) return v;
    if (v is DateTime) return v.toIso8601String();
    if (v is Timestamp) return v.toDate().toIso8601String();
    if (v is Map) return _sanitize(Map<String, dynamic>.from(v));
    if (v is List) return v.map(_val).toList();
    debugPrint('[FinanceLS] _sanitize WARNING: dropping ${v.runtimeType} for value $v');
    return null;
  }

  static String _newLocalId() => _uuid.v4();
  static String _nowIso() => DateTime.now().toUtc().toIso8601String();

  // ── Quota-Guard: TTL-based refresh throttle ────────────────────────────────
  // Returns true if enough time has passed since the last successful sync of
  // [key], meaning a fresh download should be performed. Stores the timestamp
  // in the finance settings box so it persists across restarts.
  static bool _shouldRefresh(String key, {Duration ttl = const Duration(hours: 2)}) {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.financeSettingsBox)) return true;
      final box = Hive.box(LocalStorageService.financeSettingsBox);
      final raw = box.get('__sync_ts_$key') as String?;
      if (raw == null) return true;
      final last = DateTime.tryParse(raw);
      if (last == null) return true;
      return DateTime.now().difference(last) > ttl;
    } catch (_) {
      return true;
    }
  }

  static Future<void> _markRefreshed(String key) async {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.financeSettingsBox)) return;
      final box = Hive.box(LocalStorageService.financeSettingsBox);
      await box.put('__sync_ts_$key', DateTime.now().toUtc().toIso8601String());
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#2'); }
  }

  // Force the next call to re-download regardless of TTL.
  static Future<void> invalidateCache(String key) async {
    try {
      final box = Hive.box(LocalStorageService.financeSettingsBox);
      await box.delete('__sync_ts_$key');
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#3'); }
  }

  // ── Helper: Recalculate Advance Balance (Atomic Local Rule) ───────────────
  /// Sets a few fields on an employee (dated, queued for upload). Used by the
  /// salary security settings (`securityMonthly`, `securityTarget`).
  static Future<void> setEmployeeFields(String employeeId, Map<String, dynamic> fields) async {
    final emp = getEmployee(employeeId);
    if (emp == null) return;
    emp.addAll(fields);
    emp['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    await employeesBox.put(employeeId, _sanitize(emp));
    await employeesBox.flush();
    await LocalStorageService.enqueueSync({
      'type': 'save_employee',
      'branchId': emp['branchId'],
      'localId': employeeId,
      'data': _sanitize(emp),
    });
  }

  static double getAdvanceBalance(String employeeId) {
    return FinanceLoansStorage.getOutstandingBalance(employeeId);
  }

  // ── AUDIT LOG WRITER ──────────────────────────────────────────────────────
  static Future<void> logAction({
    required String branchId,
    required String entityType,
    required String entityId,
    required String action,
    required String performedBy,
    String? approvedBy,
    String? reason,
    List<Map<String, dynamic>>? fieldChanges,
    Map<String, dynamic>? rawData,
  }) async {
    final localId = _newLocalId();
    final now = _nowIso();

    final auditMap = {
      'id': localId,
      'localId': localId,
      'remoteId': null,
      'updatedAt': now,
      'syncStatus': 'pending',
      'module': 'finance',
      'entityType': entityType,
      'entityId': entityId,
      'action': action,
      'fieldChanges': fieldChanges,
      'performedBy': performedBy,
      'approvedBy': approvedBy,
      'reason': reason,
      'branchContext': branchId,
      'timestamp': now,
    };

    final sanitized = _sanitize(auditMap);
    await auditLogsBox.put(localId, sanitized);
    await auditLogsBox.flush();

    // Mirror to sync queue
    await LocalStorageService.enqueueSync({
      'type': 'save_audit_log',
      'branchId': branchId,
      'data': sanitized,
    });
  }

  // ── Employees Operations ──────────────────────────────────────────────────
  static Future<String> saveEmployee({
    required String branchId,
    required Map<String, dynamic> data,
    required String performedBy,
  }) async {
    final localId = data['localId'] as String? ?? _newLocalId();
    final isNew = !employeesBox.containsKey(localId);
    final now = _nowIso();

    // CNIC validation check — only if CNIC is provided
    final cnic = (data['cnic'] as String? ?? '').trim();
    if (cnic.isNotEmpty) {
      final cnicRegex = RegExp(r'^\d{5}-\d{7}-\d{1}$');
      if (!cnicRegex.hasMatch(cnic)) {
        throw Exception('Invalid CNIC format. Expected XXXXX-XXXXXXX-X');
      }

      // CNIC Duplicate check (excluding current employee being updated)
      for (final key in employeesBox.keys) {
        if (key == localId) continue;
        final val = employeesBox.get(key);
        if (val is Map) {
          final existingCnic = val['cnic']?.toString() ?? '';
          if (existingCnic == cnic) {
            final existingName = val['name']?.toString() ?? 'Unknown';
            throw Exception('An employee is already registered with CNIC $cnic (Name: $existingName)');
          }
        }
      }
    }

    Map<String, dynamic> oldRecord = {};
    if (!isNew) {
      final existing = employeesBox.get(localId);
      if (existing is Map) {
        oldRecord = Map<String, dynamic>.from(existing);
      }
    }

    final record = Map<String, dynamic>.from(data);
    record['id'] = localId;
    record['localId'] = localId;
    record['remoteId'] = oldRecord['remoteId'];
    record['branchId'] = branchId;
    record['updatedAt'] = now;
    record['syncStatus'] = 'pending';
    record['isActive'] = record['isActive'] ?? true;
    record['status'] = record['status'] ?? 'Active';
    record['createdAt'] = oldRecord['createdAt'] ?? now;
    record['createdBy'] = oldRecord['createdBy'] ?? performedBy;

    // Convert money to minor units (paisa)
    final double salary = (record['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final double installment = (record['monthlyAdvanceInstallment'] as num?)?.toDouble() ?? 0.0;
    final double advBalance = getAdvanceBalance(localId);

    record['currentSalaryMinor'] = (salary * 100).round();
    record['monthlyAdvanceInstallmentMinor'] = (installment * 100).round();
    record['currentAdvanceBalanceMinor'] = (advBalance * 100).round();
    record['currentSalary'] = salary;
    record['monthlyAdvanceInstallment'] = installment;
    record['currentAdvanceBalance'] = advBalance;
    record['currency'] = 'PKR';
    record['eventVersion'] = 1;

    final sanitized = _sanitize(record);
    await employeesBox.put(localId, sanitized);
    await employeesBox.flush();

    // Logging Audit Trail
    if (isNew) {
      await logAction(
        branchId: branchId,
        entityType: 'employee',
        entityId: localId,
        action: 'create',
        performedBy: performedBy,
        reason: 'Added employee: ${sanitized["name"]} as ${sanitized["role"]}',
        rawData: sanitized,
      );
    } else {
      final oldBranch = oldRecord['branchId']?.toString().trim();
      if (oldBranch != null && oldBranch.isNotEmpty && oldBranch.toLowerCase() != branchId.toLowerCase()) {
        await LocalStorageService.enqueueSync({
          'type': 'delete_employee',
          'branchId': oldBranch,
          'localId': localId,
          'employeeId': localId,
        });
        await logAction(
          branchId: branchId,
          entityType: 'employee',
          entityId: localId,
          action: 'transfer',
          performedBy: performedBy,
          reason: 'Transferred employee ${sanitized["name"]} from $oldBranch to $branchId',
          fieldChanges: [{'field': 'branchId', 'oldValue': oldBranch, 'newValue': branchId}],
        );
      }
      final List<Map<String, dynamic>> changes = [];
      final monitoredFields = [
        'name', 'dob', 'cnic', 'cnicExpiry', 'phone', 'alternatePhone',
        'relationshipName', 'relationshipType', 'maritalStatus', 'role', 'department',
        'joiningDate', 'compensationType', 'currentSalary', 'bankName', 'bankAccount',
        'education', 'currentAddress', 'monthlyAdvanceInstallment', 'gender'
      ];
      for (final f in monitoredFields) {
        final oldVal = oldRecord[f];
        final newVal = record[f];
        if (oldVal != newVal) {
          changes.add({'field': f, 'oldValue': oldVal, 'newValue': newVal});
        }
      }
      final oldWinter = oldRecord['workScheduleOverride']?['winter'];
      final newWinter = record['workScheduleOverride']?['winter'];
      if (oldWinter != newWinter) {
        changes.add({'field': 'winterShift', 'oldValue': oldWinter, 'newValue': newWinter});
      }
      final oldSummer = oldRecord['workScheduleOverride']?['summer'];
      final newSummer = record['workScheduleOverride']?['summer'];
      if (oldSummer != newSummer) {
        changes.add({'field': 'summerShift', 'oldValue': oldSummer, 'newValue': newSummer});
      }
      if (changes.isNotEmpty) {
        await logAction(
          branchId: branchId,
          entityType: 'employee',
          entityId: localId,
          action: 'update',
          performedBy: performedBy,
          reason: 'Updated employee details for ${record["name"]}',
          fieldChanges: changes,
        );
      }
    }

    // No automatic employee <-> user linking (user, 2026-12-03): the same CNIC can
    // be two different records; a link is made only when a person picks it.

    // Register Biometric PIN if present
    final empPin = (sanitized['biometricPin'] ?? sanitized['pin'])?.toString().trim() ?? '';
    if (empPin.isNotEmpty && Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final isTeacher = (sanitized['role']?.toString().toLowerCase().contains('teacher') == true) ||
          (sanitized['department']?.toString().toLowerCase().contains('teacher') == true);
      final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
      await credBox.put(localId, {
        'id': localId,
        'biometricPin': empPin,
        'entityId': localId,
        'entityName': sanitized['name']?.toString() ?? 'Employee',
        'entityType': isTeacher ? 'teacher' : 'employee',
        'branchId': branchId,
        'enrolledAt': DateTime.now().toIso8601String(),
        'active': sanitized['isActive'] != false,
      });
    }

    // Queue Sync
    await LocalStorageService.enqueueSync({
      'type': 'save_employee',
      'branchId': branchId,
      'localId': localId,
      'data': sanitized,
    });

    // Broadcast over LAN WebSocket so other local PCs update immediately
    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.saveEmployee,
        branchId: branchId,
        data: sanitized,
      ));
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#4'); }

    // Trigger cloud upload in background
    SyncService().triggerUpload();

    return localId;
  }

  static Future<void> linkEmployeeWithUserByCnic({
    required String employeeId,
    required String employeeName,
    required String cnic,
    String? department,
  }) async {
    final cleanCnic = cnic.replaceAll(RegExp(r'\D'), '');
    if (cleanCnic.isEmpty) return;

    try {
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final uBox = Hive.box(LocalStorageService.usersBox);
        for (final key in uBox.keys) {
          final raw = uBox.get(key);
          if (raw is Map) {
            final userCnic = ((raw['cnic'] ?? raw['identification']) ?? '').toString().replaceAll(RegExp(r'\D'), '');
            if (userCnic.isNotEmpty && userCnic == cleanCnic) {
              final uMap = Map<String, dynamic>.from(raw);
              final userId = key.toString();
              uMap['linkedEmployeeId'] = employeeId;
              uMap['linkedEmployeeName'] = employeeName;
              if (department != null) {
                uMap['linkedDepartment'] = department;
                uMap['department'] = department;
              }
              await uBox.put(userId, uMap);

              final empRaw = employeesBox.get(employeeId);
              if (empRaw is Map) {
                final empMap = Map<String, dynamic>.from(empRaw);
                empMap['linkedUserId'] = userId;
                empMap['linkedUserRole'] = uMap['role'];
                empMap['linkedUserName'] = uMap['username'] ?? uMap['name'];
                if (department != null) {
                  empMap['department'] = department;
                  empMap['linkedDepartment'] = department;
                }
                await employeesBox.put(employeeId, empMap);
              }

              try {
                await FirebaseFirestore.instance.collection('users').doc(userId).set({
                  'linkedEmployeeId': employeeId,
                  'linkedEmployeeName': employeeName,
                  if (department != null) 'linkedDepartment': department,
                  if (department != null) 'department': department,
                }, SetOptions(merge: true));
              } catch (e, st) { logQuiet(e, st, 'finance_local_storage#5'); }
              break;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[FinanceLocalStorage] Automatic user-employee linking error: $e');
    }
  }

  static Future<void> linkUserAndEmployeeByCnic({
    required String cnic,
    required String userId,
    String? userRole,
    String? userName,
    String? email,
    String? department,
    String branchId = '',
  }) async {
    try {
      final match = findMatchingEmployeeForUser(
        branchId: branchId,
        cnic: cnic,
        email: email,
        username: userName,
        department: department,
        role: userRole,
      );

      if (match != null) {
        final empId = match['id']?.toString() ?? match['localId']?.toString() ?? '';
        if (empId.isNotEmpty) {
          await linkUserToEmployee(userId: userId, employeeId: empId);
          debugPrint('[FinanceLS] Auto-linked User $userId to Employee $empId (${match['matchReason']})');
        }
      }
    } catch (e) {
      debugPrint('[FinanceLocalStorage] Automatic user-employee linking error: $e');
    }
  }

  static String getBranchName(String branchId) {

    if (branchId.isEmpty || branchId == 'all') return 'All Branches';
    if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      final raw = BranchRecords.get(branchId);
      if (raw is Map) {
        final name = (raw['name'] ?? raw['branchName'] ?? raw['label'])?.toString();
        if (name != null && name.isNotEmpty) return name;
      }
    }
    if (branchId.toLowerCase() == 'gujrat' || branchId.toLowerCase() == 'guj') return 'Gujrat';
    return branchId;
  }

  static String mapPaymentMethodToCoa(String? method) {
    if (method == null || method.isEmpty) return '1030';
    final lower = method.trim().toLowerCase();
    if (lower.contains('1010') || lower.contains('meezan')) return '1010';
    if (lower.contains('1020') || lower.contains('ubl')) return '1020';
    if (lower.contains('1030') || lower.contains('cash') || lower == 'hand') return '1030';
    if (lower.contains('1050') || lower.contains('easypaisa')) return '1050';
    if (lower.contains('1060') || lower.contains('jazzcash')) return '1060';
    if (lower.contains('1070') || lower.contains('bop')) return '1070';
    if (lower.contains('1080') || lower.contains('nbp')) return '1080';
    if (lower.contains('1090') || lower.contains('faysal')) return '1090';
    if (lower == 'bank_transfer' || lower == 'cheque' || lower == 'bank') return '1010';
    return '1030';
  }

  /// Identifies executive-level personnel (CEO, Chairman, Directors, Global Admins, Superadmins, etc.)
  /// who should never be displayed in branch staff payroll or departmental salary sheets.
  static bool isExecutiveEmployee(Map<String, dynamic> record) {
    final role = (record['role'] ?? record['linkedUserRole'] ?? record['designation'] ?? record['jobTitle'] ?? record['title'] ?? '').toString().toLowerCase().trim();
    final dept = (record['department'] ?? record['linkedDepartment'] ?? '').toString().toLowerCase().trim();

    bool matches(String text) {
      if (text.isEmpty) return false;
      if (text == 'ceo' || text.contains('chief executive') || text.startsWith('ceo ') || text.endsWith(' ceo')) return true;
      if (text.contains('chairman') || text.contains('chairperson') || text.contains('vice chairman')) return true;
      if (text.contains('director') || text.contains('managing director') || text.contains('board of director')) return true;
      if (text == 'admin' || text == 'global admin' || text == 'global_admin' || text == 'superadmin' || text == 'super_admin' || text == 'hq manager' || text == 'hq_manager') return true;
      if (text.contains('trustee') || text.contains('patron') || text.contains('president')) return true;
      if (text == 'executive' || text.contains('executive level') || text.contains('executive leadership') || text.contains('c-level')) return true;
      return false;
    }

    return matches(role) || matches(dept);
  }

  /// Canonicalizes camp names and aliases into uniform display names.
  static String canonicalCampName(String raw) {
    final lower = raw.trim().toLowerCase();
    if (lower.contains('haji') || lower == 'hc' || lower.contains('hajicamp')) {
      return 'Haji Camp';
    }
    if (lower.contains('saddar') || lower.contains('kapaya') || lower.contains('kapayya')) {
      return 'Saddar Camp';
    }
    return raw.trim();
  }

  /// Determines whether [emp] belongs to or works at [targetCamp].
  /// Accurately supports multi-camp/double-camp employees assigned to both Saddar and Haji Camp.
  static bool isEmployeeInCamp(Map<String, dynamic> emp, String? targetCamp) {
    if (targetCamp == null) return true;
    final t = targetCamp.trim().toLowerCase();
    if (t.isEmpty || t == 'all' || t == 'all camps' || t == 'all branches') return true;

    final camps = getEmployeeCamps(emp).map((c) => c.toLowerCase()).toList();
    if (camps.isEmpty) {
      final b = (emp['branchId'] ?? '').toString().toLowerCase();
      if (t.contains('haji') && b.contains('haji')) return true;
      if ((t.contains('saddar') || t.contains('kapaya')) && (b.contains('saddar') || b.contains('kapaya'))) return true;
      return true; // Not camp-restricted
    }

    for (final c in camps) {
      if (c == t) return true;
      if (t.contains('haji') && c.contains('haji')) return true;
      if ((t.contains('saddar') || t.contains('kapaya')) && (c.contains('saddar') || c.contains('kapaya'))) return true;
    }
    final empBranch = (emp['branchId'] ?? '').toString().toLowerCase();
    if (t.contains('haji') && empBranch.contains('haji')) return true;
    if ((t.contains('saddar') || t.contains('kapaya')) && (empBranch.contains('saddar') || empBranch.contains('kapaya'))) return true;
    return false;
  }

  /// Returns a clean human-readable camp affiliation string, e.g. "Saddar Camp & Haji Camp".
  static String getEmployeeCampDisplay(Map<String, dynamic> emp) {
    final camps = getEmployeeCamps(emp);
    if (camps.isEmpty) return '';
    return camps.join(' & ');
  }

  /// Extracts the specific camp affiliation for Karachi employees:
  /// returns 'Haji Camp' or 'Saddar Camp' (or empty string if not camp-affiliated).
  static String getEmployeeCamp(Map<String, dynamic> emp) {
    final branch = (emp['branchId'] ?? '').toString().toLowerCase().trim();
    if (branch.isNotEmpty && !CampSessionService.hasCampsForBranch(branch) && !CampSessionService.isKarachiFamily(branch)) {
      return '';
    }

    final raw = (emp['camp'] ?? 
                 emp['subCamp'] ?? 
                 emp['subDispensary'] ?? 
                 emp['campId'] ?? 
                 emp['location'] ?? 
                 emp['campName'] ?? 
                 emp['subBranch'] ?? '').toString().toLowerCase().trim();

    if (raw.contains('haji') || raw == 'hc' || raw.contains('hajicamp')) {
      return 'Haji Camp';
    }
    if (raw.contains('saddar') || raw.contains('kapaya') || raw.contains('kapayya')) {
      return 'Saddar Camp';
    }

    if (branch.contains('haji')) return 'Haji Camp';
    if (branch.contains('saddar') || branch.contains('kapaya')) return 'Saddar Camp';

    final notes = (emp['notes'] ?? emp['address'] ?? emp['department'] ?? emp['role'] ?? '').toString().toLowerCase();
    if (notes.contains('haji camp') || notes.contains('haji')) return 'Haji Camp';
    if (notes.contains('saddar') || notes.contains('kapaya')) return 'Saddar Camp';

    return '';
  }

  /// Canonicalizes department names to prevent fractured duplicates in UI and exports.
  static String normalizeDepartment(String? rawDept) {
    if (rawDept == null) return 'Administration';
    final s = rawDept.trim().toLowerCase();
    if (s.isEmpty) return 'Administration';

    // 1. Check custom departments first so user-defined departments are never mangled
    final customDepts = getCustomDepartments();
    for (final cd in customDepts) {
      if (s == cd.toLowerCase().trim()) return cd.trim();
    }

    // 2. Standard canonical departments
    if (s.contains('admin')) return 'Administration';
    if (s.contains('account') || s.contains('finance') || s.contains('hr') || s.contains('management')) return 'Administration';
    if (s == 'office' || s.contains('office boy') || s.contains('front office') || s.startsWith('office')) return 'Office';
    if (s.contains('dispensar') || s.contains('clinic') || s.contains('medic') || s.contains('health') || s.contains('doctor')) return 'Dispensary';
    if (s.contains('madras') || s.contains('hifz') || s.contains('nazra')) return 'Madrassa';
    if (s.contains('school') || s.contains('twt') || s.contains('teacher')) return 'School';
    if (s.contains('daster') || s.contains('dastar') || s.contains('kitchen') || s.contains('food') || s == 'ration' || s.startsWith('ration') || s.contains(' ration')) return 'Dasterkhwaan';
    if (s.contains('security') || s.contains('guard') || s.contains('maintenance') || s.contains('cleaning') || s.contains('janitor')) return 'Security & Maintenance';
    return rawDept.trim();
  }

  // ── Punch & Attendance Merging Helpers ────────────────────────────────────
  static int? _parseTimeToMinutes(dynamic val) {
    if (val == null) return null;
    final str = val.toString().trim();
    if (str.isEmpty || str == '--:--' || str == 'null') return null;

    if (str.contains('T')) {
      final dt = DateTime.tryParse(str);
      if (dt != null) return dt.hour * 60 + dt.minute;
    }

    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?\s*(AM|PM)?$', caseSensitive: false).firstMatch(str);
    if (match != null) {
      int h = int.parse(match.group(1)!);
      final m = int.parse(match.group(2)!);
      final ampm = match.group(3)?.toUpperCase();
      if (ampm != null) {
        if (ampm == 'PM' && h < 12) h += 12;
        if (ampm == 'AM' && h == 12) h = 0;
      }
      return h * 60 + m;
    }
    return null;
  }

  static String? _pickEarlierTime(String? timeA, String? timeB) {
    if (timeA == null || timeA.isEmpty || timeA == '--:--') return (timeB == null || timeB.isEmpty || timeB == '--:--') ? null : timeB;
    if (timeB == null || timeB.isEmpty || timeB == '--:--') return timeA;
    final minA = _parseTimeToMinutes(timeA);
    final minB = _parseTimeToMinutes(timeB);
    if (minA == null) return timeB;
    if (minB == null) return timeA;
    return minA <= minB ? timeA : timeB;
  }

  static String? _pickLaterTime(String? timeA, String? timeB) {
    if (timeA == null || timeA.isEmpty || timeA == '--:--') return (timeB == null || timeB.isEmpty || timeB == '--:--') ? null : timeB;
    if (timeB == null || timeB.isEmpty || timeB == '--:--') return timeA;
    final minA = _parseTimeToMinutes(timeA);
    final minB = _parseTimeToMinutes(timeB);
    if (minA == null) return timeB;
    if (minB == null) return timeA;
    return minA >= minB ? timeA : timeB;
  }

  static String? _pickEarlierTimestamp(String? tsA, String? tsB) {
    if (tsA == null || tsA.isEmpty) return tsB;
    if (tsB == null || tsB.isEmpty) return tsA;
    final dtA = DateTime.tryParse(tsA);
    final dtB = DateTime.tryParse(tsB);
    if (dtA == null) return tsB;
    if (dtB == null) return tsA;
    return dtA.isBefore(dtB) ? tsA : tsB;
  }

  static String? _pickLaterTimestamp(String? tsA, String? tsB) {
    if (tsA == null || tsA.isEmpty) return tsB;
    if (tsB == null || tsB.isEmpty) return tsA;
    final dtA = DateTime.tryParse(tsA);
    final dtB = DateTime.tryParse(tsB);
    if (dtA == null) return tsB;
    if (dtB == null) return tsA;
    return dtA.isAfter(dtB) ? tsA : tsB;
  }

  static bool _hasAnyPunch(Map<String, dynamic> record) {
    final inTime = (record['checkInTime'] ?? record['arrivalTime'] ?? record['checkIn'])?.toString();
    final outTime = (record['checkOutTime'] ?? record['departureTime'] ?? record['checkOut'])?.toString();
    final lastPunch = record['lastPunchTime']?.toString();
    final shifts = record['shifts'] is Map ? (record['shifts'] as Map) : null;
    final shiftSessions = record['shiftSessions'] is List ? (record['shiftSessions'] as List) : null;

    final hasDirectPunch = (inTime != null && inTime.isNotEmpty && inTime != '--:--') ||
        (outTime != null && outTime.isNotEmpty && outTime != '--:--') ||
        (lastPunch != null && lastPunch.isNotEmpty);
    if (hasDirectPunch) return true;

    if (shifts != null && shifts.isNotEmpty) {
      for (final s in shifts.values) {
        if (s is Map) {
          final sIn = (s['checkInTime'] ?? s['arrivalTime'] ?? s['checkIn'])?.toString();
          final sOut = (s['checkOutTime'] ?? s['departureTime'] ?? s['checkOut'])?.toString();
          final sLast = s['lastPunchTime']?.toString();
          if ((sIn != null && sIn.isNotEmpty && sIn != '--:--') ||
              (sOut != null && sOut.isNotEmpty && sOut != '--:--') ||
              (sLast != null && sLast.isNotEmpty)) {
            return true;
          }
        }
      }
    }

    if (shiftSessions != null && shiftSessions.isNotEmpty) {
      for (final s in shiftSessions) {
        if (s is Map) {
          final sIn = s['in'] ?? s['checkIn'] ?? s['checkInTime'] ?? '';
          final sOut = s['out'] ?? s['checkOut'] ?? s['checkOutTime'] ?? '';
          if (sIn.toString().isNotEmpty || sOut.toString().isNotEmpty) {
            return true;
          }
        }
      }
    }

    return false;
  }

  static bool hasAnyPunch(Map<String, dynamic> record) => _hasAnyPunch(record);

  /// Comprehensively merges two attendance records, picking earliest check-in, latest check-out,
  /// merging shifts across multiple sessions/facilities, combining notes, and ensuring presence is preserved.
  /// Fields [mergeAttendanceRecordMaps] decides between two copies of a day.
  static const _attendanceMergedFields = [
    'status', 'leaveType', 'manualOverride',
    'checkInTime', 'arrivalTime', 'checkIn', 'checkOutTime', 'departureTime', 'checkOut',
    'lastPunchTime', 'checkInTimestamp', 'checkOutTimestamp', 'shifts', 'shiftSessions', 'note', 'notes',
  ];

  /// A day downloaded from the cloud combined with this PC's copy.
  ///
  /// When the local copy holds a change that is not uploaded yet ([localPending]), the local
  /// status, leave and note win and every other local field is kept; punch times from both are
  /// still combined (earliest in, latest out), so a punch another PC uploaded is not lost.
  /// Before 2026-11-30 the cloud's older status always won here, so an unsent edit such as
  /// present → absent was silently undone on the next download and then uploaded in its old form.
  @visibleForTesting
  static Map<String, dynamic>? mergeDownloadedAttendance(Map<String, dynamic>? local, Map<String, dynamic> cloud, bool localPending) =>
      _mergeDownloadedAttendance(local, cloud, localPending);

  static Map<String, dynamic>? _mergeDownloadedAttendance(Map<String, dynamic>? local, Map<String, dynamic> cloud, bool localPending) {
    if (local == null || !localPending) return mergeAttendanceRecordMaps(local, cloud);
    // A change made on another PC after this one's still wins (last edit wins).
    final localAt = DateTime.tryParse((local['updatedAt'] ?? '').toString());
    final cloudAt = DateTime.tryParse((cloud['updatedAt'] ?? '').toString());
    final cloudNewer = localAt != null && cloudAt != null && cloudAt.toUtc().isAfter(localAt.toUtc());
    final m = cloudNewer
        ? mergeAttendanceRecordMaps(local, cloud)! // cloud is the later edit
        : mergeAttendanceRecordMaps(cloud, local)!; // second argument (local) wins
    final out = <String, dynamic>{...cloud, ...local};
    for (final k in _attendanceMergedFields) {
      if (m.containsKey(k)) out[k] = m[k];
    }
    out['syncStatus'] = 'pending';
    out['pendingSync'] = true;
    out['synced'] = false;
    return out;
  }

  static Map<String, dynamic>? mergeAttendanceRecordMaps(Map<String, dynamic>? recA, Map<String, dynamic>? recB) {
    if (recA == null && recB == null) return null;
    if (recA == null) return Map<String, dynamic>.from(recB!);
    if (recB == null) return Map<String, dynamic>.from(recA);

    final merged = Map<String, dynamic>.from(recA);

    for (final field in ['employeeId', 'employeeName', 'branchId', 'date', 'department']) {
      final vA = (merged[field] ?? '').toString().trim();
      final vB = (recB[field] ?? '').toString().trim();
      if (vA.isEmpty && vB.isNotEmpty) {
        merged[field] = recB[field];
      }
    }

    final pinA = (merged['pin'] ?? merged['biometricPin'] ?? '').toString().trim();
    final pinB = (recB['pin'] ?? recB['biometricPin'] ?? '').toString().trim();
    if (pinA.isEmpty && pinB.isNotEmpty) {
      merged['pin'] = pinB;
      merged['biometricPin'] = pinB;
    }

    final rawStatusB = (recB['status'] ?? '').toString().toLowerCase().trim();
    final isExplicitNonPresentB = rawStatusB == 'absent' || rawStatusB == 'leave' || rawStatusB == 'holiday' || rawStatusB == 'off';

    if (isExplicitNonPresentB) {
      merged['checkInTime'] = recB['checkInTime'];
      merged['arrivalTime'] = recB['arrivalTime'];
      merged['checkIn'] = recB['checkIn'];
      merged['checkOutTime'] = recB['checkOutTime'];
      merged['departureTime'] = recB['departureTime'];
      merged['checkOut'] = recB['checkOut'];
      merged['lastPunchTime'] = recB['lastPunchTime'];
    } else {
      final inA = (merged['checkInTime'] ?? merged['arrivalTime'] ?? merged['checkIn'])?.toString();
      final inB = (recB['checkInTime'] ?? recB['arrivalTime'] ?? recB['checkIn'])?.toString();
      final earliestIn = _pickEarlierTime(inA, inB);
      if (earliestIn != null) {
        merged['checkInTime'] = earliestIn;
        merged['arrivalTime'] = earliestIn;
        merged['checkIn'] = earliestIn;
      }

      final outA = (merged['checkOutTime'] ?? merged['departureTime'] ?? merged['checkOut'])?.toString();
      final outB = (recB['checkOutTime'] ?? recB['departureTime'] ?? recB['checkOut'])?.toString();
      final latestOut = _pickLaterTime(outA, outB);
      if (latestOut != null) {
        merged['checkOutTime'] = latestOut;
        merged['departureTime'] = latestOut;
        merged['checkOut'] = latestOut;
      }
    }

    final inTsA = merged['checkInTimestamp']?.toString();
    final inTsB = recB['checkInTimestamp']?.toString();
    final earliestInTs = _pickEarlierTimestamp(inTsA, inTsB);
    if (earliestInTs != null) merged['checkInTimestamp'] = earliestInTs;

    final outTsA = merged['checkOutTimestamp']?.toString();
    final outTsB = recB['checkOutTimestamp']?.toString();
    final latestOutTs = _pickLaterTimestamp(outTsA, outTsB);
    if (latestOutTs != null) merged['checkOutTimestamp'] = latestOutTs;

    final lastPunchA = merged['lastPunchTime']?.toString();
    final lastPunchB = recB['lastPunchTime']?.toString();
    final latestPunch = _pickLaterTimestamp(lastPunchA, lastPunchB);
    if (latestPunch != null) merged['lastPunchTime'] = latestPunch;

    final shiftsA = merged['shifts'] is Map ? Map<String, dynamic>.from(merged['shifts'] as Map) : <String, dynamic>{};
    final shiftsB = recB['shifts'] is Map ? Map<String, dynamic>.from(recB['shifts'] as Map) : <String, dynamic>{};
    for (final entry in shiftsB.entries) {
      if (shiftsA.containsKey(entry.key) && entry.value is Map && shiftsA[entry.key] is Map) {
        final shiftA = Map<String, dynamic>.from(shiftsA[entry.key] as Map);
        final shiftB = Map<String, dynamic>.from(entry.value as Map);
        final sIn = _pickEarlierTime(shiftA['checkInTime']?.toString(), shiftB['checkInTime']?.toString());
        final sOut = _pickLaterTime(shiftA['checkOutTime']?.toString(), shiftB['checkOutTime']?.toString());
        if (sIn != null) {
          shiftA['checkInTime'] = sIn;
          shiftA['arrivalTime'] = sIn;
          shiftA['checkIn'] = sIn;
        }
        if (sOut != null) {
          shiftA['checkOutTime'] = sOut;
          shiftA['departureTime'] = sOut;
          shiftA['checkOut'] = sOut;
        }
        if (shiftA['status'] != 'present' && shiftB['status'] == 'present') {
          shiftA['status'] = 'present';
        }
        shiftsA[entry.key] = shiftA;
      } else {
        shiftsA[entry.key] = entry.value;
      }
    }
    if (shiftsA.isNotEmpty) {
      merged['shifts'] = shiftsA;
    }

    final sessA = merged['shiftSessions'] is List ? List<dynamic>.from(merged['shiftSessions'] as List) : <dynamic>[];
    final sessB = recB['shiftSessions'] is List ? List<dynamic>.from(recB['shiftSessions'] as List) : <dynamic>[];
    if (sessA.isNotEmpty || sessB.isNotEmpty) {
      final combinedSessions = [...sessA, ...sessB];
      final uniqueSessions = <String, dynamic>{};
      for (final s in combinedSessions) {
        if (s is Map) {
          final sIn = s['in'] ?? s['checkIn'] ?? s['checkInTime'] ?? '';
          final sOut = s['out'] ?? s['checkOut'] ?? s['checkOutTime'] ?? '';
          uniqueSessions['${sIn}_$sOut'] = s;
        }
      }
      merged['shiftSessions'] = uniqueSessions.values.toList();
    }

    final statusA = (merged['status'] ?? '').toString().toLowerCase();
    final statusB = (recB['status'] ?? '').toString().toLowerCase();
    final hasExplicitStatusB = statusB.isNotEmpty && statusB != 'unmarked';

    if (hasExplicitStatusB) {
      merged['status'] = recB['status'];
      merged['leaveType'] = recB['leaveType'];
      if (isExplicitNonPresentB) {
        merged['manualOverride'] = true;
      }
    } else {
      final punchesExist = _hasAnyPunch(merged);
      if (punchesExist) {
        if (statusA == 'late') {
          merged['status'] = 'Late';
        } else {
          merged['status'] = 'Present';
        }
        merged['leaveType'] = null;
      } else {
        const statusRank = {
          'present': 10,
          'late': 9,
          'half_day': 8,
          'leave': 7,
          'holiday': 6,
          'off': 5,
          'absent': 4,
          'unmarked': 1,
          '': 0,
        };
        final rankA = statusRank[statusA] ?? 2;
        final rankB = statusRank[statusB] ?? 2;
        if (rankB > rankA) {
          merged['status'] = recB['status'];
          merged['leaveType'] = recB['leaveType'];
        }
      }
    }

    final noteA = (merged['note'] ?? merged['notes'] ?? merged['remarks'] ?? '').toString().trim();
    final noteB = (recB['note'] ?? recB['notes'] ?? recB['remarks'] ?? '').toString().trim();
    if (noteA.isEmpty && noteB.isNotEmpty) {
      merged['note'] = noteB;
      merged['notes'] = noteB;
    } else if (noteA.isNotEmpty && noteB.isNotEmpty && noteA != noteB) {
      if (!noteA.contains(noteB)) {
        final combinedNotes = '$noteA; $noteB';
        merged['note'] = combinedNotes;
        merged['notes'] = combinedNotes;
      }
    } else if (noteA.isNotEmpty) {
      merged['note'] = noteA;
      merged['notes'] = noteA;
    }

    if (merged['syncStatus'] != 'pending' && recB['syncStatus'] == 'pending') {
      merged['syncStatus'] = 'pending';
    }

    return merged;
  }

  static List<String> getEmployeeCamps(Map<String, dynamic> emp) {
    final branch = (emp['branchId'] ?? '').toString().toLowerCase().trim();
    if (branch.isNotEmpty && !CampSessionService.hasCampsForBranch(branch) && !CampSessionService.isKarachiFamily(branch)) {
      return <String>[];
    }
    final list = <String>{};
    final rawList = emp['camps'] ?? emp['campLocations'];
    if (rawList is List) {
      for (final c in rawList) {
        final s = canonicalCampName(c.toString().trim());
        if (s.isNotEmpty && s.toLowerCase() != 'multiple camps') list.add(s);
      }
    }
    final sessionsList = emp['sessions'];
    if (sessionsList is List) {
      for (final s in sessionsList) {
        if (s is Map) {
          final campStr = (s['camp'] ?? s['location'] ?? s['branchName'] ?? s['campId'])?.toString().trim();
          if (campStr != null && campStr.isNotEmpty) {
            final canon = canonicalCampName(campStr);
            if (canon.isNotEmpty && canon.toLowerCase() != 'multiple camps') list.add(canon);
          }
        }
      }
    }
    final shiftsMap = emp['shifts'];
    if (shiftsMap is Map) {
      for (final sVal in shiftsMap.values) {
        if (sVal is Map) {
          final campStr = (sVal['location'] ?? sVal['branchName'] ?? sVal['camp'])?.toString().trim();
          if (campStr != null && campStr.isNotEmpty) {
            final canon = canonicalCampName(campStr);
            if (canon.isNotEmpty && canon.toLowerCase() != 'multiple camps') list.add(canon);
          }
        }
      }
    }
    final singleCamp = getEmployeeCamp(emp);
    if (singleCamp.isNotEmpty && singleCamp.toLowerCase() != 'multiple camps') {
      list.add(canonicalCampName(singleCamp));
    }
    return list.toList();
  }

  /// Merges employee profile data non-destructively: retains PINs, salary, roles, schedules, camps, sessions, etc.
  static Map<String, dynamic> _mergeEmployeeData(Map<String, dynamic> winner, Map<String, dynamic> loser) {
    final merged = Map<String, dynamic>.from(winner);

    // 1. PIN / Biometric PIN
    final winnerPin = (merged['biometricPin'] ?? merged['pin'] ?? '').toString().trim();
    final loserPin = (loser['biometricPin'] ?? loser['pin'] ?? '').toString().trim();
    if (winnerPin.isEmpty && loserPin.isNotEmpty) {
      merged['biometricPin'] = loserPin;
      merged['pin'] = loserPin;
    }

    // 2. User Linking
    final loserUser = loser['userId'] ?? loser['linkedUserId'];
    if ((merged['userId'] == null || merged['userId'].toString().isEmpty) && loserUser != null) {
      merged['userId'] = loserUser;
      merged['linkedUserId'] = loserUser;
    }

    // 3. Name (Prefer title-cased or longer professional name)
    final nameW = (merged['name'] ?? merged['employeeName'] ?? '').toString().trim();
    final nameL = (loser['name'] ?? loser['employeeName'] ?? '').toString().trim();
    if (nameW.isEmpty && nameL.isNotEmpty) {
      merged['name'] = nameL;
    } else if (nameW.isNotEmpty && nameL.isNotEmpty) {
      if (nameW.toLowerCase() == nameL.toLowerCase()) {
        if (nameL[0] == nameL[0].toUpperCase() && nameW[0] != nameW[0].toUpperCase()) {
          merged['name'] = nameL;
        }
      } else if (nameL.length > nameW.length && (nameL.toLowerCase().startsWith('dr') || nameL.toLowerCase().startsWith('doctor'))) {
        merged['name'] = nameL;
      }
    }

    // 4. Role / Designation
    final roleW = (merged['role'] ?? merged['designation'] ?? '').toString().trim();
    final roleL = (loser['role'] ?? loser['designation'] ?? '').toString().trim();
    final isGenericW = roleW.isEmpty || roleW.toLowerCase() == 'staff' || roleW.toLowerCase() == 'employee' || roleW.toLowerCase() == 'helper';
    final isSpecificL = roleL.isNotEmpty && roleL.toLowerCase() != 'staff' && roleL.toLowerCase() != 'employee';
    if (isGenericW && isSpecificL) {
      merged['role'] = roleL;
      merged['designation'] = roleL;
    } else if (roleW.isEmpty && roleL.isNotEmpty) {
      merged['role'] = roleL;
      merged['designation'] = roleL;
    }

    // 5. Department
    final deptW = (merged['department'] ?? '').toString().trim();
    final deptL = (loser['department'] ?? '').toString().trim();
    if ((deptW.isEmpty || deptW.toLowerCase() == 'unassigned' || deptW.toLowerCase() == 'unknown') && deptL.isNotEmpty) {
      merged['department'] = deptL;
    }

    // 6. Salary
    final salW = (merged['currentSalary'] as num?)?.toDouble() ?? (merged['baseSalary'] as num?)?.toDouble() ?? 0.0;
    final salL = (loser['currentSalary'] as num?)?.toDouble() ?? (loser['baseSalary'] as num?)?.toDouble() ?? 0.0;
    if (salW <= 0 && salL > 0) {
      merged['currentSalary'] = salL;
      merged['baseSalary'] = salL;
      merged['salary'] = salL;
      if (loser['salaryText'] != null) merged['salaryText'] = loser['salaryText'];
    }

    // 7. Camps & Sessions (Union)
    final branch = (merged['branchId'] ?? loser['branchId'] ?? '').toString().toLowerCase().trim();
    if (branch.isNotEmpty && !CampSessionService.hasCampsForBranch(branch) && !CampSessionService.isKarachiFamily(branch)) {
      merged.remove('camps');
      merged['camp'] = '';
      merged['sessions'] = <dynamic>[];
    } else {
      final campsW = getEmployeeCamps(merged);
      final campsL = getEmployeeCamps(loser);
      final allCamps = {...campsW, ...campsL}.toList();
      if (allCamps.isNotEmpty) {
        merged['camps'] = allCamps;
        merged['camp'] = allCamps.length == 1 ? allCamps.first : 'Multiple Camps';
      }
    }

    final sessW = (merged['sessions'] is List) ? List<dynamic>.from(merged['sessions']) : <dynamic>[];
    final sessL = (loser['sessions'] is List) ? List<dynamic>.from(loser['sessions']) : <dynamic>[];
    final seenSessions = <String>{};
    final combinedSessions = <dynamic>[];
    for (final s in [...sessW, ...sessL]) {
      if (s is Map) {
        final key = '${s['camp']}_${s['session']}'.toLowerCase();
        if (!seenSessions.contains(key)) {
          seenSessions.add(key);
          combinedSessions.add(s);
        }
      }
    }
    if (combinedSessions.isNotEmpty) {
      merged['sessions'] = combinedSessions;
    }

    final shW = (merged['shiftHours'] ?? merged['workingHours'] ?? '').toString().trim();
    final shL = (loser['shiftHours'] ?? loser['workingHours'] ?? '').toString().trim();
    if (shW.isEmpty && shL.isNotEmpty) {
      merged['shiftHours'] = shL;
      merged['workingHours'] = shL;
    } else if (shW.isNotEmpty && shL.isNotEmpty && shW != shL) {
      if (!shW.contains(shL)) {
        merged['shiftHours'] = '$shW | $shL';
        merged['workingHours'] = '$shW | $shL';
      }
    }

    // 8. Contact, CNIC, Bank
    for (final field in ['phone', 'contact', 'contactNumber', 'alternatePhone', 'cnic', 'bankName', 'bankAccount', 'profilePictureUrl', 'profilePicturePath']) {
      final vW = (merged[field] ?? '').toString().trim();
      final vL = (loser[field] ?? '').toString().trim();
      if ((vW.isEmpty || vW == 'N/A') && vL.isNotEmpty && vL != 'N/A') {
        merged[field] = loser[field];
      }
    }

    // 9. Status & Activity (If either is Active, keep Active!)
    final activeW = merged['isActive'] == true || (merged['status']?.toString().toLowerCase() == 'active');
    final activeL = loser['isActive'] == true || (loser['status']?.toString().toLowerCase() == 'active');
    if (!activeW && activeL) {
      merged['isActive'] = true;
      merged['status'] = 'Active';
      merged['isOffboarded'] = false;
      merged.remove('offboardingDetails');
    }

    // 10. Advance Balance
    final advW = (merged['currentAdvanceBalance'] as num?)?.toDouble() ?? 0.0;
    final advL = (loser['currentAdvanceBalance'] as num?)?.toDouble() ?? 0.0;
    if (advL > advW) {
      merged['currentAdvanceBalance'] = advL;
    }

    return merged;
  }

  static List<Map<String, dynamic>> getEmployees(String branchId) {
    if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return const [];
    final list = <Map<String, dynamic>>[];
    final cleanBranch = branchId.trim().toLowerCase();
    final isGlobal = cleanBranch == 'all' || cleanBranch.isEmpty;

    // Pre-index outstanding loan balances once across the whole box (O(M) single pass)
    final advanceBalances = FinanceLoansStorage.getAllEmployeeOutstandingBalances();

    // In-memory deduplication index maps to guarantee each employee appears only ONCE,
    // and merging attributes if duplicate entries exist for the same individual.
    final localIdToIndex = <String, int>{};
    final remoteIdToIndex = <String, int>{};
    final cnicToIndex = <String, int>{};
    final nameToIndex = <String, int>{};

    for (final key in employeesBox.keys) {
      final val = employeesBox.get(key);
      if (val is! Map) continue;
      final record = Map<String, dynamic>.from(val);
      final keyStr = key.toString();
      if ((record['localId'] == null || record['localId'].toString().trim().isEmpty) &&
          (record['id'] == null || record['id'].toString().trim().isEmpty)) {
        record['localId'] = keyStr;
        record['id'] = keyStr;
        try {
          employeesBox.put(key, record);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#6'); }
      } else {
        record['localId'] ??= record['id'] ?? keyStr;
        record['id'] ??= record['localId'] ?? keyStr;
      }
      final role = (record['role'] ?? record['linkedUserRole'] ?? record['designation'] ?? '').toString().toLowerCase().trim();
      final dept = (record['department'] ?? record['linkedDepartment'] ?? '').toString().toLowerCase().trim();

      // Exclude Madrassa Guardians, Patients, System Servers, and non-employee system entities
      if (role.contains('guardian') ||
          role.contains('patient') ||
          dept.contains('guardian') ||
          dept.contains('patient') ||
          role.contains('server') ||
          dept.contains('server') ||
          role.contains('terminal') ||
          record['isEmployee'] == false ||
          record['isServerAccount'] == true) {
        continue;
      }

      // Exclude executive level leadership (CEO, Chairman, Directors, Global Admins, etc.) from branch payroll
      if (isExecutiveEmployee(record)) {
        continue;
      }

      // Exclude placeholder/unnamed ghost employees
      if (isPlaceholderEmployee(record)) {
        continue;
      }

      // Exclude offboarded, left, kicked, terminated, archived, or deleted employees
      final isActive = record['isActive'] as bool? ?? true;
      if (!isActive) continue;

      if (record['isDeleted'] == true || record['deleted'] == true) continue;

      final status = (record['status'] ?? record['employeeStatus'] ?? '').toString().trim().toLowerCase();
      if (status == 'left' ||
          status == 'offboarded' ||
          status == 'kicked' ||
          status == 'terminated' ||
          status == 'archived' ||
          status == 'inactive' ||
          status == 'deleted' ||
          status.contains('left') ||
          status.contains('offboard') ||
          status.contains('kick') ||
          status.contains('terminat')) {
        continue;
      }

      final empBranch = (record['branchId'] ?? '').toString().trim().toLowerCase();
      final empCamp = getEmployeeCamp(record).toLowerCase();

      if (!isGlobal && empBranch.isNotEmpty && empBranch != cleanBranch) {
        final empNameBranch = getBranchName(record['branchId']?.toString() ?? '').toLowerCase();
        final reqNameBranch = getBranchName(branchId).toLowerCase();
        final matchCanonical = empNameBranch == reqNameBranch;
        final matchClean = empBranch.replaceAll('branch_', '') == cleanBranch.replaceAll('branch_', '');
        final matchPrefix = empBranch.startsWith(cleanBranch) || cleanBranch.startsWith(empBranch);

        // Camp-specific filtering for Karachi (Strict isolation between Haji Camp and Saddar Camp)
        final reqIsHaji = cleanBranch.contains('haji');
        final reqIsSaddar = cleanBranch.contains('saddar') || cleanBranch.contains('kapaya');

        if (reqIsHaji && !isEmployeeInCamp(record, 'Haji Camp')) {
          continue;
        }
        if (reqIsSaddar && !isEmployeeInCamp(record, 'Saddar Camp')) {
          continue;
        }

        // Support multi-branch staff
        bool matchMulti = empBranch == 'all' || empBranch == 'global';
        if (!matchMulti) {
          // Karachi multi-camp family support ONLY when requesting generic Karachi (not a specific sub-camp)
          if (!reqIsHaji && !reqIsSaddar) {
            bool isKarachiFamily(String b) => b.contains('karachi') || b.contains('saddar') || b.contains('haji') || b.contains('kapaya');
            if (isKarachiFamily(empBranch) && isKarachiFamily(cleanBranch)) {
              matchMulti = true;
            }
          }
        }
        if (!matchMulti) {
          final allowed = record['allowedBranches'] ?? record['branches'];
          final cleanTarget = cleanBranch.replaceAll('branch_', '');
          if (allowed is List) {
            matchMulti = allowed.any((b) {
              final bStr = b.toString().toLowerCase().trim().replaceAll('branch_', '');
              return bStr == cleanTarget || bStr == 'all' || bStr == 'global';
            });
          } else if (allowed is String && allowed.isNotEmpty) {
            final bStr = allowed.toLowerCase().trim().replaceAll('branch_', '');
            matchMulti = bStr.contains(cleanTarget) || bStr == 'all' || bStr == 'global';
          }
        }

        if (!matchCanonical && !matchClean && !matchPrefix && !matchMulti) {
          continue;
        }
      }

      // Deduplication & Data Merging: prevent duplicates and unify all employee attributes
      final localId = (record['localId'] ?? record['id'] ?? '').toString().trim();
      final remoteId = (record['remoteId'] ?? '').toString().trim();
      final rawCnic = (record['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '').trim();
      final normName = (record['name'] ?? '').toString().toLowerCase().trim();
      final normDept = normalizeDepartment(record['department']?.toString());
      final nameKey = normName.isNotEmpty ? '$normName|$normDept|${empCamp.isNotEmpty ? empCamp : empBranch}' : '';

      int existingIdx = -1;
      if (localId.isNotEmpty && localIdToIndex.containsKey(localId)) {
        existingIdx = localIdToIndex[localId]!;
      } else if (remoteId.isNotEmpty && remoteIdToIndex.containsKey(remoteId)) {
        existingIdx = remoteIdToIndex[remoteId]!;
      } else if (rawCnic.length >= 8 && cnicToIndex.containsKey(rawCnic)) {
        existingIdx = cnicToIndex[rawCnic]!;
      } else if (normName.isNotEmpty) {
        if (nameToIndex.containsKey(nameKey)) {
          existingIdx = nameToIndex[nameKey]!;
        } else if (nameToIndex.containsKey(normName)) {
          existingIdx = nameToIndex[normName]!;
        }
      }

      if (existingIdx >= 0 && existingIdx < list.length) {
        // Merge duplicate employee record into existing in-memory profile
        // Compare updatedAt to ensure the most recently updated record takes precedence
        final existingRec = list[existingIdx];
        final existingUpdated = DateTime.tryParse(existingRec['updatedAt']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);
        final currentUpdated = DateTime.tryParse(record['updatedAt']?.toString() ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);
        final winner = currentUpdated.isAfter(existingUpdated) ? record : existingRec;
        final loser = currentUpdated.isAfter(existingUpdated) ? existingRec : record;

        final merged = _mergeEmployeeData(winner, loser);
        merged['currentAdvanceBalance'] = advanceBalances[merged['localId'] ?? localId] ?? list[existingIdx]['currentAdvanceBalance'] ?? 0.0;
        merged['camp'] = getEmployeeCamp(merged);
        final effectiveDept = (winner['department'] != null && winner['department'].toString().trim().isNotEmpty)
            ? winner['department']?.toString()
            : loser['department']?.toString();
        merged['department'] = normalizeDepartment(effectiveDept);
        list[existingIdx] = merged;

        // Register any additional identifiers from this duplicate
        if (localId.isNotEmpty) localIdToIndex[localId] = existingIdx;
        if (remoteId.isNotEmpty) remoteIdToIndex[remoteId] = existingIdx;
        if (rawCnic.length >= 8) cnicToIndex[rawCnic] = existingIdx;
        if (nameKey.isNotEmpty) nameToIndex[nameKey] = existingIdx;
        if (normName.isNotEmpty) nameToIndex[normName] = existingIdx;
        continue;
      }

      final newIdx = list.length;
      if (localId.isNotEmpty) localIdToIndex[localId] = newIdx;
      if (remoteId.isNotEmpty) remoteIdToIndex[remoteId] = newIdx;
      if (rawCnic.length >= 8) cnicToIndex[rawCnic] = newIdx;
      if (nameKey.isNotEmpty) nameToIndex[nameKey] = newIdx;
      if (normName.isNotEmpty) nameToIndex[normName] = newIdx;

      // Pre-indexed advance balance lookup (instant O(1))
      record['currentAdvanceBalance'] = advanceBalances[localId] ?? 0.0;
      record['camp'] = getEmployeeCamp(record);
      record['department'] = normDept;

      // Cleanse spurious camps/sessions for branches without camps
      final hasCamps = CampSessionService.hasCampsForBranch(empBranch) || CampSessionService.isKarachiFamily(empBranch);
      if (!hasCamps) {
        record['camps'] = <String>[];
        record['camp'] = '';
        record['sessions'] = <dynamic>[];
        if (record['allowedBranches'] is List) {
          record['allowedBranches'] = [empBranch.isNotEmpty ? empBranch : cleanBranch];
        }
      }

      list.add(record);
    }
    return list..sort((a, b) => (a['name']?.toString() ?? '').compareTo(b['name']?.toString() ?? ''));
  }

  static Map<String, dynamic>? getEmployee(String employeeId) {
    if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return null;
    final cleanId = employeeId.trim();
    if (cleanId.isEmpty) return null;

    dynamic val = employeesBox.get(cleanId);
    String resolvedKey = cleanId;

    if (val == null || val is! Map) {
      for (final k in employeesBox.keys) {
        final v = employeesBox.get(k);
        if (v is Map) {
          final loc = v['localId']?.toString().trim();
          final id = v['id']?.toString().trim();
          final emp = v['employeeId']?.toString().trim();
          final rem = v['remoteId']?.toString().trim();
          final pin = (v['pin'] ?? v['biometricPin'])?.toString().trim();
          final name = v['name']?.toString().trim().toLowerCase();

          if (loc == cleanId || id == cleanId || emp == cleanId || rem == cleanId || k.toString() == cleanId) {
            val = v;
            resolvedKey = k.toString();
            break;
          }
          if (pin != null && pin.isNotEmpty && pin == cleanId) {
            val = v;
            resolvedKey = k.toString();
            break;
          }
          if (name != null && name.isNotEmpty && cleanId.toLowerCase() == name) {
            val = v;
            resolvedKey = k.toString();
            break;
          }
        }
      }
    }

    if (val == null || val is! Map) return null;
    final record = Map<String, dynamic>.from(val);
    record['localId'] = (record['localId'] ?? record['id'] ?? resolvedKey).toString();
    record['id'] = (record['id'] ?? record['localId'] ?? resolvedKey).toString();
    record['currentAdvanceBalance'] = getAdvanceBalance(record['localId'] as String);

    final empBranch = (record['branchId'] ?? '').toString().trim().toLowerCase();
    final branchHasCamps = CampSessionService.hasCampsForBranch(empBranch) || CampSessionService.isKarachiFamily(empBranch);
    if (!branchHasCamps) {
      record['camps'] = <String>[];
      record['camp'] = '';
      record['sessions'] = <dynamic>[];
      if (record['allowedBranches'] is List) {
        record['allowedBranches'] = [empBranch];
      }
    }
    return record;
  }

  /// Retrieves comprehensive last recorded system data for an employee/user (last attendance punch, last app activity, loan balance, salary).
  static Map<String, dynamic> getLastRecordedDataForEmployee({
    String? employeeId,
    String? cnic,
    String? userId,
  }) {
    final cleanCnic = (cnic ?? '').replaceAll(RegExp(r'\D'), '');
    Map<String, dynamic>? emp;
    if (employeeId != null && employeeId.isNotEmpty) {
      emp = getEmployee(employeeId);
    }
    if (emp == null && cleanCnic.isNotEmpty) {
      for (final k in employeesBox.keys) {
        final raw = employeesBox.get(k);
        if (raw is Map) {
          final eCnic = (raw['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          if (eCnic.isNotEmpty && eCnic == cleanCnic) {
            emp = Map<String, dynamic>.from(raw);
            break;
          }
        }
      }
    }

    final empId = emp?['localId']?.toString() ?? emp?['employeeId']?.toString() ?? employeeId ?? '';
    final empName = emp?['name']?.toString() ?? 'Employee';
    final currentSalary = (emp?['currentSalary'] as num?)?.toDouble() ?? 0.0;
    final loanBalance = empId.isNotEmpty ? getAdvanceBalance(empId) : 0.0;
    final joiningDateStr = emp?['hireDate']?.toString() ?? emp?['joiningDate']?.toString() ?? emp?['createdAt']?.toString() ?? '';

    // Last Attendance Punch Lookup
    String lastAttendance = 'No attendance punches recorded yet';
    DateTime? lastPunchTime;
    try {
      if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
        final box = Hive.box(LocalStorageService.attendanceBox);
        for (final k in box.keys) {
          final raw = box.get(k);
          if (raw is Map) {
            final recEmpId = (raw['employeeId'] ?? raw['entityId'])?.toString();
            final recCnic = (raw['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
            final matches = (empId.isNotEmpty && recEmpId == empId) || (cleanCnic.isNotEmpty && recCnic == cleanCnic);
            if (matches) {
              final dStr = (raw['date'] ?? raw['timestamp'] ?? raw['createdAt'])?.toString();
              DateTime? punchDt;
              if (dStr != null) punchDt = DateTime.tryParse(dStr);

              if (punchDt != null) {
                if (lastPunchTime == null || punchDt.isAfter(lastPunchTime)) {
                  lastPunchTime = punchDt;
                  final inTime = raw['checkInTime'] ?? raw['morningCheckIn'] ?? raw['inTime'];
                  final outTime = raw['checkOutTime'] ?? raw['eveningCheckOut'] ?? raw['outTime'];
                  final status = raw['status'] ?? raw['attendance'] ?? 'Present';
                  final punchType = outTime != null ? 'Check-Out ($outTime)' : (inTime != null ? 'Check-In ($inTime)' : 'Marked $status');
                  lastAttendance = '${DateFormat('dd MMM yyyy').format(punchDt)} • $punchType';
                }
              }
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#7'); }

    // Last User / System Activity Lookup
    String lastActivity = 'No app logins recorded';
    String? uKey = userId ?? emp?['linkedUserId']?.toString();
    try {
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final uBox = Hive.box(LocalStorageService.usersBox);
        Map? uMap;
        if (uKey != null && uBox.containsKey(uKey)) {
          final raw = uBox.get(uKey);
          if (raw is Map) uMap = raw;
        } else if (cleanCnic.isNotEmpty) {
          for (final k in uBox.keys) {
            final raw = uBox.get(k);
            if (raw is Map) {
              final uCnic = ((raw['cnic'] ?? raw['identification']) ?? '').toString().replaceAll(RegExp(r'\D'), '');
              if (uCnic.isNotEmpty && uCnic == cleanCnic) {
                uMap = raw;
                break;
              }
            }
          }
        }
        if (uMap != null) {
          final lastSeen = uMap['lastSeen'] ?? uMap['lastLogin'] ?? uMap['updatedAt'];
          if (lastSeen != null) {
            final dt = DateTime.tryParse(lastSeen.toString());
            if (dt != null) {
              lastActivity = 'Active on ${DateFormat('dd MMM yyyy, hh:mm a').format(dt)} (@${uMap['username'] ?? 'User'})';
            } else {
              lastActivity = 'Last seen: $lastSeen';
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#8'); }

    return {
      'employeeId': empId,
      'name': empName,
      'role': emp?['role']?.toString() ?? emp?['designation']?.toString() ?? 'Staff',
      'branchId': emp?['branchId']?.toString() ?? 'Main Branch',
      'currentSalary': currentSalary,
      'loanBalance': loanBalance,
      'joiningDate': joiningDateStr,
      'lastAttendance': lastAttendance,
      'lastAttendanceDateTime': lastPunchTime?.toIso8601String(),
      'lastActivity': lastActivity,
    };
  }

  static Future<void> syncBiDirectionalOffboarding({
    String? employeeId,
    String? userId,
    String? cnic,
    required String performedBy,
    String? reason,
    String? detailedReason,
    DateTime? effectiveDate,
    String? effectiveTime,
    String? shiftMilestone,
    Map<String, dynamic>? lastRecordedData,
  }) async {
    final cleanCnic = (cnic ?? '').replaceAll(RegExp(r'\D'), '');
    final nowStr = _nowIso();

    final offboardingDetails = <String, dynamic>{
      'reason': reason ?? 'Offboarded',
      'detailedReason': detailedReason ?? '',
      'effectiveDate': (effectiveDate ?? DateTime.now()).toIso8601String(),
      'effectiveTime': effectiveTime ?? DateFormat('hh:mm a').format(DateTime.now()),
      'shiftMilestone': shiftMilestone ?? 'Immediate',
      'offboardedAt': nowStr,
      'offboardedBy': performedBy,
      'lastRecordedData': lastRecordedData ?? {},
    };

    // 1. Offboard & stop salary on Employee record
    Map<String, dynamic>? emp;
    String? empKey = employeeId;
    if (empKey != null && empKey.isNotEmpty) {
      final raw = employeesBox.get(empKey);
      if (raw is Map) emp = Map<String, dynamic>.from(raw);
    }
    if (emp == null && cleanCnic.isNotEmpty) {
      for (final k in employeesBox.keys) {
        final raw = employeesBox.get(k);
        if (raw is Map) {
          final eCnic = (raw['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
          if (eCnic.isNotEmpty && eCnic == cleanCnic) {
            emp = Map<String, dynamic>.from(raw);
            empKey = k.toString();
            break;
          }
        }
      }
    }

    if (emp != null && empKey != null) {
      emp['isActive'] = false;
      emp['status'] = 'offboarded';
      emp['isOffboarded'] = true;
      emp['syncStatus'] = 'pending';
      emp['offboardingStatus'] = reason ?? 'Offboarded';
      emp['offboardingDetails'] = offboardingDetails;
      emp['currentSalary'] = 0.0;
      emp['currentSalaryMinor'] = 0;
      emp['payrollStatus'] = 'Salary Stopped';
      emp['updatedAt'] = nowStr;
      await employeesBox.put(empKey, _sanitize(emp));
      await employeesBox.flush();

      // Automatically unenroll and remove biometric credential for terminated employee
      unawaited(ZkTecoNetworkService.deleteBiometricCredential(empKey, branchId: emp['branchId']?.toString()));

      // Enqueue sync for Firestore
      await LocalStorageService.enqueueSync({
        'type': 'save_employee',
        'branchId': emp['branchId']?.toString() ?? 'karachi',
        'localId': empKey,
        'data': emp,
      });

      // Broadcast over LAN
      try {
        RealtimeManager().sendMessage(RealtimeEvents.payload(
          type: RealtimeEvents.saveEmployee,
          branchId: emp['branchId']?.toString() ?? 'karachi',
          data: emp,
        ));
      } catch (e, st) { logQuiet(e, st, 'finance_local_storage#9'); }

      SyncService().triggerUpload();

      // Log offboarding action
      await logAction(
        branchId: emp['branchId']?.toString() ?? 'main',
        entityType: 'employee',
        entityId: empKey,
        action: 'offboard',
        performedBy: performedBy,
        reason: 'Offboarded ($reason): ${detailedReason ?? ''} | Effective: ${DateFormat('dd MMM yyyy').format(effectiveDate ?? DateTime.now())} ${effectiveTime ?? ''}',
      );
    }

    // 2. NOTE: Employee offboarding no longer revokes system user app access.
    //    Employees and users are independent entities. Revoking a user's app
    //    access must be done explicitly from the Users management screen.
    //    This prevents accidental lockouts when offboarding payroll-only records.
  }

  static DateTime? employeeUpdatedAt(Map data) {
    final v = data['updatedAt'];
    if (v is Timestamp) return v.toDate().toUtc();
    if (v is DateTime) return v.toUtc();
    if (v is String) return DateTime.tryParse(v)?.toUtc();
    return null;
  }

  /// One employee can sit under several branch documents (an old copy left after a
  /// transfer, or written under the uploading PC's branch). The download used to take
  /// whichever branch answered last, so an old copy (old branch, old details) won at random
  /// and "came back" after a fix. Keeps one document per employee: the newest `updatedAt`;
  /// on a tie the one stored under the branch its own `branchId` names.
  static List<T> pickNewestEmployeeDocs<T extends DocumentSnapshot<Map<String, dynamic>>>(List<T> docs) {
    final best = <String, T>{};
    for (final doc in docs) {
      final data = doc.data();
      if (data == null) continue;
      final id = (data['localId'] as String?) ?? doc.id;
      final cur = best[id];
      if (cur == null) {
        best[id] = doc;
        continue;
      }
      final a = employeeUpdatedAt(data);
      final b = employeeUpdatedAt(cur.data() ?? const {});
      if (a != null && (b == null || a.isAfter(b))) {
        best[id] = doc;
      } else if (a == b || (a == null && b == null)) {
        String clean(Object? s) => LocalStorageService.sanitizeBranchId(s?.toString(), fallback: '');
        final docHome = clean(data['branchId']) == clean(doc.reference.parent.parent?.id);
        final curHome = clean(cur.data()?['branchId']) == clean(cur.reference.parent.parent?.id);
        if (docHome && !curHome) best[id] = doc;
      }
    }
    return best.values.toList();
  }

  /// Removes from this PC every employee on the shared deleted list (and their PIN mapping).
  static Future<int> removeDeletedEmployeesLocally([Set<String>? ids]) async {
    final deleted = ids ?? DeletedRecords.ids(DeletedRecords.employee);
    if (deleted.isEmpty || !Hive.isBoxOpen(LocalStorageService.employeesBox)) return 0;
    final box = employeesBox;
    final drop = <dynamic>[];
    for (final key in box.keys) {
      final v = box.get(key);
      final id = v is Map ? (v['localId'] ?? v['id'] ?? key).toString().trim() : key.toString();
      if (deleted.contains(id) || deleted.contains(key.toString())) drop.add(key);
    }
    if (drop.isEmpty) return 0;
    await box.deleteAll(drop);
    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      await Hive.box(LocalStorageService.biometricCredentialsBox).deleteAll(drop);
    }
    return drop.length;
  }

  static Future<void> deleteEmployeePermanently({
    required String branchId,
    required String employeeId,
    required String performedBy,
  }) async {
    final emp = getEmployee(employeeId);
    await syncBiDirectionalOffboarding(
      employeeId: employeeId,
      cnic: emp?['cnic']?.toString(),
      performedBy: performedBy,
    );

    await addDeletedEmployeeTombstone(employeeId);
    unawaited(ZkTecoNetworkService.deleteBiometricCredential(employeeId, branchId: branchId));

    await employeesBox.delete(employeeId);
    await employeesBox.flush();

    // Drop any upload of this employee still waiting in the queue: uploaded after the
    // delete, it re-created the cloud document and the employee came back on every PC.
    await LocalStorageService.removeQueuedSyncItems(
      types: const {'save_employee'},
      matches: (item) =>
          (item['localId'] ?? (item['data'] is Map ? (item['data']['localId'] ?? item['data']['id']) : null))
              ?.toString()
              .trim() ==
          employeeId.trim(),
    );

    // 'permanent' = a real delete (marks the shared deleted list). A delete_employee
    // without it is a branch transfer removing the old branch's copy only.
    await LocalStorageService.enqueueSync({
      'type': 'delete_employee',
      'branchId': branchId,
      'localId': employeeId,
      'permanent': true,
    });

    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.deleteEmployee,
        branchId: branchId,
        data: {'localId': employeeId, 'permanent': true},
      ));
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#10'); }

    SyncService().triggerUpload();

    await logAction(
      branchId: branchId,
      entityType: 'employee',
      entityId: employeeId,
      action: 'delete',
      performedBy: performedBy,
      reason: 'Permanently deleted employee profile & revoked linked app access.',
    );
  }

  static List<Map<String, dynamic>> getOffboardedEmployees(String branchId) {
    if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return [];
    final box = employeesBox;
    final cleanBranch = branchId.toLowerCase().trim();
    final isGlobal = cleanBranch.isEmpty || cleanBranch == 'all' || cleanBranch == 'global';
    // The loan balance is worked out from the loans when shown (the stored copy is
    // not updated by repayments; 2026-12-05), as getEmployees / getEmployee do.
    final balances = FinanceLoansStorage.getAllEmployeeOutstandingBalances();

    return box.values
        .whereType<Map>()
        .map((v) {
          final emp = Map<String, dynamic>.from(v);
          final id = (emp['localId'] ?? emp['id'] ?? '').toString();
          emp['currentAdvanceBalance'] = balances[id] ?? 0.0;
          return emp;
        })
        .where((emp) {
          final bId = (emp['branchId'] ?? '').toString().toLowerCase().trim();
          if (!isGlobal && bId.isNotEmpty && bId != cleanBranch) return false;
          if (emp['isDeleted'] == true || emp['deleted'] == true) return false;

          final isActive = emp['isActive'] as bool? ?? true;
          final isOffboarded = emp['isOffboarded'] == true;
          final status = (emp['status'] ?? emp['employeeStatus'] ?? '').toString().toLowerCase().trim();

          return !isActive || isOffboarded || status.contains('offboard') || status.contains('left') || status.contains('terminat');
        })
        .toList();
  }

  static Future<void> reinstateEmployee(String employeeId, {required String performedBy}) async {
    final raw = employeesBox.get(employeeId);
    if (raw == null || raw is! Map) return;
    final emp = Map<String, dynamic>.from(raw);

    final nowStr = _nowIso();
    emp['isActive'] = true;
    emp['status'] = 'Active';
    emp['isOffboarded'] = false;
    emp['offboardingStatus'] = null;
    emp['payrollStatus'] = 'Active';
    emp['updatedAt'] = nowStr;

    final lastRec = emp['offboardingDetails'] is Map ? emp['offboardingDetails']['lastRecordedData'] : null;
    if (lastRec is Map && lastRec['currentSalary'] != null) {
      final sal = (lastRec['currentSalary'] as num).toDouble();
      if (sal > 0) {
        emp['currentSalary'] = sal;
        emp['currentSalaryMinor'] = (sal * 100).toInt();
      }
    }

    await employeesBox.put(employeeId, _sanitize(emp));
    await employeesBox.flush();

    final branchId = emp['branchId']?.toString() ?? 'karachi';
    await LocalStorageService.enqueueSync({
      'type': 'save_employee',
      'branchId': branchId,
      'localId': employeeId,
      'data': emp,
    });

    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.saveEmployee,
        branchId: branchId,
        data: emp,
      ));
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#11'); }

    SyncService().triggerUpload();

    await logAction(
      branchId: branchId,
      entityType: 'employee',
      entityId: employeeId,
      action: 'reinstate',
      performedBy: performedBy,
      reason: 'Reinstated offboarded employee back to active staff',
    );
  }

  /// Returns all known branches including defaults and custom branches.
  static List<Map<String, dynamic>> getAllKnownBranches([List<Map<String, dynamic>>? fallback]) {
    final list = getAllBranches(fallback ?? []);
    try {
      if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
        for (final val in BranchRecords.all()) {
          {
            final id = (val['id'] ?? '').toString().trim();
            final name = (val['name'] ?? id).toString().trim();
            if (id.isNotEmpty && id.toLowerCase() != 'all' && id.toLowerCase() != 'global') {
              if (!list.any((b) => (b['id'] ?? '').toString().toLowerCase() == id.toLowerCase())) {
                list.add({'id': id, 'name': name.isNotEmpty ? name : id});
              }
            }
          }
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#12'); }
    final defaults = [
      {'id': 'karachi', 'name': 'Karachi'},
      {'id': 'gujrat', 'name': 'Gujrat'},
      {'id': 'sialkot', 'name': 'Sialkot'},
      {'id': 'rawalpindi', 'name': 'Rawalpindi'},
    ];
    for (final d in defaults) {
      if (!list.any((b) => (b['id'] ?? '').toString().toLowerCase() == d['id'])) {
        list.add(d);
      }
    }
    return list.where((b) {
      final id = b['id']?.toString().toLowerCase() ?? '';
      return id != 'karachi-2' && id != 'karachi2';
    }).toList();
  }

  /// Removes all employees from local storage (Hive) and enqueues deletion commands
  /// for Firestore sync so they are removed when cloud is reachable.
  static Future<int> deleteAllEmployeesAndEnqueue({String performedBy = 'Admin'}) async {
    int count = 0;
    final keys = List.from(employeesBox.keys);
    for (final key in keys) {
      final val = employeesBox.get(key);
      String bId = 'karachi';
      if (val is Map) {
        bId = LocalStorageService.sanitizeBranchId(val['branchId']?.toString(), fallback: 'karachi');
      }
      final empId = key.toString();

      // Enqueue sync delete for Firestore
      await addDeletedEmployeeTombstone(empId);
      await LocalStorageService.enqueueSync({
        'type': 'delete_employee',
        'branchId': bId,
        'localId': empId,
        'employeeId': empId,
        'permanent': true,
      });

      await employeesBox.delete(key);
      count++;
    }
    await employeesBox.flush();

    SyncService().triggerUpload();

    await logAction(
      branchId: 'karachi',
      entityType: 'employee',
      entityId: 'all',
      action: 'delete_all',
      performedBy: performedBy,
      reason: 'Cleared all local employee records and queued cloud sync deletions.',
    );

    return count;
  }

  /// Identifies whether an employee record is an unconfigured ghost/placeholder
  /// (e.g. named 'Employee', 'Staff', 'Unknown', 'Staff PIN ...' without a real CNIC).
  static bool isPlaceholderEmployee(Map<dynamic, dynamic> emp) {
    final rawName = (emp['name'] ?? emp['employeeName'] ?? '').toString().trim().toLowerCase();
    final cnic = (emp['cnic'] ?? emp['identification'] ?? '').toString().trim();
    final role = (emp['role'] ?? emp['designation'] ?? '').toString().trim().toLowerCase();

    final isPlaceholderName = rawName.isEmpty ||
        rawName == 'employee' ||
        rawName == 'staff' ||
        rawName == 'unknown' ||
        rawName == 'null' ||
        rawName.startsWith('employee ') ||
        rawName.startsWith('staff pin') ||
        rawName.startsWith('staff (');

    final isPlaceholderCnic = cnic.isEmpty ||
        cnic == '00000-0000000-0' ||
        cnic.startsWith('00000') ||
        cnic.replaceAll(RegExp(r'\D'), '').isEmpty;

    return isPlaceholderName && (isPlaceholderCnic || role.startsWith('staff pin'));
  }

  /// Scans and permanently purges unknown/placeholder employee records (e.g. named 'Employee',
  /// 'Staff', 'Unknown', empty name, or placeholder auto-assigned biometric pins without real identity).
  /// Deletes them locally from Hive, frees their biometric credentials, and enqueues cloud sync deletions for their real branch.
  static Future<int> purgeUnknownPlaceholderEmployees({
    String? branchId,
    String performedBy = 'Admin',
  }) async {
    int count = 0;
    final keys = List.from(employeesBox.keys);
    final cleanBranch = (branchId != null && LocalStorageService.isValidBranchId(branchId))
        ? LocalStorageService.sanitizeBranchId(branchId)
        : null;

    final credBox = Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)
        ? Hive.box(LocalStorageService.biometricCredentialsBox)
        : null;

    for (final key in keys) {
      final val = employeesBox.get(key);
      if (val is! Map) continue;
      final emp = Map<String, dynamic>.from(val);
      final empBranch = LocalStorageService.sanitizeBranchId(emp['branchId']?.toString(), fallback: cleanBranch ?? 'karachi');
      if (cleanBranch != null && empBranch != cleanBranch) {
        continue;
      }

      final empId = (emp['localId'] ?? emp['id'] ?? key).toString();

      if (isPlaceholderEmployee(emp)) {
        // 1. Enqueue sync delete for Firestore in proper branch
        await LocalStorageService.enqueueSync({
          'type': 'delete_employee',
          'branchId': empBranch,
          'localId': empId,
          'employeeId': empId,
          'permanent': true,
        });
        await addDeletedEmployeeTombstone(empId);

        // 2. Remove biometric credentials for this entity so the hardware PIN is freed
        if (credBox != null) {
          final credKeysToDelete = <dynamic>[];
          for (final cKey in credBox.keys) {
            final cVal = credBox.get(cKey);
            if (cVal is Map && (cVal['entityId']?.toString() == empId || cKey.toString() == empId)) {
              credKeysToDelete.add(cKey);
            }
          }
          for (final cKey in credKeysToDelete) {
            await credBox.delete(cKey);
          }
        }

        // 4. Delete from local Hive employeesBox
        await employeesBox.delete(key);
        count++;
      }
    }

    if (count > 0) {
      await employeesBox.flush();
      if (credBox != null) await credBox.flush();
      SyncService().triggerUpload();

      await logAction(
        branchId: cleanBranch ?? 'karachi',
        entityType: 'employee',
        entityId: 'unknown_placeholders',
        action: 'purge_unknown_employees',
        performedBy: performedBy,
        reason: 'Purged $count unknown placeholder employee records.',
      );
    }

    return count;
  }

  // ── Salary History Operations ─────────────────────────────────────────────
  static Future<String> saveSalaryHistory({
    required String branchId,
    required String employeeId,
    required double amount,
    required DateTime effectiveDate,
    required String reason,
    required String approvedBy,
    required String performedBy,
    /// The salary before this change. Pass it when the employee record was already
    /// saved with the new salary (the form does), or the old figure is lost.
    double? oldAmount,
  }) async {
    final localId = _newLocalId();
    final now = _nowIso();

    // Check if retroactive
    final isRetroactive = effectiveDate.isBefore(DateTime.now());

    final empBefore = getEmployee(employeeId);
    final oldSalary = oldAmount ??
        (empBefore != null ? getSalaryRateForDayWithHistory(getSalaryHistory(employeeId), empBefore, effectiveDate.subtract(const Duration(days: 1))) : amount);
    final changeType = getSalaryHistory(employeeId).isEmpty
        ? 'initial'
        : (amount > oldSalary ? 'increment' : (amount < oldSalary ? 'decrement' : 'no_change'));

    // Period Lock Check
    final monthKey = DateFormat('yyyy-MM').format(effectiveDate);
    final isLocked = Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_$monthKey') == true;
    if (isLocked) {
      throw Exception('Salary changes are blocked: the period $monthKey is closed and locked.');
    }

    final historyRecord = {
      'id': localId,
      'localId': localId,
      'remoteId': null,
      'updatedAt': now,
      'syncStatus': 'pending',
      'lastSyncedAt': null,
      'amount': amount,
      'rateMinor': (amount * 100).round(),
      'currency': 'PKR',
      'eventVersion': 1,
      'effectiveDate': effectiveDate.toIso8601String(),
      'reason': reason,
      'isRetroactive': isRetroactive,
      'approvedBy': approvedBy,
      'createdAt': now,
      // Trail (2026-12-03): who, from what, to what.
      'employeeId': employeeId,
      'oldAmount': oldSalary,
      'oldRateMinor': (oldSalary * 100).round(),
      'changeAmount': amount - oldSalary,
      'changeType': changeType,
      'performedBy': performedBy,
    };

    final sanitizedHistory = _sanitize(historyRecord);
    final historyKey = '${employeeId}_$localId';
    await salaryHistoryBox.put(historyKey, sanitizedHistory);
    await salaryHistoryBox.flush();

    // Update parent employee cached currentSalary
    final emp = getEmployee(employeeId);
    if (emp != null) {
      // Salary in force TODAY: a future-dated increment (e.g. 1 Jan next year)
      // must not change the current salary before its date (2026-12-03).
      final double latestDouble = currentSalaryOf(emp);
      
      emp['currentSalary'] = latestDouble;
      emp['currentSalaryMinor'] = (latestDouble * 100).round();
      // Dated so other PCs take this copy (download keeps the newest updatedAt).
      emp['updatedAt'] = DateTime.now().toUtc().toIso8601String();

      await employeesBox.put(employeeId, _sanitize(emp));
      await employeesBox.flush();

      // Queue update to employee too
      await LocalStorageService.enqueueSync({
        'type': 'save_employee',
        'branchId': emp['branchId'],
        'localId': employeeId,
        'data': _sanitize(emp),
      });
    }

    // Queue Sync for Salary History
    await LocalStorageService.enqueueSync({
      'type': 'save_salary_history',
      'branchId': branchId,
      'employeeId': employeeId,
      'historyId': localId,
      'data': sanitizedHistory,
    });

    // Logging Audit Trail
    await logAction(
      branchId: branchId,
      entityType: 'salary_history',
      entityId: employeeId,
      action: 'create',
      performedBy: performedBy,
      approvedBy: approvedBy,
      reason: '$reason (Rate: PKR $amount, Effective: ${DateFormat('yyyy-MM-dd').format(effectiveDate)})',
      rawData: sanitizedHistory,
    );

    // Compute retroactive arrears
    if (isRetroactive && emp != null) {
      await computeAndLogRetroactiveArrears(
        branchId: branchId,
        employeeId: employeeId,
        employeeName: emp['name']?.toString() ?? 'Unknown',
        newSalary: amount,
        oldSalary: oldSalary,
        effectiveDate: effectiveDate,
        approvedBy: approvedBy,
        performedBy: performedBy,
      );
    }

    return localId;
  }

  /// The salary in force today, from the salary trail (future-dated entries wait
  /// for their date); the employee's own figure when there is no trail.
  static double currentSalaryOf(Map<String, dynamic> emp) {
    final id = (emp['localId'] ?? emp['id'] ?? '').toString();
    final history = id.isEmpty ? const <Map<String, dynamic>>[] : getSalaryHistory(id);
    return getSalaryRateForDayWithHistory(history, emp, DateTime.now());
  }

  static double _historyAmount(Map<String, dynamic> h) {
    final amt = h['amount'];
    if (amt is num) return amt.toDouble();
    final minor = h['rateMinor'] ?? h['amountMinor'];
    if (minor is num) return minor.toDouble() / 100.0;
    return 0.0;
  }

  static List<Map<String, dynamic>> getSalaryHistory(String employeeId) {
    final list = <Map<String, dynamic>>[];
    final prefix = '${employeeId}_';

    for (final key in salaryHistoryBox.keys) {
      if (key.toString().startsWith(prefix)) {
        final val = salaryHistoryBox.get(key);
        if (val is Map) {
          list.add(Map<String, dynamic>.from(val));
        }
      }
    }
    // Sort descending by effectiveDate
    return list..sort((a, b) {
      final da = a['effectiveDate']?.toString() ?? '';
      final db = b['effectiveDate']?.toString() ?? '';
      return db.compareTo(da);
    });
  }

  static double getSalaryRateForDay(String employeeId, DateTime date) {
    final history = getSalaryHistory(employeeId);
    final emp = getEmployee(employeeId);
    return getSalaryRateForDayWithHistory(history, emp, date);
  }

  /// High-performance salary rate lookup using pre-fetched salary history to eliminate repetitive box scans.
  static double getSalaryRateForDayWithHistory(List<Map<String, dynamic>> history, Map<String, dynamic>? emp, DateTime date) {
    if (history.isEmpty) {
      if (emp == null) return 0.0;
      if (emp['currentSalary'] != null) {
        return (emp['currentSalary'] as num).toDouble();
      }
      if (emp['currentSalaryMinor'] != null) {
        return (emp['currentSalaryMinor'] as num).toDouble() / 100.0;
      }
      return 0.0;
    }

    final targetDate = DateTime(date.year, date.month, date.day);

    for (final h in history) {
      final effDateStr = h['effectiveDate']?.toString();
      if (effDateStr == null) continue;
      final effDate = DateTime.tryParse(effDateStr);
      if (effDate == null) continue;

      final effDay = DateTime(effDate.year, effDate.month, effDate.day);
      if (effDay.isBefore(targetDate) || effDay.isAtSameMomentAs(targetDate)) {
        return _historyAmount(h);
      }
    }

    // Before the first entry: the salary that entry replaced (its oldAmount),
    // not the new one, so old months keep their old rate.
    final first = history.last;
    final old = first['oldAmount'];
    if (old is num && first['changeType'] != 'initial') return old.toDouble();
    return _historyAmount(first);
  }


  // Helper to find salary rate active for a specific monthKey
  static double getSalaryRateForMonth(String employeeId, String monthKey) {
    final parts = monthKey.split('-');
    final yr = int.parse(parts[0]);
    final mo = int.parse(parts[1]);
    final target = DateTime(yr, mo + 1, 0, 23, 59, 59); // end of that month
    return getSalaryRateForDay(employeeId, target);
  }

  // ── Retroactive Arrears Computations ──────────────────────────────────────
  static Future<void> computeAndLogRetroactiveArrears({
    required String branchId,
    required String employeeId,
    required String employeeName,
    required double newSalary,
    required double oldSalary,
    required DateTime effectiveDate,
    required String approvedBy,
    required String performedBy,
  }) async {
    final today = DateTime.now();
    DateTime checkDate = DateTime(effectiveDate.year, effectiveDate.month, 15);
    final limitDate = DateTime(today.year, today.month, 1);
    
    double totalArrears = 0.0;
    final List<String> affectedMonths = [];

    // Loop through each month between effectiveDate and current payroll month
    while (checkDate.isBefore(limitDate)) {
      final mKey = DateFormat('yyyy-MM').format(checkDate);
      
      // Check if there is an existing payout ledger entry for this month
      final payouts = salaryLedgerBox.values.where((val) {
        if (val is! Map) return false;
        final entry = Map<String, dynamic>.from(val);
        return entry['employeeId'] == employeeId &&
               entry['monthKey'] == mKey &&
               entry['type'] == 'payout' &&
               entry['isVoided'] != true;
      }).toList();

      if (payouts.isNotEmpty) {
        final delta = newSalary - oldSalary;
        if (delta > 0) {
          totalArrears += delta;
          affectedMonths.add(mKey);
        }
      }

      checkDate = DateTime(checkDate.year, checkDate.month + 1, 15);
    }

    if (totalArrears > 0) {
      // Create an arrears payment ledger entry
      final ledgerId = _newLocalId();
      final now = _nowIso();

      final record = {
        'id': ledgerId,
        'localId': ledgerId,
        'remoteId': null,
        'updatedAt': now,
        'syncStatus': 'pending',
        'employeeId': employeeId,
        'employeeName': employeeName,
        'type': 'arrears_payment',
        'amount': totalArrears,
        'amountMinor': (totalArrears * 100).round(),
        'advanceDeductionsMinor': 0,
        'absenceDeductionsMinor': 0,
        'otherDeductionsMinor': 0,
        'advanceAddedMinor': 0,
        'currency': 'PKR',
        'periodLocked': false,
        'eventVersion': 1,
        'correctsId': null,
        'monthKey': DateFormat('yyyy-MM').format(today),
        'date': now,
        'advanceDeductions': 0.0,
        'absenceDeductions': 0.0,
        'otherDeductions': 0.0,
        'advanceAdded': 0.0,
        'paymentMethod': 'bank_transfer',
        'note': 'Retroactive arrears computed for months: ${affectedMonths.join(", ")}',
        'recordedBy': performedBy,
        'approvedBy': approvedBy,
        'createdAt': now,
        'isVoided': false,
        'voidedBy': null,
        'voidedAt': null,
        'voidReason': null,
      };

      final sanitized = _sanitize(record);
      await salaryLedgerBox.put(ledgerId, sanitized);
      await salaryLedgerBox.flush();

      // Mirror to sync
      await LocalStorageService.enqueueSync({
        'type': 'save_salary_ledger',
        'branchId': branchId,
        'recordId': ledgerId,
        'data': sanitized,
      });

      // Audit Log
      await logAction(
        branchId: branchId,
        entityType: 'salary_ledger',
        entityId: ledgerId,
        action: 'create',
        performedBy: performedBy,
        approvedBy: approvedBy,
        reason: 'Arrears of PKR $totalArrears generated retroactively for months: ${affectedMonths.join(", ")}',
        rawData: sanitized,
      );
    }
  }

  // ── Attendance Operations ─────────────────────────────────────────────────
  static Future<String> saveAttendanceRecord({
    required String branchId,
    required Map<String, dynamic> data,
    required String performedBy,
  }) async {
    final employeeId = data['employeeId'] as String;
    final dateStr = data['date'] as String; // YYYY-MM-DD
    
    // Period Lock Check
    final monthKey = dateStr.substring(0, 7);
    final isLocked = Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_$monthKey') == true;
    if (isLocked) {
      throw Exception('Attendance changes are blocked: the period $monthKey is closed and locked.');
    }

    final attendanceKey = '${employeeId}_$dateStr';
    final now = _nowIso();

    // Look for existing record under direct key, PIN key, or alternative employee keys
    Map<String, dynamic>? existingRecord;
    final direct = attendanceBox.get(attendanceKey);
    if (direct is Map) {
      existingRecord = Map<String, dynamic>.from(direct);
    }

    final emp = getEmployee(employeeId);
    final pin = (emp?['biometricPin'] ?? emp?['pin'] ?? '').toString().trim();
    final altId = emp?['id']?.toString() ?? '';
    final obsoleteKeys = <dynamic>[];

    if (pin.isNotEmpty) {
      final pinKey = '${pin}_$dateStr';
      final pinVal = attendanceBox.get(pinKey);
      if (pinVal is Map) {
        existingRecord = mergeAttendanceRecordMaps(existingRecord, Map<String, dynamic>.from(pinVal));
        if (pinKey != attendanceKey) obsoleteKeys.add(pinKey);
      }
    }

    if (altId.isNotEmpty && altId != employeeId) {
      final altKey = '${altId}_$dateStr';
      final altVal = attendanceBox.get(altKey);
      if (altVal is Map) {
        existingRecord = mergeAttendanceRecordMaps(existingRecord, Map<String, dynamic>.from(altVal));
        if (altKey != attendanceKey) obsoleteKeys.add(altKey);
      }
    }

    // Merge incoming data with existing record to avoid wiping punches, shifts, or notes
    final merged = mergeAttendanceRecordMaps(existingRecord, data) ?? Map<String, dynamic>.from(data);
    merged['localId'] = attendanceKey;
    merged['employeeId'] = employeeId;
    merged['date'] = dateStr;
    merged['branchId'] = branchId;
    if (data.containsKey('status') && data['status'] != null) {
      merged['status'] = data['status'];
    }
    if (data.containsKey('leaveType')) {
      merged['leaveType'] = data['leaveType'];
    }
    if (data.containsKey('checkInTime')) {
      merged['checkInTime'] = data['checkInTime'];
      merged['arrivalTime'] = data['checkInTime'];
    }
    if (data.containsKey('checkOutTime')) {
      merged['checkOutTime'] = data['checkOutTime'];
      merged['departureTime'] = data['checkOutTime'];
    }
    if (data.containsKey('lastPunchTime')) {
      merged['lastPunchTime'] = data['lastPunchTime'];
    }
    if (data.containsKey('manualOverride')) {
      merged['manualOverride'] = data['manualOverride'];
    }
    // A save from Office itself carries no source. When the day was last written from a
    // madrassa / School teacher screen, Office is now the last writer: mark it so the
    // teacher screens follow Office and never write over it (StaffAttendanceLink).
    if (!data.containsKey('source')) {
      final prev = (merged['source'] ?? '').toString().toLowerCase();
      if (prev == 'madrassa' || prev == 'school') merged['source'] = 'office';
    }
    // Automatic on-time / late detection from first punch vs shiftStartTime + graceMinutes
    if (merged['manualOverride'] != true) {
      final firstPunch = (merged['checkInTime'] ?? merged['arrivalTime'])?.toString();
      final shiftStart = emp?['shiftStartTime']?.toString();
      final grace = (emp?['graceMinutes'] as num?)?.toInt() ?? DutyRules.defaultGraceMinutes;
      final onTime = DutyRules.isOnTimeArrival(
        firstPunchHHmm: firstPunch,
        shiftStartHHmm: shiftStart,
        graceMinutes: grace,
      );
      if (onTime != null) {
        merged['isLate'] = !onTime;
        final currentStatus = (merged['status'] ?? '').toString().toLowerCase();
        if (!onTime && (currentStatus.isEmpty || currentStatus == 'present')) {
          merged['status'] = 'late';
        }
      }
    }
    merged['remoteId'] = existingRecord?['remoteId'];
    merged['updatedAt'] = now;
    merged['syncStatus'] = 'pending';
    merged['pendingSync'] = true;
    // A changed record is not uploaded yet, even if the old copy was.
    merged['synced'] = false;
    merged['markedBy'] = performedBy;
    merged['markedAt'] ??= now;

    final sanitized = _sanitize(merged);
    await attendanceBox.put(attendanceKey, sanitized);
    for (final ok in obsoleteKeys) {
      await attendanceBox.delete(ok);
    }
    await attendanceBox.flush();

    // Invalidate app_flags sync markers so updated punches/checkouts are enqueued and uploaded
    if (Hive.isBoxOpen('app_flags')) {
      final flags = Hive.box('app_flags');
      await flags.delete('attendance_synced_$attendanceKey');
      await flags.delete('attendance_synced_${employeeId}_$dateStr');
    }

    // Mirror to sync
    await LocalStorageService.enqueueSync({
      'type': 'save_attendance_record',
      'branchId': branchId,
      'date': dateStr,
      'employeeId': employeeId,
      'localKey': attendanceKey,
      'data': sanitized,
      'pendingSync': true,
      'forceUpload': true,
    });
    unawaited(SyncService().triggerUpload(urgent: true));

    return attendanceKey;
  }

  static bool hasAttendanceDataForMonth(String employeeId, String monthKey) {
    final daysInMonth = getDaysInMonth(monthKey);
    for (var d = 1; d <= daysInMonth; d++) {
      final dd = d.toString().padLeft(2, '0');
      final key = '${employeeId}_$monthKey-$dd';
      if (attendanceBox.containsKey(key)) {
        return true;
      }
    }
    return false;
  }

  static List<Map<String, dynamic>> getAttendanceForDate(String branchId, String dateStr) {
    if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) return const [];
    final results = <Map<String, dynamic>>[];
    
    // Load all active employees and map their attendance
    final employees = getEmployees(branchId);
    for (final emp in employees) {
      final empId = (emp['localId'] ?? emp['id'] ?? '').toString();
      final altId = emp['id']?.toString() ?? '';
      final cred = ZkTecoNetworkService.getCredentialByEntityId(empId);
      final pin = (cred?.biometricPin.isNotEmpty == true 
          ? cred!.biometricPin.trim() 
          : (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim());
      final name = (emp['name'] ?? '').toString().trim().toLowerCase();
      
      dynamic att;
      if (empId.isNotEmpty) {
        att = attendanceBox.get('${empId}_$dateStr');
      }
      if (att == null && altId.isNotEmpty && altId != empId) {
        att = attendanceBox.get('${altId}_$dateStr');
      }

      // Search attendanceBox values for matching date, employeeId, pin, or name, merging all shift records
      Map<String, dynamic>? mergedAtt;
      if (att is Map) {
        mergedAtt = Map<String, dynamic>.from(att);
      }

      for (final v in AttendanceDayIndex.onDate(attendanceBox, dateStr)) {
        if (v is Map) {
          final recDate = v['date']?.toString() ?? '';
          if (recDate == dateStr) {
            final recEmpId = (v['employeeId'] ?? v['localId'] ?? v['id'])?.toString() ?? '';
            final recPin = (v['pin'] ?? v['biometricPin'])?.toString().trim() ?? '';
            final recName = (v['employeeName'] ?? v['name'])?.toString().trim().toLowerCase() ?? '';
            
            final matchId = empId.isNotEmpty && recEmpId == empId;
            final matchAltId = altId.isNotEmpty && recEmpId == altId;
            final isOtherExplicitEmp = recEmpId.isNotEmpty && recEmpId != empId && recEmpId != altId && getEmployee(recEmpId) != null;
            final matchPin = !isOtherExplicitEmp && pin.isNotEmpty && (recPin.isNotEmpty && (recPin == pin || (int.tryParse(pin) != null && int.tryParse(pin) == int.tryParse(recPin))) || recEmpId == pin);
            final matchName = !isOtherExplicitEmp && name.isNotEmpty && recName.isNotEmpty && recName == name;

            if (matchId || matchAltId || matchPin || matchName) {
              mergedAtt = mergeAttendanceRecordMaps(mergedAtt, Map<String, dynamic>.from(v));
            }
          }
        }
      }

      if (mergedAtt != null) {
        att = mergedAtt;
      }

      if (att is Map) {
        final rec = Map<String, dynamic>.from(att);
        rec['employeeId'] = empId;
        // Ensure presence is recognized if ANY punch times or shifts exist
        final hasPunch = _hasAnyPunch(rec);
        if (hasPunch && rec['status'] != 'late') {
          rec['status'] = 'present';
          rec['leaveType'] = null;
        }
        results.add(rec);
      } else {
        // Return default placeholder
        results.add({
          'employeeId': empId,
          'date': dateStr,
          'status': 'absent',
          'leaveType': null,
          'checkInTime': null,
          'arrivalTime': null,
          'checkOutTime': null,
          'departureTime': null,
          'note': null,
          'markedBy': 'System',
          'markedAt': _nowIso(),
        });
      }
    }
    return results;
  }

  static int getDaysInMonth(String monthKey) {
    final parts = monthKey.split('-');
    final year = int.parse(parts[0]);
    final month = int.parse(parts[1]);
    if (month == 2) {
      final isLeapYear = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
      return isLeapYear ? 29 : 28;
    }
    if ([4, 6, 9, 11].contains(month)) return 30;
    return 31;
  }

  /// High-performance helper to pre-fetch all holiday date strings for a branch, month, and department.
  /// Eliminates scanning financeHolidaysBox 30 times per employee.
  static Set<String> getHolidaysForBranchAndMonth({
    required String branchId,
    required String monthKey,
    String? department,
  }) {
    if (branchId.isEmpty || !Hive.isBoxOpen(LocalStorageService.financeHolidaysBox)) return const {};
    final holidays = <String>{};
    final prefix = '${branchId.toLowerCase().trim()}__hol__';
    final box = Hive.box(LocalStorageService.financeHolidaysBox);
    final cleanDept = (department ?? '').trim().toLowerCase();

    final parts = monthKey.split('-');
    if (parts.length < 2) return const {};
    final year = int.tryParse(parts[0]) ?? DateTime.now().year;
    final month = int.tryParse(parts[1]) ?? DateTime.now().month;
    final daysInMonth = DateTime(year, month + 1, 0).day;

    for (final key in box.keys) {
      if (!key.toString().startsWith(prefix)) continue;
      final raw = box.get(key);
      if (raw is! Map) continue;
      final record = Map<String, dynamic>.from(raw);
      final type = (record['type'] ?? 'adhoc').toString().toLowerCase();
      final isFixed = (type == 'static' || type == 'fixed' || record['isRecurringAnnual'] == true);

      final departments = record['departments'] is List
          ? List<String>.from(record['departments'] as List).map((d) => d.trim().toLowerCase()).toList()
          : <String>[];
      bool deptApplies = departments.isEmpty || departments.contains('all') || (cleanDept.isNotEmpty && departments.contains(cleanDept));
      if (!deptApplies) continue;

      if (isFixed) {
        final rawDate = record['date'];
        DateTime? recDate = rawDate is Timestamp ? rawDate.toDate() : (rawDate is String ? DateTime.tryParse(rawDate) : null);
        final recMonth = (record['recurringMonth'] as num?)?.toInt() ?? recDate?.month;
        final recDay = (record['recurringDay'] as num?)?.toInt() ?? recDate?.day;
        if (recMonth == month && recDay != null && recDay >= 1 && recDay <= daysInMonth) {
          holidays.add('$monthKey-${recDay.toString().padLeft(2, '0')}');
        }
      } else {
        final rawDate = record['date'];
        DateTime? recDate = rawDate is Timestamp ? rawDate.toDate() : (rawDate is String ? DateTime.tryParse(rawDate) : null);
        final rawEnd = record['endDate'];
        DateTime? endDate = rawEnd is Timestamp ? rawEnd.toDate() : (rawEnd is String && rawEnd.isNotEmpty ? DateTime.tryParse(rawEnd) : null);

        if (recDate != null) {
          if (endDate != null && endDate.isAfter(recDate)) {
            var curr = DateTime(recDate.year, recDate.month, recDate.day);
            final limit = DateTime(endDate.year, endDate.month, endDate.day);
            while (curr.isBefore(limit) || curr.isAtSameMomentAs(limit)) {
              final dStr = DateFormat('yyyy-MM-dd').format(curr);
              if (dStr.startsWith(monthKey)) holidays.add(dStr);
              curr = curr.add(const Duration(days: 1));
            }
          } else {
            final dStr = DateFormat('yyyy-MM-dd').format(recDate);
            if (dStr.startsWith(monthKey)) holidays.add(dStr);
          }
        }
      }
    }
    return holidays;
  }

  static bool isHoliday({
    required String branchId,
    String department = 'all',
    String role = 'all',
    required String dateStr,
    String? employeeId,
  }) {
    if (branchId.isEmpty) return false;
    if (!Hive.isBoxOpen(LocalStorageService.financeHolidaysBox)) return false;

    final targetDate = DateTime.tryParse(dateStr);
    if (targetDate == null) return false;

    final prefix = '${branchId.toLowerCase().trim()}__hol__';
    final box = Hive.box(LocalStorageService.financeHolidaysBox);
    final cleanDept = department.trim().toLowerCase();
    final cleanRole = role.trim().toLowerCase();
    final cleanBranch = branchId.trim().toLowerCase();

    for (final key in box.keys) {
      if (!key.toString().startsWith(prefix)) continue;
      final raw = box.get(key);
      if (raw is! Map) continue;

      final record = Map<String, dynamic>.from(raw);
      final type = (record['type'] ?? 'adhoc').toString().toLowerCase();
      final isFixed = (type == 'static' || type == 'fixed' || record['isRecurringAnnual'] == true);

      final rawDate = record['date'];
      DateTime? recDate;
      String? recDateStr;
      if (rawDate is Timestamp) {
        recDate = rawDate.toDate();
        recDateStr = DateFormat('yyyy-MM-dd').format(recDate);
      } else if (rawDate is String) {
        recDate = DateTime.tryParse(rawDate);
        recDateStr = recDate != null ? DateFormat('yyyy-MM-dd').format(recDate) : rawDate;
      }

      if (isFixed) {
        final recMonth = (record['recurringMonth'] as num?)?.toInt() ?? recDate?.month;
        final recDay = (record['recurringDay'] as num?)?.toInt() ?? recDate?.day;
        if (recMonth != null && recDay != null) {
          if (targetDate.month != recMonth || targetDate.day != recDay) continue;
        } else if (recDateStr != null && recDateStr.length >= 10) {
          if (dateStr.substring(5) != recDateStr.substring(5)) continue;
        } else {
          continue;
        }
      } else {
        final endDateRaw = record['endDate'];
        DateTime? endDate;
        if (endDateRaw is Timestamp) {
          endDate = endDateRaw.toDate();
        } else if (endDateRaw is String && endDateRaw.isNotEmpty) {
          endDate = DateTime.tryParse(endDateRaw);
        }

        if (recDate != null && endDate != null) {
          final t = DateTime(targetDate.year, targetDate.month, targetDate.day);
          final s = DateTime(recDate.year, recDate.month, recDate.day);
          final e = DateTime(endDate.year, endDate.month, endDate.day);
          if (t.isBefore(s) || t.isAfter(e)) continue;
        } else {
          if (recDateStr != dateStr) continue;
        }
      }

      // Department scope check
      final departments = record['departments'] is List
          ? List<String>.from(record['departments'] as List).map((d) => d.trim().toLowerCase()).toList()
          : <String>[];
      bool deptApplies = departments.isEmpty || departments.contains('all') || cleanDept == 'all' || departments.contains(cleanDept);
      if (!deptApplies) continue;

      // Role scope check
      final roles = record['roles'] is List
          ? List<String>.from(record['roles'] as List).map((r) => r.trim().toLowerCase()).toList()
          : <String>[];
      bool roleApplies = roles.isEmpty || roles.contains('all') || cleanRole == 'all' || roles.contains(cleanRole);
      if (!roleApplies) continue;

      // Working Employee Check (Duty on Holiday)
      if (employeeId != null && employeeId.isNotEmpty) {
        final workingEmps = record['workingEmployees'] is List
            ? List<String>.from(record['workingEmployees'] as List)
            : <String>[];
        if (workingEmps.contains(employeeId)) {
          return false; // This employee is designated to work on this holiday!
        }
      }

      // Exception Check (Departments/Employees operating on Holiday)
      final exceptions = record['exceptions'] is List
          ? List<dynamic>.from(record['exceptions'] as List)
          : [];
      
      bool isExcepted = false;
      for (final ex in exceptions) {
        if (ex is! Map) continue;
        final exBranch = ex['branchId']?.toString().trim().toLowerCase() ?? '';
        final exDept = ex['department']?.toString().trim().toLowerCase() ?? '';
        final exEmpId = ex['employeeId']?.toString().trim() ?? '';

        if (exEmpId.isNotEmpty && employeeId != null && exEmpId == employeeId) {
          isExcepted = true;
          break;
        }
        if ((exBranch == 'all' || exBranch == cleanBranch) && (exDept == cleanDept || exDept == 'all')) {
          isExcepted = true;
          break;
        }
      }

      if (isExcepted) continue;

      return true;
    }

    return false;
  }

  static Map<String, dynamic>? getHolidayForDate({
    required String branchId,
    String department = 'all',
    String role = 'all',
    required String dateStr,
    String? employeeId,
  }) {
    if (branchId.isEmpty || !Hive.isBoxOpen(LocalStorageService.financeHolidaysBox)) return null;

    final targetDate = DateTime.tryParse(dateStr);
    if (targetDate == null) return null;

    final prefix = '${branchId.toLowerCase().trim()}__hol__';
    final box = Hive.box(LocalStorageService.financeHolidaysBox);
    final cleanDept = department.trim().toLowerCase();
    final cleanRole = role.trim().toLowerCase();
    final cleanBranch = branchId.trim().toLowerCase();

    for (final key in box.keys) {
      if (!key.toString().startsWith(prefix)) continue;
      final raw = box.get(key);
      if (raw is! Map) continue;

      final record = Map<String, dynamic>.from(raw);
      final type = (record['type'] ?? 'adhoc').toString().toLowerCase();
      final isFixed = (type == 'static' || type == 'fixed' || record['isRecurringAnnual'] == true);

      final rawDate = record['date'];
      DateTime? recDate;
      String? recDateStr;
      if (rawDate is Timestamp) {
        recDate = rawDate.toDate();
        recDateStr = DateFormat('yyyy-MM-dd').format(recDate);
      } else if (rawDate is String) {
        recDate = DateTime.tryParse(rawDate);
        recDateStr = recDate != null ? DateFormat('yyyy-MM-dd').format(recDate) : rawDate;
      }

      if (isFixed) {
        final recMonth = (record['recurringMonth'] as num?)?.toInt() ?? recDate?.month;
        final recDay = (record['recurringDay'] as num?)?.toInt() ?? recDate?.day;
        if (recMonth != null && recDay != null) {
          if (targetDate.month != recMonth || targetDate.day != recDay) continue;
        } else if (recDateStr != null && recDateStr.length >= 10) {
          if (dateStr.substring(5) != recDateStr.substring(5)) continue;
        } else {
          continue;
        }
      } else {
        final endDateRaw = record['endDate'];
        DateTime? endDate;
        if (endDateRaw is Timestamp) {
          endDate = endDateRaw.toDate();
        } else if (endDateRaw is String && endDateRaw.isNotEmpty) {
          endDate = DateTime.tryParse(endDateRaw);
        }

        if (recDate != null && endDate != null) {
          final t = DateTime(targetDate.year, targetDate.month, targetDate.day);
          final s = DateTime(recDate.year, recDate.month, recDate.day);
          final e = DateTime(endDate.year, endDate.month, endDate.day);
          if (t.isBefore(s) || t.isAfter(e)) continue;
        } else {
          if (recDateStr != dateStr) continue;
        }
      }

      final departments = record['departments'] is List
          ? List<String>.from(record['departments'] as List).map((d) => d.trim().toLowerCase()).toList()
          : <String>[];
      bool deptApplies = departments.isEmpty || departments.contains('all') || cleanDept == 'all' || departments.contains(cleanDept);
      if (!deptApplies) continue;

      // Role scope check
      final roles = record['roles'] is List
          ? List<String>.from(record['roles'] as List).map((r) => r.trim().toLowerCase()).toList()
          : <String>[];
      bool roleApplies = roles.isEmpty || roles.contains('all') || cleanRole == 'all' || roles.contains(cleanRole);
      if (!roleApplies) continue;

      // Check if employee or department is on duty
      bool isOnDuty = false;
      if (employeeId != null && employeeId.isNotEmpty) {
        final workingEmps = record['workingEmployees'] is List
            ? List<String>.from(record['workingEmployees'] as List)
            : <String>[];
        if (workingEmps.contains(employeeId)) isOnDuty = true;
      }

      final exceptions = record['exceptions'] is List ? List<dynamic>.from(record['exceptions'] as List) : [];
      for (final ex in exceptions) {
        if (ex is! Map) continue;
        final exBranch = ex['branchId']?.toString().trim().toLowerCase() ?? '';
        final exDept = ex['department']?.toString().trim().toLowerCase() ?? '';
        final exEmpId = ex['employeeId']?.toString().trim() ?? '';
        if (exEmpId.isNotEmpty && employeeId != null && exEmpId == employeeId) {
          isOnDuty = true;
          break;
        }
        if ((exBranch == 'all' || exBranch == cleanBranch) && (exDept == cleanDept || exDept == 'all')) {
          isOnDuty = true;
          break;
        }
      }

      return {
        ...record,
        'isOnDuty': isOnDuty,
        'isHoliday': !isOnDuty,
      };
    }
    return null;
  }

  static List<Map<String, dynamic>> getHolidays(String branchId) {
    final list = <Map<String, dynamic>>[];
    if (branchId.isEmpty) return list;

    final prefix = '${branchId.toLowerCase().trim()}__hol__';
    final box = Hive.box(LocalStorageService.financeHolidaysBox);

    for (final key in box.keys) {
      if (!key.toString().startsWith(prefix)) continue;
      final raw = box.get(key);
      if (raw is Map) {
        list.add(Map<String, dynamic>.from(raw));
      }
    }
    // Sort descending by date
    list.sort((a, b) {
      final da = a['date']?.toString() ?? '';
      final db = b['date']?.toString() ?? '';
      return db.compareTo(da);
    });
    return list;
  }

  static List<String> getAllEmployeeRoles() {
    final Set<String> roles = {
      'Teacher',
      'Doctor',
      'Nurse',
      'Chef / Cook',
      'Kitchen Boy',
      'Office Boy',
      'Driver',
      'Security Guard',
      'Accountant',
      'Manager',
      'Supervisor',
      'Coordinator',
      'Admin',
      'Worker',
      'Staff',
    };
    try {
      final allEmps = getEmployees('all');
      for (final e in allEmps) {
        final r = (e['role'] ?? e['designation'] ?? '').toString().trim();
        if (r.isNotEmpty && r.toLowerCase() != 'null') {
          roles.add(r);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#13'); }
    final list = roles.toList();
    list.sort();
    return list;
  }

  static List<String> getAllDepartments() {
    final Set<String> depts = {'Dispensary', 'Kitchen', 'Office', 'Madrassa', 'General', 'Education', 'Transport', 'Security'};
    try {
      final custom = getCustomDepartments();
      depts.addAll(custom);
      final allEmps = getEmployees('all');
      for (final e in allEmps) {
        final d = (e['department'] ?? '').toString().trim();
        if (d.isNotEmpty && d.toLowerCase() != 'null') {
          depts.add(d);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#14'); }
    final list = depts.toList();
    list.sort();
    return list;
  }

  static Future<void> saveHoliday({
    required String name,
    required DateTime date,
    DateTime? endDate,
    String type = 'static', // 'static' (Fixed Annual), 'floating' (Eid / Variable), 'adhoc' (Rain / Emergency)
    required List<String> branches,
    required List<String> departments,
    List<String> roles = const ['all'],
    required List<Map<String, dynamic>> exceptions,
    List<String> workingEmployees = const [],
    bool isPaid = true,
    String? notes,
    required String performedBy,
    String? holidayId,
  }) async {
    final localId = holidayId ?? _uuid.v4();
    final now = _nowIso();

    List<String> targetBranches = [];
    if (branches.contains('all')) {
      Hive.box(LocalStorageService.branchesBox); // throws when the box is not open, as before
      targetBranches = BranchRecords.all()
          .map((v) => v['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      if (targetBranches.isEmpty) targetBranches = ['karachi', 'all'];
    } else {
      targetBranches = branches;
    }

    final isFixedAnnual = (type == 'static' || type == 'fixed');

    for (final bId in targetBranches) {
      final record = {
        'id': localId,
        'localId': localId,
        'remoteId': null,
        'name': name,
        'type': type,
        'date': DateFormat('yyyy-MM-dd').format(date),
        'endDate': endDate != null ? DateFormat('yyyy-MM-dd').format(endDate) : null,
        'recurringMonth': isFixedAnnual ? date.month : null,
        'recurringDay': isFixedAnnual ? date.day : null,
        'branches': branches,
        'departments': departments,
        'roles': roles,
        'exceptions': exceptions,
        'workingEmployees': workingEmployees,
        'isPaid': isPaid,
        'notes': notes,
        'updatedAt': now,
        'syncStatus': 'pending',
      };

      final sanitized = _sanitize(record);
      final prefix = '${bId.toLowerCase().trim()}__hol__';
      final box = Hive.box(LocalStorageService.financeHolidaysBox);
      await box.put('$prefix$localId', sanitized);
      await box.flush();

      // Mirror to sync queue
      await LocalStorageService.enqueueSync({
        'type': 'save_finance_holiday',
        'branchId': bId,
        'holidayId': localId,
        'data': sanitized,
      });

      // Audit Log
      await logAction(
        branchId: bId,
        entityType: 'finance_holiday',
        entityId: localId,
        action: 'create',
        performedBy: performedBy,
        reason: 'Created holiday: $name on ${DateFormat('yyyy-MM-dd').format(date)} ($type)',
        rawData: sanitized,
      );
    }
  }

  static Future<void> deleteHoliday({
    required String holidayId,
    required List<String> branches,
    required String performedBy,
  }) async {
    List<String> targetBranches = [];
    if (branches.contains('all')) {
      Hive.box(LocalStorageService.branchesBox); // throws when the box is not open, as before
      targetBranches = BranchRecords.all()
          .map((v) => v['id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
    } else {
      targetBranches = branches;
    }

    for (final bId in targetBranches) {
      final prefix = '${bId.toLowerCase().trim()}__hol__';
      final box = Hive.box(LocalStorageService.financeHolidaysBox);
      final key = '$prefix$holidayId';
      if (box.containsKey(key)) {
        await box.delete(key);
        await box.flush();

        // Enqueue deletion sync
        await LocalStorageService.enqueueSync({
          'type': 'delete_finance_holiday',
          'branchId': bId,
          'holidayId': holidayId,
        });

        // Audit Log
        await logAction(
          branchId: bId,
          entityType: 'finance_holiday',
          entityId: holidayId,
          action: 'delete',
          performedBy: performedBy,
          reason: 'Deleted holiday with ID: $holidayId',
        );
      }
    }
  }

  /// Determines whether [date] is a weekly rest day (off day) for [employee].
  /// By default in HQ, Sunday is the weekly off day.
  /// However, employees can be configured with:
  /// - `isSundayOff`: bool (if false, Sunday is a normal working day)
  /// - `weeklyOffDays`: `List<String>` (e.g. ['Sunday'], ['Friday'], ['Saturday', 'Sunday'], or [] for continuous shifts)
  /// - `weeklyOffDay`: String (single day string e.g. 'Sunday', 'Friday', 'None')
  static bool isEmployeeWeeklyOff(Map<String, dynamic>? employee, DateTime date) {
    if (employee == null) {
      return date.weekday == DateTime.sunday;
    }

    // 1. Explicit multi-day or single-day list in 'weeklyOffDays'
    final rawList = employee['weeklyOffDays'];
    if (rawList is List) {
      if (rawList.isEmpty) {
        // Empty list = continuous 7-day schedule with no weekly off day
        return false;
      }
      const dayNames = [
        '',
        'monday',
        'tuesday',
        'wednesday',
        'thursday',
        'friday',
        'saturday',
        'sunday',
      ];
      final currentDay = (date.weekday >= 1 && date.weekday <= 7) ? dayNames[date.weekday] : '';
      for (final item in rawList) {
        final s = item?.toString().trim().toLowerCase();
        if (s == null || s.isEmpty) continue;
        if (s == currentDay || currentDay.startsWith(s) || s.startsWith(currentDay)) {
          return true;
        }
      }
      return false;
    }

    // 2. Explicit boolean flag for Sunday
    final isSundayOff = employee['isSundayOff'];
    if (isSundayOff is bool) {
      if (!isSundayOff && date.weekday == DateTime.sunday) {
        // Sunday is explicitly a working day
        return false;
      }
      if (isSundayOff && date.weekday == DateTime.sunday) {
        return true;
      }
      // Check if another day is specified in 'weeklyOffDay'
      final offDayStr = employee['weeklyOffDay']?.toString().trim().toLowerCase();
      if (offDayStr != null && offDayStr.isNotEmpty && offDayStr != 'none' && offDayStr != 'no off day') {
        const dayNames = [
          '',
          'monday',
          'tuesday',
          'wednesday',
          'thursday',
          'friday',
          'saturday',
          'sunday',
        ];
        final currentDay = (date.weekday >= 1 && date.weekday <= 7) ? dayNames[date.weekday] : '';
        return offDayStr == currentDay || currentDay.startsWith(offDayStr);
      }
      return false;
    }

    // 3. Fallback to scalar 'weeklyOffDay'
    final offDayStr = employee['weeklyOffDay']?.toString().trim().toLowerCase();
    if (offDayStr != null && offDayStr.isNotEmpty) {
      if (offDayStr == 'none' || offDayStr == 'no off day') {
        return false;
      }
      const dayNames = [
        '',
        'monday',
        'tuesday',
        'wednesday',
        'thursday',
        'friday',
        'saturday',
        'sunday',
      ];
      final currentDay = (date.weekday >= 1 && date.weekday <= 7) ? dayNames[date.weekday] : '';
      return offDayStr == currentDay || currentDay.startsWith(offDayStr);
    }

    // 4. Default: Sunday is off
    return date.weekday == DateTime.sunday;
  }

  /// Returns a clean, human-readable display string for an employee's weekly off schedule.
  static String getEmployeeWeeklyOffDisplay(Map<String, dynamic>? employee) {
    if (employee == null) return 'Sunday Off (HQ Default)';

    final customDisplay = employee['weeklyOffDisplay']?.toString().trim();
    if (customDisplay != null && customDisplay.isNotEmpty) {
      return customDisplay;
    }

    final rawList = employee['weeklyOffDays'];
    if (rawList is List) {
      if (rawList.isEmpty) return 'No Weekly Off (7 Days Working)';
      final valid = rawList.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
      if (valid.isEmpty) return 'No Weekly Off (7 Days Working)';
      if (valid.length == 1 && valid.first.toLowerCase() == 'sunday') return 'Sunday Off (HQ Default)';
      return '${valid.join(' & ')} Off';
    }

    if (employee['isSundayOff'] == false) {
      final off = employee['weeklyOffDay']?.toString().trim();
      if (off != null && off.isNotEmpty && off.toLowerCase() != 'none') {
        return '$off Off';
      }
      return 'Sunday Working (No Off Day)';
    }

    return 'Sunday Off (HQ Default)';
  }

  static Map<String, dynamic> getPayrollAttendanceSummary(String employeeId, String monthKey) {
    final emp = getEmployee(employeeId);
    final branchId = emp?['branchId']?.toString() ?? '';
    final employeeDept = emp?['department']?.toString() ?? '';

    double presentDays = 0.0;
    double lateDays = 0.0;
    double paidLeaves = 0.0;
    double unpaidLeaves = 0.0;
    double absentDays = 0.0;
    double holidayWorkedDays = 0.0;
    double sundayOvertimeDays = 0.0;
    int holidayCount = 0;

    double baseSalaryEarned = 0.0;
    double absenceDeductions = 0.0;
    double holidayBonus = 0.0;
    double sundayOvertimeBonus = 0.0;
    double fullMonthWeightedSalary = 0.0;
    int totalEmployedDays = 0;
    int unmarkedDays = 0;
    int forfeitedSundaysCount = 0;
    final List<int> presentDates = [];
    final List<int> absentDates = [];
    final List<int> paidLeaveDates = [];
    final List<int> unpaidLeaveDates = [];
    final List<int> halfDayDates = [];
    final List<int> unmarkedDates = [];
    final Map<int, Map<String, dynamic>> dailyStatus = {};

    final joinStr = emp?['joiningDate']?.toString();
    final exitStr = emp?['exitDate']?.toString();

    DateTime? joinDate;
    if (joinStr != null && joinStr.isNotEmpty) {
      joinDate = DateTime.tryParse(joinStr);
    }
    DateTime? exitDate;
    if (exitStr != null && exitStr.isNotEmpty) {
      exitDate = DateTime.tryParse(exitStr);
    }

    final parts = monthKey.split('-');
    final yr = int.parse(parts[0]);
    final mo = int.parse(parts[1]);
    final daysInMonth = getDaysInMonth(monthKey);
    final todayDateOnly = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);

    // Determine the cutoff date for this month calculation
    DateTime cutoffDate;
    final endOfMonth = DateTime(yr, mo, daysInMonth);
    if (todayDateOnly.isAfter(endOfMonth) || todayDateOnly.isBefore(DateTime(yr, mo, 1))) {
      cutoffDate = endOfMonth;
    } else {
      cutoffDate = todayDateOnly;
    }

    // Pre-fetch employee salary history and holidays once to avoid repeated box iterations in 30-day loop
    final salaryHistory = getSalaryHistory(employeeId);
    final branchHolidays = getHolidaysForBranchAndMonth(
      branchId: branchId,
      monthKey: monthKey,
      department: employeeDept,
    );

    final empLocalId = (emp?['localId'] ?? emp?['id'] ?? employeeId).toString();
    final altId = (emp?['id'] ?? '').toString();
    final cred = ZkTecoNetworkService.getCredentialByEntityId(empLocalId);
    final empPin = (cred?.biometricPin.isNotEmpty == true 
        ? cred!.biometricPin.trim() 
        : (emp?['biometricPin'] ?? emp?['pin'] ?? '').toString().trim());
    final empName = (emp?['name'] ?? '').toString().trim().toLowerCase();

    // Fast single-pass index of all attendance records for this month matching ID, PIN, or name
    final monthAttendanceMap = <String, Map<String, dynamic>>{};
    for (final v in AttendanceDayIndex.inMonth(attendanceBox, monthKey)) {
      final recDate = v['date']?.toString() ?? '';
      if (!recDate.startsWith(monthKey)) continue;

      final recEmpId = (v['employeeId'] ?? v['localId'] ?? v['id'])?.toString() ?? '';
      final recPin = (v['pin'] ?? v['biometricPin'])?.toString().trim() ?? '';
      final recName = (v['employeeName'] ?? v['name'])?.toString().trim().toLowerCase() ?? '';

      final matchId = recEmpId.isNotEmpty && (recEmpId == empLocalId || recEmpId == altId || recEmpId == employeeId);
      final isOtherExplicitEmp = recEmpId.isNotEmpty && recEmpId != empLocalId && recEmpId != altId && recEmpId != employeeId && getEmployee(recEmpId) != null;
      final matchPin = !isOtherExplicitEmp && empPin.isNotEmpty && (recPin.isNotEmpty && (recPin == empPin || (int.tryParse(empPin) != null && int.tryParse(empPin) == int.tryParse(recPin))) || recEmpId == empPin);
      final matchName = !isOtherExplicitEmp && empName.isNotEmpty && recName.isNotEmpty && recName == empName;

      if (matchId || matchPin || matchName) {
        final existing = monthAttendanceMap[recDate];
        monthAttendanceMap[recDate] = mergeAttendanceRecordMaps(existing, Map<String, dynamic>.from(v))!;
      }
    }

    for (var d = 1; d <= daysInMonth; d++) {
      final dd = d.toString().padLeft(2, '0');
      final dateStr = '$monthKey-$dd'; // YYYY-MM-DD
      final date = DateTime(yr, mo, d);

      // Check if employed on this day
      bool isEmployed = true;
      if (joinDate != null) {
        final joinDay = DateTime(joinDate.year, joinDate.month, joinDate.day);
        if (date.isBefore(joinDay)) {
          isEmployed = false;
        }
      }
      if (exitDate != null) {
        final exitDay = DateTime(exitDate.year, exitDate.month, exitDate.day);
        if (date.isAfter(exitDay)) {
          isEmployed = false;
        }
      }

      if (!isEmployed) continue;

      final activeSalaryRate = getSalaryRateForDayWithHistory(salaryHistory, emp, date);
      final dailyRate = activeSalaryRate / daysInMonth;
      fullMonthWeightedSalary += dailyRate;

      final isFutureDay = date.isAfter(cutoffDate);
      final key = '${employeeId}_$dateStr';
      final directVal = attendanceBox.get(key) ?? (empLocalId.isNotEmpty ? attendanceBox.get('${empLocalId}_$dateStr') : null);
      final val = mergeAttendanceRecordMaps(
        directVal is Map ? Map<String, dynamic>.from(directVal) : null,
        monthAttendanceMap[dateStr],
      );
      final hasRecord = val != null;

      final isHolidayDay = branchHolidays.contains(dateStr);
      final isWeeklyOff = isEmployeeWeeklyOff(emp, date);
      final isSunday = date.weekday == DateTime.sunday;

      // Skip future dates if they do not have any explicit attendance record marked.
      if (isFutureDay && !hasRecord) {
        continue;
      }

      totalEmployedDays++;
      baseSalaryEarned += dailyRate;

      if (!hasRecord && !isWeeklyOff) {
        if (!isFutureDay) {
          unmarkedDays++;
        }
      }

      String status;
      String? leaveType;
      String? overtimeDuration;
      final Map<String, dynamic>? recMap = val;

      if (recMap != null) {
        // Lower-case: "Absent" / "Unpaid" from some screens never deducted.
        status = (recMap['status']?.toString() ?? 'absent').trim().toLowerCase();
        leaveType = recMap['leaveType']?.toString().trim().toLowerCase();
        overtimeDuration = recMap['overtimeDuration']?.toString();

        final inTime = recMap['checkInTime']?.toString() ?? recMap['arrivalTime']?.toString();
        final outTime = recMap['checkOutTime']?.toString() ?? recMap['departureTime']?.toString();
        final lastPunch = recMap['lastPunchTime']?.toString();
        final shifts = recMap['shifts'] is Map ? (recMap['shifts'] as Map) : null;
        final hasPunch = (inTime != null && inTime.isNotEmpty && inTime != '--:--') ||
            (outTime != null && outTime.isNotEmpty && outTime != '--:--') ||
            (lastPunch != null && lastPunch.isNotEmpty) ||
            (shifts != null && shifts.isNotEmpty);

        final rawSt = (recMap['status'] ?? '').toString().toLowerCase().trim();
        final isExplicitNonPresent = rawSt == 'absent' || rawSt == 'leave' || rawSt == 'holiday' || rawSt == 'off';
        if (!isExplicitNonPresent && hasPunch && status != 'late') {
          status = 'present';
        }
      } else {
        if (isFutureDay && !isWeeklyOff && !isHolidayDay) continue;

        // Defaults: Weekly off day defaults to 'off', other days default to 'unmarked'
        if (isWeeklyOff) {
          status = 'off';
        } else {
          status = 'unmarked';
        }
        leaveType = null;
        overtimeDuration = null;
      }

      dailyStatus[d] = {
        'day': d,
        'date': dateStr,
        'status': status,
        'leaveType': leaveType,
        'checkInTime': recMap != null ? (recMap['checkInTime'] ?? recMap['arrivalTime'])?.toString() : null,
        'checkOutTime': recMap != null ? (recMap['checkOutTime'] ?? recMap['departureTime'])?.toString() : null,
        'shifts': recMap != null ? recMap['shifts'] : null,
        'isSunday': isSunday,
        'isWeeklyOff': isWeeklyOff,
        'isHoliday': isHolidayDay,
        'isFuture': isFutureDay,
        'note': recMap != null ? recMap['note']?.toString() : null,
      };

      if (isHolidayDay) {
        holidayCount++;
      }

      if (isWeeklyOff) {
        // Evaluate Weekly Off Eligibility
        bool isOffDayPayable = true;

        // Weekly Work Check: Must work at least one day in the preceding weekdays (past 6 days) of this week
        if (isOffDayPayable) {
          bool workedInWeek = false;
          int eligibleWeekdaysCount = 0;

          for (int offset = 1; offset <= 6; offset++) {
            final weekdayDate = date.subtract(Duration(days: offset));
            
            // Check if the weekday is within the employee's employment period
            if (joinDate != null) {
              final joinDay = DateTime(joinDate.year, joinDate.month, joinDate.day);
              if (weekdayDate.isBefore(joinDay)) continue;
            }
            if (exitDate != null) {
              final exitDay = DateTime(exitDate.year, exitDate.month, exitDate.day);
              if (weekdayDate.isAfter(exitDay)) continue;
            }

            eligibleWeekdaysCount++;

            final weekdayDateStr = DateFormat('yyyy-MM-dd').format(weekdayDate);
            final weekdayVal = monthAttendanceMap[weekdayDateStr] ?? attendanceBox.get('${employeeId}_$weekdayDateStr') ?? (empLocalId.isNotEmpty ? attendanceBox.get('${empLocalId}_$weekdayDateStr') : null);

            if (weekdayVal == null) {
              // Defaults to unmarked, which counts as worked/paid for eligibility
              workedInWeek = true;
              break;
            } else if (weekdayVal is Map) {
              final status = weekdayVal['status']?.toString().trim().toLowerCase();
              final leaveType = weekdayVal['leaveType']?.toString().trim().toLowerCase();

              if (status != 'absent' && !(status == 'leave' && leaveType == 'unpaid')) {
                workedInWeek = true;
                break;
              }
            }
          }

          // If there are no preceding weekdays in the week that fall within their employment period, they get paid for off day by default.
          if (eligibleWeekdaysCount > 0 && !workedInWeek) {
            isOffDayPayable = false;
          }
        }

        if (!isOffDayPayable) {
          // Forfeited off day contributes Rs. 0 to earned salary.
          // Since baseSalaryEarned += dailyRate was already done, we subtract it here to make it Rs. 0.
          baseSalaryEarned -= dailyRate;
          forfeitedSundaysCount++;
        } else {
          // Off days are off. We only check for overtime.
          if (status == 'overtime') {
            if (overtimeDuration == 'half') {
              sundayOvertimeDays += 0.5;
              sundayOvertimeBonus += 0.5 * dailyRate;
            } else {
              sundayOvertimeDays += 1.0;
              sundayOvertimeBonus += dailyRate;
            }
          }
        }
      } else {
        // Regular Working Days (not a weekly off day)
        if (isHolidayDay) {
          if (status == 'present' || status == 'late') {
            holidayWorkedDays += 1.0;
            holidayBonus += dailyRate;
          } else if (status == 'half_day') {
            holidayWorkedDays += 0.5;
            holidayBonus += 0.5 * dailyRate;
          }
        }

        if (status == 'present') {
          presentDays += 1.0;
          presentDates.add(d);
        } else if (status == 'late') {
          lateDays += 1.0;
          presentDates.add(d);
        } else if (status == 'leave') {
          if (leaveType == 'unpaid') {
            unpaidLeaves += 1.0;
            unpaidLeaveDates.add(d);
            absenceDeductions += dailyRate;
          } else {
            paidLeaves += 1.0;
            paidLeaveDates.add(d);
          }
        } else if (status == 'absent') {
          if (!isHolidayDay) {
            absentDays += 1.0;
            absentDates.add(d);
            absenceDeductions += dailyRate;
          }
        } else if (status == 'half_day') {
          halfDayDates.add(d);
          final hdType = recMap != null ? (recMap['halfDayType']?.toString() ?? 'unpaid') : 'unpaid';
          if (hdType == 'unpaid') {
            presentDays += 0.5;
            unpaidLeaves += 0.5;
            absenceDeductions += 0.5 * dailyRate;
          } else {
            presentDays += 0.5;
            paidLeaves += 0.5;
          }
        }
      }
    }

    return {
      'totalDays': daysInMonth,
      'totalEmployedDays': totalEmployedDays,
      'workingDays': presentDays + lateDays,
      'presentDays': presentDays,
      'lateDays': lateDays,
      'paidLeaves': paidLeaves,
      'unpaidLeaves': unpaidLeaves,
      'absentDays': absentDays,
      'holidayWorkedDays': holidayWorkedDays,
      'holidayCount': holidayCount,
      'holidayDays': holidayCount,
      'baseSalaryEarned': baseSalaryEarned,
      'absenceDeductions': absenceDeductions,
      'holidayBonus': holidayBonus,
      'sundayOvertimeDays': sundayOvertimeDays,
      'sundayOvertimeBonus': sundayOvertimeBonus,
      'fullMonthWeightedSalary': fullMonthWeightedSalary,
      'unmarkedDays': unmarkedDays,
      'forfeitedSundays': forfeitedSundaysCount,
      'presentDates': presentDates,
      'absentDates': absentDates,
      'paidLeaveDates': paidLeaveDates,
      'unpaidLeaveDates': unpaidLeaveDates,
      'halfDayDates': halfDayDates,
      'unmarkedDates': unmarkedDates,
      'dailyStatus': dailyStatus,
    };
  }

  /// Helper to convert a list of day numbers (e.g. [1, 2, 3, 5, 8]) into compact human-readable ranges ("1-3, 5, 8").
  static String formatDayRanges(List<dynamic> rawDays) {
    if (rawDays.isEmpty) return 'None';
    final days = rawDays.map((e) => (e as num).toInt()).toList()..sort();
    final ranges = <String>[];
    int start = days[0];
    int prev = days[0];

    for (int i = 1; i < days.length; i++) {
      if (days[i] == prev + 1) {
        prev = days[i];
      } else {
        ranges.add(start == prev ? '$start' : '$start-$prev');
        start = days[i];
        prev = days[i];
      }
    }
    ranges.add(start == prev ? '$start' : '$start-$prev');
    return ranges.join(', ');
  }

  static int getAbsentDaysCount(String employeeId, String monthKey) {
    return (getPayrollAttendanceSummary(employeeId, monthKey)['absentDays'] as num).toInt();
  }

  static Map<String, double> getLeaveUsage(String employeeId, int year) {
    double sick = 0.0;
    double casual = 0.0;
    double annual = 0.0;
    double unpaid = 0.0;

    final prefix = '${employeeId}_$year-';

    for (final key in attendanceBox.keys) {
      if (key.toString().startsWith(prefix)) {
        final val = attendanceBox.get(key);
        if (val is Map) {
          final status = val['status']?.toString().trim().toLowerCase();
          final leaveType = val['leaveType']?.toString().trim().toLowerCase();
          final halfDayType = val['halfDayType']?.toString();

          if (status == 'leave') {
            if (leaveType == 'sick') {
              sick += 1.0;
            } else if (leaveType == 'casual') {
              casual += 1.0;
            } else if (leaveType == 'annual') {
              annual += 1.0;
            } else if (leaveType == 'unpaid') {
              unpaid += 1.0;
            } else {
              sick += 1.0;
            }
          } else if (status == 'half_day') {
            if (halfDayType == 'unpaid') {
              unpaid += 0.5;
            } else {
              if (leaveType == 'sick') {
                sick += 0.5;
              } else if (leaveType == 'annual') {
                annual += 0.5;
              } else {
                casual += 0.5;
              }
            }
          }
        }
      }
    }
    return {
      'sick': sick,
      'casual': casual,
      'annual': annual,
      'unpaid': unpaid,
    };
  }

  static Map<String, int> getLeaveQuotas() {
    return {
      'sick': 10,
      'casual': 12,
      'annual': 15,
    };
  }

  // ── Salary Ledger Operations ──────────────────────────────────────────────
  static Future<String> saveLedgerEntry({
    required String branchId,
    required Map<String, dynamic> data,
    required String performedBy,
    String? approvedBy,
  }) async {
    final monthKey = data['monthKey']?.toString() ?? DateFormat('yyyy-MM').format(DateTime.now());
    final isLocked = Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_$monthKey') == true;
    if (isLocked) {
      throw Exception('This month ($monthKey) is closed and locked. Modifying ledger entries is blocked.');
    }

    final isPayout = data['type']?.toString() == 'payout';
    String localId = _newLocalId();
    String? paymentToken;
    int payoutRun = 0;
    if (isPayout) {
      // One payout per employee per month (2026-12-05): refuse when one is live,
      // and give the new one the fixed id so two PCs write the same record.
      final empId = (data['employeeId'] ?? '').toString();
      final existing = PayrollPayoutRules.livePayments(
        PayrollPayoutRules.payoutsFor(salaryLedgerBox.values, empId, monthKey),
      );
      if (existing.isNotEmpty) {
        throw PayoutAlreadyPaidException(
          existing.first,
          PayrollPayoutRules.alreadyPaidMessage(existing.first, employeeName: data['employeeName']?.toString()),
        );
      }
      payoutRun = PayrollPayoutRules.nextRun(salaryLedgerBox.values, empId, monthKey);
      localId = PayrollPayoutRules.fixedPayoutId(empId, monthKey, run: payoutRun);
      paymentToken = _newLocalId();
    }
    final now = _nowIso();

    final record = Map<String, dynamic>.from(data);
    record['id'] = localId;
    record['localId'] = localId;
    if (isPayout) {
      record['monthKey'] = monthKey;
      record['paymentToken'] = paymentToken;
      record['payoutRun'] = payoutRun;
      record['payBranchId'] = branchId; // the branch it was paid and uploaded under
      final pc = thisPcName();
      if (pc.isNotEmpty) record['paidOnPc'] = pc;
    }
    record['remoteId'] = null;
    record['updatedAt'] = now;
    record['syncStatus'] = 'pending';
    record['recordedBy'] = performedBy;
    record['approvedBy'] = approvedBy;
    record['createdAt'] = now;
    record['isVoided'] = false;

    // Convert money to minor units
    final double amount = (record['amount'] as num?)?.toDouble() ?? 0.0;
    final double advanceDeductions = (record['advanceDeductions'] as num?)?.toDouble() ?? 0.0;
    final double absenceDeductions = (record['absenceDeductions'] as num?)?.toDouble() ?? 0.0;
    final double otherDeductions = (record['otherDeductions'] as num?)?.toDouble() ?? 0.0;
    final double advanceAdded = (record['advanceAdded'] as num?)?.toDouble() ?? 0.0;

    record['amountMinor'] = (amount * 100).round();
    record['advanceDeductionsMinor'] = (advanceDeductions * 100).round();
    record['absenceDeductionsMinor'] = (absenceDeductions * 100).round();
    record['otherDeductionsMinor'] = (otherDeductions * 100).round();
    record['advanceAddedMinor'] = (advanceAdded * 100).round();
    record['currency'] = 'PKR';
    record['eventVersion'] = 1;
    record['periodLocked'] = false;
    record['correctsId'] = record['correctsId'];

    final sanitized = _sanitize(record);
    await salaryLedgerBox.put(localId, sanitized);
    await salaryLedgerBox.flush();

    // Trigger update of parent employee cached advance balance
    final employeeId = data['employeeId'] as String;
    final emp = getEmployee(employeeId);
    if (emp != null) {
      final double bal = getAdvanceBalance(employeeId);
      emp['currentAdvanceBalance'] = bal;
      emp['currentAdvanceBalanceMinor'] = (bal * 100).round();
      await employeesBox.put(employeeId, _sanitize(emp));
      await employeesBox.flush();

      // Sync updated employee
      await LocalStorageService.enqueueSync({
        'type': 'save_employee',
        'branchId': emp['branchId'],
        'localId': employeeId,
        'data': _sanitize(emp),
      });
    }

    // Mirror to sync
    await LocalStorageService.enqueueSync({
      'type': 'save_salary_ledger',
      'branchId': branchId,
      'recordId': localId,
      'data': sanitized,
    });

    // Automated Double-Entry Ledger Posting for Payroll Payout (QuickBooks Automation)
    if (record['type'] == 'payout') {
      final double amt = (record['amount'] as num?)?.toDouble() ?? 0.0;
      final int paisa = (record['amountMinor'] as int?) ?? (amt * 100).round();
      if (paisa > 0) {
        final String accCode = record['accountCode']?.toString() ?? mapPaymentMethodToCoa(record['paymentMethod']?.toString());
        final String empName = record['employeeName']?.toString() ?? 'Employee';
        final String mKey = record['monthKey']?.toString() ?? DateFormat('yyyy-MM').format(DateTime.now());

        // Ids of the journal entry and the expense copy follow the payment (its
        // token), so two different payments that share the fixed payout id never
        // overwrite each other's books (2026-12-05).
        final tok = (record['paymentToken'] ?? '').toString();
        try {
          final je = JournalEntry(
            id: tok.isNotEmpty ? 'JE_PAYOUT_${localId}_${tok.substring(0, 8)}' : 'JE_PAYOUT_$localId',
            branchId: branchId,
            date: DateFormat('yyyy-MM-dd').format(DateTime.now()),
            sourceType: 'PAYROLL_PAYOUT',
            sourceRefId: localId,
            description: 'Salary Payout for $empName (Period: $mKey)',
            createdBy: performedBy,
            postedAt: now,
            lines: [
              JournalLine(
                accountCode: '5010',
                debit: paisa,
                credit: 0,
                memo: 'Salaries & Wages Expense ($empName)',
              ),
              JournalLine(
                accountCode: accCode,
                debit: 0,
                credit: paisa,
                memo: 'Paid from Account $accCode ($empName)',
              ),
            ],
          );
          await FinanceLedgerStorage.postJournalEntry(je);
        } catch (jeErr) {
          debugPrint('[FinanceLocalStorage] Auto JournalEntry post warning: $jeErr');
        }

        try {
          await FinanceExpensesStorage.saveExpense(
            branchId: branchId,
            amount: amt,
            category: 'Salaries & Payroll',
            description: 'Salary Payout – $empName ($mKey)',
            performedBy: performedBy,
            performedByName: performedBy,
            accountCode: accCode,
            departmentId: 'ADM',
            id: tok.isNotEmpty ? payoutExpenseId(tok) : null,
            sourceType: 'PAYROLL_PAYOUT',
            sourceRefId: localId,
            paymentToken: tok.isNotEmpty ? tok : null,
          );
        } catch (expErr) {
          debugPrint('[FinanceLocalStorage] Auto expense post warning: $expErr');
        }
      }
    }

    // Logging Audit Trail
    await logAction(
      branchId: branchId,
      entityType: 'salary_ledger',
      entityId: localId,
      action: 'create',
      performedBy: performedBy,
      approvedBy: approvedBy,
      reason: 'Ledger entry: ${data['type']} for PKR ${data['amount']}',
      rawData: sanitized,
    );

    return localId;
  }

  /// Reverses a salary ledger entry. Returns a short note for the user when part
  /// of it could not be done on this PC (e.g. the payout's expense copy is not
  /// here), else null.
  static Future<String?> voidLedgerEntry({
    required String branchId,
    required String recordId,
    required String voidedBy,
    required String voidReason,
    String? approvedBy,
  }) async {
    if (voidReason.trim().isEmpty) {
      throw Exception('Void reason is required and cannot be empty.');
    }

    final raw = salaryLedgerBox.get(recordId);
    if (raw == null || raw is! Map) {
      throw Exception('Salary ledger entry not found.');
    }

    final entry = Map<String, dynamic>.from(raw);
    if (entry['isVoided'] == true) return null; // already voided

    final monthKey = entry['monthKey']?.toString() ?? DateFormat('yyyy-MM').format(DateTime.now());
    final isLocked = Hive.box(LocalStorageService.financeSettingsBox).get('month_lock_$monthKey') == true;
    if (isLocked) {
      throw Exception('This month ($monthKey) is closed and locked. Voiding ledger entries is blocked.');
    }

    final now = _nowIso();
    entry['isVoided'] = true;
    entry['voidedBy'] = voidedBy;
    entry['voidedAt'] = now;
    entry['voidReason'] = voidReason;
    entry['approvedBy'] = approvedBy ?? entry['approvedBy'];
    entry['updatedAt'] = now;
    entry['syncStatus'] = 'pending';

    final sanitized = _sanitize(entry);
    await salaryLedgerBox.put(recordId, sanitized);
    await salaryLedgerBox.flush();

    // Loan instalments taken from this payout go back on the loan (they stayed
    // repaid before, so paying the month again deducted them twice; 2026-12-03).
    String? note;
    if (entry['type'] == 'payout') {
      final tok = (entry['paymentToken'] ?? '').toString();
      // A kept copy of a two-PC clash (`<id>_dup_…`) has its repayments under the
      // original id; the token tells which ones are this payment's.
      final origId = (entry['copyOfId'] ?? '').toString();
      await FinanceLoansStorage.voidRepaymentsForPayout(
        payoutId: origId.isNotEmpty ? origId : recordId,
        payoutToken: tok.isNotEmpty ? tok : null,
        performedBy: voidedBy,
        reason: voidReason,
      );
      await _voidOtherCopiesOfPayment(entry, recordId: recordId, now: now);
      note = await _voidPayoutExpenseCopy(entry, recordId: recordId, branchId: branchId, voidedBy: voidedBy, voidReason: voidReason);
    }

    // Trigger update of parent employee cached advance balance
    final employeeId = entry['employeeId'] as String;
    final emp = getEmployee(employeeId);
    if (emp != null) {
      final double bal = getAdvanceBalance(employeeId);
      emp['currentAdvanceBalance'] = bal;
      emp['currentAdvanceBalanceMinor'] = (bal * 100).round();
      await employeesBox.put(employeeId, _sanitize(emp));
      await employeesBox.flush();

      // Sync updated employee
      await LocalStorageService.enqueueSync({
        'type': 'save_employee',
        'branchId': emp['branchId'],
        'localId': employeeId,
        'data': _sanitize(emp),
      });
    }

    // Mirror to sync
    await LocalStorageService.enqueueSync({
      'type': 'save_salary_ledger',
      'branchId': branchId,
      'recordId': recordId,
      'data': sanitized,
    });

    // Automated Double-Entry Ledger Reversal for Voided Payout (Refund to Account)
    if (entry['type'] == 'payout') {
      final double amt = (entry['amount'] as num?)?.toDouble() ?? 0.0;
      final int paisa = (entry['amountMinor'] as int?) ?? (amt * 100).round();
      if (paisa > 0) {
        final String accCode = entry['accountCode']?.toString() ?? mapPaymentMethodToCoa(entry['paymentMethod']?.toString());
        final String empName = entry['employeeName']?.toString() ?? 'Employee';

        try {
          final reversalJe = JournalEntry(
            id: 'JE_VOID_PAYOUT_${entry['localId']}_${const Uuid().v4()}',
            branchId: branchId,
            date: DateFormat('yyyy-MM-dd').format(DateTime.now()),
            sourceType: 'PAYROLL_VOID',
            sourceRefId: recordId,
            description: 'REVERSAL: Voided Salary Payout for $empName ($voidReason)',
            createdBy: voidedBy,
            postedAt: now,
            lines: [
              JournalLine(
                accountCode: accCode,
                debit: paisa,
                credit: 0,
                memo: 'Refunded to Account $accCode ($empName)',
              ),
              JournalLine(
                accountCode: '5010',
                debit: 0,
                credit: paisa,
                memo: 'Reversed Salaries & Wages Expense',
              ),
            ],
          );
          await FinanceLedgerStorage.postJournalEntry(reversalJe);
        } catch (revErr) {
          debugPrint('[FinanceLocalStorage] Void payout reversal error: $revErr');
        }
      }
    }

    // Logging Audit Trail
    await logAction(
      branchId: branchId,
      entityType: 'salary_ledger',
      entityId: recordId,
      action: 'void',
      performedBy: voidedBy,
      approvedBy: approvedBy,
      reason: 'Voided entry: $voidReason${note != null ? ' ($note)' : ''}',
      rawData: sanitized,
    );
    return note;
  }

  /// Other stored copies of the same payment (same token, e.g. a copy kept from a
  /// two-PC clash) are marked reversed too, so the payment does not stay "paid"
  /// through a copy. Flags only: the books are reversed once, above.
  static Future<void> _voidOtherCopiesOfPayment(Map<String, dynamic> entry, {required String recordId, required String now}) async {
    final tok = (entry['paymentToken'] ?? '').toString();
    if (tok.isEmpty) return;
    for (final key in salaryLedgerBox.keys.toList()) {
      if (key.toString() == recordId) continue;
      final v = salaryLedgerBox.get(key);
      if (v is! Map || (v['paymentToken'] ?? '').toString() != tok || v['isVoided'] == true) continue;
      final copy = Map<String, dynamic>.from(v)
        ..['isVoided'] = true
        ..['voidedBy'] = entry['voidedBy']
        ..['voidedAt'] = now
        ..['voidReason'] = entry['voidReason']
        ..['updatedAt'] = now
        ..['syncStatus'] = 'pending';
      final s = _sanitize(copy);
      await salaryLedgerBox.put(key, s);
      final b = _ledgerBranchOf(s);
      await LocalStorageService.enqueueSync({
        'type': 'save_salary_ledger',
        'branchId': b.isNotEmpty ? b : _ledgerBranchOf(entry),
        'recordId': key.toString(),
        'data': s,
      });
    }
  }

  /// Reverses the "Salaries & Payroll" expense the payout wrote (it stayed as an
  /// expense after the payout was reversed; 2026-12-05). Returns a note when it
  /// could not be reversed here.
  static Future<String?> _voidPayoutExpenseCopy(
    Map<String, dynamic> entry, {
    required String recordId,
    required String branchId,
    required String voidedBy,
    required String voidReason,
  }) async {
    if (!Hive.isBoxOpen(LocalStorageService.expensesBox)) return 'the expense copy of this payout is not on this PC, reverse it in Expenses';
    final amt = (entry['amount'] as num?)?.toDouble() ?? 0.0;
    final paisa = (entry['amountMinor'] as num?)?.toInt() ?? (amt * 100).round();
    if (paisa <= 0) return null; // a zero payout writes no expense
    final stored = (entry['branchId'] ?? '').toString();
    final branch = stored.isNotEmpty ? stored : branchId;
    final expId = FinanceExpensesStorage.findPayoutExpenseId(
      payoutId: recordId,
      paymentToken: entry['paymentToken']?.toString(),
      branchId: branch,
      employeeName: entry['employeeName']?.toString() ?? 'Employee',
      monthKey: entry['monthKey']?.toString() ?? '',
      amountMinor: paisa,
      payoutCreatedAt: DateTime.tryParse((entry['createdAt'] ?? '').toString()),
    );
    if (expId == null) {
      return 'the expense copy of this payout is not on this PC, reverse it in Expenses';
    }
    final exp = FinanceExpensesStorage.expensesBox.get(expId);
    if (exp is Map && exp['isVoided'] == true) return null;
    try {
      await FinanceExpensesStorage.voidExpense(
        branchId: (exp is Map ? exp['branchId'] : null)?.toString() ?? branch,
        expenseId: expId,
        voidedBy: voidedBy,
        voidReason: 'Salary payout reversed: $voidReason',
      );
      return null;
    } catch (e) {
      debugPrint('[FinanceLocalStorage] payout expense copy $expId not reversed: $e');
      return 'the expense copy of this payout could not be reversed ($e)';
    }
  }

  static List<Map<String, dynamic>> getLedgerEntries(String branchId, {String? employeeId}) {
    final list = <Map<String, dynamic>>[];
    final isGlobal = branchId == 'all' || branchId.isEmpty;

    for (final val in salaryLedgerBox.values) {
      if (val is! Map) continue;
      final record = Map<String, dynamic>.from(val);
      if (employeeId != null && record['employeeId'] != employeeId) continue;
      
      // If we are showing for a specific branch, check branch context
      // Note: for transferred employees, ledger transactions remain under their original branch context
      final recordBranch = record['branchId']?.toString() ?? branchId;
      if (!isGlobal && employeeId == null && recordBranch != branchId) continue;

      list.add(record);
    }
    // Sort descending by date/createdAt
    return list..sort((a, b) {
      final da = a['createdAt']?.toString() ?? '';
      final db = b['createdAt']?.toString() ?? '';
      return db.compareTo(da);
    });
  }

  // ── Settings Operations ───────────────────────────────────────────────────
  static Map<String, dynamic> getFinanceSettings(String branchId) {
    final val = settingsBox.get(branchId);
    if (val is Map) {
      return Map<String, dynamic>.from(val);
    }
    // Return default settings
    return {
      'branchId': branchId,
      'winter': '09:00 AM - 05:00 PM',
      'summer': '08:00 AM - 04:00 PM',
      'absenceDeductionRule': {
        'method': 'per_calendar_day',
        'divisor': 30,
      },
    };
  }

  static Future<void> saveFinanceSettings({
    required String branchId,
    required Map<String, dynamic> data,
    required String performedBy,
  }) async {
    final now = _nowIso();
    final record = Map<String, dynamic>.from(data);
    record['branchId'] = branchId;
    record['updatedAt'] = now;
    record['syncStatus'] = 'pending';
    record['lastSyncedAt'] = null;

    final sanitized = _sanitize(record);
    await settingsBox.put(branchId, sanitized);
    await settingsBox.flush();

    // Mirror to sync
    await LocalStorageService.enqueueSync({
      'type': 'save_finance_settings',
      'branchId': branchId,
      'data': sanitized,
    });

    // Log audit
    await logAction(
      branchId: branchId,
      entityType: 'finance_settings',
      entityId: branchId,
      action: 'update',
      performedBy: performedBy,
      rawData: sanitized,
    );
  }

  // ── Branch Transfer Operations ────────────────────────────────────────────
  static Future<String> transferEmployee({
    required String employeeId,
    required String fromBranchId,
    required String toBranchId,
    String? reason,
    String? approvedBy,
    required String performedBy,
    DateTime? effectiveDate,
  }) async {
    final effectiveReason = (reason != null && reason.trim().isNotEmpty)
        ? reason.trim()
        : 'Branch transfer from $fromBranchId to $toBranchId';
    final effectiveApprovedBy = approvedBy ?? performedBy;
    final effectiveDateVal = effectiveDate ?? DateTime.now();

    final emp = getEmployee(employeeId);
    if (emp == null) {
      throw Exception('Employee not found.');
    }

    final localId = _newLocalId();
    final now = _nowIso();

    // 1. Create transfer record locally
    final transferRecord = {
      'id': localId,
      'localId': localId,
      'remoteId': null,
      'updatedAt': now,
      'syncStatus': 'pending',
      'lastSyncedAt': null,
      'employeeId': employeeId,
      'fromBranchId': fromBranchId,
      'toBranchId': toBranchId,
      'effectiveDate': effectiveDateVal.toIso8601String(),
      'reason': effectiveReason,
      'requestedBy': performedBy,
      'approvedBy': effectiveApprovedBy,
      'createdAt': now,
    };

    final sanitizedTransfer = _sanitize(transferRecord);
    await transfersBox.put(localId, sanitizedTransfer);
    await transfersBox.flush();

    // 2. Update parent Employee's branchId
    emp['branchId'] = toBranchId;
    emp['updatedAt'] = now;
    emp['syncStatus'] = 'pending';
    await employeesBox.put(employeeId, _sanitize(emp));
    await employeesBox.flush();

    // 3. Mirror the employee update and transfer to sync queue
    await LocalStorageService.enqueueSync({
      'type': 'delete_employee',
      'branchId': fromBranchId,
      'localId': employeeId,
      'employeeId': employeeId,
    });

    await LocalStorageService.enqueueSync({
      'type': 'save_branch_transfer',
      'branchId': fromBranchId,
      'transferId': localId,
      'employeeId': employeeId,
      'fromBranchId': fromBranchId,
      'toBranchId': toBranchId,
      'data': sanitizedTransfer,
    });

    // Sync updated employee document position
    await LocalStorageService.enqueueSync({
      'type': 'save_employee',
      'branchId': toBranchId,
      'localId': employeeId,
      'data': _sanitize(emp),
    });

    // 4. Update biometric credentials branchId
    if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
      final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
      final cred = credBox.get(employeeId);
      if (cred is Map) {
        final updatedCred = Map<String, dynamic>.from(cred);
        updatedCred['branchId'] = toBranchId;
        await credBox.put(employeeId, updatedCred);
      }
    }

    // 5. Broadcast Realtime over LAN
    try {
      RealtimeManager().sendMessage(RealtimeEvents.payload(
        type: RealtimeEvents.saveEmployee,
        branchId: toBranchId,
        data: _sanitize(emp),
      ));
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#15'); }

    // 6. Trigger cloud sync
    SyncService().triggerUpload();

    // 7. Audit Log (old branch context)
    await logAction(
      branchId: fromBranchId,
      entityType: 'branch_transfer',
      entityId: localId,
      action: 'transfer',
      performedBy: performedBy,
      approvedBy: effectiveApprovedBy,
      reason: 'Transferred $employeeId from $fromBranchId to $toBranchId. Reason: $effectiveReason',
      rawData: sanitizedTransfer,
    );

    return localId;
  }

  static List<Map<String, dynamic>> getTransfersForEmployee(String employeeId) {
    final list = <Map<String, dynamic>>[];
    for (final val in transfersBox.values) {
      if (val is Map && val['employeeId'] == employeeId) {
        list.add(Map<String, dynamic>.from(val));
      }
    }
    return list..sort((a, b) => (b['createdAt']?.toString() ?? '').compareTo(a['createdAt']?.toString() ?? ''));
  }

  // ── Audit Log Retrieval ───────────────────────────────────────────────────
  static List<Map<String, dynamic>> getAuditLogs(String branchId, {String? searchQuery}) {
    final list = <Map<String, dynamic>>[];
    final isGlobal = branchId == 'all' || branchId.isEmpty;
    final query = searchQuery?.trim().toLowerCase();

    for (final val in auditLogsBox.values) {
      if (val is! Map) continue;
      final record = Map<String, dynamic>.from(val);
      if (!isGlobal && record['branchContext'] != branchId) continue;

      if (query != null && query.isNotEmpty) {
        final reason = record['reason']?.toString().toLowerCase() ?? '';
        final performedBy = record['performedBy']?.toString().toLowerCase() ?? '';
        final approvedBy = record['approvedBy']?.toString().toLowerCase() ?? '';
        final entityId = record['entityId']?.toString().toLowerCase() ?? '';
        
        // Match by basic fields
        bool match = reason.contains(query) ||
                     performedBy.contains(query) ||
                     approvedBy.contains(query) ||
                     entityId.contains(query);

        // Match by employee name/CNIC if entityType is employee
        if (!match && record['entityType'] == 'employee') {
          final emp = getEmployee(record['entityId']?.toString() ?? '');
          if (emp != null) {
            final name = emp['name']?.toString().toLowerCase() ?? '';
            final cnic = emp['cnic']?.toString().toLowerCase() ?? '';
            match = name.contains(query) || cnic.contains(query);
          }
        }

        // Match by patient name/CNIC/serial if entityType is patient
        if (!match && (record['entityType'] == 'patient' || record['module'] == 'patient')) {
          final pName = record['patientName']?.toString().toLowerCase() ?? '';
          final cnic = (record['patientCnic'] ?? record['cnic'])?.toString().toLowerCase() ?? '';
          final serial = record['serial']?.toString().toLowerCase() ?? '';
          match = pName.contains(query) || cnic.contains(query) || serial.contains(query);
        }
        
        if (!match) continue;
      }

      list.add(record);
    }
    return list..sort((a, b) => (b['timestamp']?.toString() ?? '').compareTo(a['timestamp']?.toString() ?? ''));
  }

  // ── Employee Specific Audit Logs ──────────────────────────────────────────
  static List<Map<String, dynamic>> getAuditLogsForEmployee(String employeeId) {
    final list = <Map<String, dynamic>>[];
    for (final val in auditLogsBox.values) {
      if (val is! Map) continue;
      final record = Map<String, dynamic>.from(val);
      if (record['entityType'] == 'employee' && record['entityId'] == employeeId) {
        list.add(record);
      }
    }
    // Sort descending by timestamp
    return list..sort((a, b) {
      final ta = a['timestamp']?.toString() ?? '';
      final tb = b['timestamp']?.toString() ?? '';
      return tb.compareTo(ta);
    });
  }

  // ── Custom Roles & Departments Persistence ───────────────────────────────
  static List<String> getCustomRolesForDepartment(String dept) {
    final val = settingsBox.get('custom_roles_for_dept_${dept.toLowerCase().trim()}');
    if (val is List) {
      return List<String>.from(val);
    }
    return [];
  }

  static Future<void> addCustomRoleForDepartment(String dept, String role) async {
    final list = getCustomRolesForDepartment(dept);
    if (!list.contains(role)) {
      list.add(role);
      await settingsBox.put('custom_roles_for_dept_${dept.toLowerCase().trim()}', list);
      await settingsBox.flush();
    }
  }

  static List<String> getRolesForDepartment(String dept) {
    final normDept = normalizeDepartment(dept).toLowerCase();
    final defaultRoles = <String>[];
    if (normDept.contains('admin')) {
      defaultRoles.addAll(['Chairman', 'CEO', 'HQ Manager', 'Admin', 'Branch Manager', 'IT']);
    } else if (normDept.contains('dispens')) {
      defaultRoles.addAll(['Supervisor', 'Dispenser', 'Receptionist', 'Doctor']);
    } else if (normDept.contains('office')) {
      defaultRoles.addAll(['Sweeper', 'CEO', 'Admin', 'IT', 'Office Boy', 'Branch Manager']);
    } else if (normDept.contains('madras')) {
      defaultRoles.addAll(['Madrassa Teacher', 'Madrassa Admin', 'Principal', 'Khateeb', 'Imam', 'Moazan']);
    } else if (normDept.contains('school')) {
      defaultRoles.addAll(['Teacher', 'Peon', 'Admin', 'Principal']);
    } else if (normDept.contains('daster') || normDept.contains('dastar')) {
      defaultRoles.addAll(['Helper', 'Cook']);
    } else if (normDept.contains('security') || normDept.contains('maintenance')) {
      defaultRoles.addAll(['Security Guard', 'CCTV Operator', 'Maintenance Tech', 'Electrician', 'Janitor']);
    } else {
      defaultRoles.addAll(['Helper', 'Staff', 'Manager']);
    }

    final custom = getCustomRolesForDepartment(dept.trim());
    for (final r in custom) {
      if (!defaultRoles.contains(r)) {
        defaultRoles.add(r);
      }
    }
    return defaultRoles;
  }

  static List<String> getCustomRoles() {
    final val = settingsBox.get('global_custom_roles');
    if (val is List) {
      return List<String>.from(val);
    }
    return [];
  }

  static Future<void> addCustomRole(String role) async {
    final list = getCustomRoles();
    if (!list.contains(role)) {
      list.add(role);
      await settingsBox.put('global_custom_roles', list);
      await settingsBox.flush();
    }
  }

  static List<String> getCustomDepartments() {
    final val = settingsBox.get('global_custom_departments');
    if (val is List) {
      return List<String>.from(val);
    }
    return [];
  }

  static Future<void> addCustomDepartment(String dept) async {
    final list = getCustomDepartments();
    if (!list.contains(dept)) {
      list.add(dept);
      await settingsBox.put('global_custom_departments', list);
      await settingsBox.flush();
    }
  }

  static List<String> getCustomBanks() {
    final val = settingsBox.get('global_custom_banks');
    if (val is List) {
      return List<String>.from(val);
    }
    return [];
  }

  static Future<void> addCustomBank(String bank) async {
    final list = getCustomBanks();
    if (!list.contains(bank)) {
      list.add(bank);
      await settingsBox.put('global_custom_banks', list);
      await settingsBox.flush();
    }
  }

  static List<Map<String, dynamic>> getCustomBranches() {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.financeSettingsBox)) {
        return [];
      }
      final val = settingsBox.get('global_custom_branches');
      if (val is List) {
        return List<Map<String, dynamic>>.from(val.map((e) => Map<String, dynamic>.from(e as Map)));
      }
    } catch (e, st) { logQuiet(e, st, 'finance_local_storage#16'); }
    return [];
  }

  static Future<void> addCustomBranch(String id, String name) async {
    final list = getCustomBranches();
    if (!list.any((b) => b['id'] == id)) {
      list.add({'id': id, 'name': name});
      await settingsBox.put('global_custom_branches', list.map((e) => Map<dynamic, dynamic>.from(e)).toList());
      await settingsBox.flush();
    }
    
    // Noted in the branch record (one record per branch): a record this PC already holds
    // is kept whole, only its name is brought up to date — never a short record over it.
    await BranchDeskSettings.rememberBranchName(id, name);
    if (Hive.isBoxOpen(LocalStorageService.branchesBox)) {
      await Hive.box(LocalStorageService.branchesBox).flush();
    }
  }

  static List<Map<String, dynamic>> getAllBranches(List<Map<String, dynamic>> originalBranches) {
    final list = List<Map<String, dynamic>>.from(originalBranches);
    final custom = getCustomBranches();
    for (final c in custom) {
      if (!list.any((b) => b['id'] == c['id'])) {
        list.add(c);
      }
    }
    return list;
  }

  // Attendance is uploaded under the branch id the marking PC had (raw: 'grt' as well as
  // 'gujrat', 'jalalpur_jattan' as well as 'jalalpurjattan'), so readers query every spelling.
  static const Map<String, List<String>> _branchSpellings = {
    'gujrat': ['gujrat', 'grt', 'gjt'],
    'jalalpurjattan': ['jalalpurjattan', 'jalalpur_jattan', 'jlj'],
    'sialkot': ['sialkot', 'skt'],
    'rawalpindi': ['rawalpindi', 'rwp'],
  };

  /// Firestore branch ids that may hold [branchId]'s attendance (see [_branchSpellings]).
  static List<String> attendanceBranchIds(String branchId) => _getKnownBranchIds(branchId);

  static List<String> _getKnownBranchIds(String branchId) {
    final clean = branchId.toLowerCase().trim();
    if (clean.isNotEmpty && clean != 'all' && clean != 'global') {
      if (clean == 'karachi' || clean == 'khi' || clean.contains('saddar') || clean.contains('kapaya') || clean.contains('haji')) {
        return ['karachi', 'saddar', 'haji_camp', 'kapaya'];
      }
      final spellings = _branchSpellings[LocalStorageService.sanitizeBranchId(clean, fallback: clean)];
      return spellings ?? [clean];
    }
    final allKnown = {'gujrat', 'sialkot', 'rawalpindi', 'karachi', 'saddar', 'haji_camp', 'kapaya', 'jalalpurjattan'};
    final empBranches = employeesBox.values
        .whereType<Map>()
        .map((m) => (m['branchId'] ?? '').toString().trim().toLowerCase())
        .where((b) => b.isNotEmpty && b != 'all' && b != 'global')
        .toSet();
    allKnown.addAll(empBranches);
    return allKnown.toList();
  }

  // ── Firestore Download Operations ─────────────────────────────────────────
  static Future<void> downloadEmployees(String branchId, {bool force = false, String? camp}) =>
      SyncActivity.download('staff', () => _downloadEmployees(branchId, force: force, camp: camp));

  static Future<void> _downloadEmployees(String branchId, {bool force = false, String? camp}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'employees_${branchId}_${camp ?? ''}';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadEmployees — cache is fresh');
      return;
    }
    try {
      // Employees deleted on any PC: removed here too, never taken from a stale copy.
      final deletedIds = await DeletedRecords.pull(DeletedRecords.employee);
      await removeDeletedEmployeesLocally(deletedIds);

      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      await Future.wait(branches.map((bId) async {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('employees')
              .get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#17'); }
      }));

      final box = employeesBox;
      final Map<String, dynamic> updates = {};
      for (final doc in pickNewestEmployeeDocs(docs)) {
        final data = doc.data();
        final localId = data['localId'] as String? ?? doc.id;

        // Permanently reject placeholder/ghost or tombstoned/deleted employees
        if (isPlaceholderEmployee(data) || deletedIds.contains(localId) || isEmployeeDeleted(localId) || data['isDeleted'] == true || data['status'] == 'deleted') {
          doc.reference.delete().ignore();
          box.delete(localId).ignore();
          if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
            Hive.box(LocalStorageService.biometricCredentialsBox).delete(localId).ignore();
          }
          continue;
        }

        // Strict Camp isolation: Ensure Saddar downloads only Saddar, and Haji downloads only Haji
        final reqIsSaddar = branchId.toLowerCase().contains('saddar') || (camp != null && camp.toLowerCase().contains('saddar'));
        final reqIsHaji = branchId.toLowerCase().contains('haji') || (camp != null && camp.toLowerCase().contains('haji'));

        if (reqIsSaddar && !isEmployeeInCamp(data, 'Saddar Camp')) {
          continue; // Skip non-Saddar Camp staff when downloading Saddar Camp
        } else if (reqIsHaji && !isEmployeeInCamp(data, 'Haji Camp')) {
          continue; // Skip non-Haji Camp staff when downloading Haji Camp
        }

        final localRecord = box.get(localId);
        if (localRecord is Map) {
          if (localRecord['syncStatus'] == 'pending') {
            continue;
          }

          final isLocalOffboarded = localRecord['isOffboarded'] == true ||
              localRecord['status'] == 'offboarded' ||
              localRecord['isActive'] == false;
          final isRemoteOffboarded = data['isOffboarded'] == true ||
              data['status'] == 'offboarded' ||
              data['isActive'] == false;

          final localUpdated = DateTime.tryParse(localRecord['updatedAt']?.toString() ?? '') ??
              DateTime.fromMillisecondsSinceEpoch(0);
          DateTime? remoteUpdated;
          if (data['updatedAt'] is Timestamp) {
            remoteUpdated = (data['updatedAt'] as Timestamp).toDate();
          } else if (data['updatedAt'] is String) {
            remoteUpdated = DateTime.tryParse(data['updatedAt'] as String);
          }

          if (isLocalOffboarded && !isRemoteOffboarded) {
            if (remoteUpdated == null || !remoteUpdated.isAfter(localUpdated)) {
              // Local offboarding is newer or authoritative — do not resurrect
              continue;
            }
          } else if (remoteUpdated != null && localUpdated.isAfter(remoteUpdated)) {
            // Local record has more recent edits than remote document
            continue;
          }
        }
        final docBranchId = data['branchId'] as String? ?? doc.reference.parent.parent?.id ?? branchId;

        final record = Map<String, dynamic>.from(data);
        record['id'] = localId;
        record['localId'] = localId;
        record['branchId'] = docBranchId;
        record['syncStatus'] = 'synced';

        for (final field in ['dob', 'cnicExpiry', 'joiningDate', 'exitDate', 'createdAt', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        updates[localId] = _sanitize(record);
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
        // Simultaneously sync biometric PINs into credential cache
        if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
          final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
          final credUpdates = <String, Map<String, dynamic>>{};
          for (final entry in updates.entries) {
            final emp = entry.value as Map;
            final isInactive = emp['isActive'] == false ||
                emp['status'] == 'Inactive' ||
                emp['status'] == 'Terminated' ||
                emp['isDeleted'] == true ||
                isEmployeeDeleted(entry.key);
            if (isInactive) {
              credBox.delete(entry.key).ignore();
              continue;
            }
            final empPin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
            final empId = entry.key;
            final existingCred = credBox.get(empId);
            if (existingCred is Map) {
              final localCredPin = (existingCred['biometricPin'] ?? existingCred['pin'] ?? '').toString().trim();
              if (localCredPin.isNotEmpty && localCredPin != empPin) {
                continue; // Preserve local assigned PIN
              }
            }

            if (empPin.isNotEmpty) {
              final isTeacher = (emp['role']?.toString().toLowerCase().contains('teacher') == true) ||
                  (emp['department']?.toString().toLowerCase().contains('teacher') == true);
              credUpdates[empId] = {
                'id': empId,
                'biometricPin': empPin,
                'entityId': empId,
                'entityName': emp['name']?.toString() ?? 'Employee',
                'entityType': isTeacher ? 'teacher' : 'employee',
                'branchId': emp['branchId']?.toString() ?? branchId,
                'enrolledAt': emp['createdAt']?.toString() ?? DateTime.now().toIso8601String(),
                'active': emp['isActive'] != false,
              };
            }
          }
          if (credUpdates.isNotEmpty) {
            await credBox.putAll(credUpdates);
          }
        }
      }
      await deduplicateEmployeeRecords();
      await box.flush();
      await _markRefreshed(key);
      debugPrint('[FinanceLS] Downloaded and unified ${docs.length} employees');
    } catch (e) {
      debugPrint('[FinanceLS] downloadEmployees error: $e');
    }
  }

  static Future<void> downloadSalaryHistory(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'salary_history_$branchId';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadSalaryHistory — cache is fresh');
      return;
    }
    try {
      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      for (final bId in branches) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('salary_history')
              .get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#18'); }
        // Uploads write branches/<b>/employees/<id>/salary_history (sync_service
        // save_salary_history). Reading only the flat collection above meant no
        // other PC ever got a salary change (one PC showed 26k, another 22k).
        final empIds = <String>{};
        try {
          for (final e in getEmployees(bId)) {
            final id = (e['id'] ?? e['employeeId'] ?? '').toString();
            if (id.isNotEmpty) empIds.add(id);
          }
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#19'); }
        for (final empId in empIds) {
          try {
            final snap = await FirebaseFirestore.instance
                .collection('branches').doc(bId)
                .collection('employees').doc(empId)
                .collection('salary_history')
                .get()
                .timeout(const Duration(seconds: 10));
            docs.addAll(snap.docs);
          } catch (e, st) { logQuiet(e, st, 'finance_local_storage#20'); }
        }
      }
      final box = salaryHistoryBox;
      final Map<String, dynamic> updates = {};
      for (final doc in docs) {
        final pathSegments = doc.reference.path.split('/');
        final docBranchId = pathSegments.length >= 2 ? pathSegments[1] : branchId;
        final employeeId = doc.data()['employeeId']?.toString() ?? (pathSegments.length >= 4 ? pathSegments[3] : 'unknown');
        final historyId = doc.id;

        final key = '${employeeId}_$historyId';
        final localRecord = box.get(key);
        if (localRecord is Map && localRecord['syncStatus'] == 'pending') {
          continue;
        }

        final data = doc.data();
        final record = Map<String, dynamic>.from(data);
        record['id'] = historyId;
        record['localId'] = historyId;
        record['branchId'] = docBranchId;
        record['syncStatus'] = 'synced';

        for (final field in ['effectiveDate', 'createdAt', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        updates[key] = _sanitize(record);
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
      }
      await box.flush();
      await _markRefreshed('salary_history_$branchId');
      debugPrint('[FinanceLS] Downloaded salary history');
    } catch (e) {
      debugPrint('[FinanceLS] downloadSalaryHistory error: $e');
    }
  }

  static Future<void> downloadAttendance(String branchId, {bool force = false, String? specificDateStr, String? monthKey, String? camp}) =>
      SyncActivity.download('attendance', () => _downloadAttendance(branchId, force: force, specificDateStr: specificDateStr, monthKey: monthKey, camp: camp));

  static Future<void> _downloadAttendance(String branchId, {bool force = false, String? specificDateStr, String? monthKey, String? camp}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final effectiveMonthKey = monthKey ?? (specificDateStr == null ? DateFormat('yyyy-MM').format(DateTime.now()) : null);
    final key = 'attendance_${branchId}_${camp ?? ''}${effectiveMonthKey != null ? '_$effectiveMonthKey' : ''}';
    if (!force && specificDateStr == null && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadAttendance — cache is fresh');
      return;
    }
    try {
      final box = attendanceBox;
      final Map<String, dynamic> updates = {};
      final List<String> branches = _getKnownBranchIds(branchId);

      void processDoc(dynamic doc, String dStr) {
        final employeeId = doc.id;
        final rKey = '${employeeId}_$dStr';
        final localRecord = box.get(rKey);

        final data = doc.data() as Map<String, dynamic>;
        final record = Map<String, dynamic>.from(data);
        for (final field in ['markedAt', 'createdAt', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        final empId = (record['employeeId'] ?? record['localId'] ?? record['id'])?.toString();

        // Strict Camp isolation for downloaded attendance
        final reqIsSaddar = branchId.toLowerCase().contains('saddar') || (camp != null && camp.toLowerCase().contains('saddar'));
        final reqIsHaji = branchId.toLowerCase().contains('haji') || (camp != null && camp.toLowerCase().contains('haji'));

        if (reqIsSaddar || reqIsHaji) {
          final matchedEmp = getEmployee(employeeId) ?? (empId != null ? getEmployee(empId) : null);
          if (matchedEmp != null) {
            if (reqIsSaddar && !isEmployeeInCamp(matchedEmp, 'Saddar Camp')) {
              return; // Exclude non-Saddar attendance when downloading Saddar
            }
            if (reqIsHaji && !isEmployeeInCamp(matchedEmp, 'Haji Camp')) {
              return; // Exclude non-Haji attendance when downloading Haji Camp
            }
          }
        }

        final isPending = localRecord is Map && localRecord['syncStatus'] == 'pending';
        record['syncStatus'] = isPending ? 'pending' : 'synced';

        final existingLocal = localRecord is Map ? Map<String, dynamic>.from(localRecord) : null;
        final existingUpdate = updates[rKey] is Map ? Map<String, dynamic>.from(updates[rKey] as Map) : null;
        final merged = mergeAttendanceRecordMaps(existingUpdate, _mergeDownloadedAttendance(existingLocal, record, isPending));
        final sanitized = _sanitize(merged ?? record);
        // A record that came from the cloud (and has no local punches waiting) IS uploaded:
        // say so fully. With only syncStatus set, the attendance sweeps took it for unsynced
        // and queued every downloaded day for upload again.
        if (!isPending) {
          sanitized['syncStatus'] = 'synced';
          sanitized['synced'] = true;
          sanitized['pendingSync'] = false;
          sanitized['lastSyncedAt'] ??= DateTime.now().toUtc().toIso8601String();
        }
        updates[rKey] = sanitized;

        if (empId != null && empId.isNotEmpty && empId != employeeId) {
          final aliasKey = '${empId}_$dStr';
          final existingAlias = updates[aliasKey] is Map ? Map<String, dynamic>.from(updates[aliasKey] as Map) : null;
          updates[aliasKey] = _sanitize(mergeAttendanceRecordMaps(existingAlias, sanitized) ?? sanitized);
        }
        final pin = (record['pin'] ?? record['biometricPin'])?.toString().trim();
        if (pin != null && pin.isNotEmpty && pin != employeeId) {
          final pinKey = '${pin}_$dStr';
          final existingPin = updates[pinKey] is Map ? Map<String, dynamic>.from(updates[pinKey] as Map) : null;
          updates[pinKey] = _sanitize(mergeAttendanceRecordMaps(existingPin, sanitized) ?? sanitized);
        }
      }

      await Future.wait(branches.map((bId) async {
        try {
          if (specificDateStr != null && specificDateStr.isNotEmpty) {
            final recSnap = await FirebaseFirestore.instance
                .collection('branches')
                .doc(bId)
                .collection('employee_attendance')
                .doc(specificDateStr)
                .collection('records')
                .get()
                .timeout(const Duration(seconds: 6));

            for (final doc in recSnap.docs) {
              processDoc(doc, specificDateStr);
            }
          } else if (effectiveMonthKey != null && effectiveMonthKey.isNotEmpty) {
            final dateDocsSnap = await FirebaseFirestore.instance
                .collection('branches')
                .doc(bId)
                .collection('employee_attendance')
                .where(FieldPath.documentId, isGreaterThanOrEqualTo: '$effectiveMonthKey-01')
                .where(FieldPath.documentId, isLessThanOrEqualTo: '$effectiveMonthKey-31')
                .get()
                .timeout(const Duration(seconds: 6));

            await Future.wait(dateDocsSnap.docs.map((dateDoc) async {
              try {
                final dStr = dateDoc.id;
                final recSnap = await dateDoc.reference.collection('records').get().timeout(const Duration(seconds: 4));
                for (final doc in recSnap.docs) {
                  processDoc(doc, dStr);
                }
              } catch (e, st) { logQuiet(e, st, 'finance_local_storage#21'); }
            }));
          } else {
            final fetchLimit = force ? 31 : 14;
            final dateDocsSnap = await FirebaseFirestore.instance
                .collection('branches')
                .doc(bId)
                .collection('employee_attendance')
                .orderBy(FieldPath.documentId, descending: true)
                .limit(fetchLimit)
                .get()
                .timeout(const Duration(seconds: 6));

            await Future.wait(dateDocsSnap.docs.map((dateDoc) async {
              try {
                final dStr = dateDoc.id;
                final recSnap = await dateDoc.reference.collection('records').get().timeout(const Duration(seconds: 4));
                for (final doc in recSnap.docs) {
                  processDoc(doc, dStr);
                }
              } catch (e, st) { logQuiet(e, st, 'finance_local_storage#22'); }
            }));
          }
        } catch (be) {
          debugPrint('[FinanceLS] Branch $bId attendance download note: $be');
        }
      }));

      if (updates.isNotEmpty) {
        await box.putAll(updates);
        await box.flush();
      }
      await deduplicateAndMergeAttendanceRecords();
      await _markRefreshed(key);
      await _markRefreshed('attendance_$branchId');
      debugPrint('[FinanceLS] Downloaded and merged ${updates.length} attendance records for $branchId');
    } catch (e) {
      debugPrint('[FinanceLS] downloadAttendance error: $e');
    }
  }

  static Future<void> downloadSalaryLedger(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'salary_ledger_$branchId';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadSalaryLedger — cache is fresh');
      return;
    }
    try {
      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      for (final bId in branches) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('employee_salaries')
              .get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#23'); }
      }

      final remote = <Map<String, dynamic>>[];
      for (final doc in docs) {
        remote.add(_ledgerRecordFromCloud(doc.data(), doc.id, doc.reference.parent.parent?.id ?? branchId));
      }
      await mergeDownloadedSalaryLedger(remote);
      await _markRefreshed(key);
      debugPrint('[FinanceLS] Downloaded ${docs.length} ledger entries');
    } catch (e) {
      debugPrint('[FinanceLS] downloadSalaryLedger error: $e');
    }
  }

  /// A cloud salary-ledger document as a local record (same fields as before).
  static Map<String, dynamic> _ledgerRecordFromCloud(Map<String, dynamic> data, String docId, String pathBranchId) {
    final recordId = data['localId'] as String? ?? docId;
    final record = Map<String, dynamic>.from(data);
    record['id'] = recordId;
    record['localId'] = recordId;
    record['branchId'] = data['branchId'] as String? ?? pathBranchId;
    record['syncStatus'] = 'synced';
    for (final field in ['date', 'createdAt', 'updatedAt', 'voidedAt']) {
      if (record[field] is Timestamp) {
        record[field] = (record[field] as Timestamp).toDate().toIso8601String();
      }
    }
    return _sanitize(record);
  }

  /// Merges downloaded salary-ledger records into this PC (2026-12-05).
  /// As before: a cloud copy replaces this PC's uploaded copy, and an unsent local
  /// copy is never overwritten. New: when a cloud payout and this PC's payout share
  /// one id but are different payments (two offline PCs paid the same month), both
  /// are kept — the one that is not the cloud's copy goes under
  /// `<id>_dup_<token>` and is uploaded — and the later payment is marked
  /// "possible duplicate". Nothing is deleted or reversed.
  static Future<void> mergeDownloadedSalaryLedger(List<Map<String, dynamic>> remoteRecords) async {
    final box = salaryLedgerBox;
    final updates = <String, dynamic>{};
    for (final r in remoteRecords) {
      final recordId = (r['localId'] ?? r['id'] ?? '').toString();
      if (recordId.isEmpty) continue;
      final remote = Map<String, dynamic>.from(r)
        ..['id'] = recordId
        ..['localId'] = recordId
        ..['syncStatus'] = 'synced';
      final local = box.get(recordId);
      final localPending = local is Map && local['syncStatus'] == 'pending';

      if (local is Map &&
          PayrollPayoutRules.isPayout(local) &&
          PayrollPayoutRules.isPayout(remote) &&
          PayrollPayoutRules.hasToken(local) &&
          PayrollPayoutRules.hasToken(remote) &&
          PayrollPayoutRules.paymentKeyOf(local) != PayrollPayoutRules.paymentKeyOf(remote)) {
        final localCopy = Map<String, dynamic>.from(local);
        if (localPending && !PayrollPayoutRules.isReversed(remote)) {
          // Our unsent payout will replace the cloud copy: keep the cloud one aside.
          await _keepPaymentCopy(remote, recordId, alsoCheck: updates);
          continue;
        }
        // The cloud copy stays under the id; ours is kept aside and uploaded. (A
        // reversed cloud copy would refuse our unsent one under the same id.)
        await _keepPaymentCopy(localCopy, recordId, alsoCheck: updates);
        if (localPending) await _dropQueuedLedgerUpload(recordId, localCopy['paymentToken']?.toString());
        updates[recordId] = _sanitize(remote);
        continue;
      }

      if (localPending) continue;
      updates[recordId] = _sanitize(remote);
    }
    if (updates.isNotEmpty) {
      await box.putAll(updates);
    }
    await box.flush();
    await markPossibleDuplicatePayouts();
  }

  /// Stores [payment] under `<recordId>_dup_<token>` (pending upload) unless this
  /// PC already holds a record of that payment.
  static Future<void> _keepPaymentCopy(Map<String, dynamic> payment, String recordId, {Map<String, dynamic> alsoCheck = const {}}) async {
    final tok = (payment['paymentToken'] ?? '').toString();
    if (tok.isEmpty) return;
    for (final key in salaryLedgerBox.keys) {
      if (key.toString() == recordId) continue;
      final v = salaryLedgerBox.get(key);
      if (v is Map && (v['paymentToken'] ?? '').toString() == tok) return; // already kept
    }
    for (final e in alsoCheck.entries) {
      if (e.key == recordId) continue;
      final v = e.value;
      if (v is Map && (v['paymentToken'] ?? '').toString() == tok) return; // arriving in this download
    }
    final copyId = PayrollPayoutRules.duplicateCopyId(recordId, tok);
    final now = _nowIso();
    final copy = Map<String, dynamic>.from(payment)
      ..['id'] = copyId
      ..['localId'] = copyId
      ..['remoteId'] = null
      ..['copyOfId'] = recordId
      ..['keptFromClashAt'] = now
      ..['syncStatus'] = 'pending';
    final s = _sanitize(copy);
    await salaryLedgerBox.put(copyId, s);
    final copyBranch = _ledgerBranchOf(s);
    await LocalStorageService.enqueueSync({
      'type': 'save_salary_ledger',
      'branchId': copyBranch,
      'recordId': copyId,
      'data': s,
    });
    await logAction(
      branchId: copyBranch,
      entityType: 'salary_ledger',
      entityId: copyId,
      action: 'keep_duplicate_payout',
      performedBy: 'system',
      reason: 'Two PCs saved a salary payout for the same employee and month under $recordId. '
          'This payment is kept as $copyId so a person can check it: ${PayrollPayoutRules.describePayment(s)}.',
      rawData: s,
    );
  }

  /// Removes this PC's queued upload of [recordId] when it holds payment [token]
  /// (that payment now uploads under its kept-copy id instead).
  static Future<void> _dropQueuedLedgerUpload(String recordId, String? token) async {
    if (token == null || token.isEmpty || !Hive.isBoxOpen(LocalStorageService.syncBox)) return;
    final q = Hive.box(LocalStorageService.syncBox);
    for (final key in q.keys.toList()) {
      final k = key.toString();
      if (!k.startsWith('sync_save_salary_ledger_') || !k.endsWith('_$recordId')) continue;
      final item = q.get(key);
      if (item is! Map || item['type'] != 'save_salary_ledger' || item['recordId']?.toString() != recordId) continue;
      final data = item['data'];
      if (data is Map && (data['paymentToken'] ?? '').toString() == token) await q.delete(key);
    }
  }

  /// Marks every live payout after the first one of an employee + month as
  /// "possible duplicate" (`possibleDuplicate`, `duplicateOfId`) and clears the
  /// mark once only one is left. Local marks only: never reverses anything.
  static Future<void> markPossibleDuplicatePayouts() async {
    final box = salaryLedgerBox;
    final marks = PayrollPayoutRules.duplicateMarks(box.values);
    final changes = <dynamic, dynamic>{};
    for (final key in box.keys) {
      final v = box.get(key);
      if (v is! Map || !PayrollPayoutRules.isPayout(v)) continue;
      final id = PayrollPayoutRules.idOf(v);
      final want = marks[id];
      final has = v['possibleDuplicate'] == true;
      if (want != null && (!has || v['duplicateOfId'] != want)) {
        changes[key] = Map<String, dynamic>.from(v)
          ..['possibleDuplicate'] = true
          ..['duplicateOfId'] = want;
      } else if (want == null && has) {
        changes[key] = Map<String, dynamic>.from(v)
          ..['possibleDuplicate'] = false
          ..remove('duplicateOfId');
      }
    }
    if (changes.isNotEmpty) await box.putAll(changes);
  }

  /// The branch a ledger record uploads under: its branch (downloaded records),
  /// else the branch it was paid under, else the employee's branch.
  static String _ledgerBranchOf(Map rec) {
    for (final f in ['branchId', 'payBranchId']) {
      final b = (rec[f] ?? '').toString().trim();
      if (b.isNotEmpty && b != 'all' && b != 'global') return b;
    }
    final emp = getEmployee((rec['employeeId'] ?? '').toString());
    return (emp?['branchId'] ?? '').toString().trim();
  }

  /// The expense copy id of a payout payment.
  static String payoutExpenseId(String paymentToken) => 'payout_exp_$paymentToken';

  static String Function()? pcNameForTests;

  /// This PC's name as shown to people ("on PC OFFICE-1"); '' when unknown.
  static String thisPcName() {
    final f = pcNameForTests;
    if (f != null) return f();
    if (kIsWeb) return 'Web browser';
    try {
      return Platform.localHostname;
    } catch (_) {
      return '';
    }
  }

  /// Test hook: replaces the cloud read of an employee's salary records.
  static Future<List<Map<String, dynamic>>> Function(String employeeId, List<String> branchIds)? cloudPayoutsFetcherForTests;

  /// Checks, before paying, whether [employeeId] already has a live payout for
  /// [monthKey]: on this PC, and in the cloud when it answers within [timeout]
  /// (offline still works: then only this PC is checked, `cloudChecked` false).
  /// Cloud records found are stored here like a download.
  static Future<PayoutCheck> checkPayoutAllowed({
    required String employeeId,
    required String monthKey,
    required List<String> branchIds,
    String? employeeName,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    var cloudChecked = false;
    final branches = <String>{
      for (final b in branchIds)
        if (b.trim().isNotEmpty) b.trim(), // 'all' too: an HQ payout uploads there
    }.toList();
    if (branches.isNotEmpty) {
      try {
        final fetch = cloudPayoutsFetcherForTests ?? _fetchCloudPayouts;
        final remote = await fetch(employeeId, branches).timeout(timeout);
        cloudChecked = true;
        final forMonth = remote
            .where((r) => PayrollPayoutRules.isPayout(r) && (r['monthKey'] ?? '').toString() == monthKey)
            .toList();
        if (forMonth.isNotEmpty) await mergeDownloadedSalaryLedger(forMonth);
      } catch (e) {
        debugPrint('[FinanceLS] payout cloud check not done: $e');
      }
    }
    final live = PayrollPayoutRules.livePayments(
      PayrollPayoutRules.payoutsFor(salaryLedgerBox.values, employeeId, monthKey),
    );
    if (live.isEmpty) return PayoutCheck(existing: null, cloudChecked: cloudChecked);
    return PayoutCheck(
      existing: live.first,
      cloudChecked: cloudChecked,
      message: PayrollPayoutRules.alreadyPaidMessage(live.first, employeeName: employeeName),
    );
  }

  static Future<List<Map<String, dynamic>>> _fetchCloudPayouts(String employeeId, List<String> branchIds) async {
    final out = <Map<String, dynamic>>[];
    for (final bId in branchIds) {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(bId)
          .collection('employee_salaries')
          .where('employeeId', isEqualTo: employeeId)
          .get(const GetOptions(source: Source.server));
      for (final doc in snap.docs) {
        out.add(_ledgerRecordFromCloud(doc.data(), doc.id, bId));
      }
    }
    return out;
  }

  static Future<void> downloadFinanceSettings(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'finance_settings_$branchId';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadFinanceSettings — cache is fresh');
      return;
    }
    try {
      final box = settingsBox;
      final Map<String, dynamic> updates = {};
      final branches = _getKnownBranchIds(branchId);
      for (final bId in branches) {
        try {
          final doc = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('settings')
              .doc('workSchedule')
              .get();
          if (doc.exists) {
            final data = doc.data()!;
            final record = Map<String, dynamic>.from(data);
            record['branchId'] = bId;
            record['syncStatus'] = 'synced';
            updates[bId] = _sanitize(record);
          }
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#24'); }
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
      }
      await box.flush();
      await _markRefreshed(key);
      debugPrint('[FinanceLS] Downloaded settings');
    } catch (e) {
      debugPrint('[FinanceLS] downloadFinanceSettings error: $e');
    }
  }

  static Future<void> downloadTransfers(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'transfers_$branchId';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadTransfers — cache is fresh');
      return;
    }
    try {
      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      for (final bId in branches) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('branch_transfers')
              .get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#25'); }
      }
      final box = transfersBox;
      final Map<String, dynamic> updates = {};
      for (final doc in docs) {
        final pathSegments = doc.reference.path.split('/');
        final docBranchId = pathSegments.length >= 2 ? pathSegments[1] : branchId;
        final transferId = doc.id;

        final localRecord = box.get(transferId);
        if (localRecord is Map && localRecord['syncStatus'] == 'pending') {
          continue;
        }

        final data = doc.data();
        final record = Map<String, dynamic>.from(data);
        record['id'] = transferId;
        record['localId'] = transferId;
        record['branchId'] = docBranchId;
        record['syncStatus'] = 'synced';

        for (final field in ['effectiveDate', 'createdAt', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        updates[transferId] = _sanitize(record);
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
      }
      await box.flush();
      await _markRefreshed('transfers_$branchId');
      debugPrint('[FinanceLS] Downloaded transfers');
    } catch (e) {
      debugPrint('[FinanceLS] downloadTransfers error: $e');
    }
  }

  static Future<void> downloadAuditLogs(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final ttlKey = 'audit_logs_$branchId';
    if (!force && !_shouldRefresh(ttlKey)) {
      debugPrint('[FinanceLS] Skipping downloadAuditLogs — cache is fresh');
      return;
    }
    try {
      final sBox = Hive.box(LocalStorageService.financeSettingsBox);
      final lastSyncRaw = sBox.get('__audit_last_ts_$branchId') as String?;
      Timestamp? lastSyncTs;
      if (lastSyncRaw != null) {
        final parsed = DateTime.tryParse(lastSyncRaw);
        if (parsed != null) lastSyncTs = Timestamp.fromDate(parsed);
      }

      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      for (final bId in branches) {
        try {
          var q = FirebaseFirestore.instance
              .collection('branches').doc(bId).collection('audit_logs')
              .where('module', isEqualTo: 'finance');
          if (lastSyncTs != null) q = q.where('timestamp', isGreaterThan: lastSyncTs);
          final snap = await q.get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#26'); }
      }

      final box = auditLogsBox;
      final Map<String, dynamic> updates = {};
      for (final doc in docs) {
        final data = doc.data();
        if (data['module'] != 'finance') continue;

        final logId = data['id'] as String? ?? doc.id;
        final docBranchId = data['branchContext'] as String? ?? doc.reference.parent.parent?.id ?? branchId;

        final record = Map<String, dynamic>.from(data);
        record['id'] = logId;
        record['localId'] = logId;
        record['branchContext'] = docBranchId;
        record['syncStatus'] = 'synced';

        for (final field in ['timestamp', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        updates[logId] = _sanitize(record);
      }
      if (docs.isNotEmpty) {
        await sBox.put('__audit_last_ts_$branchId', DateTime.now().toUtc().toIso8601String());
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
      }
      await box.flush();
      await _markRefreshed(ttlKey);
      debugPrint('[FinanceLS] Downloaded ${docs.length} audit logs (incremental)');
    } catch (e) {
      debugPrint('[FinanceLS] downloadAuditLogs error: $e');
    }
  }

  static Future<void> downloadFinanceHolidays(String branchId) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    try {
      final snap = await FirebaseFirestore.instance
          .collection('branches')
          .doc(branchId)
          .collection('finance_holidays')
          .get();

      final box = Hive.box(LocalStorageService.financeHolidaysBox);
      final prefix = '${branchId.toLowerCase().trim()}__hol__';
      
      // Clear existing cached holidays for this branch first
      final keysToDelete = box.keys.where((k) => k.toString().startsWith(prefix)).toList();
      await box.deleteAll(keysToDelete);

      final Map<String, dynamic> holidayUpdates = {};
      for (final doc in snap.docs) {
        final key = '$prefix${doc.id}';
        holidayUpdates[key] = _sanitize(doc.data());
      }
      if (holidayUpdates.isNotEmpty) {
        await box.putAll(holidayUpdates);
      }
      await box.flush();
      debugPrint('[FinanceLS] Downloaded and cached ${snap.docs.length} finance holidays.');
    } catch (e) {
      debugPrint('[FinanceLS] Error downloading finance holidays: $e');
    }
  }

  static Future<void> downloadLoans(String branchId, {bool force = false}) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    final key = 'loans_$branchId';
    if (!force && !_shouldRefresh(key)) {
      debugPrint('[FinanceLS] Skipping downloadLoans — cache is fresh');
      return;
    }
    try {
      final branches = _getKnownBranchIds(branchId);
      final List<QueryDocumentSnapshot<Map<String, dynamic>>> docs = [];
      for (final bId in branches) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('branches')
              .doc(bId)
              .collection('finance_loans')
              .get();
          docs.addAll(snap.docs);
        } catch (e, st) { logQuiet(e, st, 'finance_local_storage#27'); }
      }

      final box = Hive.box(LocalStorageService.financeLoansBox);
      final Map<String, dynamic> updates = {};
      for (final doc in docs) {
        final data = doc.data();
        final loanId = data['localId'] as String? ?? doc.id;
        final localRecord = box.get(loanId);
        if (localRecord is Map && localRecord['syncStatus'] == 'pending') {
          continue;
        }
        final docBranchId = data['branchId'] as String? ?? doc.reference.parent.parent?.id ?? branchId;

        final record = Map<String, dynamic>.from(data);
        record['id'] = loanId;
        record['localId'] = loanId;
        record['branchId'] = docBranchId;
        record['syncStatus'] = 'synced';

        for (final field in ['dateIssued', 'closedAt', 'createdAt', 'updatedAt']) {
          if (record[field] is Timestamp) {
            record[field] = (record[field] as Timestamp).toDate().toIso8601String();
          }
        }

        updates[loanId] = _sanitize(record);
      }
      if (updates.isNotEmpty) {
        await box.putAll(updates);
      }
      await box.flush();
      await _markRefreshed(key);
      debugPrint('[FinanceLS] Downloaded ${docs.length} loans');
    } catch (e) {
      debugPrint('[FinanceLS] downloadLoans error: $e');
    }
  }

  static Future<void> downloadAllFinanceData(String branchId) =>
      SyncActivity.download('office & finance data', () => _downloadAllFinanceData(branchId));

  static Future<void> _downloadAllFinanceData(String branchId) async {
    if (!BranchScope.mayDownload(branchId)) return; // branch scope (user, 2026-12-04)
    await downloadEmployees(branchId);
    await downloadSalaryHistory(branchId);
    await downloadAttendance(branchId);
    await downloadSalaryLedger(branchId);
    await downloadFinanceSettings(branchId);
    await downloadTransfers(branchId);
    await downloadAuditLogs(branchId);
    await downloadFinanceHolidays(branchId);
    await downloadLoans(branchId);
  }

  // ── Smart User-Employee Linking Helpers ─────────────────────────────────────

  /// Helper to sanitize CNIC numbers by removing dashes, spaces, and slashes
  static String _cleanCnic(String cnic) {
    return cnic.replaceAll(RegExp(r'[^0-9]'), '');
  }

  /// Automatically finds matching Employee for a User based on:
  /// 1. CNIC Match (highest confidence)
  /// 2. Email Match
  /// 3. Name + Department + Role Match
  static Map<String, dynamic>? findMatchingEmployeeForUser({
    required String branchId,
    String? cnic,
    String? email,
    String? username,
    String? department,
    String? role,
  }) {
    if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return null;
    final empBox = Hive.box(LocalStorageService.employeesBox);

    final cleanCnic = (cnic != null && cnic.isNotEmpty) ? _cleanCnic(cnic) : '';
    final cleanEmail = email?.trim().toLowerCase() ?? '';
    final cleanName = username?.trim().toLowerCase() ?? '';
    final cleanDept = department?.trim().toLowerCase() ?? '';
    final cleanRole = role?.trim().toLowerCase() ?? '';

    Map<String, dynamic>? bestMatch;
    String matchReason = '';

    for (var val in empBox.values) {
      if (val is Map) {
        final emp = Map<String, dynamic>.from(val);

        // Filter by branch if applicable
        final empBranch = emp['branchId']?.toString() ?? '';
        if (branchId.isNotEmpty && empBranch.isNotEmpty && empBranch != branchId && empBranch != 'all') {
          continue;
        }

        final empCnic = _cleanCnic(emp['cnic']?.toString() ?? emp['identification']?.toString() ?? '');
        final empEmail = (emp['email']?.toString() ?? '').trim().toLowerCase();
        final empName = (emp['name']?.toString() ?? '').trim().toLowerCase();
        final empDept = (emp['department']?.toString() ?? '').trim().toLowerCase();
        final empRole = (emp['designation']?.toString() ?? emp['role']?.toString() ?? '').trim().toLowerCase();

        // 1. Check CNIC Match
        if (cleanCnic.length >= 10 && empCnic.length >= 10 && cleanCnic == empCnic) {
          bestMatch = emp;
          matchReason = 'Matched by CNIC ($cleanCnic)';
          break; // Highest priority match
        }

        // 2. Check Email Match
        if (bestMatch == null && cleanEmail.isNotEmpty && empEmail.isNotEmpty && cleanEmail == empEmail) {
          bestMatch = emp;
          matchReason = 'Matched by Email ($cleanEmail)';
        }

        // 3. Check Name + Department + Role Match
        if (bestMatch == null && cleanName.isNotEmpty && empName.isNotEmpty && cleanName == empName) {
          final deptMatches = cleanDept.isEmpty || empDept.isEmpty || cleanDept == empDept;
          final roleMatches = cleanRole.isEmpty || empRole.isEmpty || cleanRole == empRole;
          if (deptMatches && roleMatches) {
            bestMatch = emp;
            matchReason = 'Matched by Name ($empName) & Department/Role';
          } else {
            // Also accept name match even if department/role slightly differ to prevent duplicate records
            bestMatch = emp;
            matchReason = 'Matched by Name ($empName)';
          }
        }
      }
    }

    if (bestMatch != null) {
      final res = Map<String, dynamic>.from(bestMatch);
      res['matchReason'] = matchReason;
      return res;
    }

    return null;
  }

  /// Manually or Programmatically links a User account to an Employee profile
  static Future<bool> linkUserToEmployee({
    required String userId,
    required String employeeId,
  }) async {
    try {
      String empName = '';
      String userRole = '';
      String userName = '';
      String empBranch = '';

      // 1. Fetch employee info if present
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        final empRaw = empBox.get(employeeId);
        if (empRaw is Map) {
          empName = (empRaw['name'] ?? '').toString();
          empBranch = (empRaw['branchId'] ?? '').toString();
        }
      }

      // 2. Update User Record in local_users
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final usersBox = Hive.box(LocalStorageService.usersBox);
        final userRaw = usersBox.get(userId);
        if (userRaw is Map) {
          final uMap = Map<String, dynamic>.from(userRaw);
          uMap['employeeId'] = employeeId;
          uMap['linkedEmployeeId'] = employeeId;
          if (empName.isNotEmpty) uMap['linkedEmployeeName'] = empName;
          userRole = (uMap['role'] ?? '').toString();
          userName = (uMap['username'] ?? uMap['name'] ?? '').toString();
          await usersBox.put(userId, uMap);
          await usersBox.flush();
        }
      }

      // 3. Update Employee Record in local_employees
      if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        final empRaw = empBox.get(employeeId);
        if (empRaw is Map) {
          final eMap = Map<String, dynamic>.from(empRaw);
          eMap['userId'] = userId;
          eMap['linkedUserId'] = userId;
          if (userName.isNotEmpty) eMap['linkedUserName'] = userName;
          if (userRole.isNotEmpty) eMap['linkedUserRole'] = userRole;
          await empBox.put(employeeId, eMap);
          await empBox.flush();
        }
      }

      // 4. Update Firestore if online
      try {
        await FirebaseFirestore.instance.collection('users').doc(userId).set({
          'employeeId': employeeId,
          'linkedEmployeeId': employeeId,
          if (empName.isNotEmpty) 'linkedEmployeeName': empName,
        }, SetOptions(merge: true));
        final bId = LocalStorageService.sanitizeBranchId(empBranch, fallback: 'karachi');
        await FirebaseFirestore.instance.collection('branches').doc(bId).collection('employees').doc(employeeId).set({
          'userId': userId,
          'linkedUserId': userId,
          if (userName.isNotEmpty) 'linkedUserName': userName,
          if (userRole.isNotEmpty) 'linkedUserRole': userRole,
        }, SetOptions(merge: true));
      } catch (e) {
        debugPrint('[FinanceLS] Firestore user-employee link update warning: $e');
      }

      debugPrint('[FinanceLS] Successfully linked User $userId <-> Employee $employeeId');
      return true;
    } catch (e) {
      debugPrint('[FinanceLS] Error linking user to employee: $e');
      return false;
    }
  }

  /// Disconnects / Unlinks a User account from an Employee profile
  static Future<bool> unlinkUserAndEmployee({
    required String userId,
    String? employeeId,
  }) async {
    try {
      String resolvedEmpId = employeeId ?? '';
      String empBranch = '';

      // 1. Clear link in local_users
      if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
        final usersBox = Hive.box(LocalStorageService.usersBox);
        final userRaw = usersBox.get(userId);
        if (userRaw is Map) {
          final uMap = Map<String, dynamic>.from(userRaw);
          resolvedEmpId = (uMap['employeeId'] ?? uMap['linkedEmployeeId'] ?? resolvedEmpId).toString();
          uMap.remove('employeeId');
          uMap.remove('linkedEmployeeId');
          uMap.remove('linkedEmployeeName');
          await usersBox.put(userId, uMap);
          await usersBox.flush();
        }
      }

      // 2. Clear link in local_employees
      if (resolvedEmpId.isNotEmpty && Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        final empBox = Hive.box(LocalStorageService.employeesBox);
        final empRaw = empBox.get(resolvedEmpId);
        if (empRaw is Map) {
          final eMap = Map<String, dynamic>.from(empRaw);
          empBranch = (eMap['branchId'] ?? '').toString();
          eMap.remove('userId');
          eMap.remove('linkedUserId');
          eMap.remove('linkedUserName');
          eMap.remove('linkedUserRole');
          await empBox.put(resolvedEmpId, eMap);
          await empBox.flush();
        }
      }

      // 3. Update Firestore if online
      try {
        await FirebaseFirestore.instance.collection('users').doc(userId).update({
          'employeeId': FieldValue.delete(),
          'linkedEmployeeId': FieldValue.delete(),
          'linkedEmployeeName': FieldValue.delete(),
        });
        if (resolvedEmpId.isNotEmpty) {
          final bId = LocalStorageService.sanitizeBranchId(empBranch, fallback: 'karachi');
          await FirebaseFirestore.instance.collection('branches').doc(bId).collection('employees').doc(resolvedEmpId).update({
            'userId': FieldValue.delete(),
            'linkedUserId': FieldValue.delete(),
            'linkedUserName': FieldValue.delete(),
            'linkedUserRole': FieldValue.delete(),
          });
        }
      } catch (e) {
        debugPrint('[FinanceLS] Firestore unlink update warning: $e');
      }

      debugPrint('[FinanceLS] Successfully unlinked User $userId and Employee $resolvedEmpId');
      return true;
    } catch (e) {
      debugPrint('[FinanceLS] Error unlinking user and employee: $e');
      return false;
    }
  }

  /// Creates or updates a unified Employee profile for an App User account.
  /// Guarantees that registering a user automatically registers them as an Employee in Finance & HR.
  static Future<String> createOrUpdateUnifiedEmployeeProfile({
    required String userId,
    required String username,
    required String email,
    required String role,
    required String branchId,
    String? cnic,
    String? phone,
    String? department,
    double? baseSalary,
    String? bankName,
    String? bankAccount,
    String? profilePictureUrl,
  }) async {
    try {
      final empBox = employeesBox;

      // 1. Check if employee already exists for this user ID, CNIC, or Email
      Map<String, dynamic>? existingEmp = findMatchingEmployeeForUser(
        branchId: branchId,
        cnic: cnic,
        email: email,
        username: username,
        department: department,
        role: role,
      );

      String empId = existingEmp?['id']?.toString() ?? existingEmp?['localId']?.toString() ?? '';
      if (empId.isEmpty) {
        empId = 'EMP_${const Uuid().v4()}';
      }

      final deptName = (department != null && department.isNotEmpty)
          ? department
          : (role.toLowerCase().contains('doc') ? 'Dispensary' : 'Office');

      final cleanTitleName = formatCleanEmployeeName(username);
      Map<String, dynamic> finalEmpRecord;

      if (existingEmp != null) {
        final merged = Map<String, dynamic>.from(existingEmp);
        merged['userId'] = userId;
        merged['linkedUserId'] = userId;
        if (email.isNotEmpty) merged['email'] = email.trim().toLowerCase();
        if ((merged['phone'] == null || merged['phone'].toString().isEmpty) && phone != null) {
          merged['phone'] = phone;
        }
        if ((merged['cnic'] == null || merged['cnic'].toString().isEmpty) && cnic != null) {
          merged['cnic'] = cnic;
          merged['identification'] = cnic;
        }
        merged['updatedAt'] = _nowIso();
        finalEmpRecord = merged;
        await empBox.put(empId, _sanitize(merged));
      } else {
        final empData = <String, dynamic>{
          'id': empId,
          'localId': empId,
          'userId': userId,
          'linkedUserId': userId,
          'name': cleanTitleName,
          'email': email.trim().toLowerCase(),
          'phone': phone ?? '',
          'cnic': cnic ?? '',
          'identification': cnic ?? '',
          'role': role,
          'designation': role,
          'department': deptName,
          'branchId': branchId,
          'currentSalary': baseSalary ?? 0.0,
          'baseSalary': baseSalary ?? 0.0,
          'bankName': bankName ?? 'Cash',
          'bankAccount': bankAccount ?? '',
          'profilePictureUrl': profilePictureUrl ?? '',
          'isActive': true,
          'status': 'Active',
          'joiningDate': DateFormat('yyyy-MM-dd').format(DateTime.now()),
          'createdAt': _nowIso(),
          'updatedAt': _nowIso(),
          'syncStatus': 'synced',
        };
        finalEmpRecord = empData;
        await empBox.put(empId, _sanitize(empData));
      }
      await empBox.flush();

      // 2. Link in User record
      await linkUserToEmployee(userId: userId, employeeId: empId);

      // 3. Sync to Firestore
      try {
        final bId = LocalStorageService.sanitizeBranchId(branchId, fallback: 'karachi');
        await FirebaseFirestore.instance.collection('branches').doc(bId).collection('employees').doc(empId).set(_sanitize(finalEmpRecord), SetOptions(merge: true));
        await FirebaseFirestore.instance.collection('users').doc(userId).set({'employeeId': empId, 'linkedEmployeeId': empId, 'linkedEmployeeName': finalEmpRecord['name']}, SetOptions(merge: true));
      } catch (e) {
        debugPrint('[FinanceLS] Firestore unified employee sync warning: $e');
      }

      debugPrint('[FinanceLS] Successfully unified User $userId -> Employee $empId (${finalEmpRecord['name']})');
      return empId;
    } catch (e) {
      debugPrint('[FinanceLS] Error creating unified employee profile: $e');
      return '';
    }
  }

  /// Scans local_employees for duplicate profiles (e.g. shadow lowercase user account + title-cased HR record)
  /// and automatically consolidates them into the single authoritative record, non-destructively merging all data.
  ///
  /// NOT automatic any more (DATA_MERGE_PLAN Step A.5, 2026-12-05): it joined employees with
  /// the SAME NAME across all branches and deleted the other one permanently in the cloud, so
  /// two people with one name became one. The automatic callers (after each download, office
  /// screens) now do nothing; [byHand] is for a supervised tool. Even then a join needs the
  /// same CNIC (13 digits) in the same branch, and the other copy is archived, not deleted.
  static Future<int> deduplicateEmployeeRecords({bool byHand = false}) async {
    if (!byHand) return 0;
    if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) return 0;
    final empBox = employeesBox;
    final keys = List.from(empBox.keys);
    final groups = <String, List<Map<String, dynamic>>>{};

    for (final k in keys) {
      final val = empBox.get(k);
      if (val is! Map) continue;
      final emp = Map<String, dynamic>.from(val);
      if (isPlaceholderEmployee(emp)) continue;
      final cnic = (emp['cnic'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
      if (cnic.length != 13) continue;
      final branch = (emp['branchId'] ?? '').toString().trim().toLowerCase();
      groups.putIfAbsent('$cnic|$branch', () => []).add(emp);
    }

    int deduplicatedCount = 0;
    for (final entry in groups.entries) {
      final list = entry.value;
      if (list.length <= 1) continue;

      // Score records to find the best authoritative winner:
      // Winner has: Title-cased name, PIN, CNIC, non-zero salary, or is not prefixed with EMP_
      list.sort((a, b) {
        int scoreA = 0;
        int scoreB = 0;

        final nameA = (a['name'] ?? '').toString();
        final nameB = (b['name'] ?? '').toString();
        if (nameA.isNotEmpty && nameA[0] == nameA[0].toUpperCase()) scoreA += 5;
        if (nameB.isNotEmpty && nameB[0] == nameB[0].toUpperCase()) scoreB += 5;

        final pinA = (a['biometricPin'] ?? a['pin'] ?? '').toString().trim();
        final pinB = (b['biometricPin'] ?? b['pin'] ?? '').toString().trim();
        if (pinA.isNotEmpty) scoreA += 10;
        if (pinB.isNotEmpty) scoreB += 10;

        final cnicA = (a['cnic'] ?? '').toString().trim();
        final cnicB = (b['cnic'] ?? '').toString().trim();
        if (cnicA.length >= 10) scoreA += 5;
        if (cnicB.length >= 10) scoreB += 5;

        final salaryA = (a['currentSalary'] as num?)?.toDouble() ?? 0.0;
        final salaryB = (b['currentSalary'] as num?)?.toDouble() ?? 0.0;
        if (salaryA > 0) scoreA += 3;
        if (salaryB > 0) scoreB += 3;

        final idA = (a['localId'] ?? a['id'] ?? '').toString();
        final idB = (b['localId'] ?? b['id'] ?? '').toString();
        if (!idA.startsWith('EMP_')) scoreA += 2;
        if (!idB.startsWith('EMP_')) scoreB += 2;

        return scoreB.compareTo(scoreA);
      });

      final winner = Map<String, dynamic>.from(list.first);
      final winnerId = (winner['localId'] ?? winner['id']).toString();
      final losers = list.sublist(1);

      for (final loser in losers) {
        final loserId = (loser['localId'] ?? loser['id']).toString();
        if (loserId == winnerId) continue;

        // Comprehensive merge of all valuable loser attributes into winner
        final mergedWinner = _mergeEmployeeData(winner, loser);
        winner.addAll(mergedWinner);

        // Migrate & merge loser's attendance records in attendanceBox into winner
        if (Hive.isBoxOpen(LocalStorageService.attendanceBox)) {
          final attBox = attendanceBox;
          final attKeys = List.from(attBox.keys);
          for (final attKey in attKeys) {
            final attVal = attBox.get(attKey);
            if (attVal is! Map) continue;
            final recEmpId = (attVal['employeeId'] ?? attVal['localId'] ?? attVal['id'])?.toString();
            final keyStr = attKey.toString();
            final matchesLoser = recEmpId == loserId || keyStr.startsWith('${loserId}_');
            if (matchesLoser) {
              final dateStr = (attVal['date'] ?? (keyStr.length >= 10 ? keyStr.substring(keyStr.length - 10) : '')).toString();
              if (dateStr.isNotEmpty) {
                final canonicalKey = '${winnerId}_$dateStr';
                final existingCanonical = attBox.get(canonicalKey);
                final mergedAtt = mergeAttendanceRecordMaps(
                  existingCanonical is Map ? Map<String, dynamic>.from(existingCanonical) : null,
                  Map<String, dynamic>.from(attVal),
                );
                if (mergedAtt != null) {
                  mergedAtt['employeeId'] = winnerId;
                  mergedAtt['localId'] = canonicalKey;
                  mergedAtt['employeeName'] = winner['name'];
                  await attBox.put(canonicalKey, _sanitize(mergedAtt));
                }
                if (attKey != canonicalKey) {
                  await attBox.delete(attKey);
                }
              }
            }
          }
        }

        // Migrate advance loan records in financeLoansBox
        if (Hive.isBoxOpen(LocalStorageService.financeLoansBox)) {
          final advBox = FinanceLoansStorage.loansBox;
          for (final advKey in advBox.keys) {
            final advVal = advBox.get(advKey);
            if (advVal is Map && (advVal['employeeId'] == loserId || advVal['localId'] == loserId)) {
              final advMap = Map<String, dynamic>.from(advVal);
              advMap['employeeId'] = winnerId;
              advMap['employeeName'] = winner['name'];
              await advBox.put(advKey, _sanitize(advMap));
            }
          }
        }

        // Migrate salary records in salaryLedgerBox
        if (Hive.isBoxOpen(LocalStorageService.salaryLedgerBox)) {
          final slBox = Hive.box(LocalStorageService.salaryLedgerBox);
          for (final slKey in slBox.keys) {
            final slVal = slBox.get(slKey);
            if (slVal is Map && (slVal['employeeId'] == loserId)) {
              final slMap = Map<String, dynamic>.from(slVal);
              slMap['employeeId'] = winnerId;
              slMap['employeeName'] = winner['name'];
              await slBox.put(slKey, _sanitize(slMap));
            }
          }
        }

        // The other copy moves to the merged-copies box (nothing erased, no cloud delete).
        final mergedBox = await LocalStorageService.ensureBoxOpen('local_employees_merged');
        await mergedBox.put(loserId, _sanitize({
          ...loser,
          'mergedInto': winnerId,
          'mergedAt': _nowIso(),
        }));
        await empBox.delete(loserId);

        // Remap user in usersBox if pointing to loser
        if (Hive.isBoxOpen(LocalStorageService.usersBox)) {
          final uBox = Hive.box(LocalStorageService.usersBox);
          for (final uKey in uBox.keys) {
            final uVal = uBox.get(uKey);
            if (uVal is Map) {
              if (uVal['linkedEmployeeId'] == loserId || uVal['employeeId'] == loserId) {
                final uMap = Map<String, dynamic>.from(uVal);
                uMap['linkedEmployeeId'] = winnerId;
                uMap['employeeId'] = winnerId;
                uMap['linkedEmployeeName'] = winner['name'];
                await uBox.put(uKey, uMap);
              }
            }
          }
        }

        deduplicatedCount++;
        debugPrint('[FinanceLS] 🧹 Deduplicated employee: Merged $loserId into canonical $winnerId (${winner['name']})');
      }

      // Save updated winner
      winner['updatedAt'] = _nowIso();
      await empBox.put(winnerId, _sanitize(winner));
    }

    if (deduplicatedCount > 0) {
      await empBox.flush();
      SyncService().triggerUpload();
    }

    // After deduplicating employees, run attendance deduplication and merge
    await deduplicateAndMergeAttendanceRecords();

    return deduplicatedCount;
  }

  /// Scans attendanceBox for duplicate attendance entries (e.g. punches under PIN vs employee ID vs UUID)
  /// and consolidates them into a single canonical record for each employee and date, merging all punches.
  static Future<int> deduplicateAndMergeAttendanceRecords() async {
    if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) return 0;
    final attBox = attendanceBox;
    final keys = List.from(attBox.keys);

    final groups = <String, List<MapEntry<dynamic, Map<String, dynamic>>>>{};
    final allEmployees = getEmployees('all');
    final pinToEmpId = <String, String>{};
    for (final emp in allEmployees) {
      final eId = (emp['localId'] ?? emp['id'] ?? '').toString();
      final pin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
      if (pin.isNotEmpty && eId.isNotEmpty) {
        pinToEmpId[pin] = eId;
      }
    }

    for (final k in keys) {
      final val = attBox.get(k);
      if (val is! Map) continue;
      final map = Map<String, dynamic>.from(val);
      final rawDate = (map['date'] ?? '').toString().trim();
      final kStr = k.toString();
      final dateStr = rawDate.isNotEmpty
          ? rawDate
          : (kStr.length >= 10 && kStr.contains('-') ? kStr.substring(kStr.length - 10) : '');
      if (dateStr.length != 10) continue;

      final rawEmpId = (map['employeeId'] ?? map['localId'] ?? map['id'] ?? '').toString().trim();
      final pin = (map['pin'] ?? map['biometricPin'] ?? '').toString().trim();

      String canonicalEmpId = rawEmpId;
      final empObj = rawEmpId.isNotEmpty ? getEmployee(rawEmpId) : null;
      if (empObj != null) {
        canonicalEmpId = (empObj['localId'] ?? empObj['id'] ?? rawEmpId).toString();
      } else if (pin.isNotEmpty && pinToEmpId.containsKey(pin)) {
        canonicalEmpId = pinToEmpId[pin]!;
      } else if (rawEmpId.isNotEmpty && pinToEmpId.containsKey(rawEmpId)) {
        canonicalEmpId = pinToEmpId[rawEmpId]!;
      }

      if (canonicalEmpId.isEmpty) continue;

      final groupKey = '${canonicalEmpId}_$dateStr';
      groups.putIfAbsent(groupKey, () => []).add(MapEntry(k, map));
    }

    int mergedCount = 0;
    for (final entry in groups.entries) {
      final canonicalKey = entry.key;
      final recList = entry.value;

      final needsMerge = recList.length > 1;
      final hasNonCanonicalKey = recList.any((e) => e.key.toString() != canonicalKey);

      if (!needsMerge && !hasNonCanonicalKey) continue;

      Map<String, dynamic>? merged;
      for (final item in recList) {
        merged = mergeAttendanceRecordMaps(merged, item.value);
      }

      if (merged != null) {
        final parts = canonicalKey.split('_');
        final cEmpId = parts.sublist(0, parts.length - 1).join('_');
        final cDate = parts.last;
        merged['employeeId'] = cEmpId;
        merged['localId'] = canonicalKey;
        merged['date'] = cDate;

        final emp = getEmployee(cEmpId);
        if (emp != null) {
          merged['employeeName'] = emp['name'];
          if (emp['branchId'] != null) merged['branchId'] = emp['branchId'];
          final p = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
          if (p.isNotEmpty) {
            merged['pin'] = p;
            merged['biometricPin'] = p;
          }
        }

        await attBox.put(canonicalKey, _sanitize(merged));

        for (final item in recList) {
          if (item.key.toString() != canonicalKey) {
            await attBox.delete(item.key);
          }
        }

        mergedCount++;
        debugPrint('[FinanceLS] 🧹 Merged double attendance for $canonicalKey');

        if (needsMerge && merged['syncStatus'] == 'pending') {
          final targetBranch = (merged['branchId'] ?? 'karachi').toString();
          LocalStorageService.enqueueSync({
            'type': 'save_attendance_record',
            'branchId': targetBranch,
            'date': cDate,
            'employeeId': cEmpId,
            'localKey': canonicalKey,
            'data': _sanitize(merged),
            'pendingSync': true,
            'forceUpload': true,
          }).ignore();
        }
      }
    }

    if (mergedCount > 0) {
      await attBox.flush();
    }
    return mergedCount;
  }

  /// Non-destructive self-healing synchronizer: Normalizes employee records without deleting non-user employees
  static Future<int> syncAllUsersToEmployees() async {
    await deduplicateEmployeeRecords();
    final retained = await sanitizeEmployeeProfiles();
    return retained.length;
  }

  /// Alias for backward compatibility that performs safe non-destructive employee profile normalization
  static Future<List<Map<String, dynamic>>> purgeEmployeesExceptUsers() async {
    return sanitizeEmployeeProfiles();
  }

  /// Safely sanitizes and formats employee names properly (proper title casing) without deleting any employee profiles.
  /// Retains all employees in local_employees so employees can exist independently of user accounts.
  static Future<List<Map<String, dynamic>>> sanitizeEmployeeProfiles() async {
    final sanitizedList = <Map<String, dynamic>>[];
    try {
      if (!Hive.isBoxOpen(LocalStorageService.employeesBox)) {
        await LocalStorageService.openBoxSafe(LocalStorageService.employeesBox);
      }
      final eBox = Hive.box(LocalStorageService.employeesBox);

      for (final key in eBox.keys) {
        final val = eBox.get(key);
        if (val is! Map) continue;
        final emp = Map<String, dynamic>.from(val);
        final rawName = (emp['name'] ?? emp['employeeName'] ?? '').toString().trim();
        final cleanName = formatCleanEmployeeName(rawName);

        final updated = Map<String, dynamic>.from(emp)
          ..['name'] = cleanName.isNotEmpty ? cleanName : rawName
          ..['employeeName'] = cleanName.isNotEmpty ? cleanName : rawName
          ..['isActive'] = emp['isActive'] ?? (emp['status'] != 'Inactive' && emp['status'] != 'Terminated')
          ..['status'] = emp['status'] ?? (emp['isActive'] == false ? 'Inactive' : 'Active');

        await eBox.put(key, _sanitize(updated));
        sanitizedList.add(updated);
      }
      await eBox.flush();
      debugPrint('[FinanceLS] sanitizeEmployeeProfiles: Cleaned and verified ${sanitizedList.length} employee records.');
    } catch (e) {
      debugPrint('[FinanceLS] sanitizeEmployeeProfiles error: $e');
    }
    return sanitizedList;
  }

  /// Helper to format a raw name or email into proper clean Title Case (e.g. 'iqra' -> 'Iqra', 'kashif' -> 'Kashif')
  static String formatCleanEmployeeName(String raw) {
    if (raw.trim().isEmpty) return 'Staff';
    var clean = raw.trim();
    if (clean.contains('@')) {
      clean = clean.split('@').first;
    }
    clean = clean.replaceAll(RegExp(r'[_.-]'), ' ');
    final words = clean.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    return words.map((w) {
      final lower = w.toLowerCase();
      if (lower == 'dr') return 'Dr.';
      if (lower == 'ul' || lower == 'al') return 'ul';
      return w[0].toUpperCase() + w.substring(1).toLowerCase();
    }).join(' ');
  }

  /// Completely deletes an employee profile and their biometric credentials when a user is deleted.
  static Future<void> purgeEmployeeForDeletedUser(String userId) async {
    if (userId.trim().isEmpty) return;
    try {
      final keysToDelete = <dynamic>[];
      final pinsToDelete = <String>{};

      for (final key in employeesBox.keys) {
        final val = employeesBox.get(key);
        if (val is! Map) continue;
        final eUserId = (val['userId'] ?? val['linkedUserId'] ?? '').toString().trim();
        final localId = (val['localId'] ?? key).toString().trim();
        if (eUserId == userId || localId == userId || localId == 'emp_$userId') {
          keysToDelete.add(key);
          final pin = (val['biometricPin'] ?? val['pin'] ?? '').toString().trim();
          if (pin.isNotEmpty) pinsToDelete.add(pin);
        }
      }

      for (final k in keysToDelete) {
        await employeesBox.delete(k);
      }
      await employeesBox.flush();

      // Clean up biometric credentials box
      if (Hive.isBoxOpen(LocalStorageService.biometricCredentialsBox)) {
        final credBox = Hive.box(LocalStorageService.biometricCredentialsBox);
        final credKeysToDelete = <dynamic>[];
        for (final k in credBox.keys) {
          final cVal = credBox.get(k);
          if (cVal is Map) {
            final entityId = (cVal['entityId'] ?? k).toString().trim();
            final pin = (cVal['biometricPin'] ?? '').toString().trim();
            if (entityId == userId || entityId == 'emp_$userId' || pinsToDelete.contains(pin)) {
              credKeysToDelete.add(k);
            }
          }
        }
        for (final ck in credKeysToDelete) {
          await credBox.delete(ck);
        }
        await credBox.flush();
      }
    } catch (e) {
      debugPrint('[FinanceLS] purgeEmployeeForDeletedUser error: $e');
    }
  }
}
