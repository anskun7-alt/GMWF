// test/duty_rules_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:gmwf/Pages/office/duty/duty_models.dart';
import 'package:gmwf/Pages/office/duty/duty_rules.dart';

void main() {
  group('DutyRules.incrementPercentForScore', () {
    test('maps performance percentages to exact increment curve', () {
      expect(DutyRules.incrementPercentForScore(0), 0);
      expect(DutyRules.incrementPercentForScore(89.99), 0);
      expect(DutyRules.incrementPercentForScore(90.0), 10);
      expect(DutyRules.incrementPercentForScore(95.0), 10);
      expect(DutyRules.incrementPercentForScore(95.9), 10);
      expect(DutyRules.incrementPercentForScore(96.0), 12);
      expect(DutyRules.incrementPercentForScore(97.0), 14);
      expect(DutyRules.incrementPercentForScore(98.0), 16);
      expect(DutyRules.incrementPercentForScore(99.0), 18);
      expect(DutyRules.incrementPercentForScore(100.0), 20);
    });
  });

  group('DutyItem.isActiveOnDate', () {
    final now = DateTime(2026, 12, 1);

    test('handles permanent, temporary, and one-day duties', () {
      final permanent = DutyItem(
        id: 'd1',
        titleEn: 'Conduct',
        titleUr: 'اخلاق',
        points: 1,
        durationType: DutyDurationType.permanent,
        assignedAt: now,
      );
      final temporary = DutyItem(
        id: 'd2',
        titleEn: 'Ramadan Tent',
        titleUr: 'رمضان کیمپ',
        points: 1.5,
        durationType: DutyDurationType.temporary,
        startDate: '2026-03-01',
        endDate: '2026-03-30',
        assignedAt: now,
      );
      final oneDay = DutyItem(
        id: 'd3',
        titleEn: 'Special Inspection',
        titleUr: 'خصوصی معائنہ',
        points: 2,
        durationType: DutyDurationType.oneDay,
        singleDate: '2026-03-15',
        assignedAt: now,
      );

      expect(permanent.isActiveOnDate('2026-03-15'), isTrue);
      expect(temporary.isActiveOnDate('2026-02-28'), isFalse);
      expect(temporary.isActiveOnDate('2026-03-15'), isTrue);
      expect(temporary.isActiveOnDate('2026-03-31'), isFalse);
      expect(oneDay.isActiveOnDate('2026-03-14'), isFalse);
      expect(oneDay.isActiveOnDate('2026-03-15'), isTrue);
    });
  });

  group('SupervisorRoles.defaultForDepartment', () {
    test('maps departments and roles to expected supervisors', () {
      expect(
        SupervisorRoles.defaultForDepartment('Madrassa'),
        SupervisorRoles.principal,
      );
      expect(
        SupervisorRoles.defaultForDepartment('School'),
        SupervisorRoles.schoolPrincipal,
      );
      expect(
        SupervisorRoles.defaultForDepartment('Dispensary', isBranchStaff: true),
        SupervisorRoles.branchManager,
      );
      expect(
        SupervisorRoles.defaultForDepartment('Dispensary', isBranchStaff: false),
        SupervisorRoles.hqManager,
      );
      expect(
        SupervisorRoles.defaultForDepartment('Office', employeeRole: 'hq_manager'),
        SupervisorRoles.chairman,
      );
    });
  });

  group('DutyRules.isOnTimeArrival', () {
    test('detects on-time vs late using shift start + grace', () {
      expect(
        DutyRules.isOnTimeArrival(
          firstPunchHHmm: '09:05',
          shiftStartHHmm: '09:00',
          graceMinutes: 10,
        ),
        isTrue,
      );
      expect(
        DutyRules.isOnTimeArrival(
          firstPunchHHmm: '09:10',
          shiftStartHHmm: '09:00',
          graceMinutes: 10,
        ),
        isTrue,
      );
      expect(
        DutyRules.isOnTimeArrival(
          firstPunchHHmm: '09:11',
          shiftStartHHmm: '09:00',
          graceMinutes: 10,
        ),
        isFalse,
      );
      expect(
        DutyRules.isOnTimeArrival(
          firstPunchHHmm: null,
          shiftStartHHmm: '09:00',
        ),
        isNull,
      );
    });
  });

  group('DailyDutySheet workflow & YearPerformanceSummary', () {
    final duties = defaultDutyTemplates()
        .firstWhere((t) => t.jobTitle == 'Driver')
        .items;

    test('auto-marks on-time arrival, supports half points, and excludes leave/off', () {
      var sheet1 = DutyRules.buildDailySheet(
        employeeId: 'emp1',
        branchId: 'hq',
        date: '2026-11-27',
        assignedDuties: duties,
        firstPunchHHmm: '09:04',
        shiftStartHHmm: '09:00',
      );

      // On-time arrival should be pre-claimed
      final onTimeTask =
          sheet1.tasks.firstWhere((t) => t.isOnTimeArrival);
      expect(onTimeTask.claimedDone, isTrue);
      expect(onTimeTask.enteredBy, 'biometric_auto');

      // Employee claims remaining tasks, supervisor approves with a half-point partial
      for (final t in sheet1.tasks) {
        if (!t.isOnTimeArrival) {
          sheet1 = DutyRules.claimTask(
            sheet: sheet1,
            dutyId: t.dutyId,
            done: true,
            actorId: 'emp1',
            actorRole: 'driver',
          );
        }
      }
      for (final t in sheet1.tasks) {
        if (t.dutyId == 'driver_safe_driving') {
          sheet1 = DutyRules.reviewTask(
            sheet: sheet1,
            dutyId: t.dutyId,
            decision: DutyApprovalStatus.partial,
            partialPoints: 1.5,
            actorId: 'hq1',
            actorRole: SupervisorRoles.hqManager,
            reason: 'Minor speeding warning',
          );
        } else {
          sheet1 = DutyRules.reviewTask(
            sheet: sheet1,
            dutyId: t.dutyId,
            decision: DutyApprovalStatus.approved,
            actorId: 'hq1',
            actorRole: SupervisorRoles.hqManager,
          );
        }
      }

      // Driver template has 11 possible points; 10.5 approved
      expect(sheet1.possiblePoints, 11.0);
      expect(sheet1.approvedPoints, 10.5);

      // Leave day should contribute 0 possible and 0 approved
      final leaveSheet = DutyRules.buildDailySheet(
        employeeId: 'emp1',
        branchId: 'hq',
        date: '2026-11-28',
        assignedDuties: duties,
        attendanceStatus: 'leave',
      );
      expect(leaveSheet.isWorkingDay, isFalse);
      expect(leaveSheet.possiblePoints, 0.0);

      final summary = DutyRules.evaluateYearPerformance(
        sheets: [sheet1, leaveSheet],
        currentSalary: 40000,
        remainingWorkingDaysInYear: 20,
      );

      expect(summary.workingDaysCount, 1);
      expect(summary.approvedPoints, 10.5);
      expect(summary.possiblePoints, 11.0);
      // 10.5 / 11 = 95.4545% -> 10% increment -> 44,000
      expect(summary.performancePercent, closeTo(95.45, 0.01));
      expect(summary.percentageDrop, closeTo(4.55, 0.01));
      expect(summary.currentIncrementPercent, 10.0);
      expect(summary.currentSalary, 40000);
      expect(summary.potentialNextYearSalary, 44000);
      expect(summary.missedTasks.first.dutyId, 'driver_safe_driving');
      expect(summary.nextTier?.requiredPercent, 96.0);
      expect(summary.nextTier?.incrementPercent, 12.0);
    });

    test('revoking an approved task removes its points and keeps audit log', () {
      var sheet = DutyRules.buildDailySheet(
        employeeId: 'emp1',
        branchId: 'hq',
        date: '2026-11-27',
        assignedDuties: duties.take(2).toList(),
      );
      sheet = DutyRules.reviewTask(
        sheet: sheet,
        dutyId: 'common_conduct',
        decision: DutyApprovalStatus.approved,
        actorId: 'hq1',
        actorRole: SupervisorRoles.hqManager,
      );
      expect(sheet.approvedPoints, 1.0);

      sheet = DutyRules.reviewTask(
        sheet: sheet,
        dutyId: 'common_conduct',
        decision: DutyApprovalStatus.revoked,
        actorId: 'chair1',
        actorRole: SupervisorRoles.chairman,
        reason: 'Misconduct reported',
      );
      expect(sheet.approvedPoints, 0.0);
      final task = sheet.tasks.firstWhere((t) => t.dutyId == 'common_conduct');
      expect(task.auditLog.length, 2);
      expect(task.auditLog.last.action, DutyEntryAction.revoked);
    });
  });

  group('Chairman overrides & HQ Manager change requests', () {
    final baseIncrement = IncrementRecord(
      id: 'emp1_2026',
      employeeId: 'emp1',
      branchId: 'hq',
      year: 2026,
      currentSalary: 50000,
      performancePercent: 95.0,
      proposedIncrementPercent: 10.0,
      finalIncrementPercent: 10.0,
    );

    test('Chairman can block, revert, increase, or decrease manually', () {
      final blocked = DutyRules.applyChairmanIncrementOverride(
        record: baseIncrement,
        action: IncrementOverrideAction.blocked,
        chairmanId: 'chair1',
        reason: 'Disciplinary hold',
      );
      expect(blocked.finalIncrementPercent, 0.0);
      expect(blocked.newSalary, 50000);

      final increased = DutyRules.applyChairmanIncrementOverride(
        record: blocked,
        action: IncrementOverrideAction.increased,
        chairmanId: 'chair1',
        manualIncrementPercent: 15.0,
        reason: 'Special merit',
      );
      expect(increased.finalIncrementPercent, 15.0);
      expect(increased.newSalary, 57500);
      expect(increased.history.length, 2);
    });

    test('HQ Manager request updates increment only when Chairman approves', () {
      final req = DutyChangeRequest(
        id: 'req1',
        branchId: 'hq',
        employeeId: 'emp1',
        year: 2026,
        targetType: 'increment',
        targetId: 'emp1_2026',
        requestedAction: ChangeRequestAction.increase,
        requestedValue: 14.0,
        reason: 'Extra night shifts',
        requestedBy: 'hq1',
        requestedAt: DateTime(2026, 12, 1),
      );

      final denied = DutyRules.decideIncrementChangeRequest(
        request: req,
        incrementRecord: baseIncrement,
        approve: false,
        chairmanId: 'chair1',
        decisionReason: 'Not eligible',
      );
      expect(denied.request.status, ChangeRequestStatus.denied);
      expect(denied.updatedIncrement, isNull);

      final approved = DutyRules.decideIncrementChangeRequest(
        request: req,
        incrementRecord: baseIncrement,
        approve: true,
        chairmanId: 'chair1',
        decisionReason: 'Approved',
      );
      expect(approved.request.status, ChangeRequestStatus.approved);
      expect(approved.updatedIncrement?.finalIncrementPercent, 14.0);
      expect(approved.updatedIncrement?.newSalary, 57000);
    });

    test('DailyDutySheet round-trips through toMap / fromMap', () {
      final sheet = DailyDutySheet(
        id: 'emp1_2026-12-01',
        employeeId: 'emp1',
        branchId: 'hq',
        date: '2026-12-01',
        tasks: const [
          DutyTaskClaim(
            dutyId: 'd1',
            dutyTitleEn: 'On-time arrival',
            dutyTitleUr: 'وقت پر حاضری',
            maxPoints: 1.0,
            claimedDone: true,
            status: DutyApprovalStatus.approved,
            approvedPoints: 1.0,
          ),
        ],
        updatedAt: DateTime(2026, 12, 1),
      );
      final restored = DailyDutySheet.fromMap(sheet.toMap());
      expect(restored.id, sheet.id);
      expect(restored.approvedPoints, 1.0);
      expect(restored.tasks.first.dutyTitleUr, 'وقت پر حاضری');
    });
  });
}
