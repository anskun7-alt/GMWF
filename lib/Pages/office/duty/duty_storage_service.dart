// lib/Pages/office/duty/duty_storage_service.dart

import 'package:hive_flutter/hive_flutter.dart';
import '../../../services/finance_local_storage.dart';
import '../../../services/local_storage_service.dart';
import 'duty_models.dart';
import 'duty_rules.dart';

/// Local Hive persistence + sync-queue integration for Staff Duty Points
/// and Yearly Increments.
class DutyStorageService {
  static const String templatesBoxName = 'duty_templates';
  static const String assignmentsBoxName = 'duty_assignments';
  static const String sheetsBoxName = 'duty_sheets';
  static const String requestsBoxName = 'duty_change_requests';
  static const String incrementsBoxName = 'duty_increments';

  static Future<Box> _box(String name) async {
    if (Hive.isBoxOpen(name)) return Hive.box(name);
    return LocalStorageService.openBoxSafe(name);
  }

  static Future<void> ensureInitialized() async {
    await Future.wait([
      _box(templatesBoxName),
      _box(assignmentsBoxName),
      _box(sheetsBoxName),
      _box(requestsBoxName),
      _box(incrementsBoxName),
    ]);
  }

  // ── Templates ──────────────────────────────────────────────────────────────

  static Future<List<DutyTemplate>> getTemplates() async {
    final box = await _box(templatesBoxName);
    if (box.isEmpty) {
      final defaults = defaultDutyTemplates();
      for (final tpl in defaults) {
        await box.put(tpl.id, tpl.toMap());
      }
      return defaults;
    }
    return box.values
        .whereType<Map>()
        .map((m) => DutyTemplate.fromMap(Map<String, dynamic>.from(m)))
        .toList();
  }

  static Future<void> saveTemplate(DutyTemplate template) async {
    final box = await _box(templatesBoxName);
    await box.put(template.id, template.toMap());
    await _enqueue('save_duty_template', template.toMap());
  }

  // ── Employee Duty Assignments ──────────────────────────────────────────────

  static Future<List<DutyItem>> getAssignedDutiesForEmployee(
    String employeeId, {
    String? jobTitle,
  }) async {
    final box = await _box(assignmentsBoxName);
    final raw = box.get(employeeId);
    if (raw is Map && raw['items'] is List) {
      return (raw['items'] as List)
          .whereType<Map>()
          .map((m) => DutyItem.fromMap(Map<String, dynamic>.from(m)))
          .toList();
    }

    // Fall back to job-title template (or General).
    final templates = await getTemplates();
    final jt = (jobTitle ?? '').trim().toLowerCase();
    final matched = templates.firstWhere(
      (t) => t.jobTitle.trim().toLowerCase() == jt,
      orElse: () => templates.firstWhere(
        (t) => t.jobTitle.toLowerCase() == 'general',
        orElse: () => templates.first,
      ),
    );
    return matched.items;
  }

  static Future<void> saveAssignedDutiesForEmployee(
    String employeeId,
    List<DutyItem> items,
  ) async {
    final box = await _box(assignmentsBoxName);
    final payload = {
      'employeeId': employeeId,
      'items': items.map((e) => e.toMap()).toList(),
      'updatedAt': DateTime.now().toIso8601String(),
    };
    await box.put(employeeId, payload);
    await _enqueue('save_duty_assignments', payload);
  }

  static Future<void> assignDutyToEmployee(
    String employeeId,
    DutyItem item, {
    String? jobTitle,
  }) async {
    // The Chairman never has tasks (user, 2026-12-08).
    if (DutyRules.isTaskFreeEmployee(FinanceLocalStorage.getEmployee(employeeId))) {
      throw StateError('The Chairman is never given tasks.');
    }
    final existing =
        await getAssignedDutiesForEmployee(employeeId, jobTitle: jobTitle);
    final updated = [
      ...existing.where((d) => d.id != item.id),
      item,
    ];
    await saveAssignedDutiesForEmployee(employeeId, updated);
  }

  // ── Daily Duty Sheets ──────────────────────────────────────────────────────

  static Future<DailyDutySheet?> getDailySheet(
    String employeeId,
    String date,
  ) async {
    final box = await _box(sheetsBoxName);
    final raw = box.get('${employeeId}_$date');
    if (raw is Map) {
      return DailyDutySheet.fromMap(Map<String, dynamic>.from(raw));
    }
    return null;
  }

  static Future<DailyDutySheet> getOrCreateDailySheet({
    required String employeeId,
    required String branchId,
    required String date,
    String? jobTitle,
  }) async {
    var existing = await getDailySheet(employeeId, date);
    final emp = FinanceLocalStorage.getEmployee(employeeId);

    // The Chairman never has tasks (user, 2026-12-08): an empty day, never
    // saved, so nothing reaches anyone's approvals.
    if (DutyRules.isTaskFreeEmployee(emp, accountRole: jobTitle)) {
      return DutyRules.buildDailySheet(
        employeeId: employeeId,
        branchId: branchId,
        date: date,
        assignedDuties: const [],
      );
    }

    // A task assigned after today's sheet was made must still show today.
    // Only today's sheet: past days are never changed.
    if (existing != null && date == _todayKey()) {
      final duties = await getAssignedDutiesForEmployee(
        employeeId,
        jobTitle: jobTitle ?? emp?['role']?.toString(),
      );
      final added = DutyRules.tasksMissingFromSheet(existing, duties);
      if (added.isNotEmpty) {
        existing = existing.copyWith(
          tasks: [...existing.tasks, ...added],
          updatedAt: DateTime.now(),
        );
        await saveDailySheet(existing);
      }
    }
    final attRaw = FinanceLocalStorage.attendanceBox.get('${employeeId}_$date');
    final att = attRaw is Map ? Map<String, dynamic>.from(attRaw) : null;

    final String attStatus =
        (att?['status'] ?? 'present').toString().trim().toLowerCase();
    final String? firstPunch =
        (att?['checkInTime'] ?? att?['arrivalTime'])?.toString();
    final String? shiftStart = emp?['shiftStartTime']?.toString();
    final int grace =
        (emp?['graceMinutes'] as num?)?.toInt() ?? DutyRules.defaultGraceMinutes;

    if (existing != null) {
      // Refresh attendance status / on-time arrival if punch arrived later.
      if (firstPunch != null && existing.firstPunchTime == null) {
        final onTime = DutyRules.isOnTimeArrival(
          firstPunchHHmm: firstPunch,
          shiftStartHHmm: shiftStart,
          graceMinutes: grace,
        );
        if (onTime != null) {
          final refreshedTasks = existing.tasks.map((t) {
            if (!t.isOnTimeArrival || t.status != DutyApprovalStatus.pending) {
              return t;
            }
            return t.copyWith(
              claimedDone: onTime,
              enteredBy: 'biometric_auto',
              claimedAt: DateTime.now(),
            );
          }).toList();
          final updated = existing.copyWith(
            attendanceStatus: attStatus,
            firstPunchTime: firstPunch,
            tasks: refreshedTasks,
            updatedAt: DateTime.now(),
          );
          await saveDailySheet(updated);
          return updated;
        }
      }
      return existing;
    }

    final duties = await getAssignedDutiesForEmployee(
      employeeId,
      jobTitle: jobTitle ?? emp?['role']?.toString(),
    );
    final sheet = DutyRules.buildDailySheet(
      employeeId: employeeId,
      branchId: branchId,
      date: date,
      assignedDuties: duties,
      attendanceStatus: attStatus,
      firstPunchHHmm: firstPunch,
      shiftStartHHmm: shiftStart,
      graceMinutes: grace,
    );
    await saveDailySheet(sheet);
    return sheet;
  }

  static String _todayKey() {
    final n = DateTime.now();
    return '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
  }

  static Future<void> saveDailySheet(DailyDutySheet sheet) async {
    final box = await _box(sheetsBoxName);
    await box.put(sheet.id, sheet.toMap());
    await _enqueue('save_duty_sheet', sheet.toMap());
  }

  static Future<List<DailyDutySheet>> getSheetsForEmployeeYear(
    String employeeId,
    int year,
  ) async {
    final box = await _box(sheetsBoxName);
    final prefix = '${employeeId}_$year-';
    return box.keys
        .where((k) => k.toString().startsWith(prefix))
        .map((k) => box.get(k))
        .whereType<Map>()
        .map((m) => DailyDutySheet.fromMap(Map<String, dynamic>.from(m)))
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
  }

  /// Everyone's sheets of [year] in one pass: employee id → sheets by date.
  static Future<Map<String, List<DailyDutySheet>>> getSheetsOfYearByEmployee(int year) async {
    final box = await _box(sheetsBoxName);
    final mark = '_$year-';
    final out = <String, List<DailyDutySheet>>{};
    for (final k in box.keys) {
      final key = k.toString();
      final i = key.lastIndexOf(mark);
      if (i <= 0) continue;
      final m = box.get(k);
      if (m is! Map) continue;
      out.putIfAbsent(key.substring(0, i), () => []).add(DailyDutySheet.fromMap(Map<String, dynamic>.from(m)));
    }
    for (final l in out.values) {
      l.sort((a, b) => a.date.compareTo(b.date));
    }
    return out;
  }

  static Future<List<DailyDutySheet>> getAllSheets({
    String? branchId,
    String? date,
    bool pendingOnly = false,
  }) async {
    final box = await _box(sheetsBoxName);
    return box.values
        .whereType<Map>()
        .map((m) => DailyDutySheet.fromMap(Map<String, dynamic>.from(m)))
        .where((s) {
          if (branchId != null &&
              branchId != 'all' &&
              s.branchId != branchId) {
            return false;
          }
          if (date != null && s.date != date) return false;
          if (pendingOnly && !s.hasPendingApprovals) return false;
          return true;
        })
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  // ── HQ Manager -> Chairman Change Requests ─────────────────────────────────

  static Future<List<DutyChangeRequest>> getChangeRequests({
    String? branchId,
    ChangeRequestStatus? status,
  }) async {
    final box = await _box(requestsBoxName);
    return box.values
        .whereType<Map>()
        .map((m) => DutyChangeRequest.fromMap(Map<String, dynamic>.from(m)))
        .where((r) {
          if (branchId != null &&
              branchId != 'all' &&
              r.branchId != branchId) {
            return false;
          }
          if (status != null && r.status != status) return false;
          return true;
        })
        .toList()
      ..sort((a, b) => b.requestedAt.compareTo(a.requestedAt));
  }

  static Future<void> saveChangeRequest(DutyChangeRequest request) async {
    final box = await _box(requestsBoxName);
    await box.put(request.id, request.toMap());
    await _enqueue('save_duty_change_request', request.toMap());
  }

  // ── Yearly Increments & Payroll Integration ────────────────────────────────

  static Future<IncrementRecord?> getIncrementRecord(
    String employeeId,
    int year,
  ) async {
    final box = await _box(incrementsBoxName);
    final raw = box.get('${employeeId}_$year');
    if (raw is Map) {
      return IncrementRecord.fromMap(Map<String, dynamic>.from(raw));
    }
    return null;
  }

  static Future<void> saveIncrementRecord(IncrementRecord record) async {
    final box = await _box(incrementsBoxName);
    await box.put(record.id, record.toMap());
    await _enqueue('save_duty_increment', record.toMap());
  }

  /// Applies an approved or auto-applied increment to the employee's salary
  /// history so PayrollTab picks it up starting 1 Jan of [record.year + 1].
  static Future<void> applyIncrementToSalaryHistory({
    required IncrementRecord record,
    required String approvedBy,
    DateTime? effectiveDate,
  }) async {
    if (record.action == IncrementOverrideAction.blocked ||
        record.action == IncrementOverrideAction.reverted) {
      return;
    }
    await FinanceLocalStorage.saveSalaryHistory(
      branchId: record.branchId,
      employeeId: record.employeeId,
      amount: record.newSalary,
      effectiveDate: effectiveDate ?? DateTime(record.year + 1, 1, 1),
      reason:
          'Annual performance increment (${record.finalIncrementPercent.toStringAsFixed(1)}% on ${record.performancePercent.toStringAsFixed(1)}% score)',
      approvedBy: approvedBy,
      performedBy: approvedBy,
    );
  }

  static Future<void> _enqueue(String type, Map<String, dynamic> data) async {
    try {
      await LocalStorageService.enqueueSync({
        'type': type,
        'data': data,
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (_) {
      // Safe fallback when running in unit tests without full sync box init.
    }
  }
}
