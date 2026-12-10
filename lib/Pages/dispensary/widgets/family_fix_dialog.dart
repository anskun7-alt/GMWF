// lib/pages/dispensary/widgets/family_fix_dialog.dart
//
// "Fix family" window (user, 2026-12-09). Opened from the token screen for the selected
// patient's CNIC: lists everyone stored on that CNIC, says what looks wrong, and lets the
// receptionist decide who holds the CNIC, who is a child, names / dates of birth / ages /
// genders, who is removed from the family, and add the CNIC holder when there is none.
// Sends ONE `family_fix` request; nothing changes until it is approved (FamilyFix.apply).

import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../../services/family_fix.dart';
import '../../../services/family_name_rules.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/patient_record_rules.dart';
import '../../../widgets/gmwf_dialog.dart';
import '../../../widgets/gmwf_pickers.dart';
import '../../../widgets/gmwf_select.dart';

/// Whether the family of [cnic] has something to fix (for highlighting the button).
List<String> familyFixProblems(String cnic) {
  if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return const [];
  return FamilyFix.problems(FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, cnic));
}

/// Opens the window. Returns true when a request was sent.
Future<bool> showFamilyFixDialog(BuildContext context, {required String cnic, required String branchId}) async {
  final sent = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _FamilyFixDialog(cnic: cnic, branchId: branchId),
  );
  return sent == true;
}

class _Row {
  _Row(this.member, {this.storedAge, this.isOldKey = false})
      : nameCtrl = TextEditingController(text: member.name),
        ageCtrl = TextEditingController(text: member.age == null || member.age == 0 ? '' : '${member.age}');

  final FamilyFixMember member;
  final TextEditingController nameCtrl;
  final TextEditingController ageCtrl;
  final int? storedAge;
  final bool isOldKey;

  void dispose() {
    nameCtrl.dispose();
    ageCtrl.dispose();
  }
}

class _FamilyFixDialog extends StatefulWidget {
  const _FamilyFixDialog({required this.cnic, required this.branchId});

  final String cnic;
  final String branchId;

  @override
  State<_FamilyFixDialog> createState() => _FamilyFixDialogState();
}

class _FamilyFixDialogState extends State<_FamilyFixDialog> {
  final _rows = <_Row>[];
  final _reason = TextEditingController();
  final _originals = <String, Map<String, dynamic>>{};
  List<String> _problems = const [];
  String? _error;
  bool _busy = false;

  String get _dashed => PatientRecordRules.dashedCnic(widget.cnic);

  @override
  void initState() {
    super.initState();
    final members = Hive.isBoxOpen(LocalStorageService.patientsBox)
        ? FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, widget.cnic)
        : <String, Map<String, dynamic>>{};
    _problems = FamilyFix.problems(members);
    // The CNIC holder first, then children oldest first.
    final entries = members.entries.toList()
      ..sort((a, b) {
        final ca = FamilyNameRules.isChild(a.value), cb = FamilyNameRules.isChild(b.value);
        if (ca != cb) return ca ? 1 : -1;
        return FamilyNameRules.ageInYears(b.value).compareTo(FamilyNameRules.ageInYears(a.value));
      });
    var holderPicked = false;
    for (final e in entries) {
      final p = e.value;
      _originals[e.key] = Map<String, dynamic>.from(p)..remove(FamilyFix.aliasField);
      final age = FamilyNameRules.ageInYears(p);
      final isAdult = !FamilyNameRules.isChild(p);
      // Pre-pick the holder only when exactly one adult aged 18+ is stored.
      final adults = members.values.where((m) => !FamilyNameRules.isChild(m)).toList();
      final pick = !holderPicked && isAdult && adults.length == 1 && (age == 0 || age >= 18);
      if (pick) holderPicked = true;
      final gender = (p['gender'] ?? p['patientGender'] ?? '').toString();
      _rows.add(_Row(
        FamilyFixMember(
          recordKey: e.key,
          isHolder: pick,
          name: FamilyNameRules.nameOf(p),
          gender: gender.toLowerCase().startsWith('f') ? 'Female' : (gender.toLowerCase().startsWith('m') ? 'Male' : ''),
          dob: DateTime.tryParse((p['dob'] ?? p['dateOfBirth'] ?? '').toString()),
          age: age > 0 ? age : null,
          phone: (p['phone'] ?? '').toString(),
          originalName: FamilyNameRules.nameOf(p),
          aliasKeys: [for (final a in (p[FamilyFix.aliasField] as List? ?? const [])) a.toString()],
        ),
        storedAge: age > 0 ? age : null,
        isOldKey: !e.key.contains('_child_') && e.key.replaceAll(RegExp(r'\D'), '').length != 13,
      ));
    }
    if (!_rows.any((r) => r.member.isHolder) && !_rows.any((r) => !FamilyNameRules.isChild(_originals[r.member.recordKey] ?? const {}))) {
      // No adult stored at all: offer an empty CNIC-holder row to fill in.
      _addPerson(holder: true, notify: false);
    }
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    _reason.dispose();
    super.dispose();
  }

  void _addPerson({bool holder = false, bool notify = true}) {
    final row = _Row(FamilyFixMember(action: FamilyFixAction.add, isHolder: holder));
    if (holder) {
      for (final r in _rows) {
        r.member.isHolder = false;
      }
    }
    _rows.add(row);
    if (notify) setState(() {});
  }

  void _setHolder(_Row row) {
    setState(() {
      for (final r in _rows) {
        r.member.isHolder = identical(r, row);
      }
    });
  }

  List<FamilyFixMember> _collect() {
    for (final r in _rows) {
      r.member.name = r.nameCtrl.text.trim();
      final a = int.tryParse(r.ageCtrl.text.trim());
      r.member.age = (a != null && a > 0 && a < 121) ? a : null;
    }
    return [
      for (final r in _rows)
        if (!(r.member.action == FamilyFixAction.add && r.member.name.isEmpty)) r.member,
    ];
  }

  Future<void> _send() async {
    final members = _collect();
    final err = FamilyFix.check(widget.cnic, members, reason: _reason.text);
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await FamilyFix.sendRequest(
        cnic: widget.cnic,
        branchId: widget.branchId,
        members: members,
        reason: _reason.text,
        originals: _originals,
      );
      if (!mounted) return;
      AppToast.show(
        message: 'Family fix sent for approval. Nothing changes until it is approved.',
        kind: GToastKind.success,
      );
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is StateError ? e.message : '$e';
      });
    }
  }

  Future<void> _pickDob(_Row row) async {
    final now = DateTime.now();
    final picked = await showGmwfDatePicker(
      context: context,
      initialDate: row.member.dob ?? DateTime(now.year - (row.member.age ?? 20), 1, 1),
      firstDate: DateTime(now.year - 120),
      lastDate: now,
      helpText: 'Date of birth',
    );
    if (picked == null) return;
    setState(() {
      row.member.dob = picked;
      var a = now.year - picked.year;
      if (now.month < picked.month || (now.month == picked.month && now.day < picked.day)) a--;
      row.ageCtrl.text = a > 0 ? '$a' : '';
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return GmwfDialog(
      icon: GIcons.guardian,
      title: 'Fix family',
      subtitle: 'CNIC $_dashed · nothing changes until it is approved',
      maxWidth: 860,
      maxHeight: 760,
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: 'Send for approval',
          icon: GIcons.send,
          busy: _busy,
          busyLabel: 'Sending…',
          onPressed: _busy ? null : _send,
        ),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_problems.isNotEmpty)
          _note(c, c.warning, GIcons.warning, 'What looks wrong', _problems),
        if (_problems.isEmpty)
          _note(c, c.info, GIcons.info, 'How to use', const [
            'Pick who holds this CNIC (the adult). Everyone else is a child of that adult.',
            'Correct names, date of birth or age, and gender. Tick "Remove" for a person who is not part of this family or is entered twice.',
          ]),
        const SizedBox(height: Gsp.sp3),
        for (final r in _rows) _personCard(c, r),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: _busy ? null : () => _addPerson(holder: !_rows.any((r) => r.member.isHolder && r.member.action != FamilyFixAction.remove)),
            icon: const Icon(GIcons.add, size: 18),
            label: Text(_rows.any((r) => r.member.isHolder && r.member.action != FamilyFixAction.remove) ? 'Add a child' : 'Add the CNIC holder'),
          ),
        ),
        const SizedBox(height: Gsp.sp2),
        TextField(
          controller: _reason,
          maxLines: 2,
          decoration: const InputDecoration(
            labelText: 'Reason (required)',
            hintText: 'e.g. checked the CNIC with the family at the desk',
            border: OutlineInputBorder(),
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: Gsp.sp2),
          _note(c, c.danger, GIcons.error, 'Cannot send yet', [_error!]),
        ],
      ]),
    );
  }

  Widget _note(GComfortColors c, Color tone, IconData icon, String title, List<String> lines) => Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tone.withValues(alpha: 0.35)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: tone),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GText.body2Bold(c.textPrimary)),
              for (final l in lines) Text('• $l', style: GText.caption(c.textSecondary)),
            ]),
          ),
        ]),
      );

  Widget _personCard(GComfortColors c, _Row r) {
    final m = r.member;
    final removed = m.action == FamilyFixAction.remove;
    final added = m.action == FamilyFixAction.add;
    final role = removed ? 'Removed from the family' : (m.isHolder ? 'CNIC holder (adult)' : 'Child of the CNIC holder');
    final tone = removed ? c.danger : (m.isHolder ? c.brand : c.textSecondary);
    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp2),
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: removed ? c.danger.withValues(alpha: 0.05) : c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: m.isHolder && !removed ? c.brand : c.border, width: m.isHolder && !removed ? 1.6 : 1),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          ChoiceChip(
            label: const Text('Holds the CNIC'),
            selected: m.isHolder && !removed,
            avatar: Icon(GIcons.guardian, size: 16, color: m.isHolder && !removed ? c.onBrand : c.brand),
            selectedColor: c.brand,
            labelStyle: GText.caption(m.isHolder && !removed ? c.onBrand : c.brand),
            onSelected: removed || _busy ? null : (_) => _setHolder(r),
          ),
          const SizedBox(width: Gsp.sp2),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(added ? 'New person' : (m.originalName.isEmpty ? 'No name saved' : m.originalName), style: GText.body2Bold(c.textPrimary)),
              Text(
                [
                  role,
                  if (r.storedAge != null) 'saved age ${r.storedAge}',
                  if (r.isOldKey) 'saved under an old token number',
                  if (m.aliasKeys.isNotEmpty) 'stored ${m.aliasKeys.length + 1} times',
                ].join(' · '),
                style: GText.caption(tone),
              ),
            ]),
          ),
          if (!added)
            FilterChip(
              label: const Text('Remove'),
              selected: removed,
              avatar: Icon(GIcons.delete, size: 16, color: removed ? c.onBrand : c.danger),
              selectedColor: c.danger,
              labelStyle: GText.caption(removed ? c.onBrand : c.danger),
              onSelected: _busy
                  ? null
                  : (v) => setState(() {
                        m.action = v ? FamilyFixAction.remove : FamilyFixAction.keep;
                        if (v) m.isHolder = false;
                      }),
            )
          else
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _rows.remove(r);
                        r.dispose();
                      }),
              icon: const Icon(GIcons.close, size: 16),
              label: const Text('Drop'),
            ),
        ]),
        if (!removed) ...[
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 240,
              child: TextField(
                controller: r.nameCtrl,
                enabled: !_busy,
                decoration: const InputDecoration(labelText: 'Name', isDense: true, border: OutlineInputBorder()),
              ),
            ),
            SizedBox(
              width: 150,
              child: GmwfSelect<String>(
                label: 'Gender',
                value: m.gender.isEmpty ? '' : m.gender,
                height: 40,
                items: const [
                  GmwfSelectItem('', 'Not set'),
                  GmwfSelectItem('Male', 'Male'),
                  GmwfSelectItem('Female', 'Female'),
                ],
                onChanged: (v) => setState(() => m.gender = v),
              ),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _pickDob(r),
              icon: const Icon(GIcons.calendar, size: 16),
              label: Text(m.dob == null ? 'Date of birth' : 'Born ${DateFormat('dd-MM-yyyy').format(m.dob!)}'),
            ),
            SizedBox(
              width: 90,
              child: TextField(
                controller: r.ageCtrl,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Age', isDense: true, border: OutlineInputBorder()),
              ),
            ),
          ]),
        ],
      ]),
    );
  }
}
