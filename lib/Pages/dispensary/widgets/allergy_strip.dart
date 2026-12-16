// lib/pages/dispensary/widgets/allergy_strip.dart
//
// The patient's allergies and long-term illnesses (user, 2026-12-16). Written by doctors only,
// never required; not shown to reception or the dispensing desk (PatientAllergies.canSee). One
// set of widgets for the visit history, Edit Prescription and the Patients screen:
//   AllergyStrip            – the lines under the patient ("Allergic to …", "Long-term illness …"
//                             each with Add / edit)
//   AllergyMedTag           – red line under a medicine that matches an allergy
//   confirmAllergyMedicines – asked at Save / Update when a medicine matches
// Rules: lib/services/patient_allergies.dart.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;
import 'package:hive/hive.dart';

import '../../../services/family_tree.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/master_proforma_service.dart';
import '../../../services/patient_allergies.dart';
import '../../../utils/debounced_box_listenable.dart';
import '../../../utils/quiet_log.dart';
import '../../../widgets/gmwf_dialog.dart';
import '../../../widgets/gmwf_notify.dart';

/// Redraws when a patient record changes (an allergy added here or on another desk).
Widget patientsLive(Widget Function(BuildContext) build) {
  if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return Builder(builder: build);
  return ListenableBuilder(
    listenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.patientsBox)),
    builder: (context, _) => build(context),
  );
}

class AllergyStrip extends StatelessWidget {
  const AllergyStrip({
    super.key,
    required this.token,
    this.margin = EdgeInsets.zero,
  });

  /// The token (or patient) shown on the screen: needs `patientId` and the name.
  final Map? token;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) => patientsLive((context) {
        if (!PatientAllergies.canSee) return const SizedBox.shrink();
        final v = PatientAllergies.forToken(token);
        final editable = PatientAllergies.isDoctor && v.canAdd;
        return Padding(
          padding: margin,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _line(context, v, HealthKind.allergy, editable),
            if (v.illnesses.isNotEmpty || v.immuneTo(HealthKind.illness).isNotEmpty || editable) ...[
              const SizedBox(height: 6),
              _line(context, v, HealthKind.illness, editable),
            ],
          ]),
        );
      });

  Widget _line(BuildContext context, PatientAllergyView v, HealthKind kind, bool editable) {
    final c = context.comfort;
    final list = v.of(kind);
    final any = list.isNotEmpty;
    final immune = v.immuneTo(kind);
    final allergy = kind == HealthKind.allergy;
    final tone = allergy ? c.danger : c.warning;
    final text = switch (v.state) {
      AllergyRecordState.ok => allergy ? 'Allergies: none written down' : 'Long-term illness: none written down',
      AllergyRecordState.noRecord => "Allergies not known: this patient's record is not on this PC yet",
      AllergyRecordState.otherPerson =>
        'Allergies not shown: the record has another name. Ask reception to fix the family.',
      AllergyRecordState.removed =>
        'This patient was deleted from the patient list. Ask reception to register them again.',
    };
    return Container(
      width: double.infinity,
      padding: EdgeInsetsDirectional.fromSTEB(10, editable ? 3 : 8, 5, editable ? 3 : 8),
      decoration: BoxDecoration(
        color: any ? tone.withValues(alpha: 0.08) : c.surfaceSunken,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: any ? tone.withValues(alpha: 0.5) : c.border),
      ),
      child: Row(children: [
        Icon(any ? GIcons.warning : GIcons.shield, size: 16, color: any ? tone : c.textMuted),
        const SizedBox(width: 8),
        Expanded(
          child: any || immune.isNotEmpty
              ? Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(any ? (allergy ? 'Allergic to' : 'Long-term illness') : text,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: any ? FontWeight.w800 : FontWeight.w500,
                            color: any ? tone : c.textSecondary)),
                    for (final a in [...list, ...immune]) HealthChip(a),
                  ],
                )
              : Text(
                  !allergy && v.state == AllergyRecordState.noRecord ? 'Long-term illness: not known yet' : text,
                  style: TextStyle(fontSize: 12, color: c.textSecondary)),
        ),
        if (editable) ...[
          const SizedBox(width: 6),
          TextButton.icon(
            onPressed: () => showHealthDialog(context, token!, kind),
            icon: Icon(any ? GIcons.edit : GIcons.add, size: 16),
            label: Text(any ? 'Add / edit' : (allergy ? 'Add allergy' : 'Add illness')),
            style: TextButton.styleFrom(
              foregroundColor: any ? tone : c.brandStrong,
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ]),
    );
  }
}

/// One allergy (red, filled) or long-term illness (amber); green = immune.
class HealthChip extends StatelessWidget {
  const HealthChip(this.entry, {super.key});
  final PatientAllergy entry;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final allergy = entry.kind == HealthKind.allergy;
    if (entry.immune) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: c.successBg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.success.withValues(alpha: 0.5)),
        ),
        child: Text('Immune: ${entry.name}',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.success)),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: allergy ? c.danger : c.warningBg,
        borderRadius: BorderRadius.circular(6),
        border: allergy ? null : Border.all(color: c.warning.withValues(alpha: 0.6)),
      ),
      child: Text(entry.label,
          style: TextStyle(
              fontSize: 12, fontWeight: FontWeight.w700, color: allergy ? c.onBrand : c.textPrimary)),
    );
  }
}

/// Under a medicine that matches one of the patient's allergies.
class AllergyMedTag extends StatelessWidget {
  const AllergyMedTag({super.key, required this.token, required this.medicine});

  final Map? token;
  final Map medicine;

  @override
  Widget build(BuildContext context) => patientsLive((context) {
        final hit = PatientAllergies.hitFor(medicine, PatientAllergies.forToken(token).list);
        if (hit == null) return const SizedBox.shrink();
        final c = context.comfort;
        return Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(children: [
            Icon(GIcons.warning, size: 13, color: c.danger),
            const SizedBox(width: 4),
            Expanded(
              child: Text(hit.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: c.danger)),
            ),
          ]),
        );
      });
}

/// True when the prescription may be saved: nothing matches, or the doctor says so.
Future<bool> confirmAllergyMedicines(BuildContext context, Map? token, List medicines) async {
  final hits = PatientAllergies.hits(medicines, PatientAllergies.forToken(token).list);
  if (hits.isEmpty) return true;
  return confirmGmwf(
    context,
    title: 'The patient is allergic',
    message: '${[for (final h in hits) '${h.medicine}: ${h.text}'].join('\n')}\n\nGive it anyway?',
    confirmLabel: 'Give it anyway',
    cancelLabel: 'Go back',
    danger: true,
  );
}

/// [open] = the entry whose "who has it" list is open at the start.
Future<void> showHealthDialog(BuildContext context, Map token, HealthKind kind, {String? open}) => showDialog<void>(
      context: context,
      builder: (_) => _HealthDialog(token: Map.of(token), kind: kind, open: open),
    );

/// Allergies and long-term illnesses of one patient, and who else in the family has them.
class _HealthDialog extends StatefulWidget {
  const _HealthDialog({required this.token, required this.kind, this.open});
  final Map token;
  final HealthKind kind;
  final String? open;

  @override
  State<_HealthDialog> createState() => _HealthDialogState();
}

enum _Who { patient, family, some }

class _HealthDialogState extends State<_HealthDialog> {
  final _name = TextEditingController();
  final _note = TextEditingController();
  final _nameFocus = FocusNode();
  late HealthKind _kind = widget.kind;
  bool _busy = false;

  /// New entry: who it is for, and the choice per person (FamilyPerson.key).
  _Who _who = _Who.patient;
  final Map<String, HealthState> _new = {};

  /// The entry being changed, its choice and note per person.
  late String? _open = widget.open;
  final Map<String, HealthState> _edit = {};
  final Map<String, TextEditingController> _notes = {};

  bool get _allergy => _kind == HealthKind.allergy;

  static const _illnesses = [
    'Diabetes', 'High blood pressure', 'Asthma', 'Heart disease', 'TB', 'Hepatitis B', 'Hepatitis C', //
    'Kidney disease', 'Epilepsy', 'Thyroid', 'Thalassemia', 'Arthritis',
  ];
  static const _illnessNotes = ['Takes medicine daily', 'Since childhood', 'Treated before'];

  static const _common = ['Penicillin', 'Sulfa medicines', 'Aspirin', 'Brufen', 'Panadol', 'Eggs', 'Dust', 'Latex'];
  static const _reactions = ['Rash', 'Itching', 'Swelling', 'Breathing trouble', 'Vomiting'];

  late final List<String> _medicines = () {
    try {
      final names = <String>{
        for (final m in MasterProformaService.getAllProformaItems()) (m['name'] ?? '').toString().trim(),
      }..remove('');
      return names.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    } catch (e, st) {
      logQuiet(e, st, 'allergy_strip#medicines');
      return <String>[];
    }
  }();

  /// The family; null when this patient stands alone.
  FamilyTree? get _family {
    final f = FamilyTree.of(widget.token);
    return f?.personOf(widget.token) == null ? null : f;
  }

  Map _tokenOf(FamilyPerson p, FamilyPerson? me) =>
      identical(p, me) ? widget.token : {...p.record, 'patientId': p.id};

  String get _patientId => PatientAllergies.forToken(widget.token).patientId;

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    _nameFocus.dispose();
    for (final n in _notes.values) {
      n.dispose();
    }
    super.dispose();
  }

  List<String> get _suggestions {
    final q = _name.text.trim().toLowerCase();
    if (!_allergy) return [for (final n in _illnesses) if (n.toLowerCase().contains(q) && n.toLowerCase() != q) n];
    if (q.isEmpty) return _common;
    return [
      for (final n in {..._common, ..._medicines})
        if (n.toLowerCase().contains(q) && n.toLowerCase() != q) n,
    ].take(8).toList();
  }

  // ── Saving ─────────────────────────────────────────────────────────────────

  /// Runs [save] with the buttons off; says who could not be saved.
  Future<bool> _run(Future<List<String>> Function() save) async {
    if (_busy) return false;
    setState(() => _busy = true);
    var failed = <String>[];
    try {
      failed = await save();
    } catch (e, st) {
      logQuiet(e, st, 'allergy_strip#save');
      failed = ['this patient'];
    }
    if (!mounted) return false;
    setState(() => _busy = false);
    if (failed.isNotEmpty) {
      GmwfNotify.failed(context, 'Not saved for ${failed.join(', ')}',
          why: 'The record could not be changed on this PC.');
    }
    return failed.isEmpty;
  }

  Future<void> _add() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    final f = _family;
    final me = f?.personOf(widget.token);
    final ok = await _run(() async {
      if (f == null || _who == _Who.patient) {
        final done = await PatientAllergies.add(_patientId, name, note: _note.text, kind: _kind, token: widget.token);
        return [if (!done) 'this patient'];
      }
      final key = PatientAllergies.entryKey(name, _kind);
      final failed = <String>[];
      for (final p in f.everyone) {
        final s = _new[p.key] ?? HealthState.unknown;
        // "Not known" on a new entry changes nobody.
        if (s == HealthState.unknown) continue;
        final note = _note.text.trim().isEmpty ? _stored(p, key).$2 : _note.text;
        if (!await PatientAllergies.setState(p.id, name, s, note: note, kind: _kind, token: _tokenOf(p, me))) {
          failed.add(p.name);
        }
      }
      return failed;
    });
    if (!ok || !mounted) return;
    setState(() {
      _name.clear();
      _note.clear();
      _who = _Who.patient;
      _new.clear();
    });
    _nameFocus.requestFocus();
  }

  void _pickWho(_Who w, FamilyTree f) => setState(() {
        _who = w;
        final me = f.personOf(widget.token);
        _new
          ..clear()
          ..addAll({
            for (final p in f.everyone)
              p.key: w == _Who.family || identical(p, me) ? HealthState.has : HealthState.unknown,
          });
      });

  void _close() {
    _open = null;
    _edit.clear();
  }

  /// What is stored now for [p]: the state and the note.
  (HealthState, String) _stored(FamilyPerson p, String key) {
    for (final a in PatientAllergies.of(p.record, kind: _kind)) {
      if (a.key == key) return (HealthState.has, a.note);
    }
    final immune = PatientAllergies.of(p.record, kind: _kind, immune: true).any((a) => a.key == key);
    return (immune ? HealthState.immune : HealthState.unknown, '');
  }

  Future<void> _saveEdit(FamilyHealthItem item, FamilyTree f) async {
    final me = f.personOf(widget.token);
    final ok = await _run(() async {
      final failed = <String>[];
      for (final p in f.everyone) {
        final (was, wasNote) = _stored(p, item.key);
        final now = _edit[p.key] ?? was;
        final note = now == HealthState.has ? (_notes[p.key]?.text.trim() ?? wasNote) : '';
        if (now == was && note == wasNote) continue;
        if (!await PatientAllergies.setState(p.id, item.name, now,
            note: note, kind: _kind, key: item.key, token: _tokenOf(p, me))) {
          failed.add(p.name);
        }
      }
      return failed;
    });
    if (ok && mounted) setState(_close);
  }

  Future<void> _remove(PatientAllergy a) async {
    final ok = await confirmGmwf(
      context,
      title: 'Take off ${a.name}?',
      message: _allergy
          ? 'The desks will no longer warn about ${a.name} for this patient.'
          : 'The desks will no longer show ${a.name} for this patient.',
      confirmLabel: 'Take off',
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(() async => [if (!await PatientAllergies.remove(_patientId, a, token: widget.token)) 'this patient']);
  }

  // ── Pieces ─────────────────────────────────────────────────────────────────

  Widget _heading(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: context.comfort.textSecondary)),
      );

  Widget _pick(String t, VoidCallback onTap) => ActionChip(
        label: Text(t, style: const TextStyle(fontSize: 12)),
        visualDensity: VisualDensity.compact,
        onPressed: onTap,
      );

  Widget _choice(String label, bool on, VoidCallback onTap, {Color? tone}) {
    final c = context.comfort;
    final t = tone ?? c.brandStrong;
    return ChoiceChip(
      label: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: on ? t : c.textSecondary)),
      selected: on,
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      backgroundColor: c.surface,
      selectedColor: t.withValues(alpha: 0.14),
      side: BorderSide(color: on ? t : c.border),
      onSelected: _busy ? null : (_) => onTap(),
    );
  }

  /// Everybody in the family with Has it / Immune / Not known.
  Widget _people(
      FamilyTree f, HealthState Function(FamilyPerson) stateOf, void Function(FamilyPerson, HealthState) set,
      {bool notes = false}) {
    final c = context.comfort;
    final me = f.personOf(widget.token);
    Color toneOf(HealthState s) => switch (s) {
          HealthState.has => _allergy ? c.danger : c.warning,
          HealthState.immune => c.success,
          HealthState.unknown => c.textSecondary,
        };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final p in f.everyone)
        Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: p.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    TextSpan(
                        text: '  ${identical(p, me) ? 'this patient' : f.relationTo(me, p)}'
                            '${p.age == null ? '' : ' · ${p.age} yrs'}',
                        style: TextStyle(fontSize: 11.5, color: c.textSecondary)),
                  ]),
                  style: TextStyle(fontSize: 13, color: c.textPrimary),
                ),
                Wrap(spacing: 4, children: [
                  for (final s in HealthState.values)
                    _choice(s.label, stateOf(p) == s, () => set(p, s), tone: toneOf(s)),
                ]),
              ],
            ),
            if (notes && stateOf(p) == HealthState.has)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 4),
                child: TextField(
                  controller: _notes[p.key],
                  maxLength: 60,
                  style: const TextStyle(fontSize: 12.5),
                  decoration: InputDecoration(
                      isDense: true,
                      hintText: _allergy ? 'What happens to ${p.name} (optional)' : 'Note for ${p.name} (optional)',
                      counterText: '',
                      border: const OutlineInputBorder()),
                ),
              ),
          ]),
        ),
    ]);
  }

  Widget _editor(FamilyHealthItem item, FamilyTree f) {
    for (final p in f.everyone) {
      if (_edit.containsKey(p.key)) continue;
      final (state, note) = _stored(p, item.key);
      _edit[p.key] = state;
      (_notes[p.key] ??= TextEditingController()).text = note;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _immuneHint(),
        _people(f, (p) => _edit[p.key]!, (p, s) => setState(() => _edit[p.key] = s), notes: true),
        const SizedBox(height: 4),
        Wrap(alignment: WrapAlignment.end, spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                      for (final p in f.everyone) {
                        _edit[p.key] = HealthState.has;
                      }
                    }),
            child: const Text('Whole family has it'),
          ),
          TextButton(
            onPressed: _busy ? null : () => setState(_close),
            style: TextButton.styleFrom(foregroundColor: context.comfort.textSecondary),
            child: const Text('Cancel'),
          ),
          GmwfPrimaryButton(label: 'Save', busy: _busy, onPressed: () => _saveEdit(item, f)),
        ]),
      ]),
    );
  }

  Widget _immuneHint() => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text('Immune = checked, does not have it.',
            style: TextStyle(fontSize: 11.5, color: context.comfort.textSecondary)),
      );

  /// One allergy / illness: name, who has it, and its buttons.
  Widget _item(String name, {PatientAllergy? mine, FamilyHealthItem? item, FamilyTree? f}) {
    final c = context.comfort;
    final open = item != null && _open == item.key;
    final who = item == null ? '' : f!.whoHas(item, f.personOf(widget.token));
    return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(mine?.label ?? name,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: mine == null ? c.textPrimary : (_allergy ? c.danger : c.warning))),
            if (who.isNotEmpty)
              Text('${who[0].toUpperCase()}${who.substring(1)}',
                  style: TextStyle(fontSize: 12, color: c.textSecondary)),
            if (mine != null && _when(mine).isNotEmpty)
              Text(_when(mine), style: TextStyle(fontSize: 11.5, color: c.textMuted)),
          ]),
        ),
        if (item != null && !open)
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                      _close();
                      _open = item.key;
                    }),
            child: const Text('Change'),
          ),
        if (mine != null && !open)
          TextButton(
            onPressed: _busy ? null : () => _remove(mine),
            style: TextButton.styleFrom(foregroundColor: c.textSecondary),
            child: const Text('Take off'),
          ),
      ]),
      if (open) _editor(item, f!),
    ]));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final own = PatientAllergies.forToken(widget.token).of(_kind);
    final f = _family;
    final items = f?.health(_kind) ?? const <FamilyHealthItem>[];
    final who = (widget.token['patientName'] ?? widget.token['name'] ?? '').toString().trim();
    PatientAllergy? mine(String key) => own.where((a) => a.key == key).firstOrNull;
    // This patient's own first, then what only the others have.
    final sorted = [...items.where((i) => mine(i.key) != null), ...items.where((i) => mine(i.key) == null)];

    return GmwfDialog(
      icon: GIcons.warning,
      tone: _allergy ? c.danger : c.warning,
      title: _allergy ? 'Allergies' : 'Long-term illnesses',
      subtitle: who.isEmpty ? null : who,
      maxWidth: 560,
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
        GmwfPrimaryButton(
          label: _allergy ? 'Add allergy' : 'Add illness',
          busy: _busy,
          onPressed: _name.text.trim().isEmpty ? null : _add,
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(spacing: 6, children: [
            for (final k in HealthKind.values)
              _choice(k == HealthKind.allergy ? 'Allergy' : 'Long-term illness', _kind == k, () {
                if (_kind == k) return;
                setState(() {
                  _kind = k;
                  _close();
                });
              }),
          ]),
          const SizedBox(height: 10),
          if (f == null ? own.isEmpty : items.isEmpty)
            Text('None written down yet.', style: TextStyle(fontSize: 13, color: c.textSecondary))
          else if (f == null)
            for (final a in own) _item(a.name, mine: a)
          else
            for (final i in sorted) _item(i.name, mine: mine(i.key), item: i, f: f),
          const Divider(height: 28),
          _heading(_allergy ? 'Allergic to (medicine, food or anything else)' : 'Illness'),
          TextField(
            controller: _name,
            focusNode: _nameFocus,
            autofocus: widget.open == null,
            maxLength: 60,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(hintText: 'Type a name', counterText: '', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final s in _suggestions)
              _pick(
                s,
                () => setState(() {
                  _name.text = s;
                  _name.selection = TextSelection.collapsed(offset: s.length);
                }),
              ),
          ]),
          if (f != null) ...[
            const SizedBox(height: 16),
            _heading('Who has it'),
            Wrap(spacing: 6, runSpacing: 6, children: [
              _choice('Only this patient', _who == _Who.patient, () => _pickWho(_Who.patient, f)),
              _choice('Whole family', _who == _Who.family, () => _pickWho(_Who.family, f)),
              _choice('Choose people', _who == _Who.some, () => _pickWho(_Who.some, f)),
            ]),
            if (_who != _Who.patient) ...[
              const SizedBox(height: 8),
              _immuneHint(),
              _people(f, (p) => _new[p.key] ?? HealthState.unknown, (p, s) => setState(() => _new[p.key] = s)),
            ],
          ],
          const SizedBox(height: 16),
          _heading(_allergy ? 'What happens (optional)' : 'Note (optional)'),
          TextField(
            controller: _note,
            maxLength: 60,
            onSubmitted: (_) => _add(),
            decoration: InputDecoration(
                hintText: _allergy ? 'For example: rash' : 'For example: takes medicine daily',
                counterText: '',
                border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final r in _allergy ? _reactions : _illnessNotes) _pick(r, () => setState(() => _note.text = r)),
          ]),
        ],
      ),
    );
  }

  static String _when(PatientAllergy a) {
    final d = a.at?.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return [
      if (a.by.isNotEmpty) 'Added by ${a.by}',
      if (d != null) '${two(d.day)}-${two(d.month)}-${d.year}',
    ].join(' · ');
  }
}
