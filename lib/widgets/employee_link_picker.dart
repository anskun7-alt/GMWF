// lib/widgets/employee_link_picker.dart
//
// The one window for linking a teacher (madrassa login or School teacher) to an HR
// employee by hand (CLAUDE.md §4w: never automatic). Same CNIC / phone are listed first
// and marked; nothing is linked until the person taps one. Returns the employee id.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../services/branch_directory.dart';
import '../services/teacher_employee_link.dart';
import 'gmwf_dialog.dart';

/// [person] holds name / cnic / phone of the teacher. [employees] = the Office list to
/// pick from. [linkedElsewhere] = employee id → who already uses it (shown as a warning).
Future<String?> pickLinkedEmployee(
  BuildContext context, {
  required Map person,
  required Iterable<Map<String, dynamic>> employees,
  bool urdu = false,
  Map<String, String> linkedElsewhere = const {},
}) {
  String t(String en, String ur) => urdu ? ur : en;
  final list = TeacherEmployeeLink.candidates(person, employees);
  return showDialog<String>(
    context: context,
    builder: (ctx) {
      final c = ctx.comfort;
      var query = '';
      return StatefulBuilder(builder: (ctx, setS) {
        final q = query.toLowerCase();
        final shown = q.isEmpty
            ? list
            : list.where((e) => '${e['name']} ${e['cnic']} ${e['phone']}'.toLowerCase().contains(q)).toList();
        return GmwfDialog(
          icon: GIcons.profile,
          title: t('Link to an employee', 'ملازم سے منسلک کریں'),
          subtitle: t('Same CNIC or phone are listed first.', 'ایک جیسا شناختی کارڈ یا فون پہلے۔'),
          body: SizedBox(
            width: 460,
            height: 380,
            child: Column(children: [
              TextField(
                autofocus: true,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
                  hintText: t('Search name, CNIC or phone', 'نام، شناختی کارڈ یا فون'),
                ),
                onChanged: (v) => setS(() => query = v.trim()),
              ),
              const SizedBox(height: Gsp.sp2),
              Expanded(
                child: shown.isEmpty
                    ? Center(child: Text(t('No employee found', 'کوئی ملازم نہیں ملا'), style: GText.body2(c.textMuted)))
                    : ListView.builder(
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final e = shown[i];
                          final id = (e['id'] ?? e['localId'] ?? '').toString();
                          final strong = TeacherEmployeeLink.isStrongMatch(person, e);
                          final other = linkedElsewhere[id];
                          return ListTile(
                            dense: true,
                            leading: Icon(strong ? GIcons.checkCircle : GIcons.profile,
                                size: 18, color: strong ? c.success : c.textMuted),
                            title: Text((e['name'] ?? '').toString(), style: GText.body2Bold(c.textPrimary)),
                            subtitle: Text(
                              [
                                BranchDirectory.nameOf((e['branchId'] ?? '').toString()),
                                (e['department'] ?? e['designation'] ?? '').toString(),
                                (e['cnic'] ?? '').toString(),
                                if (strong) t('Same CNIC / phone', 'ایک جیسا'),
                                if (other != null) t('Already linked to $other', '$other سے منسلک'),
                              ].where((s) => s.trim().isNotEmpty).join(' · '),
                              style: GText.caption(other != null ? c.warning : c.textMuted),
                            ),
                            onTap: id.isEmpty ? null : () => Navigator.pop(ctx, id),
                          );
                        },
                      ),
              ),
            ]),
          ),
        );
      });
    },
  );
}
