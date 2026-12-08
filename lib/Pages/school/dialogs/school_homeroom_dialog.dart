// lib/pages/school/dialogs/school_homeroom_dialog.dart
//
// Assign or transfer a homeroom (Class Incharge) teacher (Phase 6: gmwf_ui
// tokens and all configured sections A–D).

import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf_ui/gmwf_ui.dart';

import '../constants/school_constants.dart';
import '../models/school_teacher.dart';
import '../utils/school_local_storage.dart';
import '../widgets/erp/school_erp.dart';

class SchoolHomeroomDialog extends StatefulWidget {
  final String branchId;
  final String editorName;
  final String initialGrade;
  final String initialSection;

  const SchoolHomeroomDialog({
    super.key,
    required this.branchId,
    this.editorName = 'School Admin',
    this.initialGrade = '9th',
    this.initialSection = 'A',
  });

  @override
  State<SchoolHomeroomDialog> createState() => _SchoolHomeroomDialogState();
}

class _SchoolHomeroomDialogState extends State<SchoolHomeroomDialog> {
  late String _selectedGrade;
  late String _selectedSection;
  String? _selectedTeacherId;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _selectedGrade = SchoolConstants.grades.contains(widget.initialGrade)
        ? widget.initialGrade
        : SchoolConstants.grades.first;
    _selectedSection = SchoolConstants.sections.contains(widget.initialSection)
        ? widget.initialSection
        : SchoolConstants.sections.first;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: Gr.modal),
      backgroundColor: c.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(Gsp.sp5),
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SchoolLocalStorage.streamTeachersCached(widget.branchId),
            builder: (context, snapshot) {
              final rawTeachers = snapshot.data ?? const [];
              final activeTeachers = rawTeachers
                  .map((m) => SchoolTeacher.fromMap((m['id'] ?? '').toString(), m))
                  .where((t) => t.status.toLowerCase() == 'active')
                  .toList()
                ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

              final currentAssignment = SchoolLocalStorage.getHomeroomAssignmentCached(
                widget.branchId,
                _selectedGrade,
                _selectedSection,
              );
              final currentTeacherId = currentAssignment?['teacherId']?.toString() ?? '';
              final currentTeacherName = currentAssignment?['teacherName']?.toString() ?? 'Unassigned';

              SchoolTeacher? selectedTeacher;
              for (final t in activeTeachers) {
                if (t.id == _selectedTeacherId) selectedTeacher = t;
              }

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header
                  Row(children: [
                    const GModuleTile(icon: GIcons.classroom, size: 36),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('Assign / transfer homeroom teacher', style: GText.h3(c.textPrimary)),
                        Text('Manage class in-charge and attendance access', style: GText.caption(c.textMuted)),
                      ]),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(GIcons.close),
                      onPressed: _isSaving ? null : () => Navigator.pop(context, false),
                    ),
                  ]),
                  const SizedBox(height: Gsp.sp3),
                  Divider(height: 1, color: c.border),
                  const SizedBox(height: Gsp.sp4),

                  // Class & Section
                  Row(children: [
                    Expanded(
                      child: GmwfSelect<String>(
                        label: 'Class / grade',
                        showLabel: false,
                        value: _selectedGrade,
                        expand: true,
                        height: 44,
                        searchAfter: 14,
                        items: [
                          for (final g in SchoolConstants.grades) GmwfSelectItem(g, 'Class $g'),
                        ],
                        onChanged: (v) {
                          setState(() {
                            _selectedGrade = v;
                            _selectedTeacherId = null;
                          });
                        },
                      ),
                    ),
                    const SizedBox(width: Gsp.sp3),
                    Expanded(
                      child: GmwfSelect<String>(
                        label: 'Section',
                        showLabel: false,
                        value: _selectedSection,
                        expand: true,
                        height: 44,
                        items: [
                          for (final s in SchoolConstants.sections) GmwfSelectItem(s, 'Section $s'),
                        ],
                        onChanged: (v) {
                          setState(() {
                            _selectedSection = v;
                            _selectedTeacherId = null;
                          });
                        },
                      ),
                    ),
                  ]),
                  const SizedBox(height: Gsp.sp4),

                  // Current status banner
                  Container(
                    padding: const EdgeInsets.all(Gsp.sp3),
                    decoration: BoxDecoration(
                      color: currentTeacherId.isNotEmpty ? c.brandSoft : c.warningBg,
                      borderRadius: SchoolErp.radius,
                      border: Border.all(
                        color: (currentTeacherId.isNotEmpty ? c.brand : c.warning).withValues(alpha: 0.35),
                      ),
                    ),
                    child: Row(children: [
                      Icon(
                        currentTeacherId.isNotEmpty ? GIcons.checkCircle : GIcons.info,
                        color: currentTeacherId.isNotEmpty ? c.brand : c.warning,
                        size: GIconSize.sm,
                      ),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Text(
                          currentTeacherId.isNotEmpty
                              ? 'Currently assigned: $currentTeacherName'
                              : 'No homeroom teacher assigned for Class $_selectedGrade-$_selectedSection',
                          style: GText.body2Bold(currentTeacherId.isNotEmpty ? c.brand : c.warning),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: Gsp.sp4),

                  // Teacher picker
                  GmwfSelectField<String>(
                    key: ValueKey('hr-tch-$_selectedGrade-$_selectedSection-$_selectedTeacherId'),
                    label: 'Teacher',
                    hint: 'Select a faculty member…',
                    value: selectedTeacher?.id,
                    menuWidth: 380,
                    items: [
                      for (final t in activeTeachers)
                        GmwfSelectItem(
                          t.id,
                          '${t.name}${t.employeeId.isEmpty ? '' : ' (${t.employeeId})'}',
                          subtitle: t.isHomeroom ? 'Currently ${t.homeroomClass}' : null,
                        ),
                    ],
                    onChanged: (val) => setState(() => _selectedTeacherId = val),
                  ),
                  const SizedBox(height: Gsp.sp5),

                  // Footer actions
                  Row(children: [
                    if (currentTeacherId.isNotEmpty)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: c.danger,
                          side: BorderSide(color: c.danger),
                        ),
                        icon: const Icon(GIcons.cancel, size: 16),
                        label: const Text('Remove'),
                        onPressed: _isSaving ? null : () => _saveAssignment(remove: true),
                      ),
                    const Spacer(),
                    TextButton(
                      onPressed: _isSaving ? null : () => Navigator.pop(context, false),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: Gsp.sp2),
                    FilledButton.icon(
                      icon: _isSaving
                          ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
                          : const Icon(GIcons.check, size: 16),
                      label: Text(_isSaving ? 'Saving…' : 'Confirm assignment'),
                      onPressed: (_isSaving || selectedTeacher == null)
                          ? null
                          : () => _saveAssignment(remove: false, teacher: selectedTeacher),
                    ),
                  ]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _saveAssignment({required bool remove, SchoolTeacher? teacher}) async {
    setState(() => _isSaving = true);
    try {
      await SchoolLocalStorage.assignHomeroomTeacher(
        branchId: widget.branchId,
        grade: _selectedGrade,
        section: _selectedSection,
        teacherId: remove ? null : teacher?.id,
        teacherName: remove ? null : teacher?.name,
        editorName: widget.editorName,
      );

      if (!mounted) return;
      final nav = Navigator.of(context);
      final parentCtx = nav.context;
      nav.pop(true);
      if (parentCtx.mounted) {
        AppFeedback.success(
          parentCtx,
          remove
              ? 'Homeroom teacher removed for Class $_selectedGrade-$_selectedSection.'
              : 'Assigned ${teacher?.name} as homeroom teacher for Class $_selectedGrade-$_selectedSection.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSaving = false);
        AppFeedback.error(context, 'Error saving homeroom assignment: $e');
      }
    }
  }
}
