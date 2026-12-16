// The "injection only" visit (user, 2026-12-16). A patient who took 2 / 3 days of medicine and
// comes back within those days already has the medicine: reception can only ask for an
// injection visit, the doctor approves it if it is needed, and that token takes injections,
// drips and nebulization only, for one day. The medicine block itself stays until its last day.
//
// A full new visit within those days is an exception for an emergency only (an allergic
// reaction to the medicine, for example): reception says what happened, the doctor approves,
// and the old block ends.

import 'package:intl/intl.dart';

import '../pages/dispensary/dispensar/patient_form_helper.dart';
import 'stock/stock_reader.dart';

class InjectionVisit {
  InjectionVisit._();

  static const field = 'injectionOnly';

  /// Last day the medicine of the earlier visit covers (ISO date).
  static const untilField = 'medicineTakenUntil';

  /// Days of medicine the earlier visit gave.
  static const daysField = 'medicineTakenDays';

  /// Token number of the earlier visit.
  static const visitField = 'medicineTakenVisit';

  static const fields = [field, untilField, daysField, visitField];

  static bool isOn(Map? token) => token != null && token[field] == true;

  /// What the token carries, from the block ([LocalStorageService.isPatientBlockedByMedicine]).
  static Map<String, dynamic> tokenFields(Map? block) => block == null
      ? const {}
      : {
          field: true,
          if (block['lastBlockedDay'] != null) untilField: '${block['lastBlockedDay']}',
          if (block['daysCovered'] != null) daysField: block['daysCovered'],
          if ('${block['serial'] ?? ''}'.isNotEmpty) visitField: '${block['serial']}',
        };

  /// Whether an approval request is for a patient who still has medicine (requests of older
  /// builds carry only the block).
  static bool isRequest(Map? request) {
    if (isEmergency(request)) return false;
    final r = request?['restriction'];
    return request?[field] == true || (r is Map && r['lastBlockedDay'] != null);
  }

  /// "Already took 3 days of medicine (until 18-12-2026)." for a token, a block or a request.
  static String takenText(Map? source) {
    final r = source?['restriction'];
    final m = r is Map ? r : source;
    final days = int.tryParse('${m?[daysField] ?? m?['daysCovered'] ?? ''}') ?? 0;
    final until = DateTime.tryParse('${m?[untilField] ?? m?['lastBlockedDay'] ?? ''}');
    return 'Already took ${days > 1 ? '$days days of ' : ''}medicine'
        '${until == null ? '' : ' (until ${DateFormat('dd-MM-yyyy').format(until)})'}.';
  }

  static const emergencyField = 'emergency';
  static const emergencyReasonField = 'emergencyReason';

  /// Also inside `restriction`: the one part of a request every older build passes on whole.
  static bool isEmergency(Map? request) {
    final r = request?['restriction'];
    return request?[emergencyField] == true || (r is Map && r[emergencyField] == true);
  }

  static String emergencyReason(Map? request) {
    final r = request?['restriction'];
    return '${request?[emergencyReasonField] ?? (r is Map ? r[emergencyReasonField] : null) ?? ''}';
  }

  static const rule = 'Only an injection, drip or nebulization, for 1 day.';

  static bool mayGive(Map med) =>
      PatientFormHelper.isOneDayOnly(med) || StockMath.isDripSetItem(med) || StockMath.isCannulaItem(med);

  /// Names on the list this visit may not get (empty on a normal visit).
  static List<String> notAllowed(Map? token, Iterable<dynamic> meds) => !isOn(token)
      ? const []
      : [
          for (final m in meds)
            if (m is Map && !mayGive(m)) '${m['name'] ?? 'Medicine'}',
        ];

  /// Why the list cannot be saved or dispensed, or null.
  static String? refusal(Map? token, Iterable<dynamic> meds) {
    final names = notAllowed(token, meds);
    return names.isEmpty ? null : '${takenText(token)} Take off: ${names.join(', ')}. $rule';
  }
}
