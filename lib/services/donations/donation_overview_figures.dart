// lib/services/donations/donation_overview_figures.dart
//
// The figures at the top of the Donations screen (2026-12-22): today, this
// month against last month, how the money came in, which fund it went to,
// what still needs verifying and what has not been uploaded yet.
//
// Pure maths on a list of donations, so it can be tested without a screen.
// [DonationOverviewCache] keeps the answer until the donations box changes or
// the day turns: the screen used to read and add up every donation on each
// rebuild.

import 'dart:async';

import 'package:hive/hive.dart';

import '../../models/donation_models.dart';
import '../donations_local_storage.dart';

/// One day's total, for the small bar chart.
class DonationDayTotal {
  const DonationDayTotal(this.day, this.amount, this.count);
  final DateTime day;
  final double amount;
  final int count;
}

class DonationOverviewFigures {
  // Today.
  double today = 0;
  int todayCount = 0;

  // This month and the same days of last month.
  double month = 0;
  int monthCount = 0;
  double lastMonth = 0;
  double lastMonthSameDays = 0;

  // This month, how it came in.
  double monthCash = 0, monthBank = 0, monthGoods = 0;

  // This month, where it goes.
  double monthGmwf = 0, monthJamia = 0, monthBoxes = 0;

  // Everything on this PC.
  double allTime = 0;
  int allCount = 0;

  // Entered but not yet marked received.
  double toVerify = 0;
  int toVerifyCount = 0;

  // Saved on this PC, not in the cloud yet.
  int waitingUpload = 0;

  /// The last 14 days, oldest first, today last.
  List<DonationDayTotal> lastDays = const [];

  /// Change of this month against the same days of last month, in percent.
  /// Null when last month has nothing to compare with.
  double? get monthChangePercent {
    if (lastMonthSameDays <= 0) return null;
    return (month - lastMonthSameDays) / lastMonthSameDays * 100;
  }

  /// Made on this PC and not in the cloud yet. A copy listed from the cloud
  /// (it has a cloud id) is never called waiting.
  static bool isWaitingUpload(DonationRecord d) =>
      d.syncStatus == 'pending' && (d.firestoreId ?? '').trim().isEmpty;

  static double amountOf(DonationRecord d) => d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);

  /// The donation's day, from its `date` (yyyy-MM-dd), else its timestamp.
  static DateTime? dayOf(DonationRecord d) {
    final raw = d.date.trim();
    DateTime? dt = raw.length >= 10 ? DateTime.tryParse(raw.substring(0, 10)) : null;
    dt ??= DateTime.tryParse(d.timestamp ?? '');
    if (dt == null) return null;
    return DateTime(dt.year, dt.month, dt.day);
  }

  static DonationOverviewFigures of(Iterable<DonationRecord> donations, {DateTime? now}) {
    final f = DonationOverviewFigures();
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final monthStart = DateTime(n.year, n.month, 1);
    final lastMonthStart = DateTime(n.year, n.month - 1, 1);
    // The same day number last month, kept inside that month (31 → 30 / 28).
    final lastMonthDays = DateTime(n.year, n.month, 0).day;
    final sameDayLastMonth =
        DateTime(lastMonthStart.year, lastMonthStart.month, n.day > lastMonthDays ? lastMonthDays : n.day);

    const days = 14;
    final firstDay = today.subtract(const Duration(days: days - 1));
    final dayAmount = List<double>.filled(days, 0);
    final dayCount = List<int>.filled(days, 0);

    for (final d in donations) {
      if (d.syncStatus == 'deleted') continue;
      final amt = amountOf(d);
      f.allTime += amt;
      f.allCount++;
      if (isWaitingUpload(d)) f.waitingUpload++;
      if (!d.isGoods && d.status != DonationStatus.received) {
        f.toVerify += amt;
        f.toVerifyCount++;
      }

      final day = dayOf(d);
      if (day == null) continue;

      if (day == today) {
        f.today += amt;
        f.todayCount++;
      }
      if (!day.isBefore(firstDay) && !day.isAfter(today)) {
        final i = day.difference(firstDay).inHours ~/ 24;
        // A clock change can make a day 23 or 25 hours long.
        final idx = DateTime(firstDay.year, firstDay.month, firstDay.day + i) == day
            ? i
            : (day.difference(firstDay).inHours / 24).round();
        if (idx >= 0 && idx < days) {
          dayAmount[idx] += amt;
          dayCount[idx]++;
        }
      }

      if (!day.isBefore(monthStart) && !day.isAfter(today)) {
        f.month += amt;
        f.monthCount++;
        if (d.isGoods) {
          f.monthGoods += amt;
        } else if (d.paymentMethod.toLowerCase().contains('cash')) {
          f.monthCash += amt;
        } else {
          f.monthBank += amt;
        }
        final cat = d.categoryId.toLowerCase();
        if (cat.contains('box')) {
          f.monthBoxes += amt;
        } else if (cat.contains('jamia')) {
          f.monthJamia += amt;
        } else {
          f.monthGmwf += amt;
        }
      } else if (!day.isBefore(lastMonthStart) && day.isBefore(monthStart)) {
        f.lastMonth += amt;
        if (!day.isAfter(sameDayLastMonth)) f.lastMonthSameDays += amt;
      }
    }

    f.lastDays = [
      for (var i = 0; i < days; i++)
        DonationDayTotal(DateTime(firstDay.year, firstDay.month, firstDay.day + i), dayAmount[i], dayCount[i]),
    ];
    return f;
  }
}

/// Keeps the figures of a branch until the donations box changes or the day
/// turns. Rule of the app: a cache is cleared by the box change that affects
/// it, never by a timer alone.
class DonationOverviewCache {
  DonationOverviewCache._();

  static final Map<String, DonationOverviewFigures> _byBranch = {};
  static final Map<String, String> _stamp = {};
  static int _revision = 0;
  static StreamSubscription<BoxEvent>? _watch;
  static Box? _watchedBox;

  static void _ensureWatch() {
    if (!Hive.isBoxOpen(DonationsLocalStorage.donationsBox)) return;
    final box = Hive.box(DonationsLocalStorage.donationsBox);
    if (identical(box, _watchedBox) && _watch != null) return;
    _watch?.cancel();
    _watchedBox = box;
    _revision++;
    _watch = box.watch().listen((_) => _revision++);
  }

  static DonationOverviewFigures forBranch(String branchId, {DateTime? now}) {
    _ensureWatch();
    final n = now ?? DateTime.now();
    final stamp = '$_revision|${n.year}-${n.month}-${n.day}';
    final key = branchId.toLowerCase().trim();
    final kept = _byBranch[key];
    if (kept != null && _stamp[key] == stamp) return kept;
    final figures = DonationOverviewFigures.of(DonationsLocalStorage.getAllDonations(branchId), now: n);
    _byBranch[key] = figures;
    _stamp[key] = stamp;
    return figures;
  }

  /// For tests.
  static void clear() {
    _byBranch.clear();
    _stamp.clear();
    _watch?.cancel();
    _watch = null;
    _watchedBox = null;
  }
}
