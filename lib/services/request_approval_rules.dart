// lib/services/request_approval_rules.dart
//
// Pure rules for deciding requests (2026-12-04). Used by the Requests screen, Med Inventory
// and the LAN server, and tested in sandbox/request_approval_fixes_test.dart.

class RequestApprovalRules {
  RequestApprovalRules._();

  /// LAN events the server already queues (as save_edit_request) when it stores the request;
  /// the generic queue step must skip them or each request is uploaded twice.
  static const Set<String> requestEventsQueuedOnSave = {
    'request_created',
    'save_inventory_edit_request',
    'save_token_reversal_request',
    'workflow_request',
  };

  /// The request's own branch. The screen's branch only when the request has none, and never
  /// 'all' / 'global' (a write to branches/all/... reaches no one).
  /// Old rule, kept for callers that only need a label: it GUESSES [fallback] when nothing
  /// is known. Anything that applies or uploads a decision uses [certainBranchOf] instead.
  static String requestBranchOf(Map data, String screenBranch, {String fallback = 'gujrat'}) {
    bool real(String s) => s.isNotEmpty && s != 'all' && s != 'global' && s != 'null';
    final own = (data['branchId'] ?? '').toString().trim();
    if (real(own.toLowerCase())) return own;
    final screen = screenBranch.trim();
    if (real(screen.toLowerCase())) return screen;
    return fallback;
  }

  /// Shown to the approver when a request's branch cannot be known for certain.
  static const String noBranchMessage =
      'This request does not say which branch it belongs to, so nothing was changed. '
      'Open the Requests screen for the right branch, or ask the requester to send it again.';

  static bool _realBranch(String s) {
    final b = s.toLowerCase().trim();
    return b.isNotEmpty && b != 'all' && b != 'global' && b != 'null' && b != 'undefined';
  }

  /// The branch a decision on [data] applies to, or null when it cannot be known for
  /// certain (2026-12-07; it used to fall back to Gujrat). In order:
  ///  1. the request's own `branchId`;
  ///  2. [cloudBranch]: the branch document the request was read from;
  ///  3. the request's own batch / pool (`pool` = "branch/camp", or `branchId`, on the
  ///     request, its items or its original record) when they all name one branch;
  ///  4. the requester's user record ([requesterBranch], by `requestedBy`), when that
  ///     user belongs to one real branch;
  ///  5. the screen's branch, when the screen is open for one real branch (a branch PC
  ///     only ever lists its own branch's requests).
  /// Never a guess: with the screen on "all" and nothing above, the answer is null and
  /// the caller refuses with [noBranchMessage].
  static String? certainBranchOf(
    Map data, {
    String screenBranch = '',
    String? cloudBranch,
    String? Function(String requesterId)? requesterBranch,
  }) {
    final own = (data['branchId'] ?? '').toString().trim();
    if (_realBranch(own)) return own;

    final cloud = (cloudBranch ?? '').trim();
    if (_realBranch(cloud)) return cloud;

    final named = <String>{};
    void take(Object? record) {
      if (record is! Map) return;
      final pool = (record['pool'] ?? '').toString().trim();
      final fromPool = pool.split('/').first.trim().toLowerCase();
      if (_realBranch(fromPool)) named.add(fromPool);
      final b = (record['branchId'] ?? '').toString().trim().toLowerCase();
      if (_realBranch(b)) named.add(b);
    }

    take({'pool': data['pool']});
    for (final k in const ['draftItems', 'items']) {
      final list = data[k];
      if (list is List) list.forEach(take);
    }
    for (final k in const ['originalData', 'originalItem', 'draftData', 'proposedData', 'item']) {
      take(data[k]);
    }
    if (named.length == 1) return named.single;
    if (named.length > 1) return null; // the request's own records disagree: not certain

    if (requesterBranch != null) {
      for (final k in const ['requestedBy', 'requester', 'requesterId', 'createdBy']) {
        final id = (data[k] ?? '').toString().trim();
        if (id.isEmpty) continue;
        final b = (requesterBranch(id) ?? '').trim();
        // An HQ account works across branches: its record names no branch for certain.
        if (_realBranch(b) && b.toLowerCase() != 'hq') return b;
      }
    }

    final screen = screenBranch.trim();
    if (_realBranch(screen)) return screen;
    return null;
  }

  /// Ids of requests that have a decided copy (approved / rejected / acknowledged…) in
  /// any of the stored [copies] (key → record, from both request boxes). The Pending tab
  /// leaves these out even when another stored copy still says pending: the decided copy
  /// wins. Display only; nothing is deleted.
  static Set<String> decidedRequestIds(Iterable<MapEntry<dynamic, dynamic>> copies) {
    final decided = <String>{};
    for (final e in copies) {
      final v = e.value;
      if (v is! Map) continue;
      final s = (v['status'] ?? '').toString().toLowerCase().trim();
      if (s.isEmpty || s == 'pending') continue;
      decided.add(e.key.toString());
      for (final k in const ['requestId', 'id']) {
        final id = (v[k] ?? '').toString().trim();
        if (id.isNotEmpty) decided.add(id);
      }
    }
    return decided;
  }

  /// A restock ALERT: a restock request that carries no medicines. There is nothing to
  /// approve; it is acknowledged.
  static bool isRestockAlert(Map data, String requestType, String collection) {
    final t = requestType.toLowerCase().trim();
    if (collection != 'restock_requests' && t != 'restock' && t != 'restock_alert') return false;
    if (t != 'add_stock' && t != 'restock' && t != 'restock_alert') return false;
    bool hasItems(Object? v) => v is List && v.isNotEmpty;
    return !hasItems(data['draftItems']) && !hasItems(data['items']);
  }

  /// Cloud collection for a decision: the message's own, else restock_requests when the
  /// request is a restock one, else edit_requests.
  static String decisionCollection(Object? collection, {required bool inRestockBox}) {
    final c = (collection ?? '').toString().trim();
    if (c.isNotEmpty) return c;
    return inRestockBox ? 'restock_requests' : 'edit_requests';
  }

  static String _norm(Object? v) => (v ?? '').toString().toLowerCase().replaceAll(RegExp(r'\s+'), '');

  /// An approved stock edit keeps the batch id unless the medicine itself changed (name,
  /// form or strength). Quantity, expiry, barcode and other details are saved on the same
  /// batch; rebuilding the id (with a camp or expiry in it) replaced the batch.
  /// [oldItem] = the batch as stored now (null when this PC does not hold it: keep the id).
  static bool editKeepsBatchId(Map? oldItem, {required String name, required String type, required String dose}) {
    if (oldItem == null) return true;
    final sameName = _norm(oldItem['name']) == _norm(name);
    final sameType = _norm(oldItem['type']) == _norm(type);
    final oldDose = _norm(oldItem['dose']);
    final newDose = _norm(dose);
    final sameDose = oldDose == newDose || oldDose.isEmpty || newDose.isEmpty;
    return sameName && sameType && sameDose;
  }

  /// The batch an approved delete removes: the id the requester picked ('oldId' / 'id' /
  /// 'medicineId'), with a 'stock:' prefix dropped; null when the request has none.
  static String? deleteBatchIdOf(Map item) {
    for (final k in const ['oldId', 'medicineId', 'id', '_docId']) {
      var s = (item[k] ?? '').toString().trim();
      if (s.startsWith('stock:')) s = s.substring(6);
      if (s.isNotEmpty && s != 'null') return s;
    }
    return null;
  }
}

/// Short forms used by the Requests screen.
String requestBranchOf(Map data, String screenBranch) => RequestApprovalRules.requestBranchOf(data, screenBranch);
bool isRestockAlert(Map data, String requestType, String collection) =>
    RequestApprovalRules.isRestockAlert(data, requestType, collection);
