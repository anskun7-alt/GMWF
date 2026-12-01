// lib/services/biometric/biometric_device_rules.dart
//
// Pure rules for biometric devices (docs/BIOMETRIC_REDESIGN_PLAN_2026-12-01.md §2):
//   • names always come from the branch / camp records, never raw ids;
//   • one physical device = one record (same serial, or same IP+port when a serial is unknown);
//   • an old record saved with a camp as its branch ('saddar', 'haji_camp') is read as
//     branch Karachi + that camp.
// No Hive writes here; the UI and the repair call these.

import '../../models/biometric_device_config.dart';
import '../branch_directory.dart';
import '../camp_session_service.dart';

class BiometricDeviceRules {
  BiometricDeviceRules._();

  /// Branch + camp for a stored record. Old records used a camp id as the branch.
  static ({String branchId, String campId}) placeOf(BiometricDeviceConfig d) {
    final rawBranch = d.branchId.trim().toLowerCase();
    var camp = d.campId.trim().toLowerCase();
    final branch = BranchDirectory.canonical(rawBranch) ?? rawBranch;
    if (camp.isEmpty && rawBranch.isNotEmpty && rawBranch != branch) {
      // 'saddar' / 'haji_camp' / 'karachi_saddar' stored as the branch.
      if (rawBranch.contains('haji')) {
        camp = 'haji_camp';
      } else if (rawBranch.contains('saddar')) {
        camp = 'saddar';
      }
    }
    return (branchId: branch, campId: camp);
  }

  /// The port the reader uses. 8088 was the old push (ADMS) port, which is no longer used
  /// (decision D2): such a record is the same device on 4370.
  static int effectivePort(int port) => (port == 8088 || port <= 0) ? 4370 : port;

  /// Same record with branch/camp/purpose/port put in their proper fields.
  static BiometricDeviceConfig normalize(BiometricDeviceConfig d) {
    final p = placeOf(d);
    return d.copyWith(branchId: p.branchId, campId: p.campId, port: effectivePort(d.port), pollingOwner: 'python');
  }

  static String branchName(String branchId) {
    final id = BranchDirectory.canonical(branchId) ?? branchId.trim().toLowerCase();
    if (id.isEmpty) return 'No branch';
    for (final b in BranchDirectory.list()) {
      if (b['id'] == id) return b['name'] ?? id;
    }
    return id.split(RegExp(r'[_\s]+')).where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
  }

  static String campName(String branchId, String campId) {
    final c = campId.trim().toLowerCase();
    if (c.isEmpty) return '';
    for (final m in CampSessionService.getCampsForBranch(branchId, includeClosed: true)) {
      if ((m['id'] ?? '').toString().toLowerCase() == c) {
        final n = (m['name'] ?? '').toString().trim();
        if (n.isNotEmpty) return n;
      }
    }
    return CampSessionService.getCampLabel(c);
  }

  /// "Karachi · Saddar Dispensary" or "Gujrat".
  static String placeLabel(BiometricDeviceConfig d) {
    final p = placeOf(d);
    final b = branchName(p.branchId);
    final c = campName(p.branchId, p.campId);
    return c.isEmpty ? b : '$b · $c';
  }

  /// Camps of a branch for the picker: [{id, name}].
  static List<Map<String, String>> campsOf(String branchId) {
    final b = BranchDirectory.canonical(branchId) ?? branchId;
    return [
      for (final m in CampSessionService.getCampsForBranch(b))
        {'id': (m['id'] ?? '').toString(), 'name': (m['name'] ?? m['id'] ?? '').toString()},
    ]..removeWhere((m) => m['id']!.isEmpty);
  }

  static bool branchNeedsCamp(String branchId) => campsOf(branchId).isNotEmpty;

  static final _ipRe = RegExp(r'^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$');

  /// Problems that stop a save. Empty = fine.
  static List<String> validate(BiometricDeviceConfig d, Iterable<BiometricDeviceConfig> others) {
    final errors = <String>[];
    if (d.deviceName.trim().isEmpty) errors.add('Give the device a name.');
    if (!_ipRe.hasMatch(d.ipAddress.trim())) errors.add('The IP address is not valid (example: 192.168.1.201).');
    if (d.port <= 0 || d.port > 65535) errors.add('The port must be between 1 and 65535 (normally 4370).');
    final p = placeOf(d);
    if (p.branchId.isEmpty) errors.add('Choose the branch.');
    // Camp is optional: a device at the branch office belongs to no camp.
    final dup = findDuplicate(d, others);
    if (dup != null) {
      errors.add('This device is already added as "${dup.deviceName}" (${placeLabel(dup)}).');
    }
    return errors;
  }

  /// The active record that is the same physical device as [d], or null.
  /// Same serial number = same device. Without serials, the same IP+port within one
  /// branch is the same device (two devices can't share an address on one network).
  static BiometricDeviceConfig? findDuplicate(BiometricDeviceConfig d, Iterable<BiometricDeviceConfig> others) {
    final sn = d.serialNumber.trim().toUpperCase();
    final branch = placeOf(d).branchId;
    for (final o in others) {
      if (o.deviceId == d.deviceId || o.retired) continue;
      final osn = o.serialNumber.trim().toUpperCase();
      if (sn.isNotEmpty && osn.isNotEmpty) {
        if (sn == osn) return o;
        continue; // both known and different: different devices
      }
      if (o.ipAddress.trim() == d.ipAddress.trim() &&
          effectivePort(o.port) == effectivePort(d.port) &&
          placeOf(o).branchId == branch) {
        return o;
      }
    }
    return null;
  }

  /// Groups of duplicate records (each group = one physical device), for the repair and
  /// the "duplicates" warning. The first of each group is the one to keep.
  static List<List<BiometricDeviceConfig>> duplicateGroups(Iterable<BiometricDeviceConfig> all) {
    final active = all.where((d) => !d.retired).toList();
    final used = <String>{};
    final groups = <List<BiometricDeviceConfig>>[];
    for (final d in active) {
      if (used.contains(d.deviceId)) continue;
      final group = <BiometricDeviceConfig>[d];
      for (final o in active) {
        if (o.deviceId == d.deviceId || used.contains(o.deviceId)) continue;
        if (findDuplicate(d, [o]) != null) group.add(o);
      }
      if (group.length > 1) {
        group.sort(_keepFirst);
        used.addAll(group.map((g) => g.deviceId));
        groups.add(group);
      }
    }
    return groups;
  }

  /// Keep the record with a serial, then the oldest id. Only stored settings are used (not
  /// "last contact", which differs per PC) so every PC keeps the same record.
  static int _keepFirst(BiometricDeviceConfig a, BiometricDeviceConfig b) {
    final sa = a.serialNumber.isNotEmpty ? 0 : 1, sb = b.serialNumber.isNotEmpty ? 0 : 1;
    if (sa != sb) return sa - sb;
    return a.deviceId.compareTo(b.deviceId);
  }

  /// Status shown in the table.
  static String statusOf(BiometricDeviceConfig d, {DateTime? now, Duration window = const Duration(minutes: 15)}) {
    if (d.retired) return 'Retired';
    if (!d.enabled) return 'Paused';
    final t = now ?? DateTime.now();
    if (d.lastHeartbeat != null && t.difference(d.lastHeartbeat!) <= window) return 'Online';
    if (d.lastHeartbeat == null && d.lastError.isEmpty) return 'Not read yet';
    return 'No reply';
  }
}
