// lib/pages/madrassa/views/madrassa_overview_view.dart
//
// The principal's / admin's Madrassa overview. Built on the madrassa ERP kit:
// one slim stats strip, then calm MadrassaCards (today's attendance, leave
// requests waiting, teachers, fees, progress, recent activity). The Madrassa hub
// already draws the header (logo, title, branch, sync, ⋮ menu); on desktop this
// screen puts its date and quick actions in the hub's top bar.

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../../../services/local_storage_service.dart';
import '../../../services/image_upload_service.dart';
import '../../../utils/debounced_box_listenable.dart';
import '../widgets/student_progress_dialog.dart';
import '../widgets/madrassa_erp.dart';
import 'audit_log_view.dart';
import '../madrassa_strings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/madrassa_providers.dart';
import '../utils/madrassa_local_storage.dart';
import '../../../design/design_system.dart';

class MadrassaOverviewView extends ConsumerStatefulWidget {
  final String branchId;
  final Function(int)? onAction;
  final bool isAdmin;

  const MadrassaOverviewView({
    super.key,
    required this.branchId,
    required this.isAdmin,
    this.onAction,
  });

  @override
  ConsumerState<MadrassaOverviewView> createState() => _MadrassaOverviewViewState();
}

/// Today's teacher attendance, counted once for the strip and the card.
class _TeacherDay {
  const _TeacherDay({required this.total, required this.present, required this.absent, required this.leave, required this.marked});
  final int total;
  final int present;
  final int absent;
  final int leave;
  final bool marked;
  int get unmarked => (total - present - absent - leave).clamp(0, total);
}

/// This month's fee payments for the active students.
class _FeeMonth {
  const _FeeMonth({required this.paid, required this.partial, required this.unpaid, required this.collected});
  final int paid;
  final int partial;
  final int unpaid;
  final double collected;
}

class _MadrassaOverviewViewState extends ConsumerState<MadrassaOverviewView> {
  String get branchId => widget.branchId;
  bool get isAdmin => widget.isAdmin;
  Function(int)? get onAction => widget.onAction;

  Widget? _publishedSlot;

  @override
  void dispose() {
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Data rules (unchanged)
  // ---------------------------------------------------------------------------

  static bool _isNazraStudent(Map<String, dynamic> s, String branchId) {
    if (LocalStorageService.isMadrassaNazraOnly(branchId)) return true;
    if (s['isNazra'] == true) return true;
    final prog = (s['program'] ?? s['course'] ?? s['class'] ?? s['className'] ?? s['track'] ?? '').toString().toLowerCase();
    if (prog.contains('nazra') || prog.contains('qaida')) return true;
    final lType = (s['learningType'] ?? s['teachingType'] ?? '').toString().toLowerCase();
    if (lType.contains('nazra') || lType.contains('qaida')) return true;
    return false;
  }

  static bool _isActive(Map<String, dynamic> d) {
    final statusVal = d['status'];
    return (statusVal == null || statusVal == '') ? (d['active'] == true) : (statusVal == 'active');
  }

  static const _decidedLeaveStates = {'approved', 'denied', 'declined', 'cancelled'};

  /// A guardian's leave request nobody has answered yet (same rule as the Daily Log).
  static bool _isPendingLeave(Map log) {
    final status = (log['leaveStatus'] ?? '').toString().toLowerCase().trim();
    if (_decidedLeaveStates.contains(status)) return false;
    final reason = (log['leaveReason'] ?? '').toString().trim();
    return ((log['isParentRequested'] == true || log['attendance'] == 'leave_requested') &&
            (status.isEmpty || status == 'pending')) ||
        (status == 'pending' && reason.isNotEmpty);
  }

  double _calculateRecentPace(String studentId, String branchId, double overallAvg) {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.madrassaLogsBox)) return overallAvg;
      final box = Hive.box(LocalStorageService.madrassaLogsBox);
      final prefix = '${branchId.toLowerCase().trim()}__log__';
      final now = DateTime.now();

      final logsList = <MapEntry<DateTime, int>>[];
      // Direct lookup of recent 35 days instead of scanning entire historical Hive box
      for (int i = 0; i < 35; i++) {
        final d = now.subtract(Duration(days: i));
        final datePart = DateFormat('yyyy-MM-dd').format(d);
        final key = '$prefix$datePart';
        final logVal = box.get(key);
        if (logVal is Map && logVal.containsKey(studentId)) {
          final studentLog = Map<String, dynamic>.from(logVal[studentId] as Map);
          final currentLines = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '');
          if (currentLines != null && currentLines > 0) {
            logsList.add(MapEntry(d, currentLines));
          }
        }
      }

      if (logsList.length < 2) {
        return overallAvg;
      }

      // Sort chronologically
      logsList.sort((a, b) => a.key.compareTo(b.key));

      final latest = logsList.last;

      // Find reference log from 7 to 30 days ago
      MapEntry<DateTime, int>? bestRef;
      for (int i = logsList.length - 2; i >= 0; i--) {
        final ref = logsList[i];
        final daysDiff = latest.key.difference(ref.key).inDays;
        if (daysDiff >= 7 && daysDiff <= 30) {
          bestRef = ref;
          if (daysDiff >= 14) break;
        }
      }

      // Fallback
      if (bestRef == null) {
        for (final ref in logsList) {
          if (ref.key != latest.key) {
            bestRef = ref;
            break;
          }
        }
      }

      if (bestRef != null) {
        final daysDiff = latest.key.difference(bestRef.key).inDays;
        final linesDiff = latest.value - bestRef.value;
        if (daysDiff > 0 && linesDiff >= 0) {
          final pace = linesDiff / daysDiff;
          return pace >= 0.8 ? pace : overallAvg;
        }
      }
    } catch (e) {
      debugPrint('Error calculating recent pace: $e');
    }
    return overallAvg;
  }

  void _showStudentProgressDialog(BuildContext context, Map<String, dynamic> studentData) {
    final studentId = studentData['id']?.toString() ?? '';
    final totalLines = 8640;
    final currentLines = (studentData['currentLines'] as num?)?.toInt() ?? 0;
    final prevLines = int.tryParse(studentData['prevHifzLines']?.toString() ?? '0') ?? 0;

    final dynamic joinField = studentData['joinDate'];
    Timestamp? joinTimestamp;
    if (joinField is Timestamp) {
      joinTimestamp = joinField;
    } else if (joinField is String) {
      try {
        final parsed = DateTime.parse(joinField);
        joinTimestamp = Timestamp.fromDate(parsed);
      } catch (_) {}
    }
    final joinDate = joinTimestamp?.toDate();
    final daysSinceJoin = (joinDate != null) ? DateTime.now().difference(joinDate).inDays : 0;
    final totalMemorized = currentLines + prevLines;
    final avgPerDay = daysSinceJoin > 0 ? totalMemorized / daysSinceJoin : 0.0;

    final recentDailyRate = _calculateRecentPace(studentId, branchId, avgPerDay);
    final remainingLines = (totalLines - totalMemorized).clamp(0, totalLines);
    final estimatedDays = recentDailyRate > 0.3 ? (remainingLines / recentDailyRate).ceil() : null;
    final pct = ((totalMemorized / totalLines) * 100).clamp(0.0, 100.0).toStringAsFixed(1);

    showDialog(
      context: context,
      builder: (_) => StudentProgressDialog(
        studentName: studentData['name'] ?? 'Student',
        photoUrl: studentData['photoUrl'] ??
            studentData['photo_url'] ??
            studentData['photoBase64'] ??
            studentData['studentPhotoBase64'] ??
            studentData['avatarUrl'] ??
            studentData['imageUrl'] ??
            studentData['profileImage'],
        className: studentData['class']?.toString() ?? 'Hifz',
        rollNumber: studentData['rollNumber']?.toString() ?? '?',
        joinDate: joinDate,
        totalLines: totalLines,
        currentLines: currentLines,
        prevHifzLines: prevLines,
        percentage: pct,
        estimatedDays: estimatedDays,
        recentDailyRate: recentDailyRate,
      ),
    );
  }

  int _getPreviousLines(String studentId, DateTime today, int currentLinesToday) {
    try {
      if (!Hive.isBoxOpen(LocalStorageService.madrassaLogsBox)) return currentLinesToday;
      final box = Hive.box(LocalStorageService.madrassaLogsBox);
      for (int i = 1; i <= 7; i++) {
        final date = today.subtract(Duration(days: i));
        final dateStr = DateFormat('yyyy-MM-dd').format(date);
        final key = '${branchId.toLowerCase().trim()}__log__$dateStr';
        final val = box.get(key);
        if (val is Map && val.containsKey(studentId)) {
          final studentLog = Map<String, dynamic>.from(val[studentId] as Map);
          final prevLines = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '');
          if (prevLines != null && prevLines >= 0) {
            return prevLines;
          }
        }
      }
    } catch (e) {
      debugPrint('Error getting previous lines: $e');
    }
    return 0;
  }

  int _calculateProgress(Map<String, dynamic> student, List<Map<String, dynamic>> allLogs, String timeframe) {
    final sId = student['id'] ?? '';
    final prevHifzLines = int.tryParse(student['prevHifzLines']?.toString() ?? '0') ?? 0;
    final studentCurrentLines = (student['currentLines'] as num?)?.toInt() ?? (int.tryParse(student['currentLines']?.toString() ?? '') ?? 0);

    if (timeframe == 'Overall') {
      int latestMadrassaLines = studentCurrentLines;
      if (allLogs.isNotEmpty) {
        final sortedLogs = List<Map<String, dynamic>>.from(allLogs)
          ..sort((a, b) => a['dateKey'].toString().compareTo(b['dateKey'].toString()));
        for (int i = sortedLogs.length - 1; i >= 0; i--) {
          final sLog = sortedLogs[i][sId];
          if (sLog is Map && sLog.containsKey('currentLines')) {
            final parsed = (sLog['currentLines'] as num?)?.toInt() ?? int.tryParse(sLog['currentLines']?.toString() ?? '');
            if (parsed != null && parsed >= 0) {
              latestMadrassaLines = parsed;
              break;
            }
          }
        }
      }
      return latestMadrassaLines + prevHifzLines;
    }

    if (allLogs.isEmpty) return 0;
    final sortedLogs = allLogs;

    if (timeframe == 'Daily') {
      final latestLog = sortedLogs.last;
      final studentLog = latestLog[sId];
      if (studentLog is Map && studentLog.containsKey('currentLines')) {
        final current = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '') ?? 0;
        int prev = 0;
        for (int i = sortedLogs.length - 2; i >= 0; i--) {
          final sLog = sortedLogs[i][sId];
          if (sLog is Map && sLog.containsKey('currentLines')) {
            final p = (sLog['currentLines'] as num?)?.toInt() ?? int.tryParse(sLog['currentLines']?.toString() ?? '');
            if (p != null) {
              prev = p;
              break;
            }
          }
        }
        return (current - prev).clamp(0, 9999);
      }
      return 0;
    }

    final latestDateKey = sortedLogs.last['dateKey']?.toString() ?? '';
    final latestDate = DateTime.tryParse(latestDateKey) ?? DateTime.now();

    DateTime startDate;
    if (timeframe == 'Weekly') {
      startDate = latestDate.subtract(const Duration(days: 6));
    } else {
      // Monthly
      startDate = latestDate.subtract(const Duration(days: 29));
    }

    int endLines = -1;
    int startLines = -1;
    for (final log in sortedLogs) {
      final dateKey = log['dateKey']?.toString() ?? '';
      final parsedDate = DateTime.tryParse(dateKey);
      if (parsedDate == null) continue;

      if (parsedDate.isBefore(startDate) || parsedDate.isAfter(latestDate)) {
        continue;
      }

      final studentLog = log[sId];
      if (studentLog is Map && studentLog.containsKey('currentLines')) {
        final parsed = (studentLog['currentLines'] as num?)?.toInt() ?? int.tryParse(studentLog['currentLines']?.toString() ?? '');
        if (parsed != null) {
          if (startLines == -1) startLines = parsed;
          endLines = parsed;
        }
      }
    }

    if (endLines != -1 && startLines != -1) {
      return (endLines - startLines).clamp(0, 8640);
    }

    return 0;
  }

  /// Pending guardian leave requests (last month, this month, next month).
  List<Map<String, dynamic>> _pendingLeaves(List<Map<String, dynamic>> allLogs, List<Map<String, dynamic>> students) {
    final now = DateTime.now();
    final from = DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month - 1, 1));
    final to = DateFormat('yyyy-MM-dd').format(DateTime(now.year, now.month + 2, 0));
    final byId = {for (final s in students) (s['id'] ?? '').toString(): s};
    final out = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final day in allLogs) {
      final dateKey = (day['dateKey'] ?? day['id'] ?? '').toString();
      if (dateKey.isEmpty || dateKey.compareTo(from) < 0 || dateKey.compareTo(to) > 0) continue;
      day.forEach((sId, entry) {
        if (entry is! Map || !_isPendingLeave(entry)) return;
        final student = byId[sId];
        if (student == null) return;
        if (!seen.add('$dateKey|$sId')) return;
        out.add({'dateKey': dateKey, 'student': student, 'reason': (entry['leaveReason'] ?? '').toString()});
      });
    }
    out.sort((a, b) => (a['dateKey'] as String).compareTo(b['dateKey'] as String));
    return out;
  }

  _TeacherDay _teacherDay(Map<String, dynamic>? attData) {
    final teachers = MadrassaLocalStorage.getAllTeachersCached(branchId).where(MadrassaLocalStorage.isTeacherActive).toList();
    final entries = (attData != null && attData['entries'] is Map)
        ? Map<String, dynamic>.from(attData['entries'] as Map)
        : <String, dynamic>{};
    int present = 0, absent = 0, leave = 0;
    for (final t in teachers) {
      final tId = (t['id'] ?? t['uid'] ?? '').toString();
      final e = entries[tId];
      if (e is Map) {
        final s = (e['status'] ?? '').toString().toLowerCase();
        if (s == 'present') {
          present++;
        } else if (s == 'absent') {
          absent++;
        } else if (s == 'leave') {
          leave++;
        }
      }
    }
    return _TeacherDay(total: teachers.length, present: present, absent: absent, leave: leave, marked: entries.isNotEmpty);
  }

  _FeeMonth _feeMonth(Map<String, Map<String, dynamic>> payments, List<Map<String, dynamic>> activeStudents) {
    int paid = 0, partial = 0, unpaid = 0;
    double collected = 0;
    for (final s in activeStudents) {
      final p = payments[(s['id'] ?? '').toString()];
      final status = p?['status']?.toString().toLowerCase();
      final amountPaid = (p?['amountPaid'] as num?)?.toDouble() ?? 0.0;
      final balance = (p?['balanceDue'] as num?)?.toDouble();
      collected += amountPaid;
      // Less than Rs 1 left is paid (leftover paisa kept months "partial", 2026-12-03).
      final isPaid = status == 'paid' || (p != null && balance != null && balance < 1);
      if (isPaid) {
        paid++;
      } else if (status == 'partial' || amountPaid > 0) {
        partial++;
      } else {
        unpaid++;
      }
    }
    return _FeeMonth(paid: paid, partial: partial, unpaid: unpaid, collected: collected);
  }

  Future<void> _refresh() async {
    final dateKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    await MadrassaLocalStorage.downloadStudents(branchId, force: true);
    final now = DateTime.now();
    await MadrassaLocalStorage.downloadLogsForMonth(branchId, now.year, now.month, force: true);
    await MadrassaLocalStorage.downloadHolidays(branchId);
    await MadrassaLocalStorage.downloadTeachers(branchId);
    await MadrassaLocalStorage.downloadTeacherAttendance(branchId, dateKey);
    ref.invalidate(madrassaStudentsProvider(branchId));
    ref.invalidate(madrassaAllLogsProvider(branchId));
    ref.invalidate(madrassaDailyLogProvider((branchId: branchId, dateKey: dateKey)));
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  /// The UI font has no Urdu letters: Urdu under [child] falls back to Noori.
  static Widget _urduSafe(Widget child) => Builder(builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
          child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
        );
      });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final configAsync = ref.watch(madrassaConfigProvider(branchId));
    final studentsAsync = ref.watch(madrassaStudentsProvider(branchId));
    final logsAsync = ref.watch(madrassaAllLogsProvider(branchId));
    final now = DateTime.now();
    final dateKey = DateFormat('yyyy-MM-dd').format(now);
    final dailyLogAsync = ref.watch(madrassaDailyLogProvider((branchId: branchId, dateKey: dateKey)));
    final isFeeEnabled = LocalStorageService.isMadrassaFeeEnabled(branchId);
    final paymentsAsync = isFeeEnabled
        ? ref.watch(madrassaFeePaymentsProvider((branchId: branchId, year: now.year, month: now.month)))
        : null;

    Widget loader() => Center(child: CircularProgressIndicator(color: c.brand));
    Widget failed(String what, Object e) => Center(
          child: Padding(
            padding: const EdgeInsets.all(Gsp.sp4),
            child: Text('Error loading $what: $e', textAlign: TextAlign.center, style: GText.body2(c.danger)),
          ),
        );

    final content = configAsync.when(
      loading: loader,
      error: (e, st) => failed('config', e),
      data: (config) => studentsAsync.when(
        loading: loader,
        error: (e, st) => failed('students', e),
        data: (allStudents) => logsAsync.when(
          loading: loader,
          error: (e, st) => failed('logs', e),
          data: (allLogs) => dailyLogAsync.when(
            loading: loader,
            error: (e, st) => failed('daily log', e),
            data: (logData) {
              final activeStudents = allStudents.where(_isActive).toList();

              // Sort logs once outside the loop for high performance
              final sortedLogs = List<Map<String, dynamic>>.from(allLogs)
                ..sort((a, b) => a['dateKey'].toString().compareTo(b['dateKey'].toString()));

              // Calculate progress for each active student (Weekly timeframe)
              final List<Map<String, dynamic>> processedStudents = [
                for (final std in activeStudents) {...std, 'calculatedProgress': _calculateProgress(std, sortedLogs, 'Weekly')},
              ];
              final bestStudents = List<Map<String, dynamic>>.from(processedStudents)
                ..sort((a, b) => (b['calculatedProgress'] as int).compareTo(a['calculatedProgress'] as int));
              final worstStudents = List<Map<String, dynamic>>.from(processedStudents)
                ..sort((a, b) => (a['calculatedProgress'] as int).compareTo(b['calculatedProgress'] as int));

              final pendingLeaves = _pendingLeaves(allLogs, allStudents);
              final fees = isFeeEnabled ? _feeMonth(paymentsAsync?.value ?? const {}, activeStudents) : null;
              final ptmDate = config.getPtmDate(targetYear: now.year, targetMonth: now.month);

              return StreamBuilder<Map<String, dynamic>?>(
                stream: MadrassaLocalStorage.streamTeacherAttendanceCached(branchId, dateKey),
                builder: (context, attSnap) {
                  final teacherDay = _teacherDay(attSnap.data ?? MadrassaLocalStorage.getTeacherAttendanceCached(branchId, dateKey));
                  return _buildPage(
                    context,
                    activeStudents: activeStudents,
                    logData: logData,
                    best: bestStudents,
                    worst: worstStudents,
                    pendingLeaves: pendingLeaves,
                    teacherDay: teacherDay,
                    fees: fees,
                    baseFee: config.baseFee,
                    ptmDate: ptmDate,
                  );
                },
              );
            },
          ),
        ),
      ),
    );

    return _urduSafe(Container(
      color: c.background,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _buildControls(context),
        Expanded(child: content),
      ]),
    ));
  }

  // --- Slim control row (or the hub's top bar on desktop) ---------------------

  String _todayLabel(BuildContext context) {
    try {
      return DateFormat.yMMMMEEEEd(context.isUrdu ? 'ur' : 'en').format(DateTime.now());
    } catch (_) {
      return DateFormat.yMMMMEEEEd().format(DateTime.now());
    }
  }

  List<Widget> _quickButtons(BuildContext context) {
    final urdu = context.isUrdu;
    final style = OutlinedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      minimumSize: const Size(0, 34),
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
    );
    return [
      FilledButton.icon(
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        ),
        onPressed: () => onAction?.call(1),
        icon: const Icon(GIcons.checklist, size: 16),
        label: Text(context.l.dailyLog),
      ),
      if (isAdmin) ...[
        const SizedBox(width: Gsp.sp2),
        OutlinedButton.icon(
          style: style,
          onPressed: () => onAction?.call(3),
          icon: const Icon(GIcons.teacher, size: 16),
          label: Text(urdu ? 'اساتذہ' : 'Teachers'),
        ),
        const SizedBox(width: Gsp.sp2),
        OutlinedButton.icon(
          style: style,
          onPressed: () => onAction?.call(5),
          icon: const Icon(GIcons.report, size: 16),
          label: Text(context.l.monthlyReport),
        ),
        const SizedBox(width: Gsp.sp2),
        OutlinedButton.icon(
          style: style,
          onPressed: () => onAction?.call(6),
          icon: const Icon(GIcons.settings, size: 16),
          label: Text(urdu ? 'سیٹ اپ' : 'Setup'),
        ),
      ],
    ];
  }

  Widget _buildControls(BuildContext context) {
    final c = context.comfort;
    final narrow = MadrassaErp.narrow(context);
    final urdu = context.isUrdu;
    final dateText = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(GIcons.calendar, size: 15, color: c.brand),
      const SizedBox(width: 6),
      Flexible(
        child: Text(_todayLabel(context),
            maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori'])),
      ),
    ]);
    final refresh = IconButton(
      tooltip: urdu ? 'تازہ کریں' : 'Refresh',
      visualDensity: VisualDensity.compact,
      onPressed: _refresh,
      icon: Icon(GIcons.refresh, size: 18, color: c.textSecondary),
    );

    if (MadrassaHubSlot.available(context) && !narrow) {
      // Desktop hub: date and quick actions go into the hub's own top bar.
      final slot = _urduSafe(Row(children: [
        Flexible(child: dateText),
        const SizedBox(width: Gsp.sp3),
        Expanded(
          flex: 3,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(mainAxisSize: MainAxisSize.min, children: [..._quickButtons(context), const SizedBox(width: Gsp.sp1), refresh]),
            ),
          ),
        ),
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
      return const SizedBox.shrink();
    }
    return MadrassaErpControlBar(leading: [Flexible(child: dateText)], trailing: [refresh]);
  }

  // --- Page body ---------------------------------------------------------------

  Widget _buildPage(
    BuildContext context, {
    required List<Map<String, dynamic>> activeStudents,
    required Map<String, dynamic> logData,
    required List<Map<String, dynamic>> best,
    required List<Map<String, dynamic>> worst,
    required List<Map<String, dynamic>> pendingLeaves,
    required _TeacherDay teacherDay,
    required _FeeMonth? fees,
    required double baseFee,
    required DateTime ptmDate,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final usingSlot = MadrassaHubSlot.available(context) && !narrow;

    // Today's attendance figures.
    int present = 0;
    for (final s in activeStudents) {
      final e = logData[(s['id'] ?? '').toString()];
      if (e is Map && e['attendance'] == 'present') present++;
    }
    final total = activeStudents.length;
    final pct = total > 0 ? ((present / total) * 100).round() : 0;
    final nazraCount = activeStudents.where((s) => _isNazraStudent(s, branchId)).length;

    final stats = <MadrassaErpStat>[
      MadrassaErpStat(
        label: context.l.totalStudents,
        value: '$total',
        caption: nazraCount > 0 && nazraCount < total ? (urdu ? '$nazraCount ناظرہ' : '$nazraCount Nazra') : null,
        icon: GIcons.student,
        onTap: () => onAction?.call(isAdmin ? 2 : 1),
      ),
      MadrassaErpStat(
        label: urdu ? 'آج حاضر' : 'Present today',
        value: '$present / $total',
        caption: '$pct%',
        icon: GIcons.attendance,
        color: c.success,
        onTap: () => onAction?.call(isAdmin ? 1 : 0),
      ),
      MadrassaErpStat(
        label: urdu ? 'رخصت کی درخواستیں' : 'Leave requests',
        value: '${pendingLeaves.length}',
        caption: pendingLeaves.isEmpty ? (urdu ? 'کوئی نہیں' : 'none') : (urdu ? 'منتظر' : 'waiting'),
        icon: GIcons.inbox,
        color: pendingLeaves.isEmpty ? c.textMuted : c.warning,
        onTap: () => onAction?.call(isAdmin ? 1 : 0),
      ),
      MadrassaErpStat(
        label: urdu ? 'اساتذہ حاضر' : 'Teachers present',
        value: teacherDay.marked ? '${teacherDay.present} / ${teacherDay.total}' : '${teacherDay.total}',
        caption: teacherDay.marked ? null : (urdu ? 'درج نہیں' : 'not marked'),
        icon: GIcons.teacher,
        color: c.info,
        onTap: () => onAction?.call(isAdmin ? 3 : 2),
      ),
      if (fees != null)
        MadrassaErpStat(
          label: urdu ? 'فیس ادا' : 'Fees paid',
          value: '${fees.paid} / $total',
          caption: fees.partial > 0 ? (urdu ? '${fees.partial} جزوی' : '${fees.partial} part') : null,
          icon: GIcons.fees,
          color: c.warning,
          onTap: () => onAction?.call(5),
        ),
      MadrassaErpStat(
        label: context.l.ptmDay,
        value: DateFormat('MMM d').format(ptmDate),
        icon: GIcons.event,
        onTap: () => onAction?.call(isAdmin ? 1 : 0),
      ),
    ];

    final attendanceCard = _buildDailyProgressSummary(context, activeStudents, logData);
    final leaveCard = _buildLeaveCard(context, pendingLeaves);
    final teachersCard = _buildTeachersCard(context, teacherDay);
    final feesCard = fees == null ? null : _buildFeesCard(context, fees, baseFee, total);
    final insights = _buildInsightsGrid(context, best, worst);
    final activity = _buildRecentActivity(context);
    final quick = usingSlot ? null : _buildQuickActions(context);

    const gap = SizedBox(height: Gsp.sp4);

    return RefreshIndicator(
      onRefresh: _refresh,
      child: LayoutBuilder(builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= 980;
        final pad = narrow ? Gsp.sp3 : Gsp.sp5;
        return SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.all(pad),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            MadrassaErpStatStrip(stats),
            gap,
            // Desktop: two rows whose columns hold about the same amount, so no
            // column ends far above the other (user: "fix the empty white spaces", 2026-12-03).
            if (isDesktop) ...[
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  flex: 7,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _sectionTitle(context, urdu ? 'آج' : 'Today'),
                    attendanceCard,
                    gap,
                    leaveCard,
                  ]),
                ),
                const SizedBox(width: Gsp.sp4),
                Expanded(
                  flex: 5,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _sectionTitle(context, urdu ? 'انتظامیہ' : 'Operations'),
                    if (quick != null) ...[quick, gap],
                    teachersCard,
                    if (feesCard != null) ...[gap, feesCard],
                  ]),
                ),
              ]),
              gap,
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _sectionTitle(context, urdu ? 'ہفتہ وار پیش رفت' : 'Weekly progress'),
                    _buildInsightsCard(
                      context: context,
                      title: urdu ? 'بہترین کارکردگی (ٹاپ 5)' : 'Top performers',
                      subtitle: urdu ? 'ہفتہ وار سب سے زیادہ حفظ کرنے والے' : 'Highest weekly memorization gain',
                      students: best.take(5).toList(),
                      isGood: true,
                    ),
                  ]),
                ),
                const SizedBox(width: Gsp.sp4),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _sectionTitle(context, ' '),
                    _buildInsightsCard(
                      context: context,
                      title: urdu ? 'توجہ طلب طالب علم (آخری 5)' : 'Needs attention',
                      subtitle: urdu ? 'کم رفتار یا اضافی مدد کے ضرورت مند' : 'Slow pace or needs teacher support',
                      students: worst.take(5).toList(),
                      isGood: false,
                    ),
                  ]),
                ),
                const SizedBox(width: Gsp.sp4),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _sectionTitle(context, urdu ? 'حالیہ سرگرمی' : 'Recent activity'),
                    _buildRecentActivity(context, limit: 5),
                  ]),
                ),
              ]),
            ] else ...[
              if (quick != null) ...[quick, gap],
              _sectionTitle(context, urdu ? 'آج' : 'Today'),
              attendanceCard,
              gap,
              leaveCard,
              gap,
              teachersCard,
              if (feesCard != null) ...[gap, feesCard],
              gap,
              _sectionTitle(context, urdu ? 'ہفتہ وار پیش رفت' : 'Weekly progress'),
              insights,
              gap,
              _sectionTitle(context, urdu ? 'حالیہ سرگرمی' : 'Recent activity'),
              activity,
            ],
            const SizedBox(height: Gsp.sp4),
          ]),
        );
      }),
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, bottom: Gsp.sp2),
      child: Text(text, style: GText.label(c.textMuted).copyWith(letterSpacing: 0.3, fontFamilyFallback: const ['Noori'])),
    );
  }

  /// Soft status pill: tone at 12 % with tone text.
  Widget _pill(String text, Color tone) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(6)),
        child: Text(text,
            maxLines: 1,
            style: GText.caption(tone).copyWith(
                fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()], fontFamilyFallback: const ['Noori'])),
      );

  Widget _avatar(BuildContext context, Map<String, dynamic> s, {double size = 30}) {
    final c = context.comfort;
    final name = (s['name'] ?? '').toString();
    final raw = (s['photoUrl'] ??
            s['photo_url'] ??
            s['photoBase64'] ??
            s['studentPhotoBase64'] ??
            s['avatarUrl'] ??
            s['imageUrl'] ??
            s['profileImage'])
        ?.toString()
        .trim();
    final bytes = ImageUploadService.decodeBase64ToBytes(raw);
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
      child: (name.isEmpty || MadrassaErp.isUrduText(name))
          ? Icon(GIcons.profile, size: size * 0.55, color: c.brand)
          : Text(name.characters.first.toUpperCase(), style: GText.label(c.brand)),
    );
    if (bytes != null) {
      return ClipOval(
        child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, gaplessPlayback: true, errorBuilder: (_, _, _) => letter),
      );
    }
    if (raw != null && raw.startsWith('http')) {
      return ClipOval(child: Image.network(raw, width: size, height: size, fit: BoxFit.cover, cacheWidth: 96, errorBuilder: (_, _, _) => letter));
    }
    return letter;
  }

  Widget _emptyLine(BuildContext context, IconData icon, String text) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp3),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, color: c.textMuted, size: 16),
        const SizedBox(width: 8),
        Flexible(child: Text(text, textAlign: TextAlign.center, style: GText.caption(c.textMuted))),
      ]),
    );
  }

  // --- Today's attendance ------------------------------------------------------

  Widget _buildDailyProgressSummary(BuildContext context, List<Map<String, dynamic>> activeStudents, Map<String, dynamic> logData) {
    int present = 0;
    int lateCount = 0;
    int absent = 0;
    int leave = 0;
    int totalLinesToday = 0;

    int nazraStudentsCount = 0;
    int nazraPresent = 0;

    final progressList = <Map<String, dynamic>>[];

    for (final s in activeStudents) {
      final sId = s['id']?.toString() ?? '';
      final isNaz = _isNazraStudent(s, branchId);
      if (isNaz) {
        nazraStudentsCount++;
      }

      if (logData.containsKey(sId)) {
        final entry = Map<String, dynamic>.from(logData[sId] as Map);
        final att = entry['attendance']?.toString() ?? 'absent';
        if (att == 'present') {
          present++;
          if (entry['isLate'] == true || entry['timing'] == 'late') {
            lateCount++;
          }
          if (isNaz) nazraPresent++;
          final currentLines = entry['currentLines'] as int? ?? 0;
          if (currentLines > 0) {
            final prevLines = _getPreviousLines(sId, DateTime.now(), currentLines);
            final diff = currentLines - prevLines;
            if (diff > 0) {
              totalLinesToday += diff;
              progressList.add({
                ...s,
                'diff': diff,
                'currentLines': currentLines,
                'isNazra': isNaz,
              });
            }
          }
        } else if (att == 'leave') {
          leave++;
        } else {
          absent++;
        }
      } else {
        absent++;
      }
    }

    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    void openLog() => onAction?.call(isAdmin ? 1 : 0);

    final metrics = <Widget>[
      MadrassaMetric(
        label: urdu ? 'حاضر' : 'Present',
        value: '$present',
        note: lateCount > 0 ? (urdu ? '$lateCount تاخیر' : '$lateCount late') : null,
        icon: GIcons.checkCircle,
        color: c.success,
      ),
      MadrassaMetric(label: urdu ? 'غیر حاضر' : 'Absent', value: '$absent', icon: GIcons.cancel, color: c.danger),
      MadrassaMetric(label: urdu ? 'رخصت' : 'Leave', value: '$leave', icon: GIcons.event, color: c.warning),
      if (nazraStudentsCount > 0)
        MadrassaMetric(
          label: urdu ? 'ناظرہ حاضر' : 'Nazra present',
          value: '$nazraPresent / $nazraStudentsCount',
          icon: GIcons.quran,
          color: c.info,
        ),
    ];

    final progressTitle = urdu
        ? (LocalStorageService.isMadrassaNazraOnly(branchId)
            ? 'آج کی ناظرہ کی تفصیلات'
            : (nazraStudentsCount > 0 ? 'آج کے اسباق و پیش رفت' : 'آج کی حفظ کی تفصیلات'))
        : (LocalStorageService.isMadrassaNazraOnly(branchId)
            ? 'Today\'s Nazra Reading Updates'
            : (nazraStudentsCount > 0 ? 'Today\'s Lesson & Progress Updates' : 'Today\'s Memorization Updates'));

    return MadrassaCard(
      icon: GIcons.attendance,
      title: urdu ? 'آج کی حاضری' : 'Today\'s attendance',
      subtitle: urdu ? 'حاضری اور آج کے اسباق' : 'Attendance and today\'s lessons',
      trailing: OutlinedButton(
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 30), padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3)),
        onPressed: openLog,
        child: Text(urdu ? 'روزانہ لاگ' : 'Open log'),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        LayoutBuilder(builder: (context, box) {
          final cols = box.maxWidth < 420 ? 2 : metrics.length;
          final w = (box.maxWidth - (cols - 1) * Gsp.sp2) / cols;
          return Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
            for (final m in metrics) SizedBox(width: w, child: InkWell(onTap: openLog, borderRadius: BorderRadius.circular(10), child: m)),
          ]);
        }),
        const SizedBox(height: Gsp.sp3),
        Row(children: [
          Expanded(child: Text(progressTitle, style: GText.body2Bold(c.textPrimary).copyWith(fontFamilyFallback: const ['Noori']))),
          if (totalLinesToday > 0) _pill(urdu ? '+$totalLinesToday لائنیں' : '+$totalLinesToday lines', c.success),
        ]),
        const SizedBox(height: Gsp.sp1),
        if (progressList.isEmpty)
          _emptyLine(context, GIcons.history, urdu ? 'آج ابھی تک کوئی کارکردگی درج نہیں ہوئی۔' : 'No progress recorded yet today.')
        else
          for (final (i, p) in progressList.indexed) ...[
            if (i > 0) Divider(height: 1, color: c.border),
            InkWell(
              onTap: () => _showStudentProgressDialog(context, p),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: narrow ? 6 : 5),
                child: Row(children: [
                  _avatar(context, p),
                  const SizedBox(width: Gsp.sp2 + 2),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      MadrassaUrduAwareText((p['name'] ?? 'Student').toString(), color: c.textPrimary, size: 13.5),
                      Text(
                        '${urdu ? 'رول' : 'Roll'} #${p['rollNumber'] ?? '?'}  ·  ${p['isNazra'] == true ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz')}'
                        '${narrow ? '' : '  ·  ${urdu ? 'کل' : 'Total'} ${p['currentLines']}'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
                      ),
                    ]),
                  ),
                  _pill('+${p['diff']}', c.success),
                ]),
              ),
            ),
          ],
      ]),
    );
  }

  // --- Leave requests waiting -------------------------------------------------

  Widget _buildLeaveCard(BuildContext context, List<Map<String, dynamic>> pending) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final shown = pending.take(5).toList();
    return MadrassaCard(
      icon: GIcons.inbox,
      tone: pending.isEmpty ? null : c.warning,
      title: urdu ? 'رخصت کی درخواستیں' : 'Leave requests waiting',
      subtitle: pending.isEmpty
          ? (urdu ? 'سرپرستوں کی کوئی درخواست منتظر نہیں' : 'No guardian requests waiting')
          : (urdu ? '${pending.length} درخواستیں فیصلے کی منتظر' : '${pending.length} waiting for a decision'),
      trailing: pending.isEmpty
          ? null
          : FilledButton(
              style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 30), padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3)),
              onPressed: () => onAction?.call(isAdmin ? 1 : 0),
              child: Text(urdu ? 'جائزہ لیں' : 'Review'),
            ),
      child: pending.isEmpty
          ? const SizedBox.shrink()
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, r) in shown.indexed) ...[
                if (i > 0) Divider(height: 1, color: c.border),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    _avatar(context, r['student'] as Map<String, dynamic>, size: 26),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        MadrassaUrduAwareText(((r['student'] as Map)['name'] ?? '').toString(), color: c.textPrimary, size: 13),
                        if ((r['reason'] as String).isNotEmpty)
                          Text(r['reason'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori'])),
                      ]),
                    ),
                    const SizedBox(width: Gsp.sp2),
                    _pill(_shortDate(r['dateKey'] as String), c.warning),
                  ]),
                ),
              ],
              if (pending.length > shown.length)
                Padding(
                  padding: const EdgeInsets.only(top: Gsp.sp1),
                  child: Text(urdu ? '+ ${pending.length - shown.length} مزید' : '+ ${pending.length - shown.length} more',
                      style: GText.caption(c.textMuted)),
                ),
            ]),
    );
  }

  String _shortDate(String dateKey) {
    final d = DateTime.tryParse(dateKey);
    return d == null ? dateKey : DateFormat('d MMM').format(d);
  }

  // --- Teachers -----------------------------------------------------------------

  Widget _buildTeachersCard(BuildContext context, _TeacherDay t) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    return MadrassaCard(
      icon: GIcons.teacher,
      title: urdu ? 'اساتذہ کی حاضری' : 'Teachers today',
      subtitle: t.marked
          ? (urdu ? '${t.total} میں سے ${t.present} حاضر' : '${t.present} of ${t.total} present')
          : (urdu ? 'آج کی حاضری ابھی درج نہیں ہوئی' : 'Today\'s attendance not marked yet'),
      onTap: () => onAction?.call(isAdmin ? 3 : 2),
      child: Row(children: [
        Expanded(child: MadrassaMetric(label: urdu ? 'حاضر' : 'Present', value: '${t.present}', color: c.success)),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: MadrassaMetric(label: urdu ? 'غیر حاضر' : 'Absent', value: '${t.absent}', color: c.danger)),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: MadrassaMetric(label: urdu ? 'رخصت' : 'Leave', value: '${t.leave}', color: c.warning)),
        const SizedBox(width: Gsp.sp2),
        Expanded(child: MadrassaMetric(label: urdu ? 'باقی' : 'Unmarked', value: '${t.unmarked}', color: c.textMuted)),
      ]),
    );
  }

  // --- Fees ---------------------------------------------------------------------

  Widget _buildFeesCard(BuildContext context, _FeeMonth f, double baseFee, int total) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final money = NumberFormat.decimalPattern('en');
    return MadrassaCard(
      icon: GIcons.fees,
      title: urdu ? 'فیس (اس ماہ)' : 'Fees this month',
      subtitle: '${DateFormat('MMMM yyyy').format(DateTime.now())}  ·  ${context.l.baseFeeLabel}: Rs ${money.format(baseFee.toInt())}',
      trailing: TextButton(
        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
        onPressed: () => onAction?.call(isAdmin ? 6 : 4),
        child: Text(urdu ? 'ترتیبات' : 'Settings'),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: MadrassaMetric(label: urdu ? 'ادا شدہ' : 'Paid', value: '${f.paid}', color: c.success)),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: MadrassaMetric(label: urdu ? 'جزوی' : 'Part paid', value: '${f.partial}', color: c.warning)),
          const SizedBox(width: Gsp.sp2),
          Expanded(child: MadrassaMetric(label: urdu ? 'باقی' : 'Not paid', value: '${f.unpaid}', color: c.danger)),
        ]),
        const SizedBox(height: Gsp.sp2),
        Row(children: [
          Expanded(
            child: Text(
              urdu ? 'وصول شدہ: Rs ${money.format(f.collected.round())}' : 'Collected: Rs ${money.format(f.collected.round())}',
              style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
          OutlinedButton(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 30), padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3)),
            onPressed: () => onAction?.call(5),
            child: Text(urdu ? 'واجبات دیکھیں' : 'View dues'),
          ),
        ]),
      ]),
    );
  }

  // --- Weekly progress ------------------------------------------------------------

  Widget _buildInsightsGrid(BuildContext context, List<Map<String, dynamic>> best, List<Map<String, dynamic>> worst) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isMobile = constraints.maxWidth < 600;
        final topPerformers = best.take(5).toList();
        final struggling = worst.take(5).toList();

        final bestCard = _buildInsightsCard(
          context: context,
          title: context.isUrdu ? 'بہترین کارکردگی (ٹاپ 5)' : 'Top performers',
          subtitle: context.isUrdu ? 'ہفتہ وار سب سے زیادہ حفظ کرنے والے' : 'Highest weekly memorization gain',
          students: topPerformers,
          isGood: true,
        );

        final worstCard = _buildInsightsCard(
          context: context,
          title: context.isUrdu ? 'توجہ طلب طالب علم (آخری 5)' : 'Needs attention',
          subtitle: context.isUrdu ? 'کم رفتار یا اضافی مدد کے ضرورت مند' : 'Slow pace or needs teacher support',
          students: struggling,
          isGood: false,
        );

        if (isMobile) {
          return Column(children: [bestCard, const SizedBox(height: Gsp.sp4), worstCard]);
        }
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: bestCard),
            const SizedBox(width: Gsp.sp4),
            Expanded(child: worstCard),
          ]),
        );
      },
    );
  }

  Widget _buildInsightsCard({
    required BuildContext context,
    required String title,
    required String subtitle,
    required List<Map<String, dynamic>> students,
    required bool isGood,
  }) {
    final c = context.comfort;
    final tone = isGood ? c.success : c.danger;
    final unit = context.isUrdu ? 'لائنیں' : 'lines';

    return MadrassaCard(
      icon: isGood ? GIcons.star : GIcons.warning,
      title: title,
      subtitle: subtitle,
      child: students.isEmpty
          ? _emptyLine(context, GIcons.info, context.isUrdu ? 'کوئی ڈیٹا موجود نہیں' : 'No data available')
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (idx, std) in students.indexed) ...[
                if (idx > 0) Divider(height: 1, color: c.border),
                InkWell(
                  onTap: () => _showStudentProgressDialog(context, std),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(children: [
                      SizedBox(
                        width: 18,
                        child: Text('${idx + 1}',
                            style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
                      ),
                      _avatar(context, std, size: 26),
                      const SizedBox(width: Gsp.sp2),
                      Expanded(child: MadrassaUrduAwareText(std['name']?.toString() ?? '', color: c.textPrimary, size: 13.5)),
                      const SizedBox(width: Gsp.sp2),
                      _pill(
                        isGood ? '+${std['calculatedProgress']} $unit' : '${std['calculatedProgress']} $unit',
                        tone,
                      ),
                    ]),
                  ),
                ),
              ],
            ]),
    );
  }

  // --- Quick actions (phone and when there is no hub bar) -----------------------

  Widget _buildQuickActions(BuildContext context) {
    final urdu = context.isUrdu;
    return MadrassaCard(
      icon: GIcons.flow,
      title: context.l.todayActions,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
      child: Wrap(spacing: Gsp.sp2, runSpacing: Gsp.sp2, children: [
        FilledButton.icon(
          style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
          onPressed: () => onAction?.call(1),
          icon: const Icon(GIcons.checklist, size: 16),
          label: Text(context.l.dailyLog),
        ),
        if (isAdmin) ...[
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
            onPressed: () => onAction?.call(3),
            icon: const Icon(GIcons.teacher, size: 16),
            label: Text(urdu ? 'اساتذہ' : 'Teachers'),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
            onPressed: () => onAction?.call(5),
            icon: const Icon(GIcons.report, size: 16),
            label: Text(context.l.monthlyReport),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 34)),
            onPressed: () => onAction?.call(6),
            icon: const Icon(GIcons.settings, size: 16),
            label: Text(urdu ? 'سیٹ اپ' : 'Setup'),
          ),
        ],
      ]),
    );
  }

  // --- Recent activity -----------------------------------------------------------

  Widget _buildRecentActivity(BuildContext context, {int limit = 10}) {
    final c = context.comfort;

    return ValueListenableBuilder<Box>(
      valueListenable: DebouncedBoxListenable.shared(Hive.box(LocalStorageService.auditLogsBox)),
      builder: (context, Box box, _) {
        final normBranch = branchId.toLowerCase().trim();
        final List<Map<String, dynamic>> logs = [];
        for (final val in box.values) {
          if (val is! Map) continue;
          final m = Map<String, dynamic>.from(val);
          final mod = m['module']?.toString().toLowerCase();
          final b = (m['branchId'] ?? m['branchContext'])?.toString().toLowerCase().trim();
          if (mod == 'madrassa' || mod == 'education' || m['entityType'] == 'madrassa') {
            if (b == null || b.isEmpty || b == 'all' || b == normBranch) {
              logs.add(m);
            }
          }
        }
        logs.sort((a, b) {
          final tA = a['timestamp']?.toString() ?? a['date']?.toString() ?? '';
          final tB = b['timestamp']?.toString() ?? b['date']?.toString() ?? '';
          return tB.compareTo(tA);
        });
        final docs = logs.take(limit).toList();

        return MadrassaCard(
          icon: GIcons.history,
          title: context.l.auditLog,
          subtitle: context.isUrdu ? 'حالیہ سسٹم سرگرمیاں' : 'Latest changes in this branch',
          trailing: TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (context) => AuditLogView(branchId: branchId)),
              );
            },
            child: Text(context.isUrdu ? 'تمام لاگز' : 'View all'),
          ),
          child: docs.isEmpty
              ? _emptyLine(context, GIcons.history,
                  context.isUrdu ? 'کوئی حالیہ سرگرمی ریکارڈ نہیں ہے' : 'No recent activity recorded yet')
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (index, log) in docs.indexed) ...[
                    if (index > 0) Divider(height: 1, color: c.border),
                    _activityRow(context, log),
                  ],
                ]),
        );
      },
    );
  }

  Widget _activityRow(BuildContext context, Map<String, dynamic> log) {
    final c = context.comfort;
    final editor = (log['editor'] ?? log['userName'] ?? log['user'] ?? 'System').toString();
    final role = (log['role'] ?? log['userRole'] ?? '').toString();
    final message = (log['message'] ?? log['action'] ?? log['details'] ?? log['note'] ?? 'Activity recorded').toString();
    final timestampObj = log['timestamp'] ?? log['date'] ?? log['createdAt'];

    DateTime? timestamp;
    if (timestampObj is Timestamp) {
      timestamp = timestampObj.toDate();
    } else if (timestampObj is String) {
      timestamp = DateTime.tryParse(timestampObj);
    }
    final timeStr = timestamp != null ? _formatRelativeTime(timestamp) : '';
    final (icon, color) = madrassaActivityLook(context, (log['type'] ?? '').toString());

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(7)),
          child: Icon(icon, color: color, size: 14),
        ),
        const SizedBox(width: Gsp.sp2 + 2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Flexible(child: MadrassaUrduAwareText(editor, color: c.textPrimary, size: 12.5)),
              if (role.isNotEmpty) ...[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(role,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
                ),
              ],
              const Spacer(),
              if (timeStr.isNotEmpty) Text(timeStr, style: GText.caption(c.textMuted).copyWith(fontSize: 11)),
            ]),
            Text(message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GText.body2(c.textSecondary).copyWith(fontSize: 12, height: 1.35, fontFamilyFallback: const ['Noori'])),
          ]),
        ),
      ]),
    );
  }

  String _formatRelativeTime(DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    if (difference.inSeconds < 60) {
      return 'Just now';
    } else if (difference.inMinutes < 60) {
      final minutes = difference.inMinutes;
      return '$minutes minute${minutes == 1 ? '' : 's'} ago';
    } else if (difference.inHours < 24) {
      final hours = difference.inHours;
      return '$hours hour${hours == 1 ? '' : 's'} ago';
    } else if (difference.inDays == 1) {
      return 'Yesterday';
    } else if (difference.inDays < 7) {
      final days = difference.inDays;
      return '$days day${days == 1 ? '' : 's'} ago';
    } else {
      return DateFormat('yyyy-MM-dd').format(dateTime);
    }
  }
}
