import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import '../providers/madrassa_providers.dart';
import '../madrassa_strings.dart';
import '../widgets/madrassa_erp.dart';
import '../../../design/design_system.dart';
import '../../../services/image_upload_service.dart';

class MadrassaProgressView extends ConsumerStatefulWidget {
  final String branchId;
  final bool isAdmin;
  final String? username;

  const MadrassaProgressView({
    super.key,
    required this.branchId,
    required this.isAdmin,
    this.username,
  });

  @override
  ConsumerState<MadrassaProgressView> createState() => _MadrassaProgressViewState();
}

class _MadrassaProgressViewState extends ConsumerState<MadrassaProgressView> {
  String _selectedTimeframe = 'Daily'; // 'Daily', 'Weekly', 'Monthly', 'Overall'
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  /// Which band the register shows: all, good, average, slow.
  String _band = 'all';

  Widget? _publishedSlot;

  @override
  void dispose() {
    // Take our controls out of the hub bar (only if they are still ours).
    if (_publishedSlot != null && identical(MadrassaHubSlot.toolbar.value, _publishedSlot)) {
      MadrassaHubSlot.toolbar.value = null;
    }
    _searchCtrl.dispose();
    super.dispose();
  }

  int _calculateProgress(Map<String, dynamic> student, List<Map<String, dynamic>> allLogs) {
    final sId = student['id'] ?? '';
    final prevHifzLines = int.tryParse(student['prevHifzLines']?.toString() ?? '0') ?? 0;
    final studentCurrentLines = (student['currentLines'] as num?)?.toInt() ?? (int.tryParse(student['currentLines']?.toString() ?? '') ?? 0);

    if (_selectedTimeframe == 'Overall') {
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

    final sortedLogs = List<Map<String, dynamic>>.from(allLogs)
      ..sort((a, b) => a['dateKey'].toString().compareTo(b['dateKey'].toString()));

    if (_selectedTimeframe == 'Daily') {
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
    if (_selectedTimeframe == 'Weekly') {
      startDate = latestDate.subtract(const Duration(days: 6));
    } else { // Monthly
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

  /// The UI font has no Urdu letters: any Urdu text under [child] falls back to
  /// Noori Nastaliq instead of showing empty boxes.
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
    final studentsAsync = ref.watch(madrassaStudentsProvider(widget.branchId));
    final logsAsync = ref.watch(madrassaAllLogsProvider(widget.branchId));

    return studentsAsync.when(
      loading: () => Center(
        child: CircularProgressIndicator(color: c.brand),
      ),
      error: (e, st) => Center(child: Text('Error loading students: $e', style: GText.body2(c.danger))),
      data: (students) {
        return logsAsync.when(
          loading: () => Center(
            child: CircularProgressIndicator(color: c.brand),
          ),
          error: (e, st) => Center(child: Text('Error loading logs: $e', style: GText.body2(c.danger))),
          data: (allLogs) {
            // Process students and compute progress
            final List<Map<String, dynamic>> processedStudents = [];
            for (final std in students) {
              final statusVal = std['status'];
              final isActive = (statusVal == null || statusVal == '')
                  ? (std['active'] == true)
                  : (statusVal == 'active');
              if (!isActive) continue;

              final progress = _calculateProgress(std, allLogs);
              processedStudents.add({
                ...std,
                'calculatedProgress': progress,
              });
            }

            // Filter by search query
            final query = _searchQuery.trim().toLowerCase();
            final filteredStudents = processedStudents.where((std) {
              final name = (std['name']?.toString() ?? '').toLowerCase();
              final roll = (std['rollNumber']?.toString() ?? '').toLowerCase();
              return name.contains(query) || roll.contains(query);
            }).toList();

            // Sort lists
            final bestStudents = List<Map<String, dynamic>>.from(processedStudents)
              ..sort((a, b) => (b['calculatedProgress'] as int).compareTo(a['calculatedProgress'] as int));

            final worstStudents = List<Map<String, dynamic>>.from(processedStudents)
              ..sort((a, b) => (a['calculatedProgress'] as int).compareTo(b['calculatedProgress'] as int));

            // Categorize filtered students with dynamic thresholds based on timeframe
            int goodThreshold = 10;
            int badThreshold = 5;
            if (_selectedTimeframe == 'Weekly') {
              goodThreshold = 70;
              badThreshold = 35;
            } else if (_selectedTimeframe == 'Monthly') {
              goodThreshold = 300;
              badThreshold = 150;
            } else if (_selectedTimeframe == 'Overall') {
              goodThreshold = 10;
              badThreshold = 5;
            }

            final goodProgress = filteredStudents.where((s) => (s['calculatedProgress'] as int) > goodThreshold).toList()
              ..sort((a, b) => (b['calculatedProgress'] as int).compareTo(a['calculatedProgress'] as int));

            final avgProgress = filteredStudents.where((s) {
              final prog = s['calculatedProgress'] as int;
              return prog >= badThreshold && prog <= goodThreshold;
            }).toList()
              ..sort((a, b) => (b['calculatedProgress'] as int).compareTo(a['calculatedProgress'] as int));

            final badProgress = filteredStudents.where((s) => (s['calculatedProgress'] as int) < badThreshold).toList()
              ..sort((a, b) => (b['calculatedProgress'] as int).compareTo(a['calculatedProgress'] as int));

            return Scaffold(
              backgroundColor: c.background,
              body: _urduSafe(_buildPage(
                context,
                processed: processedStudents,
                best: bestStudents,
                worst: worstStudents,
                good: goodProgress,
                avg: avgProgress,
                bad: badProgress,
                goodThreshold: goodThreshold,
                badThreshold: badThreshold,
              )),
            );
          },
        );
      },
    );
  }

  String _timeframeLabel(String opt) {
    if (!context.isUrdu) return opt;
    const ur = {'Daily': 'روزانہ', 'Weekly': 'ہفتہ وار', 'Monthly': 'ماہانہ', 'Overall': 'مجموعی'};
    return ur[opt] ?? opt;
  }

  String _timeframeCaption() {
    final urdu = context.isUrdu;
    switch (_selectedTimeframe) {
      case 'Weekly':
        return urdu ? 'آخری 7 دن میں نئی لائنیں' : 'New lines in the last 7 days';
      case 'Monthly':
        return urdu ? 'آخری 30 دن میں نئی لائنیں' : 'New lines in the last 30 days';
      case 'Overall':
        return urdu ? 'کل حفظ شدہ لائنیں' : 'Total lines memorised';
      default:
        return urdu ? 'آخری درج شدہ دن کی نئی لائنیں' : 'New lines on the last logged day';
    }
  }

  Widget _buildPage(
    BuildContext context, {
    required List<Map<String, dynamic>> processed,
    required List<Map<String, dynamic>> best,
    required List<Map<String, dynamic>> worst,
    required List<Map<String, dynamic>> good,
    required List<Map<String, dynamic>> avg,
    required List<Map<String, dynamic>> bad,
    required int goodThreshold,
    required int badThreshold,
  }) {
    final c = context.comfort;
    final urdu = context.isUrdu;
    final narrow = MadrassaErp.narrow(context);
    final pad = narrow ? Gsp.sp3 : Gsp.sp5;

    // ── Controls: timeframe chips (one header only) ─────────────────────────
    final timeframes = Wrap(spacing: 6, runSpacing: 6, children: [
      for (final opt in const ['Daily', 'Weekly', 'Monthly', 'Overall'])
        _filterChip(_timeframeLabel(opt), _selectedTimeframe == opt, () => setState(() => _selectedTimeframe = opt)),
    ]);
    final Widget header;
    if (MadrassaHubSlot.available(context) && !narrow) {
      final slot = _urduSafe(Row(children: [
        timeframes,
        const SizedBox(width: Gsp.sp3),
        Flexible(child: Text(_timeframeCaption(), maxLines: 1, overflow: TextOverflow.ellipsis, style: GText.caption(c.textMuted))),
      ]));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _publishedSlot = slot;
          MadrassaHubSlot.toolbar.value = slot;
        }
      });
      header = const SizedBox.shrink();
    } else {
      header = MadrassaErpControlBar(
        leading: [
          Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: timeframes)),
        ],
        caption: _timeframeCaption(),
      );
    }

    // ── Stats ───────────────────────────────────────────────────────────────
    final total = processed.length;
    final totalLines = processed.fold<int>(0, (s, e) => s + (e['calculatedProgress'] as int));
    final avgLines = total == 0 ? 0 : (totalLines / total).round();
    final stats = MadrassaErpStatStrip([
      MadrassaErpStat(label: urdu ? 'فعال طلبہ' : 'Active students', value: '$total', icon: GIcons.student),
      MadrassaErpStat(
        label: urdu ? 'اوسط لائنیں' : 'Average lines',
        value: '$avgLines',
        icon: GIcons.quran,
        color: c.info,
      ),
      MadrassaErpStat(
        label: urdu ? 'بہترین' : 'Good',
        value: '${good.length}',
        caption: '> $goodThreshold',
        icon: GIcons.trendUp,
        color: c.success,
        onTap: () => setState(() => _band = 'good'),
      ),
      MadrassaErpStat(
        label: urdu ? 'اوسط' : 'Average',
        value: '${avg.length}',
        caption: '$badThreshold–$goodThreshold',
        icon: GIcons.chart,
        color: c.warning,
        onTap: () => setState(() => _band = 'average'),
      ),
      MadrassaErpStat(
        label: urdu ? 'کمزور' : 'Slow',
        value: '${bad.length}',
        caption: '< $badThreshold',
        icon: GIcons.trendDown,
        color: c.danger,
        onTap: () => setState(() => _band = 'slow'),
      ),
    ]);

    // ── Top 5 / needs attention ─────────────────────────────────────────────
    final bestCard = _buildInsightsCard(
      title: urdu ? 'بہترین کارکردگی (ٹاپ 5)' : 'Top performers (best 5)',
      students: best.take(5).toList(),
      isGood: true,
    );
    final worstCard = _buildInsightsCard(
      title: urdu ? 'توجہ طلب طالب علم (آخری 5)' : 'Needs attention (last 5)',
      students: worst.take(5).toList(),
      isGood: false,
    );
    final insights = narrow
        ? Column(children: [bestCard, const SizedBox(height: Gsp.sp3), worstCard])
        : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: bestCard),
            const SizedBox(width: Gsp.sp3),
            Expanded(child: worstCard),
          ]);

    // ── Register ────────────────────────────────────────────────────────────
    final rows = <(Map<String, dynamic>, Color, String)>[
      if (_band == 'all' || _band == 'good') for (final s in good) (s, c.success, urdu ? 'بہترین' : 'Good'),
      if (_band == 'all' || _band == 'average') for (final s in avg) (s, c.warning, urdu ? 'اوسط' : 'Average'),
      if (_band == 'all' || _band == 'slow') for (final s in bad) (s, c.danger, urdu ? 'کمزور' : 'Slow'),
    ];
    final shownCount = good.length + avg.length + bad.length;
    var scale = goodThreshold.toDouble();
    for (final r in rows) {
      scale = math.max(scale, (r.$1['calculatedProgress'] as int).toDouble());
    }
    if (scale <= 0) scale = 1;

    final search = SizedBox(
      height: 36,
      width: narrow ? double.infinity : 280,
      child: TextField(
        controller: _searchCtrl,
        style: GText.body2(c.textPrimary),
        onChanged: (val) => setState(() => _searchQuery = val),
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: Icon(GIcons.search, size: 18, color: c.textMuted),
          prefixIconConstraints: const BoxConstraints(minWidth: 34),
          hintText: urdu ? 'نام یا رول نمبر تلاش کریں' : 'Search name or roll no.',
          hintStyle: GText.body2(c.textMuted),
          contentPadding: const EdgeInsets.symmetric(horizontal: Gsp.sp2, vertical: 8),
        ),
      ),
    );
    final bands = Wrap(spacing: 6, runSpacing: 6, children: [
      _filterChip(urdu ? 'سب' : 'All', _band == 'all', () => setState(() => _band = 'all'), count: shownCount),
      _filterChip(urdu ? 'بہترین' : 'Good', _band == 'good', () => setState(() => _band = 'good'), count: good.length, tone: c.success),
      _filterChip(urdu ? 'اوسط' : 'Average', _band == 'average', () => setState(() => _band = 'average'), count: avg.length, tone: c.warning),
      _filterChip(urdu ? 'کمزور' : 'Slow', _band == 'slow', () => setState(() => _band = 'slow'), count: bad.length, tone: c.danger),
    ]);

    final register = Container(
      decoration: BoxDecoration(color: c.surface, borderRadius: MadrassaErp.radius, border: Border.all(color: c.border)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.all(Gsp.sp2 + 2),
          child: narrow
              ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  search,
                  const SizedBox(height: Gsp.sp2),
                  SingleChildScrollView(scrollDirection: Axis.horizontal, child: bands),
                ])
              : Row(children: [search, const SizedBox(width: Gsp.sp3), Expanded(child: bands)]),
        ),
        Divider(height: 1, color: c.border),
        if (!narrow) _tableHeader(),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gsp.sp6),
            child: Column(children: [
              Icon(GIcons.searchOff, size: 30, color: c.textMuted),
              const SizedBox(height: Gsp.sp2),
              Text(urdu ? 'اس زمرے میں کوئی طالب علم نہیں ہے' : 'No students in this category', style: GText.body2(c.textMuted)),
            ]),
          )
        else
          for (final (i, r) in rows.indexed)
            narrow ? _phoneRow(r.$1, r.$2, scale) : _tableRow(i, r.$1, r.$2, r.$3, scale),
      ]),
    );

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      header,
      Expanded(
        child: ListView(
          padding: EdgeInsetsDirectional.fromSTEB(pad, Gsp.sp3, pad, Gsp.sp6),
          children: [
            stats,
            const SizedBox(height: Gsp.sp3),
            insights,
            const SizedBox(height: Gsp.sp3),
            register,
          ],
        ),
      ),
    ]);
  }

  Widget _filterChip(String label, bool selected, VoidCallback onTap, {int? count, Color? tone}) {
    final c = context.comfort;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? c.brandSoft : c.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: selected ? c.brand.withValues(alpha: 0.6) : c.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (tone != null) ...[
            Container(width: 7, height: 7, decoration: BoxDecoration(color: tone, shape: BoxShape.circle)),
            const SizedBox(width: 6),
          ],
          Text(
            label,
            style: GText.label(selected ? c.brand : c.textSecondary).copyWith(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              fontFamilyFallback: const ['Noori'],
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 6),
            Text('$count', style: GText.caption(selected ? c.brand : c.textMuted).copyWith(fontWeight: FontWeight.w700)),
          ],
        ]),
      ),
    );
  }

  Widget _pill(String text, Color tone) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: GText.caption(tone).copyWith(fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']),
      ),
    );
  }

  String _linesText(int progress) {
    final unit = context.isUrdu ? 'لائنیں' : 'lines';
    return _selectedTimeframe == 'Overall' ? '$progress $unit' : '+$progress $unit';
  }

  Widget _bar(int progress, double scale, Color tone) {
    final c = context.comfort;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: (progress / scale).clamp(0.0, 1.0),
        minHeight: 6,
        color: tone,
        backgroundColor: c.surfaceSunken,
      ),
    );
  }

  Widget _buildInsightsCard({
    required String title,
    required List<Map<String, dynamic>> students,
    required bool isGood,
  }) {
    final c = context.comfort;
    final toneColor = isGood ? c.success : c.danger;
    final top = students.isEmpty ? 1 : math.max(1, students.map((s) => s['calculatedProgress'] as int).reduce(math.max));

    return MadrassaCard(
      title: title,
      icon: isGood ? GIcons.star : GIcons.warning,
      tone: toneColor,
      padding: const EdgeInsets.all(12),
      child: students.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: Gsp.sp3),
              child: Center(
                child: Text(context.isUrdu ? 'کوئی ڈیٹا موجود نہیں' : 'No data available', style: GText.caption(c.textMuted)),
              ),
            )
          : Column(children: [
              for (final (idx, std) in students.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(children: [
                    SizedBox(
                      width: 18,
                      child: Text('${idx + 1}', style: GText.caption(c.textMuted).copyWith(fontWeight: FontWeight.w700)),
                    ),
                    _madrassaPhoto(context, std, size: 26),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(
                      flex: 3,
                      child: MadrassaUrduAwareText(std['name']?.toString() ?? '', color: c.textPrimary, size: 13),
                    ),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(flex: 2, child: _bar(std['calculatedProgress'] as int, top.toDouble(), toneColor)),
                    const SizedBox(width: Gsp.sp2),
                    _pill(_linesText(std['calculatedProgress'] as int), toneColor),
                  ]),
                ),
            ]),
    );
  }

  Widget _tableHeader() {
    final c = context.comfort;
    final urdu = context.isUrdu;
    TextStyle h() => GText.caption(c.textSecondary).copyWith(fontWeight: FontWeight.w700, fontFamilyFallback: const ['Noori']);
    return Container(
      height: MadrassaErp.headerHeight,
      color: c.surfaceSunken,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      child: Row(children: [
        SizedBox(width: 32, child: Text('#', style: h())),
        const SizedBox(width: 32 + Gsp.sp3),
        Expanded(flex: 4, child: Text(context.l.studentName, style: h())),
        SizedBox(width: 80, child: Text(context.l.rollNumber, style: h(), maxLines: 1, overflow: TextOverflow.ellipsis)),
        Expanded(flex: 4, child: Text(_timeframeCaption(), style: h(), maxLines: 1, overflow: TextOverflow.ellipsis)),
        SizedBox(width: 110, child: Text(urdu ? 'لائنیں' : 'Lines', style: h(), textAlign: TextAlign.end)),
        SizedBox(width: 100, child: Text(urdu ? 'حالت' : 'Status', style: h(), textAlign: TextAlign.end)),
      ]),
    );
  }

  Widget _tableRow(int i, Map<String, dynamic> std, Color tone, String band, double scale) {
    final c = context.comfort;
    final progress = std['calculatedProgress'] as int;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3),
      decoration: BoxDecoration(
        color: i.isOdd ? Color.alphaBlend(c.surfaceSunken.withValues(alpha: 0.5), c.surface) : c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(children: [
        SizedBox(width: 32, child: Text('${i + 1}', style: GText.caption(c.textMuted))),
        _madrassaPhoto(context, std),
        const SizedBox(width: Gsp.sp3),
        Expanded(flex: 4, child: MadrassaUrduAwareText(std['name']?.toString() ?? '', color: c.textPrimary, size: 13.5)),
        SizedBox(width: 80, child: Text('${std['rollNumber'] ?? '—'}', style: GText.body2(c.textSecondary))),
        Expanded(
          flex: 4,
          child: Padding(padding: const EdgeInsetsDirectional.only(end: Gsp.sp4), child: _bar(progress, scale, tone)),
        ),
        SizedBox(
          width: 110,
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Text(
              _linesText(progress),
              style: GText.body2Bold(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()], fontFamilyFallback: const ['Noori']),
            ),
          ),
        ),
        SizedBox(width: 100, child: Align(alignment: AlignmentDirectional.centerEnd, child: _pill(band, tone))),
      ]),
    );
  }

  Widget _phoneRow(Map<String, dynamic> std, Color tone, double scale) {
    final c = context.comfort;
    final progress = std['calculatedProgress'] as int;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: 7),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(children: [
        _madrassaPhoto(context, std),
        const SizedBox(width: Gsp.sp2 + 2),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            MadrassaUrduAwareText(std['name']?.toString() ?? '', color: c.textPrimary, size: 13.5),
            const SizedBox(height: 3),
            Row(children: [
              Text('${context.isUrdu ? 'رول' : 'Roll'} ${std['rollNumber'] ?? '—'}',
                  style: GText.caption(c.textMuted).copyWith(fontFamilyFallback: const ['Noori'])),
              const SizedBox(width: Gsp.sp2),
              Expanded(child: _bar(progress, scale, tone)),
            ]),
          ]),
        ),
        const SizedBox(width: Gsp.sp2),
        _pill(_linesText(progress), tone),
      ]),
    );
  }
}

/// Student photo (base64 or URL) as a circle; no photo → first letter, or a
/// person icon for Urdu names (adapted from the Daily Log avatar, display only).
Widget _madrassaPhoto(BuildContext context, Map<String, dynamic> s, {double size = 32}) {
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
