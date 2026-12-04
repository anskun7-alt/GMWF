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
  static String requestBranchOf(Map data, String screenBranch, {String fallback = 'gujrat'}) {
    bool real(String s) => s.isNotEmpty && s != 'all' && s != 'global' && s != 'null';
    final own = (data['branchId'] ?? '').toString().trim();
    if (real(own.toLowerCase())) return own;
    final screen = screenBranch.trim();
    if (real(screen.toLowerCase())) return screen;
    return fallback;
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
