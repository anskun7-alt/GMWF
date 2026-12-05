import 'package:cloud_firestore/cloud_firestore.dart';
import 'madrassa_config.dart';

class MadrassaFeeLogic {
  /// Safely converts whatever Map-ish value comes back from Firestore /
  /// Hive / local-storage into a proper `Map<String, dynamic>`. Both
  /// Firestore and Hive can hand back a raw `Map<dynamic, dynamic>` for
  /// nested maps (Hive in particular doesn't reliably preserve generic
  /// type parameters on round-trip even when the data was sanitized to
  /// `Map<String, dynamic>` before being stored), and a direct
  /// `as Map<String, dynamic>` cast on that throws:
  ///   "type '_Map<dynamic, dynamic>' is not a subtype of type
  ///    'Map<String, dynamic>?' in type cast"
  /// `Map<String, dynamic>.from(...)` re-keys everything as Strings
  /// instead of doing an unsafe runtime cast, so this never throws for a
  /// Map of any shape.
  static Map<String, dynamic>? _asStringMap(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  static DateTime? parseStudentJoinDate(Map<String, dynamic> studentData) {
    final raw = studentData['joinDate'] ??
        studentData['admissionDate'] ??
        studentData['enrollmentDate'] ??
        studentData['createdDate'] ??
        studentData['createdAt'] ??
        studentData['dateOfAdmission'];
    if (raw == null) return null;
    return _parseDateTime(raw);
  }

  static DateTime _parseDateTime(dynamic val) {
    if (val == null) return DateTime.now();
    if (val is Timestamp) return val.toDate();
    if (val is String) {
      return DateTime.tryParse(val) ?? DateTime.now();
    }
    if (val is DateTime) return val;
    return DateTime.now();
  }

  /// Date of one daily-log document: its `dateKey` / `id` field (local cache)
  /// or the Firestore document id. Null when it cannot be read.
  static DateTime? _logDate(dynamic doc, Map<String, dynamic> data) {
    final raw = data['dateKey'] ?? data['id'] ?? (doc is DocumentSnapshot ? doc.id : null);
    if (raw == null) return null;
    final s = raw.toString();
    final d = DateTime.tryParse(s.length >= 10 ? s.substring(0, 10) : s);
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  static bool _hasAttendanceMark(Map<String, dynamic> sLog) {
    final att = sLog['attendance']?.toString().toLowerCase().trim() ?? '';
    return att == 'present' || att == 'absent' || att == 'leave' || att == 'late';
  }

  /// Fee counting rules (user, 2026-12-03):
  /// - Only the month's real working days count: no Sundays, no holidays,
  ///   no day before joining / while inactive, no day still to come, and no
  ///   "closed" day (a past working day on which nobody's attendance was
  ///   marked at all, while other days of the month were marked).
  /// - Each day counts at most once per item, so no count can pass the
  ///   student's working days (the "28/26" replies).
  /// - Approved leave counts as present, uniform clean AND message replied:
  ///   nothing is asked of a student on leave.
  /// - A reply saved on a closed day (e.g. Saturday's message answered on
  ///   Sunday) is credited to the student's previous working day if that day
  ///   has no reply yet; otherwise it is ignored.
  /// - PTM: charged only when the PTM was held (someone marked as attended)
  ///   and its date has passed; a student who joined after it is not charged.
  /// Nothing is written: this only reads the logs.
  static Map<String, dynamic> calculateStudentFee({
    required String studentId,
    required Map<String, dynamic> studentData,
    required List<dynamic> logs,
    required MadrassaConfig config,
    required int totalWorkingDays,
    List<DateTime> holidays = const [],
    DateTime? now,
  }) {
    final today = () {
      final n = now ?? DateTime.now();
      return DateTime(n.year, n.month, n.day);
    }();
    final monthStart = DateTime(config.year, config.month, 1);
    final monthEnd = DateTime(config.year, config.month + 1, 0);

    bool isHoliday(DateTime d) => holidays.any((h) => _sameDay(h, d));
    bool isCalendarWorkingDay(DateTime d) => d.weekday != DateTime.sunday && !isHoliday(d);

    // ── 1. Read each log once, keyed by its day (later copies of one day merge).
    final byDay = <DateTime, Map<String, dynamic>>{}; // this student's entry per day
    final markedDays = <DateTime>{}; // days on which anyone's attendance was marked
    final undated = <Map<String, dynamic>>[];
    var ptmHeld = false;
    var ptmAttended = false;

    for (final doc in logs) {
      Map<String, dynamic>? data;
      if (doc is DocumentSnapshot) {
        data = _asStringMap(doc.data());
      } else if (doc is Map) {
        data = Map<String, dynamic>.from(doc);
      }
      if (data == null) continue;
      final day = _logDate(doc, data);
      if (day != null && (day.isBefore(monthStart) || day.isAfter(monthEnd))) continue;
      for (final v in data.values) {
        final m = _asStringMap(v);
        if (m == null) continue;
        if (day != null && _hasAttendanceMark(m)) markedDays.add(day);
        if (m['ptm'] == true) ptmHeld = true;
      }
      final sLog = _asStringMap(data[studentId]);
      if (sLog == null) continue;
      if (sLog['ptm'] == true) ptmAttended = true;
      if (day == null) {
        undated.add(sLog);
      } else {
        byDay[day] = {...?byDay[day], ...sLog};
      }
    }

    // ── 2. Which days count.
    final anyMarked = markedDays.isNotEmpty;
    final joinDate = parseStudentJoinDate(studentData);
    final auditLog = (studentData['auditLog'] as List? ?? [])
        .map((e) => _asStringMap(e) ?? <String, dynamic>{})
        .toList();
    final leftDay = leftOn(studentData);

    // A month with no attendance for anyone has no records on this device (before the
    // madrassa kept its register in the app, or not downloaded here): nothing can be
    // counted, so nothing is charged. It used to charge every working day as missed —
    // the full fee for every month back to the join date (one student: 30 months,
    // Rs 71,114; user, 2026-12-03).
    final noRecords = !anyMarked && undated.isEmpty;

    bool isCountedDay(DateTime d) {
      if (noRecords) return false;
      if (!isCalendarWorkingDay(d)) return false;
      if (d.isAfter(today)) return false; // not happened yet
      // A past day with no attendance for anyone = madrassa closed (only
      // when the month's logs are here at all; otherwise we cannot tell).
      if (anyMarked && !markedDays.contains(d)) return false;
      return true;
    }

    final studentDays = <DateTime>[];
    var schoolDays = 0;
    if (joinDate != null) {
      for (var d = monthStart; !d.isAfter(monthEnd); d = DateTime(d.year, d.month, d.day + 1)) {
        if (!isCountedDay(d)) continue;
        schoolDays++;
        if (_isStudentActiveOnDate(d, joinDate, auditLog, leftOn: leftDay)) studentDays.add(d);
      }
    } else {
      for (var d = monthStart; !d.isAfter(monthEnd); d = DateTime(d.year, d.month, d.day + 1)) {
        if (isCountedDay(d)) schoolDays++;
      }
    }
    final studentDaySet = studentDays.toSet();

    // ── 3. Count, one credit per item per day.
    int presentDays = 0, leaveDays = 0, uniformDays = 0;
    final repliedDays = <DateTime>{};
    for (final d in studentDays) {
      final e = byDay[d];
      if (e == null) continue;
      final att = e['attendance']?.toString().toLowerCase().trim();
      final uni = e['uniform'];
      if (att == 'present' || att == 'late') presentDays++;
      if (att == 'leave') leaveDays++;
      if (uni == true || uni == 'leave' || att == 'leave') uniformDays++;
      if (e['parentReplied'] == true || att == 'leave') repliedDays.add(d);
    }
    // Replies saved on a day that does not count go to the previous working day.
    final offDayReplies = byDay.entries
        .where((en) => en.value['parentReplied'] == true && !studentDaySet.contains(en.key))
        .map((en) => en.key)
        .toList()
      ..sort();
    for (final d in offDayReplies) {
      DateTime? prev;
      for (final s in studentDays) {
        if (s.isBefore(d)) prev = s;
      }
      if (prev != null && !repliedDays.contains(prev)) repliedDays.add(prev);
    }
    // Logs without a readable date (old data): counted as before, then capped below.
    var undatedReplies = 0;
    for (final e in undated) {
      final att = e['attendance']?.toString().toLowerCase().trim();
      if (att == 'present' || att == 'late') presentDays++;
      if (att == 'leave') leaveDays++;
      if (e['uniform'] == true || e['uniform'] == 'leave' || att == 'leave') uniformDays++;
      if (e['parentReplied'] == true || att == 'leave') undatedReplies++;
    }

    final activeWorkingDays = studentDays.length;
    final effectiveTotal = schoolDays;
    if (presentDays + leaveDays > activeWorkingDays) {
      leaveDays = leaveDays.clamp(0, activeWorkingDays);
      presentDays = (activeWorkingDays - leaveDays).clamp(0, activeWorkingDays);
    }
    uniformDays = uniformDays.clamp(0, activeWorkingDays);
    final messageDays = (repliedDays.length + undatedReplies).clamp(0, activeWorkingDays);

    // Base fee and credits are both measured against the days that really
    // counted for the whole madrassa (`effectiveTotal`), not the calendar
    // count the caller passes in `totalWorkingDays` (kept for old callers).
    final totalDays = effectiveTotal;
    final bool isFeeEnabled = config.enableFees && activeWorkingDays > 0 && totalDays > 0;

    double proRatedBaseFee = isFeeEnabled ? (activeWorkingDays / totalDays) * config.baseFee : 0;
    double attSavings = isFeeEnabled ? ((presentDays + leaveDays) / totalDays) * config.attendanceMaxDeduction : 0;
    double uniSavings = isFeeEnabled ? (uniformDays / totalDays) * config.uniformMaxDeduction : 0;
    double msgSavings = isFeeEnabled ? (messageDays / totalDays) * config.messageTotalDeduction : 0;

    // PTM of THIS month (it used to read the PTM date of the current month).
    final joinDateVal = joinDate ?? monthStart;
    final ptmDate = config.getPtmDate(targetYear: config.year, targetMonth: config.month);
    final joinDateOnly = DateTime(joinDateVal.year, joinDateVal.month, joinDateVal.day);
    final ptmDateOnly = DateTime(ptmDate.year, ptmDate.month, ptmDate.day);
    final joinAfterPtm = joinDateOnly.isAfter(ptmDateOnly);
    final ptmNotYet = ptmDateOnly.isAfter(today);
    // Logs are here but nobody was marked at the PTM: it was not held.
    final ptmNotHeld = anyMarked && !ptmHeld;
    final ptmCredited = ptmAttended || joinAfterPtm || ptmNotYet || ptmNotHeld;

    double ptmSavings = (isFeeEnabled && ptmCredited) ? config.ptmDeduction : 0;

    double totalSavings = isFeeEnabled ? (attSavings + uniSavings + msgSavings + ptmSavings) : 0.0;
    // Whole rupees (user, 2026-12-03): unrounded dues (Rs 959.09) left a few paisa
    // "still to pay" after a full payment, so the month never cleared.
    double amountDue = isFeeEnabled ? (proRatedBaseFee - totalSavings).clamp(0, double.infinity).toDouble().roundToDouble() : 0.0;

    return {
      'workingDays': totalDays,
      'calendarWorkingDays': totalWorkingDays,
      'ptmNotHeld': ptmNotHeld,
      'ptmNotYet': ptmNotYet,
      'present': presentDays,
      'leave': leaveDays,
      'absent': activeWorkingDays > 0 ? (activeWorkingDays - (presentDays + leaveDays)).clamp(0, 9999) : 0,
      'uniform': uniformDays,
      'message': messageDays,
      'ptm': ptmAttended,
      'attSavings': attSavings,
      'uniSavings': uniSavings,
      'msgSavings': msgSavings,
      'ptmSavings': ptmSavings,
      'totalSavings': totalSavings,
      'amountDue': amountDue,
      'activeWorkingDays': activeWorkingDays,
      'proRatedBaseFee': proRatedBaseFee,
      'enableFees': isFeeEnabled,
    };
  }

  /// Payment state of one month: [liveDue] is the fee worked out now from the day logs.
  /// One rule for every screen and PDF (user, 2026-12-03: "extra charges … not being
  /// removed"):
  ///  • a month marked paid stays paid (never re-opened);
  ///  • otherwise what is left = today's fee − paid − concession, in whole rupees, so a
  ///    corrected day log or a fixed rule lowers it (the balance saved with an earlier
  ///    part-payment used to freeze the old amount);
  ///  • less than Rs 1 left counts as paid (leftover paisa kept months "partial").
  static ({bool isPaid, bool isPartial, double balanceDue, double amountPaid, double discount}) paymentState(
      double liveDue, Map<String, dynamic>? payment) {
    final status = payment?['status']?.toString().toLowerCase().trim();
    final paid = (payment?['amountPaid'] as num?)?.toDouble() ?? 0.0;
    final discount = (payment?['discount'] as num?)?.toDouble() ?? 0.0;
    if (status == 'paid') {
      return (isPaid: true, isPartial: false, balanceDue: 0.0, amountPaid: paid, discount: discount);
    }
    var balance = (liveDue.roundToDouble() - paid - discount).roundToDouble();
    if (balance < 1) balance = 0;
    final isPaid = balance <= 0;
    final isPartial = !isPaid && (paid > 0 || discount > 0);
    return (isPaid: isPaid, isPartial: isPartial, balanceDue: balance, amountPaid: paid, discount: discount);
  }

  /// What a month's charge is made of: each item the student did not earn in full,
  /// with its days and rupees (the parts add up to the charge unless it was capped at 0).
  static List<({String item, int days, double amount})> chargeParts(Map<String, dynamic> fee, MadrassaConfig config) {
    if (fee['enableFees'] != true) return const [];
    final total = (fee['workingDays'] as num?)?.toInt() ?? 0;
    final active = (fee['activeWorkingDays'] as num?)?.toInt() ?? 0;
    if (total <= 0 || active <= 0) return const [];
    final parts = <({String item, int days, double amount})>[];
    void add(String item, int missing, double max) {
      if (missing > 0) parts.add((item: item, days: missing, amount: missing / total * max));
    }
    final present = (fee['present'] as num?)?.toInt() ?? 0;
    final leave = (fee['leave'] as num?)?.toInt() ?? 0;
    add('Absent', active - present - leave, config.attendanceMaxDeduction);
    add('Uniform not ticked', active - ((fee['uniform'] as num?)?.toInt() ?? 0), config.uniformMaxDeduction);
    add('No message reply', active - ((fee['message'] as num?)?.toInt() ?? 0), config.messageTotalDeduction);
    if (((fee['ptmSavings'] as num?) ?? 0) <= 0) {
      parts.add((item: 'PTM missed', days: 0, amount: config.ptmDeduction));
    }
    return parts;
  }

  /// Statuses of a student who is no longer studying here.
  static const leavingStatuses = {
    'left', 'dropped', 'dropped_out', 'archived', 'inactive', 'offboarded', 'deleted',
    'hifz_completed', 'hifz_complete', 'nazra_completed', 'nazra_complete',
  };

  /// The day a student who left / dropped out / finished stopped coming (null while
  /// they are studying, or when no date was recorded). Same fields the daily log uses.
  static DateTime? leftOn(Map<String, dynamic> studentData) {
    final status = (studentData['status'] ?? '').toString().toLowerCase().trim();
    if (!leavingStatuses.contains(status)) return null;
    // The date field of the CURRENT status first (the status menu saves "Hifz completed" as
    // `hifzCompletionDate`; an old `leftDate` from before a re-join must not win), then the rest.
    const own = {
      'left': 'leftDate',
      'dropped': 'droppedDate',
      'dropped_out': 'droppedDate',
      'archived': 'archivedDate',
      'offboarded': 'offboardedAt',
      'hifz_completed': 'hifzCompletionDate',
      'hifz_complete': 'hifzCompletionDate',
      'nazra_completed': 'nazraCompletionDate',
      'nazra_complete': 'nazraCompletionDate',
    };
    for (final f in [
      if (own[status] != null) own[status]!,
      'leftDate', 'droppedDate', 'offboardedAt', 'archivedDate',
      'hifzCompletionDate', 'hifzCompletedDate', 'nazraCompletionDate',
    ]) {
      final v = studentData[f];
      DateTime? d;
      if (v is Timestamp) d = v.toDate();
      if (v is DateTime) d = v;
      if (v is String) d = DateTime.tryParse(v);
      if (d != null) return DateTime(d.year, d.month, d.day);
    }
    return null;
  }

  /// Whether a student belongs on a working list (daily log, monthly report) for
  /// [day]: studying now, or left only AFTER that day (user, 2026-12-03: left /
  /// dropped / offboarded students are hidden from the working places).
  static bool isOnRollOn(Map<String, dynamic> studentData, DateTime day) {
    final status = (studentData['status'] ?? '').toString().toLowerCase().trim();
    if (!leavingStatuses.contains(status)) return true;
    final left = leftOn(studentData);
    return left != null && DateTime(day.year, day.month, day.day).isBefore(left);
  }

  static bool _isStudentActiveOnDate(
    DateTime date,
    DateTime joinDate,
    List<Map<String, dynamic>> auditLog, {
    DateTime? leftOn,
  }) {
    if (date.isBefore(DateTime(joinDate.year, joinDate.month, joinDate.day))) {
      return false;
    }
    // Left / dropped / finished on [leftOn]: not active from that day on, even when
    // the status history has no entry for it.
    if (leftOn != null && !DateTime(date.year, date.month, date.day).isBefore(leftOn)) {
      return false;
    }
    // Only entries that record a status say whether the student was studying; any
    // other note used to make the student inactive from its date on.
    final statusLog = auditLog.where((e) => (e['status'] ?? '').toString().trim().isNotEmpty);
    final sortedLog = [...statusLog]..sort((a, b) {
      final dateB = _parseDateTime(b['date']);
      final dateA = _parseDateTime(a['date']);
      return dateB.compareTo(dateA);
    });

    for (var entry in sortedLog) {
      final entryDate = _parseDateTime(entry['date']);
      if (date.isAfter(entryDate) ||
          (date.year == entryDate.year &&
              date.month == entryDate.month &&
              date.day == entryDate.day)) {
        return entry['status'] == 'active';
      }
    }
    return true;
  }

  /// Total working days in the month, excluding BOTH Sundays and the
  /// given holidays. This MUST be called with the same `holidays` list
  /// you pass into `calculateStudentFee`, so the denominator
  /// (`totalWorkingDays`) matches what the numerator
  /// (`activeWorkingDays`) is actually counted against. Example: 30-day
  /// month, 4 Sundays, 3 holidays → returns 23.
  static int getWorkingDaysCount(int year, int month, [List<DateTime> holidays = const []]) {
    int count = 0;
    DateTime date = DateTime(year, month, 1);
    while (date.month == month) {
      if (date.weekday != DateTime.sunday) {
        bool isHoliday = holidays.any((h) => h.year == date.year && h.month == date.month && h.day == date.day);
        if (!isHoliday) count++;
      }
      date = date.add(const Duration(days: 1));
    }
    return count;
  }
}