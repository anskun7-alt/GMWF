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
// Since 2026-12-21 the shared rules (also used by School faculty) live in
// staff_attendance_link.dart, and Office's day wins on screen when it was marked by hand.

import 'staff_attendance_link.dart';

export 'staff_attendance_link.dart' show ShownDay, StaffAttendanceLink;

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

  /// The madrassa status (present / late / absent / leave) the employee's day shows,
  /// or null when that day has nothing usable.
  static String? employeeStatus(Map teacher, String dateKey) {
    final id = employeeIdOf(teacher);
    if (id == null) return null;
    return StaffAttendanceLink.dayStatus(StaffAttendanceLink.employeeDay(id, dateKey));
  }

  /// What the teachers screen shows for one teacher (Office is the main record, see
  /// [StaffAttendanceLink.shown]). [entry] = the stored madrassa mark, or null.
  static ShownDay shownFor(Map teacher, Map? entry, String dateKey) {
    final id = employeeIdOf(teacher);
    final day = id == null ? null : StaffAttendanceLink.employeeDay(id, dateKey);
    return StaffAttendanceLink.shown(
      own: entry?['status']?.toString(),
      ownIsCopy: entry != null && (entry['autoPresent'] == true || entry['fromEmployee'] == true),
      day: day,
    );
  }

  /// What [mirror] would do for one teacher's mark, as a plain reason, or null to write.
  static String? skipReason({required Map entry, Map? employeeDay}) =>
      StaffAttendanceLink.skipReason(entry: entry, employeeDay: employeeDay, source: 'madrassa');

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
      final empId = employeeIdOf(t);
      if (empId == null) continue;
      final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
      final entry = entries[id];
      if (entry is! Map) continue;
      final ok = await StaffAttendanceLink.writeToEmployee(
        employeeId: empId,
        dateKey: dateKey,
        entry: entry,
        source: 'madrassa',
        editorName: editorName,
        fallbackBranch: (t['branchId'] ?? '').toString(),
      );
      if (ok) written++;
    }
    return written;
  }
}
