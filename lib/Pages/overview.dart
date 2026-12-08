// lib/pages/overview.dart
// Unified sidebar-less dashboard for executive roles.
//
// ERP look (2026-12-02): slim header, underlined tabs, one stat strip per tab,
// bordered cards. Colours come from the user's theme (context.comfort) only.
// Every figure is read from the same functions as before (fetch/stream
// BranchStats, DonationsLocalStorage); only the layout changed.

import 'package:flutter/material.dart';
import 'package:gmwf_ui/gmwf_ui.dart' show GIcons;
import 'package:collection/collection.dart';
import 'package:intl/intl.dart';
import '../theme/role_theme_provider.dart';
import '../theme/app_theme.dart';
import '../widgets/dashboard_widgets.dart';
import '../widgets/scroll_reveal.dart';
import '../widgets/erp/office_erp.dart';
import '../design/design_system.dart';
import 'branches.dart';
import 'donations/donations_shared.dart' as don;
import 'donations/global_audit_trail.dart';
import '../services/donations_local_storage.dart';
import '../services/local_storage_service.dart';
import '../utils/branch_labels.dart';

class OverviewScreen extends StatefulWidget {
  final String username;
  final bool isEmbedded;
  final String? initialBranchId;
  const OverviewScreen({
    super.key,
    this.username = 'User',
    this.isEmbedded = false,
    this.initialBranchId,
  });

  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _fadeCtrl;
  late Animation<double> _fadeAnim;
  String _activeTab = 'overall';
  int _refreshKey = 0; // incremented to force FutureBuilder re-fetch after cache clear
  bool _isRefreshing = false;
  final _kpiStatsFuture = DashStatsFuture<BranchStats>();

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
        duration: const Duration(milliseconds: 600), vsync: this);
    _fadeAnim = CurvedAnimation(parent: _fadeCtrl, curve: Curves.easeOut);
    _fadeCtrl.forward();

    // If an initial branch ID is provided (e.g., for Branch Managers/Supervisors),
    // we default the dashboard filter to that branch.
    if (widget.initialBranchId != null &&
        widget.initialBranchId != 'all' &&
        widget.initialBranchId != 'unknown') {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        dashboardController.setBranch(widget.initialBranchId!);
      });
    }
  }

  @override
  void dispose() {
    _fadeCtrl.dispose();
    super.dispose();
  }

  Future<void> _forceRefresh() async {
    if (_isRefreshing) return;
    setState(() => _isRefreshing = true);
    invalidateDashboardCache();
    await Future.delayed(const Duration(milliseconds: 50)); // let setState flush
    if (mounted) setState(() { _refreshKey++; _isRefreshing = false; });
  }

  Widget _buildTabSwitcher(bool showDonationsTab) {
    final tabs = [
      ('overall', 'Overall Metrics', Icons.grid_view_rounded),
      ('dispensary', 'Dispensary', Icons.local_pharmacy_rounded),
      ('tokens', 'Tokens / Food', Icons.restaurant_rounded),
      if (showDonationsTab) ('donations', 'Donations', Icons.volunteer_activism_rounded),
    ];
    final selected = tabs.indexWhere((e) => e.$1 == _activeTab);
    return OfficeErpTabs(
      labels: [for (final e in tabs) e.$2],
      icons: [for (final e in tabs) e.$3],
      selected: selected < 0 ? 0 : selected,
      onChanged: (i) => setState(() => _activeTab = tabs[i].$1),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = RoleThemeScope.dataOf(context);
    final role = RoleThemeScope.roleOf(context);
    final c = context.comfort;

    final showDonationsTab = role.name.toLowerCase().contains('chairman') ||
                             role.name.toLowerCase().contains('hq') ||
                             role.name.toLowerCase().contains('admin');

    final roleName = role.name.toLowerCase();
    final isBranchManager = roleName == 'branch manager' || roleName == 'branch_manager' || roleName.contains('branch manager');

    final content = ValueListenableBuilder<DashboardFilter>(
      valueListenable: dashboardController,
      builder: (context, filter, child) {
        final branches = LocalStorageService.getLocalBranchesList();
        final filteredBranches = (isBranchManager ||
                (widget.initialBranchId != null &&
                    widget.initialBranchId != 'all' &&
                    widget.initialBranchId != 'unknown'))
            ? (() {
                final targetB = widget.initialBranchId ?? filter.branchId;
                if (targetB.isNotEmpty && targetB != 'all') {
                  return branches.where((b) => b['id'] == targetB).toList();
                }
                return branches;
              })()
            : branches;

        return ColoredBox(
          color: c.background,
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(OfficeErp.pagePad),
              child: FadeTransition(
                opacity: _fadeAnim,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _OverviewHeader(
                      username: widget.username,
                      roleName: role.name.toUpperCase(),
                    ),
                    const SizedBox(height: Gsp.sp3),
                    GlobalFilterBar(controller: dashboardController, branches: branches),
                    const SizedBox(height: Gsp.sp3),
                    _buildTabSwitcher(showDonationsTab),
                    Divider(height: 1, color: c.border),
                    const SizedBox(height: Gsp.sp4),

                    if (_activeTab == 'overall') ...[
                      if (!isBranchManager) ...[
                        ExecutiveTopBranchFetcher(
                          t: t,
                          branches: filteredBranches,
                          onGoToBranch: (id) {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => Branches(
                                  initialBranchId: id,
                                  isManager: false,
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: Gsp.sp3),
                      ],
                      _buildKPIOverview(filteredBranches, filter),
                    ] else if (_activeTab == 'dispensary') ...[
                      _buildKPIOverview(filteredBranches, filter),
                    ] else if (_activeTab == 'tokens') ...[
                      _buildKPIOverview(filteredBranches, filter),
                    ] else if (_activeTab == 'donations' && showDonationsTab) ...[
                      _DonationIntelligenceSection(
                        t: t,
                        branches: filteredBranches,
                        filter: filter,
                      ),
                      const SizedBox(height: Gsp.sp3),
                      _buildKPIOverview(filteredBranches, filter),
                    ],

                    if (!isBranchManager) ...[
                      const SizedBox(height: Gsp.sp5),
                      DashSectionHeader(
                        title: _activeTab == 'overall'
                            ? 'Branch Performance Breakdown'
                            : _activeTab == 'dispensary'
                                ? 'Clinical Performance'
                                : _activeTab == 'tokens'
                                    ? 'Food Service Performance'
                                    : 'Donations Branch Breakdown',
                        subtitle: _activeTab == 'overall'
                            ? 'Detailed operational and financial metrics per branch'
                            : _activeTab == 'dispensary'
                                ? 'Branch-wise patient traffic and dispensary revenues'
                                : _activeTab == 'tokens'
                                    ? 'Dasterkhwaan meals issued vs served counts'
                                    : 'Masjid and general donations share by branch',
                      ),
                      const SizedBox(height: Gsp.sp2),
                      ScrollReveal(
                        delay: const Duration(milliseconds: 280),
                        child: BranchPerformanceTable(
                          t: t,
                          branches: filteredBranches,
                          selectedTab: _activeTab,
                          onGoToBranch: (id) {
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => Branches(
                                  initialBranchId: id,
                                  isManager: false,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: Gsp.sp5),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    if (widget.isEmbedded) return content;


    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: c.textSecondary),
        leading: Navigator.canPop(context)
            ? IconButton(
                icon: Icon(Icons.arrow_back_rounded, color: c.textSecondary, size: 22),
                onPressed: () => Navigator.maybePop(context),
              )
            : null,
        title: Row(children: [
          Image.asset('assets/logo/gmwf-1.webp', height: 26, width: 26),
          const SizedBox(width: 10),
          Text(
            role.name.toUpperCase(),
            style: GText.label(c.textPrimary).copyWith(fontWeight: FontWeight.w700, letterSpacing: 1.5),
          ),
        ]),
        actions: [
          // Refresh button: clears the 5-minute stats cache and re-fetches
          _isRefreshing
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: SizedBox(
                    width: 20, height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: c.brand),
                  ),
                )
              : IconButton(
                  icon: Icon(Icons.refresh_rounded, color: c.textSecondary, size: 22),
                  tooltip: 'Refresh dashboard',
                  onPressed: _forceRefresh,
                ),
        ],
        bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(height: 1, color: c.border)),
      ),
      body: content,
    );
  }

  Widget _buildKPIOverview(
      List<Map<String, dynamic>> branches, DashboardFilter filter) {
    final allIds = branches.map((b) => b['id'] as String).toList();
    final ids = (filter.branchId == 'all' || filter.branchId.isEmpty)
        ? allIds
        : allIds.where((id) => id == filter.branchId).toList();
    if (filter.timeRange == TimeRange.today && !filter.multiDayMedicineOnly && filter.patientType == null) {
      return StreamBuilder<BranchStats>(
        stream: streamAllBranchesStats(ids, filter: filter),
        builder: (context, snap) {
          if (!snap.hasData && snap.connectionState == ConnectionState.waiting) {
            return DashLoadingCard(t: RoleThemeScope.dataOf(context), height: 120);
          }
          final s = snap.data ?? const BranchStats();
          return _buildInnerKPI(context, s, branches.length);
        },
      );
    } else {
      // Use _refreshKey so tapping the refresh button forces a new Future despite cache.
      // Include filter.customRange bounds so switching between custom date ranges
      // (which share the same timeRange.name == 'custom') also triggers a refetch.
      final cKey = statsCacheKey(filter.branchId, filter);
      final cachedStats = statsCacheGet(cKey);
      // One load per filter / Refresh; a rebuild reuses it while its stats are
      // still the cached ones (see DashStatsFuture).
      final statsFuture = _kpiStatsFuture.of(
        '$_refreshKey|${ids.isEmpty}|$cKey',
        () => fetchAllBranchesStats(ids, filter: filter),
        () => ids.isEmpty ? const <Object?>[] : [statsCacheGet(statsCacheKey('all', filter))],
      );
      return FutureBuilder<BranchStats>(
        key: ValueKey(
            '$_refreshKey|${filter.timeRange.name}|${filter.branchId}|${filter.customRange?.start}|${filter.customRange?.end}|${filter.patientType}|${filter.multiDayMedicineOnly}'),
        initialData: cachedStats,
        future: statsFuture,
        builder: (context, snap) {
          if (!snap.hasData && cachedStats == null && snap.connectionState == ConnectionState.waiting) {
            return DashLoadingCard(t: RoleThemeScope.dataOf(context), height: 120);
          }
          final s = snap.data ?? cachedStats ?? const BranchStats();
          return _buildInnerKPI(context, s, branches.length);
        },
      );
    }
  }

  /// One slim stat strip per tab (was two rows of big KPI cards). Same
  /// figures, same labels and the same insight lines (shown as captions).
  Widget _buildInnerKPI(BuildContext context, BranchStats s, int branchCount) {
    final t = RoleThemeScope.dataOf(context);
    final c = context.comfort;
    String pkr(int v) => 'PKR ${fmtNum(v)}';
    if (_activeTab == 'overall') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OfficeErpStatStrip([
            OfficeErpStat(
              label: 'Total Revenue',
              value: pkr(s.totalRevenue),
              icon: Icons.payments_rounded,
              color: c.brand,
              caption: s.totalRevenue > 0
                  ? 'Peak performance reached'
                  : '⚠️ No revenue today',
            ),
            OfficeErpStat(
              label: 'Total Patients',
              value: fmtNum(s.tokens),
              icon: Icons.people_alt_rounded,
              color: c.info,
              caption: '$branchCount active branches',
            ),
            OfficeErpStat(
              label: 'Tokens Served',
              value: fmtNum(s.dasterkhwaanServed),
              icon: Icons.restaurant_rounded,
              color: c.success,
              caption: '${s.dasterkhwaan} tokens issued',
            ),
            OfficeErpStat(
              label: 'Donations',
              value: pkr(s.donations),
              icon: Icons.volunteer_activism_rounded,
              color: c.warning,
              caption: 'Today\'s contributions',
            ),
          ]),
          const SizedBox(height: Gsp.sp3),
          PatientDistributionCard(t: t, s: s),
        ],
      );
    } else if (_activeTab == 'dispensary') {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OfficeErpStatStrip([
            OfficeErpStat(
              label: 'Dispensary Revenue',
              value: pkr(s.dispensaryRevenue),
              icon: Icons.payments_rounded,
              color: c.brand,
              caption: 'From medicine fee contributions',
            ),
            OfficeErpStat(
              label: 'Patients Treated',
              value: fmtNum(s.tokens),
              icon: Icons.people_alt_rounded,
              color: c.info,
              caption: 'Total clinical visits',
            ),
            OfficeErpStat(
              label: BranchLabels.text('Zakat Patients', dashboardController.value.branchId),
              value: fmtNum(s.zakat),
              icon: Icons.assignment_ind_rounded,
              color: t.zakat,
              caption: 'Received free/subsidized care',
            ),
            OfficeErpStat(
              label: BranchLabels.text('Non-Zakat Patients', dashboardController.value.branchId),
              value: fmtNum(s.nonZakat),
              icon: Icons.badge_rounded,
              color: t.nonZakat,
              caption: 'Received standard operations',
            ),
          ]),
          const SizedBox(height: Gsp.sp3),
          PatientDistributionCard(t: t, s: s),
        ],
      );
    } else if (_activeTab == 'tokens') {
      return OfficeErpStatStrip([
        OfficeErpStat(
          label: 'Tokens Issued',
          value: fmtNum(s.dasterkhwaan),
          icon: Icons.tag_rounded,
          color: c.brand,
          caption: 'Total issued today',
        ),
        OfficeErpStat(
          label: 'Tokens Served',
          value: fmtNum(s.dasterkhwaanServed),
          icon: Icons.restaurant_rounded,
          color: c.success,
          caption: 'Dasterkhwaan meals served',
        ),
        OfficeErpStat(
          label: 'Pending Meals',
          value: fmtNum(s.dasterkhwaanPending),
          icon: Icons.hourglass_empty_rounded,
          color: c.warning,
          caption: 'Awaiting food service',
        ),
        OfficeErpStat(
          label: 'Food Service Revenue',
          value: pkr(s.dasterkhwaanRevenue),
          icon: Icons.monetization_on_rounded,
          color: c.info,
          caption: 'Token fee contributions',
        ),
      ]);
    } else {
      return OfficeErpStatStrip([
        OfficeErpStat(
          label: 'Total Donations',
          value: pkr(s.donations),
          icon: Icons.volunteer_activism_rounded,
          color: c.warning,
          caption: 'Global donation portfolio',
        ),
      ]);
    }
  }
}

/// Slim page header: role, greeting and today's date in one bordered row
/// (was a large gradient hero).
class _OverviewHeader extends StatelessWidget {
  final String username;
  final String roleName;
  const _OverviewHeader({required this.username, required this.roleName});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final isMobile = GBreakpoint.isMobile(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4, vertical: Gsp.sp3),
      decoration: BoxDecoration(color: c.surface, borderRadius: OfficeErp.radius, border: Border.all(color: c.border)),
      child: Row(
        children: [
          Image.asset('assets/logo/gmwf-1.webp', height: 32, width: 32, fit: BoxFit.contain),
          const SizedBox(width: Gsp.sp3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(
                      'Welcome Back, $username',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GText.body1Bold(c.textPrimary),
                    ),
                  ),
                  const SizedBox(width: Gsp.sp2),
                  OfficeErpChip(roleName, color: c.brand, icon: Icons.workspace_premium_rounded),
                ]),
                if (isMobile)
                  Text(DateFormat('EEEE, dd-MM-yyyy').format(DateTime.now()), style: GText.caption(c.textMuted)),
              ],
            ),
          ),
          if (!isMobile) ...[
            const SizedBox(width: Gsp.sp3),
            Icon(Icons.calendar_today_rounded, color: c.textMuted, size: 16),
            const SizedBox(width: Gsp.sp2),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(DateFormat('EEEE').format(DateTime.now()), style: GText.label(c.textPrimary)),
                Text(DateFormat('dd-MM-yyyy').format(DateTime.now()), style: GText.caption(c.textMuted)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ── Donation Intelligence Section for HQ/Chairman ─────────────────────────────

class _DonationIntelligenceSection extends StatelessWidget {
  final RoleThemeData t;
  final List<Map<String, dynamic>> branches;
  final DashboardFilter filter;

  const _DonationIntelligenceSection({
    required this.t,
    required this.branches,
    required this.filter,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final series = dashChartColors(context);
    // We fetch ALL donations from local storage (synced from FS)
    final allDonations = DonationsLocalStorage.getAllDonations('all');

    // Filter by date range if not 'today'
    final range = _resolveFilter(filter);
    final filtered = allDonations.where((d) {
      try {
        final dt = DateTime.parse(d.date);
        return !dt.isBefore(range.start) && !dt.isAfter(range.end.add(const Duration(hours: 23, minutes: 59)));
      } catch (_) { return false; }
    }).toList();

    // Aggregates
    double totalJamia = 0;
    double totalGmwf = 0;
    final Map<String, double> subCatTotals = {};
    final Map<String, double> branchTotals = {};
    final Map<String, double> donorTotals = {};
    final Map<String, String> donorNames = {};

    final seenReceipts = <String>{};
    for (var d in filtered) {
      if (d.syncStatus == 'deleted') continue;
      if (d.paymentMethod.toLowerCase().trim() == 'bank_deposit') continue;

      final cleanRcpt = don.cleanReceiptNumber(d.receiptNo);
      if (seenReceipts.contains(cleanRcpt)) {
        continue;
      }
      seenReceipts.add(cleanRcpt);

      final amt = (d.amount > 0 ? d.amount : d.probableAmount) ?? 0.0;
      if (d.categoryId == 'jamia') {
        totalJamia += amt;
      } else if (d.categoryId == 'gmwf') totalGmwf += amt;

      if (d.gmwfSubCategoryId != null) {
        subCatTotals[d.gmwfSubCategoryId!] = (subCatTotals[d.gmwfSubCategoryId!] ?? 0) + amt;
      }

      branchTotals[d.branchId] = (branchTotals[d.branchId] ?? 0) + amt;

      if (d.donorId.isNotEmpty) {
        donorTotals[d.donorId] = (donorTotals[d.donorId] ?? 0) + amt;
        donorNames[d.donorId] = d.donorName;
      }
    }

    final topDonors = donorTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    final sortedBranches = branchTotals.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DashSectionHeader(
          title: 'Donation Intelligence',
          subtitle: 'HQ-level insights into global contribution trends',
          actions: [
            OutlinedButton.icon(
              onPressed: () {
                final role = RoleThemeScope.roleOf(context);
                final userRole = don.UserRoleX.fromString(role.name);
                Navigator.push(context, MaterialPageRoute(builder: (_) => GlobalAuditTrailScreen(role: userRole)));
              },
              icon: const Icon(Icons.history_rounded, size: 16),
              label: const Text('Audit Trail'),
              style: OutlinedButton.styleFrom(
                foregroundColor: c.textPrimary,
                side: BorderSide(color: c.border),
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                shape: const RoundedRectangleBorder(borderRadius: OfficeErp.radius),
              ),
            ),
          ],
        ),
        const SizedBox(height: Gsp.sp2),

        // 1. Summary strip (was two gradient hero cards)
        OfficeErpStatStrip([
          OfficeErpStat(
            label: 'Jamia / Masjid',
            value: 'PKR ${fmtNum(totalJamia.toInt())}',
            icon: Icons.mosque_rounded,
            color: c.info,
          ),
          OfficeErpStat(
            label: 'GMWF General',
            value: 'PKR ${fmtNum(totalGmwf.toInt())}',
            icon: Icons.volunteer_activism_rounded,
            color: c.success,
          ),
        ]),
        const SizedBox(height: Gsp.sp3),

        // 2. Branch & Category Distribution
        LayoutBuilder(builder: (context, constraints) {
          final isWide = constraints.maxWidth > 700;
          final branchCard = _DistributionCard(
            title: 'Branch Performance',
            data: sortedBranches.take(5).map((e) {
              final bName = branches.firstWhereOrNull((b) => b['id'] == e.key)?['name'] ?? e.key.toUpperCase();
              return _DistItem(label: bName, value: e.value, color: c.info);
            }).toList(),
          );
          final deptCard = _DistributionCard(
            title: 'Department Shares',
            data: subCatTotals.entries.indexed.map((ie) {
              final (i, e) = ie;
              final sub = don.GmwfSubCategory.values.firstWhereOrNull((s) => s.name == e.key);
              return _DistItem(
                label: sub?.label ?? e.key.toUpperCase(),
                value: e.value,
                color: series[i % series.length],
              );
            }).toList(),
          );

          if (isWide) {
            return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: branchCard),
              const SizedBox(width: Gsp.sp3),
              Expanded(child: deptCard),
            ]);
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            branchCard,
            const SizedBox(height: Gsp.sp3),
            deptCard,
          ]);
        }),

        const SizedBox(height: Gsp.sp3),

        // 3. Top Donors List
        _TopDonorsCard(topDonors: topDonors.take(5).toList(), names: donorNames),
      ],
    );
  }

  DateTimeRange _resolveFilter(DashboardFilter filter) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (filter.timeRange) {
      case TimeRange.today:
        return DateTimeRange(start: today, end: today);
      case TimeRange.yesterday:
        final yest = today.subtract(const Duration(days: 1));
        return DateTimeRange(start: yest, end: yest);
      case TimeRange.week:
        return DateTimeRange(start: today.subtract(const Duration(days: 6)), end: today);
      case TimeRange.biweek:
        return DateTimeRange(start: today.subtract(const Duration(days: 13)), end: today);
      case TimeRange.month:
        return DateTimeRange(start: today.subtract(const Duration(days: 29)), end: today);
      case TimeRange.thisMonth:
        return DateTimeRange(start: DateTime(now.year, now.month, 1), end: today);
      case TimeRange.custom:
        return filter.customRange ?? DateTimeRange(start: today, end: today);
    }
  }
}

class _DistItem {
  final String label;
  final double value;
  final Color color;
  _DistItem({required this.label, required this.value, required this.color});
}

class _DistributionCard extends StatelessWidget {
  final String title;
  final List<_DistItem> data;

  const _DistributionCard({required this.title, required this.data});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    final total = data.fold(0.0, (sum, item) => sum + item.value);

    return OfficeErpCard(
      title: title,
      expand: false,
      padding: const EdgeInsets.fromLTRB(Gsp.sp4, Gsp.sp3, Gsp.sp4, Gsp.sp1),
      child: total == 0
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 20),
              child: Center(child: Text('No data for this period', style: GText.caption(c.textMuted))),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: data.map((item) {
                final pct = (item.value / total);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.label,
                              style: GText.body2(c.textSecondary),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(fmtPKR(item.value.toInt()),
                              style: GText.label(c.textPrimary).copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
                        ],
                      ),
                      const SizedBox(height: 4),
                      AnimatedProgressBar(value: pct, color: item.color, height: 4),
                    ],
                  ),
                );
              }).toList(),
            ),
    );
  }
}

class _TopDonorsCard extends StatelessWidget {
  final List<MapEntry<String, double>> topDonors;
  final Map<String, String> names;

  const _TopDonorsCard({required this.topDonors, required this.names});

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return OfficeErpCard(
      title: 'Top Contributors (Global)',
      expand: false,
      child: topDonors.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(Gsp.sp4),
              child: Center(child: Text('No donor data available', style: GText.caption(c.textMuted))),
            )
          : Column(
              children: [
                for (final (i, entry) in topDonors.indexed)
                  Container(
                    height: OfficeErp.rowHeight,
                    padding: const EdgeInsets.symmetric(horizontal: Gsp.sp4),
                    decoration: BoxDecoration(
                      border: i == 0 ? null : Border(top: BorderSide(color: c.border)),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 28,
                          child: Text('${i + 1}', style: GText.label(c.textMuted)),
                        ),
                        Expanded(
                          child: OfficeErpCell.primary(
                            context,
                            names[entry.key] ?? 'Unknown Donor',
                            sub: 'Donor ID: ${entry.key}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            OfficeErpCell.mono(context, fmtPKR(entry.value.toInt()), color: c.success),
                            Text(GBreakpoint.isMobile(context) ? 'Total' : 'Total Contributions',
                                style: GText.caption(c.textMuted).copyWith(fontSize: 10)),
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
