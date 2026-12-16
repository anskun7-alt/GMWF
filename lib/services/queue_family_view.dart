// The doctor's queue with each family together (user, 2026-12-16): the tokens of one family
// (both parents and their children) are one block that opens and closes. Switched on this PC by
// the button on the queue, Appearance or Settings. Order of calling is not touched: the next
// token is still the smallest waiting one.

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import 'patient_allergies.dart';

class QueueFamilyView {
  QueueFamilyView._();

  static const key = 'doctor_queue_family_view';
  static final ValueNotifier<int> revision = ValueNotifier(0);

  static bool get isOn =>
      !Hive.isBoxOpen('app_settings') || Hive.box('app_settings').get(key, defaultValue: true) != false;

  static Future<void> set(bool on) async {
    if (!Hive.isBoxOpen('app_settings')) return;
    await Hive.box('app_settings').put(key, on);
    revision.value++;
  }

  /// The switch is shown to doctors only.
  static bool get offered => PatientAllergies.isDoctor;

  /// [tokens] in their order, the tokens of one family together where its first one stands.
  /// [familyOf] = serial → family (only tokens that share one); others stand alone.
  static List<({String? family, List<Map<String, dynamic>> tokens})> group(
      List<Map<String, dynamic>> tokens, Map<String, String> familyOf) {
    final out = <({String? family, List<Map<String, dynamic>> tokens})>[];
    final at = <String, List<Map<String, dynamic>>>{};
    for (final t in tokens) {
      final f = familyOf['${t['serial'] ?? t['id'] ?? ''}'];
      final open = f == null ? null : at[f];
      if (open != null) {
        open.add(t);
        continue;
      }
      final list = [t];
      if (f != null) at[f] = list;
      out.add((family: f, tokens: list));
    }
    return out;
  }
}
