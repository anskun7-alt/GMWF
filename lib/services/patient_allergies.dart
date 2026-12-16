// lib/services/patient_allergies.dart
//
// What a patient is allergic to (user, 2026-12-16: "a panel so that the patient's described
// allergies or allergic meds are displayed to the doc, and they should also be added by the
// doc").
//
// Where it is kept: on the patient's own record, field `allergies`, one entry per allergy:
//   allergies: { '<key>': {name, note, at (UTC), by, role, removed} }
// The record already travels (LAN, cloud), so no new event or document is needed.
// Long-term illnesses (diabetes, asthma …; user, 2026-12-16: "family disease as well") are kept
// in the same map with `kind: 'illness'`, so everything that joins or copies allergies carries
// them too. They are never part of the medicine check.
//
// Every person has their own entries: two people of one family can have different ones. "The
// whole family has it" is one entry on each person, so one can be left out or be immune
// (user, 2026-12-16). Immune = checked, does not have it: `removed: true, immune: true` (a build
// that does not know `immune` just does not show it).
//
// Rules:
// * An entry is never erased: taking one off sets `removed: true` with a newer `at`.
// * Two copies of a record are JOINED entry by entry ([join], newest `at` wins), never
//   replaced: an older copy from another desk cannot wipe an allergy. It is a map, not a
//   list, so the cloud's merge write joins the entries too.
// * The record is used only when it is the person the token names (TokenPatientRules): a
//   relative's allergies are never shown, and none is written on a relative's record.
// * The medicine check only warns. It knows the names in [_groups] and the names in the
//   medicine list; no warning does not mean a medicine is safe.

import 'dart:async';

import '../realtime/realtime_events.dart';
import '../realtime/realtime_manager.dart';
import '../utils/quiet_log.dart';
import 'cloud/lan_firestore_gate.dart';
import 'local_storage_service.dart';
import 'master_proforma_service.dart';
import 'patient_lookup.dart';
import 'patient_record_rules.dart';
import 'sync_service.dart';
import 'token_patient_rules.dart';

/// What an entry is about.
enum HealthKind {
  allergy('Allergy'),
  illness('Long-term illness');

  const HealthKind(this.label);
  final String label;
}

/// What is known about one person and one allergy / illness.
enum HealthState {
  has('Has it'),
  immune('Immune'),
  unknown('Not known');

  const HealthState(this.label);
  final String label;
}

class PatientAllergy {
  const PatientAllergy({
    required this.key,
    required this.name,
    this.note = '',
    this.by = '',
    this.at,
    this.kind = HealthKind.allergy,
    this.immune = false,
  });

  final HealthKind kind;

  /// Checked: the person does not have it.
  final bool immune;

  final String key;
  final String name;

  /// What happens ("Rash"), '' when not written.
  final String note;
  final String by;
  final DateTime? at;

  String get label => note.isEmpty ? name : '$name ($note)';
}

enum AllergyRecordState {
  ok,

  /// The patient's record is not on this PC.
  noRecord,

  /// The record behind the token's id is another person.
  otherPerson,

  /// No record, and the id was deleted from the patient list.
  removed,
}

class PatientAllergyView {
  const PatientAllergyView(this.state, this.patientId, this.list,
      [this.illnesses = const [], this.immune = const []]);

  final AllergyRecordState state;
  final String patientId;
  final List<PatientAllergy> list;
  final List<PatientAllergy> illnesses;

  /// Allergies and illnesses this person is known NOT to have.
  final List<PatientAllergy> immune;

  List<PatientAllergy> immuneTo(HealthKind kind) => [for (final a in immune) if (a.kind == kind) a];

  /// Something can be added: the person's record is here, or one is made from the token.
  bool get canAdd => patientId.isNotEmpty && (state == AllergyRecordState.ok || state == AllergyRecordState.noRecord);

  List<PatientAllergy> of(HealthKind kind) => kind == HealthKind.allergy ? list : illnesses;
}

/// A medicine on the prescription that matches an allergy.
class AllergyHit {
  const AllergyHit({required this.medicine, required this.allergy, this.group = ''});

  final String medicine;
  final PatientAllergy allergy;

  /// Set when only the medicine GROUP matches ("penicillin").
  final String group;

  String get text => group.isEmpty
      ? 'Allergic to ${allergy.label}'
      : 'Allergic to ${allergy.label} · same group ($group)';
}

class PatientAllergies {
  /// Only a doctor writes allergies and illnesses; reception and the dispensing desk do not see
  /// them (user, 2026-12-16). Managers and HQ read them on the Patients screen.
  static bool get isDoctor => LocalStorageService.getActiveUserRole().contains('doc');

  static bool get canSee {
    final r = LocalStorageService.getActiveUserRole();
    return r.contains('doc') || !RegExp(r'recep|rec\+|dispens|pharmac|hybrid').hasMatch(r);
  }

  PatientAllergies._();

  static const String field = 'allergies';

  // ── Entries ────────────────────────────────────────────────────────────────

  /// One key per allergy name, the same on every PC. Plain letters and digits only (a safe
  /// cloud field name), also for Urdu names.
  static String keyOf(String name) {
    final n = _plain(name).replaceAll(' ', '');
    var h = 0;
    for (final u in n.runes) {
      h = (h * 31 + u) % 1000000007;
    }
    return 'a${h}x${n.runes.length}';
  }

  static Map<String, Map<String, dynamic>> _entries(Object? raw) {
    if (raw is! Map) return {};
    return {
      for (final e in raw.entries)
        if (e.value is Map && ((e.value as Map)['name'] ?? '').toString().trim().isNotEmpty)
          e.key.toString(): (e.value as Map).map((k, v) => MapEntry(k.toString(), v)),
    };
  }

  static DateTime _at(Map e) =>
      DateTime.tryParse((e['at'] ?? '').toString())?.toUtc() ??
      DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  /// Two copies of the field joined: every entry of both, the newest one per allergy.
  /// Null when neither has any.
  static Map<String, dynamic>? join(Object? a, Object? b) {
    final out = _entries(a);
    _entries(b).forEach((k, e) {
      final cur = out[k];
      if (cur == null ||
          _at(e).isAfter(_at(cur)) ||
          (_at(e).isAtSameMomentAs(_at(cur)) && e['removed'] == true)) {
        out[k] = e;
      }
    });
    return out.isEmpty ? null : Map<String, dynamic>.from(out);
  }

  static HealthKind _kindOf(Map e) => e['kind'] == 'illness' ? HealthKind.illness : HealthKind.allergy;

  /// The allergies (or long-term illnesses) that count now, oldest first.
  /// [immune] true = the ones this person is known not to have.
  static List<PatientAllergy> of(Map? record, {HealthKind kind = HealthKind.allergy, bool immune = false}) {
    final live = _entries(record?[field])
        .entries
        .where((e) =>
            _kindOf(e.value) == kind &&
            (immune ? e.value['removed'] == true && e.value['immune'] == true : e.value['removed'] != true))
        .toList()
      ..sort((x, y) => _at(x.value).compareTo(_at(y.value)));
    return [
      for (final e in live)
        PatientAllergy(
          key: e.key,
          name: e.value['name'].toString().trim(),
          note: (e.value['note'] ?? '').toString().trim(),
          by: (e.value['by'] ?? '').toString().trim(),
          at: DateTime.tryParse((e.value['at'] ?? '').toString()),
          kind: kind,
          immune: immune,
        ),
    ];
  }

  static String entryKey(String name, HealthKind kind) =>
      '${kind == HealthKind.illness ? 'i' : ''}${keyOf(name)}';

  // ── Whose ──────────────────────────────────────────────────────────────────

  static PatientAllergyView forToken(Map? token) {
    final id = (token?['patientId'] ?? '').toString().trim();
    final hit = PatientLookup.forToken(token);
    if (hit == null) {
      final gone = id.isNotEmpty && PatientRecordRules.isDeleted(id);
      return PatientAllergyView(gone ? AllergyRecordState.removed : AllergyRecordState.noRecord, id, const []);
    }
    if (!hit.same) return PatientAllergyView(AllergyRecordState.otherPerson, id, const []);
    return PatientAllergyView(
        AllergyRecordState.ok, id, of(hit.record), of(hit.record, kind: HealthKind.illness),
        [for (final k in HealthKind.values) ...of(hit.record, kind: k, immune: true)]);
  }

  // ── Saving (this PC at once; the LAN and the cloud behind) ──────────────────

  /// [token] is the token (or patient) on the screen: it finds the record when the id is not the
  /// record's key, and a record is made from it when this PC has none.
  static Future<bool> add(String patientId, String name,
          {String note = '', HealthKind kind = HealthKind.allergy, Map? token}) =>
      _write(patientId, name.trim(), note: note.trim(), removed: false, kind: kind, token: token);

  static Future<bool> remove(String patientId, PatientAllergy a, {Map? token}) =>
      _write(patientId, a.name, note: a.note, removed: true, key: a.key, kind: a.kind, token: token);

  /// Writes what is known about one person: has it, immune, or not known (the entry is taken off).
  static Future<bool> setState(String patientId, String name, HealthState state,
          {String note = '', HealthKind kind = HealthKind.allergy, String? key, Map? token}) =>
      _write(patientId, name.trim(),
          note: state == HealthState.has ? note.trim() : '',
          removed: state != HealthState.has,
          immune: state == HealthState.immune,
          key: key,
          kind: kind,
          token: token);

  /// A record made from the token, for a patient this PC does not hold. Dated with the token's
  /// own time: wherever the full record exists it is newer and wins, only the allergy is added.
  static Map<String, dynamic>? _recordFromToken(String patientId, Map? token) {
    final name = TokenPatientRules.tokenName(token);
    if (token == null || patientId.isEmpty || name.isEmpty) return null;
    if (PatientRecordRules.isTokenNumber(patientId, token) || PatientRecordRules.isDeleted(patientId)) return null;
    final made = DateTime.tryParse((token['createdAt'] ?? '').toString());
    Object? pick(List<String> keys) {
      for (final k in keys) {
        final v = token[k];
        if (v != null && v.toString().trim().isNotEmpty) return v;
      }
      return null;
    }

    return {
      'patientId': patientId,
      'id': patientId,
      'name': name,
      'patientName': name,
      for (final f in const ['cnic', 'guardianCnic', 'isAdult', 'gender', 'age', 'phone'])
        if (pick([f, 'patient${f[0].toUpperCase()}${f.substring(1)}']) case final Object v) f: v,
      'branchId': (token['branchId'] ?? LocalStorageService.getActiveUserBranchId()).toString(),
      'updatedAt': (made ?? DateTime(2020)).toIso8601String(),
      'madeFromToken': (token['serial'] ?? '').toString(),
    };
  }

  static Future<bool> _write(String patientId, String name,
      {required String note,
      required bool removed,
      required HealthKind kind,
      bool immune = false,
      String? key,
      Map? token}) async {
    if (name.isEmpty) return false;
    final box = await LocalStorageService.ensureBoxOpen(LocalStorageService.patientsBox);
    // The record stays under its own key: an allergy never moves or renames a patient.
    dynamic stored;
    Map<String, dynamic>? record;
    final hit = PatientLookup.forToken(token ?? {'patientId': patientId});
    if (hit != null) {
      if (!hit.same) return false;
      stored = hit.key;
      record = hit.record;
    }
    final fresh = record == null;
    if (fresh) {
      record = _recordFromToken(patientId, token);
      if (record == null) return false;
      stored = LocalStorageService.getPatientKey(record);
      record['patientId'] = stored;
      record['id'] = stored;
    }
    final now = DateTime.now();
    final by = LocalStorageService.getActiveUsername();
    final role = LocalStorageService.getActiveUserRole();
    final entry = {
      'name': name,
      'note': note,
      'at': now.toUtc().toIso8601String(),
      'by': by,
      'role': role,
      'removed': removed,
      // Always written: the cloud joins the fields, an old `true` would stay.
      'immune': immune,
      if (kind == HealthKind.illness) 'kind': 'illness',
    };
    final id = (record['patientId'] ?? stored).toString();
    // A live patient whose old id is still on the deleted list: put right, or the other PCs
    // and the upload would drop this save.
    final back = PatientRecordRules.isDeleted(id);
    if (back) await PatientRecordRules.undelete(id);
    final next = <String, dynamic>{
      ...record,
      field: {
        ..._entries(record[field]),
        (key ?? entryKey(name, kind)): entry,
      },
      if (!fresh) 'updatedAt': now.toIso8601String(),
      if (back) 'restoredAt': now.toUtc().toIso8601String(),
      'pendingSync': true,
      'syncStatus': 'pending',
      'synced': false,
    };
    await box.put(stored, next);
    await box.flush();

    final branch = (next['branchId'] ?? LocalStorageService.getActiveUserBranchId()).toString();
    try {
      RealtimeManager()
          .sendMessage(RealtimeEvents.payload(type: RealtimeEvents.savePatient, branchId: branch, data: next));
    } catch (e, st) {
      logQuiet(e, st, 'patient_allergies#lan');
    }
    await LocalStorageService.enqueueSync({
      'type': 'save_patient',
      'branchId': branch,
      'entityId': id,
      'patientId': id,
      'data': next,
    });
    if (!LanFirestoreGate.isLanDesk) {
      unawaited(SyncService().triggerUpload(urgent: true).catchError((Object e, StackTrace st) {
        logQuiet(e, st, 'patient_allergies#upload');
      }));
    }
    await LocalStorageService.recordPatientAuditLog(
      branchId: branch,
      action: 'EDIT',
      patientId: id,
      patientName: LocalStorageService.resolveCanonicalPatientName(next),
      patientCnic: (next['cnic'] ?? next['patientCnic'] ?? next['guardianCnic'])?.toString(),
      performedBy: by,
      performedByRole: role,
      fieldChanges: [
        {
          'field': kind.label,
          'oldValue': removed && !immune ? name : '(empty)',
          'newValue': immune ? 'Immune to $name' : (removed ? 'Taken off' : (note.isEmpty ? name : '$name ($note)')),
        }
      ],
      reason: '${kind.label} ${immune ? 'marked immune' : (removed ? 'taken off' : 'added')}',
    );
    return true;
  }

  // ── Medicine check ─────────────────────────────────────────────────────────

  static String _plain(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ').trim();

  /// Words that say nothing about which medicine it is.
  static const Set<String> _noise = {
    'acid', 'sodium', 'potassium', 'hydrochloride', 'hcl', 'citrate', 'sulphate', 'sulfate', 'maleate',
    'tablet', 'tablets', 'tab', 'syrup', 'syp', 'capsule', 'capsules', 'cap', 'injection', 'inj', 'infusion',
    'cream', 'ointment', 'drop', 'drops', 'gel', 'lotion', 'suspension', 'solution', 'powder', 'forte', 'plus',
    'vitamin', 'allergy', 'allergic', 'medicine', 'medicines', 'medication', 'group', 'all', 'any', 'and', 'the',
    'with', 'from', 'eye', 'ear', 'nasal', 'oral', 'normal', 'water', 'sterile', 'disposable', 'drugs', 'drug',
  };

  /// Medicine groups where one allergy usually means care with the others.
  static final Map<String, RegExp> _groups = {
    'penicillin': RegExp(r'^(penicil\w*|amoxi\w*|amoxy\w*|augmentin|amclav|curam|calamox|'
        r'ampicil\w*|ampiclox|\w*cloxacil\w*|piperacil\w*|tazobactam|benzathine)$'),
    'cephalosporin': RegExp(r'^(cef\w{3,}|ceph\w{3,}|velosef|rocephin|oxidil)$'),
    'sulfa': RegExp(r'^(sul(f|ph)a(?!te)\w*|septran|cotrimoxazole|trimoxazole|trimethoprim)$'),
    'painkillers like aspirin': RegExp(r'^(aspirin|disprin|loprin|ibuprofen|brufen|\w*diclofenac|aceclofenac|'
        r'voltral|voltaren|dicloran|mefenamic|ponstan|naproxen|ketorolac|toradol|\w+oxicam|indomethacin|'
        r'celecoxib|flurbiprofen|ketoprofen|nsaids?)$'),
    'quinolone': RegExp(r'^(\w*floxacin|cipro|ciproxin|quinolones?)$'),
    'macrolide': RegExp(r'^(erythromycin|erythrocin|azithromycin|azomax|clarithromycin|klaricid|macrolides?)$'),
  };

  static final RegExp _startsWithDigit = RegExp(r'^\d');
  static final Map<String, Set<String>> _wordMemo = {};

  static Set<String> _words(String name) {
    final hit = _wordMemo[name];
    if (hit != null) return hit;
    final out = <String>{};
    for (final t in {name, MasterProformaService.cleanBrandToFormula(name)}) {
      for (final w in _plain(t).split(' ')) {
        if (w.runes.length >= 3 && !_noise.contains(w) && !_startsWithDigit.hasMatch(w)) out.add(w);
      }
    }
    if (_wordMemo.length > 2000) _wordMemo.clear();
    return _wordMemo[name] = out;
  }

  /// The same word, or a long word with one letter wrong, missing or extra.
  static bool _sameWord(String a, String b) {
    if (a == b) return true;
    if (a.length < 7 || b.length < 7 || (a.length - b.length).abs() > 1) return false;
    var i = 0;
    while (i < a.length && i < b.length && a[i] == b[i]) {
      i++;
    }
    final ra = a.substring(i), rb = b.substring(i);
    if (ra.length == rb.length) return ra.substring(1) == rb.substring(1);
    return ra.length > rb.length ? ra.substring(1) == rb : rb.substring(1) == ra;
  }

  /// The first allergy [med] (a prescription line) matches, or null.
  static AllergyHit? hitFor(Map med, List<PatientAllergy> allergies) {
    if (allergies.isEmpty) return null;
    final name = (med['name'] ?? med['medicineName'] ?? '').toString().trim();
    if (name.isEmpty) return null;
    final words = {..._words(name), ..._words((med['formula'] ?? '').toString())};
    AllergyHit? byGroup;
    for (final a in allergies) {
      final mine = _words(a.name);
      if (mine.isEmpty) {
        // e.g. "Vitamin C": nothing but common words, so the whole name is compared.
        if (_plain(a.name) == _plain(name)) return AllergyHit(medicine: name, allergy: a);
        continue;
      }
      if (mine.any((x) => words.any((y) => _sameWord(x, y)))) return AllergyHit(medicine: name, allergy: a);
      if (byGroup != null) continue;
      for (final g in _groups.entries) {
        if (mine.any(g.value.hasMatch) && words.any(g.value.hasMatch)) {
          byGroup = AllergyHit(medicine: name, allergy: a, group: g.key);
          break;
        }
      }
    }
    return byGroup;
  }

  static List<AllergyHit> hits(Iterable meds, List<PatientAllergy> allergies) => [
        for (final m in meds)
          if (m is Map)
            if (hitFor(m, allergies) case final AllergyHit h) h,
      ];
}
