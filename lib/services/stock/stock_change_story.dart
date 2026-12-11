// lib/services/stock/stock_change_story.dart
//
// The batch window's "What happened" list in plain words (user, 2026-12-10: "explaining what
// did which user did and on whose request who approved"). Display only.
//
// A stock movement keeps only the person whose PC applied it (`by`). When the change came
// from an approved request (edit, merge, new stock), the person who ASKED and the reason are
// on the request, not on the movement. The request is found here by batch id + the time it
// was decided (within [matchWindow] of the movement), so nothing new is sent or stored.

import 'stock_month_book.dart';
import 'stock_movement.dart';

class StockChangeStory {
  const StockChangeStory({
    required this.what,
    required this.doneBy,
    this.askedBy = '',
    this.approvedBy = '',
    this.reason = '',
    this.token = '',
    this.fromRequest = false,
  });

  /// One plain sentence: "Added to the shelf", "Given to a patient", "Figure set by an approved edit".
  final String what;

  /// Whose PC made the change (for an approval: the approver).
  final String doneBy;

  /// Who asked for it (approved requests only).
  final String askedBy;

  /// Who approved it (approved requests only).
  final String approvedBy;

  final String reason;

  /// Patient token for a dispense.
  final String token;

  final bool fromRequest;

  /// How far apart the movement and the request's decision may be.
  static const Duration matchWindow = Duration(minutes: 10);

  static String _s(Object? v) {
    final t = (v ?? '').toString().trim();
    return t == 'null' ? '' : t;
  }

  static final RegExp _uidLike = RegExp(r'^[A-Za-z0-9_\-]{20,}$');

  static String _name(List<Object?> candidates) {
    for (final v in candidates) {
      final s = _s(v);
      if (s.isNotEmpty && !_uidLike.hasMatch(s)) return s;
    }
    return '';
  }

  static DateTime? _time(Object? v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
    final s = _s(v);
    if (s.isEmpty) return null;
    final ms = int.tryParse(s);
    if (ms != null && ms > 1000000000000) return DateTime.fromMillisecondsSinceEpoch(ms);
    try {
      // Firestore Timestamp kept as an object with toDate().
      final dyn = v as dynamic;
      if (s.startsWith('Timestamp')) return dyn.toDate() as DateTime;
    } catch (_) {
      // Not a Timestamp: read as text below.
    }
    return DateTime.tryParse(s);
  }

  /// Every batch id a request names.
  static Set<String> batchIdsOf(Map r) {
    final out = <String>{};
    void add(Object? v) {
      final s = _s(v);
      if (s.isNotEmpty) out.add(s);
    }

    add(r['docId']);
    add(r['medicineId']);
    final merge = r['merge'];
    if (merge is Map) {
      add(merge['fromId']);
      add(merge['intoId']);
    }
    for (final k in ['items', 'draftItems']) {
      final list = r[k];
      if (list is List) {
        for (final it in list.whereType<Map>()) {
          add(it['medicineId']);
          add(it['oldId']);
          add(it['docId']);
          add(it['batchId']);
        }
      }
    }
    final sa = r['stockAdd'];
    if (sa is Map && sa['lines'] is List) {
      for (final it in (sa['lines'] as List).whereType<Map>()) {
        add(it['medicineId']);
        add(it['batchId']);
        add(it['newId']);
      }
    }
    return out;
  }

  static bool _approved(Map r) {
    final s = _s(r['status']).toLowerCase();
    final d = _s(r['decision']).toLowerCase();
    return s == 'approved' || d == 'approved' || d == 'approve';
  }

  static DateTime? decidedAt(Map r) => _time(r['reviewedAt']) ?? _time(r['approvedAt']);

  /// Movements that only exist because someone approved a request.
  static bool cameFromApproval(StockMovement m) {
    if (StockMonthBook.isMergeMove(m)) return true;
    final ref = m.ref.toLowerCase();
    return ref.contains('approved') || ref.contains('approval') || ref.contains('request');
  }

  /// The approved request behind [m], when one is on this PC.
  static Map? requestFor(StockMovement m, Iterable<Map> requests) {
    if (!cameFromApproval(m)) return null;
    Map? best;
    Duration? bestGap;
    for (final r in requests) {
      if (!_approved(r)) continue;
      final at = decidedAt(r);
      if (at == null) continue;
      final ids = batchIdsOf(r);
      final hit = ids.contains(m.medicineId) || ids.any((x) => x.endsWith(m.medicineId) || m.medicineId.endsWith(x));
      if (!hit) continue;
      final gap = at.toUtc().difference(m.at.toUtc()).abs();
      if (gap > matchWindow) continue;
      if (bestGap == null || gap < bestGap) {
        best = r;
        bestGap = gap;
      }
    }
    return best;
  }

  static String _what(StockMovement m, Map? req) {
    final ref = m.ref.toLowerCase();
    if (StockMonthBook.isMergeMove(m)) {
      return m.delta >= 0 ? 'Merged in: moved here from another batch' : 'Merged out: moved into another batch';
    }
    switch (m.kind) {
      case StockMoveKind.restock:
        if (req != null || ref.contains('approved stock request')) return 'New stock added after approval';
        return 'New stock added to the shelf';
      case StockMoveKind.dispense:
        return 'Given to a patient';
      case StockMoveKind.returned:
        return 'Returned to the shelf';
      case StockMoveKind.count:
        if (req != null || ref.contains('approved')) {
          return 'Figure changed by an approved edit (${m.delta >= 0 ? 'up' : 'down'})';
        }
        if (ref.contains('check')) return 'Corrected by the automatic stock check';
        return 'Shelf counted: figure set to the count (${m.delta >= 0 ? 'up' : 'down'})';
      case StockMoveKind.adjust:
        return m.delta >= 0 ? 'Corrected up' : 'Corrected down';
    }
  }

  /// The story of one movement.
  static StockChangeStory of(StockMovement m, Iterable<Map> requests) {
    final req = requestFor(m, requests);
    final token = m.kind == StockMoveKind.dispense ? m.ref.split('|').first.trim() : '';
    if (req == null) {
      var reason = '';
      final ref = m.ref.trim();
      if (m.kind != StockMoveKind.dispense && !StockMonthBook.isMergeMove(m) && ref.isNotEmpty) {
        final l = ref.toLowerCase();
        if (l != 'stock count' && !l.startsWith('proforma') && l != 'initial') reason = ref;
      }
      return StockChangeStory(what: _what(m, null), doneBy: m.by, token: token, reason: reason);
    }
    final asked = _name([req['requesterName'], req['requestedByName'], req['requester'], req['requestedBy']]);
    final approved = _name([req['reviewedByName'], req['approvedByName'], req['reviewedBy'], req['approvedBy']]);
    return StockChangeStory(
      what: _what(m, req),
      doneBy: m.by,
      askedBy: asked,
      approvedBy: approved.isNotEmpty ? approved : m.by,
      reason: _s(req['reason']).isNotEmpty ? _s(req['reason']) : _s(req['notes']),
      fromRequest: true,
    );
  }

  /// Short "who" lines for a table cell.
  List<String> whoLines() {
    if (fromRequest) {
      return [
        if (askedBy.isNotEmpty) 'Asked by $askedBy',
        if (approvedBy.isNotEmpty) 'Approved by $approvedBy',
        if (askedBy.isEmpty && approvedBy.isEmpty && doneBy.isNotEmpty) 'By $doneBy',
      ];
    }
    return [
      if (doneBy.isNotEmpty) (token.isNotEmpty ? 'Dispensed by $doneBy' : 'By $doneBy') else 'Not recorded',
      if (token.isNotEmpty) 'Token $token',
    ];
  }
}
