import 'package:hive/hive.dart';

import '../utils/quiet_log.dart';

/// Temperature unit for vitals (user, 2026-12-09): the receptionist picks °C or °F
/// in the Enter Vitals dialog; the pick becomes that person's default on this PC,
/// and the doctor / dispenser see the value in the unit it was entered in.
///
/// Stored on the token as `vitals.tempUnit` ('C' / 'F'), also inside
/// `receptionistVitals` / `doctorVitals`. Readers never trust the field alone:
/// a body temperature above 50 can only be Fahrenheit and one of 50 or less only
/// Celsius, so old tokens (which always said 'C') still show right.
class VitalsTempUnit {
  VitalsTempUnit._();

  static const String celsius = 'C';
  static const String fahrenheit = 'F';

  static const String _box = 'app_settings';
  static const String _keyPc = 'vitals_temp_unit';
  static String _keyUser(String userId) => 'vitals_temp_unit_$userId';

  /// The saved default: the person's own choice on this PC, else this PC's last
  /// choice, else Celsius.
  static String savedDefault({String? userId}) {
    try {
      if (!Hive.isBoxOpen(_box)) return celsius;
      final box = Hive.box(_box);
      final uid = (userId ?? '').trim();
      final own = uid.isNotEmpty ? box.get(_keyUser(uid)) : null;
      final v = normalize((own ?? box.get(_keyPc))?.toString());
      return v ?? celsius;
    } catch (e, st) {
      logQuiet(e, st, 'vitals_temp_unit#1');
      return celsius;
    }
  }

  /// Remember [unit] as the default (for this person and for this PC).
  static void saveDefault(String unit, {String? userId}) {
    final v = normalize(unit);
    if (v == null) return;
    try {
      if (!Hive.isBoxOpen(_box)) return;
      final box = Hive.box(_box);
      box.put(_keyPc, v);
      final uid = (userId ?? '').trim();
      if (uid.isNotEmpty) box.put(_keyUser(uid), v);
    } catch (e, st) {
      logQuiet(e, st, 'vitals_temp_unit#2');
    }
  }

  /// 'C' / 'F' from any spelling ('c', '°F', 'Fahrenheit'), else null.
  static String? normalize(String? raw) {
    final s = (raw ?? '').replaceAll('°', '').trim().toUpperCase();
    if (s.startsWith('F')) return fahrenheit;
    if (s.startsWith('C')) return celsius;
    return null;
  }

  /// The number in a stored temperature ("98.6", "37°C", "100.2 F"), else null.
  static double? valueOf(dynamic raw) {
    if (raw == null) return null;
    final s = raw.toString().replaceAll(RegExp(r'[^0-9.]'), '');
    if (s.isEmpty) return null;
    return double.tryParse(s);
  }

  /// The unit a stored value is in. The value decides (body temperature: above 50
  /// = °F); the stored unit only when there is no number to look at.
  static String unitFor(dynamic raw, {dynamic storedUnit}) {
    final v = valueOf(raw);
    if (v != null) return v > 50 ? fahrenheit : celsius;
    return normalize(storedUnit?.toString()) ?? celsius;
  }

  /// "°C" / "°F".
  static String symbol(String unit) => unit == fahrenheit ? '°F' : '°C';

  /// "98.6°F" / "37.0°C"; the raw text when it holds no number ("N/A").
  static String label(dynamic raw, {dynamic storedUnit}) {
    final v = valueOf(raw);
    if (v == null) return (raw ?? '').toString();
    return '${_trim(v)}${symbol(unitFor(raw, storedUnit: storedUnit))}';
  }

  /// Is [value] a believable body temperature in [unit]?
  static bool isPlausible(double value, String unit) => unit == fahrenheit
      ? value >= 86.0 && value <= 113.0
      : value >= 30.0 && value <= 45.0;

  static String _trim(double v) {
    final s = v.toString();
    return s.endsWith('.0') && v.abs() >= 100 ? s.substring(0, s.length - 2) : s;
  }
}
