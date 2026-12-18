// lib/services/teacher_employee_link.dart
//
// A madrassa teacher is a login (users box) and, usually, an HR employee too.
// The two are joined only by hand (user, 2026-12-03: never linked automatically):
// the user record carries `linkedEmployeeId`, the employee `linkedUserId`.
//
// With that link (user, 2026-12-18: "link the madrassa teachers attendance with the
// employee attendance for data consistency"):
//   * a mark saved on Madrassa › Teachers (present / late / absent / leave) is also
//     written to that employee's day in Office attendance (one record per day, the
//     normal attendance save: merged, dated, queued);
//   * a day the teachers screen has no mark for shows the employee's day (biometric
//     punch, or a mark made in Office).
// Rules: an automatic "present" (never really marked) is never copied; a day where
// the machine has a punch is never turned into "absent"; a mark made by hand in
// Office (not from Madrassa) is left alone; a closed month is skipped.

import 'package:hive/hive.dart';

import 'package:gmwf/utils/quiet_log.dart';
import 'finance_local_storage.dart';
import 'local_storage_service.dart';

class TeacherEmployeeLink {
  TeacherEmployeeLink._();

  /// The employee id a teacher account is linked to, or null.
  static String? employeeIdOf(Map teacher) {
    for (final k in const ['linkedEmployeeId', 'employeeId']) {
      final v = (teacher[k] ?? '').toString().trim();
      if (v.isNotEmpty && v != 'null') return v;
    }
    return null;
  }

  static String _digits(Object? v) => (v ?? '').toString().replaceAll(RegExp(r'[^0-9]'), '');
  static String _nameKey(Object? v) =>
      (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9؀-ۿ]+'), ' ').trim();

  /// Employees most likely to be this teacher first (same CNIC, then phone, then name);
  /// everyone else after, by name. Offboarded / deleted employees are left out.
  static List<Map<String, dynamic>> candidates(Map teacher, Iterable<Map<String, dynamic>> employees) {
    final cnic = _digits(teacher['cnic'] ?? teacher['identification']);
    final phone = _digits(teacher['phone']);
    final name = _nameKey(teacher['displayName'] ?? teacher['name'] ?? teacher['username']);
    int score(Map e) {
      if (cnic.length >= 13 && _digits(e['cnic']) == cnic) return 3;
      final ep = _digits(e['phone'] ?? e['mobile']);
      if (phone.length >= 10 && ep.length >= 10 && ep.endsWith(phone.substring(phone.length - 10))) return 2;
      if (name.isNotEmpty && _nameKey(e['name']) == name) return 1;
      return 0;
    }

    final list = employees.where((e) {
      final s = (e['status'] ?? e['employmentStatus'] ?? '').toString().toLowerCase();
      return e['isDeleted'] != true && !const {'offboarded', 'resigned', 'terminated', 'deleted'}.contains(s);
    }).toList();
    list.sort((a, b) {
      final d = score(b).compareTo(score(a));
      if (d != 0) return d;
      return (a['name'] ?? '').toString().toLowerCase().compareTo((b['name'] ?? '').toString().toLowerCase());
    });
    return list;
  }

  /// True when [e] is a strong match for the teacher (same CNIC or phone).
  static bool isStrongMatch(Map teacher, Map e) {
    final cnic = _digits(teacher['cnic'] ?? teacher['identification']);
    if (cnic.length >= 13 && _digits(e['cnic']) == cnic) return true;
    final phone = _digits(teacher['phone']);
    final ep = _digits(e['phone'] ?? e['mobile']);
    return phone.length >= 10 && ep.length >= 10 && ep.endsWith(phone.substring(phone.length - 10));
  }

  static Map<String, dynamic>? _employeeDay(String employeeId, String dateKey) {
    if (!Hive.isBoxOpen(LocalStorageService.attendanceBox)) return null;
    final raw = Hive.box(LocalStorageService.attendanceBox).get('${employeeId}_$dateKey');
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  static bool _hasPunch(Map day) {
    for (final k in const ['checkInTime', 'arrivalTime', 'lastPunchTime']) {
      final v = (day[k] ?? '').toString().trim();
      if (v.isNotEmpty && v != 'null') return true;
    }
    final p = day['punches'];
    return p is List && p.isNotEmpty;
  }

  /// The madrassa status (present / late / absent / leave) the employee's day shows,
  /// or null when that day has nothing usable.
  static String? employeeStatus(Map teacher, String dateKey) {
    final id = employeeIdOf(teacher);
    if (id == null) return null;
    final day = _employeeDay(id, dateKey);
    if (day == null) return null;
    final s = (day['status'] ?? '').toString().toLowerCase().trim();
    if (s == 'present' || s == 'late' || s == 'absent' || s == 'leave') return s;
    if (s.contains('leave')) return 'leave';
    if (s.isEmpty && _hasPunch(day)) return 'present';
    return null;
  }

  /// What [mirror] would do for one teacher's mark, as a plain reason, or null to write.
  /// Pure; the screen and the test use it.
  static String? skipReason({required Map entry, Map? employeeDay}) {
    if (entry['autoPresent'] == true) return 'never marked';
    if (entry['fromEmployee'] == true) return 'taken from Office';
    final status = (entry['status'] ?? '').toString().toLowerCase();
    if (!const {'present', 'late', 'absent', 'leave'}.contains(status)) return 'unknown status';
    if (employeeDay == null) return null;
    if (status == 'absent' && _hasPunch(employeeDay)) return 'the machine has a punch that day';
    final byOffice = employeeDay['manualOverride'] == true && employeeDay['source'] != 'madrassa';
    if (byOffice) return 'marked by hand in Office';
    final same = (employeeDay['status'] ?? '').toString().toLowerCase() == status &&
        (employeeDay['note'] ?? '').toString() == (entry['leaveReason'] ?? '').toString();
    if (same && employeeDay['source'] == 'madrassa') return 'already the same';
    return null;
  }

  /// Writes each real madrassa mark of [dateKey] to the linked employee's day.
  /// Returns how many employee days were written. Never throws.
  static Future<int> mirror({
    required List<Map<String, dynamic>> teachers,
    required Map<String, dynamic> entries,
    required String dateKey,
    required String editorName,
  }) async {
    var written = 0;
    for (final t in teachers) {
      try {
        final empId = employeeIdOf(t);
        if (empId == null) continue;
        final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
        final entry = entries[id];
        if (entry is! Map) continue;
        final day = _employeeDay(empId, dateKey);
        if (skipReason(entry: entry, employeeDay: day) != null) continue;
        final emp = FinanceLocalStorage.getEmployee(empId);
        if (emp == null) continue;
        final status = entry['status'].toString().toLowerCase();
        final reason = (entry['leaveReason'] ?? '').toString().trim();
        await FinanceLocalStorage.saveAttendanceRecord(
          branchId: (emp['branchId'] ?? t['branchId'] ?? '').toString(),
          performedBy: editorName,
          data: {
            'employeeId': empId,
            'date': dateKey,
            'status': status,
            if (status == 'leave') 'leaveType': 'casual',
            'note': status == 'leave' ? reason : 'Marked in Madrassa',
            'source': 'madrassa',
            // Late / present come from the madrassa mark, not from a punch time.
            'manualOverride': true,
          },
        );
        written++;
      } catch (e, st) {
        // A closed month or a missing employee record: the madrassa mark stays saved.
        logQuiet(e, st, 'teacher_employee_link#mirror');
      }
    }
    return written;
  }
}
