// The "still has medicine" block a 2 / 3-day visit puts on a patient, kept in step with the
// prescription that made it.
//
// Before: a block was only ever made, never ended. When the doctor changed a 2-day visit to one
// day, the old block stayed and reception refused the patient a token the next day. And an old
// 2-day copy re-sent over the LAN made the block again, counted from that moment.

import 'package:hive/hive.dart';

import '../utils/quiet_log.dart';
import 'camp_session_service.dart';
import 'local_storage_service.dart';

class MedicineBlock {
  MedicineBlock._();

  static DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Makes, changes or ends the block of [prescription]'s patient.
  ///
  /// The newer of [prescription] and the one stored on this PC decides, so an older copy that
  /// is sent again never counts, whether or not the save has finished. [patient]: whose block it is, when the prescription's own patient
  /// fields are not enough.
  static Future<void> follow(Map prescription, {required String branchId, Map? patient}) async {
    try {
      final sent = Map<String, dynamic>.from(prescription);
      final serial = (sent['serial'] ?? sent['id'] ?? '').toString().trim().toUpperCase();
      final branch = branchId.toLowerCase().trim();
      if (branch.isEmpty || !Hive.isBoxOpen(LocalStorageService.medicineRestrictionsBox)) return;

      final who = patient == null ? sent : Map<String, dynamic>.from(patient);
      final pid = LocalStorageService.resolveIndividualPatientId(who);
      if (pid.isEmpty) return;

      final stored = serial.isEmpty ? null : _stored(branch, serial, sent);
      final wins = LocalStorageService.mayReplacePrescription(sent, stored) ? sent : stored!;
      final days = LocalStorageService.intOf(wins['daysOfMedicine']);
      if (days <= 0) return; // the copy says nothing about days

      final block = LocalStorageService.getMedicineRestriction(branch, pid);
      final sameVisit = block != null && _isFrom(block, serial);

      if (days == 1) {
        // Only this visit's own block: one from another visit still stands.
        if (sameVisit) await LocalStorageService.endMedicineRestriction(branch, pid, serial: serial);
        return;
      }

      if (block == null && LocalStorageService.emergencyEnded(branch, pid, serial)) return;

      // Counted from the visit's day, also when the copy arrives (again) later.
      final today = _day(DateTime.now());
      var from = sameVisit ? DateTime.tryParse('${block['issuedDateOnly']}') : null;
      if (from == null) {
        final visit = _visitDay(serial);
        // A session that runs past midnight keeps counting from the day it was written.
        from = visit != null && today.difference(visit).inDays > 1 ? visit : today;
      }
      from = _day(from);
      if (today.isAfter(from.add(Duration(days: days - 1)))) return; // already over
      if (sameVisit && LocalStorageService.intOf(block['daysCovered']) == days && block['serial'] != null) {
        return; // nothing changed: no second write or upload
      }

      await LocalStorageService.saveMedicineRestriction(
        branchId: branch,
        patientId: pid,
        daysCovered: days,
        patientName: (who['patientName'] ?? who['name'] ?? sent['patientName'])?.toString(),
        guardianCnic: (who['guardianCnic'] ?? sent['guardianCnic'])?.toString(),
        phone: (who['phone'] ?? who['contactNumber'] ?? who['mobile'])?.toString(),
        serial: serial,
        issuedOn: from,
      );
    } catch (e, st) {
      logQuiet(e, st, 'medicine_block#1');
    }
  }

  static Map<String, dynamic>? _stored(String branch, String serial, Map<String, dynamic> sent) {
    final rx = LocalStorageService.getLocalPrescription(
      serial,
      branchId: branch,
      dateKey: CampSessionService.getDateKeyFromSerial(serial),
      cnic: (sent['patientCnic'] ?? sent['cnic'])?.toString(),
      patientName: (sent['patientName'] ?? sent['name'])?.toString(),
      patientId: sent['patientId']?.toString(),
      queueType: sent['queueType']?.toString(),
    );
    return rx == null ? null : Map<String, dynamic>.from(rx);
  }

  static DateTime? _visitDay(String serial) {
    try {
      return LocalStorageService.parseDdMMyy(CampSessionService.getDateKeyFromSerial(serial));
    } catch (_) {
      return null;
    }
  }

  /// Blocks made before 16-12-2026 carry no serial: then the visit's day decides (a patient
  /// gets one token a day).
  static bool _isFrom(Map block, String serial) {
    final own = (block['serial'] ?? '').toString().trim().toUpperCase();
    if (own.isNotEmpty) return own == serial;
    final visit = _visitDay(serial);
    final made = DateTime.tryParse('${block['issuedDateOnly'] ?? block['issuedAt']}');
    return visit != null && made != null && _day(made) == visit;
  }
}
