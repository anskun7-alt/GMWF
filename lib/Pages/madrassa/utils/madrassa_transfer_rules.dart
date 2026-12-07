// Madrassa branch transfer: what the student takes along (DATA_MERGE_PLAN Step E.4, user
// 2026-12-05: "yes do them all").
//
// A transfer copied the student record under the new branch and DELETED the old branch's cloud
// document. Study progress went missing: the daily-log days stay under the old branch, so the
// new branch counted from the stale running counter, and a record passed in from a screen could
// lack the program / qaida lesson / lines before joining. Rules now:
// * lines follow the student by id (MadrassaHifzProgress reads every branch's logs);
// * the record keeps program, nazra flag, qaida lesson, lines before joining and the counter
//   (the stored copy fills what the screen's copy leaves blank or at 0);
// * the latest Sabqi / Manzil para (with how much was heard) and qaida lesson from the logs are
//   kept on the record (`positionAtTransfer`) and in the history line;
// * one history line (from → to, lines at transfer) is added to `auditLog` (no `status`, so the
//   fee rules do not read it as a status change);
// * the old branch's cloud document is MARKED `transferredTo` (nothing is deleted), and every
//   download / live listener skips a document that moved away ([isMovedAway]).

import 'package:hive/hive.dart';

import '../models/madrassa_hifz_progress.dart';

class MadrassaTransferRules {
  MadrassaTransferRules._();

  /// Study fields the new branch's record must keep.
  static const List<String> progressFields = [
    'program',
    'class',
    'isNazra',
    'prevHifzLines',
    'qaidaSabak',
    'qaidaCompleted',
    'currentLines',
    'hifzCompletionDate',
    'hifzStartDate',
  ];

  static const List<String> _positionFields = [
    'sabkiPara',
    'sabkiRatio',
    'manzilPara',
    'manzilRatio',
    'rukuPara',
    'ruku',
    'qaidaSabak',
  ];

  static bool _blank(Object? v) {
    if (v == null) return true;
    final s = v.toString().trim();
    return s.isEmpty || s == 'null' || s == '-';
  }

  static int _int(Object? v) => v is num ? v.toInt() : (int.tryParse((v ?? '').toString().trim()) ?? 0);

  /// The newest value of each study-position field for [studentId] in [days] (daily-log box
  /// entries: `<branch>__yyyy-MM-dd` → {studentId: entry}), from any branch. A para of 0 or a
  /// blank / "-" amount does not count as a position.
  static Map<String, dynamic> latestPosition(Iterable<MapEntry<dynamic, dynamic>> days, String studentId) {
    final id = studentId.contains('__std__') ? studentId.split('__std__').last.trim() : studentId.trim();
    final sorted = days.where((d) => d.value is Map && (d.value as Map)[id] is Map).toList()
      ..sort((a, b) => MadrassaHifzProgress.dayOfLogKey(b.key).compareTo(MadrassaHifzProgress.dayOfLogKey(a.key)));
    final out = <String, dynamic>{};
    for (final d in sorted) {
      final e = (d.value as Map)[id] as Map;
      for (final f in _positionFields) {
        if (out.containsKey(f)) continue;
        final v = e[f];
        if (_blank(v)) continue;
        if (f.endsWith('Para') && _int(v) <= 0) continue;
        if (f == 'qaidaSabak' && v.toString() == '0') continue;
        out[f] = v;
        out['${f}Day'] = MadrassaHifzProgress.dayOfLogKey(d.key);
      }
      if (out.keys.where((k) => !k.endsWith('Day')).length == _positionFields.length) break;
    }
    // Only the field values (with the day of the newest one) are kept.
    final values = {for (final f in _positionFields) if (out.containsKey(f)) f: out[f]};
    final newest = [for (final f in _positionFields) if (out['${f}Day'] != null) out['${f}Day'].toString()]..sort();
    if (newest.isNotEmpty) values['asOf'] = newest.last;
    return values;
  }

  /// The record saved under [to]: the stored copy, then the screen's copy ([given]) on top,
  /// with the study fields kept (a blank / 0 in [given] never replaces a stored value), the
  /// branch set to [to] and one history line added. [linesHere] = lines learnt in the daily
  /// logs (any branch), for the "lines at transfer" figure.
  static Map<String, dynamic> transferredRecord({
    required Map<String, dynamic>? stored,
    required Map<String, dynamic>? given,
    required String from,
    required String to,
    required int linesHere,
    required String by,
    Map<String, dynamic> position = const {},
    DateTime? now,
  }) {
    final at = (now ?? DateTime.now()).toIso8601String();
    final s = stored ?? const <String, dynamic>{};
    final g = given ?? const <String, dynamic>{};
    final out = <String, dynamic>{...s, ...g};

    for (final f in progressFields) {
      final gv = g[f];
      final sv = s[f];
      if (_blank(sv)) continue;
      if (f == 'currentLines' || f == 'prevHifzLines') {
        if (_int(gv) < _int(sv)) out[f] = sv;
      } else if (f == 'qaidaCompleted' || f == 'isNazra') {
        if (gv == null) out[f] = sv;
      } else if (_blank(gv)) {
        out[f] = sv;
      }
    }

    final total = MadrassaHifzProgress.total(out, linesHere);
    final history = <Map<String, dynamic>>[];
    final rawLog = (g['auditLog'] is List && (g['auditLog'] as List).length >= ((s['auditLog'] as List?)?.length ?? 0))
        ? g['auditLog']
        : s['auditLog'];
    if (rawLog is List) {
      history.addAll(rawLog.whereType<Map>().map((e) => Map<String, dynamic>.from(e)));
    }
    history.add({
      'type': 'branch_transfer',
      'date': at,
      'from': from,
      'to': to,
      'linesAtTransfer': total,
      'linesHere': linesHere,
      'prevHifzLines': MadrassaHifzProgress.linesBefore(out),
      if ((out['program'] ?? '').toString().trim().isNotEmpty) 'program': out['program'],
      for (final e in position.entries) e.key: e.value,
      'by': by,
      'reason': 'Transferred from ${from.toUpperCase()} to ${to.toUpperCase()} '
          '($total lines memorised at transfer)',
    });

    out
      ..['auditLog'] = history
      ..['branchId'] = to
      ..['transferredFrom'] = from
      ..['transferredAt'] = at
      // A student transferred back to a branch he once left must not stay marked there.
      ..['transferredTo'] = ''
      ..['lastUpdatedAt'] = at
      ..['syncStatus'] = 'pending';
    if (position.isNotEmpty) out['positionAtTransfer'] = Map<String, dynamic>.from(position);
    return out;
  }

  /// True when a cloud / LAN copy of a student read under [branch] has moved away: merged into
  /// another record, or transferred to another branch. [normalize] folds branch spellings.
  static bool isMovedAway(Map data, String branch, String Function(String) normalize) {
    if ((data['mergedInto'] ?? '').toString().trim().isNotEmpty) return true;
    final to = (data['transferredTo'] ?? '').toString().trim();
    if (to.isEmpty) return false;
    return normalize(to) != normalize(branch);
  }

  /// Lines learnt here for the transfer figure, from the open daily-log box.
  static int linesHere(Box? logs, String studentId) => MadrassaHifzProgress.linesHere(logs, studentId);
}
