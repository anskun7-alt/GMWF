// lib/services/staff_attendance_link.dart
//
// One attendance for a person who is BOTH an HR employee (Office › Employees) and a
// madrassa teacher or a School teacher (user, 2026-12-21: "employee and madrassa teachers
// and the school faculty will all be connected … the attendance is also consistent in
// both places according to the employees management").
//
// The link itself is always set by hand (user rule, CLAUDE.md §4w): a madrassa teacher
// login carries `linkedEmployeeId`, a School teacher record carries `linkedEmployeeId`.
// Nothing here links anyone.
//
// Office (the employee's attendance day, `local_employee_attendance`) is the main record:
//   * a teacher screen shows the employee's day when it has no real mark of its own
//     (never marked, an automatic "present", or a copy taken from Office);
//   * a day marked BY HAND in Office wins over the teacher screen's mark;
//   * a day the machine has a punch is never shown as "absent".
// The other way, a real mark made on a teacher screen is written to the employee's day
// (normal attendance save: merged, dated, queued), unless [skipReason] says no.
// Teacher screens never rewrite their own stored marks from Office: Office is read live.

import 'package:hive/hive.dart';

import 'package:gmwf/utils/quiet_log.dart';
import 'finance_local_storage.dart';
import 'local_storage_service.dart';

/// What a teacher screen shows for one person on one day.
class ShownDay {
  const ShownDay(this.status, {this.fromOffice = false, this.note = '', this.punch = ''});

  /// present / late / absent / leave, or null when nothing is known.
  final String? status;

  /// True when the status comes from the employee's day (Office / machine).
  final bool fromOffice;

  /// A short plain line for the screen ("Office: marked by hand", "Punch 08:12"), or ''.
  final String note;

  /// The employee's first punch / arrival time that day (machine or Office), or ''.
  final String punch;
}

class StaffAttendanceLink {
  StaffAttendanceLink._();

  /// Sources a teacher screen writes with. A day carrying one of these was written from
  /// a teacher screen, not marked by hand in Office.
  static const teacherSources = {'madrassa', 'school'};

  static const _statuses = {'present', 'late', 'absent', 'leave'};

  /// Opens the Office boxes the link reads (cheap when already open). Never throws.
  static Future<void> ensureOpen() async {
    // Reading an employee also reads the loans box (advance balance).
    for (final b in const [
      LocalStorageService.employeesBox,
      LocalStorageService.attendanceBox,
      LocalStorageService.financeLoansBox,
      LocalStorageService.financeSettingsBox,
    ]) {
      try {
        if (!Hive.isBoxOpen(b)) await LocalStorageService.ensureBoxOpen(b);
      } catch (e, st) {
        logQuiet(e, st, 'staff_attendance_link#ensureOpen');
      }
    }
  }

  /// The employee record, or null (also when an Office box is not open here). Never throws.
  static Map<String, dynamic>? employeeOrNull(String employeeId) {
    try {
      return FinanceLocalStorage.getEmployee(employeeId);
    } catch (e, st) {
      logQuiet(e, st, 'staff_attendance_link#employeeOrNull');
      return null;
    }
  }

  /// The employee's attendance day, looked for under the employee id, then under the
  /// biometric PIN (punches downloaded before the employee was matched).
  static Map<String, dynamic>? employeeDay(String employeeId, String dateKey) {
    if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) return null;
    final box = Hive.box(LocalStorageService.attendanceBox);
    final raw = box.get('${employeeId}_$dateKey');
    if (raw is Map) return Map<String, dynamic>.from(raw);
    if (Hive.isBoxOpen(LocalStorageService.employeesBox)) {
      final emp = Hive.box(LocalStorageService.employeesBox).get(employeeId);
      if (emp is Map) {
        final pin = (emp['biometricPin'] ?? emp['pin'] ?? '').toString().trim();
        if (pin.isNotEmpty && pin != employeeId) {
          final byPin = box.get('${pin}_$dateKey');
          if (byPin is Map) return Map<String, dynamic>.from(byPin);
        }
      }
    }
    return null;
  }

  static String _clean(Object? v) {
    final s = (v ?? '').toString().trim();
    return s == 'null' ? '' : s;
  }

  /// The first punch / arrival time of the day, or ''.
  static String firstPunch(Map day) {
    for (final k in const ['checkInTime', 'arrivalTime']) {
      final v = _clean(day[k]);
      if (v.isNotEmpty) return v;
    }
    final p = day['punches'];
    if (p is List && p.isNotEmpty) {
      final f = p.first;
      if (f is Map) return _clean(f['time'] ?? f['timestamp']);
      return _clean(f);
    }
    return '';
  }

  static bool hasPunch(Map day) {
    if (firstPunch(day).isNotEmpty) return true;
    if (_clean(day['lastPunchTime']).isNotEmpty) return true;
    final p = day['punches'];
    return p is List && p.isNotEmpty;
  }

  /// Marked by hand in Office (not copied from a teacher screen, not a machine day).
  static bool isOfficeHandMark(Map day) =>
      day['manualOverride'] == true && !teacherSources.contains(_clean(day['source']).toLowerCase());

  /// present / late / absent / leave the employee's day shows, or null.
  static String? dayStatus(Map? day) {
    if (day == null) return null;
    final s = _clean(day['status']).toLowerCase();
    if (_statuses.contains(s)) return s;
    if (s.contains('leave')) return 'leave';
    if (s.isEmpty && hasPunch(day)) return 'present';
    return null;
  }

  /// What a teacher screen shows. [own] = the screen's stored status (or null);
  /// [ownIsCopy] = that status was never really marked (automatic present) or was
  /// copied from Office. Pure; screens and tests use it.
  static ShownDay shown({String? own, bool ownIsCopy = false, Map? day}) {
    final mine = (own ?? '').toLowerCase().trim();
    final hasOwn = mine.isNotEmpty && !ownIsCopy;
    final office = dayStatus(day);
    final punch = day == null ? '' : firstPunch(day);
    final punchNote = punch.isEmpty ? '' : 'Punch $punch';
    if (!hasOwn) {
      if (office != null) {
        final note = day != null && isOfficeHandMark(day) ? 'From Office' : (punchNote.isEmpty ? 'From Office' : punchNote);
        return ShownDay(office, fromOffice: true, note: note, punch: punch);
      }
      return ShownDay(mine.isEmpty ? null : mine);
    }
    if (day != null && office != null && isOfficeHandMark(day) && office != mine) {
      return ShownDay(office, fromOffice: true, note: 'Office marked this day by hand', punch: punch);
    }
    if (mine == 'absent' && day != null && hasPunch(day)) {
      return ShownDay('present', fromOffice: true, note: punchNote.isEmpty ? 'Machine has a punch' : punchNote, punch: punch);
    }
    return ShownDay(mine, note: punchNote, punch: punch);
  }

  /// Why a teacher screen's mark is NOT written to the employee's day, or null to write.
  /// [source] = 'madrassa' or 'school'. Pure.
  static String? skipReason({required Map entry, Map? employeeDay, String source = 'madrassa'}) {
    if (entry['autoPresent'] == true) return 'never marked';
    if (entry['fromEmployee'] == true) return 'taken from Office';
    final status = _clean(entry['status']).toLowerCase();
    if (!_statuses.contains(status)) return 'unknown status';
    if (employeeDay == null) return null;
    // Absent or leave would clear the punch times (attendance merge): Office decides.
    if ((status == 'absent' || status == 'leave') && hasPunch(employeeDay)) {
      return 'the machine has a punch that day';
    }
    if (isOfficeHandMark(employeeDay)) return 'marked by hand in Office';
    final note = _clean(entry['leaveReason'] ?? entry['remarks']);
    final same = _clean(employeeDay['status']).toLowerCase() == status &&
        (status != 'leave' || _clean(employeeDay['note']) == note);
    if (same && _clean(employeeDay['source']) == source) return 'already the same';
    return null;
  }

  /// Writes one teacher-screen mark to the employee's day. Returns true when written.
  /// Never throws (a closed month or a missing employee is logged, the teacher mark stays).
  static Future<bool> writeToEmployee({
    required String employeeId,
    required String dateKey,
    required Map entry,
    required String source,
    required String editorName,
    String fallbackBranch = '',
  }) async {
    try {
      final day = employeeDay(employeeId, dateKey);
      if (skipReason(entry: entry, employeeDay: day, source: source) != null) return false;
      final emp = employeeOrNull(employeeId);
      if (emp == null) return false;
      final status = _clean(entry['status']).toLowerCase();
      final reason = _clean(entry['leaveReason'] ?? entry['remarks']);
      final where = source == 'school' ? 'School' : 'Madrassa';
      await FinanceLocalStorage.saveAttendanceRecord(
        branchId: _clean(emp['branchId']).isEmpty ? fallbackBranch : _clean(emp['branchId']),
        performedBy: editorName,
        data: {
          'employeeId': employeeId,
          'date': dateKey,
          'status': status,
          if (status == 'leave') 'leaveType': 'casual',
          'note': status == 'leave' && reason.isNotEmpty ? reason : 'Marked in $where',
          'source': source,
          // The status comes from the teacher screen, not from a punch time.
          'manualOverride': true,
        },
      );
      return true;
    } catch (e, st) {
      logQuiet(e, st, 'staff_attendance_link#writeToEmployee');
      return false;
    }
  }
}
