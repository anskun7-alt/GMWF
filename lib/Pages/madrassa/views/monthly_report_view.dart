import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../models/madrassa_config.dart';
import '../models/madrassa_fee_logic.dart';
import '../models/madrassa_hifz_progress.dart';
import '../widgets/madrassa_common_widgets.dart';
import '../utils/madrassa_report_helper.dart';
import '../madrassa_strings.dart';
import '../widgets/madrassa_erp.dart';
import '../widgets/madrassa_student_links.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/madrassa_providers.dart';
import '../utils/madrassa_local_storage.dart';
import '../../../services/image_upload_service.dart';
import '../../../services/local_storage_service.dart';
import '../../../services/sync_service.dart';
import '../../../design/design_system.dart';

/// Safely converts whatever Map-ish value comes back from Firestore / JSON
/// / local-storage into a proper `Map<String, dynamic>`.
Map<String, dynamic>? _asStringMap(dynamic raw) {
  if (raw == null) return null;
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

/// The UI font has no Urdu letters: any Urdu text under [child] falls back to
/// Noori Nastaliq instead of showing empty boxes (dialogs are new routes, so
/// they are wrapped too).
Widget _urduSafe(Widget child) => Builder(builder: (context) {
      final theme = Theme.of(context);
      return Theme(
        data: theme.copyWith(textTheme: theme.textTheme.apply(fontFamilyFallback: const ['Noori'])),
        child: DefaultTextStyle.merge(style: const TextStyle(fontFamilyFallback: ['Noori']), child: child),
      );
    });

/// Payment state of one student for one month (same rules as before, kept in
/// one place so the table, phone rows and stats agree).
({bool isPaid, bool isPartial, double balanceDue, double amountPaid}) _payState(double due, Map<String, dynamic>? payment) {
  // One rule everywhere (MadrassaFeeLogic.paymentState, 2026-12-03).
  final s = MadrassaFeeLogic.paymentState(due, payment);
  return (isPaid: s.isPaid, isPartial: s.isPartial, balanceDue: s.balanceDue, amountPaid: s.amountPaid);
}

class MonthlyReportView extends ConsumerStatefulWidget {
  final String branchId;
  final String? username;
  final String? role;

  const MonthlyReportView({
    super.key,
    required this.branchId,
    this.username,
    this.role,
  });

  @override
  ConsumerState<MonthlyReportView> createState() => _MonthlyReportViewState();
}

class _MonthlyReportViewState extends ConsumerState<MonthlyReportView> {
  int? _selectedYear;
  int? _selectedMonth;
  bool? _userShowDetailOverride;
  String _searchQuery = '';
  int? _downloadedYear;
  int? _downloadedMonth;
  // Cache for student fee calculations to improve performance
  final Map<String, Map<String, dynamic>> _feeCache = {};

  final ScrollController _verticalController = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();
  Widget? _publishedSlot;

  static const double _kRowHeight = 50;
  static const double _kHeaderHeight = MadrassaErp.headerHeight;
  static const double _kNumW = 36;
  static const double _kNameW = 230;
  static const double _kRollW = 64;

  bool get _canManageDues {
    final r = (widget.role ?? '').toLowerCase().trim();
    final u = (widget.username ?? '').toLowerCase().trim();
    return r.contains('chairman') ||
        r.contains('hq') ||
        r.contains('manager') ||
        r.contains('ceo') ||
        r.contains('superadmin') ||
        r.contains('super_admin') ||
        r.contains('global_admin') ||
        r.contains('admin') ||
        u.contains('chairman') ||
        u.contains('hq');
  }

  @override
  void dispose() {
    // Take our controls out of the hub bar (only if they are still ours).
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    _verticalController.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  // Helper to get cached fee for a student or compute if absent
  Map<String, dynamic> _getStudentFee({
    required String studentId,
    required dynamic studentSnap,
    required List<dynamic> monthLogs,
    required MadrassaConfig config,
    required int workingDays,
    required List<DateTime> holidays,
  }) {
    if (_feeCache.containsKey(studentId)) {
      return _feeCache[studentId]!;
    }
    final fee = MadrassaFeeLogic.calculateStudentFee(
      studentId: studentId,
      studentData: studentSnap is DocumentSnapshot
          ? (_asStringMap(studentSnap.data()) ?? <String, dynamic>{})
          : Map<String, dynamic>.from(studentSnap as Map),
      logs: monthLogs,
      config: config,
      totalWorkingDays: workingDays,
      holidays: holidays,
    );
    _feeCache[studentId] = fee;
    return fee;
  }

  String get _effectiveBranch => MadrassaLocalStorage.normalizeBranch(widget.branchId);

  @override
  void initState() {
    super.initState();
    MadrassaLocalStorage.downloadStudents(_effectiveBranch);
    MadrassaLocalStorage.downloadHolidays(_effectiveBranch);
  }

  Widget _loading() => Scaffold(
        backgroundColor: context.comfort.background,
        body: Center(child: CircularProgressIndicator(color: context.comfort.brand)),
      );

  Widget _error(String text) => Scaffold(
        backgroundColor: context.comfort.background,
        body: Center(child: Text(text, style: GText.body2(context.comfort.danger))),
      );

  @override
  Widget build(BuildContext context) {
    final configAsyncValue = ref.watch(madrassaConfigProvider(_effectiveBranch));
    final holidaysAsyncValue = ref.watch(madrassaHolidaysProvider(_effectiveBranch));

    return configAsyncValue.when(
      loading: _loading,
      error: (e, st) => _error('Error loading config: $e'),
      data: (config) {
        final now = DateTime.now();
        final currentYear = _selectedYear ?? now.year;
        final currentMonth = _selectedMonth ?? now.month;

        final cachedHolidays = holidaysAsyncValue.value ?? [];
        final holidays = cachedHolidays
            .map<DateTime>((d) {
              final dateVal = d['date'];
              if (dateVal is Timestamp) return dateVal.toDate();
              if (dateVal is String) return DateTime.tryParse(dateVal) ?? DateTime.now();
              return DateTime.now();
            })
            .toList();

        final workingDays = MadrassaFeeLogic.getWorkingDaysCount(currentYear, currentMonth, holidays);
        final isFeeEnabled = (config.enableFees != false) && LocalStorageService.isMadrassaFeeEnabled(_effectiveBranch);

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

        if (_downloadedYear != currentYear || _downloadedMonth != currentMonth) {
          _downloadedYear = currentYear;
          _downloadedMonth = currentMonth;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            MadrassaLocalStorage.downloadLogsForMonth(_effectiveBranch, currentYear, currentMonth);
            MadrassaLocalStorage.downloadFeePaymentsForMonth(_effectiveBranch, currentYear, currentMonth);
          });
        }

        final studentsAsyncValue = ref.watch(madrassaStudentsProvider(_effectiveBranch));
        final logsAsyncValue = ref.watch(madrassaMonthlyLogsProvider((branchId: _effectiveBranch, year: currentYear, month: currentMonth)));
        final feePaymentsAsyncValue = ref.watch(madrassaFeePaymentsProvider((branchId: _effectiveBranch, year: currentYear, month: currentMonth)));

        return studentsAsyncValue.when(
          loading: _loading,
          error: (e, st) => _error('Error loading students: $e'),
          data: (students) {
            // Listed students (no blank or deleted records), before the search.
            // Students who left / dropped out / finished before this month began, or
            // joined after it, are not on this month's roll (user, 2026-12-03) — unless a
            // payment was recorded for them this month, so no money is hidden.
            final monthStart = DateTime(currentYear, currentMonth, 1);
            final monthEnd = DateTime(currentYear, currentMonth + 1, 0);
            final paidIds = (feePaymentsAsyncValue.value ?? const {}).keys.map((k) => k.toString()).toSet();
            final listedStudents = students.where((s) {
              final name = (s['name']?.toString() ?? '').trim();
              final isDeleted = s['isDeleted'] == true ||
                  s['deleted'] == true ||
                  s['status']?.toString().toLowerCase() == 'deleted';
              if (name.isEmpty || isDeleted) return false;
              if (paidIds.contains((s['id'] ?? '').toString())) return true;
              // Waiting for approval: not studying yet (the daily log does not list them either).
              if ((s['status'] ?? '').toString().toLowerCase().trim() == 'pending') return false;
              if (!MadrassaFeeLogic.isOnRollOn(s, monthStart)) return false;
              final joined = MadrassaFeeLogic.parseStudentJoinDate(s);
              return joined == null || !DateTime(joined.year, joined.month, joined.day).isAfter(monthEnd);
            }).toList();
            final filteredStudents = listedStudents.where((s) {
              if (_searchQuery.isEmpty) return true;
              final name = (s['name']?.toString() ?? '').trim();
              final roll = (s['rollNumber']?.toString() ?? '').toLowerCase();
              return name.toLowerCase().contains(_searchQuery) || roll.contains(_searchQuery);
            }).toList();

            return logsAsyncValue.when(
              loading: _loading,
              error: (e, st) => _error('Error loading logs: $e'),
              data: (monthLogs) {
                _feeCache.clear();
                final payments = feePaymentsAsyncValue.value ?? {};
                final c = context.comfort;

                return Scaffold(
                  backgroundColor: c.background,
                  body: _urduSafe(LayoutBuilder(
                    builder: (context, constraints) {
                      final bool showDetail = _userShowDetailOverride ?? (constraints.maxWidth >= 1100);
                      final bool narrow = MadrassaErp.narrow(context);
                      final header = _buildHeader(context, displayConfig, listedStudents, monthLogs, currentYear, currentMonth, holidays, workingDays, showDetail, narrow);
                      final stats = _buildStats(context, listedStudents, payments, displayConfig, monthLogs, workingDays, holidays);
                      final search = _buildSearch(context, narrow);
                      final notice = _buildNotice(context);

                      if (narrow) {
                        // Phone: one scrolling list; figures, search and the note scroll away.
                        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          header,
                          Expanded(
                            child: ListView.builder(
                              padding: const EdgeInsets.only(bottom: Gsp.sp6),
                              itemCount: filteredStudents.length + 1,
                              itemBuilder: (context, i) {
                                if (i == 0) {
                                  return Padding(
                                    padding: const EdgeInsets.fromLTRB(Gsp.sp3, Gsp.sp3, Gsp.sp3, Gsp.sp2),
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                      stats,
                                      const SizedBox(height: Gsp.sp2),
                                      search,
                                      const SizedBox(height: Gsp.sp2),
                                      notice,
                                      if (filteredStudents.isEmpty) ...[
                                        const SizedBox(height: Gsp.sp3),
                                        _buildEmptyState(context),
                                      ],
                                    ]),
                                  );
                                }
                                final s = filteredStudents[i - 1];
                                final sId = s['id']?.toString() ?? '';
                                final fee = _getStudentFee(
                                  studentId: sId,
                                  studentSnap: s,
                                  monthLogs: monthLogs,
                                  config: displayConfig,
                                  workingDays: workingDays,
                                  holidays: holidays,
                                );
                                return _buildMobileStudentRow(
                                  context,
                                  s,
                                  fee,
                                  payments[sId],
                                  displayConfig,
                                  monthLogs,
                                  holidays,
                                  currentYear,
                                  currentMonth,
                                  first: i == 1,
                                );
                              },
                            ),
                          ),
                        ]);
                      }

                      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        header,
                        Padding(
                          padding: const EdgeInsets.fromLTRB(Gsp.sp5, Gsp.sp3, Gsp.sp5, Gsp.sp3),
                          child: stats,
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(Gsp.sp5, 0, Gsp.sp5, Gsp.sp5),
                            child: Container(
                              decoration: BoxDecoration(color: c.surface, borderRadius: MadrassaErp.radius, border: Border.all(color: c.border)),
                              clipBehavior: Clip.antiAlias,
                              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
                                  child: Row(children: [
                                    search,
                                    const SizedBox(width: Gsp.sp4),
                                    Expanded(child: notice),
                                  ]),
                                ),
                                Divider(height: 1, color: c.border),
                                Expanded(
                                  child: filteredStudents.isEmpty
                                      ? Center(child: _buildEmptyState(context))
                                      : _buildFrozenColumnTable(
                                          context,
                                          filteredStudents,
                                          payments,
                                          displayConfig,
                                          monthLogs,
                                          workingDays,
                                          holidays,
                                          currentYear,
                                          currentMonth,
                                          showDetail,
                                        ),
                                ),
                              ]),
                            ),
                          ),
                        ),
                      ]);
                    },
                  )),
                );
              },
            );
          },
        );
      },
    );
  }

  // ── Header (one slim row; desktop hub: in the hub's own top bar) ──────────

  Widget _buildHeader(
    BuildContext context,
    MadrassaConfig displayConfig,
    List<dynamic> students,
    List<dynamic> logs,
    int year,
    int month,
    List<DateTime> holidays,
    int workingDays,
    bool showDetail,
    bool narrow,
  ) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final now = DateTime.now();
    final isThisMonth = year == now.year && month == now.month;

    final monthNav = Row(mainAxisSize: MainAxisSize.min, children: [
      IconButton(
        tooltip: urdu ? 'پچھلا مہینہ' : 'Previous month',
        visualDensity: VisualDensity.compact,
        icon: const Icon(GIcons.back, size: 18),
        onPressed: () {
          setState(() {
            if (month == 1) {
              _selectedYear = year - 1;
              _selectedMonth = 12;
            } else {
              _selectedYear = year;
              _selectedMonth = month - 1;
            }
          });
        },
      ),
      Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.surface, borderRadius: MadrassaErp.radius, border: Border.all(color: c.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(GIcons.calendar, size: 15, color: c.brand),
          const SizedBox(width: 6),
          Text(DateFormat('MMM yyyy').format(DateTime(year, month)), style: GText.label(c.textPrimary)),
        ]),
      ),
      IconButton(
        tooltip: urdu ? 'اگلا مہینہ' : 'Next month',
        visualDensity: VisualDensity.compact,
        icon: const Icon(GIcons.forward, size: 18),
        onPressed: () {
          setState(() {
            if (month == 12) {
              _selectedYear = year + 1;
              _selectedMonth = 1;
            } else {
              _selectedYear = year;
              _selectedMonth = month + 1;
            }
          });
        },
      ),
      if (!isThisMonth && !narrow)
        TextButton(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => setState(() {
            _selectedYear = now.year;
            _selectedMonth = now.month;
          }),
          child: Text(urdu ? 'یہ مہینہ' : 'This month'),
        ),
    ]);

    final export = SizedBox(
      height: 36,
      child: ExportButton(
        isSmall: narrow,
        onPdf: () {
          AppToast.showSnackBar(
            context,
            const SnackBar(content: Text('Preparing bulk PDF report...'), duration: Duration(seconds: 2)),
          );
          MadrassaReportHelper.exportMonthlyPdf(config: displayConfig, students: students, logs: logs, holidays: holidays);
        },
        onExcel: () {
          AppToast.showSnackBar(
            context,
            const SnackBar(content: Text('Preparing bulk Excel report...'), duration: Duration(seconds: 2)),
          );
          MadrassaReportHelper.exportMonthlyExcel(config: displayConfig, students: students, logs: logs, holidays: holidays);
        },
      ),
    );

    final detailToggle = IconButton(
      icon: Icon(showDetail ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, color: c.brand, size: 20),
      tooltip: showDetail ? (urdu ? 'مختصر کالم' : 'Compact view') : (urdu ? 'تفصیلی کالم' : 'Detailed view'),
      onPressed: () {
        setState(() {
          _userShowDetailOverride = !showDetail;
        });
      },
    );

    final caption = [
      DateFormat('MMMM yyyy').format(DateTime(year, month)),
      urdu ? '$workingDays تعلیمی دن' : '$workingDays working days',
      if (!displayConfig.enableFees) urdu ? 'فیس بند ہے' : 'Fees off',
    ].join('  ·  ');

    if (MadrassaHubSlot.available(context) && !narrow) {
      final slot = _urduSafe(Row(children: [
        monthNav,
        const SizedBox(width: Gsp.sp3),
        Flexible(child: Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
        const Spacer(),
        detailToggle,
        const SizedBox(width: Gsp.sp1),
        export,
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
      return const SizedBox.shrink();
    }
    return MadrassaErpControlBar(
      leading: [monthNav],
      caption: narrow ? null : caption,
      trailing: [if (!narrow) detailToggle, export],
    );
  }

  // ── Stats strip ───────────────────────────────────────────────────────────

  Widget _buildStats(
    BuildContext context,
    List<dynamic> listed,
    Map<String, Map<String, dynamic>> payments,
    MadrassaConfig config,
    List<dynamic> logs,
    int workingDays,
    List<DateTime> holidays,
  ) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    int ptm = 0, paid = 0, partial = 0, unpaid = 0;
    double outstanding = 0;
    for (final s in listed) {
      final sId = s['id']?.toString() ?? '';
      final fee = _getStudentFee(studentId: sId, studentSnap: s, monthLogs: logs, config: config, workingDays: workingDays, holidays: holidays);
      if (fee['ptm'] == true) ptm++;
      if (!config.enableFees) continue;
      final due = ((fee['amountDue'] as num?) ?? 0.0).toDouble();
      final st = _payState(due, payments[sId]);
      if (st.isPaid || due <= 0) {
        paid++;
      } else if (st.isPartial) {
        partial++;
        outstanding += st.balanceDue;
      } else {
        unpaid++;
        outstanding += st.balanceDue;
      }
    }
    final money = NumberFormat.decimalPattern('en');
    return MadrassaErpStatStrip([
      MadrassaErpStat(label: urdu ? 'طلبہ' : 'Students', value: '${listed.length}', icon: GIcons.student),
      MadrassaErpStat(label: urdu ? 'تعلیمی دن' : 'Working days', value: '$workingDays', icon: GIcons.calendar, color: c.info),
      MadrassaErpStat(
        label: urdu ? 'پی ٹی ایم میں شریک' : 'PTM attended',
        value: '$ptm',
        caption: '/ ${listed.length}',
        icon: GIcons.users,
        color: c.brand,
      ),
      if (config.enableFees) ...[
        MadrassaErpStat(label: urdu ? 'ادا شدہ' : 'Paid', value: '$paid', icon: GIcons.checkCircle, color: c.success),
        MadrassaErpStat(label: urdu ? 'جزوی' : 'Partial', value: '$partial', icon: GIcons.partial, color: c.warning),
        MadrassaErpStat(label: urdu ? 'غیر ادا شدہ' : 'Unpaid', value: '$unpaid', icon: GIcons.fees, color: c.danger),
        MadrassaErpStat(
          label: urdu ? 'باقی رقم' : 'Outstanding',
          value: 'Rs ${money.format(outstanding.round())}',
          icon: GIcons.money,
          color: c.danger,
        ),
      ],
    ]);
  }

  Widget _buildSearch(BuildContext context, bool narrow) {
    final c = context.comfort;
    return SizedBox(
      height: 36,
      width: narrow ? double.infinity : 300,
      child: TextField(
        controller: _searchCtrl,
        style: GText.body2(c.textPrimary),
        decoration: InputDecoration(
          isDense: true,
          hintText: context.isUrdu ? 'نام یا رول نمبر تلاش کریں' : 'Search name or roll no.',
          hintStyle: GText.body2(c.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
          prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
          prefixIconConstraints: const BoxConstraints(minWidth: 34),
          contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 8),
        ),
        onChanged: (val) {
          setState(() {
            _searchQuery = val.trim().toLowerCase();
          });
        },
      ),
    );
  }

  /// One quiet line: archived / completed students are not in the bulk export.
  Widget _buildNotice(BuildContext context) {
    final c = context.comfort;
    return Row(children: [
      Icon(GIcons.info, size: 15, color: c.warning),
      const SizedBox(width: 6),
      Expanded(
        child: Text(
          context.isUrdu
              ? 'آرکائیو اور مکمل شدہ طلباء کو بلک ڈاؤن لوڈ سے خارج کر دیا گیا ہے۔ ان کی رپورٹس دستی طور پر ڈاؤن لوڈ کریں۔'
              : 'Archived and Completed students are excluded from bulk downloads and must be downloaded manually.',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: GText.caption(c.textSecondary).copyWith(fontFamilyFallback: const ['Noori']),
        ),
      ),
    ]);
  }

  Widget _buildEmptyState(BuildContext context) {
    final c = context.comfort;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gsp.sp8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(GIcons.searchOff, size: 32, color: c.textMuted),
          const SizedBox(height: Gsp.sp2),
          Text(context.isUrdu ? 'تلاش سے کوئی طالب علم نہیں ملا' : 'No students match your search', style: GText.body2(c.textMuted)),
        ],
      ),
    );
  }

  // ── Desktop table (frozen # / name / roll, scrolling figures) ─────────────

  Widget _buildFrozenColumnTable(
    BuildContext context,
    List<dynamic> filteredStudents,
    Map<String, Map<String, dynamic>> payments,
    MadrassaConfig config,
    List<dynamic> logs,
    int workingDays,
    List<DateTime> holidays,
    int year,
    int month,
    bool showDetail,
  ) {
    final c = context.comfort;

    final rows = List.generate(filteredStudents.length, (i) {
      final s = filteredStudents[i];
      final sId = s['id']?.toString() ?? '';
      final fee = _getStudentFee(
        studentId: sId,
        studentSnap: s,
        monthLogs: logs,
        config: config,
        workingDays: workingDays,
        holidays: holidays,
      );
      final data = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
      final payment = payments[sId];
      return (s: s, sId: sId, fee: fee, data: data, payment: payment);
    });

    return LayoutBuilder(
      builder: (context, constraints) {
        const double frozenWidth = _kNumW + _kNameW + _kRollW;
        final double availableScrollableWidth = (constraints.maxWidth - frozenWidth - 1).clamp(0.0, 9999.0);
        final widths = _calculateColWidths(availableScrollableWidth, showDetail, config.enableFees);

        return SingleChildScrollView(
          controller: _verticalController,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Frozen panel ────────────────────────────────────────────
              Container(
                decoration: BoxDecoration(
                  border: BorderDirectional(end: BorderSide(color: c.border)),
                ),
                child: Column(
                  children: [
                    _frozenHeaderRow(context),
                    ...List.generate(rows.length, (i) => _frozenDataRow(context, i, {...rows[i].data, 'id': rows[i].sId})),
                  ],
                ),
              ),
              // ── Scrollable panel ────────────────────────────────────────
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Column(
                    children: [
                      _scrollableHeaderRow(context, showDetail, config.enableFees, widths),
                      ...List.generate(
                        rows.length,
                        (i) => _scrollableDataRow(
                          context,
                          i,
                          rows[i].s,
                          rows[i].fee,
                          rows[i].data,
                          rows[i].payment,
                          config,
                          logs,
                          holidays,
                          year,
                          month,
                          showDetail,
                          config.enableFees,
                          widths,
                        ),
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

  Map<String, double> _calculateColWidths(double availableScrollableWidth, bool showDetail, bool isFeeEnabled) {
    final double baseDays = 80;
    final double baseP = 50;
    final double baseL = 50;
    final double baseA = 50;
    final double baseAtt = (showDetail && isFeeEnabled) ? 95 : 0;
    final double baseUni = 50;
    final double baseUniRs = (showDetail && isFeeEnabled) ? 95 : 0;
    final double baseMsg = 65;
    final double basePtm = 60;
    final double baseSavings = isFeeEnabled ? 95 : 0;
    final double baseActions = isFeeEnabled ? 200 : 70;

    final double totalBase = baseDays + baseP + baseL + baseA + baseAtt + baseUni + baseUniRs + baseMsg + basePtm + baseSavings + baseActions;

    double scale = 1.0;
    if (availableScrollableWidth > totalBase) {
      scale = availableScrollableWidth / totalBase;
    }

    return {
      'days': baseDays * scale,
      'p': baseP * scale,
      'l': baseL * scale,
      'a': baseA * scale,
      'att': baseAtt * scale,
      'uni': baseUni * scale,
      'uniRs': baseUniRs * scale,
      'msg': baseMsg * scale,
      'ptm': basePtm * scale,
      'savings': baseSavings * scale,
      'actions': baseActions * scale,
    };
  }

  TextStyle _headStyle(BuildContext context, [Color? color]) {
    final c = context.comfort;
    return GText.caption(color ?? c.textSecondary).copyWith(fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']);
  }

  TextStyle _figStyle(Color color, {bool bold = true}) {
    return (bold ? GText.body2Bold(color) : GText.body2(color)).copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
  }

  BoxDecoration _rowDecoration(BuildContext context, int index) {
    final c = context.comfort;
    return BoxDecoration(
      color: index.isOdd ? Color.alphaBlend(c.surfaceSunken.withValues(alpha: 0.5), c.surface) : c.surface,
      border: Border(bottom: BorderSide(color: c.border)),
    );
  }

  Widget _frozenHeaderRow(BuildContext context) {
    final c = context.comfort;
    return Container(
      height: _kHeaderHeight,
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          _colCell(Text('#', style: _headStyle(context)), _kNumW, center: true),
          _colCell(Text(context.l.studentName, style: _headStyle(context), maxLines: 1, overflow: TextOverflow.ellipsis), _kNameW),
          _colCell(Text(context.l.rollNumber, style: _headStyle(context), maxLines: 1, overflow: TextOverflow.ellipsis), _kRollW),
        ],
      ),
    );
  }

  Widget _frozenDataRow(BuildContext context, int index, Map<String, dynamic> data) {
    final c = context.comfort;
    return Container(
      height: _kRowHeight,
      decoration: _rowDecoration(context, index),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _colCell(Text('${index + 1}', style: GText.caption(c.textMuted)), _kNumW, center: true),
          _colCell(
            // Tap the name: Profile / Report card / Fee ledger (user, 2026-12-03).
            MadrassaStudentLinks.menu(
              context: context,
              branchId: _effectiveBranch,
              studentId: (data['id'] ?? '').toString(),
              studentData: data,
              username: widget.username ?? '',
              role: widget.role ?? '',
              isAdmin: _canManageDues,
              year: _selectedYear ?? DateTime.now().year,
              month: _selectedMonth ?? DateTime.now().month,
              child: Row(children: [
                _studentPhoto(context, data),
                const SizedBox(width: Gsp.sp2 + 2),
                Expanded(child: MadrassaUrduAwareText(data['name']?.toString() ?? '', color: c.textPrimary, size: 13.5)),
              ]),
            ),
            _kNameW,
          ),
          _colCell(Text('${data['rollNumber'] ?? '?'}', style: _figStyle(c.brand)), _kRollW),
        ],
      ),
    );
  }

  Widget _scrollableHeaderRow(
    BuildContext context,
    bool showDetail,
    bool isFeeEnabled,
    Map<String, double> widths,
  ) {
    final c = context.comfort;
    Widget head(String tip, String text, double w, [Color? color]) => _colCell(
          Tooltip(message: tip, child: Text(text, style: _headStyle(context, color), maxLines: 1, overflow: TextOverflow.ellipsis)),
          w,
          center: true,
        );

    return Container(
      height: _kHeaderHeight,
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          head(context.isUrdu ? 'ماہ کے کل تعلیمی دن' : 'Academic / Working Days', context.l.workingDays, widths['days']!),
          head(context.isUrdu ? 'حاضر دن' : 'Present Days', 'P', widths['p']!, c.success),
          head(context.isUrdu ? 'رخصت کے دن' : 'Leave Days', 'L', widths['l']!, c.warning),
          head(context.isUrdu ? 'غیر حاضر دن' : 'Absent Days', 'A', widths['a']!, c.danger),
          if (showDetail && isFeeEnabled)
            head(context.isUrdu ? 'حاضری پر رعایت' : 'Attendance Savings', context.l.attSavingsShort, widths['att']!),
          head(context.isUrdu ? 'یونیفارم کے دن' : 'Uniform Days', 'U', widths['uni']!, c.brand),
          if (showDetail && isFeeEnabled)
            head(context.isUrdu ? 'یونیفارم پر رعایت' : 'Uniform Savings', context.l.uniSavingsShort, widths['uniRs']!),
          head(context.isUrdu ? 'پیغامات / روزانہ رپورٹ' : 'Parent Messages / Hadith Followup', context.l.msgShort, widths['msg']!, c.warning),
          head(context.isUrdu ? 'پی ٹی ایم میٹنگ (شریک / غیر حاضر)' : 'Parent-Teacher Meeting (Joined / Missed)', 'PTM', widths['ptm']!),
          if (isFeeEnabled)
            head(context.isUrdu ? 'کل رعایت (حاضری + یونیفارم + میسج + پی ٹی ایم)' : 'Total Monthly Fee Savings / Discount',
                context.l.totalSavings, widths['savings']!, c.success),
          _colCell(Text(context.l.actions, style: _headStyle(context)), widths['actions']!, center: true),
        ],
      ),
    );
  }

  Widget _scrollableDataRow(
    BuildContext context,
    int index,
    dynamic s,
    Map<String, dynamic> fee,
    Map<String, dynamic> data,
    Map<String, dynamic>? payment,
    MadrassaConfig config,
    List<dynamic> logs,
    List<DateTime> holidays,
    int year,
    int month,
    bool showDetail,
    bool isFeeEnabled,
    Map<String, double> widths,
  ) {
    final c = context.comfort;
    final sId = s is DocumentSnapshot ? s.id : s['id'].toString();
    final due = ((fee['amountDue'] as num?) ?? 0.0).toDouble();
    final ptmJoined = fee['ptm'] == true;

    return Container(
      height: _kRowHeight,
      decoration: _rowDecoration(context, index),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _colCell(Text('${fee['activeWorkingDays']}', style: _figStyle(c.textPrimary, bold: false)), widths['days']!, center: true),
          _colCell(Text('${fee['present']}', style: _figStyle(c.success)), widths['p']!, center: true),
          _colCell(Text('${fee['leave']}', style: _figStyle(c.warning)), widths['l']!, center: true),
          _colCell(Text('${fee['absent']}', style: _figStyle(c.danger)), widths['a']!, center: true),
          if (showDetail && isFeeEnabled)
            _colCell(Text(((fee['attSavings'] as num?) ?? 0).toStringAsFixed(0), style: _figStyle(c.success)), widths['att']!, center: true),
          _colCell(Text('${fee['uniform']}', style: _figStyle(c.brand)), widths['uni']!, center: true),
          if (showDetail && isFeeEnabled)
            _colCell(Text(((fee['uniSavings'] as num?) ?? 0).toStringAsFixed(0), style: _figStyle(c.success)), widths['uniRs']!, center: true),
          _colCell(Text('${fee['message']}/${fee['activeWorkingDays']}', style: _figStyle(c.warning)), widths['msg']!, center: true),
          _colCell(
            Tooltip(
              message: ptmJoined ? (context.isUrdu ? 'شریک' : 'Joined') : (context.isUrdu ? 'غیر حاضر' : 'Missed'),
              child: _pill(context, ptmJoined ? 'J' : 'M', ptmJoined ? c.success : c.danger),
            ),
            widths['ptm']!,
            center: true,
          ),
          if (isFeeEnabled)
            _colCell(
              Text(((fee['totalSavings'] as num?) ?? 0).toStringAsFixed(0), style: _figStyle(c.success)),
              widths['savings']!,
              center: true,
            ),
          _colCell(
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (isFeeEnabled) ...[
                  Flexible(
                    child: _buildDuesCell(
                      context: context,
                      studentId: sId,
                      studentName: data['name']?.toString() ?? 'Student',
                      rollNumber: data['rollNumber']?.toString() ?? '?',
                      studentData: data,
                      config: config,
                      due: due,
                      payment: payment,
                      year: year,
                      month: month,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                _studentMenu(context, s, fee, data, sId, config, logs, holidays),
              ],
            ),
            widths['actions']!,
            center: true,
          ),
        ],
      ),
    );
  }

  Widget _studentMenu(
    BuildContext context,
    dynamic s,
    Map<String, dynamic> fee,
    Map<String, dynamic> data,
    String sId,
    MadrassaConfig config,
    List<dynamic> logs,
    List<DateTime> holidays,
  ) {
    return StudentExportMenu(
      onPdf: () {
        AppToast.showSnackBar(context, SnackBar(content: Text('Preparing report for ${data['name'] ?? 'student'}...')));
        MadrassaReportHelper.exportIndividualPdf(config: config, studentId: sId, studentData: data, logs: logs, holidays: holidays);
      },
      onExcel: () {
        AppToast.showSnackBar(context, SnackBar(content: Text('Preparing Excel report for ${data['name'] ?? 'student'}...')));
        MadrassaReportHelper.exportIndividualExcel(config: config, studentId: sId, studentData: data, logs: logs, holidays: holidays);
      },
      onWhatsApp: () {
        _sendMonthlyWhatsApp(s, fee, logs);
      },
    );
  }

  Widget _pill(BuildContext context, String text, Color tone, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 12, color: tone), const SizedBox(width: 4)],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']),
          ),
        ),
      ]),
    );
  }

  Widget _buildDuesCell({
    required BuildContext context,
    required String studentId,
    required String studentName,
    required String rollNumber,
    required Map<String, dynamic> studentData,
    required MadrassaConfig config,
    required double due,
    required Map<String, dynamic>? payment,
    required int year,
    required int month,
    bool compact = false,
  }) {
    final c = context.comfort;
    final st = _payState(due, payment);
    final canManage = _canManageDues;

    final Color tone;
    final String text;
    final IconData? icon;

    if (st.isPaid) {
      tone = c.success;
      text = compact ? 'PAID' : 'PAID (Rs. ${st.amountPaid > 0 ? st.amountPaid.toInt() : due.toInt()})';
      icon = GIcons.checkCircle;
    } else if (st.isPartial) {
      tone = c.warning;
      text = compact ? 'Rem Rs. ${st.balanceDue.toInt()}' : 'PARTIAL (Rem: Rs. ${st.balanceDue.toInt()})';
      icon = GIcons.partial;
    } else if (due <= 0) {
      tone = c.success;
      text = '0 (No Due)';
      icon = null;
    } else {
      tone = c.danger;
      text = 'Rs. ${st.balanceDue.toInt()}';
      icon = canManage ? GIcons.edit : null;
    }

    return InkWell(
      onTap: () {
        _showFeePaymentDialog(
          context,
          studentId: studentId,
          studentName: studentName,
          rollNumber: rollNumber,
          studentData: studentData,
          config: config,
          amountDue: due,
          currentPayment: payment,
          year: year,
          month: month,
          canEdit: canManage,
        );
      },
      borderRadius: BorderRadius.circular(10),
      child: _pill(context, text, tone, icon: icon),
    );
  }

  // ── Fee & dues dialog (same saves as before; theme colours only) ──────────

  void _showFeePaymentDialog(
    BuildContext context, {
    required String studentId,
    required String studentName,
    required String rollNumber,
    required Map<String, dynamic> studentData,
    required MadrassaConfig config,
    required double amountDue,
    required Map<String, dynamic>? currentPayment,
    required int year,
    required int month,
    required bool canEdit,
  }) {
    final c = context.comfort;

    // 1. Calculate historical months strictly from student admission date
    final now = DateTime.now();
    final joinDate = MadrassaFeeLogic.parseStudentJoinDate(studentData);
    final earliestAllowed = DateTime(now.year - 1, now.month, 1);
    final startMonthDate = joinDate != null
        ? DateTime(joinDate.year, joinDate.month, 1)
        : earliestAllowed;
    final endMonthDate = DateTime(now.year, now.month, 1);

    final holidaysList = MadrassaLocalStorage.getHolidaysCached(_effectiveBranch).map((h) {
      final d = DateTime.tryParse(h['date']?.toString() ?? '');
      return d ?? DateTime.now();
    }).toList();

    final List<Map<String, dynamic>> monthItems = [];
    DateTime iter = DateTime(endMonthDate.year, endMonthDate.month, 1);

    while (!iter.isBefore(startMonthDate)) {
      final y = iter.year;
      final m = iter.month;

      final mConfig = config.copyWith(year: y, month: m);
      final mWorkingDays = MadrassaFeeLogic.getWorkingDaysCount(y, m, holidaysList);
      final mLogs = MadrassaLocalStorage.getLogsForMonthCached(_effectiveBranch, y, m);

      final mFee = MadrassaFeeLogic.calculateStudentFee(
        studentId: studentId,
        studentData: studentData,
        logs: mLogs,
        config: mConfig,
        totalWorkingDays: mWorkingDays,
        holidays: holidaysList,
      );

      final mPayment = MadrassaLocalStorage.getFeePaymentCached(_effectiveBranch, y, m, studentId);
      final activeDays = (mFee['activeWorkingDays'] as num?)?.toInt() ?? 0;

      // Only show months where student had active working days or has an existing payment record
      if (activeDays > 0 || mPayment != null) {
        final mDue = ((mFee['amountDue'] as num?) ?? 0.0).toDouble();
        final mState = MadrassaFeeLogic.paymentState(mDue, mPayment);
        final mPaid = mState.amountPaid;
        final mDiscount = mState.discount;
        final mRemains = mState.balanceDue;
        final isItemPaid = mState.isPaid;
        final isItemPartial = mState.isPartial;
        // What the charge is for (user, 2026-12-03: "what are these for").
        final mParts = MadrassaFeeLogic.chargeParts(mFee, mConfig)
            .map((p) => p.days > 0 ? '${p.item} ${p.days} day${p.days == 1 ? '' : 's'} Rs ${p.amount.round()}' : '${p.item} Rs ${p.amount.round()}')
            .join(' · ');
        final resolvedStatus = isItemPaid ? 'paid' : (isItemPartial ? 'partial' : 'unpaid');
        final mNote = mPayment?['note']?.toString() ?? '';

        monthItems.add({
          'year': y,
          'month': m,
          'label': DateFormat('MMMM yyyy').format(DateTime(y, m)),
          'amountDue': mDue,
          'amountPaid': mPaid,
          'discount': mDiscount,
          'balanceDue': mRemains,
          'status': resolvedStatus,
          'isPaid': isItemPaid,
          'isPartial': isItemPartial,
          'present': mFee['present'] ?? 0,
          'leave': mFee['leave'] ?? 0,
          'absent': mFee['absent'] ?? 0,
          'activeWorkingDays': activeDays,
          'note': mNote,
          'chargeFor': mDue > 0 ? mParts : '',
          'chargeList': mDue > 0 ? <(String, int, double)>[for (final p in MadrassaFeeLogic.chargeParts(mFee, mConfig)) (p.item, p.days, p.amount.toDouble())] : const <(String, int, double)>[],
          'paymentRecord': mPayment,
          'isSelected': false,
        });
      }

      if (iter.month == 1) {
        iter = DateTime(iter.year - 1, 12, 1);
      } else {
        iter = DateTime(iter.year, iter.month - 1, 1);
      }
    }

    bool isSaving = false;
    final paidDeductCtrl = TextEditingController();
    final discountDeductCtrl = TextEditingController(text: '0');
    final noteDeductCtrl = TextEditingController();
    String paymentMethodDeduct = 'Cash';
    bool showDeductPanel = false;

    final compactField = InputDecoration(
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      border: OutlineInputBorder(borderRadius: MadrassaErp.radius),
    );
    final spinner = SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.onBrand));
    Widget sumRow(String label, String value, Color color, {bool strong = false}) => Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(label, style: (strong ? GText.body2Bold(color) : GText.caption(color)))),
            Text(value, style: strong ? GText.body1Bold(color) : GText.body2Bold(color)),
          ],
        );

    showDialog(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final unpaidItems = monthItems.where((item) => item['isPaid'] != true && (item['balanceDue'] as double) > 0).toList();
            final totalUnpaidDues = unpaidItems.fold<double>(0.0, (acc, item) => acc + (item['balanceDue'] as double));
            final totalPaidSoFar = monthItems.fold<double>(0.0, (acc, item) => acc + (item['amountPaid'] as double));
            final totalDiscountSoFar = monthItems.fold<double>(0.0, (acc, item) => acc + (item['discount'] as double));

            final selectedItems = monthItems.where((item) => item['isSelected'] == true && item['isPaid'] != true && (item['balanceDue'] as double) > 0).toList();
            final totalSelectedDues = selectedItems.fold<double>(0.0, (acc, item) => acc + (item['balanceDue'] as double));

            final markUser = (widget.username != null && widget.username!.isNotEmpty)
                ? widget.username!
                : ((widget.role ?? '').toLowerCase().contains('chairman') ? 'Chairman' : 'HQ Manager');
            final markRole = (widget.role != null && widget.role!.isNotEmpty)
                ? widget.role!
                : ((widget.role ?? '').toLowerCase().contains('chairman') ? 'Chairman' : 'HQ Manager');

            // Deduct custom amount and concessions from total or selected dues
            Future<void> performCustomDeduction({
              required double amountPaidInput,
              required double discountInput,
              required List<Map<String, dynamic>> targetMonths,
              required String method,
              String? customNote,
            }) async {
              if (amountPaidInput <= 0 && discountInput <= 0) return;
              setDialogState(() => isSaving = true);
              try {
                double remainingPaidToAlloc = amountPaidInput;
                double remainingDiscToAlloc = discountInput;

                // Sort chronological (oldest unpaid month first) so past arrears get cleared first
                final sortedMonths = [...targetMonths]..sort((a, b) {
                  final cmp = (a['year'] as int).compareTo(b['year'] as int);
                  if (cmp != 0) return cmp;
                  return (a['month'] as int).compareTo(b['month'] as int);
                });

                for (final item in sortedMonths) {
                  if (remainingPaidToAlloc <= 0 && remainingDiscToAlloc <= 0) break;

                  final y = item['year'] as int;
                  final m = item['month'] as int;
                  final mDue = item['amountDue'] as double;
                  final mPriorPaid = item['amountPaid'] as double;
                  final mPriorDisc = item['discount'] as double;
                  final mRemains = (item['balanceDue'] as double);

                  if (mRemains <= 0) continue;

                  // Allocate discount first
                  final allocDisc = math.min(mRemains, remainingDiscToAlloc);
                  remainingDiscToAlloc -= allocDisc;
                  final afterDiscRemains = mRemains - allocDisc;

                  // Allocate paid amount
                  final allocPaid = math.min(afterDiscRemains, remainingPaidToAlloc);
                  remainingPaidToAlloc -= allocPaid;

                  final newPaid = mPriorPaid + allocPaid;
                  final newDisc = mPriorDisc + allocDisc;
                  final newBalance = (mDue - newPaid - newDisc).clamp(0.0, double.infinity);
                  final newStatus = newBalance <= 0 ? 'paid' : 'partial';

                  await MadrassaLocalStorage.saveFeePaymentLocalAndSync(
                    branchId: _effectiveBranch,
                    studentId: studentId,
                    studentName: studentName,
                    rollNumber: rollNumber,
                    year: y,
                    month: m,
                    amountDue: mDue,
                    amountPaid: newPaid,
                    discount: newDisc,
                    balanceDue: newBalance,
                    paymentMethod: method,
                    status: newStatus,
                    markedBy: markUser,
                    markedByRole: markRole,
                    note: customNote ?? (newBalance <= 0 ? 'Dues cleared' : 'Partial payment recorded by $markRole'),
                  );

                  item['amountPaid'] = newPaid;
                  item['discount'] = newDisc;
                  item['balanceDue'] = newBalance;
                  item['status'] = newStatus;
                  item['isPaid'] = newBalance <= 0;
                  item['isPartial'] = newBalance > 0 && (newPaid > 0 || newDisc > 0);
                  item['isSelected'] = newBalance > 0;
                }

                SyncService().triggerUpload();

                if (context.mounted) {
                  final totalRemainsAfter = monthItems
                      .where((i) => i['isPaid'] != true)
                      .fold<double>(0.0, (s, i) => s + (i['balanceDue'] as double));
                  AppToast.showSnackBar(
                    context,
                    SnackBar(
                      content: Text(
                        'Deducted Rs. ${amountPaidInput.toInt()} from dues. Remaining balance: Rs. ${totalRemainsAfter.toInt()}.',
                      ),
                      backgroundColor: c.success,
                    ),
                  );
                }

                setDialogState(() {
                  isSaving = false;
                  showDeductPanel = false;
                  paidDeductCtrl.clear();
                  discountDeductCtrl.text = '0';
                });
              } catch (e) {
                setDialogState(() => isSaving = false);
                if (context.mounted) {
                  AppToast.showSnackBar(context, SnackBar(content: Text('Error saving deduction: $e'), backgroundColor: c.danger));
                }
              }
            }

            // Quick pay full due for selected/all months
            Future<void> performPayment({
              required List<Map<String, dynamic>> itemsToPay,
              String? customNote,
            }) async {
              if (itemsToPay.isEmpty) return;
              setDialogState(() => isSaving = true);
              try {
                for (final item in itemsToPay) {
                  final y = item['year'] as int;
                  final m = item['month'] as int;
                  final due = item['amountDue'] as double;
                  final currentPaid = item['amountPaid'] as double;
                  final currentDisc = item['discount'] as double;
                  final neededToClear = (due - currentPaid - currentDisc).clamp(0.0, double.infinity);
                  final finalPaid = currentPaid + neededToClear;

                  await MadrassaLocalStorage.saveFeePaymentLocalAndSync(
                    branchId: _effectiveBranch,
                    studentId: studentId,
                    studentName: studentName,
                    rollNumber: rollNumber,
                    year: y,
                    month: m,
                    amountDue: due,
                    amountPaid: finalPaid,
                    discount: currentDisc,
                    balanceDue: 0.0,
                    status: 'paid',
                    markedBy: markUser,
                    markedByRole: markRole,
                    note: customNote ?? 'Fee Payment via Madrassa Portal',
                  );

                  item['amountPaid'] = finalPaid;
                  item['balanceDue'] = 0.0;
                  item['status'] = 'paid';
                  item['isPaid'] = true;
                  item['isPartial'] = false;
                  item['isSelected'] = false;
                }

                SyncService().triggerUpload();

                if (dialogCtx.mounted) {
                  Navigator.pop(dialogCtx);
                }
                if (context.mounted) {
                  AppToast.showSnackBar(
                    context,
                    SnackBar(
                      content: Text('Recorded full payment for ${itemsToPay.length} month(s).'),
                      backgroundColor: c.success,
                    ),
                  );
                }
              } catch (e) {
                setDialogState(() => isSaving = false);
                if (context.mounted) {
                  AppToast.showSnackBar(context, SnackBar(content: Text('Error saving payments: $e'), backgroundColor: c.danger));
                }
              }
            }

            // Single month edit dialog for granular deduction
            void openSingleMonthDeductionDialog(Map<String, dynamic> item) {
              final mDue = (item['amountDue'] as double);
              final mPriorDisc = (item['discount'] as double);
              final mRemains = (item['balanceDue'] as double);

              final amtCtrl = TextEditingController(text: mRemains > 0 ? mRemains.toInt().toString() : '0');
              final discCtrl = TextEditingController(text: mPriorDisc > 0 ? mPriorDisc.toInt().toString() : '0');
              final noteCtrl = TextEditingController(text: item['note'] ?? '');
              String mMethod = 'Cash';

              showDialog(
                context: context,
                builder: (sCtx) => StatefulBuilder(
                  builder: (sCtx, setSState) {
                    final pInput = double.tryParse(amtCtrl.text.trim()) ?? 0.0;
                    final dInput = double.tryParse(discCtrl.text.trim()) ?? 0.0;
                    final computedRemains = (mDue - pInput - dInput).clamp(0.0, double.infinity);
                    final isDone = computedRemains <= 0.0;
                    final doneTone = isDone ? c.success : c.danger;

                    return _urduSafe(AlertDialog(
                      backgroundColor: c.surface,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                      contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      actionsPadding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
                      title: Row(
                        children: [
                          Icon(GIcons.edit, color: c.brand, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text('${item['label']} - Deduct / Pay', style: GText.body1Bold(c.textPrimary)),
                          ),
                        ],
                      ),
                      content: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: doneTone.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: doneTone.withValues(alpha: 0.4)),
                              ),
                              child: Column(
                                children: [
                                  sumRow('Month Total Fee:', 'Rs. ${mDue.toInt()}', c.textPrimary),
                                  const SizedBox(height: 4),
                                  sumRow('Amount Paid (Deducted):', '- Rs. ${pInput.toInt()}', c.success),
                                  if (dInput > 0) ...[
                                    const SizedBox(height: 4),
                                    sumRow('Concession / Discount:', '- Rs. ${dInput.toInt()}', c.warning),
                                  ],
                                  Divider(height: 12, color: c.border),
                                  sumRow(isDone ? 'Status: Fully Cleared' : 'Remaining Due:', 'Rs. ${computedRemains.toInt()}', doneTone, strong: true),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: amtCtrl,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setSState(() {}),
                              decoration: compactField.copyWith(labelText: 'Amount Paid (PKR)', prefixText: 'Rs. '),
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: discCtrl,
                              keyboardType: TextInputType.number,
                              onChanged: (_) => setSState(() {}),
                              decoration: compactField.copyWith(labelText: 'Concession / Discount (PKR)', prefixText: 'Rs. '),
                            ),
                            const SizedBox(height: 10),
                            DropdownButtonFormField<String>(
                              initialValue: mMethod,
                              decoration: compactField.copyWith(labelText: 'Payment Method'),
                              items: const [
                                DropdownMenuItem(value: 'Cash', child: Text('Cash')),
                                DropdownMenuItem(value: 'Bank Transfer', child: Text('Bank Transfer')),
                                DropdownMenuItem(value: 'JazzCash/EasyPaisa', child: Text('JazzCash / EasyPaisa')),
                                DropdownMenuItem(value: 'Online', child: Text('Online / Card')),
                              ],
                              onChanged: (v) {
                                if (v != null) setSState(() => mMethod = v);
                              },
                            ),
                            const SizedBox(height: 10),
                            TextField(
                              controller: noteCtrl,
                              decoration: compactField.copyWith(labelText: 'Notes / Remarks'),
                            ),
                          ],
                        ),
                      ),
                      actions: [
                        OutlinedButton(
                          onPressed: () => Navigator.pop(sCtx),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: () async {
                            final y = item['year'] as int;
                            final m = item['month'] as int;
                            final statusStr = isDone ? 'paid' : (pInput > 0 || dInput > 0 ? 'partial' : 'unpaid');

                            await MadrassaLocalStorage.saveFeePaymentLocalAndSync(
                              branchId: _effectiveBranch,
                              studentId: studentId,
                              studentName: studentName,
                              rollNumber: rollNumber,
                              year: y,
                              month: m,
                              amountDue: mDue,
                              amountPaid: pInput,
                              discount: dInput,
                              balanceDue: computedRemains,
                              paymentMethod: mMethod,
                              status: statusStr,
                              markedBy: markUser,
                              markedByRole: markRole,
                              note: noteCtrl.text.trim(),
                            );

                            SyncService().triggerUpload();

                            setDialogState(() {
                              item['amountPaid'] = pInput;
                              item['discount'] = dInput;
                              item['balanceDue'] = computedRemains;
                              item['status'] = statusStr;
                              item['isPaid'] = isDone;
                              item['isPartial'] = !isDone && (pInput > 0 || dInput > 0);
                              item['isSelected'] = !isDone;
                              item['note'] = noteCtrl.text.trim();
                            });

                            if (sCtx.mounted) {
                              Navigator.pop(sCtx);
                            }
                          },
                          child: const Text('Save & Update Month'),
                        ),
                      ],
                    ));
                  },
                ),
              );
            }

            final dueTone = totalUnpaidDues > 0 ? c.danger : c.success;

            return _urduSafe(Dialog(
              backgroundColor: c.surface,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header
                      Row(
                        children: [
                          _studentPhoto(context, studentData, size: 38),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                MadrassaUrduAwareText(studentName, color: c.textPrimary, size: 15),
                                const SizedBox(height: 2),
                                Text(
                                  'Roll #$rollNumber • Monthly Fee & Dues Management',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GText.caption(c.textMuted),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(GIcons.close, size: 20, color: c.textMuted),
                            onPressed: () => Navigator.pop(dialogCtx),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      // Links to the student's own screens (user, 2026-12-03).
                      MadrassaStudentLinks(
                        branchId: _effectiveBranch,
                        studentId: studentId,
                        studentData: {...studentData, 'name': studentName, 'rollNumber': rollNumber},
                        username: widget.username ?? '',
                        role: widget.role ?? '',
                        isAdmin: canEdit,
                        year: year,
                        month: month,
                        monthlyFee: amountDue,
                      ),
                      const SizedBox(height: 12),
                      Divider(height: 1, color: c.border),
                      const SizedBox(height: 12),

                      // ── Fee dialog redesign 2 (user, 2026-12-03: "confusing for users") ──
                      // 1. What is owed (plain tiles). 2. "Record a payment": one amount,
                      //    applied to the oldest months first, with a preview before saving.
                      // 3. Month by month: why each month costs what it does. Nothing is
                      //    ticked by default; ticking months offers "Mark N months paid".
                      Builder(builder: (_) {
                        Widget tile(IconData icon, String label, String value, Color tone) => Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: tone.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: tone.withValues(alpha: 0.25)),
                                ),
                                child: Row(children: [
                                  Icon(icon, size: 18, color: tone),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted)),
                                      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body1Bold(tone)),
                                    ]),
                                  ),
                                ]),
                              ),
                            );
                        return Row(children: [
                          tile(Icons.account_balance_wallet_rounded, 'Still owed', 'Rs ${totalUnpaidDues.toInt()}', dueTone),
                          const SizedBox(width: 8),
                          tile(Icons.event_busy_rounded, 'Months not paid', '${unpaidItems.length}', unpaidItems.isEmpty ? c.success : c.warning),
                          const SizedBox(width: 8),
                          tile(Icons.payments_rounded, 'Received so far', 'Rs ${totalPaidSoFar.toInt()}', c.success),
                          if (totalDiscountSoFar > 0) ...[
                            const SizedBox(width: 8),
                            tile(Icons.volunteer_activism_rounded, 'Concession given', 'Rs ${totalDiscountSoFar.toInt()}', c.info),
                          ],
                        ]);
                      }),
                      const SizedBox(height: 10),

                      // Record a payment
                      if (canEdit && totalUnpaidDues > 0)
                        Builder(builder: (_) {
                          final pVal = double.tryParse(paidDeductCtrl.text.trim()) ?? 0.0;
                          final dVal = double.tryParse(discountDeductCtrl.text.trim()) ?? 0.0;
                          final remVal = (totalUnpaidDues - pVal - dVal).clamp(0.0, double.infinity);
                          // Preview: the same oldest-first split the save uses.
                          final oldestFirst = [...unpaidItems]..sort((a, b) {
                              final cmp = (a['year'] as int).compareTo(b['year'] as int);
                              return cmp != 0 ? cmp : (a['month'] as int).compareTo(b['month'] as int);
                            });
                          var pool = pVal + dVal;
                          final preview = <(String, double, double)>[];
                          for (final m in oldestFirst) {
                            if (pool <= 0) break;
                            final owed = m['balanceDue'] as double;
                            final take = pool >= owed ? owed : pool;
                            preview.add((m['label'] as String, take, owed));
                            pool -= take;
                          }
                          final oldest = oldestFirst.isEmpty ? null : oldestFirst.first;
                          Widget quick(String label, double amount) => ActionChip(
                                visualDensity: VisualDensity.compact,
                                label: Text(label),
                                onPressed: () => setDialogState(() => paidDeductCtrl.text = amount.toInt().toString()),
                              );
                          return Container(
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: showDeductPanel ? c.brand.withValues(alpha: 0.5) : c.border),
                            ),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                              InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => setDialogState(() => showDeductPanel = !showDeductPanel),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  child: Row(children: [
                                    Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
                                      child: Icon(Icons.point_of_sale_rounded, size: 18, color: c.brand),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                        Text('Record a payment', style: GText.body2Bold(c.textPrimary)),
                                        Text('Money received from the guardian. It pays the oldest months first.',
                                            maxLines: 2, style: GText.caption(c.textMuted)),
                                      ]),
                                    ),
                                    Icon(showDeductPanel ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: c.textMuted),
                                  ]),
                                ),
                              ),
                              if (showDeductPanel)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                    Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Expanded(
                                        child: TextField(
                                          controller: paidDeductCtrl,
                                          keyboardType: TextInputType.number,
                                          onChanged: (_) => setDialogState(() {}),
                                          decoration: compactField.copyWith(labelText: 'Amount received', prefixText: 'Rs '),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: discountDeductCtrl,
                                          keyboardType: TextInputType.number,
                                          onChanged: (_) => setDialogState(() {}),
                                          decoration: compactField.copyWith(
                                              labelText: 'Concession (optional)', prefixText: 'Rs ', helperText: 'Forgiven, not paid'),
                                        ),
                                      ),
                                    ]),
                                    const SizedBox(height: 6),
                                    Wrap(spacing: 6, runSpacing: 4, children: [
                                      quick('Everything · Rs ${totalUnpaidDues.toInt()}', totalUnpaidDues),
                                      if (oldest != null && unpaidItems.length > 1)
                                        quick('Oldest month · Rs ${(oldest['balanceDue'] as double).toInt()}', oldest['balanceDue'] as double),
                                    ]),
                                    const SizedBox(height: 8),
                                    Text('Paid by', style: GText.caption(c.textMuted)),
                                    const SizedBox(height: 4),
                                    Wrap(spacing: 6, runSpacing: 4, children: [
                                      for (final (v, label, icon) in const [
                                        ('Cash', 'Cash', Icons.payments_outlined),
                                        ('Bank Transfer', 'Bank', Icons.account_balance_outlined),
                                        ('JazzCash/EasyPaisa', 'JazzCash / EasyPaisa', Icons.phone_android_rounded),
                                        ('Online', 'Online / card', Icons.credit_card_rounded),
                                      ])
                                        ChoiceChip(
                                          visualDensity: VisualDensity.compact,
                                          avatar: Icon(icon, size: 16),
                                          label: Text(label),
                                          selected: paymentMethodDeduct == v,
                                          onSelected: (_) => setDialogState(() => paymentMethodDeduct = v),
                                        ),
                                    ]),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: noteDeductCtrl,
                                      decoration: compactField.copyWith(labelText: 'Note or receipt no. (optional)'),
                                    ),
                                    if (preview.isNotEmpty) ...[
                                      const SizedBox(height: 10),
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(8)),
                                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                          Text('This payment will cover:', style: GText.caption(c.textMuted)),
                                          const SizedBox(height: 4),
                                          for (final (label, take, owed) in preview)
                                            Padding(
                                              padding: const EdgeInsets.only(top: 2),
                                              child: Row(children: [
                                                Icon(take >= owed ? Icons.check_circle_rounded : Icons.timelapse_rounded,
                                                    size: 15, color: take >= owed ? c.success : c.warning),
                                                const SizedBox(width: 6),
                                                Expanded(child: Text(label, style: GText.body2(c.textPrimary))),
                                                Text(take >= owed ? 'fully paid' : 'Rs ${take.toInt()} of ${owed.toInt()}',
                                                    style: GText.caption(take >= owed ? c.success : c.warning)),
                                              ]),
                                            ),
                                          Divider(height: 14, color: c.border),
                                          Row(children: [
                                            Expanded(child: Text('Still owed after this', style: GText.body2Bold(c.textPrimary))),
                                            Text('Rs ${remVal.toInt()}', style: GText.body1Bold(remVal <= 0 ? c.success : c.danger)),
                                          ]),
                                        ]),
                                      ),
                                    ],
                                    const SizedBox(height: 10),
                                    Align(
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: FilledButton.icon(
                                        icon: isSaving ? spinner : const Icon(Icons.check_rounded, size: 18),
                                        label: Text(pVal + dVal > 0 ? 'Save payment · Rs ${(pVal + dVal).toInt()}' : 'Enter an amount'),
                                        onPressed: isSaving || pVal + dVal <= 0
                                            ? null
                                            : () => performCustomDeduction(
                                                  amountPaidInput: pVal,
                                                  discountInput: dVal,
                                                  targetMonths: unpaidItems,
                                                  method: paymentMethodDeduct,
                                                  customNote: noteDeductCtrl.text.trim(),
                                                ),
                                      ),
                                    ),
                                  ]),
                                ),
                            ]),
                          );
                        }),

                      // Month by month header + selection
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(children: [
                          Expanded(child: Text('Month by month', style: GText.body2Bold(c.textSecondary))),
                          if (canEdit && unpaidItems.isNotEmpty)
                            TextButton.icon(
                              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              icon: Icon(selectedItems.isEmpty ? Icons.checklist_rounded : Icons.deselect_rounded, size: 16),
                              label: Text(selectedItems.isEmpty ? 'Select unpaid months' : 'Clear selection (${selectedItems.length})'),
                              onPressed: () => setDialogState(() {
                                final select = selectedItems.isEmpty;
                                for (final item in monthItems) {
                                  if (item['isPaid'] != true && (item['balanceDue'] as double) > 0) item['isSelected'] = select;
                                }
                              }),
                            ),
                        ]),
                      ),

                      Expanded(
                        child: monthItems.isEmpty
                            ? Center(child: Text('No fee months yet.', style: GText.body2(c.textMuted)))
                            : ListView.separated(
                                itemCount: monthItems.length,
                                separatorBuilder: (_, _) => const SizedBox(height: 6),
                                itemBuilder: (ctx, idx) {
                                  final item = monthItems[idx];
                                  final isItemPaid = item['isPaid'] == true;
                                  final isItemPartial = item['isPartial'] == true;
                                  final dueVal = (item['amountDue'] as double).toInt();
                                  final paidVal = (item['amountPaid'] as double).toInt();
                                  final discVal = (item['discount'] as double).toInt();
                                  final remainsVal = (item['balanceDue'] as double).toInt();
                                  final isSelected = item['isSelected'] == true;
                                  final selectable = canEdit && !isItemPaid && remainsVal > 0;
                                  final tone = isItemPaid ? c.success : (isItemPartial ? c.warning : c.danger);
                                  final statusLabel = isItemPaid ? 'Paid' : (isItemPartial ? 'Part paid' : 'Not paid');
                                  final statusIcon = isItemPaid
                                      ? Icons.check_circle_rounded
                                      : (isItemPartial ? Icons.timelapse_rounded : Icons.error_outline_rounded);
                                  final parts = (item['chargeList'] as List?) ?? const [];
                                  final note = item['note'] as String;

                                  Future<void> resetToUnpaid() async {
                                    await MadrassaLocalStorage.saveFeePaymentLocalAndSync(
                                      branchId: _effectiveBranch,
                                      studentId: studentId,
                                      studentName: studentName,
                                      rollNumber: rollNumber,
                                      year: item['year'] as int,
                                      month: item['month'] as int,
                                      amountDue: item['amountDue'] as double,
                                      amountPaid: 0,
                                      discount: 0,
                                      balanceDue: item['amountDue'] as double,
                                      status: 'unpaid',
                                      markedBy: widget.username ?? 'HQ',
                                      markedByRole: widget.role ?? 'manager',
                                      note: 'Marked unpaid by manager',
                                    );
                                    setDialogState(() {
                                      item['status'] = 'unpaid';
                                      item['isPaid'] = false;
                                      item['isPartial'] = false;
                                      item['amountPaid'] = 0.0;
                                      item['discount'] = 0.0;
                                      item['balanceDue'] = item['amountDue'] as double;
                                      item['isSelected'] = false;
                                    });
                                  }

                                  IconData partIcon(String name) {
                                    final n = name.toLowerCase();
                                    if (n.contains('absent')) return Icons.person_off_rounded;
                                    if (n.contains('uniform')) return Icons.checkroom_rounded;
                                    if (n.contains('reply') || n.contains('message')) return Icons.mark_chat_unread_rounded;
                                    if (n.contains('ptm')) return Icons.groups_rounded;
                                    return Icons.receipt_long_rounded;
                                  }

                                  return Material(
                                    color: isSelected ? c.brandSoft : (isItemPaid ? c.surfaceSunken : c.surface),
                                    borderRadius: BorderRadius.circular(10),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: selectable ? () => setDialogState(() => item['isSelected'] = !isSelected) : null,
                                      child: Container(
                                        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: isSelected ? c.brand.withValues(alpha: 0.6) : c.border),
                                        ),
                                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                          SizedBox(
                                            width: 40,
                                            child: selectable
                                                ? Checkbox(
                                                    value: isSelected,
                                                    activeColor: c.brand,
                                                    visualDensity: VisualDensity.compact,
                                                    onChanged: (v) => setDialogState(() => item['isSelected'] = v ?? false),
                                                  )
                                                : Padding(
                                                    padding: const EdgeInsets.only(top: 6),
                                                    child: Icon(statusIcon, size: 20, color: tone),
                                                  ),
                                          ),
                                          Expanded(
                                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                              Row(children: [
                                                Flexible(
                                                  child: Text(item['label'] as String,
                                                      maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.body2Bold(c.textPrimary)),
                                                ),
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                  decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                                    Icon(statusIcon, size: 12, color: tone),
                                                    const SizedBox(width: 3),
                                                    Text(statusLabel, style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700)),
                                                  ]),
                                                ),
                                              ]),
                                              const SizedBox(height: 4),
                                              Wrap(spacing: 10, runSpacing: 2, children: [
                                                for (final (icon, text) in [
                                                  (Icons.how_to_reg_rounded, '${item['present']} present'),
                                                  (Icons.beach_access_rounded, '${item['leave']} leave'),
                                                  (Icons.person_off_rounded, '${item['absent']} absent'),
                                                ])
                                                  Row(mainAxisSize: MainAxisSize.min, children: [
                                                    Icon(icon, size: 13, color: c.textMuted),
                                                    const SizedBox(width: 3),
                                                    Text(text, style: GText.caption(c.textMuted)),
                                                  ]),
                                              ]),
                                              if (!isItemPaid && parts.isNotEmpty) ...[
                                                const SizedBox(height: 6),
                                                Text('Why this amount:', style: GText.caption(c.textMuted)),
                                                const SizedBox(height: 2),
                                                Wrap(spacing: 6, runSpacing: 4, children: [
                                                  for (final part in parts.cast<(String, int, double)>())
                                                    Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: c.warning.withValues(alpha: 0.08),
                                                        borderRadius: BorderRadius.circular(6),
                                                        border: Border.all(color: c.warning.withValues(alpha: 0.25)),
                                                      ),
                                                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                                                        Icon(partIcon(part.$1), size: 12, color: c.warning),
                                                        const SizedBox(width: 4),
                                                        Text(
                                                          '${part.$1}${part.$2 > 0 ? ' · ${part.$2} day${part.$2 == 1 ? '' : 's'}' : ''} = Rs ${part.$3.round()}',
                                                          style: GText.caption(c.textSecondary),
                                                        ),
                                                      ]),
                                                    ),
                                                ]),
                                              ],
                                              if (discVal > 0 || note.isNotEmpty) ...[
                                                const SizedBox(height: 4),
                                                Text(
                                                  [if (discVal > 0) 'Concession Rs $discVal', if (note.isNotEmpty) note].join(' · '),
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: GText.caption(c.textMuted),
                                                ),
                                              ],
                                            ]),
                                          ),
                                          const SizedBox(width: 8),
                                          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                                            Text(isItemPaid ? 'Rs $paidVal' : 'Rs $remainsVal', style: GText.body1Bold(isItemPaid ? c.textSecondary : tone)),
                                            Text(isItemPaid ? 'received' : (isItemPartial ? 'left of Rs $dueVal' : 'owed'), style: GText.caption(c.textMuted)),
                                            if (canEdit && !isItemPaid)
                                              TextButton(
                                                style: TextButton.styleFrom(
                                                    visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
                                                onPressed: () => openSingleMonthDeductionDialog(item),
                                                child: const Text('Record payment'),
                                              ),
                                          ]),
                                          if (canEdit && (isItemPaid || isItemPartial))
                                            PopupMenuButton<String>(
                                              tooltip: 'More',
                                              icon: Icon(Icons.more_vert_rounded, size: 18, color: c.textMuted),
                                              onSelected: (v) {
                                                if (v == 'edit') openSingleMonthDeductionDialog(item);
                                                if (v == 'reset') resetToUnpaid();
                                              },
                                              itemBuilder: (_) => const [
                                                PopupMenuItem(value: 'edit', child: Text('Change this payment')),
                                                PopupMenuItem(value: 'reset', child: Text('Undo payment (mark not paid)')),
                                              ],
                                            )
                                          else
                                            const SizedBox(width: 8),
                                        ]),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),

                      const SizedBox(height: 12),
                      Divider(height: 1, color: c.border),
                      const SizedBox(height: 12),

                      // Footer: Close, and only the action that fits the selection.
                      Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                        TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text('Close')),
                        const Spacer(),
                        if (canEdit && selectedItems.isNotEmpty)
                          FilledButton.icon(
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                            icon: isSaving ? spinner : const Icon(Icons.done_all_rounded, size: 18),
                            label: Text(
                                'Mark ${selectedItems.length} month${selectedItems.length == 1 ? '' : 's'} paid · Rs ${totalSelectedDues.toInt()}'),
                            onPressed: isSaving ? null : () => performPayment(itemsToPay: selectedItems),
                          )
                        else if (canEdit && unpaidItems.isNotEmpty && totalUnpaidDues > 0)
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40)),
                            icon: isSaving
                                ? SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
                                : const Icon(Icons.done_all_rounded, size: 18),
                            label: Text('Received everything · Rs ${totalUnpaidDues.toInt()}'),
                            onPressed: isSaving ? null : () => performPayment(itemsToPay: unpaidItems),
                          ),
                      ]),
                    ],
                  ),
                ),
              ),
            ));
          },
        );
      },
    );
  }

  // ── Phone row: photo · name / figures · dues pill · menu ──────────────────

  Widget _buildMobileStudentRow(
    BuildContext context,
    dynamic s,
    Map<String, dynamic> fee,
    Map<String, dynamic>? payment,
    MadrassaConfig config,
    List<dynamic> logs,
    List<DateTime> holidays,
    int year,
    int month, {
    bool first = false,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final data = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
    final sId = s is DocumentSnapshot ? s.id : s['id'].toString();
    final due = ((fee['amountDue'] as num?) ?? 0.0).toDouble();
    final savings = ((fee['totalSavings'] as num?) ?? 0).toStringAsFixed(0);
    final ptmJoined = fee['ptm'] == true;
    final bold = GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700);

    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(Gsp.sp3, 7, Gsp.sp1, 7),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(
          top: first ? BorderSide(color: c.border) : BorderSide.none,
          bottom: BorderSide(color: c.border),
        ),
      ),
      child: Row(children: [
        _studentPhoto(context, data, size: 34),
        const SizedBox(width: Gsp.sp2 + 2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            MadrassaUrduAwareText(data['name']?.toString() ?? '', color: c.textPrimary, size: 14),
            const SizedBox(height: 2),
            Text.rich(
              TextSpan(children: [
                TextSpan(text: '#${data['rollNumber'] ?? '?'}  '),
                TextSpan(text: '${context.l.present[0]} ${fee['present']} ', style: bold.copyWith(color: c.success)),
                TextSpan(text: '${context.l.leave[0]} ${fee['leave']} ', style: bold.copyWith(color: c.warning)),
                TextSpan(text: '${context.l.absent[0]} ${fee['absent']}  ', style: bold.copyWith(color: c.danger)),
                TextSpan(text: 'PTM ${ptmJoined ? '✓' : '✗'}', style: bold.copyWith(color: ptmJoined ? c.success : c.danger)),
                if (config.enableFees) TextSpan(text: '  · ${urdu ? 'رعایت' : 'Saved'} Rs $savings'),
              ]),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori']),
            ),
          ]),
        ),
        if (config.enableFees) ...[
          const SizedBox(width: Gsp.sp1),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 112),
            child: _buildDuesCell(
              context: context,
              studentId: sId,
              studentName: data['name']?.toString() ?? 'Student',
              rollNumber: data['rollNumber']?.toString() ?? '?',
              studentData: data,
              config: config,
              due: due,
              payment: payment,
              year: year,
              month: month,
              compact: true,
            ),
          ),
        ],
        _studentMenu(context, s, fee, data, sId, config, logs, holidays),
      ]),
    );
  }

  /// Student photo (base64 or URL) as a circle; no photo → first letter, or a
  /// person icon for Urdu names (adapted from the Daily Log avatar, display only).
  Widget _studentPhoto(BuildContext context, Map<String, dynamic> s, {double size = 30}) {
    final c = context.comfort;
    final name = (s['name'] ?? '').toString().trim();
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
          ? Icon(Icons.person_rounded, size: size * 0.55, color: c.brand)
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

  Widget _colCell(Widget child, double width, {bool center = false}) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Align(
          alignment: center ? Alignment.center : AlignmentDirectional.centerStart,
          child: child,
        ),
      ),
    );
  }

  void _sendMonthlyWhatsApp(dynamic s, Map<String, dynamic> fee, List<dynamic> monthLogs) async {
    final studentData = s is DocumentSnapshot ? (_asStringMap(s.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(s as Map);
    final phone = (studentData['guardianContact'] ?? studentData['phone'] ?? '').toString().replaceAll(RegExp(r'[^0-9+]'), '');
    final sId = s is DocumentSnapshot ? s.id : s['id'].toString();

    if (phone.isEmpty) {
      if (mounted) {
        AppToast.showSnackBar(context, const SnackBar(content: Text('No guardian contact found for student')));
      }
      return;
    }

    final sortedLogs = List<dynamic>.from(monthLogs)
      ..sort((a, b) {
        final da = a is DocumentSnapshot ? a.id : (a['dateKey'] ?? a['id'] ?? '');
        final db = b is DocumentSnapshot ? b.id : (b['dateKey'] ?? b['id'] ?? '');
        return da.toString().compareTo(db.toString());
      });

    String sabakMsg = 'No updates recorded / کوئی سبق درج نہیں';
    String sabkiMsg = 'No updates recorded / کوئی سبکی درج نہیں';
    String manzilMsg = 'No updates recorded / کوئی منزل درج نہیں';
    int lastLines = -1;

    for (int i = sortedLogs.length - 1; i >= 0; i--) {
      final doc = sortedLogs[i];
      final data = doc is DocumentSnapshot ? (_asStringMap(doc.data()) ?? <String, dynamic>{}) : Map<String, dynamic>.from(doc as Map);
      final sLog = _asStringMap(data[sId]);
      if (sLog != null) {
        if (sLog['sabakRatio'] != null && sabakMsg.contains('No updates')) {
          sabakMsg = 'Ratio: ${sLog['sabakRatio']}${sLog['sabakPara'] != null ? ' (Para: ${sLog['sabakPara']})' : ''}';
        }
        if (sLog['sabkiRatio'] != null && sabkiMsg.contains('No updates')) {
          sabkiMsg = 'Ratio: ${sLog['sabkiRatio']}${sLog['sabkiPara'] != null ? ' (Para: ${sLog['sabkiPara']})' : ''}';
        }
        if (sLog['manzilRatio'] != null && manzilMsg.contains('No updates')) {
          manzilMsg = 'Ratio: ${sLog['manzilRatio']}${sLog['manzilPara'] != null ? ' (Para: ${sLog['manzilPara']})' : ''}';
        }
        if (sLog['currentLines'] != null && lastLines == -1) {
          lastLines = (sLog['currentLines'] as num).toInt();
        }
      }
    }
    // The total memorised (before joining + every day's new lines), not the log's running
    // counter, which restarted from low numbers (MadrassaHifzProgress).
    if (lastLines != -1 || MadrassaHifzProgress.linesBefore(studentData) > 0) {
      lastLines = MadrassaHifzProgress.of(studentData, studentId: sId);
    }

    if (lastLines != -1) {
      sabakMsg += ' (Cumulative Line: $lastLines / مجموعی لائن: $lastLines)';
    }

    final due = (fee['amountDue'] as num?)?.toStringAsFixed(0) ?? '0';
    final savings = (fee['totalSavings'] as num?)?.toStringAsFixed(0) ?? '0';
    final p = fee['present'] ?? 0;
    final l = fee['leave'] ?? 0;
    final a = fee['absent'] ?? 0;
    final ptmAttended = fee['ptm'] == true;

    final currentYear = _selectedYear ?? DateTime.now().year;
    final currentMonth = _selectedMonth ?? DateTime.now().month;
    final monthName = DateFormat('MMMM yyyy').format(DateTime(currentYear, currentMonth));
    final studentName = studentData['name'] ?? '—';
    final rollNumber = studentData['rollNumber'] ?? '?';

    final payment = MadrassaLocalStorage.getFeePaymentCached(_effectiveBranch, currentYear, currentMonth, sId);
    final isPaid = payment != null && payment['status'] == 'paid';

    final bool isFeeEnabled = (fee['enableFees'] != false) && LocalStorageService.isMadrassaFeeEnabled(_effectiveBranch);

    final String feeSection = isFeeEnabled
        ? '\n*Financial Summary / مالیاتی رپورٹ:*\n'
            '• *Status/حیثیت:* ${isPaid ? "PAID / ادا شدہ" : "UNPAID / غیر ادا شدہ"}\n'
            '• *Amount Due/قابل ادا رقم:* Rs. $due\n'
            '• *Total Savings/کل بچت:* Rs. $savings\n'
        : '';

    final String message =
        '*Gulzar Madina Welfare Foundation (Madrassa)*\n'
        '*Monthly Progress Report | ماہانہ کارکردگی رپورٹ*\n'
        '--------------------------------------------\n'
        '*Month/مہینہ:* $monthName\n'
        '*Student/طالب علم:* $studentName (Roll: $rollNumber)\n'
        '*Attendance/حاضری:* Present: $p, Leave: $l, Absent: $a / حاضر: $p، رخصت: $l، غیر حاضر: $a\n'
        '*PTM Meeting/میٹنگ:* ${ptmAttended ? "Attended / شامل ہوئے" : "Missed / غیر حاضر"}\n'
        '\n'
        '*Monthly Progress / ماہانہ کارکردگی:*\n'
        '• *Sabak/سبق:* $sabakMsg\n'
        '• *Sabki/سبکی:* $sabkiMsg\n'
        '• *Manzil/منزل:* $manzilMsg\n'
        '$feeSection'
        '--------------------------------------------\n'
        'جزاک اللہ خیراً';

    final cleanPhone = phone.startsWith('+') ? phone : (phone.startsWith('0') ? '92${phone.substring(1)}' : '92$phone');
    final uri = Uri.parse('https://wa.me/$cleanPhone?text=${Uri.encodeComponent(message)}');

    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        if (mounted) {
          AppToast.showSnackBar(context, const SnackBar(content: Text('Could not launch WhatsApp')));
        }
      }
    } catch (e) {
      if (mounted) {
        AppToast.showSnackBar(context, SnackBar(content: Text('Error launching WhatsApp: $e')));
      }
    }
  }
}
