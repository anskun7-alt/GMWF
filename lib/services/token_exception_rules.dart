// Asking the doctor for a token a patient could not get otherwise: the two kinds, what each
// branch allows (Branches management, user 2026-12-16: "we should be able to enable or disable
// these any time"), and when a second request makes no sense.

import 'package:hive/hive.dart';

import 'branch_desk_settings.dart';

enum TokenException {
  /// Emergency, or any other second visit on one day.
  newVisit(DeskSetting.newVisitRule),

  /// A patient who still has medicine comes for an injection.
  injection(DeskSetting.injectionVisitRule);

  const TokenException(this.setting);
  final DeskSetting setting;
}

class TokenExceptionRules {
  TokenExceptionRules._();

  /// Why reception cannot ask now, or null. [tokens] = the patient's regular tokens of today.
  /// One visit must be finished before another is asked for: without this, a patient whose
  /// approved extra token was still waiting could be asked for again at once.
  static String? cannotAsk(Iterable<Map> tokens, String Function(String serial) display) {
    for (final t in tokens) {
      if (!isOpen(t)) continue;
      return 'Token #${display('${t['serial'] ?? ''}')} of this patient is still waiting for the doctor. '
          'No new request is needed.';
    }
    return null;
  }

  /// Whether a token still waits for the doctor.
  static bool isOpen(Map t) {
    final s = '${t['status'] ?? ''}'.toLowerCase().trim();
    if (const {'completed', 'prescribed', 'dispensed', 'skipped', 'cancelled'}.contains(s)) return false;
    if ('${t['dispenseStatus'] ?? ''}'.toLowerCase().trim() == 'dispensed') return false;
    final p = t['prescription'];
    return !(p is Map &&
        ((p['prescriptions'] is List && (p['prescriptions'] as List).isNotEmpty) || p['completedAt'] != null));
  }

  /// The request for this patient the doctor has not answered yet (id), so choosing the patient
  /// again does not offer to ask a second time. Only the last half hour: an answer this PC never
  /// heard of must not keep the button off.
  static String? openRequest(Set<String> patientIds, {DateTime? now}) {
    if (!Hive.isBoxOpen('local_edit_requests')) return null;
    final since = (now ?? DateTime.now()).subtract(const Duration(minutes: 30));
    for (final v in Hive.box('local_edit_requests').values) {
      if (v is! Map || v['requestType'] != 'token_exception') continue;
      if ('${v['status']}'.toLowerCase() != 'pending' || !patientIds.contains('${v['patientId']}')) continue;
      final at = DateTime.tryParse('${v['requestedAt']}');
      if (at != null && at.isAfter(since)) return '${v['id'] ?? v['requestId']}';
    }
    return null;
  }
}
