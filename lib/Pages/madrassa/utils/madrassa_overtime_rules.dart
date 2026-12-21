import 'package:intl/intl.dart';

/// Shared rules and formatting for Madrassa student overtime ("held back to study").
class MadrassaOvertimeRules {
  MadrassaOvertimeRules._();

  static const List<int> quickMinutes = [15, 30, 45, 60];

  static bool isOvertime(Map? entry) => entry?['isOvertime'] == true;

  static int? minutesOf(Map? entry) {
    final raw = entry?['overtimeMinutes'];
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '');
  }

  static String reasonOf(Map? entry) => (entry?['overtimeReason'] ?? '').toString().trim();

  static String releaseRawOf(Map? entry) => (entry?['overtimeCheckedOutAt'] ?? '').toString().trim();

  static bool isReleased(Map? entry) => releaseRawOf(entry).isNotEmpty;

  static String formattedReleaseTime(Map? entry) {
    final raw = releaseRawOf(entry);
    if (raw.isEmpty) return '';
    final dt = DateTime.tryParse(raw)?.toLocal();
    if (dt != null) return DateFormat('h:mm a').format(dt);
    return raw;
  }

  static String statusLabel(Map? entry, {required bool urdu}) {
    final mins = minutesOf(entry);
    final rel = formattedReleaseTime(entry);
    if (rel.isNotEmpty) {
      return urdu ? 'اضافی پڑھائی مکمل · رخصت $rel' : 'Overtime done · Released $rel';
    }
    if (mins != null && mins > 0) {
      return urdu ? 'اضافی پڑھائی کے لیے روکا گیا ($mins منٹ)' : 'Held for overtime ($mins min)';
    }
    return urdu ? 'اضافی پڑھائی کے لیے روکا گیا' : 'Held for overtime study';
  }

  static String shortBadge(Map? entry, {required bool urdu}) {
    final mins = minutesOf(entry);
    final rel = formattedReleaseTime(entry);
    if (rel.isNotEmpty) {
      return urdu ? 'اوورٹائم مکمل · $rel' : 'Released $rel';
    }
    if (mins != null && mins > 0) {
      return urdu ? 'اوورٹائم ($mins منٹ)' : 'Overtime ($mins min)';
    }
    return urdu ? 'اوورٹائم' : 'Overtime';
  }
}
