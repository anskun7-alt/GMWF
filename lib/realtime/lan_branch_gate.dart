// lib/realtime/lan_branch_gate.dart
//
// User, 2026-12-09: "the dispensary servers will be working only for their own branch".
// The Gujrat LAN server took every message any desk sent it, forwarded it to every desk on the
// LAN and uploaded it. A record that named no branch was filed under the SERVER's branch
// (LanServer replaced the desk's branch with its own in `_senderBranch`), so another branch's
// token / patient was uploaded as Gujrat's.
//
// Rules (pure, so they can be tested):
//  * A desk logged in to ANOTHER branch may not connect (HQ Manager / Chairman / CEO may).
//  * A record of this server's branch (or one of its camps) is taken as before.
//  * A record naming another branch is held (also from an HQ account: the server uploads
//    only its own branch). An HQ desk may still connect and work on this branch.
//  * A record naming no branch takes the DESK's own branch when that is this server's
//    branch (a non-HQ desk with no branch yet can only be this branch's). From an HQ
//    account with no branch of its own it is held (never guessed).
//  * 'all' / 'global' messages (proforma access, catalogue) are app-wide: unchanged.
//  * Held = kept in the box [heldBox] on the server PC, logged, acknowledged (the desk keeps
//    its own copy), never saved into the branch's data, forwarded or uploaded.
//  * Control messages (identify, ping, ACKs, catch-up requests…) are never gated.

import '../services/branch_scope.dart';
import '../services/request_cloud_feed.dart';
import '../services/serial_branch.dart';

enum LanBranchVerdict {
  /// This branch's record: saved, forwarded and uploaded as before.
  accept,


  /// Not this branch's record, or a record whose branch is not certain: held, not used.
  hold,
}

class LanBranchDecision {
  final LanBranchVerdict verdict;

  /// The branch the record belongs to ('' when held for an unknown branch).
  final String branch;

  /// Why (for the log).
  final String reason;

  const LanBranchDecision(this.verdict, this.branch, this.reason);

  bool get held => verdict == LanBranchVerdict.hold;
  bool get forward => verdict == LanBranchVerdict.accept;
}

class LanBranchGate {
  LanBranchGate._();

  /// Box on the server PC holding refused records (nothing is deleted).
  static const String heldBox = 'lan_other_branch_held';

  /// Server → desk, sent before closing the socket of a desk of another branch. New event:
  /// older desks ignore it (they just see the socket close and try again later).
  static const String deskRefusedEvent = 'lan_branch_refused';

  /// Close code for a refused desk (dart:io allows 3000–4999).
  static const int deskRefusedCloseCode = 4009;

  static bool _wild(String b) =>
      b.isEmpty || b == 'all' || b == 'global' || b == 'hq' || b == 'default' || b == 'null' || b == 'none';

  static String _norm(String? b) => (b ?? '').toLowerCase().trim();

  /// Control / housekeeping messages that carry no branch record. Never gated.
  static const Set<String> controlEvents = {
    'identify',
    'identified',
    'ping',
    'pong',
    'message_ack',
    'ack_serials',
    'ack_stock_items',
    'request_catch_up',
    'request_full_lan_sync',
    'get_connected_clients',
    'connected_clients_response',
    'force_sync_upload',
    'force_all_users_cloud_sync',
    'server_catchup_completed',
    'event_log_position',
    'request_event_log',
    'version_mismatch',
    'stress_test',
    'stress_test_token',
    'client_heartbeat',
    'heartbeat',
    'typing',
    'presence',
  };

  /// Whether [branch] is [serverBranch] or one of its camps / spellings.
  static bool sameBranch(String? branch, String serverBranch) {
    final b = _norm(branch);
    final s = _norm(serverBranch);
    if (_wild(b) || _wild(s)) return false;
    if (b == s) return true;
    if (RequestCloudFeed.canonicalBranch(b) == RequestCloudFeed.canonicalBranch(s)) return true;
    return BranchScope.isHomeBranch(b, home: s);
  }

  /// The branch a LAN message names (top level first, then its data).
  static String messageBranch(Map message) {
    for (final f in const ['branchId', 'branch', 'branch_id']) {
      final v = _norm(message[f]?.toString());
      if (v.isNotEmpty) return v;
    }
    final d = message['data'];
    if (d is Map) {
      for (final f in const ['branchId', 'branch', 'branch_id']) {
        final v = _norm(d[f]?.toString());
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  static Object? _serialOf(Map m) => m['serial'] ?? (m['data'] is Map ? (m['data'] as Map)['serial'] : null);

  static bool _tokenFits(Map m, String branch) => SerialBranch.fits(_serialOf(m), branch);

  static String _innerBranch(Map m) => m['data'] is Map ? _norm((m['data'] as Map)['branchId']?.toString()) : '';

  /// May a desk logged in to [deskBranch] with [role] use this server?
  /// A server with no branch set, an HQ account, or a desk whose branch is not known yet (no
  /// login) is let in; its records are still gated one by one.
  static bool deskMayConnect({required String? serverBranch, required String? deskBranch, String? role}) {
    final s = _norm(serverBranch);
    final d = _norm(deskBranch);
    if (_wild(s)) return true;
    if (BranchScope.canAccessOtherBranches(role ?? '')) return true;
    if (_wild(d)) return true;
    return sameBranch(d, s);
  }

  /// What the server does with a record message [message] of [eventType] from a desk logged
  /// in to [deskBranch] with [role].
  static LanBranchDecision decide({
    required String? serverBranch,
    required String? eventType,
    required Map message,
    String? deskBranch,
    String? role,
  }) {
    final s = _norm(serverBranch);
    final type = _norm(eventType);
    final msgBranch = messageBranch(message);
    if (_wild(s) || type.isEmpty || controlEvents.contains(type)) {
      return LanBranchDecision(LanBranchVerdict.accept, msgBranch.isEmpty ? s : msgBranch, 'not gated');
    }
    final hq = BranchScope.canAccessOtherBranches(role ?? '');
    // The branch written on the outside is the screen's; the record inside and the token's own
    // number say whose it really is (2026-12-16: Jalal Pur Jattan tokens were taken as Gujrat's).
    if (!_tokenFits(message, s)) {
      return LanBranchDecision(LanBranchVerdict.hold, SerialBranch.ownerOf(_serialOf(message)) ?? '',
          'token ${_serialOf(message)} is not a $s token');
    }
    final inner = _innerBranch(message);
    if (!BranchScope.crossBranchTypes.contains(type) &&
        !_wild(inner) && sameBranch(msgBranch, s) && !sameBranch(inner, s)) {
      return LanBranchDecision(LanBranchVerdict.hold, inner, 'sent as $msgBranch but the record is $inner');
    }
    if (msgBranch == 'all' || msgBranch == 'global') {
      // App-wide messages (proforma access, catalogue…): unchanged, not a branch record.
      return LanBranchDecision(LanBranchVerdict.accept, msgBranch, 'app-wide');
    }
    if (_wild(msgBranch)) {
      final d = _norm(deskBranch);
      if (sameBranch(d, s)) return LanBranchDecision(LanBranchVerdict.accept, s, 'no branch: desk is $d');
      if (_wild(d) && !hq) {
        // A desk of this server with no branch of its own (old build, not logged in yet).
        // Only HQ accounts can work for any branch, so for anyone else this server's branch
        // is the only one it can be.
        return LanBranchDecision(LanBranchVerdict.accept, s, 'no branch: non-HQ desk on this server');
      }
      return LanBranchDecision(LanBranchVerdict.hold, '',
          'no branch on the record; desk branch "${d.isEmpty ? 'unknown' : d}"${hq ? ' (HQ account)' : ''}');
    }
    if (sameBranch(msgBranch, s)) return LanBranchDecision(LanBranchVerdict.accept, msgBranch, 'own branch');
    // Even from an HQ account: this server uploads only its own branch (its own sign-in is
    // this branch's), so another branch's record would only sit unsent in its queue.
    return LanBranchDecision(LanBranchVerdict.hold, msgBranch,
        'record of branch $msgBranch on the $s server${hq ? ' (HQ account)' : ''}');
  }

  /// Whether the server forwards [message] to a desk logged in to [deskBranch] (catch-up and
  /// live routing). A record of another branch is never sent to this branch's desks.
  static bool forwardTo({required String? serverBranch, required Map message, String? deskBranch}) {
    final s = _norm(serverBranch);
    final b = messageBranch(message);
    if (!_wild(s) && !_tokenFits(message, s)) return false;
    if (_wild(s) || _wild(b)) return true;
    return sameBranch(b, s);
  }
}
