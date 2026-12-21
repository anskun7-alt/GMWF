// lib/pages/madrassa/widgets/parent_report_card.dart

import 'package:gmwf/widgets/gmwf_logout.dart';
import 'dart:async';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:gmwf/widgets/gmwf_pickers.dart';
import 'package:gmwf/pages/home/home_module_host.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals, kIsWeb;
import 'package:flutter/rendering.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';
import '../madrassa_strings.dart';
import '../models/madrassa_config.dart';
import '../models/madrassa_fee_logic.dart';
import '../models/madrassa_hifz_progress.dart';
import '../widgets/madrassa_common_widgets.dart';
import '../utils/madrassa_report_helper.dart';
import '../utils/madrassa_local_storage.dart';
import '../utils/madrassa_overtime_rules.dart';
import '../utils/madrassa_cloud_freshness.dart';
import '../utils/guardian_action_rules.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import '../../../services/firebase_session_guard.dart';
import '../../../services/offline_auth_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/image_upload_service.dart';
import '../../../widgets/read_only_document_tile.dart';
import 'package:hive_flutter/hive_flutter.dart';
import '../../../widgets/appearance_dialog.dart';
import 'package:gmwf_ui/gmwf_ui.dart' as ui show GTheme, GThemeChoice, GText;
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../../../services/user_theme_service.dart';
import '../../../services/sync_service.dart';
import '../utils/islamic_calendar_helper.dart';
import '../../../design/design_system.dart';
import '../theme/madrassa_theme_scope.dart';
import 'madrassa_erp.dart';
import 'guardian_action_tiles.dart';
import 'package:gmwf/widgets/gmwf_dialog.dart';

DateTime _parseDateTime(dynamic val, [DateTime? fallback]) {
  if (val == null) return fallback ?? DateTime.now();
  if (val is Timestamp) return val.toDate();
  if (val is String) {
    return DateTime.tryParse(val) ?? fallback ?? DateTime.now();
  }
  if (val is DateTime) return val;
  return fallback ?? DateTime.now();
}

class ParentReportCard extends StatefulWidget {
  final String branchId;
  final String studentId;
  final Map<String, dynamic> studentData;
  final int? year;
  final int? month;
  final VoidCallback? onLogout;
  final List<dynamic> allDocs;
  final int selectedIndex;
  final ValueChanged<int> onStudentChanged;
  final VoidCallback? onBackToSummary;
  final bool isParentView;

  /// Shown in this card's own top bar instead of a second bar above it (user, 2026-12-02:
  /// no empty rows). The admin preview passes "Viewing: <name>" and a Switch button here.
  final Widget? headerTitle;
  final List<Widget> headerActions;


  const ParentReportCard({
    super.key,
    required this.branchId,
    required this.studentId,
    required this.studentData,
    this.year,
    this.month,
    this.onLogout,
    required this.allDocs,
    required this.selectedIndex,
    required this.onStudentChanged,
    this.onBackToSummary,
    this.isParentView = false,
    this.headerTitle,
    this.headerActions = const [],
  });

  @override
  State<ParentReportCard> createState() => _ParentReportCardState();
}

class _ParentReportCardState extends State<ParentReportCard> with WidgetsBindingObserver {
  late int _selectedYear;
  late int _selectedMonth;
  late DateTime _selectedDate;
  int _selectedTab = 0;

  /// Height of the scroll area (set while building; read by the desktop home layout).
  double _viewportH = 0;

  String _attendanceFilter = 'all'; // 'all', 'present', 'absent', 'leave', 'ptm', 'holiday'
  String _quranProgressFilter = 'all'; // 'all', 'sabak', 'sabki', 'manzil'

  void _changeTab(int tabIndex) {
    setState(() {
      _selectedTab = tabIndex;
      final now = DateTime.now();
      if (_selectedMonth != now.month || _selectedYear != now.year) {
        _selectedMonth = now.month;
        _selectedYear = now.year;
        _onMonthChanged();
      }
      _selectedDate = now;
    });
  }

  bool _isSyncing = false;
  DateTime? _lastSyncTime;

  /// The ONE loading sign for a refresh (user, 2026-12-09: the screen showed
  /// two at once). Pull down, the Refresh button and the menu all show it.
  final GlobalKey<RefreshIndicatorState> _refreshKey = GlobalKey<RefreshIndicatorState>();

  void _showRefresh(BuildContext context) {
    if (_isSyncing) return;
    final indicator = _refreshKey.currentState;
    if (indicator != null) {
      unawaited(indicator.show()); // runs _syncLatestData through onRefresh
    } else {
      unawaited(_syncLatestData(context));
    }
  }

  /// A manual refresh (pull down / menu) reads again at most this often.
  static const Duration _syncCooldown = Duration(seconds: 20);

  /// Reads this student's month, fee payments and record from the cloud (user, 2026-12-05:
  /// parents saw old data with nothing to say so). [force]: a manual refresh, which reads
  /// even inside the read budget; otherwise (screen opened / app back on screen) each part
  /// reads only when its budget allows (MadrassaLocalStorage). The result shows in the
  /// "Last updated" line ([MadrassaCloudFreshness]).
  Future<void> _refreshFromCloud({required bool force}) async {
    final branch = _effectiveBranch;
    if (branch.isEmpty || widget.studentId.isEmpty || Firebase.apps.isEmpty) return;
    // No connection at all: say so at once instead of waiting for time-outs.
    if (!kIsWeb) {
      try {
        final links = await Connectivity().checkConnectivity();
        if (links.every((r) => r == ConnectivityResult.none)) {
          MadrassaCloudFreshness.recordProblem(branch, MadrassaCloudProblem.offline);
          return;
        }
      } catch (_) {}
    }
    // The open day and the next stay live (after midnight the date changes, so listen again).
    final now = DateTime.now();
    for (final d in [now, now.add(const Duration(days: 1))]) {
      MadrassaLocalStorage.listenToLogsRealtime(branch, DateFormat('yyyy-MM-dd').format(d));
    }
    const limit = Duration(seconds: 20);
    await Future.wait([
      MadrassaLocalStorage.downloadLogsForMonth(branch, _selectedYear, _selectedMonth, force: force)
          .timeout(limit, onTimeout: () => MadrassaCloudFreshness.recordProblem(branch, MadrassaCloudProblem.unreachable)),
      MadrassaLocalStorage.downloadFeePaymentsForStudent(branch, widget.studentId, force: force)
          .timeout(limit, onTimeout: () {}),
      MadrassaLocalStorage.refreshGuardianStudent(branch, widget.studentId, force: force)
          .timeout(limit, onTimeout: () {}),
      if (force) MadrassaLocalStorage.downloadHolidays(branch, force: true).timeout(limit, onTimeout: () {}),
      if (force) MadrassaLocalStorage.downloadConfig(branch).timeout(limit, onTimeout: () {}),
    ]);
    if (mounted) setState(() {}); // the fee card and the student record are read in build
  }

  Future<void> _syncLatestData(BuildContext context) async {
    if (_isSyncing) return;
    final now = DateTime.now();
    final urdu = context.isUrdu;
    if (_lastSyncTime != null && now.difference(_lastSyncTime!) < _syncCooldown) {
      final at = MadrassaCloudFreshness.lastSuccess(_effectiveBranch);
      if (mounted) {
        AppToast.showSnackBar(context,
          SnackBar(
            content: Text(MadrassaCloudFreshness.lastUpdatedLine(at, now: now, urdu: urdu),
                style: TextStyle(fontFamily: urdu ? 'Noori' : null)),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2),
          ),
        );
      }
      return;
    }
    _lastSyncTime = now;
    setState(() => _isSyncing = true);
    try {
      await _refreshFromCloud(force: true);
      // The guardian's own replies / leave requests still waiting on this phone go out too.
      await SyncService().triggerUpload().timeout(const Duration(seconds: 5), onTimeout: () {});
      if (mounted && context.mounted) {
        final problem = MadrassaCloudFreshness.problemFor(_effectiveBranch);
        final msg = MadrassaCloudFreshness.problemMessage(problem, urdu: urdu) ??
            (urdu ? 'تازہ معلومات آ گئیں' : 'Information updated');
        AppToast.showSnackBar(context,
          SnackBar(
            content: Row(
              children: [
                Icon(problem == MadrassaCloudProblem.none ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                    color: context.comfort.onBrand, size: 20),
                const SizedBox(width: 8),
                Expanded(child: Text(msg, style: TextStyle(fontFamily: urdu ? 'Noori' : null))),
              ],
            ),
            backgroundColor: problem == MadrassaCloudProblem.none ? context.comfort.brand : context.comfort.warning,
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: problem == MadrassaCloudProblem.none ? 2 : 5),
          ),
        );
      }
    } catch (_) {
    } finally {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back on screen (phones keep the app in memory for days): read what is due.
    if (state == AppLifecycleState.resumed && !_isSyncing) {
      unawaited(_refreshFromCloud(force: false));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  final Set<String> _dismissedCongratsMonths = {};

  /// Signed-in Firebase user, or null when Firebase is not set up (offline preview / tests).
  static User? get _fbUser => Firebase.apps.isEmpty ? null : FirebaseAuth.instance.currentUser;

  DateTime? get _studentJoinDate {
    final raw = studentData['joinDate'] ?? studentData['admissionDate'] ?? studentData['enrollmentDate'] ?? studentData['createdDate'] ?? studentData['createdAt'];
    if (raw == null) return null;
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) {
      return DateTime.tryParse(raw);
    }
    return null;
  }

  bool get isDarkMode => UserThemeService.isDarkMode();

  // Theme colours (GMWF / Nexus / Twilight, light or dark) for every card on this screen.
  Color get cardBg => context.comfort.surface;
  Color get surfaceBg => context.comfort.background;
  Color get textPrimary => context.comfort.textPrimary;
  Color get textMuted => context.comfort.textMuted;
  Color get borderColor => context.comfort.border;
  Color get dividerColor => context.comfort.border;

  bool _isCongratsDismissedForCurrentMonth() {
    try {
      final currentMonthKey = '${widget.studentId}_${_selectedYear}_$_selectedMonth';
      if (_dismissedCongratsMonths.contains(currentMonthKey)) return true;
      if (Hive.isBoxOpen('app_settings')) {
        final val = Hive.box('app_settings').get('madrassa_congrats_dismissed_$currentMonthKey');
        if (val == true) return true;
      }
    } catch (_) {}
    return false;
  }

  void _dismissCongratsForMonth() {
    final currentMonthKey = '${widget.studentId}_${_selectedYear}_$_selectedMonth';
    setState(() {
      _dismissedCongratsMonths.add(currentMonthKey);
    });
    try {
      if (Hive.isBoxOpen('app_settings')) {
        Hive.box('app_settings').put('madrassa_congrats_dismissed_$currentMonthKey', true);
      }
    } catch (_) {}
  }

  Map<String, dynamic>? _liveStudentData;
  Map<String, dynamic> get studentData => _liveStudentData ?? widget.studentData;

  String get _effectiveBranch {
    final normWidget = MadrassaLocalStorage.normalizeBranch(widget.branchId);
    if (normWidget.isNotEmpty && normWidget != 'all' && normWidget != 'global') {
      return normWidget;
    }
    final rawStd = (studentData['branchId'] ?? studentData['branch'] ?? '').toString().trim();
    final normStd = MadrassaLocalStorage.normalizeBranch(rawStd);
    if (normStd.isNotEmpty && normStd != 'all' && normStd != 'global') {
      return normStd;
    }
    return 'gujrat';
  }

  bool get isNazraStudent =>
      (studentData['isNazra'] == true) ||
      (studentData['program']?.toString().toLowerCase() == 'nazra') ||
      (studentData['class']?.toString().toLowerCase() == 'nazra') ||
      LocalStorageService.isMadrassaNazraOnly(_effectiveBranch);

  late Stream<List<Map<String, dynamic>>> _logsStream;
  late Stream<MadrassaConfig> _configStream;
  late Stream<List<Map<String, dynamic>>> _holidaysStream;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selectedYear = widget.year ?? now.year;
    _selectedMonth = widget.month ?? now.month;
    _selectedDate = now;
    WidgetsBinding.instance.addObserver(this);
    _initStreams();
  }

  /// This month's daily logs, re-read only when a log of THIS month changes, and once per
  /// burst (user, 2026-12-03: the portal froze for 1–3 s again and again). The shared
  /// `streamLogsForMonthCached` re-reads and deep-compares the whole month on EVERY change in
  /// the logs store (any branch, any day); opening the portal starts a month download that
  /// writes day after day, so that ran back to back and the screen stopped responding.
  /// Same data as before; only when it is re-read changes.
  Stream<List<Map<String, dynamic>>> _watchMonthLogs(String branch, int year, int month) {
    final monthTag = '__log__$year-${month.toString().padLeft(2, '0')}-';
    StreamSubscription<BoxEvent>? sub;
    Timer? wait;
    late final StreamController<List<Map<String, dynamic>>> ctrl;
    ctrl = StreamController<List<Map<String, dynamic>>>(
      onListen: () async {
        ctrl.add(MadrassaLocalStorage.getLogsForMonthCached(branch, year, month));
        final box = await LocalStorageService.ensureBoxOpen(MadrassaLocalStorage.logsBox);
        if (ctrl.isClosed) return;
        sub = box.watch().where((e) => e.key.toString().contains(monthTag)).listen((_) {
          wait?.cancel();
          wait = Timer(const Duration(milliseconds: 600), () {
            if (!ctrl.isClosed) ctrl.add(MadrassaLocalStorage.getLogsForMonthCached(branch, year, month));
          });
        });
      },
      onCancel: () async {
        wait?.cancel();
        await sub?.cancel();
        await ctrl.close();
      },
    );
    return ctrl.stream;
  }

  void _initStreams() {
    final effBranch = _effectiveBranch;
    _logsStream = _watchMonthLogs(effBranch, _selectedYear, _selectedMonth);
    _configStream = MadrassaLocalStorage.streamConfigCached(effBranch);
    _holidaysStream = MadrassaLocalStorage.streamHolidaysCached(effBranch);

    // Refresh current month daily logs from cloud in background so parent sees latest dates
    // (the read is skipped when this phone read the month recently — see the read budget
    // in MadrassaLocalStorage). Today and tomorrow are watched live (2 documents), so a
    // teacher's leave decision or reply check still shows at once.
    if (effBranch.isNotEmpty) {
      final now = DateTime.now();
      for (final d in [now, now.add(const Duration(days: 1))]) {
        MadrassaLocalStorage.listenToLogsRealtime(effBranch, DateFormat('yyyy-MM-dd').format(d));
      }
      final isCurrent = _selectedYear == now.year && _selectedMonth == now.month;
      final cached = MadrassaLocalStorage.getLogsForMonthCached(effBranch, _selectedYear, _selectedMonth);
      if (cached.isEmpty || isCurrent) {
        MadrassaLocalStorage.downloadLogsForMonth(effBranch, _selectedYear, _selectedMonth);
      }
      // Fee payments taken at the desk and the student's own record (both were never read
      // again on a guardian phone); each within its read budget.
      if (widget.studentId.isNotEmpty) {
        unawaited(Future.wait([
          MadrassaLocalStorage.downloadFeePaymentsForStudent(effBranch, widget.studentId),
          MadrassaLocalStorage.refreshGuardianStudent(effBranch, widget.studentId),
        ]).then((_) {
          if (mounted) setState(() {});
        }).catchError((_) {}));
      }
    }
  }

  @override
  void didUpdateWidget(covariant ParentReportCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.studentId != oldWidget.studentId) {
      _liveStudentData = null;
      _initStreams();
    } else if (widget.year != oldWidget.year || widget.month != oldWidget.month) {
      _selectedYear = widget.year ?? DateTime.now().year;
      _selectedMonth = widget.month ?? DateTime.now().month;
      _initStreams();
    } else if (widget.branchId != oldWidget.branchId) {
      _initStreams();
    }
  }

  // ── What a parent may send (user, 2026-12-08; rules in guardian_action_rules.dart) ──
  /// Replies saved from this screen since it opened (covers the moment before the
  /// saved entry is read back).
  final Set<String> _repliesSentHere = {};

  /// Actions being saved right now (double-tap guard).
  final Set<String> _busyActions = {};

  /// This child's stored entry of a day on this device (null when none).
  Map<String, dynamic>? _storedEntry(String dateKey) {
    try {
      final e = MadrassaLocalStorage.getDailyLogCached(_effectiveBranch, dateKey)?[widget.studentId];
      return e is Map ? Map<String, dynamic>.from(e) : null;
    } catch (_) {
      return null;
    }
  }

  /// Why a reply for [dateStr] cannot be sent now (null = it can): only today, only once.
  ReplyRefusal? _replyRefusal(String dateStr) {
    if (_repliesSentHere.contains(dateStr)) return ReplyRefusal.alreadySent;
    return GuardianActionRules.replyRefusal(dateStr, _storedEntry(dateStr), DateTime.now());
  }

  /// Tells the parent why the reply is refused. True when it was refused.
  bool _refuseReply(BuildContext context, String dateStr) {
    final r = _replyRefusal(dateStr);
    if (r == null) return false;
    if (context.mounted) {
      AppFeedback.showError(context, GuardianActionRules.replyRefusalText(r, urdu: context.isUrdu));
    }
    return true;
  }

  /// The small "replies only on the same day" line shown instead of the button.
  Widget _sameDayOnlyNote(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.lock_clock_rounded, size: 15, color: c.textMuted),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          GuardianActionRules.sameDayOnlyNote(urdu: urdu),
          style: TextStyle(fontSize: 12, color: c.textMuted, fontFamily: urdu ? 'Noori' : null),
        ),
      ),
    ]);
  }

  // ignore: unused_element
  /// The cloud copy of a guardian's reply / leave / PTM / rejoin request, written in the
  /// background (2026-12-11, user: "saving takes a lot of time for leave and reply"). The
  /// save is already complete before this runs: on this device, in the upload queue, and
  /// started as a background upload (saveLogRecordLocal / enqueueSync). The screen used to
  /// wait for this extra copy — the sign-in check (no time limit) and up to 8 s more — so
  /// with a slow line or the daily cloud limit used up every tap took that long.
  void _cloudCopyInBackground(Future<void> Function() write) {
    if (Firebase.apps.isEmpty) return;
    unawaited(() async {
      try {
        if (FirebaseAuth.instance.currentUser == null) {
          await FirebaseSessionGuard.ensureSession(reason: 'direct_write')
              .timeout(const Duration(seconds: 20));
        }
        await write();
      } catch (e, st) {
        logQuiet(e, st, 'parent_report_card#bgcopy');
      }
    }());
  }

  Future<void> _submitParentReply(BuildContext context, String branchId, String dateStr, String studentId) async {
    final effBranch = _effectiveBranch;
    if (_refuseReply(context, dateStr)) return;
    if (!_busyActions.add('reply:$dateStr')) return;
    _repliesSentHere.add(dateStr);
    try {
      await MadrassaLocalStorage.saveLogRecordLocal(
        branchId: effBranch,
        dateKey: dateStr,
        logData: {
          studentId: {
            'parentReplied': true,
            'parentRepliedRequested': true,
            'timestamp': DateTime.now().toIso8601String(),
          }
        },
        editorName: 'Parent/Guardian',
        editorRole: 'guardian',
      ).timeout(const Duration(seconds: 6), onTimeout: () {});

      _cloudCopyInBackground(() async {
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(effBranch)
            .collection('madrassa_daily_logs')
            .doc(dateStr)
            .set({
          studentId: {
            'parentReplied': true,
            'parentRepliedRequested': true,
            'timestamp': FieldValue.serverTimestamp(),
          }
        }, SetOptions(merge: true))
            .timeout(const Duration(seconds: 8))
            .catchError((err) {
          debugPrint('[ParentReportCard] Direct Firestore reply update note: $err');
        });
});

      if (mounted) {
        setState(() {});
      }

      if (context.mounted) {
        AppFeedback.showSuccess(
          context,
          context.isUrdu 
              ? 'جواب کامیابی کے ساتھ درج کر دیا گیا ہے۔' 
              : 'Reply submitted successfully.',
          subtitle: 'Saved locally • Syncing to cloud',
        );
      }
    } catch (e) {
      _repliesSentHere.remove(dateStr);
      if (context.mounted) {
        AppFeedback.showError(context, 'Error: $e');
      }
    } finally {
      _busyActions.remove('reply:$dateStr');
    }
  }

  Future<void> _showLeaveReasonDialog(BuildContext context, String branchId, String initialDateStr, String studentId) async {
    final TextEditingController reasonController = TextEditingController();
    String? reasonError;

    DateTime startDate = DateTime.tryParse(initialDateStr) ?? DateTime.now();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (startDate.isBefore(today)) startDate = today;
    DateTime endDate = startDate;

    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          final daysCount = endDate.difference(startDate).inDays + 1;
          final startFormatted = DateFormat('dd-MM-yyyy').format(startDate);
          final endFormatted = DateFormat('dd-MM-yyyy').format(endDate);
          final dateRangeLabel = daysCount == 1 ? startFormatted : '$startFormatted → $endFormatted ($daysCount days)';
          // Exactly which day(s) this request is for, with the day name (user, 2026-12-08),
          // and the days that already have a request / are already marked present.
          final leaveForText = GuardianActionRules.leaveForLabel(startDate, endDate, urdu: context.isUrdu);
          final leavePlan = GuardianActionRules.planLeaveDays(
              startDate, endDate, (d) => _storedEntry(GuardianActionRules.dateKey(d)));

          return _urduSafe(GmwfDialog(
            icon: GIcons.event,
            title: context.t('Request Leave'),
            maxWidth: 440,
            onClose: () {
              if (!isSaving) Navigator.pop(ctx);
            },
            body: SizedBox(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: context.comfort.brand.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.event_available_rounded, size: 18, color: context.comfort.brand),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          leaveForText,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: context.comfort.textPrimary,
                            fontFamily: context.isUrdu ? 'Noori' : null,
                          ),
                        ),
                      ),
                    ]),
                  ),
                  for (final b in leavePlan.blocked.entries.take(4))
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(Icons.info_outline_rounded, size: 15, color: context.comfort.warning),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            GuardianActionRules.leaveBlockText(b.value, b.key, urdu: context.isUrdu),
                            style: TextStyle(fontSize: 12, color: context.comfort.textSecondary, fontFamily: context.isUrdu ? 'Noori' : null),
                          ),
                        ),
                      ]),
                    ),
                  if (leavePlan.blocked.length > 4)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        context.isUrdu
                            ? 'مزید ${leavePlan.blocked.length - 4} دن پہلے سے درج ہیں۔'
                            : '${leavePlan.blocked.length - 4} more day(s) are already recorded.',
                        style: TextStyle(fontSize: 12, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                      ),
                    ),
                  const SizedBox(height: 14),
                  // Select Dates Label
                  Text(
                    context.isUrdu ? 'رخصت کی تاریخ منتخب کریں' : 'Select Date(s)',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.textPrimary, fontFamily: context.isUrdu ? 'Noori' : null),
                  ),
                  const SizedBox(height: 6),

                  // Date Selector Box
                  InkWell(
                    onTap: isSaving
                        ? null
                        : () async {
                            final pickedRange = await showGmwfDateRangePicker(
                              context: context,
                              initialDateRange: DateTimeRange(start: startDate, end: endDate),
                              firstDate: today,
                              lastDate: today.add(const Duration(days: 365)),
                              builder: (context, child) {
                                return Theme(
                                  data: Theme.of(context).copyWith(
                                    colorScheme: ColorScheme.light(
                                      primary: context.comfort.brand,
                                      onPrimary: context.comfort.onBrand,
                                      surface: context.comfort.surface,
                                      onSurface: context.comfort.textPrimary,
                                    ),
                                  ),
                                  child: child!,
                                );
                              },
                            );
                            if (pickedRange != null) {
                              setDs(() {
                                startDate = pickedRange.start;
                                endDate = pickedRange.end;
                              });
                            }
                          },
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: context.comfort.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.comfort.brand, width: 1.5),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.calendar_month_rounded, color: context.comfort.brand, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  dateRangeLabel,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: context.comfort.brand),
                                ),
                                Text(
                                  context.isUrdu ? 'تاریخ تبدیل کرنے کے لیے ٹیپ کریں' : 'Tap to change date or select multiple dates',
                                  style: TextStyle(fontSize: 10.5, color: context.comfort.textMuted),
                                ),
                              ],
                            ),
                          ),
                          Icon(Icons.arrow_forward_ios_rounded, size: 14, color: context.comfort.textMuted),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Reason for Leave (MANDATORY)
                  RichText(
                    text: TextSpan(
                      children: [
                        TextSpan(
                          text: context.t('Leave Reason'),
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.textPrimary, fontFamily: context.isUrdu ? 'Noori' : null),
                        ),
                        TextSpan(
                          text: ' * (Required)',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: context.comfort.danger),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: reasonController,
                    maxLines: 3,
                    enabled: !isSaving,
                    style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                    decoration: InputDecoration(
                      hintText: context.isUrdu ? 'رخصت کی وجہ درج کریں (لازمی)' : 'Enter reason for leave (Mandatory)...',
                      hintStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null, fontSize: 12.5),
                      errorText: reasonError != null ? context.t(reasonError!) : null,
                      errorStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: reasonError != null ? context.comfort.danger : context.comfort.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: context.comfort.info, width: 2),
                      ),
                    ),
                    onChanged: (v) {
                      if (reasonError != null) setDs(() => reasonError = null);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.t('Submit'),
                icon: GIcons.send,
                busy: isSaving,
                onPressed: isSaving
                    ? null
                    : () async {
                        final reasonText = reasonController.text.trim();
                        if (reasonText.isEmpty) {
                          setDs(() => reasonError = 'Leave reason is required');
                          return;
                        }

                        if (isSaving) return;
                        // One request per child per day: days that already have a pending /
                        // approved request (or a present mark) are left alone. Read again at
                        // the moment of saving.
                        final urduNow = context.isUrdu;
                        final plan = GuardianActionRules.planLeaveDays(
                            startDate, endDate, (d) => _storedEntry(GuardianActionRules.dateKey(d)));
                        if (plan.send.isEmpty) {
                          final first = plan.blocked.entries.first;
                          AppFeedback.showError(
                              context, GuardianActionRules.leaveBlockText(first.value, first.key, urdu: urduNow));
                          return;
                        }
                        final leaveKey = 'leave:${GuardianActionRules.dateKey(startDate)}:${GuardianActionRules.dateKey(endDate)}';
                        if (!_busyActions.add(leaveKey)) return;

                        setDs(() => isSaving = true);
                        try {
                          final effBranch = _effectiveBranch;
                          final batch = FirebaseFirestore.instance.batch();

                          final requestedAt = DateTime.now().toUtc().toIso8601String();
                          for (final curr in plan.send) {
                            final dStr = DateFormat('yyyy-MM-dd').format(curr);

                            // Save to local storage & enqueue sync
                            await MadrassaLocalStorage.saveLogRecordLocal(
                              branchId: effBranch,
                              dateKey: dStr,
                              logData: {
                                studentId: {
                                  'attendance': 'leave_requested',
                                  'isParentRequested': true,
                                  'leaveReason': reasonText,
                                  'leaveStatus': 'pending',
                                  'timestamp': requestedAt,
                                  // When it was asked: a teacher's later decision is never
                                  // undone by this copy arriving late, and a genuinely new
                                  // request after a denial has a newer timestamp.
                                  'leaveRequestedAt': requestedAt,
                                  'leaveDecidedAt': null,
                                  'leaveDecidedFor': null,
                                }
                              },
                              editorName: 'Parent/Guardian',
                              editorRole: 'guardian',
                            ).timeout(const Duration(seconds: 6), onTimeout: () {});

                            final docRef = FirebaseFirestore.instance
                                .collection('branches')
                                .doc(effBranch)
                                .collection('madrassa_daily_logs')
                                .doc(dStr);

                            batch.set(
                              docRef,
                              {
                                studentId: {
                                  'attendance': 'leave_requested',
                                  'isParentRequested': true,
                                  'leaveReason': reasonText,
                                  'leaveStatus': 'pending',
                                  'timestamp': FieldValue.serverTimestamp(),
                                  'leaveRequestedAt': requestedAt,
                                  'leaveDecidedAt': null,
                                  'leaveDecidedFor': null,
                                  'lastEditedBy': 'Parent/Guardian',
                                  'lastEditedAt': requestedAt,
                                }
                              },
                              SetOptions(merge: true),
                            );
                          }

                          _cloudCopyInBackground(() async {
                            await batch
                                .commit()
                                .timeout(const Duration(seconds: 8))
                                .catchError((err) {
                              debugPrint('[ParentReportCard] Direct Firestore leave batch note: $err');
                            });
});

                          if (mounted) {
                            setState(() {});
                          }

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                            final skipped = plan.blocked.length;
                            AppFeedback.showSuccess(
                              context,
                              GuardianActionRules.leaveSentText(plan.send, urdu: urduNow),
                              subtitle: skipped == 0
                                  ? (urduNow ? 'محفوظ ہو گئی • استاد کی منظوری باقی ہے' : 'Saved • Waiting for the teacher')
                                  : (urduNow
                                      ? '$skipped دن چھوڑ دیے گئے (پہلے سے درج تھے)'
                                      : '$skipped day(s) left out (already recorded)'),
                            );
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            setDs(() => isSaving = false);
                            AppFeedback.showError(context, 'Error submitting leave request: $e');
                          }
                        } finally {
                          _busyActions.remove(leaveKey);
                        }
                      },
              ),
            ],
          ));
        },
      ),
    );
  }

  Future<void> _showRejoinDialog(BuildContext context) async {
    final reasonCtrl = TextEditingController();
    String? reasonError;
    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: GIcons.student,
            title: context.t('Request Rejoining'),
            maxWidth: 440,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.t('Please specify the reason/notes for requesting to rejoin the Madrassa.'),
                  style: TextStyle(fontSize: 13, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                ),
                const SizedBox(height: 16),
                RichText(
                  text: TextSpan(
                    children: [
                      TextSpan(
                        text: context.t('Rejoining Reason'),
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.textPrimary, fontFamily: context.isUrdu ? 'Noori' : null),
                      ),
                      TextSpan(
                        text: ' *',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.danger),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 3,
                  style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                  decoration: InputDecoration(
                    hintText: context.t('e.g. Relocating back, student wants to resume.'),
                    hintStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                    errorText: reasonError != null ? context.t(reasonError!) : null,
                    errorStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: reasonError != null ? context.comfort.danger : context.comfort.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: context.comfort.info, width: 2),
                    ),
                  ),
                  onChanged: (v) {
                    if (reasonError != null) setDs(() => reasonError = null);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.t('Submit Request'),
                icon: GIcons.send,
                busy: isSaving,
                onPressed: isSaving ? null : () async {
                  if (reasonCtrl.text.trim().isEmpty) {
                    setDs(() => reasonError = 'Rejoining reason is required');
                    return;
                  }

                  final effBranch = _effectiveBranch;
                  // 1. Update student cache locally
                  final cached = MadrassaLocalStorage.getStudentCached(effBranch, widget.studentId) ?? {};
                  // One request at a time and no double tap (user, 2026-12-08).
                  if (isSaving) return;
                  if (GuardianActionRules.rejoinPending(cached)) {
                    final msg = GuardianActionRules.rejoinPendingText(urdu: context.isUrdu);
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (this.context.mounted) AppFeedback.showError(this.context, msg);
                    return;
                  }
                  if (!_busyActions.add('rejoin')) return;
                  setDs(() => isSaving = true);
                  try {
                  cached['rejoinRequestStatus'] = 'pending';
                  cached['rejoinRequestReason'] = reasonCtrl.text.trim();
                  cached['rejoinRequestDate'] = DateTime.now().toIso8601String();
                  await MadrassaLocalStorage.cacheStudent(effBranch, widget.studentId, cached);

                  // 2. Enqueue sync
                  await LocalStorageService.enqueueSync({
                    'type': 'save_madrassa_student',
                    'branchId': effBranch,
                    'studentId': widget.studentId,
                    'data': cached,
                  });
                  unawaited(SyncService().triggerUpload(urgent: true));

                  // 3. Direct Firestore update with session ensure
                  _cloudCopyInBackground(() async {
                    await FirebaseFirestore.instance
                        .collection('branches')
                        .doc(effBranch)
                        .collection('madrassa_students')
                        .doc(widget.studentId)
                        .set({
                      'rejoinRequestStatus': 'pending',
                      'rejoinRequestReason': reasonCtrl.text.trim(),
                      'rejoinRequestDate': FieldValue.serverTimestamp(),
                    }, SetOptions(merge: true))
                        .timeout(const Duration(seconds: 8))
                        .catchError((err) {
                      debugPrint('[ParentReportCard] Rejoin update note: $err');
                    });
});

                  if (mounted) setState(() {});
                  if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    if (ctx.mounted) {
                      setDs(() => isSaving = false);
                      AppFeedback.showError(context, 'Error: $e');
                    }
                  } finally {
                    _busyActions.remove('rejoin');
                  }
                },
              ),
            ],
          ));
        },
      ),
    );
  }

  Future<void> _showUnarchiveDialog(BuildContext context) async {
    final reasonCtrl = TextEditingController();
    String? reasonError;
    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: GIcons.history,
            tone: context.comfort.warning,
            title: context.t('Request Unarchive'),
            maxWidth: 440,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.isUrdu
                      ? 'براہ کرم طالب علم کو دوبارہ فعال کرنے کی وجہ درج کریں۔ اس درخواست کو استاد کی منظوری درکار ہوگی۔'
                      : 'Please specify the reason for requesting to unarchive this student. This request requires teacher approval.',
                  style: TextStyle(fontSize: 13, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                ),
                const SizedBox(height: 16),
                RichText(
                  text: TextSpan(
                    children: [
                      TextSpan(
                        text: context.isUrdu ? 'وجہ' : 'Reason',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.textPrimary, fontFamily: context.isUrdu ? 'Noori' : null),
                      ),
                      TextSpan(
                        text: ' *',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: context.comfort.danger),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: reasonCtrl,
                  maxLines: 3,
                  style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                  decoration: InputDecoration(
                    hintText: context.isUrdu ? 'مثال: طالب علم دوبارہ حاضری دینا چاہتا ہے۔' : 'e.g. Student wants to resume attendance.',
                    hintStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                    errorText: reasonError != null ? context.t(reasonError!) : null,
                    errorStyle: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: reasonError != null ? context.comfort.danger : context.comfort.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: context.comfort.info, width: 2),
                    ),
                  ),
                  onChanged: (v) {
                    if (reasonError != null) setDs(() => reasonError = null);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.t('Submit Request'),
                icon: GIcons.send,
                busy: isSaving,
                onPressed: isSaving ? null : () async {
                  if (reasonCtrl.text.trim().isEmpty) {
                    setDs(() => reasonError = 'Reason is required');
                    return;
                  }

                  final effBranch = _effectiveBranch;
                  // 1. Update student cache locally
                  final cached = MadrassaLocalStorage.getStudentCached(effBranch, widget.studentId) ?? {};
                  // One request at a time and no double tap (user, 2026-12-08).
                  if (isSaving) return;
                  if (GuardianActionRules.rejoinPending(cached)) {
                    final msg = GuardianActionRules.rejoinPendingText(urdu: context.isUrdu);
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (this.context.mounted) AppFeedback.showError(this.context, msg);
                    return;
                  }
                  if (!_busyActions.add('rejoin')) return;
                  setDs(() => isSaving = true);
                  try {
                  cached['rejoinRequestStatus'] = 'pending';
                  cached['rejoinRequestReason'] = reasonCtrl.text.trim();
                  cached['rejoinRequestDate'] = DateTime.now().toIso8601String();
                  await MadrassaLocalStorage.cacheStudent(effBranch, widget.studentId, cached);

                  // 2. Enqueue sync
                  await LocalStorageService.enqueueSync({
                    'type': 'save_madrassa_student',
                    'branchId': effBranch,
                    'studentId': widget.studentId,
                    'data': cached,
                  });
                  unawaited(SyncService().triggerUpload(urgent: true));

                  // 3. Direct Firestore update with session ensure
                  _cloudCopyInBackground(() async {
                    await FirebaseFirestore.instance
                        .collection('branches')
                        .doc(effBranch)
                        .collection('madrassa_students')
                        .doc(widget.studentId)
                        .set({
                      'rejoinRequestStatus': 'pending',
                      'rejoinRequestReason': reasonCtrl.text.trim(),
                      'rejoinRequestDate': FieldValue.serverTimestamp(),
                    }, SetOptions(merge: true))
                        .timeout(const Duration(seconds: 8))
                        .catchError((err) {
                      debugPrint('[ParentReportCard] Rejoin update note: $err');
                    });
});

                  if (mounted) setState(() {});
                  if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    if (ctx.mounted) {
                      setDs(() => isSaving = false);
                      AppFeedback.showError(context, 'Error: $e');
                    }
                  } finally {
                    _busyActions.remove('rejoin');
                  }
                },
              ),
            ],
          ));
        },
      ),
    );
  }


Future<void> _showChangePasswordDialog(BuildContext context) async {
    final oldPwCtrl = TextEditingController();
    final newPwCtrl = TextEditingController();
    final confirmPwCtrl = TextEditingController();
    
    String? oldPwError;
    String? newPwError;
    String? confirmPwError;
    bool isSaving = false;
    final successColor = context.comfort.success;
    final dangerColor = context.comfort.danger;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: GIcons.lock,
            title: context.t('Change Password'),
            maxWidth: 440,
            onClose: () {
              if (!isSaving) Navigator.pop(ctx);
            },
            body: SizedBox(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PasswordField(
                    controller: oldPwCtrl,
                    label: context.t('Old Password'),
                    icon: Icons.lock_open_rounded,
                    isRequired: true,
                    errorText: oldPwError,
                    onChanged: (v) {
                      if (oldPwError != null) setDs(() => oldPwError = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  PasswordField(
                    controller: newPwCtrl,
                    label: context.t('New Password'),
                    icon: Icons.lock_outline_rounded,
                    isRequired: true,
                    errorText: newPwError,
                    onChanged: (v) {
                      if (newPwError != null) setDs(() => newPwError = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  PasswordField(
                    controller: confirmPwCtrl,
                    label: context.t('Confirm Password'),
                    icon: Icons.lock_outline_rounded,
                    isRequired: true,
                    errorText: confirmPwError,
                    onChanged: (v) {
                      if (confirmPwError != null) setDs(() => confirmPwError = null);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(
                  context.t('Cancel'),
                  style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                ),
              ),
              GmwfPrimaryButton(
                label: context.t('Confirm'),
                busy: isSaving,
                onPressed: isSaving
                    ? null
                    : () async {
                        final navigator = Navigator.of(ctx);
                        final successMsg = context.t('Password changed successfully!');
                        final incorrectPwMsg = context.t('Incorrect old password');
                        final failedMsg = context.t('Failed to change password');

                        bool isValid = true;
                        if (oldPwCtrl.text.trim().isEmpty) {
                          oldPwError = context.t('Old password is required');
                          isValid = false;
                        }
                        if (newPwCtrl.text.trim().isEmpty) {
                          newPwError = context.t('New password is required');
                          isValid = false;
                        } else if (newPwCtrl.text.trim().length < 6) {
                          newPwError = context.t('Password must be at least 6 characters');
                          isValid = false;
                        }
                        if (confirmPwCtrl.text.trim().isEmpty) {
                          confirmPwError = context.t('Confirm password is required');
                          isValid = false;
                        } else if (newPwCtrl.text.trim() != confirmPwCtrl.text.trim()) {
                          confirmPwError = context.t('Passwords do not match');
                          isValid = false;
                        }

                        if (!isValid) {
                          setDs(() {});
                          return;
                        }

                        setDs(() => isSaving = true);
                        try {
                          final currentUser = FirebaseAuth.instance.currentUser;
                          if (currentUser == null) {
                            throw Exception(context.t('No active login session found'));
                          }
                          final email = currentUser.email;
                          if (email == null || email.isEmpty) {
                            throw Exception(context.t('User email is not set'));
                          }

                          // Re-authenticate
                          final cred = EmailAuthProvider.credential(
                            email: email,
                            password: oldPwCtrl.text.trim(),
                          );
                          await currentUser.reauthenticateWithCredential(cred).timeout(const Duration(seconds: 5));

                          // Update Auth Password
                          await currentUser.updatePassword(newPwCtrl.text.trim()).timeout(const Duration(seconds: 5));

                          // Update offline auth cache password
                          await OfflineAuthService.updateCachedPassword(
                            newPwCtrl.text.trim(),
                            usernameOrEmail: email,
                          );

                          // Update Firestore documents copy in background with timeout
                          final uid = currentUser.uid;
                          final updates = {
                            'password': newPwCtrl.text.trim(),
                            'passwordHash': LocalStorageService.hashPassword(newPwCtrl.text.trim()),
                            'lastUpdatedAt': FieldValue.serverTimestamp(),
                          };
                          unawaited(
                            FirebaseFirestore.instance.collection('users').doc(uid).set(updates, SetOptions(merge: true))
                                .timeout(const Duration(seconds: 4))
                                .catchError((_) {})
                          );
                          unawaited(
                            FirebaseFirestore.instance
                                .collection('branches')
                                .doc(widget.branchId)
                                .collection('users')
                                .doc(uid)
                                .set(updates, SetOptions(merge: true))
                                .timeout(const Duration(seconds: 4))
                                .catchError((_) {})
                          );

                          if (ctx.mounted) {
                            navigator.pop();
                            AppToast.fromSnackBar(
                              SnackBar(
                                content: Text(successMsg),
                                backgroundColor: successColor,
                              ),
                            );
                          }
                        } on FirebaseAuthException catch (e) {
                          setDs(() => isSaving = false);
                          if (e.code == 'wrong-password') {
                            oldPwError = incorrectPwMsg;
                          } else {
                            AppToast.fromSnackBar(
                              SnackBar(
                                content: Text(e.message ?? failedMsg),
                                backgroundColor: dangerColor,
                              ),
                            );
                          }
                          setDs(() {});
                        } catch (e) {
                          setDs(() => isSaving = false);
                          AppToast.fromSnackBar(
                            SnackBar(
                              content: Text('Error: $e'),
                              backgroundColor: dangerColor,
                            ),
                          );
                        }
                      },
              ),
            ],
          ));
        },
      ),
    );
  }

  Future<void> _showSendReplyDialog(BuildContext context, String dateStr) async {
    // Only today's entry, and only once (user, 2026-12-08).
    if (_refuseReply(context, dateStr)) return;
    final replyCtrl = TextEditingController();
    bool isSaving = false;
    final replyDay = GuardianActionRules.parseDateKey(dateStr) ?? DateTime.now();

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: Icons.reply_rounded,
            title: context.isUrdu ? 'استاد کو جواب بھیجیں' : 'Reply to Teacher',
            maxWidth: 440,
            onClose: () {
              if (!isSaving) Navigator.pop(ctx);
            },
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.isUrdu
                      ? '${GuardianActionRules.leaveDayLabel(replyDay, urdu: true)} کا جواب (ایک دن میں ایک ہی جواب):'
                      : 'Reply for ${GuardianActionRules.leaveDayLabel(replyDay, urdu: false)} (one reply per day):',
                  style: TextStyle(fontSize: 12, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: replyCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    hintText: context.isUrdu ? 'اپنا پیغام یہاں درج کریں...' : 'Enter your reply message here...',
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.isUrdu ? 'بھیجیں' : 'Send Reply',
                icon: GIcons.send,
                busy: isSaving,
                onPressed: isSaving
                    ? null
                    : () async {
                        final text = replyCtrl.text.trim();
                        if (text.isEmpty) return;
                        if (isSaving) return;
                        // Checked again at the moment of saving: the day may have changed
                        // (dialog left open past midnight) or a reply may have arrived.
                        if (_refuseReply(context, dateStr)) {
                          if (ctx.mounted) Navigator.pop(ctx);
                          return;
                        }
                        if (!_busyActions.add('reply:$dateStr')) return;
                        setDs(() => isSaving = true);
                        _repliesSentHere.add(dateStr);
                        try {
                          final effBranch = _effectiveBranch;
                          final replyData = {
                            widget.studentId: {
                              'parentReplied': true,
                              'parentRepliedRequested': true,
                              'parentReplyText': text,
                              'parentReplyMessage': text,
                              'parentReplyTime': DateTime.now().toIso8601String(),
                            }
                          };

                          // 1. Immediately save to Local Hive & broadcast/enqueue sync
                          await MadrassaLocalStorage.saveLogRecordLocal(
                            branchId: effBranch,
                            dateKey: dateStr,
                            logData: replyData,
                            editorName: 'Parent/Guardian',
                            editorRole: 'guardian',
                          ).timeout(const Duration(seconds: 6), onTimeout: () {
                            debugPrint('[ParentReportCard] Local log save timeout note');
                          });

                          // 2. Direct Firestore update for cloud instant reflection
                          _cloudCopyInBackground(() async {
                            await FirebaseFirestore.instance
                                .collection('branches')
                                .doc(effBranch)
                                .collection('madrassa_daily_logs')
                                .doc(dateStr)
                                .set({
                              widget.studentId: {
                                'parentReplied': true,
                                'parentRepliedRequested': true,
                                'parentReplyText': text,
                                'parentReplyMessage': text,
                                'parentReplyTime': FieldValue.serverTimestamp(),
                              }
                            }, SetOptions(merge: true))
                                .timeout(const Duration(seconds: 8))
                                .catchError((err) {
                              debugPrint('[ParentReportCard] Direct Firestore reply update note: $err');
                            });
});

                          if (mounted) {
                            setState(() {});
                          }

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                            AppFeedback.showSuccess(
                              context,
                              context.isUrdu ? 'جواب کامیابی سے بھیج دیا گیا!' : 'Reply sent successfully!',
                              subtitle: 'Saved locally • Syncing to cloud',
                            );
                          }
                        } catch (e) {
                          _repliesSentHere.remove(dateStr);
                          setDs(() => isSaving = false);
                          if (ctx.mounted) {
                            AppFeedback.showError(context, 'Error: $e');
                          }
                        } finally {
                          _busyActions.remove('reply:$dateStr');
                        }
                      },
              ),
            ],
          ));
        },
      ),
    );
  }

  Widget _buildParentReplyStatusRow(BuildContext context, String dateStr, Map<String, dynamic>? statusData,
      {bool withButton = true}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final hasReplied = statusData?['parentReplied'] == true;
    final replyText = statusData?['parentReplyText']?.toString() ?? statusData?['parentReplyMessage']?.toString();
    final tone = hasReplied ? c.success : c.warning;

    // Only today's entry can be answered, and only once (user, 2026-12-08). Home shows the
    // Reply tile on the Today card, so this row is status only there ([withButton] false);
    // the Attendance page keeps one Reply tile here, in the same look as Home.
    final canReplyHere = withButton &&
        widget.isParentView &&
        !hasReplied &&
        (studentData['status']?.toString() ?? 'active') == 'active' &&
        _replyRefusal(dateStr) == null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            _tonePill(
              hasReplied ? (urdu ? 'جواب بھیج دیا گیا' : 'Reply sent') : (urdu ? 'ابھی جواب نہیں دیا' : 'Not replied yet'),
              tone,
              icon: hasReplied ? Icons.check_circle_rounded : Icons.pending_actions_rounded,
            ),
            if (withButton && widget.isParentView && !hasReplied && _replyRefusal(dateStr) == ReplyRefusal.notToday)
              _sameDayOnlyNote(context),
          ],
        ),
        if (canReplyHere) ...[
          const SizedBox(height: 10),
          GuardianActionTile(
            urdu: urdu,
            action: GuardianAction(
              icon: Icons.chat_rounded,
              tone: c.brand,
              title: urdu ? 'استاد کو جواب دیں' : 'Reply to the teacher',
              subtitle: urdu
                  ? 'استاد نے آج کا پیغام بھیجا ہے، اسے پڑھ کر جواب دیں۔'
                  : 'The teacher sent today\'s message. Read it and answer.',
              onTap: () => _showSendReplyDialog(context, dateStr),
            ),
          ),
        ],
        if (hasReplied && replyText != null && replyText.isNotEmpty) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.surfaceSunken,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '"$replyText"',
              style: TextStyle(fontSize: 12.5, fontStyle: FontStyle.italic, color: c.textSecondary, fontFamily: urdu ? 'Noori' : null, fontFamilyFallback: const ['Noori']),
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _showEditGuardianInfoDialog(BuildContext context) async {
    final currentUser = FirebaseAuth.instance.currentUser;
    final nameCtrl = TextEditingController(text: studentData['guardianName']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: studentData['contactPhone']?.toString() ?? '');
    final cnicCtrl = TextEditingController(text: studentData['guardianCnic']?.toString() ?? '');
    final emailCtrl = TextEditingController(text: currentUser?.email ?? studentData['guardianEmail']?.toString() ?? '');
    final newPwCtrl = TextEditingController();
    final currentPwCtrl = TextEditingController();

    String? currentPwError;
    String? newPwError;
    String? emailError;
    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: GIcons.edit,
            title: context.t('Edit Account Details'),
            maxWidth: 440,
            onClose: () {
              if (!isSaving) Navigator.pop(ctx);
            },
            body: SizedBox(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.t('Update your account, contact, and security details below:'),
                    style: TextStyle(fontSize: 12, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: context.t('Guardian Name'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      prefixIcon: const Icon(Icons.person_outline),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: phoneCtrl,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: context.t('Phone Number / Username'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      prefixIcon: const Icon(Icons.phone_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: cnicCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: context.t('Guardian CNIC'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      prefixIcon: const Icon(Icons.credit_card_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: context.t('Email / Username'),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      prefixIcon: const Icon(Icons.email_outlined),
                      errorText: emailError,
                    ),
                    onChanged: (v) {
                      if (emailError != null) setDs(() => emailError = null);
                    },
                  ),
                  const SizedBox(height: 12),
                  PasswordField(
                    controller: newPwCtrl,
                    label: context.t('New Password (Optional)'),
                    icon: Icons.lock_outline_rounded,
                    isRequired: false,
                    errorText: newPwError,
                    onChanged: (v) {
                      if (newPwError != null) setDs(() => newPwError = null);
                    },
                  ),
                  const SizedBox(height: 16),
                  const Divider(),
                  const SizedBox(height: 8),
                  PasswordField(
                    controller: currentPwCtrl,
                    label: context.t('Current Password (Required)'),
                    icon: Icons.lock_open_rounded,
                    isRequired: true,
                    errorText: currentPwError,
                    onChanged: (v) {
                      if (currentPwError != null) setDs(() => currentPwError = null);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.t('Save Changes'),
                icon: GIcons.save,
                busy: isSaving,
                onPressed: isSaving
                    ? null
                    : () async {
                        final currentPw = currentPwCtrl.text.trim();
                        if (currentPw.isEmpty) {
                          setDs(() => currentPwError = context.t('Current password is required to save changes'));
                          return;
                        }

                        if (newPwCtrl.text.trim().isNotEmpty && newPwCtrl.text.trim().length < 6) {
                          setDs(() => newPwError = context.t('Password must be at least 6 characters'));
                          return;
                        }

                        setDs(() => isSaving = true);
                        try {
                          final user = FirebaseAuth.instance.currentUser;
                          final oldEmail = user?.email ?? '';
                          final newEmail = emailCtrl.text.trim();
                          final newPw = newPwCtrl.text.trim();

                          if (user != null && oldEmail.isNotEmpty) {
                            // Re-authenticate with current password
                            final cred = EmailAuthProvider.credential(
                              email: oldEmail,
                              password: currentPw,
                            );
                            await user.reauthenticateWithCredential(cred);

                            // Update Email if changed
                            if (newEmail.isNotEmpty && newEmail != oldEmail) {
                              await user.verifyBeforeUpdateEmail(newEmail);
                            }

                            // Update Display Name
                            if (nameCtrl.text.trim().isNotEmpty) {
                              await user.updateDisplayName(nameCtrl.text.trim());
                            }

                            // Update Password if provided
                            if (newPw.isNotEmpty) {
                              await user.updatePassword(newPw);
                              await OfflineAuthService.updateCachedPassword(
                                newPw,
                                usernameOrEmail: newEmail.isNotEmpty ? newEmail : oldEmail,
                              );
                            }
                          }

                          final studentUpdates = <String, dynamic>{
                            'guardianName': nameCtrl.text.trim(),
                            'contactPhone': phoneCtrl.text.trim(),
                            'guardianCnic': cnicCtrl.text.trim(),
                            if (newEmail.isNotEmpty) 'guardianEmail': newEmail,
                            'lastUpdatedAt': FieldValue.serverTimestamp(),
                          };

                          // Update student in local cache and enqueue sync
                          final cached = MadrassaLocalStorage.getStudentCached(widget.branchId, widget.studentId) ?? {};
                          cached.addAll(studentUpdates);
                          await MadrassaLocalStorage.cacheStudent(widget.branchId, widget.studentId, cached);
                          await LocalStorageService.enqueueSync({
                            'type': 'save_madrassa_student',
                            'branchId': widget.branchId,
                            'studentId': widget.studentId,
                            'data': cached,
                          });
                          unawaited(SyncService().triggerUpload());

                          unawaited(
                            FirebaseFirestore.instance
                                .collection('branches')
                                .doc(widget.branchId)
                                .collection('madrassa_students')
                                .doc(widget.studentId)
                                .update(studentUpdates)
                                .timeout(const Duration(seconds: 4))
                                .catchError((_) {})
                          );

                          // Also update user document if authenticated
                          if (user != null) {
                            final userUpdates = <String, dynamic>{
                              'name': nameCtrl.text.trim(),
                              'phone': phoneCtrl.text.trim(),
                              'cnic': cnicCtrl.text.trim(),
                              if (newEmail.isNotEmpty) 'email': newEmail,
                              if (newPw.isNotEmpty) 'password': newPw,
                              if (newPw.isNotEmpty) 'passwordHash': LocalStorageService.hashPassword(newPw),
                              'lastUpdatedAt': DateTime.now().toIso8601String(),
                            };
                            await LocalStorageService.enqueueSync({
                              'type': 'save_user',
                              'uid': user.uid,
                              'branchId': widget.branchId,
                              'data': userUpdates,
                            });
                            unawaited(SyncService().triggerUpload());

                            final fsUserUpdates = Map<String, dynamic>.from(userUpdates)
                              ..['lastUpdatedAt'] = FieldValue.serverTimestamp();
                            unawaited(
                              FirebaseFirestore.instance.collection('users').doc(user.uid).set(fsUserUpdates, SetOptions(merge: true))
                                  .timeout(const Duration(seconds: 4))
                                  .catchError((_) {})
                            );
                            unawaited(
                              FirebaseFirestore.instance
                                  .collection('branches')
                                  .doc(widget.branchId)
                                  .collection('users')
                                  .doc(user.uid)
                                  .set(fsUserUpdates, SetOptions(merge: true))
                                  .timeout(const Duration(seconds: 4))
                                  .catchError((_) {})
                            );
                          }

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                            AppToast.showSnackBar(context, 
                              SnackBar(
                                content: Text(context.isUrdu ? 'معلومات کامیابی سے اپ ڈیٹ ہو گئیں!' : 'Account details updated successfully!'),
                                backgroundColor: context.comfort.success,
                              ),
                            );
                          }
                        } on FirebaseAuthException catch (e) {
                          setDs(() => isSaving = false);
                          if (e.code == 'wrong-password' || e.code == 'invalid-credential') {
                            setDs(() => currentPwError = context.t('Incorrect current password'));
                          } else {
                            if (ctx.mounted) {
                              AppToast.showSnackBar(context, 
                                SnackBar(content: Text(e.message ?? 'Failed to update account'), backgroundColor: context.comfort.danger),
                              );
                            }
                          }
                        } catch (e) {
                          setDs(() => isSaving = false);
                          if (ctx.mounted) {
                            AppToast.showSnackBar(context, 
                              SnackBar(content: Text('Error: $e'), backgroundColor: context.comfort.danger),
                            );
                          }
                        }
                      },
              ),
            ],
          ));
        },
      ),
    );
  }

  Future<void> _claimPtmJoin(BuildContext context) async {
    final todayStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final effBranch = _effectiveBranch;
    // Once per day, and no double tap (user, 2026-12-08).
    if (GuardianActionRules.ptmAlreadyClaimed(_storedEntry(todayStr))) {
      AppFeedback.showError(
          context,
          context.isUrdu
              ? 'پی ٹی ایم میں شرکت پہلے ہی درج ہو چکی ہے۔'
              : 'PTM attendance has already been sent.');
      return;
    }
    if (!_busyActions.add('ptm:$todayStr')) return;
    try {
      await MadrassaLocalStorage.saveLogRecordLocal(
        branchId: effBranch,
        dateKey: todayStr,
        logData: {
          widget.studentId: {
            'ptmRequestStatus': 'claimed',
            'timestamp': DateTime.now().toIso8601String(),
          }
        },
        editorName: 'Parent/Guardian',
        editorRole: 'guardian',
      ).timeout(const Duration(seconds: 6), onTimeout: () {});

      _cloudCopyInBackground(() async {
        await FirebaseFirestore.instance
            .collection('branches')
            .doc(effBranch)
            .collection('madrassa_daily_logs')
            .doc(todayStr)
            .set({
          widget.studentId: {
            'ptmRequestStatus': 'claimed',
            'timestamp': FieldValue.serverTimestamp(),
          }
        }, SetOptions(merge: true))
            .timeout(const Duration(seconds: 8))
            .catchError((err) {
          debugPrint('[ParentReportCard] Claim PTM join note: $err');
        });
});

      if (mounted) setState(() {});

      if (context.mounted) {
        AppToast.showSnackBar(context, 
          SnackBar(
            content: Text(context.isUrdu 
                ? 'پی ٹی ایم میں شرکت کا دعویٰ بھیج دیا گیا ہے۔ استاد کی منظوری کا انتظار کریں۔' 
                : 'PTM attendance claim submitted. Waiting for teacher approval.'),
            backgroundColor: context.comfort.success,
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        AppToast.showSnackBar(context,
          SnackBar(content: Text('Error: $e')),
        );
      }
    } finally {
      _busyActions.remove('ptm:$todayStr');
    }
  }

  // ignore: unused_element
  Future<void> _showReplyTextDialog(BuildContext context, String todayStr) async {
    if (_refuseReply(context, todayStr)) return;
    final replyCtrl = TextEditingController();
    String? replyError;
    bool isSaving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDs) {
          return _urduSafe(GmwfDialog(
            icon: Icons.reply_rounded,
            title: context.t('Reply to Teacher'),
            maxWidth: 440,
            onClose: () {
              if (!isSaving) Navigator.pop(ctx);
            },
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.t('Please enter your reply/comments for the teacher.'),
                  style: TextStyle(fontSize: 12, color: context.comfort.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: replyCtrl,
                  maxLines: 3,
                  style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null),
                  decoration: InputDecoration(
                    hintText: context.t('Enter your reply here...'),
                    errorText: replyError != null ? context.t(replyError!) : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onChanged: (v) {
                    if (replyError != null) setDs(() => replyError = null);
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(ctx),
                child: Text(context.t('Cancel'), style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
              GmwfPrimaryButton(
                label: context.t('Submit'),
                icon: GIcons.send,
                busy: isSaving,
                onPressed: isSaving
                    ? null
                    : () async {
                        if (replyCtrl.text.trim().isEmpty) {
                          setDs(() => replyError = 'Reply cannot be empty');
                          return;
                        }
                        if (_refuseReply(context, todayStr)) {
                          if (ctx.mounted) Navigator.pop(ctx);
                          return;
                        }
                        _repliesSentHere.add(todayStr);
                        setDs(() => isSaving = true);
                        try {
                          final effBranch = _effectiveBranch;
                          final text = replyCtrl.text.trim();
                          await MadrassaLocalStorage.saveLogRecordLocal(
                            branchId: effBranch,
                            dateKey: todayStr,
                            logData: {
                              widget.studentId: {
                                'parentReplied': true,
                                'parentRepliedRequested': true,
                                'parentReplyText': text,
                                'parentReplyMessage': text,
                                'parentReplyTime': DateTime.now().toIso8601String(),
                              }
                            },
                            editorName: 'Parent/Guardian',
                            editorRole: 'guardian',
                          ).timeout(const Duration(seconds: 6), onTimeout: () {});

                          _cloudCopyInBackground(() async {
                            await FirebaseFirestore.instance
                                .collection('branches')
                                .doc(effBranch)
                                .collection('madrassa_daily_logs')
                                .doc(todayStr)
                                .set({
                              widget.studentId: {
                                'parentReplied': true,
                                'parentRepliedRequested': true,
                                'parentReplyText': text,
                                'parentReplyMessage': text,
                                'parentReplyTime': FieldValue.serverTimestamp(),
                              }
                            }, SetOptions(merge: true))
                                .timeout(const Duration(seconds: 8))
                                .catchError((err) {
                              debugPrint('[ParentReportCard] Reply text note: $err');
                            });
});

                          if (mounted) setState(() {});
                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                            AppFeedback.showSuccess(
                              context,
                              context.isUrdu ? 'استاد کو جواب کامیابی سے بھیج دیا گیا!' : 'Reply submitted successfully!',
                              subtitle: 'Saved locally • Syncing to cloud',
                            );
                          }
                        } catch (e) {
                          _repliesSentHere.remove(todayStr);
                          if (ctx.mounted) {
                            setDs(() => isSaving = false);
                            AppFeedback.showError(context, 'Error submitting reply: $e');
                          }
                        }
                      },
              ),
            ],
          ));
        },
      ),
    );
  }

  void _showHifzTargetCongratulationsDialog(BuildContext context, String studentName) {
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [context.comfort.brand, context.comfort.brand, context.comfort.brand],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: context.comfort.warning, width: 2),
              boxShadow: [
                BoxShadow(
                  color: context.comfort.warning.withValues(alpha: 0.35),
                  blurRadius: 30,
                  spreadRadius: 4,
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Top Trophy & Celebration Animation Badge
                Container(
                  width: 90,
                  height: 90,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [context.comfort.warning, context.comfort.warning, context.comfort.warning],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: context.comfort.warning.withValues(alpha: 0.6),
                        blurRadius: 20,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: Center(
                    child: Icon(Icons.emoji_events_rounded, size: 54, color: context.comfort.onBrand),
                  ),
                ),
                const SizedBox(height: 16),

                // Party emoji banner
                const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('🎉', style: TextStyle(fontSize: 22)),
                    SizedBox(width: 6),
                    Text('⭐', style: TextStyle(fontSize: 20)),
                    SizedBox(width: 6),
                    Text('🏆', style: TextStyle(fontSize: 24)),
                    SizedBox(width: 6),
                    Text('⭐', style: TextStyle(fontSize: 20)),
                    SizedBox(width: 6),
                    Text('🎉', style: TextStyle(fontSize: 22)),
                  ],
                ),
                const SizedBox(height: 10),

                // Main Title
                Text(
                  context.isUrdu ? 'ماشاءاللہ! مبارک ہو!' : 'MashaAllah! Congratulations!',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: context.comfort.warning,
                    fontFamily: context.isUrdu ? 'Noori' : null,
                  ),
                ),
                const SizedBox(height: 8),

                // Student Name Banner
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: context.comfort.onBrand.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: context.comfort.warning.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    studentName.isNotEmpty ? studentName : context.t('Student'),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: context.comfort.onBrand,
                    ),
                  ),
                ),
                const SizedBox(height: 14),

                // Congratulatory Body Text
                Text(
                  context.isUrdu
                      ? (isNazraStudent
                          ? 'طالب علم نے ناظرہ قرآن مجید کا ہدف شاندار انداز میں مکمل کر لیا ہے اور ادارہ کی جانب سے خصوصی اعزاز کا حقدار بن گیا ہے!'
                          : 'طالب علم نے 2 سال کے اندر قرآن مجید کے حفظ کا ہدف شاندار انداز میں مکمل کر لیا ہے اور ادارہ کی جانب سے خصوصی اعزازی گفٹ اور نقد انعام (PKR) کا حقدار بن گیا ہے!')
                      : (isNazraStudent
                          ? 'The student has successfully completed the full Nazra Quran reading target and has achieved special honor!'
                          : 'The student has successfully completed the Quran Hifz Target within the record 2-year goal and has won the prestigious Honor Trophy & Cash Reward (PKR)!'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: context.comfort.onBrand,
                    height: 1.45,
                    fontFamily: context.isUrdu ? 'Noori' : null,
                  ),
                ),
                const SizedBox(height: 20),

                // Prize Highlights Card
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: context.comfort.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: context.comfort.warning.withValues(alpha: 0.6)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Column(
                        children: [
                          Icon(Icons.workspace_premium_rounded, color: context.comfort.warning, size: 28),
                          const SizedBox(height: 4),
                          Text(
                            context.isUrdu ? 'اعزازی شیلڈ' : 'Honor Trophy',
                            style: TextStyle(fontSize: 11, color: context.comfort.warning, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      Container(height: 36, width: 1, color: context.comfort.warning.withValues(alpha: 0.3)),
                      Column(
                        children: [
                          Icon(Icons.payments_rounded, color: context.comfort.success, size: 28),
                          const SizedBox(height: 4),
                          Text(
                            context.isUrdu ? 'نقد انعام (PKR)' : 'Cash Award (PKR)',
                            style: TextStyle(fontSize: 11, color: context.comfort.success, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      Container(height: 36, width: 1, color: context.comfort.warning.withValues(alpha: 0.3)),
                      Column(
                        children: [
                          Icon(Icons.card_membership_rounded, color: context.comfort.info, size: 28),
                          const SizedBox(height: 4),
                          Text(
                            isNazraStudent
                                ? (context.isUrdu ? 'ناظرہ سرٹیفکیٹ' : 'Nazra Certificate')
                                : (context.isUrdu ? 'حفظ سرٹیفکیٹ' : 'Hifz Certificate'),
                            style: TextStyle(fontSize: 11, color: context.comfort.info, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 22),

                // Close / Celebrate Button
                ElevatedButton.icon(
                  onPressed: () => Navigator.pop(ctx),
                  icon: Icon(Icons.celebration_rounded, color: context.comfort.onBrand, size: 18),
                  label: Text(
                    context.isUrdu ? 'شاندار! الحمد للہ' : 'Alhamdulillah! Celebrate',
                    style: TextStyle(
                      color: context.comfort.onBrand,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: context.comfort.warning,
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    elevation: 4,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _updateSelectedDateForNewMonth() {
    final now = DateTime.now();
    if (_selectedYear == now.year && _selectedMonth == now.month) {
      _selectedDate = now;
    } else {
      _selectedDate = DateTime(_selectedYear, _selectedMonth, 1);
    }
  }

  void _onMonthChanged() {
    _updateSelectedDateForNewMonth();
    _logsStream = _watchMonthLogs(widget.branchId, _selectedYear, _selectedMonth);
    final now = DateTime.now();
    final isCurrent = _selectedYear == now.year && _selectedMonth == now.month;
    final cached = MadrassaLocalStorage.getLogsForMonthCached(widget.branchId, _selectedYear, _selectedMonth);
    if ((cached.isEmpty || isCurrent) && widget.branchId.isNotEmpty) {
      MadrassaLocalStorage.downloadLogsForMonth(widget.branchId, _selectedYear, _selectedMonth);
    }
  }

  // ignore: unused_element
  String _formatRemainingTime(double days) {
    if (days.isInfinite || days.isNaN || days <= 0) {
      return context.isUrdu ? 'رخصت / بغیر رفتار کے' : 'Paused (On Leave)';
    }
    final int totalDays = days.round();
    int years = totalDays ~/ 365;
    int months = (totalDays % 365) ~/ 30;
    int remainingDays = (totalDays % 365) % 30;

    if (months == 12) {
      years += 1;
      months = 0;
    }

    if (context.isUrdu) {
      final parts = <String>[];
      if (years > 0) parts.add('$years سال');
      if (months > 0) parts.add('$months مہینے');
      if (years == 0 && months == 0) parts.add('$remainingDays دن');
      return parts.join('، ');
    } else {
      final parts = <String>[];
      if (years > 0) parts.add('$years ${years == 1 ? "year" : "years"}');
      if (months > 0) parts.add('$months ${months == 1 ? "month" : "months"}');
      if (years == 0 && months == 0) parts.add('$remainingDays ${remainingDays == 1 ? "day" : "days"}');
      return parts.join(', ');
    }
  }

  String _formatDuration(DateTime start, DateTime end) {
    int years = end.year - start.year;
    int months = end.month - start.month;
    int days = end.day - start.day;

    if (days < 0) {
      months -= 1;
      final prevMonth = DateTime(end.year, end.month, 0);
      days += prevMonth.day;
    }
    if (months < 0) {
      years -= 1;
      months += 12;
    }

    if (context.isUrdu) {
      final parts = <String>[];
      if (years > 0) parts.add('$years سال');
      if (months > 0) parts.add('$months مہینے');
      if (days > 0 || parts.isEmpty) parts.add('$days دن');
      return parts.join('، ');
    } else {
      final parts = <String>[];
      if (years > 0) parts.add('$years ${years == 1 ? "year" : "years"}');
      if (months > 0) parts.add('$months ${months == 1 ? "month" : "months"}');
      if (days > 0 || parts.isEmpty) parts.add('$days ${days == 1 ? "day" : "days"}');
      return parts.join(', ');
    }
  }

  String _formatMonthYear(DateTime date) {
    if (context.isUrdu) {
      final monthsUr = {
        1: 'جنوری',
        2: 'فروری',
        3: 'مارچ',
        4: 'اپریل',
        5: 'مئی',
        6: 'جون',
        7: 'جولائی',
        8: 'اگست',
        9: 'ستمبر',
        10: 'اکتوبر',
        11: 'نومبر',
        12: 'دسمبر',
      };
      return '${monthsUr[date.month]} ${date.year}';
    }
    return DateFormat('MMMM yyyy').format(date);
  }

  String _formatMonth(DateTime date) {
    if (context.isUrdu) {
      final monthsUr = {
        1: 'جنوری',
        2: 'فروری',
        3: 'مارچ',
        4: 'اپریل',
        5: 'مئی',
        6: 'جون',
        7: 'جولائی',
        8: 'اگست',
        9: 'ستمبر',
        10: 'اکتوبر',
        11: 'نومبر',
        12: 'دسمبر',
      };
      return monthsUr[date.month] ?? '';
    }
    return DateFormat('MMMM').format(date);
  }

  Widget _buildCongratulatoryCard({
    required DateTime joinDate,
    required DateTime completionDate,
    required String studentName,
    VoidCallback? onDismiss,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final noori = urdu ? 'Noori' : null;
    final durationStr = _formatDuration(joinDate, completionDate);
    final joinDateStr = urdu ? DateFormat('dd-MM-yyyy').format(joinDate) : DateFormat('MMMM d, yyyy').format(joinDate);
    final compDateStr = urdu ? DateFormat('dd-MM-yyyy').format(completionDate) : DateFormat('MMMM d, yyyy').format(completionDate);

    Widget line(String label, String value, {bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(child: Text(label, style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: noori))),
            Text(value, style: TextStyle(fontSize: 12.5, fontWeight: bold ? FontWeight.w700 : FontWeight.w600, color: c.textPrimary, fontFamily: noori)),
          ]),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: MadrassaCard(
        tone: c.success,
        icon: Icons.stars_rounded,
        title: urdu ? 'الحمدللہ!' : 'Alhamdulillah!',
        subtitle: isNazraStudent
            ? (urdu ? 'ناظرہ قرآن کریم کامیابی سے مکمل' : 'Nazra Completed Successfully')
            : context.t('Hifz Completed Successfully'),
        trailing: onDismiss == null
            ? null
            : IconButton(
                icon: Icon(Icons.close_rounded, color: c.textMuted, size: 20),
                visualDensity: VisualDensity.compact,
                tooltip: urdu ? 'پیغام بند کریں' : 'Close message for this month',
                onPressed: onDismiss,
              ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(
            urdu
                ? (isNazraStudent
                    ? 'محترم والدین، ہم آپ کو اور آپ کے خاندان کو دلی مبارکباد پیش کرتے ہیں! اللہ تعالیٰ کے فضل و کرم سے، $studentName نے ناظرہ قرآن پاک (8,640 لائنیں) مکمل کر لیا ہے۔'
                    : 'محترم والدین، ہم آپ کو اور آپ کے خاندان کو دلی مبارکباد پیش کرتے ہیں! اللہ تعالیٰ کے فضل و کرم سے، $studentName نے قرآن پاک کا حفظ (8,640 لائنیں) مکمل کر لیا ہے۔')
                : (isNazraStudent
                    ? 'Dear Parents, we offer our warmest congratulations to you and your family! By the grace of Almighty Allah, $studentName has completed the full Nazra reading of the Holy Quran Majeed (8,640 lines).'
                    : 'Dear Parents, we offer our warmest congratulations to you and your family! By the grace of Almighty Allah, $studentName has completed the memorization of the Holy Quran Majeed (8,640 lines).'),
            style: TextStyle(fontSize: 13, height: 1.5, color: c.textSecondary, fontFamily: noori, fontFamilyFallback: const ['Noori']),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              line(context.t('Time Taken:'), durationStr, bold: true),
              line(isNazraStudent ? (urdu ? 'ناظرہ کا آغاز:' : 'Started Nazra:') : context.t('Started Hifz:'), joinDateStr),
              line(isNazraStudent ? (urdu ? 'ناظرہ کی تکمیل:' : 'Completed Nazra:') : context.t('Completed Hifz:'), compDateStr),
            ]),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: c.success, foregroundColor: c.onBrand, visualDensity: VisualDensity.compact),
              onPressed: () => _showHifzTargetCongratulationsDialog(context, studentName),
              icon: const Icon(Icons.emoji_events_rounded, size: 18),
              label: Text(urdu ? 'اعزازی ٹرافی اور جشن دیکھیں' : 'View Grand Honor Trophy & Celebration', style: TextStyle(fontFamily: noori)),
            ),
          ),
        ]),
      ),
    );
  }

  /// One label · value line inside an account card.
  Widget _buildDetailRow(IconData icon, String label, String value) {
    final c = context.comfort;
    final noori = context.isUrdu ? 'Noori' : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Icon(icon, size: 17, color: c.textMuted),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: Text(label, style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: noori)),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.textPrimary, fontFamily: noori, fontFamilyFallback: const ['Noori']),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusChip(String status) {
    final c = context.comfort;
    Color color;
    String label;

    switch (status) {
      case 'active':
        color = c.success;
        label = 'Active';
        break;
      case 'left':
        color = c.danger;
        label = 'Left';
        break;
      case 'archived':
        color = c.warning;
        label = 'Archived';
        break;
      case 'hifz_completed':
        color = c.brand;
        label = 'Hifz Completed';
        break;
      case 'nazra_completed':
        color = c.info;
        label = 'Nazra Completed';
        break;
      default:
        color = c.textMuted;
        label = status.toUpperCase();
    }

    return _tonePill(context.t(label), color, icon: Icons.circle);
  }

  Widget _buildRejoinUI(String status, String? rejoinRequestStatus, String? rejoinReason, DateTime? rejoinDate) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final noori = urdu ? 'Noori' : null;

    Widget pendingCard(String title, String? reasonText) => MadrassaCard(
          tone: c.warning,
          icon: Icons.hourglass_empty_rounded,
          title: title,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (reasonText != null)
              Text(reasonText, style: TextStyle(fontSize: 12.5, color: c.textSecondary, fontFamily: noori, fontFamilyFallback: const ['Noori'])),
            if (rejoinDate != null) ...[
              const SizedBox(height: 4),
              Text(
                urdu
                    ? 'درخواست کی تاریخ: ${DateFormat('yyyy-MM-dd HH:mm').format(rejoinDate)}'
                    : 'Requested on: ${DateFormat('yyyy-MM-dd HH:mm').format(rejoinDate)}',
                style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamily: noori),
              ),
            ],
          ]),
        );

    Widget actionButton(IconData icon, String label, VoidCallback onPressed) => FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: c.brand,
            foregroundColor: c.onBrand,
            padding: const EdgeInsets.symmetric(vertical: 12),
            shape: const RoundedRectangleBorder(borderRadius: MadrassaErp.radius),
          ),
          onPressed: onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label, style: TextStyle(fontFamily: noori)),
        );

    // ── Archived students: show unarchive request ──
    if (status == 'archived') {
      if (rejoinRequestStatus == 'pending') {
        return pendingCard(
          context.t('Unarchive Request Pending'),
          (rejoinReason != null && rejoinReason.isNotEmpty) ? (urdu ? 'وجہ: "$rejoinReason"' : 'Reason: "$rejoinReason"') : null,
        );
      }
      return actionButton(Icons.unarchive_rounded, context.t('Request Unarchive'), () => _showUnarchiveDialog(context));
    }

    // ── Hifz / Nazra completed: no rejoin action ──
    if (status == 'hifz_completed' || status == 'nazra_completed') return const SizedBox();

    if (status != 'left') return const SizedBox();

    if (rejoinRequestStatus == 'pending') {
      return pendingCard(
        context.t('Rejoin Request Pending'),
        urdu ? 'وجہ: "${rejoinReason ?? 'وجہ درج نہیں ہے'}"' : 'Reason: "${rejoinReason ?? 'No reason specified'}"',
      );
    }
    return actionButton(Icons.keyboard_return_rounded, context.t('Request Rejoining'), () => _showRejoinDialog(context));
  }

  /// Status history as a compact timeline (the card around it has the title).
  Widget _buildTimeline(List<Map<String, dynamic>> auditList) {
    final c = context.comfort;
    final noori = context.isUrdu ? 'Noori' : null;
    if (auditList.isEmpty) {
      return Text(
        context.t('No history records found.'),
        style: TextStyle(fontSize: 13, color: c.textMuted, fontFamily: noori),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: auditList.length,
      itemBuilder: (context, idx) {
        final log = auditList[idx];
        final logStatus = log['status'] ?? 'unknown';
        final logType = log['type'] ?? 'info';
        final logDate = _parseDateTime(log['date']);
        final logReason = log['reason'] ?? '';

        Color dotColor = c.textMuted;
        IconData icon = Icons.circle_outlined;
        if (logStatus == 'active' || logType == 'enrollment' || logType == 'rejoin_approval') {
          dotColor = c.success;
          icon = Icons.check_circle_outline_rounded;
        } else if (logStatus == 'left' || logType == 'rejoin_rejection') {
          dotColor = c.danger;
          icon = Icons.error_outline_rounded;
        } else if (logStatus == 'archived') {
          dotColor = c.warning;
          icon = Icons.archive_outlined;
        } else if (logStatus == 'hifz_completed') {
          dotColor = c.brand;
          icon = Icons.stars_outlined;
        } else if (logStatus == 'nazra_completed') {
          dotColor = c.info;
          icon = Icons.menu_book_rounded;
        }

        String displayStatus = context.t(logStatus);
        if (displayStatus == logStatus) {
          displayStatus = logStatus.toUpperCase();
        }
        String displayType = context.t(logType);
        if (displayType == logType) {
          displayType = logType.replaceAll('_', ' ');
        }

        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Column(
                children: [
                  Icon(icon, color: dotColor, size: 18),
                  if (idx < auditList.length - 1)
                    Expanded(
                      child: Container(
                        width: 2,
                        color: c.border,
                        margin: const EdgeInsets.symmetric(vertical: 3),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$displayStatus ($displayType)',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: dotColor, fontFamily: noori),
                      ),
                      if (logReason.toString().isNotEmpty)
                        Text(
                          logReason.toString(),
                          style: TextStyle(fontSize: 12.5, color: c.textPrimary, fontFamily: noori, fontFamilyFallback: const ['Noori']),
                        ),
                      Text(
                        context.isUrdu ? DateFormat('dd-MM-yyyy, hh:mm a').format(logDate) : DateFormat('dd-MM-yyyy, hh:mm a').format(logDate),
                        style: TextStyle(color: c.textMuted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Month switcher: labelled "Previous" / "Next" buttons around the month (2026-12-05: visible
  /// labels); a narrow slot (< 320 px, e.g. beside the export button on a phone) keeps the
  /// arrows only. Changing the month runs the same code as before.
  Widget _buildMonthSelector() {
    final date = DateTime(_selectedYear, _selectedMonth);
    final c = context.comfort;
    final urdu = context.isUrdu;
    void prev() => setState(() {
          if (_selectedMonth == 1) {
            _selectedMonth = 12;
            _selectedYear--;
          } else {
            _selectedMonth--;
          }
          _onMonthChanged();
        });
    void next() => setState(() {
          if (_selectedMonth == 12) {
            _selectedMonth = 1;
            _selectedYear++;
          } else {
            _selectedMonth++;
          }
          _onMonthChanged();
        });
    final labelStyle = urdu
        ? ui.GText.urdu(c.brand, size: 13, weight: FontWeight.w600).copyWith(height: 1.4)
        : ui.GText.label(c.brand).copyWith(fontWeight: FontWeight.w600);
    Widget button({required bool back, required bool labelled}) {
      final icon = Icon(back ? GIcons.back : GIcons.forward, size: 18);
      final text = Text(back ? (urdu ? 'پچھلا' : 'Previous') : (urdu ? 'اگلا' : 'Next'), style: labelStyle);
      if (!labelled) {
        return IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: back ? (urdu ? 'پچھلا مہینہ' : 'Previous month') : (urdu ? 'اگلا مہینہ' : 'Next month'),
          color: c.textSecondary,
          icon: icon,
          onPressed: back ? prev : next,
        );
      }
      return TextButton(
        onPressed: back ? prev : next,
        style: TextButton.styleFrom(
          foregroundColor: c.brand,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: back ? [icon, const SizedBox(width: 4), text] : [text, const SizedBox(width: 4), icon]),
      );
    }

    return LayoutBuilder(builder: (context, box) {
      final labelled = box.maxWidth >= 320;
      return Container(
        height: 46,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Row(
          children: [
            button(back: true, labelled: labelled),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(GIcons.calendar, size: 18, color: c.brand),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _formatMonthYear(date),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: c.textPrimary,
                        fontFamily: urdu ? 'Noori' : null,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            button(back: false, labelled: labelled),
          ],
        ),
      );
    });
  }


  String _logDocId(dynamic l) {
    if (l is Map) return (l['id'] ?? l['dateKey'] ?? l['date'] ?? '').toString();
    if (l is QueryDocumentSnapshot) return l.id;
    return '';
  }

  static Map<String, dynamic>? _asStringMap(dynamic raw) {
    if (raw == null) return null;
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  Map<String, dynamic>? _logDocData(dynamic l) {
    if (l is Map) return Map<String, dynamic>.from(l);
    if (l is QueryDocumentSnapshot) return l.data() as Map<String, dynamic>?;
    return null;
  }

  int getLinesCompletedOnDate(DateTime targetDate, List<dynamic> allLogs, String studentId) {
    final targetStr = DateFormat('yyyy-MM-dd').format(targetDate);
    final sorted = [...allLogs]..sort((a, b) => _logDocId(a).compareTo(_logDocId(b))); // oldest first
    
    int targetIndex = sorted.indexWhere((l) => _logDocId(l) == targetStr);
    if (targetIndex == -1) return 0;
    
    final targetLog = _logDocData(sorted[targetIndex]);
    final sLog = _asStringMap(targetLog?[studentId]);
    if (sLog == null) return 0;

    if (sLog.containsKey('sabakLines') && sLog['sabakLines'] != null) {
      final explicit = (sLog['sabakLines'] as num?)?.toInt() ?? int.tryParse(sLog['sabakLines']?.toString() ?? '');
      if (explicit != null) return explicit;
    }
    
    final targetLines = (sLog['currentLines'] as num?)?.toInt() ?? int.tryParse(sLog['currentLines']?.toString() ?? '');
    if (targetLines == null) return 0;

    if (targetLines <= 50) {
      return targetLines;
    }
    
    int prevLines = -1;
    for (int i = targetIndex - 1; i >= 0; i--) {
      final log = _logDocData(sorted[i]);
      final lines = (log?[studentId]?['currentLines'] as num?)?.toInt() ?? int.tryParse(log?[studentId]?['currentLines']?.toString() ?? '');
      if (lines != null) {
        prevLines = lines;
        break;
      }
    }
    
    if (prevLines == -1) {
      prevLines = 0;
    }
    
    return (targetLines - prevLines).clamp(0, 9999);
  }

  Widget _buildDailyDetailsCard(List<dynamic> allLogs, List<Map<String, dynamic>> holidaysData, MadrassaConfig config,
      {bool replyButton = true}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final noori = urdu ? 'Noori' : null;
    final joinDate = _studentJoinDate;

    final selectedZero = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);
    final joinZero = joinDate != null ? DateTime(joinDate.year, joinDate.month, joinDate.day) : null;
    final now = DateTime.now();
    final nowZero = DateTime(now.year, now.month, now.day);

    final dateStrFormatted = urdu
        ? '${_selectedDate.day} ${_formatMonth(_selectedDate)} ${_selectedDate.year}'
        : DateFormat('dd-MM-yyyy').format(_selectedDate);

    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    Map<String, dynamic>? statusData;
    final cached = MadrassaLocalStorage.getDailyLogCached(widget.branchId, dateStr);
    final cachedLog = (cached != null && cached[widget.studentId] is Map)
        ? Map<String, dynamic>.from(cached[widget.studentId] as Map)
        : <String, dynamic>{};

    Map<String, dynamic> firestoreLog = {};
    try {
      final doc = allLogs.firstWhere((l) => _logDocId(l) == dateStr, orElse: () => <String, dynamic>{});
      final rawData = _logDocData(doc);
      if (rawData != null && rawData[widget.studentId] is Map) {
        firestoreLog = Map<String, dynamic>.from(rawData[widget.studentId] as Map);
      }
    } catch (_) {}

    if (firestoreLog.isNotEmpty || cachedLog.isNotEmpty) {
      statusData = {
        ...firestoreLog,
        ...cachedLog,
      };
    }

    final ptmDate = config.getPtmDate();
    final isSelectedPtm = _selectedDate.year == ptmDate.year &&
        _selectedDate.month == ptmDate.month &&
        _selectedDate.day == ptmDate.day;
    final isSelectedPast = _selectedDate.isBefore(nowZero);

    // A tinted inner panel (tone at ~8 %, radius 10) for one state of the day.
    Widget tonePanel(Color tone, Widget child) => Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
          ),
          child: child,
        );

    Widget? ptmBanner;
    if (isSelectedPtm) {
      final ptmAttended = statusData?['ptm'] == true;
      final isFutureOrToday = !isSelectedPast;

      Color bannerColor;
      IconData bannerIcon;
      String bannerTitle;
      String bannerSubtitle;

      if (isFutureOrToday) {
        bannerColor = c.info;
        bannerIcon = Icons.people_rounded;
        bannerTitle = urdu ? 'پی ٹی ایم میٹنگ (آج/عنقریب)' : 'PTM Meeting (Today/Upcoming)';
        bannerSubtitle = urdu ? 'سرپرست اور اساتذہ کی میٹنگ شیڈول ہے۔' : 'Scheduled Parent Teacher Meeting.';
      } else {
        if (ptmAttended) {
          bannerColor = c.success;
          bannerIcon = Icons.people_rounded;
          bannerTitle = urdu ? 'پی ٹی ایم: شامل ہوئے' : 'PTM: Joined';
          bannerSubtitle = urdu ? 'آپ کامیابی کے ساتھ میٹنگ میں شامل ہوئے تھے۔' : 'You successfully attended this meeting.';
        } else {
          bannerColor = c.danger;
          bannerIcon = Icons.people_outline_rounded;
          bannerTitle = urdu ? 'پی ٹی ایم: شامل نہیں ہوئے' : 'PTM: Missed';
          bannerSubtitle = urdu ? 'آپ اس میٹنگ میں شامل نہیں ہو سکے۔' : 'You missed this meeting.';
        }
      }

      ptmBanner = Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: tonePanel(
          bannerColor,
          Row(children: [
            Icon(bannerIcon, color: bannerColor, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(bannerTitle, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: bannerColor, fontFamily: noori)),
                Text(bannerSubtitle, style: TextStyle(fontSize: 12, color: c.textSecondary, fontFamily: noori)),
              ]),
            ),
          ]),
        ),
      );
    }

    Widget content;

    if (joinZero != null && selectedZero.isBefore(joinZero)) {
      content = Column(
        children: [
          ?ptmBanner,
          _buildStatusInfoRow(
            icon: Icons.info_outline_rounded,
            color: c.textMuted,
            title: urdu ? '$dateStrFormatted کا کوئی ریکارڈ نہیں' : "No data for $dateStrFormatted",
            subtitle: context.t("Student was not enrolled in the Madrassa yet."),
          ),
        ],
      );
    } else if (selectedZero.isAfter(nowZero)) {
      content = Column(
        children: [
          ?ptmBanner,
          _buildStatusInfoRow(
            icon: Icons.hourglass_empty_rounded,
            color: c.info,
            title: urdu ? '$dateStrFormatted کا کوئی ریکارڈ نہیں' : "No data for $dateStrFormatted",
            subtitle: context.t("This is a future date."),
          ),
        ],
      );
    } else if (_selectedDate.weekday == DateTime.sunday) {
      content = Column(
        children: [
          ?ptmBanner,
          _buildStatusInfoRow(
            icon: Icons.weekend_rounded,
            color: c.textMuted,
            title: urdu ? 'اتوار ($dateStrFormatted)' : "Sunday ($dateStrFormatted)",
            subtitle: context.t("Madrassa is closed on Sundays."),
          ),
        ],
      );
    } else {
      Map<String, dynamic>? holidayDoc;
      for (final h in holidaysData) {
        final hDate = h['date'] as DateTime?;
        if (hDate != null && hDate.year == _selectedDate.year && hDate.month == _selectedDate.month && hDate.day == _selectedDate.day) {
          holidayDoc = h;
          break;
        }
      }
      final islamicEvent = IslamicCalendarHelper.getIslamicEvent(_selectedDate);
      if (holidayDoc != null || (islamicEvent != null && islamicEvent.isOfficialHoliday)) {
        final holidayName = holidayDoc != null
            ? holidayDoc['name']?.toString() ?? 'Holiday'
            : (urdu ? islamicEvent!.titleUr : islamicEvent!.titleEn);
        final holidayDesc = holidayDoc != null
            ? (urdu ? 'مدرسہ بند ہے: ${holidayDoc['name']}. خوشی سے چھٹی منائیں!' : "Madrassa Closed: ${holidayDoc['name']}. Enjoy your holiday!")
            : (urdu ? '${islamicEvent!.descriptionUr} - مبارک ہو!' : '${islamicEvent!.descriptionEn} - Mubarak!');
        content = Column(
          children: [
            ?ptmBanner,
            _buildStatusInfoRow(
              icon: islamicEvent != null ? Icons.nightlight_round : Icons.flag_rounded,
              color: c.info,
              title: urdu ? 'تعطیل: $holidayName' : "Holiday: $holidayName",
              subtitle: holidayDesc,
            ),
          ],
        );
      } else {
        if (statusData == null) {
          content = Column(
            children: [
              ?ptmBanner,
              _buildStatusInfoRow(
                icon: Icons.warning_amber_rounded,
                color: c.warning,
                title: urdu ? '$dateStrFormatted کا کوئی ریکارڈ نہیں' : "No data for $dateStrFormatted",
                subtitle: context.t("No records found for this active day."),
              ),
            ],
          );
        } else {
          final att = statusData['attendance']?.toString() ?? 'absent';

          final leaveReason = statusData['leaveReason']?.toString() ?? '';
          final rawLeaveStatus = statusData['leaveStatus']?.toString().toLowerCase().trim();
          final leaveStatus = rawLeaveStatus == 'declined'
              ? 'denied'
              : ((rawLeaveStatus == null || rawLeaveStatus.isEmpty)
                  ? (att == 'leave' ? 'approved' : 'pending')
                  : rawLeaveStatus);
          final currentLines = (statusData['currentLines'] as num?)?.toInt() ?? int.tryParse(statusData['currentLines']?.toString() ?? '') ?? 0;

          final linesRead = getLinesCompletedOnDate(_selectedDate, allLogs, widget.studentId);

          final int sabkiParaVal = statusData['sabkiPara'] is int ? statusData['sabkiPara'] as int : (int.tryParse(statusData['sabkiPara']?.toString() ?? '') ?? 0);
          final String? sabkiRatioVal = statusData['sabkiRatio']?.toString();
          final int manzilParaVal = statusData['manzilPara'] is int ? statusData['manzilPara'] as int : (int.tryParse(statusData['manzilPara']?.toString() ?? '') ?? 0);
          final String? manzilRatioVal = statusData['manzilRatio']?.toString();

          String formatRatio(String? ratio) {
            if (ratio == '1/4') return urdu ? 'پاؤ (1/4)' : 'Pao (1/4)';
            if (ratio == '1/2') return urdu ? 'نصف (1/2)' : 'Nisf (1/2)';
            if (ratio == '3/4') return urdu ? 'ثلاثہ (3/4)' : 'Salasa (3/4)';
            if (ratio == '1') return urdu ? 'پارہ (1)' : 'Para (1)';
            if (ratio == 'nahi_sunaya') return urdu ? 'نہیں سنایا' : 'Nahi Sunaya';
            return ratio ?? '';
          }

          String sabkiText = context.t('No test today');
          if (sabkiParaVal > 0 && sabkiRatioVal != null && sabkiRatioVal.isNotEmpty && sabkiRatioVal != '-') {
            sabkiText = urdu
                ? 'پارہ $sabkiParaVal • ${formatRatio(sabkiRatioVal)}'
                : 'Para $sabkiParaVal • ${formatRatio(sabkiRatioVal)}';
          } else if (sabkiRatioVal == 'nahi_sunaya') {
            sabkiText = urdu ? 'نہیں سنایا' : 'Nahi Sunaya';
          }

          String manzilText = context.t('No test today');
          if (manzilParaVal > 0 && manzilRatioVal != null && manzilRatioVal.isNotEmpty && manzilRatioVal != '-') {
            manzilText = urdu
                ? 'پارہ $manzilParaVal • ${formatRatio(manzilRatioVal)}'
                : 'Para $manzilParaVal • ${formatRatio(manzilRatioVal)}';
          } else if (manzilRatioVal == 'nahi_sunaya') {
            manzilText = urdu ? 'نہیں سنایا' : 'Nahi Sunaya';
          }

          final int rukuParaVal = statusData['rukuPara'] is int ? statusData['rukuPara'] as int : (int.tryParse(statusData['rukuPara']?.toString() ?? '') ?? 0);
          final rukuVal = statusData['ruku']?.toString();
          final qaidaSabakVal = statusData['qaidaSabak']?.toString();
          final isQaidaDone = studentData['qaidaCompleted'] == true ||
              studentData['qaidaSabak'] == 'completed' ||
              qaidaSabakVal == 'completed';

          String rukuText = context.t('No test today');
          if (rukuVal == 'nahi_sunaya') {
            rukuText = urdu ? 'نہیں سنایا' : 'Nahi Sunaya';
          } else if (rukuVal != null && rukuVal.isNotEmpty && rukuVal != '-') {
            if (rukuParaVal > 0) {
              rukuText = urdu ? 'پارہ $rukuParaVal • $rukuVal رُكوع' : 'Para $rukuParaVal • $rukuVal Ruku';
            } else {
              rukuText = urdu ? '$rukuVal رُكوع' : '$rukuVal Ruku';
            }
          }

          String qaidaText = isQaidaDone
              ? (urdu ? 'قاعدہ مکمل' : 'Qaida Completed')
              : (qaidaSabakVal != null && qaidaSabakVal.isNotEmpty && qaidaSabakVal != '-'
                  ? (urdu ? 'سبق نمبر $qaidaSabakVal / ۲۱' : 'Lesson $qaidaSabakVal / 21')
                  : (urdu ? 'جاری' : 'In Progress'));

          // label ........ value
          Widget lessonRow(String label, String value, {Color? color}) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    flex: 2,
                    child: Text(label, style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: noori)),
                  ),
                  Expanded(
                    flex: 3,
                    child: Text(value,
                        textAlign: TextAlign.end,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color ?? c.textPrimary, fontFamily: noori)),
                  ),
                ]),
              );

          content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?ptmBanner,
              if (att == 'present') ...[
                // Lesson Progress Section for Present days
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(children: [
                        Icon(Icons.menu_book_rounded, color: c.brand, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          context.t("Lesson Progress"),
                          style: TextStyle(fontSize: 13, color: c.textPrimary, fontWeight: FontWeight.w700, fontFamily: noori),
                        ),
                      ]),
                      const SizedBox(height: 6),
                      lessonRow(
                        isNazraStudent ? (urdu ? 'سبق (ناظرہ)' : 'Sabak (Nazra)') : context.t('Sabak'),
                        linesRead > 0 ? (urdu ? "$linesRead لائنیں" : "$linesRead lines") : context.t("No lines recorded"),
                        color: c.brand,
                      ),
                      if (!isNazraStudent) ...[
                        lessonRow(context.t('Sabki'), sabkiText),
                        lessonRow(context.t('Manzil'), manzilText),
                      ] else ...[
                        lessonRow(urdu ? 'رُكوع' : 'Ruku (رُكوع)', rukuText),
                        lessonRow(urdu ? 'قاعدہ سبق' : 'Qaida Sabak', qaidaText, color: isQaidaDone ? c.success : null),
                      ],
                      Divider(height: 16, color: c.border),
                      Text(
                        urdu ? "مجموعی: لائن $currentLines" : "Cumulative: Line $currentLines",
                        style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamily: noori),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                _buildParentReplyStatusRow(context, dateStr, statusData, withButton: replyButton),
              ] else if (att == 'leave' || att == 'leave_requested') ...[
                tonePanel(
                  c.warning,
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Icon(
                            (att == 'leave_requested' && leaveStatus == 'pending') ? Icons.hourglass_empty_rounded : Icons.event_busy_rounded,
                            color: c.warning,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              (att == 'leave_requested' && leaveStatus == 'pending')
                                  ? (urdu ? 'رخصت کی درخواست زیر التوا ہے' : 'Leave Request Pending')
                                  : (urdu ? 'طالب علم رخصت پر تھا' : 'Student was on Leave'),
                              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamily: noori),
                            ),
                          ),
                        ],
                      ),
                      if (leaveReason.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(context.t("Leave Reason:"), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c.textMuted, fontFamily: noori)),
                        const SizedBox(height: 4),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: c.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: c.border),
                          ),
                          child: Text(
                            leaveReason,
                            style: TextStyle(fontSize: 12.5, color: c.textSecondary, fontFamily: noori, fontFamilyFallback: const ['Noori']),
                          ),
                        ),
                      ],
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(context.t("Approval Status: "), style: TextStyle(fontSize: 12, color: c.textMuted, fontFamily: noori)),
                          _tonePill(
                            context.t(leaveStatus).toUpperCase(),
                            leaveStatus == 'approved' ? c.success : (leaveStatus == 'denied' ? c.danger : c.warning),
                          ),
                          if (statusData['isParentRequested'] == true)
                            _tonePill(urdu ? 'والدین کی درخواست' : 'Parent Requested', c.info),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                _buildParentReplyStatusRow(context, dateStr, statusData, withButton: replyButton),
              ] else ...[
                // ABSENT CARD
                tonePanel(
                  c.danger,
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.cancel_rounded, color: c.danger, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(
                            urdu ? 'طالب علم غیر حاضر تھا' : 'Student Marked ABSENT',
                            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.danger, fontFamily: noori),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            leaveStatus == 'denied'
                                ? (urdu
                                    ? 'رخصت کی درخواست مسترد کر دی گئی تھی۔ طالب علم غیر حاضر شمار ہوگا۔'
                                    : 'Leave request was denied. Student is marked absent on this date.')
                                : (urdu ? 'طالب علم اس تاریخ کو مدرسہ میں غیر حاضر تھا۔' : 'Child did not attend Madrassa on this date.'),
                            style: TextStyle(fontSize: 12, color: c.textSecondary, fontFamily: noori),
                          ),
                        ]),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                _buildParentReplyStatusRow(context, dateStr, statusData, withButton: replyButton),
              ],
            ],
          );
        }
      }
    }

    final hijri = IslamicCalendarHelper.fromGregorian(_selectedDate).format(isUrdu: urdu);
    final dayText = urdu ? '${_selectedDate.day} ${_formatMonth(_selectedDate)}' : DateFormat('EEE d MMM').format(_selectedDate);
    return MadrassaCard(
      icon: Icons.event_note_rounded,
      title: context.t('Daily Details'),
      subtitle: '$dayText  ·  $hijri',
      child: content,
    );
  }

  Widget _buildStatusInfoRow({required IconData icon, required Color color, required String title, required String subtitle}) {
    final c = context.comfort;
    final noori = context.isUrdu ? 'Noori' : null;
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(color: color.withValues(alpha: 0.12), shape: BoxShape.circle),
          child: Icon(icon, color: color, size: 19),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamily: noori, fontFamilyFallback: const ['Noori'])),
              const SizedBox(height: 2),
              Text(subtitle, style: TextStyle(fontSize: 12, color: c.textMuted, fontFamily: noori, fontFamilyFallback: const ['Noori'])),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReminders({
    required bool isPtm,
    required bool needsReply,
    required String leaveStatus,
    required String attendanceStatus,
    required List<Map<String, dynamic>> holidaysData,
    String? dateStr,
  }) {
    final now = DateTime.now();
    final todayZero = DateTime(now.year, now.month, now.day);
    final tomorrowZero = todayZero.add(const Duration(days: 1));

    // 1. Holiday detection for today, tomorrow, or upcoming 7 days
    Map<String, dynamic>? todayHoliday;
    Map<String, dynamic>? tomorrowHoliday;
    final upcomingHolidays = <Map<String, dynamic>>[];

    for (final h in holidaysData) {
      final rawDate = h['date'];
      final hDate = rawDate is DateTime ? rawDate : _parseDateTime(rawDate);
      final hZero = DateTime(hDate.year, hDate.month, hDate.day);
      if (hZero == todayZero) {
        todayHoliday = h;
      } else if (hZero == tomorrowZero) {
        tomorrowHoliday = h;
      } else if (hZero.isAfter(tomorrowZero) && hZero.isBefore(todayZero.add(const Duration(days: 7)))) {
        upcomingHolidays.add({...h, 'dateTime': hDate});
      }
    }

    final reminders = <Widget>[];

    // Today's Holiday Announcement
    if (todayHoliday != null) {
      final holidayName = todayHoliday['name']?.toString() ?? 'Holiday';
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'آج مدرسہ بند ہے (تعطیل)' : 'Madrassa Closed Today',
        body: context.isUrdu
            ? 'مدرسہ آج "$holidayName" کے باعث بند رہے گا۔'
            : 'Madrassa is closed today due to "$holidayName".',
        icon: Icons.beach_access_rounded,
        color: context.comfort.info,
        isUrgent: true,
      ));
    }

    // Tomorrow's Holiday Notice
    if (tomorrowHoliday != null) {
      final holidayName = tomorrowHoliday['name']?.toString() ?? 'Holiday';
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'کل تعطیل کا پیشگی نوٹس' : 'Holiday Notice (Tomorrow)',
        body: context.isUrdu
            ? 'مدرسہ کل "$holidayName" کے باعث بند رہے گا۔'
            : 'Madrassa will remain closed tomorrow due to "$holidayName".',
        icon: Icons.event_busy_rounded,
        color: context.comfort.warning,
        isUrgent: true,
      ));
    }

    // Upcoming Holidays in next 7 days
    for (final h in upcomingHolidays) {
      final holidayName = h['name']?.toString() ?? 'Holiday';
      final hDate = h['dateTime'] as DateTime;
      final dateFormatted = context.isUrdu
          ? '${hDate.day} ${_formatMonth(hDate)}'
          : DateFormat('EEEE, d MMM').format(hDate);
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'تعطیل کا پیشگی نوٹس' : 'Upcoming Holiday Notice',
        body: context.isUrdu
            ? 'مدرسہ $dateFormatted کو "$holidayName" کے باعث بند رہے گا۔'
            : 'Madrassa will be closed on $dateFormatted due to "$holidayName".',
        icon: Icons.campaign_rounded,
        color: context.comfort.info,
      ));
    }

    // PTM Meeting Reminder
    if (isPtm) {
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'آج سرپرست اساتذہ میٹنگ (PTM)' : 'Parent-Teacher Meeting Today',
        body: context.isUrdu
            ? 'آج پی ٹی ایم ہے۔ اپنے بچے کی حفظ و تعلیم کی پیشرفت کے لیے مدرسہ ضرور تشریف لائیں۔'
            : 'Today is PTM day. Please visit the Madrassa to discuss your child\'s Quranic progress.',
        icon: Icons.groups_rounded,
        color: context.comfort.warning,
        isUrgent: true,
      ));
    }

    // Parent Reply Needed
    if (needsReply) {
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'استاد کے پیغام کا جواب درکار ہے' : 'Teacher Message Reply Needed',
        body: context.isUrdu
            ? 'بچے کی روزانہ کی پڑھائی اور حاضری پر استاد کو جوابی تاثرات بھیجیں۔'
            : 'Please send your reply/feedback to the teacher\'s daily report message.',
        icon: Icons.mark_chat_unread_rounded,
        color: context.comfort.brand,
        actionLabel: context.isUrdu ? 'جواب دیں' : 'Reply Now',
        onAction: dateStr != null ? () => _showSendReplyDialog(context, dateStr) : null,
      ));
    }

    // Leave Denied — only warn "Marked absent" when the student really is absent
    // (not if the teacher later marked them present or granted leave).
    final normLeaveStatus = leaveStatus.toLowerCase().trim();
    final normAttStatus = attendanceStatus.toLowerCase().trim();
    if ((normLeaveStatus == 'denied' || normLeaveStatus == 'declined') &&
        normAttStatus != 'present' &&
        normAttStatus != 'leave') {
      reminders.add(_reminderCard(
        title: context.isUrdu ? 'درخواست رخصت مسترد' : 'Leave Request Denied',
        body: context.isUrdu
            ? '${studentData['name'] ?? 'طالب علم'} کی رخصت کی درخواست منظور نہیں ہو سکی۔ وہ غائب شمار ہوں گے۔'
            : 'Your leave request for ${studentData['name'] ?? 'the student'} was not approved. Marked absent.',
        icon: Icons.error_outline_rounded,
        color: context.comfort.danger,
      ));
    }

    if (reminders.isEmpty) return const SizedBox.shrink();

    return Column(
      children: reminders,
    );
  }

  Widget _reminderCard({
    required String title,
    required String body,
    required IconData icon,
    required Color color,
    bool isUrgent = false,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    // Theme tone instead of the caller's fixed palette colour: red-ish means a
    // problem, urgent means needs action, anything else is information.
    final c = context.comfort;
    final hsv = HSVColor.fromColor(color);
    final redHue = hsv.hue < 20 || hsv.hue > 340;
    final tone = redHue ? c.danger : (isUrgent ? c.warning : c.brand);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: MadrassaCard(
        tone: tone,
        icon: icon,
        title: title,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(body, style: TextStyle(fontSize: 13, height: 1.45, color: c.textSecondary, fontFamily: context.isUrdu ? 'Noori' : null)),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: tone, foregroundColor: c.onBrand, visualDensity: VisualDensity.compact),
                onPressed: onAction,
                icon: const Icon(Icons.reply_rounded, size: 16),
                label: Text(actionLabel, style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  String _requestStatusFilter = 'all';

  void _showEnlargedPhotoDialog(BuildContext context, String? photoUrl, String name) {
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Align(
              alignment: Alignment.topRight,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white, size: 30),
                onPressed: () => Navigator.pop(ctx),
              ),
            ),
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: () {
                final str = photoUrl?.toString().trim();
                final bytes = ImageUploadService.decodeBase64ToBytes(str);
                if (bytes != null) {
                  return Image.memory(bytes, fit: BoxFit.contain, width: 300, height: 300);
                } else if (str != null && str.startsWith('http')) {
                  return Image.network(str, fit: BoxFit.contain, width: 300, height: 300);
                }
                return Container(
                  width: 250,
                  height: 250,
                  color: context.comfort.brand,
                  alignment: Alignment.center,
                  child: Text(
                    name.isNotEmpty ? name[0] : '?',
                    style: TextStyle(color: context.comfort.onBrand, fontSize: 80, fontWeight: FontWeight.bold),
                  ),
                );
              }(),
            ),
            const SizedBox(height: 12),
            Text(
              name,
              style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
  }

  void _showDownloadReportDialog(
    BuildContext context,
    MadrassaConfig displayConfig,
    Map<String, dynamic> studentData,
    List<dynamic> monthLogs,
    List<DateTime> holidays,
  ) {
    int selectedYear = _selectedYear;
    int selectedMonth = _selectedMonth;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return _urduSafe(GmwfDialog(
              icon: Icons.picture_as_pdf_rounded,
              title: context.isUrdu ? 'رپورٹ ڈاؤن لوڈ کریں' : 'Download Monthly Report',
              maxWidth: 420,
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    context.isUrdu ? 'براہ کرم جس مہینے کی رپورٹ چاہتے ہیں وہ منتخب کریں:' : 'Select the month for your download:',
                    style: TextStyle(fontSize: 13, color: context.comfort.textMuted),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      DropdownButton<int>(
                        value: selectedMonth,
                        items: List.generate(12, (index) {
                          final m = index + 1;
                          final monthName = DateFormat('MMMM').format(DateTime(selectedYear, m));
                          return DropdownMenuItem(value: m, child: Text(monthName));
                        }),
                        onChanged: (val) {
                          if (val != null) setDialogState(() => selectedMonth = val);
                        },
                      ),
                      const SizedBox(width: 16),
                      DropdownButton<int>(
                        value: selectedYear,
                        items: [DateTime.now().year - 1, DateTime.now().year, DateTime.now().year + 1].map((y) {
                          return DropdownMenuItem(value: y, child: Text('$y'));
                        }).toList(),
                        onChanged: (val) {
                          if (val != null) setDialogState(() => selectedYear = val);
                        },
                      ),
                    ],
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(context.isUrdu ? 'منسوخ' : 'Cancel'),
                ),
                GmwfPrimaryButton(
                  label: 'PDF Download',
                  icon: Icons.picture_as_pdf_rounded,
                  onPressed: () {
                    Navigator.pop(ctx);
                    AppToast.showSnackBar(context, 
                      SnackBar(content: Text(context.t('Preparing your PDF report...')), backgroundColor: context.comfort.brand),
                    );
                    MadrassaReportHelper.exportIndividualPdf(
                      config: displayConfig,
                      studentId: widget.studentId,
                      studentData: studentData,
                      logs: monthLogs,
                      holidays: holidays,
                    );
                  },
                ),
              ],
            ));
          },
        );
      },
    );
  }

  Map<String, dynamic> _calculateEstimationData(List<dynamic> allLogs) {
    // Lines here = the sum of each day's NEW lines (MadrassaHifzProgress.dayLines), from the
    // logs this screen has and from the device's log box (whichever holds more days); total =
    // before joining + that ("Hifz completed" = all 8,640). The running counter is not used.
    int sumOfSabakLines = 0;
    for (final doc in allLogs) {
      final rawData = _logDocData(doc);
      final studentLog = _asStringMap(rawData?[widget.studentId]);
      if (studentLog != null) {
        final iso = (rawData?['dateKey'] ?? (doc is DocumentSnapshot ? doc.id : rawData?['id']) ?? '').toString();
        sumOfSabakLines += MadrassaHifzProgress.dayLines(MadrassaHifzProgress.dayOfLogKey(iso), studentLog);
      }
    }
    final effectiveCurrentLines =
        math.max(sumOfSabakLines, MadrassaHifzProgress.hereOf(studentData, studentId: widget.studentId));
    final totalMemorized = MadrassaHifzProgress.total(studentData, effectiveCurrentLines);

    final dynamic joinField = studentData['joinDate'];
    DateTime? joinDate;
    if (joinField is Timestamp) {
      joinDate = joinField.toDate();
    } else if (joinField is String) {
      joinDate = DateTime.tryParse(joinField);
    }
    final daysSinceJoin = (joinDate != null) ? DateTime.now().difference(joinDate).inDays : 0;
    final overallAvg = daysSinceJoin > 0 ? totalMemorized / daysSinceJoin : 0.0;

    final studentStatus = (studentData['status']?.toString() ?? 'active').toLowerCase().trim();
    final bool isStatusOnLeave = studentStatus == 'leave' ||
        studentStatus == 'on_leave' ||
        studentStatus == 'archived' ||
        studentStatus == 'left' ||
        studentStatus == 'dropped' ||
        studentStatus == 'inactive';

    double recentDailyRate = 0.0;
    bool hasActiveRecentPace = false;
    try {
      // Recent pace = new lines of the last 4 weeks of logs ÷ the days in that window
      // (MadrassaHifzProgress.dayLines; the running counter's differences went wrong).
      final days = <MapEntry<DateTime, int>>[];
      for (final doc in allLogs) {
        final id = _logDocId(doc);
        final date = DateTime.tryParse(MadrassaHifzProgress.dayOfLogKey(id));
        if (date == null) continue;
        final rawData = _logDocData(doc);
        final studentLog = _asStringMap(rawData?[widget.studentId]);
        if (studentLog != null) {
          days.add(MapEntry(date, MadrassaHifzProgress.dayLines(MadrassaHifzProgress.dayOfLogKey(id), studentLog)));
        }
      }
      if (days.length >= 2) {
        days.sort((a, b) => a.key.compareTo(b.key));
        final latest = days.last.key;
        final from = latest.subtract(const Duration(days: 27));
        final inWindow = days.where((d) => !d.key.isBefore(from)).toList();
        final span = latest.difference(inWindow.first.key).inDays + 1;
        final sum = inWindow.fold<int>(0, (a, d) => a + d.value);
        if (span >= 7) {
          final pace = sum / span;
          if (pace >= 0.3) {
            recentDailyRate = pace;
            hasActiveRecentPace = true;
          }
        }
      }
    } catch (_) {}

    final remainingLines = (8640 - totalMemorized).clamp(0, 8640);
    final double effectiveRate = isStatusOnLeave ? 0.0 : (hasActiveRecentPace ? recentDailyRate : overallAvg);
    final bool isPaused = isStatusOnLeave;
    final bool isLowPace = !isPaused && effectiveRate < 1.0;

    final int? estimatedDays = (!isPaused && effectiveRate >= 0.1 && remainingLines > 0)
        ? (remainingLines / effectiveRate).ceil()
        : null;

    String estCompletionStr;
    if (isPaused) {
      estCompletionStr = context.isUrdu ? 'رخصت (رفتار رکی ہوئی ہے)' : 'Paused (On Leave)';
    } else if (isLowPace) {
      estCompletionStr = context.isUrdu ? 'ابتدائی رفتار' : 'Building Pace';
    } else if (estimatedDays != null) {
      final completionDate = DateTime.now().add(Duration(days: estimatedDays.clamp(1, 1095)));
      estCompletionStr = DateFormat('MMM yyyy').format(completionDate);
    } else {
      estCompletionStr = '—';
    }

    final double paceWeekly = effectiveRate * 7;
    final double daysRemainingDouble = (estimatedDays ?? 0).toDouble();

    return {
      'totalMemorized': totalMemorized,
      'recentDailyRate': effectiveRate,
      'remainingLines': remainingLines,
      'estimatedDays': estimatedDays,
      'estCompletionStr': estCompletionStr,
      'paceWeekly': paceWeekly,
      'daysRemaining': daysRemainingDouble,
      'overallAvg': overallAvg,
      'isPaused': isPaused,
      'isLowPace': isLowPace,
    };
  }

  // ignore: unused_element
  void _showAccountMenu(BuildContext context) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: borderColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Icon(Icons.settings_rounded, color: context.comfort.brand),
                  const SizedBox(width: 12),
                  Text(
                    context.isUrdu ? 'اکاؤنٹس اور خصوصیات' : 'Accounts & Settings',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: textPrimary,
                      fontFamily: context.isUrdu ? 'Noori' : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (widget.allDocs.length > 1) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    context.isUrdu ? 'طالب علم منتخب کریں:' : 'Switch Student:',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: textMuted),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.allDocs.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (ctx, i) {
                      final doc = widget.allDocs[i];
                      final d = doc is Map ? Map<String, dynamic>.from(doc) : (doc is DocumentSnapshot ? (doc.data() as Map<String, dynamic>?) ?? {} : <String, dynamic>{});
                      final selected = i == widget.selectedIndex;
                      return ChoiceChip(
                        selected: selected,
                        selectedColor: context.comfort.brand,
                        backgroundColor: context.comfort.surface,
                        side: BorderSide(color: borderColor),
                        label: Text(
                          d['name'] ?? 'Student ${i + 1}',
                          style: TextStyle(color: selected ? context.comfort.onBrand : textPrimary),
                        ),
                        onSelected: (_) {
                          Navigator.pop(ctx);
                          widget.onStudentChanged(i);
                        },
                      );
                    },
                  ),
                ),
                Divider(height: 24, color: dividerColor),
              ],
              ListTile(
                leading: Icon(Icons.edit_note_rounded, color: context.comfort.brand),
                title: Text(context.t('Edit Account Details'), style: TextStyle(color: textPrimary)),
                onTap: () {
                  Navigator.pop(ctx);
                  _showEditGuardianInfoDialog(context);
                },
              ),
              ListTile(
                leading: Icon(Icons.lock_reset_rounded, color: context.comfort.brand),
                title: Text(context.t('Change Password'), style: TextStyle(color: textPrimary)),
                onTap: () {
                  Navigator.pop(ctx);
                  _showChangePasswordDialog(context);
                },
              ),
              ListTile(
                leading: Icon(Icons.language_rounded, color: context.comfort.brand),
                title: Text(context.isUrdu ? 'English میں تبدیل کریں' : 'اردو میں تبدیل کریں', style: TextStyle(color: textPrimary)),
                onTap: () {
                  Navigator.pop(ctx);
                  final newLang = context.isUrdu ? 'en' : 'ur';
                  try {
                    Provider.of<MadrassaLanguageProvider>(context, listen: false).setLanguage(newLang);
                  } catch (_) {}
                },
              ),
              if (widget.onLogout != null) ...[
                Divider(color: dividerColor),
                ListTile(
                  title: GmwfLogoutMenuRow(urdu: context.isUrdu),
                  onTap: () {
                    Navigator.pop(ctx);
                    widget.onLogout!();
                  },
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  // ── New Helper Methods for Redesigned Layout ──────────────────────────────

  Widget _buildNearingCompletionBanner(int currentTotalLines, String studentName) {
    final remaining = 8640 - currentTotalLines;
    if (currentTotalLines < 8000 || currentTotalLines >= 8640) return const SizedBox();
    final c = context.comfort;
    final urdu = context.isUrdu;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: MadrassaCard(
        tone: c.success,
        icon: Icons.auto_awesome_rounded,
        title: urdu ? 'ماشاء اللہ!' : 'MashaAllah!',
        child: Text(
          urdu
              ? (isNazraStudent
                  ? '$studentName ناظرہ مکمل ہونے کے قریب ہیں — صرف $remaining لائنیں باقی ہیں!'
                  : '$studentName حفظ مکمل ہونے کے قریب ہیں — صرف $remaining لائنیں باقی ہیں!')
              : (isNazraStudent
                  ? '$studentName is nearing Nazra completion — only $remaining lines remaining!'
                  : '$studentName is nearing Hifz completion — only $remaining lines remaining!'),
          style: TextStyle(fontSize: 13, height: 1.45, color: c.textSecondary, fontFamily: urdu ? 'Noori' : null, fontFamilyFallback: const ['Noori']),
        ),
      ),
    );
  }

  /// The fee card (guardian home and Fees page). Look only: the figures are the fee logic's
  /// (`fee`) and the saved payment of the month (same cached read as before).
  Widget _buildFeeSummaryCompact({
    required double due,
    required double totalSavings,
    required double baseFee,
    required Map<String, dynamic> fee,
    MadrassaConfig? config,
    VoidCallback? onOpenStatement,
  }) {
    final payment = MadrassaLocalStorage.getFeePaymentCached(widget.branchId, _selectedYear, _selectedMonth, widget.studentId);
    return GuardianFeeCard(
      year: _selectedYear,
      month: _selectedMonth,
      due: due,
      totalSavings: totalSavings,
      baseFee: baseFee,
      fee: fee,
      payment: payment,
      config: config,
      onOpenStatement: onOpenStatement,
    );
  }

  Widget _buildQuranProgressCard({
    required int currentTotalLines,
    required int monthGain,
    required double paceWeekly,
    required double overallPace,
    required double daysRemaining,
    required String estCompletionStr,
    required Map<String, dynamic> selectedDateLog,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final currentPara = math.min(30, (currentTotalLines / 288).floor() + 1);
    final linesInPara = currentTotalLines % 288;
    final pageInPara = math.min(16, (linesInPara / 18).floor() + 1);
    final pct = ((currentTotalLines / 8640) * 100).clamp(0.0, 100.0);
    final onLeave = selectedDateLog['attendance'] == 'leave' || selectedDateLog['attendance'] == 'leave_requested';

    final paceValue = onLeave
        ? (urdu ? 'رکی ہوئی' : 'Paused')
        : (paceWeekly > 0
            ? (urdu ? '${paceWeekly.toStringAsFixed(1)} لائنیں / ہفتہ' : '${paceWeekly.toStringAsFixed(1)} lines / week')
            : (urdu ? 'ابھی شروع' : 'Just starting'));
    final paceNote = onLeave
        ? (urdu ? 'رخصت پر' : 'On leave')
        : (overallPace > 0 ? (urdu ? 'اوسط ${overallPace.toStringAsFixed(1)} لائنیں روزانہ' : 'Avg ${overallPace.toStringAsFixed(1)} lines a day') : null);
    final String etaValue;
    if (onLeave) {
      etaValue = urdu ? 'رکی ہوئی' : 'Paused';
    } else if (daysRemaining <= 0 || overallPace < 0.1) {
      etaValue = urdu ? 'ابھی معلوم نہیں' : 'Not known yet';
    } else if (daysRemaining < 365) {
      etaValue = urdu ? '${(daysRemaining / 30).toStringAsFixed(1)} مہینے' : '${(daysRemaining / 30).toStringAsFixed(1)} months';
    } else {
      final yrs = math.min(3.0, daysRemaining / 365);
      etaValue = urdu ? '${yrs.toStringAsFixed(1)} سال' : '${yrs.toStringAsFixed(1)} years';
    }

    return MadrassaCard(
      icon: Icons.menu_book_rounded,
      title: urdu ? 'قرآن مجید' : 'Quran Majeed',
      subtitle: isNazraStudent ? (urdu ? 'ناظرہ کی پیش رفت' : 'Nazra progress') : (urdu ? 'حفظ کی پیش رفت' : 'Hifz progress'),
      onTap: () => _changeTab(2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          SizedBox(
            width: 64,
            height: 64,
            child: Stack(alignment: Alignment.center, children: [
              SizedBox(
                width: 64,
                height: 64,
                child: CircularProgressIndicator(value: pct / 100, strokeWidth: 6, backgroundColor: c.surfaceSunken, color: c.brand),
              ),
              Text('${pct.toStringAsFixed(0)}%', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: c.textPrimary)),
            ]),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                urdu ? '$currentTotalLines / 8640 لائنیں' : '$currentTotalLines / 8640 lines',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: c.textPrimary, fontFamily: urdu ? 'Noori' : null),
              ),
              Text(
                urdu ? 'پارہ $currentPara  ·  صفحہ $pageInPara' : 'Para $currentPara  ·  Page $pageInPara',
                style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: urdu ? 'Noori' : null),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: c.successBg, borderRadius: BorderRadius.circular(10)),
                child: Text(
                  urdu ? '+$monthGain لائنیں اس مہینے' : '+$monthGain lines this month',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.success, fontFamily: urdu ? 'Noori' : null),
                ),
              ),
            ]),
          ),
        ]),
        // The 30 paras at a glance (user, 2026-12-18: "Quran progress the parent can see"):
        // filled = finished, outlined = being learnt now. Plus today's Sabak with its para.
        if (!isNazraStudent) ...[
          const SizedBox(height: 12),
          Row(children: [
            Text(
              urdu
                  ? '${math.min(30, currentTotalLines ~/ 288)} / 30 پارے مکمل'
                  : '${math.min(30, currentTotalLines ~/ 288)} of 30 paras done',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.textSecondary, fontFamily: urdu ? 'Noori' : null),
            ),
            const Spacer(),
            if ((selectedDateLog['sabakLines'] as num? ?? 0) > 0)
              Text(
                () {
                  final l = (selectedDateLog['sabakLines'] as num).toInt();
                  final p = int.tryParse(selectedDateLog['sabakPara']?.toString() ?? '') ?? 0;
                  if (urdu) return p > 0 ? 'آج: پارہ $p، $l لائنیں' : 'آج: $l لائنیں';
                  return p > 0 ? 'Today: Para $p, $l lines' : 'Today: $l lines';
                }(),
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.brand, fontFamily: urdu ? 'Noori' : null),
              ),
          ]),
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, box) {
            const gap = 2.0;
            final w = (box.maxWidth - gap * 14) / 15;
            Widget cell(int para) {
              final done = currentTotalLines >= para * 288;
              final now = !done && para == currentPara;
              return Tooltip(
                message: urdu ? 'پارہ $para' : 'Para $para',
                child: Container(
                  width: w,
                  height: 14,
                  decoration: BoxDecoration(
                    color: done ? c.brand : (now ? c.brand.withValues(alpha: 0.25) : c.surfaceSunken),
                    borderRadius: BorderRadius.circular(3),
                    border: now ? Border.all(color: c.brand) : null,
                  ),
                ),
              );
            }

            return Column(children: [
              for (final rowStart in const [1, 16]) ...[
                if (rowStart == 16) const SizedBox(height: gap),
                Row(children: [
                  for (var p = rowStart; p < rowStart + 15; p++) ...[if (p > rowStart) const SizedBox(width: gap), cell(p)],
                ]),
              ],
            ]);
          }),
        ],
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: MadrassaMetric(icon: Icons.speed_rounded, label: context.t('Weekly Pace'), value: paceValue, note: paceNote)),
          const SizedBox(width: 8),
          Expanded(
            child: MadrassaMetric(
              icon: Icons.flag_rounded,
              label: context.t('Est. Completion'),
              value: etaValue,
              note: onLeave ? null : estCompletionStr,
            ),
          ),
        ]),
      ]),
    );
  }

  // ── Parents' home (reimagined 2026-11-21) ─────────────────────────────────
  // Same look as the teacher screens: theme colours (GMWF / Nexus / Twilight,
  // light or dark), flat bordered cards, small radius, no heavy gradients.
  // A parent sees at once how the child did today and what to do next.

  BoxDecoration _homeCard(BuildContext context) {
    final c = context.comfort;
    return BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.border));
  }

  Widget _homeTitle(BuildContext context, String text, {IconData? icon, Widget? trailing}) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(children: [
        if (icon != null) ...[Icon(icon, size: 18, color: c.brand), const SizedBox(width: 8)],
        Expanded(
          child: Text(text,
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamily: context.isUrdu ? 'Noori' : null)),
        ),
        ?trailing,
      ]),
    );
  }

  Widget _homeAvatar(BuildContext context, Map<String, dynamic> data, double size) {
    final c = context.comfort;
    final name = (data['name'] ?? data['fullName'] ?? '').toString();
    final raw = (data['photoBase64'] ?? data['photoUrl'] ?? data['photo'] ?? data['image'] ?? data['studentPhotoBase64'])?.toString().trim();
    final bytes = ImageUploadService.decodeBase64ToBytes(raw);
    final urduName = RegExp(r'[\u0600-\u06FF]').hasMatch(name);
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.brandSoft, shape: BoxShape.circle),
      // A Nastaliq letter sits low in a circle: Urdu names get a person icon.
      child: urduName || name.isEmpty
          ? Icon(Icons.person_rounded, size: size * 0.55, color: c.brand)
          : Text(name.characters.first,
          textAlign: TextAlign.center,
          strutStyle: StrutStyle(fontSize: size * 0.42, height: 1, forceStrutHeight: true),
          style: TextStyle(color: c.brand, fontWeight: FontWeight.w700, fontSize: size * 0.42, height: 1, fontFamilyFallback: const ['Noori'])),
    );
    if (bytes != null) {
      return ClipOval(child: Image.memory(bytes, width: size, height: size, fit: BoxFit.cover, cacheWidth: (size * 3).round(), errorBuilder: (_, _, _) => letter));
    }
    if (raw != null && raw.startsWith('http')) {
      return ClipOval(child: Image.network(raw, width: size, height: size, fit: BoxFit.cover, errorBuilder: (_, _, _) => letter));
    }
    return letter;
  }

  /// Child header: photo, name, program and roll, the child switcher (when there
  /// are several children) and the monthly report button.
  Widget _buildParentHeader(
    BuildContext context, {
    required MadrassaConfig displayConfig,
    required List<dynamic> monthLogs,
    required List<DateTime> holidays,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final name = (studentData['name'] ?? studentData['fullName'] ?? '').toString();
    final roll = (studentData['rollNumber'] ?? studentData['rollNo'] ?? '').toString().trim();
    final session = (studentData['session'] ?? '').toString().toLowerCase();
    final sessionText = session == 'evening' ? (urdu ? 'شام' : 'Evening') : (session == 'night' ? (urdu ? 'رات' : 'Night') : (urdu ? 'صبح' : 'Morning'));
    final sub = [
      isNazraStudent ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz'),
      if (roll.isNotEmpty) '${urdu ? 'رول' : 'Roll'} $roll',
      sessionText,
    ].join('  ·  ');

    Map<String, dynamic> docData(dynamic d) =>
        d is Map ? Map<String, dynamic>.from(d) : (d is DocumentSnapshot ? (d.data() as Map<String, dynamic>?) ?? {} : <String, dynamic>{});

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: _homeCard(context),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          GestureDetector(
            onTap: () => _showEnlargedPhotoDialog(context, (studentData['photoBase64'] ?? studentData['photoUrl'])?.toString(), name),
            child: _homeAvatar(context, studentData, 52),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  strutStyle: const StrutStyle(fontSize: 17, height: 1.4, forceStrutHeight: true),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamilyFallback: const ['Noori'])),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(fontSize: 12, color: c.textMuted, fontFamily: urdu ? 'Noori' : null)),
            ]),
          ),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: c.brand,
              side: BorderSide(color: c.border),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            onPressed: () => _showDownloadReportDialog(context, displayConfig, studentData, monthLogs, holidays),
            icon: const Icon(Icons.download_rounded, size: 16),
            label: Text(urdu ? 'رپورٹ' : 'Report', style: TextStyle(fontFamily: urdu ? 'Noori' : null)),
          ),
        ]),
        if (widget.allDocs.length > 1) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 36,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: widget.allDocs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final d = docData(widget.allDocs[i]);
                final on = i == widget.selectedIndex;
                return InkWell(
                  borderRadius: BorderRadius.circular(18),
                  onTap: on ? null : () => widget.onStudentChanged(i),
                  child: Container(
                    padding: const EdgeInsetsDirectional.fromSTEB(4, 4, 12, 4),
                    decoration: BoxDecoration(
                      color: on ? c.brandSoft : c.surface,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: on ? c.brand : c.border),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      _homeAvatar(context, d, 26),
                      const SizedBox(width: 6),
                      Text((d['name'] ?? '').toString(),
                          style: TextStyle(
                              fontSize: 13, fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                              color: on ? c.brand : c.textSecondary, fontFamilyFallback: const ['Noori'])),
                    ]),
                  ),
                );
              },
            ),
          ),
        ],
      ]),
    );
  }

  String _ratioText(String? r) {
    final urdu = context.isUrdu;
    switch (r) {
      case '1/4':
        return urdu ? 'پاؤ' : 'Pao';
      case '1/2':
        return urdu ? 'نصف' : 'Nisf';
      case '3/4':
        return urdu ? 'ثلاثہ' : 'Salasa';
      case '1':
        return urdu ? 'پورا پارہ' : 'Full para';
      case 'nahi_sunaya':
        return urdu ? 'نہیں سنایا' : 'Not heard';
    }
    return '';
  }

  /// The day at a glance: attendance, the marks, today's lesson and the actions
  /// a parent may need (reply, request leave, PTM).
  Widget _buildTodayCard(
    BuildContext context, {
    required Map<String, dynamic> log,
    required bool isHoliday,
    required bool isBeforeJoin,
    required bool isFuture,
    required bool isPtmDay,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final isToday = DateUtils.isSameDay(_selectedDate, DateTime.now());
    final dateText = isToday
        ? (urdu ? 'آج' : 'Today')
        : DateFormat(urdu ? 'd MMM' : 'EEE d MMM').format(_selectedDate);
    final att = (log['attendance'] ?? '').toString().toLowerCase().trim();
    final late = log['isLate'] == true || log['timing'] == 'late';
    final arrival = log['arrivalTime']?.toString();
    final rawLeave = (log['leaveStatus'] ?? '').toString().toLowerCase().trim();
    final leavePending = att == 'leave_requested' && (rawLeave.isEmpty || rawLeave == 'pending');
    final leaveDenied = rawLeave == 'denied' || rawLeave == 'declined';
    final replied = log['parentReplied'] == true;
    final uniform = log['uniform'] == true || log['uniform'] == 'leave';
    final isSunday = _selectedDate.weekday == DateTime.sunday;

    final studentStatus = (studentData['status']?.toString() ?? 'active').toLowerCase().trim();
    final readOnly = !const {'active', ''}.contains(studentStatus);

    // 1. The main line
    late final IconData mainIcon;
    late final Color mainColor;
    late final String mainText;
    String? mainSub;
    if (isBeforeJoin) {
      mainIcon = Icons.info_outline_rounded;
      mainColor = c.textMuted;
      mainText = urdu ? 'اس دن داخلہ نہیں ہوا تھا' : 'Not enrolled yet on this day';
    } else if (isHoliday || isSunday) {
      mainIcon = Icons.beach_access_rounded;
      mainColor = c.info;
      mainText = urdu ? 'چھٹی' : 'Holiday';
      mainSub = isSunday ? (urdu ? 'اتوار' : 'Sunday') : null;
    } else if (att == 'present') {
      mainIcon = Icons.check_circle_rounded;
      mainColor = late ? c.warning : c.success;
      mainText = late ? (urdu ? 'حاضر — دیر سے آئے' : 'Present — came late') : (urdu ? 'حاضر — وقت پر' : 'Present — on time');
      mainSub = late && arrival != null && arrival.isNotEmpty ? (urdu ? 'آمد: $arrival' : 'Arrived $arrival') : null;
    } else if (att == 'leave') {
      mainIcon = Icons.event_available_rounded;
      mainColor = c.info;
      mainText = urdu ? 'رخصت (منظور شدہ)' : 'On leave (approved)';
    } else if (leavePending) {
      mainIcon = Icons.hourglass_top_rounded;
      mainColor = c.warning;
      mainText = urdu ? 'رخصت کی درخواست — منظوری کا انتظار' : 'Leave requested — waiting for the teacher';
    } else if (att == 'absent') {
      mainIcon = Icons.cancel_rounded;
      mainColor = c.danger;
      mainText = leaveDenied ? (urdu ? 'غیر حاضر — رخصت منظور نہیں ہوئی' : 'Absent — leave not approved') : (urdu ? 'غیر حاضر' : 'Absent');
    } else if (isFuture) {
      mainIcon = Icons.schedule_rounded;
      mainColor = c.textMuted;
      mainText = urdu ? 'آنے والا دن' : 'Upcoming day';
    } else {
      mainIcon = Icons.schedule_rounded;
      mainColor = c.textMuted;
      mainText = urdu ? 'ابھی حاضری نہیں لگی' : 'Attendance not marked yet';
    }

    Widget chip(IconData icon, String text, Color color, {bool on = true}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: on ? color.withValues(alpha: 0.12) : c.surfaceSunken,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: on ? color : c.textMuted),
            const SizedBox(width: 6),
            Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: on ? color : c.textMuted, fontFamily: urdu ? 'Noori' : null)),
          ]),
        );

    // 2. Today's lesson
    final lessonLines = <String>[];
    if (att == 'present') {
      final sabak = (log['sabakLines'] as num?)?.toInt() ?? int.tryParse(log['sabakLines']?.toString() ?? '') ?? 0;
      // The new lesson's para (user, 2026-12-18), when the teacher wrote it.
      final sabakPara = int.tryParse(log['sabakPara']?.toString() ?? '') ?? 0;
      if (sabak > 0) {
        lessonLines.add(sabakPara > 0
            ? (urdu ? 'سبق: پارہ $sabakPara، $sabak لائنیں' : 'Sabak: Para $sabakPara, $sabak lines')
            : (urdu ? 'سبق: $sabak لائنیں' : 'Sabak: $sabak lines'));
      }
      if (isNazraStudent) {
        final rp = int.tryParse(log['rukuPara']?.toString() ?? '') ?? 0;
        final r = log['ruku']?.toString();
        if (rp > 0 && r != null && r != '-') lessonLines.add(urdu ? 'رکوع: پارہ $rp، $r' : 'Ruku: Para $rp, $r');
        final q = log['qaidaSabak']?.toString();
        if (q != null && q.isNotEmpty && q != '-' && q != '0') {
          lessonLines.add(q == 'completed' ? (urdu ? 'قاعدہ مکمل' : 'Qaida complete') : (urdu ? 'قاعدہ: تختی $q' : 'Qaida: lesson $q'));
        }
      } else {
        for (final (label, pk, rk) in [
          (urdu ? 'سبقی' : 'Sabqi', 'sabkiPara', 'sabkiRatio'),
          (urdu ? 'منزل' : 'Manzil', 'manzilPara', 'manzilRatio'),
        ]) {
          final p = int.tryParse(log[pk]?.toString() ?? '') ?? 0;
          final r = log[rk]?.toString();
          if (r == 'nahi_sunaya') {
            lessonLines.add('$label: ${_ratioText(r)}');
          } else if (p > 0) {
            lessonLines.add('$label: ${urdu ? 'پارہ' : 'Para'} $p ${_ratioText(r)}');
          }
        }
      }
    }

    // 3. Actions
    final dateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final canAct = !readOnly && widget.isParentView && !isBeforeJoin;
    // A reply: only for today's entry and only once (user, 2026-12-08).
    final replyRefusal = replied ? ReplyRefusal.alreadySent : _replyRefusal(dateStr);
    final replyDay = canAct && (att == 'present' || att == 'absent');
    // One tile per action, each with its own colour and a line saying what it does (user,
    // 2026-12-18: Reply showed twice and Leave looked like Reply). Same dialogs as before.
    final replyTileShown = replyDay &&
        (replyRefusal == null || (replyRefusal == ReplyRefusal.alreadySent && isToday));
    final ptmTileShown = canAct && isToday && isPtmDay && log['ptm'] == null && log['ptmRequestStatus'] == null;
    final leaveAsked = att == 'leave_requested' ||
        (log['leaveStatus']?.toString().toLowerCase() == 'pending' && log['isParentRequested'] == true);
    final actions = <GuardianAction>[
      if (replyDay && replyRefusal == null)
        GuardianAction(
          icon: Icons.chat_rounded,
          tone: c.brand,
          title: urdu ? 'استاد کو جواب دیں' : 'Reply to the teacher',
          subtitle: urdu
              ? 'استاد نے آج کا پیغام بھیجا ہے، اسے پڑھ کر جواب دیں۔'
              : 'The teacher sent today\'s message. Read it and answer.',
          onTap: () => _showSendReplyDialog(context, dateStr),
        ),
      if (replyDay && replyRefusal == ReplyRefusal.alreadySent && isToday)
        GuardianAction(
          icon: Icons.chat_rounded,
          tone: c.success,
          state: GuardianActionState.done,
          title: GuardianActionRules.replySentLabel(urdu: urdu),
          subtitle: urdu ? 'استاد کو آپ کا جواب مل گیا ہے۔' : 'The teacher has your answer for today.',
        ),
      if (replyDay && replyRefusal == ReplyRefusal.notToday && !isFuture)
        GuardianAction(
          icon: Icons.lock_clock_rounded,
          tone: c.textMuted,
          state: GuardianActionState.info,
          title: urdu ? 'جواب کا وقت گزر گیا' : 'Reply time is over',
          subtitle: GuardianActionRules.sameDayOnlyNote(urdu: urdu),
        ),
      if (canAct && leaveAsked)
        GuardianAction(
          icon: Icons.event_busy_rounded,
          tone: c.warning,
          state: GuardianActionState.waiting,
          title: urdu ? 'رخصت کی درخواست بھیج دی گئی' : 'Leave asked for',
          subtitle: urdu
              ? '${DateFormat('d MMM').format(_selectedDate)} · استاد کے فیصلے کا انتظار ہے۔'
              : '${DateFormat('EEE d MMM').format(_selectedDate)} · waiting for the teacher.',
        )
      else if (canAct && att != 'present' && att != 'leave' && !isHoliday && !isSunday)
        GuardianAction(
          icon: Icons.event_busy_rounded,
          tone: c.warning,
          title: urdu ? 'رخصت کی درخواست' : 'Ask for leave',
          subtitle: urdu
              ? 'بچہ مدرسہ نہیں آئے گا؟ استاد کو وجہ بتائیں۔'
              : 'Your child will not come? Tell the teacher why.',
          onTap: () {
            final now = DateTime.now();
            final today = DateTime(now.year, now.month, now.day);
            final target = _selectedDate.isBefore(today) ? today : _selectedDate;
            _showLeaveReasonDialog(context, widget.branchId, DateFormat('yyyy-MM-dd').format(target), widget.studentId);
          },
        ),
      // Only on the PTM day itself: the claim is always saved under today's date.
      if (canAct && isToday && isPtmDay && log['ptm'] == null && log['ptmRequestStatus'] == null)
        GuardianAction(
          icon: Icons.people_rounded,
          tone: c.info,
          title: urdu ? 'میں پی ٹی ایم میں شریک ہوا' : 'I attended the PTM',
          subtitle: urdu ? 'آج والدین اور اساتذہ کی میٹنگ ہے۔' : 'Today is the parent-teacher meeting.',
          onTap: () => _claimPtmJoin(context),
        ),
    ];

    final showMarks = att == 'present' || att == 'absent';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _homeCard(context),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _homeTitle(context, dateText, icon: Icons.today_rounded, trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            tooltip: urdu ? 'پچھلا دن' : 'Previous day',
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _selectedDate = _selectedDate.subtract(const Duration(days: 1))),
            icon: Icon(Icons.chevron_left_rounded, color: c.textSecondary),
          ),
          IconButton(
            tooltip: urdu ? 'اگلا دن' : 'Next day',
            visualDensity: VisualDensity.compact,
            onPressed: isToday ? null : () => setState(() => _selectedDate = _selectedDate.add(const Duration(days: 1))),
            icon: Icon(Icons.chevron_right_rounded, color: isToday ? c.textMuted.withValues(alpha: 0.3) : c.textSecondary),
          ),
        ])),
        Row(children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: mainColor.withValues(alpha: 0.14), shape: BoxShape.circle),
            child: Icon(mainIcon, color: mainColor, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(mainText, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamily: urdu ? 'Noori' : null)),
              if (mainSub != null) Text(mainSub, style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: urdu ? 'Noori' : null)),
            ]),
          ),
        ]),
        // Actions first, right under the day's status, so they are seen without scrolling
        // (user, 2026-12-18: "make sure the buttons are easily accessible").
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 14),
          GuardianActionTiles(actions: actions, urdu: urdu),
        ],
        if (showMarks) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (att == 'present')
              chip(Icons.checkroom_rounded, uniform ? (urdu ? 'یونیفارم صاف' : 'Uniform clean') : (urdu ? 'یونیفارم صاف نہیں' : 'Uniform not clean'),
                  uniform ? c.success : c.danger),
            // The reply / PTM tile above already says this: no second copy as a chip.
            if (!replyTileShown)
              chip(Icons.chat_rounded, replied ? (urdu ? 'جواب بھیج دیا' : 'Reply sent') : (urdu ? 'جواب باقی ہے' : 'Reply pending'),
                  replied ? c.success : c.warning),
            if (isPtmDay && !ptmTileShown)
              chip(Icons.people_rounded,
                  log['ptm'] == true ? (urdu ? 'پی ٹی ایم: شریک' : 'PTM: attended') : (urdu ? 'آج پی ٹی ایم ہے' : 'PTM today'),
                  c.info),
          ]),
        ],
        if (lessonLines.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.menu_book_rounded, size: 18, color: c.brand),
              const SizedBox(width: 10),
              Expanded(
                child: Text(lessonLines.join('\n'),
                    style: TextStyle(fontSize: 13.5, height: 1.5, color: c.textPrimary, fontFamily: urdu ? 'Noori' : null)),
              ),
            ]),
          ),
        ],
        // Overtime / Held-back study notice
        if (att == 'present' && MadrassaOvertimeRules.isOvertime(log)) ...[
          const SizedBox(height: 12),
          Builder(builder: (context) {
            final released = MadrassaOvertimeRules.isReleased(log);
            final tone = released ? c.success : c.danger;
            final reason = MadrassaOvertimeRules.reasonOf(log);
            return Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tone.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tone.withValues(alpha: 0.35)),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(released ? Icons.check_circle_rounded : Icons.schedule_rounded, size: 20, color: tone),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      MadrassaOvertimeRules.statusLabel(log, urdu: urdu),
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tone, fontFamily: urdu ? 'Noori' : null),
                    ),
                    if (reason.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        reason,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: c.textPrimary,
                          fontFamily: RegExp(r'[؀-ۿ]').hasMatch(reason) ? 'Noori' : null,
                        ),
                      ),
                    ],
                  ]),
                ),
              ]),
            );
          }),
        ],
        // The teacher's note about the day (user, 2026-12-18).
        if ((log['teacherNote'] ?? '').toString().trim().isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.brand.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.brand.withValues(alpha: 0.3)),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.edit_note_rounded, size: 20, color: c.brand),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(urdu ? 'استاد کا نوٹ' : "Teacher's note",
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c.brand, fontFamily: urdu ? 'Noori' : null)),
                  const SizedBox(height: 2),
                  Text(
                    (log['teacherNote']).toString().trim(),
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.5,
                      color: c.textPrimary,
                      fontFamily: RegExp(r'[؀-ۿ]').hasMatch(log['teacherNote'].toString()) ? 'Noori' : null,
                    ),
                  ),
                ]),
              ),
            ]),
          ),
        ],
        // Home has no separate day-details card any more (it repeated this card): the full
        // details are one tap away on the Attendance page.
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: c.brand, visualDensity: VisualDensity.compact),
            onPressed: () => _changeTab(1),
            icon: const Icon(Icons.arrow_forward_rounded, size: 16),
            label: Text(urdu ? 'دن کی پوری تفصیل' : 'Full day details', style: TextStyle(fontFamily: urdu ? 'Noori' : null)),
          ),
        ),
      ]),
    );
  }

  Widget _buildDashboardTab({
    required bool isDesktop,
    required bool isTablet,
    required Map<String, dynamic> todaySLog,
    required Map<String, dynamic> selectedDateLog,
    required bool isPtmForSelectedDate,
    required String currentStatus,
    required String leaveStatus,
    required bool isPtmToday,
    required bool needsReply,
    required List<dynamic> allLogs,
    required List<dynamic> monthLogs,
    required List<Map<String, dynamic>> holidaysData,
    required MadrassaConfig config,
    required double due,
    required double totalSavings,
    required double proRatedBaseFee,
    required int currentTotalLines,
    required int monthGain,
    required String estCompletionStr,
    required double paceWeekly,
    required double overallPace,
    required double daysRemaining,
    required Map<String, dynamic> fee,
    required Widget? congratsCard,
    required Widget nearingBanner,
  }) {
    final selectedDateStatus = selectedDateLog['attendance']?.toString() ?? 'unknown';
    final rawSelectedLeaveStatus = selectedDateLog['leaveStatus']?.toString().toLowerCase().trim();
    final selectedDateLeaveStatus = rawSelectedLeaveStatus == 'declined'
        ? 'denied'
        : ((rawSelectedLeaveStatus == null || rawSelectedLeaveStatus.isEmpty)
            ? (selectedDateStatus == 'leave' ? 'approved' : 'pending')
            : rawSelectedLeaveStatus);
    final selectedDateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
    final c = context.comfort;

    // The card itself and its labelled "View detailed fee statement" button open the Fees page.
    final feeSummary = _buildFeeSummaryCompact(
      due: due,
      totalSavings: totalSavings,
      baseFee: proRatedBaseFee,
      fee: fee,
      config: config,
      onOpenStatement: () => _changeTab(3),
    );

    final joinDateVal = _studentJoinDate;
    final isSelectedBeforeJoin = joinDateVal != null && DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day).isBefore(DateTime(joinDateVal.year, joinDateVal.month, joinDateVal.day));

    final selectedDateIsHoliday = holidaysData.any((h) {
      final rawDate = h['date'];
      final hDate = rawDate is DateTime ? rawDate : _parseDateTime(rawDate);
      return hDate.year == _selectedDate.year && hDate.month == _selectedDate.month && hDate.day == _selectedDate.day;
    });
    final nowZero = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
    final selectedZero = DateTime(_selectedDate.year, _selectedDate.month, _selectedDate.day);

    final noticesList = config.auditLog.where((l) => l['type'] == 'ptm_reschedule' && l['month'] == config.month && l['year'] == config.year).toList();

    final showDeniedReminder =
        (selectedDateLeaveStatus == 'denied' || selectedDateLeaveStatus == 'declined') &&
            selectedDateStatus != 'present' &&
            selectedDateStatus != 'leave';

    final remindersWidget = _buildReminders(
      isPtm: isPtmForSelectedDate,
      needsReply: false, // the Today card has the reply button; no second prompt
      leaveStatus: selectedDateLeaveStatus,
      attendanceStatus: selectedDateStatus,
      holidaysData: holidaysData,
      dateStr: selectedDateStr,
    );

    final bool hasActiveReminders = isPtmForSelectedDate ||
        showDeniedReminder ||
        holidaysData.any((h) {
          final rawDate = h['date'];
          final hDate = rawDate is DateTime ? rawDate : _parseDateTime(rawDate);
          final nowZ = DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);
          final hZero = DateTime(hDate.year, hDate.month, hDate.day);
          return hZero.isAtSameMomentAs(nowZ) ||
              hZero.isAtSameMomentAs(nowZ.add(const Duration(days: 1))) ||
              (hZero.isAfter(nowZ) && hZero.isBefore(nowZ.add(const Duration(days: 7))));
        });

    final newsWidget = (hasActiveReminders || noticesList.isNotEmpty)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasActiveReminders) ...[
                _SectionTitle(label: context.t('Reminders & Announcements'), icon: Icons.campaign_rounded),
                const SizedBox(height: 10),
                remindersWidget,
              ],
              if (noticesList.isNotEmpty) ...[
                const SizedBox(height: 4),
                _SectionTitle(label: context.t('Recent Notices'), icon: Icons.campaign_rounded),
                const SizedBox(height: 10),
                ...noticesList.map((log) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: MadrassaCard(
                      tone: c.warning,
                      icon: Icons.event_repeat_rounded,
                      title: context.isUrdu ? 'پی ٹی ایم دوبارہ شیڈول: ${log['oldValue']} → ${log['newValue']}' : 'PTM Rescheduled: ${log['oldValue']} → ${log['newValue']}',
                      subtitle: context.t('Parent Teacher Meeting date has been updated.'),
                      child: const SizedBox.shrink(),
                    ),
                  );
                }),
              ],
            ],
          )
        : const SizedBox.shrink();

    final embeddedQuranCard = _buildQuranProgressCard(
      currentTotalLines: currentTotalLines,
      monthGain: monthGain,
      paceWeekly: paceWeekly,
      overallPace: overallPace,
      daysRemaining: daysRemaining,
      estCompletionStr: estCompletionStr,
      selectedDateLog: selectedDateLog,
    );

    final embeddedCalendarCard = Container(
      padding: const EdgeInsets.all(14),
      decoration: _homeCard(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: _SectionTitle(label: context.t('Attendance Calendar'), icon: Icons.calendar_month)),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: c.brand, visualDensity: VisualDensity.compact),
                onPressed: () => _changeTab(1),
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: Text(context.isUrdu ? 'تفصیل' : 'Details', style: TextStyle(fontFamily: context.isUrdu ? 'Noori' : null)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildMonthSelector(),
          const SizedBox(height: 12),
          GuardianAttendanceCalendar(
            studentId: widget.studentId,
            logs: allLogs,
            year: _selectedYear,
            month: _selectedMonth,
            config: config,
            selectedDate: _selectedDate,
            onDateSelected: (d) => setState(() => _selectedDate = d),
            holidaysData: holidaysData,
            joinDate: _studentJoinDate,
            branchId: widget.branchId,
            framed: false,
          ),
        ],
      ),
    );

    // The Quran card opens the Quran page itself (MadrassaCard onTap).
    final clickableQuranCard = embeddedQuranCard;

    final clickableFeeSummary = feeSummary;

    // Reimagined home: header → today → reminders → calendar → Quran → fees →
    // day details. One column on phones, columns on wider screens.
    final header = _buildParentHeader(
      context,
      displayConfig: config,
      monthLogs: monthLogs,
      holidays: holidaysData.map((h) => h['date'] as DateTime).toList(),
    );
    final today = _buildTodayCard(
      context,
      log: selectedDateLog,
      isHoliday: selectedDateIsHoliday,
      isBeforeJoin: isSelectedBeforeJoin,
      isFuture: selectedZero.isAfter(nowZero),
      isPtmDay: isPtmForSelectedDate,
    );
    // No day-details card on Home (user, 2026-12-18: "why is data showing twice"): the Today
    // card shows the day; "Full day details" on it opens the Attendance page, which keeps it.
    final fees = (config.enableFees && !isNazraStudent) ? clickableFeeSummary : null;
    const gap = SizedBox(height: 12);

    if (isDesktop || isTablet) {
      // Desktop (user, 2026-12-02): columns of similar height, so no column ends early and
      // leaves a large empty area. Wide: three columns; medium: two, with the day details
      // across the bottom.
      // Cards fill the screen (user, 2026-12-03): every column ends on the same line, at least
      // at the bottom of the window; the last card of each column grows to get there, so no
      // empty band is left under the shorter columns.
      final hasNews = newsWidget is! SizedBox;
      final top = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        nearingBanner,
        ?congratsCard,
      ]);
      return LayoutBuilder(builder: (context, box) {
        final three = box.maxWidth >= 1080;
        // The Quran card comes first (user, 2026-12-02): top of the first column.
        // Today sits at the top of the second column on wide screens, so its action
        // tiles are on screen without scrolling (user, 2026-12-18).
        final columns = three
            ? [
                [clickableQuranCard, ?fees],
                [today, if (hasNews) newsWidget],
                [embeddedCalendarCard],
              ]
            : [
                [clickableQuranCard, today, if (hasNews) newsWidget],
                [embeddedCalendarCard, ?fees],
              ];
        return _FillColumns(
          top: top,
          columns: columns,
          gap: 12,
          minHeight: _viewportH > 0 ? _viewportH - 40 : 0,
          textDirection: Directionality.of(context),
        );
      });
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      gap,
      clickableQuranCard, // first thing a parent sees (user, 2026-12-02)
      gap,
      today,
      gap,
      newsWidget,
      gap,
      embeddedCalendarCard,
      if (fees != null) ...[gap, fees],
      nearingBanner,
      ?congratsCard,
    ]);
  }
  Widget _buildCombinedProgressTab({
    required bool isDesktop,
    required bool isTablet,
    required List<dynamic> allLogs,
    required List<Map<String, dynamic>> holidaysData,
    required MadrassaConfig config,
    required MadrassaConfig displayConfig,
    required int currentTotalLines,
    required int monthGain,
    required double paceWeekly,
    required double overallPace,
    required double daysRemaining,
    required String estCompletionStr,
    required Widget? congratsCard,
    required Widget nearingBanner,
  }) {
    const total = 8640;
    final c = context.comfort;
    final urdu = context.isUrdu;
    final noori = urdu ? 'Noori' : null;
    final pct = (currentTotalLines / total * 100).toStringAsFixed(1);
    final remainingLines = (total - currentTotalLines).clamp(0, total);

    // ── 2-Year Hifz Honor Gift Goal Calculation ──
    final joinDate = _parseDateTime(studentData['joinDate'], DateTime.now().subtract(const Duration(days: 1)));
    final deadline2Years = joinDate.add(const Duration(days: 730)); // 2 years = 730 days
    final now = DateTime.now();
    final daysLeftForGiftGoal = deadline2Years.difference(now).inDays;

    final linesRemainingForGift = (total - currentTotalLines).clamp(0, total);

    double requiredDailyForGift = 0.0;
    if (linesRemainingForGift > 0 && daysLeftForGiftGoal > 0) {
      requiredDailyForGift = linesRemainingForGift / daysLeftForGiftGoal;
    }
    final requiredWeeklyForGift = requiredDailyForGift * 7;

    final bool isCompletedHifz = linesRemainingForGift == 0;
    final bool isOnTrackForGift = (overallPace >= requiredDailyForGift) || isCompletedHifz;
    final goalTone = isOnTrackForGift ? c.success : c.warning;

    final statusTitle = isCompletedHifz
        ? (isNazraStudent
            ? (urdu ? 'مبارک ہو! ناظرہ قرآن مکمل ہو گیا!' : 'Congratulations! Nazra Completed!')
            : (urdu ? 'مبارک ہو! 2 سال کے اندر حفظ مکمل ہو گیا!' : 'Congratulations! Hifz Completed within 2 Years!'))
        : (isOnTrackForGift
            ? (isNazraStudent
                ? (urdu ? 'تکمیل کے راستے پر ہیں!' : 'On Track to Complete Nazra!')
                : (urdu ? 'انعام کا ہدف حاصل کرنے کے راستے پر ہیں!' : 'On Track to Win the 2-Year Honor Gift!'))
            : (isNazraStudent
                ? (urdu ? 'ناظرہ ہدف حاصل کرنے کے لیے رفتار بڑھائیں' : 'Target Needed to Complete Nazra')
                : (urdu ? 'گفٹ ہدف حاصل کرنے کے لیے رفتار بڑھائیں' : 'Target Needed to Win the Honor Gift')));
    final statusBody = isCompletedHifz
        ? (isNazraStudent
            ? (urdu ? 'طالب علم نے ناظرہ مکمل کر لیا ہے۔ مبارکبادی سرٹیفکیٹ دیکھنے کے لیے یہاں دبائیں۔' : 'Student has completed full Nazra! Tap to view celebration.')
            : (urdu ? 'طالب علم شاندار نقد انعام (PKR) کا حقدار ہے۔ مبارکبادی سرٹیفکیٹ دیکھنے کے لیے یہاں دبائیں۔' : 'Student has won the Grand Honor Prize & Cash Award (PKR)! Tap to view celebration.'))
        : (isOnTrackForGift
            ? (urdu
                ? 'موجودہ رفتار (${overallPace.toStringAsFixed(1)} لائنیں/دن) مطلوبہ رفتار سے بہتر ہے۔ شاندار! تفصیلات کے لیے دبائیں۔'
                : 'Current pace (${overallPace.toStringAsFixed(1)} lines/day) meets required target (${requiredDailyForGift.toStringAsFixed(1)} lines/day)! Tap for details.')
            : (isNazraStudent
                ? (urdu
                    ? 'ناظرہ مکمل کرنے کے لیے روزانہ ${requiredDailyForGift.toStringAsFixed(1)} لائنیں (${requiredWeeklyForGift.toStringAsFixed(0)} لائنیں/ہفتہ) پڑھنا لازمی ہے۔'
                    : 'Need ${requiredDailyForGift.toStringAsFixed(1)} lines/day (${requiredWeeklyForGift.toStringAsFixed(0)} lines/week) over the next $daysLeftForGiftGoal days to complete Nazra!')
                : (urdu
                    ? 'انعام جیتنے کے لیے روزانہ ${requiredDailyForGift.toStringAsFixed(1)} لائنیں (${requiredWeeklyForGift.toStringAsFixed(0)} لائنیں/ہفتہ) حفظ کرنا لازمی ہے۔'
                    : 'Need ${requiredDailyForGift.toStringAsFixed(1)} lines/day (${requiredWeeklyForGift.toStringAsFixed(0)} lines/week) over the next $daysLeftForGiftGoal days to win the gift!')));

    final giftGoalCard = MadrassaCard(
      icon: Icons.card_giftcard_rounded,
      tone: goalTone,
      title: isNazraStudent
          ? (urdu ? 'ناظرہ تکمیل ہدف' : 'Nazra Completion Goal')
          : (urdu ? '2 سالہ حفظ اعزازی تحفہ' : '2-Year Hifz Honor Gift & Goal'),
      subtitle: isNazraStudent
          ? (urdu ? 'قرآن پاک کا مکمل ناظرہ کرنے والے طلبا کے لیے ہدف' : 'Target and tracking for completing full Nazra Quran reading')
          : (urdu ? 'شمولیت کے 2 سال کے اندر حفظ مکمل کرنے پر خاص انعام' : 'Special prize for completing Hifz within 2 years of joining'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(
            child: MadrassaMetric(
              label: urdu ? 'باقی دن' : 'Days left',
              value: daysLeftForGiftGoal > 0 ? '$daysLeftForGiftGoal ${urdu ? "دن" : "days"}' : (urdu ? 'مکمل' : 'Passed'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: MadrassaMetric(
              label: urdu ? 'روزانہ درکار' : 'Needed daily',
              value: isCompletedHifz ? '0' : '${requiredDailyForGift.toStringAsFixed(1)} ${urdu ? "لائنیں" : "lines"}',
              color: goalTone,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: MadrassaMetric(
              label: urdu ? 'ہفتہ وار درکار' : 'Needed weekly',
              value: isCompletedHifz ? '0' : '${requiredWeeklyForGift.toStringAsFixed(0)} ${urdu ? "لائنیں" : "lines"}',
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _showHifzTargetCongratulationsDialog(context, (studentData['name'] ?? studentData['fullName'] ?? 'Student').toString()),
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(isOnTrackForGift ? Icons.emoji_events_rounded : Icons.track_changes_rounded, color: goalTone, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(statusTitle, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: goalTone, fontFamily: noori)),
                    const SizedBox(height: 2),
                    Text(statusBody, style: TextStyle(fontSize: 12, height: 1.4, color: c.textSecondary, fontFamily: noori)),
                  ]),
                ),
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, size: 18, color: c.textMuted),
              ]),
            ),
          ),
        ),
      ]),
    );

    final progressCard = MadrassaCard(
      icon: Icons.auto_stories_rounded,
      title: isNazraStudent
          ? (urdu ? 'قرآن مجید ناظرہ کی مجموعی پیشرفت' : 'Overall Quran Majeed Nazra Progress')
          : context.t('Overall Quran Majeed Memorization Progress'),
      trailing: Text('$pct%', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: c.brand)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: (currentTotalLines / total).clamp(0.0, 1.0),
            minHeight: 8,
            backgroundColor: c.surfaceSunken,
            color: c.brand,
          ),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: MadrassaMetric(
              icon: Icons.check_circle_outline_rounded,
              label: urdu ? 'مکمل' : 'Completed',
              value: urdu ? '$currentTotalLines لائنیں' : '$currentTotalLines lines',
              color: c.success,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: MadrassaMetric(
              icon: Icons.hourglass_bottom_rounded,
              label: urdu ? 'باقی' : 'Remaining',
              value: urdu ? '$remainingLines لائنیں' : '$remainingLines lines',
            ),
          ),
        ]),
        const SizedBox(height: 8),
        MadrassaMetric(
          icon: Icons.trending_up_rounded,
          label: urdu ? 'اس مہینے کی پیش رفت' : 'Progress this month',
          value: urdu
              ? (isNazraStudent ? '+$monthGain لائنیں ناظرہ پڑھیں' : '+$monthGain لائنیں حفظ کیں')
              : (isNazraStudent ? '+$monthGain lines read' : '+$monthGain lines memorized'),
          color: c.brand,
        ),
      ]),
    );

    const gap = SizedBox(height: 12);
    if (isDesktop || isTablet) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                progressCard,
                gap,
                nearingBanner,
                ?congratsCard,
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(child: giftGoalCard),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        progressCard,
        gap,
        giftGoalCard,
        gap,
        nearingBanner,
        ?congratsCard,
      ],
    );
  }

  Widget _buildFeesTab({
    required bool isDesktop,
    required bool isTablet,
    required double due,
    required double totalSavings,
    required double proRatedBaseFee,
    required Widget monthSelector,
    required Widget exportButton,
    required Widget visualFlowCard,
    required Map<String, dynamic> fee,
    required List<dynamic> monthLogs,
    required List<DateTime> holidays,
    required MadrassaConfig displayConfig,
  }) {
    final urdu = context.isUrdu;
    final wide = isDesktop || isTablet;
    const gap = SizedBox(height: 12);
    final feeSummary = _buildFeeSummaryCompact(due: due, totalSavings: totalSavings, baseFee: proRatedBaseFee, fee: fee, config: displayConfig);

    final ledgerCard = MadrassaCard(
      icon: Icons.list_alt_rounded,
      title: urdu ? 'روزانہ کی حاضری اور بچت کی تفصیل' : 'Daily Attendance & Savings Ledger',
      subtitle: urdu
          ? 'ہر دن کی حاضری، یونیفارم کی صفائی اور جواب'
          : 'Day-by-day attendance, uniform cleanliness, replies & rewards',
      child: _buildDailySavingsLedger(
        monthLogs: monthLogs,
        holidays: holidays,
        displayConfig: displayConfig,
      ),
    );

    final controls = Row(
      children: [
        if (wide) SizedBox(width: 340, child: monthSelector) else Expanded(child: monthSelector),
        if (wide) const Spacer() else const SizedBox(width: 8),
        exportButton,
      ],
    );

    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          controls,
          gap,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: feeSummary),
              const SizedBox(width: 12),
              Expanded(child: visualFlowCard),
            ],
          ),
          gap,
          ledgerCard,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        controls,
        gap,
        feeSummary,
        gap,
        visualFlowCard,
        gap,
        ledgerCard,
      ],
    );
  }

  Widget _buildDailySavingsLedger({
    required List<dynamic> monthLogs,
    required List<DateTime> holidays,
    required MadrassaConfig displayConfig,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final noori = urdu ? 'Noori' : null;
    final int daysInMonth = DateTime(_selectedYear, _selectedMonth + 1, 0).day;
    final List<Widget> rows = [];

    // One mark per column: icon only on phones (text in a tooltip), icon and
    // word on wider screens.
    Widget mark(IconData icon, String text, Color color) {
      if (narrow) {
        return Tooltip(message: text, child: Icon(icon, size: 17, color: color));
      }
      return Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color, fontFamily: noori)),
        ),
      ]);
    }

    final markAlign = narrow ? Alignment.center : AlignmentDirectional.centerStart;
    final markFlex = narrow ? 2 : 3;

    for (int day = daysInMonth; day >= 1; day--) {
      final date = DateTime(_selectedYear, _selectedMonth, day);

      if (date.weekday == DateTime.sunday) continue;

      final isHoliday = holidays.any((h) => h.year == date.year && h.month == date.month && h.day == date.day);
      if (isHoliday) continue;

      final joinDateVal = MadrassaFeeLogic.parseStudentJoinDate(studentData);
      if (joinDateVal != null) {
        final dateOnly = DateTime(date.year, date.month, date.day);
        final joinOnly = DateTime(joinDateVal.year, joinDateVal.month, joinDateVal.day);
        if (dateOnly.isBefore(joinOnly)) {
          continue;
        }
      }

      final dateStr = DateFormat('yyyy-MM-dd').format(date);

      dynamic doc;
      for (final l in monthLogs) {
        if (_logDocId(l) == dateStr) {
          doc = l;
          break;
        }
      }

      final logData = _logDocData(doc);
      final cached = MadrassaLocalStorage.getDailyLogCached(widget.branchId, dateStr);
      final cachedLog = (cached != null && cached[widget.studentId] is Map)
          ? Map<String, dynamic>.from(cached[widget.studentId] as Map)
          : <String, dynamic>{};
      final firestoreLog = (logData != null && logData[widget.studentId] is Map)
          ? Map<String, dynamic>.from(logData[widget.studentId] as Map)
          : <String, dynamic>{};

      final sLog = (firestoreLog.isNotEmpty || cachedLog.isNotEmpty)
          ? <String, dynamic>{...firestoreLog, ...cachedLog}
          : null;

      final now = DateTime.now();
      final todayOnly = DateTime(now.year, now.month, now.day);
      final dateOnly = DateTime(date.year, date.month, date.day);
      final isFuture = dateOnly.isAfter(todayOnly);

      String attText = '';
      Color attColor = c.textMuted;
      IconData attIcon = Icons.help_outline_rounded;

      String uniText = '';
      Color uniColor = c.textMuted;
      IconData uniIcon = Icons.help_outline_rounded;

      String replyText = '';
      Color replyColor = c.textMuted;
      IconData replyIcon = Icons.help_outline_rounded;

      double dailyEarned = 0.0;

      final workingDaysCount = MadrassaFeeLogic.getWorkingDaysCount(_selectedYear, _selectedMonth, holidays);
      final double dailyAttReward = workingDaysCount > 0 ? displayConfig.attendanceMaxDeduction / workingDaysCount : 0.0;
      final double dailyUniReward = workingDaysCount > 0 ? displayConfig.uniformMaxDeduction / workingDaysCount : 0.0;
      final double dailyMsgReward = workingDaysCount > 0 ? displayConfig.messageTotalDeduction / workingDaysCount : 0.0;

      if (isFuture) {
        attText = urdu ? 'مستقبل' : 'Future';
        attColor = c.textMuted;
        attIcon = Icons.schedule_rounded;

        uniText = '—';
        uniColor = c.textMuted;
        uniIcon = Icons.remove_rounded;

        replyText = '—';
        replyColor = c.textMuted;
        replyIcon = Icons.remove_rounded;
      } else {
        final att = sLog?['attendance']?.toString();
        if (att == 'present') {
          attText = urdu ? 'حاضر' : 'Present';
          attColor = c.success;
          attIcon = Icons.check_circle_rounded;
          dailyEarned += dailyAttReward;
        } else if (att == 'leave') {
          attText = urdu ? 'رخصت' : 'Leave';
          attColor = c.warning;
          attIcon = Icons.offline_pin_rounded;
          dailyEarned += dailyAttReward;
        } else {
          attText = urdu ? 'غیر حاضر' : 'Absent';
          attColor = c.danger;
          attIcon = Icons.cancel_rounded;
        }

        final isClean = sLog?['uniform'] == true;
        if (att == 'present') {
          if (isClean) {
            uniText = urdu ? 'صاف' : 'Clean';
            uniColor = c.success;
            uniIcon = Icons.dry_cleaning_rounded;
            dailyEarned += dailyUniReward;
          } else {
            uniText = urdu ? 'غیر صاف' : 'Dirty';
            uniColor = c.danger;
            uniIcon = Icons.warning_amber_rounded;
          }
        } else if (att == 'leave') {
          uniText = urdu ? 'رخصت' : 'Leave';
          uniColor = c.warning;
          uniIcon = Icons.offline_pin_rounded;
          dailyEarned += dailyUniReward;
        } else {
          uniText = urdu ? 'غیر حاضر' : 'Absent';
          uniColor = c.danger;
          uniIcon = Icons.cancel_rounded;
        }

        final replied = sLog?['parentReplied'] == true;
        if (att == 'leave' && !replied) {
          // On leave nothing is asked of the student (fee rule 2026-12-03).
          replyText = urdu ? 'رخصت' : 'Leave';
          replyColor = c.warning;
          replyIcon = Icons.offline_pin_rounded;
          dailyEarned += dailyMsgReward;
        } else if (replied) {
          replyText = urdu ? 'جواب دیا' : 'Replied';
          replyColor = c.success;
          replyIcon = Icons.chat_bubble_rounded;
          dailyEarned += dailyMsgReward;
        } else {
          replyText = urdu ? 'کوئی جواب نہیں' : 'No Reply';
          replyColor = c.danger;
          replyIcon = Icons.speaker_notes_off_rounded;
        }
      }

      if (rows.isNotEmpty) rows.add(Divider(height: 1, thickness: 1, color: c.border));
      rows.add(
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      DateFormat(urdu || narrow ? 'dd MMM' : 'dd MMMM').format(date),
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: c.textPrimary),
                    ),
                    Text(
                      DateFormat(narrow ? 'EEE' : 'EEEE').format(date),
                      style: TextStyle(fontSize: 11, color: c.textMuted),
                    ),
                  ],
                ),
              ),
              Expanded(flex: markFlex, child: Align(alignment: markAlign, child: mark(attIcon, attText, attColor))),
              Expanded(flex: markFlex, child: Align(alignment: markAlign, child: mark(uniIcon, uniText, uniColor))),
              Expanded(flex: markFlex, child: Align(alignment: markAlign, child: mark(replyIcon, replyText, replyColor))),
              if (displayConfig.enableFees)
                Expanded(
                  flex: 2,
                  child: Text(
                    isFuture ? '—' : '+Rs. ${dailyEarned.toStringAsFixed(0)}',
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                      color: isFuture ? c.textMuted : (dailyEarned > 0 ? c.success : c.danger),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          urdu ? 'اس مہینے کے لیے کوئی فعال تعلیمی دن نہیں ہے' : 'No active working days for this month.',
          textAlign: TextAlign.center,
          style: TextStyle(color: c.textMuted, fontSize: 13, fontFamily: noori),
        ),
      );
    }

    Widget head(String text, {int flex = 3, AlignmentGeometry align = AlignmentDirectional.centerStart}) => Expanded(
          flex: flex,
          child: Align(
            alignment: align,
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: c.textMuted, fontFamily: noori)),
          ),
        );

    return Container(
      decoration: BoxDecoration(borderRadius: MadrassaErp.radius, border: Border.all(color: c.border)),
      child: ClipRRect(
        borderRadius: MadrassaErp.radius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              color: c.surfaceSunken,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(children: [
                head(urdu ? 'تاریخ' : 'Date'),
                head(urdu ? 'حاضری' : 'Attendance', flex: markFlex, align: markAlign),
                head(urdu ? 'یونیفارم' : 'Uniform', flex: markFlex, align: markAlign),
                head(urdu ? 'جواب' : 'Reply', flex: markFlex, align: markAlign),
                if (displayConfig.enableFees) head(urdu ? 'بچت' : 'Earned', flex: 2, align: AlignmentDirectional.centerEnd),
              ]),
            ),
            Divider(height: 1, thickness: 1, color: c.border),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                physics: const ClampingScrollPhysics(),
                children: rows,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFlowStep({
    required String title,
    required String subtitle,
    required String amount,
    required Color color,
    required IconData icon,
    bool isFinal = false,
  }) {
    final c = context.comfort;
    final noori = context.isUrdu ? 'Noori' : null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: isFinal ? color.withValues(alpha: 0.10) : c.surfaceSunken,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: isFinal ? color : c.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: isFinal ? color : c.textPrimary, fontFamily: noori)),
                Text(subtitle, style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamily: noori)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            amount,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: color, fontFamily: noori, fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ],
      ),
    );
  }

  /// Account page header: photo, name, program / roll / session, status and
  /// the two account actions (edit profile, change password).
  Widget _buildProfileHeader({required bool wide, required String status}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final name = (studentData['name'] ?? studentData['fullName'] ?? '').toString().trim();
    final photo = (studentData['photoBase64'] ?? studentData['photoUrl'])?.toString();
    final roll = (studentData['rollNumber'] ?? studentData['rollNo'] ?? studentData['roll'] ?? '').toString().trim();
    final session = (studentData['session'] ?? '').toString().toLowerCase();
    final sessionText = session == 'evening' ? (urdu ? 'شام' : 'Evening') : (session == 'night' ? (urdu ? 'رات' : 'Night') : (urdu ? 'صبح' : 'Morning'));
    final sub = [
      isNazraStudent ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz'),
      if (roll.isNotEmpty) '${urdu ? 'رول' : 'Roll'} $roll',
      sessionText,
    ].join('  ·  ');

    final actions = Wrap(spacing: 8, runSpacing: 8, children: [
      FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: c.brand, foregroundColor: c.onBrand, visualDensity: VisualDensity.compact),
        onPressed: () => _showEditGuardianInfoDialog(context),
        icon: const Icon(Icons.edit_rounded, size: 16),
        label: Text(urdu ? 'پروفائل میں ترمیم' : 'Edit profile', style: TextStyle(fontFamily: urdu ? 'Noori' : null)),
      ),
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(foregroundColor: c.brand, side: BorderSide(color: c.border), visualDensity: VisualDensity.compact),
        onPressed: () => _showChangePasswordDialog(context),
        icon: const Icon(Icons.lock_reset_rounded, size: 16),
        label: Text(context.t('Change Password'), style: TextStyle(fontFamily: urdu ? 'Noori' : null)),
      ),
    ]);

    return MadrassaCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          GestureDetector(
            onTap: () => _showEnlargedPhotoDialog(context, photo, name),
            child: _homeAvatar(context, studentData, wide ? 64 : 56),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(
                name.isEmpty ? '—' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                strutStyle: const StrutStyle(fontSize: 18, height: 1.4, forceStrutHeight: true),
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamilyFallback: const ['Noori']),
              ),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(fontSize: 12.5, color: c.textMuted, fontFamily: urdu ? 'Noori' : null)),
              const SizedBox(height: 6),
              _buildStatusChip(status),
            ]),
          ),
          if (wide) ...[const SizedBox(width: 12), actions],
        ]),
        if (!wide) ...[const SizedBox(height: 12), actions],
      ]),
    );
  }

  Widget _buildAccountTab({
    required bool isDesktop,
    required bool isTablet,
    required String status,
    required String? rejoinRequestStatus,
    required String? rejoinReason,
    required DateTime? rejoinDate,
    required List<Map<String, dynamic>> auditList,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final wide = isTablet || isDesktop;
    final noori = urdu ? 'Noori' : null;
    const gap = SizedBox(height: 12);

    String valueOf(dynamic v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? context.t('Not Provided') : s;
    }

    // Info rows with a thin line between them.
    Widget rows(List<Widget> items) => Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: c.border),
            items[i],
          ],
        ]);

    final header = _buildProfileHeader(wide: wide, status: status);

    final guardianInfoCard = MadrassaCard(
      icon: Icons.family_restroom_rounded,
      title: context.t('Guardian Details'),
      trailing: TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: c.brand, visualDensity: VisualDensity.compact),
        onPressed: () => _showEditGuardianInfoDialog(context),
        icon: const Icon(Icons.edit_rounded, size: 15),
        label: Text(urdu ? 'ترمیم کریں' : 'Edit', style: TextStyle(fontFamily: noori)),
      ),
      child: rows([
        _buildDetailRow(Icons.person_outline_rounded, context.t('Guardian Name'), valueOf(studentData['guardianName'])),
        _buildDetailRow(Icons.phone_outlined, context.t('Phone'), valueOf(studentData['contactPhone'])),
        _buildDetailRow(Icons.credit_card_outlined, context.t('Guardian CNIC'), valueOf(studentData['guardianCnic'])),
      ]),
    );

    final sessionRaw = studentData['session']?.toString();
    final studentInfoCard = MadrassaCard(
      icon: Icons.badge_outlined,
      title: context.t('Personal Information'),
      child: rows([
        _buildDetailRow(
          Icons.menu_book_rounded,
          urdu ? 'پروگرام' : 'Program',
          isNazraStudent ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz'),
        ),
        if (sessionRaw != null)
          _buildDetailRow(
            Icons.schedule_rounded,
            urdu ? 'شفٹ / سیشن' : 'Shift / Session',
            sessionRaw == 'morning'
                ? (urdu ? 'صبح' : 'Morning')
                : (sessionRaw == 'evening' ? (urdu ? 'شام' : 'Evening') : (sessionRaw == 'night' ? (urdu ? 'رات' : 'Night') : sessionRaw)),
          ),
        if (studentData['gender'] != null)
          _buildDetailRow(
            Icons.person_outline_rounded,
            urdu ? 'جنس' : 'Gender',
            studentData['gender'].toString().toLowerCase() == 'female' ? (urdu ? 'لڑکی' : 'Girl') : (urdu ? 'لڑکا' : 'Boy'),
          ),
        _buildDetailRow(Icons.credit_card_rounded, context.t('Student CNIC'), valueOf(studentData['studentCnic'])),
        _buildDetailRow(
          Icons.calendar_today_rounded,
          context.t('Join Date'),
          studentData['joinDate'] != null
              ? (urdu
                  ? DateFormat('dd-MM-yyyy').format(_parseDateTime(studentData['joinDate']))
                  : DateFormat('dd-MM-yyyy').format(_parseDateTime(studentData['joinDate'])))
              : context.t('Not Provided'),
        ),
        if (!isNazraStudent && studentData['hasPrevMadrassa'] == true) ...[
          _buildDetailRow(Icons.school_rounded, context.t('Prev Madrassa'), valueOf(studentData['prevMadrassaName'])),
          _buildDetailRow(Icons.auto_stories_rounded, context.t('Prev Hifz Lines'),
              urdu ? '${studentData['prevHifzLines'] ?? 0} لائنیں' : '${studentData['prevHifzLines'] ?? 0} lines'),
        ],
      ]),
    );

    final String? bFormUrl = studentData['bFormUrl'] ?? studentData['bFormBase64'];
    final String? guardianCnicUrl = studentData['guardianCnicUrl'] ?? studentData['guardianCnicBase64'];

    final documentsCard = MadrassaCard(
      icon: Icons.folder_shared_outlined,
      title: context.t('Student & Guardian Documents'),
      trailing: _tonePill(urdu ? 'صرف دیکھیں' : 'Read only', c.textMuted),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        ReadOnlyDocumentTile(
          label: context.t('Guardian CNIC Document'),
          icon: Icons.badge_outlined,
          documentUri: guardianCnicUrl,
        ),
        const SizedBox(height: 8),
        ReadOnlyDocumentTile(
          label: context.t('B-Form / Birth Certificate'),
          icon: Icons.assignment_ind_outlined,
          documentUri: bFormUrl,
        ),
      ]),
    );

    final currentThemeChoice = UserThemeService.getThemeChoice();

    final settingsCard = MadrassaCard(
      icon: Icons.palette_outlined,
      title: urdu ? 'تھیم اور ظاہری شکل' : 'Theme & Appearance',
      trailing: TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: c.brand, visualDensity: VisualDensity.compact),
        onPressed: () => AppearanceDialog.show(context),
        icon: const Icon(Icons.tune_rounded, size: 15),
        label: Text(urdu ? 'ترمیم' : 'Customize', style: TextStyle(fontFamily: noori)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        for (final choice in ui.GThemeChoice.values)
          Builder(builder: (ctx) {
            final selected = choice == currentThemeChoice;
            final b = isDarkMode ? Brightness.dark : Brightness.light;
            final pc = ui.GTheme.colors(b, family: choice.family);
            final subtitle = urdu
                ? (choice == ui.GThemeChoice.gmwf ? 'زمرد اور سنہرا (اصل تھیم)' : (choice == ui.GThemeChoice.nexus ? 'سرمئی اور نیلا' : 'جامنی اور بنفشی'))
                : (choice == ui.GThemeChoice.gmwf ? 'Emerald & Gold (Default)' : (choice == ui.GThemeChoice.nexus ? 'Graphite & Cobalt Blue' : 'Plum & Violet'));
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                borderRadius: MadrassaErp.radius,
                onTap: () async {
                  await UserThemeService.setThemeChoice(choice);
                  if (mounted) setState(() {});
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    borderRadius: MadrassaErp.radius,
                    color: selected ? c.brandSoft : c.surfaceSunken,
                    border: Border.all(color: selected ? c.brand : Colors.transparent),
                  ),
                  child: Row(children: [
                    for (final s in [pc.background, pc.surface, pc.brand, pc.accent])
                      Container(
                        width: 14,
                        height: 14,
                        margin: const EdgeInsetsDirectional.only(end: 5),
                        decoration: BoxDecoration(shape: BoxShape.circle, color: s, border: Border.all(color: c.border)),
                      ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text(choice.label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c.textPrimary)),
                        Text(subtitle, style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamily: noori)),
                      ]),
                    ),
                    if (selected) Icon(Icons.check_circle_rounded, size: 18, color: c.brand),
                  ]),
                ),
              ),
            );
          }),
        Divider(height: 18, thickness: 1, color: c.border),
        Row(children: [
          Icon(Icons.language_rounded, size: 17, color: c.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Text(context.t('Change Language'), style: TextStyle(fontSize: 13, color: c.textPrimary, fontFamily: noori)),
          ),
          DropdownButton<String>(
            value: context.languageCode,
            dropdownColor: c.surface,
            underline: const SizedBox(),
            isDense: true,
            items: const [
              DropdownMenuItem(value: 'en', child: Text('English')),
              DropdownMenuItem(value: 'ur', child: Text('اردو', style: TextStyle(fontFamily: 'Noori'))),
            ],
            onChanged: (val) {
              if (val != null) {
                Provider.of<MadrassaLanguageProvider>(context, listen: false).setLanguage(val);
              }
            },
          ),
        ]),
      ]),
    );

    final rejoinWidget = _buildRejoinUI(status, rejoinRequestStatus, rejoinReason, rejoinDate);

    final timelineCard = MadrassaCard(
      icon: Icons.history_rounded,
      title: context.t('Status History Timeline'),
      child: _buildTimeline(auditList),
    );

    Widget? logoutBtn;
    if (widget.onLogout != null) {
      logoutBtn = GmwfLogoutButton(urdu: context.isUrdu, onPressed: widget.onLogout);
    }

    if (wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          gap,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (status == 'left') ...[rejoinWidget, gap],
                    guardianInfoCard,
                    gap,
                    studentInfoCard,
                    gap,
                    documentsCard,
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    settingsCard,
                    gap,
                    timelineCard,
                    if (logoutBtn != null) ...[gap, logoutBtn],
                  ],
                ),
              ),
            ],
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        gap,
        if (status == 'left') ...[rejoinWidget, gap],
        guardianInfoCard,
        gap,
        studentInfoCard,
        gap,
        documentsCard,
        gap,
        settingsCard,
        gap,
        timelineCard,
        if (logoutBtn != null) ...[gap, logoutBtn],
      ],
    );
  }

  Widget _buildTabContent(
    int selectedTab, {
    required bool isDesktop,
    required bool isTablet,
    required Map<String, dynamic> todaySLog,
    required Map<String, dynamic> selectedDateLog,
    required bool isPtmForSelectedDate,
    required String currentStatus,
    required String leaveStatus,
    required bool isPtmToday,
    required bool needsReply,
    required List<dynamic> allLogs,
    required List<Map<String, dynamic>> holidaysData,
    required MadrassaConfig config,
    required MadrassaConfig displayConfig,
    required List<dynamic> monthLogs,
    required List<DateTime> holidays,
    required Map<String, dynamic> fee,
    required int currentTotalLines,
    required double paceWeekly,
    required double overallPace,
    required double daysRemaining,
    required String estCompletionStr,
    required String status,
    required String? rejoinRequestStatus,
    required String? rejoinReason,
    required DateTime? rejoinDate,
    required List<Map<String, dynamic>> auditList,
  }) {
    // ── Shared computed data (Student Management Estimation Logic) ──
    final joinDate = _parseDateTime(studentData['joinDate'], DateTime.now().subtract(const Duration(days: 1)));

    // Month gain calculation
    final monthKeyStr = DateFormat('yyyy-MM').format(DateTime(_selectedYear, _selectedMonth));
    final monthLogsFiltered = allLogs.where((l) => _logDocId(l).startsWith(monthKeyStr)).toList();

    // This month's new lines = the sum of each day's new lines (MadrassaHifzProgress.dayLines).
    // The old way also took last − first of the running counter, which was wrong whenever the
    // counter restarted.
    int monthGain = 0;
    for (final doc in monthLogsFiltered) {
      final sLog = _asStringMap(_logDocData(doc)?[widget.studentId]);
      if (sLog != null) {
        monthGain += MadrassaHifzProgress.dayLines(MadrassaHifzProgress.dayOfLogKey(_logDocId(doc)), sLog);
      }
    }
    if (monthGain > MadrassaHifzProgress.fullLines) monthGain = MadrassaHifzProgress.fullLines;

    final isHifzCompleted = currentTotalLines >= MadrassaHifzProgress.fullLines ||
        MadrassaHifzProgress.isHifzCompleted(studentData);
    Widget? congratsCard;
    if (isHifzCompleted && !_isCongratsDismissedForCurrentMonth()) {
      DateTime completionDate = DateTime.now();
      if (studentData['hifzCompletionDate'] != null) {
        completionDate = _parseDateTime(studentData['hifzCompletionDate']);
      } else {
        DateTime? earliest;
        for (var logDoc in allLogs) {
          final d = DateTime.tryParse(_logDocId(logDoc));
          if (d != null) {
            final log = _logDocData(logDoc);
            final lines = (log?[widget.studentId]?['currentLines'] as num?)?.toInt() ?? int.tryParse(log?[widget.studentId]?['currentLines']?.toString() ?? '');
            if (lines != null && lines >= 8640 && (earliest == null || d.isBefore(earliest))) { earliest = d; }
          }
        }
        if (earliest != null) completionDate = earliest;
      }
      congratsCard = _buildCongratulatoryCard(
        joinDate: joinDate,
        completionDate: completionDate,
        studentName: (studentData['name'] ?? studentData['fullName'] ?? 'the student').toString(),
        onDismiss: _dismissCongratsForMonth,
      );
    }
    final nearingBanner = _buildNearingCompletionBanner(currentTotalLines, studentData['name'] ?? '');

    // Fee data
    final due = (fee['amountDue'] as num?)?.toDouble() ?? 0.0;
    final proRatedBaseFee = (fee['proRatedBaseFee'] as num?)?.toDouble() ?? 0.0;
    final totalSavings = (fee['totalSavings'] as num?)?.toDouble() ?? 0.0;
    final activeWorkingDays = (fee['activeWorkingDays'] as num?)?.toInt() ?? 0;
    final joinDateVal = MadrassaFeeLogic.parseStudentJoinDate(studentData);
    final isProRated = proRatedBaseFee < displayConfig.baseFee;
    final joinDateStr = joinDateVal != null
        ? (context.isUrdu ? DateFormat('dd-MM-yyyy').format(joinDateVal) : DateFormat('dd-MM-yyyy').format(joinDateVal))
        : '';

    // Fee widgets (for tab 3)
    Widget buildFeeMonthSelector() => _buildMonthSelector();

    Widget buildVisualFlowCard() {
      final c = context.comfort;
      final urdu = context.isUrdu;
      Widget joiner(IconData icon, Color color) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Center(child: Icon(icon, color: color, size: 18)),
          );
      return MadrassaCard(
        icon: Icons.calculate_rounded,
        title: context.t('Fee Calculation Flow'),
        subtitle: _formatMonthYear(DateTime(_selectedYear, _selectedMonth)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          _buildFlowStep(
            title: context.t('Pro-rated Base Fee'),
            subtitle: urdu ? 'سرگرم داخلہ: $activeWorkingDays تعلیمی دن' : 'Active enrollment: $activeWorkingDays working days',
            amount: urdu ? 'روپے ${proRatedBaseFee.toStringAsFixed(0)}' : 'Rs. ${proRatedBaseFee.toStringAsFixed(0)}',
            color: c.textPrimary,
            icon: Icons.account_balance_rounded,
          ),
          if (isProRated && joinDateVal != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.warning.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.info_outline_rounded, size: 16, color: c.warning),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    urdu
                        ? 'بنیادی فیس (عام طور پر روپے ${displayConfig.baseFee.toStringAsFixed(0)}) تناسب کی بنیاد پر ہے کیونکہ طالب علم کی شمولیت کی تاریخ $joinDateStr ہے۔'
                        : 'Base fee (Rs. ${displayConfig.baseFee.toStringAsFixed(0)} standard) is pro-rated because the student joined on $joinDateStr.',
                    style: TextStyle(fontSize: 12, height: 1.4, color: c.textSecondary, fontFamily: urdu ? 'Noori' : null),
                  ),
                ),
              ]),
            ),
          ],
          joiner(Icons.remove_circle_outline_rounded, c.danger),
          _buildFlowStep(
            title: context.t('Total Savings / Deductions'),
            subtitle: context.t('Combined rewards for attendance, behavior & PTM'),
            amount: urdu ? 'روپے ${totalSavings.toStringAsFixed(0)}-' : '-Rs. ${totalSavings.toStringAsFixed(0)}',
            color: c.success,
            icon: Icons.savings_outlined,
          ),
          joiner(Icons.drag_handle_rounded, c.textMuted),
          _buildFlowStep(
            title: context.t('Final Net Amount Due'),
            subtitle: urdu
                ? 'مہینہ برائے ${_formatMonth(DateTime(_selectedYear, _selectedMonth))} جمع کرائی گئی'
                : 'Submitted for the month of ${DateFormat('MMMM').format(DateTime(_selectedYear, _selectedMonth))}',
            amount: urdu ? 'روپے ${due.toStringAsFixed(0)}' : 'Rs. ${due.toStringAsFixed(0)}',
            color: due > 0 ? c.danger : c.success,
            icon: Icons.receipt_long_rounded,
            isFinal: true,
          ),
        ]),
      );
    }

    Widget buildExportButton() => ExportButton(
          onExcel: () {
            AppToast.showSnackBar(context, SnackBar(content: Text(context.t('Preparing your Excel report...')), backgroundColor: context.comfort.brand));
            MadrassaReportHelper.exportIndividualExcel(config: displayConfig, studentId: widget.studentId, studentData: studentData, logs: monthLogs, holidays: holidays);
          },
          onPdf: () {
            AppToast.showSnackBar(context, SnackBar(content: Text(context.t('Preparing your PDF report...')), backgroundColor: context.comfort.brand));
            MadrassaReportHelper.exportIndividualPdf(config: displayConfig, studentId: widget.studentId, studentData: studentData, logs: monthLogs, holidays: holidays);
          },
          isSmall: true,
        );

    // Slim page header for the inner pages: back arrow + page title (no big button).
    Widget buildBackBar(String pageTitle) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          // Desktop has the side menu; the back arrow is for phones / tablets.
          if (!isDesktop) ...[
            IconButton(
              tooltip: context.isUrdu ? 'واپس' : 'Back',
              onPressed: () => setState(() => _selectedTab = 0),
              icon: Icon(Icons.arrow_back_rounded, color: context.comfort.textPrimary),
            ),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              pageTitle,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: context.comfort.textPrimary,
                fontFamily: context.isUrdu ? 'Noori' : null,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );

    switch (selectedTab) {
      case 0:
        return _buildDashboardTab(
          isDesktop: isDesktop,
          isTablet: isTablet,
          todaySLog: todaySLog,
          selectedDateLog: selectedDateLog,
          isPtmForSelectedDate: isPtmForSelectedDate,
          currentStatus: currentStatus,
          leaveStatus: leaveStatus,
          isPtmToday: isPtmToday,
          needsReply: needsReply,
          allLogs: allLogs,
          monthLogs: monthLogsFiltered,
          holidaysData: holidaysData,
          config: displayConfig,
          due: due,
          totalSavings: totalSavings,
          proRatedBaseFee: proRatedBaseFee,
          currentTotalLines: currentTotalLines,
          monthGain: monthGain,
          estCompletionStr: estCompletionStr,
          paceWeekly: paceWeekly,
          overallPace: overallPace,
          daysRemaining: daysRemaining,
          fee: fee,
          congratsCard: congratsCard,
          nearingBanner: nearingBanner,
        );
      case 1:
        // Tab 1: Attendance with Per-Tab Data Filter
        final ptmDate1 = displayConfig.getPtmDate();
        final daysInMonth1 = DateTime(_selectedYear, _selectedMonth + 1, 0).day;
        int presentCount1 = 0;
        int absentCount1 = 0;
        int leaveCount1 = 0;
        int holidayCount1 = 0;
        final List<Map<String, dynamic>> monthDaysList1 = [];

        for (int d = 1; d <= daysInMonth1; d++) {
          final date = DateTime(_selectedYear, _selectedMonth, d);
          final dateStr = DateFormat('yyyy-MM-dd').format(date);
          final isPtm = date.year == ptmDate1.year && date.month == ptmDate1.month && date.day == ptmDate1.day;
          final isPast = date.isBefore(DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day));
          final isToday = d == DateTime.now().day && _selectedMonth == DateTime.now().month && _selectedYear == DateTime.now().year;
          final isSunday = date.weekday == DateTime.sunday;
          final isBeforeJoin = _studentJoinDate != null && DateTime(date.year, date.month, date.day).isBefore(DateTime(_studentJoinDate!.year, _studentJoinDate!.month, _studentJoinDate!.day));

          Map<String, dynamic>? holidayDoc;
          for (final h in holidaysData) {
            final hDate = h['date'] as DateTime?;
            if (hDate != null && hDate.year == date.year && hDate.month == date.month && hDate.day == date.day) {
              holidayDoc = h;
              break;
            }
          }
          final islamicEvent = IslamicCalendarHelper.getIslamicEvent(date);
          final isIslamicHoliday = islamicEvent != null && islamicEvent.isOfficialHoliday;
          final isHoliday = holidayDoc != null || isIslamicHoliday;

          Map<String, dynamic>? statusData;
          try {
            final doc = allLogs.firstWhere((l) => _logDocId(l) == dateStr, orElse: () => null);
            if (doc != null) {
              final rawData = _logDocData(doc);
              if (rawData != null && rawData[widget.studentId] is Map) {
                statusData = Map<String, dynamic>.from(rawData[widget.studentId] as Map);
              }
            }
          } catch (_) {}

          final att = statusData?['attendance']?.toString();
          String statusType = 'unmarked';
          if (isBeforeJoin) {
            statusType = 'before_join';
          } else if (isHoliday) {
            statusType = 'holiday';
            holidayCount1++;
          } else if (att == 'present') {
            statusType = 'present';
            presentCount1++;
          } else if (att == 'leave' || att == 'leave_requested') {
            statusType = 'leave';
            leaveCount1++;
          } else if (att == 'absent' || (isPast && !isSunday)) {
            statusType = 'absent';
            absentCount1++;
          } else if (isSunday) {
            statusType = 'sunday';
          }

          monthDaysList1.add({
            'day': d,
            'date': date,
            'dateStr': dateStr,
            'statusType': statusType,
            'statusData': statusData,
            'isPtm': isPtm,
            'isToday': isToday,
            'holidayName': holidayDoc != null ? (holidayDoc['name']?.toString() ?? 'Holiday') : (islamicEvent != null ? (context.isUrdu ? islamicEvent.titleUr : islamicEvent.titleEn) : null),
          });
        }

        final filteredDaysList1 = monthDaysList1.where((m) {
          if (_attendanceFilter == 'all') return true;
          if (_attendanceFilter == 'present') return m['statusType'] == 'present';
          if (_attendanceFilter == 'absent') return m['statusType'] == 'absent';
          if (_attendanceFilter == 'leave') return m['statusType'] == 'leave';
          if (_attendanceFilter == 'ptm') return m['isPtm'] == true;
          if (_attendanceFilter == 'holidays') return m['statusType'] == 'holiday';
          return true;
        }).toList();

        final c1 = context.comfort;
        final urdu1 = context.isUrdu;
        final narrow1 = MadrassaErp.narrow(context);

        // One dense row per day: status mark · date + Hijri date · badge.
        Widget dayRow(Map<String, dynamic> item) {
          final date = item['date'] as DateTime;
          final isSelected = date.year == _selectedDate.year && date.month == _selectedDate.month && date.day == _selectedDate.day;
          final statusType = item['statusType'] as String;
          final isPtm = item['isPtm'] == true;
          final holidayName = item['holidayName'] as String?;

          final Color tone;
          final String badgeText;
          final IconData badgeIcon;
          if (statusType == 'present') {
            tone = c1.success;
            badgeText = urdu1 ? 'حاضر' : 'Present';
            badgeIcon = Icons.check_circle_rounded;
          } else if (statusType == 'leave') {
            tone = c1.warning;
            badgeText = urdu1 ? 'رخصت' : 'Leave';
            badgeIcon = Icons.event_busy_rounded;
          } else if (statusType == 'holiday') {
            tone = c1.info;
            badgeText = holidayName ?? (urdu1 ? 'تعطیل' : 'Holiday');
            badgeIcon = Icons.beach_access_rounded;
          } else if (isPtm) {
            tone = c1.brand;
            badgeText = urdu1 ? 'پی ٹی ایم میٹنگ' : 'PTM Meeting';
            badgeIcon = Icons.people_rounded;
          } else {
            tone = c1.danger;
            badgeText = urdu1 ? 'غیر حاضر' : 'Absent';
            badgeIcon = Icons.cancel_rounded;
          }

          return InkWell(
            onTap: () {
              setState(() {
                _selectedDate = date;
                _attendanceFilter = 'all';
              });
            },
            child: Container(
              color: isSelected ? c1.brandSoft : null,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), shape: BoxShape.circle),
                  child: Icon(badgeIcon, color: tone, size: 16),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(
                      DateFormat(urdu1 || narrow1 ? 'EEE d MMM yyyy' : 'EEEE, d MMMM yyyy').format(date),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: c1.textPrimary),
                    ),
                    Text(
                      IslamicCalendarHelper.fromGregorian(date).format(isUrdu: urdu1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: c1.textMuted, fontFamilyFallback: const ['Noori']),
                    ),
                  ]),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: narrow1 ? 120 : 220),
                  child: _tonePill(badgeText, tone),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right_rounded, size: 18, color: c1.textMuted),
              ]),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildBackBar(urdu1 ? 'حاضری' : 'Attendance'),
            Row(
              children: [
                Expanded(child: _buildMonthSelector()),
                const SizedBox(width: 8),
                ExportButton(
                  onExcel: () {
                    AppToast.showSnackBar(context, SnackBar(content: Text(context.t('Preparing your Excel report...')), backgroundColor: c1.brand));
                    MadrassaReportHelper.exportIndividualExcel(config: displayConfig, studentId: widget.studentId, studentData: studentData, logs: monthLogs, holidays: holidays);
                  },
                  onPdf: () {
                    AppToast.showSnackBar(context, SnackBar(content: Text(context.t('Preparing your PDF report...')), backgroundColor: c1.brand));
                    MadrassaReportHelper.exportIndividualPdf(config: displayConfig, studentId: widget.studentId, studentData: studentData, logs: monthLogs, holidays: holidays);
                  },
                  isSmall: true,
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Filter Bar
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildTabFilterChip('all', urdu1 ? 'مکمل کیلنڈر' : 'All Calendar', _attendanceFilter == 'all', (val) => setState(() => _attendanceFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('present', urdu1 ? 'حاضر ($presentCount1)' : 'Present ($presentCount1)', _attendanceFilter == 'present', (val) => setState(() => _attendanceFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('absent', urdu1 ? 'غیر حاضر ($absentCount1)' : 'Absent ($absentCount1)', _attendanceFilter == 'absent', (val) => setState(() => _attendanceFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('leave', urdu1 ? 'رخصت ($leaveCount1)' : 'Leave ($leaveCount1)', _attendanceFilter == 'leave', (val) => setState(() => _attendanceFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('ptm', urdu1 ? 'پی ٹی ایم' : 'PTM', _attendanceFilter == 'ptm', (val) => setState(() => _attendanceFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('holidays', urdu1 ? 'تعطیلات ($holidayCount1)' : 'Holidays ($holidayCount1)', _attendanceFilter == 'holidays', (val) => setState(() => _attendanceFilter = val)),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (_attendanceFilter == 'all') ...[
              GuardianAttendanceCalendar(
                // The filter chips above already carry this month's counts.
                showCounts: false,
                studentId: widget.studentId,
                logs: allLogs,
                year: _selectedYear,
                month: _selectedMonth,
                config: config,
                selectedDate: _selectedDate,
                onDateSelected: (d) => setState(() => _selectedDate = d),
                holidaysData: holidaysData,
                joinDate: _studentJoinDate,
              ),
              const SizedBox(height: 12),
              _buildDailyDetailsCard(allLogs, holidaysData, config),
            ] else ...[
              if (filteredDaysList1.isEmpty)
                _emptyState(Icons.filter_list_off_rounded, urdu1 ? 'اس فلٹر کے تحت کوئی دن نہیں ملا' : 'No records match this filter for this month.')
              else
                MadrassaCard(
                  padding: EdgeInsets.zero,
                  child: ClipRRect(
                    borderRadius: MadrassaErp.cardRadius,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      for (var i = 0; i < filteredDaysList1.length; i++) ...[
                        if (i > 0) Divider(height: 1, thickness: 1, color: c1.border),
                        dayRow(filteredDaysList1[i]),
                      ],
                    ]),
                  ),
                ),
            ],
          ],
        );
      case 2:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildBackBar(isNazraStudent
                ? (context.isUrdu ? 'قرآن مجید ناظرہ کی پیشرفت' : 'Quran Majeed Nazra Progress')
                : context.t('Quran Majeed Hifz Progress')),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildTabFilterChip('all', context.isUrdu ? 'تمام پیش رفت' : 'Overall Progress', _quranProgressFilter == 'all', (val) => setState(() => _quranProgressFilter = val)),
                  const SizedBox(width: 8),
                  _buildTabFilterChip('sabak', isNazraStudent ? (context.isUrdu ? 'سبق (ناظرہ)' : 'Sabak (Nazra)') : (context.isUrdu ? 'سبق ریکارڈز' : 'Sabak Progress'), _quranProgressFilter == 'sabak', (val) => setState(() => _quranProgressFilter = val)),
                  if (!isNazraStudent) ...[
                    const SizedBox(width: 8),
                    _buildTabFilterChip('sabki', context.isUrdu ? 'سبقی دہرائی' : 'Sabki Revision', _quranProgressFilter == 'sabki', (val) => setState(() => _quranProgressFilter = val)),
                    const SizedBox(width: 8),
                    _buildTabFilterChip('manzil', context.isUrdu ? 'منزل دہرائی' : 'Manzil Revision', _quranProgressFilter == 'manzil', (val) => setState(() => _quranProgressFilter = val)),
                  ] else ...[
                    const SizedBox(width: 8),
                    _buildTabFilterChip('ruku', context.isUrdu ? 'رُكوع' : 'Ruku', _quranProgressFilter == 'ruku', (val) => setState(() => _quranProgressFilter = val)),
                    const SizedBox(width: 8),
                    _buildTabFilterChip('qaida', context.isUrdu ? 'قاعدہ سبق' : 'Qaida Sabak', _quranProgressFilter == 'qaida', (val) => setState(() => _quranProgressFilter = val)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            _buildQuranProgressCard(
              currentTotalLines: currentTotalLines,
              monthGain: monthGain,
              paceWeekly: paceWeekly,
              overallPace: overallPace,
              daysRemaining: daysRemaining,
              estCompletionStr: estCompletionStr,
              selectedDateLog: selectedDateLog,
            ),
            const SizedBox(height: 12),
            _buildCombinedProgressTab(
              isDesktop: isDesktop,
              isTablet: isTablet,
              allLogs: allLogs,
              holidaysData: holidaysData,
              config: config,
              displayConfig: displayConfig,
              currentTotalLines: currentTotalLines,
              monthGain: monthGain,
              paceWeekly: paceWeekly,
              overallPace: overallPace,
              daysRemaining: daysRemaining,
              estCompletionStr: estCompletionStr,
              congratsCard: congratsCard,
              nearingBanner: nearingBanner,
            ),
          ],
        );
      case 3:
        if (!displayConfig.enableFees || isNazraStudent) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              buildBackBar(context.t('Fee Statement & Breakdown')),
              _emptyState(
                Icons.money_off_rounded,
                isNazraStudent
                    ? (context.isUrdu ? 'ناظرہ کے طلبا کے لیے کوئی فیس لاگو نہیں ہے۔' : 'Fee is not applicable for Nazra students.')
                    : (context.isUrdu ? 'اس برانچ کے لیے فیس کا نظام فعال نہیں ہے۔' : 'Fee system is disabled for this branch.'),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildBackBar(context.t('Fee Statement & Breakdown')),
            _buildFeesTab(
              isDesktop: isDesktop,
              isTablet: isTablet,
              due: due,
              totalSavings: totalSavings,
              proRatedBaseFee: proRatedBaseFee,
              monthSelector: buildFeeMonthSelector(),
              exportButton: buildExportButton(),
              visualFlowCard: buildVisualFlowCard(),
              fee: fee,
              monthLogs: monthLogs,
              holidays: holidays,
              displayConfig: displayConfig,
            ),
          ],
        );
      case 4:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildBackBar(context.t('Account & Guardian Profile')),
            _buildAccountTab(
              isDesktop: isDesktop,
              isTablet: isTablet,
              status: status,
              rejoinRequestStatus: rejoinRequestStatus,
              rejoinReason: rejoinReason,
              rejoinDate: rejoinDate,
              auditList: auditList,
            ),
          ],
        );
      case 5:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buildBackBar(context.isUrdu ? 'رخصت اور جوابات کی درخواستیں' : 'Leave & Reply Requests'),
            _buildRequestsTab(
              allLogs: allLogs,
              isParentView: widget.isParentView,
              studentId: widget.studentId,
              branchId: widget.branchId,
            ),
          ],
        );
      default:
        return const SizedBox();
    }
  }

  Future<void> _approveLeaveRequest(String branchId, String dateStr, String targetStudentId) async {
    final effBranch = _effectiveBranch;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existingDay = MadrassaLocalStorage.getDailyLogCached(effBranch, dateStr);
    final existingStudent = existingDay?[targetStudentId] is Map ? existingDay![targetStudentId] as Map : null;
    final reqAt = existingStudent?['leaveRequestedAt'] ?? existingStudent?['timestamp'];
    final decidedBy = FirebaseAuth.instance.currentUser?.displayName ??
        FirebaseAuth.instance.currentUser?.email ??
        'Teacher';
    await MadrassaLocalStorage.saveLogRecordLocal(
      branchId: effBranch,
      dateKey: dateStr,
      logData: {
        targetStudentId: {
          'attendance': 'leave',
          'leaveStatus': 'approved',
          'isParentRequested': false,
          'leaveDecidedAt': nowIso,
          'leaveDecidedBy': decidedBy,
          if (reqAt != null) 'leaveDecidedFor': reqAt,
          'leaveApprovedBy': decidedBy,
          'leaveApprovalTime': nowIso,
          'uniform': 'leave',
          'isLate': false,
          'timing': 'on_time',
          'arrivalTime': null,
        }
      },
      editorName: decidedBy,
      editorRole: 'teacher',
    ).timeout(const Duration(seconds: 6), onTimeout: () {});
    if (mounted) setState(() {});
  }

  Future<void> _denyLeaveRequest(String branchId, String dateStr, String targetStudentId) async {
    final effBranch = _effectiveBranch;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existingDay = MadrassaLocalStorage.getDailyLogCached(effBranch, dateStr);
    final existingStudent = existingDay?[targetStudentId] is Map ? existingDay![targetStudentId] as Map : null;
    final reqAt = existingStudent?['leaveRequestedAt'] ?? existingStudent?['timestamp'];
    final decidedBy = FirebaseAuth.instance.currentUser?.displayName ??
        FirebaseAuth.instance.currentUser?.email ??
        'Teacher';
    await MadrassaLocalStorage.saveLogRecordLocal(
      branchId: effBranch,
      dateKey: dateStr,
      logData: {
        targetStudentId: {
          'attendance': 'absent',
          'leaveStatus': 'denied',
          'isParentRequested': false,
          'leaveDecidedAt': nowIso,
          'leaveDecidedBy': decidedBy,
          if (reqAt != null) 'leaveDecidedFor': reqAt,
          'leaveDeniedBy': decidedBy,
          'leaveDenialTime': nowIso,
          'uniform': false,
          'isLate': false,
          'timing': 'on_time',
          'arrivalTime': null,
        }
      },
      editorName: decidedBy,
      editorRole: 'teacher',
    ).timeout(const Duration(seconds: 6), onTimeout: () {});
    if (mounted) setState(() {});
  }

  Widget _buildRequestsTab({
    required List<dynamic> allLogs,
    required bool isParentView,
    required String studentId,
    required String branchId,
  }) {
    final List<Map<String, dynamic>> requestsList = [];

    for (final logDoc in allLogs) {
      final dateStr = _logDocId(logDoc);
      final rawData = _logDocData(logDoc);
      if (rawData == null) continue;

      rawData.forEach((stId, val) {
        if (val is Map) {
          final studentDataMap = Map<String, dynamic>.from(val);
          final attendance = studentDataMap['attendance']?.toString().toLowerCase().trim();
          final rawStatus = studentDataMap['leaveStatus']?.toString().toLowerCase().trim();
          String leaveStatus;
          if (rawStatus == 'declined') {
            leaveStatus = 'denied';
          } else if (rawStatus == null || rawStatus.isEmpty) {
            leaveStatus = attendance == 'leave'
                ? 'approved'
                : (attendance == 'present' ? 'cancelled' : 'pending');
          } else if (rawStatus == 'pending' && attendance == 'present') {
            leaveStatus = 'cancelled';
          } else {
            leaveStatus = rawStatus;
          }
          final hasLeaveRequest = attendance == 'leave_requested' || attendance == 'leave' || studentDataMap.containsKey('leaveReason');
          final parentReplied = studentDataMap['parentReplied'] == true || studentDataMap.containsKey('parentReplyText') || studentDataMap.containsKey('parentReplyMessage');

          if (isParentView && stId != studentId) return;

          final studentName = stId == widget.studentId
              ? (studentData['name'] ?? 'Student')
              : (studentDataMap['name'] ?? 'Student ($stId)');

          if (hasLeaveRequest) {
            final ts = studentDataMap['leaveRequestedAt'] ?? studentDataMap['timestamp'];
            final reqDate = ts != null
                ? _parseDateTime(ts, DateTime.tryParse(dateStr) ?? DateTime.now())
                : (DateTime.tryParse(dateStr) ?? DateTime.now());

            requestsList.add({
              'id': '${dateStr}_leave_$stId',
              'type': 'leave',
              'dateStr': dateStr,
              'date': reqDate,
              'studentId': stId,
              'studentName': studentName,
              'reason': studentDataMap['leaveReason'] ?? (context.isUrdu ? 'رخصت کی درخواست' : 'Leave Request'),
              'status': leaveStatus,
            });
          }

          if (parentReplied) {
            DateTime reqDate;
            final ts = studentDataMap['parentReplyTime'] ?? studentDataMap['timestamp'];
            if (ts is Timestamp) {
              reqDate = ts.toDate();
            } else {
              reqDate = DateTime.tryParse(dateStr) ?? DateTime.now();
            }

            requestsList.add({
              'id': '${dateStr}_reply_$stId',
              'type': 'reply',
              'dateStr': dateStr,
              'date': reqDate,
              'studentId': stId,
              'studentName': studentName,
              'reason': studentDataMap['parentReplyText'] ?? studentDataMap['parentReplyMessage'] ?? (context.isUrdu ? 'استاد کو جواب بھیجا گیا' : 'Reply sent to teacher'),
              'status': 'approved',
            });
          }
        }
      });
    }

    requestsList.sort((a, b) => (b['date'] as DateTime).compareTo(a['date'] as DateTime));

    final filtered = requestsList.where((r) {
      if (_requestStatusFilter == 'all') return true;
      return r['status'] == _requestStatusFilter;
    }).toList();

    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final noori = urdu ? 'Noori' : null;

    // One compact row per request: type icon · what / when · reason · status
    // (teachers also get Approve / Deny on a pending leave).
    Widget requestRow(Map<String, dynamic> req) {
      final isLeave = req['type'] == 'leave';
      final status = req['status'] as String;
      final reqDate = req['date'] as DateTime;
      final dateFormatted = DateFormat('dd-MM-yyyy, hh:mm a').format(reqDate);

      final Color tone;
      final String statusLabel;
      if (status == 'approved') {
        tone = c.success;
        statusLabel = urdu ? 'منظور شدہ' : 'Approved';
      } else if (status == 'denied' || status == 'declined') {
        tone = c.danger;
        statusLabel = urdu ? 'مسترد' : 'Denied';
      } else if (status == 'cancelled') {
        tone = c.textMuted;
        statusLabel = urdu ? 'منسوخ (حاضر)' : 'Cancelled (Present)';
      } else {
        tone = c.warning;
        statusLabel = urdu ? 'زیر التوا' : 'Pending';
      }

      final showDecision = !isParentView && status == 'pending' && isLeave;
      final decision = Wrap(spacing: 6, runSpacing: 6, children: [
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.success,
            side: BorderSide(color: c.success.withValues(alpha: 0.5)),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () => _approveLeaveRequest(branchId, req['dateStr'], req['studentId']),
          icon: const Icon(Icons.check_rounded, size: 16),
          label: Text(urdu ? 'منظور کریں' : 'Approve', style: TextStyle(fontSize: 12, fontFamily: noori)),
        ),
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.danger,
            side: BorderSide(color: c.danger.withValues(alpha: 0.5)),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () => _denyLeaveRequest(branchId, req['dateStr'], req['studentId']),
          icon: const Icon(Icons.close_rounded, size: 16),
          label: Text(urdu ? 'مسترد کریں' : 'Deny', style: TextStyle(fontSize: 12, fontFamily: noori)),
        ),
      ]);

      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Icon(isLeave ? Icons.event_busy_rounded : Icons.reply_rounded, size: 17, color: tone),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(
                isLeave ? (urdu ? 'رخصت کی درخواست' : 'Leave Request') : (urdu ? 'جواب کی تصدیق' : 'Reply Verification'),
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5, color: c.textPrimary, fontFamily: noori),
              ),
              Text(
                '${req['studentName']}  ·  ${req['dateStr']}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: c.textMuted, fontFamilyFallback: const ['Noori']),
              ),
              const SizedBox(height: 4),
              Text(
                req['reason'].toString(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, height: 1.4, color: c.textSecondary, fontFamilyFallback: const ['Noori']),
              ),
              if (narrow) ...[
                const SizedBox(height: 4),
                Text(dateFormatted, style: TextStyle(fontSize: 11, color: c.textMuted)),
              ],
              if (showDecision && narrow) ...[const SizedBox(height: 8), decision],
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            _tonePill(statusLabel, tone),
            if (!narrow) ...[
              const SizedBox(height: 4),
              Text(dateFormatted, style: TextStyle(fontSize: 11, color: c.textMuted)),
            ],
          ]),
          if (showDecision && !narrow) ...[const SizedBox(width: 10), decision],
        ]),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _filterChip('all', urdu ? 'تمام (${requestsList.length})' : 'All (${requestsList.length})'),
              const SizedBox(width: 8),
              _filterChip('pending', urdu ? 'زیر التوا' : 'Pending'),
              const SizedBox(width: 8),
              _filterChip('approved', urdu ? 'منظور شدہ' : 'Approved'),
              const SizedBox(width: 8),
              _filterChip('denied', urdu ? 'مسترد شدہ' : 'Denied'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          _emptyState(Icons.inbox_rounded, urdu ? 'کوئی درخواست نہیں ملی' : 'No requests found')
        else
          MadrassaCard(
            padding: EdgeInsets.zero,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < filtered.length; i++) ...[
                if (i > 0) Divider(height: 1, thickness: 1, color: c.border),
                requestRow(filtered[i]),
              ],
            ]),
          ),
      ],
    );
  }

  /// A small status badge: the tone at 12 % with the tone as text colour.
  Widget _tonePill(String text, Color tone, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 13, color: tone), const SizedBox(width: 4)],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tone, fontFamily: context.isUrdu ? 'Noori' : null, fontFamilyFallback: const ['Noori']),
          ),
        ),
      ]),
    );
  }

  /// Empty list / nothing-to-show message inside a plain card.
  Widget _emptyState(IconData icon, String text) {
    final c = context.comfort;
    return MadrassaCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 32, color: c.textMuted),
        const SizedBox(height: 8),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5, color: c.textMuted, fontFamily: context.isUrdu ? 'Noori' : null),
        ),
      ]),
    );
  }

  Widget _filterChip(String filterVal, String label) => _buildTabFilterChip(
        filterVal,
        label,
        _requestStatusFilter == filterVal,
        (v) => setState(() => _requestStatusFilter = v),
      );

  /// One chip style for every filter row: calm outline when off, soft brand
  /// tint with brand text when on (no solid green / red / amber blocks).
  Widget _buildTabFilterChip(String filterVal, String label, bool isSelected, ValueChanged<String> onSelected) {
    final c = context.comfort;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => onSelected(filterVal),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: isSelected ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: isSelected ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (isSelected) ...[Icon(Icons.check_rounded, size: 15, color: c.brand), const SizedBox(width: 4)],
          Text(
            label,
            style: TextStyle(
              color: isSelected ? c.brand : c.textSecondary,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              fontSize: 12.5,
              fontFamily: context.isUrdu ? 'Noori' : null,
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 1. Get live cached student data from local Hive
    final cachedStudent = MadrassaLocalStorage.getStudentCached(widget.branchId, widget.studentId);
    if (cachedStudent != null) {
      _liveStudentData = cachedStudent;
    }

    final effBranch = _effectiveBranch;
    final initialLogs = MadrassaLocalStorage.getLogsForMonthCached(effBranch, _selectedYear, _selectedMonth);
    final initialConfig = MadrassaLocalStorage.getConfigCached(effBranch) ??
        MadrassaConfig(id: 'current', year: _selectedYear, month: _selectedMonth);
    final initialHolidays = MadrassaLocalStorage.getHolidaysCached(effBranch);

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _logsStream,
      initialData: initialLogs,
      builder: (context, logSnap) {
        if (logSnap.hasError) return _ErrorView('Logs Error: ${logSnap.error}');
        
        return StreamBuilder<MadrassaConfig>(
          stream: _configStream,
          initialData: initialConfig,
          builder: (context, configSnap) {
            if (configSnap.hasError) {
              debugPrint('[ParentReportCard] Config error handled gracefully: ${configSnap.error}');
            }
            
            return StreamBuilder<List<Map<String, dynamic>>>(
              stream: _holidaysStream,
              initialData: initialHolidays,
              builder: (context, holidaySnap) {
                if (holidaySnap.hasError) return _ErrorView('Holidays Error: ${holidaySnap.error}');

                if ((logSnap.connectionState == ConnectionState.waiting && !logSnap.hasData) ||
                    (configSnap.connectionState == ConnectionState.waiting && !configSnap.hasData && !configSnap.hasError) ||
                    (holidaySnap.connectionState == ConnectionState.waiting && !holidaySnap.hasData)) {
                  return ColoredBox(
                    color: context.comfort.background,
                    child: Center(child: CircularProgressIndicator(color: context.comfort.brand)),
                  );
                }

                if (!logSnap.hasData || (!configSnap.hasData && !configSnap.hasError) || !holidaySnap.hasData) {
                  return const _ErrorView('Waiting for data...');
                }

                final now = DateTime.now();
                final allLogs = logSnap.data ?? [];
                final config = configSnap.data ?? MadrassaConfig(id: 'current', year: now.year, month: now.month);
                
                final currentYear = _selectedYear;
                final currentMonth = _selectedMonth;
                final holidays = (holidaySnap.data ?? [])
                    .map((d) => _parseDateTime(d['date']))
                    .toList();
                final workingDays = MadrassaFeeLogic.getWorkingDaysCount(currentYear, currentMonth, holidays);
                final monthLogs = allLogs;

                final isFeeEnabled = (config.enableFees != false) && LocalStorageService.isMadrassaFeeEnabled(widget.branchId);

                final displayConfig = MadrassaConfig(
                  id: config.id,
                  year: currentYear,
                  month: currentMonth,
                  ptmDay: config.ptmDay,
                  baseFee: config.baseFee,
                  ptmDeduction: config.ptmDeduction,
                  messageTotalDeduction: config.messageTotalDeduction,
                  attendanceMaxDeduction: config.attendanceMaxDeduction,
                  uniformMaxDeduction: config.uniformMaxDeduction,
                  enableFees: isFeeEnabled,
                  auditLog: config.auditLog,
                );

                final fee = MadrassaFeeLogic.calculateStudentFee(
                  studentId: widget.studentId,
                  studentData: studentData,
                  logs: monthLogs,
                  config: displayConfig,
                  totalWorkingDays: workingDays,
                  holidays: holidays,
                );


                final estData = _calculateEstimationData(allLogs);
                final int currentTotalLines = estData['totalMemorized'] as int;
                final double paceWeekly = estData['paceWeekly'] as double;
                final double overallPace = estData['recentDailyRate'] as double;
                final double daysRemaining = estData['daysRemaining'] as double;
                final String estCompletionStr = estData['estCompletionStr'] as String;

                final status = studentData['status'] ?? 'active';
                final rejoinRequestStatus = studentData['rejoinRequestStatus'];
                final rejoinReason = studentData['rejoinRequestReason'];
                final rejoinDate = studentData['rejoinRequestDate'] != null ? _parseDateTime(studentData['rejoinRequestDate']) : null;

                final todayStr = DateFormat('yyyy-MM-dd').format(now);
                final cachedToday = MadrassaLocalStorage.getDailyLogCached(_effectiveBranch, todayStr);
                final cachedTodayLog = (cachedToday != null && cachedToday[widget.studentId] is Map)
                    ? Map<String, dynamic>.from(cachedToday[widget.studentId] as Map)
                    : <String, dynamic>{};

                Map<String, dynamic> firestoreTodayLog = {};
                try {
                  final todayDoc = allLogs.firstWhere((l) => _logDocId(l) == todayStr, orElse: () => <String, dynamic>{});
                  final tData = _logDocData(todayDoc);
                  if (tData != null && tData[widget.studentId] is Map) {
                    firestoreTodayLog = Map<String, dynamic>.from(tData[widget.studentId] as Map);
                  }
                } catch (_) {}

                final Map<String, dynamic> todaySLog = {
                  ...firestoreTodayLog,
                  ...cachedTodayLog,
                };
                final currentStatus = todaySLog['attendance']?.toString() ?? 'unknown';

                final ptmDate = displayConfig.getPtmDate();
                final isPtmToday = now.year == ptmDate.year && now.month == ptmDate.month && now.day == ptmDate.day;

                final selectedDateStr = DateFormat('yyyy-MM-dd').format(_selectedDate);
                final cachedSelected = MadrassaLocalStorage.getDailyLogCached(_effectiveBranch, selectedDateStr);
                final cachedSelectedLog = (cachedSelected != null && cachedSelected[widget.studentId] is Map)
                    ? Map<String, dynamic>.from(cachedSelected[widget.studentId] as Map)
                    : <String, dynamic>{};

                Map<String, dynamic> firestoreSelectedLog = {};
                try {
                  final selDoc = allLogs.firstWhere((l) => _logDocId(l) == selectedDateStr, orElse: () => <String, dynamic>{});
                  final sData = _logDocData(selDoc);
                  if (sData != null && sData[widget.studentId] is Map) {
                    firestoreSelectedLog = Map<String, dynamic>.from(sData[widget.studentId] as Map);
                  }
                } catch (_) {}

                final Map<String, dynamic> selectedDateLog = {
                  ...firestoreSelectedLog,
                  ...cachedSelectedLog,
                };

                final isPtmForSelectedDate = _selectedDate.year == ptmDate.year &&
                    _selectedDate.month == ptmDate.month &&
                    _selectedDate.day == ptmDate.day;
                final selectedDateParentReplied = selectedDateLog['parentReplied'] == true;
                final needsReply = status == 'active' && !selectedDateParentReplied;
                final rawTodayLeaveStatus = todaySLog['leaveStatus']?.toString().toLowerCase().trim();
                final leaveStatus = rawTodayLeaveStatus == 'declined'
                    ? 'denied'
                    : ((rawTodayLeaveStatus == null || rawTodayLeaveStatus.isEmpty)
                        ? (currentStatus == 'leave' ? 'approved' : 'pending')
                        : rawTodayLeaveStatus);

                final holidaysData = (holidaySnap.data ?? []).map((d) {
                  final date = _parseDateTime(d['date']);
                  final name = d.containsKey('name') ? d['name']?.toString() ?? 'Holiday' : 'Holiday';
                  return {'date': date, 'name': name};
                }).toList();

                final rawAudit = studentData['auditLog'];
                final auditListRaw = rawAudit is List ? rawAudit : [];
                final auditList = List<Map<String, dynamic>>.from(
                  auditListRaw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)),
                );

                final currentUser = _fbUser;
                final guardianUsername = currentUser?.email ??
                    studentData['guardianEmail']?.toString() ??
                    studentData['contactPhone']?.toString() ??
                    studentData['guardianName']?.toString() ?? '';

                final userThemeKey = guardianUsername.isNotEmpty ? guardianUsername : widget.studentId;

                return ValueListenableBuilder(
                  valueListenable: UserThemeService.listenable(),
                  builder: (context, Box box, _) {
                    final isDark = UserThemeService.isDarkMode();

                    // Inside the executive shell its header already shows the
                    // title, sync and dark mode. Keep only what is unique here
                    // (back to family, child switcher, Accounts) in a slim bar.
                    final hosted = HomeModuleHost.isModuleRoot(context);

                    return MadrassaThemeScope(child: _urduSafe(Builder(builder: (context) {
                    // Read inside the theme scope so the chosen theme / dark mode applies.
                    final appBarBg = context.comfort.surface;
                    final barFg = context.comfort.textPrimary;
                    final scaffoldBg = context.comfort.background;
                    return Scaffold(
                      backgroundColor: scaffoldBg,
                      appBar: AppBar(
                        backgroundColor: appBarBg,
                        elevation: 0,
                        toolbarHeight: hosted ? 44 : null,
                        automaticallyImplyLeading: false,
                        iconTheme: IconThemeData(color: context.comfort.textSecondary),
                        surfaceTintColor: Colors.transparent,
                        shape: Border(bottom: BorderSide(color: context.comfort.border)),
                        leading: widget.onBackToSummary != null
                            ? IconButton(
                                icon: Icon(Icons.arrow_back, color: barFg),
                                tooltip: context.t('Back to Family Summary'),
                                onPressed: widget.onBackToSummary,
                              )
                            : hosted
                                ? null
                                : Padding(
                                    padding: const EdgeInsets.all(8.0),
                                    child: Image.asset('assets/logo/gmwf-1.webp', fit: BoxFit.contain),
                                  ),
                        titleSpacing: hosted && widget.onBackToSummary == null ? 16 : null,
                        // One bar only: inside the shell (one child) it names the child, so
                        // the bar is never an empty strip with just ⋮ on it.
                        title: widget.headerTitle ??
                            (hosted && widget.allDocs.length <= 1
                            ? Row(children: [
                                _homeAvatar(context, studentData, 28),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    (studentData['name'] ?? '').toString(),
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w700,
                                      color: barFg,
                                      fontFamily: context.isUrdu ? 'Noori' : null,
                                      fontFamilyFallback: const ['Noori'],
                                    ),
                                  ),
                                ),
                              ])
                            : widget.allDocs.length <= 1
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      context.isUrdu ? 'گلزار مدینہ مدرسہ' : 'Gulzar Madina Madrassa',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.bold,
                                        color: barFg,
                                        fontFamily: context.isUrdu ? 'Noori' : null,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    () {
                                      final g = (widget.studentData['guardianName'] ?? widget.studentData['guardianFullName'] ?? widget.studentData['fatherName'])?.toString().trim();
                                      if (g != null && g.isNotEmpty) {
                                        return context.isUrdu ? 'سرپرست: $g' : 'Guardian: $g';
                                      }
                                      if (guardianUsername.isNotEmpty) {
                                        return context.isUrdu ? 'سرپرست: $guardianUsername' : 'Guardian: $guardianUsername';
                                      }
                                      return context.isUrdu ? 'پورٹل سرپرست' : 'Guardian Portal';
                                    }(),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: context.comfort.textMuted,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              )
                            : DropdownButtonHideUnderline(
                                child: DropdownButton<int>(
                                  value: widget.selectedIndex,
                                  dropdownColor: context.comfort.surfaceRaised,
                                  icon: Icon(Icons.arrow_drop_down, color: barFg),
                                  isExpanded: true,
                                  style: TextStyle(color: barFg, fontWeight: FontWeight.bold, fontSize: 15),
                                  selectedItemBuilder: (BuildContext context) {
                                    return widget.allDocs.map<Widget>((doc) {
                                      final d = doc is Map ? Map<String, dynamic>.from(doc) : (doc is DocumentSnapshot ? (doc.data() as Map<String, dynamic>?) ?? {} : <String, dynamic>{});
                                      final name = d['name'] ?? 'Student';
                                      return Text(
                                        name,
                                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: barFg, fontFamily: context.isUrdu ? 'Noori' : null, fontFamilyFallback: const ['Noori']),
                                        overflow: TextOverflow.ellipsis,
                                      );
                                    }).toList();
                                  },
                                  items: List.generate(widget.allDocs.length, (index) {
                                    final d = widget.allDocs[index];
                                    final dData = d is Map ? Map<String, dynamic>.from(d) : (d is DocumentSnapshot ? (d.data() as Map<String, dynamic>?) ?? {} : <String, dynamic>{});
                                    final name = dData['name'] ?? 'Student';
                                    return DropdownMenuItem<int>(
                                      value: index,
                                      child: Text(name, style: TextStyle(color: barFg, fontFamilyFallback: const ['Noori'])),
                                    );
                                  }),
                                  onChanged: (val) {
                                    if (val != null) {
                                      widget.onStudentChanged(val);
                                    }
                                  },
                                ),
                              )),
                        actions: [
                          ...widget.headerActions,
                          // One ⋮ menu: refresh, language, theme, account, sign out.
                          _parentMenu(context, userThemeKey: userThemeKey),
                          const SizedBox(width: 4),
                        ],
                      ),
                      body: _parentBody(
                        context,
                        isDark: isDark,
                        todaySLog: todaySLog,
                        selectedDateLog: selectedDateLog,
                        isPtmForSelectedDate: isPtmForSelectedDate,
                        currentStatus: currentStatus,
                        leaveStatus: leaveStatus,
                        isPtmToday: isPtmToday,
                        needsReply: needsReply,
                        allLogs: allLogs,
                        holidaysData: holidaysData,
                        config: config,
                        displayConfig: displayConfig,
                        monthLogs: monthLogs,
                        holidays: holidays,
                        fee: fee,
                        currentTotalLines: currentTotalLines,
                        paceWeekly: paceWeekly,
                        overallPace: overallPace,
                        daysRemaining: daysRemaining,
                        estCompletionStr: estCompletionStr,
                        status: status,
                        rejoinRequestStatus: rejoinRequestStatus,
                        rejoinReason: rejoinReason,
                        rejoinDate: rejoinDate,
                        auditList: auditList,
                      ),
                    );
                    })));
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  /// The parents' one ⋮ menu: refresh, language, theme, account, sign out.
  Widget _parentMenu(BuildContext context, {required String userThemeKey}) {
    final urdu = context.isUrdu;
    PopupMenuItem<String> item(String v, IconData icon, String text, {Color? color, bool checked = false}) => PopupMenuItem<String>(
          value: v,
          height: 42,
          child: Row(children: [
            Icon(icon, size: 18, color: color ?? context.comfort.brand),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: TextStyle(fontSize: 13.5, color: color, fontFamily: urdu ? 'Noori' : null))),
            if (checked) Icon(Icons.check_rounded, size: 18, color: context.comfort.brand),
          ]),
        );
    return PopupMenuButton<String>(
      tooltip: urdu ? 'مزید' : 'Menu',
      icon: const Icon(Icons.more_vert_rounded),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (v) async {
        if (v == 'refresh') {
          _showRefresh(context);
        } else if (v.startsWith('lang:')) {
          try {
            await Provider.of<MadrassaLanguageProvider>(context, listen: false).setLanguage(v.substring(5));
          } catch (_) {}
        } else if (v == 'appearance') {
          await AppearanceDialog.show(context);
        } else if (v == 'account') {
          setState(() => _selectedTab = _selectedTab == 4 ? 0 : 4);
        } else if (v == 'logout') {
          widget.onLogout?.call();
        }
      },
      itemBuilder: (_) => [
        item('refresh', Icons.sync_rounded, urdu ? 'تازہ معلومات لائیں' : 'Refresh data'),
        const PopupMenuDivider(),
        item('lang:ur', Icons.translate_rounded, 'اردو', checked: urdu),
        item('lang:en', Icons.translate_rounded, 'English', checked: !urdu),
        item('appearance', Icons.palette_outlined, urdu ? 'تھیم اور ظاہری شکل' : 'Theme & Appearance'),
        const PopupMenuDivider(),
        item('account', _selectedTab == 4 ? Icons.home_rounded : Icons.account_circle_rounded,
            _selectedTab == 4 ? (urdu ? 'ہوم' : 'Home') : (urdu ? 'میرا اکاؤنٹ' : 'My account')),
        if (widget.onLogout != null)
          PopupMenuItem<String>(value: 'logout', height: 42, child: GmwfLogoutMenuRow(urdu: urdu)),
      ],
    );
  }

  Widget _parentBody(
    BuildContext context, {
    required bool isDark,
    required Map<String, dynamic> todaySLog,
    required Map<String, dynamic> selectedDateLog,
    required bool isPtmForSelectedDate,
    required String currentStatus,
    required String leaveStatus,
    required bool isPtmToday,
    required bool needsReply,
    required List<dynamic> allLogs,
    required List<Map<String, dynamic>> holidaysData,
    required MadrassaConfig config,
    required MadrassaConfig displayConfig,
    required List<dynamic> monthLogs,
    required List<DateTime> holidays,
    required Map<String, dynamic> fee,
    required int currentTotalLines,
    required double paceWeekly,
    required double overallPace,
    required double daysRemaining,
    required String estCompletionStr,
    required String status,
    required String? rejoinRequestStatus,
    required String? rejoinReason,
    required DateTime? rejoinDate,
    required List<Map<String, dynamic>> auditList,
  }) {
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          // ── Islamic Pattern Background ──
                          Positioned.fill(
                            child: Opacity(
                              opacity: isDark ? 0.085 : 0.11,
                              child: GDecorativeImage.asset(
                                'assets/images/islamic_pattern.webp',
                                fit: BoxFit.cover,
                                repeat: ImageRepeat.repeat,
                                color: context.comfort.warning,
                                colorBlendMode: BlendMode.srcIn,
                              ),
                            ),
                          ),
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final isDesktop = constraints.maxWidth > 900;
                              final isTablet = constraints.maxWidth >= 600 && constraints.maxWidth <= 900;
                              // Window height, so the desktop home can fill it (no empty band).
                              _viewportH = constraints.maxHeight.isFinite ? constraints.maxHeight : 0;

                              final page = RefreshIndicator(
                                key: _refreshKey,
                                onRefresh: () => _syncLatestData(context),
                                color: context.comfort.brand,
                                child: SingleChildScrollView(
                                  physics: const AlwaysScrollableScrollPhysics(),
                                  padding: EdgeInsets.symmetric(
                                    horizontal: isDesktop ? 32 : (isTablet ? 24 : 16),
                                    vertical: 20,
                                  ),
                                  child: Center(
                                    child: Container(
                                      // Wider on desktop for the three-column home.
                                      constraints: BoxConstraints(maxWidth: isDesktop ? 1440 : 1200),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        // Is this information current? (user, 2026-12-05)
                                        if (_selectedTab == 0)
                                          _DataFreshnessBar(
                                            branchId: _effectiveBranch,
                                            refreshing: _isSyncing,
                                            onRefresh: () => _showRefresh(context),
                                          ),
                                        _buildTabContent(
                                      _selectedTab,
                                      isDesktop: isDesktop,
                                      isTablet: isTablet,
                                      todaySLog: todaySLog,
                                      selectedDateLog: selectedDateLog,
                                      isPtmForSelectedDate: isPtmForSelectedDate,
                                      currentStatus: currentStatus,
                                      leaveStatus: leaveStatus,
                                      isPtmToday: isPtmToday,
                                      needsReply: needsReply,
                                      allLogs: allLogs,
                                      holidaysData: holidaysData,
                                      config: config,
                                      displayConfig: displayConfig,
                                      monthLogs: monthLogs,
                                      holidays: holidays,
                                      fee: fee,
                                      currentTotalLines: currentTotalLines,
                                      paceWeekly: paceWeekly,
                                      overallPace: overallPace,
                                      daysRemaining: daysRemaining,
                                      estCompletionStr: estCompletionStr,
                                      status: status,
                                      rejoinRequestStatus: rejoinRequestStatus,
                                      rejoinReason: rejoinReason,
                                      rejoinDate: rejoinDate,
                                      auditList: auditList,
                                    ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                              // Desktop (user, 2026-12-02): a side menu for the sections instead
                              // of opening each one as a phone-style page with a back button.
                              if (!isDesktop) return page;
                              return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                _sectionMenu(context, showFees: displayConfig.enableFees && !isNazraStudent),
                                Expanded(child: page),
                              ]);
                          },
                          ),
                        ],
                      );
  }

  /// Desktop side menu of the guardian portal's sections.
  Widget _sectionMenu(BuildContext context, {required bool showFees}) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final items = <(int, IconData, String)>[
      (0, Icons.home_rounded, urdu ? 'ہوم' : 'Home'),
      (1, Icons.event_available_rounded, urdu ? 'حاضری' : 'Attendance'),
      (2, Icons.menu_book_rounded, isNazraStudent ? (urdu ? 'ناظرہ کی پیشرفت' : 'Nazra progress') : (urdu ? 'حفظ کی پیشرفت' : 'Hifz progress')),
      if (showFees) (3, Icons.payments_rounded, urdu ? 'فیس' : 'Fees'),
      (4, Icons.account_circle_rounded, urdu ? 'میرا اکاؤنٹ' : 'My account'),
    ];
    return Container(
      width: 220,
      decoration: BoxDecoration(
        color: c.surface,
        border: BorderDirectional(end: BorderSide(color: c.border)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 14, 10, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 8, 12),
          child: Row(children: [
            _homeAvatar(context, studentData, 36),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  (studentData['name'] ?? '').toString(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: c.textPrimary, fontFamilyFallback: const ['Noori']),
                ),
                Text(
                  [
                    if ((studentData['rollNumber'] ?? '').toString().isNotEmpty)
                      '${urdu ? 'رول نمبر' : 'Roll'} ${studentData['rollNumber']}',
                    isNazraStudent ? (urdu ? 'ناظرہ' : 'Nazra') : (urdu ? 'حفظ' : 'Hifz'),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: c.textMuted, fontFamily: urdu ? 'Noori' : null),
                ),
              ]),
            ),
          ]),
        ),
        Divider(height: 1, color: c.border),
        const SizedBox(height: 8),
        for (final (tab, icon, label) in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Material(
              color: _selectedTab == tab ? c.brandSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () => _selectedTab == tab ? null : _changeTab(tab),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                  child: Row(children: [
                    Icon(icon, size: 19, color: _selectedTab == tab ? c.brand : c.textSecondary),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: _selectedTab == tab ? FontWeight.w700 : FontWeight.w500,
                          color: _selectedTab == tab ? c.brandStrong : c.textPrimary,
                          fontFamily: urdu ? 'Noori' : null,
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// The UI font has no Urdu letters: every text on this screen falls back to
/// Noori Nastaliq for them (also titles and buttons, which take theme styles).
Widget _urduSafe(Widget child) => Builder(builder: (context) {
      final theme = Theme.of(context);
      return Theme(
        data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
        child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
      );
    });

class _ErrorView extends StatelessWidget {
  final String message;
  const _ErrorView(this.message);
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: Text(message, style: TextStyle(color: context.comfort.danger))));
}

class _SectionTitle extends StatelessWidget {
  final String label;
  final IconData icon;
  const _SectionTitle({required this.label, required this.icon});
  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: c.brand),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 15,
              color: c.textPrimary,
              fontFamily: context.isUrdu ? 'Noori' : null,
              fontFamilyFallback: const ['Noori'],
            ),
          ),
        ),
      ],
    );
  }
}

enum _GDay { none, beforeJoin, holiday, sunday, present, late, leave, absent, closed, notMarked }

/// Guardian attendance calendar in the app's one calendar look ([GmwfMonthGrid], redesign
/// 2026-12-05, look only): Monday first, a soft fill + dot per status (present, late, absent,
/// leave, holiday, closed, not marked), Sundays tinted, today's number in a filled circle, the
/// picked day outlined, a PTM icon in the corner, and a legend with the month's counts.
/// Reads exactly what it read before: the month's logs plus the local day-log cache.
/// "Closed" = a past working day on which nobody was marked (the fee rule's closed day);
/// "Not marked" = others were marked that day but this student was not.
class GuardianAttendanceCalendar extends StatelessWidget {
  final String studentId;
  final List<dynamic> logs;
  final int year;
  final int month;
  final MadrassaConfig config;
  final DateTime selectedDate;
  final ValueChanged<DateTime> onDateSelected;
  final List<Map<String, dynamic>> holidaysData;
  final DateTime? joinDate;
  final String? branchId;

  /// False inside a card that already has a frame (no box inside a box).
  final bool framed;

  /// Legend shows the month's counts ("Present 3"); false = colour key only.
  final bool showCounts;

  /// Today (tests only; null = the clock).
  final DateTime? now;

  const GuardianAttendanceCalendar({
    super.key,
    this.framed = true,
    this.showCounts = true,
    this.now,
    required this.studentId,
    required this.logs,
    required this.year,
    required this.month,
    required this.config,
    required this.selectedDate,
    required this.onDateSelected,
    required this.holidaysData,
    this.joinDate,
    this.branchId,
  });

  static const _urduWeekdays = ['پیر', 'منگل', 'بدھ', 'جمعرات', 'جمعہ', 'ہفتہ', 'اتوار'];

  static bool _hasMark(dynamic m) {
    if (m is! Map) return false;
    final a = m['attendance']?.toString().toLowerCase().trim() ?? '';
    return a == 'present' || a == 'absent' || a == 'leave' || a == 'late';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final clock = now ?? DateTime.now();
    final todayZero = DateTime(clock.year, clock.month, clock.day);
    final daysInMonth = DateTime(year, month + 1, 0).day;
    // The PTM of the month on screen (the fee rule reads the same date).
    final ptmDate = config.getPtmDate(targetYear: year, targetMonth: month);
    final joinZero = joinDate == null ? null : DateTime(joinDate!.year, joinDate!.month, joinDate!.day);

    // Logs by day id, read once (the first copy of a day wins, as before).
    final byId = <String, Map<String, dynamic>>{};
    for (final l in logs) {
      try {
        final lid = (l is Map ? (l['id'] ?? l['date']) : (l is QueryDocumentSnapshot ? l.id : null))?.toString();
        if (lid == null || byId.containsKey(lid)) continue;
        final doc = l is Map ? Map<String, dynamic>.from(l) : (l is QueryDocumentSnapshot ? l.data() as Map<String, dynamic>? : null);
        if (doc != null) byId[lid] = doc;
      } catch (_) {}
    }

    // Pass 1: this student's entry per day, and the days on which anyone was marked.
    final studentData = <int, Map<String, dynamic>?>{};
    final anyoneMarked = <int>{};
    for (var d = 1; d <= daysInMonth; d++) {
      final dateStr = DateFormat('yyyy-MM-dd').format(DateTime(year, month, d));
      try {
        final doc = byId[dateStr];
        final cached = (branchId != null && branchId!.isNotEmpty) ? MadrassaLocalStorage.getDailyLogCached(branchId!, dateStr) : null;
        if ((doc?.values.any(_hasMark) ?? false) || (cached?.values.any(_hasMark) ?? false)) anyoneMarked.add(d);
        final logStudentMap = (doc != null && doc[studentId] is Map) ? Map<String, dynamic>.from(doc[studentId] as Map) : <String, dynamic>{};
        final cachedMap = (cached != null && cached[studentId] is Map) ? Map<String, dynamic>.from(cached[studentId] as Map) : <String, dynamic>{};
        if (logStudentMap.isNotEmpty || cachedMap.isNotEmpty) studentData[d] = {...logStudentMap, ...cachedMap};
      } catch (_) {}
    }
    final monthHasMarks = anyoneMarked.isNotEmpty;

    // Pass 2: one status per day.
    final status = <int, _GDay>{};
    final hints = <int, String>{};
    final ptmBadge = <int, Color>{};
    for (var d = 1; d <= daysInMonth; d++) {
      final date = DateTime(year, month, d);
      final isPast = date.isBefore(todayZero);
      final isBeforeJoin = joinZero != null && date.isBefore(joinZero);
      Map<String, dynamic>? holidayDoc;
      for (final h in holidaysData) {
        final hDate = h['date'] as DateTime?;
        if (hDate != null && hDate.year == date.year && hDate.month == date.month && hDate.day == date.day) {
          holidayDoc = h;
          break;
        }
      }
      final islamicEvent = IslamicCalendarHelper.getIslamicEvent(date);
      final isIslamicHoliday = islamicEvent != null && islamicEvent.isOfficialHoliday;
      final isHoliday = holidayDoc != null || isIslamicHoliday;

      final data = studentData[d];
      final att = data?['attendance']?.toString().toLowerCase().trim();
      final leaveStatus = data?['leaveStatus']?.toString().toLowerCase().trim();
      final isLeave = att == 'leave' ||
          att == 'leave_requested' ||
          ((att == null || att.isEmpty) &&
              (leaveStatus == 'approved' ||
                  (data?['isParentRequested'] == true &&
                      leaveStatus != 'denied' &&
                      leaveStatus != 'declined' &&
                      leaveStatus != 'cancelled')));

      final _GDay s;
      if (isBeforeJoin) {
        s = _GDay.beforeJoin;
      } else if (isHoliday) {
        s = _GDay.holiday;
        hints[d] = (isIslamicHoliday && holidayDoc == null)
            ? (urdu ? islamicEvent.titleUr : islamicEvent.titleEn)
            : (holidayDoc?['name']?.toString() ?? (urdu ? 'چھٹی' : 'Holiday'));
      } else if (att == 'present') {
        s = _GDay.present;
      } else if (att == 'late') {
        s = _GDay.late;
      } else if (isLeave) {
        s = _GDay.leave;
      } else if (att == 'absent') {
        s = _GDay.absent;
      } else if (date.weekday == DateTime.sunday) {
        s = _GDay.sunday;
      } else if (!isPast) {
        s = _GDay.none;
      } else if (monthHasMarks && !anyoneMarked.contains(d)) {
        s = _GDay.closed;
      } else {
        s = _GDay.notMarked;
      }
      status[d] = s;

      final isPtm = date.year == ptmDate.year && date.month == ptmDate.month && date.day == ptmDate.day;
      if (isPtm && !isBeforeJoin) {
        final attended = data?['ptm'] == true;
        ptmBadge[d] = isPast ? (attended ? c.success : c.danger) : c.info;
        hints[d] = isPast
            ? (attended ? (urdu ? 'پی ٹی ایم: شریک' : 'PTM: attended') : (urdu ? 'پی ٹی ایم: شریک نہیں' : 'PTM: missed'))
            : (urdu ? 'پی ٹی ایم' : 'PTM');
      }
    }

    // What is still missing on a day the child came (user, 2026-12-08): the day stays green,
    // only its dot turns amber, and the day's hint names what is missing. A reply given on
    // the following Sunday / holiday counts for the day before (the fee rule does the same).
    // Today's reply is not called missing yet (it can still come).
    final missing = <int, List<String>>{};
    for (var d = 1; d <= daysInMonth; d++) {
      final s = status[d];
      if (s != _GDay.present && s != _GDay.late) continue;
      final data = studentData[d];
      if (data == null) continue;
      final date = DateTime(year, month, d);
      final list = <String>[];
      if (data['uniform'] != true && data['uniform'] != 'leave') list.add(urdu ? 'یونیفارم' : 'uniform');
      if (date.isBefore(todayZero)) {
        var replied = data['parentReplied'] == true;
        for (var n = d + 1; !replied && n <= daysInMonth; n++) {
          final ns = status[n];
          if (ns != _GDay.sunday && ns != _GDay.holiday && ns != _GDay.closed) break;
          replied = studentData[n]?['parentReplied'] == true;
        }
        if (!replied) list.add(urdu ? 'پیغام کا جواب' : 'message reply');
      }
      if (list.isNotEmpty) missing[d] = list;
    }
    String missingText(int d) => '${urdu ? 'باقی' : 'Missing'}: ${missing[d]!.join(urdu ? '، ' : ', ')}';

    Color soft(Color col) => Color.alphaBlend(col.withValues(alpha: isDark ? 0.22 : 0.13), c.surface);
    String word(_GDay s) => switch (s) {
          _GDay.present => urdu ? 'حاضر' : 'Present',
          _GDay.late => urdu ? 'دیر سے' : 'Late',
          _GDay.absent => urdu ? 'غیر حاضر' : 'Absent',
          _GDay.leave => urdu ? 'رخصت' : 'Leave',
          _GDay.holiday => urdu ? 'چھٹی' : 'Holiday',
          _GDay.closed => urdu ? 'بند' : 'Closed',
          _GDay.notMarked => urdu ? 'درج نہیں' : 'Not marked',
          _GDay.sunday => urdu ? 'اتوار' : 'Sunday',
          _GDay.beforeJoin => urdu ? 'داخلے سے پہلے' : 'Before joining',
          _GDay.none => '',
        };
    Color? tone(_GDay s) => switch (s) {
          _GDay.present => c.success,
          _GDay.late => c.warning,
          _GDay.absent => c.danger,
          _GDay.leave => c.info,
          _GDay.holiday => c.brand,
          _ => null,
        };

    GmwfDayLook look(DateTime date) {
      final d = date.day;
      final s = status[d] ?? _GDay.none;
      final col = tone(s);
      return GmwfDayLook(
        fill: col != null ? soft(col) : (s == _GDay.closed ? c.surfaceSunken : null),
        border: s == _GDay.notMarked ? c.border : null,
        foreground: switch (s) {
          _GDay.closed => c.textMuted,
          _GDay.notMarked || _GDay.none => c.textSecondary,
          _GDay.sunday => c.warning,
          _ => c.textPrimary,
        },
        dot: missing.containsKey(d) ? c.warning : col,
        faded: s == _GDay.beforeJoin,
        badge: ptmBadge[d] != null ? GIcons.team : null,
        badgeColor: ptmBadge[d],
        tooltip: missing.containsKey(d) ? [?hints[d], missingText(d)].join(' · ') : hints[d],
        status: [word(s), ?hints[d], if (missing.containsKey(d)) missingText(d)].where((e) => e.isNotEmpty).join(', '),
      );
    }

    // Legend with the month's counts.
    final counts = <_GDay, int>{};
    for (final s in status.values) {
      counts[s] = (counts[s] ?? 0) + 1;
    }
    final keyItems = <_GDay>[
      _GDay.present,
      if (!showCounts || (counts[_GDay.late] ?? 0) > 0) _GDay.late,
      _GDay.absent,
      _GDay.leave,
      if (!showCounts || (counts[_GDay.holiday] ?? 0) > 0) _GDay.holiday,
      if ((counts[_GDay.closed] ?? 0) > 0) _GDay.closed,
      if (!showCounts || (counts[_GDay.notMarked] ?? 0) > 0) _GDay.notMarked,
    ];
    final legendStyle = urdu
        ? ui.GText.urdu(c.textSecondary, size: 12).copyWith(height: 1.5)
        : ui.GText.caption(c.textSecondary);
    final countStyle = ui.GText.caption(c.textPrimary).copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]);
    Widget swatch(_GDay s) {
      final col = tone(s);
      if (col != null) {
        return Container(
          width: 14,
          height: 14,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: soft(col), borderRadius: BorderRadius.circular(4)),
          child: Container(width: 6, height: 6, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
        );
      }
      return Container(
        width: 14,
        height: 14,
        decoration: BoxDecoration(
          color: s == _GDay.closed ? c.surfaceSunken : null,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: s == _GDay.closed ? c.border.withValues(alpha: 0.5) : c.border),
        ),
      );
    }

    Widget keyItem(Widget mark, String label, {int? count}) => Row(mainAxisSize: MainAxisSize.min, children: [
          mark,
          const SizedBox(width: 5),
          Text(label, style: legendStyle),
          if (count != null) ...[
            const SizedBox(width: 4),
            Text('$count', style: countStyle),
          ],
        ]);

    final hasPtm = ptmBadge.isNotEmpty;
    final legend = Wrap(
      spacing: 12,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final s in keyItems) keyItem(swatch(s), word(s), count: showCounts ? (counts[s] ?? 0) : null),
        if (missing.isNotEmpty || !showCounts)
          keyItem(
            Container(
              width: 14,
              height: 14,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: soft(c.success), borderRadius: BorderRadius.circular(4)),
              child: Container(width: 6, height: 6, decoration: BoxDecoration(color: c.warning, shape: BoxShape.circle)),
            ),
            urdu ? 'کچھ باقی' : 'Something missing',
            count: showCounts ? missing.length : null,
          ),
        if (hasPtm || !showCounts) keyItem(Icon(GIcons.team, size: 14, color: hasPtm ? ptmBadge.values.first : c.info), urdu ? 'پی ٹی ایم' : 'PTM'),
        keyItem(
          Container(width: 14, height: 14, decoration: BoxDecoration(color: c.brand, shape: BoxShape.circle)),
          urdu ? 'آج' : 'Today',
        ),
      ],
    );

    final hijriDateStr = IslamicCalendarHelper.fromGregorian(selectedDate).format(isUrdu: urdu);
    return Container(
      padding: framed ? const EdgeInsets.all(12) : EdgeInsets.zero,
      decoration: framed
          ? BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.border))
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(14)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.nightlight_round, size: 14, color: c.textMuted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    hijriDateStr,
                    overflow: TextOverflow.ellipsis,
                    style: urdu
                        ? ui.GText.urdu(c.textSecondary, size: 12, weight: FontWeight.w600).copyWith(height: 1.5)
                        : ui.GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ]),
            ),
          ),
          GmwfMonthGrid(
            month: DateTime(year, month),
            onMonth: (_) {},
            first: DateTime(year, month, 1),
            last: DateTime(year, month, daysInMonth),
            today: todayZero,
            start: selectedDate,
            onTap: onDateSelected,
            dayLook: look,
            showHeader: false,
            weekdayLabels: urdu ? _urduWeekdays : null,
            maxCellHeight: 46,
            // Islamic date on every day (user, 2026-12-18: both dates in one view).
            dayCaption: (d) => IslamicCalendarHelper.calendarDayCaption(d, isUrdu: urdu),
          ),
          const SizedBox(height: 12),
          legend,
          // The picked day in words: all done, or what is missing.
          if (selectedDate.year == year &&
              selectedDate.month == month &&
              (status[selectedDate.day] == _GDay.present || status[selectedDate.day] == _GDay.late)) ...[
            const SizedBox(height: 8),
            Row(children: [
              Icon(
                missing.containsKey(selectedDate.day) ? GIcons.warning : GIcons.checkCircle,
                size: 16,
                color: missing.containsKey(selectedDate.day) ? c.warning : c.success,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  missing.containsKey(selectedDate.day)
                      ? '${selectedDate.day}: ${missingText(selectedDate.day)}'
                      : (urdu ? '${selectedDate.day}: سب مکمل' : '${selectedDate.day}: everything done'),
                  style: legendStyle.copyWith(color: c.textPrimary),
                ),
              ),
            ]),
          ],
        ],
      ),
    );
  }
}

/// Guardian portal fee card (redesign 2026-12-05, look only): a ring of the month's fee
/// (saved / paid / concession / still to pay), the status pill, one row per reward with the
/// days that earned it and a bar of earned vs possible, the tip, the sum and the statement
/// button. Every figure comes from [MadrassaFeeLogic.calculateStudentFee] (`fee`, `due`,
/// `totalSavings`) and [MadrassaFeeLogic.paymentState] (`payment`); "possible" per reward is
/// the same rule with every counted day earned (config maximum × the student's counted days ÷
/// the madrassa's counted days).
class GuardianFeeCard extends StatelessWidget {
  const GuardianFeeCard({
    super.key,
    required this.year,
    required this.month,
    required this.due,
    required this.totalSavings,
    required this.baseFee,
    required this.fee,
    this.payment,
    this.config,
    this.onOpenStatement,
  });

  final int year, month;
  final double due, totalSavings, baseFee;
  final Map<String, dynamic> fee;
  final Map<String, dynamic>? payment;
  final MadrassaConfig? config;
  final VoidCallback? onOpenStatement;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    String rs(double v) => urdu ? 'روپے ${v.toStringAsFixed(0)}' : 'Rs ${v.toStringAsFixed(0)}';
    TextStyle words(Color col, {double size = 13, FontWeight weight = FontWeight.w400}) => urdu
        ? ui.GText.urdu(col, size: size, weight: weight).copyWith(height: 1.55)
        : TextStyle(fontSize: size, fontWeight: weight, color: col);
    TextStyle money(Color col, {double size = 13, FontWeight weight = FontWeight.w600}) => TextStyle(
          fontSize: size,
          fontWeight: weight,
          color: col,
          fontFeatures: const [FontFeature.tabularFigures()],
          fontFamilyFallback: const ['Noori'],
        );

    double numOf(String k) => (fee[k] as num?)?.toDouble() ?? 0.0;
    int intOf(String k) => (fee[k] as num?)?.toInt() ?? 0;
    final attSavings = numOf('attSavings');
    final uniSavings = numOf('uniSavings');
    final msgSavings = numOf('msgSavings');
    final ptmSavings = numOf('ptmSavings');
    final proRatedBaseFee = numOf('proRatedBaseFee');
    final isProRated = proRatedBaseFee > 0 && proRatedBaseFee < baseFee;
    final monthText = DateFormat('MMMM yyyy').format(DateTime(year, month));

    final payState = MadrassaFeeLogic.paymentState(due, payment);
    final amountPaid = payState.amountPaid;
    final discount = payState.discount;
    final balance = payState.balanceDue;
    final isPaid = payState.isPaid || due <= 0;
    final isPartial = !isPaid && payState.isPartial;

    final Color tone = isPaid ? c.success : (isPartial ? c.warning : c.danger);
    final String statusText = due <= 0
        ? (urdu ? 'معاف' : 'Waived')
        : isPaid
            ? (urdu ? 'ادا شدہ' : 'Paid')
            : (isPartial ? (urdu ? 'جزوی ادا' : 'Part paid') : (urdu ? 'باقی' : 'Unpaid'));
    final IconData statusIcon = due <= 0 ? GIcons.star : (isPaid ? GIcons.checkCircle : (isPartial ? GIcons.partial : GIcons.time));

    final String tip;
    if (due <= 0) {
      tip = urdu ? 'ماشاء اللہ! اس مہینے فیس مکمل معاف ہے۔' : 'MashaAllah! The fee is fully waived this month.';
    } else if (totalSavings > 0) {
      tip = urdu
          ? 'آپ نے ${rs(totalSavings)} بچائے۔ حاضری، یونیفارم اور جواب سے مزید بچت ہوتی ہے۔'
          : 'You saved ${rs(totalSavings)}. Attendance, uniform and replies save more.';
    } else {
      tip = urdu ? 'روزانہ حاضری، صاف یونیفارم اور جواب سے فیس کم ہوتی ہے۔' : 'Daily attendance, a clean uniform and replies lower the fee.';
    }

    // ── Ring: the month's fee split into saved / paid / concession / still to pay.
    final saved = math.max(0.0, totalSavings);
    final parts = <(double, Color)>[
      (saved, c.success),
      (math.max(0.0, amountPaid), c.info),
      (math.max(0.0, discount), c.textSecondary),
      (math.max(0.0, balance), tone),
    ];
    final savedPct = baseFee > 0 ? ((saved / baseFee) * 100).clamp(0, 100).round() : (due <= 0 ? 100 : 0);
    final ring = SizedBox(
      width: 92,
      height: 92,
      child: CustomPaint(
        painter: _FeeRingPainter(parts: parts, total: math.max(baseFee, 0.0), track: c.surfaceSunken),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('$savedPct%', style: money(c.textPrimary, size: 18, weight: FontWeight.w800)),
            Text(urdu ? 'بچت' : 'saved', style: words(c.textMuted, size: 11).copyWith(height: urdu ? 1.3 : 1.1)),
          ]),
        ),
      ),
    );

    Widget keyLine(Color dot, String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: words(c.textSecondary, size: 12))),
            const SizedBox(width: 6),
            Text(value, style: money(c.textPrimary, size: 12.5)),
          ]),
        );

    final summary = Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      ring,
      const SizedBox(width: 14),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(urdu ? 'باقی رقم' : 'Still to pay', style: words(c.textMuted, size: 12)),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(rs(balance), style: money(tone, size: 24, weight: FontWeight.w800)),
          ),
          const SizedBox(height: 4),
          keyLine(c.success, urdu ? 'آپ نے بچائے' : 'You saved', rs(saved)),
          if (amountPaid > 0) keyLine(c.info, urdu ? 'ادا کر دیا' : 'Paid', rs(amountPaid)),
          if (discount > 0) keyLine(c.textSecondary, urdu ? 'خصوصی رعایت' : 'Special concession', rs(discount)),
          if (balance > 0) keyLine(tone, urdu ? 'ادا کرنا باقی' : 'Still to pay', rs(balance)),
        ]),
      ),
    ]);

    // ── Rewards: earned, how many days earned it, and a bar of earned vs possible.
    final active = intOf('activeWorkingDays');
    final counted = intOf('workingDays');
    double? possible(double? max) =>
        (config == null || max == null || counted <= 0) ? null : max * active / counted;
    String daysText(int earned) => active <= 0
        ? (urdu ? 'ابھی کوئی دن شمار نہیں ہوا' : 'No school days counted yet')
        : (urdu ? '$active میں سے $earned دن' : '$earned of $active days');
    final String ptmText;
    if (ptmSavings > 0) {
      ptmText = fee['ptm'] == true
          ? (urdu ? 'میٹنگ میں شریک ہوئے' : 'Attended')
          : fee['ptmNotYet'] == true
              ? (urdu ? 'میٹنگ ابھی نہیں ہوئی' : 'Not held yet')
              : fee['ptmNotHeld'] == true
                  ? (urdu ? 'اس مہینے میٹنگ نہیں ہوئی' : 'Not held this month')
                  : (urdu ? 'میٹنگ کے بعد داخلہ' : 'Joined after the meeting');
    } else {
      ptmText = urdu ? 'میٹنگ میں شریک نہیں ہوئے' : 'Missed';
    }
    final present = intOf('present') + intOf('leave');
    final rewards = <(IconData, String, double, double?, String, int?)>[
      (GIcons.attendance, urdu ? 'حاضری' : 'Attendance', attSavings, possible(config?.attendanceMaxDeduction), daysText(present), present),
      (GIcons.clothes, urdu ? 'صاف یونیفارم' : 'Clean uniform', uniSavings, possible(config?.uniformMaxDeduction), daysText(intOf('uniform')), intOf('uniform')),
      (GIcons.send, urdu ? 'استاد کے پیغام کا جواب' : 'Reply to teacher', msgSavings, possible(config?.messageTotalDeduction), daysText(intOf('message')), intOf('message')),
      (GIcons.team, urdu ? 'والدین اساتذہ میٹنگ' : 'Parent-teacher meeting', ptmSavings, config?.ptmDeduction, ptmText, null),
    ];

    Widget rewardRow((IconData, String, double, double?, String, int?) r) {
      final (icon, label, earned, max, caption, days) = r;
      double? value;
      if (max != null && max > 0) {
        value = (earned / max).clamp(0.0, 1.0);
      } else if (days != null && active > 0) {
        value = (days / active).clamp(0.0, 1.0);
      }
      final full = value != null && value >= 0.999;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: c.brand.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, size: 17, color: c.brand),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Expanded(
                  child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: words(c.textPrimary, size: 13, weight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                Text('− ${rs(earned)}', style: money(earned > 0 ? c.success : c.textMuted, size: 13, weight: FontWeight.w700)),
              ]),
              if (value != null) ...[
                const SizedBox(height: 5),
                LinearProgressIndicator(
                  value: value,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(4),
                  backgroundColor: c.surfaceSunken,
                  color: full ? c.success : c.success.withValues(alpha: 0.75),
                ),
              ],
              const SizedBox(height: 3),
              Row(children: [
                Expanded(child: Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: words(c.textMuted, size: 11.5))),
                if (max != null) ...[
                  const SizedBox(width: 6),
                  Text(urdu ? '${rs(max)} میں سے' : 'of ${rs(max)}', style: words(c.textMuted, size: 11.5)),
                ],
              ]),
            ]),
          ),
        ]),
      );
    }

    Widget sumRow(String label, String value, {Color? color, bool bold = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(children: [
            Expanded(
              child: Text(label, style: words(bold ? c.textPrimary : c.textSecondary, size: 12.5, weight: bold ? FontWeight.w700 : FontWeight.w400)),
            ),
            const SizedBox(width: 8),
            Text(value, style: money(color ?? c.textPrimary, size: 13, weight: bold ? FontWeight.w700 : FontWeight.w600)),
          ]),
        );

    return MadrassaCard(
      icon: GIcons.fees,
      title: urdu ? 'فیس' : 'Fees',
      subtitle: monthText,
      onTap: onOpenStatement,
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(statusIcon, size: 14, color: tone),
          const SizedBox(width: 5),
          Text(statusText, style: words(tone, size: 12, weight: FontWeight.w700).copyWith(height: urdu ? 1.4 : null)),
        ]),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
        summary,
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(10)),
          child: Row(children: [
            Icon(due <= 0 ? GIcons.star : GIcons.info, size: 16, color: c.brand),
            const SizedBox(width: 8),
            Expanded(child: Text(tip, style: words(c.textSecondary, size: 12.5))),
          ]),
        ),
        const SizedBox(height: 10),
        Text(urdu ? 'اس مہینے کے انعامات' : 'Rewards this month', style: words(c.textSecondary, size: 12, weight: FontWeight.w700)),
        for (final r in rewards) rewardRow(r),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), border: Border.all(color: c.border)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            sumRow(context.t('Standard Monthly Base Fee'), rs(baseFee), bold: true),
            if (isProRated) sumRow(urdu ? 'داخلے کے دن سے فیس' : 'Fee from joining date', rs(proRatedBaseFee)),
            sumRow(urdu ? 'انعامات کی بچت' : 'Rewards saved', '− ${rs(totalSavings)}', color: c.success),
            Divider(height: 12, color: c.border),
            sumRow(urdu ? 'اس مہینے کی فیس' : 'Fee for this month', rs(due), bold: true),
            if (amountPaid > 0) sumRow(urdu ? 'ادا کر دیا' : 'Paid', '− ${rs(amountPaid)}', color: c.success),
            if (discount > 0) sumRow(urdu ? 'خصوصی رعایت' : 'Special concession', '− ${rs(discount)}', color: c.success),
            if (amountPaid > 0 || discount > 0) sumRow(urdu ? 'باقی رقم' : 'Still to pay', rs(balance), color: tone, bold: true),
          ]),
        ),
        if (onOpenStatement != null) ...[
          const SizedBox(height: 6),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              onPressed: onOpenStatement,
              style: TextButton.styleFrom(foregroundColor: c.brand, visualDensity: VisualDensity.compact),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Flexible(
                  child: Text(
                    urdu ? 'مکمل فیس کی تفصیلات دیکھیں' : 'View detailed fee statement',
                    overflow: TextOverflow.ellipsis,
                    style: words(c.brand, size: 12.5, weight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(GIcons.forward, size: 16),
              ]),
            ),
          ),
        ],
      ]),
    );
  }
}

/// The fee ring: segments drawn clockwise from the top, as shares of [total] (or of their
/// own sum when that is larger); what is left of the circle stays the [track] colour.
class _FeeRingPainter extends CustomPainter {
  _FeeRingPainter({required this.parts, required this.total, required this.track});

  final List<(double, Color)> parts;
  final double total;
  final Color track;
  static const double _stroke = 11;

  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(size.width, size.height);
    final rect = Rect.fromCenter(center: size.center(Offset.zero), width: side - _stroke, height: side - _stroke);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(rect, 0, math.pi * 2, false, paint..color = track);
    final sum = parts.fold<double>(0, (s, e) => s + math.max(0.0, e.$1));
    final whole = math.max(sum, total);
    if (whole <= 0) return;
    var start = -math.pi / 2;
    for (final (v, col) in parts) {
      if (v <= 0) continue;
      final sweep = math.pi * 2 * (v / whole);
      canvas.drawArc(rect, start, sweep, false, paint..color = col);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_FeeRingPainter old) => old.total != total || old.track != track || !listEquals(old.parts, parts);
}

/// Desktop home layout: a full-width [top] block, then [columns] of cards side by side.
/// Every column ends on the same line — the tallest column, or the window bottom
/// ([minHeight]) if that is lower — and the LAST card of each column grows to reach it.
/// (A Row + IntrinsicHeight cannot do this: the calendar uses LayoutBuilder / a grid, which
/// cannot report intrinsic sizes.) Columns follow the reading direction.
class _FillColumns extends MultiChildRenderObjectWidget {
  _FillColumns({
    required Widget top,
    required List<List<Widget>> columns,
    required this.gap,
    required this.minHeight,
    required this.textDirection,
  })  : counts = [for (final c in columns) c.length],
        super(children: [top, for (final c in columns) ...c]);

  final List<int> counts;
  final double gap;
  final double minHeight;
  final TextDirection textDirection;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFillColumns(counts, gap, minHeight, textDirection);

  @override
  void updateRenderObject(BuildContext context, _RenderFillColumns renderObject) {
    renderObject
      ..counts = counts
      ..gap = gap
      ..minHeight = minHeight
      ..textDirection = textDirection;
  }
}

class _FillColumnsParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFillColumns extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FillColumnsParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FillColumnsParentData> {
  _RenderFillColumns(this._counts, this._gap, this._minHeight, this._textDirection);

  List<int> _counts;
  set counts(List<int> v) {
    if (listEquals(v, _counts)) return;
    _counts = v;
    markNeedsLayout();
  }

  double _gap;
  set gap(double v) {
    if (v == _gap) return;
    _gap = v;
    markNeedsLayout();
  }

  double _minHeight;
  set minHeight(double v) {
    if (v == _minHeight) return;
    _minHeight = v;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection v) {
    if (v == _textDirection) return;
    _textDirection = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FillColumnsParentData) child.parentData = _FillColumnsParentData();
  }

  @override
  void performLayout() {
    final w = constraints.maxWidth;
    final kids = <RenderBox>[];
    for (var ch = firstChild; ch != null; ch = childAfter(ch)) {
      kids.add(ch);
    }
    if (kids.isEmpty) {
      size = constraints.smallest;
      return;
    }
    final top = kids.first;
    top.layout(BoxConstraints.tightFor(width: w), parentUsesSize: true);
    (top.parentData as _FillColumnsParentData).offset = Offset.zero;
    final n = _counts.length;
    final bodyTop = top.size.height + (top.size.height > 0 && n > 0 ? _gap : 0);
    final colW = n == 0 ? w : (w - _gap * (n - 1)) / n;

    // 1. Natural height of every card and column.
    final cols = <List<RenderBox>>[];
    final colH = <double>[];
    var at = 1;
    for (final count in _counts) {
      final list = kids.sublist(at, (at + count).clamp(at, kids.length));
      at += count;
      var h = 0.0;
      for (var i = 0; i < list.length; i++) {
        list[i].layout(BoxConstraints(minWidth: colW, maxWidth: colW), parentUsesSize: true);
        h += list[i].size.height + (i > 0 ? _gap : 0);
      }
      cols.add(list);
      colH.add(h);
    }

    // 2. Common bottom line; stretch each column's last card to it.
    var target = colH.fold<double>(0, math.max);
    target = math.max(target, _minHeight - bodyTop);
    for (var c = 0; c < cols.length; c++) {
      final list = cols[c];
      if (list.isEmpty) continue;
      final extra = target - colH[c];
      if (extra > 0.5) {
        final last = list.last;
        last.layout(BoxConstraints.tightFor(width: colW, height: last.size.height + extra), parentUsesSize: true);
      }
      final ltrX = c * (colW + _gap);
      final x = _textDirection == TextDirection.rtl ? w - ltrX - colW : ltrX;
      var y = bodyTop;
      for (final card in list) {
        (card.parentData as _FillColumnsParentData).offset = Offset(x, y);
        y += card.size.height + _gap;
      }
    }
    size = constraints.constrain(Size(w, bodyTop + math.max(target, 0)));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _PulsingPtmCell extends StatefulWidget {
  final int day;
  final Color textCol;
  final bool isSelected;
  const _PulsingPtmCell({required this.day, required this.textCol, required this.isSelected});
  @override
  State<_PulsingPtmCell> createState() => _PulsingPtmCellState();
}

class _PulsingPtmCellState extends State<_PulsingPtmCell> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500));
    // Eye comfort: a steady highlight instead of a flashing one.
    if (GDecor.reduceMotion) {
      _controller.value = 0.5;
    } else {
      _controller.repeat(reverse: true);
    }
  }
  @override
  void dispose() { _controller.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            gradient: LinearGradient(
              colors: [
                context.comfort.brand.withValues(alpha: 0.05 + (0.1 * _controller.value)),
                context.comfort.brand.withValues(alpha: 0.1 + (0.2 * _controller.value)),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(
              color: widget.isSelected
                  ? context.comfort.warning
                  : context.comfort.brand.withValues(alpha: 0.2 + (0.4 * _controller.value)),
              width: widget.isSelected ? 2.5 : (1 + _controller.value),
            ),
            boxShadow: [BoxShadow(color: context.comfort.brand.withValues(alpha: 0.1 * _controller.value), blurRadius: 8, spreadRadius: 2)],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 4),
              Text('${widget.day}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: widget.textCol)),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  margin: const EdgeInsets.only(bottom: 2),
                  decoration: BoxDecoration(
                    color: context.comfort.warning,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    context.isUrdu ? 'پی ٹی ایم' : 'PTM',
                    style: TextStyle(fontSize: 7.5, fontWeight: FontWeight.bold, color: context.comfort.onBrand),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "Last updated 2:05 PM · Pull down to refresh" with a Refresh button, on the guardian home
/// (user, 2026-12-05: parents could not tell whether what they saw was current). When the
/// last read failed it says why in plain words (offline / server busy / not reachable).
class _DataFreshnessBar extends StatelessWidget {
  final String branchId;
  final bool refreshing;
  final VoidCallback onRefresh;
  const _DataFreshnessBar({required this.branchId, required this.refreshing, required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: MadrassaCloudFreshness.revision,
      builder: (context, revision, child) {
        final c = context.comfort;
        final urdu = context.isUrdu;
        final font = urdu ? 'Noori' : null;
        final problem = MadrassaCloudFreshness.problemFor(branchId);
        final at = MadrassaCloudFreshness.lastSuccess(branchId);
        final line = MadrassaCloudFreshness.lastUpdatedLine(at, now: DateTime.now(), urdu: urdu);
        final hint = urdu ? 'تازہ کرنے کے لیے نیچے کھینچیں' : 'Pull down to refresh';
        final message = MadrassaCloudFreshness.problemMessage(problem, urdu: urdu);
        final ok = problem == MadrassaCloudProblem.none;
        final tone = ok ? c.textMuted : c.warning;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(ok ? Icons.cloud_done_rounded : Icons.cloud_off_rounded, size: 16, color: tone),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '$line · $hint',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.textMuted, fontFamily: font, fontFamilyFallback: const ['Noori']),
                ),
              ),
              const SizedBox(width: 4),
              // No spinner of its own: the one pull-down sign shows the refresh.
              TextButton.icon(
                      onPressed: refreshing ? null : onRefresh,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        foregroundColor: c.brand,
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: Text(urdu ? 'تازہ کریں' : 'Refresh',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, fontFamily: font)),
                    ),
            ]),
            if (message != null)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                constraints: const BoxConstraints(maxWidth: 640),
                decoration: BoxDecoration(
                  color: c.warning.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.warning.withValues(alpha: 0.35)),
                ),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(problem == MadrassaCloudProblem.quota ? Icons.hourglass_top_rounded : Icons.wifi_off_rounded,
                      size: 18, color: c.warning),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      message,
                      style: TextStyle(fontSize: 12.5, height: 1.5, color: c.textPrimary, fontFamily: font, fontFamilyFallback: const ['Noori']),
                    ),
                  ),
                ]),
              ),
          ]),
        );
      },
    );
  }
}
