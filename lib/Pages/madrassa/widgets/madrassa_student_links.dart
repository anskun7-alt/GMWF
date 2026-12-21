// One row of links to a student's existing screens (user, 2026-12-03: "linked buttons
// so that the students details are easily monitored — fee records, madrassa records…
// we already have the screens, we only need the routing"):
//   Profile      → StudentDetailPage (details, status, history)
//   Report card  → ParentReportCard (daily log, Quran progress, attendance, fees by month)
//   Fee ledger   → StudentFeeLedgerScreen (payments and receipts)
// The same row is used in the fees dialog, the monthly report and the daily log.
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;

import '../student_fee_ledger.dart';
import '../views/student_detail_page.dart';
import 'parent_report_card.dart';

class MadrassaStudentLinks extends StatelessWidget {
  const MadrassaStudentLinks({
    super.key,
    required this.branchId,
    required this.studentId,
    required this.studentData,
    required this.username,
    required this.role,
    this.isAdmin = false,
    this.year,
    this.month,
    this.monthlyFee,
    this.showProfile = true,
    this.showReportCard = true,
    this.showLedger = true,
  });

  final String branchId;
  final String studentId;
  final Map<String, dynamic> studentData;
  final String username;
  final String role;
  final bool isAdmin;
  final int? year;
  final int? month;
  final double? monthlyFee;
  final bool showProfile;
  final bool showReportCard;
  final bool showLedger;

  Map<String, dynamic> get _data => {...studentData, 'id': studentData['id'] ?? studentId};

  static void openProfile(BuildContext context,
      {required String branchId, required Map<String, dynamic> studentData, required String username, required String role, bool isAdmin = false}) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StudentDetailPage(studentData: studentData, branchId: branchId, isAdmin: isAdmin, username: username, role: role),
    ));
  }

  static void openReportCard(BuildContext context,
      {required String branchId, required String studentId, required Map<String, dynamic> studentData, int? year, int? month}) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ParentReportCard(
        branchId: branchId,
        studentId: studentId,
        studentData: studentData,
        year: year,
        month: month,
        allDocs: const [],
        selectedIndex: 0,
        onStudentChanged: (_) {},
        isParentView: false,
      ),
    ));
  }

  static void openLedger(BuildContext context,
      {required String branchId, required String studentId, required Map<String, dynamic> studentData, double? monthlyFee}) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => StudentFeeLedgerScreen(
        branchId: branchId,
        studentId: studentId,
        studentName: (studentData['name'] ?? '').toString(),
        fatherName: (studentData['fatherName'] ?? '').toString(),
        rollNumber: (studentData['rollNumber'] ?? '').toString(),
        monthlyFee: monthlyFee,
      ),
    ));
  }

  /// The same three links as a menu on [child] (a name cell in a table row).
  static Widget menu({
    required BuildContext context,
    required Widget child,
    required String branchId,
    required String studentId,
    required Map<String, dynamic> studentData,
    required String username,
    required String role,
    bool isAdmin = false,
    int? year,
    int? month,
    double? monthlyFee,
    bool showLedger = true,
  }) {
    final urdu = Localizations.localeOf(context).languageCode == 'ur';
    final data = {...studentData, 'id': studentData['id'] ?? studentId};
    PopupMenuItem<String> item(String v, IconData icon, String label) => PopupMenuItem<String>(
          value: v,
          height: 40,
          child: Row(children: [Icon(icon, size: 18), const SizedBox(width: 10), Text(label)]),
        );
    return PopupMenuButton<String>(
      tooltip: urdu ? 'طالب علم کا ریکارڈ' : 'Open student records',
      padding: EdgeInsets.zero,
      onSelected: (v) {
        if (v == 'profile') openProfile(context, branchId: branchId, studentData: data, username: username, role: role, isAdmin: isAdmin);
        if (v == 'report') openReportCard(context, branchId: branchId, studentId: studentId, studentData: data, year: year, month: month);
        if (v == 'ledger') openLedger(context, branchId: branchId, studentId: studentId, studentData: data, monthlyFee: monthlyFee);
      },
      itemBuilder: (_) => [
        item('profile', GIcons.profile, urdu ? 'پروفائل' : 'Profile'),
        item('report', GIcons.report, urdu ? 'رپورٹ کارڈ' : 'Report card'),
        if (showLedger)         item('ledger', GIcons.receiptLong, urdu ? 'فیس ریکارڈ' : 'Fee ledger'),
      ],
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final urdu = Localizations.localeOf(context).languageCode == 'ur';
    Widget link(IconData icon, String label, VoidCallback onTap) => OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          icon: Icon(icon, size: 15),
          label: Text(label),
          onPressed: onTap,
        );
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        if (showProfile)
          link(GIcons.profile, urdu ? 'پروفائل' : 'Profile',
              () => openProfile(context, branchId: branchId, studentData: _data, username: username, role: role, isAdmin: isAdmin)),
        if (showReportCard)
          link(GIcons.report, urdu ? 'رپورٹ کارڈ' : 'Report card',
              () => openReportCard(context, branchId: branchId, studentId: studentId, studentData: _data, year: year, month: month)),
        if (showLedger)
          link(GIcons.receiptLong, urdu ? 'فیس ریکارڈ' : 'Fee ledger',
              () => openLedger(context, branchId: branchId, studentId: studentId, studentData: _data, monthlyFee: monthlyFee)),
      ],
    );
  }
}
