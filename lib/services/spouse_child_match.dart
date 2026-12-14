// lib/services/spouse_child_match.dart
//
// Spouses share their children (user, 2026-12-14): a linked husband and wife show every
// child of both CNICs together. When one child seems to be saved twice — once on each
// spouse's CNIC, with the same or a similar name — reception is ASKED whether it is the same
// person:
//   • "Same person" goes into the family fix request; on approval the two records are merged
//     (PatientManage.mergeInto: the other record is copied, then deleted the normal way;
//     visits follow on this PC).
//   • "Different" is kept as a note on this PC so the question is not asked again for that
//     pair (nothing in the records changes).
// Similar = same letters (spaces / case ignored), one name inside the other, or 1–2 letters
// different (Ali / Aly, Fatima / Fatma), AND age within 2 years and the same gender where
// both are known.

import 'package:hive_flutter/hive_flutter.dart';

import 'family_name_rules.dart';

class SpouseChildPair {
  SpouseChildPair(this.a, this.b, this.aId, this.bId);

  /// [a] is on the searched family's CNIC, [b] on the spouse's.
  final Map<String, dynamic> a;
  final Map<String, dynamic> b;
  final String aId;
  final String bId;

  String get key => SpouseChildMatch.pairKey(aId, bId);
}

class SpouseChildMatch {
  SpouseChildMatch._();

  static const String _noteKey = 'spouse_child_not_same';

  static String pairKey(String a, String b) {
    final x = [a.trim().toLowerCase(), b.trim().toLowerCase()]..sort();
    return x.join('|');
  }

  static String idOf(Map p) => (p['patientId'] ?? p['id'] ?? '').toString();

  static int _distance(String s, String t) {
    if (s == t) return 0;
    if (s.isEmpty) return t.length;
    if (t.isEmpty) return s.length;
    var prev = List<int>.generate(t.length + 1, (i) => i);
    for (var i = 0; i < s.length; i++) {
      final cur = <int>[i + 1];
      for (var j = 0; j < t.length; j++) {
        final cost = s.codeUnitAt(i) == t.codeUnitAt(j) ? 0 : 1;
        cur.add([cur[j] + 1, prev[j + 1] + 1, prev[j] + cost].reduce((a, b) => a < b ? a : b));
      }
      prev = cur;
    }
    return prev.last;
  }

  /// Same or similar names (see the file note).
  static bool similarNames(String x, String y) {
    final a = FamilyNameRules.nameKey(x), b = FamilyNameRules.nameKey(y);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    final short = a.length <= b.length ? a : b, long = a.length <= b.length ? b : a;
    if (short.length >= 3 && long.contains(short)) return true;
    final allowed = long.length <= 5 ? 1 : 2;
    return _distance(a, b) <= allowed;
  }

  static int? _age(Map<String, dynamic> p) {
    final a = FamilyNameRules.ageInYears(p);
    return a > 0 ? a : null;
  }

  static String _gender(Map p) {
    final g = (p['gender'] ?? p['patientGender'] ?? '').toString().toLowerCase();
    return g.startsWith('f') ? 'f' : (g.startsWith('m') ? 'm' : '');
  }

  /// Could [a] and [b] be one child?
  static bool maybeSame(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (!similarNames(FamilyNameRules.nameOf(a), FamilyNameRules.nameOf(b))) return false;
    final ga = _gender(a), gb = _gender(b);
    if (ga.isNotEmpty && gb.isNotEmpty && ga != gb) return false;
    final aa = _age(a), ab = _age(b);
    if (aa != null && ab != null && (aa - ab).abs() > 2) return false;
    return true;
  }

  /// Pairs to ask about: one child of [own], one of [spouseKids], maybe the same, not
  /// already answered "different" on this PC. Each child is in at most one pair.
  static List<SpouseChildPair> pairs(List<Map<String, dynamic>> own, List<Map<String, dynamic>> spouseKids) {
    final notSame = notSameKeys();
    final used = <String>{};
    final out = <SpouseChildPair>[];
    for (final a in own) {
      final ida = idOf(a);
      if (ida.isEmpty || used.contains(ida)) continue;
      for (final b in spouseKids) {
        final idb = idOf(b);
        if (idb.isEmpty || used.contains(idb) || idb == ida) continue;
        if (notSame.contains(pairKey(ida, idb)) || !maybeSame(a, b)) continue;
        out.add(SpouseChildPair(a, b, ida, idb));
        used
          ..add(ida)
          ..add(idb);
        break;
      }
    }
    return out;
  }

  static Set<String> notSameKeys() {
    if (!Hive.isBoxOpen('app_settings')) return const {};
    final v = Hive.box('app_settings').get(_noteKey);
    return v is List ? v.map((e) => e.toString()).toSet() : <String>{};
  }

  /// "Different people": not asked again on this PC.
  static Future<void> markDifferent(String aId, String bId) async {
    if (!Hive.isBoxOpen('app_settings')) return;
    final keys = notSameKeys()..add(pairKey(aId, bId));
    await Hive.box('app_settings').put(_noteKey, keys.toList());
  }
}
