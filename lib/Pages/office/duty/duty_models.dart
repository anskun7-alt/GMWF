// lib/Pages/office/duty/duty_models.dart

/// Duration type for a duty assignment.
enum DutyDurationType {
  permanent,
  temporary,
  oneDay;

  static DutyDurationType fromString(String? value) {
    switch (value) {
      case 'temporary':
        return DutyDurationType.temporary;
      case 'oneDay':
      case 'one_day':
        return DutyDurationType.oneDay;
      case 'permanent':
      default:
        return DutyDurationType.permanent;
    }
  }
}

/// Approval state of a single duty task on a daily sheet.
enum DutyApprovalStatus {
  pending,
  approved,
  partial,
  rejected,
  revoked;

  static DutyApprovalStatus fromString(String? value) {
    switch (value) {
      case 'approved':
        return DutyApprovalStatus.approved;
      case 'partial':
        return DutyApprovalStatus.partial;
      case 'rejected':
        return DutyApprovalStatus.rejected;
      case 'revoked':
        return DutyApprovalStatus.revoked;
      case 'pending':
      default:
        return DutyApprovalStatus.pending;
    }
  }

  bool get countsTowardScore =>
      this == DutyApprovalStatus.approved || this == DutyApprovalStatus.partial;
}

/// Append-only audit action for duty claims, approvals, and overrides.
enum DutyEntryAction {
  claimed,
  approved,
  partial,
  rejected,
  revoked,
  edited,
  incrementProposed,
  incrementApproved,
  incrementBlocked,
  incrementReverted,
  incrementIncreased,
  incrementDecreased;

  static DutyEntryAction fromString(String? value) {
    return DutyEntryAction.values.firstWhere(
      (e) => e.name == value,
      orElse: () => DutyEntryAction.edited,
    );
  }
}

/// Status of an HQ Manager -> Chairman change request.
enum ChangeRequestStatus {
  pending,
  approved,
  denied;

  static ChangeRequestStatus fromString(String? value) {
    return ChangeRequestStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ChangeRequestStatus.pending,
    );
  }
}

/// Requested action in an HQ Manager -> Chairman change request.
enum ChangeRequestAction {
  increase,
  decrease,
  revert,
  edit;

  static ChangeRequestAction fromString(String? value) {
    return ChangeRequestAction.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ChangeRequestAction.edit,
    );
  }
}

/// Final state of an employee's yearly increment.
enum IncrementOverrideAction {
  autoApplied,
  approved,
  blocked,
  reverted,
  increased,
  decreased;

  static IncrementOverrideAction fromString(String? value) {
    return IncrementOverrideAction.values.firstWhere(
      (e) => e.name == value,
      orElse: () => IncrementOverrideAction.autoApplied,
    );
  }
}

/// Supervisor role constants and department mapping.
class SupervisorRoles {
  static const String chairman = 'chairman';
  static const String hqManager = 'hq_manager';
  static const String branchManager = 'branch_manager';
  static const String principal = 'principal';
  static const String schoolPrincipal = 'school_principal';

  /// Returns the default supervisor role for a department / branch context.
  static String defaultForDepartment(
    String? department, {
    bool isBranchStaff = false,
    String? employeeRole,
  }) {
    final role = (employeeRole ?? '').trim().toLowerCase();
    if (role == hqManager || role == 'hq manager' || role == 'manager') {
      return chairman;
    }
    if (role == chairman) {
      return chairman;
    }
    final dept = (department ?? '').trim().toLowerCase();
    if (dept.contains('madrassa')) return principal;
    if (dept.contains('school')) return schoolPrincipal;
    if (isBranchStaff) return branchManager;
    return hqManager;
  }
}

/// How often a task comes round: every working day, once a week, once a month.
enum DutyFrequency {
  daily,
  weekly,
  monthly;

  static DutyFrequency fromString(String? value) {
    switch (value) {
      case 'weekly':
        return DutyFrequency.weekly;
      case 'monthly':
        return DutyFrequency.monthly;
      default:
        return DutyFrequency.daily;
    }
  }
}

/// A single assigned duty definition (permanent, temporary, or one-day).
class DutyItem {
  final String id;
  final String titleEn;
  final String titleUr;
  final double points;
  final DutyDurationType durationType;
  final String? startDate; // yyyy-MM-dd (for temporary)
  final String? endDate; // yyyy-MM-dd (for temporary)
  final String? singleDate; // yyyy-MM-dd (for oneDay)
  final String assignedBy;
  final DateTime assignedAt;
  final bool isOnTimeArrival;
  final bool isActive;

  /// Daily (default), weekly or monthly. A one-day duty ignores it.
  final DutyFrequency frequency;

  /// Weekly tasks: the day it is due, 1 = Monday … 7 = Sunday.
  final int? dueWeekday;

  /// Monthly tasks: the day of the month it is due (1–31; a short month uses
  /// its last day; a Sunday moves to the Saturday before).
  final int? dueDayOfMonth;

  /// Name of the person who assigned it ([assignedBy] holds the id).
  final String? assignedByName;

  const DutyItem({
    required this.id,
    required this.titleEn,
    required this.titleUr,
    required this.points,
    this.durationType = DutyDurationType.permanent,
    this.startDate,
    this.endDate,
    this.singleDate,
    this.assignedBy = 'system',
    required this.assignedAt,
    this.isOnTimeArrival = false,
    this.isActive = true,
    this.frequency = DutyFrequency.daily,
    this.dueWeekday,
    this.dueDayOfMonth,
    this.assignedByName,
  });

  /// The day a monthly task is due in [year]-[month].
  static DateTime monthlyDueDate(int year, int month, int dayOfMonth) {
    final last = DateTime(year, month + 1, 0).day;
    var d = DateTime(year, month, dayOfMonth.clamp(1, last));
    if (d.weekday == DateTime.sunday && d.day > 1) {
      d = d.subtract(const Duration(days: 1));
    }
    return d;
  }

  /// Whether this duty applies on [yyyyMmDd].
  bool isActiveOnDate(String yyyyMmDd) {
    if (!_inDuration(yyyyMmDd)) return false;
    if (durationType == DutyDurationType.oneDay) return true;
    if (frequency == DutyFrequency.daily) return true;
    final day = DateTime.tryParse(yyyyMmDd);
    if (day == null) return true;
    if (frequency == DutyFrequency.weekly) {
      return day.weekday == (dueWeekday ?? DateTime.monday);
    }
    final due = monthlyDueDate(day.year, day.month, dueDayOfMonth ?? 1);
    return due.day == day.day;
  }

  /// The next day on or after [from] this task is due (within 62 days), or null.
  DateTime? nextDueOnOrAfter(DateTime from) {
    final fmt = (DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    var d = DateTime(from.year, from.month, from.day);
    for (var i = 0; i < 62; i++) {
      if (isActiveOnDate(fmt(d))) return d;
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return null;
  }

  bool _inDuration(String yyyyMmDd) {
    if (!isActive) return false;
    switch (durationType) {
      case DutyDurationType.permanent:
        if (startDate != null && yyyyMmDd.compareTo(startDate!) < 0) {
          return false;
        }
        return true;
      case DutyDurationType.temporary:
        if (startDate != null && yyyyMmDd.compareTo(startDate!) < 0) {
          return false;
        }
        if (endDate != null && yyyyMmDd.compareTo(endDate!) > 0) {
          return false;
        }
        return true;
      case DutyDurationType.oneDay:
        return singleDate == yyyyMmDd;
    }
  }

  DutyItem copyWith({
    String? id,
    String? titleEn,
    String? titleUr,
    double? points,
    DutyDurationType? durationType,
    String? startDate,
    String? endDate,
    String? singleDate,
    String? assignedBy,
    DateTime? assignedAt,
    bool? isOnTimeArrival,
    bool? isActive,
    DutyFrequency? frequency,
    int? dueWeekday,
    int? dueDayOfMonth,
    String? assignedByName,
  }) {
    return DutyItem(
      frequency: frequency ?? this.frequency,
      dueWeekday: dueWeekday ?? this.dueWeekday,
      dueDayOfMonth: dueDayOfMonth ?? this.dueDayOfMonth,
      assignedByName: assignedByName ?? this.assignedByName,
      id: id ?? this.id,
      titleEn: titleEn ?? this.titleEn,
      titleUr: titleUr ?? this.titleUr,
      points: points ?? this.points,
      durationType: durationType ?? this.durationType,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      singleDate: singleDate ?? this.singleDate,
      assignedBy: assignedBy ?? this.assignedBy,
      assignedAt: assignedAt ?? this.assignedAt,
      isOnTimeArrival: isOnTimeArrival ?? this.isOnTimeArrival,
      isActive: isActive ?? this.isActive,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'titleEn': titleEn,
        'titleUr': titleUr,
        'points': points,
        'durationType': durationType.name,
        if (startDate != null) 'startDate': startDate,
        if (endDate != null) 'endDate': endDate,
        if (singleDate != null) 'singleDate': singleDate,
        'assignedBy': assignedBy,
        'assignedAt': assignedAt.toIso8601String(),
        'isOnTimeArrival': isOnTimeArrival,
        'isActive': isActive,
        if (frequency != DutyFrequency.daily) 'frequency': frequency.name,
        if (dueWeekday != null) 'dueWeekday': dueWeekday,
        if (dueDayOfMonth != null) 'dueDayOfMonth': dueDayOfMonth,
        if (assignedByName != null && assignedByName!.isNotEmpty)
          'assignedByName': assignedByName,
      };

  factory DutyItem.fromMap(Map<String, dynamic> map) {
    return DutyItem(
      frequency: DutyFrequency.fromString(map['frequency']?.toString()),
      dueWeekday: (map['dueWeekday'] as num?)?.toInt(),
      dueDayOfMonth: (map['dueDayOfMonth'] as num?)?.toInt(),
      assignedByName: map['assignedByName']?.toString(),
      id: (map['id'] ?? '').toString(),
      titleEn: (map['titleEn'] ?? '').toString(),
      titleUr: (map['titleUr'] ?? '').toString(),
      points: (map['points'] as num?)?.toDouble() ?? 1.0,
      durationType: DutyDurationType.fromString(map['durationType']?.toString()),
      startDate: map['startDate']?.toString(),
      endDate: map['endDate']?.toString(),
      singleDate: map['singleDate']?.toString(),
      assignedBy: (map['assignedBy'] ?? 'system').toString(),
      assignedAt: DateTime.tryParse(map['assignedAt']?.toString() ?? '') ??
          DateTime(2026, 1, 1),
      isOnTimeArrival: map['isOnTimeArrival'] == true,
      isActive: map['isActive'] != false,
    );
  }
}

/// Reusable template of duties for a job title (e.g., Driver, Dispenser).
class DutyTemplate {
  final String id;
  final String jobTitle;
  final List<DutyItem> items;
  final String updatedBy;
  final DateTime updatedAt;

  const DutyTemplate({
    required this.id,
    required this.jobTitle,
    required this.items,
    required this.updatedBy,
    required this.updatedAt,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'jobTitle': jobTitle,
        'items': items.map((e) => e.toMap()).toList(),
        'updatedBy': updatedBy,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory DutyTemplate.fromMap(Map<String, dynamic> map) {
    final rawItems = (map['items'] as List?) ?? const [];
    return DutyTemplate(
      id: (map['id'] ?? '').toString(),
      jobTitle: (map['jobTitle'] ?? '').toString(),
      items: rawItems
          .whereType<Map>()
          .map((e) => DutyItem.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
      updatedBy: (map['updatedBy'] ?? 'system').toString(),
      updatedAt: DateTime.tryParse(map['updatedAt']?.toString() ?? '') ??
          DateTime(2026, 1, 1),
    );
  }
}

/// Append-only audit entry recording who did what, when, and why.
class DutyAuditEntry {
  final DutyEntryAction action;
  final String actorId;
  final String actorRole;
  final DateTime timestamp;
  final double? pointsAwarded;
  final String? reason;
  final String? enteredBy;

  const DutyAuditEntry({
    required this.action,
    required this.actorId,
    required this.actorRole,
    required this.timestamp,
    this.pointsAwarded,
    this.reason,
    this.enteredBy,
  });

  Map<String, dynamic> toMap() => {
        'action': action.name,
        'actorId': actorId,
        'actorRole': actorRole,
        'timestamp': timestamp.toIso8601String(),
        if (pointsAwarded != null) 'pointsAwarded': pointsAwarded,
        if (reason != null) 'reason': reason,
        if (enteredBy != null) 'enteredBy': enteredBy,
      };

  factory DutyAuditEntry.fromMap(Map<String, dynamic> map) {
    return DutyAuditEntry(
      action: DutyEntryAction.fromString(map['action']?.toString()),
      actorId: (map['actorId'] ?? '').toString(),
      actorRole: (map['actorRole'] ?? '').toString(),
      timestamp: DateTime.tryParse(map['timestamp']?.toString() ?? '') ??
          DateTime(2026, 1, 1),
      pointsAwarded: (map['pointsAwarded'] as num?)?.toDouble(),
      reason: map['reason']?.toString(),
      enteredBy: map['enteredBy']?.toString(),
    );
  }
}

/// State of a single duty on an employee's daily sheet.
class DutyTaskClaim {
  final String dutyId;
  final String dutyTitleEn;
  final String dutyTitleUr;
  final double maxPoints;
  final bool claimedDone;
  final DateTime? claimedAt;
  final String? enteredBy;
  final DutyApprovalStatus status;
  final double approvedPoints;
  final bool isOnTimeArrival;
  final List<DutyAuditEntry> auditLog;

  const DutyTaskClaim({
    required this.dutyId,
    required this.dutyTitleEn,
    required this.dutyTitleUr,
    required this.maxPoints,
    this.claimedDone = false,
    this.claimedAt,
    this.enteredBy,
    this.status = DutyApprovalStatus.pending,
    this.approvedPoints = 0.0,
    this.isOnTimeArrival = false,
    this.auditLog = const [],
  });

  /// Effective points that count toward the score (only approved/partial).
  double get effectiveApprovedPoints {
    if (!status.countsTowardScore) return 0.0;
    if (approvedPoints < 0) return 0.0;
    return approvedPoints > maxPoints ? maxPoints : approvedPoints;
  }

  /// Share of this task that counts (0 … 1): 1 when approved, the approved part
  /// of a partial approval, 0 otherwise. Scores use this, not [maxPoints]
  /// (user, 2026-12-08: every task of a day weighs the same).
  double get approvedFraction {
    if (!status.countsTowardScore) return 0.0;
    if (maxPoints <= 0) return status == DutyApprovalStatus.approved ? 1.0 : 0.0;
    return (effectiveApprovedPoints / maxPoints).clamp(0.0, 1.0);
  }

  DutyTaskClaim copyWith({
    String? dutyId,
    String? dutyTitleEn,
    String? dutyTitleUr,
    double? maxPoints,
    bool? claimedDone,
    DateTime? claimedAt,
    String? enteredBy,
    DutyApprovalStatus? status,
    double? approvedPoints,
    bool? isOnTimeArrival,
    List<DutyAuditEntry>? auditLog,
  }) {
    return DutyTaskClaim(
      dutyId: dutyId ?? this.dutyId,
      dutyTitleEn: dutyTitleEn ?? this.dutyTitleEn,
      dutyTitleUr: dutyTitleUr ?? this.dutyTitleUr,
      maxPoints: maxPoints ?? this.maxPoints,
      claimedDone: claimedDone ?? this.claimedDone,
      claimedAt: claimedAt ?? this.claimedAt,
      enteredBy: enteredBy ?? this.enteredBy,
      status: status ?? this.status,
      approvedPoints: approvedPoints ?? this.approvedPoints,
      isOnTimeArrival: isOnTimeArrival ?? this.isOnTimeArrival,
      auditLog: auditLog ?? this.auditLog,
    );
  }

  Map<String, dynamic> toMap() => {
        'dutyId': dutyId,
        'dutyTitleEn': dutyTitleEn,
        'dutyTitleUr': dutyTitleUr,
        'maxPoints': maxPoints,
        'claimedDone': claimedDone,
        if (claimedAt != null) 'claimedAt': claimedAt!.toIso8601String(),
        if (enteredBy != null) 'enteredBy': enteredBy,
        'status': status.name,
        'approvedPoints': approvedPoints,
        'isOnTimeArrival': isOnTimeArrival,
        'auditLog': auditLog.map((e) => e.toMap()).toList(),
      };

  factory DutyTaskClaim.fromMap(Map<String, dynamic> map) {
    final rawLog = (map['auditLog'] as List?) ?? const [];
    return DutyTaskClaim(
      dutyId: (map['dutyId'] ?? '').toString(),
      dutyTitleEn: (map['dutyTitleEn'] ?? '').toString(),
      dutyTitleUr: (map['dutyTitleUr'] ?? '').toString(),
      maxPoints: (map['maxPoints'] as num?)?.toDouble() ?? 1.0,
      claimedDone: map['claimedDone'] == true,
      claimedAt: DateTime.tryParse(map['claimedAt']?.toString() ?? ''),
      enteredBy: map['enteredBy']?.toString(),
      status: DutyApprovalStatus.fromString(map['status']?.toString()),
      approvedPoints: (map['approvedPoints'] as num?)?.toDouble() ?? 0.0,
      isOnTimeArrival: map['isOnTimeArrival'] == true,
      auditLog: rawLog
          .whereType<Map>()
          .map((e) => DutyAuditEntry.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

/// One employee's duty sheet for a single calendar date.
class DailyDutySheet {
  final String id; // <employeeId>_<yyyy-MM-dd>
  final String employeeId;
  final String branchId;
  final String date; // yyyy-MM-dd
  final String attendanceStatus; // present, late, absent, leave, half_day, holiday, off, overtime
  final String? firstPunchTime; // HH:mm
  final List<DutyTaskClaim> tasks;
  final String? submittedBy;
  final DateTime? submittedAt;
  final DateTime updatedAt;

  const DailyDutySheet({
    required this.id,
    required this.employeeId,
    required this.branchId,
    required this.date,
    this.attendanceStatus = 'present',
    this.firstPunchTime,
    required this.tasks,
    this.submittedBy,
    this.submittedAt,
    required this.updatedAt,
  });

  static const Set<String> nonWorkingStatuses = {'leave', 'holiday', 'off'};

  /// Leave, holidays, and weekly offs drop out of "possible" points.
  bool get isWorkingDay =>
      !nonWorkingStatuses.contains(attendanceStatus.trim().toLowerCase());

  /// Points a working day is worth, shared EQUALLY by that day's tasks
  /// (user, 2026-12-08: "each employee has a separate number of tasks"): 3 tasks
  /// = 33.3 each, 10 tasks = 10 each. Every working day with tasks weighs the
  /// same in the year score, whatever the number of tasks. The points typed on
  /// older tasks are no longer used for the score.
  static const double dayPoints = 100.0;

  /// Points one task of this day is worth.
  double get taskShare => tasks.isEmpty ? 0.0 : dayPoints / tasks.length;

  double get possiblePoints {
    if (!isWorkingDay || tasks.isEmpty) return 0.0;
    return dayPoints;
  }

  double get claimedPoints {
    if (!isWorkingDay) return 0.0;
    return taskShare * tasks.where((t) => t.claimedDone).length;
  }

  double get approvedPoints {
    if (!isWorkingDay) return 0.0;
    return taskShare * tasks.fold(0.0, (sum, t) => sum + t.approvedFraction);
  }

  bool get hasPendingApprovals =>
      isWorkingDay && tasks.any((t) => t.status == DutyApprovalStatus.pending);

  DailyDutySheet copyWith({
    String? id,
    String? employeeId,
    String? branchId,
    String? date,
    String? attendanceStatus,
    String? firstPunchTime,
    List<DutyTaskClaim>? tasks,
    String? submittedBy,
    DateTime? submittedAt,
    DateTime? updatedAt,
  }) {
    return DailyDutySheet(
      id: id ?? this.id,
      employeeId: employeeId ?? this.employeeId,
      branchId: branchId ?? this.branchId,
      date: date ?? this.date,
      attendanceStatus: attendanceStatus ?? this.attendanceStatus,
      firstPunchTime: firstPunchTime ?? this.firstPunchTime,
      tasks: tasks ?? this.tasks,
      submittedBy: submittedBy ?? this.submittedBy,
      submittedAt: submittedAt ?? this.submittedAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'employeeId': employeeId,
        'branchId': branchId,
        'date': date,
        'attendanceStatus': attendanceStatus,
        if (firstPunchTime != null) 'firstPunchTime': firstPunchTime,
        'tasks': tasks.map((e) => e.toMap()).toList(),
        if (submittedBy != null) 'submittedBy': submittedBy,
        if (submittedAt != null) 'submittedAt': submittedAt!.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory DailyDutySheet.fromMap(Map<String, dynamic> map) {
    final rawTasks = (map['tasks'] as List?) ?? const [];
    return DailyDutySheet(
      id: (map['id'] ?? '').toString(),
      employeeId: (map['employeeId'] ?? '').toString(),
      branchId: (map['branchId'] ?? '').toString(),
      date: (map['date'] ?? '').toString(),
      attendanceStatus: (map['attendanceStatus'] ?? 'present').toString(),
      firstPunchTime: map['firstPunchTime']?.toString(),
      tasks: rawTasks
          .whereType<Map>()
          .map((e) => DutyTaskClaim.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
      submittedBy: map['submittedBy']?.toString(),
      submittedAt: DateTime.tryParse(map['submittedAt']?.toString() ?? ''),
      updatedAt: DateTime.tryParse(map['updatedAt']?.toString() ?? '') ??
          DateTime(2026, 1, 1),
    );
  }
}

/// Request from HQ Manager to Chairman to increase, decrease, revert, or edit
/// an approved duty entry or employee increment.
class DutyChangeRequest {
  final String id;
  final String branchId;
  final String employeeId;
  final int year;
  final String targetType; // 'duty_sheet' or 'increment'
  final String targetId;
  final String? dutyId;
  final ChangeRequestAction requestedAction;
  final double? requestedValue;
  final String reason;
  final String requestedBy;
  final DateTime requestedAt;
  final ChangeRequestStatus status;
  final String? decidedBy;
  final DateTime? decidedAt;
  final String? decisionReason;

  const DutyChangeRequest({
    required this.id,
    required this.branchId,
    required this.employeeId,
    required this.year,
    required this.targetType,
    required this.targetId,
    this.dutyId,
    required this.requestedAction,
    this.requestedValue,
    required this.reason,
    required this.requestedBy,
    required this.requestedAt,
    this.status = ChangeRequestStatus.pending,
    this.decidedBy,
    this.decidedAt,
    this.decisionReason,
  });

  DutyChangeRequest copyWith({
    ChangeRequestStatus? status,
    String? decidedBy,
    DateTime? decidedAt,
    String? decisionReason,
  }) {
    return DutyChangeRequest(
      id: id,
      branchId: branchId,
      employeeId: employeeId,
      year: year,
      targetType: targetType,
      targetId: targetId,
      dutyId: dutyId,
      requestedAction: requestedAction,
      requestedValue: requestedValue,
      reason: reason,
      requestedBy: requestedBy,
      requestedAt: requestedAt,
      status: status ?? this.status,
      decidedBy: decidedBy ?? this.decidedBy,
      decidedAt: decidedAt ?? this.decidedAt,
      decisionReason: decisionReason ?? this.decisionReason,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'branchId': branchId,
        'employeeId': employeeId,
        'year': year,
        'targetType': targetType,
        'targetId': targetId,
        if (dutyId != null) 'dutyId': dutyId,
        'requestedAction': requestedAction.name,
        if (requestedValue != null) 'requestedValue': requestedValue,
        'reason': reason,
        'requestedBy': requestedBy,
        'requestedAt': requestedAt.toIso8601String(),
        'status': status.name,
        if (decidedBy != null) 'decidedBy': decidedBy,
        if (decidedAt != null) 'decidedAt': decidedAt!.toIso8601String(),
        if (decisionReason != null) 'decisionReason': decisionReason,
      };

  factory DutyChangeRequest.fromMap(Map<String, dynamic> map) {
    return DutyChangeRequest(
      id: (map['id'] ?? '').toString(),
      branchId: (map['branchId'] ?? '').toString(),
      employeeId: (map['employeeId'] ?? '').toString(),
      year: (map['year'] as num?)?.toInt() ?? 2026,
      targetType: (map['targetType'] ?? 'increment').toString(),
      targetId: (map['targetId'] ?? '').toString(),
      dutyId: map['dutyId']?.toString(),
      requestedAction:
          ChangeRequestAction.fromString(map['requestedAction']?.toString()),
      requestedValue: (map['requestedValue'] as num?)?.toDouble(),
      reason: (map['reason'] ?? '').toString(),
      requestedBy: (map['requestedBy'] ?? '').toString(),
      requestedAt: DateTime.tryParse(map['requestedAt']?.toString() ?? '') ??
          DateTime(2026, 1, 1),
      status: ChangeRequestStatus.fromString(map['status']?.toString()),
      decidedBy: map['decidedBy']?.toString(),
      decidedAt: DateTime.tryParse(map['decidedAt']?.toString() ?? ''),
      decisionReason: map['decisionReason']?.toString(),
    );
  }
}

/// Yearly increment record for an employee (with Chairman manual override support).
class IncrementRecord {
  final String id; // <employeeId>_<year>
  final String employeeId;
  final String branchId;
  final int year;
  final double currentSalary;
  final double performancePercent;
  final double proposedIncrementPercent;
  final double finalIncrementPercent;
  final IncrementOverrideAction action;
  final String? reason;
  final String? decidedBy;
  final DateTime? decidedAt;
  final List<DutyAuditEntry> history;

  const IncrementRecord({
    required this.id,
    required this.employeeId,
    required this.branchId,
    required this.year,
    required this.currentSalary,
    required this.performancePercent,
    required this.proposedIncrementPercent,
    required this.finalIncrementPercent,
    this.action = IncrementOverrideAction.autoApplied,
    this.reason,
    this.decidedBy,
    this.decidedAt,
    this.history = const [],
  });

  double get newSalary =>
      ((currentSalary * (1.0 + finalIncrementPercent / 100.0)) * 100).round() /
      100.0;

  IncrementRecord copyWith({
    double? currentSalary,
    double? performancePercent,
    double? proposedIncrementPercent,
    double? finalIncrementPercent,
    IncrementOverrideAction? action,
    String? reason,
    String? decidedBy,
    DateTime? decidedAt,
    List<DutyAuditEntry>? history,
  }) {
    return IncrementRecord(
      id: id,
      employeeId: employeeId,
      branchId: branchId,
      year: year,
      currentSalary: currentSalary ?? this.currentSalary,
      performancePercent: performancePercent ?? this.performancePercent,
      proposedIncrementPercent:
          proposedIncrementPercent ?? this.proposedIncrementPercent,
      finalIncrementPercent:
          finalIncrementPercent ?? this.finalIncrementPercent,
      action: action ?? this.action,
      reason: reason ?? this.reason,
      decidedBy: decidedBy ?? this.decidedBy,
      decidedAt: decidedAt ?? this.decidedAt,
      history: history ?? this.history,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'employeeId': employeeId,
        'branchId': branchId,
        'year': year,
        'currentSalary': currentSalary,
        'performancePercent': performancePercent,
        'proposedIncrementPercent': proposedIncrementPercent,
        'finalIncrementPercent': finalIncrementPercent,
        'action': action.name,
        if (reason != null) 'reason': reason,
        if (decidedBy != null) 'decidedBy': decidedBy,
        if (decidedAt != null) 'decidedAt': decidedAt!.toIso8601String(),
        'history': history.map((e) => e.toMap()).toList(),
      };

  factory IncrementRecord.fromMap(Map<String, dynamic> map) {
    final rawHistory = (map['history'] as List?) ?? const [];
    return IncrementRecord(
      id: (map['id'] ?? '').toString(),
      employeeId: (map['employeeId'] ?? '').toString(),
      branchId: (map['branchId'] ?? '').toString(),
      year: (map['year'] as num?)?.toInt() ?? 2026,
      currentSalary: (map['currentSalary'] as num?)?.toDouble() ?? 0.0,
      performancePercent:
          (map['performancePercent'] as num?)?.toDouble() ?? 0.0,
      proposedIncrementPercent:
          (map['proposedIncrementPercent'] as num?)?.toDouble() ?? 0.0,
      finalIncrementPercent:
          (map['finalIncrementPercent'] as num?)?.toDouble() ?? 0.0,
      action: IncrementOverrideAction.fromString(map['action']?.toString()),
      reason: map['reason']?.toString(),
      decidedBy: map['decidedBy']?.toString(),
      decidedAt: DateTime.tryParse(map['decidedAt']?.toString() ?? ''),
      history: rawHistory
          .whereType<Map>()
          .map((e) => DutyAuditEntry.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
    );
  }
}

/// Built-in default duty templates by job title.
List<DutyTemplate> defaultDutyTemplates({DateTime? now}) {
  final ts = now ?? DateTime(2026, 1, 1);

  List<DutyItem> common() => [
        DutyItem(
          id: 'common_on_time',
          titleEn: 'On-time arrival',
          titleUr: 'وقت پر حاضری',
          points: 1.0,
          isOnTimeArrival: true,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'common_conduct',
          titleEn: 'Conduct & attitude',
          titleUr: 'اخلاق و رویہ',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'common_permission',
          titleEn: 'Permission before leaving',
          titleUr: 'جانے سے پہلے اجازت',
          points: 1.0,
          assignedAt: ts,
        ),
      ];

  return [
    DutyTemplate(
      id: 'tpl_general',
      jobTitle: 'General',
      items: common(),
      updatedBy: 'system',
      updatedAt: ts,
    ),
    DutyTemplate(
      id: 'tpl_driver',
      jobTitle: 'Driver',
      items: [
        ...common(),
        DutyItem(
          id: 'driver_inside_clean',
          titleEn: 'Inside vehicle cleaning',
          titleUr: 'گاڑی کے اندر کی صفائی',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_outside_clean',
          titleEn: 'Outside vehicle cleaning',
          titleUr: 'گاڑی کے باہر کی صفائی',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_vehicle_check',
          titleEn: 'Daily vehicle check',
          titleUr: 'روزانہ گاڑی چیک اپ',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_safe_driving',
          titleEn: 'Safe driving',
          titleUr: 'محفوظ ڈرائیونگ',
          points: 2.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_traffic_rules',
          titleEn: 'Traffic rules compliance',
          titleUr: 'ٹریفک قوانین کی پابندی',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_maintenance',
          titleEn: 'Vehicle maintenance',
          titleUr: 'گاڑی کی دیکھ بھال',
          points: 1.0,
          assignedAt: ts,
        ),
        DutyItem(
          id: 'driver_instructions',
          titleEn: 'Following instructions',
          titleUr: 'ہدایات پر عمل',
          points: 1.0,
          assignedAt: ts,
        ),
      ],
      updatedBy: 'system',
      updatedAt: ts,
    ),
    DutyTemplate(
      id: 'tpl_dispenser',
      jobTitle: 'Dispenser',
      items: [
        ...common(),
        DutyItem(
          id: 'disp_area_clean',
          titleEn: 'Dispensary area cleaning',
          titleUr: 'ڈسپنسری کی صفائی',
          points: 1.0,
          assignedAt: ts,
        ),
      ],
      updatedBy: 'system',
      updatedAt: ts,
    ),
    DutyTemplate(
      id: 'tpl_receptionist',
      jobTitle: 'Receptionist',
      items: [
        ...common(),
        DutyItem(
          id: 'rec_area_clean',
          titleEn: 'Reception area cleaning',
          titleUr: 'استقبالیہ کی صفائی',
          points: 1.0,
          assignedAt: ts,
        ),
      ],
      updatedBy: 'system',
      updatedAt: ts,
    ),
  ];
}
