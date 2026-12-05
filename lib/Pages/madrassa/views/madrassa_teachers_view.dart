// lib/pages/madrassa/views/madrassa_teachers_view.dart
//
// Principal page for Madrassa:
// 1. Teacher Daily Attendance (strictly Present, Absent, or Leave)
// 2. Teacher Directory & Management (all teacher details editable)
// Offline-first: Hive local cache -> LAN broadcast -> Firestore sync
//
// Look (2026-11-27): the Daily Log register style. One header only: inside the
// Madrassa hub the tabs, date and "Register teacher" go into the hub's top bar
// (MadrassaHubSlot); elsewhere they sit in one slim control row. Teachers are a
// dense table on desktop and compact rows on phones; attendance uses the same
// P · L · A toggles as the Daily Log. Colours come only from the theme.

import 'dart:async';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../../design/design_system.dart';
import '../../../services/image_upload_service.dart';
import '../dialogs/madrassa_edit_teacher_dialog.dart';
import '../dialogs/register_teacher_dialog.dart';
import '../utils/madrassa_local_storage.dart';
import '../utils/madrassa_report_helper.dart';
import '../madrassa_strings.dart';
import '../widgets/madrassa_erp.dart';

class MadrassaTeachersView extends StatefulWidget {
  final String branchId;
  final String principalUsername;
  final String role;

  const MadrassaTeachersView({
    super.key,
    required this.branchId,
    required this.principalUsername,
    required this.role,
  });

  @override
  State<MadrassaTeachersView> createState() => _MadrassaTeachersViewState();
}

class _MadrassaTeachersViewState extends State<MadrassaTeachersView> {
  final TextEditingController _searchCtrl = TextEditingController();

  /// 0 = daily attendance, 1 = teacher directory.
  int _tab = 0;

  DateTime _selectedDate = DateTime.now();
  final Map<String, Map<String, dynamic>> _localAttendanceChanges = {};
  bool _isSavingAttendance = false;

  String _filterSpec = 'All';
  String _filterShift = 'All';

  /// The controls this screen put in the hub's top bar (cleared on dispose).
  Widget? _publishedSlot;

  @override
  void initState() {
    super.initState();
    _initialLoad();
  }

  Future<void> _initialLoad() async {
    final dateKey = DateFormat('yyyy-MM-dd').format(_selectedDate);
    unawaited(MadrassaLocalStorage.downloadTeachers(widget.branchId));
    unawaited(MadrassaLocalStorage.downloadTeacherAttendance(widget.branchId, dateKey));
  }

  @override
  void dispose() {
    // Take our controls out of the hub bar (only if they are still ours).
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  /// The UI font has no Urdu letters: any Urdu text under [child] falls back to
  /// Noori Nastaliq instead of showing empty boxes (dialogs are wrapped too).
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  // ── Teacher Data Extraction Helpers ────────────────────────────────────────
  static bool _isSpecKeyword(String val) {
    final v = val.toLowerCase().trim();
    return v == 'nazra' ||
        v == 'hifz' ||
        v == 'both' ||
        v == 'hifz & nazra' ||
        v == 'nazra & hifz';
  }

  static String _extractUsername(Map<String, dynamic> teacher) {
    final u = (teacher['username'] ?? '').toString().trim();
    if (u.isNotEmpty) return u;

    final displayName = (teacher['displayName'] ?? '').toString().trim();
    if (displayName.isNotEmpty && !_isSpecKeyword(displayName)) {
      return displayName;
    }
    final name = (teacher['name'] ?? '').toString().trim();
    if (name.isNotEmpty && !_isSpecKeyword(name)) {
      return name;
    }
    return (teacher['id'] ?? teacher['uid'] ?? 'Teacher').toString();
  }

  static String? _extractRealName(Map<String, dynamic> teacher, String username) {
    final displayName = (teacher['displayName'] ?? '').toString().trim();
    if (displayName.isNotEmpty &&
        !_isSpecKeyword(displayName) &&
        displayName.toLowerCase() != username.toLowerCase()) {
      return displayName;
    }
    final name = (teacher['name'] ?? '').toString().trim();
    if (name.isNotEmpty &&
        !_isSpecKeyword(name) &&
        name.toLowerCase() != username.toLowerCase()) {
      return name;
    }
    return null;
  }

  static String _extractSpecialization(Map<String, dynamic> teacher) {
    // 1. Direct explicit field
    final direct = (teacher['specialization'] ?? teacher['teachingType'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (direct.isNotEmpty && direct != 'null') {
      if (direct.contains('both') || (direct.contains('nazra') && direct.contains('hifz'))) {
        return 'both';
      }
      if (direct.contains('nazra')) return 'nazra';
      if (direct.contains('hifz')) return 'hifz';
    }

    // 2. Legacy: check if 'name' was used to store 'nazra', 'hifz', or 'both'
    final rawName = (teacher['name'] ?? '').toString().trim().toLowerCase();
    if (rawName == 'nazra' || rawName.contains('nazra')) {
      if (rawName.contains('hifz') || rawName.contains('both')) return 'both';
      return 'nazra';
    }
    if (rawName == 'hifz' || rawName.contains('hifz')) {
      if (rawName.contains('nazra') || rawName.contains('both')) return 'both';
      return 'hifz';
    }
    if (rawName == 'both') return 'both';

    // 3. Role
    final role = (teacher['role'] ?? '').toString().trim().toLowerCase();
    if (role.contains('nazra')) return 'nazra';
    if (role.contains('hifz')) return 'hifz';

    return 'hifz';
  }

  static bool _isNazraTeacher(Map<String, dynamic> teacher) {
    final spec = _extractSpecialization(teacher);
    return spec == 'nazra' || spec == 'both';
  }

  static bool _isHifzTeacher(Map<String, dynamic> teacher) {
    final spec = _extractSpecialization(teacher);
    return spec == 'hifz' || spec == 'both';
  }

  static String _teacherId(Map<String, dynamic> t) => (t['id'] ?? t['uid'] ?? t['username']).toString();

  String _branchDisplayName() {
    String branchDisplayName = widget.branchId.toUpperCase();
    try {
      if (Hive.isBoxOpen('app_settings')) {
        final box = Hive.box('app_settings');
        final bn = box.get('branch_name_${widget.branchId.toLowerCase()}');
        if (bn is String && bn.isNotEmpty) branchDisplayName = bn;
      }
    } catch (_) {}
    return branchDisplayName;
  }

  // ── Date Navigation ────────────────────────────────────────────────────────
  Future<void> _pickDate() async {
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 30)),
    );
    if (picked != null) await _goToDate(picked);
  }

  /// Unsaved attendance belongs to the date it was marked on: before leaving
  /// that date, ask whether to discard it (never carry it to another day).
  Future<bool> _confirmDiscard() async {
    if (_localAttendanceChanges.isEmpty) return true;
    final n = _localAttendanceChanges.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final c = ctx.comfort;
        return _urduSafe(AlertDialog(
          backgroundColor: c.surface,
          shape: _dialogShape,
          title: Text(ctx.isUrdu ? 'محفوظ نہ کی گئی تبدیلیاں' : 'Unsaved changes', style: GText.h3(c.textPrimary)),
          content: Text(
            ctx.isUrdu
                ? '$n اساتذہ کی حاضری محفوظ نہیں ہوئی۔ چھوڑ دیں؟'
                : 'Attendance for $n teacher(s) is not saved. Discard it?',
            style: GText.body2(c.textSecondary),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.isUrdu ? 'واپس' : 'Keep editing')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.onBrand),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ctx.isUrdu ? 'چھوڑ دیں' : 'Discard'),
            ),
          ],
        ));
      },
    );
    return ok == true;
  }

  /// Previous / next / Today / calendar: one path, so unsaved marks are never
  /// saved under a different date.
  Future<void> _goToDate(DateTime date) async {
    if (DateUtils.isSameDay(date, _selectedDate)) return;
    if (!await _confirmDiscard()) return;
    if (!mounted) return;
    setState(() {
      _selectedDate = date;
      _localAttendanceChanges.clear();
    });
    _initialLoad();
  }

  // ── Attendance Actions ─────────────────────────────────────────────────────
  void _markAllPresent(List<Map<String, dynamic>> teachers) {
    setState(() {
      for (final t in teachers) {
        final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
        _localAttendanceChanges.putIfAbsent(id, () => {});
        _localAttendanceChanges[id]!['status'] = 'present';
        _localAttendanceChanges[id]!['leaveReason'] = '';
        _localAttendanceChanges[id]!['markedAt'] = DateTime.now().toIso8601String();
      }
    });
    AppToast.showSnackBar(context,
      SnackBar(
        content: Text(context.isUrdu ? 'اس تاریخ کے لیے سب اساتذہ حاضر۔' : 'All teachers set to Present for this date.'),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// One teacher's status toggle (P · L · A). Leave always asks for a reason.
  Future<void> _setStatus(String teacherId, String teacherName, String statusKey, String currentLeaveReason) async {
    if (statusKey == 'leave') {
      final reason = await _promptLeaveReason(teacherName: teacherName, initialReason: currentLeaveReason);
      if (reason == null || reason.trim().isEmpty) {
        // Abort! Leave CANNOT be included without a reason!
        return;
      }
      if (mounted) {
        setState(() {
          _localAttendanceChanges.putIfAbsent(teacherId, () => {});
          _localAttendanceChanges[teacherId]!['status'] = 'leave';
          _localAttendanceChanges[teacherId]!['leaveReason'] = reason.trim();
          _localAttendanceChanges[teacherId]!['markedAt'] = DateTime.now().toIso8601String();
        });
      }
      return;
    }

    setState(() {
      _localAttendanceChanges.putIfAbsent(teacherId, () => {});
      _localAttendanceChanges[teacherId]!['status'] = statusKey;
      _localAttendanceChanges[teacherId]!['leaveReason'] = '';
      _localAttendanceChanges[teacherId]!['markedAt'] = DateTime.now().toIso8601String();
    });
  }

  Future<void> _editLeaveReason(String teacherId, String teacherName, String leaveReason) async {
    final newReason = await _promptLeaveReason(teacherName: teacherName, initialReason: leaveReason);
    if (newReason != null && newReason.isNotEmpty && mounted) {
      setState(() {
        _localAttendanceChanges.putIfAbsent(teacherId, () => {});
        _localAttendanceChanges[teacherId]!['status'] = 'leave';
        _localAttendanceChanges[teacherId]!['leaveReason'] = newReason;
        _localAttendanceChanges[teacherId]!['markedAt'] = DateTime.now().toIso8601String();
      });
    }
  }

  // ── Dialog frame helpers ───────────────────────────────────────────────────
  static const ShapeBorder _dialogShape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14)));

  Widget _dialogTitle(BuildContext context, IconData icon, Color tone, String title, String? subtitle) {
    final c = context.comfort;
    return Row(children: [
      Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Icon(icon, color: tone, size: 18),
      ),
      const SizedBox(width: Gsp.sp3),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(title, style: GText.body1Bold(c.textPrimary)),
          if (subtitle != null)
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
        ]),
      ),
    ]);
  }

  // ── Mandatory Leave Reason Prompt ──────────────────────────────────────────
  Future<String?> _promptLeaveReason({
    required String teacherName,
    String initialReason = '',
  }) async {
    final textCtrl = TextEditingController(text: initialReason);
    String? selectedPreset;

    final presets = [
      context.isUrdu ? 'طبی معائنہ / بیماری' : 'Medical / Sick Leave',
      context.isUrdu ? 'خاندانی ایمرجنسی' : 'Family Emergency',
      context.isUrdu ? 'ذاتی ضروری کام' : 'Personal Urgent Work',
      context.isUrdu ? 'سرکاری سفر / ڈیوٹی' : 'Official Duty / Travel',
      context.isUrdu ? 'اتفاقی رخصت' : 'Casual Leave',
    ];

    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return _urduSafe(StatefulBuilder(
          builder: (context, setDialogState) {
            final c = context.comfort;
            final urdu = context.isUrdu;
            final isSaveDisabled = textCtrl.text.trim().isEmpty;

            return AlertDialog(
              backgroundColor: c.surface,
              shape: _dialogShape,
              titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              title: _dialogTitle(
                context,
                GIcons.event,
                c.info,
                urdu ? 'رخصت کی وجہ' : 'Leave reason required',
                '$teacherName • ${DateFormat('dd-MM-yyyy').format(_selectedDate)}',
              ),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(color: c.infoBg, borderRadius: BorderRadius.circular(8)),
                        child: Row(children: [
                          Icon(GIcons.info, size: 15, color: c.info),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              urdu
                                  ? 'استاد کی رخصت کے لیے وجہ درج کرنا لازمی ہے۔'
                                  : 'A documented reason is mandatory to record teacher leave.',
                              style: GText.caption(c.textPrimary),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Text(urdu ? 'فوری وجوہات' : 'Quick select', style: GText.label(c.textSecondary)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: presets.map((p) {
                          final isSel = selectedPreset == p || textCtrl.text == p;
                          return InkWell(
                            onTap: () {
                              setDialogState(() {
                                selectedPreset = p;
                                textCtrl.text = p;
                              });
                            },
                            borderRadius: BorderRadius.circular(16),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: isSel ? c.brandSoft : c.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: isSel ? c.brand.withValues(alpha: 0.6) : c.border),
                              ),
                              child: Text(
                                p,
                                style: GText.caption(isSel ? c.brand : c.textSecondary)
                                    .copyWith(fontWeight: isSel ? FontWeight.w700 : FontWeight.w500),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: Gsp.sp3),
                      Text(urdu ? 'تفصیلی وجہ (لازمی)' : 'Detailed reason (mandatory)', style: GText.label(c.textSecondary)),
                      const SizedBox(height: 6),
                      TextField(
                        controller: textCtrl,
                        maxLines: 3,
                        autofocus: true,
                        onChanged: (_) => setDialogState(() {}),
                        style: GText.body2(c.textPrimary),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: urdu ? 'رخصت کی تفصیل درج کریں...' : 'Enter reason for leave...',
                          contentPadding: const EdgeInsets.all(10),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, null),
                  child: Text(urdu ? 'منسوخ' : 'Cancel'),
                ),
                FilledButton.icon(
                  onPressed: isSaveDisabled ? null : () => Navigator.pop(ctx, textCtrl.text.trim()),
                  icon: const Icon(GIcons.check, size: 16),
                  label: Text(urdu ? 'رخصت منظور کریں' : 'Confirm leave'),
                ),
              ],
            );
          },
        ));
      },
    );
  }

  // ── Monthly Presence & Leave Reason Report Modal ────────────────────────────
  Future<void> _showMonthlyPresenceDialog(
    BuildContext context, {
    required List<Map<String, dynamic>> teachers,
    Map<String, dynamic>? preselectedTeacher,
  }) async {
    int selectedYear = _selectedDate.year;
    int selectedMonth = _selectedDate.month;
    String selectedTeacherId = preselectedTeacher != null
        ? (preselectedTeacher['id'] ?? preselectedTeacher['uid'] ?? preselectedTeacher['username']).toString()
        : 'ALL';
    bool isExporting = false;
    String exportStatus = '';

    await showDialog(
      context: context,
      builder: (ctx) {
        return _urduSafe(StatefulBuilder(
          builder: (dialogCtx, setDialogState) {
            final c = dialogCtx.comfort;
            final urdu = dialogCtx.isUrdu;
            final monthDisplay = DateFormat('MMMM yyyy').format(DateTime(selectedYear, selectedMonth));

            Future<void> runExport({required bool pdf}) async {
              setDialogState(() {
                isExporting = true;
                exportStatus = pdf ? 'Preparing PDF Report...' : 'Preparing Excel Spreadsheet...';
              });
              try {
                final monthlyLogs = await MadrassaLocalStorage.getMonthlyTeacherAttendance(
                  branchId: widget.branchId,
                  year: selectedYear,
                  month: selectedMonth,
                );

                final branchDisplayName = _branchDisplayName();

                if (selectedTeacherId == 'ALL') {
                  if (pdf) {
                    await MadrassaReportHelper.generateAllTeachersMonthlyAttendancePdf(
                      branchId: widget.branchId,
                      branchName: branchDisplayName,
                      year: selectedYear,
                      month: selectedMonth,
                      teachers: teachers,
                      monthlyLogs: monthlyLogs,
                    );
                  } else {
                    await MadrassaReportHelper.exportAllTeachersMonthlyAttendanceExcel(
                      branchId: widget.branchId,
                      branchName: branchDisplayName,
                      year: selectedYear,
                      month: selectedMonth,
                      teachers: teachers,
                      monthlyLogs: monthlyLogs,
                    );
                  }
                } else {
                  final teacher = teachers.firstWhere(
                    (t) => (t['id'] ?? t['uid'] ?? t['username']).toString() == selectedTeacherId,
                    orElse: () => teachers.first,
                  );
                  if (pdf) {
                    await MadrassaReportHelper.generateTeacherMonthlyAttendancePdf(
                      branchId: widget.branchId,
                      branchName: branchDisplayName,
                      year: selectedYear,
                      month: selectedMonth,
                      teacher: teacher,
                      monthlyLogs: monthlyLogs,
                    );
                  } else {
                    await MadrassaReportHelper.exportTeacherMonthlyAttendanceExcel(
                      branchId: widget.branchId,
                      branchName: branchDisplayName,
                      year: selectedYear,
                      month: selectedMonth,
                      teacher: teacher,
                      monthlyLogs: monthlyLogs,
                    );
                  }
                }
              } catch (e) {
                if (mounted && context.mounted) {
                  AppToast.showSnackBar(
                      context, SnackBar(content: Text(pdf ? 'Error generating PDF: $e' : 'Error exporting Excel: $e')));
                }
              } finally {
                if (dialogCtx.mounted) Navigator.pop(dialogCtx);
              }
            }

            // Teachers missing from the list (e.g. after a filter) fall back to "All".
            final ids = teachers.map(_teacherId).toSet();
            if (selectedTeacherId != 'ALL' && !ids.contains(selectedTeacherId)) selectedTeacherId = 'ALL';

            return AlertDialog(
              backgroundColor: c.surface,
              shape: _dialogShape,
              titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
              actionsPadding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              title: _dialogTitle(
                dialogCtx,
                GIcons.download,
                c.brand,
                urdu ? 'ماہانہ حاضری رپورٹ' : 'Monthly presence download',
                urdu ? 'حاضری اور رخصت کی تفصیلی رپورٹ' : 'Presence records with mandatory leave reasons',
              ),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Month picker
                    Container(
                      height: 40,
                      decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
                      child: Row(
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(GIcons.back, size: 18),
                            onPressed: () {
                              setDialogState(() {
                                if (selectedMonth == 1) {
                                  selectedMonth = 12;
                                  selectedYear--;
                                } else {
                                  selectedMonth--;
                                }
                              });
                            },
                          ),
                          Expanded(
                            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                              Icon(GIcons.calendar, size: 16, color: c.brand),
                              const SizedBox(width: Gsp.sp2),
                              Text(monthDisplay, style: GText.body2Bold(c.textPrimary)),
                            ]),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(GIcons.forward, size: 18),
                            onPressed: () {
                              setDialogState(() {
                                if (selectedMonth == 12) {
                                  selectedMonth = 1;
                                  selectedYear++;
                                } else {
                                  selectedMonth++;
                                }
                              });
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: Gsp.sp3),

                    // Teacher selection
                    Text(urdu ? 'استاد' : 'Teacher', style: GText.label(c.textSecondary)),
                    const SizedBox(height: 6),
                    InputDecorator(
                      decoration: const InputDecoration(
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 2),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: selectedTeacherId,
                          isExpanded: true,
                          isDense: false,
                          dropdownColor: c.surfaceRaised,
                          style: GText.body2(c.textPrimary),
                          items: [
                            DropdownMenuItem(
                              value: 'ALL',
                              child: Row(
                                children: [
                                  Icon(GIcons.users, size: 16, color: c.brand),
                                  const SizedBox(width: Gsp.sp2),
                                  Flexible(
                                    child: Text(
                                      urdu ? 'تمام اساتذہ (پورے برانچ کا خلاصہ)' : 'All teachers (whole branch)',
                                      overflow: TextOverflow.ellipsis,
                                      style: GText.body2Bold(c.textPrimary),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ...teachers.map((t) {
                              final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
                              final name = _extractUsername(t);
                              final spec = _extractSpecialization(t).toUpperCase();
                              return DropdownMenuItem(
                                value: id,
                                child: Text('$name ($spec)', overflow: TextOverflow.ellipsis),
                              );
                            }),
                          ],
                          onChanged: (val) {
                            if (val != null) setDialogState(() => selectedTeacherId = val);
                          },
                        ),
                      ),
                    ),
                    const SizedBox(height: Gsp.sp4),

                    if (isExporting)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gsp.sp3),
                        child: Column(children: [
                          SizedBox(width: 24, height: 24, child: CircularProgressIndicator(color: c.brand, strokeWidth: 2.5)),
                          const SizedBox(height: Gsp.sp2),
                          Text(exportStatus, style: GText.caption(c.textSecondary)),
                        ]),
                      )
                    else ...[
                      Text(urdu ? 'ڈاؤن لوڈ فارمیٹ' : 'Export format', style: GText.label(c.textSecondary)),
                      const SizedBox(height: Gsp.sp2),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => runExport(pdf: true),
                              icon: const Icon(GIcons.print, size: 16),
                              label: const Text('PDF'),
                            ),
                          ),
                          const SizedBox(width: Gsp.sp2),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () => runExport(pdf: false),
                              icon: const Icon(GIcons.gridView, size: 16),
                              label: const Text('Excel (.xlsx)'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(urdu ? 'بند کریں' : 'Close'),
                ),
              ],
            );
          },
        ));
      },
    );
  }

  // ── Save Attendance Log with Mandatory Leave Reason Enforcement ─────────────
  Future<void> _saveAttendanceLog(List<Map<String, dynamic>> teachers) async {
    final dateKey = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final cachedLog = MadrassaLocalStorage.getTeacherAttendanceCached(widget.branchId, dateKey);
    final entries = Map<String, dynamic>.from((cachedLog?['entries'] as Map?) ?? {});

    // STRICT VALIDATION: Ensure no teacher is marked on leave without a documented reason!
    for (final t in teachers) {
      final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
      final existingStatus = entries[id]?['status']?.toString();
      final changedStatus = _localAttendanceChanges[id]?['status']?.toString();
      final finalStatus = (changedStatus ?? existingStatus ?? 'present').toLowerCase();

      if (finalStatus == 'leave') {
        final reason = (_localAttendanceChanges[id]?['leaveReason'] ?? entries[id]?['leaveReason'] ?? '').toString().trim();
        if (reason.isEmpty) {
          final teacherName = _extractUsername(t);
          if (mounted) {
            showDialog(
              context: context,
              builder: (ctx) {
                final c = ctx.comfort;
                return _urduSafe(AlertDialog(
                  backgroundColor: c.surface,
                  shape: _dialogShape,
                  title: Row(
                    children: [
                      Icon(GIcons.warning, color: c.warning, size: 22),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(
                        child: Text(ctx.isUrdu ? 'رخصت کی وجہ لازمی ہے' : 'Leave reason required',
                            style: GText.body1Bold(c.textPrimary)),
                      ),
                    ],
                  ),
                  content: Text(
                    ctx.isUrdu
                        ? 'استاد "$teacherName" کو بغیر وجہ رخصت پر نشان زد نہیں کیا جا سکتا۔ براہ کرم رخصت کی وجہ درج کریں۔'
                        : 'Teacher "$teacherName" is marked on leave without a documented reason. Leave cannot be included without a valid reason.',
                    style: GText.body2(c.textSecondary),
                  ),
                  actions: [
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('OK'),
                    ),
                  ],
                ));
              },
            );
          }
          return;
        }
      }
    }

    setState(() => _isSavingAttendance = true);

    // Build finalized entries
    for (final t in teachers) {
      final id = (t['id'] ?? t['uid'] ?? t['username']).toString();
      final existingStatus = entries[id]?['status']?.toString();
      final changedStatus = _localAttendanceChanges[id]?['status']?.toString();
      // Already recorded and not touched now: keep it as it is. Re-stamping it
      // pushed this PC's possibly stale copy over another desk's later change.
      if (changedStatus == null && existingStatus != null) continue;
      // Never marked: still shown and saved as present, but flagged so a real
      // status from another PC wins over it when the two meet.
      final isAuto = changedStatus == null && existingStatus == null;
      final finalStatus = (changedStatus ?? existingStatus ?? 'present').toLowerCase();
      final reason = (_localAttendanceChanges[id]?['leaveReason'] ?? entries[id]?['leaveReason'] ?? '').toString().trim();

      entries[id] = {
        ...?entries[id],
        ...?_localAttendanceChanges[id],
        'status': finalStatus,
        'leaveReason': finalStatus == 'leave' ? reason : '',
        'teacherName': _extractUsername(t),
        'specialization': _extractSpecialization(t),
        'session': t['session'] ?? 'morning',
        'markedAt': DateTime.now().toIso8601String(),
        'markedBy': widget.principalUsername,
        'autoPresent': isAuto,
      };
    }

    try {
      await MadrassaLocalStorage.saveTeacherAttendanceLocalAndSync(
        branchId: widget.branchId,
        dateKey: dateKey,
        entries: entries,
        editorName: widget.principalUsername,
      );

      if (mounted) {
        setState(() {
          _localAttendanceChanges.clear();
          _isSavingAttendance = false;
        });
        final c = context.comfort;
        AppToast.showSnackBar(context,
          SnackBar(
            content: Row(children: [
              Icon(GIcons.checkCircle, color: c.onBrand, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  context.isUrdu
                      ? 'اساتذہ کی حاضری محفوظ ہو گئی ✓'
                      : 'Teacher attendance saved offline & queued for cloud sync ✓',
                  style: TextStyle(color: c.onBrand),
                ),
              ),
            ]),
            backgroundColor: c.success,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSavingAttendance = false);
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text('Error saving attendance: $e', style: TextStyle(color: context.comfort.onBrand)),
            backgroundColor: context.comfort.danger,
          ),
        );
      }
    }
  }

  // ── Register New Teacher ───────────────────────────────────────────────────
  Future<void> _openRegisterDialog() async {
    final branchDisplayName = _branchDisplayName();

    final registered = await showRegisterTeacherDialog(
      context,
      branchId: widget.branchId,
      branchName: branchDisplayName,
      principalUsername: widget.principalUsername,
    );
    if (registered == true && mounted) {
      await MadrassaLocalStorage.downloadTeachers(widget.branchId, force: true);
      setState(() {});
    }
  }

  // ── Edit Teacher Details ───────────────────────────────────────────────────
  Future<void> _openEditTeacherDialog(Map<String, dynamic> teacher) async {
    final updated = await showMadrassaEditTeacherDialog(
      context,
      branchId: widget.branchId,
      teacher: teacher,
      principalUsername: widget.principalUsername,
    );
    if (updated == true && mounted) {
      setState(() {});
    }
  }

  // ===========================================================================
  // BUILD
  // ===========================================================================
  bool _inHubSlot(BuildContext context) => MadrassaHubSlot.available(context) && !MadrassaErp.narrow(context);

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: MadrassaLocalStorage.streamTeachersCached(widget.branchId),
      builder: (context, snapshot) {
        final allTeachers = snapshot.data ?? MadrassaLocalStorage.getAllTeachersCached(widget.branchId);
        // Only active teachers are listed, counted, and saved in attendance.
        final activeTeachers = allTeachers.where(MadrassaLocalStorage.isTeacherActive).toList();

        return Scaffold(
          backgroundColor: c.background,
          body: _urduSafe(Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, allTeachers),
              Expanded(
                child: _tab == 0
                    ? _buildAttendanceTab(context, activeTeachers)
                    : _buildDirectoryTab(context, allTeachers),
              ),
            ],
          )),
        );
      },
    );
  }

  // ── Header: tabs · date · Register teacher (one header only) ───────────────
  Widget _buildHeader(BuildContext context, List<Map<String, dynamic>> teachers) {
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);

    final tabs = Row(mainAxisSize: MainAxisSize.min, children: [
      _tabChip(0, GIcons.attendance, urdu ? 'حاضری' : 'Attendance', null),
      const SizedBox(width: Gsp.sp2),
      _tabChip(1, GIcons.teacher, urdu ? 'اساتذہ' : 'Teachers', teachers.length),
    ]);

    final registerLabel = urdu ? 'نیا استاد درج کریں' : 'Register teacher';
    final register = narrow
        ? IconButton.filled(
            tooltip: registerLabel,
            visualDensity: VisualDensity.compact,
            onPressed: _openRegisterDialog,
            icon: const Icon(GIcons.memberAdd, size: 18),
          )
        : FilledButton.icon(
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            ),
            onPressed: _openRegisterDialog,
            icon: const Icon(GIcons.memberAdd, size: 16),
            label: Text(registerLabel),
          );

    if (_inHubSlot(context)) {
      // Desktop hub: the controls go into the hub's own top bar (no second row).
      final slot = _urduSafe(Row(children: [
        tabs,
        if (_tab == 0) ...[const SizedBox(width: Gsp.sp4), _dateNav(context)],
        const Spacer(),
        register,
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
      return const SizedBox.shrink();
    }
    return MadrassaErpControlBar(leading: [tabs], trailing: [register]);
  }

  Widget _tabChip(int index, IconData icon, String label, int? count) {
    final c = context.comfort;
    final selected = _tab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: selected ? null : () => setState(() => _tab = index),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: selected ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: selected ? c.brand : c.textMuted),
          const SizedBox(width: 6),
          Text(
            label,
            style: GText.label(selected ? c.brand : c.textSecondary)
                .copyWith(fontWeight: selected ? FontWeight.w700 : FontWeight.w500),
          ),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count', style: GText.caption(selected ? c.brand : c.textMuted)),
          ],
        ]),
      ),
    );
  }

  Widget _dateNav(BuildContext context, {bool compact = false}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final isToday = DateUtils.isSameDay(_selectedDate, DateTime.now());
    return Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: urdu ? 'پچھلا دن' : 'Previous day',
        visualDensity: VisualDensity.compact,
        onPressed: () => _goToDate(_selectedDate.subtract(const Duration(days: 1))),
        icon: const Icon(GIcons.back, size: 18),
      ),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        ),
        onPressed: _pickDate,
        icon: const Icon(GIcons.calendar, size: 16),
        label: Text(
          DateFormat(compact ? 'EEE d MMM' : 'EEE d MMM yyyy').format(_selectedDate),
          style: GText.label(c.textPrimary),
        ),
      ),
      IconButton(
        tooltip: urdu ? 'اگلا دن' : 'Next day',
        visualDensity: VisualDensity.compact,
        onPressed: () => _goToDate(_selectedDate.add(const Duration(days: 1))),
        icon: const Icon(GIcons.forward, size: 18),
      ),
      if (!isToday && !compact)
        TextButton(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => _goToDate(DateTime.now()),
          child: Text(urdu ? 'آج' : 'Today'),
        ),
    ]);
  }

  // ===========================================================================
  // TAB 1: ATTENDANCE (Strictly Present, Absent, or Leave)
  // ===========================================================================
  Widget _buildAttendanceTab(BuildContext context, List<Map<String, dynamic>> teachers) {
    final dateKey = DateFormat('yyyy-MM-dd').format(_selectedDate);

    return StreamBuilder<Map<String, dynamic>?>(
      stream: MadrassaLocalStorage.streamTeacherAttendanceCached(widget.branchId, dateKey),
      builder: (context, attendanceSnap) {
        final c = context.comfort;
        final urdu = context.isUrdu;
        final narrow = MadrassaErp.narrow(context);
        final logMap = attendanceSnap.data ??
            MadrassaLocalStorage.getTeacherAttendanceCached(widget.branchId, dateKey);
        final entries = Map<String, dynamic>.from((logMap?['entries'] as Map?) ?? {});

        // Count Nazra and Hifz faculty across total branch teachers
        int totalTeachers = teachers.length;
        int nazraCount = 0;
        int hifzCount = 0;
        for (final t in teachers) {
          if (_isNazraTeacher(t)) nazraCount++;
          if (_isHifzTeacher(t)) hifzCount++;
        }

        // Filter teachers based on _filterSpec ('All', 'Nazra', 'Hifz')
        final displayedTeachers = teachers.where((t) {
          if (_filterSpec == 'Nazra') return _isNazraTeacher(t);
          if (_filterSpec == 'Hifz') return _isHifzTeacher(t);
          return true;
        }).toList();

        String statusOf(String id) => (_localAttendanceChanges[id]?['status'] ??
                entries[id]?['status'] ??
                'present')
            .toString()
            .toLowerCase();
        String reasonOf(String id) => (_localAttendanceChanges[id]?['leaveReason'] ??
                entries[id]?['leaveReason'] ??
                '')
            .toString()
            .trim();

        // Compute attendance statistics for displayed faculty
        int presentCount = 0;
        int absentCount = 0;
        int leaveCount = 0;
        for (final t in displayedTeachers) {
          final status = statusOf(_teacherId(t));
          if (status == 'present') {
            presentCount++;
          } else if (status == 'absent') {
            absentCount++;
          } else if (status == 'leave') {
            leaveCount++;
          }
        }

        Future<void> onRefresh() async {
          await MadrassaLocalStorage.downloadTeacherAttendance(widget.branchId, dateKey);
          await MadrassaLocalStorage.downloadTeachers(widget.branchId, force: true);
          if (mounted) setState(() {});
        }

        final stats = _buildAttendanceKpis(
          context,
          total: displayedTeachers.length,
          present: presentCount,
          absent: absentCount,
          leave: leaveCount,
        );

        final unsaved = _localAttendanceChanges.length;
        final saveLabel = _isSavingAttendance
            ? (urdu ? 'محفوظ ہو رہا ہے...' : 'Saving...')
            : '${urdu ? 'حاضری محفوظ کریں' : 'Save attendance'}${unsaved > 0 ? ' ($unsaved)' : ''}';
        final saveButton = FilledButton.icon(
          onPressed: _isSavingAttendance ? null : () => _saveAttendanceLog(displayedTeachers),
          icon: _isSavingAttendance
              ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(color: c.onBrand, strokeWidth: 2))
              : const Icon(GIcons.save, size: 16),
          label: Text(saveLabel),
        );

        // The list (table on desktop, compact rows on phones)
        Widget list;
        if (teachers.isEmpty) {
          list = _emptyList(
            GIcons.teacher,
            urdu ? 'کوئی استاد نہیں' : 'No teachers found',
            urdu
                ? '"نیا استاد درج کریں" سے اساتذہ شامل کریں۔'
                : 'Register your madrassa teachers using the "Register teacher" button.',
            onRefresh,
          );
        } else if (displayedTeachers.isEmpty) {
          list = _emptyList(
            GIcons.searchOff,
            urdu ? 'اس فلٹر میں کوئی استاد نہیں' : 'No $_filterSpec teachers',
            urdu ? 'فلٹر بدل کر دیکھیں۔' : 'No teachers match the "$_filterSpec" filter in this branch.',
            onRefresh,
          );
        } else if (narrow) {
          list = RefreshIndicator(
            onRefresh: onRefresh,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: displayedTeachers.length,
              itemBuilder: (context, i) {
                final t = displayedTeachers[i];
                final id = _teacherId(t);
                return _attendanceRow(context, t, id, statusOf(id), reasonOf(id), i, teachers, phone: true);
              },
            ),
          );
        } else {
          list = _gridTable(
            context,
            minWidth: 240 + 130 + 100 + 118 + 240 + 36 + 5 * Gsp.sp2 + 2 * Gsp.sp3,
            headCells: [
              _head(urdu ? 'استاد' : 'Teacher', null),
              _head(urdu ? 'شعبہ' : 'Program', 130),
              _head(urdu ? 'شفٹ' : 'Shift', 100),
              _head(urdu ? 'حاضری' : 'P · L · A', 118),
              _head(urdu ? 'رخصت کی وجہ' : 'Leave reason', 240),
              _head('', 36),
            ],
            count: displayedTeachers.length,
            onRefresh: onRefresh,
            row: (context, i) {
              final t = displayedTeachers[i];
              final id = _teacherId(t);
              return _attendanceRow(context, t, id, statusOf(id), reasonOf(id), i, teachers, phone: false);
            },
          );
        }

        final specOptions = {
          'All': '${urdu ? 'سب' : 'All'} ($totalTeachers)',
          'Nazra': '${urdu ? 'ناظرہ' : 'Nazra'} ($nazraCount)',
          'Hifz': '${urdu ? 'حفظ' : 'Hifz'} ($hifzCount)',
        };

        if (narrow) {
          final c = context.comfort;
          final filterMenu = PopupMenuButton<String>(
            tooltip: urdu ? 'فلٹر' : 'Filter',
            icon: Badge(
              isLabelVisible: _filterSpec != 'All',
              smallSize: 8,
              backgroundColor: c.brand,
              child: Icon(GIcons.filter, color: c.textSecondary),
            ),
            itemBuilder: (_) => [
              for (final e in specOptions.entries)
                CheckedPopupMenuItem<String>(
                  value: e.key,
                  checked: _filterSpec == e.key,
                  child: Text(e.value, style: GText.body2(c.textPrimary)),
                ),
            ],
            onSelected: (v) => setState(() => _filterSpec = v),
          );
          final moreMenu = PopupMenuButton<int>(
            tooltip: urdu ? 'مزید' : 'More actions',
            icon: Icon(GIcons.more, color: c.textSecondary),
            itemBuilder: (_) => [
              _menuItem(0, GIcons.checkCircle, urdu ? 'سب حاضر' : 'Mark all present', c.success),
              _menuItem(1, GIcons.download, urdu ? 'ماہانہ رپورٹ' : 'Monthly presence', null),
              if (!DateUtils.isSameDay(_selectedDate, DateTime.now()))
                _menuItem(2, GIcons.calendar, urdu ? 'آج' : 'Today', null),
            ],
            onSelected: (v) {
              if (v == 0) _markAllPresent(displayedTeachers);
              if (v == 1) _showMonthlyPresenceDialog(context, teachers: displayedTeachers);
              if (v == 2) _goToDate(DateTime.now());
            },
          );
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
              padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp1, 2, 0, 2),
              child: Row(children: [
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FittedBox(fit: BoxFit.scaleDown, child: _dateNav(context, compact: true)),
                  ),
                ),
                filterMenu,
                moreMenu,
              ]),
            ),
            Padding(padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2), child: stats),
            Expanded(
              child: Container(
                decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border))),
                child: list,
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2),
              decoration: BoxDecoration(color: c.surfaceRaised, border: Border(top: BorderSide(color: c.border))),
              child: Row(children: [
                Expanded(
                  child: Text(
                    unsaved > 0
                        ? (urdu ? '$unsaved تبدیلیاں محفوظ نہیں' : '$unsaved unsaved edits')
                        : (urdu
                            ? '${displayedTeachers.length} اساتذہ'
                            : '${displayedTeachers.length} teachers'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.caption(unsaved > 0 ? c.warning : c.textMuted),
                  ),
                ),
                saveButton,
              ]),
            ),
          ]);
        }

        final pad = Gsp.sp5;
        final card = MadrassaErpCard(
          title: urdu ? 'حاضری رجسٹر' : 'Attendance register',
          subtitle: urdu
              ? '${teachers.length} میں سے ${displayedTeachers.length} اساتذہ${unsaved > 0 ? ' · $unsaved غیر محفوظ' : ''}'
              : '${displayedTeachers.length} of ${teachers.length} teachers${unsaved > 0 ? ' · $unsaved unsaved' : ''}',
          actions: [
            OutlinedButton.icon(
              onPressed: () => _markAllPresent(displayedTeachers),
              icon: Icon(GIcons.checkCircle, size: 16, color: c.success),
              label: Text(urdu ? 'سب حاضر' : 'Mark all present'),
            ),
            OutlinedButton.icon(
              onPressed: () => _showMonthlyPresenceDialog(context, teachers: displayedTeachers),
              icon: const Icon(GIcons.download, size: 16),
              label: Text(urdu ? 'ماہانہ رپورٹ' : 'Monthly presence'),
            ),
            saveButton,
          ],
          toolbar: Wrap(
            spacing: Gsp.sp2,
            runSpacing: Gsp.sp2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!_inHubSlot(context)) _dateNav(context),
              MadrassaErpFilter<String>(
                label: urdu ? 'شعبہ' : 'Program',
                value: _filterSpec,
                width: 170,
                options: specOptions,
                onChanged: (v) => setState(() => _filterSpec = v),
              ),
            ],
          ),
          child: list,
        );

        return Padding(
          padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, Gsp.sp3),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            stats,
            const SizedBox(height: Gsp.sp3),
            Expanded(child: card),
          ]),
        );
      },
    );
  }

  PopupMenuItem<int> _menuItem(int value, IconData icon, String label, Color? tone) {
    final c = context.comfort;
    return PopupMenuItem<int>(
      value: value,
      child: Row(children: [
        Icon(icon, size: 18, color: tone ?? c.textSecondary),
        const SizedBox(width: Gsp.sp3),
        Flexible(child: Text(label, style: GText.body2(c.textPrimary))),
      ]),
    );
  }

  Widget _buildAttendanceKpis(
    BuildContext context, {
    required int total,
    required int present,
    required int absent,
    required int leave,
  }) {
    final c = context.comfort;
    final totalTitle = _filterSpec == 'Nazra'
        ? (context.isUrdu ? 'ناظرہ اساتذہ' : 'Nazra teachers')
        : _filterSpec == 'Hifz'
            ? (context.isUrdu ? 'حفظ اساتذہ' : 'Hifz teachers')
            : (context.isUrdu ? 'کل اساتذہ' : 'All teachers');

    return MadrassaErpStatStrip([
      MadrassaErpStat(label: totalTitle, value: total.toString(), icon: GIcons.users, color: c.brand),
      MadrassaErpStat(
        label: context.isUrdu ? 'حاضر' : 'Present',
        value: present.toString(),
        icon: GIcons.checkCircle,
        color: c.success,
      ),
      MadrassaErpStat(
        label: context.isUrdu ? 'رخصت' : 'Leave',
        value: leave.toString(),
        icon: GIcons.event,
        color: c.info,
      ),
      MadrassaErpStat(
        label: context.isUrdu ? 'غیر حاضر' : 'Absent',
        value: absent.toString(),
        icon: GIcons.cancel,
        color: c.danger,
      ),
    ]);
  }

  /// One teacher in the attendance register.
  Widget _attendanceRow(
    BuildContext context,
    Map<String, dynamic> teacher,
    String teacherId,
    String status,
    String leaveReason,
    int index,
    List<Map<String, dynamic>> allTeachers, {
    required bool phone,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final username = _extractUsername(teacher);
    final realName = _extractRealName(teacher, username);
    final phoneNo = (teacher['phone'] ?? '').toString().trim();
    final spec = _extractSpecialization(teacher);
    final shift = (teacher['session'] ?? 'morning').toString().trim();
    final unsaved = _localAttendanceChanges.containsKey(teacherId);
    final onLeave = status == 'leave';

    final segs = _statusSegs(teacherId, username, status, leaveReason);
    final monthly = _miniIconButton(
      GIcons.download,
      () => _showMonthlyPresenceDialog(context, teachers: allTeachers, preselectedTeacher: teacher),
      tooltip: urdu
          ? 'ماہانہ حاضری (${DateFormat('MMMM yyyy').format(_selectedDate)})'
          : 'Download monthly presence (${DateFormat('MMMM yyyy').format(_selectedDate)})',
    );

    Widget reasonCell() {
      if (!onLeave) return Text('—', style: GText.caption(c.textMuted));
      final missing = leaveReason.isEmpty;
      return InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => _editLeaveReason(teacherId, username, leaveReason),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Icon(GIcons.edit, size: 14, color: missing ? c.danger : c.info),
            const SizedBox(width: 6),
            Flexible(
              child: MadrassaUrduAwareText(
                missing
                    ? (urdu ? 'کوئی وجہ نہیں — درج کریں' : 'No reason — tap to enter')
                    : leaveReason,
                color: missing ? c.danger : c.textSecondary,
                size: 12,
                bold: false,
              ),
            ),
          ]),
        ),
      );
    }

    final rowColor = index.isOdd ? c.surfaceSunken.withValues(alpha: 0.35) : c.surface;
    final edge = BorderDirectional(
      bottom: BorderSide(color: c.border),
      start: BorderSide(color: unsaved ? c.warning : Colors.transparent, width: 3),
    );

    if (phone) {
      final sub = [_specLabel(spec), _shiftLabel(shift), if (phoneNo.isNotEmpty) phoneNo].join(' · ');
      return Material(
        color: rowColor,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 6),
          decoration: BoxDecoration(border: edge),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              _teacherAvatar(teacher, username),
              const SizedBox(width: Gsp.sp2 + 2),
              Expanded(child: _nameBlock(username, sub)),
              const SizedBox(width: Gsp.sp1),
              segs,
              monthly,
            ]),
            if (onLeave)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 34 + Gsp.sp2 + 2),
                child: reasonCell(),
              ),
          ]),
        ),
      );
    }

    final sub = [if (realName != null) realName, if (phoneNo.isNotEmpty) phoneNo].join(' · ');
    return RepaintBoundary(
      child: Material(
        color: rowColor,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
          decoration: BoxDecoration(border: edge),
          child: Row(
            children: _gap([
              Expanded(
                child: Row(children: [
                  _teacherAvatar(teacher, username),
                  const SizedBox(width: Gsp.sp2 + 2),
                  Expanded(child: _nameBlock(username, sub)),
                ]),
              ),
              SizedBox(width: 130, child: Align(alignment: AlignmentDirectional.centerStart, child: _specBadge(context, spec))),
              SizedBox(width: 100, child: Text(_shiftLabel(shift), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary))),
              SizedBox(width: 118, child: Align(alignment: AlignmentDirectional.centerStart, child: segs)),
              SizedBox(width: 240, child: Align(alignment: AlignmentDirectional.centerStart, child: reasonCell())),
              SizedBox(width: 36, child: Align(alignment: AlignmentDirectional.centerEnd, child: monthly)),
            ]),
          ),
        ),
      ),
    );
  }

  /// P · L · A toggles, the same look as the Daily Log register.
  Widget _statusSegs(String teacherId, String teacherName, String currentStatus, String currentLeaveReason) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    Widget seg(String label, String value, Color tone, String tip) {
      final on = currentStatus.toLowerCase() == value;
      return Tooltip(
        message: tip,
        child: InkWell(
          borderRadius: BorderRadius.circular(Gr.r2),
          onTap: on ? null : () => _setStatus(teacherId, teacherName, value, currentLeaveReason),
          child: Container(
            width: 32,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? tone : c.surface,
              borderRadius: BorderRadius.circular(Gr.r2),
              border: Border.all(color: on ? tone : c.border),
            ),
            child: Text(label, style: GText.label(on ? c.onBrand : c.textSecondary)),
          ),
        ),
      );
    }

    return Row(mainAxisSize: MainAxisSize.min, children: [
      seg('P', 'present', c.success, urdu ? 'حاضر' : 'Present'),
      const SizedBox(width: 4),
      seg('L', 'leave', c.info, urdu ? 'رخصت' : 'Leave'),
      const SizedBox(width: 4),
      seg('A', 'absent', c.danger, urdu ? 'غیر حاضر' : 'Absent'),
    ]);
  }

  // ===========================================================================
  // TAB 2: DIRECTORY & MANAGEMENT (All details editable)
  // ===========================================================================
  Widget _buildDirectoryTab(BuildContext context, List<Map<String, dynamic>> teachers) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final query = _searchCtrl.text.trim().toLowerCase();

    final filtered = teachers.where((t) {
      final name = (t['displayName'] ?? t['name'] ?? '').toString().toLowerCase();
      final username = _extractUsername(t).toLowerCase();
      final phone = (t['phone'] ?? '').toString().toLowerCase();
      final cnic = (t['identification'] ?? t['cnic'] ?? '').toString().toLowerCase();
      final shift = (t['session'] ?? 'morning').toString().toLowerCase();

      final matchesQuery = query.isEmpty ||
          name.contains(query) ||
          username.contains(query) ||
          phone.contains(query) ||
          cnic.contains(query);

      final matchesSpec = _filterSpec == 'All' ||
          (_filterSpec == 'Nazra' && _isNazraTeacher(t)) ||
          (_filterSpec == 'Hifz' && _isHifzTeacher(t));
      final matchesShift = _filterShift == 'All' || shift.contains(_filterShift.toLowerCase());

      return matchesQuery && matchesSpec && matchesShift;
    }).toList();

    final hasActiveFilters = _filterSpec != 'All' || _filterShift != 'All' || query.isNotEmpty;
    void resetFilters() => setState(() {
          _filterSpec = 'All';
          _filterShift = 'All';
          _searchCtrl.clear();
        });

    Future<void> onRefresh() async {
      await MadrassaLocalStorage.downloadTeachers(widget.branchId, force: true);
      if (mounted) setState(() {});
    }

    // Figures
    int active = 0, nazra = 0, hifz = 0;
    for (final t in teachers) {
      if (_isTeacherActiveForDisplay(t)) active++;
      if (_isNazraTeacher(t)) nazra++;
      if (_isHifzTeacher(t)) hifz++;
    }
    final stats = MadrassaErpStatStrip([
      MadrassaErpStat(
        label: urdu ? 'کل اساتذہ' : 'All teachers',
        value: '${teachers.length}',
        icon: GIcons.users,
        color: c.brand,
        onTap: () => setState(() => _filterSpec = 'All'),
      ),
      MadrassaErpStat(label: urdu ? 'فعال' : 'Active', value: '$active', icon: GIcons.checkCircle, color: c.success),
      MadrassaErpStat(
        label: urdu ? 'غیر فعال' : 'Inactive',
        value: '${teachers.length - active}',
        icon: GIcons.block,
        color: teachers.length - active > 0 ? c.danger : c.textMuted,
      ),
      MadrassaErpStat(
        label: urdu ? 'حفظ' : 'Hifz',
        value: '$hifz',
        icon: GIcons.quran,
        color: c.brand,
        onTap: () => setState(() => _filterSpec = _filterSpec == 'Hifz' ? 'All' : 'Hifz'),
      ),
      MadrassaErpStat(
        label: urdu ? 'ناظرہ' : 'Nazra',
        value: '$nazra',
        icon: GIcons.book,
        color: c.info,
        onTap: () => setState(() => _filterSpec = _filterSpec == 'Nazra' ? 'All' : 'Nazra'),
      ),
    ]);

    final searchHint = urdu
        ? 'نام، یوزرنیم، فون یا شناختی کارڈ'
        : 'Search name, username, phone or CNIC';
    Widget searchField(double? width) {
      final field = TextField(
        controller: _searchCtrl,
        onChanged: (_) => setState(() {}),
        style: GText.body2(c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          prefixIcon: const Icon(GIcons.search, size: 18),
          hintText: narrow ? '$searchHint (${filtered.length}/${teachers.length})' : searchHint,
          suffixIcon: query.isNotEmpty
              ? IconButton(
                  icon: const Icon(GIcons.close, size: 16),
                  onPressed: () => setState(() => _searchCtrl.clear()),
                )
              : null,
        ),
      );
      return SizedBox(width: width, height: 38, child: field);
    }

    final specOptions = {
      'All': urdu ? 'تمام' : 'All',
      'Nazra': urdu ? 'ناظرہ' : 'Nazra',
      'Hifz': urdu ? 'حفظ' : 'Hifz',
    };
    final shiftOptions = {
      'All': urdu ? 'تمام' : 'All',
      'Morning': urdu ? 'صبح' : 'Morning',
      'Evening': urdu ? 'شام' : 'Evening',
      'Night': urdu ? 'رات' : 'Night',
    };

    Widget list;
    if (filtered.isEmpty) {
      list = _emptyList(
        GIcons.searchOff,
        urdu ? 'کوئی استاد نہیں ملا' : 'No matching teachers found',
        urdu ? 'تلاش یا فلٹر بدل کر دیکھیں۔' : 'Try adjusting your search query or filters.',
        onRefresh,
      );
    } else if (narrow) {
      list = RefreshIndicator(
        onRefresh: onRefresh,
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: filtered.length,
          itemBuilder: (context, i) => _directoryRow(context, filtered[i], i, teachers, phone: true),
        ),
      );
    } else {
      list = _gridTable(
        context,
        minWidth: 240 + 130 + 100 + 210 + 84 + 72 + 5 * Gsp.sp2 + 2 * Gsp.sp3,
        headCells: [
          _head(urdu ? 'استاد' : 'Teacher', null),
          _head(urdu ? 'شعبہ' : 'Program', 130),
          _head(urdu ? 'شفٹ' : 'Shift', 100),
          _head(urdu ? 'رابطہ' : 'Contact', 210),
          _head(urdu ? 'حالت' : 'Status', 84),
          _head('', 72),
        ],
        count: filtered.length,
        onRefresh: onRefresh,
        row: (context, i) => _directoryRow(context, filtered[i], i, teachers, phone: false),
      );
    }

    if (narrow) {
      PopupMenuItem<String> head(String t) =>
          PopupMenuItem<String>(enabled: false, height: 28, child: Text(t.toUpperCase(), style: GText.overline(c.textMuted)));
      CheckedPopupMenuItem<String> pick(String value, String label, bool on) =>
          CheckedPopupMenuItem<String>(value: value, checked: on, child: Text(label, style: GText.body2(c.textPrimary)));
      final filterMenu = PopupMenuButton<String>(
        tooltip: urdu ? 'فلٹر' : 'Filter',
        icon: Badge(
          isLabelVisible: _filterSpec != 'All' || _filterShift != 'All',
          smallSize: 8,
          backgroundColor: c.brand,
          child: Icon(GIcons.filter, color: c.textSecondary),
        ),
        itemBuilder: (_) => [
          head(urdu ? 'شعبہ' : 'Program'),
          for (final e in specOptions.entries) pick('p:${e.key}', e.value, _filterSpec == e.key),
          const PopupMenuDivider(),
          head(urdu ? 'شفٹ' : 'Shift'),
          for (final e in shiftOptions.entries) pick('s:${e.key}', e.value, _filterShift == e.key),
          if (hasActiveFilters) ...[
            const PopupMenuDivider(),
            PopupMenuItem<String>(
              value: 'reset',
              child: Text(urdu ? 'فلٹرز صاف کریں' : 'Reset filters', style: GText.body2(c.danger)),
            ),
          ],
        ],
        onSelected: (v) {
          if (v == 'reset') {
            resetFilters();
            return;
          }
          final val = v.substring(2);
          setState(() {
            if (v.startsWith('p:')) _filterSpec = val;
            if (v.startsWith('s:')) _filterShift = val;
          });
        },
      );
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          decoration: BoxDecoration(color: c.surface, border: Border(bottom: BorderSide(color: c.border))),
          padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp2, Gsp.sp2, 0, Gsp.sp2),
          child: Row(children: [Expanded(child: searchField(null)), filterMenu]),
        ),
        Padding(padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp2, Gsp.sp3, Gsp.sp2), child: stats),
        Expanded(
          child: Container(
            decoration: BoxDecoration(color: c.surface, border: Border(top: BorderSide(color: c.border))),
            child: list,
          ),
        ),
      ]);
    }

    final pad = Gsp.sp5;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, Gsp.sp3, pad, Gsp.sp3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        stats,
        const SizedBox(height: Gsp.sp3),
        Expanded(
          child: MadrassaErpCard(
            title: urdu ? 'اساتذہ کی فہرست' : 'Teacher directory',
            subtitle: urdu
                ? '${teachers.length} میں سے ${filtered.length} اساتذہ'
                : '${filtered.length} of ${teachers.length} teachers',
            toolbar: Wrap(
              spacing: Gsp.sp2,
              runSpacing: Gsp.sp2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                searchField(280),
                MadrassaErpFilter<String>(
                  label: urdu ? 'شعبہ' : 'Program',
                  value: _filterSpec,
                  width: 150,
                  options: specOptions,
                  onChanged: (v) => setState(() => _filterSpec = v),
                ),
                MadrassaErpFilter<String>(
                  label: urdu ? 'شفٹ' : 'Shift',
                  value: _filterShift,
                  width: 150,
                  options: shiftOptions,
                  onChanged: (v) => setState(() => _filterShift = v),
                ),
                if (hasActiveFilters)
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: c.danger, visualDensity: VisualDensity.compact),
                    onPressed: resetFilters,
                    icon: const Icon(GIcons.refresh, size: 16),
                    label: Text(urdu ? 'فلٹرز صاف کریں' : 'Reset filters'),
                  ),
              ],
            ),
            child: list,
          ),
        ),
      ]),
    );
  }

  static bool _isTeacherActiveForDisplay(Map<String, dynamic> teacher) =>
      teacher['status']?.toString().toLowerCase() != 'inactive' && teacher['isActive'] != false;

  /// One teacher in the directory. Tap the row to edit.
  Widget _directoryRow(
    BuildContext context,
    Map<String, dynamic> teacher,
    int index,
    List<Map<String, dynamic>> allTeachers, {
    required bool phone,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final username = _extractUsername(teacher);
    final realName = _extractRealName(teacher, username);
    final email = (teacher['email'] ?? '').toString().trim();
    final phoneNo = (teacher['phone'] ?? '').toString().trim();
    final cnic = (teacher['identification'] ?? teacher['cnic'] ?? '').toString().trim();
    final address = (teacher['address'] ?? '').toString().trim();
    final spec = _extractSpecialization(teacher);
    final shift = (teacher['session'] ?? 'morning').toString().trim();
    final isActive = _isTeacherActiveForDisplay(teacher);

    void openMonthly() => _showMonthlyPresenceDialog(context, teachers: allTeachers, preselectedTeacher: teacher);
    void openEdit() => _openEditTeacherDialog(teacher);
    final editTip = urdu ? 'ترمیم کریں' : 'Edit details';
    final monthlyTip = urdu ? 'ماہانہ حاضری' : 'Download monthly presence';

    final rowColor = index.isOdd ? c.surfaceSunken.withValues(alpha: 0.35) : c.surface;

    if (phone) {
      final sub = [_specLabel(spec), _shiftLabel(shift), if (phoneNo.isNotEmpty) phoneNo].join(' · ');
      return Material(
        color: rowColor,
        child: InkWell(
          onTap: openEdit,
          child: Container(
            padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp2, 6, 0, 6),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(children: [
              _teacherAvatar(teacher, username),
              const SizedBox(width: Gsp.sp2 + 2),
              Expanded(child: _nameBlock(username, sub)),
              if (!isActive) ...[const SizedBox(width: Gsp.sp1), _statusPill(isActive)],
              PopupMenuButton<int>(
                tooltip: urdu ? 'مزید' : 'More actions',
                icon: Icon(GIcons.more, size: 18, color: c.textSecondary),
                itemBuilder: (_) => [
                  _menuItem(0, GIcons.edit, editTip, null),
                  _menuItem(1, GIcons.download, monthlyTip, null),
                ],
                onSelected: (v) => v == 0 ? openEdit() : openMonthly(),
              ),
            ]),
          ),
        ),
      );
    }

    final sub = [if (realName != null) realName, if (email.isNotEmpty) email].join(' · ');
    final contactLine2 = [if (cnic.isNotEmpty) cnic, if (address.isNotEmpty) address].join(' · ');
    return RepaintBoundary(
      child: Material(
        color: rowColor,
        child: InkWell(
          hoverColor: c.textPrimary.withValues(alpha: 0.04),
          onTap: openEdit,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
            child: Row(
              children: _gap([
                Expanded(
                  child: Row(children: [
                    _teacherAvatar(teacher, username),
                    const SizedBox(width: Gsp.sp2 + 2),
                    Expanded(child: _nameBlock(username, sub)),
                  ]),
                ),
                SizedBox(width: 130, child: Align(alignment: AlignmentDirectional.centerStart, child: _specBadge(context, spec))),
                SizedBox(width: 100, child: Text(_shiftLabel(shift), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary))),
                SizedBox(
                  width: 210,
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(phoneNo.isEmpty ? '—' : phoneNo, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textPrimary)),
                    if (contactLine2.isNotEmpty)
                      Tooltip(
                        message: contactLine2,
                        child: Text(contactLine2, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(c.textMuted)),
                      ),
                  ]),
                ),
                SizedBox(width: 84, child: Align(alignment: AlignmentDirectional.centerStart, child: _statusPill(isActive))),
                SizedBox(
                  width: 72,
                  child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    _miniIconButton(GIcons.download, openMonthly, tooltip: monthlyTip),
                    _miniIconButton(GIcons.edit, openEdit, tooltip: editTip, color: c.brand),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // ===========================================================================
  // Shared pieces
  // ===========================================================================
  static List<Widget> _gap(List<Widget> cells) => [
        for (final (i, w) in cells.indexed) ...[if (i > 0) const SizedBox(width: Gsp.sp2), w],
      ];

  Widget _head(String label, double? w) {
    final c = context.comfort;
    final t = Text(label.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.overline(c.textMuted));
    return w == null ? Expanded(child: t) : SizedBox(width: w, child: t);
  }

  /// A dense table: a sunken header row and fixed-height rows; scrolls sideways
  /// only when the window is narrower than [minWidth].
  Widget _gridTable(
    BuildContext context, {
    required List<Widget> headCells,
    required int count,
    required IndexedWidgetBuilder row,
    required double minWidth,
    required RefreshCallback onRefresh,
  }) {
    final c = context.comfort;
    final header = Container(
      height: MadrassaErp.headerHeight,
      color: c.surfaceSunken,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      child: Row(children: _gap(headCells)),
    );
    final list = RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        itemCount: count,
        itemExtent: MadrassaErp.rowHeight,
        itemBuilder: row,
      ),
    );
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth < minWidth ? minWidth : box.maxWidth;
      final grid = SizedBox(width: width, child: Column(children: [header, Expanded(child: list)]));
      if (width <= box.maxWidth) return grid;
      return Scrollbar(
        child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: SizedBox(height: box.maxHeight, child: grid)),
      );
    });
  }

  Widget _emptyList(IconData icon, String title, String subtitle, RefreshCallback onRefresh) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: Gsp.sp6),
          AppEmptyState(icon: icon, title: title, subtitle: subtitle, compact: true),
        ],
      ),
    );
  }

  Widget _nameBlock(String name, String sub) {
    final c = context.comfort;
    return Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
      MadrassaUrduAwareText(name, color: c.textPrimary),
      if (sub.isNotEmpty) ...[
        const SizedBox(height: 2),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(c.textMuted)),
      ],
    ]);
  }

  /// Teacher photo (base64 or URL) as a 34 px circle; no photo → first letter,
  /// or a person icon for Urdu names.
  Widget _teacherAvatar(Map<String, dynamic> teacher, String name) {
    final c = context.comfort;
    const size = 34.0;
    final raw = (teacher['profilePictureBase64'] ?? teacher['profilePictureUrl'] ?? teacher['avatarUrl'])?.toString().trim();
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
      child: (name.isEmpty || MadrassaErp.isUrduText(name))
          ? Icon(Icons.person_rounded, size: size * 0.55, color: c.brand)
          : Text(name.characters.first.toUpperCase(), style: GText.label(c.brand)),
    );
    if (raw == null || raw.isEmpty) return letter;
    if (raw.startsWith('http')) {
      return ClipOval(
        child: Image.network(raw, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, errorBuilder: (_, _, _) => letter),
      );
    }
    final bytes = ImageUploadService.decodeBase64ToBytes(raw);
    if (bytes == null) return letter;
    return ClipOval(
      child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, gaplessPlayback: true, errorBuilder: (_, _, _) => letter),
    );
  }

  Widget _miniIconButton(IconData icon, VoidCallback? onTap, {String? tooltip, Color? color}) {
    final c = context.comfort;
    final button = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        width: 28,
        height: 28,
        child: Icon(icon, size: 16, color: onTap == null ? c.textMuted.withValues(alpha: 0.4) : (color ?? c.textSecondary)),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  String _specLabel(String spec) {
    final urdu = context.isUrdu;
    final s = spec.toLowerCase();
    if (s.contains('both') || (s.contains('nazra') && s.contains('hifz'))) return urdu ? 'حفظ و ناظرہ' : 'Hifz & Nazra';
    if (s.contains('nazra')) return urdu ? 'ناظرہ' : 'Nazra';
    return urdu ? 'حفظ' : 'Hifz';
  }

  String _shiftLabel(String shift) {
    final urdu = context.isUrdu;
    final sh = shift.toLowerCase();
    if (sh.contains('evening')) return urdu ? 'شام' : 'Evening';
    if (sh.contains('night')) return urdu ? 'رات' : 'Night';
    if (sh.contains('all')) return urdu ? 'پورا دن' : 'Full day';
    return urdu ? 'صبح' : 'Morning';
  }

  /// A soft pill: tone at 12 % with tone text.
  Widget _pill(String label, Color tone, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 12, color: tone), const SizedBox(width: 4)],
        Flexible(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.micro(tone).copyWith(fontWeight: FontWeight.w700)),
        ),
      ]),
    );
  }

  Widget _specBadge(BuildContext context, String spec) {
    final c = context.comfort;
    final s = spec.toLowerCase();
    if (s.contains('both') || (s.contains('nazra') && s.contains('hifz'))) {
      return _pill(_specLabel(spec), c.success, icon: GIcons.library);
    }
    if (s.contains('nazra')) return _pill(_specLabel(spec), c.info, icon: GIcons.book);
    return _pill(_specLabel(spec), c.brand, icon: GIcons.quran);
  }

  Widget _statusPill(bool isActive) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    return _pill(
      isActive ? (urdu ? 'فعال' : 'Active') : (urdu ? 'غیر فعال' : 'Inactive'),
      isActive ? c.success : c.danger,
    );
  }
}
