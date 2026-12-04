/// Pure rules for when the LAN server may ACK a desk message whose local save failed.
///
/// Patient data (tokens, prescriptions, patients, dispenses) is never ACKed unless it was
/// saved: the desk keeps it in its outbox and resends it, so nothing is lost while the
/// server's store is broken. Other messages keep the old behaviour (parked + ACKed after
/// [maxSaveFailures] tries so they do not loop for ever).
class LanAckRules {
  LanAckRules._();

  static const int maxSaveFailures = 5;

  /// Events that carry patient data and must only be ACKed after a successful save.
  static const Set<String> mustSaveBeforeAck = {
    'save_entry',
    'token_created',
    'save_prescription',
    'prescription_created',
    'save_patient',
    'dispense_completed',
    'update_serial_status',
    'save_dispensary_record',
    'save_dispensary_charge',
    'delete_patient',
    'migrate_patient_key',
  };

  static bool isProtectedEvent(String? eventType) =>
      eventType != null && mustSaveBeforeAck.contains(eventType);

  /// What to do after a failed save, given the failure count INCLUDING this one.
  static LanSaveFailureAction onSaveFailed(String? eventType, int failures) {
    if (isProtectedEvent(eventType)) {
      // Never ACK. Park a copy once (for the server's own retry), keep waiting for resends.
      return failures >= maxSaveFailures ? LanSaveFailureAction.parkNoAck : LanSaveFailureAction.retry;
    }
    return failures >= maxSaveFailures ? LanSaveFailureAction.parkAndAck : LanSaveFailureAction.retry;
  }
}

enum LanSaveFailureAction {
  /// Not ACKed; the desk resends it.
  retry,

  /// Copy parked for the server's periodic retry; still not ACKed (desk keeps resending).
  parkNoAck,

  /// Copy parked and ACKed (non-patient events only, old behaviour).
  parkAndAck,
}
