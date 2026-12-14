// lib/services/vitals/injection_admin.dart
//
// How an injection or a drip is given (plan docs/VITALS_SUGAR_AND_INJECTION_DETAILS_PLAN_2026-12-11.md,
// Part B). The doctor sets it on the medicine line; the dispenser / nurse sees it as one line
// ("IM · Shoulder (deltoid) R · mix with Lignocaine 1% 2 ml"); the prescription PDF prints it.
//
// Stored on the prescription line as one map `admin`:
//   {route, site, side, diluent, diluentMl, intoDrip, mixWith, rate, rateUnit}
// All fields optional. Older builds keep the extra map and ignore it. Asked only where the
// branch switch is on (`BranchDeskSettings.careDetailsOn`); a saved map is shown everywhere.
//
// Checks only WARN (never block) and are general: the list of safe / unsafe drug mixes must
// come from the doctors (plan question 3); nothing here claims a mix is compatible.
//
// [DoctorChoiceMemory] remembers each doctor's choices per medicine (adult / child apart) on
// this PC and pre-fills the usual one (plan §8): the doctor's own choice once picked at least
// 2 of their last 5 times, else the most-used choice on this PC (all doctors). A choice that
// showed a warning is never learned.

import 'package:gmwf/utils/quiet_log.dart';
import 'package:hive/hive.dart';

enum AdminKind { injection, drip, none }

class AdminChoice {
  const AdminChoice(this.value, this.short, this.plain);
  final String value;
  final String short;
  final String plain;
}

class InjectionAdmin {
  InjectionAdmin._();

  static const String field = 'admin';

  // ── What the line is ─────────────────────────────────────────────────────

  static const _devices = ['syringe', 'needle', 'cannula', 'drip set', 'dripset', 'giving set', 'i.v set', 'iv set', 'nebul'];
  static const _dripWords = ['infusion', 'drip', 'i/v fluid', 'iv fluid', 'normal saline', 'ringer', 'dextrose', 'd/w', 'dns'];

  /// Whether a line is an injection, a drip (infusion fluid) or neither (tablets, devices…).
  static AdminKind kindOf(Map m) {
    final t = (m['type'] ?? m['dosageForm'] ?? '').toString().toLowerCase();
    final n = (m['name'] ?? '').toString().toLowerCase();
    final both = '$t $n';
    if (_devices.any(both.contains)) return AdminKind.none;
    if (_dripWords.any(t.contains) || (t.isEmpty && _dripWords.any(n.contains)) ||
        RegExp(r'\b(ns|rl|d5w|d10|dns)\b').hasMatch(n) && (t.contains('inf') || t.isEmpty)) {
      return AdminKind.drip;
    }
    if (t.contains('inj') || t.contains('ampoule') || t.contains('vial') || n.startsWith('inj')) {
      return AdminKind.injection;
    }
    return AdminKind.none;
  }

  static bool takesAdmin(Map m) => kindOf(m) != AdminKind.none;

  // ── Choices ──────────────────────────────────────────────────────────────

  static const routes = [
    AdminChoice('im', 'IM', 'Into muscle'),
    AdminChoice('iv', 'IV', 'Into vein'),
    AdminChoice('iv_slow', 'IV slow', 'Into vein, slowly'),
    AdminChoice('sc', 'SC', 'Under the skin'),
    AdminChoice('id', 'ID', 'Into the skin'),
    AdminChoice('drip', 'In drip', 'Added to a drip'),
  ];

  static const sites = [
    AdminChoice('deltoid', 'Shoulder', 'Shoulder (deltoid)'),
    AdminChoice('gluteal', 'Hip', 'Hip (gluteal)'),
    AdminChoice('thigh', 'Thigh', 'Thigh (vastus lateralis)'),
    AdminChoice('abdomen', 'Abdomen', 'Abdomen'),
    AdminChoice('forearm', 'Forearm', 'Forearm'),
  ];

  static const sides = [AdminChoice('l', 'L', 'Left'), AdminChoice('r', 'R', 'Right')];

  static const diluents = [
    AdminChoice('wfi', 'WFI', 'Water for injection'),
    AdminChoice('ns', 'NS', 'Normal saline 0.9%'),
    AdminChoice('ligno', 'Ligno 1%', 'Lignocaine 1%'),
  ];

  static const diluentMls = ['1', '2', '3.5', '5', '10'];

  static const rateUnits = [
    AdminChoice('dpm', 'drops/min', 'drops a minute'),
    AdminChoice('min', 'min', 'minutes'),
    AdminChoice('h', 'h', 'hours'),
    AdminChoice('fast', 'Fast', 'fast (stat)'),
  ];

  static AdminChoice? _find(List<AdminChoice> list, Object? v) {
    final s = (v ?? '').toString().toLowerCase().trim();
    if (s.isEmpty) return null;
    for (final c in list) {
      if (c.value == s) return c;
    }
    return null;
  }

  /// Sites that make sense for a route (IM: muscles; SC: abdomen, shoulder, thigh; ID: forearm).
  static List<AdminChoice> sitesFor(String? route) => switch (route) {
        'im' => [sites[0], sites[1], sites[2]],
        'sc' => [sites[3], sites[0], sites[2]],
        'id' => [sites[4]],
        _ => const [],
      };

  // ── Reading the map ──────────────────────────────────────────────────────

  /// The `admin` map of a line, cleaned (empty values removed); empty when none.
  static Map<String, dynamic> of(Map m) {
    final raw = m[field];
    if (raw is! Map) return {};
    final out = <String, dynamic>{};
    raw.forEach((k, v) {
      final s = (v ?? '').toString().trim();
      if (s.isNotEmpty && s != 'null') out[k.toString()] = v is num ? v : s;
    });
    return out;
  }

  static bool has(Map m) => of(m).isNotEmpty;

  // ── Text ─────────────────────────────────────────────────────────────────

  /// Short first part (Dose column / PDF): "IM · Shoulder R", "IV slow", "Into NS 100 ml".
  static String routeText(Map admin, {bool plainWords = false}) {
    final route = _find(routes, admin['route']);
    final parts = <String>[];
    if (route?.value == 'drip' || (admin['intoDrip'] ?? '').toString().isNotEmpty) {
      final d = (admin['intoDrip'] ?? '').toString().trim();
      parts.add(d.isEmpty ? (plainWords ? 'Added to the drip' : 'In drip') : 'Into $d');
    } else if (route != null) {
      parts.add(plainWords ? '${route.short} (${route.plain.toLowerCase()})' : route.short);
    }
    final site = _find(sites, admin['site']);
    final side = _find(sides, admin['side']);
    if (site != null) parts.add('${plainWords ? site.plain : site.short}${side == null ? '' : ' ${side.short}'}');
    return parts.join(' · ');
  }

  /// Second part (When column): "Ligno 1% 2 ml", "40 drops/min", "same syringe as Dexa".
  static String extraText(Map admin, {bool plainWords = false}) {
    final parts = <String>[];
    final dil = _find(diluents, admin['diluent']);
    final ml = (admin['diluentMl'] ?? '').toString().trim();
    if (dil != null) parts.add('${plainWords ? 'mix with ${dil.plain}' : dil.short}${ml.isEmpty ? '' : ' $ml ml'}');
    final mix = (admin['mixWith'] ?? '').toString().trim();
    if (mix.isNotEmpty) parts.add(plainWords ? 'same syringe as $mix' : '+ $mix');
    final unit = _find(rateUnits, admin['rateUnit']);
    final rate = (admin['rate'] ?? '').toString().trim();
    if (unit?.value == 'fast') {
      parts.add(plainWords ? 'run fast' : 'Fast');
    } else if (unit != null && rate.isNotEmpty) {
      parts.add(unit.value == 'dpm' ? '$rate drops/min' : 'over $rate ${unit.short}');
    }
    return parts.join(' · ');
  }

  /// The whole line, for the dispenser card and the PDF.
  static String line(Map admin, {bool plainWords = true}) =>
      [routeText(admin, plainWords: plainWords), extraText(admin, plainWords: plainWords)]
          .where((s) => s.isNotEmpty)
          .join(' · ');

  // ── One syringe for two injections (user, 2026-12-12) ────────────────────
  // A line with `mixWith` goes into the SAME syringe as the line it names: it has no route /
  // site of its own (it takes the other line's), and the pair uses one syringe + one needle.

  /// The line [line] is mixed into (named by its `mixWith`), or null.
  static Map? partnerOf(Map line, List lines) {
    final mix = (of(line)['mixWith'] ?? '').toString().trim().toLowerCase();
    if (mix.isEmpty) return null;
    for (final o in lines) {
      if (o is Map && !identical(o, line) && labelOf(o).toLowerCase() == mix) return o;
    }
    return null;
  }

  /// [line]'s details with route / site / side taken from the line it is mixed into.
  static Map<String, dynamic> effectiveOf(Map line, List lines) {
    final own = of(line);
    final p = partnerOf(line, lines);
    if (p == null) return own;
    final pa = of(p);
    return {
      ...own,
      for (final k in const ['route', 'site', 'side', 'intoDrip'])
        if ((own[k] ?? '').toString().isEmpty && (pa[k] ?? '').toString().isNotEmpty) k: pa[k],
    };
  }

  /// Labels of the other lines that go into [line]'s syringe.
  static List<String> mixedInto(Map line, List lines) {
    final me = labelOf(line).toLowerCase();
    return [
      for (final o in lines)
        if (o is Map && !identical(o, line) &&
            (of(o)['mixWith'] ?? '').toString().trim().toLowerCase() == me)
          labelOf(o),
    ];
  }

  /// The full line for the dispenser / PDF, knowing the other lines (mixes shown both ways).
  static String lineIn(Map line, List lines) {
    final text = InjectionAdmin.line(effectiveOf(line, lines));
    final others = mixedInto(line, lines);
    if (others.isEmpty) return text;
    final withText = '${others.join(' + ')} in the same syringe';
    return text.isEmpty ? withText : '$text · $withText';
  }

  static String _medKey(Map m) {
    String n(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');
    return '${n(m['name'])}|${n(m['type'])}|${n(m['dose'] ?? m['dosage'])}';
  }

  /// One medicine (same name, form and strength; spaces and capitals ignored).
  static bool sameMedicine(Map a, Map b) {
    final ka = _medKey(a), kb = _medKey(b);
    return !ka.startsWith('|') && ka == kb;
  }

  /// Names of medicines listed more than once (user, 2026-12-12: "same medicine is added twice").
  static List<String> duplicateLines(List lines) {
    final seen = <String, int>{};
    final names = <String, String>{};
    for (final l in lines) {
      if (l is! Map) continue;
      final k = _medKey(l);
      if (k.startsWith('|')) continue;
      seen[k] = (seen[k] ?? 0) + 1;
      names[k] = labelOf(l);
    }
    return [for (final e in seen.entries) if (e.value > 1) names[e.key]!];
  }

  /// Why [line] cannot go into [target]'s syringe, or null when it can (user, 2026-12-14: the
  /// doctor set B-12 into Paracetamol AND Paracetamol into B-12, so no injection had a route
  /// or a place). One injection is the main one; the others go into it, never into each other.
  static String? cannotMix(Map line, Map target, List lines) {
    if (identical(line, target)) return 'An injection cannot go into its own syringe.';
    final me = labelOf(line).toLowerCase();
    final targetMix = (of(target)['mixWith'] ?? '').toString().trim().toLowerCase();
    if (targetMix.isNotEmpty && targetMix == me) {
      return '${labelOf(target)} is already set to go into this one. Change that one first.';
    }
    if (targetMix.isNotEmpty) {
      final main = partnerOf(target, lines);
      return '${labelOf(target)} goes into ${main == null ? 'another' : labelOf(main)}\'s syringe: '
          'pick ${main == null ? 'that one' : labelOf(main)} instead.';
    }
    final intoMe = mixedInto(line, lines);
    if (intoMe.isNotEmpty) {
      return '${intoMe.join(' + ')} already go${intoMe.length == 1 ? 'es' : ''} into this one. '
          'Unlink ${intoMe.length == 1 ? 'it' : 'them'} first.';
    }
    return null;
  }

  /// Every wrong "same syringe" setting in a prescription: two injections pointing at each
  /// other, a chain (A into B into C), or a name that is not on the prescription. Save and
  /// Update refuse while this is not empty.
  static List<String> mixProblems(List lines) {
    final out = <String>[];
    final seen = <String>{};
    for (final l in lines) {
      if (l is! Map) continue;
      final mix = (of(l)['mixWith'] ?? '').toString().trim();
      if (mix.isEmpty) continue;
      final t = partnerOf(l, lines);
      if (t == null) {
        out.add('${labelOf(l)} is set to go into "$mix", which is not on this prescription.');
        continue;
      }
      final tMix = (of(t)['mixWith'] ?? '').toString().trim();
      if (tMix.isEmpty) continue;
      final key = ([labelOf(l), labelOf(t)]..sort()).join('|');
      if (tMix.toLowerCase() == labelOf(l).toLowerCase()) {
        if (seen.add(key)) {
          out.add('${labelOf(l)} and ${labelOf(t)} are each set to go into the other\'s syringe, '
              'so neither has a route or a place.');
        }
      } else if (seen.add(key)) {
        out.add('${labelOf(l)} goes into ${labelOf(t)}, which itself goes into another syringe.');
      }
    }
    return out;
  }

  /// Lines named in [mixProblems]: the pairs to give separately with one tap.
  static List<Map> mixProblemLines(List lines) => [
        for (final l in lines)
          if (l is Map && (of(l)['mixWith'] ?? '').toString().trim().isNotEmpty) ...[
            if (partnerOf(l, lines) == null || (of(partnerOf(l, lines)!)['mixWith'] ?? '').toString().trim().isNotEmpty) l,
          ],
      ];

  /// "Give separately": clears the wrong same-syringe settings so every injection is on its own.
  static void clearMixProblems(List lines) {
    for (final l in mixProblemLines(lines)) {
      final a = l[field];
      if (a is Map) {
        final next = Map<String, dynamic>.from(a)..remove('mixWith');
        if (next.isEmpty) {
          l.remove(field);
        } else {
          l[field] = next;
        }
      }
    }
  }

  /// Syringe number for every line that shares a syringe ("Syringe 1" on both lines of a pair),
  /// in list order. Lines on their own are not in the map.
  static Map<Map, int> syringeGroups(List lines) {
    final out = Map<Map, int>.identity();
    var next = 1;
    for (final o in lines) {
      if (o is! Map) continue;
      final p = partnerOf(o, lines);
      if (p == null) continue;
      final g = out[p] ?? out[o] ?? next++;
      out[p] = g;
      out[o] = g;
    }
    return out;
  }

  /// Injections that share another line's syringe (each saves one syringe and one needle).
  static int sharedSyringes(List lines) {
    var n = 0;
    for (final o in lines) {
      if (o is Map && partnerOf(o, lines) != null) n++;
    }
    return n;
  }

  /// Label of a prescription line, used for "into drip" / "same syringe" links.
  static String labelOf(Map m) {
    final n = (m['name'] ?? '').toString().trim();
    final d = (m['dose'] ?? m['dosage'] ?? '').toString().trim();
    return d.isEmpty || n.toLowerCase().contains(d.toLowerCase()) ? n : '$n $d';
  }

  // ── Checks (warn, never block) ───────────────────────────────────────────

  static double? _mlOf(Map m) {
    final s = '${m['dose'] ?? ''} ${m['name'] ?? ''}'.toLowerCase();
    final match = RegExp(r'(\d+(?:\.\d+)?)\s*(?:ml|cc)\b').firstMatch(s);
    return match == null ? null : double.tryParse(match.group(1)!);
  }

  /// Plain warnings for [admin] on [line] for a patient aged [ageYears] (null = unknown).
  static List<String> warnings(Map line, Map admin, {int? ageYears}) {
    final out = <String>[];
    final route = (admin['route'] ?? '').toString();
    final site = (admin['site'] ?? '').toString();
    final text = '${line['name'] ?? ''} ${line['dose'] ?? ''}'.toLowerCase();
    final child = ageYears != null && ageYears < 12;
    if ((route == 'iv' || route == 'iv_slow' || route == 'drip') &&
        (text.contains('depo') || text.contains('oily') || text.contains('penicillin g benz') || text.contains('benzathine'))) {
      out.add('This injection is usually given into the muscle only. Check before giving it into a vein.');
    }
    if (site.isNotEmpty && route.isEmpty) out.add('A site is set but no route (IM / SC / ID).');
    if (site == 'gluteal' && ageYears != null && ageYears < 2) {
      out.add('Under 2 years: the thigh is preferred over the hip.');
    }
    final ml = _mlOf(line);
    final dil = double.tryParse((admin['diluentMl'] ?? '').toString());
    final total = (ml ?? 0) + (route == 'im' && dil != null ? dil : 0);
    if (route == 'im' && site == 'deltoid' && total > (child ? 1 : 2)) {
      out.add('The shoulder takes up to ${child ? '1 ml for a child' : '2 ml'}. Use the thigh or hip, or split the dose.');
    }
    if ((admin['mixWith'] ?? '').toString().isNotEmpty) {
      out.add('Two medicines in one syringe: make sure the doctors\' list says this mix is safe.');
    }
    return out;
  }
}

/// Each doctor's usual way of giving a medicine, learned on this PC (plan §8).
class DoctorChoiceMemory {
  DoctorChoiceMemory._();

  static const String boxName = 'doctor_choice_memory';
  static const int _keep = 5;

  static Box? get _box => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;

  static Future<void> ensureOpen() async {
    try {
      if (!Hive.isBoxOpen(boxName)) await Hive.openBox(boxName);
    } catch (e, st) {
      logQuiet(e, st, 'injection_admin#open');
    }
  }

  /// The key of a medicine: catalogue code, else name + form + strength; child / adult apart.
  static String medicineKey(Map m, {required bool child}) {
    final code = (m['code'] ?? m['medicineCode'] ?? m['barcode'] ?? '').toString().trim().toLowerCase();
    final base = code.isNotEmpty && code != 'null'
        ? code
        : [m['name'], m['type'], m['dose']].map((e) => (e ?? '').toString().trim().toLowerCase()).join('|');
    return '${child ? 'c' : 'a'}::$base';
  }

  static String _sig(Map admin) {
    final keys = admin.keys.where((k) => k != 'intoDrip' && k != 'mixWith').map((e) => e.toString()).toList()..sort();
    return keys.map((k) => '$k=${admin[k]}').join(';');
  }

  /// Remembers a saved choice, unless it showed a warning.
  static Future<void> learn(String doctorId, String medKey, Map admin, {bool warned = false}) async {
    if (warned || admin.isEmpty) return;
    await ensureOpen();
    final box = _box;
    if (box == null) return;
    try {
      final clean = Map<String, dynamic>.from(admin)..remove('intoDrip')..remove('mixWith');
      if (clean.isEmpty) return;
      final entry = {'sig': _sig(clean), 'admin': clean, 'at': DateTime.now().toIso8601String()};
      for (final who in [doctorId.trim().toLowerCase(), '*']) {
        if (who.isEmpty) continue;
        final k = '$who::$medKey';
        final list = (box.get(k) as List?)?.whereType<Map>().toList() ?? [];
        list.insert(0, entry);
        await box.put(k, list.take(who == '*' ? 20 : _keep).toList());
      }
    } catch (e, st) {
      logQuiet(e, st, 'injection_admin#learn');
    }
  }

  /// The pre-fill for [medKey]: the doctor's own (2 of last 5), else this PC's most used
  /// (at least 2 times), else null. [own] tells which one it was.
  static ({Map<String, dynamic> admin, bool own, int times, int of})? usual(String doctorId, String medKey) {
    final box = _box;
    if (box == null) return null;
    ({Map<String, dynamic> admin, bool own, int times, int of})? pick(String who, bool own) {
      final list = (box.get('$who::$medKey') as List?)?.whereType<Map>().toList() ?? const [];
      if (list.isEmpty) return null;
      final counts = <String, int>{};
      for (final e in list) {
        counts[e['sig'].toString()] = (counts[e['sig'].toString()] ?? 0) + 1;
      }
      final best = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
      if (best.value < 2) return null;
      final admin = list.firstWhere((e) => e['sig'].toString() == best.key)['admin'];
      if (admin is! Map) return null;
      return (admin: Map<String, dynamic>.from(admin), own: own, times: best.value, of: list.length);
    }

    try {
      final d = doctorId.trim().toLowerCase();
      return (d.isEmpty ? null : pick(d, true)) ?? pick('*', false);
    } catch (e, st) {
      logQuiet(e, st, 'injection_admin#usual');
      return null;
    }
  }

  /// "Forget this": clears what was learned for [medKey] (this doctor and this PC).
  static Future<void> forget(String doctorId, String medKey) async {
    final box = _box;
    if (box == null) return;
    await box.delete('${doctorId.trim().toLowerCase()}::$medKey');
    await box.delete('*::$medKey');
  }
}
