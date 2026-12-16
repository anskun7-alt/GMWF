// lib/pages/patients/patient_manage_dialogs.dart
//
// Management dialogs of the Patients screen (user, 2026-12-07): merge two records of one
// person, move a patient into a family, the one-name-per-family clean-up, and Excel export
// of the list or of one patient's visits. The work itself is in PatientManage.

import 'package:gmwf/services/patient_allergies.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart' as xl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gmwf_ui/gmwf_ui.dart';
import 'package:intl/intl.dart';

import '../../design/components/app_toast.dart' as toast;
import '../../services/family_name_rules.dart';
import '../../services/local_storage_service.dart';
import '../../services/patient_insights.dart';
import '../../services/patient_manage.dart';
import '../../services/patient_record_rules.dart';
import '../../widgets/gmwf_dialog.dart';
import '../../widgets/gmwf_pickers.dart';

void _toast(BuildContext context, String text, {bool error = false}) {
  if (!context.mounted) return;
  toast.AppToast.showSnackBar(context, SnackBar(content: Text(text), backgroundColor: error ? context.comfort.danger : context.comfort.success));
}

String _id(Map<String, dynamic> p) => (p['patientId'] ?? p['id'] ?? '').toString();

/// The record to keep by default: more visits, then the adult, then the older registration.
Map<String, dynamic> defaultKeep(Map<String, dynamic> a, Map<String, dynamic> b, int Function(Map<String, dynamic>) visitsOf) {
  final va = visitsOf(a), vb = visitsOf(b);
  if (va != vb) return va > vb ? a : b;
  final ca = FamilyNameRules.isChild(a), cb = FamilyNameRules.isChild(b);
  if (ca != cb) return ca ? b : a;
  final ra = patientRegisteredAt(a), rb = patientRegisteredAt(b);
  if (ra != null && rb != null && ra != rb) return ra.isBefore(rb) ? a : b;
  return a;
}

/// Merge two records of one person. Returns true when merged.
Future<bool> showMergePatientsDialog(
  BuildContext context, {
  required Map<String, dynamic> a,
  required Map<String, dynamic> b,
  required int Function(Map<String, dynamic>) visitsOf,
}) async {
  final refuse = PatientManage.cannotMerge(_id(a), _id(b));
  if (refuse != null) {
    _toast(context, refuse, error: true);
    return false;
  }
  var keep = defaultKeep(a, b, visitsOf);
  final reasonC = TextEditingController();
  var busy = false;
  String? error;

  Widget card(BuildContext ctx, Map<String, dynamic> p, VoidCallback onPick) {
    final c = ctx.comfort;
    final picked = identical(p, keep);
    final reg = patientRegisteredAt(p);
    return Expanded(
      child: InkWell(
        onTap: onPick,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: picked ? c.brand : c.border, width: picked ? 2 : 1),
            color: picked ? c.brandSoft : null,
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(picked ? GIcons.checkCircle : GIcons.profile, size: 18, color: picked ? c.brand : c.textMuted),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(picked ? 'KEEP' : 'MERGE INTO THE OTHER', style: GText.overline(picked ? c.brand : c.textMuted))),
            ]),
            const SizedBox(height: Gsp.sp2),
            Text(FamilyNameRules.nameOf(p), style: GText.body2Bold(c.textPrimary)),
            Text(_id(p), style: GText.caption(c.textMuted)),
            const SizedBox(height: Gsp.sp1),
            Text(
              [
                FamilyNameRules.isChild(p) ? 'Child' : 'Adult',
                if ((p['gender'] ?? '').toString().isNotEmpty) p['gender'].toString(),
                if (p['age'] != null) '${p['age']} yrs',
              ].join(' · '),
              style: GText.caption(c.textSecondary),
            ),
            Text('${visitsOf(p)} visits on this PC', style: GText.caption(c.textSecondary)),
            if (reg != null) Text('Registered ${GmwfDates.dmy(reg)}', style: GText.caption(c.textSecondary)),
          ]),
        ),
      ),
    );
  }

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final other = identical(keep, a) ? b : a;
      return GmwfDialog(
        icon: Icons.merge_rounded,
        title: 'Merge two records of one person',
        subtitle: 'Pick the record to keep. Tap a card to change.',
        maxWidth: 620,
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            card(ctx, a, () => setS(() => keep = a)),
            const SizedBox(width: Gsp.sp3),
            card(ctx, b, () => setS(() => keep = b)),
          ]),
          const SizedBox(height: Gsp.sp3),
          Text(
            '"${FamilyNameRules.nameOf(other)}" is removed on every PC and its missing details (phone, date of birth…) '
            'go to "${FamilyNameRules.nameOf(keep)}". Its visits on this PC move to the kept record. '
            'Nothing is lost: a copy is kept and all visits stay in the medical history.',
            style: GText.body2(ctx.comfort.textSecondary),
          ),
          const SizedBox(height: Gsp.sp3),
          TextField(
            controller: reasonC,
            maxLines: 2,
            decoration: const InputDecoration(isDense: true, labelText: 'Reason * (e.g. same child, name spelt twice)'),
          ),
          if (error != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(error!, style: GText.caption(ctx.comfort.danger)),
          ],
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Merge',
            icon: Icons.merge_rounded,
            busy: busy,
            busyLabel: 'Merging…',
            onPressed: () async {
              if (reasonC.text.trim().length < 3) return setS(() => error = 'Please write the reason.');
              setS(() {
                busy = true;
                error = null;
              });
              try {
                final moved = await PatientManage.mergeInto(keepId: _id(keep), otherId: _id(other), reason: reasonC.text.trim());
                if (ctx.mounted) Navigator.pop(ctx, true);
                if (context.mounted) _toast(context, 'Merged. $moved visit${moved == 1 ? '' : 's'} moved to ${FamilyNameRules.nameOf(keep)}.');
              } catch (e) {
                setS(() {
                  busy = false;
                  error = e is StateError ? e.message : 'Not merged: $e';
                });
              }
            },
          ),
        ],
      );
    }),
  );
  return ok == true;
}

/// Pick another member of the family to merge with (from the panel).
Future<Map<String, dynamic>?> pickFamilyMember(BuildContext context, Map<String, dynamic> me, List<Map<String, dynamic>> members) {
  final others = members.where((p) => _id(p) != _id(me)).toList();
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => GmwfDialog(
      icon: Icons.merge_rounded,
      title: 'Merge "${FamilyNameRules.nameOf(me)}" with…',
      subtitle: 'Members of the same family. For someone in another family, tick both in the table and press Merge.',
      body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (others.isEmpty) Text('Nobody else in this family.', style: GText.body2(ctx.comfort.textSecondary)),
        for (final p in others)
          ListTile(
            dense: true,
            leading: Icon(FamilyNameRules.isChild(p) ? GIcons.patient : GIcons.guardian, size: 18),
            title: Text(FamilyNameRules.nameOf(p)),
            subtitle: Text([FamilyNameRules.isChild(p) ? 'Child' : 'Adult', if (p['age'] != null) '${p['age']} yrs', _id(p)].join(' · ')),
            onTap: () => Navigator.pop(ctx, p),
          ),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
    ),
  );
}

/// Move a patient into another family as a child. Returns the new id, or null.
Future<String?> showMoveToFamilyDialog(BuildContext context, Map<String, dynamic> p) async {
  final cnicC = TextEditingController();
  final reasonC = TextEditingController();
  var busy = false;
  String? error;
  Map<String, dynamic>? adult;
  final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
  if (!context.mounted) return null;
  final isAdult = !FamilyNameRules.isChild(p);
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      final digits = cnicC.text.replaceAll(RegExp(r'\D'), '');
      return GmwfDialog(
        icon: GIcons.guardian,
        title: 'Move "${FamilyNameRules.nameOf(p)}" to a family',
        subtitle: isAdult
            ? 'This record is saved as the CNIC holder. It becomes a child of the family you pick.'
            : 'The child moves under another guardian CNIC.',
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: cnicC,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d\-]')), LengthLimitingTextInputFormatter(15)],
            decoration: const InputDecoration(isDense: true, labelText: 'Guardian CNIC * (xxxxx-xxxxxxx-x)'),
            onChanged: (_) => setS(() {
              final d = cnicC.text.replaceAll(RegExp(r'\D'), '');
              adult = d.length == 13 ? PatientManage.adultOf(pBox.values, d) : null;
            }),
          ),
          const SizedBox(height: Gsp.sp2),
          if (digits.length == 13)
            Row(children: [
              Icon(adult != null ? GIcons.checkCircle : GIcons.warning, size: 16, color: adult != null ? c.success : c.warning),
              const SizedBox(width: Gsp.sp2),
              Expanded(
                child: Text(
                  adult != null
                      ? 'Adult: ${FamilyNameRules.nameOf(adult!)} (${adult!['age'] ?? '?'} yrs)'
                      : 'No adult on this CNIC on this PC. Register the adult first, or check the CNIC.',
                  style: GText.caption(c.textPrimary),
                ),
              ),
            ]),
          const SizedBox(height: Gsp.sp3),
          TextField(controller: reasonC, maxLines: 2, decoration: const InputDecoration(isDense: true, labelText: 'Reason *')),
          if (error != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(error!, style: GText.caption(c.danger)),
          ],
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Move',
            icon: GIcons.guardian,
            busy: busy,
            busyLabel: 'Moving…',
            onPressed: () async {
              if (digits.length != 13) return setS(() => error = 'A CNIC has 13 digits.');
              if (adult == null) return setS(() => error = 'A child needs an adult on that CNIC. Register the adult first.');
              if (reasonC.text.trim().length < 3) return setS(() => error = 'Please write the reason.');
              setS(() {
                busy = true;
                error = null;
              });
              try {
                final newId = await PatientManage.moveToFamily(
                  patientId: _id(p),
                  guardianCnic: digits,
                  reason: reasonC.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx, newId);
                if (context.mounted) _toast(context, 'Moved to the family of ${FamilyNameRules.nameOf(adult!)}.');
              } catch (e) {
                setS(() {
                  busy = false;
                  error = e is StateError ? e.message : 'Not moved: $e';
                });
              }
            },
          ),
        ],
      );
    }),
  );
}

/// A person aged 18+ saved as a child becomes the adult (CNIC holder) of the family.
/// Returns the new id, or null.
Future<String?> showMakeAdultDialog(BuildContext context, Map<String, dynamic> p, {int children = 0}) async {
  final reasonC = TextEditingController();
  var busy = false;
  final pBox = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
  if (!context.mounted) return null;
  final name = FamilyNameRules.nameOf(p);
  final cnic = PatientRecordRules.dashedCnic(FamilyNameRules.familyCnicOf(p, _id(p)));
  String? error = PatientManage.cannotMakeAdult(p, pBox.values);
  final blocked = error != null;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      Widget fact(IconData icon, String text) => Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp2),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(icon, size: 16, color: c.success),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: Text(text, style: GText.caption(c.textPrimary))),
            ]),
          );
      return GmwfDialog(
        icon: GIcons.guardian,
        title: 'Make "$name" the adult',
        subtitle: 'Aged ${FamilyNameRules.ageInYears(p)}, saved as a child on CNIC $cnic.',
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!blocked) ...[
            fact(GIcons.checkCircle, '$name becomes the CNIC holder of $cnic.'),
            if (children > 0)
              fact(GIcons.checkCircle, children == 1 ? 'The 1 child on this CNIC gets an adult.' : 'The $children children on this CNIC get an adult.'),
            fact(GIcons.checkCircle, 'Visits and history stay with $name. Nothing is deleted.'),
            const SizedBox(height: Gsp.sp2),
            TextField(controller: reasonC, maxLines: 2, decoration: const InputDecoration(isDense: true, labelText: 'Reason *')),
          ],
          if (error != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(error!, style: GText.caption(c.danger)),
          ],
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: Text(blocked ? 'Close' : 'Cancel')),
          if (!blocked)
            GmwfPrimaryButton(
              label: 'Make the adult',
              icon: GIcons.guardian,
              busy: busy,
              busyLabel: 'Saving…',
              onPressed: () async {
                if (reasonC.text.trim().length < 3) return setS(() => error = 'Please write the reason.');
                setS(() {
                  busy = true;
                  error = null;
                });
                try {
                  final newId = await PatientManage.makeAdult(patientId: _id(p), reason: reasonC.text.trim());
                  if (ctx.mounted) Navigator.pop(ctx, newId);
                  if (context.mounted) _toast(context, '$name is now the adult of $cnic.');
                } catch (e) {
                  setS(() {
                    busy = false;
                    error = e is StateError ? e.message : 'Not saved: $e';
                  });
                }
              },
            ),
        ],
      );
    }),
  );
}

/// Option A clean-up: children with the same name as the family's adult / an older sibling
/// record are merged into that person. Shows the list first.
Future<void> showSameNameCleanupDialog(BuildContext context) async {
  final plan = await PatientManage.sameNamePlan();
  if (!context.mounted) return;
  if (plan.isEmpty) {
    _toast(context, 'No same-name children on this PC.');
    return;
  }
  var busy = false;
  final picked = <String>{for (final r in plan) r['key'].toString()};
  String years(Object? v) => v is int && v > 0 ? '$v yrs' : 'no age';
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final c = ctx.comfort;
      return GmwfDialog(
        icon: Icons.merge_rounded,
        tone: c.warning,
        title: 'Same name twice in a family (${plan.length})',
        subtitle: 'One name per family: each is merged into the person it repeats.',
        maxWidth: 560,
        body: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            'Each child below has the same name as the adult on its CNIC (or an older record of a sibling). '
            'It is removed on every PC, its visits on this PC move to that person, and a copy is kept. '
            'Medical history is not lost.',
            style: GText.body2(c.textSecondary),
          ),
          const SizedBox(height: Gsp.sp3),
          for (final r in plan)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: picked.contains(r['key'].toString()),
              onChanged: busy
                  ? null
                  : (v) => setS(() => v == true ? picked.add(r['key'].toString()) : picked.remove(r['key'].toString())),
              title: Text('${r['name']} · child ${years(r['age'])}, '
                  '${r['reason'] == FamilyNameRules.reasonSameAsAdult ? 'adult' : 'older record'} ${years(r['keepAge'])}'),
              subtitle: Text('${r['branchId']} · ${r['sameAs']}', style: GText.caption(c.textMuted)),
            ),
        ]),
        actions: [
          TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: const Text('Cancel')),
          GmwfPrimaryButton(
            label: 'Clean up ${picked.length}',
            icon: Icons.merge_rounded,
            busy: busy,
            busyLabel: 'Cleaning up…',
            onPressed: picked.isEmpty ? null : () async {
              setS(() => busy = true);
              final (done, failed) = await PatientManage.runSameNameCleanup(
                  rows: plan.where((r) => picked.contains(r['key'].toString())).toList());
              if (ctx.mounted) Navigator.pop(ctx);
              if (context.mounted) {
                _toast(context, 'Cleaned up: $done${failed > 0 ? ' · not done: $failed' : ''}', error: failed > 0);
              }
            },
          ),
        ],
      );
    }),
  );
}

Future<void> _saveExcel(BuildContext context, xl.Excel excel, String fileName) async {
  final bytes = excel.encode();
  if (bytes == null) return;
  final out = await FilePicker.platform.saveFile(
    dialogTitle: 'Save Excel file',
    bytes: Uint8List.fromList(bytes),
    fileName: fileName,
    type: FileType.custom,
    allowedExtensions: ['xlsx'],
  );
  if (out == null) return;
  if (!kIsWeb && !Platform.isAndroid && !Platform.isIOS) await File(out).writeAsBytes(bytes);
  if (context.mounted) _toast(context, 'Saved to: $out');
}

xl.TextCellValue _t(Object? v) => xl.TextCellValue((v ?? '').toString());

/// The patient list as on screen, with visits and problems.
Future<void> exportPatientsExcel(
  BuildContext context, {
  required List<Map<String, dynamic>> rows,
  required String Function(Map<String, dynamic>) nameOf,
  required String Function(Map<String, dynamic>) branchOf,
  required String Function(Map<String, dynamic>) categoryOf,
  required PatientInsights insights,
}) async {
  final excel = xl.Excel.createExcel();
  excel.rename('Sheet1', 'Patients');
  final sheet = excel['Patients'];
  sheet.appendRow([
    for (final h in const [
      'Name', 'Patient ID', 'Branch', 'Adult / Child', 'Gender', 'Age', 'CNIC', 'Guardian CNIC', 'Phone', 'Category',
      'Registered', 'Registered by', 'Visits', 'Last visit', 'Last doctor', 'Last diagnosis', 'Family size', 'Problems',
      'Allergies', 'Long-term illness',
    ])
      _t(h),
  ]);
  for (final p in rows) {
    final v = PatientVisitIndex.of(_id(p));
    final reg = patientRegisteredAt(p);
    sheet.appendRow([
      _t(nameOf(p)),
      _t(_id(p)),
      _t(branchOf(p)),
      _t(FamilyNameRules.isChild(p) ? 'Child' : 'Adult'),
      _t(p['gender']),
      _t(p['age']),
      _t(p['cnic']),
      _t(p['guardianCnic']),
      _t(p['phone']),
      _t(categoryOf(p)),
      _t(reg == null ? '' : GmwfDates.dmy(reg)),
      _t(PatientWho.registeredBy(p)),
      xl.IntCellValue(v.count),
      _t(v.last == null ? '' : GmwfDates.dmy(v.last!)),
      _t(v.lastDoctor),
      _t(v.lastDiagnosis),
      xl.IntCellValue(insights.familyOf(p)?.size ?? 0),
      _t(insights.problemsOf(p).map((x) => x.label).join('; ')),
      _t(PatientAllergies.of(p).map((a) => a.label).join('; ')),
      _t(PatientAllergies.of(p, kind: HealthKind.illness).map((a) => a.label).join('; ')),
    ]);
  }
  await _saveExcel(context, excel, 'GMWF_Patients_${DateFormat('yyyyMMdd').format(DateTime.now())}.xlsx');
}

/// One patient's visits on this PC.
Future<void> exportVisitsExcel(BuildContext context, Map<String, dynamic> p, PatientVisitSummary s) async {
  final excel = xl.Excel.createExcel();
  excel.rename('Sheet1', 'Visits');
  final sheet = excel['Visits'];
  sheet.appendRow([_t('Patient'), _t(FamilyNameRules.nameOf(p)), _t(_id(p))]);
  sheet.appendRow([_t('CNIC'), _t(PatientRecordRules.dashedCnic(p['cnic'] ?? p['guardianCnic']))]);
  sheet.appendRow(<xl.CellValue?>[]);
  sheet.appendRow([for (final h in const ['Date', 'Token', 'Doctor', 'Diagnosis', 'Complaint', 'Medicines', 'Branch / camp', 'Token by']) _t(h)]);
  for (final v in s.visits) {
    sheet.appendRow([
      _t(v.at == null ? '' : GmwfDates.dmy(v.at!)),
      _t(v.serial),
      _t(v.doctor),
      _t(v.diagnosis),
      _t(v.complaint),
      _t(v.medicines.join('\n')),
      _t(v.camp.isNotEmpty ? v.camp : v.branch),
      _t(v.tokenBy),
    ]);
  }
  final safe = FamilyNameRules.nameKey(FamilyNameRules.nameOf(p));
  await _saveExcel(context, excel, 'GMWF_Visits_${safe.isEmpty ? 'patient' : safe}_${DateFormat('yyyyMMdd').format(DateTime.now())}.xlsx');
}
