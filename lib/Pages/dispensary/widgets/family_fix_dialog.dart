// lib/pages/dispensary/widgets/family_fix_dialog.dart
//
// "Fix family" window (user, 2026-12-09; redesigned 2026-12-11: "needs better design and
// visuals" + "needs to know about the other patients as well"). Opened from the token
// screen for the selected patient's CNIC:
//   • a family tree at the top that follows every choice (who holds the CNIC, children,
//     removed);
//   • one card per person stored on the CNIC: role switch (Holds the CNIC / Child), visits
//     on this PC and the last one, what is odd about the record, name / gender / born / age;
//   • "Change CNIC" (2026-12-16): the new number, which children move, stay or go to the
//     spouse, and what to do when the number is already used;
//   • "Others linked to this CNIC": names on this PC's tokens with no record (one tap adds
//     them), deleted records (restored from Patients), and records under another CNIC with a
//     member's phone (possible double entry; Patients › Merge).
// Sends ONE `family_fix` request; nothing changes until it is approved (FamilyFix.apply).

import 'package:flutter/material.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast, GToastKind;
import 'package:hive_flutter/hive_flutter.dart';
import 'package:intl/intl.dart';

import '../../../services/family_fix.dart';
import '../../../services/family_name_rules.dart';
import '../../../services/family_related.dart';
import '../../../services/family_spouse.dart';
import '../../../services/spouse_child_match.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/patient_record_rules.dart';
import '../../../widgets/gmwf_dialog.dart';
import '../../../widgets/gmwf_pickers.dart';
import 'package:flutter/services.dart';
import '../../../utils/formatters.dart';
import '../../../widgets/gmwf_select.dart';

/// Whether the family of [cnic] has something to fix (for highlighting the button).
List<String> familyFixProblems(String cnic) {
  if (!Hive.isBoxOpen(LocalStorageService.patientsBox)) return const [];
  return FamilyFix.problems(FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, cnic));
}

/// Opens the window. Returns true when a request was sent.
Future<bool> showFamilyFixDialog(BuildContext context,
    {required String cnic,
    required String branchId,
    List<Map<String, dynamic>> seed = const [],
    bool changeCnic = false}) async {
  final sent = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => FamilyFixDialog(cnic: cnic, branchId: branchId, seed: seed, changeCnic: changeCnic),
  );
  return sent == true;
}

/// The family CNIC (digits) of [patient] when it is changed only in Fix family, '' when an edit
/// window may take one itself: the patient has none yet, or is not on this PC.
String cnicLockedInEdit(Map patient) {
  final p = Map<String, dynamic>.from(patient.map((k, v) => MapEntry(k.toString(), v)));
  final fam = FamilyFix.familyOf(p, p['patientId'] ?? p['id']);
  if (fam.length != 13 || !Hive.isBoxOpen(LocalStorageService.patientsBox)) return '';
  return FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, fam).isEmpty ? '' : fam;
}

/// Under the read-only CNIC of every edit window (user, 2026-12-16: "all from the same place").
/// [onPressed] closes that window and opens Fix family with `changeCnic: true`.
class ChangeCnicButton extends StatelessWidget {
  const ChangeCnicButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton.icon(
            onPressed: onPressed,
            icon: const Icon(Icons.badge_outlined, size: 18),
            label: const Text('Change CNIC (family and spouse too)'),
          ),
          Text('Opens Fix family. Save other changes here first.',
              style: GText.caption(context.comfort.textSecondary)),
        ]),
      );
}

String _dmy(DateTime d) => DateFormat('dd-MM-yyyy').format(d);

String _initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  final a = parts.first.characters.first;
  final b = parts.length > 1 ? parts.last.characters.first : '';
  return (a + b).toUpperCase();
}

String _genderText(String g) {
  final l = g.toLowerCase();
  return l.startsWith('f') ? 'Female' : (l.startsWith('m') ? 'Male' : '');
}

class _Row {
  _Row(this.member, {this.storedAge, this.keyProblem})
      : nameCtrl = TextEditingController(text: member.name),
        ageCtrl = TextEditingController(text: member.age == null || member.age == 0 ? '' : '${member.age}');

  final FamilyFixMember member;
  final TextEditingController nameCtrl;
  final TextEditingController ageCtrl;
  final int? storedAge;

  /// What is odd about the number the record is saved under, null = nothing.
  final String? keyProblem;

  /// Set when the row was added from "Others linked to this CNIC".
  String fromRelated = '';
}

class FamilyFixDialog extends StatefulWidget {
  const FamilyFixDialog({
    super.key,
    required this.cnic,
    required this.branchId,
    this.members,
    this.tokens,
    this.patients,
    this.seed = const [],
    this.changeCnic = false,
  });

  final String cnic;
  final String branchId;

  /// Tests: the records / tokens instead of the Hive boxes.
  final Map<String, Map<String, dynamic>>? members;
  final Iterable<MapEntry<dynamic, dynamic>>? tokens;
  final Iterable<MapEntry<dynamic, dynamic>>? patients;

  /// The records reception shows for this CNIC: each is listed even when its stored
  /// fields do not name the CNIC the usual way (user, 2026-12-12: data was not prefilled).
  final List<Map<String, dynamic>> seed;

  /// Opened to change the CNIC: that part is open and shown first.
  final bool changeCnic;

  @override
  State<FamilyFixDialog> createState() => _FamilyFixDialogState();
}

class _FamilyFixDialogState extends State<FamilyFixDialog> {
  final _rows = <_Row>[];
  final _reason = TextEditingController();
  final _originals = <String, Map<String, dynamic>>{};
  Map<String, Map<String, dynamic>> _members = const {};
  List<String> _problems = const [];
  String? _error;
  bool _busy = false;
  FamilyRelatedResult? _related;
  final _phone = TextEditingController();
  final _newCnic = TextEditingController();
  final _spouseCnic = TextEditingController();
  final _spouseName = TextEditingController();
  late bool _fixCnic = widget.changeCnic;

  /// The new CNIC is already used: 'same' = its holder is this holder, 'children' = only the
  /// children move there. '' = not chosen yet.
  String _join = '';

  /// The linked spouse's CNIC changes too.
  bool _fixSpouseCnic = false;
  final _spouseNewCnic = TextEditingController();

  List<SpouseLink> _spouses = const [];
  final _spouseAdd = <Map<String, dynamic>>[];
  final _spouseRemove = <Map<String, dynamic>>[];

  /// The linked spouse's family uses the family phone too (user, 2026-12-14: optional).
  bool _spousesSharePhone = false;

  /// Same child on both spouses' CNICs: pair key → 'a' (keep this family's record),
  /// 'b' (keep the spouse's record). "Different" answers are kept on this PC at once.
  final _childChoice = <String, String>{};
  final _answeredDifferent = <String>{};

  String get _dashed => PatientRecordRules.dashedCnic(widget.cnic);

  /// Gender of the CNIC holder as set in this window ('' = not set).
  String get _holderGender {
    for (final r in _rows) {
      if (r.member.isHolder && r.member.action != FamilyFixAction.remove) return r.member.gender;
    }
    return '';
  }

  bool get _hasHolder => _rows.any((r) => r.member.isHolder && r.member.action != FamilyFixAction.remove);

  /// A holder with a name (the empty "CNIC holder (new)" row offered when none is stored
  /// does not count: a name from the tokens fills it).
  bool get _hasNamedHolder => _rows.any((r) =>
      r.member.isHolder && r.member.action != FamilyFixAction.remove && r.nameCtrl.text.trim().isNotEmpty);

  @override
  void initState() {
    super.initState();
    final patientsOpen = Hive.isBoxOpen(LocalStorageService.patientsBox);
    final patientEntries = widget.patients ??
        (patientsOpen ? Hive.box(LocalStorageService.patientsBox).toMap().entries : const <MapEntry<dynamic, dynamic>>[]);
    _members = {...(widget.members ?? FamilyFix.membersOf(patientEntries, widget.cnic))};
    _addSeedRecords(patientEntries);
    _problems = FamilyFix.problems(_members);
    _spouses = FamilySpouse.spousesOf(widget.cnic,
        index: widget.patients == null ? null : FamilySpouse.buildIndex(patientEntries));
    // The CNIC holder first, then children oldest first.
    final entries = _members.entries.toList()
      ..sort((a, b) {
        final ca = FamilyNameRules.isChild(a.value), cb = FamilyNameRules.isChild(b.value);
        if (ca != cb) return ca ? 1 : -1;
        return FamilyNameRules.ageInYears(b.value).compareTo(FamilyNameRules.ageInYears(a.value));
      });
    final adults = _members.values.where((m) => !FamilyNameRules.isChild(m)).toList();
    var holderPicked = false;
    for (final e in entries) {
      final p = e.value;
      _originals[e.key] = Map<String, dynamic>.from(p)..remove(FamilyFix.aliasField);
      final age = FamilyNameRules.ageInYears(p);
      final isAdult = !FamilyNameRules.isChild(p);
      // Pre-pick the holder only when exactly one adult aged 18+ is stored.
      final pick = !holderPicked && isAdult && adults.length == 1 && (age == 0 || age >= 18);
      if (pick) holderPicked = true;
      _rows.add(_Row(
        FamilyFixMember(
          recordKey: e.key,
          isHolder: pick,
          name: FamilyNameRules.nameOf(p),
          gender: _genderText((p['gender'] ?? p['patientGender'] ?? '').toString()),
          dob: DateTime.tryParse((p['dob'] ?? p['dateOfBirth'] ?? '').toString()),
          age: age > 0 ? age : null,
          phone: (p['phone'] ?? '').toString(),
          bloodGroup: FamilyFix.bloodGroups.contains((p['bloodGroup'] ?? '').toString().trim().toUpperCase())
              ? (p['bloodGroup'] ?? '').toString().trim().toUpperCase()
              : '',
          originalName: FamilyNameRules.nameOf(p),
          aliasKeys: [for (final a in (p[FamilyFix.aliasField] as List? ?? const [])) a.toString()],
        ),
        storedAge: age > 0 ? age : null,
        keyProblem: FamilyFix.keyProblem(e.key, p),
      ));
    }
    if (!_rows.any((r) => r.member.isHolder) && adults.isEmpty) {
      // No adult stored at all: offer an empty CNIC-holder row to fill in.
      _addPerson(holder: true, notify: false);
    }
    // Family phone: the holder's, else the first phone any member has.
    final phones = [
      for (final r in _rows.where((r) => r.member.isHolder)) r.member.phone,
      for (final r in _rows) r.member.phone,
    ].map((p) => p.trim()).where((p) => p.replaceAll(RegExp(r'\D'), '').length >= 10).toList();
    if (phones.isNotEmpty) _phone.text = FamilyFix.cleanPhone(phones.first);
    _loadRelated(patientEntries);
  }

  /// Records reception showed that the CNIC lookup missed: found in the box by their id.
  void _addSeedRecords(Iterable<MapEntry<dynamic, dynamic>> patientEntries) {
    if (widget.seed.isEmpty) return;
    final want = widget.cnic.replaceAll(RegExp(r'\D'), '');
    String norm(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'[-\s]'), '');
    final known = {
      for (final e in _members.entries) ...[norm(e.key), norm(e.value['patientId'] ?? e.value['id'])],
    };
    for (final s in widget.seed) {
      if (s[FamilySpouse.sharedViaField] != null) continue; // a spouse's family member
      final id = norm(s['patientId'] ?? s['id']);
      if (id.isEmpty || known.contains(id)) continue;
      final fam = FamilyFix.familyOf(Map<String, dynamic>.from(s), s['patientId'] ?? s['id']);
      if (fam.isNotEmpty && fam != want) continue;
      for (final e in patientEntries) {
        final v = e.value;
        if (v is! Map) continue;
        if (norm(e.key) == id || norm(v['patientId'] ?? v['id']) == id) {
          _members[e.key.toString()] = {
            ...Map<String, dynamic>.from(v.map((k, x) => MapEntry(k.toString(), x))),
            FamilyFix.aliasField: <String>[],
          };
          known.add(id);
          break;
        }
      }
    }
  }

  Future<void> _loadRelated(Iterable<MapEntry<dynamic, dynamic>> patientEntries) async {
    try {
      final tokens = widget.tokens ??
          (Hive.isBoxOpen(LocalStorageService.entriesBox)
              ? Hive.box(LocalStorageService.entriesBox).toMap().entries
              : const <MapEntry<dynamic, dynamic>>[]);
      final r = await FamilyRelated.find(cnic: widget.cnic, members: _members, patients: patientEntries, tokens: tokens);
      if (mounted) setState(() => _related = r);
    } catch (_) {
      if (mounted) setState(() => _related = FamilyRelatedResult(const [], const {}));
    }
  }

  @override
  void dispose() {
    disposeAfterClose([
      for (final r in _rows) ...[r.nameCtrl, r.ageCtrl],
      _reason,
      _phone,
      _newCnic,
      _spouseNewCnic,
      _spouseCnic,
      _spouseName,
    ]);
    super.dispose();
  }

  void _addPerson({bool holder = false, bool notify = true, FamilyRelatedPerson? from}) {
    // Fill the empty CNIC-holder row rather than adding a second one.
    final empty = holder && from != null
        ? _rows.where((r) => r.member.action == FamilyFixAction.add && r.member.isHolder && r.nameCtrl.text.trim().isEmpty).firstOrNull
        : null;
    if (empty != null) {
      empty.nameCtrl.text = from!.name;
      empty.member.gender = _genderText(from.gender);
      empty.member.phone = from.phone;
      if (from.age != null) empty.ageCtrl.text = '${from.age}';
      empty.fromRelated = FamilyNameRules.nameKey(from.name);
      if (notify) setState(() {});
      return;
    }
    final row = _Row(FamilyFixMember(
      action: FamilyFixAction.add,
      isHolder: holder,
      name: from?.name ?? '',
      gender: _genderText(from?.gender ?? ''),
      age: from?.age,
      phone: from?.phone ?? '',
    ));
    if (from != null) row.fromRelated = FamilyNameRules.nameKey(from.name);
    if (holder) {
      for (final r in _rows) {
        r.member.isHolder = false;
      }
    }
    _rows.add(row);
    if (notify) setState(() {});
  }

  /// The age shown on a row (typed age, else from the date of birth), null when unknown.
  int? _rowAge(_Row r) {
    final a = int.tryParse(r.ageCtrl.text.trim());
    if (a != null && a > 0 && a < 121) return a;
    final d = r.member.dob;
    if (d == null) return null;
    final now = DateTime.now();
    var y = now.year - d.year;
    if (now.month < d.month || (now.month == d.month && now.day < d.day)) y--;
    return y > 0 ? y : null;
  }

  /// Why this row cannot hold the CNIC right now ('' = it can).
  String _holderBlock(_Row r) {
    final a = _rowAge(r);
    if (a != null && a < 18) return 'Only someone 18 or older can hold the CNIC ($a now).';
    return '';
  }

  void _setHolder(_Row row, bool holder) {
    if (holder && _holderBlock(row).isNotEmpty) {
      setState(() => _error = _holderBlock(row));
      return;
    }
    setState(() {
      for (final r in _rows) {
        if (identical(r, row)) {
          r.member.isHolder = holder;
        } else if (holder) {
          r.member.isHolder = false;
        }
      }
    });
  }

  List<FamilyFixMember> _collect() {
    final places = _places();
    for (final r in _rows) {
      if (r.member.isHolder || !places.containsKey(r.member.moveTo)) r.member.moveTo = '';
      r.member.name = r.nameCtrl.text.trim();
      final a = int.tryParse(r.ageCtrl.text.trim());
      r.member.age = (a != null && a > 0 && a < 121) ? a : null;
    }
    return [
      for (final r in _rows)
        if (!(r.member.action == FamilyFixAction.add && r.member.name.isEmpty)) r.member,
    ];
  }

  // Who is already saved on the new CNIC. Looked up once per typed CNIC.
  String _thereFor = '';
  Map<String, Map<String, dynamic>> _there = const {};
  Map<String, Map<String, dynamic>> _familyOn(String cnic) {
    final d = cnic.replaceAll(RegExp(r'\D'), '');
    if (d.length != 13 || d == widget.cnic.replaceAll(RegExp(r'\D'), '')) return const {};
    if (d != _thereFor) {
      _thereFor = d;
      _there = FamilyFix.membersOf(_patientEntries, d);
    }
    return _there;
  }

  String get _typedCnic => _fixCnic ? _newCnic.text.trim() : '';

  /// The same person is on both CNICs, or the new one has children only.
  bool get _joins {
    final on = _familyOn(_typedCnic);
    return on.isNotEmpty && (_join == 'same' || FamilyFix.adultOf(on) == null);
  }

  /// The family's CNIC changes to this ('' = it stays; also when only children move).
  String get _familyNewCnic => _join == 'children' && _familyOn(_typedCnic).isNotEmpty ? '' : _typedCnic;

  SpouseLink? get _spouseNow =>
      _spouses.where((s) => !_spouseRemove.any((r) => r['cnic'] == s.cnic)).firstOrNull;

  String? get _spouseCnicProblem => !_fixSpouseCnic || _spouseNow == null
      ? null
      : FamilyFix.spouseCnicProblem(_patientEntries, _spouseNow!.cnic, _spouseNewCnic.text,
          familyNewCnic: _familyNewCnic.isEmpty ? widget.cnic : _familyNewCnic);

  List<String> _problemsWith(List<FamilyFixMember> members, {String reason = ''}) {
    final changing = _join != 'children' || _familyOn(_typedCnic).isEmpty;
    final spouseBlock = !_joins
        ? null
        : FamilyFix.joinSpouseProblem(_typedCnic, [
            if (_spouseNow != null) _spouseNow!.cnic,
            for (final a in _spouseAdd) a['cnic'] as String,
          ]);
    return [
      ...FamilyFix.missing(widget.cnic, members,
          reason: reason,
          newCnic: _fixCnic && changing ? (_typedCnic.isEmpty ? ' ' : _typedCnic) : '',
          familyPhone: _phone.text,
          requireHolderAge: true,
          newCnicTaken: _familyOn(_typedCnic).isNotEmpty && !_joins),
      if (_fixCnic && _typedCnic.isEmpty) 'Write the new CNIC, or press Keep the CNIC.',
      ?_spouseCnicProblem,
      ?spouseBlock,
    ];
  }

  /// Everything still missing, worked out live on every change (user, 2026-12-14).
  List<String> _missingNow() => _problemsWith(_collect(), reason: _reason.text);

  Future<void> _send() async {
    final members = _collect();
    final err = _problemsWith(members, reason: _reason.text).firstOrNull;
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
        newCnic: _familyNewCnic,
        joinNew: _joins,
        joinName: FamilyNameRules.nameOf(FamilyFix.adultOf(_familyOn(_typedCnic))?.value ?? const {}),
        spouseNewCnic: _fixSpouseCnic && _spouseNow != null
            ? {
                'cnic': _spouseNow!.cnic,
                'name': _spouseNow!.name,
                'newCnic': PatientRecordRules.dashedCnic(_spouseNewCnic.text.replaceAll(RegExp(r'\D'), '')),
                'people': FamilyFix.membersOf(_patientEntries, _spouseNow!.cnic).length,
              }
            : const {},
        familyPhone: _phone.text,
        spouseAdd: _spouseAdd,
        spouseRemove: _spouseRemove,
        spousesSharePhone: _spousesSharePhone,
        childMerges: [
          for (final p in _childPairs())
            if (_childChoice[p.key] != null)
              {
                'keep': _childChoice[p.key] == 'a' ? p.aId : p.bId,
                'drop': _childChoice[p.key] == 'a' ? p.bId : p.aId,
                'keepName': FamilyNameRules.nameOf(_childChoice[p.key] == 'a' ? p.a : p.b),
                'dropName': FamilyNameRules.nameOf(_childChoice[p.key] == 'a' ? p.b : p.a),
              },
        ],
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

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final missing = _missingNow();
    final reasonMissing = _reason.text.trim().isEmpty;
    return GmwfDialog(
      footerLeading: narrow ? null : _readyChip(c, missing),
      icon: GIcons.guardian,
      title: 'Fix family',
      subtitle: 'CNIC $_dashed · nothing changes until it is approved',
      maxWidth: 900,
      maxHeight: 820,
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        GmwfPrimaryButton(
          label: 'Send for approval',
          icon: GIcons.send,
          busy: _busy,
          busyLabel: 'Sending…',
          onPressed: _busy || missing.isNotEmpty ? null : _send,
        ),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (_problems.isNotEmpty)
          _note(c, c.warning, GIcons.warning, 'What looks wrong', _problems)
        else
          _note(c, c.info, GIcons.info, 'How to use', const [
            'Pick who holds this CNIC (the adult). Everyone else is a child of that adult.',
            'Correct names, date of birth or age, and gender. Remove a person who is not part of this family or is entered twice.',
          ]),
        const SizedBox(height: Gsp.sp3),
        _tree(c),
        const SizedBox(height: Gsp.sp4),
        _sectionHead(c, GIcons.employee, 'Change CNIC', ''),
        const SizedBox(height: Gsp.sp2),
        _cnicSection(c, narrow),
        const SizedBox(height: Gsp.sp4),
        _sectionHead(c, GIcons.users, 'People on this CNIC', '${_rows.length}'),
        const SizedBox(height: Gsp.sp2),
        for (final r in _rows) _personCard(c, r, narrow),
        Wrap(spacing: Gsp.sp2, children: [
          TextButton.icon(
            onPressed: _busy ? null : () => _addPerson(holder: !_hasHolder),
            icon: const Icon(GIcons.add, size: 18),
            label: Text(_hasHolder ? 'Add a child' : 'Add the CNIC holder'),
          ),
        ]),
        const SizedBox(height: Gsp.sp3),
        _sectionHead(c, GIcons.phone, 'Family details', ''),
        const SizedBox(height: Gsp.sp2),
        _familyDetails(c, narrow),
        ..._sameChildSection(c, narrow),
        const SizedBox(height: Gsp.sp3),
        _relatedSection(c, narrow),
        const SizedBox(height: Gsp.sp4),
        TextField(
          controller: _reason,
          maxLines: 2,
          onChanged: (_) => setState(() => _error = null),
          decoration: InputDecoration(
            labelText: 'Reason (required)',
            hintText: 'e.g. checked the CNIC with the family at the desk',
            border: const OutlineInputBorder(),
            enabledBorder: reasonMissing
                ? OutlineInputBorder(borderSide: BorderSide(color: c.warning, width: 1.4))
                : null,
            helperText: reasonMissing ? 'Needed: say why you are changing this family' : null,
            helperStyle: GText.caption(c.warning).copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: Gsp.sp2),
        _checklist(c, missing),
        if (_error != null && !missing.contains(_error)) ...[
          const SizedBox(height: Gsp.sp2),
          _note(c, c.danger, GIcons.error, 'Could not send', [_error!]),
        ],
      ]),
    );
  }

  /// A spouse is linked now or will be after approval (one spouse per person).
  bool get _hasSpouseNow =>
      _spouses.any((s) => !_spouseRemove.any((r) => r['cnic'] == s.cnic)) || _spouseAdd.isNotEmpty;

  /// Footer, beside Send: "2 things missing" (amber) or "Ready to send" (green).
  Widget _readyChip(GComfortColors c, List<String> missing, {bool short = false}) {
    final ok = missing.isEmpty;
    final tone = ok ? c.success : c.warning;
    return Align(alignment: AlignmentDirectional.centerStart, child: Tooltip(
      message: ok ? 'Everything needed is filled in.' : missing.join('\n'),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: tone.withValues(alpha: 0.4)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(ok ? Icons.check_circle_rounded : Icons.error_outline_rounded, size: 16, color: tone),
          const SizedBox(width: 6),
          Flexible(child: Text(
            ok ? (short ? 'Ready' : 'Ready to send') : (short ? '${missing.length} missing' : missing.length == 1 ? '1 thing missing' : '${missing.length} things missing'),
            style: GText.body2Bold(tone),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )),
        ]),
      ),
    ));
  }

  /// Live list under the reason: every thing still needed, ticked off as it is filled in.
  Widget _checklist(GComfortColors c, List<String> missing) {
    if (missing.isEmpty) {
      return Row(children: [
        Icon(Icons.check_circle_rounded, size: 18, color: c.success),
        const SizedBox(width: 6),
        Expanded(child: Text('Everything needed is filled in. Press Send for approval.', style: GText.body2Bold(c.success))),
      ]);
    }
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Still needed before sending', style: GText.body2Bold(c.textPrimary)),
        const SizedBox(height: 6),
        for (final m in missing)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.radio_button_unchecked_rounded, size: 14, color: c.warning),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(m, style: GText.body2(c.textPrimary))),
            ]),
          ),
      ]),
    );
  }

  Widget _sectionHead(GComfortColors c, IconData icon, String title, String count, {String? hint}) => Row(children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(8)),
          child: Icon(icon, size: 16, color: c.brand),
        ),
        const SizedBox(width: Gsp.sp2),
        Text(title, style: GText.body1Bold(c.textPrimary)),
        if (count.isNotEmpty) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
            child: Text(count, style: GText.caption(c.textSecondary)),
          ),
        ],
        if (hint != null) ...[
          const SizedBox(width: Gsp.sp2),
          Flexible(child: Text(hint, style: GText.caption(c.textMuted), overflow: TextOverflow.ellipsis)),
        ],
      ]);

  Widget _note(GComfortColors c, Color tone, IconData icon, String title, List<String> lines) => Container(
        padding: const EdgeInsets.all(Gsp.sp3),
        decoration: BoxDecoration(
          color: tone.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: tone.withValues(alpha: 0.30)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(color: tone.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, size: 17, color: tone),
          ),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: GText.body2Bold(c.textPrimary)),
              const SizedBox(height: 2),
              for (final l in lines)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(l, style: GText.caption(c.textSecondary)),
                ),
            ]),
          ),
        ]),
      );

  // ── Family tree ────────────────────────────────────────────────────────────

  Widget _avatar(GComfortColors c, String name, Color tone, {double size = 40, IconData? badge}) => SizedBox(
        width: size + 6,
        height: size + 6,
        child: Stack(clipBehavior: Clip.none, children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.14),
              shape: BoxShape.circle,
              border: Border.all(color: tone.withValues(alpha: 0.55), width: 1.5),
            ),
            child: Text(_initials(name), style: TextStyle(fontSize: size * 0.34, fontWeight: FontWeight.w700, color: tone)),
          ),
          if (badge != null)
            PositionedDirectional(
              end: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(color: tone, shape: BoxShape.circle),
                child: Icon(badge, size: size * 0.30, color: Colors.white),
              ),
            ),
        ]),
      );

  // The spouse's family, looked up once per CNIC (the window redraws on every key).
  final _spouseFamilies = <String, Map<String, Map<String, dynamic>>>{};
  Map<String, Map<String, dynamic>> _spouseFamily(String cnic) =>
      _spouseFamilies[cnic] ??= FamilyFix.membersOf(_patientEntries, cnic);

  Widget _tree(GComfortColors c) {
    String nameOf(_Row r) => r.nameCtrl.text.trim().isEmpty ? 'No name yet' : r.nameCtrl.text.trim();
    final holder = _rows.where((r) => r.member.isHolder && r.member.action != FamilyFixAction.remove).firstOrNull;
    final children = _rows.where((r) => !r.member.isHolder && r.member.action != FamilyFixAction.remove).toList();
    final removed = _rows.where((r) => r.member.action == FamilyFixAction.remove).toList();

    // The linked spouse (now or after approval) and the children saved on the spouse's CNIC:
    // shown here, edited in the spouse's own family (user, 2026-12-16: "spouse not showing").
    final now = _spouseNow;
    final added = _spouseAdd.firstOrNull;
    final spouseCnic = now?.cnic ?? added?['cnic'] as String? ?? '';
    final theirs = spouseCnic.isEmpty ? const <String, Map<String, dynamic>>{} : _spouseFamily(spouseCnic);
    final spouseRec = FamilyFix.adultOf(theirs)?.value;
    final spouseGender = FamilySpouse.genderKey(spouseRec?['gender'] ?? spouseRec?['patientGender']);
    final holderGender = FamilySpouse.genderKey(holder?.member.gender);
    final showSpouse = spouseCnic.isNotEmpty && FamilySpouse.cannotBeSpouses(holderGender, spouseGender) == null;
    final spouseIsFather = spouseGender == 'm' || (spouseGender.isEmpty && holderGender == 'f');
    final spouseIsMother = spouseGender == 'f' || (spouseGender.isEmpty && holderGender == 'm');
    final linkName = (now?.name ?? (added?['name'] ?? '').toString()).trim();
    final recName = spouseRec == null ? '' : FamilyNameRules.nameOf(spouseRec);
    final spouseName = recName.isNotEmpty ? recName : (linkName.isNotEmpty ? linkName : 'No name yet');

    // A child answered "same person" below shows once: only the record that is kept.
    final hidden = <String>{
      for (final p in _childPairs())
        if (_childChoice[p.key] == 'a') p.bId else if (_childChoice[p.key] == 'b') p.aId,
    };
    children.removeWhere((r) {
      final p = _originals[r.member.recordKey];
      return p != null && hidden.contains(SpouseChildMatch.idOf({...p, 'patientId': p['patientId'] ?? r.member.recordKey}));
    });
    final spouseKids = [
      if (showSpouse)
        for (final e in theirs.entries)
          if (FamilyNameRules.isChild(e.value) &&
              !hidden.contains(SpouseChildMatch.idOf({...e.value, 'patientId': e.value['patientId'] ?? e.key})))
            e.value,
    ];

    Widget person(String name, {required String label, required Color tone, IconData? badge, String? sub}) => SizedBox(
          width: 112,
          child: Column(children: [
            _avatar(c, name, tone, size: 42, badge: badge),
            const SizedBox(height: 4),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600)),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(tone)),
            if (sub != null)
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
          ]),
        );
    Widget node(_Row? r, {required String label, required Color tone, IconData? badge}) =>
        person(r == null ? '?' : nameOf(r), label: label, tone: tone, badge: badge);
    String childLabel(int? age) => ['Child', if (age != null && age > 0) '$age yrs'].join(' · ');

    final holderNode = node(holder,
        label: holder == null ? 'Pick the CNIC holder' : 'Holds the CNIC',
        tone: holder == null ? c.warning : c.brand,
        badge: holder == null ? null : GIcons.crown);
    final spouseNode = !showSpouse
        ? null
        : person(spouseName,
            label: spouseIsFather ? 'Husband' : (spouseIsMother ? 'Wife' : 'Spouse'),
            tone: c.brand,
            sub: spouseRec == null && now != null ? 'Not on this PC' : spouseCnic);
    final kidsCount = children.length + spouseKids.length;

    return Container(
      padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp3, Gsp.sp3, Gsp.sp2),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('After approval', style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.3)),
        const SizedBox(height: Gsp.sp2),
        Center(
          child: spouseNode == null
              ? holderNode
              // Husband first, then wife, joined by the link; the children hang from both.
              : Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Flexible(child: spouseIsFather ? spouseNode : holderNode),
                  SizedBox(
                    width: 28,
                    height: 44,
                    child: Stack(alignment: Alignment.center, clipBehavior: Clip.none, children: [
                      Positioned(left: -28, right: -28, child: Container(height: 2, color: c.border)),
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: c.surface,
                          shape: BoxShape.circle,
                          border: Border.all(color: c.brand.withValues(alpha: 0.5), width: 1.5),
                        ),
                        child: Icon(Icons.link_rounded, size: 14, color: c.brand),
                      ),
                    ]),
                  ),
                  Flexible(child: spouseIsFather ? holderNode : spouseNode),
                ]),
        ),
        if (kidsCount > 0) ...[
          Center(child: Container(width: 2, height: 12, color: c.border)),
          Center(
            child: Container(
              height: 2,
              width: (kidsCount * 120.0 - 120).clamp(0, 600).toDouble(),
              color: c.border,
            ),
          ),
          const SizedBox(height: 6),
          Center(
            child: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              for (final r in children)
                node(r, label: childLabel(int.tryParse(r.ageCtrl.text.trim())), tone: c.info),
              for (final p in spouseKids)
                person(FamilyNameRules.nameOf(p),
                    label: childLabel(FamilyNameRules.ageInYears(p)),
                    tone: c.info,
                    sub: "on $spouseName's CNIC"),
            ]),
          ),
        ],
        if (removed.isNotEmpty) ...[
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text('Removed:', style: GText.caption(c.danger)),
            for (final r in removed)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: c.danger.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(10)),
                child: Text(
                  r.member.originalName.isEmpty ? nameOf(r) : r.member.originalName,
                  style: GText.caption(c.danger).copyWith(decoration: TextDecoration.lineThrough),
                ),
              ),
          ]),
        ],
      ]),
    );
  }

  // ── Person card ────────────────────────────────────────────────────────────

  Widget _fact(GComfortColors c, IconData icon, String text, {Color? tone}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: (tone ?? c.textSecondary).withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: tone ?? c.textSecondary),
          const SizedBox(width: 4),
          Flexible(child: Text(text, style: GText.caption(tone ?? c.textSecondary))),
        ]),
      );

  Widget _inlineWarn(GComfortColors c, Color tone, String text) => Row(children: [
        Icon(GIcons.warning, size: 16, color: tone),
        const SizedBox(width: 6),
        Expanded(child: Text(text, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600))),
      ]);

  // ── Change CNIC: the new number, who moves, a number already used ───────────

  Widget _cnicSection(GComfortColors c, bool narrow) {
    final holder = _rows.where((r) => r.member.isHolder && r.member.action != FamilyFixAction.remove).firstOrNull;
    final who = holder == null || holder.nameCtrl.text.trim().isEmpty ? 'this family' : holder.nameCtrl.text.trim();
    final kids = _rows.where((r) => !r.member.isHolder && r.member.action != FamilyFixAction.remove).toList();
    final on = _familyOn(_typedCnic);
    final adult = FamilyFix.adultOf(on);
    final typed = _typedCnic.replaceAll(RegExp(r'\D'), '').length == 13;
    final valid = typed && PatientRecordRules.dashedCnic(_typedCnic.replaceAll(RegExp(r'\D'), '')) != _dashed;

    Widget option(String value, String title, String text) {
      final picked = _join == value;
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _busy ? null : () => setState(() => _setJoin(value)),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: picked ? c.brand.withValues(alpha: 0.08) : c.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: picked ? c.brand : c.border, width: picked ? 1.6 : 1),
            ),
            child: Row(children: [
              Icon(picked ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  size: 18, color: picked ? c.brand : c.textMuted),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title, style: GText.body2Bold(c.textPrimary)),
                  Text(text, style: GText.caption(c.textSecondary)),
                ]),
              ),
            ]),
          ),
        ),
      );
    }

    String person(Map<String, dynamic> p) {
      final age = FamilyNameRules.ageInYears(p);
      return '${FamilyNameRules.nameOf(p)}${age > 0 ? ' ($age)' : ''}';
    }

    final places = _places();
    final branch = (on.isEmpty ? '' : (on.values.first['branchId'] ?? '')).toString();
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _fixCnic ? c.brand : c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text('CNIC of $who now: $_dashed', style: GText.body2Bold(c.textPrimary)),
          if (!_fixCnic)
            OutlinedButton.icon(
              onPressed: _busy ? null : () => setState(() => _fixCnic = true),
              icon: const Icon(GIcons.edit, size: 16),
              label: const Text('Change CNIC'),
            )
          else ...[
            SizedBox(
              width: narrow ? double.infinity : 240,
              child: TextField(
                controller: _newCnic,
                enabled: !_busy,
                autofocus: widget.changeCnic,
                inputFormatters: const [CNICInputFormatter()],
                keyboardType: TextInputType.number,
                onChanged: (_) => setState(() => _setJoin('')),
                decoration: const InputDecoration(
                  labelText: 'New CNIC',
                  hintText: '12345-1234567-1',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _fixCnic = false;
                        _newCnic.clear();
                        _setJoin('');
                      }),
              child: const Text('Keep the CNIC'),
            ),
          ],
        ]),
        if (valid && on.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Gsp.sp2),
            child: _fact(c, GIcons.checkCircle, 'Nobody is saved on this CNIC. Visits follow to it.', tone: c.success),
          ),
        if (on.isNotEmpty) ...[
          const SizedBox(height: Gsp.sp2),
          _inlineWarn(
              c,
              c.warning,
              'Already used by ${[for (final p in on.values) person(p)].join(', ')}'
              '${branch.isEmpty || branch == widget.branchId ? '' : ', in ${branch[0].toUpperCase()}${branch.substring(1)}'}.'
              '${adult == null ? ' Only children: they join this family.' : ''}'),
          if (adult != null) ...[
            option('same', 'Same person: put both together',
                '$who and ${FamilyNameRules.nameOf(adult.value)} are one person saved twice. Visits and children go under the new CNIC.'),
            if (kids.isNotEmpty)
              option('children', 'Only the children move to ${FamilyNameRules.nameOf(adult.value)}',
                  '$who keeps $_dashed. Choose below which children move.'),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Different people? Then this is not the CNIC of $who: type the right one.',
                  style: GText.caption(c.textSecondary)),
            ),
          ],
        ],
        if (kids.isNotEmpty && places.length > 1) ...[
          const SizedBox(height: Gsp.sp3),
          Text('Where each child goes', style: GText.body2Bold(c.textPrimary)),
          for (final r in kids)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(spacing: Gsp.sp3, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                SizedBox(
                  width: 160,
                  child: Text(
                    '${r.nameCtrl.text.trim().isEmpty ? 'No name yet' : r.nameCtrl.text.trim()}'
                    '${_rowAge(r) == null ? '' : ' · ${_rowAge(r)} yrs'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GText.body2(c.textPrimary),
                  ),
                ),
                SizedBox(
                  width: narrow ? double.infinity : 360,
                  child: GmwfSelect<String>(
                    label: 'Goes to',
                    value: places.containsKey(r.member.moveTo) ? r.member.moveTo : '',
                    height: 40,
                    items: [for (final p in places.entries) GmwfSelectItem(p.key, p.value)],
                    onChanged: (v) => setState(() => r.member.moveTo = v),
                  ),
                ),
              ]),
            ),
          if (_familyNewCnic.isNotEmpty && kids.any((r) => r.member.moveTo == _dashed))
            Padding(
              padding: const EdgeInsets.only(top: Gsp.sp2),
              child: _inlineWarn(c, c.warning,
                  'Nobody will hold $_dashed any more: a child left there gets no token until an adult is added.'),
            ),
        ],
      ]),
    );
  }

  /// The choices for a child: value ('' = with the CNIC holder) → words.
  Map<String, String> _places() {
    final on = _familyOn(_typedCnic);
    final typed = _typedCnic.replaceAll(RegExp(r'\D'), '').length == 13;
    final s = _spouseNow;
    return {
      '': _familyNewCnic.isNotEmpty ? 'New CNIC' : '$_dashed (no change)',
      if (typed && _familyNewCnic.isNotEmpty) _dashed: 'Old CNIC $_dashed',
      if (_join == 'children' && on.isNotEmpty)
        PatientRecordRules.dashedCnic(_typedCnic.replaceAll(RegExp(r'\D'), '')):
            '${FamilyNameRules.nameOf(FamilyFix.adultOf(on)?.value ?? const {})} · $_typedCnic',
      if (s != null) s.cnic: 'Spouse ${s.name.isEmpty ? '' : '${s.name} '}· ${s.cnic}',
      for (final a in _spouseAdd) a['cnic'] as String: 'Spouse ${a['name'] ?? ''} · ${a['cnic']}',
    };
  }

  /// Sets the choice for a CNIC already used; "only the children" sends them all there first.
  void _setJoin(String v) {
    _join = v;
    final to = v == 'children' ? PatientRecordRules.dashedCnic(_typedCnic.replaceAll(RegExp(r'\D'), '')) : '';
    final places = _places();
    for (final r in _rows) {
      if (r.member.isHolder) continue;
      if (v == 'children' || !places.containsKey(r.member.moveTo)) r.member.moveTo = to;
    }
  }

  // ── Family details: phone, spouse ───────────────────────────────────

  Widget _familyDetails(GComfortColors c, bool narrow) {
    final linked = [
      for (final s in _spouses)
        if (!_spouseRemove.any((r) => r['cnic'] == s.cnic)) (cnic: s.cnic, name: s.name, isNew: false),
      for (final s in _spouseAdd) (cnic: s['cnic'] as String, name: (s['name'] ?? '') as String, isNew: true),
    ];
    return Container(
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(spacing: Gsp.sp3, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.start, children: [
          SizedBox(
            width: narrow ? double.infinity : 260,
            child: TextField(
              controller: _phone,
              enabled: !_busy,
              inputFormatters: const [PakPhoneInputFormatter()],
              keyboardType: TextInputType.phone,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Family phone',
                hintText: '0300-1234567',
                prefixIcon: const Icon(GIcons.phone, size: 18),
                isDense: true,
                border: const OutlineInputBorder(),
                helperText: 'Saved for everyone in the family',
                errorText: FamilyFix.phoneProblem(_phone.text),
              ),
            ),
          ),
        ]),
        const SizedBox(height: Gsp.sp3),
        Row(children: [
          Icon(GIcons.users, size: 18, color: c.brand),
          const SizedBox(width: 6),
          Text('Spouse', style: GText.body2Bold(c.textPrimary)),
          const SizedBox(width: 8),
          Expanded(
            child: Text("Linked husband / wife: both CNICs show both families' children.",
                style: GText.caption(c.textSecondary)),
          ),
        ]),
        const SizedBox(height: Gsp.sp2),
        for (final s in linked)
          Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: c.brandSoft,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: c.brand.withValues(alpha: 0.3)),
            ),
            child: Column(children: [Row(children: [
              Icon(Icons.link_rounded, size: 16, color: c.brand),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${s.name.isEmpty ? 'Spouse' : s.name} · CNIC ${s.cnic}${s.isNew ? ' · after approval' : ''}',
                  style: GText.body2(c.textPrimary),
                ),
              ),
              if (!s.isNew && !_fixSpouseCnic)
                TextButton(
                  onPressed: _busy ? null : () => setState(() => _fixSpouseCnic = true),
                  child: const Text('Change CNIC'),
                ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _fixSpouseCnic = false;
                          _spouseNewCnic.clear();
                          if (s.isNew) {
                            _spouseAdd.removeWhere((a) => a['cnic'] == s.cnic);
                          } else {
                            _spouseRemove.add({'cnic': s.cnic, 'name': s.name});
                          }
                        }),
                child: Text(s.isNew ? 'Undo' : 'Unlink'),
              ),
            ]),
              if (!s.isNew && _fixSpouseCnic)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: TextField(
                        controller: _spouseNewCnic,
                        enabled: !_busy,
                        inputFormatters: const [CNICInputFormatter()],
                        keyboardType: TextInputType.number,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: "Spouse's new CNIC",
                          hintText: '12345-1234567-1',
                          helperText: 'Their family moves too.',
                          isDense: true,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                                _fixSpouseCnic = false;
                                _spouseNewCnic.clear();
                              }),
                      child: const Text('Keep it'),
                    ),
                  ]),
                ),
              if (_familyNewCnic.isNotEmpty)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text('Stays the spouse: the link follows the new CNIC. Press Unlink if not.',
                        style: GText.caption(c.textSecondary)),
                  ),
                ),
            ]),
          ),
        if (linked.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: Gsp.sp2),
            child: Row(children: [
              Switch(
                value: _spousesSharePhone,
                onChanged: _busy ? null : (v) => setState(() => _spousesSharePhone = v),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  FamilyFix.cleanPhone(_phone.text).isEmpty
                      ? "Suggestion: the spouse's family can use the same phone (write the family phone above first)"
                      : "Suggestion: the spouse's family uses the same phone ${FamilyFix.cleanPhone(_phone.text)}",
                  style: GText.body2(c.textPrimary),
                ),
              ),
            ]),
          ),
        _spouseFinder(c, narrow),
      ]),
    );
  }

  /// CNIC holders already registered that match the search (name, phone or CNIC), not this
  /// family and not already linked. Up to 6.
  List<({String cnic, String name, String facts})> _spouseMatches() {
    final q = _spouseCnic.text.trim();
    if (q.length < 3 || !Hive.isBoxOpen(LocalStorageService.patientsBox)) return const [];
    final own = widget.cnic.replaceAll(RegExp(r'\D'), '');
    final linked = {
      for (final s in _spouses) s.cnic.replaceAll(RegExp(r'\D'), ''),
      for (final s in _spouseAdd) (s['cnic'] as String).replaceAll(RegExp(r'\D'), ''),
    };
    final out = <({String cnic, String name, String facts})>[];
    final seen = <String>{};
    for (final p in LocalStorageService.searchPatientsByCnicOrGuardian(q, globalSearch: true, maxResults: 40)) {
      if (FamilyNameRules.isChild(p)) continue;
      final fam = FamilyFix.familyOf(p, p['patientId'] ?? p['id']);
      if (fam.length != 13 || fam == own || linked.contains(fam) || !seen.add(fam)) continue;
      // Same gender as the CNIC holder: never offered as a spouse.
      if (FamilySpouse.cannotBeSpouses(_holderGender, (p['gender'] ?? p['patientGender'] ?? '').toString()) != null) continue;
      // Already someone else's spouse: one spouse per person.
      if (FamilySpouse.linkedElsewhere(fam, own) != null) continue;
      final age = FamilyNameRules.ageInYears(p);
      final g = _genderText((p['gender'] ?? p['patientGender'] ?? '').toString());
      out.add((
        cnic: PatientRecordRules.dashedCnic(fam),
        name: FamilyNameRules.nameOf(p),
        facts: [if (g.isNotEmpty) g, if (age > 0) '$age yrs', (p['phone'] ?? '').toString().trim()]
            .where((s) => s.isNotEmpty)
            .join(' · '),
      ));
      if (out.length >= 6) break;
    }
    return out;
  }

  Widget _spouseFinder(GComfortColors c, bool narrow) {
    final matches = _spouseMatches();
    final digits = _spouseCnic.text.replaceAll(RegExp(r'\D'), '');
    final typedCnic = digits.length == 13 && !RegExp(r'[A-Za-z]').hasMatch(_spouseCnic.text);
    final cnicKnown = matches.any((m) => m.cnic.replaceAll('-', '') == digits);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        controller: _spouseCnic,
        enabled: !_busy,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
          labelText: 'Find the spouse',
          hintText: 'Name, phone or CNIC',
          prefixIcon: Icon(GIcons.search, size: 18),
          isDense: true,
          border: OutlineInputBorder(),
        ),
      ),
      for (final m in matches)
        Container(
          margin: const EdgeInsets.only(top: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: c.surfaceSunken,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: c.border),
          ),
          child: Row(children: [
            _avatar(c, m.name, c.brand, size: 30),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(m.name.isEmpty ? 'No name saved' : m.name, style: GText.body2Bold(c.textPrimary)),
                Text([m.cnic, if (m.facts.isNotEmpty) m.facts].join(' · '), style: GText.caption(c.textSecondary)),
              ]),
            ),
            FilledButton.tonalIcon(
              onPressed: _busy ? null : () => _linkSpouse(m.cnic, m.name),
              icon: const Icon(Icons.link_rounded, size: 16),
              label: const Text('Link'),
            ),
          ]),
        ),
      if (_spouseCnic.text.trim().length >= 3 && matches.isEmpty && !typedCnic)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Nobody registered matches. Type the spouse\'s CNIC to add them.',
              style: GText.caption(c.textMuted)),
        ),
      if (typedCnic && !cnicKnown) ...[
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _spouseName,
              enabled: !_busy,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: 'Not registered yet: spouse\'s name',
                helperText: 'Linked now; register them at reception when they come.',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _busy || _spouseName.text.trim().isEmpty
                ? null
                : () => _linkSpouse(PatientRecordRules.dashedCnic(digits), _spouseName.text.trim()),
            icon: const Icon(GIcons.add, size: 16),
            label: const Text('Add spouse'),
          ),
        ]),
      ],
    ]);
  }

  void _linkSpouse(String cnic, String name) {
    _spouseCnic.text = cnic;
    _spouseName.text = name;
    _addSpouse();
  }

  /// The CNIC holder saved on this PC for the spouse CNIC being typed ('' = none).
  String _spouseFoundName() {
    final d = _spouseCnic.text.replaceAll(RegExp(r'\D'), '');
    if (d.length != 13 || !Hive.isBoxOpen(LocalStorageService.patientsBox)) return '';
    final m = FamilyFix.membersOf(Hive.box(LocalStorageService.patientsBox).toMap().entries, d);
    for (final p in m.values) {
      if (!FamilyNameRules.isChild(p)) return FamilyNameRules.nameOf(p);
    }
    return '';
  }

  void _addSpouse() {
    final d = _spouseCnic.text.replaceAll(RegExp(r'\D'), '');
    if (d == widget.cnic.replaceAll(RegExp(r'\D'), '')) {
      setState(() => _error = 'A spouse has their own CNIC: this is the same CNIC as the family.');
      return;
    }
    final dashed = PatientRecordRules.dashedCnic(d);
    final name = _spouseName.text.trim().isNotEmpty ? _spouseName.text.trim() : _spouseFoundName();
    final sameGender = FamilySpouse.cannotBeSpouses(_holderGender, FamilySpouse.holderGender(d, patients: widget.patients));
    if (sameGender != null) {
      setState(() => _error = 'Cannot link ${name.isEmpty ? dashed : name} as spouse. $sameGender');
      return;
    }
    // One spouse per person, on both sides.
    final theirs = FamilySpouse.linkedElsewhere(d, widget.cnic);
    if (theirs != null) {
      setState(() => _error = 'Cannot link ${name.isEmpty ? dashed : name}. ${FamilySpouse.alreadyLinkedText(theirs)}');
      return;
    }
    if (_hasSpouseNow) {
      setState(() => _error = 'This family already has a spouse linked. Unlink them first.');
      return;
    }
    setState(() {
      _spouseRemove.removeWhere((r) => r['cnic'] == dashed);
      if (!_spouses.any((s) => s.cnic == dashed) && !_spouseAdd.any((a) => a['cnic'] == dashed)) {
        _spouseAdd.add({'cnic': dashed, 'name': name});
      }
      _spouseCnic.clear();
      _spouseName.clear();
      _error = null;
    });
  }

  Widget _roleSwitch(GComfortColors c, _Row r, bool removed) {
    Widget seg(String label, bool on, VoidCallback? tap, {required bool first}) => Material(
          color: on ? c.brand : c.surface,
          borderRadius: BorderRadiusDirectional.horizontal(
            start: first ? const Radius.circular(8) : Radius.zero,
            end: first ? Radius.zero : const Radius.circular(8),
          ).resolve(Directionality.of(context)),
          child: InkWell(
            onTap: tap,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(label, style: GText.caption(on ? c.onBrand : c.textSecondary).copyWith(fontWeight: FontWeight.w600)),
            ),
          ),
        );
    final enabled = !removed && !_busy;
    return Container(
      decoration: BoxDecoration(border: Border.all(color: c.border), borderRadius: BorderRadius.circular(9)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        seg('Holds the CNIC', r.member.isHolder && !removed, enabled && (r.member.isHolder || _holderBlock(r).isEmpty) ? () => _setHolder(r, true) : null, first: true),
        seg('Child', !r.member.isHolder && !removed, enabled ? () => _setHolder(r, false) : null, first: false),
      ]),
    );
  }

  Widget _personCard(GComfortColors c, _Row r, bool narrow) {
    final m = r.member;
    final removed = m.action == FamilyFixAction.remove;
    final added = m.action == FamilyFixAction.add;
    final tone = removed ? c.danger : (m.isHolder ? c.brand : c.info);
    final visits = _related?.visits[m.recordKey];
    final title = added
        ? (r.nameCtrl.text.trim().isEmpty ? (m.isHolder ? 'CNIC holder (new)' : 'New child') : r.nameCtrl.text.trim())
        : (m.originalName.isEmpty ? 'No name saved' : m.originalName);

    final removeBtn = added
        ? TextButton.icon(
            onPressed: _busy ? null : () => setState(() => _rows.remove(r)),
            icon: const Icon(GIcons.close, size: 16),
            label: const Text('Drop'),
          )
        : OutlinedButton.icon(
            onPressed: _busy
                ? null
                : () => setState(() {
                      m.action = removed ? FamilyFixAction.keep : FamilyFixAction.remove;
                      if (!removed) m.isHolder = false;
                    }),
            style: OutlinedButton.styleFrom(
              foregroundColor: removed ? c.textSecondary : c.danger,
              side: BorderSide(color: removed ? c.border : c.danger.withValues(alpha: 0.5)),
            ),
            icon: Icon(removed ? GIcons.refresh : GIcons.delete, size: 16),
            label: Text(removed ? 'Keep' : 'Remove'),
          );

    final header = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _avatar(c, title, tone, badge: m.isHolder && !removed ? GIcons.crown : null),
      const SizedBox(width: Gsp.sp3),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.body1Bold(removed ? c.textMuted : c.textPrimary)
                  .copyWith(decoration: removed ? TextDecoration.lineThrough : null)),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 4, children: [
            if (added) _fact(c, GIcons.add, r.fromRelated.isNotEmpty ? 'Added from tokens' : 'New person', tone: c.success),
            if (removed) _fact(c, GIcons.delete, 'Will be removed (can be restored)', tone: c.danger),
            if (r.storedAge != null) _fact(c, GIcons.patient, 'Saved age ${r.storedAge}'),
            if (!added)
              _fact(
                c,
                GIcons.history,
                _related == null
                    ? 'Counting visits…'
                    : (visits == null || visits.count == 0
                        ? 'No visits on this PC'
                        : '${visits.count} ${visits.count == 1 ? 'visit' : 'visits'}${visits.last == null ? '' : ' · last ${_dmy(visits.last!)}'}'),
              ),
            if (r.keyProblem != null)
              _fact(c, GIcons.warning,
                  '${r.keyProblem![0].toUpperCase()}${r.keyProblem!.substring(1)}', tone: c.warning),
            if (m.aliasKeys.isNotEmpty) _fact(c, GIcons.layers, 'Stored ${m.aliasKeys.length + 1} times', tone: c.warning),
          ]),
        ]),
      ),
      if (!narrow) ...[const SizedBox(width: Gsp.sp2), _roleSwitch(c, r, removed), const SizedBox(width: Gsp.sp2), removeBtn],
    ]);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      margin: const EdgeInsets.only(bottom: Gsp.sp2),
      padding: const EdgeInsets.all(Gsp.sp3),
      decoration: BoxDecoration(
        color: removed ? c.danger.withValues(alpha: 0.04) : c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: removed ? c.danger.withValues(alpha: 0.4) : (m.isHolder ? c.brand : c.border),
          width: m.isHolder && !removed ? 1.6 : 1,
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        if (narrow) ...[
          const SizedBox(height: Gsp.sp2),
          Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [_roleSwitch(c, r, removed), removeBtn]),
        ],
        if (!removed) ...[
          const SizedBox(height: Gsp.sp3),
          LayoutBuilder(builder: (context, box) {
            final w = box.maxWidth;
            final nameW = w < 520 ? w : (w - 150 - 180 - 90 - 150 - 4 * Gsp.sp2).clamp(200.0, 340.0);
            return Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              SizedBox(
                width: nameW,
                child: TextField(
                  controller: r.nameCtrl,
                  enabled: !_busy,
                  onChanged: (_) => setState(() {}),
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
              SizedBox(
                width: 180,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _pickDob(r),
                  icon: const Icon(GIcons.calendar, size: 16),
                  label: Text(m.dob == null ? 'Date of birth' : 'Born ${_dmy(m.dob!)}', overflow: TextOverflow.ellipsis),
                ),
              ),
              SizedBox(
                width: 90,
                child: TextField(
                  controller: r.ageCtrl,
                  enabled: !_busy,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                  onChanged: (_) => setState(() {}),
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Age', isDense: true, border: OutlineInputBorder()),
                ),
              ),
              SizedBox(
                width: 150,
                child: GmwfSelect<String>(
                  label: 'Blood',
                  value: m.bloodGroup,
                  height: 40,
                  items: [
                    const GmwfSelectItem('', 'Not set'),
                    for (final b in FamilyFix.bloodGroups) GmwfSelectItem(b, b),
                  ],
                  onChanged: (v) => setState(() => m.bloodGroup = v),
                ),
              ),
            ]);
          }),
          if (m.isHolder && _holderBlock(r).isNotEmpty) ...[
            const SizedBox(height: Gsp.sp2),
            _inlineWarn(c, c.danger, '${_holderBlock(r)} Pick the adult whose CNIC this is, or switch this person to Child.'),
          ] else if (m.isHolder && _rowAge(r) == null) ...[
            const SizedBox(height: Gsp.sp2),
            _inlineWarn(c, c.warning, 'Write the age or date of birth: the CNIC holder must be 18 or older.'),
          ],
        ],
      ]),
    );
  }

  // ── Same child on both spouses' CNICs (user, 2026-12-14) ─────────────────────

  Iterable<MapEntry<dynamic, dynamic>> get _patientEntries =>
      widget.patients ??
      (Hive.isBoxOpen(LocalStorageService.patientsBox)
          ? Hive.box(LocalStorageService.patientsBox).toMap().entries
          : const <MapEntry<dynamic, dynamic>>[]);

  List<SpouseChildPair> _childPairs() {
    final spouseCnics = <String>{
      for (final s in _spouses)
        if (!_spouseRemove.any((r) => r['cnic'] == s.cnic)) s.cnic.replaceAll(RegExp(r'\D'), ''),
      for (final s in _spouseAdd) (s['cnic'] as String).replaceAll(RegExp(r'\D'), ''),
    }..removeWhere((d) => d.length != 13);
    if (spouseCnics.isEmpty) return const [];
    Map<String, dynamic> withId(MapEntry e) {
      final p = Map<String, dynamic>.from((e.value as Map).map((k, v) => MapEntry(k.toString(), v)));
      p['patientId'] ??= e.key.toString();
      return p;
    }

    final own = [for (final e in _members.entries) if (FamilyNameRules.isChild(e.value)) withId(e)];
    final entries = _patientEntries;
    final theirs = [
      for (final d in spouseCnics)
        for (final e in FamilyFix.membersOf(entries, d).entries)
          if (FamilyNameRules.isChild(e.value)) withId(e),
    ];
    return SpouseChildMatch.pairs(own, theirs).where((p) => !_answeredDifferent.contains(p.key)).toList();
  }

  List<Widget> _sameChildSection(GComfortColors c, bool narrow) {
    final pairs = _childPairs();
    if (pairs.isEmpty) return const [];
    String facts(Map<String, dynamic> p) {
      final age = FamilyNameRules.ageInYears(p);
      final g = _genderText((p['gender'] ?? p['patientGender'] ?? '').toString());
      final cnic = FamilyFix.familyOf(p, p['patientId']);
      return [if (age > 0) '$age yrs', if (g.isNotEmpty) g, if (cnic.length == 13) 'on CNIC ${PatientRecordRules.dashedCnic(cnic)}']
          .join(' · ');
    }

    Widget side(SpouseChildPair p, String which) {
      final rec = which == 'a' ? p.a : p.b;
      final on = _childChoice[p.key] == which;
      return Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _busy ? null : () => setState(() => _childChoice[p.key] = which),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: on ? c.brand.withValues(alpha: 0.08) : c.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: on ? c.brand : c.border, width: on ? 1.6 : 1),
            ),
            child: Row(children: [
              _avatar(c, FamilyNameRules.nameOf(rec), c.info, size: 30),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(FamilyNameRules.nameOf(rec), style: GText.body2Bold(c.textPrimary)),
                  Text(facts(rec), style: GText.caption(c.textSecondary)),
                  if (on) Text('Keep this one', style: GText.caption(c.brand).copyWith(fontWeight: FontWeight.w800)),
                ]),
              ),
            ]),
          ),
        ),
      );
    }

    return [
      const SizedBox(height: Gsp.sp3),
      _sectionHead(c, GIcons.users, 'Same child on both CNICs?', '${pairs.length}',
          hint: 'children of both spouses are shared'),
      const SizedBox(height: Gsp.sp2),
      for (final p in pairs)
        Container(
          margin: const EdgeInsets.only(bottom: Gsp.sp2),
          padding: const EdgeInsets.all(Gsp.sp3),
          decoration: BoxDecoration(
            color: c.warning.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.warning.withValues(alpha: 0.35)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(
              _childChoice[p.key] == null
                  ? 'These look like one child saved twice. Same person? Tap the record to keep, or say they are different.'
                  : 'Same person: on approval the other record is merged into the one kept (its visits follow).',
              style: GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: Gsp.sp2),
            Row(children: [side(p, 'a'), const SizedBox(width: 8), side(p, 'b')]),
            const SizedBox(height: 6),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(spacing: 8, children: [
                if (_childChoice[p.key] != null)
                  TextButton(
                    onPressed: _busy ? null : () => setState(() => _childChoice.remove(p.key)),
                    child: const Text('Not sure'),
                  ),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () async {
                          await SpouseChildMatch.markDifferent(p.aId, p.bId);
                          setState(() {
                            _childChoice.remove(p.key);
                            _answeredDifferent.add(p.key);
                          });
                        },
                  icon: const Icon(GIcons.close, size: 16),
                  label: const Text('Different children'),
                ),
              ]),
            ),
          ]),
        ),
    ];
  }

  // ── Others linked to this CNIC ─────────────────────────────────────────────

  Widget _relatedSection(GComfortColors c, bool narrow) {
    final rel = _related;
    final people = rel?.people ?? const <FamilyRelatedPerson>[];
    final used = {for (final r in _rows) if (r.fromRelated.isNotEmpty) r.fromRelated};
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _sectionHead(c, GIcons.search, 'Others linked to this CNIC', rel == null ? '…' : '${people.length}',
          hint: 'from this PC\'s tokens and records'),
      const SizedBox(height: Gsp.sp2),
      if (rel == null)
        Row(children: [
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: Gsp.sp2),
          Text('Looking through visits and records on this PC…', style: GText.caption(c.textSecondary)),
        ])
      else if (people.isEmpty)
        Text('Nobody else: no other names on this CNIC\'s tokens, no deleted records, no other CNIC with the same phone.',
            style: GText.caption(c.textMuted))
      else
        for (final p in people) _relatedCard(c, p, used.contains(FamilyNameRules.nameKey(p.name)), narrow),
    ]);
  }

  Widget _relatedCard(GComfortColors c, FamilyRelatedPerson p, bool used, bool narrow) {
    final (tone, tag, IconData icon) = switch (p.kind) {
      FamilyRelatedKind.onTokens => (c.warning, 'On tokens, no record', GIcons.token),
      FamilyRelatedKind.deleted => (c.danger, 'Deleted earlier', GIcons.delete),
      FamilyRelatedKind.samePhone => (c.info, 'Same phone · own CNIC', GIcons.phone),
    };
    // A different CNIC is a different person: never a merge (user, 2026-12-14). An adult can
    // be linked as the spouse; a child is shown only (it may be the spouse's child).
    final cnicDigits = p.cnic.replaceAll(RegExp(r'\D'), '');
    final linkedSpouse = _spouses.any((s) =>
            s.cnic.replaceAll(RegExp(r'\D'), '') == cnicDigits &&
            !_spouseRemove.any((r) => r['cnic'] == s.cnic)) ||
        _spouseAdd.any((a) => (a['cnic'] as String).replaceAll(RegExp(r'\D'), '') == cnicDigits);
    final facts = <String>[
      if (p.age != null) '${p.age} yrs',
      if (_genderText(p.gender).isNotEmpty) _genderText(p.gender),
      if (p.isChild == true) 'saved as a child',
      if (p.isChild == false) 'saved as an adult',
      if (p.kind == FamilyRelatedKind.samePhone) 'CNIC ${p.cnic}',
      if (p.visits > 0) '${p.visits} ${p.visits == 1 ? 'visit' : 'visits'}',
      if (p.lastSeen != null) '${p.kind == FamilyRelatedKind.deleted ? 'deleted' : 'last'} ${_dmy(p.lastSeen!)}',
    ];
    final Widget action = switch (p.kind) {
      FamilyRelatedKind.onTokens => used
          ? _fact(c, GIcons.checkCircle, 'Added above', tone: c.success)
          : Wrap(spacing: 6, runSpacing: 6, children: [
              if (!_hasNamedHolder && (p.age == null || p.age! >= 18) && p.isChild != true)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _addPerson(holder: true, from: p),
                  icon: const Icon(GIcons.crown, size: 16),
                  label: const Text('Add as CNIC holder'),
                ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _addPerson(from: p),
                icon: const Icon(GIcons.add, size: 16),
                label: const Text('Add as child'),
              ),
            ]),
      FamilyRelatedKind.deleted => Text('Bring back: Patients › Restore deleted', style: GText.caption(c.textSecondary)),
      FamilyRelatedKind.samePhone => linkedSpouse
          ? _fact(c, GIcons.checkCircle, 'Spouse', tone: c.success)
          : (p.isChild == true || (p.age != null && p.age! < 18))
              ? Text('Child of another CNIC', style: GText.caption(c.textSecondary))
              : FamilySpouse.cannotBeSpouses(_holderGender, p.gender) != null
                  ? Text('Same gender: not a spouse', style: GText.caption(c.textSecondary))
              : (FamilySpouse.linkedElsewhere(cnicDigits, widget.cnic) != null || _hasSpouseNow)
                  ? Text(_hasSpouseNow ? 'Family already has a spouse' : 'Already someone\'s spouse',
                      style: GText.caption(c.textSecondary))
              : OutlinedButton.icon(
                  onPressed: _busy || cnicDigits.length != 13
                      ? null
                      : () => setState(() {
                            _spouseRemove.removeWhere((r) => (r['cnic'] as String).replaceAll(RegExp(r'\D'), '') == cnicDigits);
                            _spouseAdd.add({'cnic': PatientRecordRules.dashedCnic(cnicDigits), 'name': p.name});
                          }),
                  icon: const Icon(Icons.link_rounded, size: 16),
                  label: const Text('Link as spouse'),
                ),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: Gsp.sp2),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tone.withValues(alpha: 0.25)),
      ),
      child: Flex(
        direction: narrow ? Axis.vertical : Axis.horizontal,
        crossAxisAlignment: narrow ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Row(mainAxisSize: narrow ? MainAxisSize.max : MainAxisSize.min, children: [
            _avatar(c, p.name, tone, size: 34, badge: icon),
            const SizedBox(width: Gsp.sp2),
          ]),
          if (narrow)
            Padding(padding: const EdgeInsets.only(top: 4), child: _relatedText(c, p, tone, tag, facts))
          else
            Expanded(child: _relatedText(c, p, tone, tag, facts)),
          SizedBox(width: Gsp.sp2, height: narrow ? Gsp.sp2 : 0),
          action,
        ],
      ),
    );
  }

  Widget _relatedText(GComfortColors c, FamilyRelatedPerson p, Color tone, String tag, List<String> facts) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(p.name, style: GText.body2Bold(c.textPrimary)),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Text(tag, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w600)),
          ),
        ]),
        if (facts.isNotEmpty) Text(facts.join(' · '), style: GText.caption(c.textSecondary)),
      ]);
}
