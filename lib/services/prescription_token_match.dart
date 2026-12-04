// Fallback when a prescription's serial matches no token on this PC (2026-12-04).
//
// The serial is the normal link. When it finds nothing, the token of the SAME patient on the
// SAME visit day is used, but only when there is exactly one such token: two or more (or a
// patient id that is missing / "unknown_") means we cannot tell, and nothing is attached.
// Callers write the outcome to the sync log.

import 'camp_session_service.dart';

class PrescriptionTokenMatch {
  PrescriptionTokenMatch._();

  /// The real patient id of a token / prescription, or '' (missing or a placeholder).
  static String patientIdOf(Map m) {
    final inner = m['prescription'] is Map ? m['prescription'] as Map : const {};
    final raw = (m['patientId'] ?? inner['patientId'] ?? '').toString().trim().toLowerCase();
    if (raw.isEmpty || raw == 'null' || raw.startsWith('unknown')) return '';
    return raw;
  }

  /// Visit day as "ddMMyy": from the serial, else from a dateKey field (ddMMyy or yyyy-MM-dd).
  static String visitDateOf(Map m) {
    final serial = (m['serial'] ?? m['id'] ?? '').toString();
    final fromSerial = CampSessionService.getDateKeyFromSerial(serial);
    if (fromSerial.length == 6) return fromSerial;
    final dk = (m['dateKey'] ?? '').toString().trim();
    if (RegExp(r'^\d{6}$').hasMatch(dk)) return dk;
    final d = DateTime.tryParse(dk);
    if (d != null) {
      String two(int v) => v.toString().padLeft(2, '0');
      return '${two(d.day)}${two(d.month)}${two(d.year % 100)}';
    }
    return '';
  }

  /// The one token among [candidates] for the same patient on the same visit day as [rx],
  /// or null when there is none or more than one.
  static Map? pick(Map rx, Iterable<Map> candidates) {
    final pid = patientIdOf(rx);
    final day = visitDateOf(rx);
    if (pid.isEmpty || day.isEmpty) return null;
    Map? found;
    final seen = <String>{};
    for (final e in candidates) {
      if (patientIdOf(e) != pid || visitDateOf(e) != day) continue;
      final s = (e['serial'] ?? e['id'] ?? '').toString().trim().toLowerCase();
      if (!seen.add(s)) continue; // the same token stored under two keys
      if (found != null) return null; // two tokens: cannot tell which
      found = e;
    }
    return found;
  }
}
