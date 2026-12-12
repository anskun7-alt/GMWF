// lib/services/vitals/sugar_rules.dart
//
// Sugar test type (plan docs/VITALS_SUGAR_AND_INJECTION_DETAILS_PLAN_2026-12-11.md, Part A).
// Reception picks which test the figure is (fasting / random / 2 h after a meal / HbA1c),
// so the doctor can tell whether 160 is high. Asked only where the branch switch is on
// (`BranchDeskSettings.careDetailsOn`); a saved type is shown everywhere.
//
// Stored on the token's vitals: `sugarType` (fbs / rbs / pp2 / hba1c), `sugarUnit`
// (mg/dL / %), `diabetic` (true when the patient is a known diabetic). `sugar` stays the
// figure as text, so older builds and screens still show it.
//
// Ranges (common clinical cut-offs, to be confirmed by the doctors, plan question 1):
//   FBS:          < 70 LOW · 70–99 normal · 100–125 WATCH · ≥ 126 HIGH
//   RBS / 2-h PP: < 70 LOW · < 140 normal · 140–199 WATCH · ≥ 200 HIGH
//   HbA1c (%):    < 5.7 normal · 5.7–6.4 WATCH · ≥ 6.5 HIGH

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive/hive.dart';

enum SugarLevel { low, normal, watch, high, unknown }

/// "Known diabetic" remembered per patient on this PC (box `patient_care_flags`, key =
/// individual patient id), so reception sees it pre-ticked at the next visit (plan §7).
/// Written when a token is issued; also true when the token's own vitals say so.
class DiabeticMemory {
  DiabeticMemory._();

  static const String boxName = 'patient_care_flags';

  static Future<void> ensureOpen() async {
    try {
      if (!Hive.isBoxOpen(boxName)) await Hive.openBox(boxName);
    } catch (e, st) {
      logQuiet(e, st, 'sugar_rules#open');
    }
  }

  static String _key(String patientId) => patientId.trim().toLowerCase();

  static bool isKnown(String? patientId, [Map? record]) {
    if (record?['knownDiabetic'] == true) return true;
    if (patientId == null || patientId.trim().isEmpty || !Hive.isBoxOpen(boxName)) return false;
    final v = Hive.box(boxName).get(_key(patientId));
    return v is Map && v['diabetic'] == true;
  }

  static Future<void> remember(String? patientId, bool diabetic) async {
    if (patientId == null || patientId.trim().isEmpty) return;
    await ensureOpen();
    if (!Hive.isBoxOpen(boxName)) return;
    try {
      final box = Hive.box(boxName);
      final k = _key(patientId);
      final old = box.get(k);
      if (old is Map && old['diabetic'] == diabetic) return;
      await box.put(k, {'diabetic': diabetic, 'at': DateTime.now().toIso8601String()});
    } catch (e, st) {
      logQuiet(e, st, 'sugar_rules#remember');
    }
  }
}

class SugarRules {
  SugarRules._();

  static const String fbs = 'fbs';
  static const String rbs = 'rbs';
  static const String pp2 = 'pp2';
  static const String hba1c = 'hba1c';

  /// The order reception sees them in; RBS is the default.
  static const List<String> types = [rbs, fbs, pp2, hba1c];

  static const String mgdl = 'mg/dL';
  static const String percent = '%';

  /// A stored type read safely ("FBS", "fasting", "PP" …); null when unknown / absent.
  static String? normalize(Object? raw) {
    final s = (raw ?? '').toString().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    if (s.isEmpty) return null;
    if (s == 'fbs' || s == 'f' || s.startsWith('fast')) return fbs;
    if (s == 'rbs' || s == 'r' || s.startsWith('rand')) return rbs;
    if (s == 'pp2' || s == 'pp' || s == 'p' || s == '2hpp' || s.startsWith('post')) return pp2;
    if (s.startsWith('hba1c') || s == 'a1c') return hba1c;
    return null;
  }

  /// Short form shown beside the figure: FBS / RBS / 2-h PP / HbA1c.
  static String short(String? type) => switch (normalize(type)) {
        fbs => 'FBS',
        rbs => 'RBS',
        pp2 => '2-h PP',
        hba1c => 'HbA1c',
        _ => '',
      };

  /// Plain words: Fasting / Random / 2 h after a meal / HbA1c.
  static String plain(String? type) => switch (normalize(type)) {
        fbs => 'Fasting',
        rbs => 'Random',
        pp2 => '2 h after a meal',
        hba1c => 'HbA1c (3-month average)',
        _ => '',
      };

  static String unitFor(String? type) => normalize(type) == hba1c ? percent : mgdl;

  /// The key typed in the sugar box that picks a type (R / F / P), or null.
  static String? typeForKey(String ch) => switch (ch.toLowerCase()) {
        'r' => rbs,
        'f' => fbs,
        'p' => pp2,
        'h' || 'a' => hba1c,
        _ => null,
      };

  static double? _value(Object? raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toUpperCase() == 'N/A' || s == '-') return null;
    return double.tryParse(s.replaceAll(RegExp(r'[^\d.]'), ''));
  }

  /// The level of [raw] for [type]. No type (old tokens): the random-test ranges, as the
  /// sugar tile always used.
  static SugarLevel levelOf(Object? raw, String? type) {
    final v = _value(raw);
    if (v == null) return SugarLevel.unknown;
    switch (normalize(type)) {
      case hba1c:
        if (v >= 6.5) return SugarLevel.high;
        if (v >= 5.7) return SugarLevel.watch;
        return SugarLevel.normal;
      case fbs:
        if (v < 70) return SugarLevel.low;
        if (v >= 126) return SugarLevel.high;
        if (v >= 100) return SugarLevel.watch;
        return SugarLevel.normal;
      default:
        if (v < 70) return SugarLevel.low;
        if (v >= 200) return SugarLevel.high;
        if (v >= 140) return SugarLevel.watch;
        return SugarLevel.normal;
    }
  }

  /// A short sentence for reception while typing: "High for fasting" / "Normal (random)".
  static String hint(Object? raw, String? type) {
    final what = plain(type).toLowerCase();
    final of = what.isEmpty ? '' : ' for ${normalize(type) == hba1c ? 'HbA1c' : what}';
    return switch (levelOf(raw, type)) {
      SugarLevel.low => 'Low$of',
      SugarLevel.normal => 'Normal$of',
      SugarLevel.watch => 'A little high$of',
      SugarLevel.high => 'High$of',
      SugarLevel.unknown => '',
    };
  }

  /// One line for the PDF / history: "182 mg/dL (Fasting)"; empty when no figure.
  static String line(Object? raw, Object? type) {
    final v = (raw ?? '').toString().trim();
    if (v.isEmpty || v.toUpperCase() == 'N/A') return '';
    final t = normalize(type);
    final unit = unitFor(t);
    final withUnit = v.toLowerCase().contains('mg') || v.contains('%') ? v : '$v $unit';
    return t == null ? withUnit : '$withUnit (${plain(t)})';
  }

  /// Whether a figure is plausible for its type (blocks typos like 9 or 1200).
  static bool isPlausible(Object? raw, String? type) {
    final v = _value(raw);
    if (v == null) return false;
    return normalize(type) == hba1c ? (v >= 3 && v <= 20) : (v >= 20 && v <= 900);
  }
}
