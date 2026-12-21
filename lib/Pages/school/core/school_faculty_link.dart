// lib/pages/school/core/school_faculty_link.dart
//
// School teacher ↔ HR employee (Office), set by hand only (CLAUDE.md §4w; user,
// 2026-12-21). The School teacher record carries `linkedEmployeeId`. Its own
// "Employee ID" field (EMP-101) is the School's staff number and is NEVER read as a link.
//
// With the link, Staff attendance and Office attendance agree (shared rules in
// lib/services/staff_attendance_link.dart, Office = main record):
//   * a day marked on Staff attendance is written to the employee's day (`source: school`),
//     never over a mark made by hand in Office, never absent / leave over a machine punch,
//     never into a closed month;
//   * Staff attendance shows the employee's day when it has no mark of its own, Office's
//     mark when Office marked the day by hand, and "present" when the machine punched.

import 'package:gmwf/services/staff_attendance_link.dart';

export 'package:gmwf/services/staff_attendance_link.dart' show ShownDay, StaffAttendanceLink;

class SchoolFacultyLink {
  SchoolFacultyLink._();

  /// The HR employee id this School teacher is linked to, or null.
  static String? employeeIdOf(Map teacher) {
    final v = (teacher['linkedEmployeeId'] ?? '').toString().trim();
    return v.isEmpty || v == 'null' ? null : v;
  }

  /// School staff screen statuses: present / absent / leave (Office "late" = present).
  static String? schoolStatus(String? s) {
    final v = (s ?? '').toLowerCase().trim();
    if (v.isEmpty) return null;
    return v == 'late' ? 'present' : v;
  }

  /// What Staff attendance shows for [teacher] on [dateKey]; [entry] = the saved School
  /// mark (or the unsaved change), or null.
  static ShownDay shownFor(Map teacher, Map? entry, String dateKey) {
    final id = employeeIdOf(teacher);
    final own = (entry?['status'] ?? '').toString();
    if (id == null) return ShownDay(own.isEmpty ? null : own.toLowerCase());
    final day = StaffAttendanceLink.employeeDay(id, dateKey);
    final s = StaffAttendanceLink.shown(
      own: own.isEmpty ? null : own,
      ownIsCopy: entry?['fromEmployee'] == true,
      day: day,
    );
    final late = s.fromOffice && s.status == 'late';
    return ShownDay(
      schoolStatus(s.status),
      fromOffice: s.fromOffice,
      note: late ? [s.note, 'late'].where((x) => x.isNotEmpty).join(' · ') : s.note,
      punch: s.punch,
    );
  }

  /// Writes the changed School marks of [dateKey] to each linked employee's day.
  /// [teachers] = raw teacher maps (with 'id'); [changes] = teacherId → saved entry.
  /// Returns how many employee days were written. Never throws.
  static Future<int> mirror({
    required List<Map<String, dynamic>> teachers,
    required Map<String, Map<String, dynamic>> changes,
    required String dateKey,
    required String editorName,
  }) async {
    var written = 0;
    for (final t in teachers) {
      final empId = employeeIdOf(t);
      if (empId == null) continue;
      final entry = changes[(t['id'] ?? '').toString()];
      if (entry == null) continue;
      final ok = await StaffAttendanceLink.writeToEmployee(
        employeeId: empId,
        dateKey: dateKey,
        entry: entry,
        source: 'school',
        editorName: editorName,
        fallbackBranch: (t['branchId'] ?? '').toString(),
      );
      if (ok) written++;
    }
    return written;
  }

  /// School teachers already linked to [employeeId], other than [exceptTeacherId].
  static List<Map<String, dynamic>> othersLinkedTo(
    String employeeId,
    Iterable<Map<String, dynamic>> teachers, {
    String exceptTeacherId = '',
  }) =>
      teachers
          .where((t) => employeeIdOf(t) == employeeId && (t['id'] ?? '').toString() != exceptTeacherId)
          .toList();
}
