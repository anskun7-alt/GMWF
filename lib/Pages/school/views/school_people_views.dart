// lib/pages/school/views/school_people_views.dart
//
// The merged School Attendance screen (user, 2026-12-09):
//
//   Attendance    Students (daily log) | Teachers (staff attendance)
//
// One switch in the page header picks the half. Each half is the existing page,
// so every action stays where it was. Teachers (the role) see only the
// Students half: their own class.
//
// Students and Faculty registration are separate sidebar pages (user,
// 2026-12-09: "separate them as faculty and the students").

import 'package:flutter/widgets.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../widgets/erp/school_erp.dart';
import 'school_daily_attendance_view.dart';
import 'school_teacher_attendance_view.dart';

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
