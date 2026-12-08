// lib/pages/madrassa/utils/guardian_action_rules.dart
//
// What a parent / guardian may send from the guardian portal (user, 2026-12-08):
//  - a reply to the teacher only for TODAY's entry, and only once per day;
//  - one leave request per child per day (a day that already has a pending or
//    approved request, or where the child is already marked present, is refused);
//  - a rejoin / unarchive request only while none is waiting;
//  - the leave dialog says exactly which day(s) it is for (day name + dd-MM-yyyy).
//
// Pure rules only: no storage, no widgets. Nothing here changes how fees are counted.

class GuardianActionRules {
  GuardianActionRules._();

  // ── Days ───────────────────────────────────────────────────────────────────

  static DateTime dayOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Storage key of a day ("2026-12-08").
  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

  /// Reads a "yyyy-MM-dd" key (a longer ISO text is cut to its date). Null when unreadable.
  static DateTime? parseDateKey(String? key) {
    final t = (key ?? '').trim();
    if (t.length < 10) return null;
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(t);
    if (m == null) return null;
    final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!), d = int.parse(m.group(3)!);
    if (mo < 1 || mo > 12 || d < 1 || d > 31) return null;
    final out = DateTime(y, mo, d);
    // 2026-02-31 rolls over to March: not a real day.
    if (out.month != mo || out.day != d) return null;
    return out;
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  // ── Reply to the teacher ───────────────────────────────────────────────────

  /// A reply may only be sent for the device's current calendar day.
  static bool canReplyOn(DateTime day, DateTime today) => dayOnly(day) == dayOnly(today);

  /// The day's entry already carries a reply.
  static bool alreadyReplied(Map? entry) {
    if (entry == null) return false;
    if (entry['parentReplied'] == true) return true;
    for (final k in const ['parentReplyText', 'parentReplyMessage']) {
      if ((entry[k] ?? '').toString().trim().isNotEmpty) return true;
    }
    return false;
  }

  /// Why a reply for [dateKeyStr] is refused, or null when it may be sent.
  static ReplyRefusal? replyRefusal(String? dateKeyStr, Map? entry, DateTime now) {
    final day = parseDateKey(dateKeyStr);
    if (day == null || !canReplyOn(day, now)) return ReplyRefusal.notToday;
    if (alreadyReplied(entry)) return ReplyRefusal.alreadySent;
    return null;
  }

  static String replyRefusalText(ReplyRefusal r, {required bool urdu}) {
    switch (r) {
      case ReplyRefusal.notToday:
        return sameDayOnlyNote(urdu: urdu);
      case ReplyRefusal.alreadySent:
        return urdu ? 'آج کا جواب پہلے ہی بھیجا جا چکا ہے۔' : 'Today\'s reply has already been sent.';
    }
  }

  /// The short note shown instead of the reply button on an earlier day.
  static String sameDayOnlyNote({required bool urdu}) =>
      urdu ? 'جواب صرف اسی دن بھیجا جا سکتا ہے۔' : 'Replies can only be sent on the same day.';

  static String replySentLabel({required bool urdu}) => urdu ? 'جواب بھیج دیا گیا' : 'Reply sent';

  // ── Leave ──────────────────────────────────────────────────────────────────

  /// Why a new leave request for this day's entry is refused, or null when it may be sent.
  /// A request the teacher declined may be asked again (that was already the rule).
  static LeaveBlock? leaveBlock(Map? entry) {
    if (entry == null) return null;
    final att = (entry['attendance'] ?? '').toString().toLowerCase().trim();
    final st = (entry['leaveStatus'] ?? '').toString().toLowerCase().trim();
    if (att == 'present') return LeaveBlock.present;
    if (att == 'leave' || st == 'approved') return LeaveBlock.approved;
    if (st == 'denied' || st == 'declined' || st == 'rejected' || st == 'cancelled') return null;
    if (att == 'leave_requested' || st == 'pending') return LeaveBlock.pending;
    return null;
  }

  /// This day already has a pending or approved leave request.
  static bool duplicateLeave(Map? entry) {
    final b = leaveBlock(entry);
    return b == LeaveBlock.pending || b == LeaveBlock.approved;
  }

  static String leaveBlockText(LeaveBlock b, DateTime day, {required bool urdu}) {
    final label = leaveDayLabel(day, urdu: urdu);
    switch (b) {
      case LeaveBlock.pending:
        return urdu
            ? '$label کے لیے رخصت کی درخواست پہلے ہی بھیجی جا چکی ہے۔'
            : 'A leave request for $label has already been sent.';
      case LeaveBlock.approved:
        return urdu ? '$label کی رخصت پہلے ہی منظور ہو چکی ہے۔' : 'Leave for $label is already approved.';
      case LeaveBlock.present:
        return urdu ? '$label کو بچہ حاضر لکھا جا چکا ہے۔' : 'The child is already marked present on $label.';
    }
  }

  /// Splits a range into the days a request may be sent for and the days refused.
  /// [entryFor] gives the child's stored entry of a day (null when none).
  static ({List<DateTime> send, Map<DateTime, LeaveBlock> blocked}) planLeaveDays(
    DateTime start,
    DateTime end,
    Map? Function(DateTime day) entryFor,
  ) {
    final send = <DateTime>[];
    final blocked = <DateTime, LeaveBlock>{};
    var d = dayOnly(start);
    final last = dayOnly(end);
    var guard = 0;
    while (!d.isAfter(last) && guard++ < 400) {
      final b = leaveBlock(entryFor(d));
      if (b == null) {
        send.add(d);
      } else {
        blocked[d] = b;
      }
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return (send: send, blocked: blocked);
  }

  // ── Day labels ─────────────────────────────────────────────────────────────

  static const List<String> _daysEn = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
  ];
  static const List<String> _daysUr = ['پیر', 'منگل', 'بدھ', 'جمعرات', 'جمعہ', 'ہفتہ', 'اتوار'];

  static String dmy(DateTime d) => '${_two(d.day)}-${_two(d.month)}-${d.year.toString().padLeft(4, '0')}';

  /// "Tuesday, 08-12-2026" / "منگل، 08-12-2026".
  static String leaveDayLabel(DateTime date, {required bool urdu}) {
    final name = (urdu ? _daysUr : _daysEn)[date.weekday - 1];
    return urdu ? '$name، ${dmy(date)}' : '$name, ${dmy(date)}';
  }

  /// "Leave for Tuesday, 08-12-2026" or, for a range,
  /// "Leave from Tuesday, 08-12-2026 to Thursday, 10-12-2026 (3 days)".
  static String leaveForLabel(DateTime start, DateTime end, {required bool urdu}) {
    final s = dayOnly(start), e = dayOnly(end);
    if (!e.isAfter(s)) {
      return urdu ? 'رخصت برائے ${leaveDayLabel(s, urdu: true)}' : 'Leave for ${leaveDayLabel(s, urdu: false)}';
    }
    final days = daysInRange(s, e);
    return urdu
        ? 'رخصت: ${leaveDayLabel(s, urdu: true)} سے ${leaveDayLabel(e, urdu: true)} تک ($days دن)'
        : 'Leave from ${leaveDayLabel(s, urdu: false)} to ${leaveDayLabel(e, urdu: false)} ($days days)';
  }

  /// Days in a range, both ends counted (safe across a clock change).
  static int daysInRange(DateTime start, DateTime end) {
    final s = DateTime.utc(start.year, start.month, start.day);
    final e = DateTime.utc(end.year, end.month, end.day);
    final n = e.difference(s).inDays + 1;
    return n < 1 ? 1 : n;
  }

  /// The message after a leave request was saved for [sent] (in order).
  static String leaveSentText(List<DateTime> sent, {required bool urdu}) {
    if (sent.isEmpty) return '';
    final contiguous = daysInRange(sent.first, sent.last) == sent.length;
    final String what;
    if (sent.length == 1 || contiguous) {
      what = leaveForLabel(sent.first, sent.last, urdu: urdu);
    } else {
      what = urdu
          ? 'رخصت: ${sent.map((d) => leaveDayLabel(d, urdu: true)).join('؛ ')}'
          : 'Leave for ${sent.map((d) => leaveDayLabel(d, urdu: false)).join('; ')}';
    }
    return urdu ? '$what — درخواست بھیج دی گئی ہے۔' : '$what — request sent.';
  }

  // ── Rejoin / unarchive ─────────────────────────────────────────────────────

  /// A rejoin / unarchive request is already waiting for the teacher.
  static bool rejoinPending(Map? student) =>
      (student?['rejoinRequestStatus'] ?? '').toString().toLowerCase().trim() == 'pending';

  static String rejoinPendingText({required bool urdu}) => urdu
      ? 'درخواست پہلے ہی بھیجی جا چکی ہے۔ استاد کے جواب کا انتظار کریں۔'
      : 'A request has already been sent. Please wait for the teacher.';

  // ── PTM ────────────────────────────────────────────────────────────────────

  /// The PTM attendance of this day is already claimed or decided.
  static bool ptmAlreadyClaimed(Map? entry) {
    if (entry == null) return false;
    if (entry['ptm'] != null) return true;
    return (entry['ptmRequestStatus'] ?? '').toString().trim().isNotEmpty;
  }
}

enum ReplyRefusal { notToday, alreadySent }

enum LeaveBlock { pending, approved, present }
