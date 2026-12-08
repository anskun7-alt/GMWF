// lib/Pages/office/duty/duty_rules.dart

import 'duty_models.dart';

/// Increment tier information for target-to-next-tier calculations.
class IncrementTierTarget {
  final double requiredPercent;
  final double incrementPercent;
  final double? additionalPointsNeeded;

  const IncrementTierTarget({
    required this.requiredPercent,
    required this.incrementPercent,
    this.additionalPointsNeeded,
  });
}

/// Breakdown of a task that was not done / not marked / not fully approved.
class MissedTaskStat {
  final String dutyId;
  final String titleEn;
  final String titleUr;
  final int notMarkedCount;
  final int rejectedOrPartialCount;
  final double missedPoints;
  final double possiblePoints;

  const MissedTaskStat({
    required this.dutyId,
    required this.titleEn,
    required this.titleUr,
    required this.notMarkedCount,
    required this.rejectedOrPartialCount,
    required this.missedPoints,
    required this.possiblePoints,
  });

  int get totalMissedOccurrences => notMarkedCount + rejectedOrPartialCount;
}

/// Complete yearly performance & salary projection summary for an employee.
class YearPerformanceSummary {
  final int workingDaysCount;
  final double approvedPoints;
  final double possiblePoints;
  final double performancePercent;
  final double percentageDrop;
  final double currentIncrementPercent;
  final double currentSalary;
  final double potentialNextYearSalary;
  final double? projectedYearEndPercent;
  final double? projectedYearEndIncrementPercent;
  final double? projectedYearEndSalary;
  final double? maxPossibleYearEndPercent;
  final IncrementTierTarget? nextTier;
  final List<MissedTaskStat> missedTasks;

  /// Tasks on all counted days together (for "tasks a day").
  final int taskCount;

  /// False when no working day with tasks exists yet (score means nothing).
  bool get hasData => possiblePoints > 0;

  /// Average number of tasks on a counted day.
  double get tasksPerDay => workingDaysCount > 0 ? taskCount / workingDaysCount : 0.0;

  /// Rupee amount the increment adds to this person's own salary.
  double get incrementAmount => potentialNextYearSalary - currentSalary;

  const YearPerformanceSummary({
    this.taskCount = 0,
    required this.workingDaysCount,
    required this.approvedPoints,
    required this.possiblePoints,
    required this.performancePercent,
    required this.percentageDrop,
    required this.currentIncrementPercent,
    required this.currentSalary,
    required this.potentialNextYearSalary,
    this.projectedYearEndPercent,
    this.projectedYearEndIncrementPercent,
    this.projectedYearEndSalary,
    this.maxPossibleYearEndPercent,
    this.nextTier,
    this.missedTasks = const [],
  });
}

/// Pure rules and calculations for Staff Duty Points & Yearly Increment.
class DutyRules {
  static const int defaultGraceMinutes = 10;

  /// Ordered increment tiers:
  /// - below 90% -> 0%
  /// - 90% to 95% -> 10%
  /// - 96% -> 12%
  /// - 97% -> 14%
  /// - 98% -> 16%
  /// - 99% -> 18%
  /// - 100% -> 20%
  static double incrementPercentForScore(double performancePercent) {
    if (performancePercent < 90.0) return 0.0;
    if (performancePercent < 96.0) return 10.0;
    if (performancePercent < 97.0) return 12.0;
    if (performancePercent < 98.0) return 14.0;
    if (performancePercent < 99.0) return 16.0;
    if (performancePercent < 100.0) return 18.0;
    return 20.0;
  }

  /// Parses 'HH:mm' or 'HH:mm:ss' into minutes since midnight. Returns null if invalid.
  static int? parseTimeToMinutes(String? timeStr) {
    if (timeStr == null) return null;
    final trimmed = timeStr.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(':');
    if (parts.length < 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return hour * 60 + minute;
  }

  /// Checks whether [firstPunchHHmm] is within [shiftStartHHmm] + [graceMinutes].
  /// Returns null when either time is missing/invalid.
  static bool? isOnTimeArrival({
    required String? firstPunchHHmm,
    required String? shiftStartHHmm,
    int graceMinutes = defaultGraceMinutes,
  }) {
    final punchMin = parseTimeToMinutes(firstPunchHHmm);
    final shiftMin = parseTimeToMinutes(shiftStartHHmm);
    if (punchMin == null || shiftMin == null) return null;
    return punchMin <= (shiftMin + graceMinutes);
  }

  /// Evaluates yearly performance, side-by-side salary potential, % drop,
  /// year-end estimate, next-tier target, and most missed/unmarked tasks.
  static YearPerformanceSummary evaluateYearPerformance({
    required List<DailyDutySheet> sheets,
    required double currentSalary,
    int? remainingWorkingDaysInYear,
  }) {
    int workingDays = 0;
    int taskCount = 0;
    double approved = 0.0;
    double possible = 0.0;

    final Map<String, _MutableMissedStat> missedByDuty = {};

    for (final sheet in sheets) {
      // A day with no tasks (or off / leave / holiday) does not count.
      if (!sheet.isWorkingDay || sheet.tasks.isEmpty) continue;
      workingDays++;
      taskCount += sheet.tasks.length;
      approved += sheet.approvedPoints;
      possible += sheet.possiblePoints;

      // Each task is an equal share of the day (DailyDutySheet.dayPoints).
      final share = sheet.taskShare;
      for (final task in sheet.tasks) {
        final missed = share * (1.0 - task.approvedFraction);
        final stat = missedByDuty.putIfAbsent(
          task.dutyId,
          () => _MutableMissedStat(
            dutyId: task.dutyId,
            titleEn: task.dutyTitleEn,
            titleUr: task.dutyTitleUr,
          ),
        );
        stat.possiblePoints += share;
        if (missed > 0) {
          stat.missedPoints += missed;
          if (!task.claimedDone) {
            stat.notMarkedCount++;
          } else {
            stat.rejectedOrPartialCount++;
          }
        }
      }
    }

    final double pct =
        possible > 0 ? ((approved / possible) * 100.0).clamp(0.0, 100.0) : 0.0;
    final double drop = possible > 0 ? (100.0 - pct).clamp(0.0, 100.0) : 0.0;
    final double incPct = incrementPercentForScore(pct);
    final double nextSalary =
        ((currentSalary * (1.0 + incPct / 100.0)) * 100).round() / 100.0;

    // Year-end projection assuming current average daily points continue.
    double? projectedPct;
    double? projectedInc;
    double? projectedSalary;
    double? maxPossiblePct;
    IncrementTierTarget? nextTier;

    final double avgDailyPossible =
        workingDays > 0 ? (possible / workingDays) : 0.0;

    if (remainingWorkingDaysInYear != null &&
        remainingWorkingDaysInYear > 0 &&
        workingDays > 0 &&
        avgDailyPossible > 0) {
      final double remPossible = remainingWorkingDaysInYear * avgDailyPossible;
      final double totalYearPossible = possible + remPossible;

      // At current pace: projected percentage equals current percentage.
      projectedPct = pct;
      projectedInc = incrementPercentForScore(projectedPct);
      projectedSalary =
          ((currentSalary * (1.0 + projectedInc / 100.0)) * 100).round() /
              100.0;

      // Best possible year-end if employee gets 100% on all remaining days.
      maxPossiblePct =
          (((approved + remPossible) / totalYearPossible) * 100.0)
              .clamp(0.0, 100.0);

      nextTier = _computeNextTier(
        currentPercent: pct,
        currentApproved: approved,
        totalYearPossible: totalYearPossible,
      );
    } else {
      nextTier = _computeNextTier(
        currentPercent: pct,
        currentApproved: approved,
        totalYearPossible: possible,
      );
    }

    final missedList = missedByDuty.values
        .where((s) => s.missedPoints > 0)
        .map((s) => s.toStat())
        .toList()
      ..sort((a, b) {
        final cmp = b.missedPoints.compareTo(a.missedPoints);
        if (cmp != 0) return cmp;
        return b.totalMissedOccurrences.compareTo(a.totalMissedOccurrences);
      });

    return YearPerformanceSummary(
      taskCount: taskCount,
      workingDaysCount: workingDays,
      approvedPoints: approved,
      possiblePoints: possible,
      performancePercent: pct,
      percentageDrop: drop,
      currentIncrementPercent: incPct,
      currentSalary: currentSalary,
      potentialNextYearSalary: nextSalary,
      projectedYearEndPercent: projectedPct,
      projectedYearEndIncrementPercent: projectedInc,
      projectedYearEndSalary: projectedSalary,
      maxPossibleYearEndPercent: maxPossiblePct,
      nextTier: nextTier,
      missedTasks: missedList,
    );
  }

  static IncrementTierTarget? _computeNextTier({
    required double currentPercent,
    required double currentApproved,
    required double totalYearPossible,
  }) {
    const thresholds = <(double, double)>[
      (90.0, 10.0),
      (96.0, 12.0),
      (97.0, 14.0),
      (98.0, 16.0),
      (99.0, 18.0),
      (100.0, 20.0),
    ];

    for (final (reqPct, incPct) in thresholds) {
      if (currentPercent < reqPct) {
        final double? needed = totalYearPossible > 0
            ? ((reqPct / 100.0) * totalYearPossible - currentApproved)
                .clamp(0.0, double.infinity)
            : null;
        return IncrementTierTarget(
          requiredPercent: reqPct,
          incrementPercent: incPct,
          additionalPointsNeeded: needed,
        );
      }
    }
    return null;
  }

  /// Builds a [DailyDutySheet] for [date] from active [assignedDuties] and
  /// attendance info, auto-marking the On-Time Arrival duty when punch data exists.
  static DailyDutySheet buildDailySheet({
    required String employeeId,
    required String branchId,
    required String date,
    required List<DutyItem> assignedDuties,
    String attendanceStatus = 'present',
    String? firstPunchHHmm,
    String? shiftStartHHmm,
    int graceMinutes = defaultGraceMinutes,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final active =
        assignedDuties.where((d) => d.isActiveOnDate(date)).toList();
    final bool? onTime = isOnTimeArrival(
      firstPunchHHmm: firstPunchHHmm,
      shiftStartHHmm: shiftStartHHmm,
      graceMinutes: graceMinutes,
    );

    final tasks = active.map((duty) {
      if (duty.isOnTimeArrival && onTime != null) {
        return DutyTaskClaim(
          dutyId: duty.id,
          dutyTitleEn: duty.titleEn,
          dutyTitleUr: duty.titleUr,
          maxPoints: duty.points,
          claimedDone: onTime,
          claimedAt: ts,
          enteredBy: 'biometric_auto',
          status: DutyApprovalStatus.pending,
          approvedPoints: 0.0,
          isOnTimeArrival: true,
          auditLog: [
            DutyAuditEntry(
              action: DutyEntryAction.claimed,
              actorId: 'system',
              actorRole: 'system',
              timestamp: ts,
              pointsAwarded: onTime ? duty.points : 0.0,
              reason: onTime
                  ? 'On-time punch ($firstPunchHHmm <= $shiftStartHHmm + ${graceMinutes}m)'
                  : 'Late punch ($firstPunchHHmm > $shiftStartHHmm + ${graceMinutes}m)',
              enteredBy: 'biometric_auto',
            ),
          ],
        );
      }

      return DutyTaskClaim(
        dutyId: duty.id,
        dutyTitleEn: duty.titleEn,
        dutyTitleUr: duty.titleUr,
        maxPoints: duty.points,
        isOnTimeArrival: duty.isOnTimeArrival,
      );
    }).toList();

    return DailyDutySheet(
      id: '${employeeId}_$date',
      employeeId: employeeId,
      branchId: branchId,
      date: date,
      attendanceStatus: attendanceStatus,
      firstPunchTime: firstPunchHHmm,
      tasks: tasks,
      updatedAt: ts,
    );
  }

  /// Tasks active on the sheet's day that the sheet does not hold yet
  /// (assigned after the sheet was made).
  static List<DutyTaskClaim> tasksMissingFromSheet(
    DailyDutySheet sheet,
    List<DutyItem> assignedDuties,
  ) {
    final have = {for (final t in sheet.tasks) t.dutyId};
    return [
      for (final d in assignedDuties)
        if (d.isActiveOnDate(sheet.date) && !have.contains(d.id))
          DutyTaskClaim(
            dutyId: d.id,
            dutyTitleEn: d.titleEn,
            dutyTitleUr: d.titleUr,
            maxPoints: d.points,
            isOnTimeArrival: d.isOnTimeArrival,
          ),
    ];
  }

  /// Employee (or HQ Manager on their behalf) claims a task as done/not done.
  static DailyDutySheet claimTask({
    required DailyDutySheet sheet,
    required String dutyId,
    required bool done,
    required String actorId,
    required String actorRole,
    String? enteredBy,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final updatedTasks = sheet.tasks.map((t) {
      if (t.dutyId != dutyId) return t;
      final entry = DutyAuditEntry(
        action: DutyEntryAction.claimed,
        actorId: actorId,
        actorRole: actorRole,
        timestamp: ts,
        enteredBy: enteredBy,
      );
      return t.copyWith(
        claimedDone: done,
        claimedAt: ts,
        enteredBy: enteredBy,
        auditLog: [...t.auditLog, entry],
      );
    }).toList();

    return sheet.copyWith(
      tasks: updatedTasks,
      submittedBy: enteredBy ?? actorId,
      submittedAt: ts,
      updatedAt: ts,
    );
  }

  /// Supervisor or Chairman approves, partially approves, rejects, or revokes a task.
  static DailyDutySheet reviewTask({
    required DailyDutySheet sheet,
    required String dutyId,
    required DutyApprovalStatus decision,
    required String actorId,
    required String actorRole,
    double? partialPoints,
    String? reason,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final updatedTasks = sheet.tasks.map((t) {
      if (t.dutyId != dutyId) return t;

      double awarded;
      DutyEntryAction action;
      switch (decision) {
        case DutyApprovalStatus.approved:
          awarded = t.maxPoints;
          action = DutyEntryAction.approved;
          break;
        case DutyApprovalStatus.partial:
          awarded = (partialPoints ?? 0.0).clamp(0.0, t.maxPoints);
          action = DutyEntryAction.partial;
          break;
        case DutyApprovalStatus.rejected:
          awarded = 0.0;
          action = DutyEntryAction.rejected;
          break;
        case DutyApprovalStatus.revoked:
          awarded = 0.0;
          action = DutyEntryAction.revoked;
          break;
        case DutyApprovalStatus.pending:
          awarded = 0.0;
          action = DutyEntryAction.edited;
          break;
      }

      final entry = DutyAuditEntry(
        action: action,
        actorId: actorId,
        actorRole: actorRole,
        timestamp: ts,
        pointsAwarded: awarded,
        reason: reason,
      );

      return t.copyWith(
        status: decision,
        approvedPoints: awarded,
        auditLog: [...t.auditLog, entry],
      );
    }).toList();

    return sheet.copyWith(tasks: updatedTasks, updatedAt: ts);
  }

  /// Rejects every task still waiting for review on [sheet] ("Reject all",
  /// user 2026-12-08). Tasks already decided are left as they are.
  static DailyDutySheet rejectAllPending({
    required DailyDutySheet sheet,
    required String actorId,
    required String actorRole,
    String reason = 'Rejected all by supervisor',
    DateTime? now,
  }) {
    var updated = sheet;
    for (final t in sheet.tasks) {
      if (t.status != DutyApprovalStatus.pending) continue;
      updated = reviewTask(
        sheet: updated,
        dutyId: t.dutyId,
        decision: DutyApprovalStatus.rejected,
        actorId: actorId,
        actorRole: actorRole,
        reason: reason,
        now: now,
      );
    }
    return updated;
  }

  // ── Who has tasks, who sees what (user, 2026-12-08) ───────────────────────

  static String _role(Object? r) => (r ?? '').toString().trim().toLowerCase().replaceAll('_', ' ');

  /// The Chairman never has tasks assigned (user, 2026-12-08).
  static bool isTaskFreeRole(Object? role) {
    final r = _role(role);
    return r == 'chairman' || r == 'ceo';
  }

  /// A staff record of the Chairman (job title or the linked account's role).
  static bool isTaskFreeEmployee(Map<String, dynamic>? emp, {Object? accountRole}) {
    if (isTaskFreeRole(accountRole)) return true;
    if (emp == null) return false;
    for (final k in const ['role', 'designation', 'jobTitle', 'position', 'userRole']) {
      if (isTaskFreeRole(emp[k])) return true;
    }
    return false;
  }

  /// Chairman and HQ Manager see the tasks of every branch (only they touch
  /// other branches' data); everyone else only their own branch.
  static bool seesAllBranches(Object? role) {
    final r = _role(role);
    return r == 'chairman' ||
        r == 'ceo' ||
        r == 'admin' ||
        r == 'hq manager' ||
        r == 'hqmanager' ||
        r == 'headquarters manager' ||
        r == 'hq' ||
        r == 'manager';
  }

  /// One person's day in the "Team today" list: nothing ticked = pending,
  /// some ticked = partial, all ticked = done (user, 2026-12-08).
  /// [sheet] null = the person has not opened today yet; [dueCount] = tasks
  /// due today from their assignments.
  static TeamDayStatus teamDayStatus({DailyDutySheet? sheet, required int dueCount}) {
    if (sheet == null) return dueCount == 0 ? TeamDayStatus.noTasks : TeamDayStatus.pending;
    if (!sheet.isWorkingDay) return TeamDayStatus.dayOff;
    final tasks = sheet.tasks.where((t) => !t.isOnTimeArrival).toList();
    if (tasks.isEmpty) return TeamDayStatus.noTasks;
    final done = tasks.where((t) => t.claimedDone).length;
    if (done == 0) return TeamDayStatus.pending;
    if (done == tasks.length) return TeamDayStatus.done;
    return TeamDayStatus.partial;
  }

  /// Chairman manually overrides an employee's increment (approve, block, revert,
  /// increase, or decrease) with an append-only audit entry.
  static IncrementRecord applyChairmanIncrementOverride({
    required IncrementRecord record,
    required IncrementOverrideAction action,
    required String chairmanId,
    double? manualIncrementPercent,
    String? reason,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    double finalPct;
    DutyEntryAction auditAction;

    switch (action) {
      case IncrementOverrideAction.blocked:
        finalPct = 0.0;
        auditAction = DutyEntryAction.incrementBlocked;
        break;
      case IncrementOverrideAction.reverted:
        finalPct = 0.0;
        auditAction = DutyEntryAction.incrementReverted;
        break;
      case IncrementOverrideAction.increased:
        finalPct =
            (manualIncrementPercent ?? record.proposedIncrementPercent)
                .clamp(0.0, 100.0);
        auditAction = DutyEntryAction.incrementIncreased;
        break;
      case IncrementOverrideAction.decreased:
        finalPct =
            (manualIncrementPercent ?? record.proposedIncrementPercent)
                .clamp(0.0, 100.0);
        auditAction = DutyEntryAction.incrementDecreased;
        break;
      case IncrementOverrideAction.approved:
        finalPct = manualIncrementPercent ?? record.proposedIncrementPercent;
        auditAction = DutyEntryAction.incrementApproved;
        break;
      case IncrementOverrideAction.autoApplied:
        finalPct = record.proposedIncrementPercent;
        auditAction = DutyEntryAction.incrementProposed;
        break;
    }

    final entry = DutyAuditEntry(
      action: auditAction,
      actorId: chairmanId,
      actorRole: SupervisorRoles.chairman,
      timestamp: ts,
      pointsAwarded: finalPct,
      reason: reason,
    );

    return record.copyWith(
      finalIncrementPercent: finalPct,
      action: action,
      reason: reason,
      decidedBy: chairmanId,
      decidedAt: ts,
      history: [...record.history, entry],
    );
  }

  /// Resolves an HQ Manager -> Chairman change request.
  /// Underlying [incrementRecord] is updated ONLY when [approve] is true.
  static ({DutyChangeRequest request, IncrementRecord? updatedIncrement})
      decideIncrementChangeRequest({
    required DutyChangeRequest request,
    required IncrementRecord incrementRecord,
    required bool approve,
    required String chairmanId,
    String? decisionReason,
    DateTime? now,
  }) {
    final ts = now ?? DateTime.now();
    final decidedRequest = request.copyWith(
      status:
          approve ? ChangeRequestStatus.approved : ChangeRequestStatus.denied,
      decidedBy: chairmanId,
      decidedAt: ts,
      decisionReason: decisionReason,
    );

    if (!approve) {
      return (request: decidedRequest, updatedIncrement: null);
    }

    IncrementOverrideAction overrideAction;
    switch (request.requestedAction) {
      case ChangeRequestAction.increase:
        overrideAction = IncrementOverrideAction.increased;
        break;
      case ChangeRequestAction.decrease:
        overrideAction = IncrementOverrideAction.decreased;
        break;
      case ChangeRequestAction.revert:
        overrideAction = IncrementOverrideAction.reverted;
        break;
      case ChangeRequestAction.edit:
        overrideAction = IncrementOverrideAction.approved;
        break;
    }

    final updated = applyChairmanIncrementOverride(
      record: incrementRecord,
      action: overrideAction,
      chairmanId: chairmanId,
      manualIncrementPercent: request.requestedValue,
      reason: decisionReason ?? request.reason,
      now: ts,
    );

    return (request: decidedRequest, updatedIncrement: updated);
  }
}

/// A person's tasks today, as shown to managers.
enum TeamDayStatus { pending, partial, done, noTasks, dayOff }

class _MutableMissedStat {
  final String dutyId;
  final String titleEn;
  final String titleUr;
  int notMarkedCount = 0;
  int rejectedOrPartialCount = 0;
  double missedPoints = 0.0;
  double possiblePoints = 0.0;

  _MutableMissedStat({
    required this.dutyId,
    required this.titleEn,
    required this.titleUr,
  });

  MissedTaskStat toStat() => MissedTaskStat(
        dutyId: dutyId,
        titleEn: titleEn,
        titleUr: titleUr,
        notMarkedCount: notMarkedCount,
        rejectedOrPartialCount: rejectedOrPartialCount,
        missedPoints: missedPoints,
        possiblePoints: possiblePoints,
      );
}
