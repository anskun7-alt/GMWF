import 'local_storage_service.dart';

/// One rule for the patient fields that are stored under several names.
///
/// Older builds, LAN messages, cloud documents and ~50 screens each read a different
/// alias (`name` / `patientName` / `fullName`, `cnic` / `patientCnic`, …), so every alias
/// stays stored. The copies must always hold the SAME value: a record with
/// `patientName: "Humna Shahid"` and an empty `name` showed two different names.
///
/// - [canonical] reads one field (first filled alias, fixed priority).
/// - [withAliases] / [fillAliases] write that one value into every alias of each group.
/// - [applyEdit] merges an edit: an alias set in the edit wins for its whole group,
///   so a stale old alias can never come back.
///
/// Values are never invented: a group with no filled alias stays as it is.
/// A child's own CNIC is never taken from `guardianCnic` (§4e), and a child CNIC equal
/// to the guardian's is not copied between aliases.
class PatientFields {
  PatientFields._();

  static const String name = 'name';
  static const String cnic = 'cnic';
  static const String dob = 'dob';
  static const String age = 'age';
  static const String gender = 'gender';
  static const String phone = 'phone';

  /// Alias groups in read priority (first filled wins). Every key here is written
  /// whenever its group has a value.
  static const Map<String, List<String>> groups = {
    name: ['name', 'patientName', 'fullName'],
    cnic: ['cnic', 'patientCnic'],
    dob: ['dob', 'dateOfBirth'],
    age: ['age', 'patientAge'],
    gender: ['gender', 'patientGender'],
    phone: ['phone'],
  };

  /// Read-only aliases: read after the stored ones, and updated only when a record
  /// already carries them (never added, so stored / sent records gain no new keys).
  static const Map<String, List<String>> extraAliases = {
    phone: ['patientPhone', 'contactNumber', 'mobile', 'contact'],
  };

  static List<String> _readOrder(String field) =>
      [...?groups[field], ...?extraAliases[field]];

  static bool isBlank(dynamic v) {
    if (v == null) return true;
    final s = v.toString().trim();
    if (s.isEmpty) return true;
    final lower = s.toLowerCase();
    return s == '0' ||
        s == '-' ||
        lower == 'null' ||
        lower == 'n/a' ||
        lower == 'none' ||
        lower == 'unknown' ||
        lower == 'unknown patient';
  }

  static String _digits(dynamic v) => (v ?? '').toString().replaceAll(RegExp(r'\D'), '');

  static bool _isChild(Map<String, dynamic> p) => LocalStorageService.isChildPatientRecord(p);

  /// A child's "own CNIC" value that is really the guardian's: never used / copied.
  static bool _isGuardianCnicOnChild(Map<String, dynamic> p, dynamic v) {
    if (!_isChild(p)) return false;
    final g = _digits(p['guardianCnic'] ?? p['guardian_cnic']);
    final pidG = _digits((p['patientId'] ?? p['id'] ?? '').toString().split('_child_').first);
    final d = _digits(v);
    return d.isNotEmpty && (d == g || (pidG.length == 13 && d == pidG));
  }

  /// Raw value (not stringified) of [field]: first filled alias, fixed priority.
  /// Names use [LocalStorageService.resolveCanonicalPatientName] (child-name repair rules).
  static dynamic canonicalRaw(Map<String, dynamic>? p, String field) {
    if (p == null || p.isEmpty) return null;
    if (field == name) {
      final n = LocalStorageService.resolveCanonicalPatientName(p);
      return n.isEmpty ? null : n;
    }
    for (final k in _readOrder(field)) {
      final v = p[k];
      if (isBlank(v)) continue;
      if (field == cnic && _isGuardianCnicOnChild(p, v)) continue;
      return v is String ? v.trim() : v;
    }
    return null;
  }

  /// Display / compare value of [field] ('' when no alias is filled).
  static String canonical(Map<String, dynamic>? p, String field) =>
      (canonicalRaw(p, field) ?? '').toString().trim();

  static void _setGroup(Map<String, dynamic> p, String field, dynamic value) {
    for (final k in groups[field]!) {
      p[k] = value;
    }
    for (final k in extraAliases[field] ?? const <String>[]) {
      if (p.containsKey(k)) p[k] = value;
    }
  }

  /// Writes [value] into every alias of [field] on [p] (in place). Blank values are ignored.
  static void set(Map<String, dynamic> p, String field, dynamic value) {
    if (isBlank(value)) return;
    _setGroup(p, field, value is String ? value.trim() : value);
  }

  /// In place: every alias group gets its canonical value. Returns true if anything changed.
  static bool fillAliases(Map<String, dynamic> p) {
    var changed = false;
    for (final field in groups.keys) {
      final v = canonicalRaw(p, field);
      if (v == null) continue; // all empty: stays empty
      for (final k in [...groups[field]!, ...?extraAliases[field]]) {
        final isExtra = !groups[field]!.contains(k);
        if (isExtra && !p.containsKey(k)) continue;
        if (p[k]?.toString().trim() != v.toString().trim() || (p[k] == null)) {
          p[k] = v;
          changed = true;
        }
      }
    }
    return changed;
  }

  /// Copy of [p] where every alias group holds one value.
  static Map<String, dynamic> withAliases(Map<String, dynamic> p) {
    final out = Map<String, dynamic>.from(p);
    fillAliases(out);
    return out;
  }

  /// Merges [updates] over [existing]. For each group, an alias filled in [updates] wins
  /// over every alias of [existing] (a stale `patientName` can no longer beat a new `name`).
  /// When [updates] holds several aliases of one group that disagree (a caller spread the
  /// old record and changed one key), the one that differs from the old value wins.
  /// A group set ONLY to blanks in [updates] is cleared in every alias (never the name,
  /// which a blank can never clear). All groups are then aligned.
  static Map<String, dynamic> applyEdit(Map<String, dynamic>? existing, Map<String, dynamic> updates) {
    final old = existing == null ? <String, dynamic>{} : Map<String, dynamic>.from(existing);
    final out = <String, dynamic>{...old, ...updates};
    for (final field in groups.keys) {
      final winner = editWinner(old, updates, field);
      if (winner != null) {
        _setGroup(out, field, winner);
      } else if (field == name) {
        final oldName = canonicalRaw(old, name);
        if (oldName != null && _readOrder(name).any(updates.containsKey)) _setGroup(out, name, oldName);
      } else {
        // The edit cleared the field on purpose (e.g. phone ''): clear every alias, so an
        // old alias cannot bring the value back. Names are never cleared this way.
        final cleared = _readOrder(field).where(updates.containsKey).toList();
        if (cleared.isNotEmpty) _setGroup(out, field, updates[cleared.first]);
      }
    }
    fillAliases(out);
    return out;
  }

  /// The value [updates] sets for [field], judged against [existing] (null = not set).
  static dynamic editWinner(Map<String, dynamic>? existing, Map<String, dynamic> updates, String field) {
    final oldCanon = existing == null ? '' : canonical(existing, field);
    String norm(dynamic v) => field == name
        ? v.toString().trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')
        : (field == cnic ? _digits(v) : v.toString().trim().toLowerCase());
    dynamic first;
    for (final k in _readOrder(field)) {
      if (!updates.containsKey(k)) continue;
      final v = updates[k];
      if (isBlank(v)) continue;
      if (field == cnic && _isGuardianCnicOnChild({...?existing, ...updates}, v)) continue;
      final val = v is String ? v.trim() : v;
      if (oldCanon.isNotEmpty && norm(val) != norm(oldCanon)) return val;
      first ??= val;
    }
    return first;
  }

  /// In place on an incoming copy: each group in [incoming] is set to its edit winner
  /// (judged against [existing]), so a later merge cannot mix new and stale aliases.
  static void alignIncoming(Map<String, dynamic>? existing, Map<String, dynamic> incoming) {
    final snapshot = Map<String, dynamic>.from(incoming);
    for (final field in groups.keys) {
      if (field == name) continue; // names: the save path's own rename rule handles them
      final w = editWinner(existing, snapshot, field);
      if (w != null) _setGroup(incoming, field, w);
    }
  }
}
