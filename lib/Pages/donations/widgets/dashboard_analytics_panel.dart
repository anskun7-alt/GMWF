// lib/pages/donations/widgets/dashboard_analytics_panel.dart
//
// "Intelligence Dashboard" dialog (Analytics Summary of the donations ledger).
// Restyled 2026-12-02 to the Office ERP look: dialog shell of
// office/offboard_dialog.dart (header with icon and close, scrolling body),
// a slim OfficeErpStatStrip instead of the big KPI cards, bordered
// OfficeErpCard sections, charts in theme colours. All figures, trend rules,
// forecasts and donor rankings are computed exactly as before.
// Colours come from context.comfort only.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' hide AppToast;
import 'package:intl/intl.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:gmwf/widgets/erp/office_erp.dart';
import '../../../models/donation_models.dart';
import '../donations_shared.dart';

enum TrendPeriod { day, week, month, year }
enum DonorSort { contribution, oldest }

TextStyle _tabular(TextStyle s) => s.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

class AnalyticsInsightsDialog extends StatefulWidget {
  final List<DonationRecord> currentDonations;
  final String branchName;
  final UserRole role;

  const AnalyticsInsightsDialog({
    super.key,
    required this.currentDonations,
    required this.branchName,
    required this.role,
  });

  @override
  State<AnalyticsInsightsDialog> createState() => _AnalyticsInsightsDialogState();
}

class _AnalyticsInsightsDialogState extends State<AnalyticsInsightsDialog> {
  TrendPeriod _selectedPeriod = TrendPeriod.month;
  DonorSort _donorSort = DonorSort.contribution;
  String? _selectedTrendKey;

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (widget.currentDonations.isEmpty) {
      return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _DialogHeader(branchName: widget.branchName, title: 'No Data'),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text('There are no donations to analyze in the current selection.', style: GText.body2(c.textSecondary)),
            ),
            _DialogFooter(child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))),
          ]),
        ),
      );
    }

    // ── Calculate reference date from the latest donation in dataset ──────────
    DateTime refDate = DateTime.now();
    DateTime? latestDate;
    for (var d in widget.currentDonations) {
      final date = DateTime.tryParse(d.date);
      if (date != null) {
        if (latestDate == null || date.isAfter(latestDate)) {
          latestDate = date;
        }
      }
    }
    if (latestDate != null) {
      refDate = latestDate;
    }

    // ── Calculations ──────────────────────────────────────────────────────────
    double totalAmt = 0;
    double totalCash = 0;
    double totalGoods = 0;
    int totalCount = widget.currentDonations.length;
    final Map<String, double> catTotals = {};
    final Map<String, double> subCatTotals = {};
    final Map<String, double> natureTotals = {}; // By DonationSubtype
    final Map<String, double> branchTotals = {};
    final Map<String, double> trendTotals = {};
    // Category breakdown per trend key: key -> { categoryId -> amount }
    final Map<String, Map<String, double>> trendCatBreakdown = {};

    // Donor Ranking data
    final Map<String, ({
      String name,
      String phone,
      double total,
      double cashTotal,
      double goodsTotal,
      DateTime firstSeen,
      int count
    })> donorStats = {};

    // ── Pre-populate Trends with zeros based on reference date ────────────────
    switch (_selectedPeriod) {
      case TrendPeriod.day:
        for (int i = 1; i <= 7; i++) {
          trendTotals[i.toString()] = 0;
        }
        break;
      case TrendPeriod.week:
        final daysInMonth = DateTime(refDate.year, refDate.month + 1, 0).day;
        for (int i = 1; i <= daysInMonth; i++) {
          trendTotals[i.toString().padLeft(2, '0')] = 0;
        }
        break;
      case TrendPeriod.month:
        for (int i = 1; i <= 12; i++) {
          trendTotals[i.toString().padLeft(2, '0')] = 0;
        }
        break;
      case TrendPeriod.year:
        final centerYear = refDate.year;
        for (int i = centerYear - 4; i <= centerYear; i++) {
          trendTotals[i.toString()] = 0;
        }
        break;
    }

    for (var d in widget.currentDonations) {
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      totalAmt += amt;
      final isGoods = d.isGoods;
      if (isGoods) {
        totalGoods += d.probableAmount ?? 0.0;
      } else {
        totalCash += d.amount;
      }
      catTotals[d.categoryId] = (catTotals[d.categoryId] ?? 0) + amt;

      // Donor grouping
      final date = DateTime.tryParse(d.date) ?? DateTime.now();
      final donorId = d.donorId.isEmpty ? 'anon_${d.donorName}_${d.phone}' : d.donorId;
      final existing = donorStats[donorId] ?? (
        name: d.donorName,
        phone: d.phone,
        total: 0.0,
        cashTotal: 0.0,
        goodsTotal: 0.0,
        firstSeen: date,
        count: 0
      );

      donorStats[donorId] = (
        name: existing.name,
        phone: existing.phone,
        total: existing.total + amt,
        cashTotal: existing.cashTotal + (isGoods ? 0.0 : amt),
        goodsTotal: existing.goodsTotal + (isGoods ? amt : 0.0),
        firstSeen: date.isBefore(existing.firstSeen) ? date : existing.firstSeen,
        count: existing.count + 1,
      );

      // Target Program Distribution
      if (d.categoryId == DonationCategory.gmwf.name && d.gmwfSubCategoryId != null) {
        subCatTotals[d.gmwfSubCategoryId!] = (subCatTotals[d.gmwfSubCategoryId!] ?? 0) + amt;
      } else if (d.categoryId == DonationCategory.jamia.name && d.subtypeId != null) {
        if (d.subtypeId == DonationSubtype.construction.name || d.subtypeId == DonationSubtype.maintenance.name) {
          subCatTotals['jamia_${d.subtypeId}'] = (subCatTotals['jamia_${d.subtypeId}'] ?? 0) + amt;
        }
      }

      // Nature of Donation
      if (d.subtypeId != null) natureTotals[d.subtypeId!] = (natureTotals[d.subtypeId!] ?? 0) + amt;
      branchTotals[d.branchName] = (branchTotals[d.branchName] ?? 0) + amt;

      // Trend grouping with correct date range checks
      bool includeInTrend = false;
      String? groupKey;
      switch (_selectedPeriod) {
        case TrendPeriod.day:
          final startOfWeek = refDate.subtract(Duration(days: refDate.weekday - 1));
          final startOfWeekDate = DateTime(startOfWeek.year, startOfWeek.month, startOfWeek.day);
          final dateOnly = DateTime(date.year, date.month, date.day);
          final diffDays = dateOnly.difference(startOfWeekDate).inDays;
          if (diffDays >= 0 && diffDays < 7) {
            includeInTrend = true;
            groupKey = date.weekday.toString();
          }
          break;
        case TrendPeriod.week:
          if (date.year == refDate.year && date.month == refDate.month) {
            includeInTrend = true;
            groupKey = date.day.toString().padLeft(2, '0');
          }
          break;
        case TrendPeriod.month:
          if (date.year == refDate.year) {
            includeInTrend = true;
            groupKey = date.month.toString().padLeft(2, '0');
          }
          break;
        case TrendPeriod.year:
          includeInTrend = true;
          groupKey = date.year.toString();
          break;
      }
      if (includeInTrend && groupKey != null) {
        if (trendTotals.containsKey(groupKey)) {
          trendTotals[groupKey] = (trendTotals[groupKey] ?? 0) + amt;
        }
        // Track category breakdown per trend key
        trendCatBreakdown.putIfAbsent(groupKey, () => {});
        trendCatBreakdown[groupKey]![d.categoryId] = (trendCatBreakdown[groupKey]![d.categoryId] ?? 0) + amt;
      }
    }

    final avgDonation = totalCount > 0 ? totalAmt / totalCount : 0.0;
    final sortedTrends = trendTotals.entries.toList()..sort((a, b) => a.key.compareTo(b.key));

    // Sort Donors
    final sortedDonors = donorStats.entries.toList();
    if (_donorSort == DonorSort.contribution) {
      sortedDonors.sort((a, b) => b.value.total.compareTo(a.value.total));
    } else {
      sortedDonors.sort((a, b) => a.value.firstSeen.compareTo(b.value.firstSeen));
    }

    final isMobile = GBreakpoint.isCompact(context);
    final fmt = NumberFormat('#,###');

    final kpis = OfficeErpStatStrip([
      OfficeErpStat(
        label: 'Total Revenue',
        value: 'PKR ${fmt.format(totalAmt)}',
        caption: 'Cash: PKR ${fmt.format(totalCash)} | Goods: PKR ${fmt.format(totalGoods)}',
        icon: Icons.payments_rounded,
      ),
      OfficeErpStat(label: 'Total Receipts', value: totalCount.toString(), icon: Icons.receipt_long_rounded, color: c.textSecondary),
      OfficeErpStat(label: 'Average Value', value: 'PKR ${fmt.format(avgDonation)}', icon: Icons.analytics_rounded, color: c.textSecondary),
    ]);

    final allocation = _ChartSection(
      title: 'Allocation Breakdown',
      subtitle: 'Comprehensive program distribution',
      child: _CombinedDonutChart(catTotals: catTotals, subCatTotals: subCatTotals, natureTotals: natureTotals),
    );

    final trends = GestureDetector(
      onTap: () {
        if (_selectedTrendKey != null) {
          setState(() => _selectedTrendKey = null);
        }
      },
      behavior: HitTestBehavior.translucent,
      child: _ChartSection(
        title: 'Contribution Trends',
        subtitle: _selectedPeriod == TrendPeriod.day
            ? 'Active week — Mon to Sun'
            : _selectedPeriod == TrendPeriod.week
                ? 'Active month — ${DateFormat('MMMM yyyy').format(refDate)}'
                : _selectedPeriod == TrendPeriod.month
                    ? 'Active year — ${refDate.year}'
                    : 'All time record',
        trailing: Wrap(
          spacing: Gsp.sp1,
          children: [
            for (final p in TrendPeriod.values)
              _FilterTab(
                label: p.name.toUpperCase(),
                isActive: _selectedPeriod == p,
                onTap: () => setState(() {
                  _selectedPeriod = p;
                  _selectedTrendKey = null;
                }),
              ),
          ],
        ),
        child: Column(
          children: [
            _TrendLineChart(
              sortedTrends: sortedTrends,
              period: _selectedPeriod,
              referenceDate: refDate,
              selectedKey: _selectedTrendKey,
              onPointSelected: (key) {
                setState(() {
                  _selectedTrendKey = _selectedTrendKey == key ? null : key;
                });
              },
            ),
            if (_selectedTrendKey != null && trendTotals.containsKey(_selectedTrendKey)) ...[
              const SizedBox(height: Gsp.sp4),
              _TrendSelectionSummary(
                selectedKey: _selectedTrendKey!,
                period: _selectedPeriod,
                selectedTotal: trendTotals[_selectedTrendKey!] ?? 0,
                catBreakdown: trendCatBreakdown[_selectedTrendKey!] ?? {},
                allTrendTotals: trendTotals,
                referenceDate: refDate,
              ),
            ],
          ],
        ),
      ),
    );

    final donors = _ChartSection(
      title: 'Top Donors',
      subtitle: 'Largest contributors to the cause',
      trailing: Wrap(
        spacing: Gsp.sp1,
        children: [
          _FilterTab(
            label: 'MOST',
            isActive: _donorSort == DonorSort.contribution,
            onTap: () => setState(() => _donorSort = DonorSort.contribution),
          ),
          _FilterTab(
            label: 'OLDEST',
            isActive: _donorSort == DonorSort.oldest,
            onTap: () => setState(() => _donorSort = DonorSort.oldest),
          ),
        ],
      ),
      child: _DonorRankingList(sortedDonors: sortedDonors),
    );

    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: EdgeInsets.symmetric(horizontal: isMobile ? 12 : 24, vertical: isMobile ? 16 : 32),
      child: SizedBox(
        width: 1100,
        height: MediaQuery.of(context).size.height * 0.94,
        child: Column(
          children: [
            _DialogHeader(branchName: widget.branchName),
            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(isMobile ? Gsp.sp4 : Gsp.sp5),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    kpis,
                    const SizedBox(height: Gsp.sp4),
                    _InsightsPanel(
                      totalAmt: totalAmt,
                      totalCash: totalCash,
                      totalGoods: totalGoods,
                      avgDonation: avgDonation,
                      catTotals: catTotals,
                      donations: widget.currentDonations,
                    ),
                    const SizedBox(height: Gsp.sp4),
                    if (isMobile)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [allocation, const SizedBox(height: Gsp.sp4), trends],
                      )
                    else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 4, child: allocation),
                          const SizedBox(width: Gsp.sp4),
                          Expanded(
                            flex: 6,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [trends, const SizedBox(height: Gsp.sp4), donors],
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DialogHeader extends StatelessWidget {
  final String branchName;
  final String title;
  const _DialogHeader({required this.branchName, this.title = 'Intelligence Dashboard'});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 14),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.brandSoft, borderRadius: BorderRadius.circular(8)),
            child: Icon(Icons.insights_rounded, color: c.brand, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, overflow: TextOverflow.ellipsis, style: GText.h3(c.textPrimary)),
                const SizedBox(height: 2),
                Text(branchName.toUpperCase(), overflow: TextOverflow.ellipsis, style: GText.caption(c.textSecondary)),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            tooltip: 'Close',
            icon: Icon(Icons.close_rounded, color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _DialogFooter extends StatelessWidget {
  final Widget child;
  const _DialogFooter({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: context.comfort.border))),
      child: Align(alignment: AlignmentDirectional.centerEnd, child: child),
    );
  }
}

class _ChartSection extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget child;
  final Widget? trailing;
  const _ChartSection({required this.title, required this.subtitle, required this.child, this.trailing});

  @override
  Widget build(BuildContext context) {
    return OfficeErpCard(
      expand: false,
      title: title,
      subtitle: subtitle,
      actions: [?trailing],
      padding: const EdgeInsets.all(Gsp.sp4),
      child: child,
    );
  }
}

class _CombinedDonutChart extends StatelessWidget {
  final Map<String, double> catTotals;
  final Map<String, double> subCatTotals;
  final Map<String, double> natureTotals;

  const _CombinedDonutChart({required this.catTotals, required this.subCatTotals, required this.natureTotals});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final total = catTotals.values.fold(0.0, (sum, v) => sum + v);
    if (total == 0) return Center(child: Text('No data for allocation', style: GText.body2(c.textMuted)));

    final List<PieChartSectionData> sections = [];
    for (var entry in catTotals.entries) {
      final cat = DonationCategory.values.firstWhere((c) => c.name == entry.key, orElse: () => DonationCategory.all);
      final percent = (entry.value / total) * 100;
      final tone = cat.toneOf(context);
      sections.add(PieChartSectionData(
        color: tone,
        value: entry.value,
        title: '${percent.toStringAsFixed(0)}%',
        radius: 60,
        titleStyle: GText.caption(GColor.onAccent(tone)).copyWith(fontWeight: FontWeight.w700),
      ));
    }

    Widget heading(String t) => Padding(
          padding: const EdgeInsets.only(bottom: Gsp.sp2),
          child: Text(t, style: GText.overline(c.textMuted)),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 200,
          child: PieChart(PieChartData(sections: sections, centerSpaceRadius: 45, sectionsSpace: 3)),
        ),
        const SizedBox(height: Gsp.sp4),
        heading('MAJOR CATEGORIES'),
        ...catTotals.entries.map((e) {
          final cat = DonationCategory.values.firstWhere((c) => c.name == e.key, orElse: () => DonationCategory.all);
          return _LegendRow(label: cat.label, amount: e.value, color: cat.toneOf(context));
        }),
        if (subCatTotals.isNotEmpty) ...[
          Divider(height: Gsp.sp5, color: c.border),
          heading('DETAILED PROGRAM BREAKDOWN'),
          ...subCatTotals.entries.map((e) {
            final String label;
            final Color color;
            if (e.key.startsWith('jamia_')) {
              final subId = e.key.replaceFirst('jamia_', '');
              final sub = DonationSubtype.values.firstWhere((s) => s.name == subId, orElse: () => DonationSubtype.general);
              label = 'Jamia: ${sub.label}';
              color = sub.toneOf(context);
            } else {
              final sub = GmwfSubCategory.values.firstWhere((s) => s.name == e.key, orElse: () => GmwfSubCategory.general);
              label = sub.label;
              color = sub.toneOf(context);
            }
            return _LegendRow(label: label, amount: e.value, color: color, isSmall: true);
          }),
        ],
        if (natureTotals.isNotEmpty) ...[
          Divider(height: Gsp.sp5, color: c.border),
          heading('NATURE OF CONTRIBUTIONS'),
          ...(natureTotals.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).map((e) {
            final sub = DonationSubtype.values.firstWhere((s) => s.name == e.key, orElse: () => DonationSubtype.general);
            return _LegendRow(label: sub.label, amount: e.value, color: sub.toneOf(context), isSmall: true);
          }),
        ],
      ],
    );
  }
}

class _LegendRow extends StatelessWidget {
  final String label;
  final double amount;
  final Color color;
  final bool isSmall;

  const _LegendRow({required this.label, required this.amount, required this.color, this.isSmall = false});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Padding(
      padding: EdgeInsets.only(bottom: isSmall ? 6 : 8),
      child: Row(
        children: [
          Container(width: isSmall ? 8 : 10, height: isSmall ? 8 : 10, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Text(label, style: isSmall ? GText.caption(c.textSecondary) : GText.body2Bold(c.textPrimary)),
          ),
          Text('PKR ${NumberFormat('#,###').format(amount)}', style: _tabular(GText.label(c.textPrimary))),
        ],
      ),
    );
  }
}

class _TrendLineChart extends StatelessWidget {
  final List<MapEntry<String, double>> sortedTrends;
  final TrendPeriod period;
  final DateTime referenceDate;
  final String? selectedKey;
  final ValueChanged<String>? onPointSelected;

  const _TrendLineChart({
    required this.sortedTrends,
    required this.period,
    required this.referenceDate,
    this.selectedKey,
    this.onPointSelected,
  });

  int? get _selectedIndex {
    if (selectedKey == null) return null;
    for (int i = 0; i < sortedTrends.length; i++) {
      if (sortedTrends[i].key == selectedKey) return i;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (sortedTrends.isEmpty) {
      return SizedBox(height: 200, child: Center(child: Text('No trend data', style: GText.body2(c.textMuted))));
    }

    final selIdx = _selectedIndex;
    final line = c.brand;

    return SizedBox(
      height: 200,
      child: LineChart(
        LineChartData(
          lineTouchData: LineTouchData(
            touchCallback: (event, response) {
              if (event is FlTapUpEvent && response?.lineBarSpots != null && response!.lineBarSpots!.isNotEmpty) {
                final idx = response.lineBarSpots!.first.spotIndex;
                if (idx >= 0 && idx < sortedTrends.length) {
                  onPointSelected?.call(sortedTrends[idx].key);
                }
              }
            },
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (spot) => c.surfaceRaised,
              tooltipBorder: BorderSide(color: c.border),
              getTooltipItems: (List<LineBarSpot> touchedSpots) {
                return touchedSpots.map((spot) {
                  return LineTooltipItem(
                    'PKR ${NumberFormat('#,###').format(spot.y)}',
                    GText.label(c.textPrimary),
                  );
                }).toList();
              },
            ),
          ),
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            getDrawingHorizontalLine: (_) => FlLine(color: c.border, strokeWidth: 1),
          ),
          titlesData: FlTitlesData(
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 40,
                getTitlesWidget: (val, meta) => Text(
                  val >= 1000 ? '${(val / 1000).toStringAsFixed(0)}K' : val.toStringAsFixed(0),
                  style: GText.caption(c.textMuted),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                interval: period == TrendPeriod.week ? 3 : 1,
                getTitlesWidget: (val, meta) {
                  final idx = val.toInt();
                  if (idx < 0 || idx >= sortedTrends.length) return const SizedBox.shrink();

                  final key = sortedTrends[idx].key;
                  String label = key;

                  switch (period) {
                    case TrendPeriod.day:
                      final days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
                      final dIdx = int.tryParse(key) ?? 1;
                      label = days[(dIdx - 1) % 7];
                      break;
                    case TrendPeriod.week:
                      label = '${DateFormat('MMM').format(referenceDate)} ${int.tryParse(key) ?? key}';
                      break;
                    case TrendPeriod.month:
                      final months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
                      final mIdx = int.tryParse(key) ?? 1;
                      label = months[(mIdx - 1) % 12];
                      break;
                    case TrendPeriod.year:
                      label = key;
                      break;
                  }

                  final isSelected = selIdx == idx;
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      label,
                      style: GText.caption(isSelected ? line : c.textMuted)
                          .copyWith(fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500),
                    ),
                  );
                },
              ),
            ),
          ),
          borderData: FlBorderData(show: false),
          lineBarsData: [
            LineChartBarData(
              spots: sortedTrends.asMap().entries.map((e) => FlSpot(e.key.toDouble(), e.value.value)).toList(),
              isCurved: true,
              color: line,
              barWidth: 3,
              isStrokeCapRound: true,
              dotData: FlDotData(
                show: true,
                getDotPainter: (spot, percent, barData, index) {
                  final isSelected = selIdx == index;
                  return FlDotCirclePainter(
                    radius: isSelected ? 6 : 3.5,
                    color: isSelected ? line : c.surface,
                    strokeWidth: 2,
                    strokeColor: isSelected ? c.textPrimary : line,
                  );
                },
              ),
              belowBarData: BarAreaData(
                show: true,
                gradient: LinearGradient(
                  colors: [line.withValues(alpha: 0.18), line.withValues(alpha: 0.0)],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
            ),
          ],
          extraLinesData: selIdx != null
              ? ExtraLinesData(verticalLines: [
                  VerticalLine(
                    x: selIdx.toDouble(),
                    color: line.withValues(alpha: 0.35),
                    strokeWidth: 1,
                    dashArray: [4, 4],
                  ),
                ])
              : const ExtraLinesData(),
        ),
      ),
    );
  }
}

class _TrendSelectionSummary extends StatelessWidget {
  final String selectedKey;
  final TrendPeriod period;
  final double selectedTotal;
  final Map<String, double> catBreakdown;
  final Map<String, double> allTrendTotals;
  final DateTime referenceDate;

  const _TrendSelectionSummary({
    required this.selectedKey,
    required this.period,
    required this.selectedTotal,
    required this.catBreakdown,
    required this.allTrendTotals,
    required this.referenceDate,
  });

  String get _periodLabel {
    switch (period) {
      case TrendPeriod.day:
        final days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
        final idx = int.tryParse(selectedKey) ?? 1;
        return days[(idx - 1) % 7];
      case TrendPeriod.week:
        return '${DateFormat('MMMM').format(referenceDate)} ${int.tryParse(selectedKey) ?? selectedKey}';
      case TrendPeriod.month:
        final months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
        final idx = int.tryParse(selectedKey) ?? 1;
        return '${months[(idx - 1) % 12]} ${referenceDate.year}';
      case TrendPeriod.year:
        return 'Year $selectedKey';
    }
  }

  String? get _previousKey {
    final keys = allTrendTotals.keys.toList()..sort();
    final idx = keys.indexOf(selectedKey);
    if (idx > 0) return keys[idx - 1];
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final prevKey = _previousKey;
    final prevTotal = prevKey != null ? (allTrendTotals[prevKey] ?? 0) : 0.0;
    final diff = selectedTotal - prevTotal;
    final diffPercent = prevTotal > 0 ? (diff / prevTotal) * 100 : 0.0;
    final isUp = diff >= 0;
    final trendTone = isUp ? c.success : c.danger;

    final sortedCats = catBreakdown.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final allTotal = allTrendTotals.values.fold(0.0, (sum, v) => sum + v);

    return Container(
      padding: const EdgeInsets.all(Gsp.sp4),
      decoration: BoxDecoration(
        color: c.surfaceSunken,
        borderRadius: OfficeErp.radius,
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.calendar_today_rounded, color: c.textSecondary, size: 16),
              const SizedBox(width: Gsp.sp3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_periodLabel, style: GText.body2Bold(c.textPrimary)),
                    Text('PKR ${NumberFormat('#,###').format(selectedTotal)}', style: _tabular(GText.caption(c.textSecondary))),
                  ],
                ),
              ),
              if (prevKey != null)
                OfficeErpChip(
                  '${isUp ? '+' : ''}${diffPercent.toStringAsFixed(1)}%',
                  color: trendTone,
                  icon: isUp ? GIcons.trendUp : GIcons.trendDown,
                ),
            ],
          ),
          if (prevKey != null) ...[
            const SizedBox(height: Gsp.sp2),
            Text(
              '${isUp ? '+' : ''}PKR ${NumberFormat('#,###').format(diff)} vs previous',
              style: GText.caption(c.textMuted),
            ),
          ],
          if (sortedCats.isNotEmpty) ...[
            const SizedBox(height: Gsp.sp3),
            Text('CATEGORY BREAKDOWN', style: GText.overline(c.textMuted)),
            const SizedBox(height: Gsp.sp2),
            ...sortedCats.map((e) {
              final cat = DonationCategory.values.firstWhere((c) => c.name == e.key, orElse: () => DonationCategory.all);
              final percent = selectedTotal > 0 ? (e.value / selectedTotal) * 100 : 0.0;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  children: [
                    Container(width: 8, height: 8, decoration: BoxDecoration(color: cat.toneOf(context), shape: BoxShape.circle)),
                    const SizedBox(width: Gsp.sp2),
                    Expanded(child: Text(cat.label, style: GText.caption(c.textSecondary))),
                    Text('PKR ${NumberFormat('#,###').format(e.value)}', style: _tabular(GText.label(c.textPrimary))),
                    SizedBox(
                      width: 42,
                      child: Text('${percent.toStringAsFixed(0)}%', textAlign: TextAlign.end, style: GText.caption(c.textMuted)),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (allTotal > 0) ...[
            const SizedBox(height: Gsp.sp2),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: selectedTotal / allTotal,
                minHeight: 4,
                backgroundColor: c.border,
                valueColor: AlwaysStoppedAnimation<Color>(c.brand),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${(selectedTotal / allTotal * 100).toStringAsFixed(1)}% of total period contributions',
              style: GText.caption(c.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _InsightsPanel extends StatelessWidget {
  final double totalAmt;
  final double totalCash;
  final double totalGoods;
  final double avgDonation;
  final Map<String, double> catTotals;
  final List<DonationRecord> donations;

  const _InsightsPanel({
    required this.totalAmt,
    required this.totalCash,
    required this.totalGoods,
    required this.avgDonation,
    required this.catTotals,
    required this.donations,
  });

  @override
  Widget build(BuildContext context) {
    String topCatName = 'N/A';
    if (catTotals.isNotEmpty) {
      final sorted = catTotals.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      topCatName = DonationCategory.values.firstWhere((c) => c.name == sorted.first.key, orElse: () => DonationCategory.all).label;
    }

    // ── Group donations by calendar year ─────────────────────────────────────
    final Map<int, double> yearlyTotals = {};
    for (var d in donations) {
      final date = DateTime.tryParse(d.date) ?? DateTime.now();
      final amt = d.amount > 0 ? d.amount : (d.probableAmount ?? 0.0);
      yearlyTotals[date.year] = (yearlyTotals[date.year] ?? 0.0) + amt;
    }

    final sortedYears = yearlyTotals.keys.toList()..sort();

    // ── Build historical insights ────────────────────────────────────────────
    final List<String> historicalPoints = [];
    for (var year in sortedYears) {
      historicalPoints.add('$year: PKR ${NumberFormat('#,###').format(yearlyTotals[year]!)}');
    }
    final historyText = historicalPoints.isNotEmpty
        ? 'Historical Collections: ${historicalPoints.join(' | ')}'
        : 'No historical collections recorded.';

    // ── Estimate next year collections (YoY Growth Forecasting) ──────────────
    String forecastText = '';
    final nextYear = DateTime.now().year + 1;
    if (sortedYears.length >= 2) {
      final List<double> growthRates = [];
      for (int i = 0; i < sortedYears.length - 1; i++) {
        final prevVal = yearlyTotals[sortedYears[i]] ?? 0.0;
        final newVal = yearlyTotals[sortedYears[i + 1]] ?? 0.0;
        if (prevVal > 0) {
          growthRates.add((newVal - prevVal) / prevVal);
        }
      }
      final double avgGrowth = growthRates.isNotEmpty
          ? growthRates.reduce((a, b) => a + b) / growthRates.length
          : 0.05; // 5% default growth rate

      final currentYear = DateTime.now().year;
      final currentYearTotal = yearlyTotals[currentYear] ?? (yearlyTotals[sortedYears.last] ?? 0.0);
      final nextYearEst = currentYearTotal * (1 + avgGrowth);
      final pctString = (avgGrowth * 100).toStringAsFixed(1);
      final sign = avgGrowth >= 0 ? '+' : '';
      forecastText = 'Estimated collection for year $nextYear: PKR ${NumberFormat('#,###').format(nextYearEst)} ($sign$pctString% projected trend).';
    } else {
      final currentYear = DateTime.now().year;
      final currentYearTotal = yearlyTotals[currentYear] ?? 0.0;
      final nextYearEst = currentYearTotal > 0 ? currentYearTotal * 1.05 : avgDonation * 50;
      forecastText = 'Estimated collection for year $nextYear: PKR ${NumberFormat('#,###').format(nextYearEst)} (estimated with baseline 5% growth).';
    }

    return _ChartSection(
      title: 'Smart Insights',
      subtitle: 'Read from the donations in the current selection',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _InsightItem(icon: Icons.trending_up_rounded, text: 'The highest contribution comes from $topCatName.'),
          _InsightItem(icon: Icons.lightbulb_outline_rounded, text: 'Average contribution per receipt is PKR ${NumberFormat('#,###').format(avgDonation)}.'),
          _InsightItem(icon: Icons.verified_user_rounded, text: 'Total consolidated revenue reached PKR ${NumberFormat('#,###').format(totalAmt)}.'),
          _InsightItem(
            icon: Icons.payments_rounded,
            text: 'Consolidated breakdown: PKR ${NumberFormat('#,###').format(totalCash)} in cash contributions and PKR ${NumberFormat('#,###').format(totalGoods)} in goods/ajnas estimated value.',
          ),
          _InsightItem(icon: Icons.history_rounded, text: historyText),
          _InsightItem(icon: Icons.online_prediction_rounded, text: forecastText, last: true),
        ],
      ),
    );
  }
}

class _InsightItem extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool last;

  const _InsightItem({required this.icon, required this.text, this.last = false});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : Gsp.sp2 + 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: c.textMuted, size: 18),
          const SizedBox(width: Gsp.sp3),
          Expanded(child: Text(text, style: GText.body2(c.textPrimary))),
        ],
      ),
    );
  }
}

class _DonorRankingList extends StatelessWidget {
  final List<MapEntry<String, ({String name, String phone, double total, double cashTotal, double goodsTotal, DateTime firstSeen, int count})>> sortedDonors;
  const _DonorRankingList({required this.sortedDonors});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    if (sortedDonors.isEmpty) return Text('No donor data', style: GText.body2(c.textMuted));

    final top = sortedDonors.take(5).toList();
    return Container(
      decoration: BoxDecoration(borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Column(
        children: [
          for (final (i, e) in top.indexed)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: Gsp.sp3, vertical: Gsp.sp2),
              decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: c.border))),
              child: Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(color: c.surfaceSunken, shape: BoxShape.circle),
                    child: Icon(Icons.person_rounded, color: c.textSecondary, size: 16),
                  ),
                  const SizedBox(width: Gsp.sp3),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.value.name.isEmpty ? 'Walk-in Donor' : e.value.name.toUpperCase(),
                            style: GText.body2Bold(c.textPrimary), overflow: TextOverflow.ellipsis),
                        Text('${e.value.count} donations · Joined ${DateFormat('MMM yyyy').format(e.value.firstSeen)}',
                            style: GText.caption(c.textMuted)),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('PKR ${NumberFormat('#,###').format(e.value.total)}', style: _tabular(GText.body2Bold(c.textPrimary))),
                      Text(
                        'Cash: PKR ${NumberFormat('#,###').format(e.value.cashTotal)} · Goods: PKR ${NumberFormat('#,###').format(e.value.goodsTotal)}',
                        style: GText.caption(c.textMuted).copyWith(fontSize: 10),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _FilterTab extends StatelessWidget {
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  const _FilterTab({required this.label, required this.isActive, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Material(
      color: isActive ? c.brandSoft : Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6), side: BorderSide(color: isActive ? c.brand : c.border)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Text(label, style: GText.caption(isActive ? c.brand : c.textSecondary).copyWith(fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }
}
