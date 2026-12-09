// lib/pages/school/views/school_people_views.dart
//
// The two merged School screens (user, 2026-12-09: "for the attendances and
// the registration for students and the teachers we will be merging them into
// single screens"):
//
//   Registration  Students (admissions, class lists, status) | Teachers (staff register)
//   Attendance    Students (daily log)                      | Teachers (staff attendance)
//
// One switch in the page header picks the half. Each half is the existing page,
// so every action stays where it was (New admission, Promote class, status
// change, Add teacher, Assign homeroom, Save marks). Teachers (the role) see
// only the Students half: their own class.

import 'package:flutter/widgets.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../widgets/erp/school_erp.dart';
import 'school_daily_attendance_view.dart';
import 'school_student_management_view.dart';
import 'school_teacher_attendance_view.dart';
import 'school_teacher_management_view.dart';

class SchoolRegistrationView extends StatelessWidget {
  const SchoolRegistrationView({
    super.key,
    required this.branchId,
    required this.userRole,
    required this.userName,
    this.showStaff = true,
    this.staffFirst = false,
  });

  final String branchId;
  final String userRole;
  final String userName;

  /// Managers see the Teachers half too.
  final bool showStaff;

  /// Open on Teachers (old "Faculty registry" links).
  final bool staffFirst;

  @override
  Widget build(BuildContext context) => SchoolErpSplitView(
        section: 'Registration',
        labels: const ['Students', 'Teachers'],
        icons: const [GIcons.student, GIcons.teacher],
        initial: staffFirst && showStaff ? 1 : 0,
        pages: [
          () => SchoolStudentManagementView(branchId: branchId, userRole: userRole, userName: userName),
          if (showStaff) () => SchoolTeacherManagementView(branchId: branchId, userRole: userRole, userName: userName),
        ],
      );
}

class SchoolAttendanceView extends StatelessWidget {
  const SchoolAttendanceView({
    super.key,
    required this.branchId,
    required this.userRole,
    required this.userName,
    this.showStaff = true,
    this.staffFirst = false,
  });

  final String branchId;
  final String userRole;
  final String userName;
  final bool showStaff;

  /// Open on Teachers (old "Faculty attendance" links).
  final bool staffFirst;

  @override
  Widget build(BuildContext context) => SchoolErpSplitView(
        section: 'Attendance',
        labels: const ['Students', 'Teachers'],
        icons: const [GIcons.student, GIcons.teacher],
        initial: staffFirst && showStaff ? 1 : 0,
        pages: [
          () => SchoolDailyAttendanceView(branchId: branchId, editorName: userName, userRole: userRole),
          if (showStaff) () => SchoolTeacherAttendanceView(branchId: branchId, editorName: userName, userRole: userRole),
        ],
      );
}
