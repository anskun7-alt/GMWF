// lib/models/biometric_device_config.dart
//
// One ZKTeco device (redesign 2026-12-01, docs/BIOMETRIC_REDESIGN_PLAN_2026-12-01.md).
// A device belongs to a branch and, when the branch has camps, to one camp. It is never
// deleted: it is retired with a reason (and merged duplicates point at the record they were
// merged into). The Python engine on the branch's reader PC is the only thing that talks to it.

class BiometricDeviceConfig {
  final String deviceId;
  final String deviceName;

  /// Old free-text location ('Office/Dasterkhwaan', 'Dispensary', …). Kept for old records
  /// and old app versions; [purpose] is the one used now.
  final String buildingLocation;
  final String branchId;
  final String campId;

  /// office | dispensary | dasterkhwaan | school | madrassa
  final String purpose;
  final String ipAddress;
  final int port;

  /// Device "Comm Key" (0 when not set on the device).
  final int commKey;
  final String serialNumber;
  final String model;
  final String firmware;
  final String status; // 'Online', 'Offline' (computed when read)
  final DateTime? lastHeartbeat; // last successful contact
  final DateTime? lastSyncTimestamp; // last time punches were handed to the app
  final DateTime? lastPunchAt;
  final String lastError;
  final int? driftSeconds;
  final DateTime? clockFixedAt;
  final bool enabled;
  final String? pollingOwner; // old field; always 'python' from now on
  final bool retired;
  final String retiredReason;
  final DateTime? retiredAt;
  final String retiredBy;
  final String mergedInto;
  final DateTime? updatedAt;

  BiometricDeviceConfig({
    required this.deviceId,
    required this.deviceName,
    this.buildingLocation = '',
    this.branchId = '',
    this.campId = '',
    this.purpose = '',
    required this.ipAddress,
    this.port = 4370,
    this.commKey = 0,
    this.serialNumber = '',
    this.model = '',
    this.firmware = '',
    this.status = 'Offline',
    this.lastHeartbeat,
    this.lastSyncTimestamp,
    this.lastPunchAt,
    this.lastError = '',
    this.driftSeconds,
    this.clockFixedAt,
    this.enabled = true,
    this.pollingOwner,
    this.retired = false,
    this.retiredReason = '',
    this.retiredAt,
    this.retiredBy = '',
    this.mergedInto = '',
    this.updatedAt,
  });

  static const purposes = ['office', 'dispensary', 'dasterkhwaan', 'school', 'madrassa'];

  static String purposeLabel(String p) => switch (p) {
        'office' => 'Office staff',
        'dispensary' => 'Dispensary',
        'dasterkhwaan' => 'Dasterkhwaan',
        'school' => 'School',
        'madrassa' => 'Madrassa',
        _ => 'Office staff',
      };

  /// Purpose from the old free-text location.
  static String purposeFromLocation(String location) {
    final l = location.toLowerCase();
    if (l.contains('madrassa')) return 'madrassa';
    if (l.contains('school')) return 'school';
    if (l.contains('kitchen') || (l.contains('dasterkhwaan') && !l.contains('office'))) return 'dasterkhwaan';
    if (l.contains('dispens') || l.contains('clinic')) return 'dispensary';
    return 'office';
  }

  /// Old location word that old app versions still understand.
  static String locationForPurpose(String p) => switch (p) {
        'dispensary' => 'Dispensary',
        'dasterkhwaan' => 'Dasterkhwaan Kitchen',
        'school' => 'School',
        'madrassa' => 'Madrassa',
        _ => 'Office/Dasterkhwaan',
      };

  bool get isActive => enabled && !retired;

  static DateTime? _date(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    try {
      // Firestore Timestamp without importing cloud_firestore here.
      final d = (v as dynamic).toDate();
      if (d is DateTime) return d;
    } catch (_) {}
    return DateTime.tryParse(v.toString());
  }

  factory BiometricDeviceConfig.fromMap(Map<dynamic, dynamic> map) {
    final location = map['buildingLocation']?.toString() ?? '';
    final purposeRaw = (map['purpose'] ?? '').toString().trim().toLowerCase();
    return BiometricDeviceConfig(
      deviceId: map['deviceId']?.toString() ?? '',
      deviceName: map['deviceName']?.toString() ?? 'Biometric device',
      buildingLocation: location,
      branchId: map['branchId']?.toString() ?? '',
      campId: map['campId']?.toString() ?? '',
      purpose: purposes.contains(purposeRaw) ? purposeRaw : purposeFromLocation(location),
      ipAddress: map['ipAddress']?.toString() ?? '',
      port: int.tryParse(map['port']?.toString() ?? '') ?? 4370,
      commKey: int.tryParse(map['commKey']?.toString() ?? '') ?? 0,
      serialNumber: map['serialNumber']?.toString() ?? '',
      model: map['model']?.toString() ?? '',
      firmware: map['firmware']?.toString() ?? '',
      status: map['status']?.toString() ?? 'Offline',
      lastHeartbeat: _date(map['lastHeartbeat']),
      lastSyncTimestamp: _date(map['lastSyncTimestamp']),
      lastPunchAt: _date(map['lastPunchAt']),
      lastError: map['lastError']?.toString() ?? '',
      driftSeconds: int.tryParse(map['driftSeconds']?.toString() ?? ''),
      clockFixedAt: _date(map['clockFixedAt']),
      enabled: map['enabled'] != false,
      pollingOwner: map['pollingOwner']?.toString(),
      retired: map['retired'] == true,
      retiredReason: map['retiredReason']?.toString() ?? '',
      retiredAt: _date(map['retiredAt']),
      retiredBy: map['retiredBy']?.toString() ?? '',
      mergedInto: map['mergedInto']?.toString() ?? '',
      updatedAt: _date(map['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'deviceId': deviceId,
      'deviceName': deviceName,
      'buildingLocation': buildingLocation.isNotEmpty ? buildingLocation : locationForPurpose(purpose),
      'branchId': branchId,
      'campId': campId,
      'purpose': purpose,
      'ipAddress': ipAddress,
      'port': port,
      'commKey': commKey,
      'serialNumber': serialNumber,
      'model': model,
      'firmware': firmware,
      'status': status,
      'lastHeartbeat': lastHeartbeat?.toIso8601String(),
      'lastSyncTimestamp': lastSyncTimestamp?.toIso8601String(),
      'lastPunchAt': lastPunchAt?.toIso8601String(),
      'lastError': lastError,
      'driftSeconds': driftSeconds,
      'clockFixedAt': clockFixedAt?.toIso8601String(),
      'enabled': enabled,
      'pollingOwner': pollingOwner,
      'retired': retired,
      'retiredReason': retiredReason,
      'retiredAt': retiredAt?.toIso8601String(),
      'retiredBy': retiredBy,
      'mergedInto': mergedInto,
      'updatedAt': updatedAt?.toIso8601String(),
    };
  }

  BiometricDeviceConfig copyWith({
    String? deviceId,
    String? deviceName,
    String? buildingLocation,
    String? branchId,
    String? campId,
    String? purpose,
    String? ipAddress,
    int? port,
    int? commKey,
    String? serialNumber,
    String? model,
    String? firmware,
    String? status,
    DateTime? lastHeartbeat,
    DateTime? lastSyncTimestamp,
    DateTime? lastPunchAt,
    String? lastError,
    int? driftSeconds,
    DateTime? clockFixedAt,
    bool? enabled,
    String? pollingOwner,
    bool? retired,
    String? retiredReason,
    DateTime? retiredAt,
    String? retiredBy,
    String? mergedInto,
    DateTime? updatedAt,
  }) {
    return BiometricDeviceConfig(
      deviceId: deviceId ?? this.deviceId,
      deviceName: deviceName ?? this.deviceName,
      buildingLocation: buildingLocation ?? this.buildingLocation,
      branchId: branchId ?? this.branchId,
      campId: campId ?? this.campId,
      purpose: purpose ?? this.purpose,
      ipAddress: ipAddress ?? this.ipAddress,
      port: port ?? this.port,
      commKey: commKey ?? this.commKey,
      serialNumber: serialNumber ?? this.serialNumber,
      model: model ?? this.model,
      firmware: firmware ?? this.firmware,
      status: status ?? this.status,
      lastHeartbeat: lastHeartbeat ?? this.lastHeartbeat,
      lastSyncTimestamp: lastSyncTimestamp ?? this.lastSyncTimestamp,
      lastPunchAt: lastPunchAt ?? this.lastPunchAt,
      lastError: lastError ?? this.lastError,
      driftSeconds: driftSeconds ?? this.driftSeconds,
      clockFixedAt: clockFixedAt ?? this.clockFixedAt,
      enabled: enabled ?? this.enabled,
      pollingOwner: pollingOwner ?? this.pollingOwner,
      retired: retired ?? this.retired,
      retiredReason: retiredReason ?? this.retiredReason,
      retiredAt: retiredAt ?? this.retiredAt,
      retiredBy: retiredBy ?? this.retiredBy,
      mergedInto: mergedInto ?? this.mergedInto,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
